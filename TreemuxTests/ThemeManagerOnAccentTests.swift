//
//  ThemeManagerOnAccentTests.swift
//  TreemuxTests
//
//  Accent pair accessors resolved from the active built-in theme.
//

import AppKit
import SwiftUI
import XCTest
@testable import Treemux

@MainActor
final class ThemeManagerOnAccentTests: XCTestCase {

    private var savedAppAppearance: NSAppearance?

    override func setUp() async throws {
        ThemeManager._resetForTesting()
        savedAppAppearance = NSApp?.appearance
    }

    override func tearDown() async throws {
        // setAppearance pins NSApp.appearance for forced modes; hand it back.
        NSApp?.appearance = savedAppAppearance
        ThemeManager._resetForTesting()
    }

    private func makeManager(_ mode: AppearanceMode, preset: ThemePreset = .studio) -> ThemeManager {
        ThemeManager(appearance: mode, preset: preset, systemAppearance: NSAppearance(named: .aqua))
    }

    func testOnAccentColorMatchesThemeUI() {
        for builtIn in BuiltInThemes.all {
            let manager = makeManager(builtIn.appearance == .dark ? .dark : .light, preset: builtIn.preset)
            XCTAssertEqual(manager.onAccentColor, Color(hex: manager.activeTheme.ui.onAccent), builtIn.id)
            XCTAssertEqual(manager.accentSolidColor, Color(hex: manager.activeTheme.ui.accentSolid), builtIn.id)
            XCTAssertEqual(manager.onAccentContainerColor,
                           Color(hex: manager.activeTheme.ui.onAccentContainer), builtIn.id)
        }
    }

    func testAccentColorsFollowSetAppearance() {
        let manager = makeManager(.light)
        XCTAssertEqual(manager.accentColor, Color(hex: BuiltInThemes.light.ui.accent))
        manager.setAppearance(.dark)
        XCTAssertEqual(manager.accentColor, Color(hex: BuiltInThemes.dark.ui.accent))
        XCTAssertEqual(manager.accentContainerColor, Color(hex: BuiltInThemes.dark.ui.accentContainer))
        XCTAssertEqual(manager.focusRingColor, Color(hex: BuiltInThemes.dark.ui.focusRing))
    }
}
