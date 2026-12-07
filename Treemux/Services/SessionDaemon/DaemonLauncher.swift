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

    /// Stages `treemux-helper` inside a lightweight `Treemux Server.app` bundle
    /// outside `Treemux.app` (`<state>/server/bin/<version>/Treemux Server.app/
    /// Contents/MacOS/treemux-helper`).
    ///
    /// Keeping the daemon inside its own `.app` bundle outside `Treemux.app`:
    /// 1. Prevents macOS from associating the background daemon with `Treemux.app`
    ///    in the Dock after the GUI quits.
    /// 2. Gives macOS TCC privacy prompts a dedicated `Info.plist` with `LSUIElement`
    ///    and `NS*UsageDescription` keys (matching Rex's `Rex Server.app`).
    /// 3. Prevents Sparkle app updates from replacing a running binary underneath itself.
    ///
    /// Returns the staged executable path on success, or `bundledPath` if staging
    /// fails or `TREEMUX_HELPER_PATH` is explicitly overridden.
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
        let appURL = DaemonPaths.stagedServerAppURL(stateDirectory: stateDirectory, version: version)
        let contentsURL = appURL.appendingPathComponent("Contents", isDirectory: true)
        let macOSDir = contentsURL.appendingPathComponent("MacOS", isDirectory: true)
        let targetURL = DaemonPaths.stagedHelperURL(stateDirectory: stateDirectory, version: version)
        let versionDir = appURL.deletingLastPathComponent()
        let fm = FileManager.default

        do {
            try fm.createDirectory(at: macOSDir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            let plistURL = contentsURL.appendingPathComponent("Info.plist")
            let plistData = try PropertyListSerialization.data(
                fromPropertyList: makeServerBundleInfoPlist(version: version),
                format: .xml,
                options: 0
            )
            if (try? Data(contentsOf: plistURL)) != plistData {
                try plistData.write(to: plistURL, options: .atomic)
            }
            if !binariesMatch(sourceURL, targetURL) {
                let tempURL = macOSDir.appendingPathComponent(".\(helperFileName).\(UUID().uuidString).tmp")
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

    /// Builds the `Info.plist` dictionary for the staged `Treemux Server.app` bundle.
    static func makeServerBundleInfoPlist(version: String) -> [String: Any] {
        [
            "CFBundleDevelopmentRegion": "en",
            "CFBundleDisplayName": "Treemux Server",
            "CFBundleExecutable": helperFileName,
            "CFBundleIdentifier": "com.batchzero.treemux.server",
            "CFBundleInfoDictionaryVersion": "6.0",
            "CFBundleName": "Treemux Server",
            "CFBundlePackageType": "APPL",
            "CFBundleShortVersionString": version,
            "CFBundleVersion": version,
            "LSMinimumSystemVersion": "15.0",
            "LSUIElement": true,
            "NSAppleEventsUsageDescription": "A program running in a Treemux terminal wants to control other apps with AppleScript. Treemux does not send these commands itself.",
            "NSAudioCaptureUsageDescription": "A program running in a Treemux terminal wants to record your system's audio. Treemux does not record audio itself.",
            "NSBluetoothAlwaysUsageDescription": "A program running in a Treemux terminal wants to use Bluetooth. Treemux does not use Bluetooth itself.",
            "NSCalendarsFullAccessUsageDescription": "A program running in a Treemux terminal wants to read and change your calendars. Treemux does not read them itself.",
            "NSCalendarsUsageDescription": "A program running in a Treemux terminal wants to read your calendars. Treemux does not read them itself.",
            "NSCameraUsageDescription": "A program running in a Treemux terminal wants to use your camera. Treemux does not use the camera itself.",
            "NSContactsUsageDescription": "A program running in a Treemux terminal wants to read your contacts. Treemux does not read them itself.",
            "NSLocalNetworkUsageDescription": "Treemux and programs you run in its terminals use this to find and connect to devices on your local network.",
            "NSLocationUsageDescription": "A program running in a Treemux terminal wants to know your location. Treemux does not track location itself.",
            "NSMicrophoneUsageDescription": "A program running in a Treemux terminal wants to use your microphone. Treemux does not record audio itself.",
            "NSPhotoLibraryUsageDescription": "A program running in a Treemux terminal wants to access your photo library. Treemux does not read your photos itself.",
            "NSRemindersFullAccessUsageDescription": "A program running in a Treemux terminal wants to read and change your reminders. Treemux does not read them itself.",
            "NSRemindersUsageDescription": "A program running in a Treemux terminal wants to read your reminders. Treemux does not read them itself.",
        ]
    }

    /// Builds the session-scoped `launchd` LaunchAgent plist used to run the
    /// daemon inside its own macOS resource/jetsam coalition.
    static func makeLaunchAgentPlist(
        label: String,
        arguments: [String],
        environment: [String: String],
        logPath: String
    ) -> [String: Any] {
        [
            "Label": label,
            "ProgramArguments": arguments,
            "EnvironmentVariables": environment,
            "StandardOutPath": logPath,
            "StandardErrorPath": logPath,
            "RunAtLoad": true,
            "KeepAlive": false,
            "ProcessType": "Interactive",
        ]
    }

    /// Removes any loaded session LaunchAgent for `stateDirectory` (best effort).
    /// Also cleanly terminates a stale server left behind if `stateDirectory` was wiped.
    @discardableResult
    static func bootoutLaunchAgent(stateDirectory: URL) -> Bool {
        let domain = "gui/\(getuid())"
        let label = DaemonPaths.launchAgentLabel(stateDirectory: stateDirectory)
        return runLaunchctl(["bootout", "\(domain)/\(label)"]) == 0
    }

    private static func bootstrapLaunchAgent(
        stateDirectory: URL,
        arguments: [String],
        environment: [String: String],
        logURL: URL
    ) -> Bool {
        let label = DaemonPaths.launchAgentLabel(stateDirectory: stateDirectory)
        let plistURL = DaemonPaths.launchAgentPlistURL(stateDirectory: stateDirectory)
        let plist = makeLaunchAgentPlist(
            label: label,
            arguments: arguments,
            environment: environment,
            logPath: logURL.path
        )
        guard let data = try? PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0) else {
            return false
        }
        do {
            try data.write(to: plistURL, options: .atomic)
            _ = chmod(plistURL.path, 0o600)
        } catch {
            return false
        }
        let domain = "gui/\(getuid())"
        // Clear any stale/exited job under the same label first so `bootstrap`
        // succeeds cleanly and never leaves duplicate servers across state wipes.
        _ = runLaunchctl(["bootout", "\(domain)/\(label)"])
        return runLaunchctl(["bootstrap", domain, plistURL.path]) == 0
    }

    private static func runLaunchctl(_ arguments: [String]) -> Int32 {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/launchctl")
        process.arguments = arguments
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        do {
            try process.run()
            process.waitUntilExit()
            return process.terminationStatus
        } catch {
            return -1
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

    /// Spawns the daemon detached. Prefers a session-scoped `launchd` LaunchAgent
    /// running the staged `Treemux Server.app` bundle, falling back to `posix_spawn`
    /// (`POSIX_SPAWN_SETSID`) if `launchctl` is unavailable.
    static func spawnServer(
        stateDirectory: URL,
        idleMinutes: Int,
        logMiB: Int,
        clientVersion: String,
        bundledHelperPath: String? = nil
    ) throws {
        guard let bundledHelper = bundledHelperPath ?? helperExecutablePath() else { throw LaunchError.helperMissing }
        let helper = stageServerHelper(from: bundledHelper, stateDirectory: stateDirectory, version: clientVersion)
        guard let directory = DaemonPaths.ensureServerDirectory(stateDirectory: stateDirectory) else {
            throw LaunchError.logUnreadable
        }
        let logURL = directory.appendingPathComponent(DaemonPaths.logFileName)
        _ = DaemonLogMaintenance.rotateIfExceeding(
            url: logURL,
            maxBytes: DaemonLogMaintenance.defaultServerLogMaxBytes
        )

        let arguments: [String] = [
            helper, serverArgument,
            "--state-dir", stateDirectory.path,
            "--idle-minutes", String(max(0, idleMinutes)),
            "--log-mib", String(max(1, logMiB)),
            "--app-version", clientVersion,
            "--restore",
        ]

        let environment = ProcessInfo.processInfo.environment
        // The daemon must not inherit a controlling terminal or the GUI's
        // process group; keep only what it needs to find shells and ssh.
        let allowedKeys: Set<String> = ["HOME", "USER", "LOGNAME", "SHELL", "PATH", "LANG", "TMPDIR", "SSH_AUTH_SOCK", "XDG_RUNTIME_DIR"]
        var serverEnvironment = environment.filter { allowedKeys.contains($0.key) }
        // Added after the filter (neither key is in `allowedKeys`): the marker
        // that tells the server it was launched by the GUI, not by hand.
        for (key, value) in helperEnvironment(["TREEMUX_SERVER": "1"]) {
            serverEnvironment[key] = value
        }

        if environment["TREEMUX_DISABLE_LAUNCHD"] != "1",
           bootstrapLaunchAgent(
               stateDirectory: stateDirectory,
               arguments: arguments,
               environment: serverEnvironment,
               logURL: logURL
           ) {
            return
        }

        // Fallback: direct detached posix_spawn if launchctl is unavailable.
        let logFD = open(logURL.path, O_WRONLY | O_CREAT | O_APPEND, 0o600)
        guard logFD >= 0 else { throw LaunchError.logUnreadable }
        defer { close(logFD) }

        var argv: [UnsafeMutablePointer<CChar>?] = arguments.map { strdup($0) }
        argv.append(nil)
        defer { argv.forEach { free($0) } }

        var envp: [UnsafeMutablePointer<CChar>?] = serverEnvironment
            .map { strdup("\($0.key)=\($0.value)") }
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
