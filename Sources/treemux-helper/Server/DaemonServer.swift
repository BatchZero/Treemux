//
//  DaemonServer.swift
//  treemux-helper
//
//  `treemux-helper server`: owns the PTYs so terminals survive the GUI.
//  Single instance per state directory (flock on the lock file), accepts
//  Unix socket connections (same-uid peers only) and exits by itself once no
//  session is alive and no client is connected for `idleMinutes`.
//
//  Threading:
//  - Main thread: `dispatchMain()`; runs the 30 s maintenance tick (idle exit,
//    dead-session expiry, dirty registry flush), signal handling (self-pipe +
//    dispatch read source) and the coalesced SESSIONS broadcasts.
//  - Accept thread: blocking `accept`, peer check, `ClientConnection` spawn.
//  - Per client: reader + writer threads (see `ClientConnection`).
//  - Per session: PTY reader thread (see `DaemonSession`).
//  - Registry persistence: debounced writes on a global utility queue.
//

#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#else
import Musl
#endif
import Foundation

typealias DaemonConfiguration = DaemonServer.Configuration

/// C-compatible trampoline: signal handlers must be free functions or
/// capture-free closures.
private func daemonSignalHandler(_ signal: Int32) {
    DaemonServer.handleSignal(signal)
}

/// Weak back-reference used by the registry hooks (see `DaemonServer.init`).
private final class RegistryBridge {
    weak var server: DaemonServer?
}

final class DaemonServer {

    struct Configuration {
        var stateDirectory: URL
        var idleMinutes: Int = 10
        var logMiB: Int = 16
        var appVersion: String = "dev"
        var restoreSnapshots: Bool = true
    }

    static let features = [
        "program-status",
        "program-resume",
        "custom-resume-rules",
        "replay-v1",
        "stop-if-idle",
        "wake-reconnect",
        "ssh-auth-sock-sync",
        "vt-emulator",
        "disk-snapshots",
        "vt-capture",
        "server-layout",
        "cross-host-tooling",
    ]
    static let tickInterval: TimeInterval = 30
    /// SESSIONS broadcasts are coalesced and slightly deferred so a request's
    /// reply frame (SPAWNED / SESSIONS / PONG) is always enqueued first.
    static let sessionsBroadcastDelay: TimeInterval = 0.1
    static let sessionsBroadcastMaxDelay: TimeInterval = 2

    let configuration: Configuration
    let registry: SessionRegistry
    let layoutStore: LayoutStore
    let notifier = ServerNotifier()

    // Client bookkeeping. Not `private` because `DaemonServer+Broadcast.swift`
    // (a separate file) implements the broadcast side of the same class.
    let stateLock = NSLock()
    var clients: [ClientConnection] = []
    var lastActivity = Date()
    var sessionsBroadcastScheduled = false
    var sessionsDirtySince: Date?
    var sessionsLastDirtyAt: Date?
    private var shuttingDown = false
    private var cachedSSHAuthSock: String? = ProcessInfo.processInfo.environment["SSH_AUTH_SOCK"]

    private var listenFD: Int32 = -1
    private var lockFD: Int32 = -1
    private var sources: [DispatchSourceProtocol] = []

    // Signal handling (self-pipe): written by the C handler.
    private static var signalPipeWriteFD: Int32 = -1
    private static var receivedSignal: Int32 = 0

    init(configuration: DaemonConfiguration) {
        self.configuration = configuration
        // The registry callbacks reach this server through a bridge so the
        // closures can be installed before `self` is fully initialized; they
        // are only ever invoked by session / client threads later on.
        let bridge = RegistryBridge()
        let registry = SessionRegistry(
            stateDirectory: configuration.stateDirectory,
            logMiB: configuration.logMiB,
            restoreSnapshots: configuration.restoreSnapshots,
            onSessionsChanged: { [bridge] in bridge.server?.sessionsDidChange() },
            sshAuthSockProvider: { [bridge] in bridge.server?.currentSSHAuthSock() }
        )
        registry.eventSink = { [bridge] event, sessionID in
            bridge.server?.broadcastEvent(event, toAttachClientsOf: sessionID)
        }
        self.registry = registry
        self.layoutStore = LayoutStore(stateDirectory: configuration.stateDirectory)
        bridge.server = self
    }

