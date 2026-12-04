//
//  BuiltInThemes.swift
//  Treemux
//

import AppKit
import Foundation

/// Curated built-in themes. Every preset ships a paired light and dark skin
/// sharing one token schema (`ThemeUIColors` + `ThemeTerminalColors`) so the
/// UI chrome and Ghostty terminal stay color-unified and WCAG-verified.
enum BuiltInThemes {

    static let lightID = "treemux-light"
    static let darkID = "treemux-dark"

    // MARK: - Studio (Default: Studio Light & Obsidian Dark)

    static let light = Theme(
        id: lightID,
        name: "Studio Light",
        preset: .studio,
        appearance: .light,
        ui: ThemeUIColors(
            window: "#F3F5F8",
            sidebar: "#EAECEF",
            raised: "#FFFFFF",
            elevated: "#FFFFFF",
            pane: "#F7F8FA",
            hairline: "#E0E4EA",
            borderStrong: "#C9CFD9",
            innerHighlight: "#FFFFFFCC",
            scrim: "#0F172A1E",
            dropTarget: "#2260DC22",
            control: "#161A2208",
            hover: "#161A220D",
            selected: "#161A2214",
            pressed: "#161A221F",
            textPrimary: "#161A22",
            textSecondary: "#57606D",
            textMuted: "#7E8694",
            accent: "#1D5BD6",
            accentSolid: "#2260DC",
            onAccent: "#FFFFFF",
            accentContainer: "#E8F0FE",
            onAccentContainer: "#1D5BD6",
            focusRing: "#2260DC",
            success: "#136B36",
            successContainer: "#E6F3EB",
            warning: "#9A5B00",
            warningContainer: "#FDF3E3",
            danger: "#C82333",
            dangerContainer: "#FDECEC"
        ),
        terminal: ThemeTerminalColors(
            foreground: "#161A22",
            background: "#FFFFFF",
            cursor: "#2260DC",
            cursorText: "#FFFFFF",
            selection: "#161A22",
            selectionText: "#FFFFFF",
            ansi: [
                "#22272F", "#C82333", "#136B36", "#9A5B00",
                "#1D5BD6", "#7C46D8", "#0E7480", "#5F6875",
                "#515A66", "#A61B29", "#1A7F42", "#B56C00",
                "#2E6CE6", "#8E5BE8", "#168591", "#7A8391",
            ]
        )
    )

    static let dark = Theme(
        id: darkID,
        name: "Obsidian Dark",
        preset: .studio,
        appearance: .dark,
        ui: ThemeUIColors(
            window: "#0A0C10",
            sidebar: "#101319",
            raised: "#1C212B",
            elevated: "#232936",
            pane: "#131720",
            hairline: "#262C38",
            borderStrong: "#374052",
            innerHighlight: "#FFFFFF16",
            scrim: "#00000059",
            dropTarget: "#5C92FA2B",
            control: "#EEF2F808",
            hover: "#EEF2F80D",
            selected: "#EEF2F814",
            pressed: "#EEF2F81F",
            textPrimary: "#EEF2F8",
            textSecondary: "#919AA8",
            textMuted: "#6E7787",
            accent: "#6B9FFF",
            accentSolid: "#2E64D4",
            onAccent: "#FFFFFF",
            accentContainer: "#16233B",
            onAccentContainer: "#7AA8FF",
            focusRing: "#5C92FA",
            success: "#42C264",
            successContainer: "#14291D",
            warning: "#F0A830",
            warningContainer: "#2A2215",
            danger: "#FF7570",
            dangerContainer: "#2F1A1D"
        ),
        terminal: ThemeTerminalColors(
            foreground: "#EEF2F8",
            background: "#0D1016",
            cursor: "#6B9FFF",
            cursorText: "#0D1016",
            selection: "#EEF2F8",
            selectionText: "#0D1016",
            ansi: [
                "#4A5363", "#FF7570", "#42C264", "#F0A830",
                "#6B9FFF", "#C49BFF", "#42CAD6", "#B8C1CE",
                "#6E7787", "#FF9994", "#63D47E", "#F7BE59",
                "#8CB6FF", "#D6B8FF", "#66DBE5", "#FFFFFF",
            ]
        )
    )

    // MARK: - Warm Sand (Paper Light & Espresso Dark)

