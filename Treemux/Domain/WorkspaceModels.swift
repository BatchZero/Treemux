//
//  WorkspaceModels.swift
//  Treemux
//

import Foundation
import AppKit
import CommonCrypto
import Observation

// MARK: - Persistent Records (Codable)

/// The kind of workspace: local repository or bare terminal.
/// Remote repositories use `.repository` with a non-nil `sshTarget`.
enum WorkspaceKindRecord: String, Codable {
    case repository
    case localTerminal

    // Migration: decode legacy "remote" as "repository"
    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        let rawValue = try container.decode(String.self)
        if rawValue == "remote" {
            self = .repository
        } else if let value = WorkspaceKindRecord(rawValue: rawValue) {
            self = value
        } else {
            throw DecodingError.dataCorruptedError(in: container, debugDescription: "Unknown kind: \(rawValue)")
        }
    }
}

/// A serializable record representing a single workspace.
struct WorkspaceRecord: Codable {
    let id: UUID
    let kind: WorkspaceKindRecord
    let name: String
    let repositoryPath: String?
    let isPinned: Bool
    let isArchived: Bool
    let sshTarget: SSHTarget?
    let worktreeStates: [WorktreeSessionStateRecord]
    /// Persisted display order of worktrees (paths). Nil means default git order.
    let worktreeOrder: [String]?
    /// User-customized sidebar icon for this workspace.
    let workspaceIcon: SidebarItemIcon?
    /// Per-worktree icon overrides, keyed by worktree path.
    let worktreeIconOverrides: [String: SidebarItemIcon]?
    /// True for the single built-in home-directory terminal entry. Defaults to false for
    /// every user-created workspace and decodes as false when absent in legacy JSON.
    let isBuiltInDefaultTerminal: Bool

    init(
        id: UUID,
        kind: WorkspaceKindRecord,
        name: String,
        repositoryPath: String?,
        isPinned: Bool,
        isArchived: Bool,
        sshTarget: SSHTarget?,
        worktreeStates: [WorktreeSessionStateRecord],
        worktreeOrder: [String]?,
        workspaceIcon: SidebarItemIcon?,
        worktreeIconOverrides: [String: SidebarItemIcon]?,
        isBuiltInDefaultTerminal: Bool = false
    ) {
        self.id = id
        self.kind = kind
        self.name = name
        self.repositoryPath = repositoryPath
        self.isPinned = isPinned
        self.isArchived = isArchived
        self.sshTarget = sshTarget
        self.worktreeStates = worktreeStates
        self.worktreeOrder = worktreeOrder
        self.workspaceIcon = workspaceIcon
        self.worktreeIconOverrides = worktreeIconOverrides
        self.isBuiltInDefaultTerminal = isBuiltInDefaultTerminal
    }

    enum CodingKeys: String, CodingKey {
        case id, kind, name, repositoryPath, isPinned, isArchived, sshTarget,
             worktreeStates, worktreeOrder, workspaceIcon, worktreeIconOverrides,
             isBuiltInDefaultTerminal
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(UUID.self, forKey: .id)
        kind = try c.decode(WorkspaceKindRecord.self, forKey: .kind)
        name = try c.decode(String.self, forKey: .name)
        repositoryPath = try c.decodeIfPresent(String.self, forKey: .repositoryPath)
        isPinned = try c.decodeIfPresent(Bool.self, forKey: .isPinned) ?? false
        isArchived = try c.decodeIfPresent(Bool.self, forKey: .isArchived) ?? false
        sshTarget = try c.decodeIfPresent(SSHTarget.self, forKey: .sshTarget)
        worktreeStates = try c.decodeIfPresent([WorktreeSessionStateRecord].self, forKey: .worktreeStates) ?? []
        worktreeOrder = try c.decodeIfPresent([String].self, forKey: .worktreeOrder)
        workspaceIcon = try c.decodeIfPresent(SidebarItemIcon.self, forKey: .workspaceIcon)
        worktreeIconOverrides = try c.decodeIfPresent([String: SidebarItemIcon].self, forKey: .worktreeIconOverrides)
        isBuiltInDefaultTerminal = try c.decodeIfPresent(Bool.self, forKey: .isBuiltInDefaultTerminal) ?? false
    }
}

/// Persisted state for a single worktree session within a workspace.
struct WorktreeSessionStateRecord: Codable {
    let worktreePath: String
    let branch: String?
    let tabs: [WorkspaceTabStateRecord]
    let selectedTabID: UUID?
}

/// Persisted state for a single tab inside a worktree session.
struct WorkspaceTabStateRecord: Codable, Identifiable, Equatable {
    let id: UUID
    var title: String
    var isManuallyNamed: Bool
    var kind: WorkspaceTabKind

    // Terminal-tab fields (nil when kind == .fileBrowser)
    let layout: SessionLayoutNode?
    let panes: [PaneSnapshot]
    let focusedPaneID: UUID?
    let zoomedPaneID: UUID?

    // File-browser-tab field (nil when kind == .terminal)
    var fileBrowserState: FileBrowserTabState?

    init(
        id: UUID = UUID(),
        title: String,
        isManuallyNamed: Bool = false,
        kind: WorkspaceTabKind = .terminal,
        layout: SessionLayoutNode? = nil,
        panes: [PaneSnapshot] = [],
        focusedPaneID: UUID? = nil,
        zoomedPaneID: UUID? = nil,
        fileBrowserState: FileBrowserTabState? = nil
    ) {
        self.id = id
        self.title = title
        self.isManuallyNamed = isManuallyNamed
        self.kind = kind
        self.layout = layout
        self.panes = panes
        self.focusedPaneID = focusedPaneID
        self.zoomedPaneID = zoomedPaneID
        self.fileBrowserState = fileBrowserState
    }

    /// Creates a default single-pane terminal tab for the given working directory.
    static func makeDefault(workingDirectory: String, sshTarget: SSHTarget? = nil, title: String = "Tab 1") -> WorkspaceTabStateRecord {
        let paneID = UUID()
        let pane = PaneSnapshot(
            id: paneID,
            backend: .defaultBackend(for: sshTarget),
            workingDirectory: workingDirectory
        )
        return WorkspaceTabStateRecord(
            title: title,
            kind: .terminal,
            layout: .pane(PaneLeaf(paneID: paneID)),
            panes: [pane],
            focusedPaneID: paneID
        )
    }

    /// Creates a default file browser tab rooted at `rootPath`.
    static func makeFileBrowser(rootPath: String, rootKind: FileBrowserRootKind, title: String) -> WorkspaceTabStateRecord {
        WorkspaceTabStateRecord(
            title: title,
            kind: .fileBrowser,
            fileBrowserState: FileBrowserTabState(rootPath: rootPath, rootKind: rootKind)
        )
    }

    enum CodingKeys: String, CodingKey {
        case id, title, isManuallyNamed, kind, layout, panes, focusedPaneID, zoomedPaneID, fileBrowserState
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(UUID.self, forKey: .id)
        title = try container.decode(String.self, forKey: .title)
        isManuallyNamed = try container.decodeIfPresent(Bool.self, forKey: .isManuallyNamed) ?? false
        // Legacy data: missing `kind` → terminal.
        kind = try container.decodeIfPresent(WorkspaceTabKind.self, forKey: .kind) ?? .terminal
        layout = try container.decodeIfPresent(SessionLayoutNode.self, forKey: .layout)
        panes = try container.decodeIfPresent([PaneSnapshot].self, forKey: .panes) ?? []
        focusedPaneID = try container.decodeIfPresent(UUID.self, forKey: .focusedPaneID)
        zoomedPaneID = try container.decodeIfPresent(UUID.self, forKey: .zoomedPaneID)
        fileBrowserState = try container.decodeIfPresent(FileBrowserTabState.self, forKey: .fileBrowserState)
    }
}

/// A snapshot of a single pane for serialization.
struct PaneSnapshot: Codable, Equatable {
    let id: UUID
    let backend: SessionBackendConfiguration
    let workingDirectory: String?
    /// The tmux session name detected at save time, used to reattach on restore.
    let detectedTmuxSession: String?
    /// Daemon session the pane was attached to at save time. On restore the
    /// pane re-attaches when the daemon still reports it alive, otherwise it
    /// is re-spawned from `backend` and this field is cleared. Absent in
    /// state files written before the daemon existed (decodes as nil).
    let sessionID: UUID?

    init(
        id: UUID,
        backend: SessionBackendConfiguration,
        workingDirectory: String?,
        detectedTmuxSession: String? = nil,
        sessionID: UUID? = nil
    ) {
        self.id = id
        self.backend = backend
        self.workingDirectory = workingDirectory
        self.detectedTmuxSession = detectedTmuxSession
        self.sessionID = sessionID
    }

