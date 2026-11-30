//
//  SidebarCoordinator.swift
//  Treemux

import AppKit
import SwiftUI

/// Coordinator that serves as NSOutlineView data source and delegate,
/// bridging the AppKit sidebar with the SwiftUI WorkspaceStore.
@MainActor
final class SidebarCoordinator: NSObject, NSOutlineViewDataSource, NSOutlineViewDelegate {

    private static let workspaceDragType = NSPasteboard.PasteboardType("com.treemux.workspace.ids")
    private static let remoteGroupDragType = NSPasteboard.PasteboardType("com.treemux.remote-group.key")

    weak var container: SidebarContainerView?
    weak var store: WorkspaceStore?
    var theme: ThemeManager?

    // Closures called from context menu to trigger SwiftUI alerts.
    var requestRename: ((UUID, String) -> Void)?
    var requestDelete: ((UUID) -> Void)?

    /// Called when a node is dragged outside the outline view to tear it off
    /// into its own window. Wired to `WindowManager.detach(_:)`.
    var onDetachNode: ((DetachedNodeRef) -> Void)?

    private var rootNodes: [SidebarNodeItem] = []
    private var isApplyingSelection = false
    private var lastDataFingerprint: String = ""
    /// Activity indicator per node at the last apply; a change refreshes the
    /// visible rows even when the tree structure is unchanged.
    private var lastActivitySignature: [String: SidebarIconActivityIndicator] = [:]

    // MARK: - Attach

    /// Wires the coordinator as data source and delegate on the container's outline view.
    func attach(_ container: SidebarContainerView) {
        self.container = container
        let outlineView = container.outlineView
        outlineView.dataSource = self
        outlineView.delegate = self

        outlineView.registerForDraggedTypes([Self.workspaceDragType, Self.remoteGroupDragType])

        outlineView.menuProvider = { [weak self] row in
            self?.contextMenu(forRow: row)
        }
        outlineView.activateSelection = { [weak self] in
            self?.activateSelection()
        }
        outlineView.toggleExpansionForSelection = { [weak self] in
            self?.toggleExpansionForSelection()
        }

        NotificationCenter.default.addObserver(
            self,
            selector: #selector(themeDidChangeRefresh(_:)),
            name: .themeDidChange,
            object: nil
        )
    }

    deinit {
        NotificationCenter.default.removeObserver(self)
    }

    // MARK: - Theme Refresh

    @objc private func themeDidChangeRefresh(_ notification: Notification) {
        guard let theme, let outlineView = container?.outlineView else { return }
        let fill = theme.sidebarSelectionFillNS
        let stroke = theme.sidebarSelectionStrokeNS
        outlineView.enumerateAvailableRowViews { rowView, _ in
            guard let row = rowView as? SidebarRowView else { return }
            row.selectionFillColor = fill
            row.selectionStrokeColor = stroke
            row.needsDisplay = true
        }
        // Cell content is a SwiftUI `SidebarNodeRow` that takes `theme` as a
        // plain value (not @ObservedObject), so it does not re-render on a
        // theme switch by itself. Re-apply cell content so text/icon colors
        // pick up the new theme immediately instead of waiting for a hover.
        refreshVisibleRows(on: outlineView)
    }

    // MARK: - Apply (Diff + Rebuild)

    /// Called from updateNSView. Rebuilds nodes only when the fingerprint changes;
    /// always synchronizes selection.
    func apply(
        store: WorkspaceStore,
        selectedWorkspaceID: UUID?,
        theme: ThemeManager
    ) {
        self.theme = theme
        let localWorkspaces = store.localWorkspaces
        let remoteGroups = store.remoteWorkspaceGroups
        let allWorkspaces = localWorkspaces + remoteGroups.flatMap(\.targets)
        let detached = store.detachedNodes
        let background = SessionDaemonController.shared.backgroundSessions
        let fingerprint = Self.dataFingerprint(
            workspaces: allWorkspaces,
            remoteGroups: remoteGroups,
            detached: detached,
            backgroundSessions: background
        )
        let dataChanged = fingerprint != lastDataFingerprint

        if dataChanged {
            let collapsedBeforeReload = collapsedSectionKeys(on: container?.outlineView)
            lastDataFingerprint = fingerprint
            // Build the tree from the store, then hide any nodes that have been
            // torn off into their own window (they live in detached child windows,
            // not the main sidebar). Applied here so buildNodes stays a pure
            // store-shape function while detach visibility is layered on top.
            let builtNodes = buildNodes(
                localWorkspaces: localWorkspaces,
                remoteGroups: remoteGroups,
                backgroundSessions: background
            )
            rootNodes = Self.filterRootNodes(builtNodes, detached: store.detachedNodes)
            container?.reloadOutlineData()

            guard let outlineView = container?.outlineView else { return }
            // Expand all nodes by default, then collapse persisted sections.
            for node in rootNodes {
                outlineView.expandItem(node)
                // Expand workspace children (worktrees)
                for child in node.children {
                    if child.isExpandable {
                        outlineView.expandItem(child)
                    }
                }
            }
            // Keep currently collapsed sections collapsed through a structural
            // reload, including a remote-header move.
            let collapsedSectionKeys = store.collapsedSections.union(collapsedBeforeReload)
            for node in rootNodes {
                if case .section(let section) = node.kind,
                   collapsedSectionKeys.contains(section.persistenceKey) {
                    outlineView.collapseItem(node)
                }
            }
            lastActivitySignature = activitySignature()
            synchronizeSelection(on: outlineView, selectedWorkspaceID: selectedWorkspaceID)
        } else {
            guard let outlineView = container?.outlineView else { return }
            let activity = activitySignature()
            let activityChanged = activity != lastActivitySignature
            lastActivitySignature = activity
            let refreshedRows = synchronizeSelection(on: outlineView, selectedWorkspaceID: selectedWorkspaceID)
            // synchronizeSelection refreshes rows only when the selected node
            // is found; a session starting or stopping must always reach them.
            if activityChanged && !refreshedRows {
                refreshVisibleRows(on: outlineView)
            }
        }
    }