    static let sandLight = Theme(
        id: "treemux-sand-light",
        name: "Warm Sand Light",
        preset: .sand,
        appearance: .light,
        ui: ThemeUIColors(
            window: "#F6F3EC",
            sidebar: "#EEE9DF",
            raised: "#FCFBF7",
            elevated: "#FFFFFF",
            pane: "#FAF8F3",
            hairline: "#E3DDD1",
            borderStrong: "#CEC6B6",
            innerHighlight: "#FFFFFFCC",
            scrim: "#241F191E",
            dropTarget: "#AE491C22",
            control: "#241F1908",
            hover: "#241F190D",
            selected: "#241F1914",
            pressed: "#241F191F",
            textPrimary: "#241F19",
            textSecondary: "#655C51",
            textMuted: "#897F72",
            accent: "#A44317",
            accentSolid: "#AE491C",
            onAccent: "#FFFFFF",
            accentContainer: "#FBECE4",
            onAccentContainer: "#9E4016",
            focusRing: "#AE491C",
            success: "#1E6B3A",
            successContainer: "#E7F2EA",
            warning: "#965B04",
            warningContainer: "#FAF0DC",
            danger: "#BF2B2B",
            dangerContainer: "#FBEAEA"
        ),
        terminal: ThemeTerminalColors(
            foreground: "#241F19",
            background: "#FFFDF9",
            cursor: "#AE491C",
            cursorText: "#FFFDF9",
            selection: "#241F19",
            selectionText: "#FFFDF9",
            ansi: [
                "#2C2620", "#BF2B2B", "#1E6B3A", "#965B04",
                "#2A5EA8", "#7B48B8", "#157378", "#685F54",
                "#544B41", "#9E2020", "#277E47", "#AD6B0A",
                "#3A6FC0", "#8F5CD0", "#1D858A", "#847A6D",
            ]
        )
    )

    static let sandDark = Theme(
        id: "treemux-sand-dark",
        name: "Warm Sand Dark",
        preset: .sand,
        appearance: .dark,
        ui: ThemeUIColors(
            window: "#110F0D",
            sidebar: "#181512",
            raised: "#26211D",
            elevated: "#2F2924",
            pane: "#1B1815",
            hairline: "#322C26",
            borderStrong: "#473F37",
            innerHighlight: "#FFF8EE16",
            scrim: "#0000005E",
            dropTarget: "#E88B502B",
            control: "#F4EFE608",
            hover: "#F4EFE60D",
            selected: "#F4EFE614",
            pressed: "#F4EFE61F",
            textPrimary: "#F4EFE6",
            textSecondary: "#A69C8E",
            textMuted: "#80776A",
            accent: "#F2995E",
            accentSolid: "#BD5520",
            onAccent: "#FFFFFF",
            accentContainer: "#301E14",
            onAccentContainer: "#F5AA78",
            focusRing: "#E88B50",
            success: "#5EC478",
            successContainer: "#192B1E",
            warning: "#EDB347",
            warningContainer: "#2E2414",
            danger: "#FA7A73",
            dangerContainer: "#331B1A"
        ),
        terminal: ThemeTerminalColors(
            foreground: "#F4EFE6",
            background: "#141210",
            cursor: "#F2995E",
            cursorText: "#141210",
            selection: "#F4EFE6",
            selectionText: "#141210",
            ansi: [
                "#574E45", "#FA7A73", "#5EC478", "#EDB347",
                "#7CA8F2", "#C89CF2", "#58C9C2", "#C4BAA9",
                "#84796D", "#FF9B96", "#7ED693", "#F5C76C",
                "#9CC0F8", "#D8B8F8", "#7ADBD5", "#FFFDF9",
            ]
        )
    )

    // MARK: - Nordic Mist

