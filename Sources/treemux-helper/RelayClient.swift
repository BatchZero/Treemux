//
//  RelayClient.swift
//  treemux-helper
//
//  `treemux-helper attach <sessionID> --relay [--spawn <base64>]` — the remote
//  end of an ssh relay (handoff §5 W1 M2). Runs on the Treemux Server host,
//  started by the local daemon through `ssh <host> ~/.treemux/server/current/
//  treemux-helper attach --relay ...`. Unlike `attach` it owns no tty: stdin
//  and stdout are pipes carrying the daemon frame protocol verbatim, so the
//  local daemon's `DaemonSession` can treat the ssh process as its "PTY".
//
//  - Starts the local server when its socket does not answer (installed
//    binaries have no service manager yet; systemd units are set up by
//    `server install`).
//  - Attaches to `sessionID`; when the server does not know it and `--spawn`
//    carries a base64 `DaemonSpawnBackend`, spawns it first (so a relayed
//    session is created on demand with the id the GUI chose).
//  - Forwards socket → stdout and stdin → socket as raw bytes. Frames are
//    only decoded to observe `ATTACHING` / `exited` / `ERROR`.
//  - stdin EOF → DETACH, exit 0 (the session survives). Socket EOF after an
//    `exited` event → exit with the session's code; otherwise 1.
//

import Foundation

enum RelayClient {
    struct Options {
        var sessionID: UUID
        var socketPath: String
        var stateDirectory: URL
        /// Base64 JSON `DaemonSpawnBackend` for the SPAWN when the session is unknown.
        var spawn: String?
        var debug: Bool
    }

    static func run(arguments: [String]) -> Int32 {
        let options: Options
        do {
            options = try parse(arguments)
        } catch {
            stderr("treemux-helper attach --relay: \(error.localizedDescription)")
            return 2
        }
        return RelayRunner(options: options).run()
    }

    private struct UsageError: Error, CustomStringConvertible {
        let description: String
    }

    private static func parse(_ arguments: [String]) throws -> Options {
        var sessionID: UUID?
        var socketPath: String?
        var stateDirectory = DaemonPaths.defaultStateDirectory(debug: false)
        var parsedStateDirectory: URL?
        var spawn: String?
        var debug = false
        var index = 0
        while index < arguments.count {
            switch arguments[index] {
            case "--relay":
                break // routing flag, already consumed by the CLI entry point
            case "--socket":
                index += 1
                guard index < arguments.count else { throw UsageError(description: "--socket needs a path") }
                socketPath = arguments[index]
            case "--state-dir":
                index += 1
                guard index < arguments.count else { throw UsageError(description: "--state-dir needs a path") }
                stateDirectory = URL(fileURLWithPath: arguments[index], isDirectory: true)
                parsedStateDirectory = stateDirectory
            case "--spawn":
                index += 1
                guard index < arguments.count else { throw UsageError(description: "--spawn needs a base64 value") }
                spawn = arguments[index]
            case "--debug":
                debug = true
                stateDirectory = DaemonPaths.defaultStateDirectory(debug: true)
            default:
                guard sessionID == nil, let id = UUID(uuidString: arguments[index]) else {
                    throw UsageError(description: "unexpected argument \(arguments[index])")
                }
                sessionID = id
            }
            index += 1
        }
        guard let sessionID else {
            throw UsageError(description: "usage: treemux-helper attach <sessionID> --relay [--spawn <base64>] [--state-dir <dir>]")
        }
        if socketPath == nil, parsedStateDirectory == nil {
            // Neither given: the server on demand must land in the default dir.
            socketPath = DaemonPaths.socketURL(stateDirectory: stateDirectory).path
        } else if parsedStateDirectory == nil, let socketPath {
            // `--socket` alone: the socket lives at `<state>/server/treemux.sock`,
            // so the state directory (for the on-demand server) is its grandparent.
            stateDirectory = URL(fileURLWithPath: socketPath).deletingLastPathComponent().deletingLastPathComponent()
        }
        return Options(
            sessionID: sessionID,
            socketPath: socketPath ?? DaemonPaths.socketURL(stateDirectory: stateDirectory).path,
            stateDirectory: stateDirectory,
            spawn: spawn,
            debug: debug
        )
    }

    static func stderr(_ message: String) {
        FileHandle.standardError.write(Data((message + "\n").utf8))
    }
}

