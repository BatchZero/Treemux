import CodeEditLanguages
import Foundation
import SwiftTreeSitter
import SwiftUI

/// Standalone tree-sitter highlighter: turns a code string + language name into a
/// colored AttributedString, reusing the grammars shipped by CodeEditLanguages.
/// Never throws — any failure yields plain (monospace, uncolored) text.
///
/// Expensive inputs are computed once and reused, because the Markdown preview
/// can ask for the same block again at any time (every scroll-sync frame used to
/// re-render every code block):
/// - compiled queries are shared process-wide per language, so no highlighter
///   instance re-reads and re-compiles the `.scm` files;
/// - finished results are memoized per (language, code), so an unchanged block
///   is a dictionary lookup even when SwiftUI re-evaluates its view.
///
/// Not thread-safe: instances are created and used on the main thread, from
/// SwiftUI view bodies. Only the shared query cache needs its own lock.
final class TreeSitterCodeHighlighter {

    /// Maps a markdown code-fence info string to a CodeLanguage, handling common aliases.
    static func language(named name: String?) -> CodeLanguage? {
        guard let raw = name?.lowercased(), !raw.isEmpty else { return nil }
        let alias: [String: String] = [
            "py": "python", "js": "javascript", "ts": "typescript",
            "rs": "rust", "sh": "bash", "shell": "bash", "yml": "yaml",
            "objc": "objc", "c++": "cpp", "cs": "c-sharp", "rb": "ruby"
        ]
        let resolved = alias[raw] ?? raw
        return CodeLanguage.allLanguages.first {
            $0.tsName.lowercased() == resolved || $0.extensions.contains(resolved)
        }
    }

    /// Capture → color table built from the active theme (injected at construction).
    private let captureColors: [String: Color]

    init(captureColors: [String: Color]) {
        self.captureColors = captureColors
    }

    #if DEBUG
    /// Test seams: count real tree-sitter highlight passes (result-cache
    /// misses) and query compilations, so tests can assert that re-renders and
    /// new highlighter instances reuse what is already computed.
    nonisolated(unsafe) private(set) static var debugAttributedCallCount = 0
    nonisolated(unsafe) private(set) static var debugQueryCompileCount = 0
    #endif

    // MARK: - Result memo

    private struct CacheKey: Hashable {
        /// The fence info exactly as given, so equal inputs hit the same entry.
        let language: String?
        let code: String
    }

    /// Highlighted output per (language, code). Only the code blocks of the
    /// documents currently rendered are ever requested twice, so the memo is
    /// emptied once it exceeds either bound instead of tracking an LRU order.
    private var results: [CacheKey: AttributedString] = [:]
    private var cachedCharacterCount = 0
    private static let resultEntryLimit = 512
    private static let resultCharacterLimit = 2_000_000

    /// Resolved colors per capture name. Tree-sitter reports the same handful
    /// of names thousands of times per block; the longest-prefix match runs
    /// once per distinct name instead of once per highlight.
    private var colorByCapture: [String: Color?] = [:]

    func attributed(code: String, languageName: String?) -> AttributedString {
        let key = CacheKey(language: languageName, code: code)
        if let cached = results[key] {
            return cached
        }
        let result = highlight(code: code, languageName: languageName)
        memoize(result, for: key)
        return result
    }

    private func memoize(_ result: AttributedString, for key: CacheKey) {
        if results[key] != nil { return }
        if results.count >= Self.resultEntryLimit || cachedCharacterCount >= Self.resultCharacterLimit {
            results.removeAll(keepingCapacity: true)
            cachedCharacterCount = 0
        }
        results[key] = result
        cachedCharacterCount += key.code.count
    }

    private func color(forCapture name: String) -> Color? {
        if let cached = colorByCapture[name] {
            return cached
        }
        let color = CodeHighlightTheme.color(forCapture: name, in: captureColors)
        colorByCapture[name] = color
        return color
    }

    // MARK: - Highlighting

