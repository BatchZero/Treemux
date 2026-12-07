//
//  PaneHeaderPresentationTests.swift
//  TreemuxTests
//

import XCTest
@testable import Treemux

final class PaneHeaderPresentationTests: XCTestCase {

    // MARK: - Title & Icon Resolution

    func testShellWithPathOnlyTitleFallsBackToShellName() {
        let presentation = PaneHeaderPresentation.resolve(
            rawTitle: "/Users/yanu/Documents/code/Terminal/treemux",
            displayTitle: "~/Documents/code/Terminal/treemux",
            tool: nil,
            foregroundProcessName: "-zsh",
            reportedWorkingDirectory: "/Users/yanu/Documents/code/Terminal/treemux",
            preferredWorkingDirectory: "/Users/yanu",
            homeDirectory: "/Users/yanu"
        )

        XCTAssertEqual(presentation.icon, .symbol("terminal"))
        XCTAssertEqual(presentation.title, "zsh")
        XCTAssertEqual(presentation.displayPath, "~/Documents/code/Terminal/treemux")
        XCTAssertEqual(presentation.fullPath, "/Users/yanu/Documents/code/Terminal/treemux")
    }

    func testAgentToolUsesAgentIconAndDisplayNameWhenTitleIsPath() {
        let presentation = PaneHeaderPresentation.resolve(
            rawTitle: "~/Documents/code/Terminal/treemux",
            displayTitle: "~/Documents/code/Terminal/treemux",
            tool: .antigravity,
            foregroundProcessName: "agy",
            reportedWorkingDirectory: "/Users/yanu/Documents/code/Terminal/treemux",
            preferredWorkingDirectory: nil,
            homeDirectory: "/Users/yanu"
        )

        XCTAssertEqual(presentation.icon, .agent(.antigravity))
        XCTAssertEqual(presentation.title, "Antigravity")
        XCTAssertEqual(presentation.displayPath, "~/Documents/code/Terminal/treemux")
    }

    func testGitToolResolvesBranchIconAndPreservesCustomTitle() {
        let presentation = PaneHeaderPresentation.resolve(
            rawTitle: "Git Changes",
            displayTitle: "Git Changes",
            tool: nil,
            foregroundProcessName: "lazygit",
            reportedWorkingDirectory: "/Users/yanu/Documents/code/Terminal/treemux",
            preferredWorkingDirectory: nil,
            homeDirectory: "/Users/yanu"
        )

        XCTAssertEqual(presentation.icon, .symbol("arrow.triangle.branch"))
        XCTAssertEqual(presentation.title, "Git Changes")
        XCTAssertEqual(presentation.displayPath, "~/Documents/code/Terminal/treemux")
    }

    func testNonShellProcessUsesProcessSpecificIcons() {
        let cases: [(proc: String, expectedSymbol: String)] = [
            ("nvim", "doc.text"),
            ("ssh", "network"),
            ("htop", "gauge.with.dots.needle.bottom.50percent"),
            ("docker", "shippingbox"),
            ("tmux", "rectangle.split.2x2"),
            ("swift", "chevron.left.forwardslash.chevron.right"),
        ]

        for entry in cases {
            let presentation = PaneHeaderPresentation.resolve(
                rawTitle: entry.proc,
                displayTitle: entry.proc,
                tool: nil,
                foregroundProcessName: entry.proc,
                reportedWorkingDirectory: "/Users/yanu",
                preferredWorkingDirectory: nil,
                homeDirectory: "/Users/yanu"
            )
            XCTAssertEqual(presentation.icon, .symbol(entry.expectedSymbol), entry.proc)
            XCTAssertEqual(presentation.title, entry.proc)
            XCTAssertEqual(presentation.displayPath, "~")
        }
    }

