//
//  CodeHighlightThemeTests.swift
//  TreemuxTests
//
//  Capture lookup over the theme-derived highlight table.
//

import SwiftUI
import XCTest
@testable import Treemux

final class CodeHighlightThemeTests: XCTestCase {
    private let ansi = Array(repeating: "#123456", count: 16)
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
    private var table: [String: Color] { CodeHighlightTheme.table(ansi: ansi, ui: ui) }

    func test_exactCaptureResolves() {
        XCTAssertNotNil(CodeHighlightTheme.color(forCapture: "keyword", in: table))
        XCTAssertNotNil(CodeHighlightTheme.color(forCapture: "string", in: table))
        XCTAssertNotNil(CodeHighlightTheme.color(forCapture: "comment", in: table))
    }

    func test_dottedCaptureFallsBackToPrefix() {
        // "keyword.function" has no exact entry -> falls back to "keyword"
        XCTAssertEqual(
            CodeHighlightTheme.color(forCapture: "keyword.function", in: table),
            CodeHighlightTheme.color(forCapture: "keyword", in: table)
        )
    }

    func test_unknownCaptureReturnsNil() {
        XCTAssertNil(CodeHighlightTheme.color(forCapture: "totally.unknown.capture", in: table))
    }

    func test_commentUsesTextSecondaryNotMuted() {
        // Code comments are readable copy in the editor, so they sit on
        // textSecondary (>= 4.5 on every surface); textMuted is for icons only.
        XCTAssertEqual(
            CodeHighlightTheme.color(forCapture: "comment", in: table),
            Color(hex: ui.textSecondary)
        )
        XCTAssertNotEqual(CodeHighlightTheme.color(forCapture: "comment", in: table),
                          Color(hex: ui.textMuted))
    }
}
