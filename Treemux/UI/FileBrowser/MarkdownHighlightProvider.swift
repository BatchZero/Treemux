//
//  MarkdownHighlightProvider.swift
//  Treemux
//

import AppKit
import CodeEditLanguages
import CodeEditSourceEditor
import CodeEditTextView

/// Custom source highlighter for Markdown. The pinned source editor drops the
/// grammar's `text.*` captures, so this provider maps the scanner's elements to
/// supported capture slots styled by the Markdown-specific editor theme.
final class MarkdownHighlightProvider: HighlightProviding {
    /// Cached sorted tokens from the latest scan so repeated viewport queries
    /// during scrolling resolve in O(log T + K) without bridging `textView.string`
    /// or comparing full document text on every frame.
    private var hasCachedTokens = false
    private var cachedTextViewID: ObjectIdentifier?
    private var cachedUTF16Length: Int = -1
    private var cachedTokens: [MarkdownHighlightScanner.Token] = []
    private var cachedTokenMaxEndPrefix: [Int] = []

    static func captureName(for element: MarkdownElement) -> CaptureName {
        switch element {
        case .heading: return .keyword
        case .strong: return .type
        case .emphasis: return .comment
        case .code: return .string
        case .link: return .variable
        case .listMarker: return .number
        case .blockquote: return .typeAlternate
        }
    }

    func setUp(textView: TextView, codeLanguage: CodeLanguage) {
        invalidateCache()
    }

    func willApplyEdit(textView: TextView, range: NSRange) { }

    func applyEdit(
        textView: TextView,
        range: NSRange,
        delta: Int,
        completion: @escaping @MainActor (Result<IndexSet, Error>) -> Void
    ) {
        invalidateCache()
        // Fence edits can change the meaning of every later line, so invalidate
        // from the edit point through the current end of the document.
        let length = textView.textStorage?.length ?? (textView.string as NSString).length
        let start = min(range.location, length)
        completion(.success(IndexSet(integersIn: start..<length)))
    }

    func queryHighlightsFor(
        textView: TextView,
        range: NSRange,
        completion: @escaping @MainActor (Result<[HighlightRange], Error>) -> Void
    ) {
        let tokens = resolvedTokens(for: textView)
        guard !tokens.isEmpty, range.length > 0 else {
            completion(.success([]))
            return
        }

        let queryStart = range.location
        let queryEnd = NSMaxRange(range)

        // Binary search the first token where `cachedTokenMaxEndPrefix[i] > queryStart`.
        var lo = 0
        var hi = tokens.count
        while lo < hi {
            let mid = lo + (hi - lo) / 2
            if cachedTokenMaxEndPrefix[mid] <= queryStart {
                lo = mid + 1
            } else {
                hi = mid
            }
        }

        var highlights: [HighlightRange] = []
        var i = lo
        while i < tokens.count {
            let token = tokens[i]
            if token.range.location >= queryEnd {
                break
            }
            let intersection = NSIntersectionRange(token.range, range)
            if intersection.length > 0 {
                highlights.append(HighlightRange(range: intersection, capture: Self.captureName(for: token.element)))
            }
            i += 1
        }
        completion(.success(highlights))
    }

    private func invalidateCache() {
        hasCachedTokens = false
        cachedTextViewID = nil
        cachedUTF16Length = -1
        cachedTokens.removeAll(keepingCapacity: true)
        cachedTokenMaxEndPrefix.removeAll(keepingCapacity: true)
    }

    private func resolvedTokens(for textView: TextView) -> [MarkdownHighlightScanner.Token] {
        let viewID = ObjectIdentifier(textView)
        let currentLength = textView.textStorage?.length ?? -1
        if hasCachedTokens,
           cachedTextViewID == viewID,
           currentLength >= 0,
           cachedUTF16Length == currentLength {
            return cachedTokens
        }
        let source = textView.string
        let tokens = MarkdownHighlightScanner.scan(source)
        var maxEnds: [Int] = []
        maxEnds.reserveCapacity(tokens.count)
        var runningMax = 0
        for token in tokens {
            let end = NSMaxRange(token.range)
            if end > runningMax { runningMax = end }
            maxEnds.append(runningMax)
        }
        hasCachedTokens = true
        cachedTextViewID = viewID
        cachedUTF16Length = currentLength >= 0 ? currentLength : (source as NSString).length
        cachedTokens = tokens
        cachedTokenMaxEndPrefix = maxEnds
        return tokens
    }
}
