//
//  TerminalClipboardImageSupport.swift
//  Treemux
//
//  Clipboard inspection, local staging, path escaping, and remote SSH upload
//  for pasting images and file URLs directly into terminal sessions (including
//  CLI coding agents such as Claude Code and Codex).
//

import AppKit
import Foundation
import ImageIO
import UniformTypeIdentifiers

// MARK: - Clipboard image model

struct TerminalClipboardImage: Equatable, Sendable {
    let data: Data
    let fileExtension: String
}

// MARK: - Pasteboard payload classification

enum TerminalPasteboardPayload: Equatable {
    /// One or more local file URLs (e.g. copied from Finder).
    case fileURLs([URL])
    /// Non-empty plain text that should flow through Ghostty's standard paste pipeline.
    case plainText
    /// Encoded image bytes extracted from the pasteboard (screenshots, copied images).
    case image(TerminalClipboardImage)
    /// Nothing pasteable was found on the pasteboard.
    case empty
}

// MARK: - Pasteboard inspector

enum TerminalPasteboardInspector {
    /// Image pasteboard types that can be persisted directly without re-encoding,
    /// ordered by preference (macOS screenshots commonly advertise both PNG and TIFF,
    /// so PNG is preferred first to preserve raw bytes with zero conversion cost).
    private static let passthroughImageTypes: [(type: NSPasteboard.PasteboardType, fileExtension: String)] = [
        (.png, "png"),
        (NSPasteboard.PasteboardType(UTType.jpeg.identifier), "jpg"),
        (NSPasteboard.PasteboardType(UTType.webP.identifier), "webp"),
        (NSPasteboard.PasteboardType(UTType.gif.identifier), "gif"),
    ]

    /// Inspects `pasteboard` and classifies its paste payload for a terminal surface.
    ///
    /// Priority order:
    /// 1. Local file URLs (`public.file-url`): Finder puts both the file URL and a bare
    ///    filename string (plus sometimes an icon TIFF) on the pasteboard; preferring
    ///    file URLs prevents pasting an incomplete filename or an icon bitmap.
    /// 2. Non-empty plain text (`.string` / `public.utf8-plain-text`): rich-text and
    ///    spreadsheet apps often publish a TIFF/PNG preview alongside plain text;
    ///    preferring non-empty text keeps normal text paste intact.
    /// 3. Image data (PNG/JPEG/WebP/GIF directly, TIFF/HEIC/other image types converted
    ///    to PNG): handles screenshots, browser "Copy Image", Preview, etc.
    static func inspect(_ pasteboard: NSPasteboard) -> TerminalPasteboardPayload {
        if let fileURLs = localFileURLs(from: pasteboard), !fileURLs.isEmpty {
            return .fileURLs(fileURLs)
        }

        if let text = pasteboard.treemuxGhosttyBestString, !text.isEmpty {
            return .plainText
        }

        if let image = extractImage(from: pasteboard) {
            return .image(image)
        }

        return .empty
    }

    /// Reads local file URLs from the pasteboard, ignoring web URLs and empty paths.
    static func localFileURLs(from pasteboard: NSPasteboard) -> [URL]? {
        guard let urls = pasteboard.readObjects(
            forClasses: [NSURL.self],
            options: [.urlReadingFileURLsOnly: true]
        ) as? [URL] else {
            return nil
        }
        let filtered = urls.filter { $0.isFileURL && !$0.path.isEmpty }
        return filtered.isEmpty ? nil : filtered
    }

