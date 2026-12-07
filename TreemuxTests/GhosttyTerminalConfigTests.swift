//
//  GhosttyTerminalConfigTests.swift
//  TreemuxTests
//
//  Ghostty config generation from `ThemeTerminalColors`: fixed core keys,
//  the 16-entry palette, the derived-palette flags and the line order.
//

import XCTest
@testable import Treemux

final class GhosttyTerminalConfigTests: XCTestCase {

    private func sampleColors() -> ThemeTerminalColors {
        ThemeTerminalColors(
            foreground: "#C5C8C6",
            background: "#111317",
            cursor: "#C5C8C6",
            cursorText: "#111317",
            selection: "#373B41",
            selectionText: "#C5C8C6",
            ansi: (0..<16).map { _ in "#1D1F21" }
        )
    }

    private func lines(appearance: ThemeAppearance, cursorStyle: String = "bar") -> [String] {
        GhosttyTerminalConfig.lines(for: sampleColors(), cursorStyle: cursorStyle, appearance: appearance)
    }

    private func paletteLines(_ lines: [String]) -> [String] {
        lines.filter { $0.hasPrefix("palette = ") }
    }

    // MARK: - Hex normalization

    func testNormalizeExpandsThreeDigit() {
        XCTAssertEqual(GhosttyHex.normalize("#FFF"), "#FFFFFF")
    }

    func testNormalizeStripsAlpha() {
        XCTAssertEqual(GhosttyHex.normalize("#11223344"), "#112233")
    }

    func testNormalizeAddsHash() {
        XCTAssertEqual(GhosttyHex.normalize("418ADE"), "#418ADE")
    }

    func testNormalizeUppercases() {
        XCTAssertEqual(GhosttyHex.normalize("#1f2328"), "#1F2328")
    }

    // MARK: - Core keys

    func testLinesContainCoreColorsInBothAppearances() {
        for appearance in [ThemeAppearance.light, .dark] {
            let lines = lines(appearance: appearance)
            XCTAssertTrue(lines.contains("background = #111317"), appearance.rawValue)
            XCTAssertTrue(lines.contains("foreground = #C5C8C6"), appearance.rawValue)
            XCTAssertTrue(lines.contains("cursor-color = #C5C8C6"), appearance.rawValue)
            XCTAssertTrue(lines.contains("selection-background = #373B41"), appearance.rawValue)
            XCTAssertTrue(lines.contains("cursor-style = bar"), appearance.rawValue)
            XCTAssertTrue(lines.contains("window-padding-x = 8"), appearance.rawValue)
            XCTAssertTrue(lines.contains("window-padding-y = 8"), appearance.rawValue)
        }
    }

    func testCursorTextAndSelectionForegroundAreAlwaysWritten() {
        // Both are non-optional now: Ghostty must never fall back to guessing
        // them, or the cursor block / selection would swallow the text under it.
        for appearance in [ThemeAppearance.light, .dark] {
            let lines = lines(appearance: appearance)
            XCTAssertTrue(lines.contains("cursor-text = #111317"), appearance.rawValue)
            XCTAssertTrue(lines.contains("selection-foreground = #C5C8C6"), appearance.rawValue)
        }
    }

    // MARK: - Palette

    func testLinesContainExactlySixteenPaletteEntries() {
        for appearance in [ThemeAppearance.light, .dark] {
            let lines = lines(appearance: appearance)
            XCTAssertEqual(paletteLines(lines).count, 16, appearance.rawValue)
            for i in 0..<16 {
                XCTAssertTrue(lines.contains("palette = \(i)=#1D1F21"),
                              "missing palette entry \(i)")
            }
        }
    }

    func testPaletteEntriesPrecedeTheDerivedPaletteFlags() {
        let lines = lines(appearance: .light)
        let lastPalette = lines.lastIndex { $0.hasPrefix("palette = ") }
        let generate = lines.firstIndex(of: "palette-generate = true")
        XCTAssertNotNil(lastPalette)
        XCTAssertNotNil(generate)
        XCTAssertLessThan(lastPalette!, generate!)
    }

    func testLinesGenerateTheExtendedPalette() {
        for appearance in [ThemeAppearance.light, .dark] {
            XCTAssertTrue(lines(appearance: appearance).contains("palette-generate = true"), appearance.rawValue)
        }
    }

    func testHarmoniousPaletteIsLightOnly() {
        XCTAssertTrue(lines(appearance: .light).contains("palette-harmonious = true"))
        XCTAssertFalse(lines(appearance: .dark).contains("palette-harmonious = true"))
    }

    // MARK: - Contrast floor

    func testLinesEnforceMinimumContrastThree() {
        // Ghostty replaces (not blends) colors below the threshold with pure
        // black/white, so the floor is a safety net for composite backgrounds
        // a static palette cannot predict (bright text over a filled TUI
        // block, tmux status bars), not a readability fix for the default
        // background — every built-in palette entry already clears it.
        XCTAssertEqual(GhosttyTerminalConfig.minimumContrast, "3.0")
        for appearance in [ThemeAppearance.light, .dark] {
            XCTAssertTrue(lines(appearance: appearance).contains("minimum-contrast = 3.0"), appearance.rawValue)
        }
    }

    // MARK: - Order

    func testCursorStyleIsTheLastLine() {
        XCTAssertEqual(lines(appearance: .light, cursorStyle: "block").last, "cursor-style = block")
        XCTAssertEqual(lines(appearance: .dark, cursorStyle: "underline").last, "cursor-style = underline")
    }

    func testNoDuplicateKeys() {
        let lines = lines(appearance: .light)
        let keys = lines.map { line in
            line.split(separator: "=", maxSplits: 1).first.map { String($0).trimmingCharacters(in: .whitespaces) } ?? line
        }
        // The 16 palette lines legitimately share one key; everything else is unique.
        var seen = Set<String>()
        for key in keys where key != "palette" {
            XCTAssertTrue(seen.insert(key).inserted, "duplicate config key \(key)")
        }
    }

    // MARK: - Built-in themes

    func testBuiltInThemesProduceNormalizedConfig() {
        for theme in BuiltInThemes.all {
            let lines = GhosttyTerminalConfig.lines(
                for: theme.terminal, cursorStyle: "bar", appearance: theme.appearance)
            XCTAssertTrue(lines.contains("background = \(GhosttyHex.normalize(theme.terminal.background))"))
            XCTAssertTrue(lines.contains("cursor-color = \(GhosttyHex.normalize(theme.terminal.cursor))"))
            XCTAssertEqual(paletteLines(lines).count, 16, theme.id)
        }
    }

    func testKeybindLinesUnbindSuperVForImagePaste() {
        XCTAssertTrue(GhosttyTerminalConfig.keybindLines().contains("keybind = super+v=unbind"))
    }

    func testLinesEnableMacOSOptionAsAlt() {
        for appearance in [ThemeAppearance.light, .dark] {
            XCTAssertTrue(
                lines(appearance: appearance).contains("macos-option-as-alt = true"),
                appearance.rawValue
            )
        }
    }
}
