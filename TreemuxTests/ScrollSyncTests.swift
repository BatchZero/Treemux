//
//  ScrollSyncTests.swift
//  TreemuxTests
//

import Observation
import XCTest
@testable import Treemux

@MainActor
final class SourceLineIndexResolverTests: XCTestCase {
    func testResolverRejectsEmptyDocuments() {
        XCTAssertNil(SourceLineIndexResolver.index(sourceLine: 0, lineCount: 0))
    }

    func testResolverUsesZeroBasedLogicalLineIndex() {
        XCTAssertEqual(SourceLineIndexResolver.index(sourceLine: 0, lineCount: 20), 0)
        XCTAssertEqual(SourceLineIndexResolver.index(sourceLine: 12, lineCount: 20), 12)
    }

    func testResolverDropsOnlyTheFractionalComponent() {
        XCTAssertEqual(SourceLineIndexResolver.index(sourceLine: 12.75, lineCount: 20), 12)
    }

    func testResolverMapsTheEndSentinelToTheLastActualLine() {
        XCTAssertEqual(SourceLineIndexResolver.index(sourceLine: 20, lineCount: 20), 19)
    }

    func testResolverRejectsNonFiniteSemanticCoordinatesWithoutIntegerConversion() {
        XCTAssertNil(SourceLineIndexResolver.index(sourceLine: .nan, lineCount: 20))
        XCTAssertNil(SourceLineIndexResolver.index(sourceLine: .infinity, lineCount: 20))
        XCTAssertNil(SourceLineIndexResolver.index(sourceLine: -.infinity, lineCount: 20))
    }

    func testResolverKeepsTheLargestFinitePreEndCoordinateInsideIntBounds() throws {
        let index = try XCTUnwrap(
            SourceLineIndexResolver.index(
                sourceLine: CGFloat(Int.max).nextDown,
                lineCount: .max
            )
        )

        XCTAssertEqual(index, Int.max - 1_023)
    }
}

@MainActor
final class SourceScrollLocationMetricsTests: XCTestCase {
    func testSourceLineAddsProgressWithinLaidOutLogicalLine() {
        XCTAssertEqual(
            SourceScrollLocationMetrics.sourceLine(
                logicalLine: 12,
                viewportY: 130,
                lineY: 100,
                lineHeight: 60
            ),
            12.5,
            accuracy: 0.000_001
        )
    }

    func testSourceLineClampsProgressToTheCurrentLogicalLine() {
        let beforeLine = SourceScrollLocationMetrics.sourceLine(
            logicalLine: 12,
            viewportY: 40,
            lineY: 100,
            lineHeight: 60
        )
        let afterLine = SourceScrollLocationMetrics.sourceLine(
            logicalLine: 12,
            viewportY: 250,
            lineY: 100,
            lineHeight: 60
        )

        XCTAssertEqual(beforeLine, 12)
        XCTAssertGreaterThanOrEqual(afterLine, 12)
        XCTAssertLessThan(afterLine, 13)
    }

    func testSourceLineUsesNoFractionForInvalidLayoutMeasurements() {
        let invalidHeights: [CGFloat] = [0, -20, .nan, .infinity, -.infinity]

        for height in invalidHeights {
            XCTAssertEqual(
                SourceScrollLocationMetrics.sourceLine(
                    logicalLine: 7,
                    viewportY: 130,
                    lineY: 100,
                    lineHeight: height
                ),
                7
            )
        }
    }

    func testSourceLineClampsNegativeLogicalIndexBeforeConstructingItsUpperBound() {
        let sourceLine = SourceScrollLocationMetrics.sourceLine(
            logicalLine: -1,
            viewportY: 130,
            lineY: 100,
            lineHeight: 60
        )

        XCTAssertEqual(sourceLine, 0.5)
        XCTAssertGreaterThanOrEqual(sourceLine, 0)
        XCTAssertLessThan(sourceLine, 1)
        XCTAssertTrue(sourceLine.isFinite)
    }

    func testSourceLineUsesTheRepresentablePredecessorOfTheNextLine() {
        let sourceLine = SourceScrollLocationMetrics.sourceLine(
            logicalLine: 1,
            viewportY: 160,
            lineY: 100,
            lineHeight: 60
        )

        XCTAssertEqual(sourceLine, CGFloat(2).nextDown)
    }

