//
//  FileExternalChangeAutoRefreshTests.swift
//  TreemuxTests

import Foundation
import XCTest
@testable import Treemux

@MainActor
final class FileExternalChangeAutoRefreshTests: XCTestCase {
    private var tempDir: URL!

    override func setUpWithError() throws {
        tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("treemux-external-refresh-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        if let tempDir {
            try? FileManager.default.removeItem(at: tempDir)
        }
    }

    func test_cleanBufferSilentlyReloadsOnExternalChange() async throws {
        let fileURL = tempDir.appendingPathComponent("demo.md")
        try "v1".write(to: fileURL, atomically: true, encoding: .utf8)

        let controller = FileBrowserTabController(
            initial: FileBrowserTabState(rootPath: tempDir.path, rootKind: .project),
            dataSource: LocalFileBrowserDataSource()
        )
        await controller.openInTree(fileURL.path)
        guard case .text(_, let initial, _, false) = controller.openFile else {
            return XCTFail("Expected clean text state")
        }
        XCTAssertEqual(initial, "v1")

        // Simulate an external edit (different length guarantees distinct fingerprint).
        try "v2 updated by agent".write(to: fileURL, atomically: true, encoding: .utf8)
        await controller.checkActiveFileExternalChange()

        guard case .text(_, let reloaded, _, false) = controller.openFile else {
            return XCTFail("Expected clean reloaded text state")
        }
        XCTAssertEqual(reloaded, "v2 updated by agent")
        XCTAssertTrue(controller.externalChangeBannerByTab.isEmpty)
    }

    func test_dirtyBufferSurfacesBannerWithoutOverwritingUserEdits() async throws {
        let fileURL = tempDir.appendingPathComponent("notes.txt")
        try "original".write(to: fileURL, atomically: true, encoding: .utf8)

        let controller = FileBrowserTabController(
            initial: FileBrowserTabState(rootPath: tempDir.path, rootKind: .project),
            dataSource: LocalFileBrowserDataSource()
        )
        await controller.openInTree(fileURL.path)
        let tabID = try XCTUnwrap(controller.activeSubTabID)

        controller.updateBuffer(content: "my unsaved draft", forSubTab: tabID)
        XCTAssertTrue(controller.isDirty)

        // External write arrives while buffer is dirty.
        try "external agent rewrite with longer text".write(to: fileURL, atomically: true, encoding: .utf8)
        await controller.checkActiveFileExternalChange()

        XCTAssertTrue(controller.externalChangeBannerByTab.contains(tabID))
        XCTAssertEqual(controller.liveBuffer(for: tabID), "my unsaved draft")

        // Dismiss keeps user draft and hides banner.
        controller.dismissExternalChangeBanner(tabID)
        XCTAssertFalse(controller.externalChangeBannerByTab.contains(tabID))
        XCTAssertEqual(controller.liveBuffer(for: tabID), "my unsaved draft")

        // Explicit reload replaces buffer with disk contents and clears dirty flag.
        await controller.reloadSubTabFromDisk(tabID)
        XCTAssertNil(controller.liveBuffer(for: tabID))
        guard case .text(_, let content, _, false) = controller.openFile else {
            return XCTFail("Expected clean reloaded state")
        }
        XCTAssertEqual(content, "external agent rewrite with longer text")
    }

    func test_ownSaveDoesNotTriggerExternalChangeBanner() async throws {
        let fileURL = tempDir.appendingPathComponent("own.swift")
        try "let a = 1".write(to: fileURL, atomically: true, encoding: .utf8)

        let controller = FileBrowserTabController(
            initial: FileBrowserTabState(rootPath: tempDir.path, rootKind: .project),
            dataSource: LocalFileBrowserDataSource()
        )
        await controller.openInTree(fileURL.path)
        let tabID = try XCTUnwrap(controller.activeSubTabID)

        controller.updateBuffer(content: "let a = 42 // saved", forSubTab: tabID)
        try await controller.saveCurrentFile()
        await controller.checkActiveFileExternalChange()

        XCTAssertFalse(controller.isDirty)
        XCTAssertTrue(controller.externalChangeBannerByTab.isEmpty)
    }
}
