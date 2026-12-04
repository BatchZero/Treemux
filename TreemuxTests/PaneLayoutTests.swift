import AppKit
import XCTest
@testable import Treemux

final class PaneLayoutTests: XCTestCase {

    @MainActor
    func testOlderTerminalContainerCannotReclaimViewAfterTransfer() {
        let terminalView = NSView()
        let olderContainer = TerminalViewContainer()
        let newerContainer = TerminalViewContainer()

        olderContainer.attach(terminalView, restoreFocus: false)
        newerContainer.attach(terminalView, restoreFocus: false)
        olderContainer.attach(terminalView, restoreFocus: false)

        XCTAssertTrue(terminalView.superview === newerContainer)
    }

    @MainActor
    func testTerminalContainersPreserveBothViewsDuringCrossSwap() {
        let paneAView = NSView()
        let paneBView = NSView()
        let leftContainer = TerminalViewContainer()
        let rightContainer = TerminalViewContainer()

        leftContainer.attach(paneAView, restoreFocus: false)
        rightContainer.attach(paneBView, restoreFocus: false)
        leftContainer.attach(paneBView, restoreFocus: false)
        rightContainer.attach(paneAView, restoreFocus: false)

        XCTAssertTrue(paneAView.superview === rightContainer)
        XCTAssertTrue(paneBView.superview === leftContainer)
    }

    func testSinglePaneLayout() throws {
        let paneID = UUID()
        let layout = SessionLayoutNode.pane(PaneLeaf(paneID: paneID))
        XCTAssertEqual(layout.paneIDs, [paneID])
    }

    func testSplitLayoutContainsBothPanes() throws {
        let left = UUID()
        let right = UUID()
        let layout = SessionLayoutNode.split(PaneSplitNode(
            axis: .horizontal,
            fraction: 0.5,
            first: .pane(PaneLeaf(paneID: left)),
            second: .pane(PaneLeaf(paneID: right))
        ))
        XCTAssertEqual(Set(layout.paneIDs), Set([left, right]))
    }

    func testLayoutCodableRoundTrip() throws {
        let left = UUID()
        let right = UUID()
        let layout = SessionLayoutNode.split(PaneSplitNode(
            axis: .vertical,
            fraction: 0.3,
            first: .pane(PaneLeaf(paneID: left)),
            second: .pane(PaneLeaf(paneID: right))
        ))
        let data = try JSONEncoder().encode(layout)
        let decoded = try JSONDecoder().decode(SessionLayoutNode.self, from: data)
        XCTAssertEqual(decoded.paneIDs.count, 2)
        XCTAssertTrue(decoded.paneIDs.contains(left))
        XCTAssertTrue(decoded.paneIDs.contains(right))
    }

    func testRemovePaneFromSplit() throws {
        let left = UUID()
        let right = UUID()
        var layout = SessionLayoutNode.split(PaneSplitNode(
            axis: .horizontal,
            fraction: 0.5,
            first: .pane(PaneLeaf(paneID: left)),
            second: .pane(PaneLeaf(paneID: right))
        ))
        layout.removePane(left)
        XCTAssertEqual(layout.paneIDs, [right])
    }

    func testCenterDropSwapsPanePositionsWithoutChangingSplit() throws {
        let left = UUID()
        let right = UUID()
        let splitID = UUID()
        var layout = SessionLayoutNode.split(PaneSplitNode(
            id: splitID,
            axis: .horizontal,
            fraction: 0.35,
            first: .pane(PaneLeaf(paneID: left)),
            second: .pane(PaneLeaf(paneID: right))
        ))

        XCTAssertTrue(layout.rearrangePane(left, relativeTo: right, dropZone: .center))
        XCTAssertEqual(layout.paneIDs, [right, left])
        guard case .split(let split) = layout else {
            return XCTFail("expected split layout")
        }
        XCTAssertEqual(split.id, splitID)
        XCTAssertEqual(split.axis, .horizontal)
        XCTAssertEqual(split.fraction, 0.35, accuracy: 0.001)
    }