    /// Activity indicator per node, compared across applies so session
    /// lifecycle changes refresh rows without a structural reload.
    private func activitySignature() -> [String: SidebarIconActivityIndicator] {
        var signature: [String: SidebarIconActivityIndicator] = [:]
        for node in rootNodes.flatMap({ $0.flattened() }) {
            signature[node.nodeID] = activityIndicator(for: node)
        }
        return signature
    }

    // MARK: - Fingerprint

    static func dataFingerprint(
        workspaces: [WorkspaceModel],
        remoteGroups: [(key: String, targets: [WorkspaceModel])],
        detached: Set<DetachedNodeRef>,
        backgroundSessions: [SessionSummary] = []
    ) -> String {
        var parts: [String] = []
        parts.append(contentsOf: remoteGroups.map { "section:\($0.key)" })
        parts.append(contentsOf: backgroundSessions.map { "bg:\($0.sessionID)|\($0.title ?? "-")" })
        // Include the detached set so tearing off / reattaching a node forces a
        // sidebar rebuild even when the underlying workspace data is unchanged.
        // Sorted by the stable autosave suffix for a set-order-independent hash.
        parts.append(contentsOf: detached.map { "detached:\($0.autosaveKeySuffix)" }
            .sorted())
        for ws in workspaces {
            let iconKey = ws.workspaceIcon.map { "\($0)" } ?? "-"
            // activeWorktreePath is deliberately excluded: switching worktrees
            // only moves the "current" badge, which the visible-row refresh in
            // synchronizeSelection handles without a full reloadData().
            parts.append("\(ws.id)|\(ws.name)|\(ws.currentBranch ?? "-")|\(ws.worktrees.count)|\(iconKey)")
            for wt in ws.worktrees {
                let wtIcon = ws.worktreeIconOverrides[wt.path.path].map { "\($0)" } ?? "-"
                parts.append("  \(wt.id)|\(wt.path.path)|\(wt.branch ?? "-")|\(wtIcon)")
            }
        }
        return parts.joined(separator: "\n")
    }

    private func collapsedSectionKeys(on outlineView: NSOutlineView?) -> Set<String> {
        guard let outlineView else { return [] }
        return Set(rootNodes.compactMap { node in
            guard case .section(let section) = node.kind,
                  node.isExpandable,
                  !outlineView.isItemExpanded(node) else { return nil }
            return section.persistenceKey
        })
    }

    // MARK: - Build Nodes

    private func buildNodes(
        localWorkspaces: [WorkspaceModel],
        remoteGroups: [(key: String, targets: [WorkspaceModel])],
        backgroundSessions: [SessionSummary] = []
    ) -> [SidebarNodeItem] {
        var nodes: [SidebarNodeItem] = []
        if !backgroundSessions.isEmpty {
            nodes.append(SidebarNodeItem(
                kind: .backgroundSessions,
                children: backgroundSessions.map { SidebarNodeItem(kind: .backgroundSession($0)) }
            ))
        }
        nodes.append(contentsOf: workspaceNodes(
            localWorkspaces: localWorkspaces,
            remoteGroups: remoteGroups
        ))
        return nodes
    }

    private func workspaceNodes(
        localWorkspaces: [WorkspaceModel],
        remoteGroups: [(key: String, targets: [WorkspaceModel])]
    ) -> [SidebarNodeItem] {
        let hasRemote = !remoteGroups.isEmpty

        if !hasRemote {
            // No sections — flat list like before
            return localWorkspaces.map { makeWorkspaceNode($0) }
        }

        // Build sectioned tree
        var sections: [SidebarNodeItem] = []

        // Local section
        if !localWorkspaces.isEmpty {
            let localChildren = localWorkspaces.map { makeWorkspaceNode($0) }
            sections.append(SidebarNodeItem(
                kind: .section(.local),
                children: localChildren
            ))
        }

        // Remote sections
        for group in remoteGroups {
            let displayTitle: String
            if let firstTarget = group.targets.first?.sshTarget {
                displayTitle = WorkspaceStore.remoteGroupDisplayTitle(for: firstTarget)
            } else {
                displayTitle = group.key
            }
            let remoteChildren = group.targets.map { makeWorkspaceNode($0) }
            sections.append(SidebarNodeItem(
                kind: .section(.remote(groupKey: group.key, displayTitle: displayTitle)),
                children: remoteChildren
            ))
        }

        return sections
    }

