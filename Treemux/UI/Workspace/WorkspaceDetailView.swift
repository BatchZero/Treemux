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
            // Top bar: tabs share the 38pt chrome row with traffic lights and
            // collapsed-sidebar controls; empty workspaces keep a drag strip.
            if !workspace.tabs.isEmpty {
                WorkspaceTabBarView(workspace: workspace)
            } else {
                DetailEmptyTopChromeBar()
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
                // Keep the tab-bar indicator spring animation confined to the bar;
                // terminal Metal surfaces and WKWebView hosts must switch in 0 ms
                // without an opacity crossfade that can blank WKWebView compositing.
                .transaction { $0.animation = nil }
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
    /// Every terminal pane now renders its own Rex-style header (program icon,
    /// title, working directory, and pane actions). Kept as a parameter so
    /// existing call sites remain source-compatible.
    var showsSinglePaneHeader: Bool = true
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
        // Pane canvas (design spec §4.1 / §5.6): 4pt below the 39pt detail top
        // bar puts the stage top edge at y = 43pt (1:1 flush with the first
        // sidebar card) and leaves an exact 8pt gap beneath the 27pt tabs.
        .padding(.top, Spacing.p4)
        .padding(.horizontal, Spacing.p8)
        .padding(.bottom, Spacing.p8)
    }
}
