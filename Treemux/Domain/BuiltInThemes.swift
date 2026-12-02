//
//  BuiltInThemes.swift
//  Treemux
//

import AppKit
import Foundation

/// The two shipped appearances. These Swift literals are the single source of
/// truth for every color in the app (UI chrome and Ghostty terminal). The
/// values follow the Rex Merino palettes with the handful of documented
/// deviations in `docs/plans/2026-12-01-visual-refresh-light-dark-design.md`
/// (§2.1, §3). Users cannot customize them; `AppSettings.appearance` only
/// picks light, dark or system.
enum BuiltInThemes {

    static let lightID = "treemux-light"
    static let darkID = "treemux-dark"

    static let light = Theme(
        id: lightID,
        name: "Treemux Light",
        appearance: .light,
        ui: ThemeUIColors(
            window: "#f6f7f9",
            sidebar: "#eceef2",
            raised: "#fafbfc",
            pane: "#f8f9fb",
            hairline: "#e7e9eb",
            borderStrong: "#d1d2d5",
            control: "#1F232808",
            hover: "#1F23280D",
            selected: "#1F232814",
            pressed: "#1F23281F",
            textPrimary: "#1f2328",
            textSecondary: "#666a6f",
            textMuted: "#83878b",
            accent: "#0667d8",
            accentSolid: "#0969da",
            onAccent: "#ffffff",
            accentContainer: "#e6effc",
            onAccentContainer: "#0667d8",
            focusRing: "#0667d8",
            success: "#116329",
            successContainer: "#e5ede6",
            warning: "#9d5c00",
            warningContainer: "#f5ede5",
            danger: "#cf222e",
            dangerContainer: "#ffe9e7"
        ),
        terminal: ThemeTerminalColors(
            foreground: "#1f2328",
            background: "#ffffff",
            cursor: "#0969da",
            cursorText: "#ffffff",
            selection: "#1f2328",
            selectionText: "#ffffff",
            ansi: [
                "#24292f", "#cf222e", "#116329", "#9d5c00",
                "#0969da", "#8250df", "#1b7c83", "#6e7781",
                "#57606a", "#a40e26", "#1a7f37", "#c47a00",
                "#218bff", "#a475f9", "#3192aa", "#8c959f",
            ]
        )
    )

    static let dark = Theme(
        id: darkID,
        name: "Treemux Dark",
        appearance: .dark,
        ui: ThemeUIColors(
            window: "#0c0e11",
            sidebar: "#131519",
            raised: "#1e2023",
            pane: "#0f1319",
            hairline: "#2e3135",
            borderStrong: "#424549",
            control: "#E6EDF308",
            hover: "#E6EDF30D",
            selected: "#E6EDF314",
            pressed: "#E6EDF31F",
            textPrimary: "#e6edf3",
            textSecondary: "#868b90",
            textMuted: "#6b6f74",
            accent: "#3485fa",
            accentSolid: "#2f81f7",
            onAccent: "#0d1117",
            accentContainer: "#142134",
            onAccentContainer: "#3485fa",
            focusRing: "#3485fa",
            success: "#3fb950",
            successContainer: "#16281f",
            warning: "#d29922",
            warningContainer: "#272420",
            danger: "#ff7b72",
            dangerContainer: "#2e2125"
        ),
        terminal: ThemeTerminalColors(
            foreground: "#e6edf3",
            background: "#0d1117",
            cursor: "#2f81f7",
            cursorText: "#0d1117",
            selection: "#e6edf3",
            selectionText: "#0d1117",
            ansi: [
                "#484f58", "#ff7b72", "#3fb950", "#d29922",
                "#58a6ff", "#bc8cff", "#39c5cf", "#b1bac4",
                "#6e7681", "#ffa198", "#56d364", "#e3b341",
                "#79c0ff", "#d2a8ff", "#56d4dd", "#ffffff",
            ]
        )
    )

    static let all: [Theme] = [light, dark]

    static func theme(for appearance: ThemeAppearance) -> Theme {
        appearance == .dark ? dark : light
    }

    /// Resolves a user-facing appearance mode against the current system
    /// appearance (`.system` follows macOS; the others are forced).
    static func theme(for mode: AppearanceMode, systemAppearance: NSAppearance?) -> Theme {
        switch mode {
        case .light: return light
        case .dark: return dark
        case .system:
            let resolved = resolveSystemAppearance(systemAppearance)
            return theme(for: resolved)
        }
    }

    /// Maps an `NSAppearance` onto the light/dark pair; anything that is not
    /// explicitly dark counts as light.
    static func resolveSystemAppearance(_ appearance: NSAppearance?) -> ThemeAppearance {
        guard let appearance else { return .light }
        return appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? .dark : .light
    }
}
