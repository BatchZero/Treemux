import CodeEditLanguages
import SwiftTreeSitter
import SwiftUI
import XCTest
@testable import Treemux

final class TreeSitterCodeHighlighterTests: XCTestCase {
    func test_unknownLanguageReturnsPlainAttributedString() {
        let h = TreeSitterCodeHighlighter(captureColors: [:])
        let out = h.attributed(code: "hello world", languageName: "no-such-lang")
        XCTAssertEqual(String(out.characters), "hello world")
    }

    func test_nilLanguageReturnsPlainAttributedString() {
        let h = TreeSitterCodeHighlighter(captureColors: [:])
        let out = h.attributed(code: "x = 1", languageName: nil)
        XCTAssertEqual(String(out.characters), "x = 1")
    }

    func test_languageNamedMapsAliases() {
        XCTAssertEqual(TreeSitterCodeHighlighter.language(named: "swift")?.tsName, "swift")
        XCTAssertEqual(TreeSitterCodeHighlighter.language(named: "py")?.tsName, "python")
        XCTAssertEqual(TreeSitterCodeHighlighter.language(named: "js")?.tsName, "javascript")
        XCTAssertNil(TreeSitterCodeHighlighter.language(named: "no-such-lang"))
    }

    func test_swiftCodeProducesAtLeastOneColoredRun() {
        // Provide a minimal capture-color table so keyword tokens are colored.
        // (Empty captureColors means no colors are applied — this verifies the
        // highlighting pipeline actually works when colors are injected.)
        let captureColors: [String: Color] = ["keyword": .purple, "function": .blue]
        let h = TreeSitterCodeHighlighter(captureColors: captureColors)
        let out = h.attributed(code: "func main() {}", languageName: "swift")
        // The full text is preserved...
        XCTAssertEqual(String(out.characters), "func main() {}")
        // ...and at least one run carries a non-nil foreground color (the `func` keyword).
        let hasColoredRun = out.runs.contains { $0.foregroundColor != nil }
        XCTAssertTrue(hasColoredRun, "expected at least one highlighted run for Swift code")
    }
}

/// The highlighter memoizes: an unchanged code block is served from memory and
/// a compiled query is shared by every instance.
final class TreeSitterCodeHighlighterMemoTests: XCTestCase {
    private let table = CodeHighlightTheme.table(
        ansi: Array(repeating: "#FF8000", count: 16),
        ui: ThemeUIColors(
            window: "#111111", sidebar: "#121212", raised: "#191919", pane: "#131313",
            hairline: "#181818", borderStrong: "#1A1A1A",
            control: "#FFFFFF08", hover: "#FFFFFF0D", selected: "#FFFFFF14", pressed: "#FFFFFF1F",
            textPrimary: "#AAAAAA", textSecondary: "#BBBBBB", textMuted: "#CCCCCC",
            accent: "#AA0000", accentSolid: "#AA0002", onAccent: "#FFFFFF",
            accentContainer: "#1B1B1B", onAccentContainer: "#AA0003", focusRing: "#AA0004",
            success: "#00AA00", successContainer: "#1C1C1C",
            warning: "#AAAA00", warningContainer: "#1D1D1D",
            danger: "#AA0000", dangerContainer: "#1E1E1E"))

    func test_identicalRequestsAreHighlightedOnce() {
        let highlighter = TreeSitterCodeHighlighter(captureColors: table)
        let code = "func main() { print(\"hello\") }\n"
        let before = TreeSitterCodeHighlighter.debugAttributedCallCount

        let first = highlighter.attributed(code: code, languageName: "swift")
        for _ in 0..<50 {
            XCTAssertEqual(highlighter.attributed(code: code, languageName: "swift"), first)
        }
        XCTAssertEqual(TreeSitterCodeHighlighter.debugAttributedCallCount - before, 1)

        // A different block, or the same text under another language, is new work.
        _ = highlighter.attributed(code: code + "// more\n", languageName: "swift")
        XCTAssertEqual(TreeSitterCodeHighlighter.debugAttributedCallCount - before, 2)
        _ = highlighter.attributed(code: code, languageName: "javascript")
        XCTAssertEqual(TreeSitterCodeHighlighter.debugAttributedCallCount - before, 3)
    }