    static let nordicLight = Theme(
        id: "treemux-nordic-light",
        name: "Nordic Mist Light",
        preset: .nordic,
        appearance: .light,
        ui: ThemeUIColors(
            window: "#F1F4F8",
            sidebar: "#E6ECF2",
            raised: "#FAFCFE",
            elevated: "#FFFFFF",
            pane: "#F5F8FB",
            hairline: "#DAE2EC",
            borderStrong: "#C0CCD9",
            innerHighlight: "#FFFFFFCC",
            scrim: "#1C25321E",
            dropTarget: "#2B6AA622",
            control: "#1C253208",
            hover: "#1C25320D",
            selected: "#1C253214",
            pressed: "#1C25321F",
            textPrimary: "#1C2532",
            textSecondary: "#526072",
            textMuted: "#788698",
            accent: "#28649C",
            accentSolid: "#2B6AA6",
            onAccent: "#FFFFFF",
            accentContainer: "#E3EFFA",
            onAccentContainer: "#245A8E",
            focusRing: "#2B6AA6",
            success: "#1E6B47",
            successContainer: "#E4F2EB",
            warning: "#965E0C",
            warningContainer: "#F9F1E1",
            danger: "#B82C3C",
            dangerContainer: "#FCEBED"
        ),
        terminal: ThemeTerminalColors(
            foreground: "#1C2532",
            background: "#FCFDFE",
            cursor: "#2B6AA6",
            cursorText: "#FCFDFE",
            selection: "#1C2532",
            selectionText: "#FCFDFE",
            ansi: [
                "#263242", "#B82C3C", "#1E6B47", "#965E0C",
                "#28649C", "#7050A8", "#1A7285", "#5B697B",
                "#4C5B6E", "#9B2230", "#267D54", "#AD6E12",
                "#3677B5", "#8463BF", "#228599", "#748294",
            ]
        )
    )

    static let nordicDark = Theme(
        id: "treemux-nordic-dark",
        name: "Nordic Mist Dark",
        preset: .nordic,
        appearance: .dark,
        ui: ThemeUIColors(
            window: "#0E1218",
            sidebar: "#141A23",
            raised: "#212A38",
            elevated: "#283344",
            pane: "#171E28",
            hairline: "#2A3546",
            borderStrong: "#3C4A61",
            innerHighlight: "#EBF1F816",
            scrim: "#00000059",
            dropTarget: "#6BB5EE2B",
            control: "#EBF1F808",
            hover: "#EBF1F80D",
            selected: "#EBF1F814",
            pressed: "#EBF1F81F",
            textPrimary: "#EBF1F8",
            textSecondary: "#95A4BA",
            textMuted: "#728197",
            accent: "#7CC0F5",
            accentSolid: "#2D6BA3",
            onAccent: "#FFFFFF",
            accentContainer: "#182B3E",
            onAccentContainer: "#8BC9F8",
            focusRing: "#6BB5EE",
            success: "#5DC788",
            successContainer: "#162C22",
            warning: "#EBB854",
            warningContainer: "#2C2518",
            danger: "#F27E89",
            dangerContainer: "#301C21"
        ),
        terminal: ThemeTerminalColors(
            foreground: "#EBF1F8",
            background: "#11161E",
            cursor: "#7CC0F5",
            cursorText: "#11161E",
            selection: "#EBF1F8",
            selectionText: "#11161E",
            ansi: [
                "#4A586E", "#F27E89", "#5DC788", "#EBB854",
                "#7CC0F5", "#BFA2F0", "#64CED9", "#BCC8D9",
                "#6E7F97", "#F8A0A8", "#7ED9A2", "#F4CA76",
                "#9AD2F8", "#D2BBF6", "#86DDE6", "#FFFFFF",
            ]
        )
    )

    // MARK: - Midnight (Crisp Light & True-Black OLED Indigo)

    static let midnightLight = Theme(
        id: "treemux-midnight-light",
        name: "Midnight Light",
        preset: .midnight,
        appearance: .light,
        ui: ThemeUIColors(
            window: "#F5F5F7",
            sidebar: "#EBEBEF",
            raised: "#FFFFFF",
            elevated: "#FFFFFF",
            pane: "#F9F9FB",
            hairline: "#E2E2E8",
            borderStrong: "#CACAD4",
            innerHighlight: "#FFFFFFCC",
            scrim: "#1414181E",
            dropTarget: "#4F46E522",
            control: "#14141808",
            hover: "#1414180D",
            selected: "#14141814",
            pressed: "#1414181F",
            textPrimary: "#141418",
            textSecondary: "#5A5A66",
            textMuted: "#80808E",
            accent: "#4F46E5",
            accentSolid: "#4F46E5",
            onAccent: "#FFFFFF",
            accentContainer: "#ECEBFF",
            onAccentContainer: "#4338CA",
            focusRing: "#4F46E5",
            success: "#156C3B",
            successContainer: "#E6F3EC",
            warning: "#995800",
            warningContainer: "#FCF2E3",
            danger: "#C81E3A",
            dangerContainer: "#FDEBEF"
        ),
        terminal: ThemeTerminalColors(
            foreground: "#141418",
            background: "#FFFFFF",
            cursor: "#4F46E5",
            cursorText: "#FFFFFF",
            selection: "#141418",
            selectionText: "#FFFFFF",
            ansi: [
                "#1D1D24", "#C81E3A", "#156C3B", "#995800",
                "#4338CA", "#7E3AF2", "#0E7484", "#60606E",
                "#525260", "#A61830", "#1B8047", "#B26900",
                "#4F46E5", "#9061F9", "#158899", "#7A7A8A",
            ]
        )
    )

