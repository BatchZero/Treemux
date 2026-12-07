//
//  MarkdownWebBlockView.swift
//  Treemux

import AppKit
import SwiftUI
import WebKit

enum MarkdownWebBlockKind: String, Equatable {
    case mermaid
    case math

    var displayLabel: String {
        switch self {
        case .mermaid: return "Mermaid"
        case .math: return "Math"
        }
    }

    var symbolName: String {
        switch self {
        case .mermaid: return "point.3.connected.trianglepath.dotted"
        case .math: return "function"
        }
    }
}

/// Offline, sandboxed block renderer for Mermaid diagrams and LaTeX/KaTeX
/// display math inside `RenderedMarkdownView`.
///
/// Serves bundled `WebPreview/` assets via `treemux-assets://webpreview/...`
/// and blocks all external network egress (`http/https/ws/wss/ftp`).
struct MarkdownWebBlockView: View {
    let kind: MarkdownWebBlockKind
    let source: String

    @Environment(ThemeManager.self) private var theme
    @State private var showSource = false
    @State private var copied = false
    @State private var renderError: String?
    @State private var measuredHeight: CGFloat

    @MainActor private static var heightCache: [String: CGFloat] = [:]

    private static let minHeight: CGFloat = 56
    private static let maxHeight: CGFloat = 1200

    init(kind: MarkdownWebBlockKind, source: String) {
        self.kind = kind
        self.source = source
        let initial = Self.cachedHeight(kind: kind, source: source) ?? (kind == .math ? 72 : 200)
        _measuredHeight = State(initialValue: initial)
    }

    private static func cacheKey(kind: MarkdownWebBlockKind, source: String) -> String {
        "\(kind.rawValue):\(source.hashValue):\(source.utf8.count)"
    }

    @MainActor
    private static func cachedHeight(kind: MarkdownWebBlockKind, source: String) -> CGFloat? {
        heightCache[cacheKey(kind: kind, source: source)]
    }

    @MainActor
    private static func storeHeight(_ height: CGFloat, kind: MarkdownWebBlockKind, source: String) {
        if heightCache.count > 256 {
            heightCache.removeAll(keepingCapacity: true)
        }
        heightCache[cacheKey(kind: kind, source: source)] = height
    }

    var body: some View {
        VStack(spacing: 0) {
            headerBar
                .hairline(.bottom)

            if showSource || renderError != nil {
                sourceFallbackBody
            } else {
                MarkdownBlockWebContainer(
                    kind: kind,
                    source: source,
                    palette: MarkdownWebBlockPalette(theme: theme.activeTheme),
                    onHeightChanged: { height in
                        let clamped = min(max(ceil(height), Self.minHeight), Self.maxHeight)
                        if abs(measuredHeight - clamped) > 1 {
                            measuredHeight = clamped
                        }
                        Self.storeHeight(clamped, kind: kind, source: source)
                    },
                    onError: { message in
                        renderError = message
                    }
                )
                .frame(height: measuredHeight)
            }
        }
        .background(
            theme.raisedColor,
            in: RoundedRectangle(cornerRadius: Radius.md, style: .continuous)
        )
        .overlay(
            RoundedRectangle(cornerRadius: Radius.md, style: .continuous)
                .strokeBorder(theme.hairlineColor, lineWidth: 1)
        )
        .clipShape(RoundedRectangle(cornerRadius: Radius.md, style: .continuous))
        .onChange(of: source) { _, _ in
            renderError = nil
        }
    }

