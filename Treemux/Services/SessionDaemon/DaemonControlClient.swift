//
//  DaemonControlClient.swift
//  Treemux
//

import Darwin
import Foundation

/// One persistent connection from the GUI to the session daemon, used for
/// control traffic (SPAWN / KILL / LIST / META / PING) and for receiving
/// `EVENT` frames for every session (the daemon broadcasts them to all GUI
/// control clients, since attach clients can only carry raw PTY bytes).
///
/// Reads happen on a dedicated thread; writes are serialized by the
/// one-in-flight request queue. Responses are matched to requests by order
/// (the protocol carries no request id).
@MainActor
final class DaemonControlClient: NSObject {
    enum State: Equatable {
        case idle
        case connecting
        case ready(serverVersion: String, serverPID: Int32, features: [String])
        case failed(String)
    }

    private(set) var state: State = .idle
    var isConnected: Bool {
        if case .ready = state { return true }
        return false
    }

    /// Version advertised by the running server in `HELLO_ACK`.
    var serverVersion: String? {
        if case .ready(let version, _, _) = state { return version }
        return nil
    }

    /// Process identifier of the running server advertised in `HELLO_ACK`.
    var serverPID: Int32? {
        if case .ready(_, let pid, _) = state { return pid }
        return nil
    }

    /// Features the daemon advertised in `HELLO_ACK`; empty before the
    /// handshake (an older daemon still running after an app update lacks the
    /// newer ones, so callers gate optional frames on this).
    var features: [String] {
        if case .ready(_, _, let features) = state { return features }
        return []
    }

    func supports(feature: String) -> Bool {
        features.contains(feature)
    }

    /// Daemon-side events for any session (live, or replayed after attach).
    var onEvent: ((DaemonEventMessage) -> Void)?
    /// Called whenever an established connection drops (daemon exit / idle timeout).
    var onDisconnect: (() -> Void)?
    /// Unsolicited `SESSIONS` broadcasts (the daemon pushes these on changes).
    var onSessions: (([SessionSummary]) -> Void)?
    /// Unsolicited `LAYOUT_STATE` broadcasts when another client mutates server layout.
    var onLayoutState: ((ServerLayoutSnapshot) -> Void)?
    /// Unsolicited `OPEN_REQUEST` broadcasts from remote `treemux-helper open`.
    var onOpenRequest: ((OpenRequestMessage) -> Void)?

    private let socketPath: String
    private let clientVersion: String
    private var fd: Int32 = -1
    private var readThread: Thread?
    private let writeQueue = DispatchQueue(label: "treemux.daemon-control.write", qos: .userInitiated)
    private var pendingFireAndForgetWrites = 0
    private static let maxPendingFireAndForgetWrites = 64
    private static let sendTimeoutSeconds: Int = 5
    private var pending: PendingRequest?
    private var requestQueue: [() -> Void] = []
    private var isRequestInFlight = false
    private let requestTimeout: TimeInterval

    private struct PendingRequest {
        let continuation: CheckedContinuation<Data, Error>
        let timeoutWork: DispatchWorkItem
        /// Frame type the request expects; unsolicited broadcasts of other
        /// types (e.g. `sessions`) must not be mistaken for the reply.
        let expectation: DaemonFrameType
    }

    init(socketPath: String, clientVersion: String, requestTimeout: TimeInterval = 10) {
        self.socketPath = socketPath
        self.clientVersion = clientVersion
        self.requestTimeout = requestTimeout
        super.init()
    }

    // MARK: - Connection

