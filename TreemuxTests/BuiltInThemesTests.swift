//
//  BuiltInThemesTests.swift
//  TreemuxTests
//
//  Pins the two shipped appearances (Swift literals, no YAML): identity,
//  validation, the light/dark/system mapping, and the contrast invariants
//  from docs/plans/2026-12-01-visual-refresh-light-dark-design.md §2.9.
//

import AppKit
import XCTest
@testable import Treemux

final class BuiltInThemesTests: XCTestCase {

    // MARK: - Identity

    func testAllContainsAllCuratedPresetsLightAndDark() {
        XCTAssertEqual(BuiltInThemes.all.count, ThemePreset.allCases.count * 2)
        XCTAssertTrue(BuiltInThemes.all.contains(BuiltInThemes.light))
        XCTAssertTrue(BuiltInThemes.all.contains(BuiltInThemes.dark))
        for preset in ThemePreset.allCases {
            XCTAssertTrue(BuiltInThemes.all.contains(BuiltInThemes.theme(for: .light, preset: preset)))
            XCTAssertTrue(BuiltInThemes.all.contains(BuiltInThemes.theme(for: .dark, preset: preset)))
        }
    }

    func testIDsAreStable() {
        XCTAssertEqual(BuiltInThemes.light.id, "treemux-light")
        XCTAssertEqual(BuiltInThemes.dark.id, "treemux-dark")
        XCTAssertEqual(BuiltInThemes.lightID, "treemux-light")
        XCTAssertEqual(BuiltInThemes.darkID, "treemux-dark")
        XCTAssertEqual(BuiltInThemes.light.appearance, .light)
        XCTAssertEqual(BuiltInThemes.dark.appearance, .dark)
    }

    func testBothBuiltInsValidate() throws {
        for theme in BuiltInThemes.all {
            XCTAssertNoThrow(try theme.validate(), "\(theme.id) must validate")
            XCTAssertEqual(theme.terminal.ansi.count, 16, theme.id)
        }
    }

    // MARK: - Appearance mapping

    func testForcedModesIgnoreTheSystemAppearance() throws {
        let aqua = try XCTUnwrap(NSAppearance(named: .aqua))
        let darkAqua = try XCTUnwrap(NSAppearance(named: .darkAqua))
        for system in [aqua, darkAqua] {
            XCTAssertEqual(BuiltInThemes.theme(for: .light, systemAppearance: system).id, "treemux-light")
            XCTAssertEqual(BuiltInThemes.theme(for: .dark, systemAppearance: system).id, "treemux-dark")
        }
        XCTAssertEqual(BuiltInThemes.theme(for: .light, systemAppearance: nil).id, "treemux-light")
        XCTAssertEqual(BuiltInThemes.theme(for: .dark, systemAppearance: nil).id, "treemux-dark")
    }

    func testSystemModeFollowsTheSystemAppearance() throws {
        let aqua = try XCTUnwrap(NSAppearance(named: .aqua))
        let darkAqua = try XCTUnwrap(NSAppearance(named: .darkAqua))
        XCTAssertEqual(BuiltInThemes.theme(for: .system, systemAppearance: aqua).id, "treemux-light")
        XCTAssertEqual(BuiltInThemes.theme(for: .system, systemAppearance: darkAqua).id, "treemux-dark")
        // No system appearance (headless / not yet resolved) counts as light.
        XCTAssertEqual(BuiltInThemes.theme(for: .system, systemAppearance: nil).id, "treemux-light")
        XCTAssertEqual(BuiltInThemes.resolveSystemAppearance(aqua), .light)
        XCTAssertEqual(BuiltInThemes.resolveSystemAppearance(darkAqua), .dark)
        XCTAssertEqual(BuiltInThemes.resolveSystemAppearance(nil), .light)
    }

    func testThemeAppearanceLookup() {
        XCTAssertEqual(BuiltInThemes.theme(for: ThemeAppearance.light).id, "treemux-light")
        XCTAssertEqual(BuiltInThemes.theme(for: ThemeAppearance.dark).id, "treemux-dark")
    }

    // MARK: - Overlay alpha ladder (§2.9.2)