    private var headerBar: some View {
        HStack(spacing: Spacing.p8) {
            HStack(spacing: Spacing.p4) {
                Image(systemName: kind.symbolName)
                    .font(DesignFonts.glyph(11))
                    .foregroundStyle(theme.textSecondary)
                Text(kind.displayLabel)
                    .font(DesignFonts.dataMeta)
                    .foregroundStyle(theme.textSecondary)
            }

            Spacer(minLength: 0)

            Button {
                showSource.toggle()
            } label: {
                Image(systemName: showSource ? "eye" : "chevron.left.forwardslash.chevron.right")
            }
            .buttonStyle(.iconSmall)
            .help(showSource ? LocalizedStringKey("Show Rendered") : LocalizedStringKey("Show Source"))

            Button {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(source, forType: .string)
                copied = true
                Task { @MainActor in
                    try? await Task.sleep(for: .milliseconds(1500))
                    copied = false
                }
            } label: {
                Image(systemName: copied ? "checkmark" : "doc.on.doc")
                    .foregroundStyle(copied ? theme.successColor : theme.textSecondary)
            }
            .buttonStyle(.iconSmall)
            .help(LocalizedStringKey("Copy Code"))
        }
        .padding(.horizontal, Spacing.p12)
        .padding(.vertical, Spacing.p4)
        .background(theme.raisedColor)
    }

    private var sourceFallbackBody: some View {
        VStack(alignment: .leading, spacing: Spacing.p8) {
            if let renderError, !showSource {
                HStack(spacing: Spacing.p4) {
                    Image(systemName: "exclamationmark.triangle")
                        .font(DesignFonts.glyph(11))
                        .foregroundStyle(theme.warningColor)
                    Text(renderError)
                        .font(DesignFonts.caption)
                        .foregroundStyle(theme.textSecondary)
                        .lineLimit(2)
                }
            }
            ScrollView(.horizontal, showsIndicators: false) {
                Text(source)
                    .font(DesignFonts.dataBody)
                    .foregroundStyle(theme.textPrimary)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(Spacing.p12)
    }
}

/// Snapshot of concrete hex tokens handed into the offline WebView renderer.
struct MarkdownWebBlockPalette: Equatable {
    let themeID: String
    let isDark: Bool
    let background: String
    let surface: String
    let textPrimary: String
    let textSecondary: String
    let accent: String
    let border: String

    init(theme: Theme) {
        self.themeID = theme.id
        self.isDark = theme.appearance == .dark
        self.background = theme.ui.raised
        self.surface = theme.ui.pane
        self.textPrimary = theme.ui.textPrimary
        self.textSecondary = theme.ui.textSecondary
        self.accent = theme.ui.accent
        self.border = theme.ui.hairline
    }
}

// MARK: - Bundled offline asset scheme handler

/// Serves files exclusively from `Bundle.main/WebPreview/` under the custom
/// `treemux-assets://webpreview/...` scheme. Never reads outside the app bundle.
@MainActor
final class BundledWebPreviewSchemeHandler: NSObject, WKURLSchemeHandler {
    static let scheme = "treemux-assets"
    static let host = "webpreview"

    /// Resolves the `WebPreview` resource folder from the app bundle.
    static var webPreviewDirectory: URL? {
        Bundle.main.resourceURL?.appendingPathComponent("WebPreview", isDirectory: true)
    }

    func webView(_ webView: WKWebView, start urlSchemeTask: any WKURLSchemeTask) {
        guard let url = urlSchemeTask.request.url,
              url.scheme?.lowercased() == Self.scheme,
              url.host?.lowercased() == Self.host,
              let root = Self.webPreviewDirectory?.standardizedFileURL else {
            urlSchemeTask.didFailWithError(URLError(.fileDoesNotExist))
            return
        }

        let rawPath = url.path
        let trimmed = rawPath.hasPrefix("/") ? String(rawPath.dropFirst()) : rawPath
        let target = root.appendingPathComponent(trimmed).standardizedFileURL
        guard target.path.hasPrefix(root.path + "/") else {
            urlSchemeTask.didFailWithError(URLError(.noPermissionsToReadFile))
            return
        }

        guard let data = try? Data(contentsOf: target) else {
            urlSchemeTask.didFailWithError(URLError(.fileDoesNotExist))
            return
        }

        let mime = HardenedWebContent.mimeType(forPath: target.path)
        let response = HTTPURLResponse(
            url: url,
            statusCode: 200,
            httpVersion: "HTTP/1.1",
            headerFields: [
                "Content-Type": mime,
                "Content-Length": "\(data.count)",
                "Cache-Control": "public, max-age=3600"
            ]
        ) ?? URLResponse(url: url, mimeType: mime, expectedContentLength: data.count, textEncodingName: nil)
        urlSchemeTask.didReceive(response)
        urlSchemeTask.didReceive(data)
        urlSchemeTask.didFinish()
    }

    func webView(_ webView: WKWebView, stop urlSchemeTask: any WKURLSchemeTask) {}
}

// MARK: - Scroll-forwarding WKWebView

/// Passes vertical wheel scrolling through to the enclosing SwiftUI `ScrollView`
/// so scrolling a long Markdown document never stalls over embedded Mermaid or
/// KaTeX cards, while still allowing horizontal scrolling for wide diagrams.
private final class ScrollPassThroughWebView: WKWebView {
    var onAttachedToWindow: (() -> Void)?

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window != nil {
            onAttachedToWindow?()
        }
    }

    override func scrollWheel(with event: NSEvent) {
        if abs(event.scrollingDeltaY) >= abs(event.scrollingDeltaX) {
            nextResponder?.scrollWheel(with: event)
        } else {
            super.scrollWheel(with: event)
        }
    }
}

// MARK: - NSViewRepresentable bridge

private struct MarkdownBlockWebContainer: NSViewRepresentable {
    let kind: MarkdownWebBlockKind
    let source: String
    let palette: MarkdownWebBlockPalette
    let onHeightChanged: (CGFloat) -> Void
    let onError: (String) -> Void

