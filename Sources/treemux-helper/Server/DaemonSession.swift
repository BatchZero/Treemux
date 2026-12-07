//
//  DaemonSession.swift
//  treemux-helper
//
//  One daemon-owned PTY and its process. A reader thread drains the master
//  into a ring buffer and through three filters (live forwarding, offline
//  event observation, checkpoint tracking); attach clients get a filtered
//  replay of the ring and then the live stream.
//
//  Relay transport (handoff §5 W1 M2): with `backend.isRelay` there is no PTY;
//  the "process" is an ssh client whose stdio speaks the frame protocol with a
//  remote treemux-helper (`RelayLink` / `RelayClient`). The reader thread
//  decodes frames instead of bytes: OUTPUT is ingested like PTY output, EVENT
//  frames are forwarded to the GUI, and a dropped link is re-established with
//  backoff (the remote replays the screen on every attach).
//
//  Locking:
//  - `lock` guards the ring, tokenizers, filters, tracker, metadata, the
//    pending event queue and the attached client list. It is never held while
//    calling back into the server (`Hooks`), only while enqueueing frames on a
//    client (a non-blocking operation).
//  - `ptyLock` serializes PTY writes / ioctls and owns the master fd lifetime.
//  - `lifecycleLock` serializes `waitpid` and the exit bookkeeping between the
//    reader thread (EOF) and `terminate()` (SIGKILL after the grace period).
//

#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#else
import Musl
#endif
import Foundation

final class DaemonSession {

    /// Server callbacks. All are invoked without the session lock held.
    struct Hooks {
        /// Deliver an event to GUI / CLI control clients and, when a session
        /// id is given, to the attach clients of that session.
        var broadcastEvent: (DaemonEventMessage, UUID?) -> Void
        /// The process exited and every bookkeeping step is done.
        var onExit: (DaemonSession) -> Void
        /// Title / cwd / binding changed: persist the record and refresh summaries.
        var onMetaChanged: (DaemonSession) -> Void
    }

    static let pendingEventsCap = 100
    static let replayChunkBytes = 256 * 1024
    /// Replay backpressure: wait for the attach client to drain beyond this.
    static let replayHighWaterMark = 2 * 1024 * 1024
    static let replayDrainTimeout: TimeInterval = 10
    static let killGraceSeconds: TimeInterval = 2
    static let titleMaxLength = 1024
    /// Reconnect delays of a lost relay link (seconds), capped at the last one.
    static let relayReconnectDelays: [TimeInterval] = [1, 2, 5, 10, 30, 60]

    /// Sent before a replay that starts on truncated history (no checkpoint).
    static let clearScreenPrefix = Data("\u{1B}[H\u{1B}[2J".utf8)
    /// Sent before a truncated replay while a full-screen TUI owns the alternate screen.
    static let alternateScreenPrefix = Data("\u{1B}[?1049h\u{1B}[H\u{1B}[2J".utf8)

    let id: UUID
    let backend: DaemonSpawnBackend
    let createdAt: Date
    private(set) var pid: pid_t
    /// Random per-session secret injected as `OSC7577_TOKEN`.
    private(set) var resumeToken: String
    private(set) var rows: UInt16
    private(set) var cols: UInt16
    private(set) var alive: Bool = true
    private(set) var exitCode: Int32?
    private(set) var title: String?
    /// Starts as the spawn's cwd; OSC 7 refines it while the session runs.
    private(set) var workingDirectory: String?
    private(set) var lastActivityAt: Date
    private(set) var programStatusTracker = ProgramStatusTracker()
    private(set) var latestResumeReport: ProgramResumeReport?
    /// Trust-evaluated OSC 7577 resume command (highest priority).
    private(set) var oscResumeRecord: DaemonResumeRecord?
    /// Opt-in process-detected resume command (fallback when `oscResumeRecord == nil`).
    private(set) var detectedResumeRecord: DaemonResumeRecord?
    /// Effective resume command exposed in `summary` / `record`.
    var resumeRecord: DaemonResumeRecord? { oscResumeRecord ?? detectedResumeRecord }
    /// Shared hot-reloading store for `<stateDirectory>/resume-rules.json`.
    private let rulesStore: ResumeRulesStore
    /// Supplies the server's latest `SSH_AUTH_SOCK` for outgoing SSH relays.
    private let sshAuthSockProvider: () -> String?
    /// Foreground process group last observed on the PTY (`tcgetpgrp`).
    private var lastForegroundPID: pid_t = 0
    /// Executable name of `lastForegroundPID`, surfaced in `ATTACHING.meta` for relays.
    private var lastForegroundName: String?
    /// Minimum interval between `tcgetpgrp` probes during high-throughput PTY output bursts.
    private static let foregroundProbeInterval: TimeInterval = 0.05
    private var lastForegroundProbeAt: Date = .distantPast
    private(set) var exitedAt: Date?

    private var bindingValue: DaemonSessionBinding?
    var binding: DaemonSessionBinding? {
        get {
            lock.lock()
            defer { lock.unlock() }
            return bindingValue
        }
        set { setBinding(newValue) }
    }

    // MARK: Locks

    private let lock = NSLock()
    private let ptyLock = NSLock()
    private let lifecycleLock = NSLock()
    private var reaped = false
    private var reapedExitCode: Int32?

    // MARK: PTY

    private var masterFD: Int32
    /// Relay transport: the ssh process standing in for the PTY (`ptyLock`).
    private var relay: RelayLink?
    private let relayLogURL: URL
    /// Exit code reported by the remote server's `exited` event (relay only).
    private var remoteExitCode: Int32?
    private var reconnectAttempt = 0
    /// Cancellable timer for the next relay reconnect attempt (short-circuited on wake).
    private var relayReconnectWorkItem: DispatchWorkItem?
    /// Cancellable deadline for an active wake-triggered relay liveness probe.
    private var relayWakeProbeWorkItem: DispatchWorkItem?
    private var terminateRequested = false
    /// Reader thread wake-up pipe (closed together with the master).
    private var cancelPipe: [Int32] = [-1, -1]
    private var readerThread: Thread?

    // MARK: Stream state (guarded by `lock`)

    private var ring: RingByteBuffer
    private let vt: VTEmulator
    private var lastSavedVTRevision: UInt64 = 0
    private var lastSnapshotSavedAt: Date = .distantPast
    private static let snapshotMinInterval: TimeInterval = 15
    private var tokenizer = ControlSequenceTokenizer()
    private var liveFilter = ReplayFilter(isReplay: false)
    private var observerFilter = ReplayFilter(isReplay: true)
    private var liveFedBytes: UInt64 = 0
    private var liveEmittedBytes: UInt64 = 0
    /// Live output of the current read chunk, sent as one OUTPUT frame.
    private var outputBuffer = Data()
    private var attached: [ClientConnection] = []
    private var pendingEvents: [DaemonEventMessage] = []
    /// Timestamp of the last `OSC 133;C` command-start marker (guarded by `lock`),
    /// used to compute `duration` when `OSC 133;D` reports command completion.
    private var commandStartedAt: Date?
    private var lastResumeTimeByPID: [Int32: Date] = [:]
    private var foregroundProbeScheduled = false
    private var hooks: Hooks?
    private var started = false

    // MARK: - Init