    func testOverlayTokensShareOneAlphaLadderInBothAppearances() {
        for theme in BuiltInThemes.all {
            XCTAssertEqual(HexColor.alphaByte(theme.ui.control), 0x08, "\(theme.id) control")
            XCTAssertEqual(HexColor.alphaByte(theme.ui.hover), 0x0D, "\(theme.id) hover")
            XCTAssertEqual(HexColor.alphaByte(theme.ui.selected), 0x14, "\(theme.id) selected")
            XCTAssertEqual(HexColor.alphaByte(theme.ui.pressed), 0x1F, "\(theme.id) pressed")
        }
    }

    func testSurfacesAreOpaqueHex() {
        for theme in BuiltInThemes.all {
            for (name, hex) in theme.ui.opaqueFields {
                XCTAssertTrue(HexColor.isValid(hex), "\(theme.id) \(name)")
                XCTAssertNil(HexColor.alphaByte(hex), "\(theme.id) \(name) must be opaque")
            }
        }
    }

    // MARK: - Text contrast (§2.9.3)

    /// The five readable surfaces: the four UI surfaces plus the terminal canvas.
    private func surfaces(of theme: Theme) -> [(name: String, hex: String)] {
        [
            ("window", theme.ui.window),
            ("sidebar", theme.ui.sidebar),
            ("raised", theme.ui.raised),
            ("elevated", theme.ui.elevated),
            ("pane", theme.ui.pane),
            ("terminal.background", theme.terminal.background),
        ]
    }

    func testTextSecondaryIsReadableOnEverySurface() {
        for theme in BuiltInThemes.all {
            for surface in surfaces(of: theme) {
                XCTAssertGreaterThanOrEqual(
                    ContrastMath.ratio(theme.ui.textSecondary, surface.hex), 4.5,
                    "\(theme.id): textSecondary on \(surface.name)")
            }
        }
    }

    func testTextMutedIsLegibleOnEverySurface() {
        for theme in BuiltInThemes.all {
            for surface in surfaces(of: theme) {
                XCTAssertGreaterThanOrEqual(
                    ContrastMath.ratio(theme.ui.textMuted, surface.hex), 3.0,
                    "\(theme.id): textMuted on \(surface.name)")
            }
        }
    }

    func testTextPrimaryIsReadableOnEverySurface() {
        for theme in BuiltInThemes.all {
            for surface in surfaces(of: theme) {
                XCTAssertGreaterThanOrEqual(
                    ContrastMath.ratio(theme.ui.textPrimary, surface.hex), 4.5,
                    "\(theme.id): textPrimary on \(surface.name)")
            }
        }
    }

    // MARK: - Accent pairs (§2.9.4)

    func testAccentIsReadableOnEverySurface() {
        for theme in BuiltInThemes.all {
            for surface in surfaces(of: theme) {
                XCTAssertGreaterThanOrEqual(
                    ContrastMath.ratio(theme.ui.accent, surface.hex), 4.5,
                    "\(theme.id): accent on \(surface.name)")
            }
        }
    }

    func testOnAccentReadsOnAccentSolid() {
        for theme in BuiltInThemes.all {
            XCTAssertGreaterThanOrEqual(
                ContrastMath.ratio(theme.ui.onAccent, theme.ui.accentSolid), 4.5, theme.id)
        }
    }

    func testAccentReadsOnAccentContainer() {
        for theme in BuiltInThemes.all {
            XCTAssertGreaterThanOrEqual(
                ContrastMath.ratio(theme.ui.accent, theme.ui.accentContainer), 4.5, theme.id)
        }
    }

    // MARK: - Semantic pairs (§2.9.5)

    func testSemanticColorsReadOnWindowAndOnTheirContainers() {
        let pairs: [(name: String, fg: KeyPath<ThemeUIColors, String>, bg: KeyPath<ThemeUIColors, String>)] = [
            ("success", \.success, \.successContainer),
            ("warning", \.warning, \.warningContainer),
            ("danger", \.danger, \.dangerContainer),
        ]
        for theme in BuiltInThemes.all {
            for pair in pairs {
                let fg = theme.ui[keyPath: pair.fg]
                XCTAssertGreaterThanOrEqual(
                    ContrastMath.ratio(fg, theme.ui.window), 4.5,
                    "\(theme.id): \(pair.name) on window")
                XCTAssertGreaterThanOrEqual(
                    ContrastMath.ratio(fg, theme.ui[keyPath: pair.bg]), 4.5,
                    "\(theme.id): \(pair.name) on \(pair.name)Container")
            }
        }
    }

    // MARK: - Surface separation (§2.9.6)

