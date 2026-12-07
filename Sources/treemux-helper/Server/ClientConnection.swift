//
//  ClientConnection.swift
//  treemux-helper
//
//  One accepted connection to the daemon (GUI control connection, attach
//  client run by libghostty, or a one-shot CLI). A reader thread decodes
//  frames and dispatches them; a writer thread drains a bounded outgoing queue
//  with blocking sends, so no caller of `send` ever waits on the peer and the
//  PTY reader thread is never stalled by a slow client.
//
//  Lifecycle: the first frame must be `HELLO` within 5 s. EOF from the peer is
//  always a detach (the session keeps running); `finish()` flushes pending
//  writes and then closes (used after the `exited` event so the attach client
//  exits with the session's exit code).
//

#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#else
import Musl
#endif
import Foundation

final class ClientConnection {
    enum Kind: String {
        case gui
        case attach
        case cli
    }

    private enum Outcome {
        case `continue`
        case stop
    }

    /// Default bound of the per-connection outgoing buffer.
    static let defaultWriteBufferLimit = 8 << 20

    let server: DaemonServer
    private let fd: Int32
    private let writeBufferLimit: Int

    private let state = NSCondition()
    private var outgoing: [Data] = []
    private var bufferedBytes = 0
    private var closeRequested = false
    private var finishRequested = false
    private var ioThreads = 2
    private var fdOpen = true
    private var storedKind: Kind?
    private var handshakeDone = false
    /// Peer pid from `HELLO` (the attach client's pid; the GUI's pid).
    private(set) var peerPID: Int32 = 0
    /// Why the connection ended (diagnostics; see `identity()`).
    private var closeReason: String?

    /// `nil` until `HELLO`.
    var kind: Kind? {
        state.lock()
        defer { state.unlock() }
        return storedKind
    }

    var handshakeCompleted: Bool {
        state.lock()
        defer { state.unlock() }
        return handshakeDone
    }

    var isAttachClient: Bool { kind == .attach }

    private var attachedSessionID: UUID?
    private var forwardsEvents = false
    /// Attach clients: the session they attached to.
    var sessionID: UUID? {
        state.lock()
        defer { state.unlock() }
        return attachedSessionID
    }
    /// True for relay attach clients that opted into live session event forwarding.
    var forwardsSessionEvents: Bool {
        state.lock()
        defer { state.unlock() }
        return forwardsEvents
    }
    weak var session: DaemonSession?
    private lazy var crossHost = ClientCrossHostHandler(client: self)

    /// `true` once the socket is being torn down (nothing more will be sent).
    var isClosed: Bool {
        state.lock()
        defer { state.unlock() }
        return closeRequested || !fdOpen
    }

    /// Bytes queued but not yet handed to the socket.
    var bufferedByteCount: Int {
        state.lock()
        defer { state.unlock() }
        return bufferedBytes
    }

    /// Called by the session once the replay has been sent.
    func didAttach(to session: DaemonSession) {
        self.session = session
        state.lock()
        attachedSessionID = session.id
        state.unlock()
    }

    /// Called by the session when the client is no longer attached.
    func didDetach() {
        session = nil
        state.lock()
        attachedSessionID = nil
        forwardsEvents = false
        state.unlock()
    }

    init(server: DaemonServer, fd: Int32, writeBufferLimit: Int = ClientConnection.defaultWriteBufferLimit) {
        self.server = server
        self.fd = fd
        self.writeBufferLimit = writeBufferLimit
        startThreads()
    }

    // MARK: - Public API

    /// Enqueues a frame. Returns immediately; never blocks on the peer.
    func send(_ frame: DaemonFrame) {
        sendEncoded(DaemonFrameCodec.encode(frame))
    }

