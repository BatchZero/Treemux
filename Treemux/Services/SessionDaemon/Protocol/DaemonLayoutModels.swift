//
//  DaemonLayoutModels.swift
//  Treemux
//
//  Pure-Foundation layout single-source-of-truth models owned by
//  `treemux-helper server` and replicated to GUI / CLI / remote clients.
//  Shared across Treemux, treemux-helper (macOS + Linux musl), and TreemuxTests.
//

import Foundation

enum ServerSplitAxis: String, Codable, Equatable, Hashable, Sendable {
    case horizontal
    case vertical
}

/// Pure-Foundation split tree matching the GUI's `SessionLayoutNode`.
indirect enum ServerLayoutNode: Codable, Equatable, Sendable {
    case pane(UUID)
    case split(
        id: UUID,
        axis: ServerSplitAxis,
        fraction: Double,
        first: ServerLayoutNode,
        second: ServerLayoutNode,
        isFractionManual: Bool
    )

    static func clampFraction(_ fraction: Double) -> Double {
        min(max(fraction, 0.12), 0.88)
    }

    var paneIDs: [UUID] {
        switch self {
        case .pane(let id):
            return [id]
        case .split(_, _, _, let first, let second, _):
            return first.paneIDs + second.paneIDs
        }
    }

    @discardableResult
    mutating func splitPane(
        targetPaneID: UUID,
        newPaneID: UUID,
        axis: ServerSplitAxis,
        newFirst: Bool = false,
        fraction: Double = 0.5
    ) -> Bool {
        let clamped = Self.clampFraction(fraction)
        switch self {
        case .pane(let id):
            guard id == targetPaneID else { return false }
            let existing = ServerLayoutNode.pane(id)
            let created = ServerLayoutNode.pane(newPaneID)
            self = .split(
                id: UUID(),
                axis: axis,
                fraction: clamped,
                first: newFirst ? created : existing,
                second: newFirst ? existing : created,
                isFractionManual: false
            )
            return true
        case .split(let id, let splitAxis, let splitFraction, var first, var second, let manual):
            if first.splitPane(targetPaneID: targetPaneID, newPaneID: newPaneID, axis: axis, newFirst: newFirst, fraction: clamped) {
                self = .split(id: id, axis: splitAxis, fraction: splitFraction, first: first, second: second, isFractionManual: manual)
                return true
            }
            if second.splitPane(targetPaneID: targetPaneID, newPaneID: newPaneID, axis: axis, newFirst: newFirst, fraction: clamped) {
                self = .split(id: id, axis: splitAxis, fraction: splitFraction, first: first, second: second, isFractionManual: manual)
                return true
            }
            return false
        }
    }

    @discardableResult
    mutating func removePane(_ targetPaneID: UUID) -> Bool {
        switch self {
        case .pane:
            return false
        case .split(let id, let axis, let fraction, var first, var second, let manual):
            if case .pane(let firstID) = first, firstID == targetPaneID {
                self = second
                return true
            }
            if case .pane(let secondID) = second, secondID == targetPaneID {
                self = first
                return true
            }
            if first.removePane(targetPaneID) {
                self = .split(id: id, axis: axis, fraction: fraction, first: first, second: second, isFractionManual: manual)
                return true
            }
            if second.removePane(targetPaneID) {
                self = .split(id: id, axis: axis, fraction: fraction, first: first, second: second, isFractionManual: manual)
                return true
            }
            return false
        }
    }

    @discardableResult
    mutating func updateFraction(splitID: UUID, fraction: Double, isManual: Bool = true) -> Bool {
        switch self {
        case .pane:
            return false
        case .split(let id, let axis, let current, var first, var second, let manual):
            if id == splitID {
                self = .split(
                    id: id,
                    axis: axis,
                    fraction: Self.clampFraction(fraction),
                    first: first,
                    second: second,
                    isFractionManual: isManual
                )
                return true
            }
            if first.updateFraction(splitID: splitID, fraction: fraction, isManual: isManual) {
                self = .split(id: id, axis: axis, fraction: current, first: first, second: second, isFractionManual: manual)
                return true
            }
            if second.updateFraction(splitID: splitID, fraction: fraction, isManual: isManual) {
                self = .split(id: id, axis: axis, fraction: current, first: first, second: second, isFractionManual: manual)
                return true
            }
            return false
        }
    }

    @discardableResult
    mutating func swapPanes(_ firstID: UUID, _ secondID: UUID) -> Bool {
        guard firstID != secondID else { return false }
        let all = paneIDs
        guard all.contains(firstID), all.contains(secondID) else { return false }
        self = replacingPanes(firstID, secondID)
        return true
    }

    private func replacingPanes(_ a: UUID, _ b: UUID) -> ServerLayoutNode {
        switch self {
        case .pane(let id):
            if id == a { return .pane(b) }
            if id == b { return .pane(a) }
            return self
        case .split(let id, let axis, let fraction, let first, let second, let manual):
            return .split(
                id: id,
                axis: axis,
                fraction: fraction,
                first: first.replacingPanes(a, b),
                second: second.replacingPanes(a, b),
                isFractionManual: manual
            )
        }
    }
}

