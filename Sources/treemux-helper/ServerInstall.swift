//
//  ServerInstall.swift
//  treemux-helper
//
//  `treemux-helper server install <ssh-target> [-i identity] [-p port]
//   [--binaries-dir <dir>] [--app-version <v>]`
//  `treemux-helper server uninstall <ssh-target> [-i identity] [-p port]`
//
//  Multi-platform Treemux Server installer (P2-4):
//  - Linux (`aarch64` / `x86_64`): uploads the static Linux helper, configures
//    systemd socket activation (`treemux-server.socket` + `treemux-server.service`
//    with `--restore`) and enables linger when available.
//  - macOS (`arm64` / `x86_64`): uploads the macOS helper binary and installs a
//    per-user `launchd` LaunchAgent (`com.batchzero.treemux.server.plist`).
//  - Reuses a single OpenSSH `ControlMaster` connection across all install steps
//    and honors `SSH_ASKPASS` for interactive GUI authentication.
//

import Foundation

enum ServerInstaller {
    static let serviceName = "treemux-server"
    static let macLaunchAgentLabel = "com.batchzero.treemux.server"
    /// Expanded by the remote login shell (`~` inside single quotes would not be).
    static let remoteRoot = "$HOME/.treemux/server"

    enum RemoteOS: String, Equatable {
        case linux
        case darwin
    }

    struct Options {
        var target: String
        var port: Int?
        var identityFile: String?
        var binariesDirectory: String?
        var appVersion: String
        var uninstall: Bool
    }

    static func run(_ options: Options) -> Int32 {
        do {
            if options.uninstall {
                try uninstall(options)
            } else {
                try install(options)
            }
            return 0
        } catch {
            print("error: \(error.localizedDescription)")
            return 1
        }
    }

    // MARK: - Install

    private static func install(_ options: Options) throws {
        let ssh = SSH(options)
        defer { ssh.closeMaster() }

        print("==> checking \(options.target)")
        let unameOut = try ssh.capture("uname -s; uname -m")
        let lines = unameOut.components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        guard lines.count >= 2 else {
            throw InstallError.unsupportedPlatform(unameOut.trimmingCharacters(in: .whitespacesAndNewlines))
        }
        let osName = lines[0]
        let machine = lines[1]
        guard let remoteOS = Self.platform(forUnameS: osName) else {
            throw InstallError.unsupportedPlatform("\(osName) \(machine)")
        }
        guard let arch = Self.architecture(forMachine: machine) else {
            throw InstallError.unsupportedArchitecture(machine)
        }
        print("==> host platform: \(osName) \(machine) (\(remoteOS.rawValue)/\(arch))")

        let version = options.appVersion.isEmpty ? "dev" : options.appVersion
        guard let binary = try locateBinary(os: remoteOS, arch: arch, binariesDirectory: options.binariesDirectory) else {
            throw InstallError.noBinary(os: remoteOS, arch: arch)
        }
        let binaryVersion = try Self.version(ofBinaryAt: binary, fallback: version)
        print("==> uploading \(URL(fileURLWithPath: binary).lastPathComponent) as version \(binaryVersion)")

        let remoteDirectory = "\(remoteRoot)/versions/\(binaryVersion)"
        _ = try ssh.capture("mkdir -p \"\(remoteDirectory)\" && chmod 700 \"$HOME/.treemux\" \"\(remoteRoot)\"")
        try ssh.upload(file: binary, to: "\(remoteDirectory)/treemux-helper")
        _ = try ssh.capture("chmod 755 \"\(remoteDirectory)/treemux-helper\" && ln -sfn 'versions/\(binaryVersion)' \"\(remoteRoot)/current\"")

        print("==> configuring service")
        let serviceDescription: String
        switch remoteOS {
        case .linux:
            let enabled = try configureLinuxSystemdService(ssh)
            serviceDescription = enabled
                ? "systemd user socket activation (\(serviceName).socket + \(serviceName).service) enabled"
                : "started on demand when Treemux connects"
        case .darwin:
            let enabled = try configureMacLaunchAgent(ssh)
            serviceDescription = enabled
                ? "launchd user agent \(macLaunchAgentLabel) loaded"
                : "started on demand when Treemux connects"
        }

        print("==> verifying")
        let remote = try ssh.capture("\"\(remoteRoot)/current/treemux-helper\" --version")
        print("installed: \(remote.trimmingCharacters(in: .whitespacesAndNewlines)) on \(options.target)")
        print("service: \(serviceDescription)")
    }

