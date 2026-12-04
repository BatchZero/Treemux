//
//  MarkdownHighlightScanner.swift
//  Treemux
//

import Foundation

/// A markdown source element kind used to drive source-editor highlighting.
enum MarkdownElement: Equatable {
    case heading
    case strong
    case emphasis
    case code
    case link
    case listMarker
    case blockquote
}

/// A pragmatic Markdown source scanner. It intentionally recognizes the
/// presentation-oriented subset needed by the editor rather than attempting
/// to implement the complete CommonMark grammar.
enum MarkdownHighlightScanner {
    struct Token: Equatable {
        let range: NSRange
        let element: MarkdownElement
    }

    private struct Line {
        let range: NSRange
        let text: String
    }

    // swiftlint:disable force_try
    private static let inlineCode = try! NSRegularExpression(pattern: "`[^`\\n]+`")
    private static let link = try! NSRegularExpression(
        pattern: "\\[[^\\]\\n]*\\]\\([^)\\n]*\\)|<https?://[^>\\s]+>"
    )
    private static let strong = try! NSRegularExpression(pattern: "(\\*\\*|__)(?=\\S).+?(?<=\\S)\\1")
    private static let emphasis = try! NSRegularExpression(
        pattern: "(?<![*\\w])\\*(?!\\*)(?=\\S).+?(?<=\\S)\\*(?!\\*)|(?<![_\\w])_(?!_)(?=\\S).+?(?<=\\S)_(?!_)"
    )
    // swiftlint:enable force_try

    static func scan(_ text: String) -> [Token] {
        guard !text.isEmpty else { return [] }
        let lines = lines(in: text)
        var tokens: [Token] = []
        tokens.reserveCapacity(lines.count)
        var fenceMarker: UInt8?
        var index = 0

        while index < lines.count {
            let line = lines[index]

            if let marker = fenceMarker {
                tokens.append(Token(range: line.range, element: .code))
                if isFence(line.text, marker: marker) {
                    fenceMarker = nil
                }
                index += 1
                continue
            }

            if let marker = openingFenceMarker(in: line.text) {
                tokens.append(Token(range: line.range, element: .code))
                fenceMarker = marker
                index += 1
                continue
            }

            if index + 1 < lines.count,
               !isBlankASCIIOrWhitespace(line.text),
               isSetextUnderline(lines[index + 1].text) {
                tokens.append(Token(range: line.range, element: .heading))
                tokens.append(Token(range: lines[index + 1].range, element: .heading))
                index += 2
                continue
            }

            if isATXHeading(line.text) {
                tokens.append(Token(range: line.range, element: .heading))
                index += 1
                continue
            }

            appendPrefixTokens(for: line, into: &tokens)
            appendInlineTokens(for: line, into: &tokens)
            index += 1
        }

        // Tokens are emitted per line in ascending line order; only sort when
        // out-of-order inline tokens exist (inline code vs links/emphasis).
        return tokens.sorted {
            if $0.range.location == $1.range.location {
                return $0.range.length < $1.range.length
            }
            return $0.range.location < $1.range.location
        }
    }

    /// Splits `text` into lines with O(N) UTF-16 `NSRange` calculation via
    /// `NSString.getLineStart` (avoids Swift's O(N^2) `NSRange(_:in:)` UTF-8 scan
    /// on non-ASCII documents).
    private static func lines(in text: String) -> [Line] {
        guard !text.isEmpty else { return [] }
        let nsText = text as NSString
        let totalLength = nsText.length
        var result: [Line] = []
        result.reserveCapacity(max(16, totalLength / 48))

        var cursor = 0
        while cursor < totalLength {
            var lineStart = 0
            var lineEnd = 0
            var contentsEnd = 0
            nsText.getLineStart(
                &lineStart,
                end: &lineEnd,
                contentsEnd: &contentsEnd,
                for: NSRange(location: cursor, length: 0)
            )
            let contentRange = NSRange(location: lineStart, length: contentsEnd - lineStart)
            result.append(Line(range: contentRange, text: nsText.substring(with: contentRange)))
            cursor = lineEnd > cursor ? lineEnd : cursor + 1
        }
        return result
    }

    private static func isBlankASCIIOrWhitespace(_ text: String) -> Bool {
        for byte in text.utf8 {
            if byte != 0x20 && byte != 0x09 {
                return text.trimmingCharacters(in: .whitespaces).isEmpty
            }
        }
        return true
    }

    private static func openingFenceMarker(in line: String) -> UInt8? {
        var iter = line.utf8.makeIterator()
        var first: UInt8?
        while let b = iter.next() {
            if b == 0x20 || b == 0x09 { continue }
            first = b
            break
        }
        guard let marker = first, marker == 0x60 || marker == 0x7E else { return nil } // '`' or '~'
        guard iter.next() == marker, iter.next() == marker else { return nil }
        return marker
    }

    private static func isFence(_ line: String, marker: UInt8) -> Bool {
        var iter = line.utf8.makeIterator()
        var first: UInt8?
        while let b = iter.next() {
            if b == 0x20 || b == 0x09 { continue }
            first = b
            break
        }
        guard first == marker, iter.next() == marker, iter.next() == marker else { return false }
        return true
    }

