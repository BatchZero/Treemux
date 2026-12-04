//
//  TreemuxKeyboardShortcutsTests.swift
//  TreemuxTests
//

import XCTest
@testable import Treemux

final class TreemuxKeyboardShortcutsTests: XCTestCase {

    // MARK: - Default Shortcut Integrity

    func testAllDefaultShortcutsAreUnique() {
        var seen: [StoredShortcut: ShortcutAction] = [:]
        for action in ShortcutAction.allCases {
            guard let shortcut = action.defaultShortcut else { continue }
            if let existing = seen[shortcut] {
                XCTFail("Duplicate default shortcut \(shortcut.displayString) between \(existing) and \(action)")
            }
            seen[shortcut] = action
        }
    }

    func testNoDefaultShortcutCollidesWithReservedShortcuts() {
        for action in ShortcutAction.allCases {
            guard let shortcut = action.defaultShortcut else { continue }
            XCTAssertNil(
                TreemuxKeyboardShortcuts.reservedConflict(for: shortcut),
                "Default shortcut \(shortcut.displayString) for \(action) collides with a reserved shortcut"
            )
        }
    }

    func testSplitRightAndSplitDownDefaultsAreSwappedToStandardBindings() {
        XCTAssertEqual(
            ShortcutAction.splitVertical.defaultShortcut,
            StoredShortcut(key: "d", command: true, shift: false, option: false, control: false)
        )
        XCTAssertEqual(
            ShortcutAction.splitHorizontal.defaultShortcut,
            StoredShortcut(key: "d", command: true, shift: true, option: false, control: false)
        )
    }

    func testOptimizedConflictFreeDefaults() {
        // Split Best Fit avoids macOS Dock hiding (⌥⌘D) and Dictionary Look Up (⌃⌘D).
        XCTAssertEqual(
            ShortcutAction.splitBestFit.defaultShortcut,
            StoredShortcut(key: "d", command: true, shift: true, option: true, control: false)
        )
        // Reopen Closed Pane uses universal ⇧⌘T; New File Browser Tab uses ⇧⌘E.
        XCTAssertEqual(
            ShortcutAction.reopenClosedPane.defaultShortcut,
            StoredShortcut(key: "t", command: true, shift: true, option: false, control: false)
        )
        XCTAssertEqual(
            ShortcutAction.newFileBrowserTab.defaultShortcut,
            StoredShortcut(key: "e", command: true, shift: true, option: false, control: false)
        )
        // Balance Splits aligns with Ghostty's ⌃⌘=.
        XCTAssertEqual(
            ShortcutAction.balanceSplits.defaultShortcut,
            StoredShortcut(key: "=", command: true, shift: false, option: false, control: true)
        )
        // Open Project (⌘O) and Reset Terminal Font Size (⌘0) remain distinct.
        XCTAssertNotEqual(
            ShortcutAction.openProject.defaultShortcut,
            ShortcutAction.terminalFontSizeReset.defaultShortcut
        )
    }

    // MARK: - Conflict Detection & Resolution

    func testSetShortcutRejectsReservedAppAndSystemShortcuts() {
        var settings = AppSettings()

        let reservedCandidates = [
            StoredShortcut(key: "q", command: true, shift: false, option: false, control: false),
            StoredShortcut(key: "c", command: true, shift: false, option: false, control: false),
            StoredShortcut(key: "s", command: true, shift: false, option: false, control: false),
            StoredShortcut(key: "d", command: true, shift: false, option: true, control: false),
            StoredShortcut(key: "d", command: true, shift: false, option: false, control: true),
        ]

        for candidate in reservedCandidates {
            let result = TreemuxKeyboardShortcuts.setShortcut(candidate, for: .splitLeft, in: &settings)
            guard case .rejected = result else {
                return XCTFail("Expected \(candidate.displayString) to be rejected as reserved")
            }
            XCTAssertNil(TreemuxKeyboardShortcuts.effectiveShortcut(for: .splitLeft, in: settings))
        }
    }

    func testSetShortcutReassignsFromExistingActionAndDisablesPreviousOwner() {
        var settings = AppSettings()
        let cmdT = StoredShortcut(key: "t", command: true, shift: false, option: false, control: false)

        let result = TreemuxKeyboardShortcuts.setShortcut(cmdT, for: .splitLeft, in: &settings)
        XCTAssertEqual(result, .reassigned(from: .newTab))
        XCTAssertEqual(TreemuxKeyboardShortcuts.effectiveShortcut(for: .splitLeft, in: settings), cmdT)
        XCTAssertNil(TreemuxKeyboardShortcuts.effectiveShortcut(for: .newTab, in: settings))
        XCTAssertEqual(TreemuxKeyboardShortcuts.state(for: .newTab, in: settings), .disabled)
    }