    /// Extracts an image from the pasteboard, preserving agent-native formats
    /// (PNG/JPEG/WebP/GIF) as-is and converting TIFF/HEIC/other bitmap formats to PNG.
    static func extractImage(from pasteboard: NSPasteboard) -> TerminalClipboardImage? {
        for candidate in passthroughImageTypes {
            if let data = pasteboard.data(forType: candidate.type), !data.isEmpty {
                return TerminalClipboardImage(data: data, fileExtension: candidate.fileExtension)
            }
        }

        if let tiffData = pasteboard.data(forType: .tiff), !tiffData.isEmpty,
           let pngData = encodeAsPNG(from: tiffData) {
            return TerminalClipboardImage(data: pngData, fileExtension: "png")
        }

        // Fall back to any other declared image UTType (e.g. HEIC, BMP, ICO).
        if let availableTypes = pasteboard.types {
            for type in availableTypes {
                guard let utType = UTType(type.rawValue), utType.conforms(to: .image) else {
                    continue
                }
                guard let rawData = pasteboard.data(forType: type), !rawData.isEmpty else {
                    continue
                }
                if let pngData = encodeAsPNG(from: rawData) {
                    return TerminalClipboardImage(data: pngData, fileExtension: "png")
                }
            }
        }

        return nil
    }

    /// Converts arbitrary image data (TIFF, HEIC, BMP, etc.) into PNG bytes.
    static func encodeAsPNG(from imageData: Data) -> Data? {
        if let bitmap = NSBitmapImageRep(data: imageData),
           let pngData = bitmap.representation(using: .png, properties: [:]),
           !pngData.isEmpty {
            return pngData
        }

        guard let source = CGImageSourceCreateWithData(imageData as CFData, nil),
              let cgImage = CGImageSourceCreateImageAtIndex(source, 0, nil) else {
            return nil
        }

        let bitmap = NSBitmapImageRep(cgImage: cgImage)
        guard let pngData = bitmap.representation(using: .png, properties: [:]),
              !pngData.isEmpty else {
            return nil
        }
        return pngData
    }
}

// MARK: - Terminal path escaping

/// Characters that require backslash escaping when inserting file paths into a
/// POSIX shell or terminal agent prompt. Clean paths containing only safe ASCII
/// characters are left unquoted so CLI agents (Claude Code, Codex, etc.) detect
/// image paths directly inside bracketed paste payloads.
private let terminalUnsafePathCharacters: Set<Character> = [
    " ", "\t", "\n", "\r",
    "'", "\"", "`", "\\",
    "$", "&", "|", ";", "<", ">",
    "(", ")", "{", "}", "[", "]",
    "*", "?", "#", "~", "!", "^",
]

extension String {
    /// Escapes shell-special characters with backslashes while leaving safe
    /// paths completely unquoted.
    nonisolated var terminalPasteEscaped: String {
        guard !isEmpty else { return "''" }
        var result = ""
        result.reserveCapacity(count)
        for char in self {
            if terminalUnsafePathCharacters.contains(char) {
                result.append("\\")
            }
            result.append(char)
        }
        return result
    }
}

/// Formats one or more file paths for pasting into a terminal surface.
func treemuxTerminalPastePaths(_ paths: [String]) -> String {
    paths
        .filter { !$0.isEmpty }
        .map(\.terminalPasteEscaped)
        .joined(separator: " ")
}

// MARK: - Local staging store

/// Persists clipboard images to a private per-user temporary directory and
/// prunes stale files so pasted images remain readable for ongoing agent sessions
/// without growing unboundedly on disk.
struct TerminalClipboardImageStore: Sendable {
    static let defaultMaxAge: TimeInterval = 24 * 60 * 60
    static let defaultMaxFileCount: Int = 100

    let directory: URL
    let maxAge: TimeInterval
    let maxFileCount: Int

    init(
        directory: URL = FileManager.default.temporaryDirectory
            .appendingPathComponent("treemux-paste", isDirectory: true),
        maxAge: TimeInterval = defaultMaxAge,
        maxFileCount: Int = defaultMaxFileCount
    ) {
        self.directory = directory
        self.maxAge = maxAge
        self.maxFileCount = maxFileCount
    }

    /// Writes `image` to a uniquely named file under `directory`, prunes expired
    /// entries, and returns the resulting file URL.
    func save(_ image: TerminalClipboardImage, now: Date = Date()) throws -> URL {
        let fm = FileManager.default
        try fm.createDirectory(
            at: directory,
            withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700]
        )