/// Owns the socket and the two forwarding loops of one relay connection.
private final class RelayRunner {
    private let options: RelayClient.Options
    private var socketFD: Int32 = -1
    private var decoder = DaemonFrameCodec.Decoder()
    private var sawExit = false
    private var exitCode: Int32?
    private var attached = false
    private let startedAt = Date()

    init(options: RelayClient.Options) {
        self.options = options
    }

    func run() -> Int32 {
        signal(SIGPIPE, SIG_IGN)
        DaemonLog.isDebug = options.debug
        do {
            try RelaySupport.ensureServer(stateDirectory: options.stateDirectory, socketPath: options.socketPath)
            try connect()
            try handshake(client: "attach", forwardToStdout: false)
            try attachOrSpawn()
        } catch {
            RelayClient.stderr("treemux-helper attach --relay: \(error)")
            if socketFD >= 0 { _ = Sys.close(socketFD) }
            return 2
        }
        DaemonLog.info("relay: attached session \(options.sessionID) after \(String(format: "%.3f", Date().timeIntervalSince(startedAt))) s")
        return pump()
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

    private func handshake(client: String, forwardToStdout: Bool = false) throws {
        let hello = try DaemonMessageCoding.encode(HelloMessage(
            protocolVersion: DaemonProtocol.version,
            clientVersion: BundleHelperVersion.string,
            pid: ProcessInfo.processInfo.processIdentifier,
            uid: getuid(),
            client: client
        ))
        try send(DaemonFrame(type: .hello, payload: hello))
        let deadline = Date().addingTimeInterval(5)
        var buffer = Data()
        while Date() < deadline {
            for frame in try readFrames(into: &buffer, forwardToStdout: forwardToStdout).frames {
                switch frame.type {
                case .helloAck:
                    return
                case .error:
                    throw try serverError(frame)
                default:
                    continue
                }
            }
        }
        throw DaemonControlError.timeout
    }

    private var spawnPayload: Data? {
        options.spawn.flatMap { Data(base64Encoded: $0) }
    }

    /// Sends ATTACH. With `--spawn`, an unknown / ghost session is created first
    /// on a fresh control connection: if the remote server holds a verified
    /// resume record for `options.sessionID` (e.g. after a remote reboot), the
    /// agent is resumed in place under the same session ID; otherwise the
    /// `--spawn` fallback backend is launched.
    private func attachOrSpawn() throws {
        try sendAttach()
        guard let payload = spawnPayload else { return }
        var buffer = Data()
        var bufferedRaw = Data()
        let deadline = Date().addingTimeInterval(5)
        while Date() < deadline {
            let chunk = try readFrames(into: &buffer, forwardToStdout: false)
            bufferedRaw.append(chunk.raw)
            for frame in chunk.frames {
                switch frame.type {
                case .error:
                    let message = try DaemonMessageCoding.decode(ErrorMessage.self, from: frame.payload)
                    guard message.code == "session_gone" || message.code == "unknown_session" else {
                        try writeAll(bufferedRaw)
                        throw DaemonControlError.serverError(code: message.code, message: message.message)
                    }
                    DaemonLog.info("relay: session \(options.sessionID) not alive on remote server; checking resume / spawning")
                    // SPAWN / LIST need a control-kind connection; then a fresh attach.
                    try reconnect(client: "cli")
                    if let resume = fetchRemoteResume() {
                        do {
                            try spawnRemoteResume(resume, fallbackPayload: payload)
                        } catch {
                            DaemonLog.info("relay: remote resume spawn failed (\(error)); falling back to --spawn")
                            try reconnect(client: "cli")
                            try spawnRemote(payload)
                        }
                    } else {
                        try spawnRemote(payload)
                    }
                    try reconnect(client: "attach")
                    try sendAttach()
                    try waitForAttaching()
                    return
                case .attaching:
                    // Fast path: remote session is alive. Forward the entire
                    // buffered chunk (ATTACHING plus any trailing replay bytes).
                    try writeAll(bufferedRaw)
                    attached = true
                    return
                default:
                    continue
                }
            }
        }
        throw DaemonControlError.timeout
    }

    private func sendAttach() throws {
        try send(DaemonFrame(type: .attach, payload: try DaemonMessageCoding.encode(AttachMessage(
            sessionID: options.sessionID, rows: RelaySupport.defaultRows, cols: RelaySupport.defaultCols, binding: nil
        ))))
    }

    /// A new connection to the (now running) server.
    private func reconnect(client: String) throws {
        _ = Platform.shutdownBoth(socketFD)
        _ = Sys.close(socketFD)
        decoder = DaemonFrameCodec.Decoder()
        try connect()
        try handshake(client: client, forwardToStdout: false)
    }

    /// Queries `LIST` on the current control connection for a persisted resume
    /// record belonging to `options.sessionID` (e.g. a ghost left by a remote reboot).
    private func fetchRemoteResume() -> DaemonResumeRecord? {
        guard let payload = try? DaemonMessageCoding.encode(ListMessage()),
              (try? send(DaemonFrame(type: .list, payload: payload))) != nil else {
            return nil
        }
        var buffer = Data()
        let deadline = Date().addingTimeInterval(5)
        while Date() < deadline {
            guard let chunk = try? readFrames(into: &buffer, forwardToStdout: false) else { return nil }
            for frame in chunk.frames {
                if frame.type == .sessions,
                   let list = try? DaemonMessageCoding.decode(SessionsMessage.self, from: frame.payload) {
                    return list.sessions.first(where: { $0.sessionID == options.sessionID })?.resume
                }
                if frame.type == .error {
                    return nil
                }
            }
        }
        return nil
    }

    /// Waits for the ATTACHING reply of the pending ATTACH (forwarded raw).
    private func waitForAttaching() throws {
        var buffer = Data()
        let deadline = Date().addingTimeInterval(5)
        while Date() < deadline {
            for frame in try readFrames(into: &buffer, forwardToStdout: true).frames {
                switch frame.type {
                case .attaching:
                    attached = true
                    return
                case .error:
                    throw try serverError(frame)
                default:
                    continue
                }
            }
        }
        throw DaemonControlError.timeout
    }

    private func spawnRemoteResume(_ resume: DaemonResumeRecord, fallbackPayload: Data) throws {
        guard let executable = resume.argv.first, !executable.isEmpty else {
            throw DaemonControlError.serverError(code: "bad_resume", message: "empty resume argv")
        }
        let fallbackBackend = try? JSONDecoder().decode(DaemonSpawnBackend.self, from: fallbackPayload)
        var environment = ProcessInfo.processInfo.environment
        for key in ["TMUX", "TMUX_PANE", "STY", "ZELLIJ", "ZELLIJ_SESSION_NAME"] {
            environment.removeValue(forKey: key)
        }
        if let extraEnv = fallbackBackend?.environment {
            for (k, v) in extraEnv { environment[k] = v }
        }
        let program = resume.app ?? URL(fileURLWithPath: executable).lastPathComponent
        let backend = DaemonSpawnBackend(
            executable: executable,
            arguments: Array(resume.argv.dropFirst()),
            environment: environment,
            workingDirectory: resume.workingDirectory ?? fallbackBackend?.workingDirectory,
            displayName: program
        )
        let message = SpawnMessage(
            sessionID: options.sessionID,
            backend: backend,
            binding: nil,
            rows: RelaySupport.defaultRows,
            cols: RelaySupport.defaultCols,
            replacesSessionID: options.sessionID
        )
        try sendSpawnAndAwaitReply(message, description: "resumed \(executable)")
    }

    private func spawnRemote(_ payload: Data) throws {
        guard var backend = try? JSONDecoder().decode(DaemonSpawnBackend.self, from: payload) else {
            throw DaemonControlError.serverError(code: "bad_spawn", message: "undecodable --spawn payload")
        }
        if backend.executable.isEmpty {
            backend.executable = ProcessInfo.processInfo.environment["SHELL"].flatMap { $0.isEmpty ? nil : $0 } ?? "/bin/sh"
            backend.arguments = ["-l"]
        }
        if backend.displayName.isEmpty {
            backend.displayName = URL(fileURLWithPath: backend.executable).lastPathComponent
        }
        let message = SpawnMessage(
            sessionID: options.sessionID,
            backend: backend,
            binding: nil,
            rows: RelaySupport.defaultRows,
            cols: RelaySupport.defaultCols,
            replacesSessionID: options.sessionID
        )
        try sendSpawnAndAwaitReply(message, description: backend.executable)
    }

    private func sendSpawnAndAwaitReply(_ message: SpawnMessage, description: String) throws {
        try send(DaemonFrame(type: .spawn, payload: try DaemonMessageCoding.encode(message)))
        var buffer = Data()
        let deadline = Date().addingTimeInterval(5)
        while Date() < deadline {
            for frame in try readFrames(into: &buffer, forwardToStdout: false).frames {
                switch frame.type {
                case .spawned:
                    DaemonLog.info("relay: spawned session \(options.sessionID) (\(description))")
                    return
                case .error:
                    throw try serverError(frame)
                default:
                    continue
                }
            }
        }
        throw DaemonControlError.serverError(code: "spawn_timeout", message: "no SPAWNED reply")
    }

    private func serverError(_ frame: DaemonFrame) throws -> DaemonControlError {
        let message = try DaemonMessageCoding.decode(ErrorMessage.self, from: frame.payload)
        return .serverError(code: message.code, message: message.message)
    }

    /// One recv → optional raw forward to stdout plus a decoded copy for observation.
    private func readFrames(into buffer: inout Data, forwardToStdout: Bool = true) throws -> (frames: [DaemonFrame], raw: Data) {
        var chunk = [UInt8](repeating: 0, count: 65_536)
        let n = recv(socketFD, &chunk, chunk.count, 0)
        guard n > 0 else { throw DaemonControlError.closed }
        let raw = Data(chunk[0..<n])
        if forwardToStdout {
            try writeAll(raw)
        }
        buffer.append(raw)
        let frames = try decoder.feed(buffer)
        buffer.removeAll(keepingCapacity: true)
        return (frames, raw)
    }

    private func send(_ frame: DaemonFrame) throws {
        try writeSocket(DaemonFrameCodec.encode(frame))
    }

    private func writeSocket(_ data: Data) throws {
        try data.withUnsafeBytes { (raw: UnsafeRawBufferPointer) in
            guard let base = raw.bindMemory(to: UInt8.self).baseAddress else { throw DaemonControlError.closed }
            var offset = 0
            while offset < data.count {
                let n = Sys.send(socketFD, base + offset, data.count - offset, 0)
                if n <= 0 {
                    if errno == EINTR { continue }
                    throw DaemonControlError.closed
                }
                offset += n
            }
        }
    }

    /// Blocking write to stdout (the local daemon drains it promptly).
    private func writeAll(_ data: Data) throws {
        try data.withUnsafeBytes { (raw: UnsafeRawBufferPointer) in
            guard let base = raw.bindMemory(to: UInt8.self).baseAddress else { return }
            var offset = 0
            while offset < data.count {
                let n = Sys.write(STDOUT_FILENO, base + offset, data.count - offset)
                if n <= 0 {
                    if errno == EINTR { continue }
                    throw DaemonControlError.closed
                }
                offset += n
            }
        }
    }

    // MARK: - Pump

    private func pump() -> Int32 {
        var chunk = [UInt8](repeating: 0, count: 65_536)
        var buffer = Data()
        while true {
            var pollfds = [pollfd(fd: STDIN_FILENO, events: Int16(POLLIN), revents: 0),
                           pollfd(fd: socketFD, events: Int16(POLLIN), revents: 0)]
            let ready = poll(&pollfds, nfds_t(pollfds.count), -1)
            if ready < 0 {
                if errno == EINTR { continue }
                break
            }
            if pollfds[0].revents != 0 {
                let n = Sys.read(STDIN_FILENO, &chunk, chunk.count)
                if n < 0, errno == EINTR { continue }
                if n <= 0 { break } // stdin EOF: local daemon is gone → detach
                do {
                    try writeSocket(Data(chunk[0..<n]))
                } catch {
                    break
                }
            }
            if pollfds[1].revents != 0 {
                let n = recv(socketFD, &chunk, chunk.count, 0)
                if n < 0, errno == EINTR { continue }
                if n <= 0 { break } // server closed the connection
                do {
                    try writeAll(Data(chunk[0..<n]))
                    buffer.append(contentsOf: chunk[0..<n])
                    for frame in try decoder.feed(buffer) { observe(frame) }
                    buffer.removeAll(keepingCapacity: true)
                } catch {
                    break
                }
            }
        }
        if !sawExit {
            // Detach, never kill: the remote session keeps running.
            _ = try? send(DaemonFrame(type: .detach, payload: (try? DaemonMessageCoding.encode(DetachMessage())) ?? Data()))
        }
        _ = Platform.shutdownBoth(socketFD)
        _ = Sys.close(socketFD)
        DaemonLog.info("relay: session \(options.sessionID) link closed after \(String(format: "%.3f", Date().timeIntervalSince(startedAt))) s (exit \(sawExit ? String(exitCode ?? 0) : "n/a"))")
        if sawExit { return exitCode ?? 0 }
        return attached ? 0 : 1
    }

    private func observe(_ frame: DaemonFrame) {
        switch frame.type {
        case .attaching:
            attached = true
        case .event:
            if let event = try? DaemonMessageCoding.decode(DaemonEventMessage.self, from: frame.payload),
               event.type == .exited {
                sawExit = true
                exitCode = event.exitCode
            }
        case .error:
            if let message = try? DaemonMessageCoding.decode(ErrorMessage.self, from: frame.payload) {
                RelayClient.stderr("treemux-helper attach --relay: \(message.message)")
            }
        default:
            break
        }
    }
}

/// Shared by the relay client (remote side) and the daemon (local side).
enum RelaySupport {
    static let defaultRows: UInt16 = 24
    static let defaultCols: UInt16 = 80

