//
//  ScreenTextHeuristics.swift
//  Treemux
//

import Foundation

/// Last-resort state inference from the text visible in the viewport. This is the
/// only state signal available for tmux / remote sessions without OSC 7501, so
/// the rules mirror the literal strings observed in the AI CLIs (appendix A.6).
/// Results must be debounced by the caller (`SessionActivityEngine` does).
enum ScreenTextHeuristics {

    /// Number of trailing non-empty lines taken into account.
    static let inspectedLineCount = 30

    /// Case-insensitive substrings meaning "waiting for the user".
    static let blockedPatterns: [String] = [
        "Do you want to proceed?",
        "Action Required",
        "Permission required",
        "(Y)es/(N)o",
        "Allow once",
        "Trust this folder?",
        "tell Claude what to do",
        "No, and tell Claude what to do differently",
        "Yes, allow once",
        "Do you trust the files in this folder",
    ]

    /// Case-insensitive substrings meaning "the agent is busy".
    static let workingPatterns: [String] = [
        "esc to interrupt",
        "esc again to interrupt",
        "Working (",
        "Thinking",
        "esc to cancel",
        "esc cancel",
        "(esc to cancel",
        "Reconnecting to server",
        "Compacting context",
    ]

    /// Same patterns, pre-encoded as lowercase ASCII UTF-8 bytes for zero-allocation search.
    private static let blockedPatternBytes: [[UInt8]] = blockedPatterns.map { Array($0.lowercased().utf8) }
    private static let workingPatternBytes: [[UInt8]] = workingPatterns.map { Array($0.lowercased().utf8) }

    /// Classifies the last lines of the viewport. Returns `nil` when nothing matches.
    /// `blocked` wins over `working` when both appear. Only the last
    /// `inspectedLineCount` non-empty lines are inspected; matching is case-insensitive.
    static func classify(lines: [String]) -> AgentState? {
        var nonEmptySeen = 0
        var sawWorking = false

        // Scan in reverse so we only inspect up to `inspectedLineCount` non-empty
        // lines and can return `.blocked` immediately without scanning earlier lines.
        for index in stride(from: lines.count - 1, through: 0, by: -1) {
            let line = lines[index]
            guard hasNonWhitespace(line) else { continue }
            nonEmptySeen += 1

            if containsAnyASCIICaseInsensitive(line, patterns: blockedPatternBytes) {
                return .blocked
            }
            if !sawWorking && containsAnyASCIICaseInsensitive(line, patterns: workingPatternBytes) {
                sawWorking = true
            }
            if nonEmptySeen >= inspectedLineCount {
                break
            }
        }
        return sawWorking ? .working : nil
    }

    private static func hasNonWhitespace(_ line: String) -> Bool {
        for byte in line.utf8 {
            if byte > 0x20 { return true }
            if byte != 0x20 && byte != 0x09 && byte != 0x0A && byte != 0x0D && byte != 0x0B && byte != 0x0C {
                return true
            }
        }
        return false
    }

    /// Zero-allocation case-insensitive substring search for pure-ASCII patterns
    /// over a UTF-8 string. Valid because UTF-8 continuation/leading bytes (>= 0x80)
    /// can never match ASCII pattern bytes (< 0x80).
    private static func containsAnyASCIICaseInsensitive(_ line: String, patterns: [[UInt8]]) -> Bool {
        var matched = false
        var lineCopy = line
        lineCopy.withUTF8 { haystack in
            let count = haystack.count
            for pattern in patterns {
                let pLen = pattern.count
                guard pLen > 0, count >= pLen else { continue }
                let first = pattern[0]
                let upperFirst = (first >= 0x61 && first <= 0x7A) ? first - 32 : first
                let limit = count - pLen
                var i = 0
                while i <= limit {
                    let b = haystack[i]
                    if b == first || b == upperFirst {
                        var j = 1
                        while j < pLen {
                            var hb = haystack[i + j]
                            if hb >= 0x41 && hb <= 0x5A { hb &+= 32 }
                            if hb != pattern[j] { break }
                            j += 1
                        }
                        if j == pLen {
                            matched = true
                            return
                        }
                    }
                    i += 1
                }
            }
        }
        return matched
    }
}