    private enum CodingKeys: String, CodingKey {
        case id, backend, workingDirectory, detectedTmuxSession, sessionID
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(UUID.self, forKey: .id)
        backend = try c.decode(SessionBackendConfiguration.self, forKey: .backend)
        workingDirectory = try c.decodeIfPresent(String.self, forKey: .workingDirectory)
        detectedTmuxSession = try c.decodeIfPresent(String.self, forKey: .detectedTmuxSession)
        sessionID = try c.decodeIfPresent(UUID.self, forKey: .sessionID)
    }
}

/// Top-level persisted state containing all workspaces.
struct PersistedWorkspaceState: Codable {
    let version: Int
    let selectedWorkspaceID: UUID?
    let workspaces: [WorkspaceRecord]
    var collapsedSections: [String]?
    /// Workspace IDs explicitly collapsed by the user in the sidebar outline.
    /// Optional so legacy `workspace-state.json` files decode cleanly to `nil`.
    var collapsedWorkspaces: [UUID]?
    var remoteGroupOrder: [String]?
    /// Sidebar nodes torn off into their own windows. Optional so legacy
    /// `workspace-state.json` files written before this feature shipped
    /// (which lack the key) decode cleanly to `nil` — mirrored on the
    /// existing `collapsedSections`/`remoteGroupOrder` optional pattern,
    /// rather than adding a custom `init(from:)`.
    var detachedNodes: Set<DetachedNodeRef>?
}

// MARK: - Runtime Models

/// A worktree within a git repository.
struct WorktreeModel: Identifiable, Equatable {
    let id: UUID
    let path: URL
    let branch: String?
    let headCommit: String?
    let isMainWorktree: Bool

    /// A path-derived UUID that survives repository re-inspection and app
    /// relaunch. Detached worktree refs persist this ID, so generating a fresh
    /// random UUID on every `git worktree list` made them impossible to restore.
    static func stableID(for path: URL) -> UUID {
        let normalizedPath = path.standardizedFileURL.path
        let data = Data(normalizedPath.utf8)
        var digest = [UInt8](repeating: 0, count: Int(CC_SHA256_DIGEST_LENGTH))
        data.withUnsafeBytes { bytes in
            _ = CC_SHA256(bytes.baseAddress, CC_LONG(data.count), &digest)
        }
        // Mark the name-derived value as UUID version 5 and set the RFC 4122
        // variant bits. SHA-256 supplies the bytes; only UUID shape matters.
        digest[6] = (digest[6] & 0x0F) | 0x50
        digest[8] = (digest[8] & 0x3F) | 0x80
        let value: uuid_t = (
            digest[0], digest[1], digest[2], digest[3],
            digest[4], digest[5], digest[6], digest[7],
            digest[8], digest[9], digest[10], digest[11],
            digest[12], digest[13], digest[14], digest[15]
        )
        return UUID(uuid: value)
    }
}

/// A snapshot of repository state at a point in time.
struct RepositorySnapshot {
    let currentBranch: String?
    let headCommit: String?
    let worktrees: [WorktreeModel]
    let status: RepositoryStatusSnapshot?
}

/// Summary of repository working-tree status.
struct RepositoryStatusSnapshot: Equatable {
    let changedFileCount: Int
    let aheadCount: Int
    let behindCount: Int
    let untrackedCount: Int
}

// MARK: - Batch close request

/// In-flight request to close a file-browser outer tab whose controller has
/// 2+ dirty sub-tabs. Carried via `WorkspaceModel.pendingBatchClose` and
/// presented by `WorkspaceTabContainerView` as a SwiftUI sheet.
///
/// The struct holds a strong reference to the controller — that's safe here
/// because the request is short-lived (cleared on Save All / Don't Save /
/// Cancel) and `WorkspaceModel` doesn't retain `pendingBatchClose` after
/// resolution, so no retain cycle forms.
struct BatchCloseRequest: Identifiable {
    let id = UUID()
    let tabID: UUID
    let dirty: [SubTabRuntime]
    let relativePaths: [String]
    let controller: FileBrowserTabController
}

// MARK: - Observable Runtime Model

/// A runtime workspace model observed by UI views via @Environment / @Bindable.
/// Created from a `WorkspaceRecord` and serialized back via `toRecord()`.
@MainActor
@Observable
final class WorkspaceModel: Identifiable {
    /// Stable UUID for the single built-in `~` (home directory) terminal entry.
    /// Persisted alongside user-created workspaces so its sidebar order survives launches.
    static let builtInDefaultTerminalID = UUID(uuidString: "00000000-0000-0000-0000-00000000007E")!

    let id: UUID
    let kind: WorkspaceKindRecord

    var name: String
    var repositoryRoot: URL?
    var isPinned: Bool
    var isArchived: Bool
    var sshTarget: SSHTarget?
    var currentBranch: String?
    var worktrees: [WorktreeModel] = []
    var repositoryStatus: RepositoryStatusSnapshot?
    /// Custom display order of worktrees (paths). Empty means default git order.
    var worktreeOrder: [String] = []
    /// User-customized sidebar icon for this workspace.
    var workspaceIcon: SidebarItemIcon?
    /// Per-worktree icon overrides, keyed by worktree path.
    var worktreeIconOverrides: [String: SidebarItemIcon] = [:]
    /// True for the single built-in home-directory terminal entry. Read-only at runtime — set during init.
    let isBuiltInDefaultTerminal: Bool

    // MARK: - Tab State

    /// Backing storage for `tabs`. Kept `@ObservationIgnored` and gated by
    /// `tabsRevision` so silent persistence snapshot writes (pane focus switches,
    /// split-ratio drags, file-browser state snapshots) never invalidate the
    /// tab bar or detail container while keeping `workspace.tabs` immediately
    /// consistent for callers and persistence.
    @ObservationIgnored private var _tabsStorage: [WorkspaceTabStateRecord] = []
    private var tabsRevision: Int = 0

    var tabs: [WorkspaceTabStateRecord] {
        get {
            _ = tabsRevision
            return _tabsStorage
        }
        set {
            _tabsStorage = newValue
            tabsRevision &+= 1
        }
    }
    var activeTabID: UUID?

    /// In-flight request for the batch unsaved-changes sheet (set when
    /// closing an outer file-browser tab with 2+ dirty sub-tabs). The
    /// containing view binds a `.sheet(item:)` to this property; setting it
    /// to nil dismisses the sheet (used as the Cancel path).
    var pendingBatchClose: BatchCloseRequest?

    /// Remaining tab IDs in a user-requested multi-tab close operation. The
    /// queue pauses while an unsaved-changes prompt is visible and resumes
    /// only after the user chooses Save or Don't Save.
    @ObservationIgnored private var pendingTabCloseIDs: [UUID] = []
    @ObservationIgnored private var isProcessingTabCloseRequest = false

    /// Bumped whenever the set of live session controllers changes. The
    /// sidebar's activity dot reads `hasAnyRunningSessions`, which is backed by
    /// the unobserved `tabControllers`; this observed counter is its signal.
    private(set) var sessionActivityRevision: Int = 0

    /// Tab controllers keyed by worktree path → tab ID.
    @ObservationIgnored private var tabControllers: [String: [UUID: WorkspaceSessionController]] = [:]
    /// File browser controllers keyed by worktree path → tab ID.
    @ObservationIgnored private var fileBrowserControllers: [String: [UUID: FileBrowserTabController]] = [:]
    /// Saved tab state for inactive worktrees.
    @ObservationIgnored private var worktreeTabStates: [String: (tabs: [WorkspaceTabStateRecord], activeTabID: UUID?)] = [:]
    /// The worktree path currently being displayed.
    /// Not observation-tracked: pre-migration this was a plain (unpublished)
    /// `private(set) var`, so reads never triggered SwiftUI updates. The sidebar's
    /// "current" badge is passed to rows as a value and refreshed by the
    /// coordinator's row pass after selection/refresh changes — keep that
    /// frozen semantics unchanged.
    @ObservationIgnored private(set) var activeWorktreePath: String = ""

    /// Shared SFTP service for this workspace; lazily created the first time
    /// a remote file-browser tab needs it. Sharing one service across tabs
    /// means a successful password prompt on the first tab unlocks the rest.
    @ObservationIgnored private var sharedSFTPService_: SFTPService?

    func ensureSharedSFTPService() -> SFTPService {
        if let s = sharedSFTPService_ { return s }
        let s = SFTPService()
        sharedSFTPService_ = s
        return s
    }

    // MARK: - Active Controller

    /// Returns the session controller for the currently active tab, or nil if no tab
    /// is active or the active tab is not a terminal tab. File-browser tabs have no
    /// session controller; callers must tolerate
    /// nil here so we don't lazy-create a phantom terminal controller for an FB tab.
    ///
    /// Creates the controller (and starts its sessions) when missing, so it must
    /// never be called from a view `body`: that mutates observed state mid-update
    /// and crashes AttributeGraph. Views use `existingSessionController` and defer
    /// creation to `.task`.
    var sessionController: WorkspaceSessionController? {
        guard let tabID = activeTabID,
              let tab = tabs.first(where: { $0.id == tabID }),
              tab.kind == .terminal else { return nil }
        return controller(forTabID: tabID, worktreePath: activeWorktreePath)
    }

