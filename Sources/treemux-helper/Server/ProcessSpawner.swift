//
//  ProcessSpawner.swift
//  treemux-helper
//
//  Creates a session's process: `forkpty` with the requested window size and
//  the default slave termios (as libghostty does), then `execve` of the
//  resolved executable inside a sanitized environment. Everything that needs allocation (argv / envp / cwd
//  C strings) is prepared before the fork; the child only calls
//  async-signal-safe functions (`chdir`, `execve`, `write`, `_exit`).
//
//  `forkpty` makes the child a session leader with the slave as controlling
//  terminal, so its process group id equals its pid (`kill(-pid, …)`).
//

#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#else
import Musl
#endif
import Foundation

enum ProcessSpawner {

    struct Spec {
        var executable: String
        var arguments: [String]
        var environment: [String: String]
        var workingDirectory: String?
        var rows: UInt16
        var cols: UInt16
        /// Merged last (the daemon injects `OSC7577_TOKEN` this way).
        var extraEnvironment: [String: String] = [:]
    }

    struct Result {
        var pid: pid_t
        var masterFD: Int32
    }

    enum SpawnError: Error, CustomStringConvertible {
        case emptyExecutable
        case executableNotFound(String, searched: String)
        case notExecutable(String)
        case forkFailed(Int32)
        case execFailed(path: String, errno: Int32)
        case invalidArguments(String)
        case outOfMemory

        var description: String {
            switch self {
            case .emptyExecutable:
                return "no executable given"
            case .executableNotFound(let name, let searched):
                return "executable not found: \(name) (PATH \(searched))"
            case .notExecutable(let path):
                return "not executable: \(path)"
            case .forkFailed(let code):
                return "forkpty failed: \(String(cString: strerror(code)))"
            case .execFailed(let path, let code):
                return "exec failed for \(path): \(String(cString: strerror(code)))"
        case .invalidArguments(let reason):
            return "invalid spawn request: \(reason)"
        case .outOfMemory:
            return "out of memory while preparing the spawn"
            }
        }
    }

    /// `PATH` used when the spec's environment does not carry one.
    static let defaultPath = "/usr/bin:/bin:/usr/sbin:/sbin"
    /// Fallback `TERM` for PTY children when neither client nor host sets one.
    static let defaultTerm = "xterm-256color"

