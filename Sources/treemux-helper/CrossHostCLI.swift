//
//  CrossHostCLI.swift
//  treemux-helper
//
//  CLI subcommands enabled by P2-1 / P2-2 / P2-4:
//  - `--host <ssh-target>` unified remote routing (reuses active single-host
//    tunnel socket or establishes an on-demand `ssh -N -T -L` tunnel)
//  - `capture <sessionID> [--scrollback] [--lines N]`
//  - `send <sessionID> <text> [--enter]`
//  - `layout get | rename-tab | select-tab | focus-pane | zoom-pane | close-pane`
//  - `open <url-or-file>`
//  - `cp <src> <dst>` (atomic chunked transfer + SHA-256 over DaemonProtocol)
//  - `forward <localSpec>:<remoteSpec>` (TCP / Unix socket forwarding over DaemonProtocol)
//

#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#else
import Musl
#endif
#if canImport(CryptoKit)
import CryptoKit
#else
import Crypto
#endif
import Foundation

/// Resolves a daemon socket path for either local or `--host <ssh-target>`
/// invocations. If no persistent GUI tunnel is active for `host`, spins up a
/// short-lived `ssh -N -T -L` tunnel and tears it down on `close()`.
final class ResolvedServerEndpoint {
    let socketPath: String
    private let tempProcess: Process?
    private let tempSocketPath: String?

    init(socketPath: String, tempProcess: Process? = nil, tempSocketPath: String? = nil) {
        self.socketPath = socketPath
        self.tempProcess = tempProcess
        self.tempSocketPath = tempSocketPath
    }

    func close() {
        if let proc = tempProcess, proc.isRunning {
            proc.terminate()
            proc.waitUntilExit()
        }
        if let sock = tempSocketPath {
            unlink(sock)
        }
    }

    static func resolve(
        host: String?,
        explicitSocket: String?,
        stateDirectory: URL
    ) throws -> ResolvedServerEndpoint {
        if let explicitSocket, !explicitSocket.isEmpty {
            return ResolvedServerEndpoint(socketPath: explicitSocket)
        }
        guard let host, !host.isEmpty else {
            return ResolvedServerEndpoint(socketPath: DaemonPaths.socketURL(stateDirectory: stateDirectory).path)
        }

        // Check if the GUI already maintains an active single-host tunnel for `host`.
        let canonicalKey = normalizeHostKey(host)
        let guiTunnelSock = DaemonPaths.tunnelSocketURL(stateDirectory: stateDirectory, hostKey: canonicalKey).path
        if canConnectUnix(guiTunnelSock) {
            return ResolvedServerEndpoint(socketPath: guiTunnelSock)
        }

        // On-demand single-host SSH Unix-socket forwarding tunnel.
        let remoteSock = "$HOME/.treemux/server/treemux.sock"
        let resolvedRemote = try resolveRemoteSocketPath(host: host) ?? remoteSock
        let tmpSock = (NSTemporaryDirectory() as NSString)
            .appendingPathComponent("tmx-cli-\(getpid())-\(UUID().uuidString.prefix(8)).sock")
        unlink(tmpSock)

        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/ssh")
        proc.arguments = [
            "-N", "-T",
            "-o", "ExitOnForwardFailure=yes",
            "-o", "ConnectTimeout=10",
            "-o", "StrictHostKeyChecking=accept-new",
            "-L", "\(tmpSock):\(resolvedRemote)",
            host,
        ]
        proc.standardInput = FileHandle.nullDevice
        proc.standardOutput = FileHandle.nullDevice
        proc.standardError = FileHandle.nullDevice
        try proc.run()

        let deadline = Date().addingTimeInterval(10)
        while Date() < deadline {
            if !proc.isRunning {
                unlink(tmpSock)
                throw UsageError(description: "failed to establish SSH tunnel to \(host)")
            }
            if canConnectUnix(tmpSock) {
                return ResolvedServerEndpoint(socketPath: tmpSock, tempProcess: proc, tempSocketPath: tmpSock)
            }
            usleep(100_000)
        }
        proc.terminate()
        unlink(tmpSock)
        throw UsageError(description: "timed out establishing SSH tunnel to \(host)")
    }

