//
//  DaemonLauncher.swift
//  Treemux
//

import Darwin
import Foundation

/// Locates the `treemux-helper` executable inside the app bundle and starts
/// the daemon (`treemux-helper server`) as a detached background process.
///
/// Design notes (research report §6.3): launchd user agents do not offer
/// socket activation, so "on demand" means the GUI connects first and spawns
/// the daemon only when the socket does not answer. The child calls `setsid`
/// through `posix_spawn` attributes so it is never in the GUI's session and
/// does not die with it; it exits on its own after the configured idle time.
enum DaemonLauncher {
    static let helperFileName = "treemux-helper"
    static let attachArgument = "attach"
    static let serverArgument = "server"

    /// Added to the environment of every helper process the GUI starts.
    ///
    /// A build with code coverage on instruments the helper with LLVM's
    /// profile runtime, which writes `default.profraw` into the working
    /// directory on exit. The GUI starts helper processes from `/` (read-only:
    /// the write fails and "LLVM Profile Error" noise lands in the install
    /// alert and the server log) or from the terminal's cwd (littering
    /// `.profraw` files in the user's projects). `/dev/null` silences the
    /// runtime whatever the build settings; it is never passed on to the
    /// shells the daemon spawns (they get their environment from the GUI).
    static let profileSilencingEnvironment: [String: String] = ["LLVM_PROFILE_FILE": "/dev/null"]

    /// `base` plus `profileSilencingEnvironment`.
    static func helperEnvironment(_ base: [String: String]) -> [String: String] {
        base.merging(profileSilencingEnvironment) { _, override in override }
    }

    enum LaunchError: Error, Equatable {
        case helperMissing
        case spawnFailed(Int32)
        case logUnreadable
    }

    /// True when the process hosts XCTest. Unit tests run inside the real app
    /// bundle (so the helper exists), but they must never talk to — or start —
    /// the user's daemon: test sessions would show up in the running app's
    /// sidebar and outlive the test run.
    static var isRunningUnderTests: Bool {
        ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil
            || ProcessInfo.processInfo.environment["XCTestBundlePath"] != nil
            || NSClassFromString("XCTestCase") != nil
    }

    /// `Treemux.app/Contents/Helpers/treemux-helper`, or an override via the
    /// `TREEMUX_HELPER_PATH` environment variable for development. Nil under
    /// XCTest (see `isRunningUnderTests`).
    static func helperExecutablePath() -> String? {
        if isRunningUnderTests { return nil }
        if let override = ProcessInfo.processInfo.environment["TREEMUX_HELPER_PATH"], !override.isEmpty {
            return override
        }
        let url = Bundle.main.bundleURL
            .appendingPathComponent("Contents/Helpers", isDirectory: true)
            .appendingPathComponent(helperFileName)
        return FileManager.default.isExecutableFile(atPath: url.path) ? url.path : nil
    }

