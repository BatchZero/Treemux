import MarkdownUI
import SwiftUI
import XCTest
@testable import Treemux

final class MarkdownRenderSourceMapTests: XCTestCase {
    private let lineCount = 16

    func testInterpolatesWithinABlockInBothDirections() {
        let map = makeMap()

        XCTAssertEqual(map.renderY(forSourceLine: 3.5), 100, accuracy: 0.001)
        XCTAssertEqual(map.sourceLine(forRenderY: 100), 3.5, accuracy: 0.001)
    }

    func testInterpolatesAcrossASourceAndRenderGap() {
        let map = makeMap()

        XCTAssertEqual(map.renderY(forSourceLine: 1.5), 30, accuracy: 0.001)
        XCTAssertEqual(map.sourceLine(forRenderY: 30), 1.5, accuracy: 0.001)
    }

    func testClampsToStartAndEndSentinels() {
        let map = makeMap()

        XCTAssertEqual(map.renderY(forSourceLine: -20), 0, accuracy: 0.001)
        XCTAssertEqual(map.sourceLine(forRenderY: 10_000), CGFloat(lineCount), accuracy: 0.001)
        XCTAssertEqual(map.renderY(forSourceLine: CGFloat(lineCount)), 420, accuracy: 0.001)
    }

    func testAppliesTopInsetToRenderedCoordinates() {
        let map = MarkdownRenderSourceMap(
            positions: [position(2...5, y: 40, height: 160)],
            lineCount: lineCount,
            topInset: 12
        )

        XCTAssertEqual(map.renderY(forSourceLine: 3.5), 112, accuracy: 0.001)
        XCTAssertEqual(map.sourceLine(forRenderY: 112), 3.5, accuracy: 0.001)
    }

    func testDropsInvalidAndDegenerateRectsBeforeAddingSentinels() {
        let map = MarkdownRenderSourceMap(
            positions: [
                position(1...1, y: 20, height: 0),
                position(2...2, y: .nan, height: 20),
                position(3...3, y: 60, height: .infinity),
                position(4...4, y: 80, height: -20),
                position(5...5, y: 100, height: 30),
            ],
            lineCount: 8,
            topInset: 0
        )

        XCTAssertEqual(
            map.anchors.filter { $0.maxY > $0.minY },
            [MarkdownRenderAnchor(startLine: 5, endLine: 5, minY: 100, maxY: 130)]
        )
    }

    func testRejectsDerivedOverflowAndNegativeRenderGeometry() {
        let map = MarkdownRenderSourceMap(
            positions: [
                position(1...1, y: CGFloat.greatestFiniteMagnitude / 2, height: CGFloat.greatestFiniteMagnitude),
                position(2...2, y: -20, height: 10),
            ],
            lineCount: 4,
            topInset: 1
        )

        XCTAssertFalse(map.isUsable)
        XCTAssertTrue(map.anchors.allSatisfy { $0.minY.isFinite && $0.maxY.isFinite && $0.minY <= $0.maxY })
        XCTAssertTrue(map.renderY(forSourceLine: 4).isFinite)
        XCTAssertTrue(map.sourceLine(forRenderY: 100).isFinite)
    }

    func testPositiveLineCountWithoutValidPositionsHasBothSentinelsButIsNotUsable() {
        let map = MarkdownRenderSourceMap(positions: [], lineCount: 1, topInset: 18)

        XCTAssertEqual(map.anchors.count, 2)
        XCTAssertEqual(map.anchors.first?.startLine, 0)
        XCTAssertEqual(map.anchors.last?.startLine, 1)
        XCTAssertFalse(map.isUsable)
        XCTAssertTrue(map.renderY(forSourceLine: 1).isFinite)
        XCTAssertTrue(map.sourceLine(forRenderY: 18).isFinite)
    }

    func testPrefersNestedAnchorOverItsContainerForOverlappingGeometry() {
        let map = makeMap()

        XCTAssertEqual(map.renderY(forSourceLine: 8.5), 270, accuracy: 0.001)
        XCTAssertEqual(map.sourceLine(forRenderY: 270), 8.5, accuracy: 0.001)
    }

    func testLeavingNestedChildDoesNotMoveSourceBackward() {
        let map = makeMap()

        let sourceAtChildBottom = map.sourceLine(forRenderY: 300)
        let sourceImmediatelyAfterChild = map.sourceLine(forRenderY: 300.1)

        XCTAssertEqual(sourceAtChildBottom, 10, accuracy: 0.001)
        XCTAssertGreaterThanOrEqual(
            sourceImmediatelyAfterChild,
            sourceAtChildBottom,
            "moving below a nested child must not move the source upward"
        )
    }

