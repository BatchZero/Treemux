//
//  ThemeModelTests.swift
//  TreemuxTests
//
//  `Theme.validate()` against Swift literals: every built-in passes, and each
//  validation rule is pinned by a mutated copy of the light theme (no YAML —
//  themes are not user-editable anymore).
//

import XCTest
@testable import Treemux

final class ThemeModelTests: XCTestCase {

    // MARK: - Builders
    //
    // `ThemeUIColors` / `ThemeTerminalColors` only have `let` fields, so a
    // mutation is a memberwise rebuild from the existing value.

    private func ui(
        _ base: ThemeUIColors,
        window: String? = nil, sidebar: String? = nil, raised: String? = nil, pane: String? = nil,
        hairline: String? = nil, borderStrong: String? = nil,
        control: String? = nil, hover: String? = nil, selected: String? = nil, pressed: String? = nil,
        textPrimary: String? = nil, textSecondary: String? = nil, textMuted: String? = nil,
        accent: String? = nil, accentSolid: String? = nil, onAccent: String? = nil,
        accentContainer: String? = nil, onAccentContainer: String? = nil, focusRing: String? = nil,
        success: String? = nil, successContainer: String? = nil,
        warning: String? = nil, warningContainer: String? = nil,
        danger: String? = nil, dangerContainer: String? = nil
    ) -> ThemeUIColors {
        ThemeUIColors(
            window: window ?? base.window,
            sidebar: sidebar ?? base.sidebar,
            raised: raised ?? base.raised,
            pane: pane ?? base.pane,
            hairline: hairline ?? base.hairline,
            borderStrong: borderStrong ?? base.borderStrong,
            control: control ?? base.control,
            hover: hover ?? base.hover,
            selected: selected ?? base.selected,
            pressed: pressed ?? base.pressed,
            textPrimary: textPrimary ?? base.textPrimary,
            textSecondary: textSecondary ?? base.textSecondary,
            textMuted: textMuted ?? base.textMuted,
            accent: accent ?? base.accent,
            accentSolid: accentSolid ?? base.accentSolid,
            onAccent: onAccent ?? base.onAccent,
            accentContainer: accentContainer ?? base.accentContainer,
            onAccentContainer: onAccentContainer ?? base.onAccentContainer,
            focusRing: focusRing ?? base.focusRing,
            success: success ?? base.success,
            successContainer: successContainer ?? base.successContainer,
            warning: warning ?? base.warning,
            warningContainer: warningContainer ?? base.warningContainer,
            danger: danger ?? base.danger,
            dangerContainer: dangerContainer ?? base.dangerContainer
        )
    }

    private func terminal(
        _ base: ThemeTerminalColors,
        background: String? = nil,
        cursor: String? = nil,
        ansi: [String]? = nil
    ) -> ThemeTerminalColors {
        ThemeTerminalColors(
            foreground: base.foreground,
            background: background ?? base.background,
            cursor: cursor ?? base.cursor,
            cursorText: base.cursorText,
            selection: base.selection,
            selectionText: base.selectionText,
            ansi: ansi ?? base.ansi
        )
    }

    private func theme(
        base: Theme = BuiltInThemes.light,
        ui: ThemeUIColors? = nil,
        terminal: ThemeTerminalColors? = nil
    ) -> Theme {
        Theme(
            id: base.id,
            name: base.name,
            appearance: base.appearance,
            ui: ui ?? base.ui,
            terminal: terminal ?? base.terminal
        )
    }

    private func assertValidation(
        _ theme: Theme,
        throws expected: ThemeValidationError,
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        XCTAssertThrowsError(try theme.validate(), file: file, line: line) { error in
            XCTAssertEqual(error as? ThemeValidationError, expected, file: file, line: line)
        }
    }

    // MARK: - Acceptance

    func testBothBuiltInsValidate() {
        for builtIn in BuiltInThemes.all {
            XCTAssertNoThrow(try builtIn.validate(), builtIn.id)
        }
    }

    func testUnmodifiedCopyOfLightValidates() {
        XCTAssertNoThrow(try theme().validate())
    }

    // MARK: - ANSI count