    /// Blocks until the idle exit or a termination signal. Never returns.
    func run() -> Int32 {
        signal(SIGPIPE, SIG_IGN)

        let stateDirectory = configuration.stateDirectory
        guard DaemonPaths.ensureServerDirectory(stateDirectory: stateDirectory) != nil else {
            DaemonLog.error("cannot create \(DaemonPaths.serverDirectory(stateDirectory: stateDirectory).path)")
            return 1
        }

        switch acquireLock() {
        case .acquired:
            break
        case .heldByOther:
            DaemonLog.error("another server already holds \(DaemonPaths.lockURL(stateDirectory: stateDirectory).path)")
            return 3
        case .failed(let message):
            DaemonLog.error(message)
            return 1
        }

        guard openSocket() else {
            releaseLock()
            return 1
        }
        installSignalHandlers()
        performLogMaintenance()
        startAcceptThread()
        startMaintenanceTimer()
        let idleDescription = configuration.idleMinutes > 0
            ? "idle exit after \(configuration.idleMinutes) min"
            : "idle exit disabled"
        DaemonLog.info("server \(configuration.appVersion) (protocol \(DaemonProtocol.version)) listening on \(DaemonPaths.socketURL(stateDirectory: stateDirectory).path); \(idleDescription), \(configuration.logMiB) MiB log per session")
        dispatchMain()
    }

    // MARK: - Single instance

    private enum LockOutcome {
        case acquired
        case heldByOther
        case failed(String)
    }

    private func acquireLock() -> LockOutcome {
        let path = DaemonPaths.lockURL(stateDirectory: configuration.stateDirectory).path
        let fd = open(path, O_CREAT | O_RDWR | O_CLOEXEC, mode_t(0o600))
        guard fd >= 0 else {
            return .failed("cannot open lock file \(path): \(String(cString: strerror(errno)))")
        }
        if flock(fd, LOCK_EX | LOCK_NB) != 0 {
            let savedErrno = errno
            Sys.close(fd)
            if savedErrno == EWOULDBLOCK || savedErrno == EAGAIN {
                return .heldByOther
            }
            return .failed("flock(\(path)) failed: \(String(cString: strerror(savedErrno)))")
        }
        lockFD = fd
        // Record the owner for debugging.
        _ = ftruncate(fd, 0)
        let owner = "\(getpid()) \(configuration.appVersion)\n"
        _ = owner.withCString { pointer in Sys.pwrite(fd, pointer, strlen(pointer), 0) }
        return .acquired
    }

    private func releaseLock() {
        guard lockFD >= 0 else { return }
        flock(lockFD, LOCK_UN)
        Sys.close(lockFD)
        lockFD = -1
    }

    // MARK: - Socket

