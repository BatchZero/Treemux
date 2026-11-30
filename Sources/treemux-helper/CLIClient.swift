//
//  CLIClient.swift
//  treemux-helper
//
//  Minimal synchronous control client for the one-shot subcommands
//  (`list`, `kill`, `ping`, `spawn`): connect, HELLO, send one frame, await
//  one frame, close. The handshake mirrors the GUI's `DaemonControlClient`:
//  `HELLO{protocolVersion, clientVersion, pid, uid, client}` then `HELLO_ACK`
//  or `ERROR`.
//

#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#else
import Musl
#endif
import Foundation

final class CLIClient {

    struct Options {
        var socketPath: String
        var client: String = "cli"
        var clientVersion: String
        var timeout: TimeInterval = 5
    }

    enum ClientError: Error, CustomStringConvertible {
        case connectFailed(String, Int32)
        case handshakeFailed(code: String, message: String)
        case protocolMismatch(server: Int, client: Int)
        case timeout
        case closed
        case serverError(code: String, message: String)
        case unexpectedFrame(DaemonFrameType)
        case writeFailed

        var description: String {
            switch self {
            case .connectFailed(let path, let code):
                return "cannot connect to \(path): \(String(cString: strerror(code)))"
            case .handshakeFailed(let code, let message):
                return "handshake rejected (\(code)): \(message)"
            case .protocolMismatch(let server, let client):
                return "protocol mismatch (server \(server), client \(client))"
            case .timeout:
                return "the daemon did not answer in time"
            case .closed:
                return "the daemon closed the connection"
            case .serverError(let code, let message):
                return "\(code): \(message)"
            case .unexpectedFrame(let type):
                return "unexpected frame \(type)"
            case .writeFailed:
                return "cannot write to the daemon socket"
            }
        }
    }

    private let options: Options
    private var fd: Int32 = -1
    private var decoder = DaemonFrameCodec.Decoder()
    private(set) var ack: HelloAckMessage?

    init(options: Options) {
        self.options = options
    }

    deinit {
        close()
    }

    // MARK: - Connection

    /// Connects and performs the HELLO handshake.
    func connect() throws -> HelloAckMessage {
        fd = try openSocket()
        let hello = HelloMessage(
            protocolVersion: DaemonProtocol.version,
            clientVersion: options.clientVersion,
            pid: getpid(),
            uid: getuid(),
            client: options.client
        )
        try send(DaemonFrame(type: .hello, payload: Self.encoded(hello)))
        let frame = try receive(expecting: [.helloAck], within: options.timeout)
        guard let message = try? DaemonMessageCoding.decode(HelloAckMessage.self, from: frame.payload) else {
            throw ClientError.closed
        }
        guard message.protocolVersion == DaemonProtocol.version else {
            throw ClientError.protocolMismatch(server: message.protocolVersion, client: DaemonProtocol.version)
        }
        ack = message
        return message
    }

    func send(_ frame: DaemonFrame) throws {
        let data = DaemonFrameCodec.encode(frame)
        var offset = 0
        let ok = data.withUnsafeBytes { (raw: UnsafeRawBufferPointer) -> Bool in
            guard let base = raw.bindMemory(to: UInt8.self).baseAddress else { return false }
            while offset < data.count {
                let n = Sys.send(fd, base + offset, data.count - offset, 0)
                if n <= 0 {
                    if errno == EINTR { continue }
                    return false
                }
                offset += n
            }
            return true
        }
        guard ok else { throw ClientError.writeFailed }
    }

    /// Sends a frame and waits for the next frame of an expected type. Events
    /// and unsolicited SESSIONS broadcasts are skipped; an ERROR frame throws.
    func request(_ frame: DaemonFrame, expecting types: Set<DaemonFrameType>) throws -> DaemonFrame {
        try send(frame)
        return try receive(expecting: types, within: options.timeout)
    }

