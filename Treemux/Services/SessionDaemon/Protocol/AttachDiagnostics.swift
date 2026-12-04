//
//  AttachDiagnostics.swift
//  Treemux
//
//  Exit reasons of `treemux-helper attach` and the format of the attach log
//  (`<state>/server/attach.log`). The helper writes the log; the GUI reads
//  the last entry of a session when its attach client goes away, so a pane
//  that silently lost its terminal can be diagnosed after the fact.
//
//  Shared by the GUI app, the `treemux-helper` executable and the test bundle.
//

import Foundation

/// Why an attach client stopped. The `logValue` is what `attach.log` records.
enum AttachExitReason: Equatable, Sendable {
    /// The daemon reported `exited`: the normal end of a session.
    case exited
    /// `stdin-eof`: libghostty closed PTY #1 (surface destroyed).
    case stdinEOF
    /// `stdin-error:<errno>`: read on PTY #1 failed.
    case stdinError(Int32)
    /// `signal:<n>`: SIGTERM / SIGHUP delivered to the attach client.
    case signal(Int32)
    /// `socket-closed`: the daemon closed the connection without `exited`.
    case socketClosed
    /// `socket-error:<errno>`: recv / decode failure on the daemon socket.
    case socketError(Int32)
    /// `backlog-overflow`: libghostty did not drain PTY #1 fast enough.
    case backlogOverflow
    /// `write-error:<errno>`: writing to PTY #1 failed.
    case writeError(Int32)
    /// `input-send-failed`: an INPUT frame could not be sent.
    case inputSendFailed
    /// `poll-error:<errno>`.
    case pollError(Int32)
    /// The daemon does not know the session (died with a previous daemon).
    case sessionGone
    /// `rejected:<code>`: the daemon answered a request with ERROR.
    case rejected(code: String)
    /// `failed:<message>`: startup, decode or unexpected end of the pump loop.
    case failed(String)

    var logValue: String {
        switch self {
        case .exited: return "exited"
        case .stdinEOF: return "stdin-eof"
        case .stdinError(let errno): return "stdin-error:\(errno)"
        case .signal(let number): return "signal:\(number)"
        case .socketClosed: return "socket-closed"
        case .socketError(let errno): return "socket-error:\(errno)"
        case .backlogOverflow: return "backlog-overflow"
        case .writeError(let errno): return "write-error:\(errno)"
        case .inputSendFailed: return "input-send-failed"
        case .pollError(let errno): return "poll-error:\(errno)"
        case .sessionGone: return "session-gone"
        case .rejected(let code): return "rejected:\(code)"
        case .failed(let message): return "failed:\(message)"
        }
    }

    /// Parses a `reason=` value written by any helper version; unknown
    /// values come back as `.failed` with the raw text so nothing is lost.
    init(logValue: String) {
        let parts = logValue.split(separator: ":", maxSplits: 1, omittingEmptySubsequences: false)
        let head = parts.first.map(String.init) ?? logValue
        let tail = parts.count > 1 ? String(parts[1]) : nil
        switch head {
        case "exited": self = .exited
        case "stdin-eof": self = .stdinEOF
        case "stdin-error": self = .stdinError(tail.flatMap(Int32.init) ?? 0)
        case "signal": self = .signal(tail.flatMap(Int32.init) ?? 0)
        case "socket-closed": self = .socketClosed
        case "socket-error": self = .socketError(tail.flatMap(Int32.init) ?? 0)
        case "backlog-overflow": self = .backlogOverflow
        case "write-error": self = .writeError(tail.flatMap(Int32.init) ?? 0)
        case "input-send-failed": self = .inputSendFailed
        case "poll-error": self = .pollError(tail.flatMap(Int32.init) ?? 0)
        case "session-gone": self = .sessionGone
        case "rejected": self = .rejected(code: tail ?? "")
        case "failed": self = .failed(tail ?? "")
        default: self = .failed(logValue)
        }
    }

    /// True when the session itself ended (nothing to re-attach to).
    var isSessionEnd: Bool {
        switch self {
        case .exited, .sessionGone: return true
        default: return false
        }
    }

    /// One line for humans (GUI log, error bar).
    var description: String {
        switch self {
        case .exited: return "session exited"
        case .stdinEOF: return "terminal closed the attach client (stdin EOF)"
        case .stdinError(let errno): return "read on the terminal failed (errno \(errno))"
        case .signal(let number): return "attach client received signal \(number)"
        case .socketClosed: return "daemon closed the connection"
        case .socketError(let errno): return "daemon connection failed (errno \(errno))"
        case .backlogOverflow: return "output backlog overflow"
        case .writeError(let errno): return "write to the terminal failed (errno \(errno))"
        case .inputSendFailed: return "input could not be forwarded"
        case .pollError(let errno): return "poll failed (errno \(errno))"
        case .sessionGone: return "daemon no longer knows the session"
        case .rejected(let code): return "daemon rejected the attach (\(code))"
        case .failed(let message): return message
        }
    }
}

/// Line format of `attach.log` (see `AttachLog.format`). Fields after
/// the event are free-form `key=value` pairs.
enum AttachLog {
    struct Entry: Equatable {
        var timestamp: Date?
        var sessionID: UUID?
        var event: String
        var fields: [String: String]
    }

    /// Builds one line; `fields` are sorted so tests can match exactly.
    /// `reason` always goes last so its value may contain spaces.
    static func format(timestamp: String, pid: Int32, sessionID: UUID, event: String, fields: [String: String]) -> String {
        var pairs = fields
            .filter { $0.key != "reason" }
            .sorted { $0.key < $1.key }
            .map { "\($0.key)=\($0.value)" }
        if let reason = fields["reason"] {
            pairs.append("reason=\(reason)")
        }
        let suffix = pairs.isEmpty ? "" : " " + pairs.joined(separator: " ")
        return "\(timestamp) [INFO] [pid \(pid)] attach \(sessionID.uuidString) \(event)\(suffix)"
    }