    func testUserAtHostPathTitleIsTreatedAsPathOnly() {
        let presentation = PaneHeaderPresentation.resolve(
            rawTitle: "yanu@mac: ~/Documents/code",
            displayTitle: "yanu@mac: ~/Documents/code",
            tool: nil,
            foregroundProcessName: "zsh",
            reportedWorkingDirectory: "/Users/yanu/Documents/code",
            preferredWorkingDirectory: nil,
            homeDirectory: "/Users/yanu"
        )

        XCTAssertEqual(presentation.title, "zsh")
        XCTAssertEqual(presentation.displayPath, "~/Documents/code")
    }

    // MARK: - Trailing Actions State (Rex Parity)

    func testSinglePaneDisablesMoveZoomCloseAndKeepsActionsVisible() {
        let state = PaneHeaderActionsState.resolve(
            isMultiPane: false,
            isZoomed: false,
            isFocused: true,
            isHeaderHovered: false,
            hasSplitRight: true,
            hasSplitDown: true,
            hasMoveToNewTab: true,
            hasToggleZoom: true
        )

        XCTAssertTrue(state.showsSplitAndMoveActions)
        XCTAssertTrue(state.canSplitRight)
        XCTAssertTrue(state.canSplitDown)
        XCTAssertFalse(state.canMoveToNewTab)
        XCTAssertFalse(state.canToggleZoom)
        XCTAssertFalse(state.canClose)
        XCTAssertTrue(state.showsActions)
    }

    func testMultiPaneFocusedEnablesAllFiveActionsAndShowsThem() {
        let state = PaneHeaderActionsState.resolve(
            isMultiPane: true,
            isZoomed: false,
            isFocused: true,
            isHeaderHovered: false,
            hasSplitRight: true,
            hasSplitDown: true,
            hasMoveToNewTab: true,
            hasToggleZoom: true
        )

        XCTAssertTrue(state.showsSplitAndMoveActions)
        XCTAssertTrue(state.canSplitRight)
        XCTAssertTrue(state.canSplitDown)
        XCTAssertTrue(state.canMoveToNewTab)
        XCTAssertTrue(state.canToggleZoom)
        XCTAssertTrue(state.canClose)
        XCTAssertTrue(state.showsActions)
    }

    func testMultiPaneUnfocusedHidesActionsUntilHovered() {
        let idle = PaneHeaderActionsState.resolve(
            isMultiPane: true,
            isZoomed: false,
            isFocused: false,
            isHeaderHovered: false,
            hasSplitRight: true,
            hasSplitDown: true,
            hasMoveToNewTab: true,
            hasToggleZoom: true
        )
        XCTAssertFalse(idle.showsActions)

        let hovered = PaneHeaderActionsState.resolve(
            isMultiPane: true,
            isZoomed: false,
            isFocused: false,
            isHeaderHovered: true,
            hasSplitRight: true,
            hasSplitDown: true,
            hasMoveToNewTab: true,
            hasToggleZoom: true
        )
        XCTAssertTrue(hovered.showsActions)
    }

    func testZoomedPaneHidesSplitAndMoveActionsAndKeepsRestoreAndCloseEnabled() {
        let state = PaneHeaderActionsState.resolve(
            isMultiPane: true,
            isZoomed: true,
            isFocused: true,
            isHeaderHovered: false,
            hasSplitRight: true,
            hasSplitDown: true,
            hasMoveToNewTab: true,
            hasToggleZoom: true
        )

        XCTAssertTrue(state.isZoomed)
        XCTAssertFalse(state.showsSplitAndMoveActions)
        XCTAssertFalse(state.canSplitRight)
        XCTAssertFalse(state.canSplitDown)
        XCTAssertFalse(state.canMoveToNewTab)
        XCTAssertTrue(state.canToggleZoom)
        XCTAssertTrue(state.canClose)
        XCTAssertTrue(state.showsActions)
    }

    // MARK: - Top-Left Drag Handle Affordance (Rex Parity)

