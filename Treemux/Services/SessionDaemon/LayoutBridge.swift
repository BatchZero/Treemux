//
//  LayoutBridge.swift
//  Treemux
//
//  Lossless bidirectional conversion between the GUI's `PersistedWorkspaceState`
//  / `SessionLayoutNode` and the server's pure-Foundation `ServerLayoutSnapshot`
//  / `ServerLayoutNode`.
//

import Foundation

enum LayoutBridge {
    private static let encoder: JSONEncoder = {
        let e = JSONEncoder()
        e.outputFormatting = [.sortedKeys]
        return e
    }()
    private static let decoder = JSONDecoder()

    static func toServerSnapshot(
        _ state: PersistedWorkspaceState,
        revision: UInt64 = 0,
        updatedByClientID: String? = nil
    ) -> ServerLayoutSnapshot {
        let detachedJSON: Data? = state.detachedNodes.flatMap { try? encoder.encode(Array($0)) }
        return ServerLayoutSnapshot(
            version: state.version,
            revision: revision,
            updatedAt: Date(),
            updatedByClientID: updatedByClientID,
            selectedWorkspaceID: state.selectedWorkspaceID,
            workspaces: state.workspaces.map(toServerWorkspace),
            collapsedSections: state.collapsedSections,
            collapsedWorkspaces: state.collapsedWorkspaces,
            remoteGroupOrder: state.remoteGroupOrder,
            detachedNodesJSON: detachedJSON
        )
    }

    static func toPersistedWorkspaceState(_ snapshot: ServerLayoutSnapshot) -> PersistedWorkspaceState {
        let detached: Set<DetachedNodeRef>? = snapshot.detachedNodesJSON.flatMap {
            (try? decoder.decode([DetachedNodeRef].self, from: $0)).map(Set.init)
        }
        return PersistedWorkspaceState(
            version: snapshot.version,
            selectedWorkspaceID: snapshot.selectedWorkspaceID,
            workspaces: snapshot.workspaces.map(toWorkspaceRecord),
            collapsedSections: snapshot.collapsedSections,
            collapsedWorkspaces: snapshot.collapsedWorkspaces,
            remoteGroupOrder: snapshot.remoteGroupOrder,
            detachedNodes: detached
        )
    }

    static func toServerLayoutNode(_ node: SessionLayoutNode) -> ServerLayoutNode {
        switch node {
        case .pane(let leaf):
            return .pane(leaf.paneID)
        case .split(let split):
            return .split(
                id: split.id,
                axis: split.axis == .horizontal ? .horizontal : .vertical,
                fraction: split.fraction,
                first: toServerLayoutNode(split.first),
                second: toServerLayoutNode(split.second),
                isFractionManual: split.isFractionManual
            )
        }
    }

    static func toSessionLayoutNode(_ node: ServerLayoutNode) -> SessionLayoutNode {
        switch node {
        case .pane(let paneID):
            return .pane(PaneLeaf(paneID: paneID))
        case .split(let id, let axis, let fraction, let first, let second, let manual):
            return .split(PaneSplitNode(
                id: id,
                axis: axis == .horizontal ? .horizontal : .vertical,
                fraction: fraction,
                first: toSessionLayoutNode(first),
                second: toSessionLayoutNode(second),
                isFractionManual: manual
            ))
        }
    }

    // MARK: - Helpers

    private static func toServerWorkspace(_ record: WorkspaceRecord) -> ServerWorkspaceRecord {
        ServerWorkspaceRecord(
            id: record.id,
            kind: record.kind.rawValue,
            name: record.name,
            repositoryPath: record.repositoryPath,
            isPinned: record.isPinned,
            isArchived: record.isArchived,
            sshTargetJSON: record.sshTarget.flatMap { try? encoder.encode($0) },
            worktreeStates: record.worktreeStates.map(toServerWorktree),
            worktreeOrder: record.worktreeOrder,
            workspaceIconJSON: record.workspaceIcon.flatMap { try? encoder.encode($0) },
            worktreeIconOverridesJSON: record.worktreeIconOverrides.flatMap { try? encoder.encode($0) },
            isBuiltInDefaultTerminal: record.isBuiltInDefaultTerminal
        )
    }

