//
//  MarkdownDocumentPreprocessor.swift
//  Treemux

import Foundation

struct MarkdownFrontmatterEntry: Equatable, Identifiable {
    var id: String { "\(key):\(value)" }
    let key: String
    let value: String
}

enum MarkdownAlertKind: String, Equatable, CaseIterable {
    case note
    case tip
    case important
    case warning
    case caution

    var titleKey: String {
        switch self {
        case .note: return "Note"
        case .tip: return "Tip"
        case .important: return "Important"
        case .warning: return "Warning"
        case .caution: return "Caution"
        }
    }

    var symbolName: String {
        switch self {
        case .note: return "info.circle"
        case .tip: return "lightbulb"
        case .important: return "exclamationmark.bubble"
        case .warning: return "exclamationmark.triangle"
        case .caution: return "exclamationmark.octagon"
        }
    }
}

struct ProcessedMarkdownDocument: Equatable {
    let frontmatter: [MarkdownFrontmatterEntry]
    let markdown: String

    var hasFrontmatter: Bool { !frontmatter.isEmpty }
}

/// Pure preprocessor run before handing Markdown source to `MarkdownUI`:
/// - Extracts leading YAML frontmatter (`--- ... ---`) into structured entries
///   while replacing its lines with blank lines so source line numbers stay
///   1:1 aligned for Split-mode scroll synchronization.
/// - Converts display-math `$$ ... $$` blocks (outside fenced code blocks) into
///   fenced ```` ```math ```` blocks so the theme's code-block hook renders them
///   via the offline KaTeX block renderer.
/// - Parses GitHub-style blockquote alerts (`> [!NOTE]`, `> [!WARNING]`, etc.).
enum MarkdownDocumentPreprocessor {
    private static let maxFrontmatterLines = 120
    private static let alertHeaderRegex = try! NSRegularExpression(
        pattern: #"^\[!(NOTE|TIP|IMPORTANT|WARNING|CAUTION)\](?:\s+(.*))?$"#,
        options: [.caseInsensitive]
    )

    static func process(_ source: String) -> ProcessedMarkdownDocument {
        // Normalize CRLF/CR to LF for deterministic line processing.
        let normalized = source
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
        var lines = normalized.components(separatedBy: "\n")

        let frontmatter = extractFrontmatter(from: &lines)
        rewriteDisplayMathBlocks(in: &lines)

        return ProcessedMarkdownDocument(
            frontmatter: frontmatter,
            markdown: lines.joined(separator: "\n")
        )
    }

    // MARK: - YAML Frontmatter

    private static func extractFrontmatter(from lines: inout [String]) -> [MarkdownFrontmatterEntry] {
        guard !lines.isEmpty else { return [] }
        var firstLine = lines[0]
        if firstLine.hasPrefix("\u{FEFF}") {
            firstLine.removeFirst()
        }
        guard firstLine.trimmingCharacters(in: .whitespaces) == "---" else {
            return []
        }

        let searchLimit = min(lines.count, maxFrontmatterLines)
        var closingIndex: Int?
        for i in 1..<searchLimit {
            let trimmed = lines[i].trimmingCharacters(in: .whitespaces)
            if trimmed == "---" || trimmed == "..." {
                closingIndex = i
                break
            }
        }
        guard let endIndex = closingIndex, endIndex > 1 else { return [] }

        // Require at least one plausible `key: ...` YAML entry so a bare thematic
        // break followed by prose and another `---` is never misclassified.
        var entries: [MarkdownFrontmatterEntry] = []
        var sawKey = false
        for i in 1..<endIndex {
            let line = lines[i]
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty || trimmed.hasPrefix("#") { continue }
            // Indented list/continuation items attach to the previous key.
            if line.hasPrefix(" ") || line.hasPrefix("\t") {
                if var last = entries.popLast() {
                    let appended = trimmed.hasPrefix("- ") ? String(trimmed.dropFirst(2)) : trimmed
                    let joined = last.value.isEmpty ? appended : "\(last.value), \(appended)"
                    last = MarkdownFrontmatterEntry(key: last.key, value: joined)
                    entries.append(last)
                }
                continue
            }
            guard let colonIndex = line.firstIndex(of: ":") else {
                // Non-YAML prose line inside delimiters -> abort extraction.
                return []
            }
            let key = String(line[..<colonIndex]).trimmingCharacters(in: .whitespaces)
            guard !key.isEmpty,
                  key.allSatisfy({ $0.isLetter || $0.isNumber || $0 == "_" || $0 == "-" || $0 == "." }) else {
                return []
            }
            var value = String(line[line.index(after: colonIndex)...]).trimmingCharacters(in: .whitespaces)
            if (value.hasPrefix("\"") && value.hasSuffix("\"") && value.count >= 2)
                || (value.hasPrefix("'") && value.hasSuffix("'") && value.count >= 2) {
                value = String(value.dropFirst().dropLast())
            }
            entries.append(MarkdownFrontmatterEntry(key: key, value: value))
            sawKey = true
        }
        guard sawKey else { return [] }

        // Replace frontmatter lines with blank lines to preserve 1-based source line numbers.
        for i in 0...endIndex {
            lines[i] = ""
        }
        return entries
    }

    // MARK: - Display math ($$ ... $$)

