//
//  ServerInstall.swift
//  treemux-helper
//
//  `treemux-helper server install <ssh-target> [-i identity] [-p port]
//   [--binaries-dir <dir>] [--app-version <v>] [--uninstall]`
//
//  Installs (or upgrades) Treemux Server on a remote host (handoff §5 W1 M4):
//  1. `uname -m` on the host picks `treemux-helper-<arch>-linux` from
//     `--binaries-dir` (the app ships them under `Contents/Helpers/linux/`).
//  2. The binary is streamed over ssh into `~/.treemux/server/versions/<v>/`
//     and `~/.treemux/server/current` is re-pointed (Rex-style versioned dirs).
//  3. A systemd user unit (`Restart=on-failure`, `KillMode=mixed`) is written
//     and enabled when `systemctl --user` works, plus `loginctl enable-linger`;
//     otherwise the server is started on demand by the relay client.
//  4. `treemux-helper --version` on the host verifies the install.
//
//  Every step prints one line; the GUI shows the output in an alert. Exit
//  code 0 on success, 1 on failure (last line says why).
//

import Foundation

enum ServerInstaller {
    static let serviceName = "treemux-server"
    /// Expanded by the remote login shell (`~` inside single quotes would not be).
    static let remoteRoot = "$HOME/.treemux/server"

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
        print("==> checking \(options.target)")
        let machine = try ssh.capture("uname -m").trimmingCharacters(in: .whitespacesAndNewlines)
        let arch = Self.architecture(forMachine: machine)
        guard let arch else { throw InstallError.unsupportedArchitecture(machine) }
        print("==> host architecture: \(machine) (\(arch))")

        let version = options.appVersion.isEmpty ? "dev" : options.appVersion
        guard let binary = try locateBinary(arch: arch, binariesDirectory: options.binariesDirectory) else {
            throw InstallError.noBinary(arch: arch)
        }
        let binaryVersion = try Self.version(ofBinaryAt: binary, fallback: version)
        print("==> uploading \(URL(fileURLWithPath: binary).lastPathComponent) as version \(binaryVersion)")

        let remoteDirectory = "\(remoteRoot)/versions/\(binaryVersion)"
        _ = try ssh.capture("mkdir -p \"\(remoteDirectory)\"")
        try ssh.upload(file: binary, to: "\(remoteDirectory)/treemux-helper")
        _ = try ssh.capture("chmod 755 \"\(remoteDirectory)/treemux-helper\" && ln -sfn 'versions/\(binaryVersion)' \"\(remoteRoot)/current\"")