    /// Non-creating counterpart of `sessionController`, safe to call from a view
    /// `body`. Returns nil when the active tab has no controller yet (never
    /// displayed in this launch); the caller renders a placeholder and creates
    /// the controller on the next run-loop turn instead of during the update.
    var existingSessionController: WorkspaceSessionController? {
        guard let tabID = activeTabID,
              let tab = tabs.first(where: { $0.id == tabID }),
              tab.kind == .terminal else { return nil }
        return existingController(forTabID: tabID, worktreePath: activeWorktreePath)
    }

    /// Non-creating counterpart of `sessionController(forWorktreePathReadOnly:)`
    /// for view bodies (see `existingSessionController`).

    /// Returns a session controller for the given worktree path, switching if necessary.
    func sessionController(forWorktreePath path: String) -> WorkspaceSessionController? {
        if path != activeWorktreePath {
            switchToWorktree(path)
        }
        return sessionController
    }

    /// Returns a session controller for the given worktree path WITHOUT
    /// mutating `activeWorktreePath` or the active tab state. Used by the
    /// detached single-worktree window (which renders one worktree's terminal
    /// in isolation) so it does not switch the SHARED model's active worktree
    /// out from under the main window's `WorkspaceDetailView`.
    ///
    /// Resolves the active terminal tab's controller directly against the
    /// target worktree path (creating the controller lazily via the private
    /// `controller(forTabID:worktreePath:)` factory). The controller is shared
    /// with the main window for that (worktree path, tab) pair — editing it
    /// updates the same session — but resolving it does not flip which
    /// worktree/tabs the main window shows.
    func sessionController(forWorktreePathReadOnly path: String) -> WorkspaceSessionController? {
        let state = tabState(forWorktreePathReadOnly: path)
        guard let tabID = state.activeTabID,
              let tab = state.tabs.first(where: { $0.id == tabID }),
              tab.kind == .terminal else { return nil }
        return controller(forTabID: tabID, worktreePath: path)
    }

    func existingSessionController(forWorktreePathReadOnly path: String) -> WorkspaceSessionController? {
        let state = tabState(forWorktreePathReadOnly: path)
        guard let tabID = state.activeTabID,
              let tab = state.tabs.first(where: { $0.id == tabID }),
              tab.kind == .terminal else { return nil }
        return existingController(forTabID: tabID, worktreePath: path)
    }

    /// Returns the already-created controller for a (worktree path, tab) pair
    /// without creating one — the view-safe counterpart of
    /// `controller(forTabID:worktreePath:)`.
    func existingController(forTabID tabID: UUID, worktreePath path: String) -> WorkspaceSessionController? {
        tabControllers[path]?[tabID]
    }

    /// Resolves the active tab for a worktree without changing the shared
    /// workspace selection. Detached windows use this to render their own
    /// worktree while the main window remains on another path.
    func activeTab(forWorktreePathReadOnly path: String) -> WorkspaceTabStateRecord? {
        let state = tabState(forWorktreePathReadOnly: path)
        guard let tabID = state.activeTabID else { return nil }
        return state.tabs.first { $0.id == tabID }
    }

    /// Resolves the active file-browser controller for a worktree without
    /// changing `activeWorktreePath` or the main window's active tab.
    func fileBrowserController(
        forWorktreePathReadOnly path: String
    ) -> FileBrowserTabController? {
        let state = tabState(forWorktreePathReadOnly: path)
        guard let tabID = state.activeTabID,
              state.tabs.first(where: { $0.id == tabID })?.kind == .fileBrowser else {
            return nil
        }
        return fileBrowserController(forTabID: tabID, worktreePath: path)
    }

    private func tabState(
        forWorktreePathReadOnly path: String
    ) -> (tabs: [WorkspaceTabStateRecord], activeTabID: UUID?) {
        if path == activeWorktreePath {
            return (tabs, activeTabID)
        }
        if let saved = worktreeTabStates[path] {
            return saved
        }
        let defaultTab = WorkspaceTabStateRecord.makeDefault(
            workingDirectory: path,
            sshTarget: sshTarget
        )
        let state = (tabs: [defaultTab], activeTabID: Optional(defaultTab.id))
        // Cache the generated UUID so repeated detached-view renders resolve
        // the same tab and controller.
        worktreeTabStates[path] = state
        return state
    }

    /// Returns true if the given worktree path has any active tab controllers (running sessions).
    func hasRunningSessions(forWorktreePath path: String) -> Bool {
        guard let controllers = tabControllers[path] else { return false }
        return !controllers.isEmpty
    }

    /// Returns true if any worktree path in this workspace has running sessions.
    var hasAnyRunningSessions: Bool {
        tabControllers.values.contains { !$0.isEmpty }
    }

    // MARK: - Pane Lookup

    struct PaneLocation: Equatable {
        let tabID: UUID
        let worktreePath: String
    }

    /// Finds the live (instantiated) tab and worktree that own `paneID`.
    /// Only tabs whose session controller exists are considered; panes that
    /// only exist in persisted tab records are not routable.
    func locatePane(_ paneID: UUID) -> PaneLocation? {
        for (worktreePath, controllers) in tabControllers {
            for (tabID, ctrl) in controllers where ctrl.session(for: paneID) != nil {
                return PaneLocation(tabID: tabID, worktreePath: worktreePath)
            }
        }
        return nil
    }

    private static func mergedDaemonSessions() -> [UUID: SessionSummary] {
        let local = SessionDaemonController.shared.sessions
        let remote = RemoteTunnelManager.shared.sessions
        if remote.isEmpty { return local }
        if local.isEmpty { return remote }
        return local.merging(remote) { _, remoteSummary in remoteSummary }
    }

    private static func mergedUnattachedAttention() -> [UUID: AgentAttentionKind] {
        let local = SessionDaemonController.shared.unattachedAttention
        let remote = RemoteTunnelManager.shared.unattachedAttention
        if remote.isEmpty { return local }
        if local.isEmpty { return remote }
        return local.merging(remote) { lhs, rhs in rhs.priority > lhs.priority ? rhs : lhs }
    }

    /// Aggregated sidebar activity summary across every worktree in this workspace.
    func sidebarActivitySummary(
        daemonSessions: [UUID: SessionSummary]? = nil,
        unattachedAttention: [UUID: AgentAttentionKind]? = nil
    ) -> SidebarActivitySummary {
        let resolvedDaemonSessions = daemonSessions ?? Self.mergedDaemonSessions()
        let resolvedAttention = unattachedAttention ?? Self.mergedUnattachedAttention()
        var paths: [String] = []
        var seenPaths = Set<String>()
        func appendPath(_ path: String) {
            guard !path.isEmpty, seenPaths.insert(path).inserted else { return }
            paths.append(path)
        }
        appendPath(activeWorktreePath)
        for path in tabControllers.keys { appendPath(path) }
        for path in worktreeTabStates.keys { appendPath(path) }
        for wt in worktrees { appendPath(wt.path.path) }

        var indicator: SidebarIconActivityIndicator = .none
        var activeCount = 0
        var backgroundCount = 0
        var seenDaemonIDs = Set<UUID>()

        for path in paths {
            let child = computeActivitySummary(
                forWorktreePath: path,
                daemonSessions: resolvedDaemonSessions,
                unattachedAttention: resolvedAttention,
                seenDaemonIDs: &seenDaemonIDs
            )
            indicator = indicator.merged(with: child.indicator)
            activeCount += child.activeSessionCount
            backgroundCount += child.backgroundSessionCount
        }
        return SidebarActivitySummary(
            indicator: indicator,
            activeSessionCount: activeCount,
            backgroundSessionCount: backgroundCount
        )
    }

    /// Aggregated sidebar activity summary for a single worktree path.
    func sidebarActivitySummary(
        forWorktreePath path: String,
        daemonSessions: [UUID: SessionSummary]? = nil,
        unattachedAttention: [UUID: AgentAttentionKind]? = nil
    ) -> SidebarActivitySummary {
        let resolvedDaemonSessions = daemonSessions ?? Self.mergedDaemonSessions()
        let resolvedAttention = unattachedAttention ?? Self.mergedUnattachedAttention()
        var seenDaemonIDs = Set<UUID>()
        return computeActivitySummary(
            forWorktreePath: path,
            daemonSessions: resolvedDaemonSessions,
            unattachedAttention: resolvedAttention,
            seenDaemonIDs: &seenDaemonIDs
        )
    }

