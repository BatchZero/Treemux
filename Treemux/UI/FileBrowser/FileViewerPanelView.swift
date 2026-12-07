//
//  FileViewerPanelView.swift
//  Treemux

import SwiftUI

struct FileViewerPanelView: View {
    @Environment(ThemeManager.self) private var theme
    let controller: FileBrowserTabController

    var body: some View {
        VStack(spacing: 0) {
            if !controller.subTabs.isEmpty {
                FileSubTabBarView(controller: controller)
                    .hairline(.bottom)
            }
            content
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                // GutterView is `addFloatingSubview`-attached to NSScrollView
                // without layer clipping, so without this the line numbers
                // leak above the sub-tab bar into the window toolbar.
                .clipped()
        }
        .background(theme.paneBackground)
    }

    /// Renders every sub-tab's viewer in a ZStack and toggles visibility via
    /// `.opacity` + `.allowsHitTesting`. Keeping inactive editors alive (rather
    /// than tearing them down with `.id(activeSubTabID)`) preserves each
    /// sub-tab's NSTextView, undo stack, cursor, scroll, and find-panel state
    /// independently. CodeEditSourceEditor 0.15.x clears the undo stack inside
    /// `TextView.setTextStorage` on every controller rebuild, so an
    /// "external storage + same undoManager" approach cannot preserve undo
    /// across rebuilds. ZStack avoids the rebuild entirely.
    @ViewBuilder
    private var content: some View {
        if controller.subTabs.isEmpty {
            EmptyViewerState(rootPath: controller.rootPath)
        } else {
            let activeID = controller.activeSubTabID
            let externalBanners = controller.externalChangeBannerByTab
            let rootPath = controller.rootPath
            ZStack {
                ForEach(controller.subTabs) { subTab in
                    let isActive = subTab.id == activeID
                    SubTabViewerSlot(
                        subTab: subTab,
                        isActive: isActive,
                        hasExternalChangeBanner: externalBanners.contains(subTab.id),
                        rootPath: rootPath,
                        controller: controller
                    )
                    .equatable()
                    .opacity(isActive ? 1 : 0)
                    .allowsHitTesting(isActive)
                }
            }
        }
    }
}

/// Equatable wrapper around a single sub-tab's viewer so edits or view-mode
/// switches in the active sub-tab never re-evaluate inactive sub-tabs' editors
/// or WebViews inside the `ZStack`.
private struct SubTabViewerSlot: View, Equatable {
    let subTab: SubTabRuntime
    let isActive: Bool
    let hasExternalChangeBanner: Bool
    let rootPath: String
    let controller: FileBrowserTabController

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.subTab == rhs.subTab
            && lhs.isActive == rhs.isActive
            && lhs.hasExternalChangeBanner == rhs.hasExternalChangeBanner
            && lhs.rootPath == rhs.rootPath
            && lhs.controller === rhs.controller
    }

    var body: some View {
        switch subTab.openFile {
        case .empty:
            EmptyViewerState(rootPath: rootPath)
        case .loadingMeta(let p), .loadingContent(let p):
            LoadingViewerState(path: p)
        case .confirmingLargeFile(let path, let size):
            LargeFileConfirmView(path: path, sizeBytes: size,
                                 onConfirm: { Task { await controller.confirmLargeFileLoad() } },
                                 onCancel: { controller.cancelLargeFileLoad() })
        case .text(let path, let content, let encoding, let dirty):
            VStack(spacing: 0) {
                if hasExternalChangeBanner {
                    TreemuxInlineBanner(
                        severity: .info,
                        message: "This file changed on disk."
                    ) {
                        HStack(spacing: Spacing.p8) {
                            Button(LocalizedStringKey("Reload")) {
                                Task { await controller.reloadSubTabFromDisk(subTab.id) }
                            }
                            .buttonStyle(.treemux(.secondary, size: .compact))

                            Button(LocalizedStringKey("Keep Mine")) {
                                controller.dismissExternalChangeBanner(subTab.id)
                            }
                            .buttonStyle(.treemux(.ghost, size: .compact))
                        }
                    }
                }
                // Route renderable file types (Markdown, HTML, SVG) to DocumentViewerView;
                // fall back to plain TextEditorView for everything else.
                if let kind = RenderedDocumentPolicy.renderKind(forPath: path) {
                    DocumentViewerView(subTabID: subTab.id, path: path, content: content,
                                       encoding: encoding, dirty: dirty, kind: kind,
                                       controller: controller)
                } else {
                    TextEditorView(subTabID: subTab.id, path: path, content: content,
                                   encoding: encoding, dirty: dirty, controller: controller)
                }
            }
        case .image(let path, let img):
            ImagePreviewView(path: path, image: img)
        case .quickLook(let path, let url):
            QuickLookViewerView(path: path, url: url)
        case .binary(let path, let meta):
            BinaryInfoView(path: path, metadata: meta)
        case .error(let path, let msg):
            ErrorViewerState(path: path, message: msg)
        }
    }
}

private struct EmptyViewerState: View {
    let rootPath: String
    @Environment(ThemeManager.self) private var theme
    var body: some View {
        // Empty-state anatomy (spec §5.3): muted 40pt glyph, `emptyTitle`
        // heading, `body` explanation in `textSecondary`.
        VStack(spacing: Spacing.p8) {
            Image(systemName: "doc.text.magnifyingglass")
                .font(DesignFonts.emptyGlyph)
                .foregroundStyle(theme.textMuted)
            Text(LocalizedStringKey("Select a file from the tree"))
                .font(DesignFonts.emptyTitle)
                .foregroundStyle(theme.textPrimary)
            Text(LocalizedStringKey("Choose a file in the sidebar tree to open it here."))
                .font(DesignFonts.body)
                .foregroundStyle(theme.textSecondary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

private struct LoadingViewerState: View {
    let path: String
    var body: some View {
        ProgressView()
            .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

private struct ErrorViewerState: View {
    let path: String
    let message: String
    @Environment(ThemeManager.self) private var theme
    var body: some View {
        VStack(spacing: Spacing.p8) {
            Image(systemName: "exclamationmark.triangle")
                .font(DesignFonts.glyph(24, weight: .regular))
                .foregroundStyle(theme.warningColor)
            Text(message)
                .font(DesignFonts.body)
                .foregroundStyle(theme.textSecondary)
        }
        .padding(Spacing.p16)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
