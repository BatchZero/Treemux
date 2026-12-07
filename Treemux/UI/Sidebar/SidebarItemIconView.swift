//
//  SidebarItemIconView.swift
//  Treemux
//

import AppKit
import SwiftUI

// MARK: - Activity Indicator State

/// Semantic activity indicator for sidebar project and worktree icons.
///
/// Ordered from lowest to highest priority:
/// `none < backgroundSession < sessionRunning < working < attention(done < error < blocked)`
enum SidebarIconActivityIndicator: Hashable, Sendable {
    /// No live terminal session (neither opened in the GUI nor alive in the background server).
    case none
    /// At least one alive terminal session exists in the background daemon server
    /// for this node, while no GUI session controller is opened yet (hollow ring).
    case backgroundSession
    /// At least one opened terminal session is alive and currently idle (neutral solid dot).
    case sessionRunning
    /// An agent or progress-reporting task is actively running in an opened or
    /// background server session (accent breathing dot).
    case working
    /// Unviewed attention (blocked / error / done) or a pane reconnect failure.
    case attention(AgentAttentionKind)

    /// Strict precedence for aggregating indicators across panes, tabs, and worktrees.
    var priority: Int {
        switch self {
        case .none:
            return 0
        case .backgroundSession:
            return 1
        case .sessionRunning:
            return 2
        case .working:
            return 3
        case .attention(.longCommand):
            return 4
        case .attention(.done):
            return 5
        case .attention(.error):
            return 6
        case .attention(.blocked):
            return 7
        }
    }

    /// Returns whichever of `self` and `other` carries higher visual priority.
    func merged(with other: SidebarIconActivityIndicator) -> SidebarIconActivityIndicator {
        other.priority > priority ? other : self
    }

    /// Theme-token color for the badge. Rows resolve this once because hosted
    /// sidebar icon views cannot read `@Environment(ThemeManager.self)`.
    @MainActor
    func badgeColor(theme: ThemeManager) -> Color {
        switch self {
        case .attention(.blocked):
            return theme.warningColor
        case .attention(.error):
            return theme.dangerColor
        case .attention(.done), .attention(.longCommand):
            return theme.successColor
        case .working:
            return theme.accentColor
        case .sessionRunning, .backgroundSession:
            return theme.textSecondary
        case .none:
            return .clear
        }
    }

    /// Hollow ring distinguishes unvisited background server sessions from opened ones.
    var badgeStyle: SidebarIconActivityBadge.Style {
        self == .backgroundSession ? .hollow : .solid
    }

    /// Motion role for the badge; only active work and blocked prompts pulse.
    func pulseMode(isAnimated: Bool) -> SidebarIconActivityBadge.PulseMode {
        guard isAnimated else { return .staticDot }
        switch self {
        case .working:
            return .working
        case .attention(.blocked):
            return .attention
        case .none, .backgroundSession, .sessionRunning, .attention:
            return .staticDot
        }
    }
}

/// Aggregated activity state and live/background terminal counts for one sidebar node.
struct SidebarActivitySummary: Hashable, Sendable {
    var indicator: SidebarIconActivityIndicator = .none
    /// Alive opened terminal panes belonging to this node.
    var activeSessionCount: Int = 0
    /// Alive unattached background daemon sessions belonging to this node.
    var backgroundSessionCount: Int = 0

    static let empty = SidebarActivitySummary()

    var totalSessionCount: Int {
        activeSessionCount + backgroundSessionCount
    }

    /// Concise localized tooltip explaining both the indicator state and how many
    /// terminals are live locally vs. still running in the background server.
    var tooltipText: String? {
        guard indicator != .none else { return nil }
        let countText = formattedSessionCounts()

        switch indicator {
        case .sessionRunning:
            return countText ?? String(localized: "Active terminal session", bundle: L10n.bundle)
        case .backgroundSession:
            return countText ?? String(localized: "Background server session", bundle: L10n.bundle)
        case .working:
            let headline = String(localized: "Agent working", bundle: L10n.bundle)
            return combine(headline: headline, detail: countText)
        case .attention(.blocked):
            let headline = String(localized: "Waiting for your attention", bundle: L10n.bundle)
            return combine(headline: headline, detail: countText)
        case .attention(.error):
            let headline = String(localized: "Error in terminal", bundle: L10n.bundle)
            return combine(headline: headline, detail: countText)
        case .attention(.done), .attention(.longCommand):
            let headline = String(localized: "Task finished", bundle: L10n.bundle)
            return combine(headline: headline, detail: countText)
        case .none:
            return nil
        }
    }

    private func combine(headline: String, detail: String?) -> String {
        guard let detail else { return headline }
        return "\(headline) · \(detail)"
    }

