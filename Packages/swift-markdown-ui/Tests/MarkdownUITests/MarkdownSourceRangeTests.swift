import XCTest
@testable import MarkdownUI

final class MarkdownSourceRangeTests: XCTestCase {
    func testUpstreamMarkdownRenderingBaseline() {
        XCTAssertEqual(MarkdownContent("# Heading").renderMarkdown(), "# Heading")
    }
}
