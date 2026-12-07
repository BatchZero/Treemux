//
//  SessionDaemonController.swift
//  Treemux
//

import Darwin
import Foundation
import Observation
import OSLog

/// GUI-side façade for the session daemon (`treemux-helper server`).
///
/// Owns the single control connection, spawns / kills sessions on request
/// from `ShellSession`, keeps the `LIST` snapshot that the "background
/// sessions" sidebar group is built from, and routes daemon `EVENT` frames
/// back to the owning pane.
@MainActor
@Observable
final class SessionDaemonController {
    static let shared = SessionDaemonController()

    static let log = Logger(subsystem: "com.batchzero.treemux", category: "sessions")

    /// Launch time of this GUI process: daemon sessions created before it are
    /// candidates for the leaked-session sweep, later ones belong to it.
    private static let launchedAt = Date()

    /// A pane counts as attached the moment its surface starts the attach
    /// client; the daemon only lists the client once it handshook and received
    /// the replay. Lists younger than this never reconcile.
    static var attachReconcileGrace: TimeInterval = 10
    /// Re-attach delays after the attach client of a still-alive session went
    /// away (exponential-ish backoff, then capped).
    static var reattachDelays: [TimeInterval] = [1, 2, 5, 30, 30]
    /// Reconnect delays after the GUI control connection drops unexpectedly.
    static var controlReconnectDelays: [TimeInterval] = [1, 2, 5, 10, 30]

    struct Configuration: Equatable {
        /// Master switch: when false, panes spawn directly through libghostty
        /// (pre-daemon behaviour) and the daemon is never contacted.
        var enabled = true
        var idleMinutes = 10
        var logMiB = 16
    }

    private(set) var configuration = Configuration()
    private(set) var isAvailable = false
    private(set) var lastError: String?
    /// Version reported by the connected daemon (`HELLO_ACK`).
    private(set) var serverVersion: String?
    /// PID reported by the connected daemon (`HELLO_ACK`).
    private(set) var serverPID: Int32?
    /// Last known daemon sessions (alive or recently exited), by session ID.
    private(set) var sessions: [UUID: SessionSummary] = [:]
    /// Daemon-managed sessions currently attached to a live pane.
    private(set) var attachedSessionIDs: Set<UUID> = []
    /// Pending attention raised by `.notify` / `.bell` events on alive daemon
    /// sessions that do not have an attached GUI pane yet.
    private(set) var unattachedAttention: [UUID: AgentAttentionKind] = [:]

    /// Version bundled with this Treemux app.
    var bundledVersion: String { clientVersion }

    /// Path to `server.log` inside the current state directory.
    var serverLogURL: URL { DaemonPaths.logURL(stateDirectory: stateDirectory) }

    /// Path to `resume-rules.json` shared with the local daemon.
    var resumeRulesURL: URL { DaemonPaths.resumeRulesURL(stateDirectory: stateDirectory) }

    /// Number of sessions the daemon currently reports as alive.
    var aliveSessionCount: Int { sessions.values.filter(\.alive).count }

    /// True when a daemon is running and its version differs from the bundled helper.
    var isVersionMismatch: Bool {
        guard isAvailable, let serverVersion else { return false }
        return serverVersion != bundledVersion
    }

    private struct InFlightConnect {
        let id: UUID
        let task: Task<Bool, Never>
        let launchIfNeeded: Bool
    }

    @ObservationIgnored private var client: DaemonControlClient?
    @ObservationIgnored private var stateDirectory: URL
    @ObservationIgnored private var clientVersion: String
    /// Escape hatch allowing isolated unit-test instances pointed at a temporary
    /// state directory to exercise real daemon connection paths without touching
    /// the user's live daemon.
    @ObservationIgnored private let allowUnderTests: Bool
    @ObservationIgnored private var panesByDaemonID: [UUID: WeakPaneBox] = [:]
    @ObservationIgnored private var inFlightConnect: InFlightConnect?
    @ObservationIgnored private var controlReconnectTask: Task<Void, Never>?
    @ObservationIgnored private var idleUpgradeTask: Task<Void, Never>?
    @ObservationIgnored private var intentionalDisconnect = false
    /// Prevents repeated upgrade loops against the same daemon PID.
    @ObservationIgnored private var lastUpgradeAttemptedPID: Int32?
    /// Number of `connectWithLaunch` attempts started (used by unit tests to
    /// assert single-flight coalescing across concurrent `ensureConnected` calls).
    @ObservationIgnored private(set) var connectAttemptCount = 0
    /// Stable identifier of this GUI control client for layout broadcast deduplication.
    let clientID = UUID().uuidString

    /// Last layout snapshot fetched from or broadcast by the local daemon.
    private(set) var latestServerLayout: ServerLayoutSnapshot?

    /// True when the connected daemon supports server-authoritative layout (P2-2).
    var supportsServerLayout: Bool {
        isAvailable && (client?.supports(feature: "server-layout") ?? false)
    }