    private func terminalTabs(forWorktreePath path: String) -> [WorkspaceTabStateRecord] {
        let records = (path == activeWorktreePath) ? tabs : (worktreeTabStates[path]?.tabs ?? [])
        return records.filter { $0.kind == .terminal }
    }

    private func computeActivitySummary(
        forWorktreePath path: String,
        daemonSessions: [UUID: SessionSummary],
        unattachedAttention: [UUID: AgentAttentionKind],
        seenDaemonIDs: inout Set<UUID>
    ) -> SidebarActivitySummary {
        var indicator: SidebarIconActivityIndicator = .none
        var activeCount = 0
        var backgroundCount = 0

        let controllersByTab = tabControllers[path] ?? [:]

        // 1. Live opened terminal panes in this worktree.
        for ctrl in controllersByTab.values {
            for session in ctrl.sessions.values {
                if let daemonID = session.daemonSessionID {
                    seenDaemonIDs.insert(daemonID)
                }
                let isAlive = session.hasActiveProcess
                    || (session.daemonSessionID.flatMap { daemonSessions[$0]?.alive } == true)
                if isAlive {
                    activeCount += 1
                }
                let sessionIndicator = Self.liveSessionIndicator(session, isAlive: isAlive)
                indicator = indicator.merged(with: sessionIndicator)
            }
        }

        // 2. Unopened (lazy) terminal tabs that still have alive sessions in the
        //    background session daemon server.
        for tab in terminalTabs(forWorktreePath: path) where controllersByTab[tab.id] == nil {
            for pane in tab.panes {
                guard let sessionID = pane.sessionID,
                      seenDaemonIDs.insert(sessionID).inserted,
                      let summary = daemonSessions[sessionID],
                      summary.alive else { continue }
                backgroundCount += 1
                let bgIndicator = Self.backgroundSessionIndicator(
                    summary: summary,
                    unattachedAttention: unattachedAttention[sessionID]
                )
                indicator = indicator.merged(with: bgIndicator)
            }
        }

        return SidebarActivitySummary(
            indicator: indicator,
            activeSessionCount: activeCount,
            backgroundSessionCount: backgroundCount
        )
    }

    private static func liveSessionIndicator(
        _ session: ShellSession,
        isAlive: Bool
    ) -> SidebarIconActivityIndicator {
        var result: SidebarIconActivityIndicator = .none
        if let attention = session.activity.attentionKind {
            result = result.merged(with: .attention(attention))
        }
        if session.reconnectError != nil {
            result = result.merged(with: .attention(.error))
        }
        if isAlive && session.activity.status?.state == .working {
            result = result.merged(with: .working)
        }
        if isAlive {
            result = result.merged(with: .sessionRunning)
        }
        return result
    }

    private static func backgroundSessionIndicator(
        summary: SessionSummary,
        unattachedAttention: AgentAttentionKind?
    ) -> SidebarIconActivityIndicator {
        var result: SidebarIconActivityIndicator = .backgroundSession
        if let rootState = summary.programStatus?.records.first(where: { $0.id.isEmpty })?.state {
            switch rootState {
            case .blocked:
                result = result.merged(with: .attention(.blocked))
            case .error:
                result = result.merged(with: .attention(.error))
            case .done:
                result = result.merged(with: .attention(.done))
            case .working:
                result = result.merged(with: .working)
            case .idle:
                break
            }
        }
        if let unattachedAttention {
            result = result.merged(with: .attention(unattachedAttention))
        }
        return result
    }

    /// True when any live session in the tab reports an agent in `working`.
    func hasWorkingAgent(forTabID tabID: UUID?) -> Bool {
        guard let tabID, let ctrl = tabControllers[activeWorktreePath]?[tabID] else { return false }
        return ctrl.sessions.values.contains { $0.activity.status?.state == .working }
    }

    func attentionKind(forTabID tabID: UUID?) -> AgentAttentionKind? {
        guard let tabID, let ctrl = tabControllers[activeWorktreePath]?[tabID] else { return nil }
        return ctrl.sessions.values
            .compactMap { $0.activity.attentionKind }
            .max { $0.priority < $1.priority }
    }

    // MARK: - Initialization

    init(
        id: UUID = UUID(),
        name: String,
        kind: WorkspaceKindRecord,
        repositoryRoot: URL? = nil,
        isPinned: Bool = false,
        isArchived: Bool = false,
        sshTarget: SSHTarget? = nil,
        worktreeOrder: [String] = [],
        workspaceIcon: SidebarItemIcon? = nil,
        worktreeIconOverrides: [String: SidebarItemIcon] = [:],
        isBuiltInDefaultTerminal: Bool = false
    ) {
        self.id = id
        self.kind = kind
        self.name = name
        self.repositoryRoot = repositoryRoot
        self.isPinned = isPinned
        self.isArchived = isArchived
        self.sshTarget = sshTarget
        self.worktreeOrder = worktreeOrder
        self.workspaceIcon = workspaceIcon
        self.worktreeIconOverrides = worktreeIconOverrides
        self.isBuiltInDefaultTerminal = isBuiltInDefaultTerminal

        let workingDirectory = repositoryRoot?.path ?? sshTarget?.remotePath ?? NSHomeDirectory()
        self.activeWorktreePath = workingDirectory

        let defaultTab = WorkspaceTabStateRecord.makeDefault(workingDirectory: workingDirectory, sshTarget: sshTarget)
        self._tabsStorage = [defaultTab]
        self.activeTabID = defaultTab.id
    }

    /// Creates a runtime model from a persisted record.
    /// `restoreTabs: false` ("Blank Window" startup) keeps the workspace but
    /// starts every worktree with a fresh default tab instead of its saved tabs.
    convenience init(from record: WorkspaceRecord, restoreTabs: Bool = true) {
        self.init(
            id: record.id,
            name: record.name,
            kind: record.kind,
            repositoryRoot: record.repositoryPath.map { URL(fileURLWithPath: $0) },
            isPinned: record.isPinned,
            isArchived: record.isArchived,
            sshTarget: record.sshTarget,
            worktreeOrder: record.worktreeOrder ?? [],
            workspaceIcon: record.workspaceIcon,
            worktreeIconOverrides: record.worktreeIconOverrides ?? [:],
            isBuiltInDefaultTerminal: record.isBuiltInDefaultTerminal
        )
        if restoreTabs {
            restoreTabState(from: record.worktreeStates)
        }
    }

    /// Daemon session IDs referenced by any pane snapshot of any worktree
    /// (active tabs included). Everything else alive in the daemon was leaked
    /// by a previous GUI run and is terminated on launch (see
    /// `SessionDaemonController.terminateLeakedSessions`).
    func referencedDaemonSessionIDs() -> Set<UUID> {
        saveAllTabStates()
        var ids = Set<UUID>()
        for tab in tabs {
            for pane in tab.panes {
                if let id = pane.sessionID { ids.insert(id) }
            }
        }
        for state in worktreeTabStates.values {
            for tab in state.tabs {
                for pane in tab.panes {
                    if let id = pane.sessionID { ids.insert(id) }
                }
            }
        }
        return ids
    }

    // MARK: - Tab Operations

    /// Creates a new tab and makes it active.
    func createTab() {
        saveActiveTabState()
        let newIndex = tabs.count + 1
        let newTab = WorkspaceTabStateRecord.makeDefault(
            workingDirectory: activeWorktreePath,
            sshTarget: sshTarget,
            title: "Tab \(newIndex)"
        )
        tabs.append(newTab)
        activeTabID = newTab.id
    }

    /// Creates a new file-browser tab and makes it active.
    func createFileBrowserTab(rootPath: String, rootKind: FileBrowserRootKind, title: String) {
        saveActiveTabState()
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let label = trimmed.isEmpty ? URL(fileURLWithPath: rootPath).lastPathComponent : trimmed
        let newTab = WorkspaceTabStateRecord.makeFileBrowser(rootPath: rootPath, rootKind: rootKind, title: label)
        tabs.append(newTab)
        activeTabID = newTab.id
    }

    /// Returns or creates a file browser controller for the given tab.
    func fileBrowserController(forTabID tabID: UUID) -> FileBrowserTabController? {
        fileBrowserController(forTabID: tabID, worktreePath: activeWorktreePath)
    }

    /// The file browser controller for `tabID` if one already exists, without
    /// creating one. Safe to call from a view body (tab bar dirty state).
    func existingFileBrowserController(forTabID tabID: UUID) -> FileBrowserTabController? {
        fileBrowserControllers[activeWorktreePath]?[tabID]
    }