    static func normalizeHostKey(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.contains(":") { return trimmed.lowercased() }
        return "\(trimmed.lowercased()):22"
    }

    private static func canConnectUnix(_ path: String) -> Bool {
        let (fd, _) = Platform.connectUnixSocket(path: path)
        guard fd >= 0 else { return false }
        Sys.close(fd)
        return true
    }

    private static func resolveRemoteSocketPath(host: String) throws -> String? {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/ssh")
        proc.arguments = [
            "-T",
            "-o", "ConnectTimeout=10",
            "-o", "StrictHostKeyChecking=accept-new",
            host,
            "printf '%s' \"$HOME/.treemux/server/treemux.sock\"",
        ]
        let out = Pipe()
        proc.standardInput = FileHandle.nullDevice
        proc.standardOutput = out
        proc.standardError = FileHandle.nullDevice
        try proc.run()
        proc.waitUntilExit()
        guard proc.terminationStatus == 0 else { return nil }
        let text = String(data: out.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return (text?.isEmpty == false) ? text : nil
    }
}

enum CrossHostCLI {
    private static let uploadChunkBytes = 64 * 1024

    // MARK: - capture & send (P2-1)

    static func runCapture(
        sessionID: UUID,
        includeScrollback: Bool,
        maxLines: Int?,
        socketPath: String,
        appVersion: String
    ) -> Int32 {
        let client = CLIClient(options: .init(socketPath: socketPath, clientVersion: appVersion))
        do {
            _ = try client.connect()
            let req = CaptureMessage(sessionID: sessionID, includeScrollback: includeScrollback, maxLines: maxLines)
            let frame = try client.request(
                DaemonFrame(type: .capture, payload: try DaemonMessageCoding.encode(req)),
                expecting: [.captured]
            )
            let reply = try DaemonMessageCoding.decode(CapturedMessage.self, from: frame.payload)
            FileHandle.standardOutput.write(Data((reply.text + "\n").utf8))
            return 0
        } catch {
            CLIOutput.stderr("treemux-helper capture: \(error)")
            return 1
        }
    }

    static func runSend(
        sessionID: UUID,
        text: String,
        appendNewline: Bool,
        socketPath: String,
        appVersion: String
    ) -> Int32 {
        let client = CLIClient(options: .init(socketPath: socketPath, clientVersion: appVersion))
        do {
            _ = try client.connect()
            let payloadText = appendNewline ? (text + "\r") : text
            let req = SendInputMessage(sessionID: sessionID, dataBase64: Data(payloadText.utf8).base64EncodedString())
            _ = try client.request(
                DaemonFrame(type: .sendInput, payload: try DaemonMessageCoding.encode(req)),
                expecting: [.pong]
            )
            return 0
        } catch {
            CLIOutput.stderr("treemux-helper send: \(error)")
            return 1
        }
    }

    // MARK: - layout (P2-2)

