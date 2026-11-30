//
//  GhosttyClipboardSupportTests.swift
//  TreemuxTests
//

import AppKit
import GhosttyKit
import XCTest
@testable import Treemux

/// Covers the Ghostty 1.4 clipboard bridging: content entries are
/// length-delimited (not NUL-terminated) and MIME types map onto pasteboard
/// types.
@MainActor
final class GhosttyClipboardSupportTests: XCTestCase {

    // MARK: - Payload from libghostty content

    func testPayloadFromContentUsesLenNotTerminator() {
        // "ab\0cd" with len=5: an embedded NUL must survive because the
        // entry is length-delimited, not NUL-terminated.
        let bytes: [CChar] = [0x61, 0x62, 0x00, 0x63, 0x64]
        let mime = strdup("text/plain")
        defer { free(mime) }
        let payload = bytes.withUnsafeBufferPointer { buffer -> TreemuxGhosttyClipboardPayload? in
            let content = ghostty_clipboard_content_s(mime: mime, data: buffer.baseAddress, len: bytes.count)
            return TreemuxGhosttyClipboardPayload(content)
        }
        XCTAssertEqual(payload?.mimeType, "text/plain")
        XCTAssertEqual(payload?.data, Data([0x61, 0x62, 0x00, 0x63, 0x64]))
    }

    func testPayloadFromContentStopsAtLen() {
        // Backing storage holds 5 bytes but len says 2: only "ab" is read.
        let bytes: [CChar] = [0x61, 0x62, 0x63, 0x64, 0x65]
        let mime = strdup("text/plain")
        defer { free(mime) }
        let payload = bytes.withUnsafeBufferPointer { buffer -> TreemuxGhosttyClipboardPayload? in
            let content = ghostty_clipboard_content_s(mime: mime, data: buffer.baseAddress, len: 2)
            return TreemuxGhosttyClipboardPayload(content)
        }
        XCTAssertEqual(payload?.data, Data([0x61, 0x62]))
    }

    func testPayloadFromContentZeroLen() {
        // A valid pointer with len == 0 yields an empty (not nil) payload.
        let bytes: [CChar] = [0x00]
        let mime = strdup("text/plain")
        defer { free(mime) }
        let payload = bytes.withUnsafeBufferPointer { buffer -> TreemuxGhosttyClipboardPayload? in
            let content = ghostty_clipboard_content_s(mime: mime, data: buffer.baseAddress, len: 0)
            return TreemuxGhosttyClipboardPayload(content)
        }
        XCTAssertEqual(payload?.data, Data())
        XCTAssertEqual(payload?.text, "")
    }

    func testPayloadFromContentRequiresMimeAndData() {
        let bytes: [CChar] = [0x61]
        let mime = strdup("text/plain")
        defer { free(mime) }
        let missingMime = bytes.withUnsafeBufferPointer { buffer -> TreemuxGhosttyClipboardPayload? in
            let content = ghostty_clipboard_content_s(mime: nil, data: buffer.baseAddress, len: 1)
            return TreemuxGhosttyClipboardPayload(content)
        }
        XCTAssertNil(missingMime)

        // A nil data pointer is rejected even when len is 0 (mirrors upstream).
        let missingData = ghostty_clipboard_content_s(mime: mime, data: nil, len: 0)
        XCTAssertNil(TreemuxGhosttyClipboardPayload(missingData))
    }

    // MARK: - Copying borrowed C arrays

    func testCopyProducesOwnedPayloads() {
        let mime = strdup("image/png")
        let bytes: [CChar] = [0x01, 0x02, 0x03]
        let copied: [TreemuxGhosttyClipboardPayload] = bytes.withUnsafeBufferPointer { buffer in
            var contents = [ghostty_clipboard_content_s(
                mime: mime,
                data: buffer.baseAddress,
                len: bytes.count
            )]
            return TreemuxGhosttyClipboardPayload.copy(&contents, count: contents.count)
        }
        free(mime)
        // The source C memory is gone; the payload must own its bytes.
        XCTAssertEqual(copied.count, 1)
        XCTAssertEqual(copied.first?.mimeType, "image/png")
        XCTAssertEqual(copied.first?.data, Data([0x01, 0x02, 0x03]))
    }