    /// Invoked whenever another client (another window, CLI, remote) mutates
    /// the server-authoritative layout.
    @ObservationIgnored var onServerLayoutChanged: ((ServerLayoutSnapshot) -> Void)?
    /// Invoked when a remote `treemux-helper open` command asks this Mac to open a URL/file.
    @ObservationIgnored var onOpenRequest: ((OpenRequestMessage) -> Void)?
    /// Per-session rate limiting for notifications raised by unattached lazy tabs.
    @ObservationIgnored private var lastUnattachedNotificationAt: [UUID: Date] = [:]

    /// Invoked whenever daemon availability or error state changes so the menu
    /// bar icon can refresh its status badge.
    @ObservationIgnored var onStatusChanged: (() -> Void)?
    /// When `attachPane` registered each session (see `attachReconcileGrace`).
    @ObservationIgnored private var attachedAt: [UUID: Date] = [:]
    /// Sessions whose lost attach client was already reported to their pane.
    @ObservationIgnored private var attachLossReported: Set<UUID> = []

    /// `attach.log` of the daemon: exit reasons of the attach clients.
    var attachLogURL: URL { DaemonPaths.attachLogURL(stateDirectory: stateDirectory) }

    /// Locates the helper for attach launch configurations (tests inject a
    /// stand-in; production resolves the bundled executable).
    @ObservationIgnored var helperPathProvider: () -> String? = { DaemonLauncher.helperExecutablePath() }

    private var isBlockedByTestEnvironment: Bool {
        !allowUnderTests && DaemonLauncher.isRunningUnderTests
    }

    private init() {
        stateDirectory = treemuxStateDirectoryURL()
        clientVersion = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0"
        allowUnderTests = false
    }

    /// Creates an isolated controller for unit tests targeting a temporary
    /// `stateDirectory`. Production code always uses `SessionDaemonController.shared`.
    init(stateDirectory: URL, clientVersion: String = "test", allowUnderTests: Bool = true) {
        self.stateDirectory = stateDirectory
        self.clientVersion = clientVersion
        self.allowUnderTests = allowUnderTests
    }

    // MARK: - Configuration

    func updateConfiguration(_ configuration: Configuration) {
        guard configuration.enabled != self.configuration.enabled else {
            self.configuration = configuration
            return
        }
        self.configuration = configuration
        if !configuration.enabled {
            intentionalDisconnect = true
            controlReconnectTask?.cancel()
            controlReconnectTask = nil
            idleUpgradeTask?.cancel()
            idleUpgradeTask = nil
            inFlightConnect?.task.cancel()
            inFlightConnect = nil
            client?.close()
            client = nil
            isAvailable = false
            serverVersion = nil
            serverPID = nil
            onStatusChanged?()
        } else {
            intentionalDisconnect = false
        }
    }

    // MARK: - Connection

    /// Makes sure a control connection exists, spawning the daemon when the
    /// socket does not answer. Returns false when the daemon is disabled or
    /// could not be brought up (caller falls back to direct spawning).
    /// When the last LIST snapshot was taken; restore decisions rely on it
    /// being fresh, so an established connection older than this re-lists.
    private(set) var lastRefreshAt = Date.distantPast

    /// `launchIfNeeded: false` never starts a daemon; the caller only wants the
    /// sessions of one that is already running.
    ///
    /// Coalesces all concurrent callers onto a single in-flight connection so
    /// launch-time `terminateLeakedDaemonSessions()` (`launchIfNeeded: false`)
    /// and initial `ShellSession.start()` (`launchIfNeeded: true`) can never
    /// race and overwrite `self.client` mid-handshake.
    @discardableResult
    func ensureConnected(launchIfNeeded: Bool = true, refreshIfStale: Bool = true) async -> Bool {
        while true {
            guard configuration.enabled, !isBlockedByTestEnvironment else { return false }
            if let client, client.isConnected {
                if refreshIfStale, Date().timeIntervalSince(lastRefreshAt) > 2 {
                    await refreshSessions()
                }
                return self.client?.isConnected ?? false
            }
            if let existing = inFlightConnect {
                let ok = await existing.task.value
                if ok {
                    if refreshIfStale, Date().timeIntervalSince(lastRefreshAt) > 2 {
                        await refreshSessions()
                    }
                    return self.client?.isConnected ?? false
                }
                // A probe-only connect (`launchIfNeeded: false`) failed because
                // no daemon is running; retry once with launching allowed.
                if launchIfNeeded && !existing.launchIfNeeded {
                    continue
                }
                return false
            }
            let attemptID = UUID()
            let allowLaunch = launchIfNeeded
            let task = Task<Bool, Never> { [weak self] in
                guard let self else { return false }
                defer {
                    if self.inFlightConnect?.id == attemptID {
                        self.inFlightConnect = nil
                    }
                }
                return await self.connectWithLaunch(launchIfNeeded: allowLaunch)
            }
            inFlightConnect = InFlightConnect(id: attemptID, task: task, launchIfNeeded: allowLaunch)
            return await task.value
        }
    }

    /// Starts the daemon if it is not currently running and connects to it.
    @discardableResult
    func startServer() async -> Bool {
        await ensureConnected(launchIfNeeded: true)
    }