    func testSourceLineKeepsIntMaximumLogicalIndexFiniteAndAtItsBase() {
        let sourceLine = SourceScrollLocationMetrics.sourceLine(
            logicalLine: .max,
            viewportY: 160,
            lineY: 100,
            lineHeight: 60
        )

        XCTAssertEqual(sourceLine, CGFloat(Int.max))
        XCTAssertGreaterThanOrEqual(sourceLine, CGFloat(Int.max))
        XCTAssertTrue(sourceLine.isFinite)
    }

    func testSourceLineUsesTheBaseForNonFiniteViewportAndLineOrigins() {
        let cases: [(CGFloat, CGFloat)] = [
            (.nan, 100),
            (.infinity, 100),
            (130, .nan),
            (130, -.infinity),
        ]

        for (viewportY, lineY) in cases {
            XCTAssertEqual(
                SourceScrollLocationMetrics.sourceLine(
                    logicalLine: 7,
                    viewportY: viewportY,
                    lineY: lineY,
                    lineHeight: 60
                ),
                7
            )
        }
    }

    func testTargetYAddsSourceFractionToTheMatchingLine() {
        XCTAssertEqual(
            SourceScrollLocationMetrics.targetY(
                sourceLine: 12.5,
                lineY: 100,
                lineHeight: 60
            ),
            130,
            accuracy: 0.000_001
        )
    }

    func testTargetYKeepsTheLargestFractionBelowTheNextLine() {
        let targetY = SourceScrollLocationMetrics.targetY(
            sourceLine: CGFloat(1).nextDown,
            lineY: 100,
            lineHeight: 60
        )

        XCTAssertGreaterThan(targetY, 159)
        XCTAssertLessThan(targetY, 160)
        XCTAssertTrue(targetY.isFinite)
    }

    func testTargetYClampsFractionAndInvalidInputsToFiniteNonNegativeOffsets() {
        XCTAssertEqual(
            SourceScrollLocationMetrics.targetY(
                sourceLine: -12.5,
                lineY: 100,
                lineHeight: 60
            ),
            100
        )
        XCTAssertEqual(
            SourceScrollLocationMetrics.targetY(
                sourceLine: .infinity,
                lineY: 100,
                lineHeight: 60
            ),
            100
        )
        XCTAssertEqual(
            SourceScrollLocationMetrics.targetY(
                sourceLine: .nan,
                lineY: 100,
                lineHeight: 60
            ),
            100
        )
        XCTAssertEqual(
            SourceScrollLocationMetrics.targetY(
                sourceLine: 12.75,
                lineY: -40,
                lineHeight: 60
            ),
            0
        )
        XCTAssertEqual(
            SourceScrollLocationMetrics.targetY(
                sourceLine: 12.75,
                lineY: .nan,
                lineHeight: 60
            ),
            0
        )
        XCTAssertEqual(
            SourceScrollLocationMetrics.targetY(
                sourceLine: 12.75,
                lineY: 100,
                lineHeight: .infinity
            ),
            100
        )
    }
}

@MainActor
final class SourceScrollPendingCommandStateTests: XCTestCase {
    func testPendingCommandSurvivesAnUnavailableLayoutUntilALaterLayoutRetryConsumesIt() {
        let command = MarkdownScrollCommand(
            id: 9,
            origin: .render,
            location: MarkdownScrollLocation(sourceLine: 4.5, documentRevision: 2)
        )
        var state = SourceScrollPendingCommandState()

        state.replace(with: command)

        XCTAssertNil(state.consumeIfReady(false))
        XCTAssertEqual(state.pendingCommand, command)
        XCTAssertEqual(state.consumeIfReady(true), command)
        XCTAssertNil(state.pendingCommand)
    }