    private static func rewriteDisplayMathBlocks(in lines: inout [String]) {
        var activeFenceChar: Character?
        var activeFenceLength = 0
        var inMathBlock = false
        var mathFencePrefix = ""
        // Once a forward scan proves no remaining `$$` delimiter exists, skip
        // future lookaheads so documents with unclosed `$$` stay strictly O(L).
        var noMoreClosingMath = false

        var i = 0
        while i < lines.count {
            let line = lines[i]
            let trimmed = line.trimmingCharacters(in: .whitespaces)

            // Track outer fenced code blocks so `$$` inside code samples stays untouched.
            if !inMathBlock {
                if let fenceChar = activeFenceChar {
                    if isClosingFence(trimmed, char: fenceChar, minLength: activeFenceLength) {
                        activeFenceChar = nil
                        activeFenceLength = 0
                    }
                    i += 1
                    continue
                }
                if let (char, len) = openingFence(trimmed) {
                    activeFenceChar = char
                    activeFenceLength = len
                    i += 1
                    continue
                }
            }

            // Single-line display math: `$$ expression $$`
            if !inMathBlock,
               trimmed.hasPrefix("$$"),
               trimmed.hasSuffix("$$"),
               trimmed.count > 4 {
                let inner = trimmed.dropFirst(2).dropLast(2).trimmingCharacters(in: .whitespaces)
                if !inner.isEmpty {
                    let indent = leadingWhitespace(of: line)
                    // Replace single line with a 3-line math fence block.
                    lines.replaceSubrange(i...i, with: [
                        "\(indent)```math",
                        "\(indent)\(inner)",
                        "\(indent)```"
                    ])
                    i += 3
                    continue
                }
            }

            // Multi-line display math delimiter: `$$` on its own line.
            if trimmed == "$$" {
                let indent = leadingWhitespace(of: line)
                if !inMathBlock {
                    // Only open if a matching closing `$$` exists later in the document.
                    if !noMoreClosingMath {
                        if hasClosingMathDelimiter(in: lines, startingAt: i + 1) {
                            inMathBlock = true
                            mathFencePrefix = indent
                            lines[i] = "\(indent)```math"
                        } else {
                            noMoreClosingMath = true
                        }
                    }
                } else {
                    inMathBlock = false
                    lines[i] = "\(mathFencePrefix)```"
                }
            }

            i += 1
        }
    }

    private static func hasClosingMathDelimiter(in lines: [String], startingAt start: Int) -> Bool {
        guard start < lines.count else { return false }
        for j in start..<lines.count {
            if lines[j].trimmingCharacters(in: .whitespaces) == "$$" {
                return true
            }
        }
        return false
    }

    private static func openingFence(_ trimmed: String) -> (Character, Int)? {
        guard let first = trimmed.first, first == "`" || first == "~" else { return nil }
        let count = trimmed.prefix(while: { $0 == first }).count
        guard count >= 3 else { return nil }
        // Backtick info strings cannot contain backticks per CommonMark.
        if first == "`", trimmed.dropFirst(count).contains("`") {
            return nil
        }
        return (first, count)
    }

    private static func isClosingFence(_ trimmed: String, char: Character, minLength: Int) -> Bool {
        let count = trimmed.prefix(while: { $0 == char }).count
        guard count >= minLength else { return false }
        return trimmed.dropFirst(count).trimmingCharacters(in: .whitespaces).isEmpty
    }

    private static func leadingWhitespace(of line: String) -> String {
        String(line.prefix(while: { $0 == " " || $0 == "\t" }))
    }

    // MARK: - GitHub Alerts

    /// Detects whether a blockquote's rendered markdown begins with a GitHub alert
    /// marker (`[!NOTE]`, `[!TIP]`, `[!IMPORTANT]`, `[!WARNING]`, `[!CAUTION]`).
    /// Returns the alert kind and the body markdown with the marker stripped.
    static func parseGitHubAlert(fromBlockquoteMarkdown markdown: String) -> (kind: MarkdownAlertKind, bodyMarkdown: String)? {
        let rawLines = markdown
            .replacingOccurrences(of: "\r\n", with: "\n")
            .components(separatedBy: "\n")

        // Strip leading `> ` quote prefixes produced by `MarkdownContent.renderMarkdown()`.
        let unquoted = rawLines.map { line -> String in
            let trimmedLeft = line.drop(while: { $0 == " " })
            if trimmedLeft.hasPrefix("> ") {
                return String(trimmedLeft.dropFirst(2))
            } else if trimmedLeft.hasPrefix(">") {
                return String(trimmedLeft.dropFirst(1))
            }
            return line
        }

        guard let firstNonEmptyIdx = unquoted.firstIndex(where: { !$0.trimmingCharacters(in: .whitespaces).isEmpty }) else {
            return nil
        }
        let firstLine = unquoted[firstNonEmptyIdx].trimmingCharacters(in: .whitespaces)
        // MarkdownUI's `renderMarkdown()` may escape `[` as `\[` or keep `[!NOTE]`.
        let normalizedFirst = firstLine
            .replacingOccurrences(of: "\\[", with: "[")
            .replacingOccurrences(of: "\\]", with: "]")

        guard let match = alertHeaderRegex.firstMatch(
                in: normalizedFirst,
                range: NSRange(normalizedFirst.startIndex..., in: normalizedFirst)
              ),
              let kindRange = Range(match.range(at: 1), in: normalizedFirst),
              let kind = MarkdownAlertKind(rawValue: normalizedFirst[kindRange].lowercased()) else {
            return nil
        }

        var bodyLines: [String] = []
        if let trailingRange = Range(match.range(at: 2), in: normalizedFirst) {
            let trailing = String(normalizedFirst[trailingRange]).trimmingCharacters(in: .whitespaces)
            if !trailing.isEmpty {
                bodyLines.append(trailing)
            }
        }
        if firstNonEmptyIdx + 1 < unquoted.count {
            bodyLines.append(contentsOf: unquoted[(firstNonEmptyIdx + 1)...])
        }
        let body = bodyLines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        return (kind, body)
    }
}