    private func fileBrowserController(
        forTabID tabID: UUID,
        worktreePath path: String
    ) -> FileBrowserTabController? {
        let state = tabState(forWorktreePathReadOnly: path)
        guard let tab = state.tabs.first(where: { $0.id == tabID }),
              tab.kind == .fileBrowser,
              let state = tab.fileBrowserState else { return nil }
        if let existing = fileBrowserControllers[path]?[tabID] { return existing }

        let dataSource: any FileBrowserDataSource = makeDataSource()
        // Inject a GitDiffService matching the workspace's transport (Local
        // for on-disk worktrees, Remote SSH-backed for repository tabs with
        // an `sshTarget`). The injected `repoRoot` is the file-browser tab's
        // root path, which equals the project / worktree root in our model.
        let gitService: GitDiffService = {
            if sshTarget != nil {
                return RemoteGitDiffService(service: ensureSharedSFTPService())
            }
            return LocalGitDiffService()
        }()
        let ctrl = FileBrowserTabController(
            initial: state,
            dataSource: dataSource,
            gitDiffService: gitService,
            repoRoot: state.rootPath
        )
        ctrl.onPersistableStateChanged = { [weak self] in
            self?.persistFileBrowserState(tabID: tabID, worktreePath: path)
        }
        if fileBrowserControllers[path] == nil { fileBrowserControllers[path] = [:] }
        fileBrowserControllers[path]?[tabID] = ctrl
        return ctrl
    }

    /// Paths of all file sub-tabs, across this workspace's instantiated
    /// file-browser controllers, that currently have unsaved text edits.
    var unsavedFilePaths: [String] {
        fileBrowserControllers.values
            .flatMap { $0.values }
            .flatMap { $0.dirtySubTabs.map(\.path) }
    }

    private func makeDataSource() -> any FileBrowserDataSource {
        if let target = sshTarget {
            return RemoteFileBrowserDataSource(sshTarget: target, service: ensureSharedSFTPService())
        }
        return LocalFileBrowserDataSource()
    }

    private func persistFileBrowserState(tabID: UUID, worktreePath path: String) {
        guard let ctrl = fileBrowserControllers[path]?[tabID] else { return }
        let snapshot = ctrl.snapshot()
        if path == activeWorktreePath {
            guard let index = _tabsStorage.firstIndex(where: { $0.id == tabID }),
                  _tabsStorage[index].fileBrowserState != snapshot else { return }
            // File-browser internal state (expanded dirs, selection, open sub-tabs)
            // does not alter outer tab bar presentation; update silently without
            // invalidating `WorkspaceTabBarView` or `WorkspaceTabContainerView`.
            _tabsStorage[index].fileBrowserState = snapshot
        } else {
            var state = tabState(forWorktreePathReadOnly: path)
            guard let index = state.tabs.firstIndex(where: { $0.id == tabID }),
                  state.tabs[index].fileBrowserState != snapshot else { return }
            state.tabs[index].fileBrowserState = snapshot
            worktreeTabStates[path] = state
        }
    }

    /// Switches to the specified tab.
    func selectTab(_ tabID: UUID) {
        guard tabID != activeTabID,
              tabs.contains(where: { $0.id == tabID }) else { return }
        saveActiveTabState()
        activeTabID = tabID
    }

    /// Cmd+W cascade: if the active outer tab is a file-browser with at least
    /// one open sub-tab, close the active sub-tab and consume the shortcut.
    /// Returns `false` (no-op) when the active tab is not a file-browser, when
    /// the controller has not been instantiated yet, or when there are no
    /// sub-tabs — in which case the caller should fall through to the existing
    /// outer-tab close path.
    func handleCloseShortcut() -> Bool {
        guard let tabID = activeTabID,
              let tab = tabs.first(where: { $0.id == tabID }),
              tab.kind == .fileBrowser,
              let ctrl = fileBrowserControllers[activeWorktreePath]?[tabID] else {
            return false
        }
        return ctrl.handleCloseShortcut()
    }

    /// Closes the tab. If it's a file-browser tab with dirty sub-tabs, the user
    /// is prompted first:
    /// - 1 dirty sub-tab → NSAlert (Save / Don't Save / Cancel) including the
    ///   file's basename in the title.
    /// - 2+ dirty sub-tabs → SwiftUI sheet (`BatchUnsavedChangesSheet`)
    ///   listing relative paths with Save All / Don't Save / Cancel.
    /// Tabs whose dirty list is empty close immediately.
    func requestCloseTab(_ tabID: UUID) {
        requestCloseTabs([tabID])
    }

    /// Closes every tab except the one that owns the context menu.
    func requestCloseOtherTabs(keeping tabID: UUID) {
        requestCloseTabs(tabs.map(\.id).filter { $0 != tabID })
    }

    /// Closes every tab in the current worktree.
    func requestCloseAllTabs() {
        requestCloseTabs(tabs.map(\.id))
    }

    /// Starts a close operation and serializes any unsaved-changes prompts so
    /// multiple file-browser tabs cannot overwrite the same sheet request.
    private func requestCloseTabs(_ tabIDs: [UUID]) {
        guard !isProcessingTabCloseRequest, pendingBatchClose == nil else { return }
        isProcessingTabCloseRequest = true
        pendingTabCloseIDs = tabIDs
        processNextRequestedTabClose()
    }

    private func processNextRequestedTabClose() {
        guard pendingBatchClose == nil else { return }

        while let tabID = pendingTabCloseIDs.first {
            pendingTabCloseIDs.removeFirst()
            guard let tab = tabs.first(where: { $0.id == tabID }) else { continue }

            if tab.kind == .fileBrowser,
               let ctrl = fileBrowserControllers[activeWorktreePath]?[tabID] {
                let dirty = ctrl.dirtySubTabs
                switch dirty.count {
                case 0:
                    break
                case 1:
                    confirmCloseSingleDirtySubTabAndOuter(
                        tabID: tabID,
                        controller: ctrl,
                        subTab: dirty[0]
                    )
                    return
                default:
                    requestBatchCloseSheet(tabID: tabID, controller: ctrl, dirty: dirty)
                    return
                }
            }

            // Terminal tabs: closing terminates every pane's session (D3).
            closeTab(tabID)
        }

        isProcessingTabCloseRequest = false
    }

    /// Asks the store to persist workspace state (debounced). Wired by the
    /// store; used when a pane's daemon session id changes so a crash or force
    /// quit cannot lose the binding needed to re-attach on the next launch.
    @ObservationIgnored var persistRequest: (() -> Void)?

    /// Supplies the user's "Autobalance splits" preference to session controllers.
    @ObservationIgnored var autobalanceSplitsProvider: (() -> Bool)?

    /// Cancels the current prompt and abandons the rest of a multi-tab close.
    func cancelRequestedTabClose() {
        pendingBatchClose = nil
        pendingTabCloseIDs.removeAll()
        isProcessingTabCloseRequest = false
    }

    private func finishRequestedTabClose(_ tabID: UUID) {
        closeTab(tabID)
        processNextRequestedTabClose()
    }

    private func confirmCloseSingleDirtySubTabAndOuter(tabID: UUID,
                                                      controller: FileBrowserTabController,
                                                      subTab: SubTabRuntime) {
        let alert = NSAlert()
        let name = URL(fileURLWithPath: subTab.path).lastPathComponent
        alert.messageText = String.localizedStringWithFormat(
            String(localized: "%@ has unsaved changes.", bundle: L10n.bundle), name)
        alert.informativeText = String(localized: "Save changes before closing?", bundle: L10n.bundle)
        alert.alertStyle = .warning
        alert.addButton(withTitle: String(localized: "Save", bundle: L10n.bundle))
        alert.addButton(withTitle: String(localized: "Don't Save", bundle: L10n.bundle))
        alert.addButton(withTitle: String(localized: "Cancel", bundle: L10n.bundle))
        let response = alert.runModal()
        switch response {
        case .alertFirstButtonReturn: // Save
            Task { @MainActor in
                do {
                    controller.activateSubTab(subTab.id)
                    try await controller.saveCurrentFile()
                    self.finishRequestedTabClose(tabID)
                } catch {
                    self.pendingTabCloseIDs.removeAll()
                    self.isProcessingTabCloseRequest = false
                    let err = NSAlert()
                    err.messageText = String(localized: "Save failed", bundle: L10n.bundle)
                    err.informativeText = error.localizedDescription
                    err.runModal()
                }
            }
        case .alertSecondButtonReturn: // Don't Save
            finishRequestedTabClose(tabID)
        default: // Cancel
            cancelRequestedTabClose()
        }
    }

    private func requestBatchCloseSheet(tabID: UUID,
                                        controller: FileBrowserTabController,
                                        dirty: [SubTabRuntime]) {
        let rels = dirty.map { controller.relativePath($0.path) }
        pendingBatchClose = BatchCloseRequest(
            tabID: tabID,
            dirty: dirty,
            relativePaths: rels,
            controller: controller
        )
    }