    /// Enqueues pre-encoded frame bytes (shared across broadcast recipients).
    func sendEncoded(_ data: Data) {
        state.lock()
        guard !closeRequested, !finishRequested, fdOpen else {
            state.unlock()
            return
        }
        outgoing.append(data)
        bufferedBytes += data.count
        let overflow = bufferedBytes > writeBufferLimit
        if overflow {
            closeRequested = true
            closeReason = "write-buffer-overflow"
            if fdOpen { Platform.shutdownBoth(fd) }
        }
        state.signal()
        let total = bufferedBytes
        state.unlock()
        if overflow {
            DaemonLog.error("client \(identity()) write buffer overflow (\(total) bytes); disconnecting it")
        }
    }

    /// Blocks until the outgoing queue drops at or below `highWaterMark`, the
    /// connection closes, or `deadline` passes.
    func waitForDrain(below highWaterMark: Int, until deadline: Date) {
        state.lock()
        defer { state.unlock() }
        while bufferedBytes > highWaterMark && !closeRequested && fdOpen {
            if !state.wait(until: deadline) { break }
        }
    }

    /// Stops immediately: pending output is dropped and the socket is shut down
    /// so both I/O threads wake up. Idempotent.
    func close(reason: String = "close") {
        state.lock()
        guard !closeRequested else {
            state.unlock()
            return
        }
        closeRequested = true
        closeReason = reason
        if fdOpen { Platform.shutdownBoth(fd) }
        state.broadcast()
        state.unlock()
    }

    /// Sends everything queued so far, then closes the socket. Used after the
    /// `exited` event so the attach client sees the event before EOF.
    func finish() {
        state.lock()
        guard !closeRequested else {
            state.unlock()
            return
        }
        finishRequested = true
        state.broadcast()
        state.unlock()
    }

    // MARK: - Threads

    private func startThreads() {
        let reader = Thread { [self] in readerLoop() }
        reader.name = "treemux-daemon-client-read"
        reader.qualityOfService = .userInitiated
        reader.start()
        let writer = Thread { [self] in writerLoop() }
        writer.name = "treemux-daemon-client-write"
        writer.qualityOfService = .userInitiated
        writer.start()
    }

    private func readerLoop() {
        var decoder = DaemonFrameCodec.Decoder()
        var buffer = [UInt8](repeating: 0, count: 65_536)
        var stopReason = "close"
        loop: while true {
            if !handshakeCompleted {
                var descriptor = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
                let ready = poll(&descriptor, 1, 5_000)
                if ready == 0 {
                    sendError(code: "handshake_timeout", message: "HELLO not received within 5 s")
                    finish()
                    stopReason = "handshake-timeout"
                    break
                }
                if ready < 0 {
                    if errno == EINTR { continue }
                    stopReason = "poll-error errno \(errno)"
                    break
                }
            }
            let n = recv(fd, &buffer, buffer.count, 0)
            if n < 0 {
                if errno == EINTR || errno == EAGAIN { continue }
                stopReason = "recv-error errno \(errno)"
                break
            }
            if n == 0 {
                stopReason = "eof"
                break
            }
            let frames: [DaemonFrame]
            do {
                frames = try buffer.withUnsafeBytes { raw in
                    try decoder.feed(UnsafeRawBufferPointer(rebasing: raw[0..<n]))
                }
            } catch {
                DaemonLog.debug("client \(identity()) sent an undecodable frame: \(error)")
                sendError(code: "bad_frame", message: "undecodable frame stream")
                finish()
                stopReason = "bad-frame"
                break
            }
            for frame in frames {
                if handle(frame) == .stop { break loop }
            }
        }
        finishReadSide(reason: stopReason)
    }

    /// Socket EOF or a local close: detach (never terminate), deregister, and
    /// let the writer flush what it can before the fd is released. When a
    /// `finish()` is pending (an ERROR reply that must reach the peer), the
    /// writer owns the shutdown after draining.
    private func finishReadSide(reason: String) {
        state.lock()
        if closeReason == nil { closeReason = reason }
        let attached = session
        if finishRequested && !closeRequested {
            state.broadcast()
        } else {
            closeRequested = true
            if fdOpen { Platform.shutdownBoth(fd) }
            state.broadcast()
        }
        state.unlock()
        server.clientDidDisconnect(self, from: attached)
        crossHost.closeAll()
        ioThreadDidExit()
    }