    func test_compiledQueriesAreSharedAcrossInstances() {
        let code = "let value = 1 + 2\n"
        // Warm the shared cache; whichever instance compiles first is irrelevant.
        _ = TreeSitterCodeHighlighter(captureColors: table).attributed(code: code, languageName: "swift")
        let compiles = TreeSitterCodeHighlighter.debugQueryCompileCount

        for _ in 0..<5 {
            let instance = TreeSitterCodeHighlighter(captureColors: table)
            let result = instance.attributed(code: code, languageName: "swift")
            XCTAssertTrue(result.runs.contains { $0.foregroundColor != nil })
        }
        XCTAssertEqual(TreeSitterCodeHighlighter.debugQueryCompileCount, compiles)
    }

    // MARK: - Equivalence with the previous per-highlight implementation

    /// The implementation this one replaced: it resolved each highlight's range
    /// by walking the string and the attributed string from their starts, every
    /// time. Kept here as the oracle for the single-pass rewrite.
    private func referenceAttributed(_ code: String, languageName: String?) -> AttributedString {
        var plain = AttributedString(code)
        guard let codeLanguage = TreeSitterCodeHighlighter.language(named: languageName),
              let tsLanguage = codeLanguage.language,
              let url = codeLanguage.queryURL,
              let data = try? Data(contentsOf: url),
              let query = try? Query(language: tsLanguage, data: data) else {
            return plain
        }
        let parser = Parser()
        try? parser.setLanguage(tsLanguage)
        guard let tree = parser.parse(code) else { return plain }
        let highlights = query.execute(in: tree).resolve(with: .init(string: code)).highlights()

        let nsString = code as NSString
        for named in highlights {
            guard let color = CodeHighlightTheme.color(forCapture: named.name, in: table) else { continue }
            let nsRange = named.range
            guard nsRange.location != NSNotFound,
                  nsRange.location + nsRange.length <= nsString.length,
                  let swiftRange = Range(nsRange, in: code) else { continue }
            let lower = code.distance(from: code.startIndex, to: swiftRange.lowerBound)
            let upper = code.distance(from: code.startIndex, to: swiftRange.upperBound)
            let start = plain.index(plain.startIndex, offsetByCharacters: lower)
            let end = plain.index(plain.startIndex, offsetByCharacters: upper)
            plain[start..<end].foregroundColor = color
        }
        return plain
    }

    func test_singlePassRangeResolutionMatchesReferenceOutput() {
        let highlighter = TreeSitterCodeHighlighter(captureColors: table)
        let samples: [(String?, String)] = [
            ("swift", "func main() {\n    let total = items.reduce(0, +)\n    print(\"total: \\(total)\")\n}\n"),
            // Emoji and combining marks inside highlighted tokens: the UTF-16
            // offsets tree-sitter reports no longer line up with characters.
            ("swift", "let greeting = \"héllo 👩‍💻 café \\u{1F469}\\u{200D}\\u{1F4BB}\" // résumé 🎉\nlet e\\u{301} = \"e\\u{301}\"\n"),
            ("python", "def greet(name: str) -> str:\n    return f\"hi {name}\"  # résumé 😀\n"),
            ("javascript", "const add = (a, b) => a + b; // ➕\nconsole.log(`sum: ${add(1, 2)} 😀`);\n"),
            ("no-such-lang", "plain text 😀"),
            (nil, "let x = \"😀\""),
            ("swift", ""),
        ]
        for (language, code) in samples {
            let result = highlighter.attributed(code: code, languageName: language)
            XCTAssertEqual(
                result, referenceAttributed(code, languageName: language),
                "output must be byte-for-byte identical for language \(String(describing: language))")
            XCTAssertEqual(String(result.characters), code)
        }
        XCTAssertTrue(highlighter.attributed(
            code: samples[1].1, languageName: "swift").runs.contains { $0.foregroundColor != nil })
    }
}