struct ServerPaneRecord: Codable, Equatable, Sendable {
    var id: UUID
    var sessionID: UUID?
    var workingDirectory: String?
    var detectedTmuxSession: String?
    /// Opaque JSON of the GUI's `SessionBackendConfiguration` so the server
    /// stays UI-independent while preserving full launch metadata.
    var backendJSON: Data?

    init(
        id: UUID,
        sessionID: UUID? = nil,
        workingDirectory: String? = nil,
        detectedTmuxSession: String? = nil,
        backendJSON: Data? = nil
    ) {
        self.id = id
        self.sessionID = sessionID
        self.workingDirectory = workingDirectory
        self.detectedTmuxSession = detectedTmuxSession
        self.backendJSON = backendJSON
    }
}

struct ServerTabRecord: Codable, Equatable, Sendable {
    var id: UUID
    var title: String
    var isManuallyNamed: Bool
    /// `"terminal"` | `"fileBrowser"`
    var kind: String
    var layout: ServerLayoutNode?
    var panes: [ServerPaneRecord]
    var focusedPaneID: UUID?
    var zoomedPaneID: UUID?
    /// Opaque JSON of `FileBrowserTabState` when `kind == "fileBrowser"`.
    var fileBrowserStateJSON: Data?

    init(
        id: UUID = UUID(),
        title: String,
        isManuallyNamed: Bool = false,
        kind: String = "terminal",
        layout: ServerLayoutNode? = nil,
        panes: [ServerPaneRecord] = [],
        focusedPaneID: UUID? = nil,
        zoomedPaneID: UUID? = nil,
        fileBrowserStateJSON: Data? = nil
    ) {
        self.id = id
        self.title = title
        self.isManuallyNamed = isManuallyNamed
        self.kind = kind
        self.layout = layout
        self.panes = panes
        self.focusedPaneID = focusedPaneID
        self.zoomedPaneID = zoomedPaneID
        self.fileBrowserStateJSON = fileBrowserStateJSON
    }
}

struct ServerWorktreeRecord: Codable, Equatable, Sendable {
    var worktreePath: String
    var branch: String?
    var tabs: [ServerTabRecord]
    var selectedTabID: UUID?
}

struct ServerWorkspaceRecord: Codable, Equatable, Sendable {
    var id: UUID
    /// `"repository"` | `"localTerminal"`
    var kind: String
    var name: String
    var repositoryPath: String?
    var isPinned: Bool
    var isArchived: Bool
    var sshTargetJSON: Data?
    var worktreeStates: [ServerWorktreeRecord]
    var worktreeOrder: [String]?
    var workspaceIconJSON: Data?
    var worktreeIconOverridesJSON: Data?
    var isBuiltInDefaultTerminal: Bool
}