    static func runLayout(
        subcommand: String,
        args: [String],
        parsed: ParsedOptions,
        socketPath: String,
        appVersion: String
    ) -> Int32 {
        let client = CLIClient(options: .init(socketPath: socketPath, clientVersion: appVersion))
        do {
            _ = try client.connect()
            if subcommand == "get" {
                let frame = try client.request(
                    DaemonFrame(type: .layoutGet, payload: try DaemonMessageCoding.encode(LayoutGetMessage())),
                    expecting: [.layoutState]
                )
                let snap = try DaemonMessageCoding.decode(ServerLayoutSnapshot.self, from: frame.payload)
                CLIOutput.printJSON(snap)
                return 0
            }

            guard let wsStr = parsed.value("workspace"), let wsID = UUID(uuidString: wsStr),
                  let wtPath = parsed.value("worktree"),
                  let tabStr = parsed.value("tab"), let tabID = UUID(uuidString: tabStr) else {
                CLIOutput.stderr("treemux-helper layout \(subcommand): requires --workspace <uuid> --worktree <path> --tab <uuid>")
                return 2
            }

            let mutation: ServerLayoutMutation
            switch subcommand {
            case "select-tab":
                mutation = .selectTab(workspaceID: wsID, worktreePath: wtPath, tabID: tabID)
            case "close-tab":
                mutation = .closeTab(workspaceID: wsID, worktreePath: wtPath, tabID: tabID)
            case "rename-tab":
                guard let title = args.first else {
                    CLIOutput.stderr("treemux-helper layout rename-tab: needs a new title")
                    return 2
                }
                mutation = .renameTab(workspaceID: wsID, worktreePath: wtPath, tabID: tabID, title: title)
            case "focus-pane":
                guard let pStr = args.first, let paneID = UUID(uuidString: pStr) else {
                    CLIOutput.stderr("treemux-helper layout focus-pane: needs a pane UUID")
                    return 2
                }
                mutation = .focusPane(workspaceID: wsID, worktreePath: wtPath, tabID: tabID, paneID: paneID)
            case "zoom-pane":
                let paneID = args.first.flatMap(UUID.init(uuidString:))
                mutation = .zoomPane(workspaceID: wsID, worktreePath: wtPath, tabID: tabID, paneID: paneID)
            case "close-pane":
                guard let pStr = args.first, let paneID = UUID(uuidString: pStr) else {
                    CLIOutput.stderr("treemux-helper layout close-pane: needs a pane UUID")
                    return 2
                }
                mutation = .closePane(workspaceID: wsID, worktreePath: wtPath, tabID: tabID, paneID: paneID)
            default:
                CLIOutput.stderr("treemux-helper layout: unknown subcommand \(subcommand)")
                return 2
            }

            let req = LayoutMutateMessage(clientID: "cli-\(getpid())", mutation: mutation)
            let frame = try client.request(
                DaemonFrame(type: .layoutMutate, payload: try DaemonMessageCoding.encode(req)),
                expecting: [.layoutState]
            )
            let snap = try DaemonMessageCoding.decode(ServerLayoutSnapshot.self, from: frame.payload)
            CLIOutput.printJSON(snap)
            return 0
        } catch {
            CLIOutput.stderr("treemux-helper layout: \(error)")
            return 1
        }
    }

    // MARK: - open (P2-4)

    static func runOpen(target: String, socketPath: String, appVersion: String) -> Int32 {
        let lower = target.lowercased()
        let isURL = lower.hasPrefix("http://") || lower.hasPrefix("https://") || lower.hasPrefix("mailto:")
        let kind = isURL ? "url" : "file"
        let resolvedTarget = isURL ? target : URL(fileURLWithPath: target).standardizedFileURL.path
        let host = ProcessInfo.processInfo.hostName

        let client = CLIClient(options: .init(socketPath: socketPath, clientVersion: appVersion))
        do {
            _ = try client.connect()
            let req = OpenRequestMessage(kind: kind, target: resolvedTarget, host: host, sourceSessionID: nil)
            _ = try client.request(
                DaemonFrame(type: .openRequest, payload: try DaemonMessageCoding.encode(req)),
                expecting: [.pong]
            )
            return 0
        } catch {
            CLIOutput.stderr("treemux-helper open: \(error)")
            return 1
        }
    }

    // MARK: - cp (P2-4 atomic transfer over DaemonProtocol)

    /// Parses `<host>:<path>` specs while avoiding confusion with plain local paths.
    static func parseRemoteSpec(_ spec: String) -> (host: String, path: String)? {
        guard !spec.hasPrefix("/"), !spec.hasPrefix("./"), !spec.hasPrefix("../"), !spec.hasPrefix("~") else {
            return nil
        }
        guard let colon = spec.firstIndex(of: ":") else { return nil }
        let host = String(spec[..<colon])
        let path = String(spec[spec.index(after: colon)...])
        guard !host.isEmpty, !path.isEmpty, !host.contains("/") else { return nil }
        return (host, path)
    }