    /// Connects and performs the HELLO handshake on the same socket that is
    /// then kept as the control connection. Throws when the socket is
    /// missing / refused, the daemon does not answer in time, or the
    /// protocol versions are incompatible.
    func connect(timeout: TimeInterval = 3) async throws {
        if isConnected { return }
        state = .connecting
        let hello = try DaemonMessageCoding.encode(HelloMessage(
            protocolVersion: DaemonProtocol.version,
            clientVersion: clientVersion,
            pid: ProcessInfo.processInfo.processIdentifier,
            uid: getuid(),
            client: "gui",
            sshAuthSock: ProcessInfo.processInfo.environment["SSH_AUTH_SOCK"]
        ))
        let path = socketPath
        let result: (fd: Int32, ack: Data) = try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                continuation.resume(with: Self.handshake(path: path, hello: hello, timeout: timeout))
            }
        }
        fd = result.fd
        let ack = try DaemonMessageCoding.decode(HelloAckMessage.self, from: result.ack)
        guard ack.protocolVersion == DaemonProtocol.version else {
            close()
            state = .failed("protocol mismatch")
            throw DaemonControlError.protocolMismatch(server: ack.protocolVersion, client: DaemonProtocol.version)
        }
        state = .ready(serverVersion: ack.serverVersion, serverPID: ack.serverPID, features: ack.features)
        startReadLoop()
    }

    /// Closes the connection (idempotent). Never touches the daemon itself.
    func close() {
        closeSocketFD()
        readThread = nil
        failPending(DaemonControlError.closed)
        state = .idle
    }

    /// Shuts down the descriptor immediately to unblock any pending recv/send,
    /// then closes it on `writeQueue` so an in-flight background write can never
    /// race with descriptor reuse.
    private func closeSocketFD() -> Bool {
        let current = fd
        fd = -1
        pendingFireAndForgetWrites = 0
        guard current >= 0 else { return false }
        _ = Darwin.shutdown(current, SHUT_RDWR)
        writeQueue.async {
            Darwin.close(current)
        }
        return true
    }

    // MARK: - Requests

    /// Sends a control frame and awaits the next frame of `expecting`.
    /// Requests are serialized: later callers wait for earlier ones.
    func request<T: Decodable>(_ frame: DaemonFrame, expecting: DaemonFrameType, as type: T.Type) async throws -> T {
        let payload: Data = try await withCheckedThrowingContinuation { continuation in
            enqueue {
                let current = self.fd
                guard current >= 0 else {
                    continuation.resume(throwing: DaemonControlError.notConnected)
                    self.finishRequest()
                    return
                }
                // Arm `pending` before dispatching the background write so a
                // fast reply from the daemon can never beat registration.
                let work = DispatchWorkItem { [weak self] in
                    self?.resolvePending(.failure(DaemonControlError.timeout))
                }
                self.pending = PendingRequest(continuation: continuation, timeoutWork: work, expectation: expecting)
                DispatchQueue.main.asyncAfter(deadline: .now() + self.requestTimeout, execute: work)

                let encoded = DaemonFrameCodec.encode(frame)
                self.writeQueue.async { [weak self] in
                    let ok = Self.sendAll(current, encoded)
                    if !ok {
                        DispatchQueue.main.async { [weak self] in
                            guard let self, self.fd == current else { return }
                            self.handleDisconnect()
                        }
                    }
                }
            }
        }
        return try DaemonMessageCoding.decode(T.self, from: payload)
    }

    /// Fire-and-forget control frame (META, PING). Performed on `writeQueue` so
    /// a stalled daemon can never block the main thread.
    func send(_ frame: DaemonFrame) {
        let current = fd
        guard current >= 0 else { return }
        guard pendingFireAndForgetWrites < Self.maxPendingFireAndForgetWrites else { return }
        pendingFireAndForgetWrites += 1
        let encoded = DaemonFrameCodec.encode(frame)
        writeQueue.async { [weak self] in
            let ok = Self.sendAll(current, encoded)
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                if self.pendingFireAndForgetWrites > 0 {
                    self.pendingFireAndForgetWrites -= 1
                }
                if !ok, self.fd == current {
                    self.handleDisconnect()
                }
            }
        }
    }

    private func enqueue(_ body: @escaping () -> Void) {
        requestQueue.append(body)
        drainQueue()
    }

    private func drainQueue() {
        guard !isRequestInFlight, pending == nil, !requestQueue.isEmpty else { return }
        isRequestInFlight = true
        requestQueue.removeFirst()()
    }

    private func finishRequest() {
        isRequestInFlight = false
        drainQueue()
    }

    // MARK: - Read loop

    private func startReadLoop() {
        let current = fd
        let thread = Thread { [weak self] in self?.readLoop(fd: current) }
        thread.name = "treemux.daemon-control"
        thread.qualityOfService = .userInitiated
        readThread = thread
        thread.start()
    }

    /// Blocking read loop on the dedicated thread. Exits when the socket is
    /// closed by either side; all state mutations hop back to the main actor.
    nonisolated private func readLoop(fd: Int32) {
        var localDecoder = DaemonFrameCodec.Decoder()
        var buffer = [UInt8](repeating: 0, count: 65_536)
        while true {
            let n = Darwin.recv(fd, &buffer, buffer.count, 0)
            guard n > 0 else {
                DispatchQueue.main.async { [weak self] in self?.handleDisconnect() }
                return
            }
            let frames: [DaemonFrame]
            do {
                frames = try buffer.withUnsafeBytes { raw in
                    try localDecoder.feed(UnsafeRawBufferPointer(rebasing: raw[0..<n]))
                }
            } catch {
                DispatchQueue.main.async { [weak self] in self?.handleDisconnect() }
                return
            }
            DispatchQueue.main.async { [weak self] in self?.handleFrames(frames) }
        }
    }

    private func handleFrames(_ frames: [DaemonFrame]) {
        for frame in frames {
            switch frame.type {
            case .event:
                if let event = try? DaemonMessageCoding.decode(DaemonEventMessage.self, from: frame.payload) {
                    onEvent?(event)
                }
            case .error:
                if let message = try? DaemonMessageCoding.decode(ErrorMessage.self, from: frame.payload) {
                    resolvePending(.failure(DaemonControlError.serverError(code: message.code, message: message.message)))
                } else {
                    resolvePending(.failure(DaemonControlError.unexpectedFrame(.error)))
                }
            case .ping:
                send(DaemonFrame(type: .pong, payload: (try? DaemonMessageCoding.encode(PongMessage())) ?? Data()))
            case .sessions:
                // If a LIST request is awaiting this frame, resolve it once and
                // let the caller decode and apply it (avoids double JSON decoding
                // and double `@Observable` writes). Otherwise treat as unsolicited broadcast.
                if pending?.expectation == .sessions {
                    resolvePending(expecting: .sessions, .success(frame.payload))
                } else if let message = try? DaemonMessageCoding.decode(SessionsMessage.self, from: frame.payload) {
                    onSessions?(message.sessions)
                }
            case .layoutState:
                if pending?.expectation == .layoutState {
                    resolvePending(expecting: .layoutState, .success(frame.payload))
                } else if let snapshot = try? DaemonMessageCoding.decode(ServerLayoutSnapshot.self, from: frame.payload) {
                    onLayoutState?(snapshot)
                }
            case .openRequest:
                if let req = try? DaemonMessageCoding.decode(OpenRequestMessage.self, from: frame.payload) {
                    onOpenRequest?(req)
                }
            default:
                resolvePending(expecting: frame.type, .success(frame.payload))
            }
        }
    }

    private func resolvePending(_ result: Result<Data, Error>) {
        resolvePending(expecting: nil, result)
    }

    /// Resolves the pending request only when it expects `type` (failures always
    /// resolve). Unsolicited frames of other types are ignored.
    private func resolvePending(expecting type: DaemonFrameType?, _ result: Result<Data, Error>) {
        guard let request = pending else { return }
        if case .success = result, let type, request.expectation != type { return }
        pending = nil
        request.timeoutWork.cancel()
        request.continuation.resume(with: result)
        finishRequest()
    }

    private func failPending(_ error: Error) {
        resolvePending(.failure(error))
        let queued = requestQueue
        requestQueue.removeAll()
        isRequestInFlight = false
        // Requests that never started fail immediately through their own path:
        // they were queued as closures, so re-run them against a closed socket.
        for body in queued {
            isRequestInFlight = true
            body()
        }
    }

    private func handleDisconnect() {
        let wasConnected = closeSocketFD()
        failPending(DaemonControlError.closed)
        if wasConnected {
            state = .idle
            onDisconnect?()
        }
    }

    // MARK: - Socket helpers (background thread)

    nonisolated private static func handshake(
        path: String,
        hello: Data,
        timeout: TimeInterval
    ) -> Result<(fd: Int32, ack: Data), Error> {
        guard let fd = openSocket(at: path) else {
            return .failure(DaemonControlError.closed)
        }
        guard sendAll(fd, DaemonFrameCodec.encode(DaemonFrame(type: .hello, payload: hello))) else {
            Darwin.close(fd)
            return .failure(DaemonControlError.closed)
        }
        var decoder = DaemonFrameCodec.Decoder()
        var chunk = [UInt8](repeating: 0, count: 65_536)
        let deadline = Date().addingTimeInterval(timeout)
        while true {
            let remaining = deadline.timeIntervalSinceNow
            if remaining <= 0 { break }
            var pfd = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
            let ms = Int32(min(Double(Int32.max), max(1, (remaining * 1000).rounded(.up))))
            let ready = Darwin.poll(&pfd, 1, ms)
            if ready == 0 { break }
            if ready < 0 {
                if errno == EINTR { continue }
                Darwin.close(fd)
                return .failure(DaemonControlError.closed)
            }
            let n = Darwin.recv(fd, &chunk, chunk.count, 0)
            if n < 0 && errno == EINTR { continue }
            guard n > 0 else {
                Darwin.close(fd)
                return .failure(DaemonControlError.closed)
            }
            do {
                let frames = try chunk.withUnsafeBytes { raw in
                    try decoder.feed(UnsafeRawBufferPointer(rebasing: raw[0..<n]))
                }
                guard let first = frames.first else { continue }
                switch first.type {
                case .helloAck:
                    return .success((fd, first.payload))
                case .error:
                    Darwin.close(fd)
                    if let message = try? DaemonMessageCoding.decode(ErrorMessage.self, from: first.payload) {
                        return .failure(DaemonControlError.serverError(code: message.code, message: message.message))
                    }
                    return .failure(DaemonControlError.unexpectedFrame(.error))
                default:
                    Darwin.close(fd)
                    return .failure(DaemonControlError.unexpectedFrame(first.type))
                }
            } catch {
                Darwin.close(fd)
                return .failure(error)
            }
        }
        Darwin.close(fd)
        return .failure(DaemonControlError.timeout)
    }

    nonisolated private static func openSocket(at path: String) -> Int32? {
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { return nil }
        var noSigPipe: Int32 = 1
        _ = setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &noSigPipe, socklen_t(MemoryLayout<Int32>.size))
        var sendTimeout = timeval(tv_sec: sendTimeoutSeconds, tv_usec: 0)
        _ = setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &sendTimeout, socklen_t(MemoryLayout<timeval>.size))
        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        let bytes = Array(path.utf8)
        guard bytes.count < MemoryLayout.size(ofValue: addr.sun_path) else {
            Darwin.close(fd)
            return nil
        }
        withUnsafeMutableBytes(of: &addr.sun_path) { dest in
            dest.copyBytes(from: bytes)
        }
        let length = socklen_t(MemoryLayout<sockaddr_un>.size)
        let connected = withUnsafePointer(to: &addr) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { sa in
                Darwin.connect(fd, sa, length) == 0
            }
        }
        guard connected else {
            Darwin.close(fd)
            return nil
        }
        return fd
    }

    nonisolated private static func sendAll(_ fd: Int32, _ data: Data) -> Bool {
        var offset = 0
        let total = data.count
        return data.withUnsafeBytes { raw -> Bool in
            guard let base = raw.bindMemory(to: UInt8.self).baseAddress else { return false }
            while offset < total {
                let n = Darwin.send(fd, base + offset, total - offset, 0)
                if n <= 0 {
                    if errno == EINTR { continue }
                    return false
                }
                offset += n
            }
            return true
        }
    }
}