    private static func uninstall(_ options: Options) throws {
        let ssh = SSH(options)
        defer { ssh.closeMaster() }

        print("==> removing \(serviceName) on \(options.target)")
        _ = try? ssh.capture("""
            if command -v systemctl >/dev/null 2>&1; then
                systemctl --user disable --now \(serviceName).socket \(serviceName).service 2>/dev/null || true
                rm -f ~/.config/systemd/user/\(serviceName).socket ~/.config/systemd/user/\(serviceName).service
                systemctl --user daemon-reload 2>/dev/null || true
            fi
            if command -v launchctl >/dev/null 2>&1; then
                launchctl bootout "gui/$(id -u)/\(macLaunchAgentLabel)" 2>/dev/null || true
                rm -f "$HOME/Library/LaunchAgents/\(macLaunchAgentLabel).plist"
            fi
            """)
        // `serve[r]`: the pattern must not match this very command line, or
        // pkill would kill the shell running it (ssh then exits 255).
        _ = try ssh.capture("pkill -f 'treemux-helper serve[r]' 2>/dev/null; rm -rf \"\(remoteRoot)\"; true")
        print("uninstalled from \(options.target)")
    }

    // MARK: - Platform & Binary Resolution

    static func platform(forUnameS os: String) -> RemoteOS? {
        switch os.lowercased() {
        case "linux": return .linux
        case "darwin": return .darwin
        default: return nil
        }
    }

    static func architecture(forMachine machine: String) -> String? {
        switch machine.lowercased() {
        case "aarch64", "arm64": return "aarch64"
        case "x86_64", "amd64": return "x86_64"
        default: return nil
        }
    }

    static func localDarwinArchitecture() -> String {
        #if arch(arm64)
        return "aarch64"
        #elseif arch(x86_64)
        return "x86_64"
        #else
        return "unknown"
        #endif
    }

    static func locateBinary(os: RemoteOS = .linux, arch: String, binariesDirectory: String?) throws -> String? {
        if os == .darwin {
            // On macOS hosts with matching architecture, reuse our own bundled macOS binary.
            #if os(macOS)
            if arch == localDarwinArchitecture(),
               let own = RelaySupport.executablePath(),
               FileManager.default.isReadableFile(atPath: own) {
                return own
            }
            #endif
            if let binariesDirectory {
                let candidate = URL(fileURLWithPath: binariesDirectory, isDirectory: true)
                    .appendingPathComponent("treemux-helper-\(arch)-macos").path
                if FileManager.default.isReadableFile(atPath: candidate) { return candidate }
            }
            return nil
        }

        let candidates: [URL]
        if let binariesDirectory {
            candidates = [URL(fileURLWithPath: binariesDirectory, isDirectory: true)]
        } else {
            let own = RelaySupport.executablePath() ?? ""
            candidates = [
                URL(fileURLWithPath: own).deletingLastPathComponent().appendingPathComponent("linux", isDirectory: true),
                URL(fileURLWithPath: own).deletingLastPathComponent().deletingLastPathComponent()
                    .appendingPathComponent("Resources/linux-server", isDirectory: true),
            ]
        }
        let names = ["treemux-helper-\(arch)-linux-static", "treemux-helper-\(arch)-linux"]
        for directory in candidates {
            for name in names {
                let path = directory.appendingPathComponent(name).path
                if FileManager.default.isReadableFile(atPath: path) { return path }
            }
        }
        return nil
    }

    /// Backwards-compatible overload for Linux-only callers/tests.
    static func locateBinary(arch: String, binariesDirectory: String?) throws -> String? {
        try locateBinary(os: .linux, arch: arch, binariesDirectory: binariesDirectory)
    }

    static func version(ofBinaryAt path: String, fallback: String) throws -> String {
        let sibling = URL(fileURLWithPath: path).appendingPathExtension("version")
        if let text = try? String(contentsOf: sibling, encoding: .utf8) {
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty { return trimmed }
        }
        return fallback
    }

    // MARK: - Linux systemd Socket Activation

    static var linuxSocketUnit: String {
        """
        [Unit]
        Description=Treemux Server Socket (on-demand activation)

        [Socket]
        ListenStream=%h/.treemux/server/treemux.sock
        SocketMode=0600
        DirectoryMode=0700
        RemoveOnStop=true

        [Install]
        WantedBy=sockets.target

        """
    }

