//
//  TitleNormalizer.swift
//  Treemux
//

import Foundation

/// Result of classifying a raw OSC 0/2 title.
struct TitleClassification: Equatable, Sendable {
    var tool: AgentTool?
    /// `nil` when the title carries no state information (static titles such as pi's).
    var state: AgentState?

    init(tool: AgentTool? = nil, state: AgentState? = nil) {
        self.tool = tool
        self.state = state
    }
}

/// Parsed tmux `set-titles` string: `session:window:program - "title"`.
struct TmuxTitle: Equatable, Sendable {
    var session: String
    var window: Int
    var program: String
    var title: String
}

/// Turns raw terminal titles (OSC 0/2) into a stable display title and into
/// (tool, state) hints. All rules are plain string matching so the module stays
/// reusable by the daemon. Glyph sets below are literal characters.
enum TitleNormalizer {

    // MARK: - Display title

    /// Strips status decorations to get the stable display title shown in tabs.
    ///
    /// - tmux `set-titles` format `S:W:program - "title"` → inner title without quotes.
    /// - Claude Code / Qwen Code prefix `✳` / `◐` / `◑`.
    /// - Codex braille spinner prefix, `[ ! ] `, `[ . ] ` and leading `│ ` separators.
    /// - Gemini status prefixes (`✦  Working…`, `⏲  Working…`, `✋  Action Required`,
    ///   `◇  Ready`): these *are* the status, so only the remainder is displayed.
    ///
    /// Returns the trimmed result; if everything is stripped the original trimmed
    /// title is returned unchanged.
    static func displayTitle(for raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let base = parseTmuxTitle(trimmed)?.title ?? trimmed
        let stripped = stripStatusDecorations(from: base)
        return stripped.isEmpty ? trimmed : stripped
    }

    /// Parses tmux's `set-titles` format `S:W:program - "title"`. Only succeeds when
    /// `W` is an integer and both the ` - ` separator and the trailing quotes are present.
    static func parseTmuxTitle(_ raw: String) -> TmuxTitle? {
        // Scan UTF-8 bytes directly so non-tmux titles (the 99% common case)
        // bail out without Swift grapheme-cluster iteration.
        let utf8 = raw.utf8
        guard let firstColon = utf8.firstIndex(of: 0x3A) else { return nil } // ':'
        let afterSession = utf8.index(after: firstColon)
        guard let secondColon = utf8[afterSession...].firstIndex(of: 0x3A) else { return nil }
        guard let window = Int(raw[afterSession..<secondColon]) else { return nil }

        let rest = raw[utf8.index(after: secondColon)...]
        guard let separator = rest.range(of: " - ") else { return nil }
        let program = rest[rest.startIndex..<separator.lowerBound].trimmingCharacters(in: .whitespaces)
        guard !program.isEmpty else { return nil }

        let quoted = rest[separator.upperBound...]
        let quotedUTF8 = quoted.utf8
        guard quotedUTF8.count >= 2,
              quotedUTF8.first == 0x22, quotedUTF8.last == 0x22 else { return nil } // '"'
        let innerStart = quotedUTF8.index(after: quotedUTF8.startIndex)
        let innerEnd = quotedUTF8.index(before: quotedUTF8.endIndex)
        let inner = quoted[innerStart..<innerEnd].trimmingCharacters(in: .whitespacesAndNewlines)
        return TmuxTitle(
            session: String(raw[raw.startIndex..<firstColon]),
            window: window,
            program: program,
            title: inner
        )
    }

    /// Classifies a raw OSC 0/2 title into `(tool, state)`.
    ///
    /// Claude Code: `◐`/`◑` → working, `✳` → idle. Qwen Code uses the same glyphs
    /// with a title starting with "Qwen". Codex: braille spinner → working,
    /// `[ ! ]`/`[ . ]` → blocked, otherwise a title containing "Codex" → tool only.
    /// Gemini: `✦`/`⏲` → working, `✋` → blocked, `◇` → idle. Static titles:
    /// `π - …` (pi), `OpenCode` / `OC | ` (opencode), `… - GitHub Copilot`,
    /// `Cursor Agent (` (Cursor Agent). tmux titles are parsed first and the inner
    /// title is classified; if that carries no tool, the `program` field is used.
    static func classify(raw: String) -> TitleClassification {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let tmux = parseTmuxTitle(trimmed) else {
            return classifyPlainTitle(trimmed)
        }
        var classification = classifyPlainTitle(tmux.title)
        if classification.tool == nil {
            // Inside tmux the foreground process is the tmux client, so the
            // program name embedded in the title is the only process identity.
            classification.tool = ProgramCatalog.identify(processName: tmux.program,
                                                          arguments: [],
                                                          environment: [:])
        }
        return classification
    }

