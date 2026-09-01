import MarkdownUI
import SwiftUI
import XCTest
@testable import Treemux

@MainActor
final class RenderedMarkdownViewTests: XCTestCase {
    func testConstructsWithSharedSemanticScrollState() throws {
        let sync = ScrollSync(lineCount: 5)

        let view = RenderedMarkdownView(
            content: "# Hello\n\nWorld `code` and ```swift\nfunc f(){}\n```",
            scrollSync: sync
        )

        XCTAssertTrue(try XCTUnwrap(view.scrollSync) === sync)
        XCTAssertEqual(sync.lineCount, 5)
    }

    func testUnusableMapDoesNotExposeASourceLocation() {
        var state = MarkdownRenderSyncState(documentRevision: 4)
        state.updateLiveY(80)

        let preservedLine = state.replaceMap(
            MarkdownRenderSourceMap(positions: [], lineCount: 5, topInset: 16),
            positions: [],
            documentRevision: 4
        )

        XCTAssertNil(preservedLine)
        XCTAssertNil(state.sourceLine(forDocumentRevision: 4))
    }

    func testMapFromAnotherDocumentRevisionIsRejectedWithoutChangingState() {
        var state = MarkdownRenderSyncState(documentRevision: 4)
        let positions = [position(0...4, y: 0, height: 100)]

        let preservedLine = state.replaceMap(
            MarkdownRenderSourceMap(positions: positions, lineCount: 5, topInset: 16),
            positions: positions,
            documentRevision: 3
        )

        XCTAssertNil(preservedLine)
        XCTAssertNil(state.map)
        XCTAssertEqual(state.layoutGeneration, 0)
    }

    func testReplacingUsableMapCapturesLiveSemanticLineBeforeUsingNewGeometry() throws {
        var state = MarkdownRenderSyncState(documentRevision: 2)
        let oldPositions = [position(0...9, y: 0, height: 100)]
        let newPositions = [position(0...9, y: 0, height: 200)]
        _ = state.replaceMap(
            MarkdownRenderSourceMap(positions: oldPositions, lineCount: 10, topInset: 0),
            positions: oldPositions,
            documentRevision: 2
        )
        state.updateLiveY(50)

        let preservedLine = try XCTUnwrap(state.replaceMap(
            MarkdownRenderSourceMap(positions: newPositions, lineCount: 10, topInset: 0),
            positions: newPositions,
            documentRevision: 2
        ))

        XCTAssertEqual(preservedLine, 5, accuracy: 0.001)
        XCTAssertEqual(
            try XCTUnwrap(state.map).renderY(forSourceLine: preservedLine),
            100,
            accuracy: 0.001
        )
    }

    func testInvalidIntermediateMapRetainsSemanticLineForNextUsableMap() throws {
        var state = MarkdownRenderSyncState(documentRevision: 2)
        let oldPositions = [position(0...9, y: 0, height: 100)]
        _ = state.replaceMap(
            MarkdownRenderSourceMap(positions: oldPositions, lineCount: 10, topInset: 0),
            positions: oldPositions,
            documentRevision: 2
        )
        state.updateLiveY(25)

        XCTAssertNil(state.replaceMap(
            MarkdownRenderSourceMap(positions: [], lineCount: 10, topInset: 0),
            positions: [],
            documentRevision: 2
        ))
        XCTAssertNil(state.sourceLine(forDocumentRevision: 2))

        let replacementPositions = [position(0...9, y: 0, height: 200)]
        let preservedLine = try XCTUnwrap(state.replaceMap(
            MarkdownRenderSourceMap(positions: replacementPositions, lineCount: 10, topInset: 0),
            positions: replacementPositions,
            documentRevision: 2
        ))

        XCTAssertEqual(preservedLine, 2.5, accuracy: 0.001)
    }

    func testMapReplacementDuringPendingApplicationKeepsCommandSemanticLine() throws {
        var state = MarkdownRenderSyncState(documentRevision: 2)
        let oldPositions = [position(0...9, y: 0, height: 100)]
        _ = state.replaceMap(
            MarkdownRenderSourceMap(positions: oldPositions, lineCount: 10, topInset: 0),
            positions: oldPositions,
            documentRevision: 2
        )
        state.updateLiveY(20)
        state.markSourceCommandConsumed(7, sourceLine: 7.5)

        let newPositions = [position(0...9, y: 0, height: 200)]
        let preservedLine = try XCTUnwrap(state.replaceMap(
            MarkdownRenderSourceMap(positions: newPositions, lineCount: 10, topInset: 0),
            positions: newPositions,
            documentRevision: 2,
            captureLiveLocation: false
        ))

        XCTAssertEqual(preservedLine, 7.5, accuracy: 0.001)
    }

    func testLayoutGenerationAdvancesOnlyForDistinctPositionsOrMapGeometry() {
        var state = MarkdownRenderSyncState(documentRevision: 0)
        let originalPositions = [position(0...2, y: 0, height: 60)]
        let originalMap = MarkdownRenderSourceMap(
            positions: originalPositions,
            lineCount: 3,
            topInset: 16
        )
        _ = state.replaceMap(originalMap, positions: originalPositions, documentRevision: 0)
        XCTAssertEqual(state.layoutGeneration, 1)

        _ = state.replaceMap(originalMap, positions: originalPositions, documentRevision: 0)
        XCTAssertEqual(state.layoutGeneration, 1)

        let resizedPositions = [position(0...2, y: 0, height: 90)]
        _ = state.replaceMap(
            MarkdownRenderSourceMap(positions: resizedPositions, lineCount: 3, topInset: 16),
            positions: resizedPositions,
            documentRevision: 0
        )
        XCTAssertEqual(state.layoutGeneration, 2)

        _ = state.replaceMap(
            MarkdownRenderSourceMap(positions: resizedPositions, lineCount: 3, topInset: 20),
            positions: resizedPositions,
            documentRevision: 0
        )
        XCTAssertEqual(state.layoutGeneration, 3)
    }