    static var linuxServiceUnit: String {
        """
        [Unit]
        Description=Treemux Server (remote terminal sessions)
        After=network.target
        Requires=\(serviceName).socket

        [Service]
        Type=simple
        ExecStart=%h/.treemux/server/current/treemux-helper server --state-dir %h/.treemux --restore --idle-minutes 10
        Restart=on-failure
        RestartSec=2
        KillMode=mixed

        [Install]
        WantedBy=default.target

        """
    }

    @discardableResult
    static func configureLinuxSystemdService(_ ssh: SSH) throws -> Bool {
        let escapedSocket = linuxSocketUnit.replacingOccurrences(of: "'", with: "'\\''")
        let escapedService = linuxServiceUnit.replacingOccurrences(of: "'", with: "'\\''")
        let script = """
        mkdir -p ~/.config/systemd/user \
        && printf '%s' '\(escapedSocket)' > ~/.config/systemd/user/\(serviceName).socket \
        && printf '%s' '\(escapedService)' > ~/.config/systemd/user/\(serviceName).service \
        && systemctl --user daemon-reload 2>/dev/null \
        && if systemctl --user is-active --quiet \(serviceName).service 2>/dev/null; then \
            if "\(remoteRoot)/current/treemux-helper" stop --if-idle 2>/dev/null; then \
                systemctl --user restart \(serviceName).socket \(serviceName).service 2>/dev/null || true; \
            fi; \
        else \
            systemctl --user enable --now \(serviceName).socket 2>/dev/null; \
        fi \
        && systemctl --user enable \(serviceName).socket 2>/dev/null \
        && echo TREEMUX_SYSTEMD_OK
        """
        let output = (try? ssh.capture(script)) ?? ""
        guard output.contains("TREEMUX_SYSTEMD_OK") else { return false }
        _ = try? ssh.capture("loginctl enable-linger 2>/dev/null; true")
        return true
    }

    // MARK: - macOS Remote LaunchAgent

    static func macLaunchAgentPlist(homePath: String) -> String {
        let helperPath = "\(homePath)/.treemux/server/current/treemux-helper"
        let stateDir = "\(homePath)/.treemux"
        let logPath = "\(homePath)/.treemux/server/server.log"
        return """
        <?xml version="1.0" encoding="UTF-8"?>
        <!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
        <plist version="1.0">
        <dict>
            <key>Label</key>
            <string>\(macLaunchAgentLabel)</string>
            <key>ProgramArguments</key>
            <array>
                <string>\(helperPath)</string>
                <string>server</string>
                <string>--state-dir</string>
                <string>\(stateDir)</string>
                <string>--restore</string>
                <string>--idle-minutes</string>
                <string>0</string>
            </array>
            <key>RunAtLoad</key>
            <true/>
            <key>KeepAlive</key>
            <dict>
                <key>SuccessfulExit</key>
                <false/>
            </dict>
            <key>StandardOutPath</key>
            <string>\(logPath)</string>
            <key>StandardErrorPath</key>
            <string>\(logPath)</string>
        </dict>
        </plist>
        """
    }

    @discardableResult
    static func configureMacLaunchAgent(_ ssh: SSH) throws -> Bool {
        let home = try ssh.capture("printf '%s' \"$HOME\"").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !home.isEmpty else { return false }
        let plist = macLaunchAgentPlist(homePath: home)
        let escaped = plist.replacingOccurrences(of: "'", with: "'\\''")
        let plistPath = "$HOME/Library/LaunchAgents/\(macLaunchAgentLabel).plist"
        let script = """
        mkdir -p "$HOME/Library/LaunchAgents" \
        && printf '%s' '\(escaped)' > "\(plistPath)" \
        && chmod 644 "\(plistPath)" \
        && ("\(remoteRoot)/current/treemux-helper" stop --if-idle 2>/dev/null || true) \
        && launchctl bootout "gui/$(id -u)/\(macLaunchAgentLabel)" 2>/dev/null || true \
        && launchctl bootstrap "gui/$(id -u)" "\(plistPath)" 2>/dev/null \
        && echo TREEMUX_LAUNCHD_OK
        """
        let output = (try? ssh.capture(script)) ?? ""
        return output.contains("TREEMUX_LAUNCHD_OK")
    }

