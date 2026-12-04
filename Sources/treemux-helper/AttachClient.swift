//
//  main-attach.swift
//  treemux-helper
//
//  `treemux-helper attach <sessionID>` — the byte pump libghostty runs inside
//  its own PTY (PTY #1). stdin bytes become INPUT frames, OUTPUT frames are
//  written to stdout, SIGWINCH becomes RESIZE. The session itself (PTY #2)
//  is owned by the daemon; this process never signals it.
//
//  Lifecycle contract with the daemon (research report §6.4):
//  - stdin EOF / SIGTERM / SIGHUP → send DETACH and exit 0 (never kill).
//  - socket closed by the daemon after an `exited` event → exit with the
//    session's exit code so libghostty reports a normal child exit.
//  - socket closed without `exited` (daemon gone) → exit 1.
//

#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#else
import Musl
#endif
import Foundation

enum AttachClient {
    struct Options {
        var sessionID: UUID
        var socketPath: String
        var stateDirectory: URL
    }

    static func run(arguments: [String]) -> Int32 {
        let options: Options
        do {
            options = try parse(arguments)
        } catch {
            FileHandle.standardError.write(Data("treemux-helper attach: \(error.localizedDescription)\n".utf8))
            return 2
        }
        return AttachRunner(options: options).run()
    }

    private struct UsageError: Error, CustomStringConvertible {
        let description: String
    }

    private static func parse(_ arguments: [String]) throws -> Options {
        var sessionID: UUID?
        var socketPath: String?
        var stateDirectory = DaemonPaths.defaultStateDirectory(debug: false)
        var index = 0
        while index < arguments.count {
            switch arguments[index] {
            case "--socket":
                index += 1
                guard index < arguments.count else { throw UsageError(description: "--socket needs a path") }
                socketPath = arguments[index]
            case "--state-dir":
                index += 1
                guard index < arguments.count else { throw UsageError(description: "--state-dir needs a path") }
                stateDirectory = URL(fileURLWithPath: arguments[index], isDirectory: true)
            case "--debug":
                stateDirectory = DaemonPaths.defaultStateDirectory(debug: true)
            default:
                guard sessionID == nil, let id = UUID(uuidString: arguments[index]) else {
                    throw UsageError(description: "unexpected argument \(arguments[index])")
                }
                sessionID = id
            }
            index += 1
        }
        guard let sessionID else { throw UsageError(description: "usage: treemux-helper attach <sessionID> [--state-dir <dir>]") }
        return Options(
            sessionID: sessionID,
            socketPath: socketPath ?? DaemonPaths.socketURL(stateDirectory: stateDirectory).path,
            stateDirectory: stateDirectory
        )
    }
}

/// Owns the socket and the pump loops for one attach session.
private final class AttachRunner {
    private let options: AttachClient.Options
    private var socketFD: Int32 = -1
    private var exitCode: Int32? = nil
    private var sawExit = false
    private var resizePending = false
    private var terminateRequested = false
    private var decoder = DaemonFrameCodec.Decoder()
    private var stdinRawApplied = false
    private var originalTermios = termios()
    private var stdinBuffer = [UInt8](repeating: 0, count: 65_536)
    private var recvBuffer = [UInt8](repeating: 0, count: 65_536)
    private let writeLock = NSLock()

    // Diagnostics (`<state>/server/attach.log`): why every attach client
    // started and stopped, so a pane that silently lost its terminal can be
    // diagnosed after the fact. Nothing here goes to stderr, because stderr
    // is the terminal itself.
    private let startedAt = Date()
    private var attachedAt: Date?
    private var replayBytes: UInt64 = 0
    private var attachLogFD: Int32 = -1
    /// Set on every pump exit path; what `attach.log` records.
    private var exitReason: AttachExitReason?

    // Shared with the signal handlers (async-signal-safe flags only).
    private static var sigwinchFlag: Int32 = 0
    private static var sigtermFlag: Int32 = 0

    init(options: AttachClient.Options) {
        self.options = options
    }