        print("==> configuring service")
        let service = try configureService(ssh)
        print("==> verifying")
        let remote = try ssh.capture("\"\(remoteRoot)/current/treemux-helper\" --version")
        print("installed: \(remote.trimmingCharacters(in: .whitespacesAndNewlines)) on \(options.target)")
        if service { print("service: systemd user unit \(serviceName).service enabled") } else {
            print("service: started on demand when Treemux connects")
        }
    }

    private static func uninstall(_ options: Options) throws {
        let ssh = SSH(options)
        print("==> removing \(serviceName).service on \(options.target)")
        _ = try? ssh.capture("systemctl --user disable --now \(serviceName).service 2>/dev/null; rm -f ~/.config/systemd/user/\(serviceName).service; systemctl --user daemon-reload 2>/dev/null; true")
        // `serve[r]`: the pattern must not match this very command line, or
        // pkill would kill the shell running it (ssh then exits 255).
        _ = try ssh.capture("pkill -f 'treemux-helper serve[r]' 2>/dev/null; rm -rf \"\(remoteRoot)\"; true")
        print("uninstalled from \(options.target)")
    }

    // MARK: - Pieces

    static func architecture(forMachine machine: String) -> String? {
        switch machine.lowercased() {
        case "aarch64", "arm64": return "aarch64"
        case "x86_64", "amd64": return "x86_64"
        default: return nil
        }
    }

    /// `treemux-helper-<arch>-linux` or `…-linux-static` in `directory`
    /// (default: a `linux/` folder next to this executable, as the app ships it).
    static func locateBinary(arch: String, binariesDirectory: String?) throws -> String? {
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

    /// The version a binary reports: Linux binaries cannot run here, so the
    /// version comes from a sibling `<binary>.version` file written by the
    /// build script, else `fallback`.
    static func version(ofBinaryAt path: String, fallback: String) throws -> String {
        let sibling = URL(fileURLWithPath: path).appendingPathExtension("version")
        if let text = try? String(contentsOf: sibling, encoding: .utf8) {
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty { return trimmed }
        }
        return fallback
    }

    /// Writes and enables the systemd user unit. Returns false (and leaves the
    /// on-demand start to the relay client) when there is no user manager.
    @discardableResult
    static func configureService(_ ssh: SSH) throws -> Bool {
        let unit = """
        [Unit]
        Description=Treemux Server (remote terminal sessions)
        After=network.target

        [Service]
        Type=simple
        ExecStart=%h/.treemux/server/current/treemux-helper server --state-dir %h/.treemux --idle-minutes 0
        Restart=on-failure
        RestartSec=2
        KillMode=mixed

        [Install]
        WantedBy=default.target

        """
        let escaped = unit.replacingOccurrences(of: "'", with: "'\\''")
        // Write unit, reload systemd, and upgrade cleanly: if an older server is
        // running with zero active sessions (`stop --if-idle` succeeds), restart
        // the unit onto the newly installed version; otherwise leave active
        // sessions undisturbed.
        let script = """
        mkdir -p ~/.config/systemd/user && printf '%s' '\(escaped)' > ~/.config/systemd/user/\(serviceName).service \
        && systemctl --user daemon-reload 2>/dev/null \
        && if systemctl --user is-active --quiet \(serviceName).service 2>/dev/null; then \
            if "\(remoteRoot)/current/treemux-helper" stop --if-idle 2>/dev/null; then \
                systemctl --user restart \(serviceName).service 2>/dev/null; \
            fi; \
        else \
            systemctl --user enable --now \(serviceName).service 2>/dev/null; \
        fi \
        && systemctl --user enable \(serviceName).service 2>/dev/null \
        && echo TREEMUX_SYSTEMD_OK
        """
        // No user manager (minimal container, `sshd` without PAM session):
        // not an error, the relay client starts the server on demand.
        let output = (try? ssh.capture(script)) ?? ""
        guard output.contains("TREEMUX_SYSTEMD_OK") else { return false }
        // Keep the user manager (and so the service) alive after logout; best effort.
        _ = try? ssh.capture("loginctl enable-linger 2>/dev/null; true")
        return true
    }

    // MARK: - ssh

    /// Runs commands on the target; `ssh -T` with BatchMode-free defaults so
    /// interactive auth works when the GUI launched it from a terminal-less
    /// context (keys / agent are the practical path).
    struct SSH {
        let options: Options

        init(_ options: Options) { self.options = options }

        var arguments: [String] {
            var arguments = ["-T", "-o", "ConnectTimeout=10", "-o", "StrictHostKeyChecking=accept-new"]
            if let port = options.port { arguments += ["-p", String(port)] }
            if let identityFile = options.identityFile, !identityFile.isEmpty { arguments += ["-i", identityFile] }
            arguments.append(options.target)
            return arguments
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

        /// Streams a local file into `remotePath` over the ssh channel
        /// (`cat > path`), no scp / sftp needed.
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
            // Feed the file in chunks; close stdin so `cat` finishes.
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
        case unsupportedArchitecture(String)
        case noBinary(arch: String)
        case fileUnreadable(String)
        case remote(command: String, status: Int32, output: String)

        var errorDescription: String? {
            switch self {
            case .unsupportedArchitecture(let machine):
                return "unsupported host architecture \(machine); Treemux Server ships for aarch64 and x86_64 Linux"
            case .noBinary(let arch):
                return "no treemux-helper-\(arch)-linux binary found. Build it with scripts/build-linux-helper.sh --static --arch \(arch) --output dist/linux (the Xcode build bundles dist/linux into the app), or download it from the Treemux release."
            case .fileUnreadable(let path):
                return "cannot read \(path)"
            case .remote(let command, let status, let output):
                return "ssh \(command) failed (exit \(status))\(output.isEmpty ? "" : ": " + output)"
            }
        }
    }
}
