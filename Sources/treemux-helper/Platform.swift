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
        var buffer = [CChar](repeating: 0, count: Int(MAXCOMLEN) + 1)
        guard proc_name(pid, &buffer, UInt32(buffer.count)) > 0 else { return nil }
        return String(cString: buffer)
        #else
        // `/proc/<pid>/exe` names the real binary (a script's interpreter);
        // `comm` (15 chars) is the fallback when the link is not readable.
        var buffer = [CChar](repeating: 0, count: 4096)
        let length = readlink("/proc/\(pid)/exe", &buffer, buffer.count - 1)
        if length > 0 {
            buffer[length] = 0
            let path = String(cString: buffer)
            if let name = path.split(separator: "/").last, !name.isEmpty {
                return String(name)
            }
        }
        guard let name = try? String(contentsOfFile: "/proc/\(pid)/comm", encoding: .utf8) else { return nil }
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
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