    private func writerLoop() {
        while true {
            state.lock()
            while outgoing.isEmpty && !closeRequested && !finishRequested { state.wait() }
            if closeRequested {
                state.unlock()
                break
            }
            let batch = outgoing
            outgoing.removeAll(keepingCapacity: true)
            let finishing = finishRequested
            state.unlock()

            var sent = 0
            var ok = true
            if batch.count == 1 {
                let data = batch[0]
                if Platform.sendAll(fd, data) {
                    sent = data.count
                } else {
                    ok = false
                }
            } else if batch.count > 1 {
                // Coalesce multiple small queued frames into fewer socket syscalls.
                var totalBytes = 0
                for data in batch { totalBytes += data.count }
                if totalBytes <= 256 * 1024 {
                    var coalesced = Data(capacity: totalBytes)
                    for data in batch { coalesced.append(data) }
                    if Platform.sendAll(fd, coalesced) {
                        sent = totalBytes
                    } else {
                        ok = false
                    }
                } else {
                    for data in batch {
                        guard Platform.sendAll(fd, data) else {
                            ok = false
                            break
                        }
                        sent += data.count
                    }
                }
            }
            state.lock()
            bufferedBytes -= sent
            state.broadcast()
            state.unlock()
            if !ok || finishing { break }
        }
        // Wake the reader (blocked in recv / poll) and tear the socket down.
        state.lock()
        closeRequested = true
        if fdOpen { Platform.shutdownBoth(fd) }
        state.broadcast()
        state.unlock()
        ioThreadDidExit()
    }

    /// The last I/O thread to leave closes the fd. Nobody touches the fd after
    /// decrementing, so the descriptor number cannot be reused under a live user.
    private func ioThreadDidExit() {
        state.lock()
        ioThreads -= 1
        if ioThreads == 0, fdOpen {
            fdOpen = false
            Sys.close(fd)
        }
        state.unlock()
    }

    // MARK: - Frame handling (reader thread)

