//
//  SSHAskpassBroker.swift
//  Treemux
//
//  GUI-side `SSH_ASKPASS` authentication broker.
//  Listens on a 0600 same-UID Unix socket (`<stateDir>/askpass.sock`), verifies
//  a per-session random token, and presents native macOS dialogs for SSH
//  passwords, private-key passphrases, 2FA/OTP codes, and first-time host-key
//  confirmations.
//

import AppKit
import Darwin
import Foundation
import Security

@MainActor
final class SSHAskpassBroker {
    static let shared = SSHAskpassBroker()

    private let stateDirectory: URL
    private let socketURL: URL
    private let wrapperURL: URL
    private let sessionToken: String
    private var listenFD: Int32 = -1
    private var acceptThread: Thread?
    private var isRunning = false

    /// Test hook: replaces the modal NSAlert with an automated handler.
    var promptHandler: (@MainActor (SSHAskpassRequest, SSHAskpassPromptKind) -> SSHAskpassResponse)?

    init(stateDirectory: URL = treemuxStateDirectoryURL()) {
        self.stateDirectory = stateDirectory
        self.socketURL = DaemonPaths.askpassSocketURL(stateDirectory: stateDirectory)
        self.wrapperURL = DaemonPaths.askpassWrapperURL(stateDirectory: stateDirectory)
        self.sessionToken = Self.generateToken()
    }

