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

    private struct WorktreeSignature: Equatable {
        let id: UUID
        let path: String
        let branch: String?
        let iconOverride: SidebarItemIcon?
    }

    private struct WorkspaceSignature: Equatable {
        let id: UUID
        let name: String
        let currentBranch: String?
        let icon: SidebarItemIcon?
        let worktrees: [WorktreeSignature]
    }

    private struct DataSignature: Equatable {
        let remoteGroupKeys: [String]
        let detached: Set<DetachedNodeRef>
        let workspaces: [WorkspaceSignature]
    }

    private struct CellRenderKey: Hashable {
        let structuralGeneration: Int
        let nodeID: String
        let themeID: String
        let sidebarSurfaceStyle: SidebarSurfaceStyle
        let isSelected: Bool
        let activitySummary: SidebarActivitySummary
        let icon: SidebarItemIcon?
        let isCurrentWorktree: Bool
        let isParentWorkspaceSelected: Bool
    }

    private var rootNodes: [SidebarNodeItem] = []
    private var flattenedNodes: [SidebarNodeItem] = []
    private var nodeByID: [String: SidebarNodeItem] = [:]
    private var isApplyingSelection = false
    private var isApplyingExpansionState = false
    private var lastDataSignature: DataSignature?
    private var structuralGeneration: Int = 0
    /// Activity summary per node at the last apply; a change refreshes the
    /// visible rows even when the tree structure is unchanged.
    private var lastActivitySignature: [String: SidebarActivitySummary] = [:]
    private var lastRenderedThemeKey: String = ""
    private var lastRenderedActiveWorktrees: [UUID: String] = [:]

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
        guard let outlineView = container?.outlineView else { return }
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
        let signature = Self.makeDataSignature(
            workspaces: allWorkspaces,
            remoteGroups: remoteGroups,
            detached: detached
        )
        let dataChanged = signature != lastDataSignature

        if dataChanged {
            lastDataSignature = signature
            structuralGeneration &+= 1
            // Build the tree from the store, then hide any nodes that have been
            // torn off into their own window (they live in detached child windows,
            // not the main sidebar). Applied here so buildNodes stays a pure
            // store-shape function while detach visibility is layered on top.
            let builtNodes = buildNodes(
                localWorkspaces: localWorkspaces,
                remoteGroups: remoteGroups
            )
            rootNodes = Self.filterRootNodes(builtNodes, detached: store.detachedNodes)
            rebuildNodeIndex()
            container?.reloadOutlineData()

            guard let outlineView = container?.outlineView else { return }
            let collapsedSectionKeys = store.collapsedSections
            let collapsedWorkspaceIDs = store.collapsedWorkspaces
            // Restore persisted expansion state for sections and workspaces
            // inside `beginUpdates`/`endUpdates`, suppressing delegate callbacks
            // so programmatic sync never mutates stored collapse state.
            isApplyingExpansionState = true
            outlineView.beginUpdates()
            for node in rootNodes {
                applyExpansionState(
                    to: node,
                    on: outlineView,
                    collapsedSections: collapsedSectionKeys,
                    collapsedWorkspaces: collapsedWorkspaceIDs
                )
            }
            outlineView.endUpdates()
            isApplyingExpansionState = false

            lastActivitySignature = activitySignature()
            lastRenderedThemeKey = "\(theme.activeTheme.id)|\(theme.sidebarSurfaceStyle)"
            lastRenderedActiveWorktrees = activeWorktreeSnapshot(for: allWorkspaces)
            synchronizeSelection(on: outlineView, selectedWorkspaceID: selectedWorkspaceID, forceRefresh: true)
        } else {
            guard let outlineView = container?.outlineView else { return }
            let activity = activitySignature()
            let activityChanged = activity != lastActivitySignature
            lastActivitySignature = activity
            let themeKey = "\(theme.activeTheme.id)|\(theme.sidebarSurfaceStyle)"
            let themeChanged = themeKey != lastRenderedThemeKey
            lastRenderedThemeKey = themeKey
            let activeWorktrees = activeWorktreeSnapshot(for: allWorkspaces)
            let activeWorktreeChanged = activeWorktrees != lastRenderedActiveWorktrees
            lastRenderedActiveWorktrees = activeWorktrees
            let needsRowRefresh = activityChanged || themeChanged || activeWorktreeChanged
            synchronizeSelection(
                on: outlineView,
                selectedWorkspaceID: selectedWorkspaceID,
                forceRefresh: needsRowRefresh
            )
        }
    }

    private func rebuildNodeIndex() {
        var flat: [SidebarNodeItem] = []
        var byID: [String: SidebarNodeItem] = [:]
        for root in rootNodes {
            let items = root.flattened()
            flat.append(contentsOf: items)
            for item in items {
                byID[item.nodeID] = item
            }
        }
        flattenedNodes = flat
        nodeByID = byID
    }

    private func activeWorktreeSnapshot(for workspaces: [WorkspaceModel]) -> [UUID: String] {
        var map: [UUID: String] = [:]
        map.reserveCapacity(workspaces.count)
        for ws in workspaces where !ws.worktrees.isEmpty {
            map[ws.id] = ws.activeWorktreePath
        }
        return map
    }

    /// Activity summary per node, compared across applies so session
    /// lifecycle and background daemon changes refresh rows in place.
    private func activitySignature() -> [String: SidebarActivitySummary] {
        var signature: [String: SidebarActivitySummary] = [:]
        signature.reserveCapacity(flattenedNodes.count)
        for node in flattenedNodes {
            signature[node.nodeID] = activitySummary(for: node)
        }
        return signature
    }

    private static func makeDataSignature(
        workspaces: [WorkspaceModel],
        remoteGroups: [(key: String, targets: [WorkspaceModel])],
        detached: Set<DetachedNodeRef>
    ) -> DataSignature {
        var wsSignatures: [WorkspaceSignature] = []
        wsSignatures.reserveCapacity(workspaces.count)
        for ws in workspaces {
            var wtSignatures: [WorktreeSignature] = []
            if !ws.worktrees.isEmpty {
                wtSignatures.reserveCapacity(ws.worktrees.count)
                for wt in ws.worktrees {
                    let wtPath = wt.path.path
                    wtSignatures.append(WorktreeSignature(
                        id: wt.id,
                        path: wtPath,
                        branch: wt.branch,
                        iconOverride: ws.worktreeIconOverrides[wtPath]
                    ))
                }
            }
            wsSignatures.append(WorkspaceSignature(
                id: ws.id,
                name: ws.name,
                currentBranch: ws.currentBranch,
                icon: ws.workspaceIcon,
                worktrees: wtSignatures
            ))
        }
        return DataSignature(
            remoteGroupKeys: remoteGroups.map(\.key),
            detached: detached,
            workspaces: wsSignatures
        )
    }

    // MARK: - Fingerprint

    static func dataFingerprint(
        workspaces: [WorkspaceModel],
        remoteGroups: [(key: String, targets: [WorkspaceModel])],
        detached: Set<DetachedNodeRef>
    ) -> String {
        var parts: [String] = []
        parts.append(contentsOf: remoteGroups.map { "section:\($0.key)" })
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

    /// Recursively applies persisted expansion state to a section or workspace node.
    private func applyExpansionState(
        to node: SidebarNodeItem,
        on outlineView: NSOutlineView,
        collapsedSections: Set<String>,
        collapsedWorkspaces: Set<UUID>
    ) {
        guard node.isExpandable else { return }

        switch node.kind {
        case .section(let section):
            if collapsedSections.contains(section.persistenceKey) {
                outlineView.collapseItem(node)
                return
            }
            outlineView.expandItem(node)
            for child in node.children where child.isExpandable {
                applyExpansionState(
                    to: child,
                    on: outlineView,
                    collapsedSections: collapsedSections,
                    collapsedWorkspaces: collapsedWorkspaces
                )
            }
        case .workspace(let workspace):
            if collapsedWorkspaces.contains(workspace.id) {
                outlineView.collapseItem(node)
            } else {
                outlineView.expandItem(node)
            }
        case .worktree:
            break
        }
    }

    // MARK: - Build Nodes

    private func buildNodes(
        localWorkspaces: [WorkspaceModel],
        remoteGroups: [(key: String, targets: [WorkspaceModel])]
    ) -> [SidebarNodeItem] {
        var nodes: [SidebarNodeItem] = []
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

    /// Synchronizes outline selection and refreshes visible rows ONLY when the
    /// selection changed or `forceRefresh` is requested.
    private func synchronizeSelection(
        on outlineView: NSOutlineView,
        selectedWorkspaceID: UUID?,
        forceRefresh: Bool
    ) {
        guard let selectedID = selectedWorkspaceID else {
            let hadSelection = outlineView.selectedRow >= 0
            if hadSelection {
                isApplyingSelection = true
                outlineView.deselectAll(nil)
                isApplyingSelection = false
            }
            if hadSelection || forceRefresh {
                refreshVisibleRows(on: outlineView)
            }
            return
        }

        // O(1) lookup via indexed `nodeByID`.
        guard let targetNode = nodeByID[selectedID.uuidString] else {
            if forceRefresh {
                refreshVisibleRows(on: outlineView)
            }
            return
        }

        let row = outlineView.row(forItem: targetNode)
        guard row >= 0 else {
            if forceRefresh {
                refreshVisibleRows(on: outlineView)
            }
            return
        }

        let selectionChanged = outlineView.selectedRow != row
        if selectionChanged {
            isApplyingSelection = true
            outlineView.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
            outlineView.scrollRowToVisible(row)
            isApplyingSelection = false
        }

        if selectionChanged || forceRefresh {
            refreshVisibleRows(on: outlineView)
        }
    }

    /// Re-applies cell content for every realized row, including rows AppKit
    /// keeps prepared outside the visible rect: those scroll back in without
    /// a new `viewFor` call, so a visible-rect-only pass leaves them stale.
    private func resolveSelectedParentWorkspaceID(on outlineView: NSOutlineView?) -> UUID? {
        if let outlineView, outlineView.selectedRow >= 0 {
            if let selectedItem = outlineView.item(atRow: outlineView.selectedRow) as? SidebarNodeItem,
               case .workspace(let ws) = selectedItem.kind {
                return ws.id
            }
            // A non-workspace row (e.g. a worktree) is selected; do not fall
            // back to a potentially stale `store.selectedWorkspaceID`.
            return nil
        }
        return store?.selectedWorkspaceID
    }

    private func refreshVisibleRows(on outlineView: NSOutlineView) {
        let selectedRows = outlineView.selectedRowIndexes
        let selectedParentWorkspaceID = resolveSelectedParentWorkspaceID(on: outlineView)
        // Hoist row palette resolution once per pass instead of per realized row.
        let rowPalette = theme.map { SidebarRowView.Palette.from($0) }
        outlineView.enumerateAvailableRowViews { rowView, row in
            if let face = rowView as? SidebarRowView, let rowPalette {
                face.apply(palette: rowPalette)
            }
            guard let node = outlineView.item(atRow: row) as? SidebarNodeItem,
                  let cell = rowView.view(atColumn: 0) as? SidebarCellView else {
                return
            }
            let isSelected = selectedRows.contains(row)
            let (content, renderKey) = makeCellContentWithKey(
                for: node,
                isSelected: isSelected,
                selectedParentWorkspaceID: selectedParentWorkspaceID
            )
            cell.apply(content: content, renderKey: renderKey)
        }
    }

    // MARK: - Cell Content

    private func makeCellContent(
        for node: SidebarNodeItem,
        isSelected: Bool,
        selectedParentWorkspaceID: UUID? = nil
    ) -> AnyView {
        makeCellContentWithKey(
            for: node,
            isSelected: isSelected,
            selectedParentWorkspaceID: selectedParentWorkspaceID
        ).content
    }

    private func makeCellContentWithKey(
        for node: SidebarNodeItem,
        isSelected: Bool,
        selectedParentWorkspaceID: UUID? = nil
    ) -> (content: AnyView, renderKey: AnyHashable?) {
        guard let store, let theme else {
            return (AnyView(EmptyView()), nil)
        }
        let summary = activitySummary(for: node)
        // activeWorktreePath is unobserved, so the "current" indicator arrives
        // as plain values recomputed on every visible-row refresh.
        let isCurrentWorktree: Bool
        let isParentWorkspaceSelected: Bool
        if case .worktree(let ws, let wt) = node.kind {
            isCurrentWorktree = ws.activeWorktreePath == wt.path.path
            let activeSelectedWorkspaceID = selectedParentWorkspaceID
                ?? resolveSelectedParentWorkspaceID(on: container?.outlineView)
            isParentWorkspaceSelected = activeSelectedWorkspaceID == ws.id
        } else {
            isCurrentWorktree = false
            isParentWorkspaceSelected = false
        }
        let resolvedIcon = SidebarNodeRow.icon(for: node, store: store)
        let renderKey = CellRenderKey(
            structuralGeneration: structuralGeneration,
            nodeID: node.nodeID,
            themeID: theme.activeTheme.id,
            sidebarSurfaceStyle: theme.sidebarSurfaceStyle,
            isSelected: isSelected,
            activitySummary: summary,
            icon: resolvedIcon,
            isCurrentWorktree: isCurrentWorktree,
            isParentWorkspaceSelected: isParentWorkspaceSelected
        )
        // `SidebarNodeRow` takes `theme` as a plain value (not @ObservedObject),
        // so SwiftUI cannot see that its body depends on `theme.activeTheme`.
        // Tag the row with the active theme id so a theme switch changes its
        // identity and forces a rebuild with the new colors.
        let view = AnyView(
            SidebarNodeRow(
                node: node,
                store: store,
                theme: theme,
                isSelected: isSelected,
                activitySummary: summary,
                icon: resolvedIcon,
                isCurrentWorktree: isCurrentWorktree,
                isParentWorkspaceSelected: isParentWorkspaceSelected
            )
            .id(theme.activeTheme.id)
        )
        return (view, renderKey)
    }

    /// Computes the activity summary for a sidebar node from opened terminal
    /// sessions and alive background server sessions.
    private func activitySummary(for node: SidebarNodeItem) -> SidebarActivitySummary {
        switch node.kind {
        case .section:
            return .empty
        case .workspace(let ws):
            return ws.sidebarActivitySummary()
        case .worktree(let ws, let wt):
            return ws.sidebarActivitySummary(forWorktreePath: wt.path.path)
        }
    }

    // MARK: - Keyboard

    private func activateSelection() {
        guard let outlineView = container?.outlineView else { return }
        let row = outlineView.selectedRow
        guard row >= 0,
              let node = outlineView.item(atRow: row) as? SidebarNodeItem else { return }

        switch node.kind {
        case .section:
            break
        case .workspace(let ws):
            store?.selectWorkspace(ws.id)
        case .worktree(_, let wt):
            store?.selectWorkspace(wt.id)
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
        guard let outlineView = container?.outlineView else { return nil }
        guard row >= 0,
              let node = outlineView.item(atRow: row) as? SidebarNodeItem else {
            return emptyAreaContextMenu()
        }

        let menu = NSMenu()

        switch node.kind {
        case .section(.remote(let groupKey, _)):
            // Remote server section: a single "Open in New Window" item to tear
            // the whole section off into its own window.
            let isRemoteDetached = store?.isDetached(.remoteGroup(groupKey)) ?? false
            let remoteItem = NSMenuItem(
                title: isRemoteDetached
                    ? String(localized: "Already in New Window", bundle: L10n.bundle)
                    : String(localized: "Open in New Window", bundle: L10n.bundle),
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
                title: String(localized: "Change Icon…", bundle: L10n.bundle),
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
                    ? String(localized: "Already in New Window", bundle: L10n.bundle)
                    : String(localized: "Open in New Window", bundle: L10n.bundle),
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
            title: String(localized: "Change Icon…", bundle: L10n.bundle),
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
                ? String(localized: "Already in New Window", bundle: L10n.bundle)
                : String(localized: "Open in New Window", bundle: L10n.bundle),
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
                title: String(localized: "Rename…", bundle: L10n.bundle),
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
                title: String(localized: "Delete", bundle: L10n.bundle),
                action: #selector(deleteWorkspace(_:)),
                keyEquivalent: ""
            )
            deleteItem.target = self
            deleteItem.representedObject = ws.id
            items.append(deleteItem)
        }

        return items
    }

    private func emptyAreaContextMenu() -> NSMenu {
        let menu = NSMenu()
        let openItem = NSMenuItem(
            title: String(localized: "Open Project…", bundle: L10n.bundle),
            action: #selector(openProjectFromSidebarMenu(_:)),
            keyEquivalent: ""
        )
        openItem.target = self
        menu.addItem(openItem)

        menu.addItem(.separator())

        let settingsItem = NSMenuItem(
            title: String(localized: "Settings…", bundle: L10n.bundle),
            action: #selector(openSettingsFromSidebarMenu(_:)),
            keyEquivalent: ""
        )
        settingsItem.target = self
        menu.addItem(settingsItem)
        return menu
    }

    @objc private func openProjectFromSidebarMenu(_ sender: NSMenuItem) {
        store?.addWorkspaceFromOpenPanel()
    }

    @objc private func openSettingsFromSidebarMenu(_ sender: NSMenuItem) {
        store?.showSettings = true
    }

    // MARK: - Context Menu Actions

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
        let rootIndex: Int
        if let targetNode = item as? SidebarNodeItem {
            guard case .section(.remote) = targetNode.kind,
                  let targetRootIndex = rootNodes.firstIndex(where: { $0 === targetNode }) else {
                return nil
            }
            rootIndex = index <= 0 ? targetRootIndex : targetRootIndex + 1
        } else {
            rootIndex = index == -1 ? rootNodes.count : index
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
            // No sections — flat mode, drop at root level only.
            guard item == nil else { return [] }
            outlineView.setDropItem(nil, dropChildIndex: index)
            return .move
        }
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
            // Flat mode — local only.
            guard item == nil else { return false }
            guard let sourceIndex = rootNodes.firstIndex(where: {
                if case .workspace(let ws) = $0.kind { return ws.id == draggedID }
                return false
            }) else { return false }

            let destination = index == -1 ? rootNodes.count : index
            store?.moveLocalWorkspace(from: IndexSet(integer: sourceIndex), to: destination)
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
        // The row view draws the selection / hover faces (full row width, see
        // SidebarRowView); it needs the theme's face colors.
        let row = SidebarRowView()
        if let theme { row.apply(palette: SidebarRowView.Palette.from(theme)) }
        return row
    }

    func outlineView(_ outlineView: NSOutlineView, didRemove rowView: NSTableRowView, forRow row: Int) {
        if let sidebarRow = rowView as? SidebarRowView {
            (outlineView as? SidebarOutlineView)?.rowViewDidLeaveOutline(sidebarRow)
        }
    }

    /// Row heights. Each value is mirrored by the SwiftUI row's `minHeight` in
    /// `SidebarNodeRow.swift`: section 28, workspace 36 (32pt selection face,
    /// 22pt tile with comfortable vertical breathing room), worktree 30 (26pt
    /// selection face, 16pt circular tile). The fallback matches workspace height
    /// and `outlineView.rowHeight`.
    func outlineView(_ outlineView: NSOutlineView, heightOfRowByItem item: Any) -> CGFloat {
        guard let node = item as? SidebarNodeItem else { return 36 }
        switch node.kind {
        case .section: return 28
        case .workspace: return 36
        case .worktree: return 30
        }
    }

    func outlineView(_ outlineView: NSOutlineView, shouldSelectItem item: Any) -> Bool {
        guard let node = item as? SidebarNodeItem else { return false }
        switch node.kind {
        case .section: return false
        case .workspace, .worktree: return true
        }
    }

    func outlineViewItemDidCollapse(_ notification: Notification) {
        (notification.object as? SidebarOutlineView)?.syncHoverToCurrentMouseLocation(animated: false)
        guard !isApplyingExpansionState,
              let node = notification.userInfo?["NSObject"] as? SidebarNodeItem else { return }
        switch node.kind {
        case .section(let section):
            store?.collapsedSections.insert(section.persistenceKey)
            store?.saveWorkspaceState(structureChanged: false)
        case .workspace(let workspace):
            store?.collapsedWorkspaces.insert(workspace.id)
            store?.saveWorkspaceState(structureChanged: false)
        case .worktree:
            break
        }
    }

    func outlineViewItemDidExpand(_ notification: Notification) {
        (notification.object as? SidebarOutlineView)?.syncHoverToCurrentMouseLocation(animated: false)
        guard !isApplyingExpansionState,
              let node = notification.userInfo?["NSObject"] as? SidebarNodeItem else { return }
        switch node.kind {
        case .section(let section):
            store?.collapsedSections.remove(section.persistenceKey)
            store?.saveWorkspaceState(structureChanged: false)
            // When expanding a section that was collapsed during a reload,
            // restore its child workspaces' expansion states so non-collapsed
            // projects open while collapsed ones stay closed.
            if let outlineView = notification.object as? NSOutlineView, let store {
                let collapsedSections = store.collapsedSections
                let collapsedWorkspaces = store.collapsedWorkspaces
                isApplyingExpansionState = true
                outlineView.beginUpdates()
                for child in node.children where child.isExpandable {
                    applyExpansionState(
                        to: child,
                        on: outlineView,
                        collapsedSections: collapsedSections,
                        collapsedWorkspaces: collapsedWorkspaces
                    )
                }
                outlineView.endUpdates()
                isApplyingExpansionState = false
            }
        case .workspace(let workspace):
            store?.collapsedWorkspaces.remove(workspace.id)
            store?.saveWorkspaceState(structureChanged: false)
        case .worktree:
            break
        }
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
        case .section:
            break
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
        defer {
            (outlineView as? SidebarOutlineView)?.syncHoverToCurrentMouseLocation(animated: false)
        }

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