    private func formattedSessionCounts() -> String? {
        if activeSessionCount > 0 && backgroundSessionCount > 0 {
            return String.localizedStringWithFormat(
                String(localized: "%lld active, %lld in background server", bundle: L10n.bundle),
                activeSessionCount,
                backgroundSessionCount
            )
        }
        if activeSessionCount > 0 {
            if activeSessionCount == 1 {
                return String(localized: "1 active terminal", bundle: L10n.bundle)
            }
            return String.localizedStringWithFormat(
                String(localized: "%lld active terminals", bundle: L10n.bundle),
                activeSessionCount
            )
        }
        if backgroundSessionCount > 0 {
            if backgroundSessionCount == 1 {
                return String(localized: "1 terminal in background server", bundle: L10n.bundle)
            }
            return String.localizedStringWithFormat(
                String(localized: "%lld terminals in background server", bundle: L10n.bundle),
                backgroundSessionCount
            )
        }
        return nil
    }
}

// MARK: - Icon View

/// Renders a sidebar icon as a rounded-rectangle (or circular) tile with an SF Symbol
/// and an optional semantic activity indicator at the bottom-right corner.
struct SidebarItemIconView: View {
    let icon: SidebarItemIcon
    let size: CGFloat
    var usesCircularShape: Bool = false
    var activityIndicator: SidebarIconActivityIndicator = .none
    var isEmphasized: Bool = false
    /// Cutout ring color separating the badge from the icon tile. Threaded from
    /// the row because this subtree is NSHostingView-hosted without ThemeManager.
    var activityRingColor: Color = .clear
    /// Semantic fill/stroke color for the activity badge, resolved from ThemeManager
    /// by the caller.
    var activityColor: Color = .clear
    /// Optional localized tooltip describing the badge state and session counts.
    var activityTooltip: String? = nil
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

            if activityIndicator != .none {
                SidebarIconActivityBadge(
                    size: size,
                    color: activityColor,
                    ringColor: activityRingColor,
                    style: activityIndicator.badgeStyle,
                    pulseMode: activityIndicator.pulseMode(isAnimated: isAnimated)
                )
                .offset(x: 2, y: 2)
            }
        }
        .frame(width: size + 2, height: size + 2)
        .help(activityTooltip ?? "")
        .accessibilityValue(activityTooltip ?? "")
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

/// Semantic indicator shown at the bottom-right of a sidebar icon. Supports
/// solid dots (opened sessions, working agents, attention) and hollow rings
/// (unvisited background server sessions), with motion paused when inactive
/// or under Reduce Motion.
struct SidebarIconActivityBadge: View {
    enum Style: Equatable {
        case solid
        case hollow
    }

    enum PulseMode: Hashable, Equatable {
        case staticDot
        case working
        case attention

        /// Maximum outer expansion scale for the diffusing pulse halo.
        var haloTargetScale: CGFloat {
            switch self {
            case .staticDot: return 1.0
            case .working: return 2.05
            case .attention: return 2.35
            }
        }

        /// Starting opacity of the diffusing halo before it fades to zero.
        var haloStartOpacity: Double {
            switch self {
            case .staticDot: return 0.0
            case .working: return 0.72
            case .attention: return 0.85
            }
        }

        /// Duration (seconds) for one outward ripple cycle.
        var haloDuration: CFTimeInterval {
            switch self {
            case .staticDot: return 0
            case .working: return 1.8
            case .attention: return 1.1
            }
        }
    }

    let size: CGFloat
    let color: Color
    /// Cutout ring color separating the badge from the icon tile. Passed in
    /// (NOT via environment injection): this view is hosted inside
    /// `SidebarCellView`'s NSHostingView, which does not inject `ThemeManager`.
    var ringColor: Color = .clear
    var style: Style = .solid
    var pulseMode: PulseMode = .staticDot

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.controlActiveState) private var controlActiveState

    private var badgeSize: CGFloat {
        max(6, size * 0.28)
    }

    private var shouldAnimate: Bool {
        pulseMode != .staticDot && !reduceMotion && controlActiveState != .inactive
    }

    var body: some View {
        ZStack {
            // Cutout backdrop sits at the bottom so the icon tile never bleeds
            // into the badge, while keeping the pulse halo unobstructed above it.
            Circle()
                .fill(ringColor)
                .frame(width: badgeSize + 2.5, height: badgeSize + 2.5)
            if shouldAnimate {
                ActivityPulseHalo(
                    diameter: badgeSize,
                    color: color,
                    mode: pulseMode
                )
            }
            switch style {
            case .solid:
                Circle()
                    .fill(color)
                    .frame(width: badgeSize, height: badgeSize)
            case .hollow:
                Circle()
                    .strokeBorder(color, lineWidth: 1.5)
                    .frame(width: badgeSize + 0.5, height: badgeSize + 0.5)
            }
        }
    }
}

