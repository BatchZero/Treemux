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
    /// Resolved theme appearance threaded from the parent so the tile uses
    /// airy pastel surfaces in light mode and deep surfaces in dark mode
    /// without reading `@Environment(ThemeManager.self)`.
    var appearance: ThemeAppearance = .light
    /// Whether ambient activity motion should animate (paused when inactive).
    var isAnimated: Bool = true

    private var palette: SidebarIconPaletteDescriptor {
        icon.palette.descriptor(for: appearance)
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
                .overlay(
                    backgroundShape
                        .strokeBorder(palette.border.opacity(appearance == .light ? 0.55 : 0.28), lineWidth: 0.75)
                )

            switch activityIndicator {
            case .working:
                SidebarIconActivityBadge(
                    size: size,
                    color: palette.foreground,
                    ringColor: activityRingColor,
                    pulseMode: isAnimated ? .working : .staticDot
                )
                .offset(x: 2, y: 2)
            case .attention(let kind):
                SidebarIconActivityBadge(
                    size: size,
                    color: attentionColor,
                    ringColor: activityRingColor,
                    pulseMode: (isAnimated && kind == .blocked) ? .attention : .staticDot
                )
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

/// Activity dot shown at the bottom-right of a sidebar icon. Supports gentle
/// breathing (`working`), brisk pulse (`attention`), or static rendering when
/// inactive or under Reduce Motion.
struct SidebarIconActivityBadge: View {
    enum PulseMode: Equatable {
        case staticDot
        case working
        case attention
    }

    let size: CGFloat
    let color: Color
    /// Ring color separating the dot from the icon tile. Passed in (NOT via
    /// environment injection): this view is hosted inside `SidebarCellView`'s
    /// NSHostingView, which does not inject `ThemeManager`.
    var ringColor: Color = .clear
    var pulseMode: PulseMode = .staticDot

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.controlActiveState) private var controlActiveState
    @State private var pulsing = false

    private var badgeSize: CGFloat {
        max(6, size * 0.28)
    }

    private var shouldAnimate: Bool {
        pulseMode != .staticDot && !reduceMotion && controlActiveState != .inactive
    }

    private var pulseAnimation: Animation {
        pulseMode == .attention ? Motion.attention : Motion.breathing
    }

    var body: some View {
        ZStack {
            if shouldAnimate {
                Circle()
                    .fill(color.opacity(pulseMode == .attention ? 0.35 : 0.24))
                    .frame(width: badgeSize, height: badgeSize)
                    .scaleEffect(pulsing ? (pulseMode == .attention ? 1.9 : 1.55) : 1.0)
                    .opacity(pulsing ? 0.0 : 0.9)
            }
            Circle()
                .fill(color)
                .frame(width: badgeSize, height: badgeSize)
                .overlay(Circle().stroke(ringColor, lineWidth: 1.5))
        }
        .onAppear { syncPulse() }
        .onChange(of: shouldAnimate) { _, _ in syncPulse() }
        .onChange(of: pulseMode) { _, _ in syncPulse() }
    }

    private func syncPulse() {
        guard shouldAnimate else {
            pulsing = false
            return
        }
        pulsing = false
        withAnimation(pulseAnimation) {
            pulsing = true
        }
    }
}