    // MARK: - Multiplexed SSH

    struct SSH {
        let options: Options
        private let controlPath: String

        init(_ options: Options) {
            self.options = options
            let tmpDir = NSTemporaryDirectory()
            self.controlPath = (tmpDir as NSString).appendingPathComponent("tmx-inst-\(getpid())-\(UUID().uuidString.prefix(8)).sock")
        }

        var arguments: [String] {
            var arguments = [
                "-T",
                "-o", "ConnectTimeout=10",
                "-o", "StrictHostKeyChecking=accept-new",
                "-o", "ControlMaster=auto",
                "-o", "ControlPath=\(controlPath)",
                "-o", "ControlPersist=30s",
            ]
            if let port = options.port { arguments += ["-p", String(port)] }
            if let identityFile = options.identityFile, !identityFile.isEmpty { arguments += ["-i", identityFile] }
            arguments.append(options.target)
            return arguments
        }

        func closeMaster() {
            guard FileManager.default.fileExists(atPath: controlPath) else { return }
            let proc = Process()
            proc.executableURL = URL(fileURLWithPath: "/usr/bin/ssh")
            proc.arguments = ["-O", "exit", "-S", controlPath, options.target]
            proc.standardInput = FileHandle.nullDevice
            proc.standardOutput = FileHandle.nullDevice
            proc.standardError = FileHandle.nullDevice
            try? proc.run()
            proc.waitUntilExit()
            try? FileManager.default.removeItem(atPath: controlPath)
        }

        func capture(_ command: String) throws -> String {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/ssh")
            process.arguments = arguments + [command]
            let output = Pipe()
            let error = Pipe()
            process.standardOutput = output
            process.standardError = error
            process.standardInput = FileHandle.nullDevice
            try process.run()
            let data = output.fileHandleForReading.readDataToEndOfFile()
            let errorData = error.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            let text = String(data: data, encoding: .utf8) ?? ""
            let errorText = String(data: errorData, encoding: .utf8) ?? ""
            guard process.terminationStatus == 0 else {
                throw InstallError.remote(command: command, status: process.terminationStatus, output: (errorText + text).trimmingCharacters(in: .whitespacesAndNewlines))
            }
            return text
        }

        func upload(file: String, to remotePath: String) throws {
            let handle = FileHandle(forReadingAtPath: file)
            guard let handle else { throw InstallError.fileUnreadable(file) }
            defer { try? handle.close() }
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/ssh")
            process.arguments = arguments + ["cat > \"\(remotePath)\""]
            let input = Pipe()
            let error = Pipe()
            process.standardInput = input
            process.standardOutput = FileHandle.nullDevice
            process.standardError = error
            try process.run()
            while true {
                let chunk = handle.readData(ofLength: 1 << 20)
                if chunk.isEmpty { break }
                input.fileHandleForWriting.write(chunk)
            }
            try? input.fileHandleForWriting.close()
            let errorData = error.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            guard process.terminationStatus == 0 else {
                throw InstallError.remote(command: "upload", status: process.terminationStatus, output: String(data: errorData, encoding: .utf8) ?? "")
            }
        }
    }

    enum InstallError: Error, LocalizedError {
        case unsupportedPlatform(String)
        case unsupportedArchitecture(String)
        case noBinary(os: RemoteOS, arch: String)
        case fileUnreadable(String)
        case remote(command: String, status: Int32, output: String)

        var errorDescription: String? {
            switch self {
            case .unsupportedPlatform(let info):
                return "unsupported remote platform \(info); Treemux Server supports Linux and macOS"
            case .unsupportedArchitecture(let machine):
                return "unsupported host architecture \(machine); Treemux Server ships for aarch64 and x86_64"
            case .noBinary(let os, let arch):
                if os == .darwin {
                    return "no macOS \(arch) treemux-helper binary found (pass --binaries-dir with treemux-helper-\(arch)-macos)"
                }
                return "no treemux-helper-\(arch)-linux binary found. Build it with scripts/build-linux-helper.sh --static --arch \(arch) --output dist/linux (the Xcode build bundles dist/linux into the app), or download it from the Treemux release."
            case .fileUnreadable(let path):
                return "cannot read \(path)"
            case .remote(let command, let status, let output):
                return "ssh \(command) failed (exit \(status))\(output.isEmpty ? "" : ": " + output)"
            }
        }
    }
}
