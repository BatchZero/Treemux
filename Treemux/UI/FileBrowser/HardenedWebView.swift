import SwiftUI
import WebKit
import os

/// WKWebView subclass that notifies its host once attached to an `NSWindow`
/// and optionally forwards vertical wheel events to its enclosing `ScrollView`.
/// Starting a `WKURLSchemeHandler` or `WKContentRuleList`-guarded load before
/// the view joins a window (e.g. during a tab switch rebuild) can leave macOS
/// WebKit with a blank layer; deferring the initial load until attachment keeps
/// tab switches deterministic.
final class WindowAwareWebView: WKWebView {
    var onAttachedToWindow: (() -> Void)?
    /// When true, vertical scroll-wheel gestures pass through to `nextResponder`
    /// so embedded cards (e.g. Mermaid/KaTeX blocks) never trap scrolling in an
    /// outer SwiftUI `ScrollView`, while horizontal scrolling stays inside.
    var passesVerticalScrollToNextResponder = false

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window != nil {
            onAttachedToWindow?()
        }
    }

    override func scrollWheel(with event: NSEvent) {
        if passesVerticalScrollToNextResponder,
           abs(event.scrollingDeltaY) >= abs(event.scrollingDeltaX) {
            nextResponder?.scrollWheel(with: event)
        } else {
            super.scrollWheel(with: event)
        }
    }
}

/// Process-wide cache and single-flight compiler for egress-blocking
/// `WKContentRuleList`s shared by HTML, SVG, and Markdown block previews.
@MainActor
enum WebContentRuleListCache {
    enum Policy: Hashable {
        case strictStatic
        case workspaceEgress

        var identifier: String {
            switch self {
            case .strictStatic: "treemux-egress-block"
            case .workspaceEgress: "treemux-workspace-egress-block-v2"
            }
        }

        var ruleJSON: String {
            switch self {
            case .strictStatic: HardenedWebContent.egressBlockRuleListJSON
            case .workspaceEgress: HardenedWebContent.workspaceEgressBlockRuleListJSON
            }
        }
    }

    private static var compiled: [Policy: WKContentRuleList] = [:]
    private static var pendingWaiters: [Policy: [(WKContentRuleList?) -> Void]] = [:]

    /// Creates a non-persistent `WKWebViewConfiguration` with explicit JS policy.
    static func makeConfiguration(allowsJavaScript: Bool) -> WKWebViewConfiguration {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        config.defaultWebpagePreferences.allowsContentJavaScript = allowsJavaScript
        return config
    }

    /// Attaches the compiled rule list for `policy` to `webView` (compiling once
    /// per policy process-wide and coalescing concurrent mounts), then invokes `onReady`.
    static func attach(
        policy: Policy,
        to webView: WKWebView,
        onReady: @escaping @MainActor () -> Void
    ) {
        if let cached = compiled[policy] {
            webView.configuration.userContentController.add(cached)
            onReady()
            return
        }

        let waiter: (WKContentRuleList?) -> Void = { [weak webView] list in
            if let list {
                webView?.configuration.userContentController.add(list)
            }
            onReady()
        }

        if pendingWaiters[policy] != nil {
            pendingWaiters[policy]?.append(waiter)
            return
        }
        pendingWaiters[policy] = [waiter]

        WKContentRuleListStore.default().compileContentRuleList(
            forIdentifier: policy.identifier,
            encodedContentRuleList: policy.ruleJSON
        ) { list, error in
            if let error {
                print("treemux.web-rule-list: compile error (\(policy.identifier)): \(error)")
            }
            if let list {
                compiled[policy] = list
            }
            let waiters = pendingWaiters.removeValue(forKey: policy) ?? []
            for callback in waiters {
                callback(list)
            }
        }
    }
}

/// Sandboxed WKWebView for HTML file previews.
///
/// When `filePath`, `workspaceRoot`, and `dataSource` are provided (and the file
/// lives inside the workspace), runs in **workspace-sandbox mode**:
/// - JavaScript enabled inside a non-persistent `WKWebsiteDataStore`
/// - Relative CSS / JS / image / font assets served from `dataSource` via
///   `treemux-preview://workspace/...` (works for both local and SSH workspaces)
/// - All external network egress (`http/https/ws/wss/ftp`) blocked by
///   `WKContentRuleList` + strict CSP
/// - Scroll position preserved across live-edit / external-change reloads
/// - External `http/https/mailto` link clicks open in the system browser
///
/// Without workspace context, falls back to the strictly static zero-JS mode.
struct HardenedWebView: NSViewRepresentable {
    let html: String
    var filePath: String? = nil
    var workspaceRoot: String? = nil
    var dataSource: (any FileBrowserDataSource)? = nil

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> WKWebView {
        let previewURL: URL?
        if let filePath, let workspaceRoot, dataSource != nil {
            previewURL = HardenedWebContent.workspaceURL(forPath: filePath, workspaceRoot: workspaceRoot)
        } else {
            previewURL = nil
        }

        let isWorkspaceMode = previewURL != nil && dataSource != nil && filePath != nil && workspaceRoot != nil
        let config = WebContentRuleListCache.makeConfiguration(allowsJavaScript: isWorkspaceMode)

        if isWorkspaceMode, let filePath, let workspaceRoot, let dataSource, let previewURL {
            let handler = WorkspaceWebSchemeHandler(
                workspaceRoot: workspaceRoot,
                primaryDocumentPath: filePath,
                primaryDocumentHTML: html,
                dataSource: dataSource
            )
            config.setURLSchemeHandler(handler, forURLScheme: HardenedWebContent.workspaceScheme)
            context.coordinator.schemeHandler = handler
            context.coordinator.workspaceURL = previewURL
        }
        context.coordinator.isWorkspaceMode = isWorkspaceMode

        let webView = WindowAwareWebView(frame: .zero, configuration: config)
        webView.navigationDelegate = context.coordinator
        webView.setValue(false, forKey: "drawsBackground")

        let coordinator = context.coordinator
        coordinator.webView = webView
        coordinator.pendingHTML = html
        webView.onAttachedToWindow = { [weak coordinator] in
            coordinator?.loadPendingIfReady(preserveScroll: false)
        }

        WebContentRuleListCache.attach(
            policy: isWorkspaceMode ? .workspaceEgress : .strictStatic,
            to: webView
        ) { [weak coordinator] in
            coordinator?.ruleListReady = true
            coordinator?.loadPendingIfReady(preserveScroll: false)
        }

        return webView
    }

