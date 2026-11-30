import SwiftUI
import MarkdownUI

/// Bridges our tree-sitter highlighter into MarkdownUI's code-block rendering.
/// Holds the active theme's capture colors + code font. Keep one value alive
/// for as long as the theme is unchanged: SwiftUI compares the environment
/// value it is stored in, and a new instance re-invalidates every code block.
struct MarkdownCodeSyntaxHighlighter: CodeSyntaxHighlighter, Equatable {
    private let highlighter: TreeSitterCodeHighlighter
    private let font: Font

    /// Two values are equal when they share one highlighter and font. SwiftUI
    /// compares environment values to decide which views to re-evaluate, so
    /// reusing a value keeps every code block from being invalidated.
    static func == (lhs: MarkdownCodeSyntaxHighlighter, rhs: MarkdownCodeSyntaxHighlighter) -> Bool {
        lhs.highlighter === rhs.highlighter && lhs.font == rhs.font
    }

    init(captureColors: [String: Color], font: Font) {
        self.highlighter = TreeSitterCodeHighlighter(captureColors: captureColors)
        self.font = font
    }

    func highlightCode(_ code: String, language: String?) -> Text {
        // Strip a single trailing newline MarkdownUI appends to fenced blocks.
        let trimmed = code.hasSuffix("\n") ? String(code.dropLast()) : code
        let attributed = highlighter.attributed(code: trimmed, languageName: language)
        return Text(attributed).font(font)
    }
}
