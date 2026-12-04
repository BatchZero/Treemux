//
//  ShortcutAction.swift
//  Treemux
//

import Foundation

// MARK: - Shortcut Category

enum ShortcutCategory: String, CaseIterable, Hashable, Identifiable {
    case general
    case tabs
    case panes
    case window

    var id: String { rawValue }

    var title: String {
        switch self {
        case .general: return "General"
        case .tabs: return "Tabs"
        case .panes: return "Panes"
        case .window: return "Window"
        }
    }
}

// MARK: - Shortcut Action

/// Note: rawValues are persisted in `AppSettings.shortcutOverrides` keys.
/// Renaming a case orphans existing user overrides — never rename without
/// a migration.
enum ShortcutAction: String, CaseIterable, Hashable, Identifiable {
    case openSettings
    case commandPalette
    case toggleSidebar
    case openProject
    case newTab
    case newFileBrowserTab
    case closeTab
    case nextTab
    case previousTab
    case splitHorizontal
    case splitVertical
    case splitBestFit
    case splitLeft
    case splitUp
    case balanceSplits
    case movePaneToNewTab
    case closeOtherPanes
    case closePane
    case focusNextPane
    case focusPreviousPane
    case zoomPane
    case reopenClosedPane
    case terminalFontSizeIncrease
    case terminalFontSizeDecrease
    case terminalFontSizeReset

    var id: String { rawValue }

    var category: ShortcutCategory {
        switch self {
        case .openSettings, .commandPalette, .toggleSidebar, .openProject:
            return .general
        case .newTab, .newFileBrowserTab, .closeTab, .nextTab, .previousTab:
            return .tabs
        case .splitHorizontal, .splitVertical, .splitBestFit, .splitLeft, .splitUp,
             .balanceSplits, .movePaneToNewTab, .closeOtherPanes, .closePane,
             .focusNextPane, .focusPreviousPane, .zoomPane, .reopenClosedPane:
            return .panes
        case .terminalFontSizeIncrease,
             .terminalFontSizeDecrease,
             .terminalFontSizeReset:
            return .window
        }
    }

    var title: String {
        switch self {
        case .openSettings: return "Settings"
        case .commandPalette: return "Command Palette"
        case .toggleSidebar: return "Toggle Sidebar"
        case .openProject: return "Open Project"
        case .newTab: return "New Tab"
        case .newFileBrowserTab: return "New File Browser Tab"
        case .closeTab: return "Close Tab"
        case .nextTab: return "Next Tab"
        case .previousTab: return "Previous Tab"
        case .splitHorizontal: return "Split Down"
        case .splitVertical: return "Split Right"
        case .splitBestFit: return "Split Best Fit"
        case .splitLeft: return "Split Left"
        case .splitUp: return "Split Up"
        case .balanceSplits: return "Balance Splits"
        case .movePaneToNewTab: return "Move Pane to New Tab"
        case .closeOtherPanes: return "Close Other Panes"
        case .closePane: return "Close Pane"
        case .focusNextPane: return "Next Pane"
        case .focusPreviousPane: return "Previous Pane"
        case .zoomPane: return "Zoom Pane"
        case .reopenClosedPane: return "Reopen Closed Pane"
        case .terminalFontSizeIncrease: return "Increase Terminal Font Size"
        case .terminalFontSizeDecrease: return "Decrease Terminal Font Size"
        case .terminalFontSizeReset: return "Reset Terminal Font Size"
        }
    }

    var subtitle: String {
        switch self {
        case .openSettings: return "Open the Treemux settings panel."
        case .commandPalette: return "Search and run commands."
        case .toggleSidebar: return "Show or hide the project sidebar."
        case .openProject: return "Open a directory as a project."
        case .newTab: return "Create a new terminal tab."
        case .newFileBrowserTab: return "Create a new file browser tab for the selected worktree."
        case .closeTab: return "Close the current tab."
        case .nextTab: return "Switch to the next tab."
        case .previousTab: return "Switch to the previous tab."
        case .splitHorizontal: return "Split the focused pane downward."
        case .splitVertical: return "Split the focused pane to the right."
        case .splitBestFit: return "Automatically split the focused pane along its longer edge."
        case .splitLeft: return "Split the focused pane to the left."
        case .splitUp: return "Split the focused pane upward."
        case .balanceSplits: return "Evenly resize all panes in the current tab."
        case .movePaneToNewTab: return "Detach the focused pane into its own terminal tab."
        case .closeOtherPanes: return "Close every pane in the current tab except the focused one."
        case .closePane: return "Close the focused pane."
        case .focusNextPane: return "Move focus to the next pane."
        case .focusPreviousPane: return "Move focus to the previous pane."
        case .zoomPane: return "Zoom or unzoom the focused pane."
        case .reopenClosedPane: return "Bring back the pane you closed most recently, with its process. Available for a minute after closing."
        case .terminalFontSizeIncrease: return "Make terminal text larger across all displays."
        case .terminalFontSizeDecrease: return "Make terminal text smaller across all displays."
        case .terminalFontSizeReset: return "Restore terminal font size to the default offset."
        }
    }

    var defaultShortcut: StoredShortcut? {
        switch self {
        case .openSettings:
            return StoredShortcut(key: ",", command: true, shift: false, option: false, control: false)
        case .commandPalette:
            return StoredShortcut(key: "p", command: true, shift: true, option: false, control: false)
        case .toggleSidebar:
            return StoredShortcut(key: "b", command: true, shift: false, option: false, control: false)
        case .openProject:
            return StoredShortcut(key: "o", command: true, shift: false, option: false, control: false)
        case .newTab:
            return StoredShortcut(key: "t", command: true, shift: false, option: false, control: false)
        case .newFileBrowserTab:
            return StoredShortcut(key: "t", command: true, shift: true, option: false, control: false)
        case .closeTab:
            return StoredShortcut(key: "w", command: true, shift: true, option: false, control: false)
        case .nextTab:
            return StoredShortcut(key: "]", command: true, shift: true, option: false, control: false)
        case .previousTab:
            return StoredShortcut(key: "[", command: true, shift: true, option: false, control: false)
        case .splitHorizontal:
            return StoredShortcut(key: "d", command: true, shift: false, option: false, control: false)
        case .splitVertical:
            return StoredShortcut(key: "d", command: true, shift: true, option: false, control: false)
        case .splitBestFit:
            return StoredShortcut(key: "d", command: true, shift: false, option: true, control: false)
        case .splitLeft, .splitUp, .balanceSplits, .movePaneToNewTab, .closeOtherPanes:
            return nil
        case .closePane:
            return StoredShortcut(key: "w", command: true, shift: false, option: false, control: false)
        case .focusNextPane:
            return StoredShortcut(key: "]", command: true, shift: false, option: false, control: false)
        case .focusPreviousPane:
            return StoredShortcut(key: "[", command: true, shift: false, option: false, control: false)
        case .zoomPane:
            return StoredShortcut(key: "\r", command: true, shift: true, option: false, control: false)
        case .reopenClosedPane:
            // ⌘T / ⇧⌘T are taken (new tab / new file browser tab); Option keeps it in the family.
            return StoredShortcut(key: "t", command: true, shift: false, option: true, control: false)
        case .terminalFontSizeIncrease:
            return StoredShortcut(key: "=", command: true, shift: false, option: false, control: false)
        case .terminalFontSizeDecrease:
            return StoredShortcut(key: "-", command: true, shift: false, option: false, control: false)
        case .terminalFontSizeReset:
            return StoredShortcut(key: "0", command: true, shift: false, option: false, control: false)
        }
    }
}
