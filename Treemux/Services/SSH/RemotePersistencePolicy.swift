//
//  RemotePersistencePolicy.swift
//  Treemux
//
//  How SSH panes are kept alive across disconnects (handoff §5 W1, D5):
//  a Treemux Server running on the remote host is used automatically; with
//  only tmux the user is asked once per server; otherwise plain ssh.
//

import AppKit
import Foundation

/// User preference for remote session persistence (Settings › Sessions).
/// `ask` / `always` only differ for tmux: a Treemux Server is always used.
enum RemotePersistenceMode: String, Codable, CaseIterable, Identifiable, Equatable {
    /// Server automatically; tmux after one prompt per server.
    case ask
    /// Server automatically; tmux automatically when available.
    case always
    /// Never wrap (plain `ssh -t`), never a Server.
    case never

    var id: String { rawValue }
}

/// What one probe found on a host.
struct RemoteHostStatus: Equatable, Sendable {
    /// `treemux-helper --version` output on the host; nil when not installed.
    var serverVersion: String?
    var hasTmux: Bool

    var hasServer: Bool { serverVersion != nil }

    static let none = RemoteHostStatus(serverVersion: nil, hasTmux: false)

    /// Parses the two marker lines emitted by `RemoteHostProbe.command`.
    static func parse(_ output: String) -> RemoteHostStatus {
        var version: String?
        var tmux = false
        for line in output.components(separatedBy: .newlines) {
            let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.hasPrefix("TREEMUX_SERVER=") {
                let value = String(trimmed.dropFirst("TREEMUX_SERVER=".count))
                version = (value.isEmpty || value == "none") ? nil : value
            } else if trimmed.hasPrefix("TREEMUX_TMUX=") {
                tmux = trimmed.hasSuffix("=1")
            }
        }
        return RemoteHostStatus(serverVersion: version, hasTmux: tmux)
    }
}

/// Per-host memory of the probe and the user's answers (`remote-hosts.json`).
struct RemoteHostRecord: Codable, Equatable {
    struct Server: Codable, Equatable {
        var present: Bool
        var version: String?
    }

    struct Tmux: Codable, Equatable {
        var present: Bool
    }

    /// What the user chose when asked how to keep sessions alive without a Server.
    enum Choice: String, Codable, Equatable {
        /// Wrap panes in the treemux-managed tmux session.
        case tmux
        /// Plain ssh; never ask again for this host.
        case none
    }

    var server: Server
    var tmux: Tmux
    var checkedAt: Date
    /// The "tmux / install Server / don't keep" question was answered.
    var prompted: Bool
    var choice: Choice?
    /// The one-time "no tmux either" pane notice was shown.
    var noticeShown: Bool

    init(
        server: Server = Server(present: false, version: nil),
        tmux: Tmux = Tmux(present: false),
        checkedAt: Date = Date(),
        prompted: Bool = false,
        choice: Choice? = nil,
        noticeShown: Bool = false
    ) {
        self.server = server
        self.tmux = tmux
        self.checkedAt = checkedAt
        self.prompted = prompted
        self.choice = choice
        self.noticeShown = noticeShown
    }

    init(probe: RemoteHostStatus, previous: RemoteHostRecord?) {
        self.init(
            server: Server(present: probe.hasServer, version: probe.serverVersion),
            tmux: Tmux(present: probe.hasTmux),
            checkedAt: Date(),
            prompted: previous?.prompted ?? false,
            choice: previous?.choice,
            noticeShown: previous?.noticeShown ?? false
        )
    }

    static let legacyNone = RemoteHostRecord(checkedAt: Date(timeIntervalSince1970: 0))
}

/// Pure decision table (unit-testable).
enum RemotePersistencePolicy {
    /// Probes older than this are repeated before a pane is launched.
    static let probeMaxAge: TimeInterval = 24 * 3600

    enum Verdict: Equatable {
        /// No usable record: probe the host, then decide again.
        case probe
        /// Treemux Server is installed: spawn through the relay (no prompt).
        case server
        /// Wrap the ssh command in a treemux-managed tmux session.
        case tmux
        /// Ask once: tmux / install Treemux Server… / don't keep.
        case ask
        /// No tmux either: one-time dismissable notice, then plain ssh.
        case suggestServer
        /// Plain ssh.
        case plain
    }