    private func handle(_ frame: DaemonFrame) -> Outcome {
        switch frame.type {
        case .hello:
            if handshakeCompleted { return fail(code: "bad_frame", message: "duplicate HELLO") }
            return handleHello(frame)

        case .spawn:
            guard requireHandshake() else { return .stop }
            guard kind != .attach else { return forbidden("attach clients cannot spawn") }
            return handleSpawn(frame)

        case .attach:
            guard requireHandshake() else { return .stop }
            guard kind == .attach else { return forbidden("only attach clients may attach") }
            return handleAttach(frame)

        case .input:
            guard requireHandshake() else { return .stop }
            session?.input(frame.payload)
            return .continue

        case .resize:
            guard requireHandshake() else { return .stop }
            guard let message = try? DaemonMessageCoding.decode(ResizeMessage.self, from: frame.payload) else {
                return badFrame("undecodable RESIZE")
            }
            session?.resize(rows: message.rows, cols: message.cols)
            return .continue

        case .detach:
            guard requireHandshake() else { return .stop }
            session?.detach(self)
            close(reason: "detach-frame")
            return .stop


        case .meta:
            guard requireHandshake() else { return .stop }
            guard kind != .attach else { return forbidden("attach clients cannot send META") }
            guard let message = try? DaemonMessageCoding.decode(MetaMessage.self, from: frame.payload) else {
                return badFrame("undecodable META")
            }
            server.registry.session(id: message.sessionID)?.updateMeta(title: message.title, workingDirectory: message.workingDirectory)
            return .continue

        case .list:
            guard requireHandshake() else { return .stop }
            guard kind != .attach else { return forbidden("attach clients cannot list") }
            send(DaemonFrame(type: .sessions, payload: encoded(SessionsMessage(sessions: server.registry.summaries()))))
            return .continue

        case .kill:
            guard requireHandshake() else { return .stop }
            if kind == .attach {
                // A relay client (`attach --relay`) terminates its own remote
                // session through the attach connection so the local daemon
                // needs no second round trip. Any other session is forbidden.
                guard let message = try? DaemonMessageCoding.decode(KillMessage.self, from: frame.payload),
                      let own = sessionID, message.sessionID == own else {
                    return forbidden("attach clients can only kill their own session")
                }
            }
            return handleKill(frame)

        case .stop:
            guard requireHandshake() else { return .stop }
            guard kind != .attach else { return forbidden("attach clients cannot stop the server") }
            guard let message = try? DaemonMessageCoding.decode(StopMessage.self, from: frame.payload) else {
                return badFrame("undecodable STOP")
            }
            return handleStop(message)

        case .ping:
            guard requireHandshake() else { return .stop }
            send(DaemonFrame(type: .pong, payload: encoded(PongMessage())))
            return .continue

        case .pong:
            return .continue

        case .wake:
            guard requireHandshake() else { return .stop }
            guard kind != .attach else { return forbidden("attach clients cannot send WAKE") }
            server.handleWake()
            send(DaemonFrame(type: .pong, payload: encoded(PongMessage())))
            return .continue

        case .capture:
            guard requireHandshake() else { return .stop }
            guard kind != .attach else { return forbidden("attach clients cannot capture") }
            guard let message = try? DaemonMessageCoding.decode(CaptureMessage.self, from: frame.payload) else {
                return badFrame("undecodable CAPTURE")
            }
            return handleCapture(message)

        case .sendInput:
            guard requireHandshake() else { return .stop }
            guard kind != .attach else { return forbidden("attach clients cannot send input via control frame") }
            guard let message = try? DaemonMessageCoding.decode(SendInputMessage.self, from: frame.payload) else {
                return badFrame("undecodable SEND_INPUT")
            }
            return handleSendInput(message)

        case .layoutGet:
            guard requireHandshake() else { return .stop }
            guard kind != .attach else { return forbidden("attach clients cannot read layout") }
            send(DaemonFrame(type: .layoutState, payload: encoded(server.layoutStore.currentSnapshot())))
            return .continue

        case .layoutMutate:
            guard requireHandshake() else { return .stop }
            guard kind != .attach else { return forbidden("attach clients cannot mutate layout") }
            guard let message = try? DaemonMessageCoding.decode(LayoutMutateMessage.self, from: frame.payload) else {
                return badFrame("undecodable LAYOUT_MUTATE")
            }
            return handleLayoutMutate(message)

        case .forwardOpen:
            guard requireHandshake() else { return .stop }
            guard kind != .attach else { return forbidden("attach clients cannot open forwards") }
            guard let message = try? DaemonMessageCoding.decode(ForwardOpenMessage.self, from: frame.payload) else {
                return badFrame("undecodable FORWARD_OPEN")
            }
            crossHost.handleForwardOpen(message)
            return .continue

        case .forwardData:
            guard requireHandshake() else { return .stop }
            guard let message = try? DaemonMessageCoding.decode(ForwardDataMessage.self, from: frame.payload) else {
                return badFrame("undecodable FORWARD_DATA")
            }
            crossHost.handleForwardData(message)
            return .continue

        case .forwardClose:
            guard requireHandshake() else { return .stop }
            guard let message = try? DaemonMessageCoding.decode(ForwardCloseMessage.self, from: frame.payload) else {
                return badFrame("undecodable FORWARD_CLOSE")
            }
            crossHost.handleForwardClose(message)
            return .continue

        case .openRequest:
            guard requireHandshake() else { return .stop }
            guard let message = try? DaemonMessageCoding.decode(OpenRequestMessage.self, from: frame.payload) else {
                return badFrame("undecodable OPEN_REQUEST")
            }
            server.broadcastOpenRequest(message)
            send(DaemonFrame(type: .pong, payload: encoded(PongMessage())))
            return .continue

        case .fileTransferBegin:
            guard requireHandshake() else { return .stop }
            guard kind != .attach else { return forbidden("attach clients cannot transfer files") }
            guard let message = try? DaemonMessageCoding.decode(FileTransferBeginMessage.self, from: frame.payload) else {
                return badFrame("undecodable FILE_TRANSFER_BEGIN")
            }
            crossHost.handleFileTransferBegin(message)
            return .continue

        case .fileTransferChunk:
            guard requireHandshake() else { return .stop }
            guard let message = try? DaemonMessageCoding.decode(FileTransferChunkMessage.self, from: frame.payload) else {
                return badFrame("undecodable FILE_TRANSFER_CHUNK")
            }
            crossHost.handleFileTransferChunk(message)
            return .continue

        case .fileTransferEnd:
            guard requireHandshake() else { return .stop }
            guard let message = try? DaemonMessageCoding.decode(FileTransferEndMessage.self, from: frame.payload) else {
                return badFrame("undecodable FILE_TRANSFER_END")
            }
            crossHost.handleFileTransferEnd(message)
            return .continue

        default:
            return badFrame("unexpected frame \(frame.type)")
        }
    }