    func testEdgeDropRemovesSourceThenSplitsTargetOnRequestedSide() throws {
        let paneA = UUID()
        let paneB = UUID()
        let paneC = UUID()
        var layout = SessionLayoutNode.split(PaneSplitNode(
            axis: .horizontal,
            first: .pane(PaneLeaf(paneID: paneA)),
            second: .split(PaneSplitNode(
                axis: .vertical,
                first: .pane(PaneLeaf(paneID: paneB)),
                second: .pane(PaneLeaf(paneID: paneC))
            ))
        ))

        XCTAssertTrue(layout.rearrangePane(paneC, relativeTo: paneA, dropZone: .left))
        XCTAssertEqual(layout.paneIDs, [paneC, paneA, paneB])
        guard case .split(let root) = layout,
              case .split(let movedSplit) = root.first else {
            return XCTFail("expected source to split the target leaf")
        }
        XCTAssertEqual(root.axis, .horizontal)
        XCTAssertEqual(movedSplit.axis, .horizontal)
        XCTAssertEqual(movedSplit.first.paneIDs, [paneC])
        XCTAssertEqual(movedSplit.second.paneIDs, [paneA])
    }

    func testEachEdgeDropUsesExpectedAxisAndOrder() throws {
        let cases: [(PaneDropZone, SplitAxis, Bool)] = [
            (.left, .horizontal, true),
            (.right, .horizontal, false),
            (.top, .vertical, true),
            (.bottom, .vertical, false),
        ]

        for (dropZone, expectedAxis, sourceComesFirst) in cases {
            let source = UUID()
            let target = UUID()
            var layout = SessionLayoutNode.split(PaneSplitNode(
                axis: .horizontal,
                first: .pane(PaneLeaf(paneID: source)),
                second: .pane(PaneLeaf(paneID: target))
            ))

            XCTAssertTrue(layout.rearrangePane(source, relativeTo: target, dropZone: dropZone))
            guard case .split(let split) = layout else {
                return XCTFail("expected split layout for \(dropZone)")
            }
            XCTAssertEqual(split.axis, expectedAxis)
            XCTAssertEqual(split.first.paneIDs, [sourceComesFirst ? source : target])
            XCTAssertEqual(split.second.paneIDs, [sourceComesFirst ? target : source])
        }
    }

    func testSelfDropLeavesLayoutUnchanged() throws {
        let paneA = UUID()
        let paneB = UUID()
        let original = SessionLayoutNode.split(PaneSplitNode(
            axis: .horizontal,
            first: .pane(PaneLeaf(paneID: paneA)),
            second: .pane(PaneLeaf(paneID: paneB))
        ))
        var layout = original

        XCTAssertFalse(layout.rearrangePane(paneA, relativeTo: paneA, dropZone: .bottom))
        XCTAssertEqual(layout, original)
    }

    func testDropZoneResolverUsesCenterAndNearestNormalizedEdge() {
        let size = CGSize(width: 200, height: 100)

        XCTAssertEqual(PaneDropZone.resolve(location: CGPoint(x: 100, y: 50), in: size), .center)
        XCTAssertEqual(PaneDropZone.resolve(location: CGPoint(x: 10, y: 50), in: size), .left)
        XCTAssertEqual(PaneDropZone.resolve(location: CGPoint(x: 190, y: 50), in: size), .right)
        XCTAssertEqual(PaneDropZone.resolve(location: CGPoint(x: 100, y: 5), in: size), .top)
        XCTAssertEqual(PaneDropZone.resolve(location: CGPoint(x: 100, y: 95), in: size), .bottom)
        XCTAssertEqual(PaneDropZone.resolve(location: CGPoint(x: 10, y: 10), in: size), .left)
    }

    @MainActor
    func testControllerRearrangePreservesSessionsAndFocusesDraggedPane() throws {
        let controller = WorkspaceSessionController(workingDirectory: "/tmp")
        defer { controller.terminateAll() }
        let sourcePaneID = try XCTUnwrap(controller.focusedPaneID)
        let sourceSession = controller.ensureSession(for: sourcePaneID)
        controller.splitPane(sourcePaneID, axis: .horizontal)
        let targetPaneID = try XCTUnwrap(controller.focusedPaneID)
        let targetSession = controller.ensureSession(for: targetPaneID)
        var callbackCount = 0
        controller.onPaneStateChanged = { callbackCount += 1 }

        XCTAssertTrue(controller.rearrangePane(
            sourcePaneID,
            relativeTo: targetPaneID,
            dropZone: .center
        ))

        XCTAssertTrue(controller.session(for: sourcePaneID) === sourceSession)
        XCTAssertTrue(controller.session(for: targetPaneID) === targetSession)
        XCTAssertEqual(controller.focusedPaneID, sourcePaneID)
        XCTAssertEqual(callbackCount, 1)
    }