    /// Pure filter: removes detached nodes from the sidebar tree so they only
    /// appear in their torn-off window, never in the main sidebar.
    ///
    /// Rules (mirror `DetachedNodeRef`'s cases):
    /// - `.section(.remote(key, _))`: dropped entirely when
    ///   `.remoteGroup(key)` is in `detached` (whole server section torn off).
    /// - `.section(.local)`: the section itself cannot be detached, but its
    ///   workspace/worktree descendants are filtered recursively.
    /// - `.workspace(ws)`: dropped when `.workspace(ws.id)` is in `detached`.
    ///   Otherwise its worktree children are filtered: any
    ///   `.worktree(parentWS, wt)` whose `.worktree(workspaceID:, worktreeID:)`
    ///   is in `detached` is removed, but the parent workspace remains. Because
    ///   `SidebarNodeItem.children` is immutable (`let`), a new node is built
    ///   with the surviving children when any child is dropped.
    /// - `.worktree` at root level (no parent — unusual): kept as-is.
    ///
    /// Fast path: when `detached` is empty the input is returned unchanged so
    /// the common (non-detached) rebuild is allocation-free.
    static func filterRootNodes(
        _ nodes: [SidebarNodeItem],
        detached: Set<DetachedNodeRef>
    ) -> [SidebarNodeItem] {
        guard !detached.isEmpty else { return nodes }
        return nodes.compactMap { filterNode($0, detached: detached) }
    }

    /// Recurses through sections because mixed local/remote data wraps every
    /// workspace in a section node. Filtering root workspaces alone only works
    /// for the all-local, flat-list shape.
    private static func filterNode(
        _ node: SidebarNodeItem,
        detached: Set<DetachedNodeRef>
    ) -> SidebarNodeItem? {
        switch node.kind {
        case .backgroundSessions:
            // Not detachable; children are passed through unchanged.
            return rebuiltNode(node, detached: detached, keepWhenEmpty: true)
        case .backgroundSession:
            return node
        case .section(.remote(let key, _)):
            guard !detached.contains(.remoteGroup(key)) else { return nil }
            return rebuiltNode(node, detached: detached)
        case .section(.local):
            return rebuiltNode(node, detached: detached)
        case .workspace(let workspace):
            guard !detached.contains(.workspace(workspace.id)) else { return nil }
            return rebuiltNode(node, detached: detached, keepWhenEmpty: true)
        case .worktree(let workspace, let worktree):
            let ref = DetachedNodeRef.worktree(
                workspaceID: workspace.id,
                worktreeID: worktree.id
            )
            return detached.contains(ref) ? nil : node
        }
    }

    private static func rebuiltNode(
        _ node: SidebarNodeItem,
        detached: Set<DetachedNodeRef>,
        keepWhenEmpty: Bool = false
    ) -> SidebarNodeItem? {
        let filteredChildren = node.children.compactMap {
            filterNode($0, detached: detached)
        }
        guard keepWhenEmpty || !filteredChildren.isEmpty else { return nil }
        let unchanged = filteredChildren.count == node.children.count
            && zip(filteredChildren, node.children).allSatisfy { $0 === $1 }
        return unchanged
            ? node
            : SidebarNodeItem(kind: node.kind, children: filteredChildren)
    }

    private func makeWorkspaceNode(_ workspace: WorkspaceModel) -> SidebarNodeItem {
        let children: [SidebarNodeItem]
        if workspace.worktrees.count > 1 {
            children = workspace.worktrees.map { worktree in
                SidebarNodeItem(kind: .worktree(workspace, worktree))
            }
        } else {
            children = []
        }
        return SidebarNodeItem(kind: .workspace(workspace), children: children)
    }

    // MARK: - Selection Sync

    /// Returns true when it refreshed the rows (the selected node was found).
    @discardableResult
    private func synchronizeSelection(
        on outlineView: NSOutlineView,
        selectedWorkspaceID: UUID?
    ) -> Bool {
        guard let selectedID = selectedWorkspaceID else {
            isApplyingSelection = true
            outlineView.deselectAll(nil)
            isApplyingSelection = false
            return false
        }

        // Find the node matching the selected ID (could be workspace or worktree).
        let allNodes = rootNodes.flatMap { $0.flattened() }
        guard let targetNode = allNodes.first(where: { $0.nodeID == selectedID.uuidString }) else {
            return false
        }

        let row = outlineView.row(forItem: targetNode)
        guard row >= 0 else { return false }

        // Only update if it differs from current selection.
        if outlineView.selectedRow != row {
            isApplyingSelection = true
            outlineView.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
            outlineView.scrollRowToVisible(row)
            isApplyingSelection = false
        }

        // Refresh visible rows so isSelected is up-to-date in cell content.
        refreshVisibleRows(on: outlineView)
        return true
    }

    /// Re-applies cell content for every realized row, including rows AppKit
    /// keeps prepared outside the visible rect: those scroll back in without
    /// a new `viewFor` call, so a visible-rect-only pass leaves them stale.
    private func refreshVisibleRows(on outlineView: NSOutlineView) {
        let selectedRows = outlineView.selectedRowIndexes
        outlineView.enumerateAvailableRowViews { rowView, row in
            guard let node = outlineView.item(atRow: row) as? SidebarNodeItem,
                  let cell = rowView.view(atColumn: 0) as? SidebarCellView else {
                return
            }
            cell.apply(content: makeCellContent(for: node, isSelected: selectedRows.contains(row)))
        }
    }

