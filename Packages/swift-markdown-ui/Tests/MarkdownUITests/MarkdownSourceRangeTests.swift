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

  func testSourceRangeChangesDoNotChangeBlockIdentity() {
    let original = MarkdownContent("# First\n\nSame").blocks[1]
    let shifted = MarkdownContent("# First\n\n\nSame").blocks[1]

    XCTAssertNotEqual(original.sourceRange, shifted.sourceRange)
    XCTAssertEqual(original, shifted)
    XCTAssertEqual(original.hashValue, shifted.hashValue)
  }

  func testNestedSourceMappingsDoNotChangeBlockIdentity() {
    let original = BlockNode.sourceMapped(
      range: .init(startLine: 0, endLine: 0),
      block: .sourceMapped(
        range: .init(startLine: 1, endLine: 1),
        block: .paragraph(content: [.text("Same")])
      )
    )
    let shifted = BlockNode.sourceMapped(
      range: .init(startLine: 5, endLine: 5),
      block: .sourceMapped(
        range: .init(startLine: 6, endLine: 6),
        block: .paragraph(content: [.text("Same")])
      )
    )

    XCTAssertEqual(original, shifted)
    XCTAssertEqual(original.hashValue, shifted.hashValue)
  }

  func testBlockRewritePreservesNestedSourceMappings() {
    let block = MarkdownContent("> Paragraph").blocks[0]
    let rewritten: [BlockNode] = block.rewrite { (node: BlockNode) in [node] }

    XCTAssertEqual(rewritten.first?.sourceRange, .init(startLine: 0, endLine: 0))
    XCTAssertEqual(rewritten.first?.children.first?.sourceRange, .init(startLine: 0, endLine: 0))
  }

  func testInlineRewritePreservesSourceMapping() {
    let block = MarkdownContent("# Heading").blocks[0]
    let rewritten: [BlockNode] = block.rewrite { (inline: InlineNode) in [inline] }

    XCTAssertEqual(rewritten.first?.sourceRange, .init(startLine: 0, endLine: 0))
  }

  func testImageColorSchemeFilteringPreservesSourceMapping() {
    let block = MarkdownContent("![Dark](https://example.com/image.png#gh-dark-mode-only)").blocks[0]

    let lightBlocks = [block].filterImagesMatching(colorScheme: .light)
    let darkBlocks = [block].filterImagesMatching(colorScheme: .dark)

    XCTAssertEqual(lightBlocks.first?.sourceRange, .init(startLine: 0, endLine: 0))
    XCTAssertEqual(darkBlocks.first?.sourceRange, .init(startLine: 0, endLine: 0))
  }

  func testMappedListItemParagraphIsParagraph() {
    let paragraph = MarkdownContent("- item").blocks[0].children[0]

    XCTAssertTrue(paragraph.isParagraph)
  }

  func testNestedMappedBlocksRenderMarkdownWithoutDroppingRanges() {
    let content = MarkdownContent("> Nested\n>\n> Paragraph")

    XCTAssertEqual(content.renderMarkdown(), "> Nested\n> \n> Paragraph")
    XCTAssertEqual(content.blocks.first?.allSourceRanges, [
      .init(startLine: 0, endLine: 2),
      .init(startLine: 0, endLine: 0),
      .init(startLine: 2, endLine: 2),
    ])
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