    static func runCopy(
        source: String,
        destination: String,
        explicitHost: String?,
        explicitSocket: String?,
        stateDirectory: URL,
        appVersion: String
    ) -> Int32 {
        let srcRemote = parseRemoteSpec(source)
        let dstRemote = parseRemoteSpec(destination)

        let direction: String
        let host: String?
        let localPath: String
        let remotePath: String

        if let dst = dstRemote, srcRemote == nil {
            direction = "upload"
            host = explicitHost ?? dst.host
            localPath = source
            remotePath = dst.path
        } else if let src = srcRemote, dstRemote == nil {
            direction = "download"
            host = explicitHost ?? src.host
            localPath = destination
            remotePath = src.path
        } else if explicitSocket != nil {
            // Direct socket testing mode: default to upload local source -> remote destination.
            direction = "upload"
            host = nil
            localPath = source
            remotePath = destination
        } else {
            CLIOutput.stderr("treemux-helper cp: specify one local path and one <host>:<remote-path>")
            return 2
        }

        let endpoint: ResolvedServerEndpoint
        do {
            endpoint = try ResolvedServerEndpoint.resolve(
                host: host,
                explicitSocket: explicitSocket,
                stateDirectory: stateDirectory
            )
        } catch {
            CLIOutput.stderr("treemux-helper cp: \(error)")
            return 1
        }
        defer { endpoint.close() }

        let client = CLIClient(options: .init(socketPath: endpoint.socketPath, clientVersion: appVersion, timeout: 30))
        do {
            _ = try client.connect()
            if direction == "upload" {
                try performUpload(client: client, localPath: localPath, remotePath: remotePath)
            } else {
                try performDownload(client: client, remotePath: remotePath, localPath: localPath)
            }
            return 0
        } catch {
            CLIOutput.stderr("treemux-helper cp: \(error)")
            return 1
        }
    }

    private static func performUpload(client: CLIClient, localPath: String, remotePath: String) throws {
        let expandedLocal = (localPath as NSString).expandingTildeInPath
        let fd = open(expandedLocal, O_RDONLY | O_CLOEXEC)
        guard fd >= 0 else {
            throw UsageError(description: "cannot open \(expandedLocal): \(String(cString: strerror(errno)))")
        }
        defer { Sys.close(fd) }
        var st = stat()
        guard fstat(fd, &st) == 0 else { throw UsageError(description: "stat failed on \(expandedLocal)") }
        let perms = UInt16(st.st_mode & 0o777)
        let size = UInt64(max(0, st.st_size))
        let transferID = UUID()

        let begin = FileTransferBeginMessage(
            transferID: transferID,
            direction: "upload",
            remotePath: remotePath,
            permissions: perms,
            expectedBytes: size
        )
        let ackFrame = try client.request(
            DaemonFrame(type: .fileTransferBegin, payload: try DaemonMessageCoding.encode(begin)),
            expecting: [.fileTransferAck]
        )
        let beginAck = try DaemonMessageCoding.decode(FileTransferAckMessage.self, from: ackFrame.payload)
        guard beginAck.ok else {
            throw UsageError(description: beginAck.error ?? "upload rejected")
        }

        var hasher = SHA256()
        var buffer = [UInt8](repeating: 0, count: uploadChunkBytes)
        var offset: UInt64 = 0
        while true {
            let n = Sys.read(fd, &buffer, buffer.count)
            if n < 0 {
                if errno == EINTR { continue }
                throw UsageError(description: "read failed")
            }
            if n == 0 { break }
            let chunk = Data(buffer[0..<n])
            hasher.update(data: chunk)
            let chunkMsg = FileTransferChunkMessage(
                transferID: transferID,
                offset: offset,
                dataBase64: chunk.base64EncodedString()
            )
            try client.send(DaemonFrame(type: .fileTransferChunk, payload: try DaemonMessageCoding.encode(chunkMsg)))
            offset += UInt64(n)
        }

        let digest = ClientCrossHostHandler.hexDigest(hasher.finalize())
        let endFrame = try client.request(
            DaemonFrame(type: .fileTransferEnd, payload: try DaemonMessageCoding.encode(FileTransferEndMessage(transferID: transferID, sha256: digest))),
            expecting: [.fileTransferAck]
        )
        let endAck = try DaemonMessageCoding.decode(FileTransferAckMessage.self, from: endFrame.payload)
        guard endAck.ok else {
            throw UsageError(description: endAck.error ?? "upload verification failed")
        }
        CLIOutput.printJSON(endAck)
    }

