//
//  TreemuxGhosttyClipboardSupport.swift
//  Treemux
//

import AppKit
import Foundation
import GhosttyKit
import UniformTypeIdentifiers

// MARK: - Pasteboard resolution

@MainActor
func treemuxGhosttyPasteboard(for location: ghostty_clipboard_e) -> NSPasteboard? {
    switch location {
    case GHOSTTY_CLIPBOARD_STANDARD:
        return .general
    case GHOSTTY_CLIPBOARD_SELECTION:
        return NSPasteboard(name: NSPasteboard.Name("com.treemux.selection"))
    default:
        // GHOSTTY_CLIPBOARD_PRIMARY (added in Ghostty 1.4) has no macOS
        // equivalent. Callers report the location as unsupported.
        return nil
    }
}

// MARK: - MIME type mapping

extension NSPasteboard.PasteboardType {
    /// Initialize a pasteboard type from a MIME type string.
    init?(mimeType: String) {
        // Explicit mappings for common MIME types
        switch mimeType {
        case "text/plain":
            self = .string
            return
        default:
            break
        }

        // Try to get UTType from MIME type
        guard let utType = UTType(mimeType: mimeType) else {
            // Fallback: use the MIME type directly as identifier
            self.init(mimeType)
            return
        }

        // Use the UTType's identifier
        self.init(utType.identifier)
    }
}

extension NSPasteboard {
    /// The data for the given MIME type, if the pasteboard can serve it.
    ///
    /// The canonical "text/plain" type uses `treemuxGhosttyBestString`; all
    /// other types are mapped through UTType.
    func treemuxGhosttyData(forMime mime: String) -> Data? {
        switch mime {
        case "text/plain":
            guard let str = treemuxGhosttyBestString else { return nil }
            return Data(str.utf8)
        default:
            guard let type = NSPasteboard.PasteboardType(mimeType: mime) else { return nil }
            return data(forType: type)
        }
    }

    /// The MIME types available on the pasteboard, best-effort mapped from the
    /// pasteboard types. Types without a MIME mapping are not reported. This
    /// only inspects declared types and never reads data, since Kitty clipboard
    /// protocol list requests must remain metadata-only.
    func treemuxGhosttyAvailableMimes() -> [String] {
        var result: [String] = []
        var seen = Set<String>()
        let availableTypes = types ?? []
        let mimeType: (NSPasteboard.PasteboardType) -> String? = { type in
            guard let mime = UTType(type.rawValue)?.preferredMIMEType else { return nil }
            return mime == "text/plain;charset=utf-8" ? "text/plain" : mime
        }

        // Infer the canonical text representation from declared types so lazy
        // pasteboard providers are not asked for their contents.
        if availableTypes.contains(where: { mimeType($0) == "text/plain" }) {
            result.append("text/plain")
            seen.insert("text/plain")
        }

        for type in availableTypes {
            guard let mime = mimeType(type), !seen.contains(mime) else { continue }
            seen.insert(mime)
            result.append(mime)
        }

        return result
    }
}

// MARK: - Clipboard payload

/// One representation of clipboard contents. The data is binary-safe;
/// textual consumers use `text`.
struct TreemuxGhosttyClipboardPayload: Sendable {
    let mimeType: String
    let data: Data

    /// The data as text, if it is valid UTF-8.
    var text: String? { String(data: data, encoding: .utf8) }

    var isPlainText: Bool {
        mimeType == "text/plain"
            || mimeType == "text/plain;charset=utf-8"
            || mimeType == "public.utf8-plain-text"
            || mimeType == NSPasteboard.PasteboardType.string.rawValue
    }

    var pasteboardType: NSPasteboard.PasteboardType? {
        if isPlainText {
            return .string
        }
        return NSPasteboard.PasteboardType(mimeType: mimeType)
    }

    init(mimeType: String, text: String) {
        self.init(mimeType: mimeType, data: Data(text.utf8))
    }

    init(mimeType: String, data: Data) {
        self.mimeType = mimeType
        self.data = data
    }