    func testDragAffordanceStaysInactiveWhenPaneCannotBeDragged() {
        let state = PaneHeaderDragAffordanceState.resolve(
            canDrag: false,
            isTitleHovered: true,
            isBeingDragged: false,
            isAnotherPaneDragging: false
        )

        XCTAssertFalse(state.showsDragIcon)
        XCTAssertFalse(state.showsHandleSurface)
        XCTAssertFalse(state.isPressedSurface)
        XCTAssertFalse(state.emphasizesTitle)
        XCTAssertFalse(state.showsOpenHandCursor)
    }

    func testDragAffordanceAtRestRegistersOpenHandCursorWithoutHoverChrome() {
        let state = PaneHeaderDragAffordanceState.resolve(
            canDrag: true,
            isTitleHovered: false,
            isBeingDragged: false,
            isAnotherPaneDragging: false
        )

        XCTAssertFalse(state.showsDragIcon)
        XCTAssertFalse(state.showsHandleSurface)
        XCTAssertFalse(state.isPressedSurface)
        XCTAssertFalse(state.emphasizesTitle)
        XCTAssertTrue(state.showsOpenHandCursor)
    }

    func testDragAffordanceOnHoverShowsMoveIconCapsuleAndEmphasizesTitle() {
        let state = PaneHeaderDragAffordanceState.resolve(
            canDrag: true,
            isTitleHovered: true,
            isBeingDragged: false,
            isAnotherPaneDragging: false
        )

        XCTAssertTrue(state.showsDragIcon)
        XCTAssertTrue(state.showsHandleSurface)
        XCTAssertFalse(state.isPressedSurface)
        XCTAssertTrue(state.emphasizesTitle)
        XCTAssertTrue(state.showsOpenHandCursor)
    }

    func testDragAffordanceWhileDraggingSourceUsesPressedCapsuleAndDefersCursor() {
        let state = PaneHeaderDragAffordanceState.resolve(
            canDrag: true,
            isTitleHovered: false,
            isBeingDragged: true,
            isAnotherPaneDragging: false
        )

        XCTAssertTrue(state.showsDragIcon)
        XCTAssertTrue(state.showsHandleSurface)
        XCTAssertTrue(state.isPressedSurface)
        XCTAssertTrue(state.emphasizesTitle)
        XCTAssertFalse(state.showsOpenHandCursor)
    }

    func testDragAffordanceSuppressesHoverWhileAnotherPaneIsDragging() {
        let state = PaneHeaderDragAffordanceState.resolve(
            canDrag: true,
            isTitleHovered: true,
            isBeingDragged: false,
            isAnotherPaneDragging: true
        )

        XCTAssertFalse(state.showsDragIcon)
        XCTAssertFalse(state.showsHandleSurface)
        XCTAssertFalse(state.isPressedSurface)
        XCTAssertFalse(state.emphasizesTitle)
        XCTAssertFalse(state.showsOpenHandCursor)
    }

    // MARK: - Session Controller Zoom Guard

    @MainActor
    func testSinglePaneToggleZoomIsNoOp() {
        let controller = WorkspaceSessionController(workingDirectory: "/tmp")
        defer { controller.terminateAll() }

        controller.toggleZoom()
        XCTAssertNil(controller.zoomedPaneID)

        let onlyPaneID = controller.layout.paneIDs[0]
        controller.toggleZoom(for: onlyPaneID)
        XCTAssertNil(controller.zoomedPaneID)
    }

    @MainActor
    func testMultiPaneToggleZoomForSpecificPaneFocusesAndToggles() {
        let controller = WorkspaceSessionController(workingDirectory: "/tmp")
        defer { controller.terminateAll() }

        let firstPaneID = controller.layout.paneIDs[0]
        controller.splitPane(firstPaneID, axis: .horizontal)
        XCTAssertEqual(controller.layout.paneIDs.count, 2)

        controller.toggleZoom(for: firstPaneID)
        XCTAssertEqual(controller.zoomedPaneID, firstPaneID)
        XCTAssertEqual(controller.focusedPaneID, firstPaneID)

        controller.toggleZoom(for: firstPaneID)
        XCTAssertNil(controller.zoomedPaneID)
    }