    private static func performDownload(client: CLIClient, remotePath: String, localPath: String) throws {
        let transferID = UUID()
        let begin = FileTransferBeginMessage(
            transferID: transferID,
            direction: "download",
            remotePath: remotePath,
            permissions: nil,
            expectedBytes: nil
        )
        let ackFrame = try client.request(
            DaemonFrame(type: .fileTransferBegin, payload: try DaemonMessageCoding.encode(begin)),
            expecting: [.fileTransferAck]
        )
        let beginAck = try DaemonMessageCoding.decode(FileTransferAckMessage.self, from: ackFrame.payload)
        guard beginAck.ok else {
            throw UsageError(description: beginAck.error ?? "download rejected")
        }

        let expandedLocal = (localPath as NSString).expandingTildeInPath
        let finalURL = URL(fileURLWithPath: expandedLocal)
        let parent = finalURL.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true)
        let tmpURL = parent.appendingPathComponent(".\(finalURL.lastPathComponent).treemux-cp.\(transferID.uuidString).tmp")
        let perms = beginAck.permissions ?? 0o644
        let fd = open(tmpURL.path, O_CREAT | O_WRONLY | O_TRUNC | O_CLOEXEC, mode_t(perms))
        guard fd >= 0 else {
            throw UsageError(description: "cannot create \(tmpURL.path)")
        }

        var hasher = SHA256()
        var totalBytes: UInt64 = 0
        do {
            while true {
                let frame = try client.receive(expecting: [.fileTransferChunk, .fileTransferEnd, .fileTransferAck], within: 30)
                if frame.type == .fileTransferChunk {
                    let msg = try DaemonMessageCoding.decode(FileTransferChunkMessage.self, from: frame.payload)
                    guard let bytes = Data(base64Encoded: msg.dataBase64) else {
                        throw UsageError(description: "invalid base64 chunk")
                    }
                    try bytes.withUnsafeBytes { raw in
                        guard let base = raw.baseAddress else { return }
                        var written = 0
                        while written < raw.count {
                            let n = Sys.write(fd, base + written, raw.count - written)
                            if n < 0 {
                                if errno == EINTR { continue }
                                throw UsageError(description: "write failed")
                            }
                            written += n
                        }
                    }
                    hasher.update(data: bytes)
                    totalBytes += UInt64(bytes.count)
                } else if frame.type == .fileTransferEnd {
                    let end = try DaemonMessageCoding.decode(FileTransferEndMessage.self, from: frame.payload)
                    _ = fsync(fd)
                    Sys.close(fd)
                    let actual = ClientCrossHostHandler.hexDigest(hasher.finalize())
                    if let expected = end.sha256, !expected.isEmpty, expected.lowercased() != actual.lowercased() {
                        try? FileManager.default.removeItem(at: tmpURL)
                        throw UsageError(description: "sha256 mismatch")
                    }
                    _ = chmod(tmpURL.path, mode_t(perms))
                    guard rename(tmpURL.path, finalURL.path) == 0 else {
                        try? FileManager.default.removeItem(at: tmpURL)
                        throw UsageError(description: "atomic rename failed")
                    }
                    CLIOutput.printJSON(FileTransferAckMessage(
                        transferID: transferID,
                        ok: true,
                        totalBytes: totalBytes,
                        permissions: perms,
                        sha256: actual,
                        error: nil
                    ))
                    return
                } else if frame.type == .fileTransferAck {
                    let errAck = try DaemonMessageCoding.decode(FileTransferAckMessage.self, from: frame.payload)
                    throw UsageError(description: errAck.error ?? "download aborted")
                }
            }
        } catch {
            Sys.close(fd)
            try? FileManager.default.removeItem(at: tmpURL)
            throw error
        }
    }