    /// Builds a payload from a libghostty content entry. Since Ghostty 1.4
    /// `data` is length-delimited and not guaranteed to be NUL-terminated.
    init?(_ content: ghostty_clipboard_content_s) {
        guard let mime = content.mime, let data = content.data else { return nil }
        self.mimeType = String(cString: mime)
        self.data = content.len > 0 ? Data(bytes: data, count: content.len) : Data()
    }

    /// Copies a borrowed C array of content entries into owned payloads.
    /// The C memory is only valid for the duration of the callback, so
    /// everything must be copied before any asynchronous use.
    static func copy(
        _ contents: UnsafePointer<ghostty_clipboard_content_s>?,
        count: Int
    ) -> [TreemuxGhosttyClipboardPayload] {
        guard let contents, count > 0 else { return [] }
        return (0..<count).compactMap { TreemuxGhosttyClipboardPayload(contents[$0]) }
    }
}

// MARK: - Write clipboard items

@MainActor
func treemuxGhosttyWriteClipboard(_ items: [TreemuxGhosttyClipboardPayload], to pasteboard: NSPasteboard) {
    let supportedTypes = items.compactMap(\.pasteboardType)
    guard !supportedTypes.isEmpty else { return }

    pasteboard.clearContents()
    pasteboard.declareTypes(supportedTypes, owner: nil)
    for item in items {
        guard let type = item.pasteboardType else { continue }
        pasteboard.setData(item.data, forType: type)
    }
}

// MARK: - Complete clipboard read requests

/// Completes a pending clipboard read request. `confirmed`/`remember` mirror
/// `ghostty_clipboard_complete_s`.
///
/// Everything is copied into C memory for the duration of a single
/// `ghostty_surface_complete_clipboard_request` call because libghostty
/// consumes the payload synchronously.
@MainActor
func treemuxGhosttyCompleteClipboardRequest(
    _ surface: ghostty_surface_t,
    contents: [TreemuxGhosttyClipboardPayload],
    available: [String] = [],
    state: UnsafeMutableRawPointer?,
    confirmed: Bool = false,
    remember: Bool = false
) {
    var cStrings: [UnsafeMutablePointer<CChar>] = []
    var cBuffers: [UnsafeMutableRawPointer] = []
    defer {
        cStrings.forEach { free($0) }
        cBuffers.forEach { $0.deallocate() }
    }

    var cContents: [ghostty_clipboard_content_s] = []
    for entry in contents {
        guard let mime = strdup(entry.mimeType) else { continue }
        cStrings.append(mime)
        let buffer = UnsafeMutableRawPointer.allocate(byteCount: max(entry.data.count, 1), alignment: 1)
        cBuffers.append(buffer)
        entry.data.withUnsafeBytes { source in
            if let base = source.baseAddress {
                buffer.copyMemory(from: base, byteCount: source.count)
            }
        }
        cContents.append(ghostty_clipboard_content_s(
            mime: mime,
            data: buffer.assumingMemoryBound(to: CChar.self),
            len: entry.data.count))
    }

    var cAvailable: [UnsafePointer<CChar>?] = []
    for mime in available {
        guard let str = strdup(mime) else { continue }
        cStrings.append(str)
        cAvailable.append(UnsafePointer(str))
    }

    cContents.withUnsafeBufferPointer { contentsBuffer in
        cAvailable.withUnsafeBufferPointer { availableBuffer in
            var complete = ghostty_clipboard_complete_s(
                contents: contentsBuffer.baseAddress,
                contents_len: contentsBuffer.count,
                available: availableBuffer.baseAddress,
                available_len: availableBuffer.count,
                confirmed: confirmed,
                remember: remember)
            ghostty_surface_complete_clipboard_request(surface, &complete, state)
        }
    }
}

// MARK: - Best string extraction

extension NSPasteboard {
    var treemuxGhosttyBestString: String? {
        string(forType: .string)
            ?? string(forType: NSPasteboard.PasteboardType("public.utf8-plain-text"))
    }
}