    /// Path of this executable (the relay is started through ssh as
    /// `~/.treemux/server/current/treemux-helper`, so `argv[0]` is absolute).
    static func executablePath() -> String? {
        let argv0 = CommandLine.arguments.first ?? ""
        if argv0.contains("/") {
            return URL(fileURLWithPath: argv0).standardizedFileURL.path
        }
        #if !canImport(Darwin)
        var buffer = [CChar](repeating: 0, count: 4096)
        let length = readlink("/proc/self/exe", &buffer, buffer.count - 1)
        if length > 0 {
            buffer[length] = 0
            return String(cString: buffer)
        }
        #endif
        return nil
    }

    /// Makes sure a server answers on `socketPath`, starting
    /// `treemux-helper server` detached (own session, stdio on the server log)
    /// when it does not. Returns once the socket accepts connections.
    static func ensureServer(stateDirectory: URL, socketPath: String) throws {
        if isServerReachable(socketPath: socketPath) { return }
        guard let executable = executablePath() else {
            throw DaemonControlError.serverError(code: "no_server", message: "no server answers on \(socketPath) and the helper path is unknown")
        }
        try spawnDetachedServer(executable: executable, stateDirectory: stateDirectory)
        let deadline = Date().addingTimeInterval(5)
        while Date() < deadline {
            if isServerReachable(socketPath: socketPath) { return }
            usleep(50_000)
        }
        throw DaemonControlError.serverError(code: "no_server", message: "server did not come up on \(socketPath)")
    }