    /// Starts the local Unix socket broker and writes the `0700` `treemux-askpass`
    /// wrapper script pointing to the bundled `treemux-helper`.
    func start() {
        guard !isRunning, !DaemonLauncher.isRunningUnderTests else { return }
        guard prepareWrapperScript() else { return }

        try? FileManager.default.createDirectory(
            at: stateDirectory,
            withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700]
        )
        unlink(socketURL.path)

        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { return }
        _ = fcntl(fd, F_SETFD, FD_CLOEXEC)

        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        let bytes = Array(socketURL.path.utf8)
        guard bytes.count < MemoryLayout.size(ofValue: addr.sun_path) else {
            Darwin.close(fd)
            return
        }
        withUnsafeMutableBytes(of: &addr.sun_path) { $0.copyBytes(from: bytes) }
        let len = socklen_t(MemoryLayout<sockaddr_un>.size)
        let bound = withUnsafePointer(to: &addr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, len) == 0 }
        }
        guard bound, chmod(socketURL.path, 0o600) == 0, listen(fd, 8) == 0 else {
            Darwin.close(fd)
            unlink(socketURL.path)
            return
        }

        listenFD = fd
        isRunning = true
        let expectedToken = sessionToken
        let thread = Thread { [weak self] in
            self?.acceptLoop(listenFD: fd, expectedToken: expectedToken)
        }
        thread.name = "treemux.ssh-askpass-broker"
        thread.qualityOfService = .userInitiated
        acceptThread = thread
        thread.start()
    }

    func stop() {
        guard isRunning else { return }
        isRunning = false
        if listenFD >= 0 {
            Darwin.shutdown(listenFD, SHUT_RDWR)
            Darwin.close(listenFD)
            listenFD = -1
        }
        unlink(socketURL.path)
        acceptThread = nil
    }

    /// Returns environment variables that enable OpenSSH `SSH_ASKPASS` routing
    /// back to this GUI broker. When the broker is not active, returns `base`
    /// unchanged.
    func sshEnvironment(
        base: [String: String] = ProcessInfo.processInfo.environment,
        hostHint: String? = nil
    ) -> [String: String] {
        var env = DaemonLauncher.helperEnvironment(base)
        guard isRunning, FileManager.default.isExecutableFile(atPath: wrapperURL.path) else {
            return env
        }
        env["SSH_ASKPASS"] = wrapperURL.path
        env["SSH_ASKPASS_REQUIRE"] = "force"
        env["TREEMUX_ASKPASS_SOCK"] = socketURL.path
        env["TREEMUX_ASKPASS_TOKEN"] = sessionToken
        env["DISPLAY"] = env["DISPLAY"] ?? "treemux:0"
        if let hostHint, !hostHint.isEmpty {
            env["TREEMUX_ASKPASS_HOST"] = hostHint
        }
        return env
    }

    // MARK: - Wrapper script

    private func prepareWrapperScript() -> Bool {
        guard let helper = DaemonLauncher.helperExecutablePath() else { return false }
        let binDir = wrapperURL.deletingLastPathComponent()
        do {
            try FileManager.default.createDirectory(
                at: binDir,
                withIntermediateDirectories: true,
                attributes: [.posixPermissions: 0o700]
            )
            let escapedHelper = helper.replacingOccurrences(of: "'", with: "'\\''")
            let script = """
            #!/bin/sh
            exec '\(escapedHelper)' __internal askpass "$@"
            """
            try script.write(to: wrapperURL, atomically: true, encoding: .utf8)
            _ = chmod(wrapperURL.path, 0o700)
            return true
        } catch {
            return false
        }
    }

    // MARK: - Accept & Handle

    nonisolated private func acceptLoop(listenFD: Int32, expectedToken: String) {
        while true {
            let clientFD = accept(listenFD, nil, nil)
            if clientFD < 0 {
                if errno == EINTR { continue }
                return
            }
            _ = fcntl(clientFD, F_SETFD, FD_CLOEXEC)
            // Verify same-UID peer before reading anything.
            var peerUID: uid_t = 0
            var peerGID: gid_t = 0
            guard getpeereid(clientFD, &peerUID, &peerGID) == 0, peerUID == getuid() else {
                Darwin.close(clientFD)
                continue
            }
            handleConnection(fd: clientFD, expectedToken: expectedToken)
        }
    }

    nonisolated private func handleConnection(fd: Int32, expectedToken: String) {
        defer { Darwin.close(fd) }

        var data = Data()
        var buf = [UInt8](repeating: 0, count: 4096)
        while data.count < 16 * 1024 {
            let n = recv(fd, &buf, buf.count, 0)
            if n < 0 {
                if errno == EINTR { continue }
                return
            }
            if n == 0 { break }
            data.append(contentsOf: buf[0..<n])
            if data.contains(0x0A) { break }
        }
        guard let end = data.firstIndex(of: 0x0A) ?? (data.isEmpty ? nil : data.endIndex) else { return }
        let lineData = data.subdata(in: 0..<end)
        guard let request = try? DaemonMessageCoding.decode(SSHAskpassRequest.self, from: lineData),
              request.token == expectedToken else {
            return
        }

        let sem = DispatchSemaphore(value: 0)
        var reply = SSHAskpassResponse(accepted: false, value: nil)
        DispatchQueue.main.async {
            MainActor.assumeIsolated {
                reply = self.presentPrompt(request)
            }
            sem.signal()
        }
        _ = sem.wait(timeout: .now() + 180)

        if var encoded = try? DaemonMessageCoding.encode(reply) {
            encoded.append(0x0A)
            encoded.withUnsafeBytes { raw in
                guard let base = raw.baseAddress else { return }
                var written = 0
                while written < raw.count {
                    let n = Darwin.send(fd, base + written, raw.count - written, 0)
                    if n <= 0 { break }
                    written += n
                }
            }
        }
    }

    // MARK: - Native GUI Prompt

    func presentPrompt(_ request: SSHAskpassRequest) -> SSHAskpassResponse {
        let kind = SSHAskpassClassifier.classify(prompt: request.prompt)
        if let promptHandler {
            return promptHandler(request, kind)
        }

        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.alertStyle = (kind == .hostKeyConfirm) ? .warning : .informational

        let hostSuffix = request.hostHint.flatMap { $0.isEmpty ? nil : " (\($0))" } ?? ""
        switch kind {
        case .hostKeyConfirm:
            alert.messageText = String(localized: "Verify SSH Host Key", bundle: L10n.bundle) + hostSuffix
            alert.informativeText = request.prompt
            let trust = alert.addButton(withTitle: String(localized: "Trust and Continue", bundle: L10n.bundle))
            trust.keyEquivalent = ""
            let cancel = alert.addButton(withTitle: String(localized: "Cancel", bundle: L10n.bundle))
            cancel.keyEquivalent = "\r"
            let accepted = alert.runModal() == .alertFirstButtonReturn
            return SSHAskpassResponse(accepted: accepted, value: accepted ? "yes" : nil)

        case .password, .passphrase, .verificationCode:
            switch kind {
            case .password:
                alert.messageText = String(localized: "SSH Password Required", bundle: L10n.bundle) + hostSuffix
            case .passphrase:
                alert.messageText = String(localized: "SSH Key Passphrase Required", bundle: L10n.bundle) + hostSuffix
            case .verificationCode:
                alert.messageText = String(localized: "SSH Verification Code Required", bundle: L10n.bundle) + hostSuffix
            case .hostKeyConfirm:
                break
            }
            alert.informativeText = request.prompt

            let field: NSTextField = (kind == .verificationCode)
                ? NSTextField(frame: NSRect(x: 0, y: 0, width: 280, height: 24))
                : NSSecureTextField(frame: NSRect(x: 0, y: 0, width: 280, height: 24))
            field.placeholderString = (kind == .verificationCode)
                ? String(localized: "Enter verification code", bundle: L10n.bundle)
                : String(localized: "Enter password or passphrase", bundle: L10n.bundle)
            alert.accessoryView = field
            alert.window.initialFirstResponder = field

            let ok = alert.addButton(withTitle: String(localized: "Continue", bundle: L10n.bundle))
            ok.keyEquivalent = "\r"
            let cancel = alert.addButton(withTitle: String(localized: "Cancel", bundle: L10n.bundle))
            cancel.keyEquivalent = "\u{1B}"

            let accepted = alert.runModal() == .alertFirstButtonReturn
            return SSHAskpassResponse(accepted: accepted, value: accepted ? field.stringValue : nil)
        }
    }

    private static func generateToken() -> String {
        var bytes = [UInt8](repeating: 0, count: 32)
        _ = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        return bytes.map { String(format: "%02x", $0) }.joined()
    }
}
