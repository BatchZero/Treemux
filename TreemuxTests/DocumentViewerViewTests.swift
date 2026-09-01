//
//  DocumentViewerViewTests.swift
//  TreemuxTests

import XCTest
@testable import Treemux

@MainActor
final class DocumentViewerViewTests: XCTestCase {
    func testMarkdownLogicalLineCountIncludesEmptyDocumentAndTrailingEmptyLines() {
        let cases: [(content: String, expected: Int)] = [
            ("", 1),
            ("alpha", 1),
            ("alpha\n", 2),
            ("alpha\n\n", 3),
            ("\n", 2),
            ("\n\n", 3),
        ]

        for testCase in cases {
            XCTAssertEqual(
                MarkdownDocumentMetrics.logicalLineCount(in: testCase.content),
                testCase.expected,
                "unexpected logical line count for \(String(reflecting: testCase.content))"
            )
        }
    }

    func testDebouncedUpdatePlanRejectsEqualContentAndCountsTrailingNewlineReplacement() throws {
        XCTAssertNil(DebouncedDocumentUpdate.plan(
            currentContent: "alpha\n",
            replacementContent: "alpha\n",
            kind: .markdown
        ))

        let update = try XCTUnwrap(DebouncedDocumentUpdate.plan(
            currentContent: "alpha\n",
            replacementContent: "alpha\n\n",
            kind: .markdown
        ))

        XCTAssertEqual(update.content, "alpha\n\n")
        XCTAssertEqual(update.markdownLineCount, 3)
    }

    func testMarkdownViewerInitializesSharedSyncWithInitialLogicalLineCount() {
        let (record, controller) = makeController(path: "/r/readme.md")

        let view = DocumentViewerView(
            subTabID: record.id,
            path: record.path,
            content: "heading\n\n",
            encoding: .utf8,
            dirty: false,
            kind: .markdown,
            controller: controller
        )

        XCTAssertEqual(view.scrollSync.lineCount, 3)
        XCTAssertEqual(view.scrollSync.documentRevision, 0)
    }

    func testHTMLViewerDoesNotInitializeMarkdownSemanticLineState() {
        let (record, controller) = makeController(path: "/r/page.html")

        let view = DocumentViewerView(
            subTabID: record.id,
            path: record.path,
            content: "<p>one</p>\n<p>two</p>",
            encoding: .utf8,
            dirty: false,
            kind: .html,
            controller: controller
        )

        XCTAssertEqual(view.scrollSync.lineCount, 0)
    }

    // MARK: - Controller hook

    func test_setViewModeUpdatesSubTabRecord() {
        // Arrange: seed a pinned sub-tab and build a controller (mirrors FileBrowserTabSnapshotViewModeTests pattern).
        let record = FileSubTabRecord(id: UUID(), path: "/r/readme.md", isPinned: true, viewMode: nil)
        let initial = FileBrowserTabState(
            rootPath: "/r",
            rootKind: .project,
            subTabs: [record],
            activeSubTabID: record.id
        )
        let mock = MockFileBrowserDataSource()
        mock.directoryListings["/r"] = []
        let controller = FileBrowserTabController(initial: initial, dataSource: mock)

        let id = controller.subTabs.first!.id
        XCTAssertNil(controller.subTabs.first?.viewMode, "initial viewMode should be nil")

        // Act
        controller.setViewMode(.render, forSubTab: id)

        // Assert
        XCTAssertEqual(
            controller.subTabs.first(where: { $0.id == id })?.viewMode,
            .render,
            "setViewMode should update the matching sub-tab's viewMode to .render"
        )
    }

    func test_setViewModeUnknownIDIsNoOp() {
        // Arrange
        let record = FileSubTabRecord(id: UUID(), path: "/r/file.md", isPinned: true, viewMode: nil)
        let initial = FileBrowserTabState(
            rootPath: "/r",
            rootKind: .project,
            subTabs: [record],
            activeSubTabID: record.id
        )
        let mock = MockFileBrowserDataSource()
        mock.directoryListings["/r"] = []
        let controller = FileBrowserTabController(initial: initial, dataSource: mock)

        // Act: use a random unknown UUID
        controller.setViewMode(.split, forSubTab: UUID())

        // Assert: existing sub-tab untouched
        XCTAssertNil(controller.subTabs.first?.viewMode, "unknown id should leave existing sub-tabs unchanged")
    }

    func test_setViewModePersistedViaSnapshot() {
        // Verifies that setting view mode on a pinned tab survives a snapshot round-trip.
        let record = FileSubTabRecord(id: UUID(), path: "/r/page.html", isPinned: true, viewMode: nil)
        let initial = FileBrowserTabState(
            rootPath: "/r",
            rootKind: .project,
            subTabs: [record],
            activeSubTabID: record.id
        )
        let mock = MockFileBrowserDataSource()
        mock.directoryListings["/r"] = []
        let controller = FileBrowserTabController(initial: initial, dataSource: mock)

        controller.setViewMode(.source, forSubTab: record.id)
        let snap = controller.snapshot()

        XCTAssertEqual(snap.subTabs.first?.viewMode, .source,
                       "viewMode set via setViewMode must survive snapshot() for pinned tabs")
    }

    func test_setViewModeFiresPersistenceCallback() {
        // Verifies that setViewMode triggers onPersistableStateChanged so the persistence
        // layer is notified without needing an explicit snapshot() call.
        let record = FileSubTabRecord(id: UUID(), path: "/r/readme.md", isPinned: true, viewMode: nil)
        let initial = FileBrowserTabState(
            rootPath: "/r",
            rootKind: .project,
            subTabs: [record],
            activeSubTabID: record.id
        )
        let mock = MockFileBrowserDataSource()
        mock.directoryListings["/r"] = []
        let controller = FileBrowserTabController(initial: initial, dataSource: mock)

        // Wire persistence callback.
        var callbackCount = 0
        controller.onPersistableStateChanged = { callbackCount += 1 }

        // Act: known id — callback must fire.
        controller.setViewMode(.render, forSubTab: record.id)
        XCTAssertEqual(callbackCount, 1,
                       "setViewMode with a known id must fire onPersistableStateChanged exactly once")

        // Act: unknown id — callback must NOT fire again.
        controller.setViewMode(.source, forSubTab: UUID())
        XCTAssertEqual(callbackCount, 1,
                       "setViewMode with an unknown id must not fire onPersistableStateChanged")
    }

    private func makeController(path: String) -> (FileSubTabRecord, FileBrowserTabController) {
        let record = FileSubTabRecord(id: UUID(), path: path, isPinned: true, viewMode: .split)
        let initial = FileBrowserTabState(
            rootPath: "/r",
            rootKind: .project,
            subTabs: [record],
            activeSubTabID: record.id
        )
        let mock = MockFileBrowserDataSource()
        mock.directoryListings["/r"] = []
        return (record, FileBrowserTabController(initial: initial, dataSource: mock))
    }
}
