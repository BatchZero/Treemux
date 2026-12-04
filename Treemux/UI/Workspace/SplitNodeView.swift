//
//  SplitNodeView.swift
//  Treemux
//

import SwiftUI

/// Renders a `SessionLayoutNode` tree and participates in the canvas-wide
/// pane drag-and-drop session managed by `PaneDragCoordinator`.
struct SplitNodeView: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.paneDragCoordinator) private var inheritedDragCoordinator
    let sessionController: WorkspaceSessionController
    let node: SessionLayoutNode
    var onClosePane: (UUID) -> Void
    /// Hosts without a tab bar (the detached single-worktree window) have no
    /// other place to show the pane header information, so a lone pane keeps
    /// its header there. In the main window the tab carries it (spec §4.1).
    var showsSinglePaneHeader: Bool = false
    /// Owning terminal tab ID, enabling cross-tab drag-and-drop and context-menu moves.
    var sourceTabID: UUID? = nil
    /// Other terminal tabs in the same worktree available as move targets.
    var otherTerminalTabs: [PaneTransferTabTarget] = []
    var onMovePaneToNewTab: ((UUID) -> Void)? = nil
    var onMovePaneToTab: ((UUID, UUID) -> Void)? = nil

    /// Fallback coordinator used when `SplitNodeView` is hosted standalone
    /// without a wrapping `WorkspaceTabContainerView` (e.g. detached worktree windows).
    @State private var fallbackDragCoordinator = PaneDragCoordinator()

    /// Panes this view has already rendered. A pane new to the set fades in;
    /// one that merely moved to another place in the tree appears in place
    /// (see `SplitNodeBranchView.paneTransition(_:)`).
    @State private var knownPaneIDs: Set<UUID> = []

    private var dragCoordinator: PaneDragCoordinator {
        inheritedDragCoordinator ?? fallbackDragCoordinator
    }

    private var isSplit: Bool {
        if case .split = node { return true }
        return false
    }

    var body: some View {
        if inheritedDragCoordinator != nil {
            canvasBody
        } else {
            canvasBody
                .overlay {
                    PaneDragOverlayView(coordinator: fallbackDragCoordinator)
                }
                .coordinateSpace(name: PaneDragSpace.name)
        }
    }

    private var canvasBody: some View {
        Group {
            if let zoomedID = sessionController.zoomedPaneID {
                if let session = sessionController.session(for: zoomedID) {
                    TerminalPaneView(
                        session: session,
                        onClose: { onClosePane(zoomedID) },
                        contextActions: makeContextActions(for: zoomedID, isZoomed: true)
                    )
                } else {
                    PendingPaneView(sessionController: sessionController, paneID: zoomedID)
                }
            } else {
                SplitNodeBranchView(
                    sessionController: sessionController,
                    node: node,
                    rootLayout: node,
                    dragCoordinator: dragCoordinator,
                    sourceTabID: sourceTabID,
                    onClosePane: onClosePane,
                    contextActionsProvider: { paneID in
                        makeContextActions(for: paneID, isZoomed: false)
                    },
                    onCommitDrag: handleDragCommit,
                    // Panes only need a focus ring when there is more than
                    // one of them; the header follows the tab-bar rule above.
                    showsFocusRing: isSplit,
                    showsHeader: isSplit || showsSinglePaneHeader,
                    knownPaneIDs: knownPaneIDs
                )
            }
        }
        .onGeometryChange(for: CGRect.self) { proxy in
            proxy.frame(in: .named(PaneDragSpace.name))
        } action: { _, frame in
            dragCoordinator.canvasFrame = frame
            sessionController.lastMeasuredCanvasSize = frame.size
        }
        // Pane insert / remove fade panes in and out with no frame
        // interpolation (spec §6.2 #17). Keyed on pane identity rather than
        // the whole node so divider drags (which mutate the fraction every
        // frame) are never animated, and disabled during pane drags.
        .animation(reduceMotion || dragCoordinator.isDragging ? nil : Motion.emphasized, value: node.paneIDs)
        .onChange(of: node.paneIDs, initial: true) { _, paneIDs in
            knownPaneIDs.formUnion(paneIDs)
        }
    }

    private func makeContextActions(for paneID: UUID, isZoomed: Bool) -> PaneContextMenuActions {
        PaneContextMenuActions(
            isMultiPane: isSplit,
            isZoomed: isZoomed,
            otherTerminalTabs: otherTerminalTabs,
            onSplitRight: {
                sessionController.splitPane(paneID, axis: .horizontal, placement: .after)
            },
            onSplitDown: {
                sessionController.splitPane(paneID, axis: .vertical, placement: .after)
            },
            onSplitLeft: {
                sessionController.splitPane(paneID, axis: .horizontal, placement: .before)
            },
            onSplitUp: {
                sessionController.splitPane(paneID, axis: .vertical, placement: .before)
            },
            onSplitBestFit: {
                sessionController.splitPaneBestFit(paneID)
            },
            onBalanceSplits: {
                sessionController.equalizeSplits()
            },
            onToggleZoom: {
                sessionController.focusedPaneID = paneID
                sessionController.toggleZoom()
            },
            onMoveToNewTab: onMovePaneToNewTab.map { handler in
                { handler(paneID) }
            },
            onMoveToTab: onMovePaneToTab.map { handler in
                { targetTabID in handler(paneID, targetTabID) }
            },
            onCloseOtherPanes: {
                sessionController.closeOtherPanes(keeping: paneID)
            }
        )
    }

    private func handleDragCommit(_ session: PaneDragSession, _ destination: PaneDragDestination) {
        switch destination {
        case .canvasPane(let targetPaneID, let zone, _):
            _ = sessionController.rearrangePane(
                session.paneID,
                relativeTo: targetPaneID,
                dropZone: zone
            )
        case .canvasRootEdge(let edge, _):
            _ = sessionController.rearrangePane(session.paneID, toRootEdge: edge)
        case .existingTab(let targetTabID):
            onMovePaneToTab?(session.paneID, targetTabID)
        case .newTab:
            onMovePaneToNewTab?(session.paneID)
        }
    }
}

