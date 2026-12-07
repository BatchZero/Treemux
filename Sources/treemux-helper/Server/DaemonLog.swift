//
//  DaemonLog.swift
//  treemux-helper
//
//  Process-wide logging of the session daemon. Everything goes to stderr,
//  which is the server log when the GUI spawns the daemon
//  (`~/.treemux/server/server.log`) and the terminal when it is run by hand.
//  Lines carry an ISO-8601 timestamp and the pid so logs of successive daemon
//  generations can be interleaved safely.
//

#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#else
import Musl
#endif
import Foundation

enum DaemonLog {
    private static let lock = NSLock()
    private static let formatter: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter
    }()

    private static var debugEnabled = false

    /// `--debug`: also emits `debug` lines.
    static var isDebug: Bool {
        get {
            lock.lock()
            defer { lock.unlock() }
            return debugEnabled
        }
        set {
            lock.lock()
            debugEnabled = newValue
            lock.unlock()
        }
    }

    static func info(_ message: String) {
        write(level: "INFO", message)
    }

    static func error(_ message: String) {
        write(level: "ERROR", message)
    }

    static func debug(_ message: String) {
        guard isDebug else { return }
        write(level: "DEBUG", message)
    }

    /// Reopens `url` and redirects stdout/stderr onto it atomically under the
    /// log lock. Used on SIGHUP and right after log rotation so detached
    /// servers keep writing to the active log file.
    @discardableResult
    static func reopenLogFile(at url: URL) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return reopenLogFileLocked(at: url)
    }

    /// Rotates `url` to `<url>.1` when it reaches `maxBytes` and immediately
    /// reopens `url` onto stdout/stderr so subsequent writes land in the new file.
    @discardableResult
    static func rotateIfNeeded(
        at url: URL,
        maxBytes: UInt64 = DaemonLogMaintenance.defaultServerLogMaxBytes
    ) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard DaemonLogMaintenance.rotateIfExceeding(url: url, maxBytes: maxBytes) else {
            return false
        }
        return reopenLogFileLocked(at: url)
    }

    private static func reopenLogFileLocked(at url: URL) -> Bool {
        let fd = open(url.path, O_WRONLY | O_CREAT | O_APPEND | O_CLOEXEC, mode_t(0o600))
        guard fd >= 0 else { return false }
        let dupOut = dup2(fd, STDOUT_FILENO)
        let dupErr = dup2(fd, STDERR_FILENO)
        Sys.close(fd)
        return dupOut >= 0 && dupErr >= 0
    }

    private static func write(level: String, _ message: String) {
        let now = Date()
        lock.lock()
        defer { lock.unlock() }
        // `ISO8601DateFormatter` is not thread-safe; format strictly under `lock`.
        let line = "\(formatter.string(from: now)) [\(level)] [pid \(getpid())] \(message)\n"
        _ = Platform.writeAll(STDERR_FILENO, Data(line.utf8))
    }
}
