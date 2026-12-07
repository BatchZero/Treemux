//
//  ServerCrossHost.swift
//  treemux-helper
//
//  Server-side handlers for cross-host tooling multiplexed over the single-host
//  SSH Unix socket tunnel (P2-4):
//  - `forwardOpen` / `forwardData` / `forwardClose`: TCP & Unix socket forwarding
//  - `fileTransferBegin` / `fileTransferChunk` / `fileTransferEnd`: atomic
//    chunked upload & download with SHA-256 verification and permission preservation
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

/// Manages active TCP / Unix socket forwarding channels and atomic file
/// transfers scoped to one `ClientConnection`.
final class ClientCrossHostHandler {
    private static let downloadChunkBytes = 64 * 1024

    private struct ForwardChannel {
        let fd: Int32
    }

    private struct ActiveUpload {
        let transferID: UUID
        let finalURL: URL
        let tempURL: URL
        let fd: Int32
        let permissions: UInt16
        var hasher: SHA256
        var totalBytes: UInt64
    }

    private weak var client: ClientConnection?
    private let lock = NSLock()
    private var forwardChannels: [UInt32: ForwardChannel] = [:]
    private var activeUploads: [UUID: ActiveUpload] = [:]
    private var closed = false

    init(client: ClientConnection) {
        self.client = client
    }

    func closeAll() {
        lock.lock()
        closed = true
        let channels = forwardChannels
        forwardChannels.removeAll()
        let uploads = activeUploads
        activeUploads.removeAll()
        lock.unlock()

        for (_, ch) in channels {
            Platform.shutdownBoth(ch.fd)
            Sys.close(ch.fd)
        }
        for (_, up) in uploads {
            Sys.close(up.fd)
            try? FileManager.default.removeItem(at: up.tempURL)
        }
    }

    // MARK: - Port / Unix Socket Forwarding

    func handleForwardOpen(_ message: ForwardOpenMessage) {
        let fd: Int32
        let errorMessage: String?

        if let sockPath = message.unixSocketPath, !sockPath.isEmpty {
            let (opened, _) = Platform.connectUnixSocket(path: sockPath)
            if opened >= 0 {
                fd = opened
                errorMessage = nil
            } else {
                fd = -1
                errorMessage = "cannot connect to unix socket \(sockPath)"
            }
        } else if let host = message.targetHost, !host.isEmpty, let port = message.targetPort, port > 0 {
            let opened = Self.connectTCP(host: host, port: port)
            if opened >= 0 {
                fd = opened
                errorMessage = nil
            } else {
                fd = -1
                errorMessage = "cannot connect to \(host):\(port)"
            }
        } else {
            fd = -1
            errorMessage = "forward open requires targetHost+targetPort or unixSocketPath"
        }

        guard fd >= 0 else {
            send(
                type: .forwardOpened,
                value: ForwardOpenedMessage(channelID: message.channelID, ok: false, error: errorMessage)
            )
            return
        }

        _ = fcntl(fd, F_SETFD, FD_CLOEXEC)
        lock.lock()
        if closed {
            lock.unlock()
            Sys.close(fd)
            return
        }
        if let existing = forwardChannels.removeValue(forKey: message.channelID) {
            Platform.shutdownBoth(existing.fd)
            Sys.close(existing.fd)
        }
        forwardChannels[message.channelID] = ForwardChannel(fd: fd)
        lock.unlock()

        send(
            type: .forwardOpened,
            value: ForwardOpenedMessage(channelID: message.channelID, ok: true, error: nil)
        )

        let channelID = message.channelID
        let thread = Thread { [weak self] in
            self?.forwardReadLoop(channelID: channelID, fd: fd)
        }
        thread.name = "treemux-forward-\(channelID)"
        thread.qualityOfService = .userInitiated
        thread.start()
    }

    func handleForwardData(_ message: ForwardDataMessage) {
        guard let bytes = Data(base64Encoded: message.dataBase64), !bytes.isEmpty else { return }
        lock.lock()
        let fd = forwardChannels[message.channelID]?.fd ?? -1
        lock.unlock()
        guard fd >= 0 else { return }
        if !Platform.sendAll(fd, bytes) {
            closeForwardChannel(message.channelID, reason: "write_failed", notifyPeer: true)
        }
    }

    func handleForwardClose(_ message: ForwardCloseMessage) {
        closeForwardChannel(message.channelID, reason: message.reason, notifyPeer: false)
    }