    /// Resolves the in-flight `pendingBatchClose`. Called from
    /// `BatchUnsavedChangesSheet`'s callbacks.
    /// - Parameters:
    ///   - saveAll: when `true`, iterates the dirty sub-tabs activating each
    ///     and running `saveCurrentFile()` sequentially. The first failure
    ///     surfaces a Save-failed alert and aborts before the outer tab closes.
    ///   - discard: when `true`, closes the outer tab immediately without
    ///     saving. Mutually exclusive with `saveAll`.
    /// Cancel is handled by `cancelRequestedTabClose()`, which also abandons
    /// the remaining tabs in a multi-tab close operation.
    func resolveBatchClose(saveAll: Bool, discard: Bool) {
        guard let req = pendingBatchClose else { return }
        pendingBatchClose = nil
        if discard {
            finishRequestedTabClose(req.tabID)
            return
        }
        guard saveAll else { return }
        let ctrl = req.controller
        Task { @MainActor in
            for sub in req.dirty {
                ctrl.activateSubTab(sub.id)
                do {
                    try await ctrl.saveCurrentFile()
                } catch {
                    self.pendingTabCloseIDs.removeAll()
                    self.isProcessingTabCloseRequest = false
                    let err = NSAlert()
                    err.messageText = String(localized: "Save failed", bundle: L10n.bundle)
                    err.informativeText = error.localizedDescription
                    err.runModal()
                    return  // abort batch close on first failure
                }
            }
            self.finishRequestedTabClose(req.tabID)
        }
    }

    /// Closes a tab, terminating its sessions, and cleans up its controller.
    /// If it was active, selects an adjacent tab. The processes of a tab the
    /// daemon owns are kept alive for a minute instead, so the close can be
    /// undone (`ClosedPaneHistory`); they end then if it is not.
    func closeTab(_ tabID: UUID) {
        saveActiveTabState()
        guard let index = tabs.firstIndex(where: { $0.id == tabID }) else { return }

        let path = activeWorktreePath
        if let ctrl = tabControllers[path]?[tabID] {
            let keepingAlive = holdForReopen(tabID: tabID, worktreePath: path, closedPaneID: nil, held: Set(ctrl.sessionSnapshots().compactMap(\.sessionID)))
            ctrl.terminateAll(keepingAlive: keepingAlive)
            tabControllers[path]?.removeValue(forKey: tabID)
            sessionActivityRevision += 1
        } else {
            // Unopened lazy tab: discard any persisted ghost resume records referenced by its snapshot.
            let staleIDs = tabs[index].panes.compactMap(\.sessionID)
            if !staleIDs.isEmpty {
                Task {
                    for id in staleIDs {
                        await SessionDaemonController.shared.kill(id)
                    }
                }
            }
        }
        // File browser controllers don't have terminal sessions to terminate;
        // just drop the reference so the next open re-creates fresh state.
        fileBrowserControllers[path]?.removeValue(forKey: tabID)

        tabs.remove(at: index)

        if tabs.isEmpty {
            activeTabID = nil
        } else if activeTabID == tabID {
            let newIndex = min(index, tabs.count - 1)
            activeTabID = tabs[newIndex].id
        }
    }

    /// Renames a tab and marks it as manually named.
    func renameTab(_ tabID: UUID, title: String) {
        guard let index = tabs.firstIndex(where: { $0.id == tabID }) else { return }
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        tabs[index].title = trimmed
        tabs[index].isManuallyNamed = true
    }

    /// Reorders tabs via drag-and-drop style offsets.
    func moveTab(fromOffsets source: IndexSet, toOffset destination: Int) {
        tabs.move(fromOffsets: source, toOffset: destination)
    }

    /// Cycles to the next tab, wrapping around.
    func selectNextTab() {
        guard tabs.count > 1,
              let currentID = activeTabID,
              let index = tabs.firstIndex(where: { $0.id == currentID }) else { return }
        saveActiveTabState()
        let nextIndex = (index + 1) % tabs.count
        activeTabID = tabs[nextIndex].id
    }

    /// Cycles to the previous tab, wrapping around.
    func selectPreviousTab() {
        guard tabs.count > 1,
              let currentID = activeTabID,
              let index = tabs.firstIndex(where: { $0.id == currentID }) else { return }
        saveActiveTabState()
        let prevIndex = (index - 1 + tabs.count) % tabs.count
        activeTabID = tabs[prevIndex].id
    }

    /// Selects a tab by 1-based number (e.g. Cmd+1 selects tab 1).
    func selectTabByNumber(_ number: Int) {
        let index = number - 1
        guard index >= 0, index < tabs.count else { return }
        selectTab(tabs[index].id)
    }

    // MARK: - Cross-Tab Pane Transfers

    /// Splits a live pane out of a multi-pane terminal tab into its own new
    /// terminal tab without interrupting the running shell process.
    @discardableResult
    func movePaneToNewTab(paneID: UUID, fromTabID sourceTabID: UUID) -> UUID? {
        guard let sourceIndex = tabs.firstIndex(where: { $0.id == sourceTabID }),
              tabs[sourceIndex].kind == .terminal else {
            return nil
        }

        let worktreePath = activeWorktreePath
        let sourceController = controller(forTabID: sourceTabID, worktreePath: worktreePath)
        guard sourceController.layout.paneIDs.count > 1,
              let extracted = sourceController.extractPane(paneID),
              !extracted.wasLastPane else {
            return nil
        }

        let newTabID = UUID()
        let trimmedTitle = extracted.session.displayTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        let title = trimmedTitle.isEmpty ? "Tab \(tabs.count + 1)" : trimmedTitle

        let newController = WorkspaceSessionController(
            workingDirectory: worktreePath,
            sshTarget: sshTarget,
            adoptingSession: extracted.session,
            paneID: paneID
        )
        wireController(newController, tabID: newTabID, worktreePath: worktreePath)

        let newTab = WorkspaceTabStateRecord(
            id: newTabID,
            title: title,
            isManuallyNamed: false,
            kind: .terminal,
            layout: newController.layout,
            panes: newController.sessionSnapshots(),
            focusedPaneID: paneID,
            zoomedPaneID: nil
        )

        if tabControllers[worktreePath] == nil {
            tabControllers[worktreePath] = [:]
        }
        tabControllers[worktreePath]?[newTabID] = newController

        let insertIndex = min(sourceIndex + 1, tabs.count)
        tabs.insert(newTab, at: insertIndex)
        saveTabState(tabID: sourceTabID, worktreePath: worktreePath)
        saveTabState(tabID: newTabID, worktreePath: worktreePath)
        activeTabID = newTabID
        sessionActivityRevision += 1
        persistRequest?()
        return newTabID
    }

    /// Moves a live pane from one terminal tab into another terminal tab in the
    /// same worktree without interrupting its shell process. If the pane was the
    /// only pane in the source tab, the now-empty source tab is removed cleanly.
    @discardableResult
    func movePane(
        _ paneID: UUID,
        fromTabID sourceTabID: UUID,
        toTabID targetTabID: UUID,
        axis: SplitAxis? = nil,
        placement: PaneSplitPlacement = .after
    ) -> Bool {
        guard sourceTabID != targetTabID,
              let sourceTab = tabs.first(where: { $0.id == sourceTabID }),
              let targetTab = tabs.first(where: { $0.id == targetTabID }),
              sourceTab.kind == .terminal,
              targetTab.kind == .terminal else {
            return false
        }

        let worktreePath = activeWorktreePath
        saveActiveTabState()

        let sourceController = controller(forTabID: sourceTabID, worktreePath: worktreePath)
        let targetController = controller(forTabID: targetTabID, worktreePath: worktreePath)

        guard let extracted = sourceController.extractPane(paneID) else {
            return false
        }

        guard targetController.adoptPane(
            extracted.session,
            paneID: paneID,
            axis: axis,
            placement: placement
        ) else {
            // Defensive rollback if adoption ever fails.
            if !extracted.wasLastPane {
                _ = sourceController.adoptPane(extracted.session, paneID: paneID)
            }
            return false
        }

        if extracted.wasLastPane {
            tabControllers[worktreePath]?.removeValue(forKey: sourceTabID)
            tabs.removeAll { $0.id == sourceTabID }
        } else {
            saveTabState(tabID: sourceTabID, worktreePath: worktreePath)
        }

        saveTabState(tabID: targetTabID, worktreePath: worktreePath)
        activeTabID = targetTabID
        sessionActivityRevision += 1
        persistRequest?()
        return true
    }

    // MARK: - Title Auto-Generation

    /// Returns a suggested title for a tab based on the focused pane's shell session.
    func suggestedTitle(for ctrl: WorkspaceSessionController, existingTab: WorkspaceTabStateRecord?) -> String {
        if existingTab?.isManuallyNamed == true {
            return existingTab?.title ?? "Tab"
        }
        if let focusedPaneID = ctrl.focusedPaneID ?? ctrl.layout.firstPaneID,
           let session = ctrl.session(for: focusedPaneID) {
            let presentation = PaneHeaderPresentation.resolve(
                rawTitle: session.title,
                displayTitle: session.displayTitle,
                tool: session.activity.tool,
                foregroundProcessName: session.activity.foregroundProcess?.name,
                reportedWorkingDirectory: session.reportedWorkingDirectory,
                preferredWorkingDirectory: session.preferredWorkingDirectory
            )
            if !presentation.title.isEmpty { return presentation.title }
        }
        return existingTab?.title.trimmingCharacters(in: .whitespacesAndNewlines) ?? "Tab"
    }

