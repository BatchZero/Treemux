import XCTest
@testable import MarkdownUI

final class MarkdownSourceRangeTests: XCTestCase {
  func testParsedBlocksRetainZeroBasedSourceRanges() throws {
    let content = MarkdownContent("# Heading\n\nParagraph\ncontinues")

    XCTAssertEqual(content.blocks.compactMap(\.sourceRange), [
      MarkdownSourceRange(startLine: 0, endLine: 0),
      MarkdownSourceRange(startLine: 2, endLine: 3),
    ])
  }

  func testFencedCodeBlockRetainsFullRange() throws {
    let content = MarkdownContent("```swift\nlet value = 1\n```")

    XCTAssertEqual(
      content.blocks.first?.sourceRange,
      MarkdownSourceRange(startLine: 0, endLine: 2)
    )
  }

  func testNestedListChildrenRetainRanges() throws {
    let content = MarkdownContent("- first\n- second")

    XCTAssertEqual(content.blocks.first?.allSourceRanges.map(\.startLine), [0, 0, 1])
  }

  func testDSLBlocksRemainUnmapped() {
    let content = MarkdownContent {
      Paragraph { "Plain" }
    }

    XCTAssertNil(content.blocks.first?.sourceRange)
  }

  func testSourceRangesDoNotChangeMarkdownRendering() {
    XCTAssertEqual(MarkdownContent("# Heading").renderMarkdown(), "# Heading")
  }

  func testSourcePositionStoresRangeAndBounds() {
    let position = MarkdownSourcePosition(
      range: .init(startLine: 2, endLine: 4),
      bounds: CGRect(x: 0, y: 20, width: 100, height: 60)
    )

    XCTAssertEqual(position.range.startLine, 2)
    XCTAssertEqual(position.bounds.maxY, 80)
  }
}

private extension BlockNode {
  var allSourceRanges: [MarkdownSourceRange] {
    (self.sourceRange.map { [$0] } ?? [])
      + self.children.flatMap(\.allSourceRanges)
  }
}