/// Authoritative server-owned layout state replicated to all connected clients.
struct ServerLayoutSnapshot: Codable, Equatable, Sendable {
    var version: Int
    var revision: UInt64
    var updatedAt: Date
    var updatedByClientID: String?
    var selectedWorkspaceID: UUID?
    var workspaces: [ServerWorkspaceRecord]
    var collapsedSections: [String]?
    var collapsedWorkspaces: [UUID]?
    var remoteGroupOrder: [String]?
    var detachedNodesJSON: Data?

    init(
        version: Int = 1,
        revision: UInt64 = 0,
        updatedAt: Date = Date(),
        updatedByClientID: String? = nil,
        selectedWorkspaceID: UUID? = nil,
        workspaces: [ServerWorkspaceRecord] = [],
        collapsedSections: [String]? = nil,
        collapsedWorkspaces: [UUID]? = nil,
        remoteGroupOrder: [String]? = nil,
        detachedNodesJSON: Data? = nil
    ) {
        self.version = version
        self.revision = revision
        self.updatedAt = updatedAt
        self.updatedByClientID = updatedByClientID
        self.selectedWorkspaceID = selectedWorkspaceID
        self.workspaces = workspaces
        self.collapsedSections = collapsedSections
        self.collapsedWorkspaces = collapsedWorkspaces
        self.remoteGroupOrder = remoteGroupOrder
        self.detachedNodesJSON = detachedNodesJSON
    }

    static var empty: ServerLayoutSnapshot {
        ServerLayoutSnapshot(revision: 0, updatedAt: Date(timeIntervalSince1970: 0))
    }

    /// Every daemon `sessionID` referenced anywhere in the server layout tree.
    var referencedSessionIDs: Set<UUID> {
        var ids = Set<UUID>()
        for ws in workspaces {
            for wt in ws.worktreeStates {
                for tab in wt.tabs {
                    for pane in tab.panes {
                        if let sid = pane.sessionID {
                            ids.insert(sid)
                        }
                    }
                }
            }
        }
        return ids
    }
}

/// Atomic layout mutations accepted by the server and broadcast to all peers.
enum ServerLayoutMutation: Codable, Equatable, Sendable {
    case replaceSnapshot(ServerLayoutSnapshot)
    case createTab(workspaceID: UUID, worktreePath: String, tab: ServerTabRecord)
    case closeTab(workspaceID: UUID, worktreePath: String, tabID: UUID)
    case selectTab(workspaceID: UUID, worktreePath: String, tabID: UUID)
    case renameTab(workspaceID: UUID, worktreePath: String, tabID: UUID, title: String)
    case splitPane(
        workspaceID: UUID,
        worktreePath: String,
        tabID: UUID,
        targetPaneID: UUID,
        newPane: ServerPaneRecord,
        axis: ServerSplitAxis,
        newFirst: Bool,
        fraction: Double
    )
    case closePane(workspaceID: UUID, worktreePath: String, tabID: UUID, paneID: UUID)
    case focusPane(workspaceID: UUID, worktreePath: String, tabID: UUID, paneID: UUID)
    case zoomPane(workspaceID: UUID, worktreePath: String, tabID: UUID, paneID: UUID?)
    case resizeSplit(workspaceID: UUID, worktreePath: String, tabID: UUID, splitID: UUID, fraction: Double)
    case swapPanes(workspaceID: UUID, worktreePath: String, tabID: UUID, firstPaneID: UUID, secondPaneID: UUID)
}

struct LayoutGetMessage: Codable, Equatable, Sendable {}

struct LayoutMutateMessage: Codable, Equatable, Sendable {
    var clientID: String
    var expectedRevision: UInt64?
    var mutation: ServerLayoutMutation

    init(clientID: String, expectedRevision: UInt64? = nil, mutation: ServerLayoutMutation) {
        self.clientID = clientID
        self.expectedRevision = expectedRevision
        self.mutation = mutation
    }
}