/// Recursive branch renderer. Drag state is supplied by the coordinator so
/// every pane participates in one unified canvas-and-tab-bar drag session.
private struct SplitNodeBranchView: View {
    let sessionController: WorkspaceSessionController
    let node: SessionLayoutNode
    let rootLayout: SessionLayoutNode
    let dragCoordinator: PaneDragCoordinator
    let sourceTabID: UUID?
    var onClosePane: (UUID) -> Void
    var contextActionsProvider: (UUID) -> PaneContextMenuActions
    var onCommitDrag: (PaneDragSession, PaneDragDestination) -> Void
    var showsFocusRing: Bool = false
    var showsHeader: Bool = true
    var knownPaneIDs: Set<UUID> = []

    @ViewBuilder
    var body: some View {
        switch node {
        case .pane(let leaf):
            PaneHostView(
                paneID: leaf.paneID,
                sessionController: sessionController,
                rootLayout: rootLayout,
                dragCoordinator: dragCoordinator,
                sourceTabID: sourceTabID,
                onClosePane: onClosePane,
                contextActions: contextActionsProvider(leaf.paneID),
                onCommitDrag: onCommitDrag,
                showsFocusRing: showsFocusRing,
                showsHeader: showsHeader
            )
            .transition(paneTransition(for: leaf.paneID))
        case .split(let splitNode):
            GeometryReader { geometry in
                splitBody(splitNode, in: geometry.size)
            }
        }
    }

    /// Panes fade out when they leave the tree, but only panes this view has
    /// never rendered fade in. A re-parented pane (`.pane` → `.split` on a
    /// split, a drop rearrange, a merge) lands in the other branch of the node
    /// switch and so gets a new identity: `TerminalHostView.makeNSView` moves
    /// `session.nsView` into its new container at once, the outgoing container
    /// fades out empty and a symmetric fade-in would show the live terminal at
    /// zero opacity for the whole 240ms. Known panes therefore appear in place.
    private func paneTransition(for paneID: UUID) -> AnyTransition {
        .asymmetric(
            insertion: knownPaneIDs.contains(paneID) ? .identity : .opacity,
            removal: .opacity
        )
    }