    // MARK: - Cell Content

    private func makeCellContent(for node: SidebarNodeItem, isSelected: Bool) -> AnyView {
        guard let store, let theme else {
            return AnyView(EmptyView())
        }
        let activity = activityIndicator(for: node)
        // activeWorktreePath is unobserved, so the "current" badge arrives as
        // a plain value recomputed on every visible-row refresh.
        let isCurrentWorktree: Bool
        if case .worktree(let ws, let wt) = node.kind {
            isCurrentWorktree = ws.activeWorktreePath == wt.path.path
        } else {
            isCurrentWorktree = false
        }
        // `SidebarNodeRow` takes `theme` as a plain value (not @ObservedObject),
        // so SwiftUI cannot see that its body depends on `theme.activeTheme`.
        // When only the theme changes, a re-applied row is structurally equal to
        // the previous one and SwiftUI skips re-evaluating `body` (text/icon
        // colors stay stale until a hover forces a re-render). Tag the row with
        // the active theme id so a theme switch changes its identity and forces
        // a rebuild with the new colors.
        return AnyView(
            SidebarNodeRow(
                node: node,
                store: store,
                theme: theme,
                isSelected: isSelected,
                activityIndicator: activity,
                icon: SidebarNodeRow.icon(for: node, store: store),
                isCurrentWorktree: isCurrentWorktree
            )
            .id(theme.activeTheme.id)
        )
    }

    /// Computes the activity indicator for a sidebar node from the workspace's
    /// running-session counts. Returns `.working` when the node (or any of its
    /// worktrees) has at least one active TerminalTabController.
    private func activityIndicator(for node: SidebarNodeItem) -> SidebarIconActivityIndicator {
        switch node.kind {
        case .section, .backgroundSessions:
            return .none
        case .backgroundSession(let summary):
            guard let root = summary.programStatus?.records.first else { return .working }
            switch root.state {
            case .blocked: return .attention(.blocked)
            case .error: return .attention(.error)
            case .done: return .attention(.done)
            case .working, .idle, .none: return .working
            }
        case .workspace(let ws):
            return ws.sidebarActivityIndicator
        case .worktree(let ws, let wt):
            return ws.sidebarActivityIndicator(forWorktreePath: wt.path.path)
        }
    }

    // MARK: - Keyboard

    private func activateSelection() {
        guard let outlineView = container?.outlineView else { return }
        let row = outlineView.selectedRow
        guard row >= 0,
              let node = outlineView.item(atRow: row) as? SidebarNodeItem else { return }

        switch node.kind {
        case .section, .backgroundSessions:
            break
        case .backgroundSession(let summary):
            attachBackgroundSession(summary)
        case .workspace(let ws):
            store?.selectWorkspace(ws.id)
        case .worktree(_, let wt):
            store?.selectWorkspace(wt.id)
        }
    }

    /// Opens a tab attached to a background session (in its bound workspace,
    /// or the built-in terminal when the binding is unknown).
    private func attachBackgroundSession(_ summary: SessionSummary) {
        guard let store else { return }
        if SessionDaemonController.shared.attachBackgroundSession(summary, in: store) { return }
        guard let home = store.workspaces.first(where: { $0.isBuiltInDefaultTerminal }) else { return }
        var rebound = summary
        rebound.binding = DaemonSessionBinding(
            workspaceID: home.id,
            worktreePath: home.activeWorktreePath,
            tabID: UUID(),
            paneID: UUID()
        )
        if home.attachBackgroundSession(rebound) {
            store.selectWorkspace(home.id)
        }
    }

    private func toggleExpansionForSelection() {
        guard let outlineView = container?.outlineView else { return }
        let row = outlineView.selectedRow
        guard row >= 0,
              let node = outlineView.item(atRow: row) as? SidebarNodeItem,
              node.isExpandable else { return }

        if outlineView.isItemExpanded(node) {
            outlineView.collapseItem(node)
        } else {
            outlineView.expandItem(node)
        }
    }

    // MARK: - Context Menu

