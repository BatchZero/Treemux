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
    }

    let kind: Kind
    let children: [SidebarNodeItem]
    let nodeID: String
    private let cachedHash: Int

    init(kind: Kind, children: [SidebarNodeItem] = []) {
        self.kind = kind
        self.children = children
        let id: String
        switch kind {
        case .section(let section): id = "section:\(section.persistenceKey)"
        case .workspace(let ws): id = ws.id.uuidString
        case .worktree(_, let wt): id = wt.id.uuidString
        }
        self.nodeID = id
        self.cachedHash = id.hashValue
        super.init()
    }

    var workspace: WorkspaceModel? {
        switch kind {
        case .section: return nil
        case .workspace(let ws): return ws
        case .worktree(let ws, _): return ws
        }
    }

    var worktree: WorktreeModel? {
        switch kind {
        case .section: return nil
        case .workspace: return nil
        case .worktree(_, let wt): return wt
        }
    }

    var isExpandable: Bool { !children.isEmpty }

    func flattened() -> [SidebarNodeItem] {
        var result: [SidebarNodeItem] = []
        collectFlattened(into: &result)
        return result
    }

    private func collectFlattened(into result: inout [SidebarNodeItem]) {
        result.append(self)
        for child in children {
            child.collectFlattened(into: &result)
        }
    }

    override var hash: Int { cachedHash }

    override func isEqual(_ object: Any?) -> Bool {
        guard let other = object as? SidebarNodeItem else { return false }
        return nodeID == other.nodeID
    }
}
