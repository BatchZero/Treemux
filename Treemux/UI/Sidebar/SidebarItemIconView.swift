//
//  SidebarItemIconView.swift
//  Treemux
//

import SwiftUI

// MARK: - Activity Indicator State

/// Activity indicator for sidebar icons.
enum SidebarIconActivityIndicator: Equatable {
    case none
    case working   // Static dot — terminal sessions are running
    /// Unviewed agent attention (blocked / error / done). Overrides `.working`
    /// when both apply; tone drives the badge color.
    case attention(AgentAttentionKind)

    /// Theme-token color for the attention tone. Rows call this because the
    /// hosted badge view cannot read `ThemeManager` from the environment.
    @MainActor
    func attentionColor(theme: ThemeManager) -> Color {
        switch self {
        case .attention(.blocked): return theme.warningColor
        case .attention(.error): return theme.dangerColor
        case .attention: return theme.successColor
        case .none, .working: return .clear
        }
    }
}

// MARK: - Icon View

/// Renders a sidebar icon as a rounded-rectangle (or circular) tile with an SF Symbol
/// and an optional activity dot at the bottom-right corner. The tile carries no
/// outer stroke (B5-1): it is the sidebar's only colored element and reads by
/// its fill alone; the customization sheet still uses `descriptor.border` for
/// its own selection ring.
struct SidebarItemIconView: View {
    let icon: SidebarItemIcon
    let size: CGFloat
    var usesCircularShape: Bool = false
    var activityIndicator: SidebarIconActivityIndicator = .none
    var activityPalette: SidebarIconPalette = .amber
    var isEmphasized: Bool = false
    /// Ring color for the activity badge. Threaded from the row (which holds the
    /// theme) because this subtree is NSHostingView-hosted without ThemeManager.
    var activityRingColor: Color = .clear
    /// Fill for the attention badge (theme warning / danger / success). Also
    /// threaded from the row; see `activityRingColor`.
    var attentionColor: Color = .clear

    private var palette: SidebarIconPaletteDescriptor {
        icon.palette.descriptor
    }

    /// Symbol font from the icon-size table (design spec §5.9): the 22pt
    /// workspace tile carries a 12pt semibold glyph, the 16pt worktree circle a
    /// 10pt medium one. Sizes outside the table (settings previews, icon
    /// picker) scale from the tile (~0.55x) and keep the semibold weight so
    /// weights stay within the typography scale (no `.bold`).
    private var glyphFont: Font {
        if usesCircularShape {
            return DesignFonts.glyph(10)
        }
        return DesignFonts.glyph(max(12, (size * 0.55).rounded()), weight: .semibold)
    }

    /// Tile shape: a circle for worktree rows, otherwise the 6pt radius
    /// reserved for sidebar icon tiles (`Radius.sm`).
    private var backgroundShape: some InsettableShape {
        RoundedRectangle(
            cornerRadius: usesCircularShape ? size / 2 : Radius.sm,
            style: .continuous
        )
    }

    var body: some View {
        ZStack(alignment: .bottomTrailing) {
            Image(systemName: icon.symbolName)
                .font(glyphFont)
                .symbolRenderingMode(.hierarchical)
                .foregroundStyle(palette.foreground)
                .frame(width: size, height: size)
                .background(background)

            switch activityIndicator {
            case .working:
                SidebarIconActivityBadge(size: size, palette: activityPalette, ringColor: activityRingColor)
                    .offset(x: 2, y: 2)
            case .attention:
                SidebarIconActivityBadge(size: size, palette: activityPalette, ringColor: activityRingColor)
                    .overlay(Circle().fill(attentionColor))
                    .offset(x: 2, y: 2)
            case .none:
                EmptyView()
            }
        }
        .frame(width: size + 2, height: size + 2)
    }

    @ViewBuilder
    private var background: some View {
        switch icon.fillStyle {
        case .solid:
            backgroundShape.fill(palette.solidBackground)
        case .gradient:
            backgroundShape.fill(
                LinearGradient(
                    colors: [palette.gradientStart, palette.gradientEnd],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                )
            )
        }
    }
}

// MARK: - Activity Badge

/// Static dot shown at the bottom-right of a sidebar icon when the node has
/// at least one running terminal session.
struct SidebarIconActivityBadge: View {
    let size: CGFloat
    let palette: SidebarIconPalette
    /// Ring color separating the dot from the icon tile. Passed in (NOT via
    /// environment injection): this view is hosted inside `SidebarCellView`'s
    /// NSHostingView, which does not inject `ThemeManager` — see `SidebarNodeRow`'s
    /// "no environment injection" contract. Injecting any environment object here
    /// crashes the app whenever an activity badge renders.
    // (Post-@Observable note: reads of theme/store/workspace reference props in
    // these bodies are now auto-tracked by Observation — a benign extra refresh
    // channel. The coordinator's manual fingerprint/.themeDidChange refresh
    // remains the authoritative path. Environment injection of ANY kind is
    // still forbidden here — see crash 678fda8.)
    var ringColor: Color = .clear

    private var activityColor: Color {
        palette.descriptor.gradientEnd
    }

    private var badgeSize: CGFloat {
        max(6, size * 0.28)
    }

    var body: some View {
        Circle()
            .fill(activityColor)
            .frame(width: badgeSize, height: badgeSize)
            // 1.5pt ring in the parent surface color (the row passes
            // `theme.sidebarBackground`) separates the dot from the tile
            // (§5.9). Static by design: no pulse, no animation.
            .overlay(Circle().stroke(ringColor, lineWidth: 1.5))
    }
}