    /// Asks the daemon to stop (`STOP { ifIdle }`). When `ifIdle` is false,
    /// the daemon terminates all active sessions and exits immediately.
    @discardableResult
    func stopServer(ifIdle: Bool = false) async -> Bool {
        if client == nil || client?.isConnected != true {
            guard await ensureConnected(launchIfNeeded: false) else {
                isAvailable = false
                serverVersion = nil
                serverPID = nil
                sessions.removeAll()
                unattachedAttention.removeAll()
                let dir = stateDirectory
                return await Task.detached(priority: .userInitiated) {
                    !DaemonLauncher.isDaemonRunning(stateDirectory: dir)
                }.value
            }
        }
        guard let currentClient = client, currentClient.isConnected else { return false }
        let pid = currentClient.serverPID
        var stopped = false
        if currentClient.supports(feature: "stop-if-idle") {
            do {
                let payload = try DaemonMessageCoding.encode(StopMessage(ifIdle: ifIdle))
                _ = try await currentClient.request(
                    DaemonFrame(type: .stop, payload: payload),
                    expecting: .pong,
                    as: PongMessage.self
                )
                stopped = true
            } catch {
                Self.log.error("stopServer(ifIdle: \(ifIdle)) failed: \(self.describe(error))")
                if ifIdle { return false }
            }
        } else if !ifIdle, let pid, pid > 0 {
            stopped = Darwin.kill(pid, SIGTERM) == 0
        }

        if stopped || !ifIdle {
            if !stopped, let pid, pid > 0 {
                _ = Darwin.kill(pid, SIGTERM)
            }
            intentionalDisconnect = true
            controlReconnectTask?.cancel()
            controlReconnectTask = nil
            inFlightConnect?.task.cancel()
            inFlightConnect = nil
            currentClient.close()
            self.client = nil
            isAvailable = false
            serverVersion = nil
            serverPID = nil
            sessions.removeAll()
            unattachedAttention.removeAll()
            onStatusChanged?()
            // Give the daemon a short window to unlink its socket.
            let dir = stateDirectory
            for _ in 0..<20 {
                let running = await Task.detached(priority: .utility) {
                    DaemonLauncher.isDaemonRunning(stateDirectory: dir)
                }.value
                if !running {
                    if !ifIdle {
                        await Task.detached(priority: .utility) {
                            DaemonLauncher.bootoutLaunchAgent(stateDirectory: dir)
                        }.value
                    }
                    return true
                }
                try? await Task.sleep(nanoseconds: 100_000_000)
            }
            if !ifIdle {
                await Task.detached(priority: .utility) {
                    DaemonLauncher.bootoutLaunchAgent(stateDirectory: dir)
                }.value
            }
            return await Task.detached(priority: .utility) {
                !DaemonLauncher.isDaemonRunning(stateDirectory: dir)
            }.value
        }
        return false
    }

    /// Stops the running daemon (if any) and starts a fresh one using the
    /// currently bundled `treemux-helper`.
    @discardableResult
    func restartServer() async -> Bool {
        _ = await stopServer(ifIdle: false)
        return await ensureConnected(launchIfNeeded: true)
    }

    private func connectWithLaunch(launchIfNeeded: Bool) async -> Bool {
        connectAttemptCount += 1
        let socketPath = DaemonPaths.socketURL(stateDirectory: stateDirectory).path
        let client = DaemonControlClient(socketPath: socketPath, clientVersion: clientVersion)
        client.onEvent = { [weak self, weak client] event in
            guard let self, let client, self.client === client else { return }
            self.handleEvent(event)
        }
        client.onDisconnect = { [weak self, weak client] in
            guard let self, let client, self.client === client else { return }
            self.handleControlDisconnect()
        }
        client.onSessions = { [weak self, weak client] sessions in
            guard let self, let client, self.client === client else { return }
            self.lastRefreshAt = Date()
            self.applySessions(sessions)
        }
        client.onLayoutState = { [weak self, weak client] snapshot in
            guard let self, let client, self.client === client else { return }
            self.handleServerLayoutBroadcast(snapshot)
        }
        client.onOpenRequest = { [weak self, weak client] request in
            guard let self, let client, self.client === client else { return }
            self.onOpenRequest?(request)
        }
        self.client?.close()
        self.client = client

        do {
            try await client.connect()
        } catch {
            guard self.client === client, configuration.enabled, !Task.isCancelled else {
                client.close()
                return false
            }
            guard launchIfNeeded else {
                client.close()
                self.client = nil
                return false
            }
            // Not running: stage binary and launch detached off the main actor.
            let dir = stateDirectory
            let idleMinutes = configuration.idleMinutes
            let logMiB = configuration.logMiB
            let version = clientVersion
            let helperOverride = helperPathProvider()
            do {
                try await Task.detached(priority: .userInitiated) {
                    try DaemonLauncher.spawnServer(
                        stateDirectory: dir,
                        idleMinutes: idleMinutes,
                        logMiB: logMiB,
                        clientVersion: version,
                        bundledHelperPath: helperOverride
                    )
                }.value
            } catch {
                client.close()
                if self.client === client {
                    lastError = "Unable to start the session daemon: \(error.localizedDescription)"
                    self.client = nil
                    isAvailable = false
                    onStatusChanged?()
                }
                return false
            }
            guard self.client === client, configuration.enabled, !Task.isCancelled else {
                client.close()
                return false
            }
            // Poll briefly until the freshly spawned daemon binds its socket.
            // Cold starts (staging + first launch) can take longer than 250 ms.
            do {
                try await Self.retryConnect {
                    try await client.connect()
                }
            } catch {
                client.close()
                if self.client === client {
                    lastError = "The session daemon did not answer: \(describe(error))"
                    self.client = nil
                    isAvailable = false
                    onStatusChanged?()
                }
                return false
            }
        }

        guard self.client === client, client.isConnected, configuration.enabled, !Task.isCancelled else {
            client.close()
            if self.client === client {
                self.client = nil
                isAvailable = false
                serverVersion = nil
                serverPID = nil
                onStatusChanged?()
            }
            return false
        }

        intentionalDisconnect = false
        controlReconnectTask?.cancel()
        controlReconnectTask = nil
        lastError = nil
        isAvailable = true
        serverVersion = client.serverVersion
        serverPID = client.serverPID
        onStatusChanged?()
        // Populate the initial LIST snapshot before returning so callers that
        // immediately check `isSessionAlive` see all surviving daemon sessions.
        var listed = await listSessions(using: client)
        guard self.client === client, client.isConnected, configuration.enabled else {
            return false
        }
        if listed == nil {
            listed = await listSessions(using: client)
            guard self.client === client, client.isConnected, configuration.enabled else {
                return false
            }
        }
        scheduleIdleVersionUpgradeIfNeeded()
        return true
    }