    /// Decision matrix of handoff §5 W1 (step 4).
    ///
    /// | Server | tmux | answered | mode   | verdict |
    /// |---|---|---|---|---|
    /// | yes | —   | —        | any    | `.server` |
    /// | no  | yes | no       | never  | `.plain` |
    /// | no  | yes | no       | always | `.tmux` |
    /// | no  | yes | no       | ask    | `.ask` |
    /// | no  | yes | tmux     | any    | `.tmux` |
    /// | no  | yes | none     | any    | `.plain` |
    /// | no  | no  | —        | never  | `.plain` |
    /// | no  | no  | noticed  | any    | `.plain` |
    /// | no  | no  | —        | any    | `.suggestServer` |
    static func verdict(mode: RemotePersistenceMode, record: RemoteHostRecord?, now: Date = Date()) -> Verdict {
        guard let record else { return .probe }
        if record.server.present { return .server }
        guard record.tmux.present else {
            if mode == .never || record.noticeShown { return .plain }
            return .suggestServer
        }
        if let choice = record.choice { return choice == .tmux ? .tmux : .plain }
        switch mode {
        case .never: return .plain
        case .always: return .tmux
        case .ask: return record.prompted ? .plain : .ask
        }
    }

    /// Whether a record is stale and should be re-probed (Server-less hosts
    /// only: a present Server is trusted, the relay fails fast if it is gone).
    static func needsProbe(_ record: RemoteHostRecord?, now: Date = Date()) -> Bool {
        guard let record else { return true }
        if record.server.present { return false }
        return now.timeIntervalSince(record.checkedAt) > probeMaxAge
    }
}

// MARK: - tmux wrapper (L2)

/// The tmux fallback: isolated tmux server per host, one session per pane.
enum RemoteTmuxPolicy {
    /// Socket name of the tmux server treemux manages on the remote host; kept
    /// separate from the user's own tmux (`-L`) so nothing collides.
    static let socketName = "treemux"
    static let sessionNamePrefix = "treemux-"

    /// Stable per-pane session name so a restored pane re-attaches the same
    /// remote tmux session even after the local daemon lost it.
    static func sessionName(paneID: UUID) -> String {
        sessionNamePrefix + String(paneID.uuidString.prefix(8)).lowercased()
    }

    /// Remote command run instead of the login shell: creates or attaches the
    /// managed session, isolates it from the user's tmux configuration and
    /// server, hides the status line and enables title reporting.
    static func remoteCommand(sessionName: String, workingDirectory: String?) -> String {
        var command = "tmux -L \(socketName.shellQuoted) -f /dev/null new -A -s \(sessionName.shellQuoted)"
        if let workingDirectory, !workingDirectory.isEmpty, workingDirectory != "~", workingDirectory != NSHomeDirectory() {
            let escaped = workingDirectory.replacingOccurrences(of: "'", with: "'\\''")
            command += " -c '\(escaped)'"
        }
        command += " \\; set -g status off \\; set -g allow-passthrough on \\; set -g set-titles on"
        return command
    }
}

// MARK: - Store

/// Persists `RemoteHostRecord` per SSH host in `remote-hosts.json` inside the
/// treemux state directory. Records written by older builds to
/// `remote-tmux.json` are migrated on first load.
struct RemoteHostStore {
    static let fileName = "remote-hosts.json"
    static let legacyFileName = "remote-tmux.json"

    /// Legacy `RemoteTmuxHostRecord` (kept only for the migration).
    private struct LegacyRecord: Codable {
        var hasTmux: Bool
        var prompted: Bool
        var enabled: Bool
        var checkedAt: Date
    }

    let fileURL: URL

    init(stateDirectory: URL = treemuxStateDirectoryURL()) {
        fileURL = stateDirectory.appendingPathComponent(Self.fileName)
    }

    func load() -> [String: RemoteHostRecord] {
        if let data = try? Data(contentsOf: fileURL),
           let records = try? JSONDecoder().decode([String: RemoteHostRecord].self, from: data) {
            return records
        }
        return migrateLegacyIfPresent()
    }

    func save(_ records: [String: RemoteHostRecord]) {
        guard let data = try? JSONEncoder().encode(records) else { return }
        let directory = fileURL.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try? data.write(to: fileURL, options: .atomic)
    }

    func record(for host: String) -> RemoteHostRecord? {
        load()[host]
    }

    func update(host: String, _ mutate: (inout RemoteHostRecord) -> Void) {
        var records = load()
        var record = records[host] ?? RemoteHostRecord.legacyNone
        mutate(&record)
        records[host] = record
        save(records)
    }

