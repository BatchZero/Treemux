//
//  DesignSystem.swift
//  Treemux
//
//  Fixed, theme-independent layout tokens. Colors come from the built-in
//  themes (ThemeManager); these do not. See
//  docs/plans/2026-12-01-visual-refresh-light-dark-design.md §4–§6.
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

    // Legacy names kept as aliases so existing call sites keep compiling.
    static let xxs: CGFloat = p4
    static let xs: CGFloat = p8
    static let sm: CGFloat = p12
    static let lg: CGFloat = p24
    static let xl: CGFloat = p32
    static let xxl: CGFloat = p48
}

/// Corner-radius scale, aligned with the macOS control radii (4 / 6 / 8 / 12 /
/// 16) plus the pill. Concentric shapes subtract their inset from the outer
/// radius (pane r12 with a 4pt inset -> inner r8).
enum Radius {
    static let xs: CGFloat = 4     // count badges, kbd keys, drag previews
    static let sm: CGFloat = 6     // buttons, sidebar icon tiles, sub-tab chips
    static let md: CGFloat = 8     // tab hover, sidebar selection, tree rows, palette rows
    static let lg: CGFloat = 12    // terminal pane card, appearance preview cards
    static let xl: CGFloat = 16    // command palette, popovers
    static let pill: CGFloat = 9999
}

/// Motion tokens. Durations are fixed; curves are chosen per property class
/// (opacity/color -> hover, position/size -> move, large surfaces ->
/// emphasized). Every fade animates opacity on an always-rendered layer so
/// the interpolation is linear and cheap; Reduce Motion keeps the opacity
/// fades (they are not motion) and drops displacement/scale.
enum Motion {
    enum Duration {
        static let fast: Double = 0.12
        static let base: Double = 0.18
        static let slow: Double = 0.24
    }

    /// Hover / press / state fades in.
    static let hover = Animation.easeOut(duration: Duration.fast)
    /// Hover fades out faster so there is no trailing smear.
    static let hoverOut = Animation.easeOut(duration: 0.08)
    /// Selection indicators changing position.
    static let move = Animation.spring(duration: 0.25, bounce: 0.2)
    /// Drag-reorder settling.
    static let reorder = Animation.spring(duration: 0.25, bounce: 0.3)
    /// Large surfaces appearing (command palette, pane insert).
    static let emphasized = Animation.easeInOut(duration: Duration.slow)
    /// Dismissals (palette, popover content).
    static let exit = Animation.easeIn(duration: 0.16)
    /// Hero button press.
    static let press = Animation.easeOut(duration: 0.10)
    /// Reduce Motion fallback: same duration, opacity only.
    static let reduced = Animation.easeInOut(duration: Duration.fast)

    /// Picks the animation for a hover flag flipping to `hovered`.
    static func hoverAnimation(_ hovered: Bool) -> Animation {
        hovered ? hover : hoverOut
    }
}

/// Elevation. Shadows are the only non-token color exception: they are
/// derived from the light appearance's text color at a fixed alpha, and the
/// dark appearance draws none (dark surfaces separate by tone, not shadow).
enum Shadow {
    case selection
    case popover

    var color: Color {
        switch self {
        case .selection: return Color(hex: "#1F23281A")
        case .popover: return Color(hex: "#1F232826")
        }
    }

    var radius: CGFloat {
        switch self {
        case .selection: return 2
        case .popover: return 12
        }
    }

    var y: CGFloat {
        switch self {
        case .selection: return 1
        case .popover: return 4
        }
    }
}
