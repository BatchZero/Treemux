//
//  TextEditorView.swift
//  Treemux

import AppKit
import CodeEditSourceEditor
import CodeEditTextView
import CodeEditLanguages
import SwiftUI

struct TextEditorView: View {
    let subTabID: UUID
    let path: String
    let content: String
    let encoding: String.Encoding
    let dirty: Bool
    let controller: FileBrowserTabController
    /// Shared only by the two panes in Split mode. Source-only editors leave
    /// this nil and retain their independent scrolling behavior.
    var scrollSync: ScrollSync? = nil
    /// Optional side-channel notified with the raw editor text on every
    /// keystroke, in addition to `controller.updateBuffer`. Lets a host view
    /// (e.g. `DocumentViewerView`'s debounced Split/Render preview) follow
    /// live typing without polling the controller's per-tab buffer on a
    /// timer. `nil` for plain source editing (see `FileViewerPanelView`),
    /// which has no live-follow consumer.
    var onLiveChange: ((String) -> Void)? = nil
    @Environment(WorkspaceStore.self) private var store
    @Environment(ThemeManager.self) private var themeManager

    /// The content to actually show in the editor: `openFile.content` freezes
    /// at the value it had when the tab was opened/last saved (Task 7 stops
    /// publishing on every keystroke), so any unsaved edit lives only in the
    /// controller's per-tab live buffer. Preferring it here is what keeps a
    /// switch-away-and-back round trip from appearing to discard the user's
    /// in-progress edit.
    private var effectiveContent: String {
        controller.liveBuffer(for: subTabID) ?? content
    }

    private var isMarkdown: Bool {
        FileTypeClassifier.language(forPath: path) == .markdown
    }

    var body: some View {
        VStack(spacing: 0) {
            CodeEditorRepresentable(
                path: path,
                content: effectiveContent,
                hunks: controller.diffHunksByPath[path] ?? [],
                bufferID: subTabID,
                wordIndex: controller.wordIndex,
                isCompletionEnabled: { store.settings.enableCodeCompletion },
                editorTheme: TreemuxEditorTheme.cached(
                    theme: themeManager.activeTheme,
                    isMarkdown: isMarkdown
                ),
                stripeColor: TreemuxEditorTheme.cachedStripeColor(for: themeManager.activeTheme),
                completionIconColor: themeManager.textSecondary,
                isMarkdown: isMarkdown,
                scrollSync: scrollSync,
                onChange: {
                    controller.updateBuffer(content: $0, forSubTab: subTabID)
                    onLiveChange?($0)
                }
            )
            statusBar
                .hairline(.top)
        }
    }

    /// Data-layer status strip: file name in the mono meta role, dirty dot
    /// (static, 6pt), encoding on the trailing edge. Painted on the pane
    /// surface with a top hairline instead of a material + `Divider`.
    private var statusBar: some View {
        HStack(spacing: Spacing.p8) {
            Text(URL(fileURLWithPath: path).lastPathComponent)
                .font(DesignFonts.dataMeta)
                .foregroundStyle(themeManager.textPrimary)
            if dirty {
                Circle().fill(themeManager.accentColor).frame(width: 6, height: 6)
            }
            Spacer()
            Text(encodingDisplay)
                .font(DesignFonts.caption)
                .foregroundStyle(themeManager.textSecondary)
        }
        .padding(.horizontal, Spacing.p12)
        .padding(.vertical, Spacing.p4)
        .frame(minHeight: 24)
        .background(themeManager.paneBackground)
    }

    private var encodingDisplay: String {
        switch encoding {
        case .utf8: return "UTF-8"
        case .isoLatin1: return "Latin-1"
        default: return String(localized: "Encoding", bundle: L10n.bundle)
        }
    }
}

/// Bridges the file-browser viewer state to ``CodeEditSourceEditor.SourceEditor``.
///
/// The wrapper owns a local `String` mirror of the controller's buffer so
/// `SourceEditor` can take a `Binding<String>`. Outgoing edits are forwarded
/// to the controller via `onChange`; incoming buffer swaps (e.g. switching
/// sub-tabs, reverting on save) are detected by comparing `path` / `content`
/// against the cached values inside the SwiftUI view's `Coordinator`.
private struct CodeEditorRepresentable: View {
    let path: String
    let content: String
    let hunks: [DiffHunk]
    let bufferID: UUID
    let wordIndex: BufferWordIndex
    let isCompletionEnabled: () -> Bool
    let editorTheme: EditorTheme
    /// Theme `warning` as a concrete sRGB color for the diff-stripe overlay.
    let stripeColor: NSColor
    /// Theme `textSecondary` for the completion popover's per-row icon.
    let completionIconColor: Color
    let scrollSync: ScrollSync?
    let onChange: (String) -> Void