    private static func toWorkspaceRecord(_ record: ServerWorkspaceRecord) -> WorkspaceRecord {
        let kind = WorkspaceKindRecord(rawValue: record.kind) ?? .repository
        let sshTarget = record.sshTargetJSON.flatMap { try? decoder.decode(SSHTarget.self, from: $0) }
        let workspaceIcon = record.workspaceIconJSON.flatMap { try? decoder.decode(SidebarItemIcon.self, from: $0) }
        let worktreeIconOverrides = record.worktreeIconOverridesJSON.flatMap {
            try? decoder.decode([String: SidebarItemIcon].self, from: $0)
        }
        return WorkspaceRecord(
            id: record.id,
            kind: kind,
            name: record.name,
            repositoryPath: record.repositoryPath,
            isPinned: record.isPinned,
            isArchived: record.isArchived,
            sshTarget: sshTarget,
            worktreeStates: record.worktreeStates.map(toWorktreeRecord),
            worktreeOrder: record.worktreeOrder,
            workspaceIcon: workspaceIcon,
            worktreeIconOverrides: worktreeIconOverrides,
            isBuiltInDefaultTerminal: record.isBuiltInDefaultTerminal
        )
    }

    private static func toServerWorktree(_ record: WorktreeSessionStateRecord) -> ServerWorktreeRecord {
        ServerWorktreeRecord(
            worktreePath: record.worktreePath,
            branch: record.branch,
            tabs: record.tabs.map(toServerTab),
            selectedTabID: record.selectedTabID
        )
    }

    private static func toWorktreeRecord(_ record: ServerWorktreeRecord) -> WorktreeSessionStateRecord {
        WorktreeSessionStateRecord(
            worktreePath: record.worktreePath,
            branch: record.branch,
            tabs: record.tabs.map(toTabRecord),
            selectedTabID: record.selectedTabID
        )
    }

    static func toServerTab(_ record: WorkspaceTabStateRecord) -> ServerTabRecord {
        ServerTabRecord(
            id: record.id,
            title: record.title,
            isManuallyNamed: record.isManuallyNamed,
            kind: record.kind.rawValue,
            layout: record.layout.map(toServerLayoutNode),
            panes: record.panes.map(toServerPane),
            focusedPaneID: record.focusedPaneID,
            zoomedPaneID: record.zoomedPaneID,
            fileBrowserStateJSON: record.fileBrowserState.flatMap { try? encoder.encode($0) }
        )
    }

    static func toTabRecord(_ record: ServerTabRecord) -> WorkspaceTabStateRecord {
        let kind = WorkspaceTabKind(rawValue: record.kind) ?? .terminal
        let fbState = record.fileBrowserStateJSON.flatMap { try? decoder.decode(FileBrowserTabState.self, from: $0) }
        return WorkspaceTabStateRecord(
            id: record.id,
            title: record.title,
            isManuallyNamed: record.isManuallyNamed,
            kind: kind,
            layout: record.layout.map(toSessionLayoutNode),
            panes: record.panes.map(toPaneSnapshot),
            focusedPaneID: record.focusedPaneID,
            zoomedPaneID: record.zoomedPaneID,
            fileBrowserState: fbState
        )
    }

    static func toServerPane(_ pane: PaneSnapshot) -> ServerPaneRecord {
        ServerPaneRecord(
            id: pane.id,
            sessionID: pane.sessionID,
            workingDirectory: pane.workingDirectory,
            detectedTmuxSession: pane.detectedTmuxSession,
            backendJSON: try? encoder.encode(pane.backend)
        )
    }

    static func toPaneSnapshot(_ pane: ServerPaneRecord) -> PaneSnapshot {
        let backend: SessionBackendConfiguration = pane.backendJSON
            .flatMap { try? decoder.decode(SessionBackendConfiguration.self, from: $0) }
            ?? .localShell(.defaultShell())
        return PaneSnapshot(
            id: pane.id,
            backend: backend,
            workingDirectory: pane.workingDirectory,
            detectedTmuxSession: pane.detectedTmuxSession,
            sessionID: pane.sessionID
        )
    }
}
