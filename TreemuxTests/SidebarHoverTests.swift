//
//  SidebarHoverTests.swift
//  TreemuxTests
//
//  Verifies that sidebar hover tracking is centralized on `SidebarOutlineView`,
//  guaranteeing at most one hovered row at a time and clearing stale hover
//  faces on scroll, tracking-area refresh, focus loss, reload, and reuse.
//

import AppKit
import SwiftUI
import XCTest
@testable import Treemux

@MainActor
final class SidebarHoverTests: XCTestCase {

    private var window: NSWindow?

    override func tearDown() async throws {
        window?.close()
        window = nil
    }

    private struct Harness {
        let store: WorkspaceStore
        let workspace: WorkspaceModel
        let outline: SidebarOutlineView
        let window: NSWindow
    }

    private func makeHarness(worktreeCount: Int = 12, height: CGFloat = 240) throws -> Harness {
        let store = WorkspaceStore()
        let workspace = WorkspaceModel(
            name: "repo",
            kind: .repository,
            repositoryRoot: URL(fileURLWithPath: "/srv/repo")
        )
        var worktrees = [makeWorktree("/srv/repo", branch: "main", isMain: true)]
        for index in 1..<worktreeCount {
            worktrees.append(
                makeWorktree("/srv/repo/.worktrees/wt\(index)", branch: "feat/\(index)", isMain: false)
            )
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
        return Harness(store: store, workspace: workspace, outline: outline, window: window)
    }

    private func makeWorktree(_ path: String, branch: String, isMain: Bool) -> WorktreeModel {
        let url = URL(fileURLWithPath: path)
        return WorktreeModel(
            id: WorktreeModel.stableID(for: url),
            path: url,
            branch: branch,
            headCommit: nil,
            isMainWorktree: isMain
        )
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

    private func rowView(in outline: SidebarOutlineView, at row: Int) throws -> SidebarRowView {
        try XCTUnwrap(outline.rowView(atRow: row, makeIfNecessary: false) as? SidebarRowView)
    }

    private func rowCenter(in outline: SidebarOutlineView, at row: Int) -> NSPoint {
        let rect = outline.rect(ofRow: row)
        return NSPoint(x: rect.midX, y: rect.midY)
    }

    private func hoveredRows(in outline: SidebarOutlineView) -> [Int] {
        var result: [Int] = []
        outline.enumerateAvailableRowViews { rowView, row in
            if let sidebarRow = rowView as? SidebarRowView,
               sidebarRow.isHovered || sidebarRow.isHoverFaceVisible {
                result.append(row)
            }
        }
        return result
    }

    // MARK: - Tests

    func testMovingHoverAcrossRowsNeverLeavesMultipleRowsHovered() throws {
        let harness = try makeHarness()
        let row1 = try rowView(in: harness.outline, at: 1)
        let row2 = try rowView(in: harness.outline, at: 2)
        let row3 = try rowView(in: harness.outline, at: 3)

        // Row views no longer register their own tracking areas; hover is owned
        // centrally by SidebarOutlineView.
        XCTAssertTrue(row1.trackingAreas.isEmpty)
        XCTAssertTrue(row2.trackingAreas.isEmpty)

        harness.outline.updateHoveredRow(at: rowCenter(in: harness.outline, at: 1), animated: false)
        XCTAssertEqual(hoveredRows(in: harness.outline), [1])
        XCTAssertTrue(row1.isHoverFaceVisible)

        harness.outline.updateHoveredRow(at: rowCenter(in: harness.outline, at: 2), animated: false)
        XCTAssertEqual(hoveredRows(in: harness.outline), [2])
        XCTAssertFalse(row1.isHoverFaceVisible)
        XCTAssertTrue(row2.isHoverFaceVisible)

        harness.outline.updateHoveredRow(at: rowCenter(in: harness.outline, at: 3), animated: false)
        XCTAssertEqual(hoveredRows(in: harness.outline), [3])
        XCTAssertFalse(row1.isHoverFaceVisible)
        XCTAssertFalse(row2.isHoverFaceVisible)
        XCTAssertTrue(row3.isHoverFaceVisible)
    }

    func testSelectedRowSuppressesHoverFace() throws {
        let harness = try makeHarness()
        let selectedRow = try rowView(in: harness.outline, at: 0)
        XCTAssertTrue(selectedRow.isSelected)

        harness.outline.updateHoveredRow(at: rowCenter(in: harness.outline, at: 0), animated: false)
        XCTAssertTrue(selectedRow.isHovered)
        XCTAssertFalse(selectedRow.isHoverFaceVisible)
    }

    func testScrollAndTrackingAreaRefreshClearStaleHover() throws {
        let harness = try makeHarness(worktreeCount: 20, height: 200)
        harness.outline.updateHoveredRow(at: rowCenter(in: harness.outline, at: 2), animated: false)
        XCTAssertEqual(hoveredRows(in: harness.outline), [2])

        // Simulate scrolling the enclosing NSClipView: the offscreen window is
        // not under the pointer, so scrolling must clear the stale hover face.
        let scrollView = try XCTUnwrap(harness.outline.enclosingScrollView)
        scrollView.contentView.scroll(to: NSPoint(x: 0, y: 90))
        scrollView.reflectScrolledClipView(scrollView.contentView)
        spin(0.05)
        XCTAssertTrue(hoveredRows(in: harness.outline).isEmpty)

        // Hover another visible row, then trigger updateTrackingAreas() as AppKit
        // does during layout/scroll — must not leave hover stuck.
        let visibleRow = harness.outline.rows(in: harness.outline.visibleRect).location + 1
        harness.outline.updateHoveredRow(at: rowCenter(in: harness.outline, at: visibleRow), animated: false)
        XCTAssertEqual(hoveredRows(in: harness.outline), [visibleRow])

        harness.outline.updateTrackingAreas()
        XCTAssertTrue(hoveredRows(in: harness.outline).isEmpty)
    }

    func testWindowResignKeyAndReloadClearHover() throws {
        let harness = try makeHarness()
        harness.outline.updateHoveredRow(at: rowCenter(in: harness.outline, at: 1), animated: false)
        XCTAssertEqual(hoveredRows(in: harness.outline), [1])

        NotificationCenter.default.post(
            name: NSWindow.didResignKeyNotification,
            object: harness.window
        )
        XCTAssertTrue(hoveredRows(in: harness.outline).isEmpty)

        harness.outline.updateHoveredRow(at: rowCenter(in: harness.outline, at: 2), animated: false)
        XCTAssertEqual(hoveredRows(in: harness.outline), [2])

        harness.outline.reloadData()
        XCTAssertTrue(hoveredRows(in: harness.outline).isEmpty)
    }

    func testRowViewReuseAndRemovalResetHoverState() throws {
        let harness = try makeHarness()
        let row1 = try rowView(in: harness.outline, at: 1)

        harness.outline.updateHoveredRow(at: rowCenter(in: harness.outline, at: 1), animated: false)
        XCTAssertTrue(row1.isHovered)
        XCTAssertTrue(row1.isHoverFaceVisible)

        row1.prepareForReuse()
        XCTAssertFalse(row1.isHovered)
        XCTAssertFalse(row1.isHoverFaceVisible)

        row1.setHovered(true, animated: false)
        XCTAssertTrue(row1.isHoverFaceVisible)
        row1.removeFromSuperview()
        XCTAssertFalse(row1.isHovered)
        XCTAssertFalse(row1.isHoverFaceVisible)
    }
}
