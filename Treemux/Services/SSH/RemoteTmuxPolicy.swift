//
//  RemoteTmuxPolicy.swift
//  Treemux
//

import AppKit
import Foundation

/// How SSH panes are kept alive across disconnects (research report §6.8 L2).
enum RemotePersistenceMode: String, Codable, CaseIterable, Identifiable, Equatable {
    /// Detect tmux on each server; ask once per server whether to use it.
    case ask
    /// Always wrap SSH panes in a treemux-managed tmux session when tmux exists.
    case always
    /// Never wrap (plain `ssh -t`).
    case never

    var id: String { rawValue }
}

/// Per-server memory of the tmux probe and the user's answer.
struct RemoteTmuxHostRecord: Codable, Equatable {
    var hasTmux: Bool
    var prompted: Bool
    var enabled: Bool
    var checkedAt: Date
}

/// Pure decision table (unit-testable).
enum RemoteTmuxPolicy {
    /// Socket name of the tmux server treemux manages on the remote host; kept
    /// separate from the user's own tmux (`-L`) so nothing collides.
    static let socketName = "treemux"
    static let sessionNamePrefix = "treemux-"

    enum Verdict: Equatable {
        /// Wrap the ssh command in a treemux-managed tmux session.
        case wrap
        /// Plain ssh.
        case plain
        /// tmux availability is unknown: probe, then ask (mode `.ask`) or wrap.
        case probe
    }

    static func verdict(mode: RemotePersistenceMode, record: RemoteTmuxHostRecord?) -> Verdict {
        switch mode {
        case .never: return .plain
        case .always:
            guard let record else { return .probe }
            return record.hasTmux ? .wrap : .plain
        case .ask:
            guard let record else { return .probe }
            if !record.hasTmux { return .plain }
            if !record.prompted { return .probe }
            return record.enabled ? .wrap : .plain
        }
    }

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

/// Persists `RemoteTmuxHostRecord` per SSH host in `remote-tmux.json` inside
/// the treemux state directory.
struct RemoteTmuxStore {
    let fileURL: URL

    init(stateDirectory: URL = treemuxStateDirectoryURL()) {
        fileURL = stateDirectory.appendingPathComponent("remote-tmux.json")
    }

    func load() -> [String: RemoteTmuxHostRecord] {
        guard let data = try? Data(contentsOf: fileURL),
              let records = try? JSONDecoder().decode([String: RemoteTmuxHostRecord].self, from: data) else { return [:] }
        return records
    }

    func save(_ records: [String: RemoteTmuxHostRecord]) {
        guard let data = try? JSONEncoder().encode(records) else { return }
            try? FileManager.default.createDirectory(at: stateDirectory, withIntermediateDirectories: true)
        try? data.write(to: fileURL, options: .atomic)
    }

    func record(for host: String) -> RemoteTmuxHostRecord? {
        load()[host]
    }

    func update(host: String, _ mutate: (inout RemoteTmuxHostRecord) -> Void) {
        var records = load()
        var record = records[host] ?? RemoteTmuxHostRecord(hasTmux: false, prompted: false, enabled: false, checkedAt: Date())
        mutate(&record)
        records[host] = record
        save(records)
    }

    private var stateDirectory: URL {
        fileURL.deletingLastPathComponent()
    }
}

/// One-shot `ssh -o BatchMode=yes <host> command -v tmux` probe.
enum RemoteTmuxProbe {
    static func hasTmux(target: SSHTarget, identityArguments: [String]) async -> Bool {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/ssh")
        var arguments = ["-o", "BatchMode=yes", "-o", "ConnectTimeout=6", "-o", "StrictHostKeyChecking=accept-new"]
        arguments.append(contentsOf: identityArguments)
        arguments.append(target.displayName)
        arguments.append("command -v tmux >/dev/null 2>&1 && echo TREEMUX_TMUX_OK")
        process.arguments = arguments
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        do {
            try process.run()
        } catch {
            return false
        }
        let deadline = Date().addingTimeInterval(20)
        while process.isRunning, Date() < deadline {
            try? await Task.sleep(nanoseconds: 100_000_000)
        }
        if process.isRunning { process.terminate() }
        let output = String(data: pipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
        return output.contains("TREEMUX_TMUX_OK")
    }
}

/// The one-time per-server prompt ("Enable remote session persistence?").
@MainActor
enum RemoteTmuxPrompt {
    static func present(host: String) -> Bool {
        let alert = NSAlert()
        alert.alertStyle = .informational
        alert.messageText = String.localizedStringWithFormat(String(localized: "Keep sessions on “%@” alive with tmux?"), host)
        alert.informativeText = String(localized: "tmux is available on this server. Treemux can run each SSH pane inside its own tmux session so remote terminals survive network changes, sleep and restarts of Treemux. Treemux uses a separate tmux server and ignores your tmux configuration.")
        alert.addButton(withTitle: String(localized: "Enable for this server"))
        alert.addButton(withTitle: String(localized: "Not now"))
        alert.buttons[1].keyEquivalent = "\r"
        return alert.runModal() == .alertFirstButtonReturn
    }
}