    func testResetShortcutAlwaysRestoresDefaultEvenWhenEarlierActionClaimsIt() {
        var settings = AppSettings()
        let cmdZero = StoredShortcut(key: "0", command: true, shift: false, option: false, control: false)

        // openProject precedes terminalFontSizeReset in ShortcutAction.allCases.
        let assignResult = TreemuxKeyboardShortcuts.setShortcut(cmdZero, for: .openProject, in: &settings)
        XCTAssertEqual(assignResult, .reassigned(from: .terminalFontSizeReset))
        XCTAssertNil(TreemuxKeyboardShortcuts.effectiveShortcut(for: .terminalFontSizeReset, in: settings))

        // Resetting terminalFontSizeReset must restore ⌘0 and displace openProject.
        let displaced = TreemuxKeyboardShortcuts.resetShortcut(for: .terminalFontSizeReset, in: &settings)
        XCTAssertEqual(displaced, .openProject)
        XCTAssertEqual(TreemuxKeyboardShortcuts.effectiveShortcut(for: .terminalFontSizeReset, in: settings), cmdZero)
        XCTAssertNil(TreemuxKeyboardShortcuts.effectiveShortcut(for: .openProject, in: settings))
    }

    func testNormalizedOverridesDropsPersistedReservedShortcuts() {
        let cmdQ = StoredShortcut(key: "q", command: true, shift: false, option: false, control: false)
        let normalized = TreemuxKeyboardShortcuts.normalizedOverrides([
            ShortcutAction.splitLeft.rawValue: ShortcutOverride(shortcut: cmdQ),
        ])
        XCTAssertNil(normalized[ShortcutAction.splitLeft.rawValue])
    }

    func testDisableShortcutOnDefaultNilActionDoesNotPersistRedundantOverride() {
        var settings = AppSettings()
        TreemuxKeyboardShortcuts.disableShortcut(for: .splitLeft, in: &settings)
        XCTAssertNil(settings.shortcutOverrides[ShortcutAction.splitLeft.rawValue])
        XCTAssertEqual(TreemuxKeyboardShortcuts.state(for: .splitLeft, in: settings), .default)
    }

    // MARK: - Display & KeyCap Helpers

    func testKeyCapTokensKeepMultiCharacterKeysIntact() {
        let tabShortcut = StoredShortcut(key: "\t", command: true, shift: false, option: true, control: false)
        XCTAssertEqual(tabShortcut.keyCapTokens, ["⌥", "⌘", "TAB"])

        let spaceShortcut = StoredShortcut(key: " ", command: false, shift: true, option: true, control: true)
        XCTAssertEqual(spaceShortcut.keyCapTokens, ["⌃", "⌥", "⇧", "SPACE"])

        let splitDown = StoredShortcut(key: "d", command: true, shift: true, option: false, control: false)
        XCTAssertEqual(splitDown.keyCapTokens, ["⇧", "⌘", "D"])
    }

    func testHelpTextOmitsParenthesesWhenShortcutIsDisabled() {
        var settings = AppSettings()
        XCTAssertEqual(
            TreemuxKeyboardShortcuts.helpText(title: "Split Right", action: .splitVertical, in: settings),
            "Split Right (⌘D)"
        )
        TreemuxKeyboardShortcuts.disableShortcut(for: .splitVertical, in: &settings)
        XCTAssertEqual(
            TreemuxKeyboardShortcuts.helpText(title: "Split Right", action: .splitVertical, in: settings),
            "Split Right"
        )
    }

    // MARK: - Ghostty Keybind Unbinds

    func testGhosttyKeybindLinesUnbindManagedShortcuts() {
        let lines = GhosttyTerminalConfig.keybindLines()
        XCTAssertTrue(lines.contains("keybind = super+d=unbind"))
        XCTAssertTrue(lines.contains("keybind = super+shift+d=unbind"))
        XCTAssertTrue(lines.contains("keybind = super+equal=unbind"))
        XCTAssertTrue(lines.contains("keybind = super+plus=unbind"))
        XCTAssertTrue(lines.contains("keybind = super+minus=unbind"))
        XCTAssertTrue(lines.contains("keybind = super+zero=unbind"))
        XCTAssertTrue(lines.contains("keybind = super+comma=unbind"))
        XCTAssertTrue(lines.contains("keybind = super+shift+p=unbind"))
        XCTAssertTrue(lines.contains("keybind = super+ctrl+equal=unbind"))
    }
}
