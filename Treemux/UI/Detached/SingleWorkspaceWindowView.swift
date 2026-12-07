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
    @Environment(\.windowCommandContext) private var commandContext
    @State private var localSelection: UUID?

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
        let worktrees = visibleWorktrees
        let activeWorktree = localSelection.flatMap { id in worktrees.first { $0.id == id } }
        TreemuxSplitWindowScaffold {
            SingleWorkspaceSidebarContent(
                workspace: workspace,
                visibleWorktrees: worktrees,
                currentWorktreePath: currentWorktreePath,
                localSelection: $localSelection
            )
        } detail: {
            Group {
                if let worktree = activeWorktree {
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
        }
        .onAppear {
            normalizeSelection()
        }
        .onChange(of: localSelection) { _, _ in
            updateCommandSelection()
        }
        .onChange(of: worktrees.map(\.id)) { _, _ in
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
}

/// Isolated sidebar view for `SingleWorkspaceWindowView` so high-frequency
/// activity / daemon status updates refresh only the sidebar rows without
/// invalidating the window scaffold or detail terminal container.
private struct SingleWorkspaceSidebarContent: View {
    let workspace: WorkspaceModel
    let visibleWorktrees: [WorktreeModel]
    let currentWorktreePath: String
    @Binding var localSelection: UUID?
    @Environment(WorkspaceStore.self) private var store
    @Environment(ThemeManager.self) private var theme

    var body: some View {
        let _ = workspace.sessionActivityRevision
        let _ = AgentActivityCoordinator.shared.activityRevision
        let _ = SessionDaemonController.shared.sessions
        let _ = SessionDaemonController.shared.unattachedAttention
        let _ = RemoteTunnelManager.shared.sessions
        let _ = RemoteTunnelManager.shared.unattachedAttention
        let _ = store.workspaces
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