    private func handleHello(_ frame: DaemonFrame) -> Outcome {
        guard let hello = try? DaemonMessageCoding.decode(HelloMessage.self, from: frame.payload) else {
            return fail(code: "bad_frame", message: "undecodable HELLO")
        }
        guard hello.protocolVersion == DaemonProtocol.version else {
            return fail(code: "protocol_mismatch",
                        message: "server speaks protocol \(DaemonProtocol.version), client \(hello.protocolVersion)")
        }
        guard let kind = Kind(rawValue: hello.client) else {
            return fail(code: "bad_frame", message: "unknown client kind \(hello.client)")
        }
        // Socket peer authentication is already enforced by the kernel via
        // `Platform.peerUID(fd:)` in `DaemonServer.acceptLoop()`. `hello.uid`
        // is self-reported by the client process and legitimately differs
        // across OS boundaries on SSH Unix-socket tunnels (e.g. macOS 501 ->
        // Linux 1000), so it must not reject authenticated tunnel peers.
        state.lock()
        storedKind = kind
        peerPID = hello.pid
        state.unlock()
        if kind == .gui, let sock = hello.sshAuthSock {
            server.updateSSHAuthSock(sock)
        }
        let ack = HelloAckMessage(
            protocolVersion: DaemonProtocol.version,
            serverVersion: server.configuration.appVersion,
            serverPID: getpid(),
            features: DaemonServer.features
        )
        // HELLO_ACK is enqueued before the client becomes eligible for
        // broadcasts (the GUI's handshake expects it as the first frame).
        send(DaemonFrame(type: .helloAck, payload: encoded(ack)))
        state.lock()
        handshakeDone = true
        state.unlock()
        server.clientDidHandshake(self)
        return .continue
    }

    private func handleSpawn(_ frame: DaemonFrame) -> Outcome {
        guard let message = try? DaemonMessageCoding.decode(SpawnMessage.self, from: frame.payload) else {
            return badFrame("undecodable SPAWN")
        }
        var backend = message.backend
        if !backend.isRelay {
            // Remote tunnel SPAWN requests only supply terminal capability
            // overrides (`TERM`, `COLORTERM`, `TERM_PROGRAM`); inherit the
            // server host's own environment so the remote shell gets its
            // real `HOME`, `PATH`, `SHELL`, `USER`, and `LANG`.
            if backend.environment["HOME"] == nil || backend.environment["PATH"] == nil {
                var merged = ProcessSpawner.hygienicEnvironment(ProcessInfo.processInfo.environment, extra: [:])
                for (key, value) in backend.environment where !value.isEmpty {
                    merged[key] = value
                }
                backend.environment = merged
            }
            if backend.executable.isEmpty {
                let shell = backend.environment["SHELL"].flatMap { $0.isEmpty ? nil : $0 } ?? "/bin/sh"
                backend.executable = shell
                backend.arguments = ["-l"]
            }
        }
        do {
            let session = try server.registry.create(
                backend: backend,
                binding: message.binding,
                rows: message.rows,
                cols: message.cols,
                id: message.sessionID,
                replacesSessionID: message.replacesSessionID
            )
            send(DaemonFrame(type: .spawned, payload: encoded(SpawnedMessage(sessionID: session.id, pid: session.pid))))
        } catch {
            DaemonLog.error("spawn failed: \(error)")
            sendError(code: "spawn_failed", message: "\(error)")
        }
        return .continue
    }

