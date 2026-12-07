//
//  SidebarLiveRefreshTests.swift
//  TreemuxTests
//
//  Drives the real SwiftUI/AppKit sidebar bridge in an offscreen window:
//  worktree switches and session lifecycle must update rows in place,
//  without a full reloadData().
//

import AppKit
import SwiftUI
import XCTest
@testable import Treemux

@MainActor
final class SidebarLiveRefreshTests: XCTestCase {

    private var window: NSWindow?

    // No state-directory cleanup here (same as SidebarDetachFilterTests): the
    // store's workspaces are assigned in memory, and wiping the directory
    // would delete on-disk state that other suites (WorkspaceStore*,
    // PersistenceTests) assume they own. Themes are Swift literals now, so
    // nothing theme-related lives on disk anymore.
    override func tearDown() async throws {
        window?.close()
        window = nil
    }

    private struct Harness {
        let store: WorkspaceStore
        let workspace: WorkspaceModel
        let worktrees: [WorktreeModel]
        let outline: SidebarOutlineView
    }

    /// One local repository with `worktreeCount` worktrees, so the outline is
    /// a flat list: row 0 = workspace, rows 1... = worktrees (row 1 = main).
    private func makeHarness(worktreeCount: Int, height: CGFloat) throws -> Harness {
        let store = WorkspaceStore()
        let workspace = WorkspaceModel(name: "repo", kind: .repository,
                                       repositoryRoot: URL(fileURLWithPath: "/srv/repo"))
        var worktrees = [makeWorktree("/srv/repo", branch: "main", isMain: true)]
        for index in 1..<worktreeCount {
            worktrees.append(makeWorktree("/srv/repo/.worktrees/wt\(index)", branch: "feat/\(index)", isMain: false))
        }
        workspace.worktrees = worktrees
        store.workspaces = [workspace]
        store.selectedWorkspaceID = workspace.id

        let theme = ThemeManager(appearance: .light, systemAppearance: NSAppearance(named: .aqua))
        let rootView = WorkspaceSidebarView()
            .environment(store)
            .environment(theme)
            .environment(LanguageManager(languageCode: "en"))
            .environment(WindowManager(store: store))
        let hostingView = NSHostingView(rootView: rootView)
        let window = NSWindow(
            contentRect: NSRect(x: -10_000, y: -10_000, width: 280, height: height),
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        window.contentView = hostingView
        window.orderFrontRegardless()
        self.window = window
        spin()

        let outline = try XCTUnwrap(findOutlineView(in: hostingView))
        XCTAssertEqual(outline.numberOfRows, worktreeCount + 1)
        return Harness(store: store, workspace: workspace, worktrees: worktrees, outline: outline)
    }

    private func makeWorktree(_ path: String, branch: String, isMain: Bool) -> WorktreeModel {
        let url = URL(fileURLWithPath: path)
        return WorktreeModel(id: WorktreeModel.stableID(for: url), path: url, branch: branch,
                             headCommit: nil, isMainWorktree: isMain)
    }

    private func spin(_ seconds: TimeInterval = 0.15) {
        RunLoop.main.run(until: Date().addingTimeInterval(seconds))
    }

    private func findOutlineView(in view: NSView) -> SidebarOutlineView? {
        if let outline = view as? SidebarOutlineView { return outline }
        for child in view.subviews {
            if let outline = findOutlineView(in: child) { return outline }
        }
        return nil
    }

    /// The `SidebarNodeRow` currently hosted by the realized cell at `row`.
    private func hostedRow(_ harness: Harness, row: Int) -> SidebarNodeRow? {
        guard let cell = harness.outline.view(atColumn: 0, row: row, makeIfNecessary: false),
              let hosting = cell.subviews.lazy.compactMap({ $0 as? NSHostingView<AnyView> }).first else {
            return nil
        }
        return firstValue(ofType: SidebarNodeRow.self, in: hosting.rootView, depth: 10)
    }

    /// Depth-first search through `Mirror` children (AnyView storage and
    /// view modifiers wrap the row).
    private func firstValue<T>(ofType type: T.Type, in subject: Any, depth: Int) -> T? {
        if let match = subject as? T { return match }
        guard depth > 0 else { return nil }
        for child in Mirror(reflecting: subject).children {
            if let match = firstValue(ofType: type, in: child.value, depth: depth - 1) {
                return match
            }
        }
        return nil
    }

    // MARK: - Tests

    /// A workspace's generated icon depends on its siblings, so adding one with
    /// the same seed must repaint the existing row, not leave the old icon.
    func testSiblingAddRepaintsDependentWorkspaceIcon() throws {
        let store = WorkspaceStore()
        let alpha = WorkspaceModel(name: "alpha", kind: .repository,
                                   repositoryRoot: URL(fileURLWithPath: "/tmp/proj1/widgets"))
        store.workspaces = [alpha]
        store.selectedWorkspaceID = alpha.id
        store.saveWorkspaceState()

        let theme = ThemeManager(appearance: .light, systemAppearance: NSAppearance(named: .aqua))
        let rootView = WorkspaceSidebarView()
            .environment(store)
            .environment(theme)
            .environment(LanguageManager(languageCode: "en"))
            .environment(WindowManager(store: store))
        let window = NSWindow(contentRect: NSRect(x: -10_000, y: -10_000, width: 280, height: 600),
                              styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: rootView)
        window.orderFrontRegardless()
        self.window = window
        spin()
        let outline = try XCTUnwrap(findOutlineView(in: try XCTUnwrap(window.contentView)))
        /// The icon the hosted row was given (rows receive it as a value).
        func renderedIcon(of workspace: WorkspaceModel) -> SidebarItemIcon? {
            guard let row = (0..<outline.numberOfRows).first(where: {
                (outline.item(atRow: $0) as? SidebarNodeItem)?.nodeID == workspace.id.uuidString
            }) else { return nil }
            let harness = Harness(store: store, workspace: workspace, worktrees: [], outline: outline)
            return hostedRow(harness, row: row)?.icon
        }

        let before = try XCTUnwrap(renderedIcon(of: alpha))
        XCTAssertEqual(before, store.sidebarIcon(for: alpha))

        // Same seed ("widgets"): alpha must move off its top-ranked candidate.
        store.addWorkspaceFromPath(URL(fileURLWithPath: "/tmp/proj2/widgets"))
        spin()

        let expected = store.sidebarIcon(for: alpha)
        XCTAssertNotEqual(expected, before, "fixture must make alpha's icon depend on the new sibling")
        XCTAssertEqual(renderedIcon(of: alpha), expected, "the existing row must repaint with the new icon")
    }

    /// NSTableView keeps rows realized outside the visible rect (overdraw /
    /// prepared content) and scrolls them back in without asking for a new
    /// cell. Every realized row must be refreshed, or the previously current
    /// worktree keeps its badge when it scrolls back into view.
    func testRealizedOffscreenRowsAreRefreshed() throws {
        let harness = try makeHarness(worktreeCount: 12, height: 600)
        let lastRow = harness.outline.numberOfRows - 1
        XCTAssertEqual(hostedRow(harness, row: 1)?.isCurrentWorktree, true)

        // Shrink the window so the list overflows, then scroll to the end so
        // row 1 leaves the viewport while AppKit may keep it realized.
        let window = try XCTUnwrap(self.window)
        window.setContentSize(NSSize(width: 280, height: 160))
        window.contentView?.layoutSubtreeIfNeeded()
        spin()
        let scrollView = try XCTUnwrap(harness.outline.enclosingScrollView)
        let maxY = max(0, harness.outline.bounds.height - scrollView.contentView.bounds.height)
        scrollView.contentView.scroll(to: NSPoint(x: 0, y: maxY))
        scrollView.reflectScrolledClipView(scrollView.contentView)
        spin()
        let visible = harness.outline.rows(in: harness.outline.visibleRect)
        XCTAssertFalse(NSLocationInRange(1, visible), "row 1 must be scrolled out of view")
        try XCTSkipIf(harness.outline.rowView(atRow: 1, makeIfNecessary: false) == nil,
                      "AppKit did not keep row 1 realized offscreen in this environment")

        harness.outline.selectRowIndexes(IndexSet(integer: lastRow), byExtendingSelection: false)
        spin()

        XCTAssertEqual(hostedRow(harness, row: lastRow)?.isCurrentWorktree, true)
        XCTAssertEqual(hostedRow(harness, row: 1)?.isCurrentWorktree, false,
                       "a realized offscreen row must not keep the stale badge")
    }

    func testClickingWorktreeMovesCurrentBadgeInPlace() throws {
        let harness = try makeHarness(worktreeCount: 3, height: 600)
        XCTAssertEqual(hostedRow(harness, row: 1)?.isCurrentWorktree, true)
        XCTAssertEqual(hostedRow(harness, row: 2)?.isCurrentWorktree, false)
        let rowViewBefore = try XCTUnwrap(harness.outline.rowView(atRow: 2, makeIfNecessary: false))

        // Same path as a user click: selection change -> coordinator -> store.
        harness.outline.selectRowIndexes(IndexSet(integer: 2), byExtendingSelection: false)
        spin()

        XCTAssertEqual(harness.workspace.activeWorktreePath, harness.worktrees[1].path.path)
        XCTAssertEqual(hostedRow(harness, row: 2)?.isCurrentWorktree, true)
        XCTAssertEqual(hostedRow(harness, row: 1)?.isCurrentWorktree, false)
        XCTAssertTrue(
            harness.outline.rowView(atRow: 2, makeIfNecessary: false) === rowViewBefore,
            "reloadData() recreates row views; a worktree switch must update rows in place"
        )
    }

    /// With no selection, `synchronizeSelection` returns before refreshing
    /// rows, so the activity signature check is the only refresh path.
    func testActivityDotsRefreshWithNothingSelected() throws {
        let harness = try makeHarness(worktreeCount: 3, height: 600)
        harness.store.selectedWorkspaceID = nil
        spin()
        XCTAssertEqual(hostedRow(harness, row: 2)?.activityIndicator, SidebarIconActivityIndicator.none)

        _ = try XCTUnwrap(
            harness.workspace.sessionController(forWorktreePathReadOnly: harness.worktrees[1].path.path)
        )
        spin()
        XCTAssertEqual(hostedRow(harness, row: 2)?.activityIndicator, .sessionRunning)
        XCTAssertEqual(hostedRow(harness, row: 2)?.activitySummary.activeSessionCount, 1)
        harness.workspace.terminateAllSessions()
    }

    func testSessionLifecycleUpdatesActivityDotsInPlace() throws {
        let harness = try makeHarness(worktreeCount: 3, height: 600)
        XCTAssertEqual(hostedRow(harness, row: 2)?.activityIndicator, SidebarIconActivityIndicator.none)

        let controller = try XCTUnwrap(
            harness.workspace.sessionController(forWorktreePathReadOnly: harness.worktrees[1].path.path)
        )
        spin()
        XCTAssertEqual(hostedRow(harness, row: 2)?.activityIndicator, .sessionRunning)
        XCTAssertEqual(hostedRow(harness, row: 0)?.activityIndicator, .sessionRunning, "workspace row aggregates")
        XCTAssertEqual(hostedRow(harness, row: 1)?.activityIndicator, SidebarIconActivityIndicator.none)

        // Agent starts working -> upgrades from neutral .sessionRunning to accent .working in place.
        let session = try XCTUnwrap(controller.sessions.values.first)
        session.applyActivity(.programStatus(ProgramStatusReport(state: .working, app: "claude-code")))
        spin()
        XCTAssertEqual(hostedRow(harness, row: 2)?.activityIndicator, .working)
        XCTAssertEqual(hostedRow(harness, row: 0)?.activityIndicator, .working)

        harness.workspace.terminateAllSessions()
        spin()
        XCTAssertEqual(hostedRow(harness, row: 2)?.activityIndicator, SidebarIconActivityIndicator.none)
        XCTAssertEqual(hostedRow(harness, row: 0)?.activityIndicator, SidebarIconActivityIndicator.none)
    }

    /// Background daemon sessions for unvisited worktrees must show up on launch
    /// and react live when the server reports working / exited transitions.
    func testBackgroundDaemonSessionsRefreshSidebarInPlace() throws {
        let daemon = SessionDaemonController.shared
        defer { daemon.applySessions([]) }

        let wtPath = "/srv/repo/.worktrees/wt1"
        let daemonID = UUID()
        let paneID = UUID()
        let restoredTab = WorkspaceTabStateRecord(
            title: "Server Tab",
            kind: .terminal,
            layout: .pane(PaneLeaf(paneID: paneID)),
            panes: [
                PaneSnapshot(
                    id: paneID,
                    backend: .localShell(LocalShellConfig(shellPath: "/bin/zsh", arguments: [])),
                    workingDirectory: wtPath,
                    sessionID: daemonID
                ),
            ],
            focusedPaneID: paneID
        )
        let record = WorkspaceRecord(
            id: UUID(),
            kind: .repository,
            name: "repo",
            repositoryPath: "/srv/repo",
            isPinned: false,
            isArchived: false,
            sshTarget: nil,
            worktreeStates: [
                WorktreeSessionStateRecord(
                    worktreePath: wtPath,
                    branch: "feat/1",
                    tabs: [restoredTab],
                    selectedTabID: restoredTab.id
                ),
            ],
            worktreeOrder: nil,
            workspaceIcon: nil,
            worktreeIconOverrides: nil
        )
        let workspace = WorkspaceModel(from: record, restoreTabs: true)
        workspace.worktrees = [
            makeWorktree("/srv/repo", branch: "main", isMain: true),
            makeWorktree(wtPath, branch: "feat/1", isMain: false),
        ]

        let store = WorkspaceStore()
        store.workspaces = [workspace]
        store.selectedWorkspaceID = workspace.id

        let theme = ThemeManager(appearance: .light, systemAppearance: NSAppearance(named: .aqua))
        let rootView = WorkspaceSidebarView()
            .environment(store)
            .environment(theme)
            .environment(LanguageManager(languageCode: "en"))
            .environment(WindowManager(store: store))
        let hostingView = NSHostingView(rootView: rootView)
        let window = NSWindow(
            contentRect: NSRect(x: -10_000, y: -10_000, width: 280, height: 600),
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        window.contentView = hostingView
        window.orderFrontRegardless()
        self.window = window
        spin()

        let outline = try XCTUnwrap(findOutlineView(in: hostingView))
        let harness = Harness(store: store, workspace: workspace, worktrees: workspace.worktrees, outline: outline)

        // Before daemon LIST arrives, no dot is shown.
        XCTAssertEqual(hostedRow(harness, row: 2)?.activityIndicator, SidebarIconActivityIndicator.none)
        XCTAssertEqual(hostedRow(harness, row: 0)?.activityIndicator, SidebarIconActivityIndicator.none)

        // Daemon reports an alive unattached session -> hollow backgroundSession indicator appears in place.
        let summary = SessionSummary(
            sessionID: daemonID,
            alive: true,
            exitCode: nil,
            title: "zsh",
            workingDirectory: wtPath,
            backend: DaemonSpawnBackend(executable: "/bin/zsh", arguments: [], environment: [:], workingDirectory: wtPath, displayName: "zsh"),
            binding: nil,
            attachedClients: 0,
            createdAt: Date(),
            lastActivityAt: Date(),
            pendingEventCount: 0,
            programStatus: nil,
            resume: nil
        )
        daemon.applySessions([summary])
        spin()
        XCTAssertEqual(hostedRow(harness, row: 2)?.activityIndicator, .backgroundSession)
        XCTAssertEqual(hostedRow(harness, row: 2)?.activitySummary.backgroundSessionCount, 1)
        XCTAssertEqual(hostedRow(harness, row: 0)?.activityIndicator, .backgroundSession)

        // Daemon broadcasts OSC 7501 working -> upgrades to .working in place.
        let workingSnapshot = ProgramStatusSnapshot(records: [
            ProgramStatusRecord(state: .working, id: "", app: "claude-code", since: Date()),
        ])
        daemon.handleEvent(DaemonEventMessage(
            type: .programStatus,
            timestamp: Date(),
            sessionID: daemonID,
            programStatus: workingSnapshot
        ))
        spin()
        XCTAssertEqual(hostedRow(harness, row: 2)?.activityIndicator, .working)
        XCTAssertEqual(hostedRow(harness, row: 0)?.activityIndicator, .working)

        // Daemon broadcasts process exit -> clears back to .none in place.
        daemon.handleEvent(DaemonEventMessage(
            type: .exited,
            timestamp: Date(),
            sessionID: daemonID,
            exitCode: 0
        ))
        spin()
        XCTAssertEqual(hostedRow(harness, row: 2)?.activityIndicator, SidebarIconActivityIndicator.none)
        XCTAssertEqual(hostedRow(harness, row: 0)?.activityIndicator, SidebarIconActivityIndicator.none)
    }

    /// Workspace and worktree rows maintain comfortable vertical breathing room
    /// (36pt workspace / 30pt worktree / 28pt section) so selection faces frame
    /// icons and activity badges cleanly without crowding.
    func testSidebarRowHeightsMatchComfortableSpec() throws {
        let harness = try makeHarness(worktreeCount: 2, height: 400)
        XCTAssertEqual(harness.outline.rowHeight, 36)
        XCTAssertEqual(harness.outline.rect(ofRow: 0).height, 36)
        XCTAssertEqual(harness.outline.rect(ofRow: 1).height, 30)

        let coordinator = try XCTUnwrap(harness.outline.delegate as? SidebarCoordinator)
        let section = SidebarNodeItem(kind: .section(.local))
        XCTAssertEqual(coordinator.outlineView(harness.outline, heightOfRowByItem: section), 28)
    }

    /// Collapsing a workspace records its ID in `store.collapsedWorkspaces`,
    /// survives a structural reload (e.g. worktree refresh or sibling add),
    /// and clears when expanded again.
    func testCollapsedWorkspacePersistsAcrossStructuralReload() throws {
        let harness = try makeHarness(worktreeCount: 3, height: 600)
        let wsNode = try XCTUnwrap(harness.outline.item(atRow: 0) as? SidebarNodeItem)
        XCTAssertTrue(harness.outline.isItemExpanded(wsNode))

        // Collapse the workspace row.
        harness.outline.collapseItem(wsNode)
        spin()
        XCTAssertTrue(harness.store.collapsedWorkspaces.contains(harness.workspace.id))
        XCTAssertEqual(harness.outline.numberOfRows, 1)

        // Trigger a structural sidebar reload by adding a new worktree.
        harness.workspace.worktrees.append(
            makeWorktree("/srv/repo/.worktrees/wt-extra", branch: "feat/extra", isMain: false)
        )
        harness.store.renameWorkspace(harness.workspace.id, to: "repo-renamed")
        spin()

        let reloadedNode = try XCTUnwrap(harness.outline.item(atRow: 0) as? SidebarNodeItem)
        XCTAssertFalse(
            harness.outline.isItemExpanded(reloadedNode),
            "collapsed workspace must remain collapsed after structural reload"
        )
        XCTAssertEqual(harness.outline.numberOfRows, 1)

        // Expanding it again removes its ID from `collapsedWorkspaces`.
        harness.outline.expandItem(reloadedNode)
        spin()
        XCTAssertFalse(harness.store.collapsedWorkspaces.contains(harness.workspace.id))
        XCTAssertEqual(harness.outline.numberOfRows, 5)
    }

    /// On cold launch, worktrees load asynchronously after `collapsedWorkspaces`
    /// is restored from disk. Once git metadata populates the worktrees, a
    /// previously collapsed workspace must stay collapsed instead of auto-expanding.
    func testCollapsedWorkspaceStaysCollapsedWhenWorktreesArriveLater() throws {
        let store = WorkspaceStore()
        let workspace = WorkspaceModel(
            name: "cold-repo",
            kind: .repository,
            repositoryRoot: URL(fileURLWithPath: "/srv/cold-repo")
        )
        store.workspaces = [workspace]
        store.selectedWorkspaceID = workspace.id
        store.collapsedWorkspaces = [workspace.id]

        let theme = ThemeManager(appearance: .light, systemAppearance: NSAppearance(named: .aqua))
        let rootView = WorkspaceSidebarView()
            .environment(store)
            .environment(theme)
            .environment(LanguageManager(languageCode: "en"))
            .environment(WindowManager(store: store))
        let hostingView = NSHostingView(rootView: rootView)
        let window = NSWindow(
            contentRect: NSRect(x: -10_000, y: -10_000, width: 280, height: 600),
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        window.contentView = hostingView
        window.orderFrontRegardless()
        self.window = window
        spin()

        let outline = try XCTUnwrap(findOutlineView(in: hostingView))
        XCTAssertEqual(outline.numberOfRows, 1)

        // Simulate async git worktree discovery after launch.
        let snapshot = RepositorySnapshot(
            currentBranch: "main",
            headCommit: "abc123",
            worktrees: [
                makeWorktree("/srv/cold-repo", branch: "main", isMain: true),
                makeWorktree("/srv/cold-repo/.worktrees/wt1", branch: "feat/1", isMain: false),
                makeWorktree("/srv/cold-repo/.worktrees/wt2", branch: "feat/2", isMain: false),
            ],
            status: nil
        )
        store.applyRepositorySnapshot(snapshot, to: workspace)
        // Trigger the sidebar update via store mutation just like refreshWorkspace does.
        store.renameWorkspace(workspace.id, to: "cold-repo-loaded")
        spin()

        let wsNode = try XCTUnwrap(outline.item(atRow: 0) as? SidebarNodeItem)
        XCTAssertTrue(wsNode.isExpandable)
        XCTAssertFalse(
            outline.isItemExpanded(wsNode),
            "workspace marked collapsed before worktrees loaded must remain collapsed"
        )
        XCTAssertEqual(outline.numberOfRows, 1)
    }

    /// In sectioned mode (local + remote), expanding a previously collapsed
    /// section restores each child workspace's individual collapse state:
    /// collapsed projects stay collapsed while non-collapsed ones expand.
    func testExpandingCollapsedSectionRestoresChildWorkspaceCollapseState() throws {
        let store = WorkspaceStore()
        let collapsedWS = WorkspaceModel(
            name: "collapsed-repo",
            kind: .repository,
            repositoryRoot: URL(fileURLWithPath: "/srv/collapsed-repo")
        )
        collapsedWS.worktrees = [
            makeWorktree("/srv/collapsed-repo", branch: "main", isMain: true),
            makeWorktree("/srv/collapsed-repo/.worktrees/wt1", branch: "feat/1", isMain: false),
        ]
        let expandedWS = WorkspaceModel(
            name: "expanded-repo",
            kind: .repository,
            repositoryRoot: URL(fileURLWithPath: "/srv/expanded-repo")
        )
        expandedWS.worktrees = [
            makeWorktree("/srv/expanded-repo", branch: "main", isMain: true),
            makeWorktree("/srv/expanded-repo/.worktrees/wt1", branch: "feat/1", isMain: false),
        ]
        let remoteWS = WorkspaceModel(
            name: "remote-repo",
            kind: .repository,
            sshTarget: SSHTarget(
                host: "10.0.0.1",
                port: 22,
                user: "dev",
                identityFile: nil,
                displayName: "prod",
                remotePath: "/srv/remote-repo"
            )
        )
        store.workspaces = [collapsedWS, expandedWS, remoteWS]
        store.selectedWorkspaceID = collapsedWS.id
        store.collapsedSections = ["local"]
        store.collapsedWorkspaces = [collapsedWS.id]

        let theme = ThemeManager(appearance: .light, systemAppearance: NSAppearance(named: .aqua))
        let rootView = WorkspaceSidebarView()
            .environment(store)
            .environment(theme)
            .environment(LanguageManager(languageCode: "en"))
            .environment(WindowManager(store: store))
        let hostingView = NSHostingView(rootView: rootView)
        let window = NSWindow(
            contentRect: NSRect(x: -10_000, y: -10_000, width: 280, height: 600),
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        window.contentView = hostingView
        window.orderFrontRegardless()
        self.window = window
        spin()

        let outline = try XCTUnwrap(findOutlineView(in: hostingView))
        let localSection = try XCTUnwrap(outline.item(atRow: 0) as? SidebarNodeItem)
        XCTAssertFalse(outline.isItemExpanded(localSection))

        // User expands the Local section.
        outline.expandItem(localSection)
        spin()

        XCTAssertFalse(store.collapsedSections.contains("local"))
        XCTAssertTrue(store.collapsedWorkspaces.contains(collapsedWS.id))

        let collapsedNode = try XCTUnwrap(localSection.children.first { $0.nodeID == collapsedWS.id.uuidString })
        let expandedNode = try XCTUnwrap(localSection.children.first { $0.nodeID == expandedWS.id.uuidString })
        XCTAssertFalse(outline.isItemExpanded(collapsedNode), "collapsed workspace must stay collapsed when its section expands")
        XCTAssertTrue(outline.isItemExpanded(expandedNode), "non-collapsed workspace must expand when its section expands")
    }

    /// Drives the real SwiftUI/AppKit outline sidebar through every activity
    /// indicator state on both a local workspace and a remote SSH workspace,
    /// confirming that in-place cell updates render the right indicator and
    /// pulse halo mode in `SidebarCellView`'s `NSHostingView`.
    func testAllActivityIndicatorStatesRefreshLiveForLocalAndRemoteWorkspaces() throws {
        let localWS = WorkspaceModel(name: "local-repo", kind: .repository, repositoryRoot: URL(fileURLWithPath: "/srv/local-repo"))
        let target = SSHTarget(
            host: "box.example.com",
            port: 22,
            user: "dev",
            identityFile: nil,
            displayName: "dev@box.example.com",
            remotePath: "/srv/remote-repo"
        )
        let remoteWS = WorkspaceModel(name: "remote-repo", kind: .repository, sshTarget: target)
        defer {
            localWS.terminateAllSessions()
            remoteWS.terminateAllSessions()
        }

        let store = WorkspaceStore()
        store.workspaces = [localWS, remoteWS]
        store.selectedWorkspaceID = localWS.id

        let theme = ThemeManager(appearance: .light, systemAppearance: NSAppearance(named: .aqua))
        let rootView = WorkspaceSidebarView()
            .environment(store)
            .environment(theme)
            .environment(LanguageManager(languageCode: "en"))
            .environment(WindowManager(store: store))
        let hostingView = NSHostingView(rootView: rootView)
        let window = NSWindow(
            contentRect: NSRect(x: -10_000, y: -10_000, width: 280, height: 600),
            styleMask: [.titled],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        window.contentView = hostingView
        window.makeKeyAndOrderFront(nil)
        self.window = window
        spin()

        let outline = try XCTUnwrap(findOutlineView(in: hostingView))

        func rowIndex(for workspace: WorkspaceModel) -> Int? {
            (0..<outline.numberOfRows).first { row in
                (outline.item(atRow: row) as? SidebarNodeItem)?.nodeID == workspace.id.uuidString
            }
        }

        func hostedCell(for workspace: WorkspaceModel) -> SidebarCellView? {
            guard let row = rowIndex(for: workspace) else { return nil }
            return outline.view(atColumn: 0, row: row, makeIfNecessary: false) as? SidebarCellView
        }

        func hostedRow(for workspace: WorkspaceModel) -> SidebarNodeRow? {
            guard let cell = hostedCell(for: workspace),
                  let hosting = cell.subviews.lazy.compactMap({ $0 as? NSHostingView<AnyView> }).first else {
                return nil
            }
            return firstValue(ofType: SidebarNodeRow.self, in: hosting.rootView, depth: 10)
        }

        func collectAnimations(in layer: CALayer?) -> [String] {
            guard let layer else { return [] }
            var keys = layer.animationKeys() ?? []
            for sub in layer.sublayers ?? [] {
                keys.append(contentsOf: collectAnimations(in: sub))
            }
            return keys
        }

        for (ws, path) in [(localWS, "/srv/local-repo"), (remoteWS, "/srv/remote-repo")] {
            XCTAssertEqual(hostedRow(for: ws)?.activityIndicator, SidebarIconActivityIndicator.none)

            let ctrl = try XCTUnwrap(ws.sessionController(forWorktreePathReadOnly: path))
            let session = try XCTUnwrap(ctrl.sessions.values.first)
            spin()
            XCTAssertEqual(hostedRow(for: ws)?.activityIndicator, .sessionRunning)

            // Working (breathing pulse).
            session.applyActivity(.programStatus(ProgramStatusReport(state: .working, app: "antigravity")))
            spin(0.1)
            let workingRow = try XCTUnwrap(hostedRow(for: ws))
            XCTAssertEqual(workingRow.activityIndicator, .working)
            XCTAssertEqual(workingRow.activityIndicator.pulseMode(isAnimated: true), .working)
            if NSApp.isActive && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
                let workingAnims = collectAnimations(in: hostedCell(for: ws)?.layer)
                XCTAssertTrue(
                    workingAnims.contains("treemux.activityPulse"),
                    "expected active Core Animation on working badge halo in NSHostingView for \(ws.name); got \(workingAnims)"
                )
            }

            // Done (green static).
            session.applyActivity(.programStatus(ProgramStatusReport(state: .done, app: "antigravity")))
            spin()
            let doneRow = try XCTUnwrap(hostedRow(for: ws))
            XCTAssertEqual(doneRow.activityIndicator, .attention(.done))
            XCTAssertEqual(doneRow.activityIndicator.pulseMode(isAnimated: true), .staticDot)

            // Error (red static).
            session.applyActivity(.programStatus(ProgramStatusReport(state: .error, app: "antigravity")))
            spin()
            XCTAssertEqual(hostedRow(for: ws)?.activityIndicator, .attention(.error))

            // Blocked (amber attention pulse).
            session.applyActivity(.programStatus(ProgramStatusReport(state: .blocked, kind: .permission, app: "antigravity")))
            spin(0.1)
            let blockedRow = try XCTUnwrap(hostedRow(for: ws))
            XCTAssertEqual(blockedRow.activityIndicator, .attention(.blocked))
            XCTAssertEqual(blockedRow.activityIndicator.pulseMode(isAnimated: true), .attention)
            if NSApp.isActive && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
                let blockedAnims = collectAnimations(in: hostedCell(for: ws)?.layer)
                XCTAssertTrue(
                    blockedAnims.contains("treemux.activityPulse"),
                    "expected active Core Animation on blocked badge halo in NSHostingView for \(ws.name); got \(blockedAnims)"
                )
            }

            // User input clears attention back to .sessionRunning.
            session.applyActivity(.userInput)
            spin()
            XCTAssertEqual(hostedRow(for: ws)?.activityIndicator, .sessionRunning)

            // Terminate clears back to .none.
            ws.terminateAllSessions()
            spin()
            XCTAssertEqual(hostedRow(for: ws)?.activityIndicator, SidebarIconActivityIndicator.none)
        }
    }

    /// Verifies at the Core Animation layer level that `SidebarIconActivityBadge`
    /// attaches its repeating `treemux.activityPulse` animation for `.working`
    /// and `.attention` when active, and removes it when inactive or static.
    func testSidebarIconActivityBadgeMountsAndPausesCoreAnimationHalo() throws {
        try XCTSkipIf(NSWorkspace.shared.accessibilityDisplayShouldReduceMotion, "Reduce Motion is enabled on this host")

        func collectAnimations(in layer: CALayer?) -> [String] {
            guard let layer else { return [] }
            var keys = layer.animationKeys() ?? []
            for sub in layer.sublayers ?? [] {
                keys.append(contentsOf: collectAnimations(in: sub))
            }
            return keys
        }

        let hosting = NSHostingView(
            rootView: AnyView(
                SidebarIconActivityBadge(
                    size: 22,
                    color: .blue,
                    ringColor: .white,
                    style: .solid,
                    pulseMode: .working
                )
                .environment(\.controlActiveState, .key)
            )
        )
        let window = NSWindow(
            contentRect: NSRect(x: -10_000, y: -10_000, width: 64, height: 64),
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        window.contentView = hosting
        window.orderFrontRegardless()
        self.window = window
        spin(0.1)

        XCTAssertTrue(
            collectAnimations(in: hosting.layer).contains("treemux.activityPulse"),
            "working badge must attach Core Animation pulse halo when active"
        )

        // Switching to blocked (.attention) keeps the Core Animation halo active.
        hosting.rootView = AnyView(
            SidebarIconActivityBadge(
                size: 22,
                color: .orange,
                ringColor: .white,
                style: .solid,
                pulseMode: .attention
            )
            .environment(\.controlActiveState, .key)
        )
        spin(0.1)
        XCTAssertTrue(
            collectAnimations(in: hosting.layer).contains("treemux.activityPulse"),
            "blocked badge must attach Core Animation pulse halo when active"
        )

        // Inactive window pauses/removes the halo animation for zero background cost.
        hosting.rootView = AnyView(
            SidebarIconActivityBadge(
                size: 22,
                color: .blue,
                ringColor: .white,
                style: .solid,
                pulseMode: .working
            )
            .environment(\.controlActiveState, .inactive)
        )
        spin(0.1)
        XCTAssertFalse(
            collectAnimations(in: hosting.layer).contains("treemux.activityPulse"),
            "inactive window must pause and remove the pulse halo animation"
        )

        // Static indicators (.sessionRunning / .done / .error / .backgroundSession) never animate.
        hosting.rootView = AnyView(
            SidebarIconActivityBadge(
                size: 22,
                color: .gray,
                ringColor: .white,
                style: .solid,
                pulseMode: .staticDot
            )
            .environment(\.controlActiveState, .key)
        )
        spin(0.1)
        XCTAssertFalse(
            collectAnimations(in: hosting.layer).contains("treemux.activityPulse"),
            "static indicators must never attach pulse animations"
        )
    }

    /// Verifies that `WorkspaceOutlineSidebar` observes `RemoteTunnelManager.shared`
    /// live and refreshes remote workspace rows in place across background,
    /// working, blocked, done, and exited states.
    func testRemoteTunnelBackgroundSessionsRefreshSidebarInPlace() throws {
        let tunnelManager = RemoteTunnelManager.shared
        let target = SSHTarget(
            host: "live-sidebar-tunnel.example.com",
            port: 22,
            user: "dev",
            identityFile: nil,
            displayName: "dev@live-sidebar-tunnel.example.com",
            remotePath: "/srv/remote-live"
        )
        let hostKey = RemoteTunnelManager.hostKey(for: target)
        defer { tunnelManager.applySessions([], forHostKey: hostKey) }
        tunnelManager.applySessions([], forHostKey: hostKey)

        let bgID = UUID()
        let paneID = UUID()
        let tab = WorkspaceTabStateRecord(
            title: "Remote",
            kind: .terminal,
            layout: .pane(PaneLeaf(paneID: paneID)),
            panes: [
                PaneSnapshot(
                    id: paneID,
                    backend: .ssh(SSHSessionConfig(target: target, remoteCommand: nil)),
                    workingDirectory: "/srv/remote-live",
                    sessionID: bgID
                ),
            ],
            focusedPaneID: paneID
        )
        let record = WorkspaceRecord(
            id: UUID(),
            kind: .repository,
            name: "remote-live",
            repositoryPath: nil,
            isPinned: false,
            isArchived: false,
            sshTarget: target,
            worktreeStates: [
                WorktreeSessionStateRecord(
                    worktreePath: "/srv/remote-live",
                    branch: nil,
                    tabs: [tab],
                    selectedTabID: tab.id
                ),
            ],
            worktreeOrder: nil,
            workspaceIcon: nil,
            worktreeIconOverrides: nil
        )
        let remoteWS = WorkspaceModel(from: record, restoreTabs: true)

        let store = WorkspaceStore()
        store.workspaces = [remoteWS]
        store.selectedWorkspaceID = remoteWS.id

        let theme = ThemeManager(appearance: .light, systemAppearance: NSAppearance(named: .aqua))
        let rootView = WorkspaceSidebarView()
            .environment(store)
            .environment(theme)
            .environment(LanguageManager(languageCode: "en"))
            .environment(WindowManager(store: store))
        let hostingView = NSHostingView(rootView: rootView)
        let window = NSWindow(
            contentRect: NSRect(x: -10_000, y: -10_000, width: 280, height: 400),
            styleMask: [.titled],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        window.contentView = hostingView
        window.orderFrontRegardless()
        self.window = window
        spin()

        let outline = try XCTUnwrap(findOutlineView(in: hostingView))
        func remoteRow() -> SidebarNodeRow? {
            guard let idx = (0..<outline.numberOfRows).first(where: {
                (outline.item(atRow: $0) as? SidebarNodeItem)?.nodeID == remoteWS.id.uuidString
            }),
            let cell = outline.view(atColumn: 0, row: idx, makeIfNecessary: false),
            let hosting = cell.subviews.lazy.compactMap({ $0 as? NSHostingView<AnyView> }).first else {
                return nil
            }
            return firstValue(ofType: SidebarNodeRow.self, in: hosting.rootView, depth: 10)
        }

        XCTAssertEqual(remoteRow()?.activityIndicator, SidebarIconActivityIndicator.none)

        let summary = SessionSummary(
            sessionID: bgID,
            alive: true,
            exitCode: nil,
            title: "zsh",
            workingDirectory: "/srv/remote-live",
            backend: DaemonSpawnBackend(executable: "/bin/sh", arguments: [], environment: [:], workingDirectory: "/srv/remote-live", displayName: "remote"),
            binding: nil,
            attachedClients: 0,
            createdAt: Date(),
            lastActivityAt: Date(),
            pendingEventCount: 0,
            programStatus: nil,
            resume: nil
        )
        tunnelManager.applySessions([summary], forHostKey: hostKey)
        spin()
        XCTAssertEqual(remoteRow()?.activityIndicator, .backgroundSession)

        tunnelManager.handleEvent(
            DaemonEventMessage(
                type: .programStatus,
                timestamp: Date(),
                sessionID: bgID,
                programStatus: ProgramStatusSnapshot(records: [
                    ProgramStatusRecord(state: .working, id: "", app: "antigravity", since: Date()),
                ])
            ),
            hostKey: hostKey
        )
        spin()
        XCTAssertEqual(remoteRow()?.activityIndicator, .working)

        tunnelManager.handleEvent(
            DaemonEventMessage(
                type: .notify,
                timestamp: Date(),
                sessionID: bgID,
                title: "Antigravity",
                body: "Permission required"
            ),
            hostKey: hostKey
        )
        spin()
        XCTAssertEqual(remoteRow()?.activityIndicator, .attention(.blocked))

        tunnelManager.handleEvent(
            DaemonEventMessage(type: .exited, timestamp: Date(), sessionID: bgID, exitCode: 0),
            hostKey: hostKey
        )
        spin()
        XCTAssertEqual(remoteRow()?.activityIndicator, SidebarIconActivityIndicator.none)
    }
}
