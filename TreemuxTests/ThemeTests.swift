//
//  ThemeTests.swift
//  TreemuxTests
//
//  ThemeManager against the two built-in appearances: light is the default,
//  setAppearance switches every window and posts once, and .system resolves
//  from the injected NSAppearance.
//

import AppKit
import Combine
import SwiftUI
import XCTest
@testable import Treemux

@MainActor
final class ThemeTests: XCTestCase {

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

    private var aqua: NSAppearance { NSAppearance(named: .aqua)! }
    private var darkAqua: NSAppearance { NSAppearance(named: .darkAqua)! }

    private func makeManager(_ mode: AppearanceMode, system: NSAppearance? = nil) -> ThemeManager {
        ThemeManager(appearance: mode, systemAppearance: system ?? aqua)
    }

    func testDefaultsToLight() {
        let manager = makeManager(.light)
        XCTAssertEqual(manager.activeTheme.id, "treemux-light")
        XCTAssertEqual(manager.activeTheme, BuiltInThemes.light)
        XCTAssertEqual(manager.appearance, .light)
    }

    func testForcedDarkResolvesToDark() {
        let manager = makeManager(.dark, system: darkAqua)
        XCTAssertEqual(manager.activeTheme.id, "treemux-dark")
        // The system appearance never leaks into a forced mode.
        let forcedLight = makeManager(.light, system: darkAqua)
        XCTAssertEqual(forcedLight.activeTheme.id, "treemux-light")
    }

    func testSetAppearanceSwitchesToDarkAndPostsOnce() {
        let manager = makeManager(.light)
        var posts: [Theme] = []
        let sub = NotificationCenter.default.publisher(for: .themeDidChange).sink { note in
            if let theme = note.object as? Theme { posts.append(theme) }
        }
        defer { sub.cancel() }

        manager.setAppearance(.dark)

        XCTAssertEqual(manager.activeTheme.id, "treemux-dark")
        XCTAssertEqual(manager.activeTheme, BuiltInThemes.dark)
        XCTAssertEqual(manager.appearance, .dark)
        XCTAssertEqual(posts.map(\.id), ["treemux-dark"],
                       "exactly one .themeDidChange, carrying the new Theme as object")
    }

    func testSettingTheSameModeDoesNotPost() {
        let manager = makeManager(.light)
        var posts = 0
        let sub = NotificationCenter.default.publisher(for: .themeDidChange).sink { _ in posts += 1 }
        defer { sub.cancel() }

        manager.setAppearance(.light)

        XCTAssertEqual(posts, 0, "no color change -> no notification")
        XCTAssertEqual(manager.activeTheme.id, "treemux-light")
        XCTAssertEqual(manager.appearance, .light)
    }

    func testSystemModeResolvesFromTheInjectedAppearance() {
        let dark = makeManager(.system, system: darkAqua)
        XCTAssertEqual(dark.activeTheme.id, "treemux-dark")
        XCTAssertEqual(dark.appearance, .system)

        let light = makeManager(.system, system: aqua)
        XCTAssertEqual(light.activeTheme.id, "treemux-light")
        XCTAssertEqual(light.appearance, .system)

        let unresolved = ThemeManager(appearance: .system, systemAppearance: nil)
        XCTAssertEqual(unresolved.activeTheme.id, "treemux-light")
    }

    func testWindowAppearanceIsNilForSystemAndPinnedForForcedModes() {
        XCTAssertNil(makeManager(.system, system: darkAqua).windowAppearance)

        let light = makeManager(.light, system: darkAqua)
        XCTAssertEqual(light.windowAppearance?.name, .aqua)

        let dark = makeManager(.dark, system: aqua)
        XCTAssertEqual(dark.windowAppearance?.name, .darkAqua)
    }

    func testCurrentAppearanceReflectsTheLastSetMode() {
        XCTAssertNil(ThemeManager.currentAppearance)

        let manager = makeManager(.light)
        XCTAssertEqual(ThemeManager.currentAppearance, .light)

        manager.setAppearance(.dark)
        XCTAssertEqual(ThemeManager.currentAppearance, .dark)

        manager.setAppearance(.system)
        XCTAssertEqual(ThemeManager.currentAppearance, .system)
    }

    func testResolvedColorsFollowTheActiveTheme() {
        let manager = makeManager(.dark)
        XCTAssertEqual(manager.windowBackground, Color(hex: BuiltInThemes.dark.ui.window))
        XCTAssertEqual(manager.sidebarBackground, Color(hex: BuiltInThemes.dark.ui.sidebar))
        manager.setAppearance(.light)
        XCTAssertEqual(manager.windowBackground, Color(hex: BuiltInThemes.light.ui.window))
        XCTAssertEqual(manager.sidebarBackground, Color(hex: BuiltInThemes.light.ui.sidebar))
    }
}