    static let midnightDark = Theme(
        id: "treemux-midnight-dark",
        name: "Midnight OLED",
        preset: .midnight,
        appearance: .dark,
        ui: ThemeUIColors(
            window: "#050507",
            sidebar: "#0B0B0F",
            raised: "#181820",
            elevated: "#20202B",
            pane: "#0E0E13",
            hairline: "#252532",
            borderStrong: "#38384A",
            innerHighlight: "#FFFFFF16",
            scrim: "#00000066",
            dropTarget: "#7B74FF2B",
            control: "#F2F2F708",
            hover: "#F2F2F70D",
            selected: "#F2F2F714",
            pressed: "#F2F2F71F",
            textPrimary: "#F2F2F7",
            textSecondary: "#9595A6",
            textMuted: "#737384",
            accent: "#8B85FF",
            accentSolid: "#4E46DC",
            onAccent: "#FFFFFF",
            accentContainer: "#1A1836",
            onAccentContainer: "#9B96FF",
            focusRing: "#7B74FF",
            success: "#45C86B",
            successContainer: "#12281A",
            warning: "#F2AC38",
            warningContainer: "#292112",
            danger: "#FF7285",
            dangerContainer: "#2E161C"
        ),
        terminal: ThemeTerminalColors(
            foreground: "#F2F2F7",
            background: "#000000",
            cursor: "#8B85FF",
            cursorText: "#000000",
            selection: "#F2F2F7",
            selectionText: "#000000",
            ansi: [
                "#4B4B5C", "#FF7285", "#45C86B", "#F2AC38",
                "#8B85FF", "#CB9EFF", "#45D0DC", "#BCBCCB",
                "#717185", "#FF96A4", "#67DA87", "#F8C364",
                "#A8A3FF", "#DCB9FF", "#6BE0EA", "#FFFFFF",
            ]
        )
    )

    // MARK: - Catalog & Lookup

    /// Every built-in theme across all curated presets (light + dark pairs).
    static let all: [Theme] = [
        light, dark,
        sandLight, sandDark,
        nordicLight, nordicDark,
        midnightLight, midnightDark,
    ]

    static func theme(for appearance: ThemeAppearance, preset: ThemePreset = .studio) -> Theme {
        switch (preset, appearance) {
        case (.studio, .light): return light
        case (.studio, .dark): return dark
        case (.sand, .light): return sandLight
        case (.sand, .dark): return sandDark
        case (.nordic, .light): return nordicLight
        case (.nordic, .dark): return nordicDark
        case (.midnight, .light): return midnightLight
        case (.midnight, .dark): return midnightDark
        }
    }

    /// Resolves a user-facing appearance mode and theme preset against the
    /// current system appearance (`.system` follows macOS; the others are forced).
    static func theme(
        for mode: AppearanceMode,
        preset: ThemePreset = .studio,
        systemAppearance: NSAppearance?
    ) -> Theme {
        switch mode {
        case .light: return theme(for: .light, preset: preset)
        case .dark: return theme(for: .dark, preset: preset)
        case .system:
            let resolved = resolveSystemAppearance(systemAppearance)
            return theme(for: resolved, preset: preset)
        }
    }

    /// Maps an `NSAppearance` onto the light/dark pair; anything that is not
    /// explicitly dark counts as light.
    static func resolveSystemAppearance(_ appearance: NSAppearance?) -> ThemeAppearance {
        guard let appearance else { return .light }
        return appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? .dark : .light
    }
}
