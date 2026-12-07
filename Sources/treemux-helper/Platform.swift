//
//  Platform.swift
//  treemux-helper
//
//  The daemon runs on macOS (inside the app bundle) and on Linux (Treemux
//  Server on a remote host, handoff §5 W1). Everything that differs between
//  the two libc modules lives here; the rest of the helper calls `Sys.*` and
//  `Platform.*` only.
//

#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#else
import Musl
#endif
import Foundation

/// Libc entry points spelled the same on every platform (Darwin, glibc Linux,
/// musl Linux / Static SDK): the modules disagree on optional-ness and the
/// `Darwin.` prefix does not exist on Linux.
enum Sys {
    @inline(__always)
    static func read(_ fd: Int32, _ buffer: UnsafeMutableRawPointer, _ count: Int) -> Int {
        #if canImport(Darwin)
        return Darwin.read(fd, buffer, count)
        #elseif canImport(Glibc)
        return Glibc.read(fd, buffer, count)
        #else
        return Musl.read(fd, buffer, count)
        #endif
    }

    @inline(__always)
    static func write(_ fd: Int32, _ buffer: UnsafeRawPointer, _ count: Int) -> Int {
        #if canImport(Darwin)
        return Darwin.write(fd, buffer, count)
        #elseif canImport(Glibc)
        return Glibc.write(fd, buffer, count)
        #else
        return Musl.write(fd, buffer, count)
        #endif
    }

    @inline(__always)
    static func pwrite(_ fd: Int32, _ buffer: UnsafeRawPointer, _ count: Int, _ offset: off_t) -> Int {
        #if canImport(Darwin)
        return Darwin.pwrite(fd, buffer, count, offset)
        #elseif canImport(Glibc)
        return Glibc.pwrite(fd, buffer, count, offset)
        #else
        return Musl.pwrite(fd, buffer, count, offset)
        #endif
    }

    @discardableResult
    @inline(__always)
    static func close(_ fd: Int32) -> Int32 {
        #if canImport(Darwin)
        return Darwin.close(fd)
        #elseif canImport(Glibc)
        return Glibc.close(fd)
        #else
        return Musl.close(fd)
        #endif
    }

    @inline(__always)
    static func send(_ fd: Int32, _ buffer: UnsafeRawPointer, _ count: Int, _ flags: Int32) -> Int {
        #if canImport(Darwin)
        return Darwin.send(fd, buffer, count, flags)
        #elseif canImport(Glibc)
        return Glibc.send(fd, buffer, count, flags)
        #else
        return Musl.send(fd, buffer, count, flags)
        #endif
    }

    @inline(__always)
    static func connect(_ fd: Int32, _ address: UnsafePointer<sockaddr>, _ length: socklen_t) -> Int32 {
        #if canImport(Darwin)
        return Darwin.connect(fd, address, length)
        #elseif canImport(Glibc)
        return Glibc.connect(fd, address, length)
        #else
        return Musl.connect(fd, address, length)
        #endif
    }
}

#if !canImport(Darwin)
/// `struct ucred { pid_t pid; uid_t uid; gid_t gid; }` of `<sys/socket.h>`
/// (glibc), not imported into Swift. Same layout, used for `SO_PEERCRED`.
struct Ucred {
    var pid: pid_t = 0
    var uid: uid_t = 0
    var gid: gid_t = 0
}
#endif

enum Platform {
    /// Name of the program running as `pid`, for foreground-process reporting.
    static func processName(pid: pid_t) -> String? {
        #if canImport(Darwin)
        // macOS `proc_name` writes up to `2 * MAXCOMLEN` bytes (`p_name`) and
        // returns 0 if `buffersize < 2 * MAXCOMLEN`, so `MAXCOMLEN + 1` fails.
        var buffer = [CChar](repeating: 0, count: max(256, Int(MAXCOMLEN) * 2 + 1))
        guard proc_name(pid, &buffer, UInt32(buffer.count)) > 0 else { return nil }
        return String(cString: buffer)
        #else
        var exeBasename: String?
        var buffer = [CChar](repeating: 0, count: 4096)
        let length = readlink("/proc/\(pid)/exe", &buffer, buffer.count - 1)
        if length > 0 {
            buffer[length] = 0
            let path = String(cString: buffer)
            if let name = path.split(separator: "/").last, !name.isEmpty {
                exeBasename = String(name)
            }
        }
        let comm = (try? String(contentsOfFile: "/proc/\(pid)/comm", encoding: .utf8))?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let cmdline = Self.isRuntimeInterpreter(exeBasename) ? processArguments(pid: pid) : nil
        return Self.resolveLinuxProcessName(exeBasename: exeBasename, comm: comm, cmdline: cmdline)
        #endif
    }