    static func spawn(_ spec: Spec) throws -> Result {
        guard !spec.executable.isEmpty, spec.executable.count < 4096 else {
            throw SpawnError.emptyExecutable
        }
        let environment = hygienicEnvironment(spec.environment, extra: spec.extraEnvironment)
        let executablePath = try resolveExecutable(spec.executable, environment: environment)

        // MARK: C arrays (allocated before forking)

        let argvStrings = [executablePath] + spec.arguments
        guard !argvStrings.contains(where: { $0.contains("\0") }),
              !(spec.workingDirectory?.contains("\0") ?? false) else {
            throw SpawnError.invalidArguments("arguments must not contain NUL")
        }
        let argc = argvStrings.count
        let argv = UnsafeMutablePointer<UnsafeMutablePointer<CChar>?>.allocate(capacity: argc + 1)
        argv.initialize(repeating: nil, count: argc + 1)
        defer {
            for index in 0..<argc { free(argv[index]) }
            argv.deallocate()
        }
        for (index, text) in argvStrings.enumerated() {
            guard let copy = strdup(text) else { throw SpawnError.outOfMemory }
            argv[index] = copy
        }

        // Sorted for reproducible `env` output across sessions.
        let envStrings = environment.map { "\($0.key)=\($0.value)" }.sorted()
        let envCount = envStrings.count
        let envp = UnsafeMutablePointer<UnsafeMutablePointer<CChar>?>.allocate(capacity: envCount + 1)
        envp.initialize(repeating: nil, count: envCount + 1)
        defer {
            for index in 0..<envCount { free(envp[index]) }
            envp.deallocate()
        }
        for (index, text) in envStrings.enumerated() {
            guard let copy = strdup(text) else { throw SpawnError.outOfMemory }
            envp[index] = copy
        }

        var cwdCString: UnsafeMutablePointer<CChar>? = nil
        defer { free(cwdCString) }
        if let directory = spec.workingDirectory, !directory.isEmpty {
            guard let copy = strdup(directory) else { throw SpawnError.outOfMemory }
            cwdCString = copy
        }

        // MARK: Exec failure reporting pipe (CLOEXEC on both ends)

        var pipeFDs: [Int32] = [-1, -1]
        guard pipe(&pipeFDs) == 0 else { throw SpawnError.forkFailed(errno) }
        let pipeRead = pipeFDs[0]
        let pipeWrite = pipeFDs[1]
        _ = fcntl(pipeRead, F_SETFD, FD_CLOEXEC)
        _ = fcntl(pipeWrite, F_SETFD, FD_CLOEXEC)
        defer { close(pipeRead) }

        // MARK: forkpty

        var masterFD: Int32 = -1
        var winsize = winsize()
        winsize.ws_row = max(1, spec.rows)
        winsize.ws_col = max(1, spec.cols)
        winsize.ws_xpixel = 0
        winsize.ws_ypixel = 0

        // The slave keeps the default (cooked, ISIG, ECHO) termios of openpty.
        // This mirrors libghostty (v1.4.0 src/pty.zig only forces IUTF8): a
        // raw slave would turn Ctrl-C into a plain 0x03 byte for every program
        // that never switches termios itself (cat, sleep, ping, npm ...), while
        // shells / editors / TUIs set their own modes anyway.
        let pid = forkpty(&masterFD, nil, nil, &winsize)
        guard pid >= 0 else {
            close(pipeWrite)
            throw SpawnError.forkFailed(errno)
        }
        var attrs = termios()
        if tcgetattr(masterFD, &attrs) == 0 {
            attrs.c_iflag |= tcflag_t(IUTF8)
            _ = tcsetattr(masterFD, TCSANOW, &attrs)
        }

        if pid == 0 {
            // CHILD. Async-signal-safe calls only; no Swift allocation.
            if let cwd = cwdCString {
                _ = chdir(cwd)
            }
            execve(argv[0]!, argv, envp)
            var execErrno = errno
            _ = Sys.write(pipeWrite, &execErrno, MemoryLayout<Int32>.size)
            _exit(127)
        }

        // PARENT
        close(pipeWrite)
        // The write end is CLOEXEC: a successful exec closes it (EOF here); a
        // failed exec delivers the errno through it before the child exits.
        var execErrno: Int32 = 0
        var received: Int = 0
        repeat {
            received = Sys.read(pipeRead, &execErrno, MemoryLayout<Int32>.size)
        } while received < 0 && errno == EINTR
        if received > 0 {
            close(masterFD)
            var status: Int32 = 0
            _ = waitpid(pid, &status, 0)
            throw SpawnError.execFailed(path: executablePath, errno: execErrno)
        }
        return Result(pid: pid, masterFD: masterFD)
    }

    // MARK: - Environment

    /// Keys that would make tools believe they run inside another multiplexer
    /// when Treemux itself was started from one.
    private static let droppedEnvironmentKeys: Set<String> = ["TMUX", "TMUX_PANE", "STY"]
    private static let droppedEnvironmentPrefixes = ["ZELLIJ"]

    static func hygienicEnvironment(_ base: [String: String], extra: [String: String]) -> [String: String] {
        var environment = base.filter { key, value in
            guard !key.contains("\0"), !value.contains("\0") else { return false }
            if droppedEnvironmentKeys.contains(key) { return false }
            if droppedEnvironmentPrefixes.contains(where: { key.hasPrefix($0) }) { return false }
            return true
        }
        for (key, value) in extra where !key.contains("\0") && !value.contains("\0") {
            environment[key] = value
        }
        if environment["TERM"].map(\.isEmpty) ?? true {
            environment["TERM"] = defaultTerm
        }
        return environment
    }

    /// Absolute path without a slash-less lookup when the executable contains
    /// a `/`; otherwise the first match along the spec's `PATH`.
    static func resolveExecutable(_ executable: String, environment: [String: String]) throws -> String {
        if executable.contains("/") {
            guard access(executable, F_OK) == 0 else {
                throw SpawnError.executableNotFound(executable, searched: "")
            }
            guard access(executable, X_OK) == 0 else {
                throw SpawnError.notExecutable(executable)
            }
            return executable
        }
        let searchPath = environment["PATH"].flatMap { $0.isEmpty ? nil : $0 } ?? defaultPath
        for directory in searchPath.split(separator: ":", omittingEmptySubsequences: false) {
            let candidate = "\(directory)/\(executable)"
            if access(candidate, X_OK) == 0 {
                return candidate
            }
        }
        throw SpawnError.executableNotFound(executable, searched: searchPath)
    }
}
