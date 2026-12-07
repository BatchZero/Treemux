//
//  DaemonPaths.swift
//  Treemux
//
//  Shared between the GUI app and the `treemux-helper` executable. Must not
//  depend on any app-side type (no AppKit, no WorkspaceStore, no settings).
//

import Foundation

/// Locations shared by the GUI and the daemon. Everything lives under the
/// treemux state directory (`~/.treemux`, or `~/.treemux-debug` for debug
/// builds) in a `server/` subdirectory created with mode 0700.
enum DaemonPaths {
    static let socketFileName = "treemux.sock"
    static let lockFileName = "treemux.lock"
    static let registryFileName = "sessions.json"
    static let layoutFileName = "layout.json"
    static let snapshotsDirectoryName = "snapshots"
    static let snapshotDBFileName = "snapshot.db"
    static let snapshotIndexFallbackFileName = "snapshot-index.json"
    static let tunnelsDirectoryName = "tunnels"
    static let askpassSocketFileName = "askpass.sock"
    static let askpassWrapperFileName = "treemux-askpass"
    static let resumeRulesFileName = "resume-rules.json"
    static let logFileName = "server.log"
    /// Exit reasons of `treemux-helper attach` processes (one line per start /
    /// exit), written by the attach clients themselves.
    static let attachLogFileName = "attach.log"
    static let serverDirectoryName = "server"
    static let stagedBinDirectoryName = "bin"
    static let stagedServerAppName = "Treemux Server.app"
    static let helperFileName = "treemux-helper"
    static let launchAgentLabelPrefix = "com.batchzero.treemux.server."

