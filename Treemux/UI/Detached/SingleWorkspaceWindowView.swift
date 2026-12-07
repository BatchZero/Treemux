//
//  SingleWorkspaceWindowView.swift
//  Treemux

import AppKit
import SwiftUI

/// Body of a detached child window showing one workspace and its worktrees.
///
/// The navigation selection belongs to this child window, so choosing a
/// worktree here never changes the main window's global sidebar selection.
struct SingleWorkspaceWindowView: View {
    @Bindable var workspace: WorkspaceModel
    let scopedWorktreeID: UUID?
    @Environment(WorkspaceStore.self) private var store
    @Environment(ThemeManager.self) private var theme
    @Environment(\.windowCommandContext) private var commandContext
    @State private var columnVisibility: NavigationSplitViewVisibility = .all
    @State private var detailMinX: CGFloat = 240
    @State private var localSelection: UUID?

    private var leadingInset: CGFloat {
        commandContext?.resolvedLeadingInset ?? WindowChromeMetrics.trafficLightLeadingInset
    }

    private var collapsedProgress: CGFloat {
        WindowChromeLayoutMath.collapsedAccessoryProgress(
            detailMinX: detailMinX,
            leadingInset: leadingInset,
            isSidebarCollapsed: columnVisibility == .detailOnly
        )
    }

    private var detailTopBarLeadingInset: CGFloat {
        WindowChromeLayoutMath.detailTopBarLeadingInset(
            detailMinX: detailMinX,
            leadingInset: leadingInset
        )
    }

    /// `initialSelection` lets a worktree tear-off reuse this complete project
    /// layout while opening directly on the worktree that was dragged out.
    init(
        workspace: WorkspaceModel,
        initialSelection: UUID? = nil,
        scopedWorktreeID: UUID? = nil
    ) {
        self.workspace = workspace
        self.scopedWorktreeID = scopedWorktreeID
        _localSelection = State(initialValue: initialSelection ?? workspace.id)
    }

    /// A detached workspace shows its complete worktree list, while a detached
    /// worktree keeps only its own ancestry: parent workspace + dragged child.
    static func visibleWorktrees(
        in workspace: WorkspaceModel,
        scopedTo worktreeID: UUID?
    ) -> [WorktreeModel] {
        guard let worktreeID else { return workspace.worktrees }
        return workspace.worktrees.filter { $0.id == worktreeID }
    }

    private var visibleWorktrees: [WorktreeModel] {
        Self.visibleWorktrees(in: workspace, scopedTo: scopedWorktreeID)
    }

    private var selectedWorktree: WorktreeModel? {
        guard let localSelection else { return nil }
        return visibleWorktrees.first { $0.id == localSelection }
    }

    /// Worktree path this window shows. A full workspace window owns the
    /// model's active worktree, but switches it only in `.onChange` after this
    /// body runs, so derive the target the same way `updateSelection` does
    /// instead of reading the (unobserved) `activeWorktreePath`.
    private var currentWorktreePath: String {
        guard scopedWorktreeID == nil else {
            return selectedWorktree?.path.path ?? workspace.activeWorktreePath
        }
        return selectedWorktree?.path.path
            ?? workspace.repositoryRoot?.path
            ?? workspace.sshTarget?.remotePath
            ?? workspace.activeWorktreePath
    }

