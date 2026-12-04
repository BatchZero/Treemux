//
//  TreemuxKeyboardShortcuts.swift
//  Treemux
//

import Foundation

// MARK: - Shortcut State & Conflict Types

enum ShortcutState: Equatable {
    case `default`
    case custom
    case disabled
}

/// Fixed app menu or macOS global shortcut that cannot be assigned to a custom action.
struct ReservedShortcutConflict: Equatable {
    let shortcut: StoredShortcut
    let ownerTitleKey: String

    var localizedOwnerTitle: String {
        L10n.localized(ownerTitleKey)
    }
}

/// Outcome of assigning a shortcut to a `ShortcutAction`.
enum ShortcutAssignmentResult: Equatable {
    case assigned
    case reassigned(from: ShortcutAction)
    case rejected(ReservedShortcutConflict)
}

// MARK: - Keyboard Shortcuts Manager

enum TreemuxKeyboardShortcuts {

    /// Fixed AppKit menu items and macOS system-wide shortcuts that must not be
    /// bound to customizable actions.
    static let reservedShortcuts: [ReservedShortcutConflict] = [
        // Fixed App / Edit / Window menu bindings in AppDelegate.buildMainMenu()
        ReservedShortcutConflict(
            shortcut: StoredShortcut(key: "q", command: true, shift: false, option: false, control: false),
            ownerTitleKey: "Quit Treemux"
        ),
        ReservedShortcutConflict(
            shortcut: StoredShortcut(key: "q", command: true, shift: false, option: true, control: false),
            ownerTitleKey: "Quit and Terminate All"
        ),
        ReservedShortcutConflict(
            shortcut: StoredShortcut(key: "h", command: true, shift: false, option: false, control: false),
            ownerTitleKey: "Hide Treemux"
        ),
        ReservedShortcutConflict(
            shortcut: StoredShortcut(key: "h", command: true, shift: false, option: true, control: false),
            ownerTitleKey: "Hide Others"
        ),
        ReservedShortcutConflict(
            shortcut: StoredShortcut(key: "m", command: true, shift: false, option: false, control: false),
            ownerTitleKey: "Minimize"
        ),
        ReservedShortcutConflict(
            shortcut: StoredShortcut(key: "z", command: true, shift: false, option: false, control: false),
            ownerTitleKey: "Undo"
        ),
        ReservedShortcutConflict(
            shortcut: StoredShortcut(key: "z", command: true, shift: true, option: false, control: false),
            ownerTitleKey: "Redo"
        ),
        ReservedShortcutConflict(
            shortcut: StoredShortcut(key: "x", command: true, shift: false, option: false, control: false),
            ownerTitleKey: "Cut"
        ),
        ReservedShortcutConflict(
            shortcut: StoredShortcut(key: "c", command: true, shift: false, option: false, control: false),
            ownerTitleKey: "Copy"
        ),
        ReservedShortcutConflict(
            shortcut: StoredShortcut(key: "v", command: true, shift: false, option: false, control: false),
            ownerTitleKey: "Paste"
        ),
        ReservedShortcutConflict(
            shortcut: StoredShortcut(key: "a", command: true, shift: false, option: false, control: false),
            ownerTitleKey: "Select All"
        ),
        ReservedShortcutConflict(
            shortcut: StoredShortcut(key: "s", command: true, shift: false, option: false, control: false),
            ownerTitleKey: "Save"
        ),
        // macOS system-wide shortcuts intercepted before app menus
        ReservedShortcutConflict(
            shortcut: StoredShortcut(key: "d", command: true, shift: false, option: true, control: false),
            ownerTitleKey: "macOS Dock Hiding"
        ),
        ReservedShortcutConflict(
            shortcut: StoredShortcut(key: "d", command: true, shift: false, option: false, control: true),
            ownerTitleKey: "macOS Look Up"
        ),
        ReservedShortcutConflict(
            shortcut: StoredShortcut(key: " ", command: true, shift: false, option: false, control: false),
            ownerTitleKey: "Spotlight Search"
        ),
        ReservedShortcutConflict(
            shortcut: StoredShortcut(key: "\t", command: true, shift: false, option: false, control: false),
            ownerTitleKey: "App Switcher"
        ),
        ReservedShortcutConflict(
            shortcut: StoredShortcut(key: "q", command: true, shift: false, option: false, control: true),
            ownerTitleKey: "Lock Screen"
        ),
        ReservedShortcutConflict(
            shortcut: StoredShortcut(key: " ", command: true, shift: false, option: false, control: true),
            ownerTitleKey: "Emoji & Symbols"
        ),
        ReservedShortcutConflict(
            shortcut: StoredShortcut(key: "f", command: true, shift: false, option: false, control: true),
            ownerTitleKey: "Enter Full Screen"
        ),
    ]

    /// Returns the conflicting fixed/system shortcut entry, if `shortcut` is reserved.
    static func reservedConflict(for shortcut: StoredShortcut) -> ReservedShortcutConflict? {
        reservedShortcuts.first { $0.shortcut == shortcut }
    }

    /// Returns the effective shortcut for an action (override or default).
    static func effectiveShortcut(for action: ShortcutAction, in settings: AppSettings) -> StoredShortcut? {
        if let override = settings.shortcutOverrides[action.rawValue] {
            if let shortcut = override.shortcut, reservedConflict(for: shortcut) != nil {
                return action.defaultShortcut
            }
            return override.shortcut
        }
        return action.defaultShortcut
    }

    /// Returns the current state of a shortcut binding.
    static func state(for action: ShortcutAction, in settings: AppSettings) -> ShortcutState {
        guard let override = settings.shortcutOverrides[action.rawValue] else {
            return .default
        }
        return override.shortcut == nil ? .disabled : .custom
    }