    @State private var text: String
    @State private var editorState: SourceEditorState = .init()
    /// Computed once at init from the buffer size available at that point —
    /// never recomputed on every `body` evaluation. `content.utf8.count` is
    /// O(n) in the buffer length, and `language` used to recompute it on every
    /// render (i.e. on every keystroke), which is the exact per-key overhead
    /// Task 7 removes.
    private let highlightEligible: Bool
    private let usesMarkdownProvider: Bool
    /// Persisted across view updates so we can push fresh hunks into the
    /// existing overlay without forcing CodeEditSourceEditor to rebuild.
    @State private var stripeCoordinator: DiffStripeCoordinator
    /// A stable provider instance prevents SourceEditor from rebuilding its
    /// highlighter on every SwiftUI update.
    @State private var markdownProvider = MarkdownHighlightProvider()
    @State private var scrollSyncCoordinator: ScrollSyncCoordinator?
    /// Owns the `WordCompletionDelegate` and re-indexes the buffer on edits.
    /// Held as `@State` so a single instance survives view updates and
    /// can keep its weak `controller` reference connected.
    @State private var completionCoordinator: WordCompletionCoordinator

    init(
        path: String,
        content: String,
        hunks: [DiffHunk],
        bufferID: UUID,
        wordIndex: BufferWordIndex,
        isCompletionEnabled: @escaping () -> Bool,
        editorTheme: EditorTheme,
        stripeColor: NSColor,
        completionIconColor: Color,
        isMarkdown: Bool,
        scrollSync: ScrollSync?,
        onChange: @escaping (String) -> Void
    ) {
        self.path = path
        self.content = content
        self.hunks = hunks
        self.bufferID = bufferID
        self.wordIndex = wordIndex
        self.isCompletionEnabled = isCompletionEnabled
        self.editorTheme = editorTheme
        self.stripeColor = stripeColor
        self.completionIconColor = completionIconColor
        self.scrollSync = scrollSync
        self.onChange = onChange
        let highlightEligible = EditorHighlightPolicy.shouldHighlight(
            path: path, byteCount: content.utf8.count
        )
        self.highlightEligible = highlightEligible
        self.usesMarkdownProvider = EditorHighlightPolicy.shouldUseMarkdownProvider(
            isMarkdown: isMarkdown,
            highlightEligible: highlightEligible
        )
        self._text = State(initialValue: content)
        let delegate = WordCompletionDelegate(
            wordIndex: wordIndex,
            isEnabled: isCompletionEnabled,
            iconColor: completionIconColor
        )
        self._completionCoordinator = State(
            initialValue: WordCompletionCoordinator(
                bufferID: bufferID,
                wordIndex: wordIndex,
                delegate: delegate
            )
        )
        self._stripeCoordinator = State(
            initialValue: DiffStripeCoordinator(stripeColor: stripeColor)
        )
        self._scrollSyncCoordinator = State(
            initialValue: scrollSync.map { ScrollSyncCoordinator(sync: $0) }
        )
    }

    private var editorCoordinators: [any TextViewCoordinator] {
        var coordinators: [any TextViewCoordinator] = [stripeCoordinator, completionCoordinator]
        if let scrollSyncCoordinator {
            coordinators.append(scrollSyncCoordinator)
        }
        return coordinators
    }

    var body: some View {
        SourceEditor(
            Binding<String>(
                get: { text },
                set: { newValue in
                    text = newValue
                    onChange(newValue)
                }
            ),
            language: language,
            configuration: configuration,
            state: $editorState,
            highlightProviders: usesMarkdownProvider ? [markdownProvider] : nil,
            coordinators: editorCoordinators,
            completionDelegate: completionCoordinator.delegate
        )
        .onChange(of: scrollSync?.renderRevision) { _, _ in
            guard let scrollSync,
                  let command = scrollSync.latestCommand,
                  command.origin == .render,
                  command.location.documentRevision == scrollSync.documentRevision else {
                return
            }
            scrollSyncCoordinator?.apply(command)
        }
        // When the sub-tab swaps the underlying file or content (e.g. activating
        // a different sub-tab, or saving / reloading), refresh the editor's
        // buffer without re-emitting onChange.
        .onChange(of: path) { _, _ in
            if text != content { text = content }
        }
        .onChange(of: content) { _, newValue in
            if text != newValue { text = newValue }
        }
        .onChange(of: hunks) { _, newValue in
            stripeCoordinator.updateHunks(newValue)
        }
        .onChange(of: stripeColor) { _, newValue in
            // Theme switch: repaint the installed overlay in place.
            stripeCoordinator.setStripeColor(newValue)
        }
        .onAppear {
            stripeCoordinator.updateHunks(hunks)
            stripeCoordinator.setStripeColor(stripeColor)
        }
    }