    func testNewestPendingCommandReplacesAnOlderUnavailableCommand() {
        let older = MarkdownScrollCommand(
            id: 9,
            origin: .render,
            location: MarkdownScrollLocation(sourceLine: 4.5, documentRevision: 2)
        )
        let newer = MarkdownScrollCommand(
            id: 10,
            origin: .render,
            location: MarkdownScrollLocation(sourceLine: 8.25, documentRevision: 2)
        )
        var state = SourceScrollPendingCommandState()

        state.replace(with: older)
        state.replace(with: newer)

        XCTAssertEqual(state.consumeIfReady(true), newer)
        XCTAssertNil(state.pendingCommand)
    }
}

@MainActor
final class SourceScrollSettlementStateTests: XCTestCase {
    func testOlderRearmTokenCannotFinishTheSameCommandID() {
        var state = SourceScrollSettlementState()
        let first = state.arm(commandID: 42)
        let second = state.arm(commandID: 42)

        XCTAssertNil(state.finishIfCurrent(first))
        XCTAssertEqual(state.finishIfCurrent(second), 42)
        XCTAssertNil(state.ownedCommandID)
    }

    func testTeardownCanFinishItsOwnedSharedSourcePendingApplication() throws {
        let sync = ScrollSync(lineCount: 20)
        let command = try XCTUnwrap(sync.publish(sourceLine: 4.5, from: .render))
        XCTAssertTrue(sync.beginApplying(command, to: .source))
        var state = SourceScrollSettlementState()
        _ = state.arm(commandID: command.id)

        let ownedCommandID = try XCTUnwrap(state.takeForTeardown())
        sync.finishApplying(commandID: ownedCommandID, in: .source)

        XCTAssertNil(sync.pendingApplicationID(for: .source))
    }

    func testStaleTeardownIDCannotFinishANewerSharedSourcePendingApplication() throws {
        let sync = ScrollSync(lineCount: 20)
        let older = try XCTUnwrap(sync.publish(sourceLine: 4.5, from: .render))
        XCTAssertTrue(sync.beginApplying(older, to: .source))
        var state = SourceScrollSettlementState()
        _ = state.arm(commandID: older.id)

        let newer = try XCTUnwrap(sync.publish(sourceLine: 8.25, from: .render))
        XCTAssertTrue(sync.beginApplying(newer, to: .source))

        let staleCommandID = try XCTUnwrap(state.takeForTeardown())
        sync.finishApplying(commandID: staleCommandID, in: .source)

        XCTAssertEqual(sync.pendingApplicationID(for: .source), newer.id)
    }
}

@MainActor
final class ScrollDeliveryReservationStateTests: XCTestCase {
    func testNewestReservationReplacesOlderAndRejectsStaleConsumeOrCancel() {
        var state = ScrollSync.DeliveryReservationState()

        state.reserve(commandID: 41, for: .source)
        state.reserve(commandID: 42, for: .source)

        XCTAssertEqual(state.commandID(for: .source), 42)
        XCTAssertFalse(state.consume(commandID: 41, in: .source))
        XCTAssertFalse(state.cancel(commandID: 41, in: .source))
        XCTAssertEqual(state.commandID(for: .source), 42)
        XCTAssertTrue(state.consume(commandID: 42, in: .source))
        XCTAssertNil(state.commandID(for: .source))
    }

    func testReservationsAreIndependentAndCanBeClearedTogetherOnDocumentReset() {
        var state = ScrollSync.DeliveryReservationState()
        state.reserve(commandID: 11, for: .source)
        state.reserve(commandID: 12, for: .render)

        XCTAssertEqual(state.commandID(for: .source), 11)
        XCTAssertEqual(state.commandID(for: .render), 12)

        state.clearAll()

        XCTAssertNil(state.commandID(for: .source))
        XCTAssertNil(state.commandID(for: .render))
    }
}

@MainActor
final class ScrollSyncTransactionTests: XCTestCase {
    func testCheckedIncrementAdvancesNormalIntegerValues() {
        XCTAssertEqual(checkedIncrement(41 as UInt64), 42)
        XCTAssertEqual(checkedIncrement(41 as Int), 42)
    }

    func testCheckedIncrementReachesUInt64MaximumWithoutWrapping() {
        XCTAssertEqual(checkedIncrement(UInt64.max - 1), UInt64.max)
    }

    func testCheckedIncrementRejectsUInt64Maximum() {
        XCTAssertNil(checkedIncrement(UInt64.max))
    }