    private func openSocket() -> Bool {
        // Check for systemd / launchd socket activation (LISTEN_FDS / LISTEN_PID).
        if let activatedFD = adoptActivatedSocketFD() {
            listenFD = activatedFD
            DaemonLog.info("adopted socket-activated listener fd \(activatedFD)")
            return true
        }

        let url = DaemonPaths.socketURL(stateDirectory: configuration.stateDirectory)
        // Only reached while holding the lock: a leftover socket belongs to a
        // dead generation.
        unlink(url.path)
        let fd = Platform.unixStreamSocket()
        guard fd >= 0 else {
            DaemonLog.error("socket() failed: \(String(cString: strerror(errno)))")
            return false
        }
        _ = fcntl(fd, F_SETFD, FD_CLOEXEC)

        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        let bytes = Array(url.path.utf8)
        guard bytes.count < MemoryLayout.size(ofValue: addr.sun_path) else {
            DaemonLog.error("socket path too long: \(url.path)")
            Sys.close(fd)
            return false
        }
        withUnsafeMutableBytes(of: &addr.sun_path) { $0.copyBytes(from: bytes) }
        let length = socklen_t(MemoryLayout<sockaddr_un>.size)
        let bound = withUnsafePointer(to: &addr) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, length) == 0 }
        }
        guard bound else {
            DaemonLog.error("bind(\(url.path)) failed: \(String(cString: strerror(errno)))")
            Sys.close(fd)
            return false
        }
        guard chmod(url.path, 0o600) == 0 else {
            DaemonLog.error("chmod(\(url.path)) failed: \(String(cString: strerror(errno)))")
            Sys.close(fd)
            return false
        }
        guard listen(fd, 16) == 0 else {
            DaemonLog.error("listen() failed: \(String(cString: strerror(errno)))")
            Sys.close(fd)
            return false
        }
        listenFD = fd
        return true
    }

    /// Adopts fd 3 (`SD_LISTEN_FDS_START`) when started under systemd socket
    /// activation (`LISTEN_PID == getpid()` and `LISTEN_FDS >= 1`).
    private func adoptActivatedSocketFD() -> Int32? {
        let env = ProcessInfo.processInfo.environment
        guard let pidStr = env["LISTEN_PID"], let listenPID = Int32(pidStr), listenPID == getpid(),
              let fdsStr = env["LISTEN_FDS"], let count = Int(fdsStr), count >= 1 else {
            return nil
        }
        let fd: Int32 = 3 // SD_LISTEN_FDS_START
        guard fcntl(fd, F_GETFD) >= 0 else { return nil }
        _ = fcntl(fd, F_SETFD, FD_CLOEXEC)
        unsetenv("LISTEN_PID")
        unsetenv("LISTEN_FDS")
        unsetenv("LISTEN_FDNAMES")
        return fd
    }

    private func startAcceptThread() {
        let thread = Thread { [weak self] in self?.acceptLoop() }
        thread.name = "treemux-daemon-accept"
        thread.qualityOfService = .userInitiated
        thread.start()
    }

    private func acceptLoop() {
        while true {
            let fd = accept(listenFD, nil, nil)
            if fd < 0 {
                if errno == EINTR { continue }
                // The listener was closed by shutdownAndExit().
                if errno == EINVAL || errno == EBADF || errno == ENOTSOCK || errno == ECONNABORTED || isShuttingDown() {
                    return
                }
                DaemonLog.error("accept() failed: \(String(cString: strerror(errno)))")
                usleep(10_000)
                continue
            }
            _ = fcntl(fd, F_SETFD, FD_CLOEXEC)
            guard let peerUID = Platform.peerUID(fd: fd), peerUID == getuid() else {
                DaemonLog.error("rejected connection from another user (fd \(fd), uid \(Platform.peerUID(fd: fd).map(String.init) ?? "?"))")
                Sys.close(fd)
                continue
            }
            let client = ClientConnection(server: self, fd: fd)
            stateLock.lock()
            clients.append(client)
            lastActivity = Date()
            stateLock.unlock()
            DaemonLog.debug("client connected (fd \(fd))")
        }
    }

    // MARK: - Maintenance / idle exit

    private func startMaintenanceTimer() {
        let timer = DispatchSource.makeTimerSource(queue: .main)
        timer.schedule(deadline: .now() + Self.tickInterval, repeating: Self.tickInterval, leeway: .seconds(1))
        timer.setEventHandler { [weak self] in self?.maintenanceTick() }
        timer.resume()
        sources.append(timer)
    }

    private func maintenanceTick() {
        registry.detachExpiredDeadSessions(now: Date())
        registry.persistIfDirty()
        registry.persistSnapshots(force: false)
        layoutStore.persistIfDirty()
        performLogMaintenance()
        checkIdleExit()
    }

    private func performLogMaintenance() {
        let stateDirectory = configuration.stateDirectory
        if isatty(STDERR_FILENO) == 0 {
            let logURL = DaemonPaths.logURL(stateDirectory: stateDirectory)
            if DaemonLog.rotateIfNeeded(at: logURL) {
                DaemonLog.info("rotated server.log (exceeded \(DaemonLogMaintenance.defaultServerLogMaxBytes / (1024 * 1024)) MiB)")
            }
        }
        let attachLogURL = DaemonPaths.attachLogURL(stateDirectory: stateDirectory)
        _ = DaemonLogMaintenance.rotateIfExceeding(
            url: attachLogURL,
            maxBytes: DaemonLogMaintenance.defaultAttachLogMaxBytes
        )
        let serverDir = DaemonPaths.serverDirectory(stateDirectory: stateDirectory)
        let pruned = DaemonLogMaintenance.pruneStaleRelayLogs(
            in: serverDir,
            activeSessionIDs: registry.knownSessionIDs()
        )
        if pruned > 0 {
            DaemonLog.debug("pruned \(pruned) stale relay log(s)")
        }
    }

    private func checkIdleExit() {
        // `--idle-minutes 0` disables automatic idle shutdown (used by systemd-managed remote servers).
        guard configuration.idleMinutes > 0 else { return }
        stateLock.lock()
        let idleFor = Date().timeIntervalSince(lastActivity)
        let clientCount = clients.count
        stateLock.unlock()
        let alive = registry.aliveCount
        let limit = Double(configuration.idleMinutes) * 60
        if alive == 0, clientCount == 0, idleFor >= limit {
            DaemonLog.info("idle exit: no alive session and no client for \(Int(idleFor)) s (limit \(configuration.idleMinutes) min)")
            shutdownAndExit(reason: "idle")
        }
    }

    // MARK: - Wake & SSH agent refresh

    func updateSSHAuthSock(_ path: String?) {
        guard let path, !path.isEmpty, FileManager.default.fileExists(atPath: path) else { return }
        stateLock.lock()
        let changed = cachedSSHAuthSock != path
        cachedSSHAuthSock = path
        stateLock.unlock()
        if changed {
            DaemonLog.info("updated SSH_AUTH_SOCK for relay connections")
        }
    }

    func currentSSHAuthSock() -> String? {
        stateLock.lock()
        defer { stateLock.unlock() }
        return cachedSSHAuthSock
    }

    /// Invoked on `WAKE` from the GUI after macOS wakes from sleep or network
    /// connectivity recovers: probes active relays and short-circuits reconnect backoff.
    func handleWake() {
        let relays = registry.aliveRelaySessions()
        guard !relays.isEmpty else { return }
        DaemonLog.info("wake notification: nudging \(relays.count) active relay session(s)")
        for session in relays {
            session.nudgeRelayAfterWake()
        }
    }

    // MARK: - Stop on request (STOP frame)

    /// How long a `STOP {ifIdle}` waits for sessions that are already
    /// terminating — the GUI kills its sessions right before it asks — before
    /// it answers that the server is in use.
    static let terminatingGrace: TimeInterval = DaemonSession.killGraceSeconds + 1

    /// Nothing would be ended by an exit now: no alive session and no control
    /// (GUI / CLI) client other than `client`. Attach clients belong to alive
    /// sessions, so on their own they never keep the server up.
    func isIdle(excluding client: ClientConnection) -> Bool {
        registry.aliveCount == 0 && !hasControlClient(otherThan: client)
    }

    private func hasControlClient(otherThan client: ClientConnection) -> Bool {
        // A connection that has not handshaken yet counts: it may be a GUI.
        snapshotClients().contains { $0 !== client && $0.kind != .attach }
    }

    /// What keeps the server up, for the `in_use` reply.
    func describeInUse(excluding client: ClientConnection) -> String {
        let others = snapshotClients().filter { $0 !== client && $0.kind != .attach }.count
        return "\(registry.aliveCount) alive session(s), \(others) other client(s)"
    }

    /// Waits while every alive session is already terminating and no other
    /// control client is connected, so a quit that kills its sessions is
    /// followed by the exit they cause a moment later. Returns whether the
    /// server is idle when the wait ends; never waits past `timeout`.
    func awaitIdle(excluding client: ClientConnection, timeout: TimeInterval) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        // Brief grace window for a just-exited one-shot CLI client (e.g. `kill`
        // right before `stop --if-idle`) whose EOF hasn't been drained yet.
        let transientClientGrace = Date().addingTimeInterval(0.35)
        while true {
            if isIdle(excluding: client) { return true }
            guard registry.allAliveAreTerminating else { return false }
            let now = Date()
            if hasControlClient(otherThan: client), now >= transientClientGrace {
                return false
            }
            guard now < deadline else { return false }
            usleep(50_000)
        }
    }

    // MARK: - Shutdown

    private func installSignalHandlers() {
        var fds: [Int32] = [-1, -1]
        guard pipe(&fds) == 0 else {
            DaemonLog.error("signal pipe failed: \(String(cString: strerror(errno)))")
            return
        }
        _ = fcntl(fds[0], F_SETFD, FD_CLOEXEC)
        _ = fcntl(fds[1], F_SETFD, FD_CLOEXEC)
        DaemonServer.signalPipeWriteFD = fds[1]
        let source = DispatchSource.makeReadSource(fileDescriptor: fds[0], queue: .main)
        source.setEventHandler { [weak self] in
            // One read per invocation: the pipe is blocking and its write end
            // stays open, so draining until EOF would never return.
            var buffer = [UInt8](repeating: 0, count: 16)
            _ = Sys.read(fds[0], &buffer, buffer.count)
            let sig = DaemonServer.receivedSignal
            if sig == SIGHUP && isatty(STDERR_FILENO) == 0 {
                // Detached / launchd / systemd servers reopen their log file on SIGHUP
                // rather than dying (matching Rex's daemon signal semantics).
                if let self {
                    let logURL = DaemonPaths.logURL(stateDirectory: self.configuration.stateDirectory)
                    if DaemonLog.reopenLogFile(at: logURL) {
                        DaemonLog.info("reopened server.log on SIGHUP")
                    }
                }
                return
            }
            self?.shutdownAndExit(reason: "signal \(sig)")
        }
        source.resume()
        sources.append(source)
        signal(SIGTERM, daemonSignalHandler)
        signal(SIGINT, daemonSignalHandler)
        signal(SIGHUP, daemonSignalHandler)
    }

    fileprivate static func handleSignal(_ sig: Int32) {
        receivedSignal = sig
        if signalPipeWriteFD >= 0 {
            var byte: UInt8 = 1
            _ = Sys.write(signalPipeWriteFD, &byte, 1)
        }
    }

    /// Flushes the registry, hangs up every session and exits. Children get
    /// SIGHUP as the masters close (the explicit SIGHUP just makes it prompt).
    /// Called on the main thread (idle exit, signals) or on the reader thread
    /// of a client that sent `STOP`.
    func shutdownAndExit(reason: String) {
        stateLock.lock()
        guard !shuttingDown else {
            stateLock.unlock()
            return
        }
        shuttingDown = true
        let currentClients = clients
        stateLock.unlock()
        DaemonLog.info("server exiting: \(reason)")
        registry.refreshDetectedResumeBeforeShutdown()
        registry.persistSnapshots(force: true)
        layoutStore.persistNow()
        registry.persistNow()
        registry.terminateAll()
        if listenFD >= 0 {
            Sys.close(listenFD)
            listenFD = -1
        }
        for client in currentClients { client.close() }
        releaseLock()
        exit(0)
    }

    // MARK: - State

    private func isShuttingDown() -> Bool {
        stateLock.lock()
        defer { stateLock.unlock() }
        return shuttingDown
    }

    var clientCount: Int {
        stateLock.lock()
        defer { stateLock.unlock() }
        return clients.count
    }

    func snapshotClients() -> [ClientConnection] {
        stateLock.lock()
        defer { stateLock.unlock() }
        return clients
    }

    func touchActivity() {
        stateLock.lock()
        lastActivity = Date()
        stateLock.unlock()
    }
}
