//
//  RemoteTunnelManager.swift
//  Treemux
//
//  Single-host SSH Unix-socket forwarding tunnel manager (P2-4).
//  Maintains at most ONE `ssh -N -T -L <localSock>:<remoteSock>` process per
//  remote host, multiplexing every remote terminal pane, control RPC, session
//  list, event stream, and cross-host `open` / `forward` / `cp` request over
//  that single tunnel.
//
//  When the GUI quits, `shutdownAllTunnels()` terminates every local SSH tunnel
//  process cleanly while remote sessions stay alive on the remote Treemux Server.
//

import Darwin
import Foundation
import Observation
import OSLog

/// Public snapshot of one remote host's Treemux Server tunnel, rendered in
/// the menu bar and status indicators.
struct RemoteTunnelSnapshot: Equatable, Identifiable, Sendable {
    enum State: Equatable, Sendable {
        case connecting
        case connected
        case reconnecting
        case disconnected
        case failed(String)
    }

    var id: String { hostKey }
    var hostKey: String
    var displayName: String
    var state: State
    var serverVersion: String?
    var serverPID: Int32?
    var aliveSessionCount: Int
    var localSocketPath: String
}

@MainActor
@Observable
final class RemoteTunnelManager {
    static let shared = RemoteTunnelManager()
    private static let log = Logger(subsystem: "com.batchzero.treemux", category: "remote-tunnel")
    static let reconnectDelays: [TimeInterval] = [1, 2, 5, 10, 30]

    /// Snapshot per canonical host key, observed by the menu bar and status UI.
    private(set) var tunnels: [String: RemoteTunnelSnapshot] = [:]

    /// Aggregated remote sessions across all connected single-host tunnels,
    /// observed by sidebar and detached window indicators.
    private(set) var sessions: [UUID: SessionSummary] = [:]

    /// Pending attention raised by unattached remote sessions (OSC 7501,
    /// desktop notifications, BEL, or background long commands).
    private(set) var unattachedAttention: [UUID: AgentAttentionKind] = [:]

    /// Total alive sessions across all connected remote tunnels.
    var totalAliveSessionCount: Int {
        sessions.values.filter(\.alive).count
    }

    /// Invoked whenever any tunnel's state, session list, or attention changes.
    @ObservationIgnored var onStatusChanged: (() -> Void)?
    /// Invoked when a remote `treemux-helper open` arrives through a tunnel.
    @ObservationIgnored var onOpenRequest: ((OpenRequestMessage) -> Void)?

    @ObservationIgnored private var entries: [String: TunnelEntry] = [:]
    @ObservationIgnored private var sessionsByHost: [String: [UUID: SessionSummary]] = [:]
    @ObservationIgnored private var panesBySessionID: [UUID: WeakTunnelPaneBox] = [:]
    @ObservationIgnored private var hostKeyBySessionID: [UUID: String] = [:]
    @ObservationIgnored private var lastUnattachedNotificationAt: [UUID: Date] = [:]
    @ObservationIgnored private var inFlightConnects: [String: Task<TunnelEntry?, Never>] = [:]
    @ObservationIgnored private let stateDirectory: URL
    @ObservationIgnored private let clientVersion: String

    /// One managed single-host SSH tunnel and its remote `DaemonControlClient`.
    @MainActor
    final class TunnelEntry {
        let hostKey: String
        let target: SSHTarget
        let identityArguments: [String]
        let localSocketPath: String
        var remoteSocketPath: String?
        var sshProcess: Process?
        var controlClient: DaemonControlClient?
        var sessions: [UUID: SessionSummary] = [:]
        var state: RemoteTunnelSnapshot.State = .disconnected
        var reconnectTask: Task<Void, Never>?
        var intentionalDisconnect = false

        init(hostKey: String, target: SSHTarget, identityArguments: [String], localSocketPath: String) {
            self.hostKey = hostKey
            self.target = target
            self.identityArguments = identityArguments
            self.localSocketPath = localSocketPath
        }

