//
//  Theme.swift
//  Treemux
//

import Foundation

// MARK: - Hex color helpers

/// Validates hex color strings in #RGB / #RRGGBB / #RRGGBBAA form (# optional).
enum HexColor {
    static func isValid(_ raw: String) -> Bool {
        let s = raw.hasPrefix("#") ? String(raw.dropFirst()) : raw
        guard s.count == 3 || s.count == 6 || s.count == 8 else { return false }
        return s.allSatisfy { $0.isHexDigit }
    }

    /// Alpha byte of an 8-digit `#RRGGBBAA` string. Nil for any other shape.
    static func alphaByte(_ raw: String) -> UInt8? {
        let s = raw.hasPrefix("#") ? String(raw.dropFirst()) : raw
        guard s.count == 8, s.allSatisfy({ $0.isHexDigit }) else { return nil }
        return UInt8(s.suffix(2), radix: 16)
    }
}

// MARK: - Appearance

/// The two appearances a `Theme` can be written for. `AppSettings.appearance`
/// additionally offers `.system`, which `ThemeManager` resolves to one of
/// these at runtime.
enum ThemeAppearance: String, Equatable {
    case light
    case dark
}

// MARK: - Theme value types

/// Semantic colors for the app UI. Every value is a hex string: opaque colors
/// are `#RRGGBB`; the overlay tokens (`control`, `hover`, `selected`,
/// `pressed`) are `#RRGGBBAA` layers composited over whatever surface the
/// control sits on. Field names double as the design-token vocabulary in
/// `.claude/DESIGN.md` and `docs/plans/2026-12-01-visual-refresh-light-dark-design.md`.
struct ThemeUIColors: Equatable {
    // Surfaces (light: darker -> lighter; dark: lighter -> darker).
    /// Canvas behind the detail column, the window background and the title bar.
    let window: String
    /// Sidebar background (main window and the settings sheet).
    let sidebar: String
    /// Raised surface: secondary buttons, settings cards, and the selected
    /// sidebar row.
    let raised: String
    /// Elevated floating surface: command palette, popovers, toasts.
    let elevated: String
    /// Pane surface: pane headers, file-browser chrome, the editor background.
    let pane: String

    // Structure.
    /// 1pt hairlines and the terminal pane card border.
    let hairline: String
    /// Interactive borders (secondary buttons, text fields, floating cards).
    let borderStrong: String
    /// Top 1px specular inner highlight on raised controls and floating cards (`#RRGGBBAA`).
    let innerHighlight: String
    /// Backdrop scrim behind modal overlays such as the command palette (`#RRGGBBAA`).
    let scrim: String
    /// Drop-target highlight overlay during split or file drag-and-drop (`#RRGGBBAA`).
    let dropTarget: String

    // Overlays over `textPrimary` (alpha: control 3%, hover 5%, selected 8%, pressed 12%).
    let control: String
    let hover: String
    let selected: String
    let pressed: String

    // Text.
    let textPrimary: String
    let textSecondary: String
    /// Icons, placeholders and disabled labels only; never readable copy.
    let textMuted: String

    // Accent.
    /// Text / icon / indicator accent.
    let accent: String
    /// Filled accent (primary buttons, terminal cursor).
    let accentSolid: String
    /// Text on `accentSolid`.
    let onAccent: String
    /// Tinted accent background (badges, palette selection, editor selection).
    let accentContainer: String
    let onAccentContainer: String
    /// Keyboard focus ring on custom-drawn controls and the focused split pane.
    let focusRing: String

    // Semantic pairs.
    let success: String
    let successContainer: String
    let warning: String
    let warningContainer: String
    let danger: String
    let dangerContainer: String

