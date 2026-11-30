//
//  DaemonSession.swift
//  treemux-helper
//
//  One daemon-owned PTY and its process. A reader thread drains the master
//  into a ring buffer and through three filters (live forwarding, offline
//  event observation, checkpoint tracking); attach clients get a filtered
//  replay of the ring and then the live stream.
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

import Darwin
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

    /// Sent before a replay that starts on truncated history (no checkpoint).
    static let clearScreenPrefix = Data("\u{1B}[H\u{1B}[2J".utf8)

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
    /// Trust-evaluated resume command derived from `latestResumeReport`.
    private(set) var resumeRecord: DaemonResumeRecord?
    /// Foreground process group last observed on the PTY (`tcgetpgrp`).
    private var lastForegroundPID: pid_t = 0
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
    /// Reader thread wake-up pipe (closed together with the master).
    private var cancelPipe: [Int32] = [-1, -1]
    private var readerThread: Thread?

    // MARK: Stream state (guarded by `lock`)

    private var ring: RingByteBuffer
    private var tokenizer = ControlSequenceTokenizer()
    private var liveFilter = ReplayFilter(isReplay: false)
    private var observerFilter = ReplayFilter(isReplay: true)
    private var checkpointFilter = ReplayFilter(isReplay: true)
    private var liveFedBytes: UInt64 = 0
    private var liveEmittedBytes: UInt64 = 0
    /// Live output of the current read chunk, sent as one OUTPUT frame.
    private var outputBuffer = Data()
    private var attached: [ClientConnection] = []
    private var pendingEvents: [DaemonEventMessage] = []
    private var lastResumeTimeByPID: [Int32: Date] = [:]
    private var hooks: Hooks?
    private var started = false

    // MARK: - Init

    /// Spawns the process immediately; call `start(hooks:)` to begin reading.
    init(id: UUID, backend: DaemonSpawnBackend, binding: DaemonSessionBinding?, rows: UInt16, cols: UInt16, logMiB: Int) throws {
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
        self.resumeToken = ProgramResumeTrust.token()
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
            backend: backend,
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
    @discardableResult
    func attach(_ client: ClientConnection, rows: UInt16, cols: UInt16) -> AttachingMessage {
        let now = Date()
        lock.lock()

        // 1. Replay range: the latest checkpoint that is still in the ring, or
        //    everything retained behind a clear screen. The tail the live
        //    tokenizer has not completed yet is left to the live stream.
        var start = checkpointFilter.lastCheckpointOffset
        var needsClear = false
        if start < ring.oldestOffset || start > ring.newestOffset {
            start = ring.oldestOffset
            needsClear = true
        }
        let pendingTail = ring.newestOffset - min(ring.newestOffset, livePendingBytesLocked())
        let end = max(start, pendingTail)
        let slice = end > start ? ring.slice(from: start, length: Int(end - start)) : Data()

        // 2. Filter the slice for a freshly attached terminal. Offline events
        //    in the slice were already captured live by the observer filter, so
        //    they are not extracted again here; program status is represented
        //    by the tracker snapshot in ATTACHING; probes are never answered.
        var output = Data()
        if needsClear { output.append(Self.clearScreenPrefix) }
        var replayTokenizer = ControlSequenceTokenizer()
        var replayFilter = ReplayFilter(isReplay: true)
        let consume: (ControlSequenceToken) -> Void = { token in
            for decision in replayFilter.process(token) {
                if case .replay(let bytes) = decision {
                    output.append(bytes)
                }
            }
        }
        replayTokenizer.feed(slice, emit: consume)
        replayTokenizer.flush(emit: consume)

        // 3. Frames: ATTACHING, OUTPUT chunks (256 KiB), REPLAY_END.
        var chunks: [Data] = []
        var offset = 0
        while offset < output.count {
            let chunkEnd = min(output.count, offset + Self.replayChunkBytes)
            chunks.append(output.subdata(in: offset..<chunkEnd))
            offset = chunkEnd
        }
        let message = AttachingMessage(
            sessionID: id,
            replayBytes: UInt64(output.count),
            rows: self.rows,
            cols: self.cols,
            alive: alive,
            exitCode: exitCode,
            meta: DaemonSessionMeta(
                title: title,
                workingDirectory: workingDirectory,
                programStatus: programStatusTracker.snapshot(),
                foregroundName: nil
            )
        )
        client.send(DaemonFrame(type: .attaching, payload: Self.encoded(message)))
        let drainDeadline = Date().addingTimeInterval(Self.replayDrainTimeout)
        for chunk in chunks {
            client.send(DaemonFrame(type: .output, payload: chunk))
            waitForReplayDrain(client, deadline: drainDeadline)
        }
        let delivered = pendingEvents
        client.send(DaemonFrame(type: .replayEnd, payload: Self.encoded(ReplayEndMessage(pendingEvents: delivered))))
        pendingEvents.removeAll()

        var shouldResize = false
        if alive {
            attached.append(client)
            client.didAttach(to: self)
            shouldResize = rows != self.rows || cols != self.cols
        }
        let hook = hooks
        lock.unlock()

        // 4. "While you were away" for the GUI, then the resize so TUIs redraw.
        for event in delivered {
            var replayed = event
            replayed.pending = true
            hook?.broadcastEvent(replayed, nil)
        }
        if shouldResize {
            resize(rows: rows, cols: cols)
        }
        if !alive {
            let exited = DaemonEventMessage(type: .exited, timestamp: now, sessionID: id, exitCode: exitCode)
            client.send(DaemonFrame(type: .event, payload: Self.encoded(exited)))
            client.finish()
        }
        DaemonLog.info("session \(id): client \(client.identity()) attached (\(output.count) replay bytes, \(delivered.count) pending events, \(attached.count) now attached)")
        return message
    }

    /// Removes a client. Never touches the process: EOF / DETACH are detaches.
    func detach(_ client: ClientConnection) {
        lock.lock()
        let before = attached.count
        attached.removeAll { $0 === client }
        let count = attached.count
        lock.unlock()
        guard count != before else { return }
        client.didDetach()
        DaemonLog.info("session \(id): client \(client.identity()) detached (\(count) attached, alive=\(alive))")
    }

    func input(_ data: Data) {
        guard !data.isEmpty, isAlive else { return }
        if !writePTY(data) {
            DaemonLog.debug("session \(id): PTY write failed (child gone?)")
        }
    }

    func resize(rows: UInt16, cols: UInt16) {
        guard rows > 0, cols > 0, isAlive else { return }
        lock.lock()
        self.rows = rows
        self.cols = cols
        lock.unlock()
        ptyLock.lock()
        defer { ptyLock.unlock() }
        guard masterFD >= 0 else { return }
        var size = winsize(ws_row: rows, ws_col: cols, ws_xpixel: 0, ws_ypixel: 0)
        _ = ioctl(masterFD, TIOCSWINSZ, &size)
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

    // MARK: - Reader thread

    private func readerLoop() {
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
            let n = Darwin.read(masterFD, &buffer, buffer.count)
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
        tokenizer.flush { [self] token in _ = processLive(token, at: now) }
        flushOutputBufferLocked()
        programStatusTracker.processExited(at: now)
        let event = DaemonEventMessage(type: .exited, timestamp: now, sessionID: id, exitCode: code)
        let hook = hooks
        lock.unlock()

        DaemonLog.info("session \(id): pid \(pid) exited with code \(code)")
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
            Darwin.close(masterFD)
            masterFD = -1
        }
        for fd in cancelPipe where fd >= 0 { Darwin.close(fd) }
        cancelPipe = [-1, -1]
        ptyLock.unlock()
    }

    private func cancelReader() {
        ptyLock.lock()
        defer { ptyLock.unlock() }
        guard cancelPipe[1] >= 0 else { return }
        var byte: UInt8 = 1
        _ = Darwin.write(cancelPipe[1], &byte, 1)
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
        var fgEvent: DaemonEventMessage?
        lock.lock()
        if alive {
            ring.append(data)
            lastActivityAt = now
            liveFedBytes += UInt64(data.count)
            for token in tokenizer.tokenize(data) {
                if processLive(token, at: now) { metaChanged = true }
            }
            flushOutputBufferLocked()
            fgEvent = observeForegroundLocked()
        }
        let hook = hooks
        lock.unlock()
        if metaChanged { hook?.onMetaChanged(self) }
        if let fgEvent { hook?.broadcastEvent(fgEvent, nil) }
    }

    /// `tcgetpgrp` on the PTY master: the process group currently in the
    /// foreground. Emits a `foregroundChanged` event whenever it changes, so
    /// the GUI identifies the running program without polling.
    private func observeForegroundLocked() -> DaemonEventMessage? {
        guard masterFDForForeground >= 0 else { return nil }
        let pgid = tcgetpgrp(masterFDForForeground)
        guard pgid > 0, pgid != lastForegroundPID else { return nil }
        lastForegroundPID = pgid
        var name: String?
        var buffer = [CChar](repeating: 0, count: Int(MAXCOMLEN) + 1)
        if proc_name(pgid, &buffer, UInt32(buffer.count)) > 0 {
            name = String(cString: buffer)
        }
        return DaemonEventMessage(
            type: .foregroundChanged, timestamp: Date(), sessionID: id,
            foregroundPID: pgid, foregroundName: name
        )
    }

    /// Live decisions for one token. Returns `true` when title / cwd changed.
    private func processLive(_ token: ControlSequenceToken, at now: Date) -> Bool {
        liveEmittedBytes += UInt64(token.raw.count)
        var metaChanged = false

        // (1) Live forwarding, probe reply, status / resume reports.
        for decision in liveFilter.process(token) {
            switch decision {
            case .replay(let bytes):
                outputBuffer.append(bytes)
            case .drop:
                // Live mode drops exactly the sequences libghostty handles
                // online itself (BEL, OSC 9 / 777 / 99 notifications): the
                // observer below turns them into offline events only while
                // nobody is attached, so an attached terminal must still see
                // the raw bytes (RING_BELL / DESKTOP_NOTIFICATION). Harmless
                // if a future filter replays them instead: this branch is then
                // never reached for them.
                outputBuffer.append(token.raw)
            case .probe:
                // Must reach the program before libghostty's DA1 reply, which
                // can only travel back through the attach client later.
                let written = writePTY(ProgramStatusParser.probeReply)
                DaemonLog.debug("session \(id): OSC 7501 probe -> reply \(written ? "written" : "FAILED")")
            case .offlineEvent:
                break // never produced in live mode
            case .programStatus(let report):
                programStatusTracker.apply(report, at: now)
                emitProgramStatusEvent(report: report, at: now)
            case .programResume(let report):
                handleResumeReport(report, at: now)
            }
        }

        // (2) Observer: queue notifications / command markers seen while
        //     nobody is attached (libghostty reports them while attached).
        for decision in observerFilter.process(token) {
            if case .offlineEvent(let type, let title, let body) = decision {
                queueOfflineEvent(type: type, title: title, body: body, exitCode: nil, at: now)
            }
        }

        // (3) Checkpoints for the replay start.
        _ = checkpointFilter.process(token)

        // (4) OSC 133 markers, titles, cwd and progress, straight from the token.
        if token.kind == .osc, let body = ReplayFilter.oscBody(token) {
            metaChanged = handleOSC(body, at: now)
        }
        return metaChanged
    }

    private func flushOutputBufferLocked() {
        guard !outputBuffer.isEmpty else { return }
        let frame = DaemonFrame(type: .output, payload: outputBuffer)
        outputBuffer = Data()
        for client in attached { client.send(frame) }
    }

    private func handleOSC(_ body: Data, at now: Date) -> Bool {
        guard let number = ReplayFilter.oscNumber(body) else { return false }
        switch number {
        case 0, 1, 2:
            guard let payload = ReplayFilter.oscPayload(after: number, in: body) else { return false }
            let field = payload.split(separator: 0x3B, maxSplits: 1, omittingEmptySubsequences: false).first ?? payload
            let text = String(decoding: field, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else { return false }
            title = String(text.prefix(Self.titleMaxLength))
            return true

        case 7:
            guard let payload = ReplayFilter.oscPayload(after: 7, in: body),
                  let directory = Self.parseWorkingDirectory(payload) else { return false }
            workingDirectory = directory
            return true

        case 9:
            if let payload = ReplayFilter.oscPayload(after: 9, in: body),
               let progress = ReplayFilter.osc9Progress(in: payload) {
                programStatusTracker.apply(progress, at: now)
                emitProgramStatusEvent(report: nil, at: now)
            }
            return false

        case 133:
            guard let marker = ReplayFilter.osc133Marker(in: body) else { return false }
            switch marker.command {
            case "A":
                let before = programStatusTracker.snapshot()
                programStatusTracker.promptStarted(at: now)
                if programStatusTracker.snapshot() != before {
                    emitProgramStatusEvent(report: nil, at: now)
                }
                queueOfflineEvent(type: .promptStarted, title: nil, body: nil, exitCode: nil, at: now)
            case "D":
                let exitCode = marker.params.first.flatMap { Int32($0) }
                queueOfflineEvent(type: .commandFinished, title: nil, body: nil, exitCode: exitCode, at: now)
            default:
                break
            }
            return false

        default:
            return false
        }
    }

    /// Records an event nobody may have seen: queued for the next attach
    /// ("while you were away") when no terminal is attached, and always
    /// broadcast to control (GUI / CLI) clients so `treemux-helper events` and
    /// scripts observe command markers, notifications and bells live. The GUI
    /// ignores live notify / bell / commandFinished (libghostty reports the
    /// same bytes online) and only acts on the replayed ones.
    private func queueOfflineEvent(type: DaemonEventType, title: String?, body: String?, exitCode: Int32?, at now: Date) {
        let event = DaemonEventMessage(type: type, timestamp: now, sessionID: id, title: title, body: body, exitCode: exitCode)
        if attached.isEmpty {
            pendingEvents.append(event)
            if pendingEvents.count > Self.pendingEventsCap {
                pendingEvents.removeFirst(pendingEvents.count - Self.pendingEventsCap)
            }
        }
        hooks?.broadcastEvent(event, nil)
    }

    private func emitProgramStatusEvent(report: ProgramStatusReport?, at now: Date) {
        guard let hook = hooks else { return }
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
        hook.broadcastEvent(event, nil)
    }

    private func handleResumeReport(_ report: ProgramResumeReport, at now: Date) {
        guard ProgramResumeParser.verifyMAC(report, token: resumeToken) else {
            DaemonLog.info("session \(id): rejected resume report with a bad MAC (pid \(report.pid))")
            return
        }
        guard ProgramResumeParser.isValid(time: report.time, now: now, lastTimeForPID: lastResumeTimeByPID[report.pid]) else {
            DaemonLog.info("session \(id): rejected stale resume report (pid \(report.pid))")
            return
        }
        lastResumeTimeByPID[report.pid] = report.time
        latestResumeReport = report.isClear ? nil : report
        resumeRecord = nil
        if !report.isClear {
            // Trust model (research report B.2 / Rex): whitelist + flag
            // filtering + directory restriction on top of the MAC check.
            let processCWD = workingDirectory ?? backend.workingDirectory ?? "/"
            switch ProgramResumeTrust.evaluate(report, rules: ProgramResumeTrust.builtIn, processCWD: processCWD) {
            case .accepted(let argv, let cwd):
                let program = report.argv.first.map { path -> String in
                    String(path.split(separator: "/").last ?? Substring(path))
                }
                resumeRecord = DaemonResumeRecord(argv: argv, workingDirectory: cwd, app: program)
            case .rejected(let reason):
                DaemonLog.info("session \(id): resume report rejected by trust rules: \(reason)")
            }
        }
        guard let hook = hooks else { return }
        hook.onMetaChanged(self)
        let programPath = report.argv.first ?? ""
        let program = programPath.split(separator: "/").last.map(String.init) ?? programPath
        let arguments = report.argv.dropFirst().joined(separator: " ")
        let event = DaemonEventMessage(
            type: .programResume, timestamp: now, sessionID: id,
            app: program.isEmpty ? nil : program,
            message: arguments.isEmpty ? nil : arguments,
            foregroundPID: report.pid
        )
        hook.broadcastEvent(event, nil)
    }

    /// `file://host/path` or `kitty-shell-cwd://host/path`, percent-decoded.
    static func parseWorkingDirectory(_ payload: Data) -> String? {
        if let directory = ReplayFilter.oscDirectory(in: payload) { return directory }
        let prefix = Data("kitty-shell-cwd://".utf8)
        guard payload.count > prefix.count, payload.prefix(prefix.count).elementsEqual(prefix) else { return nil }
        let afterScheme = payload.dropFirst(prefix.count)
        guard let slash = afterScheme.firstIndex(of: 0x2F) else { return nil }
        let path = percentDecoded(afterScheme[slash...])
        return path.isEmpty ? nil : path
    }

    private static func percentDecoded<S: Sequence>(_ bytes: S) -> String where S.Element == UInt8 {
        let array = Array(bytes)
        var decoded: [UInt8] = []
        decoded.reserveCapacity(array.count)
        var index = 0
        while index < array.count {
            if array[index] == 0x25, index + 2 < array.count,
               let high = hexValue(array[index + 1]), let low = hexValue(array[index + 2]) {
                decoded.append(high << 4 | low)
                index += 3
            } else {
                decoded.append(array[index])
                index += 1
            }
        }
        return String(decoding: decoded, as: UTF8.self)
    }

    private static func hexValue(_ byte: UInt8) -> UInt8? {
        switch byte {
        case 0x30...0x39: return byte - 0x30
        case 0x41...0x46: return byte - 0x41 + 10
        case 0x61...0x66: return byte - 0x61 + 10
        default: return nil
        }
    }

    // MARK: - PTY writes

    private func writePTY(_ data: Data) -> Bool {
        ptyLock.lock()
        defer { ptyLock.unlock() }
        guard masterFD >= 0 else { return false }
        return Self.writeAll(masterFD, data)
    }

    private static func writeAll(_ fd: Int32, _ data: Data) -> Bool {
        guard !data.isEmpty else { return true }
        var offset = 0
        return data.withUnsafeBytes { (raw: UnsafeRawBufferPointer) -> Bool in
            guard let base = raw.bindMemory(to: UInt8.self).baseAddress else { return false }
            while offset < data.count {
                let n = Darwin.write(fd, base + offset, data.count - offset)
                if n <= 0 {
                    if errno == EINTR { continue }
                    return false
                }
                offset += n
            }
            return true
        }
    }

    // MARK: - Helpers

    /// Bytes fed to the live tokenizer but not yet emitted as complete tokens.
    private func livePendingBytesLocked() -> UInt64 {
        liveFedBytes >= liveEmittedBytes ? liveFedBytes - liveEmittedBytes : 0
    }

    /// Replay backpressure: keeps the client's outgoing buffer small without
    /// exceeding the connection's hard limit. Holds the session lock, so a
    /// slow client briefly pauses the PTY reader (the kernel buffers the child).
    /// Stops waiting after `deadline` (or when the client is gone); the rest is
    /// simply enqueued and bounded by the connection's own limit.
    private func waitForReplayDrain(_ client: ClientConnection, deadline: Date) {
        while client.bufferedByteCount > Self.replayHighWaterMark, Date() < deadline, !client.isClosed {
            usleep(2_000)
        }
    }

    private static func encoded<T: Encodable>(_ value: T) -> Data {
        (try? DaemonMessageCoding.encode(value)) ?? Data()
    }
}