        var snapshot: RemoteTunnelSnapshot {
            RemoteTunnelSnapshot(
                hostKey: hostKey,
                displayName: target.displayName,
                state: state,
                serverVersion: controlClient?.serverVersion,
                serverPID: controlClient?.serverPID,
                aliveSessionCount: sessions.values.filter(\.alive).count,
                localSocketPath: localSocketPath
            )
        }
    }

    init(stateDirectory: URL = treemuxStateDirectoryURL()) {
        self.stateDirectory = stateDirectory
        self.clientVersion = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0"
    }

    /// Canonical key uniquely identifying a remote SSH endpoint (`user@host:port`).
    nonisolated static func hostKey(for target: SSHTarget) -> String {
        let userPart = (target.user?.isEmpty == false) ? "\(target.user!)@" : ""
        return "\(userPart)\(target.host.lowercased()):\(target.port)"
    }

    /// Deterministic local tunnel Unix socket path for `target`.
    func localSocketPath(for target: SSHTarget) -> String {
        DaemonPaths.tunnelSocketURL(
            stateDirectory: stateDirectory,
            hostKey: Self.hostKey(for: target)
        ).path
    }

    /// Sorted list of managed remote tunnels for display in the menu bar.
    var sortedSnapshots: [RemoteTunnelSnapshot] {
        tunnels.values.sorted { $0.displayName.localizedCaseInsensitiveCompare($1.displayName) == .orderedAscending }
    }

    // MARK: - Tunnel Lifecycle

    /// Ensures the single SSH Unix-socket tunnel and control connection to `target`
    /// are established. Concurrent callers for the same host share one in-flight task.
    func ensureTunnel(
        for target: SSHTarget,
        identityArguments: [String]
    ) async -> TunnelEntry? {
        guard !DaemonLauncher.isRunningUnderTests else { return nil }
        let key = Self.hostKey(for: target)
        if let existing = entries[key],
           existing.controlClient?.isConnected == true,
           existing.sshProcess?.isRunning == true {
            return existing
        }
        if let task = inFlightConnects[key] {
            return await task.value
        }

        let task = Task<TunnelEntry?, Never> { @MainActor [weak self] in
            guard let self else { return nil }
            defer { self.inFlightConnects.removeValue(forKey: key) }
            return await self.establishTunnel(
                hostKey: key,
                target: target,
                identityArguments: identityArguments
            )
        }
        inFlightConnects[key] = task
        return await task.value
    }

    /// Spawns or reuses a session directly on the remote Treemux Server through
    /// the host's single Unix-socket tunnel. Returns the session ID and local
    /// tunnel socket path for `treemux-helper attach --socket <path>`.
    func spawnOrReuseRemoteSession(
        target: SSHTarget,
        identityArguments: [String],
        workingDirectory: String?,
        binding: DaemonSessionBinding? = nil,
        rows: UInt16,
        cols: UInt16,
        existingSessionID: UUID?,
        replacesSessionID: UUID?
    ) async -> (sessionID: UUID, socketPath: String)? {
        guard let entry = await ensureTunnel(for: target, identityArguments: identityArguments),
              let client = entry.controlClient,
              client.isConnected else {
            return nil
        }

        // Reuse live remote session if still alive on the remote server.
        if let existingSessionID, entry.sessions[existingSessionID]?.alive == true {
            return (existingSessionID, entry.localSocketPath)
        }

        let remoteBackend = DaemonSpawnBackend(
            executable: "/bin/sh",
            arguments: ["-c", "exec \"${SHELL:-/bin/sh}\" -l"],
            environment: RemoteRelay.defaultRemoteEnvironment,
            workingDirectory: workingDirectory,
            displayName: target.displayName
        )
        let msg = SpawnMessage(
            sessionID: existingSessionID,
            backend: remoteBackend,
            binding: binding,
            rows: max(1, rows),
            cols: max(1, cols),
            replacesSessionID: replacesSessionID
        )
        do {
            let spawned: SpawnedMessage = try await client.request(
                DaemonFrame(type: .spawn, payload: try DaemonMessageCoding.encode(msg)),
                expecting: .spawned,
                as: SpawnedMessage.self
            )
            return (spawned.sessionID, entry.localSocketPath)
        } catch {
            Self.log.warning("remote tunnel spawn on \(target.displayName, privacy: .public) failed: \(String(describing: error), privacy: .public)")
            return nil
        }
    }

