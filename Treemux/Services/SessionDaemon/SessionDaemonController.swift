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

    var onAvailabilityChanged: (() -> Void)?

    @ObservationIgnored private var client: DaemonControlClient?
    @ObservationIgnored private var stateDirectory: URL
    @ObservationIgnored private var clientVersion: String
    @ObservationIgnored private var panesByDaemonID: [UUID: WeakPaneBox] = [:]
    @ObservationIgnored private var connectTask: Task<Bool, Never>?
    /// When `attachPane` registered each session (see `attachReconcileGrace`).
    @ObservationIgnored private var attachedAt: [UUID: Date] = [:]
    /// Sessions whose lost attach client was already reported to their pane.
    @ObservationIgnored private var attachLossReported: Set<UUID> = []

    /// `attach.log` of the daemon: exit reasons of the attach clients.
    var attachLogURL: URL { DaemonPaths.attachLogURL(stateDirectory: stateDirectory) }

    /// Locates the helper for attach launch configurations (tests inject a
    /// stand-in; production resolves the bundled executable).
    @ObservationIgnored var helperPathProvider: () -> String? = { DaemonLauncher.helperExecutablePath() }

    private init() {
        stateDirectory = treemuxStateDirectoryURL()
        clientVersion = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0"
    }

    // MARK: - Configuration

    func updateConfiguration(_ configuration: Configuration) {
        guard configuration.enabled != self.configuration.enabled else {
            self.configuration = configuration
            return
        }
        self.configuration = configuration
        if !configuration.enabled {
            connectTask?.cancel()
            client?.close()
            client = nil
            isAvailable = false
            serverVersion = nil
            serverPID = nil
            onAvailabilityChanged?()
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
    @discardableResult
    func ensureConnected(launchIfNeeded: Bool = true) async -> Bool {
        guard configuration.enabled, !DaemonLauncher.isRunningUnderTests else { return false }
        if let client, client.isConnected {
            if Date().timeIntervalSince(lastRefreshAt) > 2 {
                await refreshSessions()
            }
            return true
        }
        if let connectTask { return await connectTask.value }
        if !launchIfNeeded, !DaemonLauncher.isDaemonRunning(stateDirectory: stateDirectory) { return false }
        let task = Task<Bool, Never> { [weak self] in
            guard let self else { return false }
            return await self.connectWithLaunch()
        }
        connectTask = task
        let result = await task.value
        connectTask = nil
        return result
    }

    func reconnect() async -> Bool {
        client?.close()
        client = nil
        isAvailable = false
        serverVersion = nil
        serverPID = nil
        return await ensureConnected()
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
                onAvailabilityChanged?()
                return !DaemonLauncher.isDaemonRunning(stateDirectory: stateDirectory)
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
            currentClient.close()
            self.client = nil
            isAvailable = false
            serverVersion = nil
            serverPID = nil
            sessions.removeAll()
            unattachedAttention.removeAll()
            onAvailabilityChanged?()
            // Give the daemon a short window to unlink its socket.
            for _ in 0..<20 {
                if !DaemonLauncher.isDaemonRunning(stateDirectory: stateDirectory) {
                    return true
                }
                try? await Task.sleep(nanoseconds: 100_000_000)
            }
            return !DaemonLauncher.isDaemonRunning(stateDirectory: stateDirectory)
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

    private func connectWithLaunch() async -> Bool {
        let socketPath = DaemonPaths.socketURL(stateDirectory: stateDirectory).path
        let client = DaemonControlClient(socketPath: socketPath, clientVersion: clientVersion)
        client.onEvent = { [weak self] event in self?.handleEvent(event) }
        client.onDisconnect = { [weak self] in self?.handleControlDisconnect() }
        client.onSessions = { [weak self] sessions in
            self?.lastRefreshAt = Date()
            self?.applySessions(sessions)
        }
        self.client = client

        do {
            try await client.connect()
        } catch {
            // Not running: launch it detached and retry once.
            do {
                try DaemonLauncher.spawnServer(
                    stateDirectory: stateDirectory,
                    idleMinutes: configuration.idleMinutes,
                    logMiB: configuration.logMiB,
                    clientVersion: clientVersion
                )
            } catch {
                lastError = "Unable to start the session daemon: \(error.localizedDescription)"
                client.close()
                self.client = nil
                isAvailable = false
                onAvailabilityChanged?()
                return false
            }
            // Poll briefly until the freshly spawned daemon binds its socket.
            // Cold starts (staging + first launch) can take longer than 250 ms.
            do {
                try await Self.retryConnect {
                    try await client.connect()
                }
            } catch {
                lastError = "The session daemon did not answer: \(describe(error))"
                client.close()
                self.client = nil
                isAvailable = false
                onAvailabilityChanged?()
                return false
            }
        }
        lastError = nil
        isAvailable = true
        serverVersion = client.serverVersion
        serverPID = client.serverPID
        onAvailabilityChanged?()
        await refreshSessions()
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
        Self.log.info("daemon control connection lost")
        onAvailabilityChanged?()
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
        fallbackDisplayName: String,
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
        _ = fallbackDisplayName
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

    func isSessionKnown(_ sessionID: UUID) -> Bool {
        sessions[sessionID] != nil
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
        guard await ensureConnected() else { return .unknown }
        guard let list = await listSessions() else { return .unknown }
        return list.first(where: { $0.sessionID == sessionID })?.alive == true ? .alive : .exited
    }

    func binding(for sessionID: UUID) -> DaemonSessionBinding? {
        sessions[sessionID]?.binding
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

    /// Terminates alive, GUI-bound daemon sessions that no pane snapshot
    /// references (`referenced`), were created before this GUI launched and
    /// are not attached to a pane of this GUI either. Such sessions are the
    /// residue of a crash or a lost KILL and would otherwise be invisible and
    /// immortal. Does nothing when no daemon is running.
    func terminateLeakedSessions(referenced: Set<UUID>) async {
        guard await ensureConnected(launchIfNeeded: false) else { return }
        guard let list = await listSessions() else { return }
        let leaked = Self.leakedSessions(in: list, referenced: referenced, attached: attachedSessionIDs, launchedAt: Self.launchedAt)
        guard !leaked.isEmpty else { return }
        Self.log.info("terminating \(leaked.count) leaked daemon session(s): \(leaked.map { $0.sessionID.uuidString }.joined(separator: ", "))")
        for summary in leaked {
            await kill(summary.sessionID)
        }
    }

    @discardableResult
    func refreshSessions() async -> [SessionSummary] {
        await listSessions() ?? []
    }

    /// Nil when the daemon is not connected or did not answer.
    private func listSessions() async -> [SessionSummary]? {
        guard let client, client.isConnected else { return nil }
        do {
            let list: SessionsMessage = try await client.request(
                DaemonFrame(type: .list, payload: try DaemonMessageCoding.encode(ListMessage())),
                expecting: .sessions,
                as: SessionsMessage.self
            )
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
        sessions = Dictionary(list.map { ($0.sessionID, $0) }, uniquingKeysWith: { _, new in new })
        if !unattachedAttention.isEmpty {
            unattachedAttention = unattachedAttention.filter { sessionID, _ in
                sessions[sessionID]?.alive == true && panesByDaemonID[sessionID]?.session == nil
            }
        }
        reconcileAttachedSessions()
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
                  let pane = panesByDaemonID[sessionID]?.session else { continue }
            attachLossReported.insert(sessionID)
            Self.log.info("attach client of session \(sessionID) is gone while the session is alive; re-attaching pane \(pane.id)")
            pane.daemonAttachLost()
        }
    }

    func updateSummary(_ summary: SessionSummary) {
        sessions[summary.sessionID] = summary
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

    /// Whether `launch` is an attach-client command (daemon-managed pane).
    static func isAttachLaunch(_ launch: TerminalLaunchConfiguration) -> Bool {
        launch.command.arguments.first == DaemonLauncher.attachArgument
    }

    /// Launch configuration that makes libghostty run `treemux-helper attach <id>`
    /// inside PTY #1. The daemon owns PTY #2; libghostty only renders.
    func attachLaunchConfiguration(
        sessionID: UUID,
        baseEnvironment: [String: String],
        workingDirectory: String
    ) -> TerminalLaunchConfiguration? {
        guard let helper = helperPathProvider() else { return nil }
        return TerminalLaunchConfiguration(
            workingDirectory: workingDirectory,
            environment: DaemonLauncher.helperEnvironment(baseEnvironment),
            command: TerminalCommandDefinition(
                executablePath: helper,
                // The helper must resolve the same state directory as the GUI
                // (debug builds use ~/.treemux-debug), so pass it explicitly.
                arguments: [DaemonLauncher.attachArgument, sessionID.uuidString, "--state-dir", stateDirectory.path],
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
                if summary.programStatus != event.programStatus {
                    summary.programStatus = event.programStatus
                    changed = true
                }
                let rootState = event.programStatus?.records.first(where: { $0.id.isEmpty })?.state
                if rootState == nil || rootState == .working || rootState == .idle {
                    unattachedAttention.removeValue(forKey: sessionID)
                }
            case .notify where attachedPane == nil && summary.alive:
                let kind = SessionActivityState.classifyNotificationAttentionKind(
                    title: event.title ?? "",
                    body: event.body
                )
                recordUnattachedAttention(kind, for: sessionID)
            case .bell where attachedPane == nil && summary.alive:
                recordUnattachedAttention(.done, for: sessionID)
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
    }
}

/// Weak box so the controller never keeps a closed pane's session alive.
@MainActor
private final class WeakPaneBox {
    weak var session: ShellSession?
    init(_ session: ShellSession) { self.session = session }
}