    /// Retries `connect` until the newly spawned daemon accepts connections or
    /// the retry budget expires. Protocol mismatches fail immediately.
    static func retryConnect(
        maxAttempts: Int = 60,
        retryIntervalNanoseconds: UInt64 = 50_000_000,
        connect: () async throws -> Void
    ) async throws {
        let attempts = max(1, maxAttempts)
        var lastError: Error = DaemonControlError.closed
        for attempt in 0..<attempts {
            do {
                try await connect()
                return
            } catch {
                if case DaemonControlError.protocolMismatch = error {
                    throw error
                }
                lastError = error
                if attempt + 1 < attempts {
                    try? await Task.sleep(nanoseconds: retryIntervalNanoseconds)
                }
            }
        }
        throw lastError
    }

    func handleControlDisconnect() {
        // The control connection is gone, not the attach clients: the panes keep
        // their terminals, so `attachedSessionIDs` stays as it is. The next
        // successful LIST reconciles it against `attachedClients`.
        isAvailable = false
        serverVersion = nil
        serverPID = nil
        onStatusChanged?()
        Self.log.info("daemon control connection lost")
        guard !intentionalDisconnect, configuration.enabled, !isBlockedByTestEnvironment else { return }
        scheduleControlReconnect()
    }

    /// Reconnects the control channel with exponential backoff when the daemon
    /// is still running (or comes back after a restart). Uses `launchIfNeeded: false`
    /// so an explicit external stop never spawns an unwanted empty daemon.
    private func scheduleControlReconnect() {
        guard controlReconnectTask == nil else { return }
        controlReconnectTask = Task { [weak self] in
            defer { self?.controlReconnectTask = nil }
            let delays = Self.controlReconnectDelays
            for (index, delay) in delays.enumerated() {
                try? await Task.sleep(nanoseconds: UInt64(max(0, delay) * 1_000_000_000))
                guard !Task.isCancelled, let self else { return }
                guard self.configuration.enabled, !self.intentionalDisconnect else { return }
                if self.isAvailable { return }
                Self.log.info("attempting daemon control reconnect (\(index + 1)/\(delays.count))")
                let connected = await self.ensureConnected(launchIfNeeded: false, refreshIfStale: true)
                if connected { return }
            }
        }
    }

    /// Called after macOS wakes from sleep or network connectivity recovers.
    /// Immediately re-establishes the control link if dropped and sends `WAKE`
    /// so the daemon probes or reconnects SSH relays without waiting for SSH keepalive.
    func handleWakeOrNetworkRecovery(reason: String) {
        guard configuration.enabled, !isBlockedByTestEnvironment else { return }
        controlReconnectTask?.cancel()
        controlReconnectTask = nil
        Task { [weak self] in
            guard let self else { return }
            let connected = await self.ensureConnected(launchIfNeeded: false, refreshIfStale: true)
            guard connected, let client = self.client, client.isConnected else { return }
            guard client.supports(feature: "wake-reconnect") else { return }
            Self.log.info("sending WAKE to session daemon (\(reason))")
            let payload = (try? DaemonMessageCoding.encode(WakeMessage())) ?? Data()
            client.send(DaemonFrame(type: .wake, payload: payload))
        }
    }