    /// Registers a pane attached to a remote tunneled session so remote daemon
    /// events (`programStatus`, `foregroundChanged`, `promptStarted`, pending
    /// notifications/bells/commands) are routed to it.
    func attachPane(_ session: ShellSession, to sessionID: UUID, hostKey: String) {
        panesBySessionID[sessionID] = WeakTunnelPaneBox(session)
        hostKeyBySessionID[sessionID] = hostKey
        if unattachedAttention.removeValue(forKey: sessionID) != nil {
            onStatusChanged?()
        }
    }

    /// Unregisters a pane when it detaches or closes.
    func detachPane(_ sessionID: UUID) {
        panesBySessionID.removeValue(forKey: sessionID)
        hostKeyBySessionID.removeValue(forKey: sessionID)
    }

    /// Whether the latest remote snapshot reports `sessionID` as alive.
    func isSessionAlive(_ sessionID: UUID) -> Bool {
        sessions[sessionID]?.alive ?? false
    }

    /// Queries the remote server over its tunnel to determine whether
    /// `sessionID` is still alive. Returns `.unknown` when the tunnel is down.
    func sessionLiveness(target: SSHTarget, sessionID: UUID) async -> SessionDaemonController.SessionLiveness {
        let key = Self.hostKey(for: target)
        guard let entry = entries[key],
              let client = entry.controlClient,
              client.isConnected else {
            return .unknown
        }
        do {
            let listMsg: SessionsMessage = try await client.request(
                DaemonFrame(type: .list, payload: try DaemonMessageCoding.encode(ListMessage())),
                expecting: .sessions,
                as: SessionsMessage.self
            )
            applySessions(listMsg.sessions, forHostKey: key)
            return listMsg.sessions.first(where: { $0.sessionID == sessionID })?.alive == true ? .alive : .exited
        } catch {
            return .unknown
        }
    }

    /// Publishes updated title / cwd learned by libghostty to the remote server.
    func publishMeta(target: SSHTarget, sessionID: UUID, title: String?, workingDirectory: String?) {
        let key = Self.hostKey(for: target)
        guard let client = entries[key]?.controlClient, client.isConnected else { return }
        let payload = (try? DaemonMessageCoding.encode(
            MetaMessage(sessionID: sessionID, title: title, workingDirectory: workingDirectory)
        )) ?? Data()
        client.send(DaemonFrame(type: .meta, payload: payload))
    }

    /// Applies a `SESSIONS` snapshot for `hostKey` and refreshes the aggregated
    /// observable session and unattached-attention maps.
    func applySessions(_ list: [SessionSummary], forHostKey hostKey: String) {
        let map = Dictionary(list.map { ($0.sessionID, $0) }, uniquingKeysWith: { _, new in new })
        if map.isEmpty {
            sessionsByHost.removeValue(forKey: hostKey)
        } else {
            sessionsByHost[hostKey] = map
        }
        if let entry = entries[hostKey] {
            entry.sessions = map
            tunnels[entry.hostKey] = entry.snapshot
        }
        rebuildAggregatedSessions()
        onStatusChanged?()
    }