    @MainActor
    func testFocusingAnotherPaneExitsZoomWhileFocusingZoomedPanePreservesZoom() {
        let controller = WorkspaceSessionController(workingDirectory: "/tmp")
        defer { controller.terminateAll() }

        let firstPaneID = controller.layout.paneIDs[0]
        controller.splitPane(firstPaneID, axis: .horizontal)
        let secondPaneID = controller.layout.paneIDs[1]

        controller.toggleZoom(for: firstPaneID)
        XCTAssertEqual(controller.zoomedPaneID, firstPaneID)
        XCTAssertEqual(controller.focusedPaneID, firstPaneID)

        // Re-focusing the already-zoomed pane preserves zoom.
        var stateChanges = 0
        controller.onPaneStateChanged = { stateChanges += 1 }
        controller.focus(firstPaneID)
        XCTAssertEqual(controller.zoomedPaneID, firstPaneID)
        XCTAssertEqual(controller.focusedPaneID, firstPaneID)
        XCTAssertEqual(stateChanges, 0)

        // Focusing a different pane exits zoom and moves focus to that pane.
        controller.focus(secondPaneID)
        XCTAssertNil(controller.zoomedPaneID)
        XCTAssertEqual(controller.focusedPaneID, secondPaneID)
        XCTAssertEqual(stateChanges, 1)

        // Focus navigation shortcuts also exit zoom when leaving the zoomed pane.
        controller.toggleZoom(for: firstPaneID)
        XCTAssertEqual(controller.zoomedPaneID, firstPaneID)
        controller.focusNext()
        XCTAssertNil(controller.zoomedPaneID)
        XCTAssertEqual(controller.focusedPaneID, secondPaneID)

        controller.toggleZoom(for: secondPaneID)
        XCTAssertEqual(controller.zoomedPaneID, secondPaneID)
        controller.focusPrevious()
        XCTAssertNil(controller.zoomedPaneID)
        XCTAssertEqual(controller.focusedPaneID, firstPaneID)

        controller.toggleZoom(for: firstPaneID)
        XCTAssertEqual(controller.zoomedPaneID, firstPaneID)
        controller.focusDirection(.right)
        XCTAssertNil(controller.zoomedPaneID)
        XCTAssertEqual(controller.focusedPaneID, secondPaneID)
    }

    // MARK: - Surface Size Guard

    func testSurfaceSizePolicyRejectsZeroAndDegenerateSizes() {
        XCTAssertNil(
            TreemuxGhosttySurfaceSizePolicy.resolvedBackingSize(
                bounds: .zero,
                backingBounds: .zero,
                isAttachedToWindow: true
            )
        )
        XCTAssertNil(
            TreemuxGhosttySurfaceSizePolicy.resolvedBackingSize(
                bounds: CGRect(x: 0, y: 0, width: 12, height: 400),
                backingBounds: CGRect(x: 0, y: 0, width: 24, height: 800),
                isAttachedToWindow: true
            )
        )
        XCTAssertNil(
            TreemuxGhosttySurfaceSizePolicy.resolvedBackingSize(
                bounds: CGRect(x: 0, y: 0, width: 500, height: 400),
                backingBounds: CGRect(x: 0, y: 0, width: 1000, height: 800),
                isAttachedToWindow: false
            )
        )
    }

    func testSurfaceSizePolicyAcceptsValidAttachedOrInitialSize() {
        let attached = TreemuxGhosttySurfaceSizePolicy.resolvedBackingSize(
            bounds: CGRect(x: 0, y: 0, width: 420.5, height: 310.2),
            backingBounds: CGRect(x: 0, y: 0, width: 841, height: 620.4),
            isAttachedToWindow: true
        )
        XCTAssertEqual(attached, .init(width: 841, height: 620))

        let initial = TreemuxGhosttySurfaceSizePolicy.resolvedBackingSize(
            bounds: CGRect(x: 0, y: 0, width: 800, height: 600),
            backingBounds: CGRect(x: 0, y: 0, width: 1600, height: 1200),
            isAttachedToWindow: false,
            allowDetachedInitialSync: true
        )
        XCTAssertEqual(initial, .init(width: 1600, height: 1200))
    }