    func run() -> Int32 {
        signal(SIGPIPE, SIG_IGN)
        installSignalHandlers()
        openAttachLog()
        logAttach("start", [
            "ppid": String(getppid()),
            "helper": BundleHelperVersion.string,
            "state": options.stateDirectory.path,
        ])

        guard setRawMode(), let size = currentWindowSize() else {
            stderr("attach: stdin is not a tty")
            logExit(code: 2, reason: .failed("stdin is not a tty"))
            return 2
        }

        do {
            try connect()
            try handshake()
            let attach = try DaemonMessageCoding.encode(AttachMessage(
                sessionID: options.sessionID,
                rows: size.rows,
                cols: size.cols,
                binding: nil
            ))
            try send(DaemonFrame(type: .attach, payload: attach))
        } catch {
            stderr("attach: \(error.localizedDescription)")
            restoreTermios()
            logExit(code: 2, reason: .failed(describe(error)))
            return 2
        }

        let result = pump()
        restoreTermios()
        logExit(code: result, reason: exitReason ?? .failed("pump ended without a reason"))
        return result
    }

    // MARK: - Attach log

    private func openAttachLog() {
        guard DaemonPaths.ensureServerDirectory(stateDirectory: options.stateDirectory) != nil else { return }
        let path = DaemonPaths.attachLogURL(stateDirectory: options.stateDirectory).path
        attachLogFD = open(path, O_WRONLY | O_CREAT | O_APPEND | O_CLOEXEC, mode_t(0o600))
    }

    /// Appends one line; a missing / unwritable log is never fatal.
    private func logAttach(_ event: String, _ fields: [String: String]) {
        guard attachLogFD >= 0 else { return }
        var all = fields
        all["pid"] = String(getpid())
        if let attachedAt {
            all["sinceAttach"] = String(format: "%.3f", Date().timeIntervalSince(attachedAt))
        }
        all["uptime"] = String(format: "%.3f", Date().timeIntervalSince(startedAt))
        let line = AttachLog.format(
            timestamp: Self.timestampFormatter.string(from: Date()),
            pid: getpid(),
            sessionID: options.sessionID,
            event: event,
            fields: all
        ) + "\n"
        _ = Data(line.utf8).withUnsafeBytes { raw -> Int in
            guard let base = raw.bindMemory(to: UInt8.self).baseAddress else { return 0 }
            return Sys.write(attachLogFD, base, raw.count)
        }
    }