    // MARK: - Language / size guard

    private var language: CodeLanguage {
        // `highlightEligible` was computed once in `init` — see its doc comment.
        guard highlightEligible,
              let lang = FileTypeClassifier.language(forPath: path) else {
            return .default
        }
        switch lang {
        case .swift: return .swift
        case .javascript: return .javascript
        case .typescript: return .typescript
        case .tsx: return .tsx
        case .python: return .python
        case .go: return .go
        case .rust: return .rust
        case .json: return .json
        case .yaml: return .yaml
        case .markdown: return .markdown
        case .html: return .html
        case .css: return .css
        case .bash: return .bash
        }
    }

    // MARK: - Editor configuration

    private var configuration: SourceEditorConfiguration {
        SourceEditorConfiguration(
            appearance: .init(
                theme: editorTheme,
                useThemeBackground: true,
                font: .monospacedSystemFont(ofSize: 13, weight: .regular),
                wrapLines: true,
                tabWidth: 4
            ),
            behavior: .init(),
            layout: .init(),
            peripherals: .init(
                showGutter: true,
                showMinimap: false,
                showFoldingRibbon: false,
                // Non-empty trigger set wires up CodeEditSourceEditor's
                // `SuggestionTriggerCharacterModel`, which fires the
                // completion delegate on every typed letter / digit in
                // addition to the explicit trigger characters listed here.
                codeSuggestionTriggerCharacters: [".", "_"]
            )
        )
    }
}

/// Builds the syntax-highlighting `EditorTheme` from Treemux's in-app theme.
///
/// Why this exists instead of leaning on `NSColor.textBackgroundColor` etc.:
/// CodeEditSourceEditor pushes `theme.background` into layer-backed
/// `NSScrollView`/`NSTextView` `backgroundColor`. macOS converts that NSColor
/// into a CGColor for the layer using whatever `NSAppearance.current` is
/// effective at assignment time, then *caches* it on the layer — so dynamic
/// system colors freeze on first paint and never follow the window's
/// `effectiveAppearance`. By feeding concrete RGB colors derived from the
/// active theme, the editor background tracks the in-app theme
/// directly and re-renders correctly when the user switches themes (the
/// editor's `Equatable` config diff fires because the NSColor values differ).
private enum TreemuxEditorTheme {
    private struct CacheKey: Hashable {
        let themeID: String
        let isMarkdown: Bool
    }

    @MainActor private static var themeCache: [CacheKey: EditorTheme] = [:]
    @MainActor private static var stripeColorCache: [String: NSColor] = [:]

    @MainActor
    static func cached(theme: Theme, isMarkdown: Bool) -> EditorTheme {
        let key = CacheKey(themeID: theme.id, isMarkdown: isMarkdown)
        if let hit = themeCache[key] {
            return hit
        }
        let isDark = theme.appearance == .dark
        let built = isMarkdown
            ? markdown(uiColors: theme.ui, ansi: theme.terminal.ansi, isDark: isDark)
            : from(uiColors: theme.ui, ansi: theme.terminal.ansi, isDark: isDark)
        themeCache[key] = built
        return built
    }

    @MainActor
    static func cachedStripeColor(for theme: Theme) -> NSColor {
        if let hit = stripeColorCache[theme.id] {
            return hit
        }
        let color = NSColor(Color(hex: theme.ui.warning)).editorThemeColor
        stripeColorCache[theme.id] = color
        return color
    }