    /// Spawns the process immediately; call `start(hooks:)` to begin reading.
    init(
        id: UUID,
        backend: DaemonSpawnBackend,
        binding: DaemonSessionBinding?,
        rows: UInt16,
        cols: UInt16,
        logMiB: Int,
        stateDirectory: URL,
        rulesStore: ResumeRulesStore? = nil,
        restoredSnapshot: VTEmulator? = nil,
        sshAuthSockProvider: @escaping () -> String? = { ProcessInfo.processInfo.environment["SSH_AUTH_SOCK"] }
    ) throws {
        self.relayLogURL = DaemonPaths.serverDirectory(stateDirectory: stateDirectory).appendingPathComponent("relay-\(id.uuidString).log")
        self.rulesStore = rulesStore ?? ResumeRulesStore(stateDirectory: stateDirectory)
        self.sshAuthSockProvider = sshAuthSockProvider
        self.id = id
        self.backend = backend
        self.bindingValue = binding
        self.createdAt = Date()
        self.rows = max(1, rows)
        self.cols = max(1, cols)
        self.lastActivityAt = createdAt
        self.workingDirectory = backend.workingDirectory
        self.title = backend.displayName.isEmpty ? nil : backend.displayName
        self.ring = RingByteBuffer(capacity: max(1, logMiB) << 20)
        self.vt = VTEmulator(rows: Int(self.rows), cols: Int(self.cols))
        if let restoredSnapshot {
            self.vt.seedFromRestoredSnapshot(restoredSnapshot, dividerLabel: "─── Session restored ───")
            if self.title == nil { self.title = restoredSnapshot.title }
            if self.workingDirectory == nil { self.workingDirectory = restoredSnapshot.workingDirectory }
        }
        self.resumeToken = ProgramResumeTrust.token()
        if backend.isRelay {
            let link = try Self.makeRelayLink(
                backend: backend,
                logURL: relayLogURL,
                sessionID: id,
                sshAuthSock: sshAuthSockProvider()
            )
            relay = link
            pid = link.pid
            masterFD = -1
            return
        }
        let spec = ProcessSpawner.Spec(
            executable: backend.executable,
            arguments: backend.arguments,
            environment: backend.environment,
            workingDirectory: backend.workingDirectory,
            rows: self.rows,
            cols: self.cols,
            extraEnvironment: ["OSC7577_TOKEN": resumeToken]
        )
        let result = try ProcessSpawner.spawn(spec)
        pid = result.pid
        masterFD = result.masterFD
    }

    /// Installs the hooks and starts the reader thread (idempotent).
    func start(hooks: Hooks) {
        lock.lock()
        self.hooks = hooks
        let alreadyStarted = started
        started = true
        lock.unlock()
        guard !alreadyStarted else { return }

        var fds: [Int32] = [-1, -1]
        if pipe(&fds) == 0 {
            for fd in fds { _ = fcntl(fd, F_SETFD, FD_CLOEXEC) }
            cancelPipe = fds
        } else {
            DaemonLog.error("session \(id): cancel pipe failed (\(String(cString: strerror(errno)))); EOF is the only stop path")
        }
        let thread = Thread { [self] in readerLoop() }
        thread.name = "treemux-daemon-session-read"
        thread.qualityOfService = .userInitiated
        thread.start()
        readerThread = thread
        DaemonLog.debug("session \(id): reading pid \(pid)")
    }

    // MARK: - Introspection

    var isAlive: Bool {
        lock.lock()
        defer { lock.unlock() }
        return alive
    }

    /// `terminate()` was called: the process group has been hung up and the
    /// exit (and the bookkeeping that follows) is only a matter of time.
    var isTerminating: Bool {
        lock.lock()
        defer { lock.unlock() }
        return terminateRequested
    }