    /// Routes one `EVENT` frame from the remote server for `hostKey` to its
    /// attached pane (if any) and keeps remote summaries & unattached attention
    /// in sync for sidebar indicators and background notifications.
    func handleEvent(_ event: DaemonEventMessage, hostKey: String) {
        guard let sessionID = event.sessionID else { return }
        let attachedPane = panesBySessionID[sessionID]?.session
        if let attachedPane {
            attachedPane.applyDaemonEvent(event)
        }
        guard var hostMap = sessionsByHost[hostKey], var summary = hostMap[sessionID] else { return }
        var changed = false
        switch event.type {
        case .exited:
            if summary.alive || summary.exitCode != event.exitCode {
                summary.alive = false
                summary.exitCode = event.exitCode
                changed = true
            }
            if unattachedAttention.removeValue(forKey: sessionID) != nil {
                onStatusChanged?()
            }
        case .programStatus:
            let previousState = summary.programStatus?.records.first(where: { $0.id.isEmpty })?.state
            if summary.programStatus != event.programStatus {
                summary.programStatus = event.programStatus
                changed = true
            }
            let rootRecord = event.programStatus?.records.first(where: { $0.id.isEmpty })
            let rootState = rootRecord?.state
            if rootState == nil || rootState == .working || rootState == .idle {
                if unattachedAttention.removeValue(forKey: sessionID) != nil {
                    onStatusChanged?()
                }
            } else if attachedPane == nil, summary.alive, rootState != previousState, let rootRecord {
                let kind: AgentAttentionKind
                switch rootRecord.state {
                case .blocked: kind = .blocked
                case .error: kind = .error
                case .done: kind = .done
                default: kind = .done
                }
                recordUnattachedAttention(kind, for: sessionID)
                postUnattachedNotification(
                    sessionID: sessionID,
                    summary: summary,
                    title: rootRecord.app ?? summary.title ?? "Treemux",
                    body: rootRecord.message
                )
            }
        case .notify where attachedPane == nil && summary.alive:
            let kind = SessionActivityState.classifyNotificationAttentionKind(
                title: event.title ?? "",
                body: event.body
            )
            recordUnattachedAttention(kind, for: sessionID)
            postUnattachedNotification(
                sessionID: sessionID,
                summary: summary,
                title: event.title ?? summary.title ?? "Treemux",
                body: event.body
            )
        case .bell where attachedPane == nil && summary.alive:
            recordUnattachedAttention(.done, for: sessionID)
        case .commandFinished where attachedPane == nil && summary.alive:
            let hasAgentProgramStatus = summary.programStatus?.records.first(where: { $0.id.isEmpty }) != nil
            let threshold = AgentActivityCoordinator.shared.store?.settings.notifications.longCommandThreshold ?? 10
            if !hasAgentProgramStatus, let duration = event.duration, duration >= threshold {
                let kind: AgentAttentionKind = (event.exitCode ?? 0) == 0 ? .longCommand : .error
                recordUnattachedAttention(kind, for: sessionID)
                let body = event.exitCode.map {
                    String.localizedStringWithFormat(
                        String(localized: "Exit code %lld, duration %.1f s", bundle: L10n.bundle),
                        Int($0),
                        duration
                    )
                } ?? String.localizedStringWithFormat(
                    String(localized: "Duration %.1f s", bundle: L10n.bundle),
                    duration
                )
                postUnattachedNotification(
                    sessionID: sessionID,
                    summary: summary,
                    title: String(localized: "Command finished", bundle: L10n.bundle),
                    body: body
                )
            }
        default:
            break
        }
        if changed {
            hostMap[sessionID] = summary
            sessionsByHost[hostKey] = hostMap
            if let entry = entries[hostKey] {
                entry.sessions = hostMap
                tunnels[entry.hostKey] = entry.snapshot
            }
            rebuildAggregatedSessions()
        }
    }

    private func rebuildAggregatedSessions() {
        var combined: [UUID: SessionSummary] = [:]
        for hostMap in sessionsByHost.values {
            for (id, summary) in hostMap {
                combined[id] = summary
            }
        }
        if combined != sessions {
            sessions = combined
        }
        if !unattachedAttention.isEmpty {
            let filtered = unattachedAttention.filter { sessionID, _ in
                sessions[sessionID]?.alive == true && panesBySessionID[sessionID]?.session == nil
            }
            if filtered != unattachedAttention {
                unattachedAttention = filtered
            }
        }
    }