    @MainActor private static var cachedRuleList: WKContentRuleList?

    func makeCoordinator() -> Coordinator {
        Coordinator(onHeightChanged: onHeightChanged, onError: onError)
    }

    func makeNSView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        config.defaultWebpagePreferences.allowsContentJavaScript = true
        config.setURLSchemeHandler(
            BundledWebPreviewSchemeHandler(),
            forURLScheme: BundledWebPreviewSchemeHandler.scheme
        )

        let bridge = WeakScriptMessageProxy(target: context.coordinator)
        config.userContentController.add(bridge, name: Coordinator.messageHandlerName)
        context.coordinator.controller = config.userContentController

        let webView = ScrollPassThroughWebView(frame: .zero, configuration: config)
        webView.navigationDelegate = context.coordinator
        webView.setValue(false, forKey: "drawsBackground")

        let coordinator = context.coordinator
        coordinator.webView = webView
        coordinator.pendingRender = (renderKey, buildHTML())
        webView.onAttachedToWindow = { [weak coordinator] in
            coordinator?.loadPendingIfReady()
        }

        if let cached = Self.cachedRuleList {
            config.userContentController.add(cached)
            coordinator.ruleListReady = true
            coordinator.loadPendingIfReady()
            return webView
        }

        WKContentRuleListStore.default().compileContentRuleList(
            forIdentifier: "treemux-block-egress-block-v2",
            encodedContentRuleList: HardenedWebContent.workspaceEgressBlockRuleListJSON
        ) { [weak webView, weak coordinator] list, _ in
            if let list {
                Self.cachedRuleList = list
                webView?.configuration.userContentController.add(list)
            }
            coordinator?.ruleListReady = true
            coordinator?.loadPendingIfReady()
        }

        return webView
    }

    func updateNSView(_ webView: WKWebView, context: Context) {
        context.coordinator.onHeightChanged = onHeightChanged
        context.coordinator.onError = onError
        let key = renderKey
        if context.coordinator.lastLoadedKey != key {
            context.coordinator.pendingRender = (key, buildHTML())
            context.coordinator.loadPendingIfReady()
        }
    }

    static func dismantleNSView(_ nsView: WKWebView, coordinator: Coordinator) {
        coordinator.controller?.removeScriptMessageHandler(forName: Coordinator.messageHandlerName)
    }

    private var renderKey: String {
        "\(kind.rawValue):\(palette.themeID):\(source)"
    }