    private func forwardReadLoop(channelID: UInt32, fd: Int32) {
        var buffer = [UInt8](repeating: 0, count: 32 * 1024)
        var reason = "eof"
        while true {
            let n = recv(fd, &buffer, buffer.count, 0)
            if n < 0 {
                if errno == EINTR || errno == EAGAIN { continue }
                reason = "read_error"
                break
            }
            if n == 0 {
                reason = "eof"
                break
            }
            let chunk = Data(buffer[0..<n])
            send(
                type: .forwardData,
                value: ForwardDataMessage(channelID: channelID, dataBase64: chunk.base64EncodedString())
            )
        }
        closeForwardChannel(channelID, reason: reason, notifyPeer: true)
    }

    private func closeForwardChannel(_ channelID: UInt32, reason: String?, notifyPeer: Bool) {
        lock.lock()
        let channel = forwardChannels.removeValue(forKey: channelID)
        let isClosed = closed
        lock.unlock()
        if let channel {
            Platform.shutdownBoth(channel.fd)
            Sys.close(channel.fd)
        }
        if notifyPeer && !isClosed && channel != nil {
            send(type: .forwardClose, value: ForwardCloseMessage(channelID: channelID, reason: reason))
        }
    }

    private static func connectTCP(host: String, port: UInt16) -> Int32 {
        var hints = addrinfo()
        #if canImport(Darwin)
        hints.ai_socktype = SOCK_STREAM
        #else
        hints.ai_socktype = Int32(SOCK_STREAM.rawValue)
        #endif
        hints.ai_family = AF_UNSPEC

        var res: UnsafeMutablePointer<addrinfo>?
        let status = getaddrinfo(host, String(port), &hints, &res)
        guard status == 0, let first = res else { return -1 }
        defer { freeaddrinfo(first) }

        var cur: UnsafeMutablePointer<addrinfo>? = first
        while let info = cur {
            let fd = socket(info.pointee.ai_family, info.pointee.ai_socktype, info.pointee.ai_protocol)
            if fd >= 0 {
                if connect(fd, info.pointee.ai_addr, info.pointee.ai_addrlen) == 0 {
                    return fd
                }
                Sys.close(fd)
            }
            cur = info.pointee.ai_next
        }
        return -1
    }

    // MARK: - Atomic File Transfer (`cp` over DaemonProtocol)