    /// The active tab segment must separate from the tab-bar track: light
    /// wears `raised` on an 8% track over the window; dark wears `raised` +
    /// 8% on a 5% track.
    func testActiveTabSegmentSeparatesFromTrack() {
        for theme in BuiltInThemes.all {
            let track = ContrastMath.composite(
                theme.appearance == .dark ? theme.ui.hover : theme.ui.selected,
                over: theme.ui.window
            )
            let segment: String
            if theme.appearance == .dark {
                segment = ContrastMath.composite(theme.ui.selected, over: theme.ui.raised)
            } else {
                segment = theme.ui.raised
            }
            XCTAssertGreaterThanOrEqual(ContrastMath.ratio(segment, track), 1.15, theme.id)
        }
    }

    func testHairlineSeparatesFromTerminalBackground() {
        for theme in BuiltInThemes.all {
            XCTAssertGreaterThanOrEqual(
                ContrastMath.ratio(theme.ui.hairline, theme.terminal.background), 1.20, theme.id)
        }
    }

    func testHoverOverlayIsVisibleOnSidebar() {
        for theme in BuiltInThemes.all {
            let hovered = ContrastMath.composite(theme.ui.hover, over: theme.ui.sidebar)
            XCTAssertGreaterThanOrEqual(
                ContrastMath.ratio(hovered, theme.ui.sidebar), 1.08, theme.id)
        }
    }

    func testSelectedOverlayIsVisibleOnSidebar() {
        for theme in BuiltInThemes.all {
            let selected = ContrastMath.composite(theme.ui.selected, over: theme.ui.sidebar)
            XCTAssertGreaterThanOrEqual(
                ContrastMath.ratio(selected, theme.ui.sidebar), 1.15, theme.id)
        }
    }

    // MARK: - Terminal (§2.9.7)

    func testLightPaletteIsReadableOnWhite() {
        let terminal = BuiltInThemes.light.terminal
        for (index, hex) in terminal.ansi.enumerated() {
            let ratio = ContrastMath.ratio(hex, terminal.background)
            XCTAssertGreaterThanOrEqual(ratio, 3.0, "ansi[\(index)] \(hex)")
            if index < 8 {
                XCTAssertGreaterThanOrEqual(ratio, 4.5, "ansi[\(index)] \(hex) (0-7)")
            }
        }
    }

    func testDarkPaletteIsReadableOnBackground() {
        let terminal = BuiltInThemes.dark.terminal
        for (index, hex) in terminal.ansi.enumerated() where index != 0 {
            XCTAssertGreaterThanOrEqual(
                ContrastMath.ratio(hex, terminal.background), 4.0, "ansi[\(index)] \(hex)")
        }
    }

    func testCursorReadsOnTerminalBackground() {
        for theme in BuiltInThemes.all {
            XCTAssertGreaterThanOrEqual(
                ContrastMath.ratio(theme.terminal.cursor, theme.terminal.background), 4.5, theme.id)
        }
    }

    func testSelectionTextReadsOnSelection() {
        for theme in BuiltInThemes.all {
            XCTAssertGreaterThanOrEqual(
                ContrastMath.ratio(theme.terminal.selectionText, theme.terminal.selection), 10, theme.id)
        }
    }

    // MARK: - ContrastMath

    func testContrastMathIsSymmetricAndBounded() {
        XCTAssertEqual(ContrastMath.ratio("#ffffff", "#ffffff"), 1.0)
        XCTAssertEqual(ContrastMath.ratio("#1f2328", "#eceef2"), ContrastMath.ratio("#eceef2", "#1f2328"))
        XCTAssertEqual(ContrastMath.luminance("#ffffff"), 1.0, accuracy: 1e-9)
        XCTAssertEqual(ContrastMath.luminance("#000000"), 0.0, accuracy: 1e-9)
        XCTAssertEqual(ContrastMath.ratio("#ffffff", "#000000"), 21.0, accuracy: 0.01)
    }

    func testCompositeBlendsOverlayOverBase() {
        // Fully opaque overlay replaces the base; fully transparent keeps it.
        XCTAssertEqual(ContrastMath.composite("#FF0000FF", over: "#00FF00"), "#FF0000")
        XCTAssertEqual(ContrastMath.composite("#FF000000", over: "#00FF00"), "#00FF00")
        // 50% of red over black lands on the mid-gray red.
        XCTAssertEqual(ContrastMath.composite("#FF000080", over: "#000000"), "#800000")
    }
}
