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
        XCTAssertEqual(hostedRow(harness, row: 2)?.activityIndicator, .working)
        harness.workspace.terminateAllSessions()
    }

    func testSessionLifecycleUpdatesActivityDotsInPlace() throws {
        let harness = try makeHarness(worktreeCount: 3, height: 600)
        XCTAssertEqual(hostedRow(harness, row: 2)?.activityIndicator, SidebarIconActivityIndicator.none)

        _ = try XCTUnwrap(
            harness.workspace.sessionController(forWorktreePathReadOnly: harness.worktrees[1].path.path)
        )
        spin()
        XCTAssertEqual(hostedRow(harness, row: 2)?.activityIndicator, .working)
        XCTAssertEqual(hostedRow(harness, row: 0)?.activityIndicator, .working, "workspace row aggregates")
        XCTAssertEqual(hostedRow(harness, row: 1)?.activityIndicator, SidebarIconActivityIndicator.none)

        harness.workspace.terminateAllSessions()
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
}
