//
//  WorkspaceMarkdownImageLoaderTests.swift
//  TreemuxTests

import Foundation
import XCTest
@testable import Treemux

final class WorkspaceMarkdownImageLoaderTests: XCTestCase {
    // 1x1 transparent PNG.
    private let pngBase64 =
        "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNkYPhfDwAChwGA60e6kgAAAABJRU5ErkJggg=="

    private var tempDir: URL!

    override func setUpWithError() throws {
        tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("treemux-md-img-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        if let tempDir {
            try? FileManager.default.removeItem(at: tempDir)
        }
    }

    func test_loadsRelativeWorkspaceImage() async throws {
        let docsDir = tempDir.appendingPathComponent("docs", isDirectory: true)
        let imgDir = docsDir.appendingPathComponent("assets", isDirectory: true)
        try FileManager.default.createDirectory(at: imgDir, withIntermediateDirectories: true)

        let pngData = try XCTUnwrap(Data(base64Encoded: pngBase64))
        let imgURL = imgDir.appendingPathComponent("pixel.png")
        try pngData.write(to: imgURL)

        let docPath = docsDir.appendingPathComponent("README.md").path
        let loaded = await WorkspaceMarkdownImageLoader.loadImage(
            url: URL(string: "./assets/pixel.png"),
            documentPath: docPath,
            workspaceRoot: tempDir.path,
            dataSource: LocalFileBrowserDataSource()
        )
        XCTAssertNotNil(loaded)
    }

    func test_blocksRemoteHTTPAndHTTPSImages() async {
        let docPath = tempDir.appendingPathComponent("README.md").path
        let ds = LocalFileBrowserDataSource()

        let httpsResult = await WorkspaceMarkdownImageLoader.loadImage(
            url: URL(string: "https://example.com/tracker.png"),
            documentPath: docPath,
            workspaceRoot: tempDir.path,
            dataSource: ds
        )
        XCTAssertNil(httpsResult)

        let httpResult = await WorkspaceMarkdownImageLoader.loadImage(
            url: URL(string: "http://example.com/tracker.png"),
            documentPath: docPath,
            workspaceRoot: tempDir.path,
            dataSource: ds
        )
        XCTAssertNil(httpResult)
    }

    func test_blocksPathTraversalOutsideWorkspace() {
        let docPath = tempDir.appendingPathComponent("docs/README.md").path
        let resolved = WorkspaceMarkdownImageLoader.resolveWorkspaceImagePath(
            url: URL(string: "../../../etc/passwd"),
            documentPath: docPath,
            workspaceRoot: tempDir.path
        )
        XCTAssertNil(resolved)
    }
}