    // MARK: - State Save/Load

    /// Saves the current active tab's layout and pane state from its controller.
    /// Only applies to terminal tabs — file-browser tabs persist their state via
    /// `persistFileBrowserState` and must not be rewritten here.
    func saveActiveTabState() {
        guard let tabID = activeTabID else { return }
        saveTabState(tabID: tabID, worktreePath: activeWorktreePath)
    }

    /// Saves a terminal controller back to the worktree that owns it, even
    /// when that worktree is not the workspace's globally active path.
    /// Only invalidates `tabsRevision` when tab-bar-visible fields (title,
    /// manual-name flag, or pane count) actually changed — pane focus changes
    /// and divider drags stay 0 ms with zero tab-bar redraws.
    private func saveTabState(tabID: UUID, worktreePath: String) {
        if worktreePath == activeWorktreePath {
            guard let index = _tabsStorage.firstIndex(where: { $0.id == tabID }) else { return }
            let state = (tabs: _tabsStorage, activeTabID: activeTabID)
            guard let record = currentTabRecord(at: index, worktreePath: worktreePath, state: state) else { return }
            let previous = _tabsStorage[index]
            guard previous != record else { return }
            _tabsStorage[index] = record
            if Self.tabBarSummaryChanged(from: previous, to: record) {
                tabsRevision &+= 1
            }
            return
        }
        var state = tabState(forWorktreePathReadOnly: worktreePath)
        guard let index = state.tabs.firstIndex(where: { $0.id == tabID }),
              let record = currentTabRecord(at: index, worktreePath: worktreePath, state: state) else { return }
        guard state.tabs[index] != record else { return }
        state.tabs[index] = record
        worktreeTabStates[worktreePath] = state
    }

    private static func tabBarSummaryChanged(
        from lhs: WorkspaceTabStateRecord,
        to rhs: WorkspaceTabStateRecord
    ) -> Bool {
        lhs.title != rhs.title
            || lhs.isManuallyNamed != rhs.isManuallyNamed
            || lhs.layout?.paneCount != rhs.layout?.paneCount
    }

    /// The tab as it is right now: the controller's layout and pane snapshots
    /// under the title the tab already had. Nil for tabs without a live
    /// controller (never displayed in this launch).
    private func currentTabRecord(at index: Int, worktreePath: String, state: (tabs: [WorkspaceTabStateRecord], activeTabID: UUID?)) -> WorkspaceTabStateRecord? {
        let existingTab = state.tabs[index]
        guard existingTab.kind == .terminal,
              let ctrl = tabControllers[worktreePath]?[existingTab.id] else { return nil }
        return WorkspaceTabStateRecord(
            id: existingTab.id,
            title: suggestedTitle(for: ctrl, existingTab: existingTab),
            isManuallyNamed: existingTab.isManuallyNamed,
            kind: .terminal,
            layout: ctrl.layout,
            panes: ctrl.sessionSnapshots(),
            focusedPaneID: ctrl.focusedPaneID,
            zoomedPaneID: ctrl.zoomedPaneID,
            fileBrowserState: nil
        )
    }

    /// Snapshots every instantiated terminal controller before persistence in a
    /// single O(T) pass per worktree, avoiding O(T^2) scans and skipping
    /// `@Observable var tabs` writes when nothing changed.
    private func saveAllTabStates() {
        for (worktreePath, controllers) in tabControllers where !controllers.isEmpty {
            let isActive = worktreePath == activeWorktreePath
            var state = isActive
                ? (tabs: _tabsStorage, activeTabID: activeTabID)
                : tabState(forWorktreePathReadOnly: worktreePath)
            var mutated = false
            var summaryChanged = false
            for index in state.tabs.indices {
                let existingTab = state.tabs[index]
                guard existingTab.kind == .terminal,
                      let ctrl = controllers[existingTab.id] else { continue }
                let updated = WorkspaceTabStateRecord(
                    id: existingTab.id,
                    title: suggestedTitle(for: ctrl, existingTab: existingTab),
                    isManuallyNamed: existingTab.isManuallyNamed,
                    kind: .terminal,
                    layout: ctrl.layout,
                    panes: ctrl.sessionSnapshots(),
                    focusedPaneID: ctrl.focusedPaneID,
                    zoomedPaneID: ctrl.zoomedPaneID,
                    fileBrowserState: nil
                )
                if updated != existingTab {
                    if Self.tabBarSummaryChanged(from: existingTab, to: updated) {
                        summaryChanged = true
                    }
                    state.tabs[index] = updated
                    mutated = true
                }
            }
            guard mutated else { continue }
            if isActive {
                _tabsStorage = state.tabs
                if summaryChanged {
                    tabsRevision &+= 1
                }
            } else {
                worktreeTabStates[worktreePath] = state
            }
        }
    }

    /// Restores tab state from persisted worktree states.
    private func restoreTabState(from worktreeStates: [WorktreeSessionStateRecord]) {
        for state in worktreeStates {
            if state.worktreePath == activeWorktreePath {
                // Load active worktree state into visible tabs
                if !state.tabs.isEmpty {
                    tabs = state.tabs
                    activeTabID = state.selectedTabID ?? state.tabs.first?.id
                }
            } else {
                // Store inactive worktree state for later retrieval
                if !state.tabs.isEmpty {
                    worktreeTabStates[state.worktreePath] = (
                        tabs: state.tabs,
                        activeTabID: state.selectedTabID
                    )
                }
            }
        }
    }

    // MARK: - Worktree Switching

    /// Saves the current worktree's tab state into the worktreeTabStates dictionary.
    private func saveActiveWorktreeState() {
        saveActiveTabState()
        worktreeTabStates[activeWorktreePath] = (tabs: tabs, activeTabID: activeTabID)
    }

    /// Loads the target worktree's tab state from worktreeTabStates, or creates a default.
    private func loadActiveWorktreeState() {
        if let saved = worktreeTabStates[activeWorktreePath] {
            tabs = saved.tabs
            activeTabID = saved.activeTabID
        } else {
            let defaultTab = WorkspaceTabStateRecord.makeDefault(workingDirectory: activeWorktreePath, sshTarget: sshTarget)
            tabs = [defaultTab]
            activeTabID = defaultTab.id
        }
    }

    /// Switches to a different worktree, saving current tab state and restoring the target's.
    func switchToWorktree(_ path: String) {
        guard path != activeWorktreePath else { return }
        saveActiveWorktreeState()
        activeWorktreePath = path
        loadActiveWorktreeState()
    }

    /// Cleans up state for worktrees that no longer exist.
    /// If `activeWorktreePath` pointed to a removed worktree, switches to `fallbackPath`.
    func cleanupRemovedWorktrees(currentPaths: Set<String>, fallbackPath: String) {
        let isActiveRemoved = !currentPaths.contains(activeWorktreePath)

        // Terminate sessions and remove cached state for deleted worktrees
        for path in Array(tabControllers.keys) where !currentPaths.contains(path) {
            if let controllers = tabControllers.removeValue(forKey: path) {
                for (_, ctrl) in controllers {
                    ctrl.terminateAll()
                }
                if !controllers.isEmpty { sessionActivityRevision += 1 }
            }
        }
        for path in Array(worktreeTabStates.keys) where !currentPaths.contains(path) {
            worktreeTabStates.removeValue(forKey: path)
        }

        // Switch to fallback if the active worktree was removed
        if isActiveRemoved {
            activeWorktreePath = fallbackPath
            loadActiveWorktreeState()
        }
    }

    // MARK: - Controller Management

    /// Returns or creates a session controller for the given tab and worktree.
    /// Internal (not private) so pane routing from notifications can focus a
    /// pane after switching tabs without going through the active-tab path.
    ///
    /// Creating a controller starts `ShellSession`s, which register with
    /// `AgentActivityCoordinator` and bump observed state: never call this from a
    /// view `body` (use `existingController(forTabID:worktreePath:)`).
    func controller(forTabID tabID: UUID, worktreePath: String) -> WorkspaceSessionController {
        if let existing = tabControllers[worktreePath]?[tabID] {
            return existing
        }

        // Defensive: this factory should only be reached for terminal tabs.
        // sessionController already gates on tab.kind == .terminal; this assertion
        // catches future regressions where a caller bypasses that guard.
        let worktreeState = tabState(forWorktreePathReadOnly: worktreePath)
        if let tab = worktreeState.tabs.first(where: { $0.id == tabID }), tab.kind != .terminal {
            assertionFailure("controller(forTabID:) called for non-terminal tab \(tabID)")
        }

        // Look up the saved tab state to restore layout and panes
        let tabState = worktreeState.tabs.first(where: { $0.id == tabID })

        let ctrl = WorkspaceSessionController(
            workingDirectory: worktreePath,
            sshTarget: sshTarget,
            savedLayout: tabState?.layout,
            paneSnapshots: tabState?.panes ?? [],
            focusedPaneID: tabState?.focusedPaneID,
            zoomedPaneID: tabState?.zoomedPaneID
        )

        wireController(ctrl, tabID: tabID, worktreePath: worktreePath)

        if tabControllers[worktreePath] == nil {
            tabControllers[worktreePath] = [:]
        }
        tabControllers[worktreePath]?[tabID] = ctrl
        sessionActivityRevision += 1
        return ctrl
    }

