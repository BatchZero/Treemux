//
//  DesignSystem.swift
//  Treemux
//
//  Fixed, theme-independent layout, radius, motion, and elevation tokens.
//  All colors come from `BuiltInThemes` through `ThemeManager`.
//

import CoreGraphics
import SwiftUI

/// Spacing scale on a 4pt grid. Named by value (`p8` = 8pt) so call sites read
/// as the measurement they are.
enum Spacing {
    static let p2: CGFloat = 2
    static let p4: CGFloat = 4
    static let p8: CGFloat = 8
    static let p12: CGFloat = 12
    static let p16: CGFloat = 16
    static let p20: CGFloat = 20
    static let p24: CGFloat = 24
    static let p32: CGFloat = 32
    static let p48: CGFloat = 48
    static let p64: CGFloat = 64
}

/// Corner-radius scale, aligned with macOS continuous squircle geometry
/// (4 / 6 / 8 / 12 / 16) plus pill. Concentric shapes subtract their inset
/// from the outer radius (e.g. r12 stage with 4pt inset -> r8 inner).
enum Radius {
    static let xs: CGFloat = 4     // count badges, kbd keys, compact icon buttons, drag previews
    static let sm: CGFloat = 6     // standard buttons, inputs, sidebar icon tiles, sub-tab chips
    static let md: CGFloat = 8     // tab segments, sidebar selection, segmented shells, palette rows
    static let lg: CGFloat = 12    // unified stage frame (terminal & file browser), settings cards, popovers
    static let xl: CGFloat = 16    // command palette, prominent floating panels
    static let pill: CGFloat = 9999
}

/// Motion tokens engineered for desktop precision:
/// - High-frequency terminal & keyboard focus changes stay instant (0ms).
/// - Micro-interactions use fast, crisp curves (100-180ms, zero overshoot).
/// - Spatial indicators (tab segments, segmented controls) use crisp springs (220ms).
/// - Ambient agent states breathe slowly and pause when inactive or under Reduce Motion.
enum Motion {
    enum Duration {
        static let fast: Double = 0.12
        static let base: Double = 0.18
        static let slow: Double = 0.24
    }

    /// Hover / focus state fades in.
    static let hover = Animation.easeOut(duration: Duration.fast)
    /// Hover fades out faster so there is no trailing smear.
    static let hoverOut = Animation.easeOut(duration: 0.08)
    /// Tactile button press.
    static let press = Animation.easeOut(duration: 0.10)
    /// Crisp micro-transitions: chevron rotation, segmented switches, icon swaps.
    static let snappy = Animation.snappy(duration: Duration.base, extraBounce: 0.0)
    /// Spatial indicator sliding: tab segments, sidebar selection, settings nav.
    static let indicator = Animation.spring(duration: 0.22, bounce: 0.08)
    /// Legacy alias kept for call sites migrating to `indicator`.
    static let move = indicator
    /// Drag-reorder settling.
    static let reorder = Animation.spring(duration: 0.24, bounce: 0.16)
    /// Structural transitions: banners, toasts, pane headers, list insertions.
    static let smooth = Animation.smooth(duration: 0.22, extraBounce: 0.0)
    /// Floating surface entrance (command palette, modal overlays).
    static let overlayIn = Animation.spring(duration: 0.22, bounce: 0.04)
    /// Floating surface dismissal.
    static let overlayOut = Animation.easeIn(duration: 0.14)
    /// Legacy aliases for surface appearance/dismissal.
    static let emphasized = overlayIn
    static let exit = overlayOut
    /// Ambient breathing pulse for running agents (paused when window is inactive).
    static let breathing = Animation.easeInOut(duration: 1.8).repeatForever(autoreverses: true)
    /// Slightly quicker pulse for attention-needed agents.
    static let attention = Animation.easeInOut(duration: 1.0).repeatForever(autoreverses: true)
    /// Reduce Motion fallback: brief crossfade only.
    static let reduced = Animation.easeInOut(duration: 0.08)

    /// Picks the animation for a hover flag flipping to `hovered`.
    static func hoverAnimation(_ hovered: Bool) -> Animation {
        hovered ? hover : hoverOut
    }

    /// Returns `reduced` when Reduce Motion is enabled, otherwise `animation`.
    static func adaptive(_ animation: Animation, reduceMotion: Bool) -> Animation {
        reduceMotion ? reduced : animation
    }
}

/// Elevation shadows derived from theme-consistent neutral ink alphas.
/// Light skins use delicate ambient shadows; dark skins use deeper grounding
/// shadows only on floating overlays (command palette, popovers, toasts).
enum Shadow {
    case selection
    case control
    case popover

    private static let selectionLightColor = Color(hex: "#161A2212")
    private static let controlLightColor = Color(hex: "#161A220E")
    private static let popoverLightColor = Color(hex: "#161A2220")
    private static let selectionDarkColor = Color(hex: "#00000028")
    private static let popoverDarkColor = Color(hex: "#0000006B")

    var color: Color {
        switch self {
        case .selection: return Self.selectionLightColor
        case .control: return Self.controlLightColor
        case .popover: return Self.popoverLightColor
        }
    }

    /// Deep dark-mode drop shadow for floating overlays so they lift cleanly
    /// off obsidian canvases.
    var darkColor: Color {
        switch self {
        case .selection: return Self.selectionDarkColor
        case .control: return .clear
        case .popover: return Self.popoverDarkColor
        }
    }

    var radius: CGFloat {
        switch self {
        case .selection: return 3
        case .control: return 2
        case .popover: return 18
        }
    }

    var y: CGFloat {
        switch self {
        case .selection: return 1
        case .control: return 1
        case .popover: return 8
        }
    }

    func resolvedColor(isDark: Bool) -> Color {
        isDark ? darkColor : color
    }
}

// MARK: - Specular Top Inner Highlight

/// Renders a crisp 1px top-lit inner bevel along a continuous rounded shape,
/// giving buttons, cards, and floating panels tactile macOS hardware precision.
struct TopSpecularHighlight: View {
    let cornerRadius: CGFloat
    let highlightColor: Color

    private var shape: RoundedRectangle {
        RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
    }

    var body: some View {
        shape
            .strokeBorder(
                LinearGradient(
                    colors: [highlightColor, highlightColor.opacity(0.0)],
                    startPoint: .top,
                    endPoint: .center
                ),
                lineWidth: 1
            )
            .allowsHitTesting(false)
    }
}
