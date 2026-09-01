//
//  ScrollSyncTests.swift
//  TreemuxTests
//

import Observation
import XCTest
@testable import Treemux

final class ScrollSyncMetricsTests: XCTestCase {
    func testFractionUsesScrollableHeight() {
        XCTAssertEqual(
            ScrollSyncMetrics.fraction(offsetY: 300, contentHeight: 1_000, viewportHeight: 400),
            0.5,
            accuracy: 0.000_001
        )
    }

    func testFractionClampsAtBothEdges() {
        XCTAssertEqual(ScrollSyncMetrics.fraction(offsetY: -20, contentHeight: 1_000, viewportHeight: 400), 0)
        XCTAssertEqual(ScrollSyncMetrics.fraction(offsetY: 900, contentHeight: 1_000, viewportHeight: 400), 1)
    }

    func testFractionIsZeroWhenContentDoesNotScroll() {
        XCTAssertEqual(ScrollSyncMetrics.fraction(offsetY: 50, contentHeight: 300, viewportHeight: 400), 0)
    }

    func testOffsetUsesClampedFraction() {
        XCTAssertEqual(ScrollSyncMetrics.offsetY(fraction: 0.5, contentHeight: 1_000, viewportHeight: 400), 300)
        XCTAssertEqual(ScrollSyncMetrics.offsetY(fraction: -1, contentHeight: 1_000, viewportHeight: 400), 0)
        XCTAssertEqual(ScrollSyncMetrics.offsetY(fraction: 2, contentHeight: 1_000, viewportHeight: 400), 600)
    }
}

@MainActor
final class ScrollSyncStateTests: XCTestCase {
    func testPublishRecordsOriginAndClampsFraction() {
        let sync = ScrollSync()

        sync.publish(fraction: 1.5, from: .source)

        XCTAssertEqual(sync.fraction, 1)
        XCTAssertEqual(sync.driver, .source)
        XCTAssertEqual(sync.sourceRevision, 1)
        XCTAssertEqual(sync.renderRevision, 0)
    }

    func testPublishingSameFractionStillAdvancesOriginRevision() {
        let sync = ScrollSync()
        sync.publish(fraction: 0.25, from: .source)

        sync.publish(fraction: 0.25, from: .source)

        XCTAssertEqual(sync.fraction, 0.25)
        XCTAssertEqual(sync.driver, .source)
        XCTAssertEqual(sync.sourceRevision, 2)
        XCTAssertEqual(sync.renderRevision, 0)
    }

    func testEachPanePublishesOnlyItsOwnRevisionChannel() {
        let sync = ScrollSync()

        sync.publish(fraction: 0.25, from: .source)

        XCTAssertEqual(sync.sourceRevision, 1)
        XCTAssertEqual(sync.renderRevision, 0)

        sync.publish(fraction: 0.75, from: .render)

        XCTAssertEqual(sync.sourceRevision, 1)
        XCTAssertEqual(sync.renderRevision, 1)
    }

    func testRenderPublicationDoesNotInvalidateRenderPaneObservation() {
        let sync = ScrollSync()
        var invalidationCount = 0
        withObservationTracking {
            _ = sync.sourceRevision
        } onChange: {
            invalidationCount += 1
        }

        sync.publish(fraction: 0.25, from: .render)
        XCTAssertEqual(invalidationCount, 0)

        sync.publish(fraction: 0.75, from: .source)
        XCTAssertEqual(invalidationCount, 1)
    }

    func testSourcePublicationDoesNotInvalidateSourcePaneObservation() {
        let sync = ScrollSync()
        var invalidationCount = 0
        withObservationTracking {
            _ = sync.renderRevision
        } onChange: {
            invalidationCount += 1
        }

        sync.publish(fraction: 0.25, from: .source)
        XCTAssertEqual(invalidationCount, 0)

        sync.publish(fraction: 0.75, from: .render)
        XCTAssertEqual(invalidationCount, 1)
    }

    func testFinishClearsOnlyTheMatchingOrigin() {
        let sync = ScrollSync()
        sync.publish(fraction: 0.5, from: .source)

        sync.finish(.render)
        XCTAssertEqual(sync.driver, .source)

        sync.finish(.source)
        XCTAssertEqual(sync.driver, .none)
    }

    func testRenderInteractionRejectsSourceEchoAfterEventFinishes() {
        let sync = ScrollSync()
        sync.beginInteraction(.render)
        sync.publish(fraction: 0.4, from: .render)
        sync.finish(.render)

        sync.publish(fraction: 0.2, from: .source)

        XCTAssertEqual(sync.fraction, 0.4)
        XCTAssertEqual(sync.sourceRevision, 0)
        XCTAssertEqual(sync.renderRevision, 1)
    }

    func testEndingRenderInteractionAllowsSourceToTakeOver() {
        let sync = ScrollSync()
        sync.beginInteraction(.render)
        sync.publish(fraction: 0.4, from: .render)
        sync.finish(.render)
        sync.endInteraction(.render)

        sync.publish(fraction: 0.2, from: .source)

        XCTAssertEqual(sync.fraction, 0.2)
        XCTAssertEqual(sync.sourceRevision, 1)
        XCTAssertEqual(sync.renderRevision, 1)
    }
}