    /// Seamlessly upgrades an outdated daemon when it has zero active sessions,
    /// zero attached panes, and zero undo-close held sessions. Uses atomic
    /// `STOP { ifIdle: true }` on the server so an active session is never killed.
    private func scheduleIdleVersionUpgradeIfNeeded() {
        guard !DaemonLauncher.isRunningUnderTests else { return }
        guard idleUpgradeTask == nil else { return }
        let shouldUpgrade = IdleVersionUpgradePolicy.shouldAutoUpgrade(
            isAvailable: isAvailable,
            isVersionMismatch: isVersionMismatch,
            aliveSessionCount: aliveSessionCount,
            attachedSessionCount: attachedSessionIDs.count,
            heldClosedSessionCount: ClosedPaneHistory.shared.entries.count,
            lastAttemptedPID: lastUpgradeAttemptedPID,
            serverPID: serverPID
        )
        guard shouldUpgrade, let pid = serverPID else { return }
        lastUpgradeAttemptedPID = pid
        let oldVersion = serverVersion ?? "unknown"
        let newVersion = bundledVersion
        Self.log.info("auto-upgrading idle daemon pid \(pid) from \(oldVersion) to \(newVersion)")
        idleUpgradeTask = Task { [weak self] in
            defer { self?.idleUpgradeTask = nil }
            guard let self else { return }
            let stopped = await self.stopServer(ifIdle: true)
            guard stopped else {
                Self.log.info("skipped idle daemon upgrade: server became busy")
                return
            }
            _ = await self.ensureConnected(launchIfNeeded: true)
        }
    }

    private func describe(_ error: Error) -> String {
        if let control = error as? DaemonControlError {
            switch control {
            case .closed: return "connection closed"
            case .timeout: return "timed out"
            case .serverError(_, let message): return message
            case .protocolMismatch(let server, let client): return "protocol mismatch (server \(server), app \(client))"
            case .unexpectedFrame(let type): return "unexpected frame \(type)"
            case .notConnected: return "not connected"
            }
        }
        return error.localizedDescription
    }

    // MARK: - Session lifecycle

    /// Creates a session on the daemon and returns its ID.
    func spawn(
        backend: DaemonSpawnBackend,
        binding: DaemonSessionBinding?,
        rows: Int,
        cols: Int,
        sessionID: UUID? = nil,
        replacesSessionID: UUID? = nil
    ) async throws -> UUID {
        guard let client, client.isConnected else { throw DaemonControlError.notConnected }
        let message = SpawnMessage(
            sessionID: sessionID,
            backend: backend,
            binding: binding,
            rows: UInt16(clamping: max(rows, 2)),
            cols: UInt16(clamping: max(cols, 2)),
            replacesSessionID: replacesSessionID
        )
        let spawned: SpawnedMessage = try await client.request(
            DaemonFrame(type: .spawn, payload: try DaemonMessageCoding.encode(message)),
            expecting: .spawned,
            as: SpawnedMessage.self
        )
        return spawned.sessionID
    }

    /// Re-creates a dead session from its trust-evaluated resume command
    /// (`pi --session <uuid>`, …) instead of the plain backend, so an agent
    /// conversation survives a daemon or machine restart.
    func spawnResume(
        _ resume: DaemonResumeRecord,
        environment: [String: String],
        binding: DaemonSessionBinding?,
        rows: Int,
        cols: Int,
        replacesSessionID: UUID? = nil
    ) async throws -> UUID {
        guard let executable = resume.argv.first else { throw DaemonControlError.notConnected }
        let program = resume.app ?? URL(fileURLWithPath: executable).lastPathComponent
        let backend = DaemonSpawnBackend(
            executable: executable,
            arguments: Array(resume.argv.dropFirst()),
            environment: environment,
            workingDirectory: resume.workingDirectory,
            displayName: program
        )
        return try await spawn(
            backend: backend,
            binding: binding,
            rows: rows,
            cols: cols,
            replacesSessionID: replacesSessionID
        )
    }

    /// Terminates a session. Re-establishes the control connection first so a
    /// dropped connection can never turn "close pane" into an orphan; the
    /// daemon is the only one who can kill, so an unreachable daemon means the
    /// session is already gone.
    func kill(_ sessionID: UUID) async {
        guard await ensureConnected() else {
            Self.log.error("kill(\(sessionID)): daemon unavailable")
            return
        }
        guard let client, client.isConnected else {
            Self.log.error("kill(\(sessionID)): not connected after ensureConnected")
            return
        }
        do {
            _ = try await client.request(
                DaemonFrame(type: .kill, payload: try DaemonMessageCoding.encode(KillMessage(sessionID: sessionID))),
                expecting: .pong,
                as: PongMessage.self
            )
        } catch {
            // `unknown_session` is the common benign case (already exited).
            if let control = error as? DaemonControlError, case .serverError(let code, _) = control, code == "unknown_session" {
                return
            }
            Self.log.error("kill(\(sessionID)) failed: \(self.describe(error))")
        }
    }

