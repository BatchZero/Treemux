//
//  MarkdownDocumentPreprocessorTests.swift
//  TreemuxTests

import XCTest
@testable import Treemux

final class MarkdownDocumentPreprocessorTests: XCTestCase {
    func test_extractsFrontmatterAndPreservesLineCount() {
        let src = """
        ---
        title: "Design Spec"
        author: Capybara
        tags:
          - swift
          - macos
        ---
        # Heading
        Body line
        """
        let result = MarkdownDocumentPreprocessor.process(src)
        XCTAssertEqual(result.frontmatter, [
            MarkdownFrontmatterEntry(key: "title", value: "Design Spec"),
            MarkdownFrontmatterEntry(key: "author", value: "Capybara"),
            MarkdownFrontmatterEntry(key: "tags", value: "swift, macos")
        ])
        let originalLines = src.components(separatedBy: "\n")
        let processedLines = result.markdown.components(separatedBy: "\n")
        XCTAssertEqual(processedLines.count, originalLines.count, "Line count must stay 1:1 for Split scroll sync")
        XCTAssertEqual(processedLines[7], "# Heading")
    }

    func test_thematicBreakIsNotMisclassifiedAsFrontmatter() {
        let src = """
        ---
        Just plain prose without a colon
        ---
        """
        let result = MarkdownDocumentPreprocessor.process(src)
        XCTAssertTrue(result.frontmatter.isEmpty)
        XCTAssertEqual(result.markdown, src)
    }

    func test_convertsMultilineDisplayMathPreservingLineCount() {
        let src = """
        Intro
        $$
        \\int_0^1 x^2 dx = \\frac{1}{3}
        $$
        Outro
        """
        let result = MarkdownDocumentPreprocessor.process(src)
        let lines = result.markdown.components(separatedBy: "\n")
        XCTAssertEqual(lines.count, 5)
        XCTAssertEqual(lines[1], "```math")
        XCTAssertEqual(lines[2], "\\int_0^1 x^2 dx = \\frac{1}{3}")
        XCTAssertEqual(lines[3], "```")
    }

    func test_convertsSingleLineDisplayMath() {
        let src = "Before\n$$ E = mc^2 $$\nAfter"
        let result = MarkdownDocumentPreprocessor.process(src)
        XCTAssertTrue(result.markdown.contains("```math\nE = mc^2\n```"))
    }

    func test_doesNotRewriteDisplayMathInsideFencedCodeBlock() {
        let src = """
        ```markdown
        $$
        a + b
        $$
        ```
        """
        let result = MarkdownDocumentPreprocessor.process(src)
        XCTAssertEqual(result.markdown, src)
    }

    func test_parsesAllGitHubAlerts() {
        for kind in MarkdownAlertKind.allCases {
            let marker = kind.rawValue.uppercased()
            let md = "> [!\(marker)]\n> Important details here."
            let parsed = MarkdownDocumentPreprocessor.parseGitHubAlert(fromBlockquoteMarkdown: md)
            XCTAssertEqual(parsed?.kind, kind)
            XCTAssertEqual(parsed?.bodyMarkdown, "Important details here.")
        }
    }

    func test_parsesEscapedBracketAlertFromMarkdownUI() {
        let md = "> \\[!WARNING\\]\n> Watch out!"
        let parsed = MarkdownDocumentPreprocessor.parseGitHubAlert(fromBlockquoteMarkdown: md)
        XCTAssertEqual(parsed?.kind, .warning)
        XCTAssertEqual(parsed?.bodyMarkdown, "Watch out!")
    }

    func test_plainBlockquoteIsNotAnAlert() {
        let parsed = MarkdownDocumentPreprocessor.parseGitHubAlert(
            fromBlockquoteMarkdown: "> Just a regular quote."
        )
        XCTAssertNil(parsed)
    }
}