    private func contextMenu(forRow row: Int) -> NSMenu? {
        guard let outlineView = container?.outlineView,
              row >= 0,
              let node = outlineView.item(atRow: row) as? SidebarNodeItem else { return nil }

        let menu = NSMenu()

        switch node.kind {
        case .backgroundSessions:
            return nil

        case .backgroundSession(let summary):
            let attachItem = NSMenuItem(
                title: String(localized: "Attach in New Tab"),
                action: #selector(attachBackgroundSessionAction(_:)),
                keyEquivalent: ""
            )
            attachItem.target = self
            attachItem.representedObject = summary.sessionID.uuidString
            menu.addItem(attachItem)
            menu.addItem(.separator())
            let copyItem = NSMenuItem(
                title: String(localized: "Copy Session ID"),
                action: #selector(copyBackgroundSessionID(_:)),
                keyEquivalent: ""
            )
            copyItem.target = self
            copyItem.representedObject = summary.sessionID.uuidString
            menu.addItem(copyItem)
            let terminateItem = NSMenuItem(
                title: String(localized: "Terminate"),
                action: #selector(terminateBackgroundSession(_:)),
                keyEquivalent: ""
            )
            terminateItem.target = self
            terminateItem.representedObject = summary.sessionID.uuidString
            menu.addItem(terminateItem)
            return menu

        case .section(.remote(let groupKey, _)):
            // Remote server section: a single "Open in New Window" item to tear
            // the whole section off into its own window.
            let isRemoteDetached = store?.isDetached(.remoteGroup(groupKey)) ?? false
            let remoteItem = NSMenuItem(
                title: isRemoteDetached
                    ? String(localized: "Already in New Window")
                    : String(localized: "Open in New Window"),
                action: #selector(openRemoteGroupInNewWindow(_:)),
                keyEquivalent: ""
            )
            remoteItem.target = self
            remoteItem.representedObject = groupKey
            remoteItem.isEnabled = !isRemoteDetached
            menu.addItem(remoteItem)
            return menu

        case .section(.local):
            // The local section is not detachable.
            return nil

        case .workspace(let ws):
            for item in workspaceContextMenuItems(for: ws) {
                menu.addItem(item)
            }

        case .worktree(let ws, let wt):
            // Change Icon for worktree
            let iconItem = NSMenuItem(
                title: String(localized: "Change Icon…"),
                action: #selector(changeWorktreeIcon(_:)),
                keyEquivalent: ""
            )
            iconItem.target = self
            iconItem.representedObject = ["workspaceID": ws.id, "worktreePath": wt.path.path] as [String: Any]
            menu.addItem(iconItem)

            // Open in New Window — disabled + retitled when this worktree has
            // already been torn off into its own window.
            let isWorktreeDetached = store?.isDetached(
                .worktree(workspaceID: ws.id, worktreeID: wt.id)
            ) ?? false
            let wtNewItem = NSMenuItem(
                title: isWorktreeDetached
                    ? String(localized: "Already in New Window")
                    : String(localized: "Open in New Window"),
                action: #selector(openWorktreeInNewWindow(_:)),
                keyEquivalent: ""
            )
            wtNewItem.target = self
            wtNewItem.representedObject = ["workspaceID": ws.id, "worktreeID": wt.id] as [String: Any]
            wtNewItem.isEnabled = !isWorktreeDetached
            menu.addItem(wtNewItem)
        }

        return menu
    }

    /// Builds the workspace-case context menu items for a given workspace.
    /// Exposed (internal access, not private) so unit tests can verify menu shape
    /// without driving the outline view.
    func workspaceContextMenuItems(for ws: WorkspaceModel) -> [NSMenuItem] {
        var items: [NSMenuItem] = []

        // Change Icon
        let iconItem = NSMenuItem(
            title: String(localized: "Change Icon…"),
            action: #selector(changeWorkspaceIcon(_:)),
            keyEquivalent: ""
        )
        iconItem.target = self
        iconItem.representedObject = ws.id
        items.append(iconItem)

        // Open in New Window — disabled + retitled when this workspace has
        // already been torn off into its own window.
        let isWorkspaceDetached = store?.isDetached(.workspace(ws.id)) ?? false
        let newWindowItem = NSMenuItem(
            title: isWorkspaceDetached
                ? String(localized: "Already in New Window")
                : String(localized: "Open in New Window"),
            action: #selector(openWorkspaceInNewWindow(_:)),
            keyEquivalent: ""
        )
        newWindowItem.target = self
        newWindowItem.representedObject = ws.id
        newWindowItem.isEnabled = !isWorkspaceDetached
        items.append(newWindowItem)

        // Rename (only for repositories)
        if ws.kind == .repository {
            let renameItem = NSMenuItem(
                title: String(localized: "Rename…"),
                action: #selector(renameWorkspace(_:)),
                keyEquivalent: ""
            )
            renameItem.target = self
            renameItem.representedObject = ["id": ws.id, "name": ws.name] as [String: Any]
            items.append(renameItem)
        }

        // Delete (skip for the built-in default terminal)
        if ws.id != WorkspaceModel.builtInDefaultTerminalID {
            items.append(.separator())

            let deleteItem = NSMenuItem(
                title: String(localized: "Delete"),
                action: #selector(deleteWorkspace(_:)),
                keyEquivalent: ""
            )
            deleteItem.target = self
            deleteItem.representedObject = ws.id
            items.append(deleteItem)
        }

        return items
    }

    // MARK: - Context Menu Actions

    @objc private func attachBackgroundSessionAction(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String,
              let id = UUID(uuidString: raw),
              let summary = SessionDaemonController.shared.sessions[id] else { return }
        attachBackgroundSession(summary)
    }

    @objc private func copyBackgroundSessionID(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(raw, forType: .string)
    }

    @objc private func terminateBackgroundSession(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String, let id = UUID(uuidString: raw) else { return }
        Task { await SessionDaemonController.shared.kill(id) }
    }

    @objc private func changeWorkspaceIcon(_ sender: NSMenuItem) {
        guard let wsID = sender.representedObject as? UUID else { return }
        store?.sidebarIconCustomizationRequest = SidebarIconCustomizationRequest(
            target: .workspace(wsID)
        )
    }

    @objc private func renameWorkspace(_ sender: NSMenuItem) {
        guard let dict = sender.representedObject as? [String: Any],
              let id = dict["id"] as? UUID,
              let name = dict["name"] as? String else { return }
        requestRename?(id, name)
    }