    @ViewBuilder
    private func splitBody(_ split: PaneSplitNode, in size: CGSize) -> some View {
        // Single source of truth: the layout reserves exactly what the divider draws
        // and uses the same child-length calculation as `PaneLayoutGeometry`.
        let dividerThickness = SplitDivider.thickness
        let clampedFraction = split.clampedFraction

        if split.axis == .horizontal {
            let availableWidth = max(size.width - dividerThickness, 1)
            let (firstWidth, secondWidth) = PaneLayoutGeometry.splitChildLengths(
                availableLength: availableWidth,
                fraction: clampedFraction,
                minimumChildLength: PaneLayoutGeometry.minimumHorizontalPaneLength
            )

            HStack(spacing: 0) {
                branch(for: split.first)
                    .frame(width: firstWidth)

                SplitDivider(
                    axis: .horizontal,
                    fraction: clampedFraction,
                    availableLength: availableWidth,
                    onUpdate: { fraction in
                        sessionController.updateSplitFraction(splitID: split.id, fraction: fraction)
                    },
                    onDoubleClick: {
                        sessionController.resetSplitFraction(splitID: split.id)
                    }
                )
                // Above the panes so the divider's 16pt hit area wins over
                // the terminal surfaces in the 4pt overlap on either side.
                .zIndex(1)

                branch(for: split.second)
                    .frame(width: secondWidth)
            }
        } else {
            let availableHeight = max(size.height - dividerThickness, 1)
            let (firstHeight, secondHeight) = PaneLayoutGeometry.splitChildLengths(
                availableLength: availableHeight,
                fraction: clampedFraction,
                minimumChildLength: PaneLayoutGeometry.minimumVerticalPaneLength
            )

            VStack(spacing: 0) {
                branch(for: split.first)
                    .frame(height: firstHeight)

                SplitDivider(
                    axis: .vertical,
                    fraction: clampedFraction,
                    availableLength: availableHeight,
                    onUpdate: { fraction in
                        sessionController.updateSplitFraction(splitID: split.id, fraction: fraction)
                    },
                    onDoubleClick: {
                        sessionController.resetSplitFraction(splitID: split.id)
                    }
                )
                .zIndex(1)

                branch(for: split.second)
                    .frame(height: secondHeight)
            }
        }
    }

    private func branch(for child: SessionLayoutNode) -> some View {
        SplitNodeBranchView(
            sessionController: sessionController,
            node: child,
            rootLayout: rootLayout,
            dragCoordinator: dragCoordinator,
            sourceTabID: sourceTabID,
            onClosePane: onClosePane,
            contextActionsProvider: contextActionsProvider,
            onCommitDrag: onCommitDrag,
            showsFocusRing: showsFocusRing,
            showsHeader: showsHeader,
            knownPaneIDs: knownPaneIDs
        )
    }
}

private struct PaneHostView: View {
    let paneID: UUID
    let sessionController: WorkspaceSessionController
    let rootLayout: SessionLayoutNode
    let dragCoordinator: PaneDragCoordinator
    let sourceTabID: UUID?
    var onClosePane: (UUID) -> Void
    let contextActions: PaneContextMenuActions
    var onCommitDrag: (PaneDragSession, PaneDragDestination) -> Void
    var showsFocusRing: Bool = false
    var showsHeader: Bool = true

    /// Tracks whether the current DragGesture has already initiated a session,
    /// so pressing Escape mid-drag keeps the drag cancelled until mouse-up.
    @State private var dragGestureStarted = false

    private var canDragPane: Bool {
        rootLayout.paneIDs.count > 1 || !contextActions.otherTerminalTabs.isEmpty
    }

    var body: some View {
        // Non-mutating lookup on purpose: creating a session here would
        // mutate observed state mid-update (see PendingPaneView).
        if let session = sessionController.session(for: paneID) {
            TerminalPaneView(
                session: session,
                onClose: { onClosePane(paneID) },
                onDragChanged: canDragPane ? { location in
                    if !dragGestureStarted {
                        dragGestureStarted = true
                        dragCoordinator.beginDrag(
                            paneID: paneID,
                            sourceTabID: sourceTabID,
                            title: session.displayTitle,
                            cwd: session.reportedWorkingDirectory,
                            tool: session.activity.tool,
                            at: location
                        )
                    }
                    dragCoordinator.updateDrag(
                        location: location,
                        layout: rootLayout,
                        canDetachToNewTab: rootLayout.paneIDs.count > 1 && sourceTabID != nil
                    )
                } : nil,
                onDragEnded: canDragPane ? {
                    dragGestureStarted = false
                    dragCoordinator.endDrag(commit: onCommitDrag)
                } : nil,
                isBeingDragged: dragCoordinator.isDraggingPane(paneID),
                contextActions: contextActions,
                showsFocusRing: showsFocusRing,
                showsHeader: showsHeader
            )
        } else {
            PendingPaneView(sessionController: sessionController, paneID: paneID)
        }
    }
}

/// Defensive fallback for a layout pane that has no session yet. Sessions are
/// created when the layout mutates (`WorkspaceSessionController.init`,
/// `splitPane`), so this should never render; if it does, the session is created
/// on the next run-loop turn instead of inside `body`. Starting a `ShellSession`
/// registers with `AgentActivityCoordinator` and bumps observed state, which
/// AttributeGraph treats as a fatal "Modifying state during view update" when
/// the sidebar is part of the same pass (e.g. right after closing a tab).
private struct PendingPaneView: View {
    let sessionController: WorkspaceSessionController
    let paneID: UUID

    var body: some View {
        Color.clear
            .task { sessionController.ensureSession(for: paneID) }
    }
}
