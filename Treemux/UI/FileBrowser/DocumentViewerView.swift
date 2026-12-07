//
//  DocumentViewerView.swift
//  Treemux

import SwiftUI

enum MarkdownDocumentMetrics {
    static func logicalLineCount(in content: String) -> Int {
        var count = 1
        for byte in content.utf8 where byte == 0x0A {
            count += 1
        }
        return count
    }
}

/// Non-observable reference box holding the in-flight debounce task so
/// rescheduling on every keystroke does not invalidate `DocumentViewerView.body`.
private final class DebounceTaskBox {
    var task: Task<Void, Never>?
    deinit { task?.cancel() }
}

struct DebouncedDocumentUpdate: Equatable {
    let content: String
    let markdownLineCount: Int?

    static func plan(
        currentContent: String,
        replacementContent: String,
        kind: RenderKind
    ) -> DebouncedDocumentUpdate? {
        guard currentContent != replacementContent else { return nil }
        return DebouncedDocumentUpdate(
            content: replacementContent,
            markdownLineCount: kind == .markdown
                ? MarkdownDocumentMetrics.logicalLineCount(in: replacementContent)
                : nil
        )
    }
}

/// Source / Split / Render container for renderable documents (Markdown, HTML, SVG).
/// Hosts a segmented mode picker and a debounced live-preview render side.
struct DocumentViewerView: View {
    let subTabID: UUID
    let path: String
    let content: String
    let encoding: String.Encoding
    let dirty: Bool
    let kind: RenderKind
    let controller: FileBrowserTabController

    /// Currently selected display mode. Initialised from the sub-tab's persisted
    /// value (if any), otherwise from RenderedDocumentPolicy's default for the kind.
    @State private var mode: FileViewMode

    /// Copy of `content` that is updated after a 300 ms debounce so the render
    /// side is not re-rendered on every keystroke.
    @State private var debouncedContent: String

    /// Held reference to the in-flight debounce task outside SwiftUI `@State`
    /// change tracking so typing never invalidates `DocumentViewerView.body`.
    @State private var debounceBox = DebounceTaskBox()

    /// Shared only by the Markdown source/render pair while Split mode is
    /// visible. The single-pane modes deliberately receive nil.
    @State var scrollSync: ScrollSync
    @State private var splitFraction: Double = 0.5
    @Environment(ThemeManager.self) private var theme

    init(
        subTabID: UUID,
        path: String,
        content: String,
        encoding: String.Encoding,
        dirty: Bool,
        kind: RenderKind,
        controller: FileBrowserTabController
    ) {
        self.subTabID = subTabID
        self.path = path
        self.content = content
        self.encoding = encoding
        self.dirty = dirty
        self.kind = kind
        self.controller = controller

        // Prefer the persisted mode for this sub-tab; fall back to policy default.
        let persisted = controller.subTabs.first(where: { $0.id == subTabID })?.viewMode
        _mode = State(initialValue: persisted ?? RenderedDocumentPolicy.defaultMode(for: kind))
        _debouncedContent = State(initialValue: content)
        _scrollSync = State(initialValue: ScrollSync(
            lineCount: kind == .markdown
                ? MarkdownDocumentMetrics.logicalLineCount(in: content)
                : 0
        ))
    }

    var body: some View {
        VStack(spacing: 0) {
            modePicker
                .hairline(.bottom)
            viewContent(for: mode)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        // Kick off the debounce timer whenever the outer content binding changes
        // (covers load / save / external reload — anything that republishes
        // `openFile.content`).
        .onChange(of: content) { _, newValue in
            scheduleDebouncedUpdate(to: newValue)
        }
    }

    private func scheduleDebouncedUpdate(to newValue: String) {
        debounceBox.task?.cancel()
        debounceBox.task = Task {
            try? await Task.sleep(nanoseconds: 300_000_000) // 300 ms
            guard !Task.isCancelled else { return }
            await MainActor.run {
                guard let update = DebouncedDocumentUpdate.plan(
                    currentContent: debouncedContent,
                    replacementContent: newValue,
                    kind: kind
                ) else {
                    return
                }
                if let lineCount = update.markdownLineCount {
                    scrollSync.updateDocument(lineCount: lineCount)
                }
                debouncedContent = update.content
            }
        }
    }

    // MARK: - Subviews

    private var modePicker: some View {
        HStack {
            Spacer(minLength: 0)
            TreemuxSegmentedControl(
                options: FileViewMode.allCases,
                selection: $mode,
                compact: true
            ) { option in
                switch option {
                case .source: return "Source"
                case .split: return "Split"
                case .render: return "Render"
                }
            }
            .frame(width: 210)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, Spacing.p12)
        .frame(maxWidth: .infinity)
        .frame(height: Spacing.p32 + Spacing.p4)
        .background(theme.paneBackground)
        .onChange(of: mode) { _, newMode in
            controller.setViewMode(newMode, forSubTab: subTabID)
        }
    }

    @ViewBuilder
    private func viewContent(for mode: FileViewMode) -> some View {
        switch mode {
        case .source:
            sourceEditor()
        case .render:
            renderedSide()
        case .split:
            GeometryReader { geo in
                let total = max(1, geo.size.width - SplitDivider.thickness)
                let clamped = min(max(splitFraction, 0.2), 0.8)
                HStack(spacing: 0) {
                    sourceEditor(scrollSync: kind == .markdown ? scrollSync : nil)
                        .frame(width: total * clamped)
                    SplitDivider(
                        axis: .horizontal,
                        fraction: clamped,
                        availableLength: total,
                        onUpdate: { splitFraction = min(max($0, 0.2), 0.8) }
                    )
                    .background(theme.paneBackground)
                    .overlay(alignment: .leading) { theme.hairlineColor.frame(width: 1) }
                    .overlay(alignment: .trailing) { theme.hairlineColor.frame(width: 1) }
                    .zIndex(1)
                    renderedSide(scrollSync: kind == .markdown ? scrollSync : nil)
                        .frame(maxWidth: .infinity)
                }
            }
        }
    }

    /// The source editor — uses the real TextEditorView init signature.
    ///
    /// Passes `onLiveChange` so the debounced Split/Render preview follows
    /// live typing without a polling timer: every keystroke reschedules the
    /// same 300 ms debounce used for the `content` (load/save/reload) path,
    /// so `debouncedContent` settles to whichever update — typing or an
    /// external reload — landed most recently.
    private func sourceEditor(scrollSync: ScrollSync? = nil) -> some View {
        TextEditorView(
            subTabID: subTabID,
            path: path,
            content: content,
            encoding: encoding,
            dirty: dirty,
            controller: controller,
            scrollSync: scrollSync,
            onLiveChange: { scheduleDebouncedUpdate(to: $0) }
        )
    }

    /// The render side — reads the debounced content to avoid rerendering every keystroke.
    @ViewBuilder
    private func renderedSide(scrollSync: ScrollSync? = nil) -> some View {
        switch kind {
        case .markdown:
            RenderedMarkdownView(
                content: debouncedContent,
                scrollSync: scrollSync,
                documentPath: path,
                workspaceRoot: controller.rootPath,
                dataSource: controller.dataSource,
                onOpenWorkspaceFile: { targetPath in
                    Task { await controller.openInTree(targetPath) }
                }
            )
        case .html:
            HardenedWebView(
                html: debouncedContent,
                filePath: path,
                workspaceRoot: controller.rootPath,
                dataSource: controller.dataSource
            )
        case .svg:
            SVGPreviewView(svg: debouncedContent)
        }
    }
}

extension FileViewMode: Identifiable {
    var id: String { rawValue }
}
