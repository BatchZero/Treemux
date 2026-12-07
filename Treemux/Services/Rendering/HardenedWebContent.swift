import Foundation

/// Pure helpers for hardened static and workspace-sandboxed HTML WebViews.
enum HardenedWebContent {
    static let workspaceScheme = "treemux-preview"
    static let workspaceHost = "workspace"

    private static let staticCspMeta =
        "<meta http-equiv=\"Content-Security-Policy\" "
        + "content=\"default-src 'none'; img-src data:; style-src 'unsafe-inline'\">"

    private static let workspaceCspMeta =
        "<meta http-equiv=\"Content-Security-Policy\" "
        + "content=\"default-src 'self' treemux-preview: data: blob:; "
        + "script-src 'self' treemux-preview: 'unsafe-inline' 'unsafe-eval' data: blob:; "
        + "style-src 'self' treemux-preview: 'unsafe-inline' data: blob:; "
        + "img-src 'self' treemux-preview: data: blob:; "
        + "font-src 'self' treemux-preview: data: blob:; "
        + "media-src 'self' treemux-preview: data: blob:; "
        + "connect-src 'self' treemux-preview: data: blob:; "
        + "frame-src 'self' treemux-preview: data: blob:;\">"

    /// Low-specificity fallback style (`:where`) so plain HTML files without an
    /// explicit background stay readable (black text on white canvas) even when
    /// Treemux is using a dark UI theme. Any explicit author CSS wins cleanly.
    private static let workspaceBaseStyle =
        "<style data-treemux-base>:where(html){background:#ffffff;color:#111111;}</style>"

    /// Injects a strict static CSP into the document head (no JS, no remote assets).
    static func cspWrapped(_ html: String) -> String {
        injectIntoHead(staticCspMeta, of: html)
    }

    /// Injects the workspace-sandbox CSP and low-specificity fallback canvas style.
    /// Allows JS and relative resources served via `treemux-preview://workspace/...`
    /// while blocking all external network egress.
    static func workspaceCspWrapped(_ html: String) -> String {
        injectIntoHead(workspaceCspMeta + workspaceBaseStyle, of: html)
    }