    private var legacyFileURL: URL {
        fileURL.deletingLastPathComponent().appendingPathComponent(Self.legacyFileName)
    }

    private func migrateLegacyIfPresent() -> [String: RemoteHostRecord] {
        guard let data = try? Data(contentsOf: legacyFileURL),
              let legacy = try? JSONDecoder().decode([String: LegacyRecord].self, from: data) else { return [:] }
        var migrated: [String: RemoteHostRecord] = [:]
        for (host, old) in legacy {
            migrated[host] = RemoteHostRecord(
                server: .init(present: false, version: nil),
                tmux: .init(present: old.hasTmux),
                checkedAt: old.checkedAt,
                prompted: old.prompted,
                choice: old.prompted ? (old.enabled ? .tmux : .none) : nil
            )
        }
        if !migrated.isEmpty { save(migrated) }
        try? FileManager.default.removeItem(at: legacyFileURL)
        return migrated
    }
}

// MARK: - Probe

/// One BatchMode ssh round trip that answers both questions:
/// is Treemux Server installed (`~/.treemux/server/current/treemux-helper
/// --version`) and is tmux available.
enum RemoteHostProbe {
    /// Shell snippet run on the host. Marker lines are parsed by `parse(_:)`.
    static let command = [
        "h=\"$HOME/.treemux/server/current/treemux-helper\"",
        "if [ -x \"$h\" ]; then v=$(\"$h\" --version 2>/dev/null); fi",
        "echo \"TREEMUX_SERVER=${v:-none}\"",
        "if command -v tmux >/dev/null 2>&1; then echo TREEMUX_TMUX=1; else echo TREEMUX_TMUX=0; fi",
    ].joined(separator: "; ")

    static func probe(target: SSHTarget, identityArguments: [String]) async -> RemoteHostStatus? {
        var arguments = [
            "-o", "BatchMode=yes",
            "-o", "ConnectTimeout=6",
            "-o", "StrictHostKeyChecking=accept-new",
            "-o", "RemoteCommand=none",
        ]
        arguments.append(contentsOf: SSHMultiplexing.controlOptions())
        arguments.append(contentsOf: identityArguments)
        arguments.append(target.displayName)
        arguments.append(command)
        guard let result = try? await ShellCommandRunner.run(
            "/usr/bin/ssh",
            arguments: arguments,
            timeout: 20
        ) else {
            return nil
        }
        let output = result.output
        guard output.contains("TREEMUX_SERVER="), output.contains("TREEMUX_TMUX=") else { return nil }
        return RemoteHostStatus.parse(output)
    }
}

// MARK: - Prompts

/// Answer of the one-time per-server question.
enum RemotePersistenceChoice: Equatable {
    case tmux
    case installServer
    case none
}

/// The one-time per-server prompt: tmux / install Treemux Server… / don't keep.
@MainActor
enum RemotePersistencePrompt {
    /// Order of the buttons in ``makeAlert(host:)``.
    enum ButtonIndex: Int {
        case tmux = 0
        case installServer = 1
        case none = 2
    }

    /// Builds the alert without running it. `NSAlert.addButton(withTitle:)` marks
    /// the FIRST button as default (Return); the conservative answer is the one
    /// Return should trigger, so the first two buttons are demoted and exactly
    /// one prominent button remains.
    static func makeAlert(host: String) -> NSAlert {
        let alert = NSAlert()
        alert.alertStyle = .informational
        alert.messageText = String.localizedStringWithFormat(String(localized: "Keep sessions on “%@” alive with tmux?", bundle: L10n.bundle), host)
        alert.informativeText = String(localized: "This server has no Treemux Server. tmux can keep remote sessions alive across network changes, sleep and restarts. Installing Treemux Server gives you reconnect from the same place, screen replay and AI status as well.", bundle: L10n.bundle)
        alert.addButton(withTitle: String(localized: "Use tmux", bundle: L10n.bundle))
        alert.addButton(withTitle: String(localized: "Install Treemux Server…", bundle: L10n.bundle))
        alert.addButton(withTitle: String(localized: "Don’t keep sessions", bundle: L10n.bundle))
        alert.buttons[ButtonIndex.tmux.rawValue].keyEquivalent = ""
        alert.buttons[ButtonIndex.installServer.rawValue].keyEquivalent = ""
        alert.buttons[ButtonIndex.none.rawValue].keyEquivalent = "\r"
        return alert
    }