    /// Resolves a meaningful Linux program name for `foregroundChanged` events.
    ///
    /// AI coding CLIs on Linux often execute under a script runtime (`node`,
    /// `bun`, `deno`, `python3`), where `/proc/<pid>/exe` returns the runtime
    /// binary instead of the tool. When `exeBasename` is a runtime interpreter,
    /// prefer a non-interpreter `/proc/<pid>/comm` (e.g. `prctl(PR_SET_NAME)`
    /// set to `claude` / `agy`) or inspect `/proc/<pid>/cmdline` for a known
    /// script/package name before falling back to `exeBasename`.
    static func resolveLinuxProcessName(
        exeBasename: String?,
        comm: String?,
        cmdline: [String]?
    ) -> String? {
        let trimmedComm = comm?.trimmingCharacters(in: .whitespacesAndNewlines)
        if isRuntimeInterpreter(exeBasename) {
            if let trimmedComm, !trimmedComm.isEmpty, !isRuntimeInterpreter(trimmedComm) {
                return trimmedComm
            }
            if let cmdline, let scriptTool = inferToolNameFromLinuxCmdline(cmdline) {
                return scriptTool
            }
        }
        if let exeBasename, !exeBasename.isEmpty {
            return exeBasename
        }
        if let trimmedComm, !trimmedComm.isEmpty {
            return trimmedComm
        }
        return nil
    }

    private static func isRuntimeInterpreter(_ name: String?) -> Bool {
        guard let raw = name?.lowercased(), !raw.isEmpty else { return false }
        if ["node", "nodejs", "bun", "deno", "ruby", "perl", "env"].contains(raw) {
            return true
        }
        return raw == "python" || raw.hasPrefix("python3") || raw.hasPrefix("python2")
    }

    private static func inferToolNameFromLinuxCmdline(_ cmdline: [String]) -> String? {
        let needleToName: [(needle: String, name: String)] = [
            ("@anthropic-ai/claude-code", "claude"),
            ("@openai/codex", "codex"),
            ("opencode-ai", "opencode"),
            ("antigravity", "antigravity"),
            ("cursor-agent", "cursor-agent"),
            ("/gemini", "gemini"),
            ("/aider", "aider"),
            ("/claude", "claude"),
            ("/codex", "codex"),
            ("/opencode", "opencode"),
            ("/qwen", "qwen"),
            ("/kiro", "kiro-cli"),
            ("/goose", "goose"),
            ("/copilot", "copilot"),
            ("/amp", "amp"),
            ("/agy", "agy"),
            ("/pi", "pi"),
        ]
        for arg in cmdline.dropFirst().prefix(6) {
            let lowered = arg.lowercased()
            if lowered == "aider" { return "aider" }
            for entry in needleToName where lowered.contains(entry.needle) {
                return entry.name
            }
        }
        return nil
    }

