//
//  FileTypeClassifier.swift
//  Treemux

import CodeEditLanguages
import Foundation

enum FileViewKind: Equatable {
    case text
    case image
    case quickLook
    case binary
    case unknown
}

enum FileTypeClassifier {
    private static let textExts: Set<String> = [
        "txt", "md", "markdown", "mdown", "mkd", "mdx", "rst", "log", "tex", "bib",
        "swift", "h", "hh", "m", "mm", "c", "cc", "cpp", "cxx", "hpp", "hxx",
        "rs", "go", "java", "kt", "kts", "scala", "cs", "fs", "dart", "zig",
        "py", "pyi", "rb", "php", "pl", "pm", "r", "jl", "ex", "exs", "erl", "hs", "clj", "ml", "mli",
        "js", "jsx", "mjs", "cjs", "ts", "tsx", "mts", "cts", "vue", "svelte", "graphql", "gql",
        "css", "scss", "sass", "less", "html", "htm", "xhtml", "xml", "svg",
        "json", "jsonc", "jsonl", "ndjson", "yaml", "yml", "toml", "ini", "conf", "config", "properties", "gradle",
        "sh", "zsh", "bash", "fish", "lua", "vim",
        "gitignore", "gitattributes", "editorconfig", "env", "dockerfile", "makefile",
        "plist", "xcconfig", "pbxproj", "podspec", "lock",
        "csv", "tsv", "sql", "diff", "patch", "mmd", "mermaid", "ipynb"
    ]

    private static let imageExts: Set<String> = [
        "png", "jpg", "jpeg", "gif", "webp", "avif", "heic", "heif", "bmp", "tif", "tiff", "ico"
    ]

    private static let quickLookExts: Set<String> = [
        "pdf",
        "mp4", "mov", "m4v", "avi", "mkv", "webm",
        "mp3", "wav", "aiff", "m4a", "flac", "aac", "ogg", "opus",
        "doc", "docx", "xls", "xlsx", "ppt", "pptx", "pages", "numbers", "key",
        "odt", "ods", "odp",
        "rtf", "rtfd"
    ]

    /// Maximum bytes inspected by `classifyByContent`. Matches VS Code's
    /// `ZERO_BYTE_DETECTION_BUFFER_MAX_LEN` — small enough to keep remote
    /// (SFTP) reads cheap, large enough to catch real binaries reliably.
    static let sniffByteCount = 512

    private static let specialTextBasenames: Set<String> = [
        "dockerfile", "makefile", "rakefile", "gemfile", "podfile", "brewfile", "procfile",
        "license", "readme", "changelog", "authors", "contributors", "cmakelists.txt"
    ]

    static func classifyByName(_ filename: String) -> FileViewKind {
        let lower = filename.lowercased()
        // Special filenames without extensions.
        let basename = (lower as NSString).lastPathComponent
        if specialTextBasenames.contains(basename) {
            return .text
        }
        let ext = (lower as NSString).pathExtension
        if textExts.contains(ext) { return .text }
        // Image and Quick Look formats must be routed by extension because
        // their bytes contain NULs and would otherwise be classified as
        // binary by `classifyByContent`.
        if imageExts.contains(ext) { return .image }
        if quickLookExts.contains(ext) { return .quickLook }
        // Defer to content sniffing for everything else, including unknown
        // source-file extensions (.nim, .v, ...) and files without
        // an extension. The caller reads a small prefix and calls
        // `classifyByContent` to decide text vs. binary.
        return .unknown
    }

    /// Decide text vs. binary by examining the first `sniffByteCount` bytes.
    ///
    /// Mirrors VS Code's heuristic: a NUL byte in the window means binary,
    /// unless the data starts with a UTF-16 LE/BE BOM (in which case the
    /// alternating zero bytes are expected and the file is text).
    static func classifyByContent(_ data: Data) -> FileViewKind {
        if hasUTF16BOM(data) { return .text }
        let sample = data.prefix(sniffByteCount)
        if sample.contains(0) { return .binary }
        return .text
    }

    private static func hasUTF16BOM(_ data: Data) -> Bool {
        guard data.count >= 2 else { return false }
        let b0 = data[data.startIndex]
        let b1 = data[data.startIndex + 1]
        // FF FE = UTF-16 LE, FE FF = UTF-16 BE.
        return (b0 == 0xFF && b1 == 0xFE) || (b0 == 0xFE && b1 == 0xFF)
    }

    /// Extra extension aliases not always listed on `CodeLanguage.allLanguages`
    /// (e.g., `.mjs`/`.cjs`, `.kts`, `.mm`, `.svg`, `.mdx`, `.zsh`).
    private static let extraExtensionMap: [String: CodeLanguage] = [
        "mjs": .javascript,
        "cjs": .javascript,
        "mts": .typescript,
        "cts": .typescript,
        "jsx": .jsx,
        "tsx": .tsx,
        "md": .markdown,
        "markdown": .markdown,
        "mdown": .markdown,
        "mkd": .markdown,
        "mdx": .markdown,
        "htm": .html,
        "xhtml": .html,
        "svg": .html,
        "xml": .html,
        "plist": .html,
        "scss": .css,
        "sass": .css,
        "less": .css,
        "zsh": .bash,
        "sh": .bash,
        "bash": .bash,
        "fish": .bash,
        "mm": .objc,
        "m": .objc,
        "hpp": .cpp,
        "hxx": .cpp,
        "hh": .cpp,
        "cc": .cpp,
        "cxx": .cpp,
        "kts": .kotlin,
        "pyi": .python,
        "jsonc": .json,
        "jsonl": .json,
        "ndjson": .json,
        "yml": .yaml,
        "yaml": .yaml,
        "rb": .ruby,
        "rake": .ruby,
        "gemspec": .ruby,
        "podspec": .ruby
    ]

    /// Special case-insensitive basenames mapped to a tree-sitter grammar.
    private static let specialBasenameLanguages: [String: CodeLanguage] = [
        "dockerfile": .dockerfile,
        "makefile": .bash,
        "gemfile": .ruby,
        "rakefile": .ruby,
        "podfile": .ruby,
        "brewfile": .ruby,
        "vagrantfile": .ruby,
        "go.mod": .goMod
    ]

    /// Resolves a `CodeLanguage` from `CodeEditLanguages` for the file at `path`
    /// (plus an optional prefix buffer for shebang/modeline detection).
    /// Returns `nil` when no tree-sitter grammar matches (`.default`).
    static func codeLanguage(forPath path: String, contentPrefix: String? = nil) -> CodeLanguage? {
        let lowerBasename = ((path as NSString).lastPathComponent).lowercased()
        if let special = specialBasenameLanguages[lowerBasename] {
            return special
        }
        let ext = ((path as NSString).pathExtension).lowercased()
        if !ext.isEmpty, let alias = extraExtensionMap[ext] {
            return alias
        }
        let detected = CodeLanguage.detectLanguageFrom(
            url: URL(fileURLWithPath: path),
            prefixBuffer: contentPrefix
        )
        return detected == .default ? nil : detected
    }
}