    func testAgentRawCommandInvocationTitleFallsBackToCleanToolName() {
        let presentation = PaneHeaderPresentation.resolve(
            rawTitle: "agy --dangerously-skip-permissions",
            displayTitle: "agy --dangerously-skip-permissions",
            tool: .antigravity,
            foregroundProcessName: "agy",
            reportedWorkingDirectory: "/Users/yanu",
            preferredWorkingDirectory: nil,
            homeDirectory: "/Users/yanu"
        )

        XCTAssertEqual(presentation.icon, .agent(.antigravity))
        XCTAssertEqual(presentation.title, "Antigravity")
    }

    func testWorkspaceTabPresentationShowsAllDistinctProgramAndAgentIcons() {
        let codexPane = PaneHeaderPresentation(
            icon: .agent(.codex),
            title: "Codex",
            displayPath: "~",
            fullPath: "/Users/yanu"
        )
        let mixedTab = WorkspaceTabPresentation.resolve(
            kind: .terminal,
            storedTitle: "zsh",
            isManuallyNamed: false,
            focusedPane: codexPane,
            paneIcons: [
                .symbol("arrow.triangle.branch"),
                .agent(.codex),
                .agent(.pi),
                .symbol("terminal"),
            ]
        )
        XCTAssertEqual(mixedTab.title, "Codex")
        XCTAssertEqual(
            mixedTab.icon,
            .icons([.symbol("arrow.triangle.branch"), .agent(.codex), .agent(.pi)])
        )

        let manualTab = WorkspaceTabPresentation.resolve(
            kind: .terminal,
            storedTitle: "Deploy",
            isManuallyNamed: true,
            focusedPane: codexPane,
            paneIcons: [.agent(.codex)]
        )
        XCTAssertEqual(manualTab.title, "Deploy")

        let gitPane = PaneHeaderPresentation(
            icon: .symbol("arrow.triangle.branch"),
            title: "Git Changes",
            displayPath: "~/code",
            fullPath: "/Users/yanu/code"
        )
        let gitTab = WorkspaceTabPresentation.resolve(
            kind: .terminal,
            storedTitle: "zsh",
            isManuallyNamed: false,
            focusedPane: gitPane,
            paneIcons: [.symbol("arrow.triangle.branch")]
        )
        XCTAssertEqual(gitTab.title, "Git Changes")
        XCTAssertEqual(gitTab.icon, .symbol("arrow.triangle.branch"))
    }

    // MARK: - Worktree Current Indicator Role

    func testWorktreeHighlightRoleAvoidsRedundantCurrentPillWhenSelected() {
        XCTAssertEqual(
            WorktreeRowHighlightRole.resolve(
                isSelected: true,
                isCurrentWorktree: true,
                isParentWorkspaceSelected: false
            ),
            .selectedDirectly
        )
        XCTAssertEqual(
            WorktreeRowHighlightRole.resolve(
                isSelected: false,
                isCurrentWorktree: true,
                isParentWorkspaceSelected: true
            ),
            .activeUnderSelectedParent
        )
        XCTAssertEqual(
            WorktreeRowHighlightRole.resolve(
                isSelected: false,
                isCurrentWorktree: true,
                isParentWorkspaceSelected: false
            ),
            .passive
        )
        XCTAssertEqual(
            WorktreeRowHighlightRole.resolve(
                isSelected: false,
                isCurrentWorktree: false,
                isParentWorkspaceSelected: true
            ),
            .passive
        )
    }

    // MARK: - Window Chrome Collapse Math