    /// Returns whether `pid` belongs to the current user (real and effective UID match),
    /// rejecting setuid / privilege-escalated processes such as `sudo`.
    static func processMatchesCurrentUser(pid: pid_t) -> Bool {
        guard pid > 0 else { return false }
        let currentUID = getuid()
        #if canImport(Darwin)
        var info = proc_bsdinfo()
        let expected = Int32(MemoryLayout<proc_bsdinfo>.size)
        guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, expected) == expected else { return false }
        return info.pbi_uid == currentUID && info.pbi_ruid == currentUID
        #else
        guard let status = try? String(contentsOfFile: "/proc/\(pid)/status", encoding: .utf8) else { return false }
        for line in status.split(separator: "\n") where line.hasPrefix("Uid:") {
            let parts = line.dropFirst(4).split(whereSeparator: { $0 == " " || $0 == "\t" })
            guard parts.count >= 2,
                  let realUID = uid_t(parts[0]),
                  let effectiveUID = uid_t(parts[1]) else {
                return false
            }
            return realUID == currentUID && effectiveUID == currentUID
        }
        return false
        #endif
    }

    /// Command-line argument vector (`argv`) of `pid`, never reading environment variables.
    static func processArguments(pid: pid_t) -> [String]? {
        guard pid > 0 else { return nil }
        #if canImport(Darwin)
        var mib: [Int32] = [CTL_KERN, KERN_PROCARGS2, pid]
        var size = 0
        guard sysctl(&mib, UInt32(mib.count), nil, &size, nil, 0) == 0, size > MemoryLayout<Int32>.size else {
            return nil
        }
        // Cap allocation to guard against pathological kernel responses.
        guard size <= 1 << 20 else { return nil }
        var buffer = [UInt8](repeating: 0, count: size)
        guard sysctl(&mib, UInt32(mib.count), &buffer, &size, nil, 0) == 0, size > MemoryLayout<Int32>.size else {
            return nil
        }
        let argc: Int32 = buffer.withUnsafeBytes { raw in
            raw.loadUnaligned(as: Int32.self)
        }
        guard argc > 0, argc <= 256 else { return nil }

        // Layout of KERN_PROCARGS2: [Int32 argc][exec_path\0][padding \0...][argv[0]\0]...[argv[argc-1]\0][envp...]
        var index = MemoryLayout<Int32>.size
        // Skip exec_path.
        while index < size && buffer[index] != 0 { index += 1 }
        // Skip trailing NUL padding between exec_path and argv[0].
        while index < size && buffer[index] == 0 { index += 1 }

        var arguments: [String] = []
        arguments.reserveCapacity(Int(argc))
        for _ in 0..<Int(argc) {
            guard index < size else { break }
            let start = index
            while index < size && buffer[index] != 0 { index += 1 }
            let slice = buffer[start..<index]
            arguments.append(String(decoding: slice, as: UTF8.self))
            index += 1 // Skip NUL terminator
        }
        return arguments.isEmpty ? nil : arguments
        #else
        guard let data = try? Data(contentsOf: URL(fileURLWithPath: "/proc/\(pid)/cmdline")), !data.isEmpty else {
            return nil
        }
        var arguments: [String] = []
        var start = data.startIndex
        for idx in data.indices {
            if data[idx] == 0 {
                if idx > start {
                    arguments.append(String(decoding: data[start..<idx], as: UTF8.self))
                } else if !arguments.isEmpty {
                    // Empty middle argument (rare)
                    arguments.append("")
                }
                start = data.index(after: idx)
            }
        }
        if start < data.endIndex {
            arguments.append(String(decoding: data[start..<data.endIndex], as: UTF8.self))
        }
        return arguments.isEmpty ? nil : arguments
        #endif
    }

    /// Current working directory of `pid`.
    static func processWorkingDirectory(pid: pid_t) -> String? {
        guard pid > 0 else { return nil }
        #if canImport(Darwin)
        var info = proc_vnodepathinfo()
        let expected = Int32(MemoryLayout<proc_vnodepathinfo>.size)
        guard proc_pidinfo(pid, PROC_PIDVNODEPATHINFO, 0, &info, expected) == expected else { return nil }
        let path = withUnsafePointer(to: &info.pvi_cdir.vip_path) { pointer in
            pointer.withMemoryRebound(to: CChar.self, capacity: Int(MAXPATHLEN)) {
                String(cString: $0)
            }
        }
        return path.isEmpty ? nil : path
        #else
        var buffer = [CChar](repeating: 0, count: 4096)
        let length = readlink("/proc/\(pid)/cwd", &buffer, buffer.count - 1)
        guard length > 0 else { return nil }
        buffer[length] = 0
        let path = String(cString: buffer)
        return path.isEmpty ? nil : path
        #endif
    }

    /// uid of the process at the other end of a connected Unix socket.
    static func peerUID(fd: Int32) -> uid_t? {
        #if canImport(Darwin)
        var uid: uid_t = 0
        var gid: gid_t = 0
        guard getpeereid(fd, &uid, &gid) == 0 else { return nil }
        return uid
        #else
        var credentials = Ucred()
        var length = socklen_t(MemoryLayout<Ucred>.size)
        guard getsockopt(fd, SOL_SOCKET, SO_PEERCRED, &credentials, &length) == 0 else { return nil }
        return credentials.uid
        #endif
    }

    /// `SOCK_STREAM` is an enum (`__socket_type`) on Linux.
    @discardableResult
    static func unixStreamSocket() -> Int32 {
        #if canImport(Darwin)
        return socket(AF_UNIX, SOCK_STREAM, 0)
        #elseif canImport(Glibc)
        return socket(AF_UNIX, Int32(SOCK_STREAM.rawValue), 0)
        #else
        return socket(AF_UNIX, Int32(SOCK_STREAM), 0)
        #endif
    }

    /// `SHUT_RDWR` is `Int` on Linux.
    @discardableResult
    static func shutdownBoth(_ fd: Int32) -> Int32 {
        #if canImport(Darwin)
        return shutdown(fd, SHUT_RDWR)
        #else
        return shutdown(fd, Int32(SHUT_RDWR))
        #endif
    }

    /// `ioctl` request codes are `UInt` in Swift on macOS and `Int32` on
    /// Linux; pass `UInt(code)` and this picks the right libc.
    static func ioctl(_ fd: Int32, _ request: UInt, _ argument: UnsafeMutableRawPointer) -> Int32 {
        #if canImport(Darwin)
        return Darwin.ioctl(fd, request, argument)
        #elseif canImport(Glibc)
        return Glibc.ioctl(fd, request, argument)
        #else
        return Musl.ioctl(fd, request, argument)
        #endif
    }

    // MARK: Shared socket & descriptor I/O

    enum PollReadResult {
        case ready
        case timeout
        case error
    }

    /// Connects a new `AF_UNIX` stream socket to `path`. On failure, closes the
    /// descriptor so callers can never leak `fd` and returns `(-1, savedErrno)`.
    static func connectUnixSocket(path: String) -> (fd: Int32, errno: Int32) {
        let fd = unixStreamSocket()
        guard fd >= 0 else { return (-1, errno) }
        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        let bytes = Array(path.utf8)
        guard bytes.count < MemoryLayout.size(ofValue: addr.sun_path) else {
            _ = Sys.close(fd)
            return (-1, ENAMETOOLONG)
        }
        withUnsafeMutableBytes(of: &addr.sun_path) { $0.copyBytes(from: bytes) }
        let length = socklen_t(MemoryLayout<sockaddr_un>.size)
        let connected = withUnsafePointer(to: &addr) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { Sys.connect(fd, $0, length) == 0 }
        }
        guard connected else {
            let savedErrno = errno
            _ = Sys.close(fd)
            return (-1, savedErrno)
        }
        return (fd, 0)
    }

    /// Waits for `fd` to become readable before `deadline` using `poll`,
    /// retrying automatically on `EINTR`.
    static func pollReadable(_ fd: Int32, until deadline: Date) -> PollReadResult {
        while true {
            let remaining = deadline.timeIntervalSinceNow
            if remaining <= 0 { return .timeout }
            let ms = Int32(min(Double(Int32.max), max(1, (remaining * 1000).rounded(.up))))
            var descriptor = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
            let ready = poll(&descriptor, 1, ms)
            if ready > 0 { return .ready }
            if ready == 0 { return .timeout }
            if errno == EINTR { continue }
            return .error
        }
    }

    static func sendAll(_ fd: Int32, _ data: Data) -> Bool {
        guard !data.isEmpty else { return true }
        return data.withUnsafeBytes { raw -> Bool in
            guard let base = raw.baseAddress else { return false }
            return sendAll(fd, bytes: base, count: raw.count)
        }
    }

    static func sendAll(_ fd: Int32, bytes: UnsafeRawPointer, count: Int) -> Bool {
        guard count > 0 else { return true }
        let base = bytes.assumingMemoryBound(to: UInt8.self)
        var offset = 0
        while offset < count {
            let n = Sys.send(fd, base + offset, count - offset, 0)
            if n <= 0 {
                if n < 0 && errno == EINTR { continue }
                return false
            }
            offset += n
        }
        return true
    }

    static func writeAll(_ fd: Int32, _ data: Data) -> Bool {
        guard !data.isEmpty else { return true }
        return data.withUnsafeBytes { raw -> Bool in
            guard let base = raw.baseAddress else { return false }
            return writeAll(fd, bytes: base, count: raw.count)
        }
    }

    static func writeAll(_ fd: Int32, bytes: UnsafeRawPointer, count: Int) -> Bool {
        guard count > 0 else { return true }
        let base = bytes.assumingMemoryBound(to: UInt8.self)
        var offset = 0
        while offset < count {
            let n = Sys.write(fd, base + offset, count - offset)
            if n <= 0 {
                if n < 0 && errno == EINTR { continue }
                return false
            }
            offset += n
        }
        return true
    }
}