    func testCheckedIncrementRejectsIntMaximum() {
        XCTAssertNil(checkedIncrement(Int.max))
    }

    func testRenderPublicationCarriesFractionalLineAndAdvancesRenderRevision() throws {
        let sync = ScrollSync(lineCount: 100)

        let command = try XCTUnwrap(sync.publish(sourceLine: 40.5, from: .render))

        XCTAssertEqual(command, MarkdownScrollCommand(
            id: 1,
            origin: .render,
            location: MarkdownScrollLocation(sourceLine: 40.5, documentRevision: 0)
        ))
        XCTAssertEqual(sync.latestCommand, command)
        XCTAssertEqual(sync.sourceRevision, 0)
        XCTAssertEqual(sync.renderRevision, 1)
    }

    func testPublicationReservesDeliveryToTheOppositePaneAndNewestCommandReplacesIt() throws {
        let sync = ScrollSync(lineCount: 100)
        sync.beginInteraction(.render)

        let first = try XCTUnwrap(sync.publish(sourceLine: 20, from: .render))
        let second = try XCTUnwrap(sync.publish(sourceLine: 40.5, from: .render))

        XCTAssertEqual(sync.deliveryReservationID(for: .source), second.id)
        XCTAssertEqual(sync.reservedCommand(for: .source), second)
        XCTAssertNotEqual(first.id, second.id)
        XCTAssertNil(sync.deliveryReservationID(for: .render))
    }

    func testAutomaticTargetPublicationCannotOverwriteReservedCommandBeforeDeliveryBegins() throws {
        let sync = ScrollSync(lineCount: 100)
        sync.beginInteraction(.render)
        let command = try XCTUnwrap(sync.publish(sourceLine: 40.5, from: .render))
        sync.endInteraction(.render)

        XCTAssertNil(sync.publish(sourceLine: 5, from: .source))
        XCTAssertEqual(sync.latestCommand, command)
        XCTAssertEqual(sync.sourceRevision, 0)
        XCTAssertEqual(sync.deliveryReservationID(for: .source), command.id)
    }

    func testAutomaticRenderPublicationCannotOverwriteReservedSourceCommandBeforeDeliveryBegins() throws {
        let sync = ScrollSync(lineCount: 100)
        let command = try XCTUnwrap(sync.publish(sourceLine: 12.5, from: .source))

        XCTAssertNil(sync.publish(sourceLine: 80, from: .render))
        XCTAssertEqual(sync.latestCommand, command)
        XCTAssertEqual(sync.renderRevision, 0)
        XCTAssertEqual(sync.deliveryReservationID(for: .render), command.id)
    }

    func testBeginningDeliveryConsumesReservationAndUsesExistingApplicationSettlement() throws {
        let sync = ScrollSync(lineCount: 100)
        let command = try XCTUnwrap(sync.publish(sourceLine: 40.5, from: .render))

        XCTAssertTrue(sync.beginApplying(command, to: .source))
        XCTAssertNil(sync.deliveryReservationID(for: .source))
        XCTAssertEqual(sync.pendingApplicationID(for: .source), command.id)
        XCTAssertNil(sync.publish(sourceLine: 5, from: .source))

        sync.finishApplying(commandID: command.id, in: .source)

        XCTAssertNotNil(sync.publish(sourceLine: 5, from: .source))
    }

    func testRealTargetInteractionCancelsReservationAndCanSupersedeCommand() throws {
        let sync = ScrollSync(lineCount: 100)
        let command = try XCTUnwrap(sync.publish(sourceLine: 40.5, from: .render))
        XCTAssertEqual(sync.deliveryReservationID(for: .source), command.id)

        sync.beginInteraction(.source)

        XCTAssertNil(sync.deliveryReservationID(for: .source))
        let takeover = try XCTUnwrap(sync.publish(sourceLine: 5, from: .source))
        XCTAssertEqual(sync.latestCommand, takeover)
        XCTAssertEqual(sync.deliveryReservationID(for: .render), takeover.id)
    }