    func testCopyHandlesNilAndEmpty() {
        XCTAssertTrue(TreemuxGhosttyClipboardPayload.copy(nil, count: 3).isEmpty)
        let bytes: [CChar] = [0x01]
        let mime = strdup("text/plain")
        defer { free(mime) }
        let empty: [TreemuxGhosttyClipboardPayload] = bytes.withUnsafeBufferPointer { buffer in
            var contents = [ghostty_clipboard_content_s(mime: mime, data: buffer.baseAddress, len: 1)]
            return TreemuxGhosttyClipboardPayload.copy(&contents, count: 0)
        }
        XCTAssertTrue(empty.isEmpty)
    }

    // MARK: - MIME mapping

    func testPlainTextAliasesMapToStringType() {
        for mime in ["text/plain", "text/plain;charset=utf-8", "public.utf8-plain-text"] {
            let payload = TreemuxGhosttyClipboardPayload(mimeType: mime, text: "hi")
            XCTAssertTrue(payload.isPlainText, mime)
            XCTAssertEqual(payload.pasteboardType, .string, mime)
        }
    }

    func testImageMimeMapsThroughUTType() {
        let payload = TreemuxGhosttyClipboardPayload(mimeType: "image/png", data: Data([0x89, 0x50]))
        XCTAssertFalse(payload.isPlainText)
        XCTAssertEqual(payload.pasteboardType, NSPasteboard.PasteboardType.png)
        XCTAssertNil(payload.text)
    }

    func testTextDecodesAsUTF8() {
        let payload = TreemuxGhosttyClipboardPayload(mimeType: "text/plain", data: Data("héllo".utf8))
        XCTAssertEqual(payload.text, "héllo")
        XCTAssertEqual(TreemuxGhosttyClipboardPayload(mimeType: "text/plain", text: "x").data, Data("x".utf8))
    }

    // MARK: - Pasteboard helpers

    func testAvailableMimesReportsPlainTextWithoutReadingData() {
        let pasteboard = NSPasteboard(name: NSPasteboard.Name("com.treemux.tests.mimes.\(UUID().uuidString)"))
        defer { pasteboard.releaseGlobally() }
        pasteboard.declareTypes([.string], owner: nil)
        let mimes = pasteboard.treemuxGhosttyAvailableMimes()
        XCTAssertTrue(mimes.contains("text/plain"))
    }

    func testDataForMimeServesTextPlain() {
        let pasteboard = NSPasteboard(name: NSPasteboard.Name("com.treemux.tests.data.\(UUID().uuidString)"))
        defer { pasteboard.releaseGlobally() }
        pasteboard.clearContents()
        pasteboard.setString("abc", forType: .string)
        XCTAssertEqual(pasteboard.treemuxGhosttyData(forMime: "text/plain"), Data("abc".utf8))
        XCTAssertNil(pasteboard.treemuxGhosttyData(forMime: "image/png"))
    }

    func testWriteClipboardSetsDataForMappedTypes() {
        let pasteboard = NSPasteboard(name: NSPasteboard.Name("com.treemux.tests.write.\(UUID().uuidString)"))
        defer { pasteboard.releaseGlobally() }
        treemuxGhosttyWriteClipboard(
            [TreemuxGhosttyClipboardPayload(mimeType: "text/plain;charset=utf-8", text: "hello")],
            to: pasteboard
        )
        XCTAssertEqual(pasteboard.string(forType: .string), "hello")
    }

    // MARK: - Pasteboard resolution

    func testPrimaryClipboardIsUnsupportedOnMacOS() {
        XCTAssertNil(treemuxGhosttyPasteboard(for: GHOSTTY_CLIPBOARD_PRIMARY))
        XCTAssertNotNil(treemuxGhosttyPasteboard(for: GHOSTTY_CLIPBOARD_STANDARD))
    }
}
