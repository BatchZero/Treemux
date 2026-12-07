//
//  TerminalClipboardImageSupportTests.swift
//  TreemuxTests
//

import AppKit
import GhosttyKit
import UniformTypeIdentifiers
import XCTest
@testable import Treemux

@MainActor
final class TerminalClipboardImageSupportTests: XCTestCase {

    // MARK: - Helpers

    private func makeUniquePasteboard() -> NSPasteboard {
        NSPasteboard(name: NSPasteboard.Name("com.treemux.tests.imagepaste.\(UUID().uuidString)"))
    }

    private func makeSampleBitmap() -> NSBitmapImageRep {
        let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: 2,
            pixelsHigh: 2,
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .calibratedRGB,
            bytesPerRow: 0,
            bitsPerPixel: 0
        )!
        rep.setColor(.red, atX: 0, y: 0)
        rep.setColor(.green, atX: 1, y: 0)
        rep.setColor(.blue, atX: 0, y: 1)
        rep.setColor(.white, atX: 1, y: 1)
        return rep
    }

    private func makeSamplePNGData() -> Data {
        makeSampleBitmap().representation(using: .png, properties: [:])!
    }

    private func makeSampleTIFFData() -> Data {
        makeSampleBitmap().tiffRepresentation!
    }

    // MARK: - Pasteboard inspection

    func testInspectReturnsPNGImageWhenClipboardHasPNG() {
        let pasteboard = makeUniquePasteboard()
        defer { pasteboard.releaseGlobally() }

        let pngData = makeSamplePNGData()
        pasteboard.clearContents()
        pasteboard.setData(pngData, forType: .png)

        let payload = TerminalPasteboardInspector.inspect(pasteboard)
        XCTAssertEqual(payload, .image(TerminalClipboardImage(data: pngData, fileExtension: "png")))
    }

    func testInspectPrefersPNGOverTIFFWhenBothPresent() {
        let pasteboard = makeUniquePasteboard()
        defer { pasteboard.releaseGlobally() }

        let pngData = makeSamplePNGData()
        let tiffData = makeSampleTIFFData()
        pasteboard.clearContents()
        pasteboard.declareTypes([.tiff, .png], owner: nil)
        pasteboard.setData(tiffData, forType: .tiff)
        pasteboard.setData(pngData, forType: .png)

        let payload = TerminalPasteboardInspector.inspect(pasteboard)
        XCTAssertEqual(payload, .image(TerminalClipboardImage(data: pngData, fileExtension: "png")))
    }

    func testInspectConvertsTIFFToValidPNG() {
        let pasteboard = makeUniquePasteboard()
        defer { pasteboard.releaseGlobally() }

        let tiffData = makeSampleTIFFData()
        pasteboard.clearContents()
        pasteboard.setData(tiffData, forType: .tiff)

        guard case .image(let image) = TerminalPasteboardInspector.inspect(pasteboard) else {
            return XCTFail("Expected .image payload for TIFF clipboard")
        }
        XCTAssertEqual(image.fileExtension, "png")
        // Verify PNG magic signature (89 50 4E 47 0D 0A 1A 0A).
        let pngSignature = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A])
        XCTAssertTrue(image.data.starts(with: pngSignature))
    }

    func testInspectPrefersPlainTextOverImagePreview() {
        // Rich text / spreadsheet apps place both plain text and a TIFF/PNG preview on the pasteboard.
        let pasteboard = makeUniquePasteboard()
        defer { pasteboard.releaseGlobally() }

        pasteboard.clearContents()
        pasteboard.declareTypes([.string, .tiff], owner: nil)
        pasteboard.setString("SELECT * FROM users;", forType: .string)
        pasteboard.setData(makeSampleTIFFData(), forType: .tiff)

        XCTAssertEqual(TerminalPasteboardInspector.inspect(pasteboard), .plainText)
    }

    func testInspectFallsBackToImageWhenStringIsEmpty() {
        let pasteboard = makeUniquePasteboard()
        defer { pasteboard.releaseGlobally() }

        let pngData = makeSamplePNGData()
        pasteboard.clearContents()
        pasteboard.declareTypes([.string, .png], owner: nil)
        pasteboard.setString("", forType: .string)
        pasteboard.setData(pngData, forType: .png)

        XCTAssertEqual(
            TerminalPasteboardInspector.inspect(pasteboard),
            .image(TerminalClipboardImage(data: pngData, fileExtension: "png"))
        )
    }

    func testInspectPrefersFileURLsOverBareFilenameStringAndIconTIFF() {
        // Finder puts file URL, bare filename string, and sometimes an icon TIFF on the pasteboard.
        let pasteboard = makeUniquePasteboard()
        defer { pasteboard.releaseGlobally() }

        let fileURL = URL(fileURLWithPath: "/tmp/screenshot.png")
        pasteboard.clearContents()
        let item = NSPasteboardItem()
        item.setString(fileURL.absoluteString, forType: .fileURL)
        item.setString("screenshot.png", forType: .string)
        item.setData(makeSampleTIFFData(), forType: .tiff)
        pasteboard.writeObjects([item])

        guard case .fileURLs(let urls) = TerminalPasteboardInspector.inspect(pasteboard) else {
            return XCTFail("Expected .fileURLs payload for Finder file copy")
        }
        XCTAssertEqual(urls.map(\.path), ["/tmp/screenshot.png"])
    }

    func testInspectEmptyPasteboardReturnsEmpty() {
        let pasteboard = makeUniquePasteboard()
        defer { pasteboard.releaseGlobally() }

        pasteboard.clearContents()
        XCTAssertEqual(TerminalPasteboardInspector.inspect(pasteboard), .empty)
    }

    // MARK: - Path escaping

    func testSafePathRemainsUnquotedForAgentDetection() {
        let path = "/var/folders/gv/abc123/T/treemux-paste/image-20261207-112000-a1b2c3d4.png"
        XCTAssertEqual(path.terminalPasteEscaped, path)
        XCTAssertEqual(treemuxTerminalPastePaths([path]), path)
    }

    func testPathWithSpacesAndShellMetacharactersUsesBackslashEscaping() {
        let path = "/Users/yanu/Desktop/Screenshot 2026-12-07 (1) $test.png"
        XCTAssertEqual(
            path.terminalPasteEscaped,
            "/Users/yanu/Desktop/Screenshot\\ 2026-12-07\\ \\(1\\)\\ \\$test.png"
        )
    }

    func testMultiplePathsJoinWithSpaces() {
        let paths = [
            "/tmp/a.png",
            "/tmp/my image.png",
        ]
        XCTAssertEqual(
            treemuxTerminalPastePaths(paths),
            "/tmp/a.png /tmp/my\\ image.png"
        )
    }

    func testDropTextUsesUnquotedCleanPaths() {
        let urls = [URL(fileURLWithPath: "/tmp/shot.png")]
        XCTAssertEqual(
            treemuxTerminalDropText(fileURLs: urls, plainText: "ignored"),
            "/tmp/shot.png"
        )
    }

    // MARK: - Local staging store

    func testStoreSavesImageWithSafeNameAndPermissions() throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("treemux-paste-test-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let store = TerminalClipboardImageStore(directory: tempDir)
        let pngData = makeSamplePNGData()
        let savedURL = try store.save(TerminalClipboardImage(data: pngData, fileExtension: "png"))

        XCTAssertTrue(FileManager.default.fileExists(atPath: savedURL.path))
        XCTAssertEqual(try Data(contentsOf: savedURL), pngData)
        XCTAssertEqual(savedURL.pathExtension, "png")
        XCTAssertEqual(savedURL.path.terminalPasteEscaped, savedURL.path)

        let attrs = try FileManager.default.attributesOfItem(atPath: savedURL.path)
        let perms = attrs[.posixPermissions] as? Int
        XCTAssertEqual(perms, 0o600)
    }

    func testStorePrunesExpiredAndExcessFiles() throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("treemux-paste-prune-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let fm = FileManager.default
        try fm.createDirectory(at: tempDir, withIntermediateDirectories: true)

        let now = Date(timeIntervalSince1970: 1_800_000_000)

        // Create one expired file (older than 1 hour) and three recent files.
        let expiredURL = tempDir.appendingPathComponent("expired.png")
        let oldRecentURL = tempDir.appendingPathComponent("recent-1.png")
        let midRecentURL = tempDir.appendingPathComponent("recent-2.png")
        let newestRecentURL = tempDir.appendingPathComponent("recent-3.png")

        for url in [expiredURL, oldRecentURL, midRecentURL, newestRecentURL] {
            try Data([0x01]).write(to: url)
        }
        try fm.setAttributes([.modificationDate: now.addingTimeInterval(-7200)], ofItemAtPath: expiredURL.path)
        try fm.setAttributes([.modificationDate: now.addingTimeInterval(-300)], ofItemAtPath: oldRecentURL.path)
        try fm.setAttributes([.modificationDate: now.addingTimeInterval(-200)], ofItemAtPath: midRecentURL.path)
        try fm.setAttributes([.modificationDate: now.addingTimeInterval(-100)], ofItemAtPath: newestRecentURL.path)

        let store = TerminalClipboardImageStore(directory: tempDir, maxAge: 3600, maxFileCount: 2)
        store.pruneExpiredFiles(now: now)

        XCTAssertFalse(fm.fileExists(atPath: expiredURL.path))
        XCTAssertFalse(fm.fileExists(atPath: oldRecentURL.path))
        XCTAssertTrue(fm.fileExists(atPath: midRecentURL.path))
        XCTAssertTrue(fm.fileExists(atPath: newestRecentURL.path))
    }

    // MARK: - Remote uploader helpers

    func testRemoteStageCommandAndPathParsing() {
        let command = TerminalRemoteImageUploader.remoteStageCommand(fileName: "image-20261207-112000-deadbeef.png")
        XCTAssertTrue(command.hasPrefix("/bin/sh -c "))
        XCTAssertTrue(command.contains("mkdir -p \"$dir\""))
        XCTAssertTrue(command.contains("cat > \"$target\""))
        XCTAssertTrue(command.contains("image-20261207-112000-deadbeef.png"))
        XCTAssertFalse(command.contains(";"))

        XCTAssertEqual(
            TerminalRemoteImageUploader.parseRemotePath(from: "/home/dev/.cache/treemux/paste/image-1.png\n"),
            "/home/dev/.cache/treemux/paste/image-1.png"
        )
        XCTAssertEqual(
            TerminalRemoteImageUploader.parseRemotePath(from: "Welcome banner\n/home/dev/.cache/treemux/paste/image-1.png\n"),
            "/home/dev/.cache/treemux/paste/image-1.png"
        )
        XCTAssertNil(TerminalRemoteImageUploader.parseRemotePath(from: "relative/path.png"))
        XCTAssertNil(TerminalRemoteImageUploader.parseRemotePath(from: ""))
    }

    func testSanitizeRemoteFileNameStripsUnsafeCharacters() {
        XCTAssertEqual(
            TerminalRemoteImageUploader.sanitizeRemoteFileName("../evil;rm -rf /;.png"),
            "evilrm-rf.png"
        )
        XCTAssertEqual(
            TerminalRemoteImageUploader.sanitizeRemoteFileName("a..b.png"),
            "a.b.png"
        )
        XCTAssertTrue(
            TerminalRemoteImageUploader.sanitizeRemoteFileName("...").hasSuffix(".png")
        )
    }

    func testAreUploadableLocalImageFilesChecksTypeAndSize() throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("treemux-uploadable-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)

        let pngURL = tempDir.appendingPathComponent("shot.png")
        try makeSamplePNGData().write(to: pngURL)

        let txtURL = tempDir.appendingPathComponent("notes.txt")
        try Data("hello".utf8).write(to: txtURL)

        XCTAssertTrue(TerminalRemoteImageUploader.areUploadableLocalImageFiles([pngURL]))
        XCTAssertFalse(TerminalRemoteImageUploader.areUploadableLocalImageFiles([txtURL]))
        XCTAssertFalse(TerminalRemoteImageUploader.areUploadableLocalImageFiles([pngURL, txtURL]))
        XCTAssertFalse(TerminalRemoteImageUploader.areUploadableLocalImageFiles([]))
    }

    // MARK: - Backend remote SSH target

    func testSessionBackendRemoteSSHTarget() {
        let target = SSHTarget(
            host: "dev.example.com",
            port: 22,
            user: "alice",
            identityFile: nil,
            displayName: "Dev",
            remotePath: "/home/alice"
        )
        XCTAssertNil(SessionBackendConfiguration.localShell(.defaultShell()).remoteSSHTarget)
        XCTAssertEqual(
            SessionBackendConfiguration.ssh(SSHSessionConfig(target: target, remoteCommand: nil)).remoteSSHTarget,
            target
        )
        XCTAssertEqual(
            SessionBackendConfiguration.tmuxAttach(
                TmuxAttachConfig(sessionName: "work", windowIndex: nil, isRemote: true, sshTarget: target)
            ).remoteSSHTarget,
            target
        )
        XCTAssertNil(
            SessionBackendConfiguration.tmuxAttach(
                TmuxAttachConfig(sessionName: "work", windowIndex: nil, isRemote: false, sshTarget: nil)
            ).remoteSSHTarget
        )
    }

    func testCmdVBindingFlagsAndMenuRouting() {
        let config = SessionBackendConfiguration.localShell(.defaultShell()).makeLaunchConfiguration(
            preferredWorkingDirectory: NSTemporaryDirectory(),
            baseEnvironment: [:]
        )
        let controller = TreemuxGhosttyController(launchConfiguration: config)
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 400, height: 300),
            styleMask: [.titled],
            backing: .buffered,
            defer: false
        )
        window.contentView = controller.view
        controller.startManagedSessionIfNeeded()
        defer { controller.terminateManagedSession() }

        guard let surface = controller.currentSurface else {
            return XCTFail("Surface was not created")
        }

        let cmdV = NSEvent.keyEvent(
            with: .keyDown,
            location: .zero,
            modifierFlags: [.command],
            timestamp: 1.0,
            windowNumber: window.windowNumber,
            context: nil,
            characters: "v",
            charactersIgnoringModifiers: "v",
            isARepeat: false,
            keyCode: 9 // kVK_ANSI_V
        )!
        var keyEvent = cmdV.ghosttyKeyEvent(GHOSTTY_ACTION_PRESS, translationMods: cmdV.modifierFlags)
        var flags = ghostty_binding_flags_e(0)
        let isBinding = "v".withCString { ptr -> Bool in
            keyEvent.text = ptr
            return ghostty_surface_key_is_binding(surface, keyEvent, &flags)
        }
        // Ghostty's default `performable:super+v=paste_from_clipboard` must be
        // unbound so Cmd+V falls through performKeyEquivalent to Edit → Paste
        // (`TreemuxGhosttySurfaceView.paste(_:)`) instead of bypassing image paste.
        XCTAssertFalse(isBinding, "super+v should be unbound in Ghostty so Edit -> Paste handles Cmd+V")
        XCTAssertTrue(controller.view.responds(to: #selector(NSText.paste(_:))))

        // Verify performKeyEquivalent yields to the main menu on the first pass.
        window.makeFirstResponder(controller.view)
        XCTAssertFalse(controller.view.performKeyEquivalent(with: cmdV))
    }

    func testOptionMTranslatesAsAltWithoutStrippingHardwareAltMod() {
        let config = SessionBackendConfiguration.localShell(.defaultShell()).makeLaunchConfiguration(
            preferredWorkingDirectory: NSTemporaryDirectory(),
            baseEnvironment: [:]
        )
        let controller = TreemuxGhosttyController(launchConfiguration: config)
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 400, height: 300),
            styleMask: [.titled],
            backing: .buffered,
            defer: false
        )
        window.contentView = controller.view
        controller.startManagedSessionIfNeeded()
        defer { controller.terminateManagedSession() }

        guard let surface = controller.currentSurface else {
            return XCTFail("Surface was not created")
        }

        // Test both Left Option+m and Right Option+m.
        let rightAltMask = NSEvent.ModifierFlags(rawValue: NSEvent.ModifierFlags.option.rawValue | UInt(NX_DEVICERALTKEYMASK))
        for originalMods in [NSEvent.ModifierFlags.option, rightAltMask] {
            let translated = appKitMods(
                ghostty_surface_key_translation_mods(surface, ghosttyMods(originalMods)),
                fallback: originalMods
            )
            XCTAssertFalse(translated.contains(.option), "macos-option-as-alt should strip .option for text translation")
            XCTAssertTrue(
                TreemuxGhosttyTextInputRouting.shouldBypassTextInputForAlt(
                    originalModifiers: originalMods,
                    translationModifiers: translated
                )
            )

            let optionM = NSEvent.keyEvent(
                with: .keyDown,
                location: .zero,
                modifierFlags: originalMods,
                timestamp: 1.0,
                windowNumber: window.windowNumber,
                context: nil,
                characters: "µ",
                charactersIgnoringModifiers: "m",
                isARepeat: false,
                keyCode: 46 // kVK_ANSI_M
            )!
            let keyEvent = optionM.ghosttyKeyEvent(GHOSTTY_ACTION_PRESS, translationMods: translated)
            XCTAssertNotEqual(keyEvent.mods.rawValue & GHOSTTY_MODS_ALT.rawValue, 0)
            XCTAssertEqual(keyEvent.consumed_mods.rawValue & GHOSTTY_MODS_ALT.rawValue, 0)
            XCTAssertEqual(keyEvent.consumed_mods.rawValue & GHOSTTY_MODS_ALT_RIGHT.rawValue, 0)
        }
    }
}