    /// Builds the editor theme from the active in-app theme.
    ///
    /// Syntax accents come from `CodeHighlightTheme.resolvedHex(ansi:ui:)` —
    /// the same ansi → role table the tree-sitter highlighter reads — so the
    /// terminal, tree-sitter and CodeEdit all agree on one palette. No
    /// `NSColor.system*` is used: those are dynamic catalog colors that freeze
    /// on the editor's layer (see the type comment) and sit at 2.2–4.0:1 on a
    /// light pane.
    ///
    /// - Parameters:
    ///   - ui: Structural colors (`textPrimary`, `pane`, `control`, …).
    ///   - ansi: The theme's 16-entry ANSI palette driving syntax accents.
    ///   - isDark: Whether the resolved skin is dark; flips the selection alpha.
    static func from(uiColors ui: ThemeUIColors, ansi: [String], isDark: Bool) -> EditorTheme {
        let syntax = CodeHighlightTheme.resolvedHex(ansi: ansi, ui: ui)
        // Resolves a highlight role to a concrete sRGB color; unknown roles
        // fall back to `textPrimary`.
        func role(_ name: String) -> NSColor {
            NSColor(Color(hex: syntax[name] ?? ui.textPrimary)).editorThemeColor
        }

        let textPrimary = NSColor(Color(hex: ui.textPrimary)).editorThemeColor
        let textMuted = NSColor(Color(hex: ui.textMuted)).editorThemeColor
        let background = NSColor(Color(hex: ui.pane)).editorThemeColor
        // 3% overlay token; the 8-digit hex carries its own alpha byte.
        let lineHighlight = NSColor(Color(hex: ui.control)).editorThemeColor
        // Active selection: an accent wash over the pane (spec §2.8), built
        // directly in sRGB so the alpha survives the SwiftUI → NSColor bridge.
        // The solid `accentContainer` is ≈1.1:1 on `pane` in the dark skin,
        // which made the selection invisible; 28% / 35% keeps it readable
        // under text in both skins.
        let selection = NSColor.sRGBSelection(fromHex: ui.accent, alpha: isDark ? 0.35 : 0.28)

        return EditorTheme(
            text: .init(color: textPrimary),
            insertionPoint: textPrimary,
            invisibles: .init(color: textMuted),
            background: background,
            lineHighlight: lineHighlight,
            selection: selection,
            keywords: .init(color: role("keyword"), bold: true),
            commands: .init(color: role("keyword")),
            types: .init(color: role("type")),
            attributes: .init(color: role("attribute")),
            variables: .init(color: role("variable")),
            values: .init(color: role("constant")),
            numbers: .init(color: role("number")),
            strings: .init(color: role("string")),
            characters: .init(color: role("string")),
            comments: .init(color: role("comment"), italic: true)
        )
    }

    /// Markdown reuses supported capture slots, with every visible color
    /// derived from the active theme or its existing code-token styling.
    static func markdown(uiColors ui: ThemeUIColors, ansi: [String], isDark: Bool) -> EditorTheme {
        var theme = from(uiColors: ui, ansi: ansi, isDark: isDark)
        let accent = NSColor(Color(hex: ui.accent)).editorThemeColor
        let primary = NSColor(Color(hex: ui.textPrimary)).editorThemeColor
        let secondary = NSColor(Color(hex: ui.textSecondary)).editorThemeColor
        let code = theme.strings.color

        theme.keywords = .init(color: accent, bold: true)
        theme.types = .init(color: primary, bold: true)
        theme.comments = .init(color: primary, italic: true)
        theme.strings = .init(color: code)
        theme.variables = .init(color: accent)
        theme.numbers = .init(color: secondary)
        theme.attributes = .init(color: secondary)
        return theme
    }
}

private extension NSColor {
    /// CodeEditSourceEditor's MinimapView calls `-brightnessComponent` on
    /// theme colors, which throws `NSInvalidArgumentException` for NSColor
    /// catalog (dynamic) values like `.textBackgroundColor`. Resolve to sRGB
    /// before handing the color off so the third-party component sees a
    /// concrete component-bearing color.
    var editorThemeColor: NSColor {
        usingColorSpace(.sRGB) ?? self
    }