    @objc private func deleteWorkspace(_ sender: NSMenuItem) {
        guard let wsID = sender.representedObject as? UUID else { return }
        requestDelete?(wsID)
    }

    @objc private func changeWorktreeIcon(_ sender: NSMenuItem) {
        guard let dict = sender.representedObject as? [String: Any],
              let workspaceID = dict["workspaceID"] as? UUID,
              let worktreePath = dict["worktreePath"] as? String else { return }
        store?.sidebarIconCustomizationRequest = SidebarIconCustomizationRequest(
            target: .worktree(workspaceID: workspaceID, worktreePath: worktreePath)
        )
    }

    /// Tear off a whole workspace into its own window.
    @objc private func openWorkspaceInNewWindow(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? UUID else { return }
        onDetachNode?(.workspace(id))
    }

    /// Tear off a single worktree into its own window (parent workspace stays).
    @objc private func openWorktreeInNewWindow(_ sender: NSMenuItem) {
        guard let dict = sender.representedObject as? [String: Any],
              let workspaceID = dict["workspaceID"] as? UUID,
              let worktreeID = dict["worktreeID"] as? UUID else { return }
        onDetachNode?(.worktree(workspaceID: workspaceID, worktreeID: worktreeID))
    }

    /// Tear off an entire remote server section into its own window.
    @objc private func openRemoteGroupInNewWindow(_ sender: NSMenuItem) {
        guard let key = sender.representedObject as? String else { return }
        onDetachNode?(.remoteGroup(key))
    }

    // MARK: - NSOutlineViewDataSource

    func outlineView(_ outlineView: NSOutlineView, numberOfChildrenOfItem item: Any?) -> Int {
        (item as? SidebarNodeItem)?.children.count ?? rootNodes.count
    }

    func outlineView(_ outlineView: NSOutlineView, child index: Int, ofItem item: Any?) -> Any {
        let nodes = (item as? SidebarNodeItem)?.children ?? rootNodes
        return nodes[index]
    }

    func outlineView(_ outlineView: NSOutlineView, isItemExpandable item: Any) -> Bool {
        (item as? SidebarNodeItem)?.isExpandable ?? false
    }

    // MARK: - Drag & Drop (NSOutlineViewDataSource)

    private func findSection(forWorkspaceID id: UUID) -> SidebarSection? {
        for node in rootNodes {
            if case .section(let section) = node.kind {
                if node.children.contains(where: {
                    if case .workspace(let ws) = $0.kind { return ws.id == id }
                    return false
                }) {
                    return section
                }
            }
        }
        return nil
    }

    /// Converts a root-level outline insertion point into the corresponding
    /// remote-group insertion point. The local section, when present, stays fixed.
    private func remoteGroupDestination(
        for groupKey: String,
        proposedItem item: Any?,
        proposedChildIndex index: Int
    ) -> (rootIndex: Int, groupIndex: Int)? {
        let fixedLeading = fixedLeadingRootCount
        let rootIndex: Int
        if let targetNode = item as? SidebarNodeItem {
            guard case .section(.remote) = targetNode.kind,
                  let targetRootIndex = rootNodes.firstIndex(where: { $0 === targetNode }) else {
                return nil
            }
            rootIndex = (index <= 0 ? targetRootIndex : targetRootIndex + 1) - fixedLeading
        } else {
            rootIndex = (index == -1 ? rootNodes.count : index) - fixedLeading
        }

        let sections = rootNodes.compactMap { node -> SidebarSection? in
            guard case .section(let section) = node.kind else { return nil }
            return section
        }
        guard let groupIndex = Self.remoteGroupInsertionIndex(
            for: groupKey,
            rootSections: sections,
            rootIndex: rootIndex
        ) else { return nil }

        return (rootIndex, groupIndex)
    }

    /// Returns a remote-group insertion index for a root-level outline drop.
    /// Keeping this separate makes the local-section pinning rule explicit.
    static func remoteGroupInsertionIndex(
        for groupKey: String,
        rootSections: [SidebarSection],
        rootIndex: Int
    ) -> Int? {
        guard let firstRemoteRootIndex = rootSections.firstIndex(where: { section in
            if case .remote = section { return true }
            return false
        }),
        rootIndex >= firstRemoteRootIndex,
        rootIndex <= rootSections.count,
        rootSections.contains(where: { section in
            if case .remote(let key, _) = section { return key == groupKey }
            return false
        }) else {
            return nil
        }
        return rootIndex - firstRemoteRootIndex
    }

    func outlineView(_ outlineView: NSOutlineView, pasteboardWriterForItem item: Any) -> NSPasteboardWriting? {
        guard let node = item as? SidebarNodeItem else { return nil }

        // Every draggable node now returns a `DetachPasteboardItem` that writes
        // BOTH the detach ref (for tear-off, read in Task 9's
        // `draggingSession(endedAt:)`) AND the legacy reorder payload (read by
        // `validateDrop`/`acceptDrop` below) so in-list reordering keeps working.
        switch node.kind {
        case .backgroundSessions, .backgroundSession:
            return nil
        case .section(.remote(let groupKey, _)):
            // Reorder payload (remote-group key) + detach ref.
            return DetachPasteboardItem(
                ref: .remoteGroup(groupKey),
                legacyReorderPayload: [(Self.remoteGroupDragType, groupKey)]
            )

        case .section(.local):
            // The local section is not draggable today.
            return nil

        case .workspace(let ws):
            // Reorder payload (workspace UUID) + detach ref.
            return DetachPasteboardItem(
                ref: .workspace(ws.id),
                legacyReorderPayload: [(Self.workspaceDragType, ws.id.uuidString)]
            )

        case .worktree(let ws, let wt):
            // NEW: worktree is now draggable, but ONLY for tear-off. It carries
            // no legacy reorder payload (worktrees are not reorder targets —
            // `validateDrop` below returns `[]` for them — so dragging one out
            // reaches `operation == []` in Task 9, which spawns a detached
            // window). In-list reorder behavior is unchanged.
            return DetachPasteboardItem(ref: .worktree(workspaceID: ws.id, worktreeID: wt.id))
        }
    }

