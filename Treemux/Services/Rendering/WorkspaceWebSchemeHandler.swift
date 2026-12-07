//
//  WorkspaceWebSchemeHandler.swift
//  Treemux

import Foundation
import WebKit

/// Serves `treemux-preview://workspace/<relative-path>` requests out of a
/// `FileBrowserDataSource` (supporting both local and remote SSH/SFTP workspaces)
/// while strictly confining reads inside `workspaceRoot`.
///
/// The active HTML document itself is served from the in-memory `documentHTML`
/// buffer so live edits in Split/Render modes reflect immediately without
/// requiring a save to disk.
@MainActor
final class WorkspaceWebSchemeHandler: NSObject, WKURLSchemeHandler {
    private static let maxAssetBytes = 25 * 1024 * 1024 // 25 MB

    let workspaceRoot: String
    private let dataSource: any FileBrowserDataSource

    /// Normalized absolute path of the primary HTML file currently previewed.
    var primaryDocumentPath: String
    /// Latest live (possibly unsaved) HTML string for `primaryDocumentPath`.
    var primaryDocumentHTML: String

    /// Active tasks tracked by object identity so `stop` prevents late replies
    /// (WebKit throws an NSInternalInconsistencyException if a stopped task is touched).
    private var activeTasks: [ObjectIdentifier: Task<Void, Never>] = [:]

    init(
        workspaceRoot: String,
        primaryDocumentPath: String,
        primaryDocumentHTML: String,
        dataSource: any FileBrowserDataSource
    ) {
        self.workspaceRoot = workspaceRoot
        self.primaryDocumentPath = HardenedWebContent.normalizedPath(primaryDocumentPath)
        self.primaryDocumentHTML = primaryDocumentHTML
        self.dataSource = dataSource
    }

    func webView(_ webView: WKWebView, start urlSchemeTask: any WKURLSchemeTask) {
        guard let url = urlSchemeTask.request.url else {
            urlSchemeTask.didFailWithError(URLError(.badURL))
            return
        }
        guard let resolvedPath = HardenedWebContent.resolvedWorkspacePath(
            for: url,
            workspaceRoot: workspaceRoot
        ) else {
            urlSchemeTask.didFailWithError(URLError(.noPermissionsToReadFile))
            return
        }

        // Serve the active HTML file straight from memory so unsaved live edits render.
        if resolvedPath == primaryDocumentPath {
            let wrapped = HardenedWebContent.workspaceCspWrapped(primaryDocumentHTML)
            let data = Data(wrapped.utf8)
            reply(to: urlSchemeTask, url: url, data: data, mimeType: "text/html; charset=utf-8")
            return
        }

        let taskID = ObjectIdentifier(urlSchemeTask)
        let ds = dataSource
        let task = Task { @MainActor [weak self] in
            defer { self?.activeTasks.removeValue(forKey: taskID) }
            do {
                let rawData = try await ds.readFile(resolvedPath, maxBytes: Self.maxAssetBytes)
                guard !Task.isCancelled, self?.activeTasks[taskID] != nil else { return }
                let mime = HardenedWebContent.mimeType(forPath: resolvedPath)
                let finalData: Data
                if mime.hasPrefix("text/html"), let text = String(data: rawData, encoding: .utf8) {
                    finalData = Data(HardenedWebContent.workspaceCspWrapped(text).utf8)
                } else {
                    finalData = rawData
                }
                self?.reply(to: urlSchemeTask, url: url, data: finalData, mimeType: mime)
            } catch {
                guard !Task.isCancelled, self?.activeTasks[taskID] != nil else { return }
                urlSchemeTask.didFailWithError(error)
            }
        }
        activeTasks[taskID] = task
    }

    func webView(_ webView: WKWebView, stop urlSchemeTask: any WKURLSchemeTask) {
        let taskID = ObjectIdentifier(urlSchemeTask)
        activeTasks.removeValue(forKey: taskID)?.cancel()
    }

    private func reply(
        to task: any WKURLSchemeTask,
        url: URL,
        data: Data,
        mimeType: String
    ) {
        let response = HTTPURLResponse(
            url: url,
            statusCode: 200,
            httpVersion: "HTTP/1.1",
            headerFields: [
                "Content-Type": mimeType,
                "Content-Length": "\(data.count)",
                "Cache-Control": "no-store"
            ]
        ) ?? URLResponse(
            url: url,
            mimeType: mimeType,
            expectedContentLength: data.count,
            textEncodingName: mimeType.contains("utf-8") ? "utf-8" : nil
        )
        task.didReceive(response)
        task.didReceive(data)
        task.didFinish()
    }
}