    /// Whether a daemon answers on the state directory's socket (a cheap
    /// connect attempt; never launches anything).
    static func isDaemonRunning(stateDirectory: URL) -> Bool {
        let path = DaemonPaths.socketURL(stateDirectory: stateDirectory).path
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { return false }
        defer { Darwin.close(fd) }
        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        let bytes = Array(path.utf8)
        guard bytes.count < MemoryLayout.size(ofValue: addr.sun_path) else { return false }
        withUnsafeMutableBytes(of: &addr.sun_path) { $0.copyBytes(from: bytes) }
        let length = socklen_t(MemoryLayout<sockaddr_un>.size)
        return withUnsafePointer(to: &addr) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { Darwin.connect(fd, $0, length) == 0 }
        }
    }

    /// Copies `treemux-helper` out of `Treemux.app/Contents/Helpers` into the
    /// state directory (`server/bin/<version>/treemux-helper`) before spawning
    /// the daemon. Keeping the server binary outside the app bundle ensures
    /// macOS does not associate a running background daemon with `Treemux.app`
    /// in the Dock after the GUI quits, and prevents app updates from replacing
    /// a running helper underneath itself.
    ///
    /// Returns the staged path on success, or `bundledPath` if staging fails or
    /// `TREEMUX_HELPER_PATH` is explicitly overridden.
    static func stageServerHelper(
        from bundledPath: String,
        stateDirectory: URL,
        version: String,
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> String {
        if let override = environment["TREEMUX_HELPER_PATH"], !override.isEmpty {
            return bundledPath
        }
        guard DaemonPaths.ensureServerDirectory(stateDirectory: stateDirectory) != nil else {
            return bundledPath
        }
        let sourceURL = URL(fileURLWithPath: bundledPath)
        let targetURL = DaemonPaths.stagedHelperURL(stateDirectory: stateDirectory, version: version)
        let versionDir = targetURL.deletingLastPathComponent()
        let fm = FileManager.default

        do {
            try fm.createDirectory(at: versionDir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            if !binariesMatch(sourceURL, targetURL) {
                let tempURL = versionDir.appendingPathComponent(".\(helperFileName).\(UUID().uuidString).tmp")
                defer { try? fm.removeItem(at: tempURL) }
                try fm.copyItem(at: sourceURL, to: tempURL)
                _ = chmod(tempURL.path, 0o755)
                // Atomic POSIX rename keeps any running daemon on its previous
                // inode while future launches pick up the freshly staged binary.
                if Darwin.rename(tempURL.path, targetURL.path) != 0 {
                    return bundledPath
                }
            }
            pruneOldStagedVersions(
                in: DaemonPaths.stagedBinDirectory(stateDirectory: stateDirectory),
                keeping: versionDir.lastPathComponent
            )
            return targetURL.path
        } catch {
            return bundledPath
        }
    }

    private static func binariesMatch(_ lhs: URL, _ rhs: URL) -> Bool {
        let fm = FileManager.default
        guard fm.isExecutableFile(atPath: rhs.path),
              let lhsAttr = try? fm.attributesOfItem(atPath: lhs.path),
              let rhsAttr = try? fm.attributesOfItem(atPath: rhs.path),
              let lhsSize = lhsAttr[.size] as? NSNumber,
              let rhsSize = rhsAttr[.size] as? NSNumber,
              lhsSize == rhsSize else {
            return false
        }
        return fm.contentsEqual(atPath: lhs.path, andPath: rhs.path)
    }

    private static func pruneOldStagedVersions(in binDirectory: URL, keeping currentDirectoryName: String) {
        let fm = FileManager.default
        guard let entries = try? fm.contentsOfDirectory(atPath: binDirectory.path) else { return }
        for entry in entries where entry != currentDirectoryName {
            try? fm.removeItem(at: binDirectory.appendingPathComponent(entry))
        }
    }

    /// Spawns the daemon detached. stdout/stderr go to the server log file.
    static func spawnServer(
        stateDirectory: URL,
        idleMinutes: Int,
        logMiB: Int,
        clientVersion: String
    ) throws {
        guard let bundledHelper = helperExecutablePath() else { throw LaunchError.helperMissing }
        let helper = stageServerHelper(from: bundledHelper, stateDirectory: stateDirectory, version: clientVersion)
        guard let directory = DaemonPaths.ensureServerDirectory(stateDirectory: stateDirectory) else {
            throw LaunchError.logUnreadable
        }
        let logURL = directory.appendingPathComponent(DaemonPaths.logFileName)
        let logFD = open(logURL.path, O_WRONLY | O_CREAT | O_APPEND, 0o600)
        guard logFD >= 0 else { throw LaunchError.logUnreadable }
        defer { close(logFD) }

        let arguments: [String] = [
            helper, serverArgument,
            "--state-dir", stateDirectory.path,
            "--idle-minutes", String(max(1, idleMinutes)),
            "--log-mib", String(max(1, logMiB)),
            "--app-version", clientVersion,
        ]
        var argv: [UnsafeMutablePointer<CChar>?] = arguments.map { strdup($0) }
        argv.append(nil)
        defer { argv.forEach { free($0) } }

        let environment = ProcessInfo.processInfo.environment
        // The daemon must not inherit a controlling terminal or the GUI's
        // process group; keep only what it needs to find shells and ssh.
        let allowedKeys: Set<String> = ["HOME", "USER", "LOGNAME", "SHELL", "PATH", "LANG", "TMPDIR", "SSH_AUTH_SOCK", "XDG_RUNTIME_DIR"]
        var envp: [UnsafeMutablePointer<CChar>?] = environment
            .filter { allowedKeys.contains($0.key) }
            .map { strdup("\($0.key)=\($0.value)") }
        // Added after the filter (neither key is in `allowedKeys`): the marker
        // that tells the server it was launched by the GUI, not by hand.
        envp += helperEnvironment(["TREEMUX_SERVER": "1"]).map { strdup("\($0.key)=\($0.value)") }
        envp.append(nil)
        defer { envp.forEach { free($0) } }

        var attr: posix_spawnattr_t?
        posix_spawnattr_init(&attr)
        defer { posix_spawnattr_destroy(&attr) }
        let flags: Int16 = Int16(POSIX_SPAWN_SETSID) | Int16(POSIX_SPAWN_SETSIGDEF)
        posix_spawnattr_setflags(&attr, flags)
        var signals = sigset_t()
        sigemptyset(&signals)
        sigaddset(&signals, SIGPIPE)
        posix_spawnattr_setsigdefault(&attr, &signals)
        var actions: posix_spawn_file_actions_t?
        posix_spawn_file_actions_init(&actions)
        defer { posix_spawn_file_actions_destroy(&actions) }
        posix_spawn_file_actions_adddup2(&actions, logFD, STDOUT_FILENO)
        posix_spawn_file_actions_adddup2(&actions, logFD, STDERR_FILENO)
        posix_spawn_file_actions_addopen(&actions, STDIN_FILENO, "/dev/null", O_RDONLY, mode_t(0))

        var pid: pid_t = 0
        let result = argv.withUnsafeMutableBufferPointer { argvBuffer in
            envp.withUnsafeMutableBufferPointer { envBuffer in
                posix_spawn(&pid, helper, &actions, &attr, argvBuffer.baseAddress, envBuffer.baseAddress)
            }
        }
        guard result == 0 else { throw LaunchError.spawnFailed(result) }
    }
}