    private func recordUnattachedAttention(_ kind: AgentAttentionKind, for sessionID: UUID) {
        if let existing = unattachedAttention[sessionID], existing.priority >= kind.priority {
            return
        }
        unattachedAttention[sessionID] = kind
        onStatusChanged?()
    }

    private func postUnattachedNotification(
        sessionID: UUID,
        summary: SessionSummary,
        title: String,
        body: String?
    ) {
        guard !DaemonLauncher.isRunningUnderTests else { return }
        let now = Date()
        if let last = lastUnattachedNotificationAt[sessionID], now.timeIntervalSince(last) < 10 {
            return
        }
        lastUnattachedNotificationAt[sessionID] = now
        var userInfo: [String: String] = ["sessionID": sessionID.uuidString]
        if let binding = summary.binding {
            userInfo["paneID"] = binding.paneID.uuidString
            userInfo["workspaceID"] = binding.workspaceID.uuidString
        }
        let threadID = summary.binding?.workspaceID.uuidString ?? "treemux.remote.background"
        UserNotificationService.shared.post(
            identifier: "treemux.remote.unattached.\(sessionID.uuidString)",
            payload: UserNotificationService.Payload(
                title: title,
                body: body,
                threadIdentifier: threadID,
                userInfo: userInfo,
                sound: true
            )
        )
    }

    private func notifyAttachedPanes(forHostKey hostKey: String, relayState: String) {
        let now = Date()
        for (sessionID, paneHostKey) in hostKeyBySessionID where paneHostKey == hostKey {
            guard let pane = panesBySessionID[sessionID]?.session else { continue }
            pane.applyDaemonEvent(DaemonEventMessage(
                type: .relayStateChanged,
                timestamp: now,
                sessionID: sessionID,
                state: relayState
            ))
        }
    }

    /// Terminates a session on a remote server over the host's single tunnel.
    func killRemoteSession(target: SSHTarget, sessionID: UUID) async {
        let key = Self.hostKey(for: target)
        guard let client = entries[key]?.controlClient, client.isConnected else { return }
        guard let payload = try? DaemonMessageCoding.encode(KillMessage(sessionID: sessionID)) else { return }
        _ = try? await client.request(
            DaemonFrame(type: .kill, payload: payload),
            expecting: .pong,
            as: PongMessage.self
        )
    }

    /// Reconnects a tunnel on demand (e.g. from the menu bar or after sleep/network change).
    func reconnect(hostKey: String) {
        guard let entry = entries[hostKey] else { return }
        entry.intentionalDisconnect = false
        entry.reconnectTask?.cancel()
        entry.reconnectTask = nil
        teardownProcessAndControl(entry)
        Task { [weak self] in
            _ = await self?.ensureTunnel(for: entry.target, identityArguments: entry.identityArguments)
        }
    }

    /// Cleanly disconnects one remote host tunnel without touching remote sessions.
    func disconnect(hostKey: String) {
        guard let entry = entries[hostKey] else { return }
        entry.intentionalDisconnect = true
        entry.reconnectTask?.cancel()
        entry.reconnectTask = nil
        teardownProcessAndControl(entry)
        entry.sessions.removeAll()
        sessionsByHost.removeValue(forKey: hostKey)
        rebuildAggregatedSessions()
        entry.state = .disconnected
        publish(entry)
    }

    /// Called after macOS wake from sleep or network path recovery: probes or
    /// immediately reconnects every active remote tunnel.
    func handleWakeOrNetworkRecovery(reason: String) {
        for (key, entry) in entries where !entry.intentionalDisconnect {
            Self.log.info("tunnel recovery (\(reason, privacy: .public)) for \(entry.target.displayName, privacy: .public)")
            if let client = entry.controlClient, client.isConnected, entry.sshProcess?.isRunning == true {
                Task { [weak self] in
                    let ok: Bool = (try? await client.request(
                        DaemonFrame(type: .ping, payload: try DaemonMessageCoding.encode(PingMessage())),
                        expecting: .pong,
                        as: PongMessage.self
                    )) != nil
                    if !ok {
                        self?.reconnect(hostKey: key)
                    }
                }
            } else {
                reconnect(hostKey: key)
            }
        }
    }