    func outlineView(
        _ outlineView: NSOutlineView,
        validateDrop info: NSDraggingInfo,
        proposedItem item: Any?,
        proposedChildIndex index: Int
    ) -> NSDragOperation {
        if let groupKey = info.draggingPasteboard.string(forType: Self.remoteGroupDragType) {
            guard let destination = remoteGroupDestination(
                for: groupKey,
                proposedItem: item,
                proposedChildIndex: index
            ) else { return [] }
            outlineView.setDropItem(nil, dropChildIndex: destination.rootIndex)
            return .move
        }

        guard let payload = info.draggingPasteboard.string(forType: Self.workspaceDragType),
              let draggedID = UUID(uuidString: payload) else { return [] }

        let hasSections = rootNodes.contains { if case .section = $0.kind { return true }; return false }

        // When an expanded workspace is proposed as the drop target,
        // retarget the drop to its parent (section or root level).
        if let targetNode = item as? SidebarNodeItem, case .workspace = targetNode.kind {
            if hasSections {
                for sectionNode in rootNodes {
                    if let wsIndex = sectionNode.children.firstIndex(where: { $0 === targetNode }) {
                        let retargetIndex = index <= 0 ? wsIndex : wsIndex + 1
                        outlineView.setDropItem(sectionNode, dropChildIndex: retargetIndex)
                        if case .section(let targetSection) = sectionNode.kind {
                            guard let sourceSection = findSection(forWorkspaceID: draggedID) else { return [] }
                            return sourceSection.persistenceKey == targetSection.persistenceKey ? .move : []
                        }
                    }
                }
                return []
            } else {
                if let wsIndex = rootNodes.firstIndex(where: { $0 === targetNode }) {
                    let retargetIndex = index <= 0 ? wsIndex : wsIndex + 1
                    outlineView.setDropItem(nil, dropChildIndex: retargetIndex)
                    return .move
                }
                return []
            }
        }

        if hasSections {
            // Must drop into a section node
            guard let targetNode = item as? SidebarNodeItem,
                  case .section(let targetSection) = targetNode.kind else { return [] }

            // Find which section the dragged workspace belongs to
            guard let sourceSection = findSection(forWorkspaceID: draggedID) else { return [] }

            // Only allow drop within the same section
            return sourceSection.persistenceKey == targetSection.persistenceKey ? .move : []
        } else {
            // No sections — flat mode, drop at root level only. The pinned
            // background-sessions header (if any) is never a drop target.
            guard item == nil, index >= fixedLeadingRootCount else { return [] }
            outlineView.setDropItem(nil, dropChildIndex: max(index, fixedLeadingRootCount))
            return .move
        }
    }

    /// Number of non-workspace root nodes pinned at the top (background header).
    private var fixedLeadingRootCount: Int {
        if case .backgroundSessions = rootNodes.first?.kind { return 1 }
        return 0
    }

    func outlineView(
        _ outlineView: NSOutlineView,
        acceptDrop info: NSDraggingInfo,
        item: Any?,
        childIndex index: Int
    ) -> Bool {
        if let groupKey = info.draggingPasteboard.string(forType: Self.remoteGroupDragType) {
            guard let destination = remoteGroupDestination(
                for: groupKey,
                proposedItem: item,
                proposedChildIndex: index
            ) else { return false }
            store?.moveRemoteGroup(groupKey, to: destination.groupIndex)
            return true
        }

        guard let payload = info.draggingPasteboard.string(forType: Self.workspaceDragType),
              let draggedID = UUID(uuidString: payload) else { return false }

        let hasSections = rootNodes.contains { if case .section = $0.kind { return true }; return false }
        let fixedLeading = fixedLeadingRootCount

        if hasSections {
            guard let sectionNode = item as? SidebarNodeItem,
                  case .section(let section) = sectionNode.kind else { return false }

            let children = sectionNode.children
            guard let sourceIndex = children.firstIndex(where: {
                if case .workspace(let ws) = $0.kind { return ws.id == draggedID }
                return false
            }) else { return false }

            let destination = index == -1 ? children.count : index

            switch section {
            case .local:
                store?.moveLocalWorkspace(from: IndexSet(integer: sourceIndex), to: destination)
            case .remote(let groupKey, _):
                store?.moveRemoteWorkspace(groupKey: groupKey, from: IndexSet(integer: sourceIndex), to: destination)
            }
            return true
        } else {
            // Flat mode — local only. Outline indices are shifted by the
            // pinned background-sessions header.
            guard item == nil else { return false }
            guard let sourceIndex = rootNodes.firstIndex(where: {
                if case .workspace(let ws) = $0.kind { return ws.id == draggedID }
                return false
            }) else { return false }

            let destination = (index == -1 ? rootNodes.count : index) - fixedLeading
            store?.moveLocalWorkspace(from: IndexSet(integer: sourceIndex - fixedLeading), to: destination)
            return true
        }
    }