/// Outward-diffusing halo shared by sidebar and tab activity indicators.
/// Uses a Core Animation `CAAnimationGroup` hosted in an `NSViewRepresentable`
/// so the repeating pulse runs cleanly in the render server without SwiftUI
/// `NSHostingView` transaction-coalescing issues or main-thread timer wakeups.
struct ActivityPulseHalo: View {
    let diameter: CGFloat
    let color: Color
    let mode: SidebarIconActivityBadge.PulseMode

    var body: some View {
        ActivityPulseHaloLayerView(
            diameter: diameter,
            color: NSColor(color),
            targetScale: mode.haloTargetScale,
            startOpacity: Float(mode.haloStartOpacity),
            duration: mode.haloDuration
        )
        .frame(width: diameter, height: diameter)
        .allowsHitTesting(false)
    }
}

private struct ActivityPulseHaloLayerView: NSViewRepresentable {
    let diameter: CGFloat
    let color: NSColor
    let targetScale: CGFloat
    let startOpacity: Float
    let duration: CFTimeInterval

    func makeNSView(context: Context) -> PulseHaloNSView {
        let view = PulseHaloNSView()
        view.configure(
            diameter: diameter,
            color: color,
            targetScale: targetScale,
            startOpacity: startOpacity,
            duration: duration
        )
        return view
    }

    func updateNSView(_ nsView: PulseHaloNSView, context: Context) {
        nsView.configure(
            diameter: diameter,
            color: color,
            targetScale: targetScale,
            startOpacity: startOpacity,
            duration: duration
        )
    }
}

private final class PulseHaloNSView: NSView {
    static let animationKey = "treemux.activityPulse"

    private let haloLayer = CALayer()
    private var currentDiameter: CGFloat = 0
    private var currentTargetScale: CGFloat = 1
    private var currentStartOpacity: Float = 0
    private var currentDuration: CFTimeInterval = 0

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.masksToBounds = false
        layer?.addSublayer(haloLayer)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        nil
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        layer?.masksToBounds = false
        if window != nil {
            restartAnimationIfNeeded(force: true)
        } else {
            haloLayer.removeAnimation(forKey: Self.animationKey)
        }
    }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        haloLayer.bounds = CGRect(x: 0, y: 0, width: currentDiameter, height: currentDiameter)
        haloLayer.position = CGPoint(x: bounds.midX, y: bounds.midY)
        haloLayer.cornerRadius = currentDiameter / 2
        CATransaction.commit()
    }

    func configure(
        diameter: CGFloat,
        color: NSColor,
        targetScale: CGFloat,
        startOpacity: Float,
        duration: CFTimeInterval
    ) {
        let resolvedColor = color.usingColorSpace(.sRGB)?.cgColor ?? color.cgColor
        let geometryChanged = currentDiameter != diameter
        let paramsChanged = currentTargetScale != targetScale
            || currentStartOpacity != startOpacity
            || currentDuration != duration

        currentDiameter = diameter
        currentTargetScale = targetScale
        currentStartOpacity = startOpacity
        currentDuration = duration

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        haloLayer.backgroundColor = resolvedColor
        if geometryChanged {
            haloLayer.bounds = CGRect(x: 0, y: 0, width: diameter, height: diameter)
            haloLayer.cornerRadius = diameter / 2
            haloLayer.position = CGPoint(x: bounds.midX, y: bounds.midY)
        }
        CATransaction.commit()

        restartAnimationIfNeeded(force: paramsChanged)
    }

    private func restartAnimationIfNeeded(force: Bool) {
        guard window != nil, currentDuration > 0, currentTargetScale > 1.0 else {
            haloLayer.removeAnimation(forKey: Self.animationKey)
            return
        }
        if !force, haloLayer.animation(forKey: Self.animationKey) != nil {
            return
        }

        let scale = CABasicAnimation(keyPath: "transform.scale")
        scale.fromValue = 1.0
        scale.toValue = currentTargetScale

        let opacity = CABasicAnimation(keyPath: "opacity")
        opacity.fromValue = currentStartOpacity
        opacity.toValue = 0.0

        let group = CAAnimationGroup()
        group.animations = [scale, opacity]
        group.duration = currentDuration
        group.timingFunction = CAMediaTimingFunction(name: .easeOut)
        group.repeatCount = .infinity
        group.isRemovedOnCompletion = false

        haloLayer.opacity = 0
        haloLayer.add(group, forKey: Self.animationKey)
    }
}
