//
//  SidebarRowViewTests.swift
//  TreemuxTests
//
//  Verifies that `SidebarRowView` keeps AppKit's disclosure triangle in the
//  `.normal` background style even when hosted inside a sidebar
//  `NSSplitViewItem` (where AppKit promotes `NSOutlineView` to `.sourceList`)
//  and the row is both selected and emphasized.
//

import AppKit
import SwiftUI
import XCTest
@testable import Treemux

@MainActor
final class SidebarRowViewTests: XCTestCase {

    private var window: NSWindow?

    override func tearDown() async throws {
        window?.close()
        window = nil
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

    private func findOutlineView(in view: NSView) -> SidebarOutlineView? {
        if let outline = view as? SidebarOutlineView { return outline }
        for child in view.subviews {
            if let outline = findOutlineView(in: child) { return outline }
        }
        return nil
    }

    private func spin(_ seconds: TimeInterval = 0.15) {
        RunLoop.main.run(until: Date().addingTimeInterval(seconds))
    }

    func testSelectedEmphasizedSidebarRowKeepsVisibleDisclosureTriangleInLightMode() throws {
        let store = WorkspaceStore()
        let ws1 = WorkspaceModel(
            name: "halo-sim",
            kind: .repository,
            repositoryRoot: URL(fileURLWithPath: "/srv/halo-sim")
        )
        ws1.worktrees = [
            makeWorktree("/srv/halo-sim", branch: "main", isMain: true),
            makeWorktree("/srv/halo-sim/.worktrees/feat", branch: "feat", isMain: false),
        ]
        let ws2 = WorkspaceModel(
            name: "cfd",
            kind: .repository,
            repositoryRoot: URL(fileURLWithPath: "/srv/cfd")
        )
        ws2.worktrees = [
            makeWorktree("/srv/cfd", branch: "main", isMain: true),
            makeWorktree("/srv/cfd/.worktrees/dev", branch: "dev", isMain: false),
        ]
        store.workspaces = [ws1, ws2]
        store.selectedWorkspaceID = ws1.id

        let theme = ThemeManager(appearance: .light, systemAppearance: NSAppearance(named: .aqua))
        let sidebarView = WorkspaceSidebarView()
            .environment(store)
            .environment(theme)
            .environment(LanguageManager(languageCode: "en"))
            .environment(WindowManager(store: store))

        let sidebarVC = NSHostingController(rootView: sidebarView)
        let detailVC = NSViewController()
        detailVC.view = NSView()

        let splitVC = NSSplitViewController()
        splitVC.addSplitViewItem(NSSplitViewItem(sidebarWithViewController: sidebarVC))
        splitVC.addSplitViewItem(NSSplitViewItem(viewController: detailVC))

        let window = NSWindow(contentViewController: splitVC)
        window.setFrame(NSRect(x: -10_000, y: -10_000, width: 640, height: 320), display: false)
        window.appearance = NSAppearance(named: .aqua)
        window.isReleasedWhenClosed = false
        window.orderFrontRegardless()
        self.window = window
        spin()

        let outline = try XCTUnwrap(findOutlineView(in: sidebarVC.view))
        // Confirm AppKit promoted the outline to source-list style inside the sidebar item.
        XCTAssertEqual(outline.effectiveStyle, .sourceList)

        let row0 = try XCTUnwrap(outline.rowView(atRow: 0, makeIfNecessary: false) as? SidebarRowView)
        XCTAssertTrue(row0.isSelected)

        // Simulate key-window + focused emphasis where AppKit would normally
        // flip `interiorBackgroundStyle` to `.emphasized` and paint a white chevron.
        row0.isEmphasized = true
        row0.layoutSubtreeIfNeeded()

        XCTAssertEqual(row0.interiorBackgroundStyle, .normal)

        let disclosureButton = try XCTUnwrap(
            row0.subviews.first(where: { $0 is NSButton }) as? NSButton,
            "Expandable workspace row should have an AppKit disclosure NSButton"
        )
        XCTAssertFalse(disclosureButton.isHidden)
        XCTAssertEqual(disclosureButton.cell?.backgroundStyle, .normal)

        // Render the disclosure button and verify it draws dark/neutral chevron pixels
        // rather than inverting to pure white on the light selection card.
        let rep = try XCTUnwrap(disclosureButton.bitmapImageRepForCachingDisplay(in: disclosureButton.bounds))
        disclosureButton.cacheDisplay(in: disclosureButton.bounds, to: rep)

        var hasVisibleNonWhitePixel = false
        for y in 0..<rep.pixelsHigh {
            for x in 0..<rep.pixelsWide {
                guard let color = rep.colorAt(x: x, y: y)?.usingColorSpace(.deviceRGB),
                      color.alphaComponent > 0.3 else {
                    continue
                }
                if color.redComponent < 0.85 || color.greenComponent < 0.85 || color.blueComponent < 0.85 {
                    hasVisibleNonWhitePixel = true
                    break
                }
            }
            if hasVisibleNonWhitePixel { break }
        }
        XCTAssertTrue(
            hasVisibleNonWhitePixel,
            "Disclosure chevron should remain visibly contrasted (not pure white) on a selected light row"
        )

        // Switching selection to another expandable workspace while emphasized must
        // also keep the newly selected row's disclosure button in `.normal` style.
        let ws2RowIndex = outline.row(forItem: outline.item(atRow: 3))
        XCTAssertGreaterThan(ws2RowIndex, 0)
        outline.selectRowIndexes(IndexSet(integer: ws2RowIndex), byExtendingSelection: false)
        spin(0.05)

        let row3 = try XCTUnwrap(outline.rowView(atRow: ws2RowIndex, makeIfNecessary: false) as? SidebarRowView)
        row3.isEmphasized = true
        row3.layoutSubtreeIfNeeded()
        XCTAssertTrue(row3.isSelected)
        XCTAssertEqual(row3.interiorBackgroundStyle, .normal)
        let row3Disclosure = try XCTUnwrap(row3.subviews.first(where: { $0 is NSButton }) as? NSButton)
        XCTAssertEqual(row3Disclosure.cell?.backgroundStyle, .normal)
    }
}