    /// Equivalent to `^\s{0,3}#{1,6}(?:\s|$).*$`.
    private static func isATXHeading(_ line: String) -> Bool {
        var iter = line.utf8.makeIterator()
        var spaces = 0
        var byte = iter.next()
        while let b = byte, (b == 0x20 || b == 0x09), spaces < 3 {
            spaces += 1
            byte = iter.next()
        }
        var hashes = 0
        while let b = byte, b == 0x23 { // '#'
            hashes += 1
            if hashes > 6 { return false }
            byte = iter.next()
        }
        guard hashes >= 1 else { return false }
        guard let after = byte else { return true }
        return after == 0x20 || after == 0x09 || after == 0x0D || after == 0x0A
    }

    /// Equivalent to `^\s{0,3}(?:=+|-+)\s*$`.
    private static func isSetextUnderline(_ line: String) -> Bool {
        var iter = line.utf8.makeIterator()
        var spaces = 0
        var byte = iter.next()
        while let b = byte, (b == 0x20 || b == 0x09), spaces < 3 {
            spaces += 1
            byte = iter.next()
        }
        guard let marker = byte, marker == 0x3D || marker == 0x2D else { return false } // '=' or '-'
        byte = iter.next()
        while let b = byte, b == marker {
            byte = iter.next()
        }
        while let b = byte {
            guard b == 0x20 || b == 0x09 || b == 0x0D || b == 0x0A else { return false }
            byte = iter.next()
        }
        return true
    }

    private static func appendPrefixTokens(for line: Line, into tokens: inout [Token]) {
        // Check leading 0..3 whitespace + '>' / list marker directly in UTF-8.
        // Because all prefix characters are pure ASCII, UTF-8 byte length == UTF-16 length.
        var leadingSpaces = 0
        let utf8 = line.text.utf8
        var idx = utf8.startIndex
        while idx < utf8.endIndex, leadingSpaces < 3 {
            let b = utf8[idx]
            if b == 0x20 || b == 0x09 {
                leadingSpaces += 1
                utf8.formIndex(after: &idx)
            } else {
                break
            }
        }
        guard idx < utf8.endIndex else { return }
        let first = utf8[idx]

        // Blockquote: ^\s{0,3}>
        if first == 0x3E { // '>'
            tokens.append(Token(
                range: NSRange(location: line.range.location, length: leadingSpaces + 1),
                element: .blockquote
            ))
            return
        }

        // Unordered list: ^\s{0,3}[-*+]\s
        if first == 0x2D || first == 0x2A || first == 0x2B {
            let nextIdx = utf8.index(after: idx)
            if nextIdx < utf8.endIndex {
                let nb = utf8[nextIdx]
                if nb == 0x20 || nb == 0x09 {
                    tokens.append(Token(
                        range: NSRange(location: line.range.location, length: leadingSpaces + 2),
                        element: .listMarker
                    ))
                }
            }
            return
        }

        // Ordered list: ^\s{0,3}\d+[.)]\s
        if first >= 0x30 && first <= 0x39 {
            var digitCount = 0
            var scan = idx
            while scan < utf8.endIndex, utf8[scan] >= 0x30 && utf8[scan] <= 0x39 {
                digitCount += 1
                utf8.formIndex(after: &scan)
            }
            if scan < utf8.endIndex, utf8[scan] == 0x2E || utf8[scan] == 0x29 { // '.' or ')'
                let afterDelim = utf8.index(after: scan)
                if afterDelim < utf8.endIndex {
                    let nb = utf8[afterDelim]
                    if nb == 0x20 || nb == 0x09 {
                        tokens.append(Token(
                            range: NSRange(location: line.range.location, length: leadingSpaces + digitCount + 2),
                            element: .listMarker
                        ))
                    }
                }
            }
        }
    }

    /// Inline code claims its range before links and emphasis so markdown-like
    /// punctuation inside code is never styled as prose markup.
    private static func appendInlineTokens(for line: Line, into tokens: inout [Token]) {
        // Fast pre-scan: skip every inline regex whose trigger byte is absent.
        var hasBacktick = false
        var hasLinkTrigger = false
        var hasStar = false
        var hasUnderscore = false
        for b in line.text.utf8 {
            switch b {
            case 0x60: hasBacktick = true
            case 0x5B, 0x3C: hasLinkTrigger = true
            case 0x2A: hasStar = true
            case 0x5F: hasUnderscore = true
            default: break
            }
        }
        guard hasBacktick || hasLinkTrigger || hasStar || hasUnderscore else { return }

        let fullRange = NSRange(location: 0, length: line.range.length)
        var claimed: [NSRange] = []

        func append(_ expression: NSRegularExpression, element: MarkdownElement) {
            expression.enumerateMatches(in: line.text, range: fullRange) { match, _, _ in
                guard let range = match?.range,
                      !claimed.contains(where: { NSIntersectionRange($0, range).length > 0 }) else {
                    return
                }
                claimed.append(range)
                tokens.append(Token(range: shifted(range, by: line.range.location), element: element))
            }
        }

        if hasBacktick { append(inlineCode, element: .code) }
        if hasLinkTrigger { append(link, element: .link) }
        if hasStar || hasUnderscore {
            append(strong, element: .strong)
            append(emphasis, element: .emphasis)
        }
    }

    private static func shifted(_ range: NSRange, by offset: Int) -> NSRange {
        NSRange(location: range.location + offset, length: range.length)
    }
}