    private func buildHTML() -> String {
        let base = "\(BundledWebPreviewSchemeHandler.scheme)://\(BundledWebPreviewSchemeHandler.host)"
        let encodedSource = Self.jsStringLiteral(source)
        let csp = "default-src 'none'; script-src \(BundledWebPreviewSchemeHandler.scheme): 'unsafe-inline'; style-src \(BundledWebPreviewSchemeHandler.scheme): 'unsafe-inline'; font-src \(BundledWebPreviewSchemeHandler.scheme): data:; img-src data: blob:;"

        switch kind {
        case .math:
            return """
            <!doctype html>
            <html>
            <head>
            <meta charset="utf-8">
            <meta http-equiv="Content-Security-Policy" content="\(csp)">
            <link rel="stylesheet" href="\(base)/katex.min.css">
            <style>
            html, body { margin: 0; padding: 0; background: transparent; color: \(palette.textPrimary); overflow-y: hidden; overflow-x: auto; }
            #stage { padding: 14px 16px; display: flex; justify-content: center; align-items: center; min-height: 36px; box-sizing: border-box; }
            .katex-display { margin: 0 !important; }
            .katex { font-size: 1.08em; color: \(palette.textPrimary); }
            </style>
            <script src="\(base)/katex.min.js"></script>
            </head>
            <body>
            <div id="stage"></div>
            <script>
            (function() {
                var src = \(encodedSource);
                var el = document.getElementById('stage');
                function report(height, error) {
                    if (window.webkit && window.webkit.messageHandlers && window.webkit.messageHandlers.\(Coordinator.messageHandlerName)) {
                        window.webkit.messageHandlers.\(Coordinator.messageHandlerName).postMessage({ height: height, error: error || null });
                    }
                }
                if (typeof katex === 'undefined') {
                    report(64, 'KaTeX offline bundle unavailable');
                    return;
                }
                try {
                    katex.render(src, el, { displayMode: true, throwOnError: false, strict: false, trust: false });
                    requestAnimationFrame(function() {
                        var h = Math.ceil(el.getBoundingClientRect().height);
                        report(Math.max(48, h), null);
                    });
                } catch (e) {
                    report(64, String(e && e.message ? e.message : e));
                }
            })();
            </script>
            </body>
            </html>
            """

        case .mermaid:
            let darkFlag = palette.isDark ? "true" : "false"
            return """
            <!doctype html>
            <html>
            <head>
            <meta charset="utf-8">
            <meta http-equiv="Content-Security-Policy" content="\(csp)">
            <style>
            html, body { margin: 0; padding: 0; background: transparent; color: \(palette.textPrimary); font-family: -apple-system, BlinkMacSystemFont, sans-serif; overflow-y: hidden; overflow-x: auto; }
            #stage { padding: 14px 16px; display: flex; justify-content: center; align-items: flex-start; box-sizing: border-box; }
            #stage svg { max-width: 100%; height: auto; display: block; }
            </style>
            <script src="\(base)/mermaid.min.js"></script>
            </head>
            <body>
            <div id="stage"></div>
            <script>
            (async function() {
                var src = \(encodedSource);
                var el = document.getElementById('stage');
                function report(height, error) {
                    if (window.webkit && window.webkit.messageHandlers && window.webkit.messageHandlers.\(Coordinator.messageHandlerName)) {
                        window.webkit.messageHandlers.\(Coordinator.messageHandlerName).postMessage({ height: height, error: error || null });
                    }
                }
                if (typeof mermaid === 'undefined') {
                    report(80, 'Mermaid offline bundle unavailable');
                    return;
                }
                try {
                    mermaid.initialize({
                        startOnLoad: false,
                        securityLevel: 'strict',
                        theme: 'base',
                        darkMode: \(darkFlag),
                        fontFamily: '-apple-system, BlinkMacSystemFont, sans-serif',
                        themeVariables: {
                            background: '\(palette.background)',
                            primaryColor: '\(palette.surface)',
                            primaryTextColor: '\(palette.textPrimary)',
                            primaryBorderColor: '\(palette.accent)',
                            lineColor: '\(palette.textSecondary)',
                            secondaryColor: '\(palette.background)',
                            tertiaryColor: '\(palette.surface)',
                            textColor: '\(palette.textPrimary)',
                            mainBkg: '\(palette.surface)',
                            nodeBorder: '\(palette.border)',
                            clusterBkg: '\(palette.background)',
                            clusterBorder: '\(palette.border)',
                            edgeLabelBackground: '\(palette.background)'
                        }
                    });
                    var rendered = await mermaid.render('mmd_' + Math.floor(Math.random() * 1e9), src);
                    el.innerHTML = rendered.svg;
                    requestAnimationFrame(function() {
                        var rect = el.getBoundingClientRect();
                        report(Math.max(64, Math.ceil(rect.height)), null);
                    });
                } catch (e) {
                    report(80, String(e && e.message ? e.message : e));
                }
            })();
            </script>
            </body>
            </html>
            """
        }
    }

