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
    static let logFileName = "server.log"
    /// Exit reasons of `treemux-helper attach` processes (one line per start /
    /// exit), written by the attach clients themselves.
    static let attachLogFileName = "attach.log"
    static let serverDirectoryName = "server"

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

    static func logURL(stateDirectory: URL) -> URL {
        serverDirectory(stateDirectory: stateDirectory).appendingPathComponent(logFileName)
    }

    static func attachLogURL(stateDirectory: URL) -> URL {
        serverDirectory(stateDirectory: stateDirectory).appendingPathComponent(attachLogFileName)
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

/// Version reported in HELLO acks; the GUI passes its own bundle version.
enum DaemonVersion {
    static let protocolVersion = DaemonProtocol.version
}