extension Platform {
    // MARK: Process spawning

    enum SpawnFailure: Error, CustomStringConvertible {
        case logUnreadable
        case spawnFailed(Int32)

        var description: String {
            switch self {
            case .logUnreadable: return "cannot open the log file"
            case .spawnFailed(let code): return "posix_spawn failed: \(String(cString: strerror(code)))"
            }
        }
    }

    /// `posix_spawn` of `executable` in its own session (`setsid`), signals
    /// reset, stdin on /dev/null and stdout + stderr appended to `logPath`:
    /// the child holds none of the caller's pipes or terminal. Used by the
    /// relay client to start a server on demand behind an ssh connection.
    static func spawnDetached(
        executable: String,
        arguments: [String],
        environment: [String: String],
        logPath: String
    ) throws -> pid_t {
        let logFD = open(logPath, O_WRONLY | O_CREAT | O_APPEND | O_CLOEXEC, mode_t(0o600))
        guard logFD >= 0 else { throw SpawnFailure.logUnreadable }
        defer { _ = Sys.close(logFD) }

        var argv: [UnsafeMutablePointer<CChar>?] = ([executable] + arguments).map { strdup($0) }
        argv.append(nil)
        defer { argv.forEach { free($0) } }
        var envp: [UnsafeMutablePointer<CChar>?] = environment.map { strdup("\($0.key)=\($0.value)") }
        envp.append(nil)
        defer { envp.forEach { free($0) } }

        // `posix_spawnattr_t` / `posix_spawn_file_actions_t` are `OpaquePointer?`
        // on macOS and non-optional structs on Linux; glibc's POSIX_SPAWN_SETSID
        // is a GNU extension musl lacks. Linux uses fork + setsid + execve.
        #if canImport(Darwin)
        var signals = sigset_t()
        sigemptyset(&signals)
        sigaddset(&signals, SIGPIPE)
        var attr: posix_spawnattr_t?
        posix_spawnattr_init(&attr)
        defer { posix_spawnattr_destroy(&attr) }
        posix_spawnattr_setflags(&attr, Int16(POSIX_SPAWN_SETSID) | Int16(POSIX_SPAWN_SETSIGDEF))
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
                posix_spawn(&pid, executable, &actions, &attr, argvBuffer.baseAddress, envBuffer.baseAddress)
            }
        }
        guard result == 0 else { throw SpawnFailure.spawnFailed(result) }
        return pid
        #else
        let child = fork()
        guard child >= 0 else { throw SpawnFailure.spawnFailed(errno) }
        if child == 0 {
            // CHILD: async-signal-safe calls only, no Swift allocation.
            _ = setsid()
            signal(SIGPIPE, SIG_DFL)
            _ = Sys.close(STDIN_FILENO)
            _ = open("/dev/null", O_RDONLY)
            _ = Sys.close(STDOUT_FILENO)
            _ = dup(logFD)
            _ = Sys.close(STDERR_FILENO)
            _ = dup(logFD)
            _ = Sys.close(logFD)
            execve(argv[0]!, argv, envp)
            _exit(127)
        }
        return child
        #endif
    }
}