    func testDelayedConsumerCannotApplyReservationCanceledByTargetInteraction() throws {
        let sync = ScrollSync(lineCount: 100)
        let command = try XCTUnwrap(sync.publish(sourceLine: 40.5, from: .render))

        sync.beginInteraction(.source)

        XCTAssertFalse(sync.beginApplying(command, to: .source))
        XCTAssertNil(sync.pendingApplicationID(for: .source))
    }

    func testDocumentUpdateClearsBothDeliveryReservations() throws {
        let sync = ScrollSync(lineCount: 100)
        _ = try XCTUnwrap(sync.publish(sourceLine: 40.5, from: .render))
        sync.beginInteraction(.source)
        _ = try XCTUnwrap(sync.publish(sourceLine: 5, from: .source))
        XCTAssertNotNil(sync.deliveryReservationID(for: .render))

        sync.updateDocument(lineCount: 80)

        XCTAssertNil(sync.deliveryReservationID(for: .source))
        XCTAssertNil(sync.deliveryReservationID(for: .render))
    }

    func testLateSourceEchoAfterDocumentResetCannotOverwriteSecondRenderCommand() throws {
        let sync = ScrollSync(lineCount: 100)
        sync.beginInteraction(.render)
        let first = try XCTUnwrap(sync.publish(sourceLine: 10, from: .render))
        XCTAssertTrue(sync.beginApplying(first, to: .source))

        sync.updateDocument(lineCount: 100)
        sync.beginInteraction(.render)
        let second = try XCTUnwrap(sync.publish(sourceLine: 90, from: .render))
        sync.endInteraction(.render)

        XCTAssertNil(sync.publish(sourceLine: 10, from: .source))
        XCTAssertEqual(sync.latestCommand, second)
        XCTAssertEqual(sync.reservedCommand(for: .source), second)
        XCTAssertEqual(sync.sourceRevision, 0)
    }

    func testStaleReservationCancellationCannotClearNewerDelivery() throws {
        let sync = ScrollSync(lineCount: 100)
        let first = try XCTUnwrap(sync.publish(sourceLine: 20, from: .render))
        let second = try XCTUnwrap(sync.publish(sourceLine: 80, from: .render))

        XCTAssertFalse(sync.cancelDeliveryReservation(commandID: first.id, in: .source))
        XCTAssertEqual(sync.deliveryReservationID(for: .source), second.id)
        XCTAssertTrue(sync.cancelDeliveryReservation(commandID: second.id, in: .source))
        XCTAssertNil(sync.deliveryReservationID(for: .source))
    }

    func testRepeatedOldSourceConsumerTeardownCannotClearReservationTransferredToReplacement() throws {
        let sync = ScrollSync(lineCount: 100)
        let oldConsumer = ScrollSync.ConsumerToken()
        let newConsumer = ScrollSync.ConsumerToken()
        sync.registerConsumer(oldConsumer, for: .source)
        XCTAssertTrue(sync.unregisterConsumer(oldConsumer, for: .source))
        let command = try XCTUnwrap(sync.publish(sourceLine: 80, from: .render))

        sync.registerConsumer(newConsumer, for: .source)
        XCTAssertFalse(sync.unregisterConsumer(oldConsumer, for: .source))

        XCTAssertTrue(sync.isActiveConsumer(newConsumer, for: .source))
        XCTAssertNil(sync.reservedCommand(for: .source, consumer: oldConsumer))
        XCTAssertEqual(sync.reservedCommand(for: .source, consumer: newConsumer), command)
        XCTAssertFalse(sync.beginApplying(command, to: .source, consumer: oldConsumer))
        XCTAssertTrue(sync.beginApplying(command, to: .source, consumer: newConsumer))
    }

    func testOldRenderConsumerCannotCancelReservationTransferredDuringReplacement() throws {
        let sync = ScrollSync(lineCount: 100)
        let oldConsumer = ScrollSync.ConsumerToken()
        let newConsumer = ScrollSync.ConsumerToken()
        sync.registerConsumer(oldConsumer, for: .render)
        let command = try XCTUnwrap(sync.publish(sourceLine: 12, from: .source))

        sync.registerConsumer(newConsumer, for: .render)
        XCTAssertFalse(sync.unregisterConsumer(oldConsumer, for: .render))

        XCTAssertNil(sync.reservedCommand(for: .render, consumer: oldConsumer))
        XCTAssertEqual(sync.reservedCommand(for: .render, consumer: newConsumer), command)
        XCTAssertTrue(sync.beginApplying(command, to: .render, consumer: newConsumer))
    }