    /// Quit path: terminates every local `ssh -N -T -L` tunnel process and
    /// removes local forwarded sockets so zero local SSH processes remain after
    /// Treemux quits. Remote sessions remain alive on each remote Treemux Server.
    func shutdownAllTunnels() {
        for task in inFlightConnects.values { task.cancel() }
        inFlightConnects.removeAll()
        for entry in entries.values {
            entry.intentionalDisconnect = true
            entry.reconnectTask?.cancel()
            entry.reconnectTask = nil
            teardownProcessAndControl(entry)
            entry.sessions.removeAll()
            entry.state = .disconnected
        }
        sessionsByHost.removeAll()
        sessions.removeAll()
        unattachedAttention.removeAll()
        panesBySessionID.removeAll()
        hostKeyBySessionID.removeAll()
        tunnels.removeAll()
        onStatusChanged?()
    }

    // MARK: - Internal Tunnel Setup

    private func establishTunnel(
        hostKey: String,
        target: SSHTarget,
        identityArguments: [String]
    ) async -> TunnelEntry? {
        let tunnelsDir = DaemonPaths.tunnelsDirectory(stateDirectory: stateDirectory)
        try? FileManager.default.createDirectory(
            at: tunnelsDir,
            withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700]
        )
        _ = chmod(tunnelsDir.path, 0o700)

        let localSock = DaemonPaths.tunnelSocketURL(stateDirectory: stateDirectory, hostKey: hostKey).path
        let entry = entries[hostKey] ?? TunnelEntry(
            hostKey: hostKey,
            target: target,
            identityArguments: identityArguments,
            localSocketPath: localSock
        )
        entries[hostKey] = entry
        entry.intentionalDisconnect = false
        entry.state = .connecting
        publish(entry)

        let sshEnv = SSHAskpassBroker.shared.sshEnvironment(hostHint: target.displayName)

        // 1. Ensure the remote Treemux Server is up and resolve its socket path.
        guard let remoteSock = await Self.bootstrapRemoteServer(
            target: target,
            identityArguments: identityArguments,
            environment: sshEnv
        ) else {
            entry.state = .failed("Unable to reach remote Treemux Server")
            publish(entry)
            return nil
        }
        entry.remoteSocketPath = remoteSock

        // 2. Spawn the single `ssh -N -T -L <localSock>:<remoteSock>` process.
        teardownProcessAndControl(entry)
        unlink(localSock)

        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/ssh")
        process.arguments = Self.tunnelSSHArguments(
            target: target,
            identityArguments: identityArguments,
            localSocketPath: localSock,
            remoteSocketPath: remoteSock
        )
        process.environment = sshEnv
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice

        do {
            try process.run()
        } catch {
            entry.state = .failed(error.localizedDescription)
            publish(entry)
            return nil
        }
        entry.sshProcess = process
        process.terminationHandler = { [weak self, weak entry] _ in
            Task { @MainActor in
                guard let self, let entry else { return }
                self.handleTunnelDrop(entry)
            }
        }

        // 3. Wait for the forwarded local Unix socket to appear and accept connections.
        let ready = await Self.waitForLocalSocket(path: localSock, process: process, timeout: 12)
        guard ready else {
            teardownProcessAndControl(entry)
            entry.state = .failed("SSH tunnel forwarding did not become ready")
            publish(entry)
            return nil
        }

