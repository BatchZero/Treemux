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
    // would delete the built-in theme files that `BuiltInThemes` installs
    // only once per process, breaking later ThemeManager-based tests.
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

        let theme = ThemeManager(activeThemeID: store.settings.activeThemeID)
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
}