        let fileName = Self.makeFileName(fileExtension: image.fileExtension, now: now)
        let fileURL = directory.appendingPathComponent(fileName, isDirectory: false)
        try image.data.write(to: fileURL, options: [.atomic])
        try? fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: fileURL.path)

        pruneExpiredFiles(now: now)
        return fileURL.standardizedFileURL
    }

    /// Removes staged files older than `maxAge` and caps the total retained count
    /// at `maxFileCount` (oldest first).
    func pruneExpiredFiles(now: Date = Date()) {
        let fm = FileManager.default
        guard let urls = try? fm.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: [.contentModificationDateKey, .isRegularFileKey],
            options: [.skipsHiddenFiles]
        ) else {
            return
        }

        var entries: [(url: URL, modifiedAt: Date)] = []
        let cutoff = now.addingTimeInterval(-maxAge)

        for url in urls {
            guard let values = try? url.resourceValues(forKeys: [.contentModificationDateKey, .isRegularFileKey]),
                  values.isRegularFile == true else {
                continue
            }
            let modifiedAt = values.contentModificationDate ?? .distantPast
            if modifiedAt < cutoff {
                try? fm.removeItem(at: url)
            } else {
                entries.append((url, modifiedAt))
            }
        }

        guard entries.count > maxFileCount else { return }
        entries.sort { $0.modifiedAt < $1.modifiedAt }
        let excess = entries.count - maxFileCount
        for entry in entries.prefix(excess) {
            try? fm.removeItem(at: entry.url)
        }
    }

    /// Produces a shell-safe, collision-resistant filename such as
    /// `image-20261207-112000-a1b2c3d4.png`.
    static func makeFileName(fileExtension: String, now: Date = Date()) -> String {
        let sanitizedExt = sanitizeExtension(fileExtension)
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        let stamp = formatter.string(from: now)
        let token = UUID().uuidString.replacingOccurrences(of: "-", with: "").prefix(8).lowercased()
        return "image-\(stamp)-\(token).\(sanitizedExt)"
    }

    static func sanitizeExtension(_ raw: String) -> String {
        let cleaned = raw
            .lowercased()
            .filter { $0.isASCII && ($0.isLetter || $0.isNumber) }
        return cleaned.isEmpty ? "png" : String(cleaned.prefix(8))
    }
}

// MARK: - Remote SSH image uploader

enum TerminalRemoteImageUploadError: LocalizedError {
    case sshFailed(exitCode: Int32, stderr: String)
    case invalidRemotePath

    var errorDescription: String? {
        switch self {
        case .sshFailed(let exitCode, let stderr):
            let trimmed = stderr.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty {
                return "SSH image upload failed with exit code \(exitCode)"
            }
            return "SSH image upload failed (\(exitCode)): \(trimmed)"
        case .invalidRemotePath:
            return "Remote host did not return a valid staged image path"
        }
    }
}

/// Uploads pasted clipboard images (or copied local image files) to a remote
/// SSH host via OpenSSH multiplexing so remote CLI agents can read them from disk.
enum TerminalRemoteImageUploader {
    /// Maximum size (25 MiB) for auto-uploading copied local image files to a
    /// remote terminal on Cmd+V.
    static let maxLocalImageFileBytes: Int64 = 25 * 1024 * 1024

    /// Upload timeout in seconds.
    static let uploadTimeout: TimeInterval = 30