    private func highlight(code: String, languageName: String?) -> AttributedString {
        #if DEBUG
        Self.debugAttributedCallCount += 1
        #endif
        var attributed = AttributedString(code)
        guard let codeLanguage = Self.language(named: languageName),
              let tsLanguage = codeLanguage.language,
              let query = Self.sharedQuery(for: codeLanguage, tsLanguage: tsLanguage) else {
            return attributed
        }

        let parser = Parser()
        do {
            try parser.setLanguage(tsLanguage)
        } catch {
            return attributed
        }
        guard let tree = parser.parse(code) else { return attributed }

        let cursor = query.execute(in: tree)
        let highlights = cursor.resolve(with: .init(string: code)).highlights()

        // Tree-sitter reports UTF-16 offsets. Keep the highlights we can paint in
        // their original order (a later highlight wins where ranges overlap) and
        // note every offset that has to land on a grapheme boundary.
        let utf16Length = (code as NSString).length
        var paints: [(NSRange, Color)] = []
        var boundaryOffsets: [Int] = []
        for named in highlights {
            let range = named.range
            guard let color = color(forCapture: named.name),
                  range.location != NSNotFound,
                  range.location >= 0,
                  range.location <= utf16Length,
                  range.length >= 0,
                  range.location + range.length <= utf16Length else {
                continue
            }
            paints.append((range, color))
            boundaryOffsets.append(range.location)
            boundaryOffsets.append(range.location + range.length)
        }
        guard !paints.isEmpty else { return attributed }

        let boundaries = Self.graphemeBoundaries(at: boundaryOffsets, in: code, attributed: attributed)
        for (range, color) in paints {
            // A range that starts or ends inside a grapheme cluster is skipped,
            // exactly as `Range(_, in:)` returned nil for it before.
            guard let start = boundaries[range.location],
                  let end = boundaries[range.location + range.length] else {
                continue
            }
            attributed[start..<end].foregroundColor = color
        }
        return attributed
    }

    /// Maps each requested UTF-16 offset that falls on an extended grapheme
    /// cluster boundary to the matching `AttributedString` index; offsets in
    /// the middle of a cluster are left out.
    ///
    /// One walk over the text resolves every offset, so applying `H` highlights
    /// to `L` characters costs O(L + H) instead of the O(H × L) of walking the
    /// string once per highlight.
    private static func graphemeBoundaries(
        at offsets: [Int],
        in text: String,
        attributed: AttributedString
    ) -> [Int: AttributedString.Index] {
        var wanted = Set(offsets)
        var boundaries: [Int: AttributedString.Index] = [:]
        boundaries.reserveCapacity(wanted.count)

        var offset = 0
        var textIndex = text.startIndex
        var attributedIndex = attributed.startIndex
        while true {
            if let removed = wanted.remove(offset) {
                boundaries[offset] = attributedIndex
                if wanted.isEmpty { break }
            }
            guard textIndex < text.endIndex else { break }
            let character = text[textIndex]
            offset += character.asciiValue == nil ? character.utf16.count : 1
            textIndex = text.index(after: textIndex)
            attributedIndex = attributed.index(afterCharacter: attributedIndex)
        }
        return boundaries
    }

    // MARK: - Shared query cache

    /// Compiled queries shared by every highlighter. `Query` construction reads
    /// the `.scm` from disk and compiles it, which must not repeat for each
    /// theme instance or code block. Guarded by a lock because highlighters
    /// may be created from any thread; `Query` itself is only read when executed.
    private static let queryLock = NSLock()
    private static var sharedQueries: [String: Query] = [:]

    private static func sharedQuery(for codeLanguage: CodeLanguage, tsLanguage: Language) -> Query? {
        queryLock.lock()
        defer { queryLock.unlock() }
        if let cached = sharedQueries[codeLanguage.tsName] {
            return cached
        }
        guard let url = codeLanguage.queryURL,
              let data = try? Data(contentsOf: url),
              let query = try? Query(language: tsLanguage, data: data) else {
            return nil
        }
        #if DEBUG
        debugQueryCompileCount += 1
        #endif
        sharedQueries[codeLanguage.tsName] = query
        return query
    }
}