    func testOnlyActiveConsumerCanTakeOverAndDocumentResetKeepsRegistrationUsable() throws {
        let sync = ScrollSync(lineCount: 100)
        let oldConsumer = ScrollSync.ConsumerToken()
        let activeConsumer = ScrollSync.ConsumerToken()
        sync.registerConsumer(oldConsumer, for: .source)
        sync.registerConsumer(activeConsumer, for: .source)
        _ = try XCTUnwrap(sync.publish(sourceLine: 80, from: .render))

        XCTAssertFalse(sync.beginInteraction(.source, consumer: oldConsumer))
        XCTAssertNotNil(sync.deliveryReservationID(for: .source))
        XCTAssertTrue(sync.beginInteraction(.source, consumer: activeConsumer))
        XCTAssertNil(sync.deliveryReservationID(for: .source))
        XCTAssertNotNil(sync.publish(sourceLine: 5, from: .source, consumer: activeConsumer))

        sync.updateDocument(lineCount: 50)

        XCTAssertTrue(sync.isActiveConsumer(activeConsumer, for: .source))
        XCTAssertNil(sync.deliveryReservationID(for: .source))
        let replacement = try XCTUnwrap(sync.publish(sourceLine: 40, from: .render))
        XCTAssertEqual(
            sync.reservedCommand(for: .source, consumer: activeConsumer),
            replacement
        )
    }

    func testSourcePublicationCarriesFractionalLineAndAdvancesSourceRevision() throws {
        let sync = ScrollSync(lineCount: 100)

        let command = try XCTUnwrap(sync.publish(sourceLine: 12.25, from: .source))

        XCTAssertEqual(command, MarkdownScrollCommand(
            id: 1,
            origin: .source,
            location: MarkdownScrollLocation(sourceLine: 12.25, documentRevision: 0)
        ))
        XCTAssertEqual(sync.sourceRevision, 1)
        XCTAssertEqual(sync.renderRevision, 0)
    }

    func testPublicationClampsFiniteAndNonFiniteLinesToDocumentBounds() throws {
        let cases: [(CGFloat, CGFloat)] = [
            (.nan, 0),
            (-.infinity, 0),
            (-4.5, 0),
            (3.75, 3.75),
            (90, 12),
            (.infinity, 12),
        ]

        for (input, expectedLine) in cases {
            let sync = ScrollSync(lineCount: 12)
            let command = try XCTUnwrap(sync.publish(sourceLine: input, from: .source))
            XCTAssertEqual(command.location.sourceLine, expectedLine)
        }
    }

    func testEachOriginAdvancesOnlyItsOwnObservationRevision() throws {
        let sync = ScrollSync(lineCount: 20)

        let sourceCommand = try XCTUnwrap(sync.publish(sourceLine: 4, from: .source))
        XCTAssertTrue(sync.beginApplying(sourceCommand, to: .render))
        sync.finishApplying(commandID: sourceCommand.id, in: .render)
        _ = try XCTUnwrap(sync.publish(sourceLine: 9, from: .render))

        XCTAssertEqual(sync.sourceRevision, 1)
        XCTAssertEqual(sync.renderRevision, 1)
    }

    func testRenderPublicationDoesNotInvalidateRenderPaneObservationRevision() throws {
        let sync = ScrollSync(lineCount: 20)
        var invalidationCount = 0
        withObservationTracking {
            _ = sync.sourceRevision
        } onChange: {
            invalidationCount += 1
        }

        let renderCommand = try XCTUnwrap(sync.publish(sourceLine: 9, from: .render))
        XCTAssertEqual(invalidationCount, 0)

        XCTAssertTrue(sync.beginApplying(renderCommand, to: .source))
        sync.finishApplying(commandID: renderCommand.id, in: .source)
        _ = sync.publish(sourceLine: 4, from: .source)
        XCTAssertEqual(invalidationCount, 1)
    }