    static func present(host: String) -> RemotePersistenceChoice {
        switch makeAlert(host: host).runModal() {
        case .alertFirstButtonReturn: return .tmux
        case .alertSecondButtonReturn: return .installServer
        default: return .none
        }
    }
}

// MARK: - Server installation entry point (W1 M4)

/// Dismissable pane notice: this server has neither Treemux Server nor tmux.
struct RemoteServerNotice: Equatable {
    let host: String
    let displayName: String
}

/// Runs `treemux-helper server install <target>` (bundled CLI) and reports
/// its output. The Linux binaries come from `Contents/Helpers/linux/` when
/// the app was built with them; otherwise the CLI explains where to get them.
@MainActor
final class RemoteServerInstaller {
    static let shared = RemoteServerInstaller()

    struct Result: Equatable {
        let succeeded: Bool
        let output: String
    }

    private(set) var isInstalling = false
    private var running: Process?

    /// `Contents/Resources/linux-server/` with `treemux-helper-<arch>-linux`
    /// files (copied by the Xcode build from `dist/linux/` when present).
    static var linuxBinariesDirectory: URL? {
        let url = Bundle.main.bundleURL.appendingPathComponent("Contents/Resources/linux-server", isDirectory: true)
        return FileManager.default.fileExists(atPath: url.path) ? url : nil
    }

    static var helperPath: String? { DaemonLauncher.helperExecutablePath() }

    func install(
        target: SSHTarget,
        identityArguments: [String],
        completion: ((Result) -> Void)? = nil
    ) {
        guard !isInstalling else { return }
        guard let helper = Self.helperPath else {
            completion?(Result(succeeded: false, output: String(localized: "The session daemon helper is not available.", bundle: L10n.bundle)))
            return
        }
        var arguments = [helper, "server", "install", target.displayName]
        // `identityArguments` already contains `-p <port>` and `-i <identity>` when set.
        arguments.append(contentsOf: identityArguments)
        if let binaries = Self.linuxBinariesDirectory { arguments += ["--binaries-dir", binaries.path] }

        let process = Process()
        process.executableURL = URL(fileURLWithPath: helper)
        process.arguments = Array(arguments.dropFirst())
        let output = Pipe()
        process.standardOutput = output
        process.standardError = output
        process.standardInput = FileHandle.nullDevice
        // Route interactive SSH prompts (password / passphrase / 2FA / host key)
        // through the GUI askpass broker and silence LLVM profile noise.
        process.environment = SSHAskpassBroker.shared.sshEnvironment(
            base: ProcessInfo.processInfo.environment,
            hostHint: target.displayName
        )
        isInstalling = true
        running = process
        let installedHost = target.host
        process.terminationHandler = { [weak self] process in
            let text = String(data: output.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8)?
                .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let result = Result(succeeded: process.terminationStatus == 0, output: text)
            DispatchQueue.main.async {
                guard let self else { return }
                self.isInstalling = false
                self.running = nil
                if result.succeeded {
                    // Refresh RemoteHostStore immediately so freshly opened panes
                    // use the newly installed Treemux Server without waiting 24 h.
                    RemoteHostStore().update(host: installedHost) { record in
                        record.server.present = true
                        record.checkedAt = Date()
                    }
                }
                self.present(result)
                completion?(result)
            }
        }
        do {
            try process.run()
        } catch {
            isInstalling = false
            running = nil
            let result = Result(succeeded: false, output: error.localizedDescription)
            present(result)
            completion?(result)
        }
    }

    private func present(_ result: Result) {
        let alert = NSAlert()
        alert.alertStyle = result.succeeded ? .informational : .warning
        alert.messageText = result.succeeded
            ? String(localized: "Treemux Server installed", bundle: L10n.bundle)
            : String(localized: "Could not install Treemux Server", bundle: L10n.bundle)
        alert.informativeText = result.output
        alert.addButton(withTitle: String(localized: "OK", bundle: L10n.bundle))
        alert.runModal()
    }
}

// MARK: - Relay (Treemux Server on the host, W1 M2)