    /// Detach a pane from its daemon session without killing it (the attach
    /// client exits when the surface is destroyed; this only updates our
    /// bookkeeping and asks the daemon for a fresh summary).
    func detachPane(_ sessionID: UUID) {
        panesByDaemonID.removeValue(forKey: sessionID)
        attachedSessionIDs.remove(sessionID)
        attachedAt.removeValue(forKey: sessionID)
        attachLossReported.remove(sessionID)
    }

    /// Registers a pane as attached to `sessionID` so events can be routed.
    func attachPane(_ session: ShellSession, to sessionID: UUID) {
        panesByDaemonID[sessionID] = WeakPaneBox(session)
        attachedSessionIDs.insert(sessionID)
        attachedAt[sessionID] = Date()
        attachLossReported.remove(sessionID)
        unattachedAttention.removeValue(forKey: sessionID)
    }

    /// Whether the daemon reports the session as alive (attach is possible).
    func isSessionAlive(_ sessionID: UUID) -> Bool {
        sessions[sessionID]?.alive ?? false
    }

    /// What the daemon says about a session (see `sessionLiveness(_:)`).
    enum SessionLiveness: Equatable {
        /// Listed and alive.
        case alive
        /// Listed as dead, or not listed at all.
        case exited
        /// The daemon could not be reached; only the last snapshot is known.
        case unknown
    }

    /// Test seam for `sessionLiveness(_:)`; nil in production.
    @ObservationIgnored var sessionLivenessProvider: ((UUID) async -> SessionLiveness)?

    /// Re-lists the daemon's sessions and reports whether `sessionID` is
    /// alive. `.unknown` when the daemon cannot be reached (the daemon owns
    /// the PTY, so this normally means the session is gone as well).
    func sessionLiveness(_ sessionID: UUID) async -> SessionLiveness {
        if let sessionLivenessProvider { return await sessionLivenessProvider(sessionID) }
        guard await ensureConnected(refreshIfStale: false) else { return .unknown }
        guard let list = await listSessions() else { return .unknown }
        return list.first(where: { $0.sessionID == sessionID })?.alive == true ? .alive : .exited
    }

    /// The leaked subset of `list`: alive, GUI-bound, older than this launch,
    /// referenced by no snapshot and attached to no pane of this GUI.
    static func leakedSessions(
        in list: [SessionSummary],
        referenced: Set<UUID>,
        attached: Set<UUID>,
        launchedAt: Date
    ) -> [SessionSummary] {
        list.filter { summary in
            summary.alive
                && summary.binding != nil
                && summary.createdAt < launchedAt
                && !referenced.contains(summary.sessionID)
                && !attached.contains(summary.sessionID)
        }
    }

    /// Terminates alive, GUI-bound daemon sessions that neither local pane
    /// snapshots nor the server-authoritative layout reference, were created
    /// before this GUI launched and are not attached to a pane of this GUI.
    func terminateLeakedSessions(referenced: Set<UUID>) async {
        guard await ensureConnected(launchIfNeeded: false, refreshIfStale: false) else { return }
        guard let list = await listSessions() else { return }
        var effectiveReferenced = referenced
        if supportsServerLayout, let serverLayout = await fetchServerLayout() {
            effectiveReferenced.formUnion(serverLayout.referencedSessionIDs)
        }
        let leaked = Self.leakedSessions(in: list, referenced: effectiveReferenced, attached: attachedSessionIDs, launchedAt: Self.launchedAt)
        guard !leaked.isEmpty else { return }
        Self.log.info("terminating \(leaked.count) leaked daemon session(s): \(leaked.map { $0.sessionID.uuidString }.joined(separator: ", "))")
        for summary in leaked {
            await kill(summary.sessionID)
        }
    }

    // MARK: - Server Layout Single Source of Truth (P2-2)

    /// Fetches the authoritative layout snapshot from the daemon.
    @discardableResult
    func fetchServerLayout() async -> ServerLayoutSnapshot? {
        guard let client, client.isConnected, client.supports(feature: "server-layout") else { return nil }
        do {
            let snapshot: ServerLayoutSnapshot = try await client.request(
                DaemonFrame(type: .layoutGet, payload: try DaemonMessageCoding.encode(LayoutGetMessage())),
                expecting: .layoutState,
                as: ServerLayoutSnapshot.self
            )
            latestServerLayout = snapshot
            return snapshot
        } catch {
            return nil
        }
    }

    /// Pushes a full layout snapshot to the server (fire-and-forget safe for debounced saves).
    func pushServerLayout(_ snapshot: ServerLayoutSnapshot) {
        guard let client, client.isConnected, client.supports(feature: "server-layout") else { return }
        let message = LayoutMutateMessage(
            clientID: clientID,
            expectedRevision: nil,
            mutation: .replaceSnapshot(snapshot)
        )
        guard let payload = try? DaemonMessageCoding.encode(message) else { return }
        client.send(DaemonFrame(type: .layoutMutate, payload: payload))
    }