    func testFractionClamping() throws {
        let node = PaneSplitNode(
            axis: .horizontal,
            fraction: 0.05,
            first: .pane(PaneLeaf(paneID: UUID())),
            second: .pane(PaneLeaf(paneID: UUID()))
        )
        XCTAssertGreaterThanOrEqual(node.clampedFraction, 0.12)
    }

    /// The trace a close leaves: `removePane` of the closed pane is what the
    /// tab looked like afterwards, which is what `WorkspaceModel.reopen` checks
    /// to put the pane back exactly; any later change breaks the match.
    func testRemovePaneLeavesTheLayoutACloseProduces() throws {
        let a = UUID(), b = UUID(), c = UUID()
        var layout = SessionLayoutNode.pane(PaneLeaf(paneID: a))
        XCTAssertTrue(layout.split(paneID: a, axis: .horizontal, newPaneID: b, fraction: 0.3))
        XCTAssertTrue(layout.split(paneID: b, axis: .vertical, newPaneID: c, fraction: 0.7))
        XCTAssertEqual(layout.paneIDs, [a, b, c])

        var afterClose = layout
        afterClose.removePane(b)
        XCTAssertEqual(afterClose.paneIDs, [a, c])
        XCTAssertNotEqual(afterClose, layout)

        var reopened = afterClose
        XCTAssertTrue(reopened.split(paneID: a, axis: .horizontal, newPaneID: b, fraction: 0.3))
        XCTAssertNotEqual(reopened, layout, "splitting again makes a new split id: only the recorded layout restores exactly")
    }

    func testReconnectPresentationStates() {
        XCTAssertEqual(
            TerminalReconnectControlState.resolve(isReconnecting: false, reconnectError: nil),
            .enabled
        )
        XCTAssertEqual(
            TerminalReconnectControlState.resolve(isReconnecting: true, reconnectError: nil),
            .reconnecting
        )
        XCTAssertEqual(
            TerminalReconnectControlState.resolve(isReconnecting: false, reconnectError: "failed"),
            .failed
        )
    }

    func testTerminalReconnectPresentationUsesThemeRoles() {
        XCTAssertEqual(TerminalReconnectPresentation.progressRole, .accent)
        XCTAssertEqual(TerminalReconnectPresentation.role(for: .retry), .accent)
        XCTAssertEqual(TerminalReconnectPresentation.role(for: .startShell), .secondaryText)
    }

    // MARK: - Autobalance & manual divider preservation

    func testAutobalanceDistributesThreeSameAxisSplitsIntoThirds() {
        let a = UUID(), b = UUID(), c = UUID()
        var layout = SessionLayoutNode.pane(PaneLeaf(paneID: a))
        XCTAssertTrue(layout.split(paneID: a, axis: .horizontal, newPaneID: b))
        XCTAssertTrue(layout.split(paneID: b, axis: .horizontal, newPaneID: c))

        layout.autobalance(respectingManual: true)

        guard case .split(let root) = layout,
              case .split(let inner) = root.second else {
            return XCTFail("expected nested horizontal splits")
        }
        XCTAssertEqual(root.fraction, 1.0 / 3.0, accuracy: 0.001)
        XCTAssertEqual(inner.fraction, 0.5, accuracy: 0.001)
    }

    func testAutobalancePreservesManualDividersWhileBalancingAutoDividers() {
        let a = UUID(), b = UUID(), c = UUID(), d = UUID()
        let rootID = UUID()
        let rightID = UUID()
        var layout = SessionLayoutNode.split(PaneSplitNode(
            id: rootID,
            axis: .horizontal,
            fraction: 0.65,
            first: .pane(PaneLeaf(paneID: a)),
            second: .split(PaneSplitNode(
                id: rightID,
                axis: .horizontal,
                fraction: 0.5,
                first: .pane(PaneLeaf(paneID: b)),
                second: .pane(PaneLeaf(paneID: c))
            )),
            isFractionManual: true
        ))

        XCTAssertTrue(layout.split(paneID: c, axis: .horizontal, newPaneID: d))
        layout.autobalance(respectingManual: true)

        guard case .split(let root) = layout,
              case .split(let right) = root.second,
              case .split(let rightmost) = right.second else {
            return XCTFail("expected nested horizontal splits")
        }
        // User-dragged root divider stays at 0.65; un-dragged right subtree balances into thirds.
        XCTAssertTrue(root.isFractionManual)
        XCTAssertEqual(root.fraction, 0.65, accuracy: 0.001)
        XCTAssertEqual(right.fraction, 1.0 / 3.0, accuracy: 0.001)
        XCTAssertEqual(rightmost.fraction, 0.5, accuracy: 0.001)

        // Explicit equalize clears manual flag and balances all four columns into quarters.
        layout.equalizeSplits()
        guard case .split(let balancedRoot) = layout else {
            return XCTFail("expected split root")
        }
        XCTAssertFalse(balancedRoot.isFractionManual)
        XCTAssertEqual(balancedRoot.fraction, 0.25, accuracy: 0.001)
    }