    init(
        window: String,
        sidebar: String,
        raised: String,
        elevated: String? = nil,
        pane: String,
        hairline: String,
        borderStrong: String,
        innerHighlight: String = "#FFFFFF16",
        scrim: String = "#00000033",
        dropTarget: String = "#2563EB26",
        control: String,
        hover: String,
        selected: String,
        pressed: String,
        textPrimary: String,
        textSecondary: String,
        textMuted: String,
        accent: String,
        accentSolid: String,
        onAccent: String,
        accentContainer: String,
        onAccentContainer: String,
        focusRing: String,
        success: String,
        successContainer: String,
        warning: String,
        warningContainer: String,
        danger: String,
        dangerContainer: String
    ) {
        self.window = window
        self.sidebar = sidebar
        self.raised = raised
        self.elevated = elevated ?? raised
        self.pane = pane
        self.hairline = hairline
        self.borderStrong = borderStrong
        self.innerHighlight = innerHighlight
        self.scrim = scrim
        self.dropTarget = dropTarget
        self.control = control
        self.hover = hover
        self.selected = selected
        self.pressed = pressed
        self.textPrimary = textPrimary
        self.textSecondary = textSecondary
        self.textMuted = textMuted
        self.accent = accent
        self.accentSolid = accentSolid
        self.onAccent = onAccent
        self.accentContainer = accentContainer
        self.onAccentContainer = onAccentContainer
        self.focusRing = focusRing
        self.success = success
        self.successContainer = successContainer
        self.warning = warning
        self.warningContainer = warningContainer
        self.danger = danger
        self.dangerContainer = dangerContainer
    }

    /// Every opaque hex field paired with its token name, for validation.
    var opaqueFields: [(name: String, hex: String)] {
        [
            ("window", window), ("sidebar", sidebar), ("raised", raised),
            ("elevated", elevated), ("pane", pane),
            ("hairline", hairline), ("borderStrong", borderStrong),
            ("textPrimary", textPrimary), ("textSecondary", textSecondary), ("textMuted", textMuted),
            ("accent", accent), ("accentSolid", accentSolid), ("onAccent", onAccent),
            ("accentContainer", accentContainer), ("onAccentContainer", onAccentContainer),
            ("focusRing", focusRing),
            ("success", success), ("successContainer", successContainer),
            ("warning", warning), ("warningContainer", warningContainer),
            ("danger", danger), ("dangerContainer", dangerContainer),
        ]
    }

    /// Every overlay field paired with its token name.
    var overlayFields: [(name: String, hex: String)] {
        [("control", control), ("hover", hover), ("selected", selected), ("pressed", pressed)]
    }

    /// Translucent structural tokens (`#RRGGBBAA` with variable alpha per skin).
    var translucentFields: [(name: String, hex: String)] {
        [("innerHighlight", innerHighlight), ("scrim", scrim), ("dropTarget", dropTarget)]
    }
}

/// Terminal colors consumed by Ghostty.
struct ThemeTerminalColors: Equatable {
    let foreground: String
    let background: String
    let cursor: String
    let cursorText: String
    let selection: String
    let selectionText: String
    let ansi: [String]          // exactly 16

    var opaqueFields: [(name: String, hex: String)] {
        var fields: [(String, String)] = [
            ("foreground", foreground), ("background", background),
            ("cursor", cursor), ("cursorText", cursorText),
            ("selection", selection), ("selectionText", selectionText),
        ]
        for (i, hex) in ansi.enumerated() { fields.append(("ansi[\(i)]", hex)) }
        return fields.map { (name: $0.0, hex: $0.1) }
    }
}

/// A complete appearance: metadata + UI colors + terminal colors.
struct Theme: Identifiable, Equatable {
    let id: String
    let name: String
    let preset: ThemePreset
    let appearance: ThemeAppearance
    let ui: ThemeUIColors
    let terminal: ThemeTerminalColors

    init(
        id: String,
        name: String,
        preset: ThemePreset = .studio,
        appearance: ThemeAppearance,
        ui: ThemeUIColors,
        terminal: ThemeTerminalColors
    ) {
        self.id = id
        self.name = name
        self.preset = preset
        self.appearance = appearance
        self.ui = ui
        self.terminal = terminal
    }
}