    func testWindowChromeLayoutMathKeepsDetailFlushWhenSidebarOpenAndParksWhenCollapsed() {
        let leadingInset: CGFloat = 76
        let expectedTrailing = WindowChromeLayoutMath.collapsedChromeTrailingX(leadingInset: leadingInset)

        // Sidebar open (detail starts at 240pt): flush 8pt leading inset, accessory hidden.
        XCTAssertEqual(
            WindowChromeLayoutMath.detailTopBarLeadingInset(detailMinX: 240, leadingInset: leadingInset),
            Spacing.p8
        )
        XCTAssertEqual(
            WindowChromeLayoutMath.collapsedAccessoryProgress(
                detailMinX: 240,
                leadingInset: leadingInset,
                isSidebarCollapsed: false
            ),
            0
        )

        // Sidebar collapsed (detail starts at 0pt): inset clears the fixed top-leading chrome, accessory fully shown.
        XCTAssertEqual(
            WindowChromeLayoutMath.detailTopBarLeadingInset(detailMinX: 0, leadingInset: leadingInset),
            expectedTrailing
        )
        XCTAssertEqual(
            WindowChromeLayoutMath.collapsedAccessoryProgress(
                detailMinX: 0,
                leadingInset: leadingInset,
                isSidebarCollapsed: true
            ),
            1
        )
    }

    // MARK: - Synthetic PID Filtering

    func testPaneHeaderRejectsSyntheticPIDFallbackLabel() {
        let presentation = PaneHeaderPresentation.resolve(
            rawTitle: "~",
            displayTitle: "~",
            tool: nil,
            foregroundProcessName: "pid 28114",
            reportedWorkingDirectory: "/Users/yanu",
            preferredWorkingDirectory: "/Users/yanu",
            homeDirectory: "/Users/yanu"
        )
        XCTAssertEqual(presentation.title, "~")

        let emptyTitlePresentation = PaneHeaderPresentation.resolve(
            rawTitle: "",
            displayTitle: "",
            tool: nil,
            foregroundProcessName: "pid 27915",
            reportedWorkingDirectory: "/Users/yanu",
            preferredWorkingDirectory: "/Users/yanu",
            homeDirectory: "/Users/yanu"
        )
        XCTAssertEqual(emptyTitlePresentation.title, "zsh")

        // Real binaries that merely start with "pid" must not be stripped.
        let realBinary = PaneHeaderPresentation.resolve(
            rawTitle: "~",
            displayTitle: "~",
            tool: nil,
            foregroundProcessName: "pidstat",
            reportedWorkingDirectory: "/Users/yanu",
            preferredWorkingDirectory: "/Users/yanu",
            homeDirectory: "/Users/yanu"
        )
        XCTAssertEqual(realBinary.title, "pidstat")
    }

    @MainActor
    func testShellSessionIgnoresNamelessDeadForegroundPIDAndClearsStaleOnPrompt() {
        let session = ShellSession(
            backendConfiguration: .localShell(LocalShellConfig(shellPath: "/bin/zsh", arguments: [])),
            preferredWorkingDirectory: "/tmp"
        )
        let deadPID: Int32 = 999_999

        // A nameless foregroundChanged for an already-exited PID must not fabricate "pid <n>".
        session.applyDaemonEvent(DaemonEventMessage(
            type: .foregroundChanged,
            timestamp: Date(),
            sessionID: UUID(),
            foregroundPID: deadPID,
            foregroundName: nil
        ))
        XCTAssertNil(session.activity.foregroundProcess)

        // A stale dead foreground process is cleared once promptStarted arrives.
        session.applyDaemonEvent(DaemonEventMessage(
            type: .foregroundChanged,
            timestamp: Date(),
            sessionID: UUID(),
            foregroundPID: deadPID,
            foregroundName: "curl"
        ))
        XCTAssertEqual(session.activity.foregroundProcess?.name, "curl")

        session.applyDaemonEvent(DaemonEventMessage(
            type: .promptStarted,
            timestamp: Date(),
            sessionID: UUID()
        ))
        XCTAssertNil(session.activity.foregroundProcess)
    }
}