    // MARK: - Internals

    private static let claudeStatusGlyphs: Set<Character> = ["✳", "◐", "◑"]
    private static let codexSpinnerGlyphs: Set<Character> = [
        "⠋", "⠙", "⠹", "⠸", "⠼", "⠴", "⠦", "⠧", "⠇", "⠏",
    ]
    private static let geminiStatusGlyphs: Set<Character> = ["✦", "⏲", "✋", "◇"]
    private static let geminiStatusWords: [String] = ["Working…", "Working...", "Action Required", "Ready"]
    private static let codexBlockingPrefixes: [String] = ["[ ! ]", "[ . ]"]

    /// Removes leading status decorations. Each rule is applied repeatedly until
    /// none matches, so `⠋ │ thread` and `[ ! ] Action Required │ thread` both work.
    static func stripStatusDecorations(from title: String) -> String {
        var result = Substring(title)
        var changed = true
        while changed, let first = result.first {
            changed = false
            if claudeStatusGlyphs.contains(first) {
                result = dropLeadingSpaces(result.dropFirst())
                changed = true
            } else if codexSpinnerGlyphs.contains(first) {
                result = dropLeadingSpaces(result.dropFirst())
                changed = true
            } else if codexBlockingPrefixes.contains(where: { result.hasPrefix($0) }) {
                result = dropLeadingSpaces(result.dropFirst(5))
                changed = true
            } else if result.hasPrefix("│ ") {
                result = result.dropFirst(2)
                changed = true
            } else if geminiStatusGlyphs.contains(first) {
                result = dropLeadingSpaces(result.dropFirst())
                // `✦  Working… (ctx)` → the status word is part of the decoration,
                // `✦  <thought> (ctx)` (ui.showStatusInTitle) keeps the thought.
                if let word = geminiStatusWords.first(where: { result.hasPrefix($0) }) {
                    result = result.dropFirst(word.count)
                }
                changed = true
            }
        }
        return result.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func dropLeadingSpaces(_ text: Substring) -> Substring {
        text.drop(while: { $0 == " " || $0 == "\u{00A0}" })
    }

    private static func classifyPlainTitle(_ title: String) -> TitleClassification {
        guard let first = title.first else { return TitleClassification() }

        // Claude Code / Qwen Code share the glyph prefix; Qwen titles start with "Qwen".
        if claudeStatusGlyphs.contains(first) {
            let rest = title.dropFirst().trimmingCharacters(in: .whitespaces)
            let tool: AgentTool = rest.hasPrefix("Qwen") ? .qwenCode : .claudeCode
            return TitleClassification(tool: tool, state: first == "✳" ? .idle : .working)
        }

        // Codex: spinner while working, bracketed markers while waiting for approval.
        if codexSpinnerGlyphs.contains(first) {
            return TitleClassification(tool: .codex, state: .working)
        }
        if codexBlockingPrefixes.contains(where: { title.hasPrefix($0) }) {
            return TitleClassification(tool: .codex, state: .blocked)
        }

        // Gemini CLI dynamic title.
        if geminiStatusGlyphs.contains(first) {
            let state: AgentState
            switch first {
            case "✋": state = .blocked
            case "◇": state = .idle
            default: state = .working
            }
            return TitleClassification(tool: .gemini, state: state)
        }

        // Static titles.
        if title == "Antigravity"
            || title.hasPrefix("Antigravity ")
            || title.contains("Antigravity CLI")
            || title == "agy"
            || title.hasPrefix("agy ") {
            return TitleClassification(tool: .antigravity, state: nil)
        }
        if title.hasPrefix("π - ") {
            return TitleClassification(tool: .pi, state: nil)
        }
        if title.hasPrefix("OpenCode") || title.hasPrefix("OC | ") {
            return TitleClassification(tool: .opencode, state: nil)
        }
        if title.hasSuffix(" - GitHub Copilot") {
            return TitleClassification(tool: .copilot, state: nil)
        }
        if title.hasPrefix("Cursor Agent (") {
            return TitleClassification(tool: .cursorAgent, state: nil)
        }
        if title.contains("Codex") {
            return TitleClassification(tool: .codex, state: nil)
        }

        return TitleClassification()
    }
}