    /// Returns the display string for an action's current shortcut.
    static func displayString(for action: ShortcutAction, in settings: AppSettings) -> String {
        guard let shortcut = effectiveShortcut(for: action, in: settings) else {
            return String(localized: "Not Set", bundle: L10n.bundle)
        }
        return shortcut.displayString
    }

    /// Formats a tooltip title with its effective shortcut suffix when bound,
    /// e.g. `"Split Right (⌘D)"` or `"Split Right"` when disabled.
    static func helpText(title: String, action: ShortcutAction, in settings: AppSettings) -> String {
        guard let shortcut = effectiveShortcut(for: action, in: settings) else {
            return title
        }
        return "\(title) (\(shortcut.displayString))"
    }

    /// Returns whether any action currently binds `shortcut` (optionally excluding one action).
    static func action(
        boundTo shortcut: StoredShortcut,
        excluding excludedAction: ShortcutAction? = nil,
        in settings: AppSettings
    ) -> ShortcutAction? {
        ShortcutAction.allCases.first { candidate in
            candidate != excludedAction && effectiveShortcut(for: candidate, in: settings) == shortcut
        }
    }

    /// Sets a custom shortcut for an action, rejecting reserved shortcuts and
    /// automatically clearing any conflicting customizable action.
    @discardableResult
    static func setShortcut(
        _ shortcut: StoredShortcut,
        for action: ShortcutAction,
        in settings: inout AppSettings
    ) -> ShortcutAssignmentResult {
        if let conflict = reservedConflict(for: shortcut) {
            return .rejected(conflict)
        }

        // Clear any other action that currently uses this shortcut.
        var previousOwner: ShortcutAction?
        for otherAction in ShortcutAction.allCases where otherAction != action {
            if effectiveShortcut(for: otherAction, in: settings) == shortcut {
                previousOwner = otherAction
                settings.shortcutOverrides[otherAction.rawValue] = ShortcutOverride(shortcut: nil)
            }
        }

        // If the new shortcut matches the default, remove the override.
        if shortcut == action.defaultShortcut {
            settings.shortcutOverrides.removeValue(forKey: action.rawValue)
        } else {
            settings.shortcutOverrides[action.rawValue] = ShortcutOverride(shortcut: shortcut)
        }

        settings.shortcutOverrides = normalizedOverrides(settings.shortcutOverrides)
        if let previousOwner {
            return .reassigned(from: previousOwner)
        }
        return .assigned
    }

    /// Disables the shortcut for an action.
    static func disableShortcut(for action: ShortcutAction, in settings: inout AppSettings) {
        if action.defaultShortcut == nil {
            settings.shortcutOverrides.removeValue(forKey: action.rawValue)
        } else {
            settings.shortcutOverrides[action.rawValue] = ShortcutOverride(shortcut: nil)
        }
        settings.shortcutOverrides = normalizedOverrides(settings.shortcutOverrides)
    }

    /// Resets an action's shortcut to its default, clearing any other action
    /// that currently holds that default shortcut so reset always takes effect.
    @discardableResult
    static func resetShortcut(
        for action: ShortcutAction,
        in settings: inout AppSettings
    ) -> ShortcutAction? {
        var displacedAction: ShortcutAction?
        if let defaultShortcut = action.defaultShortcut {
            for otherAction in ShortcutAction.allCases where otherAction != action {
                if effectiveShortcut(for: otherAction, in: settings) == defaultShortcut {
                    displacedAction = otherAction
                    settings.shortcutOverrides[otherAction.rawValue] = ShortcutOverride(shortcut: nil)
                }
            }
        }
        settings.shortcutOverrides.removeValue(forKey: action.rawValue)
        settings.shortcutOverrides = normalizedOverrides(settings.shortcutOverrides)
        return displacedAction
    }

    /// Resets all shortcuts to defaults.
    static func resetAll(in settings: inout AppSettings) {
        settings.shortcutOverrides = [:]
    }

    /// Removes redundant or reserved overrides and resolves duplicate bindings.
    static func normalizedOverrides(_ overrides: [String: ShortcutOverride]) -> [String: ShortcutOverride] {
        var normalized: [String: ShortcutOverride] = [:]
        var seenShortcuts = Set<StoredShortcut>()

        for action in ShortcutAction.allCases {
            let override = overrides[action.rawValue]
            let effectiveShortcut: StoredShortcut?

            if let override {
                if let shortcut = override.shortcut {
                    if reservedConflict(for: shortcut) != nil {
                        // Drop persisted overrides that collide with reserved shortcuts.
                        effectiveShortcut = action.defaultShortcut
                    } else if shortcut == action.defaultShortcut {
                        effectiveShortcut = shortcut
                        // Don't store redundant override.
                    } else {
                        effectiveShortcut = shortcut
                        normalized[action.rawValue] = override
                    }
                } else {
                    // Disabled — only persist when the action actually has a default.
                    effectiveShortcut = nil
                    if action.defaultShortcut != nil {
                        normalized[action.rawValue] = override
                    }
                }
            } else {
                effectiveShortcut = action.defaultShortcut
            }

            if let effectiveShortcut {
                if seenShortcuts.contains(effectiveShortcut) {
                    // Conflict — disable this one if it has a default, or drop its override.
                    if action.defaultShortcut != nil {
                        normalized[action.rawValue] = ShortcutOverride(shortcut: nil)
                    } else {
                        normalized.removeValue(forKey: action.rawValue)
                    }
                } else {
                    seenShortcuts.insert(effectiveShortcut)
                }
            }
        }

        return normalized
    }
}
