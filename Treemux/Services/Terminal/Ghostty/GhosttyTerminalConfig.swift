//
//  GhosttyTerminalConfig.swift
//  Treemux
//

import Foundation

/// Normalizes theme hex strings into the `#RRGGBB` form ghostty expects.
enum GhosttyHex {
    static func normalize(_ raw: String) -> String {
        var s = raw.hasPrefix("#") ? String(raw.dropFirst()) : raw
        if s.count == 3 {
            s = s.map { "\($0)\($0)" }.joined()   // RGB -> RRGGBB
        } else if s.count == 8 {
            s = String(s.prefix(6))               // drop alpha
        }
        return "#\(s.uppercased())"
    }
}

/// Builds ghostty config lines from a theme's terminal colors.
enum GhosttyTerminalConfig {
    /// Minimum contrast ghostty enforces between any cell's text and its
    /// actual background. Ghostty replaces (not blends) colors below the
    /// threshold with pure black/white, so this is a safety net for composite
    /// backgrounds a static palette cannot predict (bright text over a filled
    /// TUI block, tmux status bars), not a readability fix for the default
    /// background: every palette entry already clears 3.0 on it.
    static let minimumContrast = "3.0"

    /// Inner padding (points) around the terminal grid, on the 4pt grid.
    static let padding = 8

    static func lines(for colors: ThemeTerminalColors, cursorStyle: String, appearance: ThemeAppearance) -> [String] {
        var lines: [String] = []
        lines.append("background = \(GhosttyHex.normalize(colors.background))")
        lines.append("foreground = \(GhosttyHex.normalize(colors.foreground))")
        lines.append("cursor-color = \(GhosttyHex.normalize(colors.cursor))")
        lines.append("cursor-text = \(GhosttyHex.normalize(colors.cursorText))")
        lines.append("selection-background = \(GhosttyHex.normalize(colors.selection))")
        lines.append("selection-foreground = \(GhosttyHex.normalize(colors.selectionText))")
        for (i, hex) in colors.ansi.enumerated() {
            lines.append("palette = \(i)=\(GhosttyHex.normalize(hex))")
        }
        // Derive the 16-255 cube and grayscale from the 16 base colors so
        // xterm-256 programs (lsd, bat, fzf, lazygit) don't emit invisible
        // slots such as #ffff00 on the light background.
        lines.append("palette-generate = true")
        // `palette-harmonious` reverses the derived order so the extended
        // palette also reads on a light background. The dark palette already
        // derives in the xterm-native direction; reversing it would only
        // break legacy programs' assumptions.
        if appearance == .light {
            lines.append("palette-harmonious = true")
        }
        lines.append("minimum-contrast = \(minimumContrast)")
        // Breathing room inside the r12 pane card: without it the first text
        // line sits under the rounded corner and reads as clipped. 8pt is
        // the canvas inset the card itself floats in.
        lines.append("window-padding-x = \(padding)")
        lines.append("window-padding-y = \(padding)")
        // Treat macOS Option as Alt/Meta so CLI tools and coding agents
        // (Alt+m, Alt+Enter, readline Alt+b/f/d, tmux) receive Alt chords
        // instead of macOS composed symbols such as `µ`.
        lines.append("macos-option-as-alt = true")
        lines.append("cursor-style = \(cursorStyle)")
        return lines
    }

    /// Unbinds Ghostty's built-in shortcuts for actions owned by Treemux's main
    /// menu so disabling or remapping them in Treemux Settings never falls back
    /// to Ghostty's defaults, `⌘+`/`⌘-`/`⌘0` never fight `AdaptiveFontSizeCalculator`,
    /// and `⌘V` routes through Edit → Paste (`TreemuxGhosttySurfaceView.paste(_:)`)
    /// so clipboard images and file URLs are handled instead of being swallowed by
    /// Ghostty's default `performable:super+v=paste_from_clipboard` binding.
    static func keybindLines() -> [String] {
        let managedBindings = [
            "super+comma",
            "super+v",
            "super+shift+p",
            "super+t",
            "super+w",
            "super+shift+w",
            "super+shift+left_bracket",
            "super+shift+right_bracket",
            "super+d",
            "super+shift+d",
            "super+left_bracket",
            "super+right_bracket",
            "super+shift+enter",
            "super+ctrl+equal",
            "super+equal",
            "super+plus",
            "super+minus",
            "super+zero",
        ]
        return managedBindings.map { "keybind = \($0)=unbind" }
    }
}