    func testResetSplitFractionClearsManualFlagAndRestoresWeightedRatio() {
        let a = UUID(), b = UUID(), c = UUID()
        let rootID = UUID()
        var layout = SessionLayoutNode.split(PaneSplitNode(
            id: rootID,
            axis: .horizontal,
            fraction: 0.72,
            first: .pane(PaneLeaf(paneID: a)),
            second: .split(PaneSplitNode(
                axis: .horizontal,
                fraction: 0.5,
                first: .pane(PaneLeaf(paneID: b)),
                second: .pane(PaneLeaf(paneID: c))
            )),
            isFractionManual: true
        ))

        XCTAssertTrue(layout.resetSplitFraction(splitID: rootID))
        guard case .split(let root) = layout else {
            return XCTFail("expected split root")
        }
        XCTAssertFalse(root.isFractionManual)
        XCTAssertEqual(root.fraction, 1.0 / 3.0, accuracy: 0.001)
    }

    func testOrthogonalSubtreeCountsAsSingleSlotAlongParentAxis() {
        let a = UUID(), b = UUID(), c = UUID()
        var layout = SessionLayoutNode.split(PaneSplitNode(
            axis: .horizontal,
            fraction: 0.2,
            first: .pane(PaneLeaf(paneID: a)),
            second: .split(PaneSplitNode(
                axis: .vertical,
                fraction: 0.5,
                first: .pane(PaneLeaf(paneID: b)),
                second: .pane(PaneLeaf(paneID: c))
            ))
        ))

        layout.autobalance(respectingManual: true)
        guard case .split(let root) = layout else {
            return XCTFail("expected split root")
        }
        // Left has 1 slot, right vertical stack counts as 1 horizontal slot → 50/50.
        XCTAssertEqual(root.fraction, 0.5, accuracy: 0.001)
    }

    func testSplitNodeCodableBackwardsCompatibilityWithoutManualKey() throws {
        let a = UUID(), b = UUID()
        let legacyJSON = """
        {
          "split": {
            "_0": {
              "id": "\(UUID().uuidString)",
              "axis": "horizontal",
              "fraction": 0.4,
              "first": { "pane": { "_0": { "paneID": "\(a.uuidString)" } } },
              "second": { "pane": { "_0": { "paneID": "\(b.uuidString)" } } }
            }
          }
        }
        """
        let decoded = try JSONDecoder().decode(SessionLayoutNode.self, from: Data(legacyJSON.utf8))
        guard case .split(let split) = decoded else {
            return XCTFail("expected split node")
        }
        XCTAssertFalse(split.isFractionManual)
        XCTAssertEqual(split.fraction, 0.4, accuracy: 0.001)
    }

    // MARK: - Root-edge rearrangement & Best Fit

    func testRearrangePaneToRootEdgeWrapsRemainingTreeAtRoot() {
        let a = UUID(), b = UUID(), c = UUID()
        var layout = SessionLayoutNode.split(PaneSplitNode(
            axis: .horizontal,
            first: .pane(PaneLeaf(paneID: a)),
            second: .split(PaneSplitNode(
                axis: .vertical,
                first: .pane(PaneLeaf(paneID: b)),
                second: .pane(PaneLeaf(paneID: c))
            ))
        ))

        XCTAssertTrue(layout.rearrangePane(c, toRootEdge: .bottom))
        guard case .split(let root) = layout,
              case .split(let topSplit) = root.first,
              case .pane(let bottomLeaf) = root.second else {
            return XCTFail("expected full-width bottom root split")
        }
        XCTAssertEqual(root.axis, .vertical)
        XCTAssertEqual(bottomLeaf.paneID, c)
        XCTAssertEqual(topSplit.axis, .horizontal)
        XCTAssertEqual(root.first.paneIDs, [a, b])
    }