    // MARK: - forward (P2-4 port/socket forwarding over DaemonProtocol)

    struct ForwardSpec: Equatable {
        var localPort: UInt16?
        var localUnixPath: String?
        var remoteHost: String?
        var remotePort: UInt16?
        var remoteUnixPath: String?

        /// Parses:
        /// - `<localPort>:<remotePort>` (implies `127.0.0.1:<remotePort>`)
        /// - `<localPort>:<remoteHost>:<remotePort>`
        /// - `<localUnixPath>:<remoteUnixPath>`
        static func parse(_ spec: String) -> ForwardSpec? {
            let parts = spec.split(separator: ":", omittingEmptySubsequences: false).map(String.init)
            if parts.count == 2 {
                if let lp = UInt16(parts[0]), let rp = UInt16(parts[1]), lp > 0, rp > 0 {
                    return ForwardSpec(localPort: lp, localUnixPath: nil, remoteHost: "127.0.0.1", remotePort: rp, remoteUnixPath: nil)
                }
                if !parts[0].isEmpty && !parts[1].isEmpty {
                    return ForwardSpec(localPort: nil, localUnixPath: parts[0], remoteHost: nil, remotePort: nil, remoteUnixPath: parts[1])
                }
                return nil
            }
            if parts.count == 3, let lp = UInt16(parts[0]), !parts[1].isEmpty, let rp = UInt16(parts[2]), lp > 0, rp > 0 {
                return ForwardSpec(localPort: lp, localUnixPath: nil, remoteHost: parts[1], remotePort: rp, remoteUnixPath: nil)
            }
            return nil
        }
    }

    static func runForward(
        spec rawSpec: String,
        socketPath: String,
        appVersion: String
    ) -> Int32 {
        guard let spec = ForwardSpec.parse(rawSpec) else {
            CLIOutput.stderr("treemux-helper forward: invalid spec '\(rawSpec)' (use localPort:remoteHost:remotePort or localSock:remoteSock)")
            return 2
        }

        let listenFD: Int32
        if let localPort = spec.localPort {
            listenFD = bindLocalTCP(port: localPort)
        } else if let localUnix = spec.localUnixPath {
            listenFD = bindLocalUnix(path: localUnix)
        } else {
            return 2
        }
        guard listenFD >= 0 else {
            CLIOutput.stderr("treemux-helper forward: failed to bind local listener")
            return 1
        }
        defer {
            Sys.close(listenFD)
            if let localUnix = spec.localUnixPath { unlink(localUnix) }
        }

        CLIOutput.stderr("forwarding \(rawSpec) via \(socketPath) (Ctrl-C to stop)")

        while true {
            let clientFD = accept(listenFD, nil, nil)
            if clientFD < 0 {
                if errno == EINTR { continue }
                break
            }
            _ = fcntl(clientFD, F_SETFD, FD_CLOEXEC)
            let thread = Thread {
                pumpForwardedConnection(localFD: clientFD, spec: spec, socketPath: socketPath, appVersion: appVersion)
            }
            thread.start()
        }
        return 0
    }

