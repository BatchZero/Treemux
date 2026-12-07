//
//  WorkspaceMarkdownImageProvider.swift
//  Treemux

import AppKit
import MarkdownUI
import SwiftUI

/// Resolves and caches Markdown image assets from either `data:image/*` URIs
/// or relative paths inside the active workspace (both local and remote SSH
/// via `FileBrowserDataSource`). Never makes any external network request.
enum WorkspaceMarkdownImageLoader {
    private static let maxImageBytes = 25 * 1024 * 1024 // 25 MB

    private static let cache: NSCache<NSString, NSImage> = {
        let cache = NSCache<NSString, NSImage>()
        cache.countLimit = 96
        cache.totalCostLimit = 128 * 1024 * 1024
        return cache
    }()

    /// Resolves a Markdown image `url` into a safe workspace file path when it
    /// refers to a relative/local path inside `workspaceRoot`. Returns `nil` for
    /// remote URLs (`http`, `https`, etc.) and any path escaping `workspaceRoot`.
    static func resolveWorkspaceImagePath(
        url: URL?,
        documentPath: String?,
        workspaceRoot: String?
    ) -> String? {
        guard let url, let documentPath, let workspaceRoot else { return nil }
        if let scheme = url.scheme?.lowercased(), !scheme.isEmpty {
            // Explicitly block http/https/ftp/javascript/etc.; only allow bare
            // paths (no scheme) or `file:` pointing inside the workspace.
            guard scheme == "file" else { return nil }
            let rawPath = url.path
            return HardenedWebContent.resolveRelativeWorkspacePath(
                rawPath,
                relativeTo: documentPath,
                workspaceRoot: workspaceRoot
            )
        }
        return HardenedWebContent.resolveRelativeWorkspacePath(
            url.relativeString,
            relativeTo: documentPath,
            workspaceRoot: workspaceRoot
        )
    }

    static func loadImage(
        url: URL?,
        documentPath: String?,
        workspaceRoot: String?,
        dataSource: (any FileBrowserDataSource)?
    ) async -> NSImage? {
        // 1. Inline data:image/* URIs.
        if let decoded = DataURIImage.decode(url) {
            return decoded
        }

        // 2. Relative/workspace image paths (local or remote SSH via dataSource).
        guard let dataSource,
              let resolvedPath = resolveWorkspaceImagePath(
                url: url,
                documentPath: documentPath,
                workspaceRoot: workspaceRoot
              ) else {
            return nil
        }

        let cacheKey = resolvedPath as NSString
        if let cached = cache.object(forKey: cacheKey) {
            return cached
        }

        guard let data = try? await dataSource.readFile(resolvedPath, maxBytes: maxImageBytes) else {
            return nil
        }

        let image: NSImage? = await Task.detached(priority: .userInitiated) {
            if let decoded = DownsampledImageDecoder.decode(data) {
                return NSImage(cgImage: decoded.cgImage, size: decoded.pixelSize)
            }
            // Fallback for formats NSImage can render directly.
            return NSImage(data: data)
        }.value

        if let image {
            cache.setObject(image, forKey: cacheKey, cost: data.count)
        }
        return image
    }

    /// Loads raw SVG text when the referenced workspace image is an `.svg` file.
    static func loadSVGString(
        url: URL?,
        documentPath: String?,
        workspaceRoot: String?,
        dataSource: (any FileBrowserDataSource)?
    ) async -> String? {
        guard let dataSource,
              let resolvedPath = resolveWorkspaceImagePath(
                url: url,
                documentPath: documentPath,
                workspaceRoot: workspaceRoot
              ),
              (resolvedPath as NSString).pathExtension.lowercased() == "svg" else {
            return nil
        }
        guard let data = try? await dataSource.readFile(resolvedPath, maxBytes: 4 * 1024 * 1024) else {
            return nil
        }
        return String(data: data, encoding: .utf8)
    }
}

/// Block-level `ImageProvider` for `RenderedMarkdownView`: renders `data:` images
/// and relative workspace images (including `.svg` via `SVGPreviewView`), while
/// blocking all remote URLs.
struct WorkspaceMarkdownImageProvider: ImageProvider {
    let documentPath: String?
    let workspaceRoot: String?
    let dataSource: (any FileBrowserDataSource)?

    func makeImage(url: URL?) -> some View {
        WorkspaceMarkdownImageView(
            url: url,
            documentPath: documentPath,
            workspaceRoot: workspaceRoot,
            dataSource: dataSource
        )
    }
}

private struct WorkspaceMarkdownImageView: View {
    let url: URL?
    let documentPath: String?
    let workspaceRoot: String?
    let dataSource: (any FileBrowserDataSource)?

    @Environment(ThemeManager.self) private var theme
    @State private var loadedImage: NSImage?
    @State private var loadedSVG: String?
    @State private var didFinishLoad = false

    private var isRemoteURL: Bool {
        guard let scheme = url?.scheme?.lowercased() else { return false }
        return scheme == "http" || scheme == "https"
    }

    var body: some View {
        Group {
            if let loadedImage {
                Image(nsImage: loadedImage)
                    .resizable()
                    .aspectRatio(contentMode: .fit)
                    .clipShape(RoundedRectangle(cornerRadius: Radius.sm, style: .continuous))
            } else if let loadedSVG {
                SVGPreviewView(svg: loadedSVG)
                    .frame(minHeight: 160, maxHeight: 420)
                    .clipShape(RoundedRectangle(cornerRadius: Radius.md, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: Radius.md, style: .continuous)
                            .strokeBorder(theme.hairlineColor, lineWidth: 1)
                    )
            } else if didFinishLoad {
                if isRemoteURL {
                    // Remote images are intentionally suppressed for SSRF/privacy protection.
                    EmptyView()
                } else {
                    EmptyView()
                }
            } else {
                Color.clear.frame(height: 1)
            }
        }
        .task(id: url?.absoluteString ?? "") {
            didFinishLoad = false
            loadedImage = nil
            loadedSVG = nil

            if let dataImg = DataURIImage.decode(url) {
                loadedImage = dataImg
                didFinishLoad = true
                return
            }
            if let svg = await WorkspaceMarkdownImageLoader.loadSVGString(
                url: url,
                documentPath: documentPath,
                workspaceRoot: workspaceRoot,
                dataSource: dataSource
            ) {
                loadedSVG = svg
                didFinishLoad = true
                return
            }
            loadedImage = await WorkspaceMarkdownImageLoader.loadImage(
                url: url,
                documentPath: documentPath,
                workspaceRoot: workspaceRoot,
                dataSource: dataSource
            )
            didFinishLoad = true
        }
    }
}

/// Inline-image provider supporting both `data:` images and workspace-relative
/// images. Returns a 1x1 clear placeholder instead of throwing on blocked URLs
/// so MarkdownUI's inline task group never drops valid sibling images in the
/// same paragraph.
struct WorkspaceMarkdownInlineImageProvider: InlineImageProvider {
    let documentPath: String?
    let workspaceRoot: String?
    let dataSource: (any FileBrowserDataSource)?

    private static let emptyPlaceholder: NSImage = {
        NSImage(size: NSSize(width: 1, height: 1))
    }()

    func image(with url: URL, label: String) async throws -> Image {
        if let nsImage = await WorkspaceMarkdownImageLoader.loadImage(
            url: url,
            documentPath: documentPath,
            workspaceRoot: workspaceRoot,
            dataSource: dataSource
        ) {
            return Image(nsImage: nsImage)
        }
        return Image(nsImage: Self.emptyPlaceholder)
    }
}