/// Builds the daemon backend of an SSH pane served by a remote Treemux
/// Server: the local daemon runs `ssh <host> treemux-helper attach --relay`
/// (`DaemonSpawnBackend.transport == "ssh-relay"`) instead of a PTY.
enum RemoteRelay {
    /// Where `treemux-helper server install` puts the binary on the host.
    static let remoteHelperPath = "~/.treemux/server/current/treemux-helper"
    /// Replaced by the daemon with the session's UUID (local and remote ids
    /// are the same so KILL through the relay matches the remote session).
    static let sessionPlaceholder = DaemonSpawnBackend.relaySessionPlaceholder

    /// ssh arguments shared by the relay link and the one-shot kill command:
    /// no tty, keep-alive so a dead network is noticed, OpenSSH connection
    /// multiplexing (`ControlMaster`) so multiple panes to the same host share
    /// one TCP+auth session, and the user's identity file and destination.
    static func sshArguments(
        target: SSHTarget,
        stateDirectory: URL = treemuxStateDirectoryURL(),
        enableMultiplexing: Bool = true
    ) -> [String] {
        var arguments = ["-T", "-o", "ServerAliveInterval=30", "-o", "ServerAliveCountMax=3"]
        if enableMultiplexing {
            arguments.append(contentsOf: SSHMultiplexing.controlOptions(stateDirectory: stateDirectory))
        }
        if target.port != 22 { arguments += ["-p", String(target.port)] }
        if let identityFile = target.identityFile, !identityFile.isEmpty { arguments += ["-i", identityFile] }
        arguments.append(target.displayName)
        return arguments
    }

    /// Terminal capability defaults forwarded to the remote server. Host-specific
    /// variables (`HOME`, `PATH`, `LANG`, ...) are inherited on the remote side
    /// by `RelayClient`; these tell the remote shell what terminal is attached.
    static let defaultRemoteEnvironment: [String: String] = [
        "TERM": "xterm-256color",
        "COLORTERM": "truecolor",
        "TERM_PROGRAM": "Treemux",
    ]

    /// What the remote server should run: the configured remote command, or
    /// the login shell (empty `executable` lets the relay pick `$SHELL -l`).
    static func remoteBackend(for config: SSHSessionConfig, workingDirectory: String?) -> DaemonSpawnBackend {
        let remotePath = workingDirectory.flatMap { $0.isEmpty ? nil : $0 }
        if let command = config.remoteCommand?.trimmingCharacters(in: .whitespacesAndNewlines), !command.isEmpty {
            return DaemonSpawnBackend(
                executable: "/bin/sh",
                arguments: ["-c", command],
                environment: defaultRemoteEnvironment,
                workingDirectory: remotePath,
                displayName: config.target.displayName
            )
        }
        return DaemonSpawnBackend(
            executable: "",
            arguments: [],
            environment: defaultRemoteEnvironment,
            workingDirectory: remotePath,
            displayName: config.target.displayName
        )
    }

    static func spawnPayload(_ backend: DaemonSpawnBackend) -> String? {
        guard let data = try? JSONEncoder().encode(backend) else { return nil }
        return data.base64EncodedString()
    }

    /// The relay backend for a pane, or nil when the payload cannot be encoded.
    static func backend(
        config: SSHSessionConfig,
        workingDirectory: String?,
        remoteStateDirectory: String? = nil,
        localSSHAuthSock: String? = ProcessInfo.processInfo.environment["SSH_AUTH_SOCK"]
    ) -> DaemonSpawnBackend? {
        guard let payload = spawnPayload(remoteBackend(for: config, workingDirectory: workingDirectory)) else { return nil }
        var attach: [String] = [remoteHelperPath, "attach", sessionPlaceholder, "--relay", "--spawn", payload]
        if let remoteStateDirectory { attach += ["--state-dir", remoteStateDirectory] }
        var kill: [String] = [remoteHelperPath, "kill", sessionPlaceholder]
        if let remoteStateDirectory { kill += ["--state-dir", remoteStateDirectory] }
        var relayEnv: [String: String] = [:]
        if let localSSHAuthSock, !localSSHAuthSock.isEmpty {
            relayEnv["SSH_AUTH_SOCK"] = localSSHAuthSock
        }
        let sshArgs = sshArguments(target: config.target)
        return DaemonSpawnBackend(
            executable: "/usr/bin/ssh",
            arguments: [],
            environment: relayEnv,
            workingDirectory: nil,
            displayName: config.target.displayName,
            transport: DaemonSpawnBackend.transportRelay,
            relayCommand: ["/usr/bin/ssh"] + sshArgs + attach,
            relayKillCommand: ["/usr/bin/ssh"] + sshArgs + kill
        )
    }
}