    /// State directory used when the helper runs standalone (`treemux-helper server`
    /// from a terminal) without an explicit `--state-dir`.
    static func defaultStateDirectory(debug: Bool) -> URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(debug ? ".treemux-debug" : ".treemux", isDirectory: true)
    }

    static func serverDirectory(stateDirectory: URL) -> URL {
        stateDirectory.appendingPathComponent(serverDirectoryName, isDirectory: true)
    }

    static func socketURL(stateDirectory: URL) -> URL {
        serverDirectory(stateDirectory: stateDirectory).appendingPathComponent(socketFileName)
    }

    static func lockURL(stateDirectory: URL) -> URL {
        serverDirectory(stateDirectory: stateDirectory).appendingPathComponent(lockFileName)
    }

    static func registryURL(stateDirectory: URL) -> URL {
        serverDirectory(stateDirectory: stateDirectory).appendingPathComponent(registryFileName)
    }

    static func layoutURL(stateDirectory: URL) -> URL {
        serverDirectory(stateDirectory: stateDirectory).appendingPathComponent(layoutFileName)
    }

    static func snapshotsDirectory(stateDirectory: URL) -> URL {
        serverDirectory(stateDirectory: stateDirectory).appendingPathComponent(snapshotsDirectoryName, isDirectory: true)
    }

    static func snapshotDBURL(stateDirectory: URL) -> URL {
        snapshotsDirectory(stateDirectory: stateDirectory).appendingPathComponent(snapshotDBFileName)
    }

    static func snapshotFileURL(stateDirectory: URL, sessionID: UUID) -> URL {
        snapshotsDirectory(stateDirectory: stateDirectory)
            .appendingPathComponent("\(sessionID.uuidString.lowercased()).snap")
    }

    static func tunnelsDirectory(stateDirectory: URL) -> URL {
        stateDirectory.appendingPathComponent(tunnelsDirectoryName, isDirectory: true)
    }

    /// Deterministic local Unix socket path for a single-host SSH tunnel.
    /// Kept short to stay well within Unix `sun_path` 104-byte limits.
    static func tunnelSocketURL(stateDirectory: URL, hostKey: String) -> URL {
        let hash = fnv1a64Hex(hostKey)
        return tunnelsDirectory(stateDirectory: stateDirectory).appendingPathComponent("\(hash).sock")
    }

    static func askpassSocketURL(stateDirectory: URL) -> URL {
        stateDirectory.appendingPathComponent(askpassSocketFileName)
    }

    static func askpassWrapperURL(stateDirectory: URL) -> URL {
        stateDirectory
            .appendingPathComponent(stagedBinDirectoryName, isDirectory: true)
            .appendingPathComponent(askpassWrapperFileName)
    }

    /// FNV-1a 64-bit hex digest shared by launchd labels and tunnel socket names.
    static func fnv1a64Hex(_ input: String) -> String {
        var hash: UInt64 = 0xcbf29ce484222325
        for byte in input.utf8 {
            hash ^= UInt64(byte)
            hash &*= 0x100000001b3
        }
        return String(format: "%016llx", hash)
    }

    /// User-configurable program-resume rules shared by the GUI and the daemon
    /// (`<stateDirectory>/resume-rules.json`).
    static func resumeRulesURL(stateDirectory: URL) -> URL {
        stateDirectory.appendingPathComponent(resumeRulesFileName)
    }

    static func logURL(stateDirectory: URL) -> URL {
        serverDirectory(stateDirectory: stateDirectory).appendingPathComponent(logFileName)
    }

    static func attachLogURL(stateDirectory: URL) -> URL {
        serverDirectory(stateDirectory: stateDirectory).appendingPathComponent(attachLogFileName)
    }

    /// Directory where staged copies of `treemux-helper` live, outside the app
    /// bundle so a background daemon is never tied to `Treemux.app` (and app
    /// updates never replace a running binary underneath itself).
    static func stagedBinDirectory(stateDirectory: URL) -> URL {
        serverDirectory(stateDirectory: stateDirectory).appendingPathComponent(stagedBinDirectoryName, isDirectory: true)
    }

    /// Lightweight staged `.app` bundle hosting the daemon binary so macOS
    /// attributes TCC privacy permissions and launchd identity cleanly to
    /// `Treemux Server.app` instead of an unbundled binary or `Treemux.app`.
    static func stagedServerAppURL(stateDirectory: URL, version: String) -> URL {
        let sanitized = sanitizedVersionComponent(version)
        return stagedBinDirectory(stateDirectory: stateDirectory)
            .appendingPathComponent(sanitized, isDirectory: true)
            .appendingPathComponent(stagedServerAppName, isDirectory: true)
    }

    /// Versioned staged executable path for `treemux-helper`, e.g.
    /// `<stateDirectory>/server/bin/0.0.33/Treemux Server.app/Contents/MacOS/treemux-helper`.
    static func stagedHelperURL(stateDirectory: URL, version: String) -> URL {
        stagedServerAppURL(stateDirectory: stateDirectory, version: version)
            .appendingPathComponent("Contents/MacOS", isDirectory: true)
            .appendingPathComponent(helperFileName)
    }

    /// Deterministic per-state-directory LaunchAgent label (FNV-1a 64-bit hash
    /// of the standardized state directory path) so Release (`~/.treemux`),
    /// Debug (`~/.treemux-debug`), and test state directories never collide.
    static func launchAgentLabel(stateDirectory: URL) -> String {
        let canonical = stateDirectory.standardizedFileURL.path
        var hash: UInt64 = 0xcbf29ce484222325
        for byte in canonical.utf8 {
            hash ^= UInt64(byte)
            hash &*= 0x100000001b3
        }
        return "\(launchAgentLabelPrefix)\(String(format: "%016llx", hash))"
    }

    /// LaunchAgent plist path inside `<stateDirectory>/server/` (loaded via
    /// `launchctl bootstrap gui/<uid> <plist>` without polluting
    /// `~/Library/LaunchAgents/`).
    static func launchAgentPlistURL(stateDirectory: URL) -> URL {
        serverDirectory(stateDirectory: stateDirectory)
            .appendingPathComponent("\(launchAgentLabel(stateDirectory: stateDirectory)).plist")
    }

    static func sanitizedVersionComponent(_ raw: String) -> String {
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "._-"))
        let cleaned = String(raw.unicodeScalars.map { allowed.contains($0) ? Character($0) : "-" })
            .trimmingCharacters(in: CharacterSet(charactersIn: ".-"))
        return cleaned.isEmpty ? "dev" : cleaned
    }

    /// Creates the server directory with owner-only permissions. Returns the
    /// directory URL, or nil when it cannot be created / secured.
    static func ensureServerDirectory(stateDirectory: URL) -> URL? {
        let directory = serverDirectory(stateDirectory: stateDirectory)
        let fm = FileManager.default
        do {
            try fm.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        } catch {
            return nil
        }
        // createDirectory does not tighten a pre-existing directory's mode.
        _ = chmod(directory.path, 0o700)
        return directory
    }
}