    func testBestFitAxisChoosesLongerDimension() {
        XCTAssertEqual(SessionLayoutNode.bestFitAxis(for: CGSize(width: 800, height: 500)), .horizontal)
        XCTAssertEqual(SessionLayoutNode.bestFitAxis(for: CGSize(width: 500, height: 500)), .horizontal)
        XCTAssertEqual(SessionLayoutNode.bestFitAxis(for: CGSize(width: 400, height: 700)), .vertical)
    }

    // MARK: - Canvas geometry & drop-target resolution

    func testResolveDropTargetHitsRootEdgeAndHalfWidthPanePreview() throws {
        let a = UUID(), b = UUID(), c = UUID()
        let layout = SessionLayoutNode.split(PaneSplitNode(
            axis: .horizontal,
            fraction: 0.5,
            first: .pane(PaneLeaf(paneID: a)),
            second: .split(PaneSplitNode(
                axis: .vertical,
                fraction: 0.5,
                first: .pane(PaneLeaf(paneID: b)),
                second: .pane(PaneLeaf(paneID: c))
            ))
        ))
        let canvas = CGRect(x: 0, y: 0, width: 1000, height: 600)

        // Perimeter bottom edge triggers full-width root edge drop.
        let rootRes = try XCTUnwrap(PaneLayoutGeometry.resolveDropTarget(
            at: CGPoint(x: 500, y: 594),
            in: canvas,
            layout: layout,
            draggedPaneID: c
        ))
        XCTAssertEqual(rootRes.target, .rootEdge(.bottom))
        XCTAssertGreaterThan(rootRes.previewRect.width, 980)

        // Dropping near left side of pane A hits pane A's left zone with ~50% width of pane A.
        let leftRes = try XCTUnwrap(PaneLayoutGeometry.resolveDropTarget(
            at: CGPoint(x: 60, y: 300),
            in: canvas,
            layout: layout,
            draggedPaneID: c
        ))
        XCTAssertEqual(leftRes.target, .pane(paneID: a, zone: .left))
        let frames = PaneLayoutGeometry.paneFrames(for: layout, in: canvas)
        let aFrame = try XCTUnwrap(frames[a])
        XCTAssertEqual(leftRes.previewRect.width, (aFrame.width - 8) * 0.5 - 8, accuracy: 2)

        // Hovering over the dragged pane itself yields nil.
        XCTAssertNil(PaneLayoutGeometry.resolveDropTarget(
            at: CGPoint(x: 750, y: 450),
            in: canvas,
            layout: layout,
            draggedPaneID: c
        ))
    }

    @MainActor
    func testPaneDragCoordinatorResolvesTabTargetsAndCancelsCleanly() {
        let coordinator = PaneDragCoordinator()
        let sourceTabID = UUID()
        let targetTabID = UUID()
        let paneA = UUID()
        let paneB = UUID()
        let layout = SessionLayoutNode.split(PaneSplitNode(
            axis: .horizontal,
            first: .pane(PaneLeaf(paneID: paneA)),
            second: .pane(PaneLeaf(paneID: paneB))
        ))

        coordinator.tabBarFrame = CGRect(x: 0, y: 0, width: 800, height: 34)
        coordinator.canvasFrame = CGRect(x: 0, y: 38, width: 800, height: 500)
        coordinator.registerTabFrame(CGRect(x: 10, y: 3, width: 120, height: 28), for: sourceTabID, isTerminal: true)
        coordinator.registerTabFrame(CGRect(x: 136, y: 3, width: 120, height: 28), for: targetTabID, isTerminal: true)
        coordinator.newTabDropFrame = CGRect(x: 264, y: 3, width: 28, height: 28)

        coordinator.beginDrag(
            paneID: paneA,
            sourceTabID: sourceTabID,
            title: "zsh",
            cwd: "/tmp",
            tool: nil,
            at: CGPoint(x: 100, y: 60)
        )
        XCTAssertTrue(coordinator.isDragging)

        // Hover over another terminal tab -> merge into that tab.
        coordinator.updateDrag(
            location: CGPoint(x: 190, y: 16),
            layout: layout,
            canDetachToNewTab: true
        )
        XCTAssertEqual(coordinator.destination, .existingTab(tabID: targetTabID))

        // Hover over "+" button -> detach into new tab.
        coordinator.updateDrag(
            location: CGPoint(x: 278, y: 16),
            layout: layout,
            canDetachToNewTab: true
        )
        XCTAssertEqual(coordinator.destination, .newTab)

        // Cancel clears state and ignores subsequent gesture updates until mouse-up.
        coordinator.cancelDrag()
        XCTAssertFalse(coordinator.isDragging)
        XCTAssertNil(coordinator.destination)

        var committed = false
        coordinator.endDrag { _, _ in committed = true }
        XCTAssertFalse(committed)
    }

