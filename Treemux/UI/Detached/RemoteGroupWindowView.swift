//
//  RemoteGroupWindowView.swift
//  Treemux

import SwiftUI

/// Body of a detached child window showing a single remote server section.
///
/// Lists every workspace belonging to the remote group key in a narrow
/// navigation sidebar, and shows the selected workspace's detail pane.
/// Selection is local to this window (the main sidebar is unaffected) and
/// defaults to the first workspace when nothing is selected.
struct RemoteGroupWindowView: View {
    let groupKey: String

    @Environment(WorkspaceStore.self) private var store
    @Environment(\.windowCommandContext) private var commandContext
    @State private var localSelection: UUID?

    private func resolvedSelection(in workspaces: [WorkspaceModel]) -> WorkspaceModel? {
        if let id = localSelection,
           let ws = workspaces.first(where: { $0.id == id }) {
            return ws
        }
        return workspaces.first
    }

    private func displayTitle(for workspaces: [WorkspaceModel]) -> String {
        if let ws = workspaces.first, let target = ws.sshTarget {
            return WorkspaceStore.remoteGroupDisplayTitle(for: target)
        }
        return groupKey
    }

    var body: some View {
        // Compute group workspaces once per render instead of re-filtering `store.workspaces` O(N) times.
        let groupWorkspaces = store.workspacesInRemoteGroup(groupKey)
        let selected = resolvedSelection(in: groupWorkspaces)
        TreemuxSplitWindowScaffold {
            RemoteGroupSidebarContent(
                title: displayTitle(for: groupWorkspaces),
                workspaces: groupWorkspaces,
                selectedWorkspaceID: selected?.id,
                onSelect: { localSelection = $0 }
            )
        } detail: {
            Group {
                if let ws = selected {
                    WorkspaceTabContainerView(workspace: ws)
                        .id(ws.id)
                } else {
                    VStack(spacing: 0) {
                        DetailEmptyTopChromeBar()
                        TreemuxEmptyState(
                            title: "No Project Selected",
                            systemImage: "folder",
                            description: "This server has no projects."
                        )
                    }
                }
            }
        }
        .onAppear { normalizeSelection(in: groupWorkspaces) }
        .onChange(of: localSelection) { _, _ in
            updateCommandSelection(in: store.workspacesInRemoteGroup(groupKey))
        }
        .onChange(of: groupWorkspaces.map(\.id)) { _, _ in
            normalizeSelection(in: store.workspacesInRemoteGroup(groupKey))
        }
    }

    private func normalizeSelection(in workspaces: [WorkspaceModel]) {
        if let localSelection,
           !workspaces.contains(where: { $0.id == localSelection }) {
            self.localSelection = workspaces.first?.id
        }
        updateCommandSelection(in: workspaces)
    }

    private func updateCommandSelection(in workspaces: [WorkspaceModel]) {
        commandContext?.updateSelection(workspace: resolvedSelection(in: workspaces), worktreePath: nil)
    }
}

/// Isolated sidebar view for `RemoteGroupWindowView` so activity & daemon
/// revisions refresh only the sidebar rows instead of invalidating the detail pane.
private struct RemoteGroupSidebarContent: View {
    let title: String
    let workspaces: [WorkspaceModel]
    let selectedWorkspaceID: UUID?
    let onSelect: (UUID) -> Void

    @Environment(WorkspaceStore.self) private var store
    @Environment(ThemeManager.self) private var theme

    var body: some View {
        let _ = AgentActivityCoordinator.shared.activityRevision
        let _ = SessionDaemonController.shared.sessions
        let _ = SessionDaemonController.shared.unattachedAttention
        let _ = RemoteTunnelManager.shared.sessions
        let _ = RemoteTunnelManager.shared.unattachedAttention
        VStack(spacing: 0) {
            SidebarTopChromeBar(title: title)

            List {
                ForEach(workspaces) { ws in
                    let _ = ws.sessionActivityRevision
                    let isSelected = selectedWorkspaceID == ws.id
                    SidebarNodeRow(
                        node: SidebarNodeItem(kind: .workspace(ws)),
                        store: store,
                        theme: theme,
                        isSelected: isSelected,
                        activitySummary: ws.sidebarActivitySummary(),
                        icon: store.sidebarIcon(for: ws)
                    )
                    .detachedSidebarRowSurface(isSelected: isSelected, theme: theme)
                    .contentShape(Rectangle())
                    .onTapGesture {
                        onSelect(ws.id)
                    }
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
}
