//
//  SVGPreviewView.swift
//  Treemux

import SwiftUI
import WebKit

/// Renders an SVG document inside a strictly static, zero-JS WKWebView with a
/// subtle transparency checkerboard and zoom controls.
struct SVGPreviewView: View {
    @Environment(ThemeManager.self) private var theme
    let svg: String

    @State private var zoomScale: CGFloat = 1.0
    @State private var isFitMode = true

    private static let minZoom: CGFloat = 0.25
    private static let maxZoom: CGFloat = 4.0

    var body: some View {
        ZStack(alignment: .bottom) {
            SVGStaticWebView(
                svg: svg,
                zoomScale: zoomScale,
                isFitMode: isFitMode,
                checkerLightHex: theme.activeTheme.ui.raised,
                checkerDarkHex: theme.activeTheme.ui.control
            )
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            zoomHUD
                .padding(.bottom, Spacing.p16)
        }
        .background(theme.paneBackground)
    }

    private var zoomHUD: some View {
        HStack(spacing: Spacing.p4) {
            Button {
                isFitMode = false
                zoomScale = max(Self.minZoom, (zoomScale / 1.25).rounded(toPlaces: 2))
            } label: {
                Image(systemName: "minus")
            }
            .buttonStyle(.iconSmall)
            .disabled(!isFitMode && zoomScale <= Self.minZoom)
            .help(LocalizedStringKey("Zoom Out"))

            if isFitMode {
                Text(LocalizedStringKey("Fit"))
                    .font(DesignFonts.dataMeta)
                    .monospacedDigit()
                    .foregroundStyle(theme.textSecondary)
                    .frame(minWidth: 44)
            } else {
                let pctText = "\(Int(round(zoomScale * 100)))%"
                Text(pctText)
                    .font(DesignFonts.dataMeta)
                    .monospacedDigit()
                    .foregroundStyle(theme.textSecondary)
                    .frame(minWidth: 44)
            }

            Button {
                isFitMode = false
                zoomScale = min(Self.maxZoom, (zoomScale * 1.25).rounded(toPlaces: 2))
            } label: {
                Image(systemName: "plus")
            }
            .buttonStyle(.iconSmall)
            .disabled(!isFitMode && zoomScale >= Self.maxZoom)
            .help(LocalizedStringKey("Zoom In"))

            Rectangle()
                .fill(theme.hairlineColor)
                .frame(width: 1, height: 12)
                .padding(.horizontal, Spacing.p2)

            Button {
                isFitMode = true
                zoomScale = 1.0
            } label: {
                Text(LocalizedStringKey("Fit"))
                    .font(DesignFonts.caption)
            }
            .buttonStyle(.treemux(isFitMode ? .secondary : .ghost, size: .compact))

            Button {
                isFitMode = false
                zoomScale = 1.0
            } label: {
                let actualLabel = "100%"
                Text(actualLabel)
                    .font(DesignFonts.caption)
                    .monospacedDigit()
            }
            .buttonStyle(.treemux(!isFitMode && abs(zoomScale - 1.0) < 0.01 ? .secondary : .ghost, size: .compact))
        }
        .padding(.horizontal, Spacing.p8)
        .padding(.vertical, Spacing.p4)
        .background(
            theme.raisedColor,
            in: Capsule(style: .continuous)
        )
        .overlay(
            Capsule(style: .continuous)
                .strokeBorder(theme.hairlineColor, lineWidth: 1)
        )
    }
}

private extension CGFloat {
    func rounded(toPlaces places: Int) -> CGFloat {
        let factor = pow(10.0, CGFloat(places))
        return (self * factor).rounded() / factor
    }
}

/// Strictly static WKWebView for untrusted SVG markup: JS disabled, all network
/// egress blocked, strict CSP, and theme-matched checkerboard background.
private struct SVGStaticWebView: NSViewRepresentable {
    let svg: String
    let zoomScale: CGFloat
    let isFitMode: Bool
    let checkerLightHex: String
    let checkerDarkHex: String