    var attachedClientCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return attached.count
    }

    var pendingEventCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return pendingEvents.count
    }

    var summary: SessionSummary {
        lock.lock()
        defer { lock.unlock() }
        return SessionSummary(
            sessionID: id,
            alive: alive,
            exitCode: exitCode,
            title: title,
            workingDirectory: workingDirectory,
            backend: backend.summaryCopy,
            binding: bindingValue,
            attachedClients: attached.count,
            createdAt: createdAt,
            lastActivityAt: lastActivityAt,
            pendingEventCount: pendingEvents.count,
            programStatus: programStatusTracker.snapshot(),
            resume: resumeRecord
        )
    }

    /// Persisted form (see `SessionRegistry`).
    var record: SessionRecord {
        lock.lock()
        defer { lock.unlock() }
        return SessionRecord(
            sessionID: id,
            backend: backend,
            binding: bindingValue,
            createdAt: createdAt,
            title: title,
            workingDirectory: workingDirectory,
            programStatus: programStatusTracker.snapshot(),
            resume: resumeRecord
        )
    }

    // MARK: - Client API

    /// Replays the stored output to `client`, hands over the events that piled
    /// up while nobody was attached, then registers the client for live output.
    /// A dead session replays, reports `exited`, and closes the client.
    ///
    /// Filtering and backpressure draining run strictly outside `lock` so a
    /// 16 MiB replay or slow client never stalls the PTY reader or GUI `LIST`.
    @discardableResult
    func attach(_ client: ClientConnection, rows: UInt16, cols: UInt16) -> AttachingMessage {
        let now = Date()

        // Stage 1 (locked, fast): serialize authoritative VT emulator state so
        // reattaching clients get an exact screen + scrollback + mode restoration
        // without ring-buffer truncation drift.
        lock.lock()
        let snapshotEnd = ring.newestOffset - min(ring.newestOffset, livePendingBytesLocked())
        let vtReplay: Data = vt.dirtyRevision > 0 ? vt.serializeReplay() : Data()
        let snapshotRows = self.rows
        let snapshotCols = self.cols
        let snapshotAlive = self.alive
        let snapshotExitCode = self.exitCode
        let snapshotMeta = DaemonSessionMeta(
            title: self.title,
            workingDirectory: self.workingDirectory,
            programStatus: self.programStatusTracker.snapshot(),
            foregroundName: self.lastForegroundName
        )
        lock.unlock()

        // Stage 2 (unlocked): prepare delta tokenizer/filter for any output that
        // arrives while the VT replay is streaming.
        var replayTokenizer = ControlSequenceTokenizer()
        var replayFilter = ReplayFilter(isReplay: true)
        let output = vtReplay

        let message = AttachingMessage(
            sessionID: id,
            replayBytes: UInt64(output.count),
            rows: snapshotRows,
            cols: snapshotCols,
            alive: snapshotAlive,
            exitCode: snapshotExitCode,
            meta: snapshotMeta
        )

        // Stage 3 (unlocked): stream ATTACHING + OUTPUT chunks with condition-variable backpressure.
        client.send(DaemonFrame(type: .attaching, payload: Self.encoded(message)))
        let drainDeadline = Date().addingTimeInterval(Self.replayDrainTimeout)
        streamReplayChunks(output, to: client, deadline: drainDeadline)
        var totalReplayBytes = output.count

        // Stage 4 (locked, fast): catch up any delta produced while unlocked, send REPLAY_END,
        // and register the client for live forwarding.
        lock.lock()
        let currentTail = ring.newestOffset - min(ring.newestOffset, livePendingBytesLocked())
        if currentTail > snapshotEnd, !client.isClosed {
            let deltaStart = max(snapshotEnd, ring.oldestOffset)
            let deltaSlice = currentTail > deltaStart ? ring.slice(from: deltaStart, length: Int(currentTail - deltaStart)) : Data()
            var deltaOutput = Data()
            deltaOutput.reserveCapacity(deltaSlice.count)
            let consumeDelta: (ControlSequenceToken) -> Void = { token in
                replayFilter.process(token) { decision in
                    if case .replay(let bytes) = decision {
                        deltaOutput.append(bytes)
                    }
                }
            }
            replayTokenizer.feed(deltaSlice, emit: consumeDelta)
            replayTokenizer.flush(emit: consumeDelta)
            if !deltaOutput.isEmpty {
                streamReplayChunks(deltaOutput, to: client, deadline: nil)
                totalReplayBytes += deltaOutput.count
            }
        } else {
            var trailingOutput = Data()
            replayTokenizer.flush { token in
                replayFilter.process(token) { decision in
                    if case .replay(let bytes) = decision {
                        trailingOutput.append(bytes)
                    }
                }
            }
            if !trailingOutput.isEmpty, !client.isClosed {
                streamReplayChunks(trailingOutput, to: client, deadline: nil)
                totalReplayBytes += trailingOutput.count
            }
        }

        let delivered = pendingEvents
        client.send(DaemonFrame(type: .replayEnd, payload: Self.encoded(ReplayEndMessage(pendingEvents: delivered))))
        pendingEvents.removeAll()

        let isAliveNow = alive
        let currentExitCode = exitCode
        let altScreenNow = liveFilter.inAlternateScreen
        var shouldResize = false
        if isAliveNow, !client.isClosed {
            attached.append(client)
            client.didAttach(to: self)
            shouldResize = rows != self.rows || cols != self.cols
        }
        let attachedCount = attached.count
        let hook = hooks
        lock.unlock()

        // Stage 5: deliver pending events to GUI, resize / nudge redraw, handle dead session.
        for event in delivered {
            var replayed = event
            replayed.pending = true
            hook?.broadcastEvent(replayed, nil)
        }
        if shouldResize {
            resize(rows: rows, cols: cols)
        } else if isAliveNow && altScreenNow && !backend.isRelay {
            // Re-attaching at identical dimensions does not deliver SIGWINCH
            // via TIOCSWINSZ; nudge full-screen TUIs (btop, vim, lazygit) so
            // they perform a fresh full repaint.
            nudgeAlternateScreenRedraw()
        }
        if !isAliveNow {
            let exited = DaemonEventMessage(type: .exited, timestamp: now, sessionID: id, exitCode: currentExitCode)
            client.send(DaemonFrame(type: .event, payload: Self.encoded(exited)))
            client.finish()
        }
        DaemonLog.info("session \(id): client \(client.identity()) attached (\(totalReplayBytes) replay bytes, \(delivered.count) pending events, \(attachedCount) now attached)")
        return message
    }

    private func streamReplayChunks(_ data: Data, to client: ClientConnection, deadline: Date?) {
        var offset = 0
        while offset < data.count && !client.isClosed {
            let chunkEnd = min(data.count, offset + Self.replayChunkBytes)
            let chunk = (offset == 0 && chunkEnd == data.count) ? data : data.subdata(in: offset..<chunkEnd)
            client.send(DaemonFrame(type: .output, payload: chunk))
            if let deadline {
                client.waitForDrain(below: Self.replayHighWaterMark, until: deadline)
            }
            offset = chunkEnd
        }
    }

    /// Removes a client. Never touches the process: EOF / DETACH are detaches.
    func detach(_ client: ClientConnection) {
        lock.lock()
        let before = attached.count
        attached.removeAll { $0 === client }
        let count = attached.count
        let isAliveNow = alive
        lock.unlock()
        guard count != before else { return }
        client.didDetach()
        DaemonLog.info("session \(id): client \(client.identity()) detached (\(count) attached, alive=\(isAliveNow))")
    }

    func input(_ data: Data) {
        guard !data.isEmpty, isAlive else { return }
        if backend.isRelay {
            if currentRelay()?.send(DaemonFrame(type: .input, payload: data)) != true {
                DaemonLog.debug("session \(id): relay input dropped (link down)")
            }
            return
        }
        if !writePTY(data) {
            DaemonLog.debug("session \(id): PTY write failed (child gone?)")
        }
    }

    func resize(rows: UInt16, cols: UInt16) {
        guard rows > 0, cols > 0, isAlive else { return }
        lock.lock()
        self.rows = rows
        self.cols = cols
        vt.resize(rows: Int(rows), cols: Int(cols))
        lock.unlock()
        if backend.isRelay {
            if let message = try? DaemonMessageCoding.encode(ResizeMessage(rows: rows, cols: cols)) {
                _ = currentRelay()?.send(DaemonFrame(type: .resize, payload: message))
            }
            return
        }
        ptyLock.lock()
        defer { ptyLock.unlock() }
        guard masterFD >= 0 else { return }
        var size = winsize(ws_row: rows, ws_col: cols, ws_xpixel: 0, ws_ypixel: 0)
        _ = Platform.ioctl(masterFD, UInt(TIOCSWINSZ), &size)
    }

    /// Captures plain UTF-8 screen text (and optionally scrollback) directly
    /// from the server VT emulator without needing any attached GUI client.
    func captureText(includeScrollback: Bool = false, maxLines: Int? = nil) -> String {
        lock.lock()
        defer { lock.unlock() }
        return vt.captureText(includeScrollback: includeScrollback, maxLines: maxLines)
    }

    /// Persists the session's VT screen snapshot to disk when dirty (throttled
    /// unless `force` is true, e.g. on exit or daemon shutdown).
    func persistSnapshotIfDirty(to store: VTSnapshotStore, force: Bool) {
        let now = Date()
        lock.lock()
        let rev = vt.dirtyRevision
        guard rev > 0, rev != lastSavedVTRevision else {
            lock.unlock()
            return
        }
        if !force && now.timeIntervalSince(lastSnapshotSavedAt) < Self.snapshotMinInterval {
            lock.unlock()
            return
        }
        let payload = vt.encodeSnapshot()
        let entry = VTSnapshotIndexEntry(
            sessionID: id,
            updatedAt: now,
            rows: vt.rows,
            cols: vt.cols,
            inAlternateScreen: vt.inAlternateScreen,
            title: title ?? vt.title,
            workingDirectory: workingDirectory ?? vt.workingDirectory,
            snapFile: "\(id.uuidString.lowercased()).snap",
            byteSize: payload.count
        )
        lastSavedVTRevision = rev
        lastSnapshotSavedAt = now
        lock.unlock()
        _ = store.saveEncodedSnapshot(entry: entry, payload: payload)
    }

    /// Sends a serialized snapshot of a dead/ghost session (reloaded from disk
    /// on `--restore`) to an attach client and closes it with `exited`.
    static func replayGhostSnapshot(
        sessionID: UUID,
        emulator: VTEmulator,
        meta: DaemonSessionMeta,
        to client: ClientConnection
    ) {
        let replay = emulator.serializeReplay()
        let msg = AttachingMessage(
            sessionID: sessionID,
            replayBytes: UInt64(replay.count),
            rows: UInt16(clamping: emulator.rows),
            cols: UInt16(clamping: emulator.cols),
            alive: false,
            exitCode: nil,
            meta: meta
        )
        client.send(DaemonFrame(type: .attaching, payload: encoded(msg)))
        var offset = 0
        while offset < replay.count && !client.isClosed {
            let chunkEnd = min(replay.count, offset + replayChunkBytes)
            let chunk = (offset == 0 && chunkEnd == replay.count) ? replay : replay.subdata(in: offset..<chunkEnd)
            client.send(DaemonFrame(type: .output, payload: chunk))
            offset = chunkEnd
        }
        client.send(DaemonFrame(type: .replayEnd, payload: encoded(ReplayEndMessage(pendingEvents: []))))
        let exited = DaemonEventMessage(type: .exited, timestamp: Date(), sessionID: sessionID, exitCode: nil)
        client.send(DaemonFrame(type: .event, payload: encoded(exited)))
        client.finish()
    }

    private func nudgeAlternateScreenRedraw() {
        ptyLock.lock()
        let fd = masterFD
        ptyLock.unlock()
        guard fd >= 0 else { return }
        let pgrp = tcgetpgrp(fd)
        if pgrp > 0 {
            _ = kill(-pgrp, SIGWINCH)
        }
    }

    func updateMeta(title: String?, workingDirectory: String?) {
        lock.lock()
        var changed = false
        if let title, !title.isEmpty, title != self.title {
            self.title = String(title.prefix(Self.titleMaxLength))
            changed = true
        }
        if let workingDirectory, !workingDirectory.isEmpty, workingDirectory != self.workingDirectory {
            self.workingDirectory = workingDirectory
            changed = true
        }
        let hook = hooks
        lock.unlock()
        if changed { hook?.onMetaChanged(self) }
    }

    func setBinding(_ binding: DaemonSessionBinding?) {
        lock.lock()
        let changed = bindingValue != binding
        bindingValue = binding
        let hook = hooks
        lock.unlock()
        if changed { hook?.onMetaChanged(self) }
    }

    /// SIGHUPs the process group, SIGKILLs it after the grace period. The
    /// reader thread's EOF path (or the reap below) completes the bookkeeping.
    func terminate() {
        guard isAlive else { return }
        if backend.isRelay {
            terminateRelay()
            return
        }
        lock.lock()
        terminateRequested = true
        lock.unlock()
        DaemonLog.info("session \(id): terminating pid \(pid)")
        kill(-pid, SIGHUP)
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + Self.killGraceSeconds) { [weak self] in
            guard let self, self.isAlive else { return }
            kill(-self.pid, SIGKILL)
            // Normally the reader thread sees EOF; a background process that
            // keeps the slave open would hide it, so reap here as well.
            if let code = self.reapChild(blocking: true) {
                self.markExited(code: code)
            }
        }
    }

    /// Shutdown path for relay sessions: detaches the local ssh relay without
    /// sending KILL to the remote server so remote sessions survive a local
    /// daemon stop or machine reboot.
    func detachRelayForShutdown() {
        guard isAlive, backend.isRelay else { return }
        lock.lock()
        terminateRequested = true
        lock.unlock()
        DaemonLog.info("session \(id): detaching relay for local shutdown (remote session stays alive)")
        currentRelay()?.closeStdin()
    }

    // MARK: - Reader thread

    private func readerLoop() {
        if backend.isRelay {
            relayLoop()
            return
        }
        var buffer = [UInt8](repeating: 0, count: 65_536)
        let hasCancelPipe = cancelPipe[0] >= 0
        var pollfds = [pollfd(fd: masterFD, events: Int16(POLLIN), revents: 0)]
        if hasCancelPipe {
            pollfds.append(pollfd(fd: cancelPipe[0], events: Int16(POLLIN), revents: 0))
        }
        while true {
            for index in pollfds.indices { pollfds[index].revents = 0 }
            let ready = poll(&pollfds, nfds_t(pollfds.count), -1)
            if ready < 0 {
                if errno == EINTR { continue }
                break
            }
            if hasCancelPipe, pollfds[1].revents != 0 { break }
            if pollfds[0].revents == 0 { continue }
            let n = Sys.read(masterFD, &buffer, buffer.count)
            if n > 0 {
                ingest(Data(buffer[0..<n]))
                continue
            }
            if n < 0, errno == EINTR || errno == EAGAIN { continue }
            break // EOF / EIO: the child exited
        }
        handleChildExit()
    }

    private func handleChildExit() {
        let code = reapAfterEOF()
        markExited(code: code)
        closeMaster()
    }

    // MARK: Relay transport

    private static func makeRelayLink(
        backend: DaemonSpawnBackend,
        logURL: URL,
        sessionID: UUID,
        sshAuthSock: String?
    ) throws -> RelayLink {
        guard let command = backend.relayCommand else {
            throw RelayLink.SpawnError.runFailed("relay backend without a command")
        }
        var env = ProcessInfo.processInfo.environment
        for (key, value) in backend.environment where !value.isEmpty {
            env[key] = value
        }
        if let sshAuthSock, !sshAuthSock.isEmpty {
            env["SSH_AUTH_SOCK"] = sshAuthSock
        }
        return try RelayLink(spec: RelayLink.Spec(
            command: DaemonSpawnBackend.substitute(command, sessionID: sessionID),
            environment: env,
            logURL: logURL
        ))
    }

    /// Called on `WAKE` from the GUI after sleep/wake or network recovery:
    /// - If waiting on a reconnect backoff timer, cancels the delay and retries immediately.
    /// - If currently holding a relay link, sends a `PING` probe and tears down the link
    ///   if no frame arrives within 5 seconds (avoiding the 90 s SSH ServerAlive wait).
    func nudgeRelayAfterWake() {
        guard backend.isRelay else { return }
        lock.lock()
        guard alive, !terminateRequested else {
            lock.unlock()
            return
        }
        if let pendingReconnect = relayReconnectWorkItem {
            pendingReconnect.cancel()
            relayReconnectWorkItem = nil
            reconnectAttempt = 0
            lock.unlock()
            DaemonLog.info("session \(id): wake short-circuited relay reconnect backoff")
            DispatchQueue.global(qos: .utility).async { [weak self] in
                self?.reconnectRelay()
            }
            return
        }
        relayWakeProbeWorkItem?.cancel()
        let link = currentRelay()
        guard let link else {
            lock.unlock()
            return
        }
        let expectedPID = link.pid
        let probeWork = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.lock.lock()
            let stillAlive = self.alive && !self.terminateRequested
            self.relayWakeProbeWorkItem = nil
            self.lock.unlock()
            guard stillAlive, let current = self.currentRelay(), current.pid == expectedPID else { return }
            DaemonLog.info("session \(self.id): relay did not answer wake probe within 5 s; restarting ssh link")
            current.terminate(grace: 1)
        }
        relayWakeProbeWorkItem = probeWork
        lock.unlock()

        let ping = DaemonFrame(type: .ping, payload: (try? DaemonMessageCoding.encode(PingMessage())) ?? Data())
        if !link.send(ping) {
            probeWork.cancel()
            link.terminate(grace: 1)
            return
        }
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 5, execute: probeWork)
    }

    private func clearWakeProbeLocked() {
        relayWakeProbeWorkItem?.cancel()
        relayWakeProbeWorkItem = nil
    }

    private func currentRelay() -> RelayLink? {
        ptyLock.lock()
        defer { ptyLock.unlock() }
        return relay
    }

    /// Reader loop of the relay transport: frames from the remote server.
    private func relayLoop() {
        var buffer = [UInt8](repeating: 0, count: 65_536)
        var decoder = DaemonFrameCodec.Decoder()
        guard let link = currentRelay() else {
            handleRelayExit(of: nil)
            return
        }
        let linkFD = link.readFD
        let hasCancelPipe = cancelPipe[0] >= 0
        var pollfds = [pollfd(fd: linkFD, events: Int16(POLLIN), revents: 0)]
        if hasCancelPipe {
            pollfds.append(pollfd(fd: cancelPipe[0], events: Int16(POLLIN), revents: 0))
        }
        while true {
            for index in pollfds.indices { pollfds[index].revents = 0 }
            let ready = poll(&pollfds, nfds_t(pollfds.count), -1)
            if ready < 0 {
                if errno == EINTR { continue }
                break
            }
            if hasCancelPipe, pollfds[1].revents != 0 { break }
            if pollfds[0].revents == 0 { continue }
            let n = Sys.read(linkFD, &buffer, buffer.count)
            if n > 0 {
                do {
                    let frames = try buffer.withUnsafeBytes { raw in
                        try decoder.feed(UnsafeRawBufferPointer(rebasing: raw[0..<n]))
                    }
                    if handleRelayFrames(frames) == .stop { break }
                } catch {
                    DaemonLog.error("session \(id): undecodable frame from the relay: \(error)")
                    break
                }
                continue
            }
            if n < 0, errno == EINTR || errno == EAGAIN { continue }
            break // EOF: the relay process (ssh) exited or the remote closed the link
        }
        handleRelayExit(of: link)
    }

    private enum RelayOutcome { case `continue`, stop }

    private func handleRelayFrames(_ frames: [DaemonFrame]) -> RelayOutcome {
        if !frames.isEmpty {
            lock.lock()
            clearWakeProbeLocked()
            lock.unlock()
        }
        for frame in frames {
            switch frame.type {
            case .output:
                ingest(frame.payload)
            case .attaching:
                guard let message = try? DaemonMessageCoding.decode(AttachingMessage.self, from: frame.payload) else { continue }
                let now = Date()
                var statusBroadcast: DaemonEventMessage?
                var foregroundBroadcast: DaemonEventMessage?
                var metaChanged = false
                lock.lock()
                reconnectAttempt = 0
                let currentRows = self.rows
                let currentCols = self.cols
                if programStatusTracker.replace(with: message.meta.programStatus) {
                    metaChanged = true
                    var tmp: [DaemonEventMessage] = []
                    appendProgramStatusEvent(report: nil, at: now, to: &tmp)
                    statusBroadcast = tmp.first
                }
                if let fgName = message.meta.foregroundName?.trimmingCharacters(in: .whitespacesAndNewlines),
                   !fgName.isEmpty {
                    lastForegroundName = fgName
                    foregroundBroadcast = DaemonEventMessage(
                        type: .foregroundChanged,
                        timestamp: now,
                        sessionID: id,
                        foregroundName: fgName
                    )
                }
                let hook = hooks
                lock.unlock()
                // RelayClient attaches with a fixed 24x80 default (no remote tty);
                // immediately push the pane's actual dimensions on connect/reconnect.
                if currentRows > 0, currentCols > 0,
                   currentRows != message.rows || currentCols != message.cols,
                   let resizePayload = try? DaemonMessageCoding.encode(ResizeMessage(rows: currentRows, cols: currentCols)) {
                    _ = currentRelay()?.send(DaemonFrame(type: .resize, payload: resizePayload))
                }
                updateMeta(title: message.meta.title, workingDirectory: message.meta.workingDirectory)
                if metaChanged { hook?.onMetaChanged(self) }
                DaemonLog.info("session \(id): relay attached (\(message.replayBytes) replay bytes, remote alive=\(message.alive))")
                hook?.broadcastEvent(DaemonEventMessage(type: .relayStateChanged, timestamp: now, sessionID: id, state: "connected"), nil)
                if let statusBroadcast { hook?.broadcastEvent(statusBroadcast, nil) }
                if let foregroundBroadcast { hook?.broadcastEvent(foregroundBroadcast, nil) }
            case .replayEnd:
                guard let message = try? DaemonMessageCoding.decode(ReplayEndMessage.self, from: frame.payload),
                      !message.pendingEvents.isEmpty else { continue }
                var forwardEvents: [DaemonEventMessage] = []
                lock.lock()
                for var pendingEvent in message.pendingEvents {
                    pendingEvent.sessionID = id
                    pendingEvent.pending = true
                    if attached.isEmpty {
                        pendingEvents.append(pendingEvent)
                        if pendingEvents.count > Self.pendingEventsCap {
                            pendingEvents.removeFirst(pendingEvents.count - Self.pendingEventsCap)
                        }
                    }
                    forwardEvents.append(pendingEvent)
                }
                let hook = hooks
                lock.unlock()
                for pendingEvent in forwardEvents {
                    hook?.broadcastEvent(pendingEvent, nil)
                }
            case .event:
                guard var event = try? DaemonMessageCoding.decode(DaemonEventMessage.self, from: frame.payload) else { continue }
                event.sessionID = id
                var shouldBroadcast = true
                var metaChanged = false
                lock.lock()
                switch event.type {
                case .exited:
                    remoteExitCode = event.exitCode
                case .programStatus:
                    // Deduplicate against live OUTPUT parsing so upgraded remote
                    // servers do not emit duplicate programStatus broadcasts.
                    if programStatusTracker.replace(with: event.programStatus) {
                        metaChanged = true
                    } else {
                        shouldBroadcast = false
                    }
                case .foregroundChanged:
                    if let fgName = event.foregroundName?.trimmingCharacters(in: .whitespacesAndNewlines),
                       !fgName.isEmpty {
                        lastForegroundName = fgName
                    }
                default:
                    break
                }
                let hook = hooks
                lock.unlock()
                if metaChanged { hook?.onMetaChanged(self) }
                if shouldBroadcast {
                    // GUI control clients, and attach clients for `exited` (so the
                    // GUI's attach client exits with the remote's code like a local
                    // session would).
                    hook?.broadcastEvent(event, event.type == .exited ? id : nil)
                }
            case .error:
                if let message = try? DaemonMessageCoding.decode(ErrorMessage.self, from: frame.payload) {
                    DaemonLog.error("session \(id): relay error \(message.code): \(message.message)")
                }
            default:
                continue
            }
        }
        return .continue
    }

    /// The relay process ended. Without a remote `exited` and without a local
    /// terminate request the remote session is presumed alive: reconnect.
    private func handleRelayExit(of link: RelayLink?) {
        lock.lock()
        clearWakeProbeLocked()
        let remoteCode = remoteExitCode
        let requested = terminateRequested
        let alive = self.alive
        lock.unlock()
        if let link { reapProcess(link.pid) }
        guard alive else { return }
        if remoteCode == nil, !requested {
            scheduleRelayReconnect()
            return
        }
        markExited(code: remoteCode ?? 255)
        closeMaster()
    }

    private func scheduleRelayReconnect() {
        lock.lock()
        guard alive, !terminateRequested else {
            lock.unlock()
            return
        }
        relayReconnectWorkItem?.cancel()
        reconnectAttempt += 1
        let delay = Self.relayReconnectDelays[min(reconnectAttempt - 1, Self.relayReconnectDelays.count - 1)]
        let hook = hooks
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.lock.lock()
            self.relayReconnectWorkItem = nil
            self.lock.unlock()
            self.reconnectRelay()
        }
        relayReconnectWorkItem = work
        lock.unlock()
        DaemonLog.info("session \(id): relay link lost; reconnecting in \(Int(delay)) s (attempt \(reconnectAttempt))")
        hook?.broadcastEvent(DaemonEventMessage(type: .relayStateChanged, timestamp: Date(), sessionID: id, state: "disconnected"), nil)
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + delay, execute: work)
    }

    private func reconnectRelay() {
        lock.lock()
        guard alive, !terminateRequested else {
            lock.unlock()
            return
        }
        relayReconnectWorkItem?.cancel()
        relayReconnectWorkItem = nil
        let hook = hooks
        lock.unlock()
        hook?.broadcastEvent(DaemonEventMessage(type: .relayStateChanged, timestamp: Date(), sessionID: id, state: "connecting"), nil)
        guard let link = try? Self.makeRelayLink(
            backend: backend,
            logURL: relayLogURL,
            sessionID: id,
            sshAuthSock: sshAuthSockProvider()
        ) else {
            DaemonLog.error("session \(id): cannot restart the relay process: \(backend.relayCommand?.first ?? "?")")
            scheduleRelayReconnect()
            return
        }
        ptyLock.lock()
        relay = link
        pid = link.pid
        ptyLock.unlock()
        DaemonLog.info("session \(id): relay reconnecting (pid \(link.pid), attempt \(reconnectAttempt))")
        let thread = Thread { [self] in relayLoop() }
        thread.name = "treemux-daemon-session-relay"
        thread.qualityOfService = .userInitiated
        thread.start()
    }

    /// Terminates the remote session through the relay link (KILL is allowed
    /// for a relay's own session). With the link down, the one-shot
    /// `relayKillCommand` (`ssh … treemux-helper kill`) is used instead.
    private func terminateRelay() {
        lock.lock()
        terminateRequested = true
        relayReconnectWorkItem?.cancel()
        relayReconnectWorkItem = nil
        clearWakeProbeLocked()
        lock.unlock()
        DaemonLog.info("session \(id): terminating remote session via relay")
        if let link = currentRelay(), link.send(DaemonFrame(type: .kill, payload: (try? DaemonMessageCoding.encode(KillMessage(sessionID: id))) ?? Data())) {
            // The remote answers PONG, exits the session, sends `exited` and
            // closes; the reader thread completes the bookkeeping.
            DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + Self.killGraceSeconds + 3) { [weak self] in
                guard let self, self.isAlive else { return }
                self.currentRelay()?.terminate(grace: Self.killGraceSeconds)
                self.lock.lock()
                let code = self.remoteExitCode
                self.lock.unlock()
                self.markExited(code: code ?? 255)
            }
            return
        }
        guard let command = backend.relayKillCommand else {
            markExited(code: 255)
            return
        }
        let resolved = DaemonSpawnBackend.substitute(command, sessionID: id)
        let process = Process()
        process.executableURL = URL(fileURLWithPath: resolved.first ?? "")
        process.arguments = Array(resolved.dropFirst())
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        do {
            try process.run()
        } catch {
            DaemonLog.error("session \(id): relay kill command failed: \(error)")
        }
        markExited(code: 255)
    }

    /// Reaps one relay generation (blocking, short): `waitpid` with a grace
    /// period, then SIGKILL. Returns its status code or 255.
    @discardableResult
    private func reapProcess(_ processID: pid_t) -> Int32 {
        let deadline = Date().addingTimeInterval(2)
        while Date() < deadline {
            var status: Int32 = 0
            if waitpid(processID, &status, WNOHANG) == processID {
                return Self.exitCode(fromStatus: status)
            }
            usleep(20_000)
        }
        kill(processID, SIGKILL)
        var status: Int32 = 0
        _ = waitpid(processID, &status, 0)
        return Self.exitCode(fromStatus: status)
    }

    /// EOF on the master normally means the child exited. A child that merely
    /// closed its terminal gets hangup semantics (SIGHUP, then SIGKILL).
    private func reapAfterEOF() -> Int32 {
        if let code = reapChild(blocking: false) { return code }
        // EIO on the master can precede the child becoming reapable by a few
        // microseconds; give a normal exit a short window before treating the
        // closed terminal as a program that daemonised itself.
        let graceDeadline = Date().addingTimeInterval(0.3)
        while Date() < graceDeadline {
            if let code = reapChild(blocking: false) { return code }
            usleep(10_000)
        }
        DaemonLog.info("session \(id): terminal closed while pid \(pid) is still running; hanging up")
        kill(-pid, SIGHUP)
        let deadline = Date().addingTimeInterval(Self.killGraceSeconds)
        while Date() < deadline {
            if let code = reapChild(blocking: false) { return code }
            usleep(50_000)
        }
        kill(-pid, SIGKILL)
        if let code = reapChild(blocking: true) { return code }
        return 255
    }

    /// Reaps the child exactly once; `nil` while it is still running (non-blocking).
    private func reapChild(blocking: Bool) -> Int32? {
        lifecycleLock.lock()
        defer { lifecycleLock.unlock() }
        if reaped { return reapedExitCode }
        var status: Int32 = 0
        let result = waitpid(pid, &status, blocking ? 0 : WNOHANG)
        if result == 0 { return nil }
        reaped = true
        let code = result < 0 ? 255 : Self.exitCode(fromStatus: status)
        reapedExitCode = code
        return code
    }

    /// `WEXITSTATUS` / `128 + WTERMSIG` (the C macros are not imported into Swift).
    static func exitCode(fromStatus status: Int32) -> Int32 {
        let low = status & 0x7F
        if low == 0 { return (status >> 8) & 0xFF }
        if low != 0x7F { return 128 + low }
        return 255 // stopped (not reaped) — never a terminal state here
    }

    private func markExited(code: Int32) {
        let now = Date()
        lock.lock()
        guard alive else {
            lock.unlock()
            return
        }
        alive = false
        exitCode = code
        exitedAt = now
        // Emit the partial sequence the live tokenizer still holds so attached
        // clients have seen every byte of the stream.
        var pendingBroadcasts: [DaemonEventMessage] = []
        let hasClients = !attached.isEmpty
        var unusedReplies: [Data] = []
        tokenizer.flush { [self] token in
            vt.apply(token, generateOfflineReplies: false, replies: &unusedReplies)
            var sawProbe = false
            _ = processLive(token, at: now, collectOutput: hasClients, sawProbe: &sawProbe, broadcasts: &pendingBroadcasts)
        }
        flushOutputBufferLocked()
        programStatusTracker.processExited(at: now)
        let event = DaemonEventMessage(type: .exited, timestamp: now, sessionID: id, exitCode: code)
        let hook = hooks
        lock.unlock()

        DaemonLog.info("session \(id): pid \(pid) exited with code \(code)")
        // Deliver any trailing status/notification events before the exit frame.
        for trailing in pendingBroadcasts { hook?.broadcastEvent(trailing, nil) }
        // Attach clients get the event after all pending output, then EOF so
        // `treemux-helper attach` exits with the code.
        hook?.broadcastEvent(event, id)
        for client in attachedClientsSnapshot() { client.finish() }
        cancelReader()
        hook?.onExit(self)
    }

    private func closeMaster() {
        ptyLock.lock()
        if masterFD >= 0 {
            Sys.close(masterFD)
            masterFD = -1
        }
        relay = nil
        for fd in cancelPipe where fd >= 0 { Sys.close(fd) }
        cancelPipe = [-1, -1]
        ptyLock.unlock()
    }

    private func cancelReader() {
        ptyLock.lock()
        defer { ptyLock.unlock() }
        guard cancelPipe[1] >= 0 else { return }
        var byte: UInt8 = 1
        _ = Sys.write(cancelPipe[1], &byte, 1)
    }

    private func attachedClientsSnapshot() -> [ClientConnection] {
        lock.lock()
        defer { lock.unlock() }
        return attached
    }

    // MARK: - Ingest (reader thread, under `lock`)

    /// Master fd readable under `lock` (nil once the PTY closed).
    private var masterFDForForeground: Int32 {
        ptyLock.lock()
        defer { ptyLock.unlock() }
        return masterFD
    }

    private func ingest(_ data: Data) {
        let now = Date()
        var metaChanged = false
        var pendingBroadcasts: [DaemonEventMessage] = []
        var offlineReplies: [Data] = []
        var fgEvent: DaemonEventMessage?
        var changedForegroundPID: pid_t?
        lock.lock()
        if alive {
            ring.append(data)
            lastActivityAt = now
            liveFedBytes += UInt64(data.count)
            let hasClients = !attached.isEmpty
            // Fast path: when starting idle with clients attached, avoid per-token
            // copies into `outputBuffer` and forward the raw `data` slice directly
            // unless a `.probe` sequence is stripped from the stream.
            var useDirectForward = hasClients && tokenizer.state == .idle
            var directEmittedBytes = 0
            var sawProbe = false
            let shouldAnswerOfflineQueries = !hasClients && !backend.isRelay
            tokenizer.feed(data) { token in
                vt.apply(token, generateOfflineReplies: shouldAnswerOfflineQueries, replies: &offlineReplies)
                var tokenSawProbe = false
                let changed = processLive(
                    token,
                    at: now,
                    collectOutput: hasClients && !useDirectForward,
                    sawProbe: &tokenSawProbe,
                    broadcasts: &pendingBroadcasts
                )
                if changed { metaChanged = true }
                if useDirectForward {
                    if tokenSawProbe {
                        // Fall back to `outputBuffer` for this chunk: backfill the
                        // bytes already accepted before the probe token.
                        sawProbe = true
                        useDirectForward = false
                        if directEmittedBytes > 0 {
                            outputBuffer.append(data.prefix(directEmittedBytes))
                        }
                    } else {
                        directEmittedBytes += token.raw.count
                    }
                }
            }
            if useDirectForward && !sawProbe && directEmittedBytes > 0 {
                let payload = directEmittedBytes == data.count ? data : Data(data.prefix(directEmittedBytes))
                sendOutputToAttachedLocked(payload)
            } else {
                flushOutputBufferLocked()
            }
            let forceForegroundProbe = pendingBroadcasts.contains {
                $0.type == .promptStarted || $0.type == .commandFinished
            }
            let observed = observeForegroundLocked(at: now, force: forceForegroundProbe)
            fgEvent = observed.event
            changedForegroundPID = observed.pgid
            if observed.needsTrailingProbe {
                scheduleTrailingForegroundProbeLocked()
            }
        }
        let hook = hooks
        lock.unlock()
        // Write offline VT query replies (DA1/DA2/DSR/CPR/OSC 10/11/DECRQM/Kitty)
        // outside `lock` so PTY writes never contend with session state.
        for reply in offlineReplies {
            _ = writePTY(reply)
        }
        // All external hooks and kernel process queries must run strictly outside
        // `lock` to prevent AB-BA deadlocks with `SessionRegistry` locks.
        if let pgid = changedForegroundPID {
            if updateDetectedResume(forForegroundPID: pgid) {
                metaChanged = true
            }
        }
        if metaChanged { hook?.onMetaChanged(self) }
        for event in pendingBroadcasts { hook?.broadcastEvent(event, nil) }
        if let fgEvent { hook?.broadcastEvent(fgEvent, nil) }
    }

    /// `tcgetpgrp` on the PTY master: the process group currently in the
    /// foreground. Emits a `foregroundChanged` event whenever it changes, so
    /// the GUI identifies the running program without polling. Throttled to
    /// 20 Hz during output bursts so `cat` / builds don't hammer `tcgetpgrp`,
    /// with a trailing re-probe so the final transition (e.g. back to the
    /// shell prompt after a short command) is never missed.
    private func observeForegroundLocked(
        at now: Date,
        force: Bool = false
    ) -> (event: DaemonEventMessage?, pgid: pid_t?, needsTrailingProbe: Bool) {
        guard !backend.isRelay else { return (nil, nil, false) }
        if !force, now.timeIntervalSince(lastForegroundProbeAt) < Self.foregroundProbeInterval {
            return (nil, nil, true)
        }
        let fd = masterFDForForeground
        guard fd >= 0 else { return (nil, nil, false) }
        lastForegroundProbeAt = now
        let pgid = tcgetpgrp(fd)
        guard pgid > 0, pgid != lastForegroundPID else { return (nil, nil, false) }
        guard let name = Platform.processName(pid: pgid), !name.isEmpty else {
            // The process group leader already exited (short-lived command or
            // subshell). Keep `lastForegroundPID` intact and schedule a
            // trailing probe instead of broadcasting an unresolvable PID.
            return (nil, nil, true)
        }
        lastForegroundPID = pgid
        lastForegroundName = name
        let event = DaemonEventMessage(
            type: .foregroundChanged, timestamp: now, sessionID: id,
            foregroundPID: pgid, foregroundName: name
        )
        return (event, pgid, false)
    }

    /// Schedules a single trailing foreground re-probe after output settles so
    /// throttled or short-lived command exits always land back on the shell.
    private func scheduleTrailingForegroundProbeLocked() {
        guard !foregroundProbeScheduled, alive, !backend.isRelay else { return }
        foregroundProbeScheduled = true
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 0.08) { [weak self] in
            self?.runTrailingForegroundProbe()
        }
    }

    private func runTrailingForegroundProbe() {
        var fgEvent: DaemonEventMessage?
        var changedForegroundPID: pid_t?
        lock.lock()
        foregroundProbeScheduled = false
        if alive {
            let observed = observeForegroundLocked(at: Date(), force: true)
            fgEvent = observed.event
            changedForegroundPID = observed.pgid
        }
        let hook = hooks
        lock.unlock()

        var metaChanged = false
        if let pgid = changedForegroundPID, updateDetectedResume(forForegroundPID: pgid) {
            metaChanged = true
        }
        if metaChanged { hook?.onMetaChanged(self) }
        if let fgEvent { hook?.broadcastEvent(fgEvent, nil) }
    }

    /// Re-samples the current foreground process right before daemon shutdown
    /// so freshly started programs (or newly saved rules) are captured in
    /// `sessions.json` even without subsequent PTY output.
    func refreshDetectedResumeNow() {
        guard !backend.isRelay, isAlive else { return }
        let fd = masterFDForForeground
        guard fd >= 0 else { return }
        let pgid = tcgetpgrp(fd)
        guard pgid > 0 else { return }
        _ = updateDetectedResume(forForegroundPID: pgid)
    }

    /// Evaluates opt-in process-detection rules against `pgid` (outside `lock`
    /// while querying kernel/procfs). OSC 7577 always takes precedence.
    /// Returns true if `detectedResumeRecord` changed.
    private func updateDetectedResume(forForegroundPID pgid: pid_t) -> Bool {
        guard !backend.isRelay else { return false }
        lock.lock()
        let hasOSCResume = oscResumeRecord != nil
        let sessionCWD = workingDirectory ?? backend.workingDirectory ?? "/"
        let currentDetected = detectedResumeRecord
        lock.unlock()

        if hasOSCResume { return false }

        // Returned to the shell itself: clear any previously detected program
        // so exited programs are not falsely resurrected after reboot.
        if pgid == pid {
            guard currentDetected != nil else { return false }
            lock.lock()
            detectedResumeRecord = nil
            lock.unlock()
            return true
        }

        let detectRules = rulesStore.load().effectiveDetectRules()
        guard !detectRules.isEmpty else {
            guard currentDetected != nil else { return false }
            lock.lock()
            detectedResumeRecord = nil
            lock.unlock()
            return true
        }

        var nextRecord: DaemonResumeRecord? = nil
        if Platform.processMatchesCurrentUser(pid: pgid),
           let argv = Platform.processArguments(pid: pgid) {
            let processCWD = Platform.processWorkingDirectory(pid: pgid) ?? sessionCWD
            if case .accepted(let sanitizedArgv, let cwd) = ProcessDetectEvaluator.evaluate(
                observedArgv: argv,
                processCWD: processCWD,
                rules: detectRules
            ) {
                let program = ProgramResumeTrust.basename(sanitizedArgv[0])
                nextRecord = DaemonResumeRecord(
                    argv: sanitizedArgv,
                    workingDirectory: cwd,
                    app: program.isEmpty ? nil : program,
                    source: DaemonResumeRecord.sourceDetect
                )
            }
        }

        lock.lock()
        let changed = detectedResumeRecord != nextRecord
        detectedResumeRecord = nextRecord
        lock.unlock()
        return changed
    }

    /// Live decisions for one token. Returns `true` when title / cwd / resume changed.
    private func processLive(
        _ token: ControlSequenceToken,
        at now: Date,
        collectOutput: Bool,
        sawProbe: inout Bool,
        broadcasts: inout [DaemonEventMessage]
    ) -> Bool {
        liveEmittedBytes += UInt64(token.raw.count)
        var metaChanged = false

        // (1) Live forwarding, checkpoints, probe reply, status / resume reports.
        liveFilter.process(token) { decision in
            switch decision {
            case .replay(let bytes):
                if collectOutput { outputBuffer.append(bytes) }
            case .drop:
                // Live mode drops exactly the sequences libghostty handles
                // online itself (BEL, OSC 9 / 777 / 99 notifications): the
                // observer below turns them into offline events only while
                // nobody is attached, so an attached terminal must still see
                // the raw bytes (RING_BELL / DESKTOP_NOTIFICATION).
                if collectOutput { outputBuffer.append(token.raw) }
            case .probe:
                sawProbe = true
                // Relay: the remote server answered the probe on its own PTY.
                guard !backend.isRelay else { return }
                // Must reach the program before libghostty's DA1 reply, which
                // can only travel back through the attach client later.
                let written = writePTY(ProgramStatusParser.probeReply)
                DaemonLog.debug("session \(id): OSC 7501 probe -> reply \(written ? "written" : "FAILED")")
            case .offlineEvent:
                break // never produced in live mode
            case .programStatus(let report):
                // Also track OSC 7501 parsed from relayed OUTPUT so both legacy
                // and upgraded remote servers keep local status/summaries in sync.
                let before = programStatusTracker.snapshot()
                programStatusTracker.apply(report, at: now)
                if programStatusTracker.snapshot() != before || !report.isClear {
                    appendProgramStatusEvent(report: report, at: now, to: &broadcasts)
                    metaChanged = true
                }
            case .programResume(let report):
                guard !backend.isRelay else { return }
                if handleResumeReport(report, at: now, broadcasts: &broadcasts) {
                    metaChanged = true
                }
            }
        }

        // (2) Observer: only BEL (`.control`) and `.osc` tokens can emit offline events.
        if token.kind == .control || token.kind == .osc {
            observerFilter.process(token) { decision in
                if case .offlineEvent(let type, let title, let body) = decision {
                    queueOfflineEvent(type: type, title: title, body: body, exitCode: nil, at: now, broadcasts: &broadcasts)
                }
            }
        }

        // (3) OSC 133 markers, titles, cwd and progress, straight from the token.
        if token.kind == .osc, let body = ReplayFilter.oscBody(token) {
            if handleOSC(body, at: now, broadcasts: &broadcasts) {
                metaChanged = true
            }
        }
        return metaChanged
    }

    private func flushOutputBufferLocked() {
        guard !outputBuffer.isEmpty else { return }
        let payload = outputBuffer
        outputBuffer.removeAll(keepingCapacity: true)
        sendOutputToAttachedLocked(payload)
    }

    private func sendOutputToAttachedLocked(_ payload: Data) {
        guard !attached.isEmpty, !payload.isEmpty else { return }
        let encoded = DaemonFrameCodec.encode(DaemonFrame(type: .output, payload: payload))
        for client in attached { client.sendEncoded(encoded) }
    }

    private func handleOSC(
        _ body: Data,
        at now: Date,
        broadcasts: inout [DaemonEventMessage]
    ) -> Bool {
        guard let number = ReplayFilter.oscNumber(body) else { return false }
        switch number {
        case 0, 1, 2:
            guard let payload = ReplayFilter.oscPayload(after: number, in: body) else { return false }
            let field = payload.split(separator: 0x3B, maxSplits: 1, omittingEmptySubsequences: false).first ?? payload
            let text = String(decoding: field, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else { return false }
            let nextTitle = String(text.prefix(Self.titleMaxLength))
            guard nextTitle != title else { return false }
            title = nextTitle
            return true

        case 7:
            guard let payload = ReplayFilter.oscPayload(after: 7, in: body),
                  let directory = Self.parseWorkingDirectory(payload),
                  directory != workingDirectory else { return false }
            workingDirectory = directory
            return true

        case 9:
            if let payload = ReplayFilter.oscPayload(after: 9, in: body),
               let progress = ReplayFilter.osc9Progress(in: payload) {
                let before = programStatusTracker.snapshot()
                programStatusTracker.apply(progress, at: now)
                if programStatusTracker.snapshot() != before {
                    appendProgramStatusEvent(report: nil, at: now, to: &broadcasts)
                }
            }
            return false

        case 133:
            guard let marker = ReplayFilter.osc133Marker(in: body) else { return false }
            switch marker.command {
            case "A":
                commandStartedAt = nil
                if programStatusTracker.promptStarted(at: now) {
                    appendProgramStatusEvent(report: nil, at: now, to: &broadcasts)
                }
                queueOfflineEvent(type: .promptStarted, title: nil, body: nil, exitCode: nil, at: now, broadcasts: &broadcasts)
            case "C":
                commandStartedAt = now
            case "D":
                let exitCode = marker.params.first.flatMap { Int32($0) }
                let duration = commandStartedAt.map { max(0, now.timeIntervalSince($0)) }
                commandStartedAt = nil
                queueOfflineEvent(
                    type: .commandFinished,
                    title: nil,
                    body: nil,
                    exitCode: exitCode,
                    duration: duration,
                    at: now,
                    broadcasts: &broadcasts
                )
            default:
                break
            }
            return false

        default:
            return false
        }
    }

    /// Records an event nobody may have seen: queued for the next attach
    /// ("while you were away") when no terminal is attached, and appended to
    /// `broadcasts` so control (GUI / CLI) clients observe command markers,
    /// notifications and bells live once `lock` is released.
    private func queueOfflineEvent(
        type: DaemonEventType,
        title: String?,
        body: String?,
        exitCode: Int32?,
        duration: TimeInterval? = nil,
        at now: Date,
        broadcasts: inout [DaemonEventMessage]
    ) {
        let event = DaemonEventMessage(
            type: type,
            timestamp: now,
            sessionID: id,
            title: title,
            body: body,
            exitCode: exitCode,
            duration: duration
        )
        if attached.isEmpty {
            pendingEvents.append(event)
            if pendingEvents.count > Self.pendingEventsCap {
                pendingEvents.removeFirst(pendingEvents.count - Self.pendingEventsCap)
            }
        }
        broadcasts.append(event)
    }

    private func appendProgramStatusEvent(
        report: ProgramStatusReport?,
        at now: Date,
        to broadcasts: inout [DaemonEventMessage]
    ) {
        let event: DaemonEventMessage
        if let report, !report.isClear, let state = report.state {
            event = DaemonEventMessage(
                type: .programStatus, timestamp: now, sessionID: id,
                title: report.title, state: state.rawValue, app: report.app, kind: report.kind?.rawValue,
                progress: report.progress, message: report.message,
                programStatus: programStatusTracker.snapshot()
            )
        } else {
            // Clear or progress report: describe the most relevant remaining record.
            let snapshot = programStatusTracker.snapshot()
            let record = snapshot?.records.first
            event = DaemonEventMessage(
                type: .programStatus, timestamp: now, sessionID: id,
                title: record?.title, state: record?.state?.rawValue, app: record?.app, kind: record?.kind?.rawValue,
                progress: record?.progress, message: record?.message,
                programStatus: snapshot
            )
        }
        broadcasts.append(event)
    }

    private func handleResumeReport(
        _ report: ProgramResumeReport,
        at now: Date,
        broadcasts: inout [DaemonEventMessage]
    ) -> Bool {
        guard ProgramResumeParser.verifyMAC(report, token: resumeToken) else {
            DaemonLog.info("session \(id): rejected resume report with a bad MAC (pid \(report.pid))")
            return false
        }
        guard ProgramResumeParser.isValid(time: report.time, now: now, lastTimeForPID: lastResumeTimeByPID[report.pid]) else {
            DaemonLog.info("session \(id): rejected stale resume report (pid \(report.pid))")
            return false
        }
        lastResumeTimeByPID[report.pid] = report.time
        latestResumeReport = report.isClear ? nil : report
        oscResumeRecord = nil
        if !report.isClear {
            // Trust model (research report B.2 / Rex): configurable whitelist +
            // flag filtering + directory restriction on top of the MAC check.
            let processCWD = workingDirectory ?? backend.workingDirectory ?? "/"
            let rules = rulesStore.load().effectiveTrustRules()
            switch ProgramResumeTrust.evaluate(report, rules: rules, processCWD: processCWD) {
            case .accepted(let argv, let cwd):
                let program = report.argv.first.map { path -> String in
                    String(path.split(separator: "/").last ?? Substring(path))
                }
                oscResumeRecord = DaemonResumeRecord(
                    argv: argv,
                    workingDirectory: cwd,
                    app: program,
                    source: DaemonResumeRecord.sourceOSC7577
                )
            case .rejected(let reason):
                DaemonLog.info("session \(id): resume report rejected by trust rules: \(reason)")
            }
        }
        let programPath = report.argv.first ?? ""
        let program = programPath.split(separator: "/").last.map(String.init) ?? programPath
        let arguments = report.argv.dropFirst().joined(separator: " ")
        let event = DaemonEventMessage(
            type: .programResume, timestamp: now, sessionID: id,
            app: program.isEmpty ? nil : program,
            message: arguments.isEmpty ? nil : arguments,
            foregroundPID: report.pid
        )
        broadcasts.append(event)
        return true
    }

    /// `file://host/path` or `kitty-shell-cwd://host/path`, percent-decoded.
    static func parseWorkingDirectory(_ payload: Data) -> String? {
        if let directory = ReplayFilter.parseFileDirectory(fromPayload: payload) { return directory }
        let prefix = "kitty-shell-cwd://".utf8
        guard payload.count > prefix.count, payload.prefix(prefix.count).elementsEqual(prefix) else { return nil }
        let afterScheme = payload.dropFirst(prefix.count)
        guard let slash = afterScheme.firstIndex(of: 0x2F) else { return nil }
        let path = ReplayFilter.percentDecoded(afterScheme[slash...])
        return path.isEmpty ? nil : path
    }

    // MARK: - PTY writes

    private func writePTY(_ data: Data) -> Bool {
        ptyLock.lock()
        defer { ptyLock.unlock() }
        guard masterFD >= 0 else { return false }
        return Platform.writeAll(masterFD, data)
    }

    // MARK: - Helpers

    /// Bytes fed to the live tokenizer but not yet emitted as complete tokens.
    private func livePendingBytesLocked() -> UInt64 {
        liveFedBytes >= liveEmittedBytes ? liveFedBytes - liveEmittedBytes : 0
    }

    private static func encoded<T: Encodable>(_ value: T) -> Data {
        (try? DaemonMessageCoding.encode(value)) ?? Data()
    }
}