    func updateNSView(_ webView: WKWebView, context: Context) {
        let coordinator = context.coordinator
        coordinator.pendingHTML = html
        if let filePath, let workspaceRoot, coordinator.isWorkspaceMode {
            let normalized = HardenedWebContent.normalizedPath(filePath)
            coordinator.schemeHandler?.primaryDocumentPath = normalized
            coordinator.schemeHandler?.primaryDocumentHTML = html
            coordinator.workspaceURL = HardenedWebContent.workspaceURL(
                forPath: filePath,
                workspaceRoot: workspaceRoot
            )
        }
        coordinator.loadPendingIfReady(preserveScroll: true)
    }

    @MainActor
    final class Coordinator: NSObject, WKNavigationDelegate {
        weak var webView: WKWebView?
        var isWorkspaceMode = false
        var ruleListReady = false
        var hasCompletedInitialLoad = false
        var pendingHTML: String?
        var lastLoadedHTML: String?
        var workspaceURL: URL?
        var schemeHandler: WorkspaceWebSchemeHandler?
        var pendingRestoreScroll: CGPoint?

        func loadPendingIfReady(preserveScroll: Bool) {
            guard ruleListReady,
                  let webView,
                  webView.window != nil,
                  let html = pendingHTML,
                  lastLoadedHTML != html else {
                return
            }
            lastLoadedHTML = html

            if isWorkspaceMode, let url = workspaceURL {
                schemeHandler?.primaryDocumentHTML = html
                let performLoad = {
                    var request = URLRequest(url: url)
                    request.cachePolicy = .reloadIgnoringLocalCacheData
                    webView.load(request)
                }
                if preserveScroll, hasCompletedInitialLoad {
                    webView.evaluateJavaScript("[window.scrollX || 0, window.scrollY || 0]") { [weak self] result, _ in
                        if let pair = result as? [NSNumber], pair.count == 2 {
                            self?.pendingRestoreScroll = CGPoint(
                                x: pair[0].doubleValue,
                                y: pair[1].doubleValue
                            )
                        }
                        performLoad()
                    }
                } else {
                    performLoad()
                }
            } else {
                webView.loadHTMLString(
                    HardenedWebContent.cspWrapped(html),
                    baseURL: URL(string: "about:blank")
                )
            }
        }

        func webView(
            _ webView: WKWebView,
            decidePolicyFor navigationAction: WKNavigationAction,
            decisionHandler: @escaping (WKNavigationActionPolicy) -> Void
        ) {
            let url = navigationAction.request.url
            if isWorkspaceMode {
                // Allow in-workspace navigation (main page, subframes, anchor jumps,
                // or clicking relative links to other HTML pages in the workspace).
                if let scheme = url?.scheme?.lowercased(),
                   scheme == HardenedWebContent.workspaceScheme || scheme == "about" || scheme == "blob" || scheme == "data" {
                    decisionHandler(.allow)
                    return
                }
            } else {
                if navigationAction.navigationType == .other,
                   url?.absoluteString == "about:blank" {
                    decisionHandler(.allow)
                    return
                }
            }

            // External links: route http/https/mailto to the system browser, block the rest.
            if let url,
               RenderedDocumentPolicy.isAllowedLinkScheme(url.scheme) {
                NSWorkspace.shared.open(url)
            }
            decisionHandler(.cancel)
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            hasCompletedInitialLoad = true
            guard let scroll = pendingRestoreScroll else { return }
            pendingRestoreScroll = nil
            if scroll.x > 0 || scroll.y > 0 {
                webView.evaluateJavaScript("window.scrollTo(\(scroll.x), \(scroll.y));", completionHandler: nil)
            }
        }

        func webView(
            _ webView: WKWebView,
            didFailProvisionalNavigation navigation: WKNavigation!,
            withError error: Error
        ) {
            let nsError = error as NSError
            // Ignore intentional cancellations triggered by rapid reloads.
            if nsError.domain == NSURLErrorDomain && nsError.code == NSURLErrorCancelled {
                return
            }
            // Fall back to direct HTML string load if the custom scheme failed unexpectedly.
            if isWorkspaceMode, let html = pendingHTML {
                webView.loadHTMLString(
                    HardenedWebContent.workspaceCspWrapped(html),
                    baseURL: URL(string: "about:blank")
                )
            }
        }

        func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
            // Re-render automatically if macOS reclaimed the background WebContent process.
            lastLoadedHTML = nil
            loadPendingIfReady(preserveScroll: false)
        }
    }
}
