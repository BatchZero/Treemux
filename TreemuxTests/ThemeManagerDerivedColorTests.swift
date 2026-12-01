//
//  ThemeManagerDerivedColorTests.swift
//  TreemuxTests
//
//  Derived palette accessors resolved from the active built-in theme.
//

import AppKit
import SwiftUI
import XCTest
@testable import Treemux

@MainActor
final class ThemeManagerDerivedColorTests: XCTestCase {

    private func makeManager(_ theme: Theme) -> ThemeManager {
        ThemeManager(appearance: theme.appearance == .dark ? .dark : .light,
                     systemAppearance: NSAppearance(named: .aqua))
    }

    func testAnsiColorMatchesThemePalette() {
        for builtIn in BuiltInThemes.all {
            let manager = makeManager(builtIn)
            for (index, hex) in builtIn.terminal.ansi.enumerated() {
                XCTAssertEqual(manager.ansiColor(index), Color(hex: hex), "\(builtIn.id) ansi[\(index)]")
            }
        }
    }

    func testAnsiColorOutOfBoundsFallsBackToTextPrimary() {
        let manager = makeManager(BuiltInThemes.light)
        XCTAssertEqual(manager.ansiColor(999), manager.textPrimary)
        XCTAssertEqual(manager.ansiColor(-1), manager.textPrimary)
        XCTAssertEqual(manager.ansiColor(16), manager.textPrimary)
    }

    func testFileIconTintRoles() {
        for builtIn in BuiltInThemes.all {
            let manager = makeManager(builtIn)
            XCTAssertEqual(manager.fileIconTint(.folder), manager.accentColor, builtIn.id)
            XCTAssertEqual(manager.fileIconTint(.muted), manager.textSecondary, builtIn.id)
        }
    }

    func testSurfaceAliasesResolveToTheirTokens() {
        let manager = makeManager(BuiltInThemes.dark)
        XCTAssertEqual(manager.dividerColor, manager.hairlineColor)
        XCTAssertEqual(manager.paneHeaderBackground, manager.paneBackground)
        XCTAssertEqual(manager.tabBarBackground, manager.windowBackground)
        XCTAssertEqual(manager.sidebarForeground, manager.textPrimary)
    }
}
