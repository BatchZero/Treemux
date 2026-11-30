//
//  SessionDaemonController.swift
//  Treemux
//

import Darwin
import Foundation
import Observation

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
    /// Last known daemon sessions (alive or recently exited), by session ID.
    private(set) var sessions: [UUID: SessionSummary] = [:]
    /// Daemon-managed sessions currently attached to a live pane.
    private(set) var attachedSessionIDs: Set<UUID> = []
    /// Alive sessions not attached to any pane — the "Background sessions" group.
    private(set) var backgroundSessions: [SessionSummary] = []

    var onBackgroundSessionsChanged: (() -> Void)?
    var onAvailabilityChanged: (() -> Void)?

    @ObservationIgnored private var client: DaemonControlClient?
    @ObservationIgnored private var stateDirectory: URL
    @ObservationIgnored private var clientVersion: String
    @ObservationIgnored private var panesByDaemonID: [UUID: WeakPaneBox] = [:]
    @ObservationIgnored private var connectTask: Task<Bool, Never>?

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
            onAvailabilityChanged?()
        }
    }

    // MARK: - Connection

    /// Makes sure a control connection exists, spawning the daemon when the
    /// socket does not answer. Returns false when the daemon is disabled or
    /// could not be brought up (caller falls back to direct spawning).
    @discardableResult
    func ensureConnected() async -> Bool {
        guard configuration.enabled else { return false }
        if let client, client.isConnected { return true }
        if let connectTask { return await connectTask.value }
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
        return await ensureConnected()
    }

    private func connectWithLaunch() async -> Bool {
        let socketPath = DaemonPaths.socketURL(stateDirectory: stateDirectory).path
        let client = DaemonControlClient(socketPath: socketPath, clientVersion: clientVersion)
        client.onEvent = { [weak self] event in self?.handleEvent(event) }
        client.onDisconnect = { [weak self] in self?.handleDisconnect() }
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
            // The daemon needs a moment to bind its socket.
            try? await Task.sleep(nanoseconds: 250_000_000)
            do {
                try await client.connect()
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
        onAvailabilityChanged?()
        await refreshSessions()
        return true
    }

    private func handleDisconnect() {
        isAvailable = false
        attachedSessionIDs.removeAll()
        recomputeBackgroundSessions()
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
        cols: Int
    ) async throws -> UUID {
        guard let client, client.isConnected else { throw DaemonControlError.notConnected }
        let message = SpawnMessage(
            sessionID: nil,
            backend: backend,
            binding: binding,
            rows: UInt16(clamping: max(rows, 2)),
            cols: UInt16(clamping: max(cols, 2))
        )
        let spawned: SpawnedMessage = try await client.request(
            DaemonFrame(type: .spawn, payload: try DaemonMessageCoding.encode(message)),
            as: SpawnedMessage.self
        )
        return spawned.sessionID
    }

    func kill(_ sessionID: UUID) async {
        guard let client, client.isConnected else { return }
        _ = try? await client.request(
            DaemonFrame(type: .kill, payload: try DaemonMessageCoding.encode(KillMessage(sessionID: sessionID))),
            as: PongMessage.self
        )
    }

    /// Detach a pane from its daemon session without killing it (the attach
    /// client exits when the surface is destroyed; this only updates our
    /// bookkeeping and asks the daemon for a fresh summary).
    func detachPane(_ sessionID: UUID) {
        panesByDaemonID.removeValue(forKey: sessionID)
        attachedSessionIDs.remove(sessionID)
        recomputeBackgroundSessions()
    }

    /// Registers a pane as attached to `sessionID` so events can be routed.
    func attachPane(_ session: ShellSession, to sessionID: UUID) {
        panesByDaemonID[sessionID] = WeakPaneBox(session)
        attachedSessionIDs.insert(sessionID)
        recomputeBackgroundSessions()
    }

    func isSessionKnown(_ sessionID: UUID) -> Bool {
        sessions[sessionID] != nil
    }

    /// Whether the daemon reports the session as alive (attach is possible).
    func isSessionAlive(_ sessionID: UUID) -> Bool {
        sessions[sessionID]?.alive ?? false
    }

    func binding(for sessionID: UUID) -> DaemonSessionBinding? {
        sessions[sessionID]?.binding
    }

    @discardableResult
    func refreshSessions() async -> [SessionSummary] {
        guard let client, client.isConnected else { return [] }
        do {
            let list: SessionsMessage = try await client.request(
                DaemonFrame(type: .list, payload: try DaemonMessageCoding.encode(ListMessage())),
                as: SessionsMessage.self
            )
            applySessions(list.sessions)
            return list.sessions
        } catch {
            return []
        }
    }

    func applySessions(_ list: [SessionSummary]) {
        sessions = Dictionary(list.map { ($0.sessionID, $0) }, uniquingKeysWith: { _, new in new })
        recomputeBackgroundSessions()
    }

    func updateSummary(_ summary: SessionSummary) {
        sessions[summary.sessionID] = summary
        recomputeBackgroundSessions()
    }

    /// Publishes title / cwd learned by libghostty so LIST and the sidebar
    /// group stay accurate while the GUI is attached.
    func publishMeta(sessionID: UUID, title: String?, workingDirectory: String?) {
        client?.send(DaemonFrame(type: .meta, payload: try DaemonMessageCoding.encode(
            MetaMessage(sessionID: sessionID, title: title, workingDirectory: workingDirectory)
        )))
    }

    private func recomputeBackgroundSessions() {
        let next = sessions.values
            .filter { $0.alive && !attachedSessionIDs.contains($0.sessionID) }
            .sorted { $0.lastActivityAt > $1.lastActivityAt }
        guard next.map(\.sessionID) != backgroundSessions.map(\.sessionID) else { return }
        backgroundSessions = next
        onBackgroundSessionsChanged?()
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
        guard let helper = DaemonLauncher.helperExecutablePath() else { return nil }
        return TerminalLaunchConfiguration(
            workingDirectory: workingDirectory,
            environment: baseEnvironment,
            command: TerminalCommandDefinition(
                executablePath: helper,
                arguments: [DaemonLauncher.attachArgument, sessionID.uuidString],
                displayName: "attach"
            ),
            backendConfiguration: .localShell(LocalShellConfig(shellPath: helper, arguments: []))
        )
    }

    // MARK: - Events

    private func handleEvent(_ event: DaemonEventMessage) {
        if let pane = panesByDaemonID[event.sessionID]?.session {
            pane.applyDaemonEvent(event)
        }
        // Keep summaries in sync for the sidebar group (title / alive flags).
        if var summary = sessions[event.sessionID] {
            switch event.type {
            case .exited:
                summary.alive = false
                summary.exitCode = event.exitCode
            case .programStatus:
                summary.programStatus = event.programStatus
            default:
                break
            }
            sessions[event.sessionID] = summary
            recomputeBackgroundSessions()
        }
    }
}

/// Weak box so the controller never keeps a closed pane's session alive.
@MainActor
private final class WeakPaneBox {
    weak var session: ShellSession?
    init(_ session: ShellSession) { self.session = session }
}