    var body: some View {
        // Observed inputs for row values computed from unobserved state:
        // session controllers (activity dots) and the sibling list that
        // generated icons depend on.
        let _ = workspace.sessionActivityRevision
        let _ = AgentActivityCoordinator.shared.activityRevision
        let _ = SessionDaemonController.shared.sessions
        let _ = SessionDaemonController.shared.unattachedAttention
        let _ = store.workspaces
        NavigationSplitView(columnVisibility: $columnVisibility) {
            // No `selection:` binding: rows draw their own hover and selection
            // faces (see `SidebarRowHighlight`), so the system selection and
            // the Tahoe row hover would only compete with them. A tap on a row
            // sets `localSelection` directly. Row insets are zeroed so the
            // row's own 8pt face + 8pt content inset put the icon at x = 16,
            // like the outline view in the main window.
            VStack(spacing: 0) {
                SidebarTopChromeBar(title: workspace.name)

                List {
                    sidebarRow(
                        SidebarNodeItem(kind: .workspace(workspace)),
                        id: workspace.id,
                        activitySummary: workspace.sidebarActivitySummary()
                    )

                    ForEach(visibleWorktrees) { worktree in
                        // One outline level (16pt), mirroring NSOutlineView's
                        // indentationPerLevel.
                        sidebarRow(
                            SidebarNodeItem(kind: .worktree(workspace, worktree)),
                            id: worktree.id,
                            activitySummary: workspace.sidebarActivitySummary(forWorktreePath: worktree.path.path),
                            indent: Spacing.p16
                        )
                    }
                }
                .listRowInsets(EdgeInsets())
                .listRowSeparator(.hidden)
                .listRowBackground(Color.clear)
                .environment(\.defaultMinListRowHeight, 0)
                .scrollContentBackground(.hidden)
            }
            .background(theme.sidebarBackground)
            .ignoresSafeArea(.container, edges: .top)
            .environment(\.sidebarCollapsedProgress, collapsedProgress)
            .navigationSplitViewColumnWidth(min: 208, ideal: 240, max: 400)
        } detail: {
            Group {
                if let worktree = selectedWorktree {
                    if scopedWorktreeID == nil {
                        // A detached workspace exclusively owns this model, so its
                        // local worktree selection can reuse the complete tab UI.
                        WorkspaceTabContainerView(workspace: workspace)
                            .id(worktree.id)
                    } else {
                        // A detached child worktree may coexist with another window
                        // showing the same workspace, so it must stay read-only.
                        SingleWorktreeWindowView(workspace: workspace, worktree: worktree)
                            .id(worktree.id)
                    }
                } else {
                    WorkspaceTabContainerView(workspace: workspace)
                        .id(workspace.id)
                }
            }
            .ignoresSafeArea(.container, edges: .top)
            .onGeometryChange(for: CGFloat.self) { proxy in
                proxy.frame(in: .named(WindowChromeSpace.name)).minX
            } action: { _, minX in
                detailMinX = minX
            }
            .environment(\.isSidebarCollapsed, columnVisibility == .detailOnly)
            .environment(\.detailTopBarLeadingInset, detailTopBarLeadingInset)
        }
        .coordinateSpace(name: WindowChromeSpace.name)
        .navigationSplitViewStyle(.prominentDetail)
        .treemuxWindowToolbar()
        .overlay(alignment: .topLeading) {
            WindowTopLeadingChromeOverlay(collapsedProgress: collapsedProgress)
                .ignoresSafeArea(.container, edges: .top)
        }
        .overlay {
            TreemuxToastOverlay()
        }
        .overlay(alignment: .topTrailing) {
            AgentNotificationBannerOverlay()
                .ignoresSafeArea(.container, edges: .top)
        }
        .onAppear {
            normalizeSelection()
        }
        .onChange(of: localSelection) { _, _ in
            updateCommandSelection()
        }
        .onChange(of: visibleWorktrees.map(\.id)) { _, _ in
            normalizeSelection()
        }
    }

    private func normalizeSelection() {
        let isKnownSelection = localSelection == workspace.id
            || visibleWorktrees.contains { $0.id == localSelection }
        if !isKnownSelection {
            localSelection = workspace.id
        }
        updateCommandSelection()
    }

    private func updateCommandSelection() {
        commandContext?.updateSelection(
            workspace: workspace,
            worktreePath: selectedWorktree?.path.path
        )
    }

    private func sidebarRow(
        _ node: SidebarNodeItem,
        id: UUID,
        activitySummary: SidebarActivitySummary,
        indent: CGFloat = 0
    ) -> some View {
        let activeSelection = localSelection ?? workspace.id
        let selected = activeSelection == id
        let isParentSelected = activeSelection == workspace.id
        return SidebarNodeRow(
            node: node,
            store: store,
            theme: theme,
            isSelected: selected,
            activitySummary: activitySummary,
            icon: SidebarNodeRow.icon(for: node, store: store),
            isCurrentWorktree: node.worktree.map { currentWorktreePath == $0.path.path } ?? false,
            isParentWorkspaceSelected: isParentSelected
        )
        .padding(.leading, indent)
        .detachedSidebarRowSurface(isSelected: selected, theme: theme)
        .contentShape(Rectangle())
        .onTapGesture {
            localSelection = id
        }
    }
}