    /// Builds a selection-highlight color directly in sRGB from a hex string,
    /// bypassing the SwiftUI `Color(hex:)` → `NSColor(_:)` → `withAlphaComponent`
    /// bridge. That bridge is unreliable across macOS versions: the resulting
    /// NSColor can be tagged with display-P3 or a dynamic catalog space, and
    /// alpha adjustments on it are sometimes silently dropped or muted, which
    /// is what made the existing 30%-alpha selection nearly invisible.
    ///
    /// Only the low 24 bits of the hex are read; any embedded alpha is
    /// ignored so the explicit `alpha:` argument always wins.
    static func sRGBSelection(fromHex hex: String, alpha: CGFloat) -> NSColor {
        let cleaned = hex.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "#", with: "")
        var rgb: UInt64 = 0
        Scanner(string: cleaned).scanHexInt64(&rgb)
        let r = CGFloat((rgb >> 16) & 0xFF) / 255.0
        let g = CGFloat((rgb >> 8)  & 0xFF) / 255.0
        let b = CGFloat( rgb        & 0xFF) / 255.0
        return NSColor(srgbRed: r, green: g, blue: b, alpha: alpha)
    }
}


// MARK: - Git diff stripe overlay

/// Coordinator that installs a thin overlay alongside the gutter to render
/// 2pt-wide stripes for lines covered by a `DiffHunk`. CodeEditSourceEditor
/// 0.15.x doesn't expose a public hook on its `GutterView`, so we piggy-back
/// on `TextViewCoordinator` to grab the controller and inject our own
/// floating subview using only the public `textView`/`scrollView` surface.
private final class DiffStripeCoordinator: TextViewCoordinator {
    private weak var controller: TextViewController?
    private weak var stripeView: DiffStripeView?
    private var hunks: [DiffHunk] = []
    /// Theme `warning`, threaded from the SwiftUI layer because coordinators
    /// have no environment access. Concrete sRGB so it is safe on a layer.
    private var stripeColor: NSColor

    init(stripeColor: NSColor) {
        self.stripeColor = stripeColor
    }

    func prepareCoordinator(controller: TextViewController) {
        self.controller = controller
        installStripeView(into: controller)
    }

    func controllerDidAppear(controller: TextViewController) {
        // Re-install if the view tree was torn down between appearances.
        if stripeView?.window == nil {
            installStripeView(into: controller)
        }
        stripeView?.setHunks(hunks)
        stripeView?.repositionToMatchGutter()
    }

    func destroy() {
        stripeView?.removeFromSuperview()
        stripeView = nil
        controller = nil
    }

    /// Push fresh hunks down to the overlay; safe to call from SwiftUI's
    /// `onChange` callback before the editor has finished loading (it will
    /// pick up the cached value in `controllerDidAppear`).
    func updateHunks(_ newHunks: [DiffHunk]) {
        hunks = newHunks
        stripeView?.setHunks(newHunks)
    }

    /// Repaints the overlay after a theme switch; cached like the hunks so it
    /// also covers the window before the editor has installed its overlay.
    func setStripeColor(_ newColor: NSColor) {
        guard stripeColor != newColor else { return }
        stripeColor = newColor
        stripeView?.setStripeColor(newColor)
    }

    private func installStripeView(into controller: TextViewController) {
        guard let scrollView = controller.scrollView,
              let textView = controller.textView,
              stripeView?.superview !== scrollView else { return }

        let stripe = DiffStripeView(textView: textView, scrollView: scrollView, stripeColor: stripeColor)
        stripe.setHunks(hunks)
        // Add as a floating subview pinned to the horizontal axis so the
        // stripe stays put when the user scrolls horizontally and rides
        // along with the document on vertical scroll (matching the gutter).
        scrollView.addFloatingSubview(stripe, for: .horizontal)
        stripe.repositionToMatchGutter()
        stripeView = stripe
    }
}

/// Thin floating view that lives alongside CodeEditSourceEditor's gutter and
/// paints `warning`-colored stripes for the lines covered by `[DiffHunk]`.
///
/// Y-positioning mirrors the technique used by CodeEditSourceEditor's own
/// `GutterView`: the view is flipped, and its `frame.origin.y` tracks
/// `textView.frame.origin.y - scrollView.contentInsets.top` so that
/// document-y values returned by `textLineForIndex` map directly to local
/// drawing coordinates.
private final class DiffStripeView: NSView {
    private weak var textView: TextView?
    private weak var scrollView: NSScrollView?
    private var hunks: [DiffHunk] = []
    /// Concrete theme color (see `DiffStripeCoordinator.stripeColor`).
    private var stripeColor: NSColor
    private var boundsObserver: NSObjectProtocol?
    private var frameObserver: NSObjectProtocol?

    /// Width of the stripe in points. Sized to be obvious without crowding
    /// the line numbers; matches the visual weight used in similar editors.
    private static let stripeWidth: CGFloat = 2.0