// MARK: - Validation

enum ThemeValidationError: Error, Equatable {
    case badHex(field: String, value: String)
    case overlayAlpha(field: String, value: String)
    case wrongAnsiCount(Int)
}

extension Theme {
    /// Validates every color field and the ANSI count. Throws on the first problem.
    func validate() throws {
        for (name, hex) in ui.opaqueFields where !HexColor.isValid(hex) || HexColor.alphaByte(hex) != nil {
            throw ThemeValidationError.badHex(field: "ui.\(name)", value: hex)
        }
        // Overlays must be 8-digit with the shared alpha ladder so both
        // appearances stay visually equivalent (see BuiltInThemesTests).
        let expectedAlpha: [String: UInt8] = [
            "control": 0x08, "hover": 0x0D, "selected": 0x14, "pressed": 0x1F,
        ]
        for (name, hex) in ui.overlayFields {
            guard HexColor.isValid(hex), let alpha = HexColor.alphaByte(hex) else {
                throw ThemeValidationError.badHex(field: "ui.\(name)", value: hex)
            }
            guard alpha == expectedAlpha[name] else {
                throw ThemeValidationError.overlayAlpha(field: "ui.\(name)", value: hex)
            }
        }
        for (name, hex) in ui.translucentFields {
            guard HexColor.isValid(hex), HexColor.alphaByte(hex) != nil else {
                throw ThemeValidationError.badHex(field: "ui.\(name)", value: hex)
            }
        }
        guard terminal.ansi.count == 16 else {
            throw ThemeValidationError.wrongAnsiCount(terminal.ansi.count)
        }
        for (name, hex) in terminal.opaqueFields where !HexColor.isValid(hex) || HexColor.alphaByte(hex) != nil {
            throw ThemeValidationError.badHex(field: "terminal.\(name)", value: hex)
        }
    }
}

// MARK: - Contrast math (shared by tests and design checks)

enum ContrastMath {
    /// WCAG 2.x relative luminance of an opaque `#RRGGBB` string.
    static func luminance(_ hex: String) -> Double {
        let s = hex.hasPrefix("#") ? String(hex.dropFirst()) : hex
        let value = UInt64(s.prefix(6), radix: 16) ?? 0
        func channel(_ shift: UInt64) -> Double {
            let c = Double((value >> shift) & 0xFF) / 255.0
            return c <= 0.03928 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4)
        }
        return 0.2126 * channel(16) + 0.7152 * channel(8) + 0.0722 * channel(0)
    }

    /// WCAG contrast ratio (>= 1) between two opaque hex colors.
    static func ratio(_ a: String, _ b: String) -> Double {
        let la = luminance(a), lb = luminance(b)
        let (hi, lo) = la >= lb ? (la, lb) : (lb, la)
        return (hi + 0.05) / (lo + 0.05)
    }

    /// Composites an 8-digit `#RRGGBBAA` overlay over an opaque base and
    /// returns the resulting `#RRGGBB` string.
    static func composite(_ overlay: String, over base: String) -> String {
        func rgb(_ hex: String) -> [Double] {
            let s = hex.hasPrefix("#") ? String(hex.dropFirst()) : hex
            let value = UInt64(s.prefix(6), radix: 16) ?? 0
            return [Double((value >> 16) & 0xFF), Double((value >> 8) & 0xFF), Double(value & 0xFF)]
        }
        let alpha = Double(HexColor.alphaByte(overlay) ?? 0xFF) / 255.0
        let o = rgb(overlay), b = rgb(base)
        let mixed = zip(o, b).map { $0 * alpha + $1 * (1 - alpha) }
        return "#" + mixed.map { String(format: "%02X", Int($0.rounded())) }.joined()
    }
}
