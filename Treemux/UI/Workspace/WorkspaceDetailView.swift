//
//  WorkspaceDetailView.swift
//  Treemux

import SwiftUI

/// Detail view for the selected workspace.
/// Displays the tab bar (whenever the workspace has tabs), split pane layout, or empty state.
struct WorkspaceDetailView: View {
    @Environment(WorkspaceStore.self) private var store

    var body: some View {
        if let workspace = store.selectedWorkspace {
            WorkspaceTabContainerView(workspace: workspace)
                .id(workspace.id)
        }
    }
}

/// Container that manages tab bar visibility and routes to the active tab's content.
///
/// `internal` (not `private`) so the detached single-workspace child window
/// (`SingleWorkspaceWindowView`) can render the full tab container for a given
/// workspace without going through the store-selection path that
/// `WorkspaceDetailView` uses in the main window.
struct WorkspaceTabContainerView: View {
    @Environment(WorkspaceStore.self) private var store
    @Environment(ThemeManager.self) private var theme
    @Bindable var workspace: WorkspaceModel
    @State private var paneDragCoordinator = PaneDragCoordinator()

    private var stageShape: RoundedRectangle {
        RoundedRectangle(cornerRadius: Radius.lg, style: .continuous)
    }

    private func otherTerminalTabs(excluding tabID: UUID) -> [PaneTransferTabTarget] {
        workspace.tabs
            .filter { $0.kind == .terminal && $0.id != tabID }
            .map { PaneTransferTabTarget(id: $0.id, title: $0.title) }
    }

    var body: some View {
        VStack(spacing: 0) {
            // Tab bar: always shown while there is a tab to select. A lone tab
            // carries the pane header information (design spec §4.1, Zed model).
            if !workspace.tabs.isEmpty {
                WorkspaceTabBarView(workspace: workspace)
            }

            // Content area: dispatch by tab kind
            if let tabID = workspace.activeTabID,
               let tab = workspace.tabs.first(where: { $0.id == tabID }) {
                Group {
                    switch tab.kind {
                    case .terminal:
                        if let controller = workspace.existingSessionController {
                            WorkspaceSessionDetailView(
                                controller: controller,
                                onCloseTab: { workspace.requestCloseTab(tabID) },
                                sourceTabID: tabID,
                                otherTerminalTabs: otherTerminalTabs(excluding: tabID),
                                onMovePaneToNewTab: { paneID in
                                    _ = workspace.movePaneToNewTab(paneID: paneID, fromTabID: tabID)
                                },
                                onMovePaneToTab: { paneID, targetTabID in
                                    _ = workspace.movePane(paneID, fromTabID: tabID, toTabID: targetTabID)
                                }
                            )
                        } else {
                            // A tab that was never displayed in this launch has no
                            // controller yet. Never create it here: that starts
                            // sessions and bumps observed state mid-update, which
                            // crashes AttributeGraph when the sidebar is in the
                            // same pass (exactly what closing a tab triggers).
                            // Create it on the next turn and re-render then.
                            Color.clear
                                .task { _ = workspace.sessionController }
                        }
                    case .fileBrowser:
                        if let controller = workspace.fileBrowserController(forTabID: tabID) {
                            FileBrowserTabContentView(controller: controller)
                                .clipShape(stageShape)
                                .overlay(
                                    TopSpecularHighlight(
                                        cornerRadius: Radius.lg,
                                        highlightColor: theme.innerHighlightColor.opacity(0.75)
                                    )
                                )
                                .overlay(stageShape.strokeBorder(theme.hairlineColor, lineWidth: 1))
                                .padding(.top, Spacing.p4)
                                .padding(.horizontal, Spacing.p8)
                                .padding(.bottom, Spacing.p8)
                        }
                    }
                }
                .id(tabID)
            } else {
                EmptyTabStateView {
                    workspace.createTab()
                }
            }
        }
        .overlay {
            PaneDragOverlayView(coordinator: paneDragCoordinator)
        }
        .coordinateSpace(name: PaneDragSpace.name)
        .environment(\.paneDragCoordinator, paneDragCoordinator)
        .onChange(of: workspace.activeTabID) { _, _ in
            if paneDragCoordinator.isDragging {
                paneDragCoordinator.cancelDrag()
            }
        }
        .sheet(item: $workspace.pendingBatchClose) { req in
            BatchUnsavedChangesSheet(
                dirtyRelativePaths: req.relativePaths,
                onSaveAll: { workspace.resolveBatchClose(saveAll: true, discard: false) },
                onDiscardAll: { workspace.resolveBatchClose(saveAll: false, discard: true) },
                onCancel: { workspace.cancelRequestedTabClose() }
            )
        }
    }
}

/// Observes the session controller directly so that layout mutations
/// (e.g. splitPane) propagate to SplitNodeView.
///
/// `internal` (not `private`) so the detached single-worktree child window
/// (`SingleWorktreeWindowView`) can render just a session (no tab bar) by
/// handing this view the worktree's session controller directly.
struct WorkspaceSessionDetailView: View {
    let controller: WorkspaceSessionController
    var onCloseTab: () -> Void
    /// See `SplitNodeView.showsSinglePaneHeader`: true for hosts without a
    /// tab bar, where the lone pane's header is the only place for its title,
    /// cwd and close control.
    var showsSinglePaneHeader: Bool = false
    var sourceTabID: UUID? = nil
    var otherTerminalTabs: [PaneTransferTabTarget] = []
    var onMovePaneToNewTab: ((UUID) -> Void)? = nil
    var onMovePaneToTab: ((UUID, UUID) -> Void)? = nil

    var body: some View {
        SplitNodeView(
            sessionController: controller,
            node: controller.layout,
            onClosePane: { paneID in
                let wasLast = controller.closePane(paneID)
                if wasLast {
                    onCloseTab()
                }
            },
            showsSinglePaneHeader: showsSinglePaneHeader,
            sourceTabID: sourceTabID,
            otherTerminalTabs: otherTerminalTabs,
            onMovePaneToNewTab: onMovePaneToNewTab,
            onMovePaneToTab: onMovePaneToTab
        )
        // Pane canvas (design spec §4.1 / §5.6): the pane cards float on the
        // window background with a 4pt top and 8pt side / bottom inset. The
        // gutter between cards is the 8pt split divider.
        .padding(.top, Spacing.p4)
        .padding(.horizontal, Spacing.p8)
        .padding(.bottom, Spacing.p8)
    }
}
