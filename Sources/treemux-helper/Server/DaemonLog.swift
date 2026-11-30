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

    private static func write(level: String, _ message: String) {
        let line = "\(formatter.string(from: Date())) [\(level)] [pid \(getpid())] \(message)\n"
        let data = Data(line.utf8)
        lock.lock()
        defer { lock.unlock() }
        data.withUnsafeBytes { (raw: UnsafeRawBufferPointer) in
            guard let base = raw.bindMemory(to: UInt8.self).baseAddress else { return }
            var offset = 0
            while offset < data.count {
                let n = Sys.write(STDERR_FILENO, base + offset, data.count - offset)
                if n <= 0 {
                    if errno == EINTR { continue }
                    return
                }
                offset += n
            }
        }
    }
}