    // MARK: - NSOutlineViewDelegate

    func outlineView(_ outlineView: NSOutlineView, viewFor tableColumn: NSTableColumn?, item: Any) -> NSView? {
        guard let node = item as? SidebarNodeItem else { return nil }
        let identifier = NSUserInterfaceItemIdentifier("SidebarCell")
        let cell = outlineView.makeView(withIdentifier: identifier, owner: self) as? SidebarCellView
            ?? SidebarCellView()
        cell.identifier = identifier

        let row = outlineView.row(forItem: node)
        let isSelected = row >= 0 && outlineView.selectedRowIndexes.contains(row)
        cell.apply(content: makeCellContent(for: node, isSelected: isSelected))
        return cell
    }

    func outlineView(_ outlineView: NSOutlineView, rowViewForItem item: Any) -> NSTableRowView? {
        let rowView = SidebarRowView()
        if let theme {
            rowView.selectionFillColor = theme.sidebarSelectionFillNS
            rowView.selectionStrokeColor = theme.sidebarSelectionStrokeNS
        }
        return rowView
    }

    func outlineView(_ outlineView: NSOutlineView, heightOfRowByItem item: Any) -> CGFloat {
        guard let node = item as? SidebarNodeItem else { return 36 }
        switch node.kind {
        case .section, .backgroundSessions: return 24
        case .workspace: return 36
        case .worktree, .backgroundSession: return 28
        }
    }

    func outlineView(_ outlineView: NSOutlineView, shouldSelectItem item: Any) -> Bool {
        guard let node = item as? SidebarNodeItem else { return false }
        switch node.kind {
        case .section, .backgroundSessions: return false
        case .workspace, .worktree, .backgroundSession: return true
        }
    }

    func outlineViewItemDidCollapse(_ notification: Notification) {
        guard let node = notification.userInfo?["NSObject"] as? SidebarNodeItem,
              case .section(let section) = node.kind else { return }
        store?.collapsedSections.insert(section.persistenceKey)
        store?.saveWorkspaceState()
    }

    func outlineViewItemDidExpand(_ notification: Notification) {
        guard let node = notification.userInfo?["NSObject"] as? SidebarNodeItem,
              case .section(let section) = node.kind else { return }
        store?.collapsedSections.remove(section.persistenceKey)
        store?.saveWorkspaceState()
    }

    func outlineViewSelectionDidChange(_ notification: Notification) {
        guard !isApplyingSelection,
              let outlineView = notification.object as? NSOutlineView else { return }

        let row = outlineView.selectedRow
        guard row >= 0,
              let node = outlineView.item(atRow: row) as? SidebarNodeItem else { return }

        // Refresh visible cells to update isSelected state.
        refreshVisibleRows(on: outlineView)

        switch node.kind {
        case .section, .backgroundSessions:
            break
        case .backgroundSession(let summary):
            attachBackgroundSession(summary)
        case .workspace(let ws):
            store?.selectWorkspace(ws.id)
        case .worktree(_, let wt):
            store?.selectWorkspace(wt.id)
        }
    }
}

// MARK: - Drag completion

extension SidebarCoordinator {
    nonisolated static func shouldDetachDrag(
        operation: NSDragOperation,
        releasePoint: NSPoint,
        outlineRectInScreen: NSRect
    ) -> Bool {
        operation == [] && !outlineRectInScreen.contains(releasePoint)
    }

    /// `NSOutlineView` owns the dragging session, so completion is delivered
    /// through its outline-view delegate callback rather than the table-view
    /// or generic `NSDraggingSource` callback.
    @objc(outlineView:draggingSession:endedAtPoint:operation:)
    func outlineView(_ outlineView: NSOutlineView,
                     draggingSession session: NSDraggingSession,
                     endedAt screenPoint: NSPoint,
                     operation: NSDragOperation) {
        // Only tear off when NO in-list operation occurred (operation == [])
        // AND the release point is outside the outline view's frame. A valid
        // reorder yields a non-empty `operation`; a release inside the outline
        // view with no valid target also yields [] but must NOT tear off.
        guard outlineView === container?.outlineView,
              let window = outlineView.window else { return }

        let viewRectInScreen = window.convertToScreen(
            outlineView.convert(outlineView.bounds, to: nil)
        )
        guard Self.shouldDetachDrag(
            operation: operation,
            releasePoint: screenPoint,
            outlineRectInScreen: viewRectInScreen
        ) else { return }

        // Decode the detached ref from the pasteboard. The drag session's
        // pasteboard carries the `com.treemux.detach.ref` type written by
        // `DetachPasteboardItem`; it round-trips as the ref's JSON encoding.
        guard let payload = session.draggingPasteboard.string(forType: DetachPasteboardItem.detachType),
              let data = payload.data(using: .utf8),
              let ref = try? JSONDecoder().decode(DetachedNodeRef.self, from: data) else {
            return
        }

        onDetachNode?(ref)
    }
}