    func testSourcePublicationDoesNotInvalidateSourcePaneObservationRevision() throws {
        let sync = ScrollSync(lineCount: 20)
        var invalidationCount = 0
        withObservationTracking {
            _ = sync.renderRevision
        } onChange: {
            invalidationCount += 1
        }

        let sourceCommand = try XCTUnwrap(sync.publish(sourceLine: 4, from: .source))
        XCTAssertEqual(invalidationCount, 0)

        XCTAssertTrue(sync.beginApplying(sourceCommand, to: .render))
        sync.finishApplying(commandID: sourceCommand.id, in: .render)
        _ = sync.publish(sourceLine: 9, from: .render)
        XCTAssertEqual(invalidationCount, 1)
    }

    func testRenderApplicationBlocksLateSourceEchoAfterRenderInteractionEnds() throws {
        let sync = ScrollSync(lineCount: 100)
        sync.beginInteraction(.render)
        let command = try XCTUnwrap(sync.publish(sourceLine: 40.5, from: .render))
        XCTAssertTrue(sync.beginApplying(command, to: .source))

        sync.endInteraction(.render)

        XCTAssertNil(sync.publish(sourceLine: 5, from: .source))
        XCTAssertTrue(sync.isApplying(to: .source))

        sync.finishApplying(commandID: command.id, in: .source)

        XCTAssertNotNil(sync.publish(sourceLine: 5, from: .source))
    }

    func testSourceApplicationBlocksLateRenderEchoAfterSourceInteractionEnds() throws {
        let sync = ScrollSync(lineCount: 100)
        sync.beginInteraction(.source)
        let command = try XCTUnwrap(sync.publish(sourceLine: 18.5, from: .source))
        XCTAssertTrue(sync.beginApplying(command, to: .render))

        sync.endInteraction(.source)

        XCTAssertNil(sync.publish(sourceLine: 8, from: .render))
        XCTAssertTrue(sync.isApplying(to: .render))

        sync.finishApplying(commandID: command.id, in: .render)

        XCTAssertNotNil(sync.publish(sourceLine: 8, from: .render))
    }

    func testPendingApplicationsAreTrackedIndependentlyForBothTargets() throws {
        let sync = ScrollSync(lineCount: 30)
        let command = try XCTUnwrap(sync.publish(sourceLine: 6, from: .source))

        XCTAssertTrue(sync.beginApplying(command, to: .render))
        let sourceLayoutID = sync.beginLayoutApplication(to: .source)

        XCTAssertEqual(sync.pendingApplicationID(for: .source), sourceLayoutID)
        XCTAssertEqual(sync.pendingApplicationID(for: .render), 1)
    }

    func testStaleCompletionDoesNotClearNewerPendingApplication() throws {
        let sync = ScrollSync(lineCount: 30)
        let first = try XCTUnwrap(sync.publish(sourceLine: 6, from: .source))
        XCTAssertTrue(sync.beginApplying(first, to: .render))
        let second = try XCTUnwrap(sync.publish(sourceLine: 8, from: .source))
        XCTAssertTrue(sync.beginApplying(second, to: .render))

        sync.finishApplying(commandID: first.id, in: .render)

        XCTAssertEqual(sync.pendingApplicationID(for: .render), second.id)

        sync.finishApplying(commandID: second.id, in: .render)

        XCTAssertNil(sync.pendingApplicationID(for: .render))
    }

    func testBeginningApplicationRejectsSupersededCommandID() throws {
        let sync = ScrollSync(lineCount: 30)
        let first = try XCTUnwrap(sync.publish(sourceLine: 6, from: .source))
        _ = try XCTUnwrap(sync.publish(sourceLine: 8, from: .source))

        XCTAssertFalse(sync.beginApplying(first, to: .render))
        XCTAssertNil(sync.pendingApplicationID(for: .render))
    }