    private static func pumpForwardedConnection(
        localFD: Int32,
        spec: ForwardSpec,
        socketPath: String,
        appVersion: String
    ) {
        defer { Sys.close(localFD) }
        let client = CLIClient(options: .init(socketPath: socketPath, clientVersion: appVersion, timeout: 10))
        let channelID: UInt32 = 1
        do {
            _ = try client.connect()
            let openMsg = ForwardOpenMessage(
                channelID: channelID,
                targetHost: spec.remoteHost,
                targetPort: spec.remotePort,
                unixSocketPath: spec.remoteUnixPath
            )
            let replyFrame = try client.request(
                DaemonFrame(type: .forwardOpen, payload: try DaemonMessageCoding.encode(openMsg)),
                expecting: [.forwardOpened]
            )
            let opened = try DaemonMessageCoding.decode(ForwardOpenedMessage.self, from: replyFrame.payload)
            guard opened.ok else { return }

            let stopLock = NSLock()
            var stopped = false

            // Background thread: local socket -> daemon FORWARD_DATA
            let upThread = Thread {
                var buf = [UInt8](repeating: 0, count: 32 * 1024)
                while true {
                    let n = recv(localFD, &buf, buf.count, 0)
                    if n <= 0 { break }
                    let chunk = Data(buf[0..<n])
                    let msg = ForwardDataMessage(channelID: channelID, dataBase64: chunk.base64EncodedString())
                    if let payload = try? DaemonMessageCoding.encode(msg) {
                        if (try? client.send(DaemonFrame(type: .forwardData, payload: payload))) == nil { break }
                    }
                }
                stopLock.lock()
                let wasStopped = stopped
                stopped = true
                stopLock.unlock()
                if !wasStopped, let payload = try? DaemonMessageCoding.encode(ForwardCloseMessage(channelID: channelID, reason: "local_eof")) {
                    try? client.send(DaemonFrame(type: .forwardClose, payload: payload))
                }
            }
            upThread.start()

            // Current thread: daemon FORWARD_DATA -> local socket
            while true {
                let frame = try client.receiveNext(within: 3600)
                if frame.type == .forwardData {
                    if let msg = try? DaemonMessageCoding.decode(ForwardDataMessage.self, from: frame.payload),
                       msg.channelID == channelID,
                       let bytes = Data(base64Encoded: msg.dataBase64) {
                        if !Platform.sendAll(localFD, bytes) { break }
                    }
                } else if frame.type == .forwardClose {
                    break
                }
            }
            stopLock.lock()
            stopped = true
            stopLock.unlock()
            Platform.shutdownBoth(localFD)
            client.close()
        } catch {
            client.close()
        }
    }

    private static func bindLocalTCP(port: UInt16) -> Int32 {
        #if canImport(Darwin)
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        #else
        let fd = socket(AF_INET, Int32(SOCK_STREAM.rawValue), 0)
        #endif
        guard fd >= 0 else { return -1 }
        var reuse: Int32 = 1
        _ = setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &reuse, socklen_t(MemoryLayout<Int32>.size))
        var addr = sockaddr_in()
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = port.bigEndian
        addr.sin_addr = in_addr(s_addr: inet_addr("127.0.0.1"))
        let ok = withUnsafePointer(to: &addr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) == 0
            }
        }
        guard ok, listen(fd, 16) == 0 else {
            Sys.close(fd)
            return -1
        }
        return fd
    }

    private static func bindLocalUnix(path: String) -> Int32 {
        unlink(path)
        let fd = Platform.unixStreamSocket()
        guard fd >= 0 else { return -1 }
        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        let bytes = Array(path.utf8)
        guard bytes.count < MemoryLayout.size(ofValue: addr.sun_path) else {
            Sys.close(fd)
            return -1
        }
        withUnsafeMutableBytes(of: &addr.sun_path) { $0.copyBytes(from: bytes) }
        let ok = withUnsafePointer(to: &addr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                bind(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) == 0
            }
        }
        guard ok, chmod(path, 0o600) == 0, listen(fd, 16) == 0 else {
            Sys.close(fd)
            return -1
        }
        return fd
    }
}