    @MainActor private static var cachedRuleList: WKContentRuleList?

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        config.defaultWebpagePreferences.allowsContentJavaScript = false

        let webView = WindowAwareWebView(frame: .zero, configuration: config)
        webView.navigationDelegate = context.coordinator
        webView.setValue(false, forKey: "drawsBackground")

        let coordinator = context.coordinator
        coordinator.webView = webView
        coordinator.pendingHTML = wrappedHTML()
        webView.onAttachedToWindow = { [weak coordinator] in
            coordinator?.loadPendingIfReady()
        }

        if let cached = Self.cachedRuleList {
            webView.configuration.userContentController.add(cached)
            coordinator.ruleListReady = true
            coordinator.loadPendingIfReady()
            return webView
        }

        WKContentRuleListStore.default().compileContentRuleList(
            forIdentifier: "treemux-svg-egress-block",
            encodedContentRuleList: HardenedWebContent.egressBlockRuleListJSON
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
        context.coordinator.pendingHTML = wrappedHTML()
        context.coordinator.loadPendingIfReady()
    }

    private func wrappedHTML() -> String {
        let fitStyles: String
        if isFitMode {
            fitStyles = """
            .stage { width: 100vw; height: 100vh; display: flex; align-items: center; justify-content: center; padding: 24px; box-sizing: border-box; overflow: hidden; }
            .stage > svg { max-width: 100%; max-height: 100%; width: auto; height: auto; display: block; }
            """
        } else {
            let pct = Int(round(zoomScale * 100))
            fitStyles = """
            .stage { min-width: 100vw; min-height: 100vh; display: flex; align-items: center; justify-content: center; padding: 24px; box-sizing: border-box; }
            .stage > svg { transform: scale(\(zoomScale)); transform-origin: center center; display: block; /* \(pct)% */ }
            """
        }
        return """
        <!doctype html>
        <html>
        <head>
        <meta charset="utf-8">
        <meta http-equiv="Content-Security-Policy" content="default-src 'none'; img-src data:; style-src 'unsafe-inline';">
        <style>
        html, body {
            margin: 0;
            padding: 0;
            width: 100%;
            height: 100%;
            background-color: \(checkerLightHex);
            background-image:
                linear-gradient(45deg, \(checkerDarkHex) 25%, transparent 25%),
                linear-gradient(-45deg, \(checkerDarkHex) 25%, transparent 25%),
                linear-gradient(45deg, transparent 75%, \(checkerDarkHex) 75%),
                linear-gradient(-45deg, transparent 75%, \(checkerDarkHex) 75%);
            background-size: 16px 16px;
            background-position: 0 0, 0 8px, 8px -8px, -8px 0;
        }
        \(fitStyles)
        </style>
        </head>
        <body><div class="stage">\(svg)</div></body>
        </html>
        """
    }

    @MainActor
    final class Coordinator: NSObject, WKNavigationDelegate {
        weak var webView: WKWebView?
        var ruleListReady = false
        var pendingHTML: String?
        var lastLoadedHTML: String?

        func loadPendingIfReady() {
            guard ruleListReady,
                  let webView,
                  webView.window != nil,
                  let html = pendingHTML,
                  lastLoadedHTML != html else {
                return
            }
            lastLoadedHTML = html
            webView.loadHTMLString(html, baseURL: URL(string: "about:blank"))
        }

        func webView(
            _ webView: WKWebView,
            decidePolicyFor navigationAction: WKNavigationAction,
            decisionHandler: @escaping (WKNavigationActionPolicy) -> Void
        ) {
            if navigationAction.navigationType == .other,
               navigationAction.request.url?.absoluteString == "about:blank" {
                decisionHandler(.allow)
                return
            }
            decisionHandler(.cancel)
        }

        func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
            lastLoadedHTML = nil
            loadPendingIfReady()
        }
    }
}