    private static let timestampFormatter: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter
    }()

    private func logExit(code: Int32, reason: AttachExitReason) {
        var fields = [
            "code": String(code),
            "reason": reason.logValue,
        ]
        if attachedAt != nil {
            fields["replay"] = String(replayBytes)
        }
        logAttach("exit", fields)
        if attachLogFD >= 0 {
            Sys.close(attachLogFD)
            attachLogFD = -1
        }
    }

    private func describe(_ error: Error) -> String {
        // `DaemonControlError` has no custom description; `closed`, `timeout`,
        // `serverError(code:..., message:...)` are informative enough as-is.
        if error is DaemonControlError { return String(describing: error) }
        return error.localizedDescription
    }

    // MARK: - Terminal I/O

    private func setRawMode() -> Bool {
        guard isatty(STDIN_FILENO) == 1 else { return false }
        guard tcgetattr(STDIN_FILENO, &originalTermios) == 0 else { return false }
        var raw = originalTermios
        cfmakeraw(&raw)
        guard tcsetattr(STDIN_FILENO, TCSANOW, &raw) == 0 else { return false }
        stdinRawApplied = true
        return true
    }

    private func restoreTermios() {
        guard stdinRawApplied else { return }
        _ = tcsetattr(STDIN_FILENO, TCSANOW, &originalTermios)
    }

    private func currentWindowSize() -> (rows: UInt16, cols: UInt16)? {
        var size = winsize()
        guard Platform.ioctl(STDIN_FILENO, UInt(TIOCGWINSZ), &size) == 0 else { return nil }
        // A fresh pty may report 0x0 until the host sets it; fall back to a
        // sane default so the attach still starts.
        return (max(size.ws_row, 24), max(size.ws_col, 80))
    }

    // MARK: - Socket

    private func connect() throws {
        socketFD = Platform.unixStreamSocket()
        guard socketFD >= 0 else { throw DaemonControlError.closed }
        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        let bytes = Array(options.socketPath.utf8)
        guard bytes.count < MemoryLayout.size(ofValue: addr.sun_path) else { throw DaemonControlError.closed }
        withUnsafeMutableBytes(of: &addr.sun_path) { $0.copyBytes(from: bytes) }
        let length = socklen_t(MemoryLayout<sockaddr_un>.size)
        let connected = withUnsafePointer(to: &addr) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { Sys.connect(socketFD, $0, length) == 0 }
        }
        guard connected else { throw DaemonControlError.closed }
    }

    private func handshake() throws {
        let hello = try DaemonMessageCoding.encode(HelloMessage(
            protocolVersion: DaemonProtocol.version,
            clientVersion: BundleHelperVersion.string,
            pid: ProcessInfo.processInfo.processIdentifier,
            uid: getuid(),
            client: "attach"
        ))
        try send(DaemonFrame(type: .hello, payload: hello))
        let deadline = Date().addingTimeInterval(5)
        var buffer = Data()
        while Date() < deadline {
            let frames = try readFrames(into: &buffer)
            for frame in frames {
                switch frame.type {
                case .helloAck:
                    return
                case .error:
                    let message = try? DaemonMessageCoding.decode(ErrorMessage.self, from: frame.payload)
                    throw DaemonControlError.serverError(code: message?.code ?? "error", message: message?.message ?? "handshake failed")
                default:
                    continue
                }
            }
        }
        throw DaemonControlError.timeout
    }

    private func readFrames(into buffer: inout Data) throws -> [DaemonFrame] {
        let n = recv(socketFD, &recvBuffer, recvBuffer.count, 0)
        guard n > 0 else { throw DaemonControlError.closed }
        buffer.append(contentsOf: recvBuffer[0..<n])
        let frames = try decoder.feed(buffer)
        buffer.removeAll(keepingCapacity: true)
        return frames
    }

    private func send(_ frame: DaemonFrame) throws {
        let data = DaemonFrameCodec.encode(frame)
        let ok = data.withUnsafeBytes { raw -> Bool in
            guard let base = raw.bindMemory(to: UInt8.self).baseAddress else { return false }
            var offset = 0
            while offset < data.count {
                let n = Sys.send(socketFD, base + offset, data.count - offset, 0)
                if n <= 0 {
                    if errno == EINTR { continue }
                    return false
                }
                offset += n
            }
            return true
        }
        guard ok else { throw DaemonControlError.closed }
    }

    // MARK: - Pump

    /// Output not yet written to stdout (libghostty reads PTY #1 at its own
    /// pace; a slow reader must never block input processing or signal handling).
    private var pendingOutput = Data()
    private var pendingOutputOffset = 0
    private static let maxPendingOutput = 8 * 1024 * 1024

    private var hasPendingOutput: Bool { pendingOutputOffset < pendingOutput.count }
    private var pendingOutputByteCount: Int { pendingOutput.count - pendingOutputOffset }

    private func pump() -> Int32 {
        // Non-blocking stdout: whatever libghostty has not drained yet waits in
        // `pendingOutput` and is flushed on POLLOUT (and once more before exit).
        _ = fcntl(STDOUT_FILENO, F_SETFL, fcntl(STDOUT_FILENO, F_GETFL) | O_NONBLOCK)

        while true {
            if Self.sigtermFlag != 0 {
                terminateRequested = true
                exitReason = .signal(Self.receivedSignal)
                break
            }
            if Self.sigwinchFlag != 0 {
                Self.sigwinchFlag = 0
                if let size = currentWindowSize() {
                    _ = try? send(DaemonFrame(type: .resize, payload: (try? DaemonMessageCoding.encode(ResizeMessage(rows: size.rows, cols: size.cols))) ?? Data()))
                }
            }
            if !flushPendingOutput() { break }

            var pollfds = [pollfd(fd: STDIN_FILENO, events: Int16(POLLIN), revents: 0),
                           pollfd(fd: socketFD, events: Int16(POLLIN), revents: 0)]
            if hasPendingOutput {
                pollfds.append(pollfd(fd: STDOUT_FILENO, events: Int16(POLLOUT), revents: 0))
            }
            let ready = poll(&pollfds, nfds_t(pollfds.count), 250)
            if ready < 0 {
                if errno == EINTR { continue }
                exitReason = .pollError(errno)
                break
            }
            if ready == 0 { continue }

            if pollfds[0].revents != 0 {
                let n = read(STDIN_FILENO, &stdinBuffer, stdinBuffer.count)
                if n < 0 {
                    if errno == EINTR || errno == EAGAIN { continue }
                    exitReason = .stdinError(errno)
                    break
                }
                if n == 0 {
                    // libghostty closed the master: detach, never kill.
                    exitReason = .stdinEOF
                    break
                }
                if let payload = Data(stdinBuffer[0..<n]).nilIfNonEmpty {
                    if (try? send(DaemonFrame(type: .input, payload: payload))) == nil {
                        exitReason = .inputSendFailed
                        break
                    }
                }
            }

            if pollfds[1].revents != 0 {
                var buffer = Data()
                do {
                    let frames = try readFrames(into: &buffer)
                    if handleFrames(frames) == .stop { break }
                } catch let error as DaemonControlError {
                    // Socket closed by the daemon (or a handshake-level failure).
                    exitReason = (error == .closed) ? .socketClosed : .failed(String(describing: error))
                    break
                } catch {
                    exitReason = .failed("undecodable frame stream: \(error)")
                    break
                }
            }
        }

        if sawExit, exitReason != .sessionGone {
            // The daemon ended the stream: the exit code is the session's.
            exitReason = .exited
        } else if !terminateRequested, exitReason == nil {
            exitReason = .failed("pump loop ended unexpectedly")
        }

        if !terminateRequested && !sawExit {
            // Graceful detach on stdin EOF (user closed the pane / GUI quit).
            _ = try? send(DaemonFrame(type: .detach, payload: (try? DaemonMessageCoding.encode(DetachMessage())) ?? Data()))
        }
        // Give libghostty a short window to drain the tail of the output (a
        // pane closed by the user may already have stopped reading).
        let drainDeadline = Date().addingTimeInterval(1.5)
        while hasPendingOutput, Date() < drainDeadline, flushPendingOutput() {
            var pfd = [pollfd(fd: STDOUT_FILENO, events: Int16(POLLOUT), revents: 0)]
            _ = poll(&pfd, 1, 100)
        }
        Platform.shutdownBoth(socketFD)
        close(socketFD)
        if sawExit { return exitCode ?? 0 }
        // Contract: a detach requested by the terminal (EOF / signal) is a
        // clean exit 0; anything else (daemon gone, backlog, errors) is 1.
        if terminateRequested || exitReason == .stdinEOF { return 0 }
        return 1
    }

    /// Writes as much of `pendingOutput` as stdout accepts right now.
    /// Uses an offset cursor with amortized compaction instead of O(N^2) `removeFirst`.
    private func flushPendingOutput() -> Bool {
        while pendingOutputOffset < pendingOutput.count {
            let remaining = pendingOutput.count - pendingOutputOffset
            let offset = pendingOutputOffset
            let n = pendingOutput.withUnsafeBytes { raw -> Int in
                guard let base = raw.bindMemory(to: UInt8.self).baseAddress else { return 0 }
                return Sys.write(STDOUT_FILENO, base + offset, remaining)
            }
            if n > 0 {
                pendingOutputOffset += n
                if pendingOutputOffset >= pendingOutput.count {
                    pendingOutput.removeAll(keepingCapacity: true)
                    pendingOutputOffset = 0
                } else if pendingOutputOffset >= 65_536 && pendingOutputOffset * 2 >= pendingOutput.count {
                    pendingOutput.removeSubrange(pendingOutput.startIndex..<pendingOutputOffset)
                    pendingOutputOffset = 0
                }
                continue
            }
            if n < 0, errno == EINTR { continue }
            if n < 0, errno == EAGAIN || errno == EWOULDBLOCK { return true }
            exitReason = .writeError(n < 0 ? errno : 0)
            return false
        }
        return true
    }

    private enum FrameOutcome { case `continue`, stop }

    private func handleFrames(_ frames: [DaemonFrame]) -> FrameOutcome {
        for frame in frames {
            switch frame.type {
            case .output:
                if attachedAt != nil { replayBytes += UInt64(frame.payload.count) }
                if !writeAll(frame.payload) { return .stop }
            case .attaching:
                if let message = try? DaemonMessageCoding.decode(AttachingMessage.self, from: frame.payload) {
                    attachedAt = Date()
                    replayBytes = 0
                    // Clear anything PTY #1 printed before `treemux-helper attach`
                    // executed (e.g. macOS `/usr/bin/login`'s "Last login: ..."
                    // banner) so it never bleeds into the attached session.
                    if !writeAll(Data("\u{1B}[H\u{1B}[2J\u{1B}[3J".utf8)) { return .stop }
                    logAttach("attached", [
                        "replay": String(message.replayBytes),
                        "alive": String(message.alive),
                        "rows": String(message.rows),
                        "cols": String(message.cols),
                    ])
                }
            case .event:
                if let event = try? DaemonMessageCoding.decode(DaemonEventMessage.self, from: frame.payload),
                   event.type == .exited {
                    sawExit = true
                    exitCode = event.exitCode
                }
            case .error:
                if let message = try? DaemonMessageCoding.decode(ErrorMessage.self, from: frame.payload) {
                    stderr("attach: \(message.message)")
                    if message.code == "session_gone" || message.code == "unknown_session" {
                        sawExit = true
                        exitCode = 127
                        exitReason = .sessionGone
                    } else {
                        exitReason = .rejected(code: message.code)
                    }
                }
            case .replayEnd, .pong, .helloAck:
                continue
            default:
                continue
            }
        }
        return .continue
    }

    /// Queues output for libghostty (non-blocking; see `flushPendingOutput`).
    private func writeAll(_ data: Data) -> Bool {
        guard !data.isEmpty else { return true }
        pendingOutput.append(data)
        if pendingOutputByteCount > Self.maxPendingOutput {
            stderr("attach: output backlog exceeded \(Self.maxPendingOutput) bytes, detaching")
            exitReason = .backlogOverflow
            return false
        }
        return flushPendingOutput()
    }

    private func stderr(_ message: String) {
        FileHandle.standardError.write(Data((message + "\n").utf8))
    }

    // MARK: - Signals

    /// Signal number recorded by the handlers (SIGTERM / SIGHUP both stop the pump).
    private static var receivedSignal: Int32 = SIGTERM

    private func installSignalHandlers() {
        signal(SIGWINCH) { _ in AttachRunner.sigwinchFlag = 1 }
        signal(SIGTERM) { _ in
            AttachRunner.receivedSignal = SIGTERM
            AttachRunner.sigtermFlag = 1
        }
        signal(SIGHUP) { _ in
            AttachRunner.receivedSignal = SIGHUP
            AttachRunner.sigtermFlag = 1
        }
    }
}

private extension Data {
    var nilIfNonEmpty: Data? { isEmpty ? nil : self }
}

/// Version string reported by the helper in handshakes.
enum BundleHelperVersion {
    static var string: String {
        ProcessInfo.processInfo.environment["TREEMUX_APP_VERSION"] ?? "helper"
    }
}