    private func handleAttach(_ frame: DaemonFrame) -> Outcome {
        guard session == nil else {
            return fail(code: "bad_frame", message: "already attached on this connection")
        }
        guard let message = try? DaemonMessageCoding.decode(AttachMessage.self, from: frame.payload) else {
            return fail(code: "bad_frame", message: "undecodable ATTACH")
        }
        guard let session = server.registry.session(id: message.sessionID) else {
            // Relay clients rely on `session_gone` after a remote reboot to
            // trigger ghost auto-resume (which then seeds the restored `.snap`
            // history into the newly spawned session via `replacesSessionID`).
            let isRelayAttach = (message.forwardEvents == true)
            if !isRelayAttach, let ghost = server.registry.ghostSnapshot(id: message.sessionID) {
                DaemonSession.replayGhostSnapshot(
                    sessionID: message.sessionID,
                    emulator: ghost.emulator,
                    meta: ghost.meta,
                    to: self
                )
                return .continue
            }
            return fail(code: "session_gone", message: "no session \(message.sessionID)")
        }
        state.lock()
        forwardsEvents = message.forwardEvents ?? false
        state.unlock()
        session.attach(self, rows: message.rows, cols: message.cols)
        if let binding = message.binding { session.setBinding(binding) }
        return .continue
    }

    private func handleKill(_ frame: DaemonFrame) -> Outcome {
        guard let message = try? DaemonMessageCoding.decode(KillMessage.self, from: frame.payload) else {
            return badFrame("undecodable KILL")
        }
        guard let session = server.registry.session(id: message.sessionID) else {
            if server.registry.discardGhost(id: message.sessionID) {
                send(DaemonFrame(type: .pong, payload: encoded(PongMessage())))
                return .continue
            }
            sendError(code: "unknown_session", message: "no session \(message.sessionID)")
            return .continue
        }
        // Reply before the exit path broadcasts EVENT / SESSIONS frames so the
        // client's request/reply correlation stays intact.
        send(DaemonFrame(type: .pong, payload: encoded(PongMessage())))
        session.terminate()
        return .continue
    }

    /// `STOP`: the reply goes out first, then the server exits. With `ifIdle`
    /// the server only goes when nothing uses it; sessions that are merely
    /// finishing (the GUI kills its sessions, then asks) get a moment to do so.
    private func handleCapture(_ message: CaptureMessage) -> Outcome {
        if let session = server.registry.session(id: message.sessionID) {
            let text = session.captureText(
                includeScrollback: message.includeScrollback,
                maxLines: message.maxLines
            )
            let reply = CapturedMessage(
                sessionID: session.id,
                text: text,
                rows: session.rows,
                cols: session.cols,
                inAlternateScreen: false
            )
            send(DaemonFrame(type: .captured, payload: encoded(reply)))
            return .continue
        }
        if let ghost = server.registry.ghostSnapshot(id: message.sessionID) {
            let text = ghost.emulator.captureText(
                includeScrollback: message.includeScrollback,
                maxLines: message.maxLines
            )
            let reply = CapturedMessage(
                sessionID: message.sessionID,
                text: text,
                rows: UInt16(clamping: ghost.emulator.rows),
                cols: UInt16(clamping: ghost.emulator.cols),
                inAlternateScreen: ghost.emulator.inAlternateScreen
            )
            send(DaemonFrame(type: .captured, payload: encoded(reply)))
            return .continue
        }
        sendError(code: "unknown_session", message: "no session \(message.sessionID)")
        return .continue
    }

