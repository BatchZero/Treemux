//
//  SidebarNodeItem.swift
//  Treemux

import Foundation

enum SidebarSection: Hashable {
    case local
    case remote(groupKey: String, displayTitle: String)

    var persistenceKey: String {
        switch self {
        case .local: return "local"
        case .remote(let groupKey, _): return groupKey
        }
    }

    // Identity is based on persistenceKey only (groupKey for remote),
    // not displayTitle which may change if SSH config is edited.
    static func == (lhs: SidebarSection, rhs: SidebarSection) -> Bool {
        lhs.persistenceKey == rhs.persistenceKey
    }

    func hash(into hasher: inout Hasher) {
        hasher.combine(persistenceKey)
    }
}

/// Tree node used by the AppKit NSOutlineView sidebar.
final class SidebarNodeItem: NSObject {
    enum Kind {
        case section(SidebarSection)
        case workspace(WorkspaceModel)
        case worktree(WorkspaceModel, WorktreeModel)
        /// Header of the "Background Sessions" group: daemon sessions that are
        /// alive but not attached to any pane.
        case backgroundSessions
        /// One live background session.
        case backgroundSession(SessionSummary)
    }

    let kind: Kind
    let children: [SidebarNodeItem]

    init(kind: Kind, children: [SidebarNodeItem] = []) {
        self.kind = kind
        self.children = children
    }

    var nodeID: String {
        switch kind {
        case .section(let section): return "section:\(section.persistenceKey)"
        case .workspace(let ws): return ws.id.uuidString
        case .worktree(_, let wt): return wt.id.uuidString
        case .backgroundSessions: return "section:background-sessions"
        case .backgroundSession(let summary): return "background:\(summary.sessionID.uuidString)"
        }
    }

    var workspace: WorkspaceModel? {
        switch kind {
        case .section: return nil
        case .workspace(let ws): return ws
        case .worktree(let ws, _): return ws
        case .backgroundSessions, .backgroundSession: return nil
        }
    }

    var worktree: WorktreeModel? {
        switch kind {
        case .section: return nil
        case .workspace: return nil
        case .worktree(_, let wt): return wt
        case .backgroundSessions, .backgroundSession: return nil
        }
    }

    var backgroundSession: SessionSummary? {
        if case .backgroundSession(let summary) = kind { return summary }
        return nil
    }

    var isExpandable: Bool { !children.isEmpty }

    func flattened() -> [SidebarNodeItem] {
        [self] + children.flatMap { $0.flattened() }
    }

    override var hash: Int { nodeID.hashValue }

    override func isEqual(_ object: Any?) -> Bool {
        guard let other = object as? SidebarNodeItem else { return false }
        return nodeID == other.nodeID
    }
}