    /// Parses one line; nil for anything that is not an attach log line.
    /// Everything after `reason=` is the reason (it may contain spaces).
    static func parse(_ line: String) -> Entry? {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        guard let attachRange = trimmed.range(of: "] attach ") else { return nil }
        let head = trimmed[..<attachRange.lowerBound]
        let rest = trimmed[attachRange.upperBound...]
        let restParts = rest.split(separator: " ", maxSplits: 2, omittingEmptySubsequences: true)
        guard restParts.count >= 2, let sessionID = UUID(uuidString: String(restParts[0])) else { return nil }
        let event = String(restParts[1])
        var fields: [String: String] = [:]
        if restParts.count > 2 {
            var tail = Substring(restParts[2])
            if let reasonRange = tail.range(of: "reason=") {
                fields["reason"] = String(tail[reasonRange.upperBound...])
                tail = tail[..<reasonRange.lowerBound]
            }
            for pair in tail.split(separator: " ") {
                let kv = pair.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
                guard kv.count == 2 else { continue }
                fields[String(kv[0])] = String(kv[1])
            }
        }
        let timestamp = parseTimestamp(head)
        return Entry(timestamp: timestamp, sessionID: sessionID, event: event, fields: fields)
    }

    /// The last `exit` entry of `sessionID` in the file, reading at most the
    /// tail (the log is append-only and only its recent lines matter).
    static func lastExit(of sessionID: UUID, in fileURL: URL, tailBytes: Int = 256 * 1024) -> Entry? {
        guard let handle = try? FileHandle(forReadingFrom: fileURL) else { return nil }
        defer { try? handle.close() }
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: fileURL.path),
              let size = (attributes[.size] as? NSNumber)?.intValue, size > 0 else { return nil }
        let offset = max(0, size - tailBytes)
        try? handle.seek(toOffset: UInt64(offset))
        guard let data = try? handle.readToEnd(), !data.isEmpty else { return nil }
        let uuidBytes = Array(sessionID.uuidString.utf8) // 36 ASCII bytes (uppercase hex + '-')
        // Scan raw UTF-8 bytes in reverse line-by-line so we never decode the
        // entire 256 KiB tail into Swift Strings or split 2000+ lines.
        return data.withUnsafeBytes { raw -> Entry? in
            guard let base = raw.baseAddress?.assumingMemoryBound(to: UInt8.self) else { return nil }
            let count = raw.count
            // If we sought into the middle of the file, skip the possibly truncated first line.
            var minStart = 0
            if offset > 0 {
                var firstNL = 0
                while firstNL < count && base[firstNL] != 0x0A { firstNL += 1 }
                minStart = firstNL < count ? firstNL + 1 : count
            }
            var lineEnd = count
            while lineEnd > minStart {
                // Trim trailing newlines.
                while lineEnd > minStart && base[lineEnd - 1] == 0x0A { lineEnd -= 1 }
                guard lineEnd > minStart else { break }
                var lineStart = lineEnd - 1
                while lineStart > minStart && base[lineStart - 1] != 0x0A { lineStart -= 1 }
                let lineLen = lineEnd - lineStart
                if lineLen >= uuidBytes.count + 5,
                   containsASCIIExitForUUID(base: base + lineStart, length: lineLen, uuidUpper: uuidBytes) {
                    let slice = UnsafeBufferPointer(start: base + lineStart, count: lineLen)
                    let line = String(decoding: slice, as: UTF8.self)
                    if let entry = parse(line), entry.sessionID == sessionID, entry.event == "exit" {
                        return entry
                    }
                }
                lineEnd = lineStart
            }
            return nil
        }
    }

    /// Fast byte-level pre-filter checking whether a log line contains `uuid`
    /// (case-insensitive ASCII) followed by whitespace and `exit`.
    private static func containsASCIIExitForUUID(
        base: UnsafePointer<UInt8>,
        length: Int,
        uuidUpper: [UInt8]
    ) -> Bool {
        let uLen = uuidUpper.count
        let firstUpper = uuidUpper[0]
        let firstLower = (firstUpper >= 0x41 && firstUpper <= 0x5A) ? (firstUpper | 0x20) : firstUpper
        let limit = length - uLen - 5 // need at least " exit" after uuid
        var i = 0
        while i <= limit {
            let b = base[i]
            if b == firstUpper || b == firstLower {
                var match = true
                var j = 1
                while j < uLen {
                    let c = base[i + j]
                    let expected = uuidUpper[j]
                    if c != expected && !(expected >= 0x41 && expected <= 0x5A && (c & ~0x20) == expected) {
                        match = false
                        break
                    }
                    j += 1
                }
                if match {
                    var k = i + uLen
                    if k < length && base[k] == 0x20 {
                        while k < length && base[k] == 0x20 { k += 1 }
                        if k + 4 <= length,
                           base[k] == 0x65, base[k + 1] == 0x78, base[k + 2] == 0x69, base[k + 3] == 0x74,
                           (k + 4 == length || base[k + 4] == 0x20 || base[k + 4] == 0x0D) {
                            return true
                        }
                    }
                }
            }
            i += 1
        }
        return false
    }

    private static let formatter: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter
    }()

    private static func parseTimestamp(_ head: Substring) -> Date? {
        // "<ISO8601> [INFO]"
        guard let space = head.firstIndex(of: " ") else { return nil }
        return formatter.date(from: String(head[..<space]))
    }
}