    func testValidateRejectsWrongAnsiCount() {
        let fifteen = Array(BuiltInThemes.light.terminal.ansi.prefix(15))
        assertValidation(theme(terminal: terminal(BuiltInThemes.light.terminal, ansi: fifteen)),
                         throws: .wrongAnsiCount(15))

        let seventeen = BuiltInThemes.light.terminal.ansi + ["#123456"]
        assertValidation(theme(terminal: terminal(BuiltInThemes.light.terminal, ansi: seventeen)),
                         throws: .wrongAnsiCount(17))
    }

    // MARK: - Hex shape

    func testValidateRejectsBadHexInUIField() {
        assertValidation(theme(ui: ui(BuiltInThemes.light.ui, textPrimary: "#12G45Z")),
                         throws: .badHex(field: "ui.textPrimary", value: "#12G45Z"))
    }

    func testValidateRejectsBadHexInTerminalField() {
        assertValidation(theme(terminal: terminal(BuiltInThemes.light.terminal, cursor: "not-a-color")),
                         throws: .badHex(field: "terminal.cursor", value: "not-a-color"))
        assertValidation(theme(terminal: terminal(BuiltInThemes.light.terminal, background: "#12")),
                         throws: .badHex(field: "terminal.background", value: "#12"))
    }

    func testValidateRejectsEightDigitOpaqueField() {
        // Only the four overlay tokens may carry an alpha byte.
        assertValidation(theme(ui: ui(BuiltInThemes.light.ui, window: "#f6f7f9AA")),
                         throws: .badHex(field: "ui.window", value: "#f6f7f9AA"))
        assertValidation(theme(ui: ui(BuiltInThemes.light.ui, textPrimary: "#1f23281F")),
                         throws: .badHex(field: "ui.textPrimary", value: "#1f23281F"))
        assertValidation(theme(terminal: terminal(BuiltInThemes.light.terminal, background: "#ffffffFF")),
                         throws: .badHex(field: "terminal.background", value: "#ffffffFF"))
    }

    // MARK: - Overlay alpha ladder

    func testValidateRejectsOverlayWithWrongAlpha() {
        // selected's alpha (0x14) on hover (expects 0x0D).
        assertValidation(theme(ui: ui(BuiltInThemes.light.ui, hover: "#1F232814")),
                         throws: .overlayAlpha(field: "ui.hover", value: "#1F232814"))
        assertValidation(theme(ui: ui(BuiltInThemes.dark.ui, control: "#E6EDF31F")),
                         throws: .overlayAlpha(field: "ui.control", value: "#E6EDF31F"))
    }

    func testValidateRejectsSixDigitOverlay() {
        assertValidation(theme(ui: ui(BuiltInThemes.light.ui, hover: "#1F2328")),
                         throws: .badHex(field: "ui.hover", value: "#1F2328"))
        assertValidation(theme(ui: ui(BuiltInThemes.light.ui, pressed: "#1F2")),
                         throws: .badHex(field: "ui.pressed", value: "#1F2"))
    }

    func testValidateChecksOpaqueFieldsBeforeOverlays() {
        // Both are invalid; the opaque field wins because it is checked first.
        assertValidation(
            theme(ui: ui(BuiltInThemes.light.ui, hover: "#1F2328", accent: "oops")),
            throws: .badHex(field: "ui.accent", value: "oops")
        )
    }

    // MARK: - HexColor helper

    func testHexValidatorAcceptsThreeSixEight() {
        XCTAssertTrue(HexColor.isValid("#FFF"))
        XCTAssertTrue(HexColor.isValid("#FFFFFF"))
        XCTAssertTrue(HexColor.isValid("#FFFFFF1A"))
        XCTAssertTrue(HexColor.isValid("418ADE"))
        XCTAssertTrue(HexColor.isValid("#1F23280D"))
        XCTAssertFalse(HexColor.isValid("#GG0000"))
        XCTAssertFalse(HexColor.isValid("#FF"))
        XCTAssertFalse(HexColor.isValid("#FFFFFFFFFF"))
        XCTAssertFalse(HexColor.isValid(""))
    }

    func testAlphaByteOnlyForEightDigitHex() {
        XCTAssertEqual(HexColor.alphaByte("#1F23280D"), 0x0D)
        XCTAssertEqual(HexColor.alphaByte("E6EDF31F"), 0x1F)
        XCTAssertNil(HexColor.alphaByte("#FFFFFF"))
        XCTAssertNil(HexColor.alphaByte("#FFF"))
        XCTAssertNil(HexColor.alphaByte("#1F2328ZZ"))
    }
}