    private static let headTagRegex = try! NSRegularExpression(pattern: "<head[^>]*>", options: [.caseInsensitive])
    private static let htmlTagRegex = try! NSRegularExpression(pattern: "<html[^>]*>", options: [.caseInsensitive])
    private static let doctypeRegex = try! NSRegularExpression(pattern: #"^\s*<!doctype[^>]*>"#, options: [.caseInsensitive])

    private static func firstMatchRange(of regex: NSRegularExpression, in text: String) -> Range<String.Index>? {
        let fullRange = NSRange(text.startIndex..., in: text)
        guard let match = regex.firstMatch(in: text, range: fullRange) else { return nil }
        return Range(match.range, in: text)
    }

    private static func injectIntoHead(_ injection: String, of html: String) -> String {
        // Match <head> with optional attributes/whitespace (case-insensitive).
        if let headRange = firstMatchRange(of: headTagRegex, in: html) {
            let afterHead = headRange.upperBound
            return html[..<afterHead] + injection + html[afterHead...]
        }
        // Fall back: match <html> with optional attributes/whitespace.
        if let htmlRange = firstMatchRange(of: htmlTagRegex, in: html) {
            let afterHtml = htmlRange.upperBound
            return html[..<afterHtml] + "<head>\(injection)</head>" + html[afterHtml...]
        }
        // Preserve leading <!doctype ...> if present so standards mode is kept.
        if let doctypeRange = firstMatchRange(of: doctypeRegex, in: html) {
            let afterDoctype = doctypeRange.upperBound
            return html[..<afterDoctype] + "<head>\(injection)</head>" + html[afterDoctype...]
        }
        return "<!doctype html><html><head>\(injection)</head><body>\(html)</body></html>"
    }

    /// WKContentRuleList JSON for strict static views: block every URL load.
    static let egressBlockRuleListJSON = """
    [{"trigger":{"url-filter":".*"},"action":{"type":"block"}}]
    """

    /// WKContentRuleList JSON for workspace-sandboxed HTML views: block all
    /// external network schemes while allowing `treemux-preview://`, `data:`,
    /// `blob:`, and `about:`. WebKit's content blocker regex engine does not
    /// support `|` disjunctions, so each scheme gets its own rule.
    static let workspaceEgressBlockRuleListJSON = """
    [
      {"trigger":{"url-filter":"^http://.*"},"action":{"type":"block"}},
      {"trigger":{"url-filter":"^https://.*"},"action":{"type":"block"}},
      {"trigger":{"url-filter":"^ws://.*"},"action":{"type":"block"}},
      {"trigger":{"url-filter":"^wss://.*"},"action":{"type":"block"}},
      {"trigger":{"url-filter":"^ftp://.*"},"action":{"type":"block"}}
    ]
    """

    /// Builds a `treemux-preview://workspace/<relative-path>` URL for `filePath`
    /// inside `workspaceRoot`. Returns `nil` if `filePath` escapes `workspaceRoot`.
    static func workspaceURL(forPath filePath: String, workspaceRoot: String) -> URL? {
        guard let relative = relativePathInsideWorkspace(filePath: filePath, workspaceRoot: workspaceRoot) else {
            return nil
        }
        var components = URLComponents()
        components.scheme = workspaceScheme
        components.host = workspaceHost
        components.path = "/" + relative
        return components.url
    }

    /// Canonicalizes a POSIX path to standardized NFC form so comparisons stay
    /// consistent across local/remote paths containing CJK or accented characters.
    static func normalizedPath(_ path: String) -> String {
        URL(fileURLWithPath: path).standardizedFileURL.path.precomposedStringWithCanonicalMapping
    }

    /// Resolves a `treemux-preview://workspace/...` URL back to an absolute path
    /// inside `workspaceRoot`. Rejects traversal attempts (`..`) that escape the root.
    static func resolvedWorkspacePath(for url: URL, workspaceRoot: String) -> String? {
        guard url.scheme?.lowercased() == workspaceScheme,
              url.host?.lowercased() == workspaceHost else {
            return nil
        }
        let rawPath = url.path
        let trimmed = rawPath.hasPrefix("/") ? String(rawPath.dropFirst()) : rawPath
        guard !trimmed.isEmpty else { return nil }

        let rootURL = URL(fileURLWithPath: workspaceRoot).standardizedFileURL
        let candidateURL = rootURL.appendingPathComponent(trimmed).standardizedFileURL
        let rootPath = rootURL.path.precomposedStringWithCanonicalMapping
        let candidatePath = candidateURL.path.precomposedStringWithCanonicalMapping
        let prefix = rootPath == "/" ? "/" : rootPath + "/"
        guard candidatePath == rootPath || candidatePath.hasPrefix(prefix) else {
            return nil
        }
        return candidatePath
    }

    /// Resolves a relative link or image target against `documentPath`, ensuring
    /// the result stays inside `workspaceRoot`. Used by both HTML and Markdown viewers.
    static func resolveRelativeWorkspacePath(
        _ relativeOrPath: String,
        relativeTo documentPath: String,
        workspaceRoot: String
    ) -> String? {
        let stripped = relativeOrPath
            .split(separator: "#", maxSplits: 1, omittingEmptySubsequences: false).first
            .map(String.init) ?? relativeOrPath
        let noQuery = stripped
            .split(separator: "?", maxSplits: 1, omittingEmptySubsequences: false).first
            .map(String.init) ?? stripped
        let decoded = noQuery.removingPercentEncoding ?? noQuery
        guard !decoded.isEmpty else { return nil }

        let rootURL = URL(fileURLWithPath: workspaceRoot).standardizedFileURL
        let candidateURL: URL
        if decoded.hasPrefix("/") {
            // Treat leading `/` as workspace-root-relative unless it already
            // begins with the literal workspaceRoot path.
            let rootPrefix = rootURL.path == "/" ? "/" : rootURL.path + "/"
            if decoded.hasPrefix(rootPrefix) {
                candidateURL = URL(fileURLWithPath: decoded).standardizedFileURL
            } else {
                candidateURL = rootURL.appendingPathComponent(String(decoded.dropFirst())).standardizedFileURL
            }
        } else {
            let baseDir = URL(fileURLWithPath: documentPath).deletingLastPathComponent()
            candidateURL = baseDir.appendingPathComponent(decoded).standardizedFileURL
        }

        let rootPath = rootURL.path.precomposedStringWithCanonicalMapping
        let candidatePath = candidateURL.path.precomposedStringWithCanonicalMapping
        let prefix = rootPath == "/" ? "/" : rootPath + "/"
        guard candidatePath != rootPath && candidatePath.hasPrefix(prefix) else {
            return nil
        }
        return candidatePath
    }

    static func relativePathInsideWorkspace(filePath: String, workspaceRoot: String) -> String? {
        let rootPath = normalizedPath(workspaceRoot)
        let normalizedFile = normalizedPath(filePath)
        let prefix = rootPath == "/" ? "/" : rootPath + "/"
        guard normalizedFile.hasPrefix(prefix) else { return nil }
        return String(normalizedFile.dropFirst(prefix.count))
    }

    /// Best-effort MIME type for local/remote workspace web assets.
    static func mimeType(forPath path: String) -> String {
        switch (path as NSString).pathExtension.lowercased() {
        case "html", "htm": return "text/html; charset=utf-8"
        case "css": return "text/css; charset=utf-8"
        case "js", "mjs", "cjs": return "application/javascript; charset=utf-8"
        case "json", "map": return "application/json; charset=utf-8"
        case "svg": return "image/svg+xml"
        case "png": return "image/png"
        case "jpg", "jpeg": return "image/jpeg"
        case "gif": return "image/gif"
        case "webp": return "image/webp"
        case "avif": return "image/avif"
        case "ico": return "image/x-icon"
        case "bmp": return "image/bmp"
        case "woff": return "font/woff"
        case "woff2": return "font/woff2"
        case "ttf": return "font/ttf"
        case "otf": return "font/otf"
        case "wasm": return "application/wasm"
        case "xml": return "application/xml; charset=utf-8"
        case "txt", "md", "csv", "tsv": return "text/plain; charset=utf-8"
        case "mp4", "m4v": return "video/mp4"
        case "webm": return "video/webm"
        case "mp3": return "audio/mpeg"
        case "wav": return "audio/wav"
        case "ogg": return "audio/ogg"
        case "pdf": return "application/pdf"
        default: return "application/octet-stream"
        }
    }
}