    func testNestedRenderBoundariesAndDenseSamplesMapToNondecreasingSourceLines() {
        let map = makeMap()
        let epsilon = CGFloat(0.001)

        for boundary in [CGFloat(260), 300, 330, 375] {
            assertNondecreasing(
                [boundary - epsilon, boundary, boundary + epsilon].map(map.sourceLine(forRenderY:)),
                context: "render boundary \(boundary)"
            )
        }

        assertNondecreasing(
            stride(from: CGFloat(0), through: 420, by: 0.1).map(map.sourceLine(forRenderY:)),
            context: "dense render-Y samples"
        )
    }

    func testNestedSourceBoundariesAndDenseSamplesMapToNondecreasingRenderY() {
        let map = makeMap()
        let epsilon = CGFloat(0.001)

        for boundary in [CGFloat(8), 9, 10, 11, 12, 13] {
            assertNondecreasing(
                [boundary - epsilon, boundary, boundary + epsilon].map(map.renderY(forSourceLine:)),
                context: "source boundary \(boundary)"
            )
        }

        assertNondecreasing(
            stride(from: CGFloat(0), through: CGFloat(lineCount), by: 0.01).map(map.renderY(forSourceLine:)),
            context: "dense source-line samples"
        )
    }

    func testCrossingAnchorsCannotReverseEitherMappingDirection() {
        let map = MarkdownRenderSourceMap(
            positions: [
                position(1...2, y: 100, height: 80),
                position(4...5, y: 40, height: 80),
            ],
            lineCount: 8,
            topInset: 0
        )

        assertNondecreasing(
            stride(from: CGFloat(0), through: 180, by: 0.1).map(map.sourceLine(forRenderY:)),
            context: "crossing render anchors"
        )
        assertNondecreasing(
            stride(from: CGFloat(0), through: 8, by: 0.01).map(map.renderY(forSourceLine:)),
            context: "crossing source anchors"
        )
    }

    func testPrefersShorterVisibleAnchorWhenSourceRangesMatch() {
        let map = MarkdownRenderSourceMap(
            positions: [
                position(4...6, y: 100, height: 150),
                position(4...6, y: 120, height: 60),
            ],
            lineCount: 8,
            topInset: 0
        )

        XCTAssertEqual(map.renderY(forSourceLine: 5.5), 150, accuracy: 0.001)
        XCTAssertEqual(map.sourceLine(forRenderY: 150), 5.5, accuracy: 0.001)
    }

    func testSampledSourceLinesRoundTripThroughRenderGeometry() {
        let map = makeMap()

        for sourceLine in [CGFloat(0), 0.25, 1.5, 2, 3.5, 5.75, 7, 8.5, 10.25, 11.5, 13.5, 14, 16] {
            XCTAssertEqual(
                map.sourceLine(forRenderY: map.renderY(forSourceLine: sourceLine)),
                sourceLine,
                accuracy: 0.01,
                "source line \(sourceLine) should round-trip"
            )
        }
    }

    func testEmptyDocumentMapsBothDirectionsToZero() {
        let map = MarkdownRenderSourceMap(positions: [], lineCount: 0, topInset: 18)

        XCTAssertEqual(map.renderY(forSourceLine: 4), 18, accuracy: 0.001)
        XCTAssertEqual(map.sourceLine(forRenderY: 500), 0, accuracy: 0.001)
    }

    private func makeMap() -> MarkdownRenderSourceMap {
        MarkdownRenderSourceMap(
            positions: [
                position(0...0, y: 0, height: 20),
                position(2...5, y: 40, height: 160),
                position(7...14, y: 240, height: 180),
                position(8...9, y: 260, height: 40),
                position(11...12, y: 330, height: 45),
            ],
            lineCount: lineCount,
            topInset: 0
        )
    }

    private func position(_ lines: ClosedRange<Int>, y: CGFloat, height: CGFloat) -> MarkdownSourcePosition {
        MarkdownSourcePosition(
            range: MarkdownSourceRange(startLine: lines.lowerBound, endLine: lines.upperBound),
            bounds: CGRect(x: 0, y: y, width: 320, height: height)
        )
    }

    private func assertNondecreasing(
        _ values: [CGFloat],
        context: String,
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        for (previous, current) in zip(values, values.dropFirst()) {
            XCTAssertGreaterThanOrEqual(current, previous, context, file: file, line: line)
        }
    }
}