    private static func jsStringLiteral(_ value: String) -> String {
        if let data = try? JSONSerialization.data(withJSONObject: [value], options: []),
           let arrayStr = String(data: data, encoding: .utf8),
           arrayStr.count >= 2 {
            // Strip `[` and `]` around the JSON-encoded single-element array.
            let inner = String(arrayStr.dropFirst().dropLast())
            // Escape `</` to prevent premature `</script>` termination.
            return inner.replacingOccurrences(of: "</", with: "<\\/")
        }
        return "\"\""
    }

    @MainActor
    final class Coordinator: NSObject, WKNavigationDelegate, WKScriptMessageHandler {
        static let messageHandlerName = "treemuxBlock"

        weak var webView: WKWebView?
        var onHeightChanged: (CGFloat) -> Void
        var onError: (String) -> Void
        var ruleListReady = false
        var lastLoadedKey: String?
        var pendingRender: (key: String, html: String)?
        weak var controller: WKUserContentController?

        init(onHeightChanged: @escaping (CGFloat) -> Void, onError: @escaping (String) -> Void) {
            self.onHeightChanged = onHeightChanged
            self.onError = onError
        }

        func loadPendingIfReady() {
            guard ruleListReady,
                  let webView,
                  webView.window != nil,
                  let pending = pendingRender,
                  lastLoadedKey != pending.key else {
                return
            }
            lastLoadedKey = pending.key
            webView.loadHTMLString(
                pending.html,
                baseURL: URL(string: "\(BundledWebPreviewSchemeHandler.scheme)://\(BundledWebPreviewSchemeHandler.host)/")
            )
        }

        func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
            lastLoadedKey = nil
            loadPendingIfReady()
        }

        func userContentController(
            _ userContentController: WKUserContentController,
            didReceive message: WKScriptMessage
        ) {
            guard message.name == Self.messageHandlerName,
                  let dict = message.body as? [String: Any] else { return }
            if let error = dict["error"] as? String, !error.isEmpty {
                onError(error)
                return
            }
            if let height = dict["height"] as? NSNumber {
                onHeightChanged(CGFloat(height.doubleValue))
            }
        }

        func webView(
            _ webView: WKWebView,
            decidePolicyFor navigationAction: WKNavigationAction,
            decisionHandler: @escaping (WKNavigationActionPolicy) -> Void
        ) {
            if navigationAction.navigationType == .other,
               let scheme = navigationAction.request.url?.scheme?.lowercased(),
               scheme == BundledWebPreviewSchemeHandler.scheme || scheme == "about" {
                decisionHandler(.allow)
                return
            }
            decisionHandler(.cancel)
        }
    }
}

/// Breaks the strong retain cycle between `WKUserContentController` and Coordinator.
private final class WeakScriptMessageProxy: NSObject, WKScriptMessageHandler {
    private weak var target: (any WKScriptMessageHandler)?

    init(target: any WKScriptMessageHandler) {
        self.target = target
    }

    func userContentController(
        _ userContentController: WKUserContentController,
        didReceive message: WKScriptMessage
    ) {
        target?.userContentController(userContentController, didReceive: message)
    }
}