    static func isServerReachable(socketPath: String) -> Bool {
        let fd = Platform.unixStreamSocket()
        guard fd >= 0 else { return false }
        defer { _ = Sys.close(fd) }
        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        let bytes = Array(socketPath.utf8)
        guard bytes.count < MemoryLayout.size(ofValue: addr.sun_path) else { return false }
        withUnsafeMutableBytes(of: &addr.sun_path) { $0.copyBytes(from: bytes) }
        let length = socklen_t(MemoryLayout<sockaddr_un>.size)
        return withUnsafePointer(to: &addr) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { Sys.connect(fd, $0, length) == 0 }
        }
    }

    /// `posix_spawn` in a new session with stdin /dev/null and stdout+stderr on
    /// `<state>/server/server.log`, so nothing keeps the ssh channel's pipes open.
    private static func spawnDetachedServer(executable: String, stateDirectory: URL) throws {
        guard let directory = DaemonPaths.ensureServerDirectory(stateDirectory: stateDirectory) else {
            throw DaemonControlError.serverError(code: "no_server", message: "cannot create \(stateDirectory.path)")
        }
        _ = directory
        let logPath = DaemonPaths.logURL(stateDirectory: stateDirectory).path
        let arguments = ["server", "--state-dir", stateDirectory.path]
        let environment = ProcessInfo.processInfo.environment
            .filter { ["HOME", "USER", "LOGNAME", "SHELL", "PATH", "LANG", "TMPDIR", "XDG_RUNTIME_DIR"].contains($0.key) }
        let pid = try Platform.spawnDetached(
            executable: executable,
            arguments: arguments,
            environment: environment,
            logPath: logPath
        )
        DaemonLog.info("relay: started server pid \(pid) on demand")
    }
}
