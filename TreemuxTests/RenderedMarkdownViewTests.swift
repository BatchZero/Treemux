import AppKit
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

    func testUnusableMapAndGeometryNeverPublishOrApply() {
        let sync = ScrollSync(lineCount: 5)
        var state = MarkdownRenderSyncState(documentRevision: 0, lineCount: 5)

        XCTAssertEqual(
            state.reduce(.positionsChanged([], documentRevision: 0), sync: sync),
            .wait
        )
        XCTAssertEqual(
            state.reduce(
                .geometryChanged(geometry(y: 80, contentHeight: 300, viewportHeight: 100)),
                sync: sync
            ),
            .wait
        )
        XCTAssertNil(sync.latestCommand)
        XCTAssertFalse(sync.isApplying(to: .render))
    }

    func testPositionsFromAnotherDocumentRevisionAreRejectedWithoutMutation() {
        let sync = makeSync(documentRevision: 4, lineCount: 5)
        var state = MarkdownRenderSyncState(documentRevision: 4, lineCount: 5)
        let positions = [position(0...4, y: 0, height: 100)]

        let effect = state.reduce(
            .positionsChanged(positions, documentRevision: 3),
            sync: sync
        )

        XCTAssertEqual(effect, .wait)
        XCTAssertNil(state.map)
        XCTAssertEqual(state.layoutGeneration, 0)
    }

    func testLayoutGenerationAdvancesOnlyForDistinctProductionPositionEvents() {
        let sync = ScrollSync(lineCount: 3)
        var state = MarkdownRenderSyncState(documentRevision: 0, lineCount: 3)
        let original = [position(0...2, y: 0, height: 60)]

        XCTAssertEqual(
            state.reduce(.positionsChanged(original, documentRevision: 0), sync: sync),
            .wait
        )
        XCTAssertEqual(state.layoutGeneration, 1)

        XCTAssertEqual(
            state.reduce(.positionsChanged(original, documentRevision: 0), sync: sync),
            .wait
        )
        XCTAssertEqual(state.layoutGeneration, 1)

        let resized = [position(0...2, y: 0, height: 90)]
        XCTAssertEqual(
            state.reduce(.positionsChanged(resized, documentRevision: 0), sync: sync),
            .wait
        )
        XCTAssertEqual(state.layoutGeneration, 2)
    }

    func testEqualGeometryRevisionImmediatelyAppliesAndSettlesCachedMapTarget() throws {
        let initialContent = "alpha\n"
        let replacementContent = "alpha\n\n"
        let sync = ScrollSync(
            lineCount: MarkdownDocumentMetrics.logicalLineCount(in: initialContent)
        )
        var state = MarkdownRenderSyncState(
            documentRevision: sync.documentRevision,
            lineCount: sync.lineCount
        )
        let positions = [position(0...0, y: 0, height: 40)]
        _ = state.reduce(.positionsChanged(positions, documentRevision: 0), sync: sync)
        _ = state.reduce(
            .geometryChanged(geometry(y: 36, contentHeight: 140, viewportHeight: 100)),
            sync: sync
        )

        sync.updateDocument(
            lineCount: MarkdownDocumentMetrics.logicalLineCount(in: replacementContent)
        )
        let revisionEffect = state.reduce(
            .documentRevisionChanged(
                sync.documentRevision,
                lineCount: sync.lineCount
            ),
            sync: sync
        )

        guard case let .beginLayoutApplication(commandID, sourceLine, targetY) = revisionEffect else {
            return XCTFail("revision should begin semantic layout preservation")
        }
        XCTAssertEqual(sourceLine, 0.5, accuracy: 0.001)
        XCTAssertEqual(sync.pendingApplicationID(for: .render), commandID)
        XCTAssertEqual(state.map?.lineCount, 3)
        XCTAssertEqual(state.map?.isUsable, true)
        XCTAssertEqual(
            state.geometry,
            geometry(y: 36, contentHeight: 140, viewportHeight: 100)
        )
        XCTAssertEqual(try XCTUnwrap(targetY), 36, accuracy: 0.001)

        let ticket = state.armSettlement(commandID: commandID)
        XCTAssertTrue(state.finishSettlement(ticket, sync: sync))
        XCTAssertNil(sync.pendingApplicationID(for: .render))
    }

    func testRevisionProvisionalSettlementRetainsClampedLineForFreshMap() throws {
        let sync = ScrollSync(lineCount: 10)
        var state = readyState(
            sync: sync,
            positions: [position(0...9, y: 0, height: 200)],
            geometry: geometry(y: 100, contentHeight: 300, viewportHeight: 200)
        )
        let sourceCommand = try XCTUnwrap(sync.publish(sourceLine: 8, from: .source))
        XCTAssertEqual(
            state.reduce(.sourceCommand(sourceCommand), sync: sync),
            .beginSourceApplication(command: sourceCommand, targetY: 100)
        )

        sync.updateDocument(lineCount: 10)
        let revisionEffect = state.reduce(
            .documentRevisionChanged(sync.documentRevision, lineCount: sync.lineCount),
            sync: sync
        )
        guard case let .beginLayoutApplication(provisionalID, sourceLine, provisionalY) = revisionEffect else {
            return XCTFail("revision should begin a provisional cached layout target")
        }
        XCTAssertEqual(sourceLine, 8, accuracy: 0.001)
        XCTAssertEqual(try XCTUnwrap(provisionalY), 100, accuracy: 0.001)
        let provisionalTicket = state.armSettlement(commandID: provisionalID)
        XCTAssertTrue(state.finishSettlement(provisionalTicket, sync: sync))
        XCTAssertNil(sync.pendingApplicationID(for: .render))

        let freshMapEffect = state.reduce(
            .positionsChanged(
                [position(0...9, y: 0, height: 400)],
                documentRevision: sync.documentRevision
            ),
            sync: sync
        )
        guard case let .beginLayoutApplication(freshID, retainedLine, targetY) = freshMapEffect else {
            return XCTFail("fresh map should reapply the retained revision line")
        }
        XCTAssertEqual(retainedLine, 8, accuracy: 0.001)
        XCTAssertEqual(try XCTUnwrap(targetY), 100, accuracy: 0.001)
        XCTAssertNil(sync.latestCommand)
        let freshTicket = state.armSettlement(commandID: freshID)
        XCTAssertTrue(state.finishSettlement(freshTicket, sync: sync))
        XCTAssertNil(sync.pendingApplicationID(for: .render))
    }

    func testRevisionProvisionalSettlementUsesCachedMapUntilFreshMapArrives() throws {
        let sync = ScrollSync(lineCount: 10)
        var state = readyState(
            sync: sync,
            positions: [position(0...9, y: 0, height: 200)],
            geometry: geometry(y: 100, contentHeight: 300, viewportHeight: 200)
        )
        let sourceCommand = try XCTUnwrap(sync.publish(sourceLine: 8, from: .source))
        _ = state.reduce(.sourceCommand(sourceCommand), sync: sync)

        sync.updateDocument(lineCount: 10)
        guard case let .beginLayoutApplication(provisionalID, _, _) = state.reduce(
            .documentRevisionChanged(sync.documentRevision, lineCount: sync.lineCount),
            sync: sync
        ) else {
            return XCTFail("revision should begin a provisional cached layout target")
        }
        let provisionalTicket = state.armSettlement(commandID: provisionalID)
        XCTAssertTrue(state.finishSettlement(provisionalTicket, sync: sync))

        let freshGeometryEffect = state.reduce(
            .geometryChanged(geometry(y: 100, contentHeight: 500, viewportHeight: 200)),
            sync: sync
        )
        guard case let .beginLayoutApplication(waitingID, retainedLine, targetY) = freshGeometryEffect else {
            return XCTFail("fresh geometry should provisionally remap the retained line")
        }
        XCTAssertEqual(retainedLine, 8, accuracy: 0.001)
        XCTAssertEqual(try XCTUnwrap(targetY), 176, accuracy: 0.001)
        XCTAssertNil(sync.latestCommand)

        let freshMapEffect = state.reduce(
            .positionsChanged(
                [position(0...9, y: 0, height: 400)],
                documentRevision: sync.documentRevision
            ),
            sync: sync
        )
        XCTAssertEqual(
            freshMapEffect,
            .reapplyPendingTarget(commandID: waitingID, sourceLine: 8, targetY: 300)
        )
        let freshTicket = state.armSettlement(commandID: waitingID)
        XCTAssertTrue(state.finishSettlement(freshTicket, sync: sync))
        XCTAssertNil(sync.pendingApplicationID(for: .render))
    }

    func testRevisionPreferenceFirstSettlementRetainsLineUntilFreshPhysicalMax() throws {
        let sync = ScrollSync(lineCount: 10)
        var state = readyState(
            sync: sync,
            positions: [position(0...9, y: 0, height: 200)],
            geometry: geometry(y: 100, contentHeight: 300, viewportHeight: 200)
        )
        let sourceCommand = try XCTUnwrap(sync.publish(sourceLine: 8, from: .source))
        _ = state.reduce(.sourceCommand(sourceCommand), sync: sync)

        sync.updateDocument(lineCount: 10)
        guard case let .beginLayoutApplication(provisionalID, _, _) = state.reduce(
            .documentRevisionChanged(sync.documentRevision, lineCount: sync.lineCount),
            sync: sync
        ) else {
            return XCTFail("revision should begin a provisional cached layout target")
        }
        let provisionalTicket = state.armSettlement(commandID: provisionalID)
        XCTAssertTrue(state.finishSettlement(provisionalTicket, sync: sync))

        let freshMapEffect = state.reduce(
            .positionsChanged(
                [position(0...9, y: 0, height: 400)],
                documentRevision: sync.documentRevision
            ),
            sync: sync
        )
        guard case let .beginLayoutApplication(mapID, retainedLine, mapTargetY) = freshMapEffect else {
            return XCTFail("fresh preference should restore the retained semantic line")
        }
        XCTAssertEqual(retainedLine, 8, accuracy: 0.001)
        XCTAssertEqual(try XCTUnwrap(mapTargetY), 100, accuracy: 0.001)
        let mapTicket = state.armSettlement(commandID: mapID)
        XCTAssertTrue(state.finishSettlement(mapTicket, sync: sync))
        XCTAssertNil(sync.pendingApplicationID(for: .render))

        let freshMaximumEffect = state.reduce(
            .geometryChanged(geometry(y: 100, contentHeight: 450, viewportHeight: 200)),
            sync: sync
        )
        guard case let .beginLayoutApplication(finalID, finalLine, targetY) = freshMaximumEffect else {
            return XCTFail("fresh physical maximum should correct the settled stale clamp")
        }
        XCTAssertEqual(finalLine, 8, accuracy: 0.001)
        XCTAssertEqual(try XCTUnwrap(targetY), 250, accuracy: 0.001)
        XCTAssertNil(sync.latestCommand)
        let finalTicket = state.armSettlement(commandID: finalID)
        XCTAssertTrue(state.finishSettlement(finalTicket, sync: sync))
        XCTAssertNil(sync.pendingApplicationID(for: .render))
    }

    func testEqualRevisionCallbacksMayBeAbsentAndCurrentSourceCommandStillApplies() throws {
        let sync = ScrollSync(lineCount: 10)
        var state = readyState(
            sync: sync,
            positions: [position(0...9, y: 0, height: 200)],
            geometry: geometry(y: 100, contentHeight: 300, viewportHeight: 200)
        )
        let previousCommand = try XCTUnwrap(sync.publish(sourceLine: 8, from: .source))
        XCTAssertEqual(
            state.reduce(.sourceCommand(previousCommand), sync: sync),
            .beginSourceApplication(command: previousCommand, targetY: 100)
        )

        sync.updateDocument(lineCount: 10)
        guard case let .beginLayoutApplication(provisionalID, retainedLine, provisionalY) = state.reduce(
            .documentRevisionChanged(sync.documentRevision, lineCount: sync.lineCount),
            sync: sync
        ) else {
            return XCTFail("revision should provisionally preserve the previous semantic line")
        }
        XCTAssertEqual(retainedLine, 8, accuracy: 0.001)
        XCTAssertEqual(try XCTUnwrap(provisionalY), 100, accuracy: 0.001)
        let provisionalTicket = state.armSettlement(commandID: provisionalID)
        XCTAssertTrue(state.finishSettlement(provisionalTicket, sync: sync))
        XCTAssertNil(sync.pendingApplicationID(for: .render))

        let currentCommand = try XCTUnwrap(sync.publish(sourceLine: 3, from: .source))
        XCTAssertEqual(
            state.reduce(.sourceCommand(currentCommand), sync: sync),
            .beginSourceApplication(command: currentCommand, targetY: 76)
        )
        XCTAssertEqual(sync.pendingApplicationID(for: .render), currentCommand.id)
    }

    func testEqualRevisionWithoutPositionsUsesCachedMapForViewportChange() throws {
        let sync = ScrollSync(lineCount: 10)
        var state = readyState(
            sync: sync,
            positions: [position(0...9, y: 0, height: 200)],
            geometry: geometry(y: 100, contentHeight: 300, viewportHeight: 200)
        )
        let previousCommand = try XCTUnwrap(sync.publish(sourceLine: 8, from: .source))
        _ = state.reduce(.sourceCommand(previousCommand), sync: sync)

        sync.updateDocument(lineCount: 10)
        guard case let .beginLayoutApplication(provisionalID, _, _) = state.reduce(
            .documentRevisionChanged(sync.documentRevision, lineCount: sync.lineCount),
            sync: sync
        ) else {
            return XCTFail("revision should begin cached semantic preservation")
        }
        let provisionalTicket = state.armSettlement(commandID: provisionalID)
        XCTAssertTrue(state.finishSettlement(provisionalTicket, sync: sync))

        let viewportEffect = state.reduce(
            .geometryChanged(geometry(y: 50, contentHeight: 300, viewportHeight: 250)),
            sync: sync
        )
        guard case let .beginLayoutApplication(commandID, retainedLine, targetY) = viewportEffect else {
            return XCTFail("viewport-only geometry should converge without a positions callback")
        }
        XCTAssertEqual(retainedLine, 8, accuracy: 0.001)
        XCTAssertEqual(try XCTUnwrap(targetY), 50, accuracy: 0.001)
        XCTAssertEqual(sync.pendingApplicationID(for: .render), commandID)
        XCTAssertNil(sync.latestCommand)
    }

    func testChangedRevisionPositionsWithEqualGeometryDoNotBlockCurrentSourceCommand() throws {
        let sync = ScrollSync(lineCount: 10)
        var state = readyState(
            sync: sync,
            positions: [position(0...9, y: 0, height: 200)],
            geometry: geometry(y: 100, contentHeight: 300, viewportHeight: 200)
        )
        let previousCommand = try XCTUnwrap(sync.publish(sourceLine: 8, from: .source))
        _ = state.reduce(.sourceCommand(previousCommand), sync: sync)

        sync.updateDocument(lineCount: 10)
        guard case let .beginLayoutApplication(provisionalID, _, _) = state.reduce(
            .documentRevisionChanged(sync.documentRevision, lineCount: sync.lineCount),
            sync: sync
        ) else {
            return XCTFail("revision should begin cached semantic preservation")
        }
        let provisionalTicket = state.armSettlement(commandID: provisionalID)
        XCTAssertTrue(state.finishSettlement(provisionalTicket, sync: sync))

        guard case let .beginLayoutApplication(mapID, retainedLine, mapTargetY) = state.reduce(
            .positionsChanged(
                [position(0...9, y: 0, height: 400)],
                documentRevision: sync.documentRevision
            ),
            sync: sync
        ) else {
            return XCTFail("the changed map should preserve the revision semantic line")
        }
        XCTAssertEqual(retainedLine, 8, accuracy: 0.001)
        XCTAssertEqual(try XCTUnwrap(mapTargetY), 100, accuracy: 0.001)
        let mapTicket = state.armSettlement(commandID: mapID)
        XCTAssertTrue(state.finishSettlement(mapTicket, sync: sync))
        XCTAssertNil(sync.pendingApplicationID(for: .render))

        let currentCommand = try XCTUnwrap(sync.publish(sourceLine: 1, from: .source))
        XCTAssertEqual(
            state.reduce(.sourceCommand(currentCommand), sync: sync),
            .beginSourceApplication(command: currentCommand, targetY: 56)
        )
        XCTAssertEqual(sync.pendingApplicationID(for: .render), currentCommand.id)
    }

    func testRenderInteractionSupersedesRevisionIntentWithoutAChangedGeometryValue() throws {
        let sync = ScrollSync(lineCount: 10)
        var state = readyState(
            sync: sync,
            positions: [position(0...9, y: 0, height: 200)],
            geometry: geometry(y: 100, contentHeight: 300, viewportHeight: 200)
        )
        let previousCommand = try XCTUnwrap(sync.publish(sourceLine: 8, from: .source))
        _ = state.reduce(.sourceCommand(previousCommand), sync: sync)

        sync.updateDocument(lineCount: 10)
        guard case let .beginLayoutApplication(provisionalID, _, _) = state.reduce(
            .documentRevisionChanged(sync.documentRevision, lineCount: sync.lineCount),
            sync: sync
        ) else {
            return XCTFail("revision should begin cached semantic preservation")
        }
        let provisionalTicket = state.armSettlement(commandID: provisionalID)
        XCTAssertTrue(state.finishSettlement(provisionalTicket, sync: sync))

        guard case let .beginLayoutApplication(mapID, _, _) = state.reduce(
            .positionsChanged(
                [position(0...9, y: 0, height: 400)],
                documentRevision: sync.documentRevision
            ),
            sync: sync
        ) else {
            return XCTFail("the changed map should reapply the retained semantic line")
        }
        let mapTicket = state.armSettlement(commandID: mapID)
        XCTAssertTrue(state.finishSettlement(mapTicket, sync: sync))

        guard case let .publishUserLine(beginLine) = state.reduce(.interactionBegan, sync: sync) else {
            return XCTFail("a genuine render interaction should supersede revision preservation")
        }
        XCTAssertEqual(beginLine, 2.1, accuracy: 0.001)
        XCTAssertEqual(sync.latestCommand?.origin, .render)

        let gestureEffect = state.reduce(
            .geometryChanged(geometry(y: 80, contentHeight: 300, viewportHeight: 200)),
            sync: sync
        )
        guard case let .publishUserLine(gestureLine) = gestureEffect else {
            return XCTFail("offset-only geometry from the render gesture should publish")
        }
        XCTAssertEqual(gestureLine, 1.6, accuracy: 0.001)
        XCTAssertEqual(sync.latestCommand?.origin, .render)
    }

    func testDocumentRevisionDuringRenderInteractionRestoresOwnerAndPublishesNextGestureOffset() throws {
        let sync = ScrollSync(lineCount: 10)
        var state = readyState(
            sync: sync,
            positions: [position(0...9, y: 0, height: 200)],
            geometry: geometry(y: 76, contentHeight: 300, viewportHeight: 100)
        )

        guard case let .publishUserLine(initialLine) = state.reduce(.interactionBegan, sync: sync) else {
            return XCTFail("the render gesture should acquire ownership before revision")
        }
        XCTAssertEqual(initialLine, 3, accuracy: 0.001)
        XCTAssertTrue(state.isInteracting)
        XCTAssertEqual(sync.interactionDriver, .render)

        sync.updateDocument(lineCount: 10)
        XCTAssertEqual(sync.interactionDriver, .none)

        XCTAssertEqual(
            state.reduce(
                .documentRevisionChanged(sync.documentRevision, lineCount: sync.lineCount),
                sync: sync
            ),
            .wait
        )
        XCTAssertTrue(state.isInteracting)
        XCTAssertEqual(sync.interactionDriver, .render)
        XCTAssertNil(sync.pendingApplicationID(for: .render))

        let gestureEffect = state.reduce(
            .geometryChanged(geometry(y: 96, contentHeight: 300, viewportHeight: 100)),
            sync: sync
        )
        guard case let .publishUserLine(gestureLine) = gestureEffect else {
            return XCTFail("the continuing gesture offset should publish after revision")
        }
        XCTAssertEqual(gestureLine, 4, accuracy: 0.001)
        XCTAssertEqual(sync.latestCommand?.location.documentRevision, sync.documentRevision)
        XCTAssertEqual(sync.interactionDriver, .render)
        XCTAssertNil(sync.pendingApplicationID(for: .render))
    }

    func testRevisionCallbacksStayUserOwnedAndDoNotSnapAfterInteractionEnds() throws {
        let sync = ScrollSync(lineCount: 10)
        var state = readyState(
            sync: sync,
            positions: [position(0...9, y: 0, height: 200)],
            geometry: geometry(y: 76, contentHeight: 300, viewportHeight: 100)
        )
        _ = state.reduce(.interactionBegan, sync: sync)

        sync.updateDocument(lineCount: 10)
        XCTAssertEqual(
            state.reduce(
                .documentRevisionChanged(sync.documentRevision, lineCount: sync.lineCount),
                sync: sync
            ),
            .wait
        )

        let positionsEffect = state.reduce(
            .positionsChanged(
                [position(0...9, y: 0, height: 400)],
                documentRevision: sync.documentRevision
            ),
            sync: sync
        )
        guard case let .publishUserLine(positionsLine) = positionsEffect else {
            return XCTFail("fresh positions should remain owned by the active render gesture")
        }
        XCTAssertEqual(positionsLine, 1.5, accuracy: 0.001)
        XCTAssertTrue(state.isInteracting)
        XCTAssertEqual(sync.interactionDriver, .render)
        XCTAssertNil(sync.pendingApplicationID(for: .render))

        let contentGeometryEffect = state.reduce(
            .geometryChanged(geometry(y: 120, contentHeight: 500, viewportHeight: 100)),
            sync: sync
        )
        guard case let .publishUserLine(contentLine) = contentGeometryEffect else {
            return XCTFail("content-height geometry should remain owned by the active render gesture")
        }
        XCTAssertEqual(contentLine, 2.6, accuracy: 0.001)
        XCTAssertTrue(state.isInteracting)
        XCTAssertEqual(sync.interactionDriver, .render)
        XCTAssertNil(sync.pendingApplicationID(for: .render))

        guard case let .publishUserLine(endLine) = state.reduce(.interactionEnded, sync: sync) else {
            return XCTFail("interaction end should flush the last user-owned geometry")
        }
        XCTAssertEqual(endLine, 2.6, accuracy: 0.001)
        XCTAssertFalse(state.isInteracting)
        XCTAssertEqual(sync.interactionDriver, .none)
        XCTAssertNil(sync.pendingApplicationID(for: .render))

        guard case let .publishUserLine(equalLine) = state.reduce(
            .geometryChanged(geometry(y: 120, contentHeight: 500, viewportHeight: 100)),
            sync: sync
        ) else {
            return XCTFail("equal post-gesture geometry should not revive revision preservation")
        }
        XCTAssertEqual(equalLine, 2.6, accuracy: 0.001)
        XCTAssertNil(sync.pendingApplicationID(for: .render))

        guard case let .publishUserLine(offsetLine) = state.reduce(
            .geometryChanged(geometry(y: 140, contentHeight: 500, viewportHeight: 100)),
            sync: sync
        ) else {
            return XCTFail("post-gesture offset geometry should not snap to the old revision line")
        }
        XCTAssertEqual(offsetLine, 3.1, accuracy: 0.001)
        XCTAssertEqual(sync.interactionDriver, .none)
        XCTAssertNil(sync.pendingApplicationID(for: .render))
    }

    func testCurrentSourceCommandRetainsItsLineAcrossDelayedPhysicalMaximum() throws {
        let sync = ScrollSync(lineCount: 10)
        var state = readyState(
            sync: sync,
            positions: [position(0...9, y: 0, height: 200)],
            geometry: geometry(y: 100, contentHeight: 300, viewportHeight: 200)
        )
        let previousCommand = try XCTUnwrap(sync.publish(sourceLine: 3, from: .source))
        _ = state.reduce(.sourceCommand(previousCommand), sync: sync)

        sync.updateDocument(lineCount: 10)
        guard case let .beginLayoutApplication(provisionalID, _, _) = state.reduce(
            .documentRevisionChanged(sync.documentRevision, lineCount: sync.lineCount),
            sync: sync
        ) else {
            return XCTFail("revision should begin cached semantic preservation")
        }
        let provisionalTicket = state.armSettlement(commandID: provisionalID)
        XCTAssertTrue(state.finishSettlement(provisionalTicket, sync: sync))

        guard case let .beginLayoutApplication(mapID, retainedLine, mapTargetY) = state.reduce(
            .positionsChanged(
                [position(0...9, y: 0, height: 400)],
                documentRevision: sync.documentRevision
            ),
            sync: sync
        ) else {
            return XCTFail("the fresh map should preserve the revision line at the stale maximum")
        }
        XCTAssertEqual(retainedLine, 3, accuracy: 0.001)
        XCTAssertEqual(try XCTUnwrap(mapTargetY), 100, accuracy: 0.001)
        let mapTicket = state.armSettlement(commandID: mapID)
        XCTAssertTrue(state.finishSettlement(mapTicket, sync: sync))

        let currentCommand = try XCTUnwrap(sync.publish(sourceLine: 8, from: .source))
        XCTAssertEqual(
            state.reduce(.sourceCommand(currentCommand), sync: sync),
            .beginSourceApplication(command: currentCommand, targetY: 100)
        )
        let sourceTicket = state.armSettlement(commandID: currentCommand.id)
        XCTAssertTrue(state.finishSettlement(sourceTicket, sync: sync))

        let delayedMaximumEffect = state.reduce(
            .geometryChanged(geometry(y: 100, contentHeight: 450, viewportHeight: 200)),
            sync: sync
        )
        guard case let .beginLayoutApplication(finalID, finalLine, targetY) = delayedMaximumEffect else {
            return XCTFail("the delayed physical maximum should remap the retained source command line")
        }
        XCTAssertEqual(finalLine, 8, accuracy: 0.001)
        XCTAssertEqual(try XCTUnwrap(targetY), 250, accuracy: 0.001)
        XCTAssertEqual(sync.pendingApplicationID(for: .render), finalID)
        XCTAssertEqual(sync.latestCommand, currentCommand)
    }

    func testWaitingSourceCommandCannotTakeControlAfterRenderInteractionBegins() throws {
        let sync = ScrollSync(lineCount: 10)
        var state = MarkdownRenderSyncState(documentRevision: 0, lineCount: 10)
        let sourceCommand = try XCTUnwrap(sync.publish(sourceLine: 7.5, from: .source))

        XCTAssertEqual(state.reduce(.sourceCommand(sourceCommand), sync: sync), .wait)
        XCTAssertEqual(state.reduce(.interactionBegan, sync: sync), .wait)
        XCTAssertEqual(sync.interactionDriver, .render)

        let positions = [position(0...9, y: 0, height: 200)]
        XCTAssertEqual(
            state.reduce(.positionsChanged(positions, documentRevision: 0), sync: sync),
            .wait
        )
        let firstGeometryEffect = state.reduce(
            .geometryChanged(geometry(y: 56, contentHeight: 300, viewportHeight: 100)),
            sync: sync
        )

        guard case let .publishUserLine(line) = firstGeometryEffect else {
            return XCTFail("the first usable gesture geometry must publish, never apply source")
        }
        XCTAssertEqual(line, 2, accuracy: 0.001)
        XCTAssertEqual(sync.latestCommand?.origin, .render)
        XCTAssertEqual(
            try XCTUnwrap(sync.latestCommand?.location.sourceLine),
            2,
            accuracy: 0.001
        )
        XCTAssertFalse(sync.isApplying(to: .render))
    }

    func testInteractionBeginImmediatelyPublishesCurrentUsableRenderLocation() {
        let sync = ScrollSync(lineCount: 10)
        var state = readyState(
            sync: sync,
            positions: [position(0...9, y: 0, height: 200)],
            geometry: geometry(y: 76, contentHeight: 300, viewportHeight: 100)
        )

        let effect = state.reduce(.interactionBegan, sync: sync)

        guard case let .publishUserLine(line) = effect else {
            return XCTFail("interaction ownership should publish immediately when ready")
        }
        XCTAssertEqual(line, 3, accuracy: 0.001)
        XCTAssertEqual(sync.latestCommand?.origin, .render)
    }

    func testInteractionEndFlushesFinalGeometryAsANewRenderCommand() throws {
        let sync = ScrollSync(lineCount: 10)
        var state = readyState(
            sync: sync,
            positions: [position(0...9, y: 0, height: 200)],
            geometry: geometry(y: 36, contentHeight: 300, viewportHeight: 100)
        )

        _ = state.reduce(.interactionBegan, sync: sync)
        _ = state.reduce(
            .geometryChanged(geometry(y: 176, contentHeight: 300, viewportHeight: 100)),
            sync: sync
        )
        _ = state.reduce(
            .geometryChanged(geometry(y: 56, contentHeight: 300, viewportHeight: 100)),
            sync: sync
        )
        let lastDragCommand = try XCTUnwrap(sync.latestCommand)
        let revisionBeforeEnd = sync.renderRevision

        guard case let .publishUserLine(finalLine) = state.reduce(.interactionEnded, sync: sync) else {
            return XCTFail("ending a render gesture should flush its final geometry")
        }
        XCTAssertEqual(finalLine, 2, accuracy: 0.001)
        XCTAssertFalse(state.isInteracting)
        XCTAssertEqual(sync.interactionDriver, .none)
        XCTAssertEqual(sync.renderRevision, revisionBeforeEnd + 1)
        XCTAssertEqual(sync.latestCommand?.origin, .render)
        XCTAssertEqual(
            try XCTUnwrap(sync.latestCommand?.location.sourceLine),
            2,
            accuracy: 0.001
        )
        XCTAssertGreaterThan(try XCTUnwrap(sync.latestCommand?.id), lastDragCommand.id)
    }

    func testInteractionEndWithoutInteractionDoesNotPublishProgrammaticGeometry() throws {
        let sync = ScrollSync(lineCount: 10)
        var state = readyState(
            sync: sync,
            positions: [position(0...9, y: 0, height: 200)],
            geometry: geometry(y: 0, contentHeight: 300, viewportHeight: 100)
        )
        let sourceCommand = try XCTUnwrap(sync.publish(sourceLine: 6, from: .source))
        XCTAssertEqual(
            state.reduce(.sourceCommand(sourceCommand), sync: sync),
            .beginSourceApplication(command: sourceCommand, targetY: 136)
        )
        XCTAssertEqual(
            state.reduce(
                .geometryChanged(geometry(y: 136, contentHeight: 300, viewportHeight: 100)),
                sync: sync
            ),
            .acknowledgePending(commandID: sourceCommand.id)
        )
        let ticket = state.armSettlement(commandID: sourceCommand.id)
        XCTAssertTrue(state.finishSettlement(ticket, sync: sync))
        let revisionBeforeIdle = sync.renderRevision

        XCTAssertEqual(state.reduce(.interactionEnded, sync: sync), .wait)
        XCTAssertFalse(state.isInteracting)
        XCTAssertEqual(sync.renderRevision, revisionBeforeIdle)
        XCTAssertEqual(sync.latestCommand, sourceCommand)
    }

    func testPreferenceFirstReflowReappliesAgainWhenNewPhysicalMaxArrives() throws {
        let sync = ScrollSync(lineCount: 10)
        var state = readyState(
            sync: sync,
            positions: [position(0...9, y: 0, height: 100)],
            geometry: geometry(y: 91, contentHeight: 150, viewportHeight: 50)
        )
        let resizedPositions = [position(0...9, y: 0, height: 200)]

        let preferenceEffect = state.reduce(
            .positionsChanged(resizedPositions, documentRevision: 0),
            sync: sync
        )
        guard case let .beginLayoutApplication(commandID, sourceLine, firstTargetY) = preferenceEffect else {
            return XCTFail("preference-first reflow should begin a layout transaction")
        }
        XCTAssertEqual(sourceLine, 7.5, accuracy: 0.001)
        XCTAssertEqual(try XCTUnwrap(firstTargetY), 100, accuracy: 0.001)

        let geometryEffect = state.reduce(
            .geometryChanged(geometry(y: 100, contentHeight: 250, viewportHeight: 50)),
            sync: sync
        )
        guard case let .reapplyPendingTarget(reappliedID, reappliedLine, correctedTargetY) = geometryEffect else {
            return XCTFail("new physical max should correct the stale clamp")
        }
        XCTAssertEqual(reappliedID, commandID)
        XCTAssertEqual(reappliedLine, 7.5, accuracy: 0.001)
        XCTAssertEqual(correctedTargetY, 166, accuracy: 0.001)
        XCTAssertNil(sync.latestCommand)
    }

    func testGeometryFirstReflowWaitsForNewMapWithoutSyntheticPublication() {
        let sync = ScrollSync(lineCount: 10)
        var state = readyState(
            sync: sync,
            positions: [position(0...9, y: 0, height: 100)],
            geometry: geometry(y: 66, contentHeight: 150, viewportHeight: 50)
        )

        let geometryEffect = state.reduce(
            .geometryChanged(geometry(y: 66, contentHeight: 250, viewportHeight: 50)),
            sync: sync
        )
        guard case let .beginLayoutApplication(commandID, sourceLine, targetY) = geometryEffect else {
            return XCTFail("geometry-first reflow should begin pending layout preservation")
        }
        XCTAssertEqual(sourceLine, 5, accuracy: 0.001)
        XCTAssertNil(targetY)
        XCTAssertNil(sync.latestCommand)

        let preferenceEffect = state.reduce(
            .positionsChanged([position(0...9, y: 0, height: 200)], documentRevision: 0),
            sync: sync
        )
        guard case let .reapplyPendingTarget(reappliedID, reappliedLine, mappedTargetY) = preferenceEffect else {
            return XCTFail("new map should resolve the pending geometry-first target")
        }
        XCTAssertEqual(reappliedID, commandID)
        XCTAssertEqual(reappliedLine, 5, accuracy: 0.001)
        XCTAssertEqual(mappedTargetY, 116, accuracy: 0.001)
        XCTAssertNil(sync.latestCommand)
    }

    func testViewportOnlyResizeImmediatelySettlesWithExistingMapAndNewMax() throws {
        let sync = ScrollSync(lineCount: 10)
        var state = readyState(
            sync: sync,
            positions: [position(0...9, y: 0, height: 200)],
            geometry: geometry(y: 176, contentHeight: 300, viewportHeight: 100)
        )

        let effect = state.reduce(
            .geometryChanged(geometry(y: 150, contentHeight: 300, viewportHeight: 150)),
            sync: sync
        )
        guard case let .beginLayoutApplication(commandID, sourceLine, targetY) = effect else {
            return XCTFail("viewport-only resize should apply without waiting for positions")
        }
        XCTAssertEqual(sourceLine, 8, accuracy: 0.001)
        XCTAssertEqual(try XCTUnwrap(targetY), 150, accuracy: 0.001)
        XCTAssertEqual(sync.pendingApplicationID(for: .render), commandID)
        XCTAssertNil(sync.latestCommand)

        let ticket = state.armSettlement(commandID: commandID)
        XCTAssertTrue(state.finishSettlement(ticket, sync: sync))
        XCTAssertNil(sync.pendingApplicationID(for: .render))
    }

    func testInvalidIntermediateMapDoesNotPublishAndLaterReappliesPendingTarget() {
        let sync = ScrollSync(lineCount: 10)
        var state = readyState(
            sync: sync,
            positions: [position(0...9, y: 0, height: 100)],
            geometry: geometry(y: 41, contentHeight: 150, viewportHeight: 50)
        )

        let invalidEffect = state.reduce(
            .positionsChanged([], documentRevision: 0),
            sync: sync
        )
        guard case let .beginLayoutApplication(commandID, sourceLine, targetY) = invalidEffect else {
            return XCTFail("invalid intermediate map should retain a pending semantic target")
        }
        XCTAssertEqual(sourceLine, 2.5, accuracy: 0.001)
        XCTAssertNil(targetY)
        XCTAssertNil(sync.latestCommand)

        XCTAssertEqual(
            state.reduce(
                .geometryChanged(geometry(y: 25, contentHeight: 250, viewportHeight: 50)),
                sync: sync
            ),
            .waitForPendingTarget(commandID: commandID)
        )
        XCTAssertNil(sync.latestCommand)

        let usableEffect = state.reduce(
            .positionsChanged([position(0...9, y: 0, height: 200)], documentRevision: 0),
            sync: sync
        )
        guard case let .reapplyPendingTarget(reappliedID, reappliedLine, target) = usableEffect else {
            return XCTFail("usable replacement should resolve invalid intermediate geometry")
        }
        XCTAssertEqual(reappliedID, commandID)
        XCTAssertEqual(reappliedLine, 2.5, accuracy: 0.001)
        XCTAssertEqual(target, 66, accuracy: 0.001)
        XCTAssertNil(sync.latestCommand)
    }

    func testInvalidIntermediateSuspendsSettlementUntilTargetCanBeRemapped() throws {
        let sync = ScrollSync(lineCount: 10)
        var state = readyState(
            sync: sync,
            positions: [position(0...9, y: 0, height: 200)],
            geometry: geometry(y: 0, contentHeight: 300, viewportHeight: 100)
        )
        let command = try XCTUnwrap(sync.publish(sourceLine: 6, from: .source))
        guard case .beginSourceApplication = state.reduce(.sourceCommand(command), sync: sync) else {
            return XCTFail("source command should begin before the intermediate invalid map")
        }
        let oldTicket = state.armSettlement(commandID: command.id)

        XCTAssertEqual(
            state.reduce(.positionsChanged([], documentRevision: 0), sync: sync),
            .waitForPendingTarget(commandID: command.id)
        )
        XCTAssertFalse(state.finishSettlement(oldTicket, sync: sync))
        XCTAssertEqual(sync.pendingApplicationID(for: .render), command.id)

        let recovered = state.reduce(
            .positionsChanged([position(0...9, y: 0, height: 240)], documentRevision: 0),
            sync: sync
        )
        XCTAssertEqual(
            recovered,
            .reapplyPendingTarget(commandID: command.id, sourceLine: 6, targetY: 160)
        )
    }

    func testInvalidGeometryStartsWaitingLayoutWithoutSyntheticPublication() {
        let sync = ScrollSync(lineCount: 10)
        var state = readyState(
            sync: sync,
            positions: [position(0...9, y: 0, height: 100)],
            geometry: geometry(y: 41, contentHeight: 150, viewportHeight: 50)
        )

        let invalidEffect = state.reduce(
            .geometryChanged(geometry(y: .nan, contentHeight: 0, viewportHeight: 0)),
            sync: sync
        )
        guard case let .beginLayoutApplication(commandID, sourceLine, targetY) = invalidEffect else {
            return XCTFail("invalid physical geometry should retain a waiting layout target")
        }
        XCTAssertEqual(sourceLine, 2.5, accuracy: 0.001)
        XCTAssertNil(targetY)
        XCTAssertNil(state.geometry)
        XCTAssertNil(sync.latestCommand)

        XCTAssertEqual(
            state.reduce(
                .geometryChanged(geometry(y: 0, contentHeight: 250, viewportHeight: 50)),
                sync: sync
            ),
            .reapplyPendingTarget(commandID: commandID, sourceLine: 2.5, targetY: 41)
        )
        XCTAssertNil(sync.latestCommand)
    }

    func testSourceCommandBeforeMapAppliesWhenMapAndGeometryBecomeReady() throws {
        let sync = ScrollSync(lineCount: 6)
        var state = MarkdownRenderSyncState(documentRevision: 0, lineCount: 6)
        let command = try XCTUnwrap(sync.publish(sourceLine: 3.5, from: .source))

        XCTAssertEqual(state.reduce(.sourceCommand(command), sync: sync), .wait)
        XCTAssertEqual(
            state.reduce(
                .positionsChanged([position(0...5, y: 0, height: 120)], documentRevision: 0),
                sync: sync
            ),
            .wait
        )

        let effect = state.reduce(
            .geometryChanged(geometry(y: 0, contentHeight: 220, viewportHeight: 100)),
            sync: sync
        )
        guard case let .beginSourceApplication(appliedCommand, targetY) = effect else {
            return XCTFail("waiting source command should apply once both inputs are ready")
        }
        XCTAssertEqual(appliedCommand, command)
        XCTAssertEqual(targetY, 86, accuracy: 0.001)
        XCTAssertEqual(sync.pendingApplicationID(for: .render), command.id)

        XCTAssertEqual(state.reduce(.sourceCommand(command), sync: sync), .wait)
    }

    func testNewRevisionSourceCommandImmediatelySupersedesCachedLayoutTargetAndReflows() throws {
        let sync = ScrollSync(lineCount: 6)
        var state = readyState(
            sync: sync,
            positions: [position(0...5, y: 0, height: 120)],
            geometry: geometry(y: 46, contentHeight: 220, viewportHeight: 100)
        )

        sync.updateDocument(lineCount: 6)
        guard case let .beginLayoutApplication(layoutID, _, layoutTargetY) = state.reduce(
            .documentRevisionChanged(sync.documentRevision, lineCount: sync.lineCount),
            sync: sync
        ) else {
            return XCTFail("revision should retain the old semantic location")
        }
        XCTAssertNotNil(layoutTargetY)
        let oldLayoutTicket = state.armSettlement(commandID: layoutID)

        let sourceCommand = try XCTUnwrap(sync.publish(sourceLine: 4, from: .source))
        let sourceEffect = state.reduce(.sourceCommand(sourceCommand), sync: sync)
        XCTAssertEqual(
            sourceEffect,
            .beginSourceApplication(command: sourceCommand, targetY: 96)
        )
        XCTAssertEqual(sync.pendingApplicationID(for: .render), sourceCommand.id)
        XCTAssertFalse(state.finishSettlement(oldLayoutTicket, sync: sync))

        let freshMapEffect = state.reduce(
            .positionsChanged(
                [position(0...5, y: 0, height: 120)],
                documentRevision: sync.documentRevision
            ),
            sync: sync
        )
        XCTAssertEqual(
            freshMapEffect,
            .reapplyPendingTarget(commandID: sourceCommand.id, sourceLine: 4, targetY: 96)
        )

        let sourceTicket = state.armSettlement(commandID: sourceCommand.id)
        XCTAssertTrue(state.finishSettlement(sourceTicket, sync: sync))
        XCTAssertNil(sync.pendingApplicationID(for: .render))
    }

    func testMapBeforeSourceCommandAppliesCurrentRevisionAndRejectsStaleRevision() throws {
        let sync = ScrollSync(lineCount: 6)
        var state = readyState(
            sync: sync,
            positions: [position(0...5, y: 0, height: 120)],
            geometry: geometry(y: 0, contentHeight: 220, viewportHeight: 100)
        )
        let current = try XCTUnwrap(sync.publish(sourceLine: 2.25, from: .source))

        guard case let .beginSourceApplication(command, targetY) = state.reduce(
            .sourceCommand(current),
            sync: sync
        ) else {
            return XCTFail("map-first current command should apply")
        }
        XCTAssertEqual(command, current)
        XCTAssertEqual(targetY, 61, accuracy: 0.001)

        sync.updateDocument(lineCount: 6)
        let stale = MarkdownScrollCommand(
            id: current.id,
            origin: .source,
            location: current.location
        )
        _ = state.reduce(
            .documentRevisionChanged(sync.documentRevision, lineCount: sync.lineCount),
            sync: sync
        )
        XCTAssertEqual(state.reduce(.sourceCommand(stale), sync: sync), .wait)
    }

    func testRevisionPrefersOwnedSourceTargetOverUnsettledLiveOffset() throws {
        let sync = ScrollSync(lineCount: 10)
        var state = readyState(
            sync: sync,
            positions: [position(0...9, y: 0, height: 200)],
            geometry: geometry(y: 0, contentHeight: 300, viewportHeight: 100)
        )
        let sourceCommand = try XCTUnwrap(sync.publish(sourceLine: 8, from: .source))
        guard case .beginSourceApplication = state.reduce(.sourceCommand(sourceCommand), sync: sync) else {
            return XCTFail("source command should own line 8 before revision")
        }
        let oldTicket = state.armSettlement(commandID: sourceCommand.id)

        sync.updateDocument(lineCount: 10)
        let revisionEffect = state.reduce(
            .documentRevisionChanged(sync.documentRevision, lineCount: sync.lineCount),
            sync: sync
        )
        guard case let .beginLayoutApplication(commandID, sourceLine, targetY) = revisionEffect else {
            return XCTFail("revision should replace the old transaction with a layout target")
        }
        XCTAssertEqual(sourceLine, 8, accuracy: 0.001)
        XCTAssertEqual(try XCTUnwrap(targetY), 176, accuracy: 0.001)
        XCTAssertEqual(sync.pendingApplicationID(for: .render), commandID)
        XCTAssertFalse(state.finishSettlement(oldTicket, sync: sync))

        let newTicket = state.armSettlement(commandID: commandID)
        XCTAssertTrue(state.finishSettlement(newTicket, sync: sync))
        XCTAssertNil(sync.pendingApplicationID(for: .render))
    }

    func testDocumentResetBeforeRevisionEventCannotLetOldTicketConsumeOwnedLine() throws {
        let sync = ScrollSync(lineCount: 10)
        var state = readyState(
            sync: sync,
            positions: [position(0...9, y: 0, height: 200)],
            geometry: geometry(y: 0, contentHeight: 300, viewportHeight: 200)
        )
        let sourceCommand = try XCTUnwrap(sync.publish(sourceLine: 8, from: .source))
        guard case .beginSourceApplication = state.reduce(.sourceCommand(sourceCommand), sync: sync) else {
            return XCTFail("source command should own line 8 before document reset")
        }
        let oldTicket = state.armSettlement(commandID: sourceCommand.id)

        sync.updateDocument(lineCount: 10)
        XCTAssertFalse(state.finishSettlement(oldTicket, sync: sync))

        let revisionEffect = state.reduce(
            .documentRevisionChanged(sync.documentRevision, lineCount: sync.lineCount),
            sync: sync
        )
        guard case let .beginLayoutApplication(commandID, sourceLine, targetY) = revisionEffect else {
            return XCTFail("revision should inherit the semantic line from the invalidated old ticket")
        }
        XCTAssertEqual(sourceLine, 8, accuracy: 0.001)
        XCTAssertEqual(try XCTUnwrap(targetY), 100, accuracy: 0.001)
        XCTAssertEqual(sync.pendingApplicationID(for: .render), commandID)
    }

    func testOffsetOnlyGeometryDuringOwnedApplicationReappliesSemanticTarget() throws {
        let sync = ScrollSync(lineCount: 10)
        var state = readyState(
            sync: sync,
            positions: [position(0...9, y: 0, height: 200)],
            geometry: geometry(y: 0, contentHeight: 300, viewportHeight: 100)
        )
        let command = try XCTUnwrap(sync.publish(sourceLine: 6, from: .source))
        guard case .beginSourceApplication = state.reduce(.sourceCommand(command), sync: sync) else {
            return XCTFail("source command should begin")
        }

        let effect = state.reduce(
            .geometryChanged(geometry(y: 135, contentHeight: 300, viewportHeight: 100)),
            sync: sync
        )

        XCTAssertEqual(
            effect,
            .reapplyPendingTarget(commandID: command.id, sourceLine: 6, targetY: 136)
        )
    }

    func testOlderRenderSettlementTokenCannotFinishRearmedSameCommandID() {
        var state = RenderScrollSettlementState()
        state.begin(
            commandID: 42,
            kind: .layout,
            sourceLine: 5,
            awaitsMap: false
        )
        let first = state.arm(commandID: 42)
        let second = state.arm(commandID: 42)

        XCTAssertNil(state.finishIfCurrent(first))
        XCTAssertEqual(state.finishIfCurrent(second), 42)
        XCTAssertNil(state.ownedCommandID)
        XCTAssertNil(state.desiredTarget)
    }

    func testRenderSettlementTeardownCannotFinishNewerSharedPendingID() throws {
        let sync = ScrollSync(lineCount: 10)
        let older = try XCTUnwrap(sync.publish(sourceLine: 2, from: .source))
        XCTAssertTrue(sync.beginApplying(older, to: .render))
        var state = RenderScrollSettlementState()
        state.begin(
            commandID: older.id,
            kind: .source,
            sourceLine: older.location.sourceLine,
            awaitsMap: false
        )
        _ = state.arm(commandID: older.id)

        let newer = try XCTUnwrap(sync.publish(sourceLine: 4, from: .source))
        XCTAssertTrue(sync.beginApplying(newer, to: .render))

        let staleID = try XCTUnwrap(state.takeForTeardown())
        sync.finishApplying(commandID: staleID, in: .render)

        XCTAssertEqual(sync.pendingApplicationID(for: .render), newer.id)
    }

    func testRenderTeardownLeavesUndeliveredReservationForReplacementConsumer() throws {
        let sync = ScrollSync(lineCount: 10)
        let oldConsumer = ScrollSync.ConsumerToken()
        let newConsumer = ScrollSync.ConsumerToken()
        sync.registerConsumer(oldConsumer, for: .render)
        var state = MarkdownRenderSyncState(documentRevision: 0, lineCount: 10)
        let sourceCommand = try XCTUnwrap(sync.publish(sourceLine: 6, from: .source))

        XCTAssertEqual(
            state.reduce(.sourceCommand(sourceCommand), sync: sync, consumer: oldConsumer),
            .wait
        )
        XCTAssertEqual(sync.deliveryReservationID(for: .render), sourceCommand.id)
        XCTAssertNil(sync.pendingApplicationID(for: .render))

        state.finishOwnedSettlement(sync: sync)
        XCTAssertTrue(sync.unregisterConsumer(oldConsumer, for: .render))
        sync.registerConsumer(newConsumer, for: .render)

        XCTAssertEqual(
            sync.reservedCommand(for: .render, consumer: newConsumer),
            sourceCommand
        )
        XCTAssertNil(sync.pendingApplicationID(for: .render))
        XCTAssertEqual(sync.latestCommand, sourceCommand)
    }

    func testInactiveRenderConsumerCannotReduceCallbacksAfterReplacement() throws {
        let sync = ScrollSync(lineCount: 10)
        let oldConsumer = ScrollSync.ConsumerToken()
        let newConsumer = ScrollSync.ConsumerToken()
        sync.registerConsumer(oldConsumer, for: .render)
        var state = readyState(
            sync: sync,
            positions: [
                position(0...4, y: 0, height: 100),
                position(5...9, y: 100, height: 100),
            ],
            geometry: geometry(y: 50, contentHeight: 200, viewportHeight: 50)
        )

        guard case .publishUserLine = state.reduce(
            .interactionBegan,
            sync: sync,
            consumer: oldConsumer
        ) else {
            return XCTFail("Expected the original render consumer to begin interaction")
        }
        XCTAssertEqual(sync.interactionDriver, .render)

        sync.registerConsumer(newConsumer, for: .render)
        XCTAssertEqual(sync.interactionDriver, .none)
        XCTAssertEqual(
            state.reduce(.interactionEnded, sync: sync, consumer: oldConsumer),
            .wait
        )

        guard case .publishUserLine = state.reduce(
            .interactionBegan,
            sync: sync,
            consumer: newConsumer
        ) else {
            return XCTFail("Expected the active render consumer to publish")
        }
        XCTAssertEqual(sync.interactionDriver, .render)
    }

    func testRegisteredRenderConsumerCanPullCommandPublishedWhileNoConsumerExisted() throws {
        let sync = ScrollSync(lineCount: 10)
        let sourceCommand = try XCTUnwrap(sync.publish(sourceLine: 6, from: .source))
        let consumer = ScrollSync.ConsumerToken()
        var state = readyState(
            sync: sync,
            positions: [
                position(0...4, y: 0, height: 100),
                position(5...9, y: 100, height: 100),
            ],
            geometry: geometry(y: 0, contentHeight: 200, viewportHeight: 50)
        )

        sync.registerConsumer(consumer, for: .render)
        let reserved = try XCTUnwrap(sync.reservedCommand(for: .render, consumer: consumer))

        guard case let .beginSourceApplication(command, _) = state.reduce(
            .sourceCommand(reserved),
            sync: sync,
            consumer: consumer
        ) else {
            return XCTFail("Expected the registered render consumer to apply the waiting command")
        }
        XCTAssertEqual(command, sourceCommand)
        XCTAssertEqual(sync.pendingApplicationID(for: .render), sourceCommand.id)
    }

    private func readyState(
        sync: ScrollSync,
        positions: [MarkdownSourcePosition],
        geometry: RenderScrollGeometry
    ) -> MarkdownRenderSyncState {
        var state = MarkdownRenderSyncState(
            documentRevision: sync.documentRevision,
            lineCount: sync.lineCount
        )
        _ = state.reduce(
            .positionsChanged(positions, documentRevision: sync.documentRevision),
            sync: sync
        )
        _ = state.reduce(.geometryChanged(geometry), sync: sync)
        return state
    }

    private func makeSync(documentRevision: Int, lineCount: Int) -> ScrollSync {
        let sync = ScrollSync(lineCount: lineCount)
        for _ in 0..<documentRevision {
            sync.updateDocument(lineCount: lineCount)
        }
        return sync
    }

    private func geometry(
        y: CGFloat,
        contentHeight: CGFloat,
        viewportHeight: CGFloat
    ) -> RenderScrollGeometry {
        RenderScrollGeometry(
            offsetY: y,
            contentHeight: contentHeight,
            viewportHeight: viewportHeight
        )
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

/// Drives the real preview offscreen the way Split mode does, and pins how
/// much work a scroll frame may redo.
///
/// In Split mode every scroll frame rewrites the view's sync state and
/// re-evaluates `body`. Before the render cache each evaluation re-parsed the
/// whole document and re-ran tree-sitter for every code block (16 body
/// evaluations used to cost 320 highlights for a 20-block document).
@MainActor
final class RenderedMarkdownPerfTests: XCTestCase {
    private var window: NSWindow?

    override func tearDown() async throws {
        window?.close()
        window = nil
    }

    private func spin(_ seconds: TimeInterval = 0.1) {
        RunLoop.main.run(until: Date().addingTimeInterval(seconds))
    }

    /// A document shaped like a real README: prose plus `blocks` fenced
    /// Swift snippets, each with distinct code. `changedBlock` (0-based) gets
    /// a different type name.
    static func document(codeBlockCount blocks: Int, changedBlock: Int? = nil) -> String {
        var parts: [String] = ["# Bench", "", "Intro prose.", ""]
        for index in 0..<blocks {
            let name = index == changedBlock ? "Changed" : "Sample\(index)"
            parts.append("Section \(index)")
            parts.append("""
            ```swift
            struct \(name)<Value: Hashable> {
                private var storage: [Value] = []
                mutating func push(_ value: Value) { storage.append(value) }
                func contains(_ value: Value) -> Bool { storage.contains(value) }
            }
            ```
            """)
            parts.append("More prose that explains the sample above in detail.")
            parts.append("")
        }
        return parts.joined(separator: "\n")
    }

    /// Lets a test swap the document, as the viewer's debounce does.
    private final class PreviewDocument: ObservableObject {
        @Published var text: String
        init(_ text: String) { self.text = text }
    }

    private struct PreviewHost: View {
        @ObservedObject var document: PreviewDocument
        let sync: ScrollSync
        var body: some View {
            RenderedMarkdownView(content: document.text, scrollSync: sync)
        }
    }

    private struct Hosted {
        let document: PreviewDocument
        let sync: ScrollSync
        let theme: ThemeManager
    }

    private func host(_ content: String) -> Hosted {
        let document = PreviewDocument(content)
        let sync = ScrollSync(lineCount: MarkdownDocumentMetrics.logicalLineCount(in: content))
        let theme = ThemeManager(appearance: .light, systemAppearance: NSAppearance(named: .aqua))
        let root = PreviewHost(document: document, sync: sync)
            .environment(theme)
        let hosted = NSWindow(
            contentRect: NSRect(x: -10_000, y: -10_000, width: 600, height: 400),
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        hosted.isReleasedWhenClosed = false
        hosted.contentView = NSHostingView(rootView: root)
        hosted.orderFrontRegardless()
        window = hosted
        spin(0.5)
        return Hosted(document: document, sync: sync, theme: theme)
    }

    /// Simulates `count` editor-driven scroll frames.
    private func scrollEditor(by frames: Int, sync: ScrollSync) {
        for frame in 0..<frames {
            sync.publish(sourceLine: CGFloat(frame + 1), from: .source)
            spin(0.05)
        }
    }

    /// Scroll frames must re-run `body` (that is how the view applies a new
    /// target offset) but must not re-parse the document or re-highlight any
    /// code block: nothing they depend on changed.
    func testScrollFramesNeitherReparseNorRehighlight() {
        let hosted = host(Self.document(codeBlockCount: 20))
        spin(0.2)
        let bodies0 = RenderedMarkdownView.debugBodyCount
        let highlights0 = TreeSitterCodeHighlighter.debugAttributedCallCount
        let parses0 = MarkdownRenderCache.debugTotalParseCount

        let started = Date()
        scrollEditor(by: 10, sync: hosted.sync)
        print(String(format: "PERF scroll frames=10 elapsed=%.3fs", Date().timeIntervalSince(started)))

        XCTAssertGreaterThanOrEqual(
            RenderedMarkdownView.debugBodyCount - bodies0, 10,
            "each frame must reach `body`, or the test proves nothing")
        XCTAssertEqual(
            MarkdownRenderCache.debugTotalParseCount - parses0, 0,
            "10 scroll frames must not re-parse the document")
        XCTAssertEqual(
            TreeSitterCodeHighlighter.debugAttributedCallCount - highlights0, 0,
            "10 scroll frames must not run tree-sitter again")
    }

    /// The parse memo belongs to one preview: an unchanged document is never
    /// re-parsed, a changed one is parsed exactly once.
    func testRenderCacheParsesOnlyWhenDocumentChanges() {
        let cache = MarkdownRenderCache()
        let first = cache.content(for: "# One\n\n```swift\nlet a = 1\n```")
        XCTAssertEqual(cache.debugParseCount, 1)
        for _ in 0..<16 {
            XCTAssertEqual(cache.content(for: "# One\n\n```swift\nlet a = 1\n```"), first)
        }
        XCTAssertEqual(cache.debugParseCount, 1, "unchanged source must be served from the cache")

        let second = cache.content(for: "# Two")
        XCTAssertEqual(cache.debugParseCount, 2)
        XCTAssertEqual(second.renderPlainText(), "Two")
        XCTAssertNotEqual(first, second)
    }

    /// The code highlighter is rebuilt only when the theme's colors change, so
    /// SwiftUI's environment value stays identical across unrelated re-renders.
    func testRenderCacheRebuildsHighlighterOnlyForNewThemeColors() {
        let cache = MarkdownRenderCache()
        let theme = ThemeManager(appearance: .light, systemAppearance: NSAppearance(named: .aqua))
        let light = cache.codeHighlighter(for: theme.activeTheme, font: .body)
        for _ in 0..<16 {
            XCTAssertEqual(cache.codeHighlighter(for: theme.activeTheme, font: .body), light)
        }

        theme.setAppearance(.dark)
        let dark = cache.codeHighlighter(for: theme.activeTheme, font: .body)
        XCTAssertNotEqual(dark, light, "new capture colors must produce a new highlighter")
        XCTAssertEqual(cache.codeHighlighter(for: theme.activeTheme, font: .body), dark)
    }

    /// A new document revision rebuilds MarkdownUI's whole subtree (the `.id`
    /// changes), so every code block asks to be highlighted again. Only the
    /// block whose text changed may actually run tree-sitter.
    func testDocumentRevisionRehighlightsOnlyChangedBlocks() {
        let hosted = host(Self.document(codeBlockCount: 20))
        spin(0.2)
        let highlights0 = TreeSitterCodeHighlighter.debugAttributedCallCount

        let edited = Self.document(codeBlockCount: 20, changedBlock: 10)
        hosted.document.text = edited
        hosted.sync.updateDocument(lineCount: MarkdownDocumentMetrics.logicalLineCount(in: edited))
        spin(0.5)

        XCTAssertEqual(
            TreeSitterCodeHighlighter.debugAttributedCallCount - highlights0, 1,
            "one changed code block must cost exactly one highlight pass")
    }

    /// A theme switch changes every capture color, so every block must be
    /// re-highlighted with the new palette — the cache must not hide it.
    func testThemeChangeRehighlightsWithNewColors() {
        let hosted = host(Self.document(codeBlockCount: 5))
        spin(0.2)
        let highlights0 = TreeSitterCodeHighlighter.debugAttributedCallCount

        hosted.theme.setAppearance(.dark)
        spin(0.5)

        XCTAssertEqual(
            TreeSitterCodeHighlighter.debugAttributedCallCount - highlights0, 5,
            "a new theme must re-highlight every code block")
    }
}