    func testDocumentUpdateResetsTransactionsButPreservesObservationCounters() throws {
        let sync = ScrollSync(lineCount: 100)
        sync.beginInteraction(.render)
        let command = try XCTUnwrap(sync.publish(sourceLine: 40.5, from: .render))
        XCTAssertTrue(sync.beginApplying(command, to: .source))

        sync.updateDocument(lineCount: 10)

        XCTAssertEqual(sync.documentRevision, 1)
        XCTAssertNil(sync.latestCommand)
        XCTAssertEqual(sync.interactionDriver, .none)
        XCTAssertNil(sync.pendingApplicationID(for: .source))
        XCTAssertEqual(sync.sourceRevision, 0)
        XCTAssertEqual(sync.renderRevision, 1)

        let replacement = try XCTUnwrap(sync.publish(sourceLine: 40.5, from: .source))
        XCTAssertEqual(replacement, MarkdownScrollCommand(
            id: 2,
            origin: .source,
            location: MarkdownScrollLocation(sourceLine: 10, documentRevision: 1)
        ))
        XCTAssertEqual(sync.sourceRevision, 1)
        XCTAssertEqual(sync.renderRevision, 1)
    }

    func testBeginInteractionCancelsOnlyItsTargetPendingApplicationAndPermitsPublication() throws {
        let sync = ScrollSync(lineCount: 40)
        let command = try XCTUnwrap(sync.publish(sourceLine: 10, from: .render))
        XCTAssertTrue(sync.beginApplying(command, to: .source))
        let layoutID = sync.beginLayoutApplication(to: .render)

        sync.beginInteraction(.source)

        XCTAssertNil(sync.pendingApplicationID(for: .source))
        XCTAssertEqual(sync.pendingApplicationID(for: .render), layoutID)
        XCTAssertEqual(sync.interactionDriver, .source)
        XCTAssertNotNil(sync.publish(sourceLine: 4, from: .source))
    }

    func testEndInteractionDoesNotClearPendingApplication() throws {
        let sync = ScrollSync(lineCount: 40)
        sync.beginInteraction(.render)
        let command = try XCTUnwrap(sync.publish(sourceLine: 10, from: .render))
        XCTAssertTrue(sync.beginApplying(command, to: .source))

        sync.endInteraction(.render)

        XCTAssertEqual(sync.pendingApplicationID(for: .source), command.id)
    }

    func testNonOwningPaneCannotPublishDuringAnotherPaneInteraction() throws {
        let sync = ScrollSync(lineCount: 40)
        sync.beginInteraction(.render)

        XCTAssertNil(sync.publish(sourceLine: 4, from: .source))
        XCTAssertEqual(sync.sourceRevision, 0)
        XCTAssertNil(sync.latestCommand)

        XCTAssertNotNil(sync.publish(sourceLine: 4, from: .render))
    }

    func testBeginLayoutApplicationCreatesOnlyTargetPendingTransaction() {
        let sync = ScrollSync(lineCount: 40)

        let layoutID = sync.beginLayoutApplication(to: .render)

        XCTAssertEqual(layoutID, 1)
        XCTAssertNil(sync.latestCommand)
        XCTAssertEqual(sync.sourceRevision, 0)
        XCTAssertEqual(sync.renderRevision, 0)
        XCTAssertNil(sync.pendingApplicationID(for: .source))
        XCTAssertEqual(sync.pendingApplicationID(for: .render), layoutID)
    }

    func testBeginningApplicationRejectsCommandFromPreviousDocumentRevision() throws {
        let sync = ScrollSync(lineCount: 40)
        let command = try XCTUnwrap(sync.publish(sourceLine: 10, from: .source))
        sync.updateDocument(lineCount: 30)

        XCTAssertFalse(sync.beginApplying(command, to: .render))
        XCTAssertNil(sync.pendingApplicationID(for: .render))
    }

    func testNoneDriverCannotPublishOrReceiveApplications() {
        let sync = ScrollSync(lineCount: 40)
        let invalid = MarkdownScrollCommand(
            id: 99,
            origin: .none,
            location: MarkdownScrollLocation(sourceLine: 4, documentRevision: 0)
        )

        XCTAssertNil(sync.publish(sourceLine: 4, from: .none))
        XCTAssertFalse(sync.beginApplying(invalid, to: .none))
        XCTAssertNil(sync.pendingApplicationID(for: .none))
        XCTAssertEqual(sync.sourceRevision, 0)
        XCTAssertEqual(sync.renderRevision, 0)
    }
}