    /// Applies an atomic layout mutation on the server and returns the resulting snapshot.
    @discardableResult
    func mutateServerLayout(
        _ mutation: ServerLayoutMutation,
        expectedRevision: UInt64? = nil
    ) async -> ServerLayoutSnapshot? {
        guard let client, client.isConnected, client.supports(feature: "server-layout") else { return nil }
        do {
            let msg = LayoutMutateMessage(clientID: clientID, expectedRevision: expectedRevision, mutation: mutation)
            let snapshot: ServerLayoutSnapshot = try await client.request(
                DaemonFrame(type: .layoutMutate, payload: try DaemonMessageCoding.encode(msg)),
                expecting: .layoutState,
                as: ServerLayoutSnapshot.self
            )
            latestServerLayout = snapshot
            return snapshot
        } catch {
            return nil
        }
    }

    /// Captures plain text directly from the daemon's headless VT emulator.
    func captureScreen(sessionID: UUID, includeScrollback: Bool = false, maxLines: Int? = nil) async -> CapturedMessage? {
        guard let client, client.isConnected, client.supports(feature: "vt-capture") else { return nil }
        do {
            let msg = CaptureMessage(sessionID: sessionID, includeScrollback: includeScrollback, maxLines: maxLines)
            return try await client.request(
                DaemonFrame(type: .capture, payload: try DaemonMessageCoding.encode(msg)),
                expecting: .captured,
                as: CapturedMessage.self
            )
        } catch {
            return nil
        }
    }

    private func handleServerLayoutBroadcast(_ snapshot: ServerLayoutSnapshot) {
        if let current = latestServerLayout, snapshot.revision <= current.revision {
            return
        }
        latestServerLayout = snapshot
        guard snapshot.updatedByClientID != clientID else { return }
        onServerLayoutChanged?(snapshot)
    }

    @discardableResult
    func refreshSessions() async -> [SessionSummary] {
        await listSessions() ?? []
    }

    /// Nil when the daemon is not connected or did not answer.
    private func listSessions(using overrideClient: DaemonControlClient? = nil) async -> [SessionSummary]? {
        let activeClient = overrideClient ?? client
        guard let activeClient, activeClient.isConnected else { return nil }
        do {
            let list: SessionsMessage = try await activeClient.request(
                DaemonFrame(type: .list, payload: try DaemonMessageCoding.encode(ListMessage())),
                expecting: .sessions,
                as: SessionsMessage.self
            )
            guard self.client === activeClient else { return nil }
            lastRefreshAt = Date()
            applySessions(list.sessions)
            return list.sessions
        } catch {
            return nil
        }
    }

    /// Synchronously writes a KILL frame for every attached live session. Used
    /// on the quit path where an async round-trip may not complete before the
    /// process exits; the frames reach the daemon's socket buffer immediately.
    func killAllAttachedSync() {
        killSync(Array(attachedSessionIDs))
    }

    /// Synchronous fire-and-forget KILL for the given sessions (see
    /// `killAllAttachedSync()`); used for sessions no pane attached any more.
    func killSync(_ sessionIDs: [UUID]) {
        for sessionID in sessionIDs {
            client?.send(DaemonFrame(type: .kill, payload: (try? DaemonMessageCoding.encode(KillMessage(sessionID: sessionID))) ?? Data()))
        }
    }

    /// Quit path, fire-and-forget like `killAllAttachedSync()`: asks the daemon
    /// to exit if nothing is using it (no alive session, no other control
    /// client), so quitting with nothing left running never leaves a server
    /// behind. A daemon that still has work on its hands simply keeps running
    /// and the sessions come back on the next launch. Daemons too old for the
    /// `STOP` frame (no `stop-if-idle` feature) fall back to their idle timer.
    func stopIfIdleSync() {
        guard let client, client.isConnected, client.supports(feature: "stop-if-idle") else { return }
        let payload = (try? DaemonMessageCoding.encode(StopMessage(ifIdle: true))) ?? Data()
        client.send(DaemonFrame(type: .stop, payload: payload))
    }

    /// Applies configuration from settings (called by the store on change).
    func applySettings(_ settings: SessionSettings) {
        updateConfiguration(Configuration(
            enabled: settings.keepSessionsAlive,
            idleMinutes: settings.daemonIdleMinutes,
            logMiB: settings.replayLogMiB
        ))
    }

    func applySessions(_ list: [SessionSummary]) {
        let next = Dictionary(list.map { ($0.sessionID, $0) }, uniquingKeysWith: { _, new in new })
        if next != sessions {
            sessions = next
        }
        if !unattachedAttention.isEmpty {
            let filtered = unattachedAttention.filter { sessionID, _ in
                sessions[sessionID]?.alive == true && panesByDaemonID[sessionID]?.session == nil
            }
            if filtered != unattachedAttention {
                unattachedAttention = filtered
            }
        }
        reconcileAttachedSessions()
        scheduleIdleVersionUpgradeIfNeeded()
    }

