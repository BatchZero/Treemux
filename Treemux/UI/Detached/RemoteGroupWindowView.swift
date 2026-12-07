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

    /// Workspaces belonging to this remote group, in store order.
    private var workspaces: [WorkspaceModel] {
        store.workspacesInRemoteGroup(groupKey)
    }

    /// The workspace to render in the detail pane.
    private var selectedWorkspace: WorkspaceModel? {
        if let id = localSelection,
           let ws = workspaces.first(where: { $0.id == id }) {
            return ws
        }
        return workspaces.first
    }

    /// Display title for the window's navigation title. `remoteGroupDisplayTitle`
    /// takes an `SSHTarget` (not a group-key string), so derive the target from
    /// the group's first workspace. Falls back to the raw group key when the
    /// group is empty or no target is available.
    private var displayTitle: String {
        if let ws = workspaces.first, let target = ws.sshTarget {
            return WorkspaceStore.remoteGroupDisplayTitle(for: target)
        }
        return groupKey
    }

    var body: some View {
        NavigationSplitView(columnVisibility: $columnVisibility) {
            // No `selection:` binding and no row insets, for the same reasons
            // as the workspace window: rows draw their own faces and a tap
            // sets `localSelection` directly.
            VStack(spacing: 0) {
                SidebarTopChromeBar(title: displayTitle)

                List {
                    ForEach(workspaces) { ws in
                        let isSelected = selectedWorkspace?.id == ws.id
                        row(for: ws)
                            .detachedSidebarRowSurface(isSelected: isSelected, theme: theme)
                            .contentShape(Rectangle())
                            .onTapGesture {
                                localSelection = ws.id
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
            .ignoresSafeArea(.container, edges: .top)
            .environment(\.sidebarCollapsedProgress, collapsedProgress)
            .navigationSplitViewColumnWidth(min: 208, ideal: 240, max: 400)
        } detail: {
            Group {
                if let ws = selectedWorkspace {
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
        .onAppear { normalizeSelection() }
        .onChange(of: localSelection) { _, _ in updateCommandSelection() }
        .onChange(of: workspaces.map(\.id)) { _, _ in normalizeSelection() }
    }

    /// SidebarNodeRow takes plain-value deps (no environment injection — see
    /// the crash note on the type). Activity and icon are derived here the
    /// same way SidebarCoordinator computes them; reading the session
    /// revision makes this body observe session lifecycle.
    private func row(for ws: WorkspaceModel) -> SidebarNodeRow {
        let _ = ws.sessionActivityRevision
        let _ = AgentActivityCoordinator.shared.activityRevision
        let _ = SessionDaemonController.shared.sessions
        let _ = SessionDaemonController.shared.unattachedAttention
        let summary = ws.sidebarActivitySummary()
        return SidebarNodeRow(
            node: SidebarNodeItem(kind: .workspace(ws)),
            store: store,
            theme: theme,
            isSelected: selectedWorkspace?.id == ws.id,
            activitySummary: summary,
            icon: store.sidebarIcon(for: ws)
        )
    }

    private func normalizeSelection() {
        if let localSelection,
           !workspaces.contains(where: { $0.id == localSelection }) {
            self.localSelection = workspaces.first?.id
        }
        updateCommandSelection()
    }

    private func updateCommandSelection() {
        commandContext?.updateSelection(workspace: selectedWorkspace, worktreePath: nil)
    }
}