    /// Waits up to `timeout` for a frame of one of `types`.
    func receive(expecting types: Set<DaemonFrameType>, within timeout: TimeInterval) throws -> DaemonFrame {
        let deadline = Date().addingTimeInterval(timeout)
        var buffer = [UInt8](repeating: 0, count: 65_536)
        while true {
            var descriptor = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
            let remaining = max(0, deadline.timeIntervalSinceNow)
            let ready = poll(&descriptor, 1, Int32((remaining * 1000).rounded()))
            if ready == 0 { throw ClientError.timeout }
            if ready < 0 {
                if errno == EINTR { continue }
                throw ClientError.closed
            }
            let n = recv(fd, &buffer, buffer.count, 0)
            if n < 0 {
                if errno == EINTR { continue }
                throw ClientError.closed
            }
            if n == 0 { throw ClientError.closed }
            let frames: [DaemonFrame]
            do {
                frames = try decoder.feed(Data(buffer[0..<n]))
            } catch {
                throw ClientError.closed
            }
            for frame in frames {
                if types.contains(frame.type) { return frame }
                if frame.type == .error {
                    let message = try? DaemonMessageCoding.decode(ErrorMessage.self, from: frame.payload)
                    throw ClientError.serverError(code: message?.code ?? "error", message: message?.message ?? "request failed")
                }
            }
        }
    }

    /// Waits up to `timeout` for the next frame of ANY type (events included).
    /// Throws `ClientError.timeout` when nothing arrives; `.closed` on EOF.
    func receiveNext(within timeout: TimeInterval) throws -> DaemonFrame {
        let deadline = Date().addingTimeInterval(timeout)
        var buffer = [UInt8](repeating: 0, count: 65_536)
        while true {
            var descriptor = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
            let remaining = max(0, deadline.timeIntervalSinceNow)
            let ready = poll(&descriptor, 1, Int32((remaining * 1000).rounded()))
            if ready == 0 { throw ClientError.timeout }
            if ready < 0 {
                if errno == EINTR { continue }
                throw ClientError.closed
            }
            let n = recv(fd, &buffer, buffer.count, 0)
            if n < 0 {
                if errno == EINTR { continue }
                throw ClientError.closed
            }
            if n == 0 { throw ClientError.closed }
            return try decoder.feed(Data(buffer[0..<n])).first ?? DaemonFrame(type: .pong, payload: Data())
        }
    }

    func close() {
        guard fd >= 0 else { return }
        Platform.shutdownBoth(fd)
        Sys.close(fd)
        fd = -1
    }

    // MARK: - Socket

    private func openSocket() throws -> Int32 {
        let fd = Platform.unixStreamSocket()
        guard fd >= 0 else { throw ClientError.connectFailed(options.socketPath, errno) }
        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        let bytes = Array(options.socketPath.utf8)
        guard bytes.count < MemoryLayout.size(ofValue: addr.sun_path) else {
            Sys.close(fd)
            throw ClientError.connectFailed(options.socketPath, 0)
        }
        withUnsafeMutableBytes(of: &addr.sun_path) { $0.copyBytes(from: bytes) }
        let length = socklen_t(MemoryLayout<sockaddr_un>.size)
        let connected = withUnsafePointer(to: &addr) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { Sys.connect(fd, $0, length) == 0 }
        }
        guard connected else {
            let savedErrno = errno
            Sys.close(fd)
            throw ClientError.connectFailed(options.socketPath, savedErrno)
        }
        return fd
    }

    private static func encoded<T: Encodable>(_ value: T) -> Data {
        (try? DaemonMessageCoding.encode(value)) ?? Data()
    }
}

// MARK: - Output helpers

enum CLIOutput {
    /// Pretty JSON (sorted keys, readable slashes) on stdout.
    static func printJSON<T: Encodable>(_ value: T) {
        guard let data = try? DaemonMessageCoding.encode(value),
              let object = try? JSONSerialization.jsonObject(with: data),
              let pretty = try? JSONSerialization.data(withJSONObject: object, options: [.prettyPrinted, .withoutEscapingSlashes, .sortedKeys]),
              let text = String(data: pretty, encoding: .utf8) else {
            FileHandle.standardOutput.write(Data("{}\n".utf8))
            return
        }
        FileHandle.standardOutput.write(Data((text + "\n").utf8))
    }

    /// Single-line JSON (sorted keys) for streaming output (`events`).
    static func printJSONLine<T: Encodable>(_ value: T) {
        guard let data = try? DaemonMessageCoding.encode(value),
              let object = try? JSONSerialization.jsonObject(with: data),
              let compact = try? JSONSerialization.data(withJSONObject: object, options: [.withoutEscapingSlashes, .sortedKeys]),
              let text = String(data: compact, encoding: .utf8) else {
            FileHandle.standardOutput.write(Data("{}\n".utf8))
            return
        }
        FileHandle.standardOutput.write(Data((text + "\n").utf8))
    }

    static func stderr(_ message: String) {
        FileHandle.standardError.write(Data((message + "\n").utf8))
    }
}