    /// Self-healing: a pane believes it is attached, the daemon says nobody is
    /// (the attach client died without libghostty noticing, or the surface was
    /// torn down behind our back). Hand the pane over to its re-attach path.
    private func reconcileAttachedSessions() {
        let now = Date()
        for sessionID in attachedSessionIDs {
            guard let since = attachedAt[sessionID], now.timeIntervalSince(since) >= Self.attachReconcileGrace,
                  let summary = sessions[sessionID], summary.alive, summary.attachedClients == 0,
                  !attachLossReported.contains(sessionID),
                  let pane = panesByDaemonID[sessionID]?.session,
                  !pane.isSurfaceSuspended else { continue }
            attachLossReported.insert(sessionID)
            Self.log.info("attach client of session \(sessionID) is gone while the session is alive; re-attaching pane \(pane.id)")
            pane.daemonAttachLost()
        }
    }

    /// Publishes title / cwd learned by libghostty so LIST and the sidebar
    /// group stay accurate while the GUI is attached.
    func publishMeta(sessionID: UUID, title: String?, workingDirectory: String?) {
        let payload = (try? DaemonMessageCoding.encode(
            MetaMessage(sessionID: sessionID, title: title, workingDirectory: workingDirectory)
        )) ?? Data()
        client?.send(DaemonFrame(type: .meta, payload: payload))
    }

    // MARK: - Launch configuration for attach clients

    /// Launch configuration that makes libghostty run `treemux-helper attach <id>`
    /// inside PTY #1. The daemon owns PTY #2; libghostty only renders.
    func attachLaunchConfiguration(
        sessionID: UUID,
        socketPath: String? = nil,
        baseEnvironment: [String: String],
        workingDirectory: String
    ) -> TerminalLaunchConfiguration? {
        guard let helper = helperPathProvider() else { return nil }
        var args = [DaemonLauncher.attachArgument, sessionID.uuidString]
        if let socketPath, !socketPath.isEmpty {
            args += ["--socket", socketPath]
        } else {
            // The helper must resolve the same state directory as the GUI
            // (debug builds use ~/.treemux-debug), so pass it explicitly.
            args += ["--state-dir", stateDirectory.path]
        }
        return TerminalLaunchConfiguration(
            workingDirectory: workingDirectory,
            environment: DaemonLauncher.helperEnvironment(baseEnvironment),
            command: TerminalCommandDefinition(
                executablePath: helper,
                arguments: args,
                displayName: "attach"
            ),
            backendConfiguration: .localShell(LocalShellConfig(shellPath: helper, arguments: []))
        )
    }

    // MARK: - Events

    func handleEvent(_ event: DaemonEventMessage) {
        guard let sessionID = event.sessionID else { return }
        let attachedPane = panesByDaemonID[sessionID]?.session
        if let attachedPane {
            attachedPane.applyDaemonEvent(event)
        }
        // Keep summaries in sync for sidebar indicators (alive / programStatus).
        // Only write back when summary fields actually changed to avoid spurious
        // `@Observable` invalidations on bell / notify / foreground / prompt events.
        if var summary = sessions[sessionID] {
            var changed = false
            switch event.type {
            case .exited:
                if summary.alive || summary.exitCode != event.exitCode {
                    summary.alive = false
                    summary.exitCode = event.exitCode
                    changed = true
                }
                unattachedAttention.removeValue(forKey: sessionID)
            case .programStatus:
                let previousState = summary.programStatus?.records.first(where: { $0.id.isEmpty })?.state
                if summary.programStatus != event.programStatus {
                    summary.programStatus = event.programStatus
                    changed = true
                }
                let rootRecord = event.programStatus?.records.first(where: { $0.id.isEmpty })
                let rootState = rootRecord?.state
                if rootState == nil || rootState == .working || rootState == .idle {
                    unattachedAttention.removeValue(forKey: sessionID)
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
                sessions[sessionID] = summary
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

    /// Delivers a macOS desktop notification for an unattached lazy tab whose
    /// daemon session raised an attention event while the GUI is running.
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
        let threadID = summary.binding?.workspaceID.uuidString ?? "treemux.background"
        UserNotificationService.shared.post(
            identifier: "treemux.unattached.\(sessionID.uuidString)",
            payload: UserNotificationService.Payload(
                title: title,
                body: body,
                threadIdentifier: threadID,
                userInfo: userInfo,
                sound: true
            )
        )
    }
}

/// Pure policy deciding whether an outdated daemon should be automatically
/// restarted onto the newly bundled version. Only triggers when zero active
/// sessions, zero attached panes, and zero undo-close sessions exist, and
/// at most once per running daemon PID.
enum IdleVersionUpgradePolicy {
    static func shouldAutoUpgrade(
        isAvailable: Bool,
        isVersionMismatch: Bool,
        aliveSessionCount: Int,
        attachedSessionCount: Int,
        heldClosedSessionCount: Int,
        lastAttemptedPID: Int32?,
        serverPID: Int32?
    ) -> Bool {
        guard isAvailable, isVersionMismatch else { return false }
        guard aliveSessionCount == 0, attachedSessionCount == 0, heldClosedSessionCount == 0 else { return false }
        guard let pid = serverPID, pid > 0 else { return false }
        return lastAttemptedPID != pid
    }
}

/// Weak box so the controller never keeps a closed pane's session alive.
@MainActor
private final class WeakPaneBox {
    weak var session: ShellSession?
    init(_ session: ShellSession) { self.session = session }
}