        // 4. Attach a single control client over the forwarded Unix socket.
        let client = DaemonControlClient(socketPath: localSock, clientVersion: clientVersion)
        client.onEvent = { [weak self] event in
            self?.handleEvent(event, hostKey: hostKey)
        }
        client.onSessions = { [weak self] list in
            self?.applySessions(list, forHostKey: hostKey)
        }
        client.onOpenRequest = { [weak self] req in
            self?.onOpenRequest?(req)
        }
        client.onDisconnect = { [weak self, weak entry] in
            guard let self, let entry else { return }
            self.handleTunnelDrop(entry)
        }

        do {
            try await client.connect(timeout: 5)
            entry.controlClient = client
            if let listMsg: SessionsMessage = try? await client.request(
                DaemonFrame(type: .list, payload: try DaemonMessageCoding.encode(ListMessage())),
                expecting: .sessions,
                as: SessionsMessage.self
            ) {
                applySessions(listMsg.sessions, forHostKey: hostKey)
            }
            entry.state = .connected
            publish(entry)
            notifyAttachedPanes(forHostKey: hostKey, relayState: "connected")
            Self.log.info("single-host tunnel connected to \(target.displayName, privacy: .public) at \(localSock, privacy: .public)")
            return entry
        } catch {
            client.close()
            teardownProcessAndControl(entry)
            entry.state = .failed("Remote handshake failed")
            publish(entry)
            return nil
        }
    }

    private func handleTunnelDrop(_ entry: TunnelEntry) {
        guard !entry.intentionalDisconnect else { return }
        teardownProcessAndControl(entry)
        entry.state = .reconnecting
        publish(entry)
        notifyAttachedPanes(forHostKey: entry.hostKey, relayState: "disconnected")
        guard entry.reconnectTask == nil else { return }
        entry.reconnectTask = Task { [weak self, weak entry] in
            guard let self, let entry else { return }
            defer { entry.reconnectTask = nil }
            for delay in Self.reconnectDelays {
                try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
                guard !Task.isCancelled, !entry.intentionalDisconnect else { return }
                if await self.establishTunnel(
                    hostKey: entry.hostKey,
                    target: entry.target,
                    identityArguments: entry.identityArguments
                ) != nil {
                    return
                }
            }
            entry.state = .disconnected
            self.publish(entry)
        }
    }

    private func teardownProcessAndControl(_ entry: TunnelEntry) {
        entry.controlClient?.close()
        entry.controlClient = nil
        if let proc = entry.sshProcess {
            proc.terminationHandler = nil
            if proc.isRunning {
                proc.terminate()
            }
            entry.sshProcess = nil
        }
        unlink(entry.localSocketPath)
    }

    private func publish(_ entry: TunnelEntry) {
        tunnels[entry.hostKey] = entry.snapshot
        onStatusChanged?()
    }

    // MARK: - Pure SSH Command Builders (Unit-Testable)

    /// Builds `ssh -N -T -L <local>:<remote>` arguments for a single-host tunnel.
    nonisolated static func tunnelSSHArguments(
        target: SSHTarget,
        identityArguments: [String],
        localSocketPath: String,
        remoteSocketPath: String
    ) -> [String] {
        var args = [
            "-N", "-T",
            "-o", "ExitOnForwardFailure=yes",
            "-o", "ServerAliveInterval=15",
            "-o", "ServerAliveCountMax=3",
            "-o", "StrictHostKeyChecking=accept-new",
            "-o", "StreamLocalBindUnlink=yes",
            "-L", "\(localSocketPath):\(remoteSocketPath)",
        ]
        args.append(contentsOf: SSHMultiplexing.controlOptions())
        args.append(contentsOf: identityArguments)
        args.append(target.displayName)
        return args
    }

    /// Remote shell bootstrap that ensures `treemux-helper server` is listening
    /// (via systemd socket/service, launchd, or detached fallback) and echoes
    /// `TREEMUX_REMOTE_SOCK=<path>`.
    static let remoteBootstrapCommand: String = [
        "h=\"$HOME/.treemux/server/current/treemux-helper\"",
        "sock=\"$HOME/.treemux/server/treemux.sock\"",
        "if [ ! -x \"$h\" ]; then exit 42; fi",
        "if ! \"$h\" ping --socket \"$sock\" >/dev/null 2>&1; then",
        "  if command -v systemctl >/dev/null 2>&1; then",
        "    systemctl --user start treemux-server.socket >/dev/null 2>&1 || systemctl --user start treemux-server.service >/dev/null 2>&1 || true",
        "  fi",
        "  if ! \"$h\" ping --socket \"$sock\" >/dev/null 2>&1; then",
        "    mkdir -p \"$HOME/.treemux/server\" && chmod 700 \"$HOME/.treemux/server\"",
        "    nohup \"$h\" server --state-dir \"$HOME/.treemux\" --restore --idle-minutes 0 >>\"$HOME/.treemux/server/server.log\" 2>&1 </dev/null &",
        "    i=0; while [ $i -lt 30 ]; do \"$h\" ping --socket \"$sock\" >/dev/null 2>&1 && break; sleep 0.1; i=$((i+1)); done",
        "  fi",
        "fi",
        "echo \"TREEMUX_REMOTE_SOCK=$sock\"",
    ].joined(separator: "\n")

    nonisolated static func parseRemoteSocketPath(from output: String) -> String? {
        for line in output.components(separatedBy: .newlines) {
            let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.hasPrefix("TREEMUX_REMOTE_SOCK=") {
                let value = String(trimmed.dropFirst("TREEMUX_REMOTE_SOCK=".count))
                return value.isEmpty ? nil : value
            }
        }
        return nil
    }

    private static func bootstrapRemoteServer(
        target: SSHTarget,
        identityArguments: [String],
        environment: [String: String]
    ) async -> String? {
        var args = [
            "-T",
            "-o", "ConnectTimeout=10",
            "-o", "StrictHostKeyChecking=accept-new",
            "-o", "RemoteCommand=none",
        ]
        args.append(contentsOf: SSHMultiplexing.controlOptions())
        args.append(contentsOf: identityArguments)
        args.append(target.displayName)
        args.append(remoteBootstrapCommand)

        return await Task.detached(priority: .userInitiated) {
            let proc = Process()
            proc.executableURL = URL(fileURLWithPath: "/usr/bin/ssh")
            proc.arguments = args
            proc.environment = environment
            let outPipe = Pipe()
            proc.standardOutput = outPipe
            proc.standardError = FileHandle.nullDevice
            proc.standardInput = FileHandle.nullDevice
            do {
                try proc.run()
                proc.waitUntilExit()
                guard proc.terminationStatus == 0 else { return nil }
                let text = String(data: outPipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
                return Self.parseRemoteSocketPath(from: text)
            } catch {
                return nil
            }
        }.value
    }

    private static func waitForLocalSocket(path: String, process: Process, timeout: TimeInterval) async -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if !process.isRunning { return false }
            if FileManager.default.fileExists(atPath: path) {
                let reachable = await Task.detached(priority: .userInitiated) {
                    let fd = socket(AF_UNIX, SOCK_STREAM, 0)
                    guard fd >= 0 else { return false }
                    defer { Darwin.close(fd) }
                    var addr = sockaddr_un()
                    addr.sun_family = sa_family_t(AF_UNIX)
                    let bytes = Array(path.utf8)
                    guard bytes.count < MemoryLayout.size(ofValue: addr.sun_path) else { return false }
                    withUnsafeMutableBytes(of: &addr.sun_path) { $0.copyBytes(from: bytes) }
                    let len = socklen_t(MemoryLayout<sockaddr_un>.size)
                    return withUnsafePointer(to: &addr) { ptr in
                        ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { Darwin.connect(fd, $0, len) == 0 }
                    }
                }.value
                if reachable { return true }
            }
            try? await Task.sleep(nanoseconds: 100_000_000)
        }
        return false
    }
}

/// Weak box so `RemoteTunnelManager` never retains a closed pane's session.
@MainActor
private final class WeakTunnelPaneBox {
    weak var session: ShellSession?
    init(_ session: ShellSession) { self.session = session }
}