    /// Returns true if every URL points to a readable local regular image file
    /// within `maxLocalImageFileBytes`.
    static func areUploadableLocalImageFiles(_ urls: [URL]) -> Bool {
        guard !urls.isEmpty else { return false }
        let fm = FileManager.default
        for url in urls {
            guard url.isFileURL else { return false }
            guard let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey, .contentTypeKey]),
                  values.isRegularFile == true else {
                return false
            }
            let size = Int64(values.fileSize ?? 0)
            guard size > 0, size <= maxLocalImageFileBytes else { return false }
            let utType = values.contentType ?? UTType(filenameExtension: url.pathExtension)
            guard let utType, utType.conforms(to: .image) else { return false }
            guard fm.isReadableFile(atPath: url.path) else { return false }
        }
        return true
    }

    /// Builds a shell-agnostic remote command (invoked via `/bin/sh -c`) that creates
    /// `$HOME/.cache/treemux/paste`, streams stdin into `<dir>/<fileName>`, prunes
    /// files older than 24 hours, and prints the resolved absolute remote path.
    static func remoteStageCommand(fileName: String) -> String {
        let safeName = sanitizeRemoteFileName(fileName)
        let script = [
            "dir=\"$HOME/.cache/treemux/paste\"",
            "mkdir -p \"$dir\"",
            "(chmod 700 \"$dir\" 2>/dev/null || true)",
            "target=\"$dir/\(safeName)\"",
            "umask 077",
            "cat > \"$target\"",
            "(find \"$dir\" -maxdepth 1 -type f -mmin +1440 -delete 2>/dev/null || true)",
            "printf '%s\\n' \"$target\"",
        ].joined(separator: " && ")
        return "/bin/sh -c \(script.shellQuoted)"
    }

    /// Parses the resolved remote path from stdout produced by `remoteStageCommand`.
    static func parseRemotePath(from output: String) -> String? {
        let lines = output
            .components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        guard let last = lines.last, last.hasPrefix("/") else { return nil }
        return last
    }

    /// Streams `image` bytes to `target` over multiplexed system `ssh` and returns
    /// the absolute path on the remote host.
    static func upload(
        _ image: TerminalClipboardImage,
        to target: SSHTarget,
        now: Date = Date()
    ) async throws -> String {
        let fileName = TerminalClipboardImageStore.makeFileName(
            fileExtension: image.fileExtension,
            now: now
        )
        let command = remoteStageCommand(fileName: fileName)
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/ssh")
        process.arguments = SSHMultiplexing.sshArguments(target: target, command: command)

        let result = try await SFTPService.runProcessAndCaptureOutput(
            process,
            stdin: image.data,
            timeout: uploadTimeout
        )
        guard result.exitCode == 0 else {
            throw TerminalRemoteImageUploadError.sshFailed(
                exitCode: result.exitCode,
                stderr: result.output
            )
        }
        guard let remotePath = parseRemotePath(from: result.output) else {
            throw TerminalRemoteImageUploadError.invalidRemotePath
        }
        return remotePath
    }

    /// Reads local image files and uploads each to `target`, returning their
    /// remote absolute paths in the same order.
    static func uploadLocalImageFiles(
        _ urls: [URL],
        to target: SSHTarget
    ) async throws -> [String] {
        var remotePaths: [String] = []
        remotePaths.reserveCapacity(urls.count)
        for url in urls {
            let rawData = try Data(contentsOf: url)
            let ext = url.pathExtension.lowercased()
            let image: TerminalClipboardImage
            if ["png", "jpg", "jpeg", "webp", "gif"].contains(ext) {
                image = TerminalClipboardImage(
                    data: rawData,
                    fileExtension: ext == "jpeg" ? "jpg" : ext
                )
            } else if let pngData = TerminalPasteboardInspector.encodeAsPNG(from: rawData) {
                image = TerminalClipboardImage(data: pngData, fileExtension: "png")
            } else {
                image = TerminalClipboardImage(
                    data: rawData,
                    fileExtension: TerminalClipboardImageStore.sanitizeExtension(ext)
                )
            }
            let remotePath = try await upload(image, to: target)
            remotePaths.append(remotePath)
        }
        return remotePaths
    }

    static func sanitizeRemoteFileName(_ raw: String) -> String {
        var cleaned = raw.filter {
            $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" || $0 == ".")
        }
        while cleaned.contains("..") {
            cleaned = cleaned.replacingOccurrences(of: "..", with: ".")
        }
        cleaned = String(cleaned.drop(while: { $0 == "." }))
        guard !cleaned.isEmpty else {
            return "image-\(UUID().uuidString.prefix(8).lowercased()).png"
        }
        return cleaned
    }
}