    private func handleSendInput(_ message: SendInputMessage) -> Outcome {
        guard let data = Data(base64Encoded: message.dataBase64) else {
            return badFrame("invalid base64 in SEND_INPUT")
        }
        guard let session = server.registry.session(id: message.sessionID), session.isAlive else {
            sendError(code: "unknown_session", message: "no alive session \(message.sessionID)")
            return .continue
        }
        session.input(data)
        send(DaemonFrame(type: .pong, payload: encoded(PongMessage())))
        return .continue
    }

    private func handleLayoutMutate(_ message: LayoutMutateMessage) -> Outcome {
        switch server.layoutStore.apply(message) {
        case .success(let snapshot):
            send(DaemonFrame(type: .layoutState, payload: encoded(snapshot)))
            server.broadcastLayout(snapshot, excluding: self)
        case .failure(let error):
            sendError(code: error.code, message: error.message)
        }
        return .continue
    }

    private func handleStop(_ message: StopMessage) -> Outcome {
        if message.ifIdle, !server.awaitIdle(excluding: self, timeout: DaemonServer.terminatingGrace) {
            sendError(code: "in_use", message: server.describeInUse(excluding: self))
            return .continue
        }
        DaemonLog.info("client \(identity()) requested \(message.ifIdle ? "an idle" : "a") stop")
        send(DaemonFrame(type: .pong, payload: encoded(PongMessage())))
        finish()
        waitForWriterToFlush()
        server.shutdownAndExit(reason: message.ifIdle ? "stop (idle)" : "stop")
        return .stop
    }

    /// Blocks the reader thread until the writer has drained and closed the
    /// socket (see `finish()`), so the last reply is on the wire before the
    /// process exits. Bounded; the writer normally needs a few milliseconds.
    private func waitForWriterToFlush(timeout: TimeInterval = 1) {
        state.lock()
        if !closeRequested { _ = state.wait(until: Date().addingTimeInterval(timeout)) }
        state.unlock()
    }

    // MARK: - Replies

    private func requireHandshake() -> Bool {
        guard handshakeCompleted else {
            _ = fail(code: "bad_frame", message: "HELLO required first")
            return false
        }
        return true
    }

    /// Replies with ERROR and closes after the reply has been flushed.
    private func fail(code: String, message: String) -> Outcome {
        DaemonLog.debug("client \(identity()) rejected: \(code) \(message)")
        sendError(code: code, message: message)
        finish()
        return .stop
    }

    private func forbidden(_ message: String) -> Outcome {
        sendError(code: "forbidden", message: message)
        return .continue
    }

    private func badFrame(_ message: String) -> Outcome {
        DaemonLog.debug("client \(identity()) bad frame: \(message)")
        sendError(code: "bad_frame", message: message)
        return .continue
    }

    private func sendError(code: String, message: String) {
        send(DaemonFrame(type: .error, payload: encoded(ErrorMessage(code: code, message: message))))
    }

    private func encoded<T: Encodable>(_ value: T) -> Data {
        (try? DaemonMessageCoding.encode(value)) ?? Data()
    }

    /// Short identity for logs: kind, fd, peer pid and, for attach clients,
    /// the session; plus why the connection ended once it did.
    func identity() -> String {
        state.lock()
        let kindName = storedKind?.rawValue ?? "unhandshaked"
        let session = attachedSessionID
        let peer = peerPID
        let reason = closeReason
        state.unlock()
        var text = "\(kindName) fd \(fd) pid \(peer)"
        if let session { text += " session \(session)" }
        if let reason { text += " (\(reason))" }
        return text
    }
}
