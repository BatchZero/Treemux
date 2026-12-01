//
//  CodeHighlightThemeThemingTests.swift
//  TreemuxTests
//
//  Role → hex resolution from the theme's ANSI palette and UI tokens.
//

import SwiftUI
import XCTest
@testable import Treemux

final class CodeHighlightThemeThemingTests: XCTestCase {

    // 16 distinct ansi hexes so each index is identifiable by value.
    private let ansi = [
        "#000000", "#010101", "#020202", "#030303",
        "#040404", "#050505", "#060606", "#070707",
        "#080808", "#090909", "#0A0A0A", "#0B0B0B",
        "#0C0C0C", "#0D0D0D", "#0E0E0E", "#0F0F0F"
    ]
    private let ui = ThemeUIColors(
        window: "#111111", sidebar: "#121212", raised: "#191919", pane: "#131313",
        hairline: "#181818", borderStrong: "#1A1A1A",
        control: "#FFFFFF08", hover: "#FFFFFF0D", selected: "#FFFFFF14", pressed: "#FFFFFF1F",
        textPrimary: "#AAAAAA", textSecondary: "#BBBBBB", textMuted: "#CCCCCC",
        accent: "#AA0000", accentSolid: "#AA0002", onAccent: "#FFFFFF",
        accentContainer: "#1B1B1B", onAccentContainer: "#AA0003", focusRing: "#AA0004",
        success: "#00AA00", successContainer: "#1C1C1C",
        warning: "#AAAA00", warningContainer: "#1D1D1D",
        danger: "#AA0000", dangerContainer: "#1E1E1E")

    func testResolvedHexMapsRolesToAnsiAndUI() {
        let map = CodeHighlightTheme.resolvedHex(ansi: ansi, ui: ui)
        XCTAssertEqual(map["keyword"], ansi[5])
        XCTAssertEqual(map["operator"], ansi[5])
        XCTAssertEqual(map["string"], ansi[2])
        XCTAssertEqual(map["number"], ansi[3])
        XCTAssertEqual(map["constant"], ansi[3])
        XCTAssertEqual(map["boolean"], ansi[3])
        XCTAssertEqual(map["function"], ansi[4])
        XCTAssertEqual(map["type"], ansi[6])
        XCTAssertEqual(map["attribute"], ansi[6])
        XCTAssertEqual(map["label"], ansi[3])
        XCTAssertEqual(map["tag"], ansi[5])
        XCTAssertEqual(map["comment"], ui.textSecondary)
        XCTAssertEqual(map["variable"], ui.textPrimary)
        XCTAssertEqual(map["property"], ui.textPrimary)
        XCTAssertEqual(map["punctuation"], ui.textSecondary)
    }

    func testCommentIsTextSecondaryForBothBuiltIns() {
        for theme in BuiltInThemes.all {
            let map = CodeHighlightTheme.resolvedHex(ansi: theme.terminal.ansi, ui: theme.ui)
            XCTAssertEqual(map["comment"], theme.ui.textSecondary, theme.id)
            XCTAssertNotEqual(map["comment"], theme.ui.textMuted, theme.id)
        }
    }

    func testMatchLongestPrefix() {
        let table = ["keyword": "K", "keyword.function": "KF"]
        XCTAssertEqual(CodeHighlightTheme.match(capture: "keyword.function", in: table), "KF")
        XCTAssertEqual(CodeHighlightTheme.match(capture: "keyword.return", in: table), "K")
        XCTAssertEqual(CodeHighlightTheme.match(capture: "string", in: table), nil)
    }

    func testTableProducesColorsForKnownCaptures() {
        let table = CodeHighlightTheme.table(ansi: ansi, ui: ui)
        XCTAssertEqual(table["keyword"], Color(hex: ansi[5]))
        XCTAssertEqual(table["comment"], Color(hex: ui.textSecondary))
        XCTAssertNotNil(CodeHighlightTheme.color(forCapture: "string.special", in: table))
    }
}