    private func wireController(
        _ ctrl: WorkspaceSessionController,
        tabID: UUID,
        worktreePath: String
    ) {
        ctrl.onPaneStateChanged = { [weak self] in
            self?.saveTabState(tabID: tabID, worktreePath: worktreePath)
        }
        ctrl.daemonBindingProvider = { [weak self] paneID in
            guard let self else { return nil }
            return DaemonSessionBinding(
                workspaceID: self.id,
                worktreePath: worktreePath,
                tabID: tabID,
                paneID: paneID
            )
        }
        ctrl.onDaemonSessionChanged = { [weak self] in self?.persistRequest?() }
        ctrl.holdClosingPane = { [weak self] paneID, daemonSessionID in
            guard let self else { return false }
            return self.holdForReopen(
                tabID: tabID,
                worktreePath: worktreePath,
                closedPaneID: paneID,
                held: [daemonSessionID]
            ).contains(daemonSessionID)
        }
        ctrl.autobalanceSplitsProvider = { [weak self] in
            self?.autobalanceSplitsProvider?() ?? true
        }
    }

    // MARK: - Undo Close

    /// Offers a close to `ClosedPaneHistory`: records the tab as it is right
    /// now with the sessions in `held`, which the caller then releases instead
    /// of terminating. Returns `held` when the close is recorded, empty when
    /// the close is final (no daemon, or nothing to keep alive).
    private func holdForReopen(tabID: UUID, worktreePath: String, closedPaneID: UUID?, held: Set<UUID>) -> Set<UUID> {
        let state = tabState(forWorktreePathReadOnly: worktreePath)
        guard !held.isEmpty, ClosedPaneHistory.shared.isHoldingEnabled,
              let tabIndex = state.tabs.firstIndex(where: { $0.id == tabID }),
              let tab = currentTabRecord(at: tabIndex, worktreePath: worktreePath, state: state) else {
            return []
        }
        let record = ClosedTabRecord(
            workspaceID: id,
            worktreePath: worktreePath,
            tab: tab,
            closedPaneID: closedPaneID,
            tabIndex: tabIndex
        )
        ClosedPaneHistory.shared.record(record, heldSessionIDs: held)
        return held
    }

    /// Brings back a closed pane or tab whose processes were kept alive.
    /// A tab that is still open gets its pane back exactly where it was when
    /// nothing else in the layout moved since the close, otherwise next to
    /// the focused pane; a tab that is gone is put back at its old position.
    /// Returns `false` when the record no longer fits (worktree removed).
    func reopen(_ record: ClosedTabRecord) -> Bool {
        guard record.worktreePath == activeWorktreePath || worktrees.contains(where: { $0.path.path == record.worktreePath }) else {
            return false
        }
        if record.worktreePath != activeWorktreePath {
            switchToWorktree(record.worktreePath)
        }

        guard tabs.contains(where: { $0.id == record.tab.id }) else {
            // The whole tab went away: re-insert it as it was; the view restores its panes.
            tabs.insert(record.tab, at: min(max(record.tabIndex, 0), tabs.count))
            activeTabID = record.tab.id
            return true
        }
        guard let paneID = record.closedPaneID,
              let snapshot = record.tab.panes.first(where: { $0.id == paneID }) else {
            activeTabID = record.tab.id
            return true
        }

        let ctrl = controller(forTabID: record.tab.id, worktreePath: record.worktreePath)
        if ctrl.layout.paneIDs.contains(paneID) {
            // Already back (a later close of the same tab was reopened first): show it.
            activeTabID = record.tab.id
            ctrl.focus(paneID)
            return true
        }
        var layout = ctrl.layout
        if let before = record.tab.layout {
            var expected = before
            expected.removePane(paneID)
            var expectedBalanced = expected
            expectedBalanced.autobalance(respectingManual: true)
            if ctrl.layout == expected || ctrl.layout == expectedBalanced {
                // Nothing else moved since the close: the pane returns to its exact place.
                layout = before
            }
        }
        if !layout.paneIDs.contains(paneID), let anchor = ctrl.focusedPaneID ?? ctrl.layout.firstPaneID {
            _ = layout.split(paneID: anchor, axis: .horizontal, newPaneID: paneID, placement: .after)
        }
        guard layout.paneIDs.contains(paneID) else { return false }
        ctrl.reopenPane(snapshot, restoring: layout)
        activeTabID = record.tab.id
        return true
    }

    /// Incrementally reconciles this workspace's tabs and live split controllers
    /// against an updated `WorkspaceRecord` broadcast from the server.
    func applyServerWorkspaceUpdate(_ record: WorkspaceRecord) {
        if name != record.name { name = record.name }
        if isPinned != record.isPinned { isPinned = record.isPinned }
        if isArchived != record.isArchived { isArchived = record.isArchived }

        for wtState in record.worktreeStates {
            let path = wtState.worktreePath
            if path == activeWorktreePath {
                if tabs != wtState.tabs {
                    tabs = wtState.tabs
                }
                if activeTabID != wtState.selectedTabID {
                    activeTabID = wtState.selectedTabID
                }
            } else {
                worktreeTabStates[path] = (tabs: wtState.tabs, activeTabID: wtState.selectedTabID)
            }

            if var liveControllers = tabControllers[path] {
                let validTabIDs = Set(wtState.tabs.map(\.id))
                var removedAny = false
                for (tabID, ctrl) in liveControllers where !validTabIDs.contains(tabID) {
                    ctrl.terminateAll(keepingAlive: Set(ctrl.sessions.values.compactMap(\.daemonSessionID)))
                    liveControllers.removeValue(forKey: tabID)
                    removedAny = true
                }
                for tab in wtState.tabs where tab.kind == .terminal {
                    if let ctrl = liveControllers[tab.id] {
                        ctrl.applyServerTabUpdate(tab)
                    }
                }
                tabControllers[path] = liveControllers
                if removedAny { sessionActivityRevision += 1 }
            }
        }
    }

    /// Suspends local libghostty surfaces and `attach` child processes across
    /// all live tabs when the app enters windowless menu-bar residency.
    func suspendDaemonSurfacesForBackground() {
        for (_, controllers) in tabControllers {
            for (_, ctrl) in controllers {
                ctrl.suspendDaemonSurfacesForBackground()
            }
        }
    }

    // MARK: - Termination

    /// Terminates all sessions managed by this workspace across all tabs and worktrees.
    func terminateAllSessions() {
        let hadControllers = hasAnyRunningSessions
        for (_, controllers) in tabControllers {
            for (_, ctrl) in controllers {
                ctrl.terminateAll()
            }
        }
        tabControllers.removeAll()
        if hadControllers { sessionActivityRevision += 1 }
    }

    // MARK: - Persistence

    /// Serializes the runtime model back to a persistable record, including all tab state.
    func toRecord() -> WorkspaceRecord {
        saveAllTabStates()

        var allWorktreeStates: [WorktreeSessionStateRecord] = []

        // Active worktree state
        allWorktreeStates.append(WorktreeSessionStateRecord(
            worktreePath: activeWorktreePath,
            branch: currentBranch,
            tabs: tabs,
            selectedTabID: activeTabID
        ))

        // Inactive worktree states
        for (path, state) in worktreeTabStates where path != activeWorktreePath {
            allWorktreeStates.append(WorktreeSessionStateRecord(
                worktreePath: path,
                branch: nil,
                tabs: state.tabs,
                selectedTabID: state.activeTabID
            ))
        }

        return WorkspaceRecord(
            id: id,
            kind: kind,
            name: name,
            repositoryPath: repositoryRoot?.path,
            isPinned: isPinned,
            isArchived: isArchived,
            sshTarget: sshTarget,
            worktreeStates: allWorktreeStates,
            worktreeOrder: worktreeOrder.isEmpty ? nil : worktreeOrder,
            workspaceIcon: workspaceIcon,
            worktreeIconOverrides: worktreeIconOverrides.isEmpty ? nil : worktreeIconOverrides,
            isBuiltInDefaultTerminal: isBuiltInDefaultTerminal
        )
    }
}