    func handleFileTransferBegin(_ message: FileTransferBeginMessage) {
        let expandedPath = (message.remotePath as NSString).expandingTildeInPath
        let targetURL = URL(fileURLWithPath: expandedPath)

        switch message.direction {
        case "upload":
            let parent = targetURL.deletingLastPathComponent()
            do {
                try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true)
            } catch {
                sendAck(transferID: message.transferID, ok: false, error: "cannot create directory: \(error.localizedDescription)")
                return
            }
            let tmpURL = parent.appendingPathComponent(".\(targetURL.lastPathComponent).treemux-cp.\(message.transferID.uuidString).tmp")
            let mode = mode_t(message.permissions ?? 0o644)
            let fd = open(tmpURL.path, O_CREAT | O_WRONLY | O_TRUNC | O_CLOEXEC, mode)
            guard fd >= 0 else {
                sendAck(transferID: message.transferID, ok: false, error: "open failed: \(String(cString: strerror(errno)))")
                return
            }
            let upload = ActiveUpload(
                transferID: message.transferID,
                finalURL: targetURL,
                tempURL: tmpURL,
                fd: fd,
                permissions: message.permissions ?? 0o644,
                hasher: SHA256(),
                totalBytes: 0
            )
            lock.lock()
            activeUploads[message.transferID] = upload
            lock.unlock()
            sendAck(transferID: message.transferID, ok: true)

        case "download":
            let fd = open(targetURL.path, O_RDONLY | O_CLOEXEC)
            guard fd >= 0 else {
                sendAck(transferID: message.transferID, ok: false, error: "cannot open \(targetURL.path): \(String(cString: strerror(errno)))")
                return
            }
            defer { Sys.close(fd) }
            var st = stat()
            guard fstat(fd, &st) == 0 else {
                sendAck(transferID: message.transferID, ok: false, error: "stat failed")
                return
            }
            let permissions = UInt16(st.st_mode & 0o777)
            let totalSize = UInt64(max(0, st.st_size))
            send(
                type: .fileTransferAck,
                value: FileTransferAckMessage(
                    transferID: message.transferID,
                    ok: true,
                    totalBytes: totalSize,
                    permissions: permissions,
                    sha256: nil,
                    error: nil
                )
            )

            var hasher = SHA256()
            var buffer = [UInt8](repeating: 0, count: Self.downloadChunkBytes)
            var offset: UInt64 = 0
            while true {
                let n = Sys.read(fd, &buffer, buffer.count)
                if n < 0 {
                    if errno == EINTR { continue }
                    sendAck(transferID: message.transferID, ok: false, error: "read error")
                    return
                }
                if n == 0 { break }
                let chunk = Data(buffer[0..<n])
                hasher.update(data: chunk)
                send(
                    type: .fileTransferChunk,
                    value: FileTransferChunkMessage(
                        transferID: message.transferID,
                        offset: offset,
                        dataBase64: chunk.base64EncodedString()
                    )
                )
                offset += UInt64(n)
            }
            let digest = Self.hexDigest(hasher.finalize())
            send(
                type: .fileTransferEnd,
                value: FileTransferEndMessage(transferID: message.transferID, sha256: digest)
            )

        default:
            sendAck(transferID: message.transferID, ok: false, error: "unknown direction \(message.direction)")
        }
    }

    func handleFileTransferChunk(_ message: FileTransferChunkMessage) {
        guard let bytes = Data(base64Encoded: message.dataBase64) else {
            abortUpload(transferID: message.transferID, error: "invalid base64 chunk")
            return
        }
        lock.lock()
        guard var upload = activeUploads[message.transferID] else {
            lock.unlock()
            return
        }
        let ok = writeAll(fd: upload.fd, data: bytes)
        if ok {
            upload.hasher.update(data: bytes)
            upload.totalBytes += UInt64(bytes.count)
            activeUploads[message.transferID] = upload
        }
        lock.unlock()
        if !ok {
            abortUpload(transferID: message.transferID, error: "write failed")
        }
    }

    func handleFileTransferEnd(_ message: FileTransferEndMessage) {
        lock.lock()
        guard let upload = activeUploads.removeValue(forKey: message.transferID) else {
            lock.unlock()
            sendAck(transferID: message.transferID, ok: false, error: "unknown transfer")
            return
        }
        lock.unlock()

        _ = fsync(upload.fd)
        Sys.close(upload.fd)

        let actualDigest = Self.hexDigest(upload.hasher.finalize())
        if let expected = message.sha256, !expected.isEmpty, expected.lowercased() != actualDigest.lowercased() {
            try? FileManager.default.removeItem(at: upload.tempURL)
            sendAck(transferID: message.transferID, ok: false, error: "sha256 mismatch")
            return
        }
        _ = chmod(upload.tempURL.path, mode_t(upload.permissions))
        if rename(upload.tempURL.path, upload.finalURL.path) != 0 {
            let err = String(cString: strerror(errno))
            try? FileManager.default.removeItem(at: upload.tempURL)
            sendAck(transferID: message.transferID, ok: false, error: "atomic rename failed: \(err)")
            return
        }
        send(
            type: .fileTransferAck,
            value: FileTransferAckMessage(
                transferID: message.transferID,
                ok: true,
                totalBytes: upload.totalBytes,
                permissions: upload.permissions,
                sha256: actualDigest,
                error: nil
            )
        )
    }

    private func abortUpload(transferID: UUID, error: String) {
        lock.lock()
        let upload = activeUploads.removeValue(forKey: transferID)
        lock.unlock()
        if let upload {
            Sys.close(upload.fd)
            try? FileManager.default.removeItem(at: upload.tempURL)
        }
        sendAck(transferID: transferID, ok: false, error: error)
    }

    private func writeAll(fd: Int32, data: Data) -> Bool {
        data.withUnsafeBytes { raw in
            guard let base = raw.baseAddress else { return true }
            var written = 0
            while written < raw.count {
                let n = Sys.write(fd, base + written, raw.count - written)
                if n < 0 {
                    if errno == EINTR { continue }
                    return false
                }
                if n == 0 { return false }
                written += n
            }
            return true
        }
    }

    private func sendAck(transferID: UUID, ok: Bool, error: String? = nil) {
        send(
            type: .fileTransferAck,
            value: FileTransferAckMessage(
                transferID: transferID,
                ok: ok,
                totalBytes: nil,
                permissions: nil,
                sha256: nil,
                error: error
            )
        )
    }

    private func send<T: Encodable>(type: DaemonFrameType, value: T) {
        guard let payload = try? DaemonMessageCoding.encode(value) else { return }
        client?.send(DaemonFrame(type: type, payload: payload))
    }

    static func hexDigest(_ digest: SHA256.Digest) -> String {
        digest.map { String(format: "%02x", $0) }.joined()
    }
}
