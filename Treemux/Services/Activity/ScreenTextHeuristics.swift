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

    /// Number of bottom-most non-empty lines inspected for structured CLI
    /// footer status bars (e.g. Antigravity CLI's `working | <model> | ...`).
    static let statusBarLineCount = 6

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

    /// Structured footer status-bar prefixes (lowercase, after stripping
    /// leading whitespace and TUI box-drawing frame characters).
    private static let statusBarBlockedPrefixes: [String] = [
        "blocked |",
        "waiting |",
        "approval |",
        "permission |",
    ]
    private static let statusBarWorkingPrefixes: [String] = [
        "working |",
        "running |",
        "thinking |",
    ]
    private static let statusBarIdlePrefixes: [String] = [
        "idle |",
        "ready |",
    ]

    /// Same patterns, pre-encoded as lowercase ASCII UTF-8 bytes for zero-allocation search.
    private static let blockedPatternBytes: [[UInt8]] = blockedPatterns.map { Array($0.lowercased().utf8) }
    private static let workingPatternBytes: [[UInt8]] = workingPatterns.map { Array($0.lowercased().utf8) }

    /// Classifies the last lines of the viewport. Returns `nil` when nothing matches.
    /// `blocked` wins over `working` when both appear. Only the last
    /// `inspectedLineCount` non-empty lines are inspected; matching is case-insensitive.
    ///
    /// Bottom status-bar lines (`working |`, `idle |`, `ready |`, `waiting |`,
    /// `blocked |`) take precedence over older conversation text for working vs.
    /// idle so stale words like "Thinking" in scrolled chat history do not keep
    /// an idle agent stuck in `.working`.
    static func classify(lines: [String]) -> AgentState? {
        var nonEmptySeen = 0
        var sawWorking = false
        var sawStatusBarWorking = false
        var sawStatusBarIdle = false

        // Scan in reverse so we only inspect up to `inspectedLineCount` non-empty
        // lines and can return `.blocked` immediately without scanning earlier lines.
        for index in stride(from: lines.count - 1, through: 0, by: -1) {
            let line = lines[index]
            guard hasNonWhitespace(line) else { continue }
            nonEmptySeen += 1

            if nonEmptySeen <= statusBarLineCount, let footerState = classifyStatusBarLine(line) {
                switch footerState {
                case .blocked:
                    return .blocked
                case .working:
                    sawStatusBarWorking = true
                case .idle:
                    sawStatusBarIdle = true
                case .done, .error:
                    break
                }
            }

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
        if sawStatusBarWorking {
            return .working
        }
        if sawStatusBarIdle {
            return nil
        }
        return sawWorking ? .working : nil
    }

    /// Inspects a bottom footer status-bar line such as Antigravity CLI's
    /// `working | Gemini 4 Neon (High) | auto | ...` after stripping leading
    /// whitespace and TUI border/spinner glyphs.
    private static func classifyStatusBarLine(_ line: String) -> AgentState? {
        let stripped = line.drop(while: isLeadingStatusBarChrome)
        guard !stripped.isEmpty else { return nil }
        // Only inspect the leading status token (max 16 chars) to keep this cheap.
        let prefix = String(stripped.prefix(16)).lowercased()
        if statusBarBlockedPrefixes.contains(where: { prefix.hasPrefix($0) }) {
            return .blocked
        }
        if statusBarWorkingPrefixes.contains(where: { prefix.hasPrefix($0) }) {
            return .working
        }
        if statusBarIdlePrefixes.contains(where: { prefix.hasPrefix($0) }) {
            return .idle
        }
        return nil
    }

    private static func isLeadingStatusBarChrome(_ ch: Character) -> Bool {
        if ch.isWhitespace { return true }
        switch ch {
        case "╭", "┌", "│", "├", "╰", "└", "┃", "▏", "▎", "▍", "▌", "║", "╠", "╔", "╚", "┏", "┗", "┣",
             "|", "•", "·", "❯", "›", "▸", "⠋", "⠙", "⠹", "⠸", "⠼", "⠴", "⠦", "⠧", "⠇", "⠏":
            return true
        default:
            return false
        }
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