    func testResetDocumentClearsOldMapButRetainsCapturedSemanticLineForReflow() throws {
        var state = MarkdownRenderSyncState(documentRevision: 0)
        let positions = [position(0...2, y: 0, height: 60)]
        _ = state.replaceMap(
            MarkdownRenderSourceMap(positions: positions, lineCount: 3, topInset: 16),
            positions: positions,
            documentRevision: 0
        )
        state.updateLiveY(30)

        state.resetDocument(documentRevision: 1)

        XCTAssertEqual(state.documentRevision, 1)
        XCTAssertNil(state.map)
        XCTAssertEqual(try XCTUnwrap(state.preservedSourceLine), 0.7, accuracy: 0.001)
        XCTAssertNil(state.sourceLine(forDocumentRevision: 1))
        XCTAssertEqual(state.liveY, 0)
        XCTAssertEqual(state.layoutGeneration, 2)

        let replacementPositions = [position(0...2, y: 0, height: 120)]
        let lineToReapply = try XCTUnwrap(state.replaceMap(
            MarkdownRenderSourceMap(
                positions: replacementPositions,
                lineCount: 3,
                topInset: 16
            ),
            positions: replacementPositions,
            documentRevision: 1
        ))
        XCTAssertEqual(lineToReapply, 0.7, accuracy: 0.001)
    }

    func testSourceCommandWaitsForMapAndCanOnlyBeConsumedOnce() throws {
        let sync = ScrollSync(lineCount: 6)
        let command = try XCTUnwrap(sync.publish(sourceLine: 3.5, from: .source))
        var state = MarkdownRenderSyncState(documentRevision: sync.documentRevision)

        XCTAssertNil(state.sourceLine(
            for: command,
            currentDocumentRevision: sync.documentRevision
        ))

        let positions = [position(0...5, y: 0, height: 120)]
        _ = state.replaceMap(
            MarkdownRenderSourceMap(positions: positions, lineCount: 6, topInset: 16),
            positions: positions,
            documentRevision: sync.documentRevision
        )
        XCTAssertEqual(
            try XCTUnwrap(state.sourceLine(
                for: command,
                currentDocumentRevision: sync.documentRevision
            )),
            3.5,
            accuracy: 0.001
        )

        state.markSourceCommandConsumed(command.id)

        XCTAssertNil(state.sourceLine(
            for: command,
            currentDocumentRevision: sync.documentRevision
        ))
    }

    func testSourceCommandIsAvailableWhenMapArrivesFirstButRejectsStaleRevision() throws {
        var state = MarkdownRenderSyncState(documentRevision: 7)
        let positions = [position(0...5, y: 0, height: 120)]
        _ = state.replaceMap(
            MarkdownRenderSourceMap(positions: positions, lineCount: 6, topInset: 16),
            positions: positions,
            documentRevision: 7
        )
        let current = MarkdownScrollCommand(
            id: 20,
            origin: .source,
            location: MarkdownScrollLocation(sourceLine: 2.25, documentRevision: 7)
        )
        let stale = MarkdownScrollCommand(
            id: 19,
            origin: .source,
            location: MarkdownScrollLocation(sourceLine: 4, documentRevision: 6)
        )

        XCTAssertEqual(
            try XCTUnwrap(state.sourceLine(for: current, currentDocumentRevision: 7)),
            2.25,
            accuracy: 0.001
        )
        XCTAssertNil(state.sourceLine(for: stale, currentDocumentRevision: 7))
    }

    func testOlderRenderSettlementTokenCannotFinishRearmedSameCommandID() {
        var state = RenderScrollSettlementState()
        let first = state.arm(commandID: 42)
        let second = state.arm(commandID: 42)

        XCTAssertNil(state.finishIfCurrent(first))
        XCTAssertEqual(state.finishIfCurrent(second), 42)
        XCTAssertNil(state.ownedCommandID)
    }

    func testRenderSettlementTeardownCannotFinishNewerSharedPendingID() throws {
        let sync = ScrollSync(lineCount: 10)
        let older = try XCTUnwrap(sync.publish(sourceLine: 2, from: .source))
        XCTAssertTrue(sync.beginApplying(older, to: .render))
        var state = RenderScrollSettlementState()
        _ = state.arm(commandID: older.id)

        let newer = try XCTUnwrap(sync.publish(sourceLine: 4, from: .source))
        XCTAssertTrue(sync.beginApplying(newer, to: .render))

        let staleID = try XCTUnwrap(state.takeForTeardown())
        sync.finishApplying(commandID: staleID, in: .render)

        XCTAssertEqual(sync.pendingApplicationID(for: .render), newer.id)
    }

    private func position(
        _ lines: ClosedRange<Int>,
        y: CGFloat,
        height: CGFloat
    ) -> MarkdownSourcePosition {
        MarkdownSourcePosition(
            range: MarkdownSourceRange(startLine: lines.lowerBound, endLine: lines.upperBound),
            bounds: CGRect(x: 0, y: y, width: 320, height: height)
        )
    }
}