    // MARK: - Cross-tab pane transfers & controller actions

    @MainActor
    func testMovePaneToNewTabPreservesLiveSessionWithoutTerminating() throws {
        let workspace = WorkspaceModel(name: "Test", kind: .localTerminal)
        defer { workspace.terminateAllSessions() }

        let sourceTabID = try XCTUnwrap(workspace.activeTabID)
        let sourceCtrl = try XCTUnwrap(workspace.sessionController)
        let firstPaneID = try XCTUnwrap(sourceCtrl.focusedPaneID)
        sourceCtrl.splitPane(firstPaneID, axis: .horizontal)
        let secondPaneID = try XCTUnwrap(sourceCtrl.focusedPaneID)
        let secondSession = try XCTUnwrap(sourceCtrl.session(for: secondPaneID))

        let newTabID = try XCTUnwrap(workspace.movePaneToNewTab(paneID: secondPaneID, fromTabID: sourceTabID))
        XCTAssertEqual(workspace.tabs.count, 2)
        XCTAssertEqual(workspace.activeTabID, newTabID)
        XCTAssertEqual(sourceCtrl.layout.paneIDs, [firstPaneID])

        let newCtrl = try XCTUnwrap(workspace.existingController(forTabID: newTabID, worktreePath: workspace.activeWorktreePath))
        XCTAssertEqual(newCtrl.layout.paneIDs, [secondPaneID])
        XCTAssertTrue(newCtrl.session(for: secondPaneID) === secondSession)
    }

    @MainActor
    func testMoveSinglePaneTabIntoAnotherTabMergesAndRemovesEmptySourceTab() throws {
        let workspace = WorkspaceModel(name: "Test", kind: .localTerminal)
        defer { workspace.terminateAllSessions() }

        let tab1ID = try XCTUnwrap(workspace.activeTabID)
        let tab1Ctrl = try XCTUnwrap(workspace.sessionController)
        let pane1ID = try XCTUnwrap(tab1Ctrl.focusedPaneID)

        workspace.createTab()
        let tab2ID = try XCTUnwrap(workspace.activeTabID)
        let tab2Ctrl = try XCTUnwrap(workspace.sessionController)
        let pane2ID = try XCTUnwrap(tab2Ctrl.focusedPaneID)
        let pane2Session = try XCTUnwrap(tab2Ctrl.session(for: pane2ID))

        XCTAssertTrue(workspace.movePane(pane2ID, fromTabID: tab2ID, toTabID: tab1ID))
        XCTAssertEqual(workspace.tabs.count, 1)
        XCTAssertEqual(workspace.activeTabID, tab1ID)
        XCTAssertEqual(Set(tab1Ctrl.layout.paneIDs), Set([pane1ID, pane2ID]))
        XCTAssertTrue(tab1Ctrl.session(for: pane2ID) === pane2Session)
    }

    @MainActor
    func testControllerBestFitAndCloseOtherPanes() throws {
        let controller = WorkspaceSessionController(workingDirectory: "/tmp")
        defer { controller.terminateAll() }

        let p1 = try XCTUnwrap(controller.focusedPaneID)
        controller.lastMeasuredCanvasSize = CGSize(width: 400, height: 800)
        controller.splitPaneBestFit(p1)
        guard case .split(let firstSplit) = controller.layout else {
            return XCTFail("expected split")
        }
        XCTAssertEqual(firstSplit.axis, .vertical)

        let p2 = try XCTUnwrap(controller.focusedPaneID)
        controller.splitPane(p2, axis: .horizontal)
        XCTAssertEqual(controller.layout.paneIDs.count, 3)

        controller.closeOtherPanes(keeping: p1)
        XCTAssertEqual(controller.layout.paneIDs, [p1])
        XCTAssertEqual(controller.focusedPaneID, p1)
    }
}