    init(textView: TextView, scrollView: NSScrollView, stripeColor: NSColor) {
        self.textView = textView
        self.scrollView = scrollView
        self.stripeColor = stripeColor
        super.init(frame: .zero)
        wantsLayer = true
        layerContentsRedrawPolicy = .onSetNeedsDisplay
        translatesAutoresizingMaskIntoConstraints = true
        autoresizingMask = []

        // Stay in sync with the document scroll/layout the same way the
        // gutter does — see TextViewController+Lifecycle.swift.
        boundsObserver = NotificationCenter.default.addObserver(
            forName: NSView.boundsDidChangeNotification,
            object: scrollView.contentView,
            queue: .main
        ) { [weak self] _ in
            self?.needsDisplay = true
        }
        frameObserver = NotificationCenter.default.addObserver(
            forName: NSView.frameDidChangeNotification,
            object: textView,
            queue: .main
        ) { [weak self] _ in
            self?.repositionToMatchGutter()
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    deinit {
        if let boundsObserver {
            NotificationCenter.default.removeObserver(boundsObserver)
        }
        if let frameObserver {
            NotificationCenter.default.removeObserver(frameObserver)
        }
    }

    override var isFlipped: Bool { true }

    func setHunks(_ newHunks: [DiffHunk]) {
        guard hunks != newHunks else { return }
        hunks = newHunks
        needsDisplay = true
    }

    func setStripeColor(_ newColor: NSColor) {
        guard stripeColor != newColor else { return }
        stripeColor = newColor
        needsDisplay = true
    }

    /// Aligns the stripe view's frame to the gutter geometry. Width matches
    /// `stripeWidth` (we sit at the very leading edge of the gutter); height
    /// tracks the textView the same way the gutter does.
    func repositionToMatchGutter() {
        guard let textView, let scrollView else { return }
        let topInset = scrollView.contentInsets.top
        let height = textView.frame.height + 10
        // Pin x=0 (leading edge of the scroll view) and width to our stripe.
        // The gutter's leading edge is also at x=0, so we share the same
        // column; floating subviews added later draw above earlier ones, so
        // our stripe ends up in front of the gutter's background fill.
        frame = NSRect(
            x: 0,
            y: textView.frame.origin.y - topInset,
            width: Self.stripeWidth,
            height: height
        )
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        guard !hunks.isEmpty,
              let textView,
              let layoutManager = textView.layoutManager else {
            return
        }
        guard let context = NSGraphicsContext.current?.cgContext else { return }

        // Convert local (gutter-aligned) y to document y. The stripe view's
        // frame.origin.y mirrors gutterView.frame.origin.y, so dirtyRect.minY
        // already lines up with the document's y axis after we account for
        // the contentInsets.top offset baked into our own frame placement.
        // i.e. our local y == textLine.yPos directly.

        // Resolve the visible 1-based line window with 2 layout lookups so
        // huge diffs never query `textLineForIndex` for thousands of offscreen rows.
        let minVisibleLine: Int = (layoutManager.textLineForPosition(max(0, dirtyRect.minY))?.index ?? 0) + 1
        let maxVisibleLine: Int = layoutManager.textLineForPosition(max(0, dirtyRect.maxY)).map { $0.index + 2 } ?? Int.max

        context.saveGState()
        context.setFillColor(stripeColor.cgColor)

        for hunk in hunks {
            if hunk.newLineRange.upperBound < minVisibleLine || hunk.newLineRange.lowerBound > maxVisibleLine {
                continue
            }
            let clampedLower = max(hunk.newLineRange.lowerBound, minVisibleLine)
            let clampedUpper = min(hunk.newLineRange.upperBound, maxVisibleLine)
            guard clampedLower <= clampedUpper else { continue }
            // DiffHunk.newLineRange is 1-based (matching the `+a,b` field of
            // a unified diff hunk header). textLineForIndex is 0-based.
            for lineNumber in clampedLower...clampedUpper {
                let zeroBasedIndex = lineNumber - 1
                guard zeroBasedIndex >= 0,
                      let position = layoutManager.textLineForIndex(zeroBasedIndex) else {
                    continue
                }
                let rect = NSRect(
                    x: 0,
                    y: position.yPos,
                    width: Self.stripeWidth,
                    height: position.height
                )
                guard rect.intersects(dirtyRect) else { continue }
                context.fill(rect)
            }
        }

        context.restoreGState()
    }
}
