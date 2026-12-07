//
//  AgentStatusBadge.swift
//  Treemux
//

import SwiftUI

/// Compact status glyph for one agent state, drawn with theme tokens only.
///
/// working → accent ring (pie slice when progress is known; soft breathing core
///           when indeterminate),
/// blocked → amber attention marker with a calm pulse ring,
/// done    → success `✓`, error → danger `✕`,
/// idle    → neutral hollow dot.
/// All ambient motion pauses automatically when the window is inactive or when
/// Reduce Motion is enabled.
struct AgentStatusGlyph: View {
    @Environment(ThemeManager.self) private var theme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.controlActiveState) private var controlActiveState
    let status: AgentStatusRecord
    var size: CGFloat = 10
    @State private var pulsing = false

    private var shouldAnimate: Bool {
        !reduceMotion && controlActiveState != .inactive
    }

    private struct PulseTaskKey: Equatable {
        let shouldAnimate: Bool
        let state: AgentState
        let hasProgress: Bool
    }

    private var pulseTaskKey: PulseTaskKey {
        PulseTaskKey(
            shouldAnimate: shouldAnimate,
            state: status.state,
            hasProgress: status.progress != nil
        )
    }

    var body: some View {
        Group {
            switch status.state {
            case .working:
                workingRing
            case .blocked:
                blockedMarker
            case .done:
                AgentStatusGlyph.marker("checkmark", color: theme.successColor, size: size)
            case .error:
                AgentStatusGlyph.marker("xmark", color: theme.dangerColor, size: size)
            case .idle:
                Circle()
                    .strokeBorder(theme.textMuted, lineWidth: 1)
                    .frame(width: size, height: size)
            }
        }
        .task(id: pulseTaskKey) {
            pulsing = false
            guard shouldAnimate else { return }
            let animation: Animation?
            switch status.state {
            case .working where status.progress == nil:
                animation = Motion.breathing
            case .blocked:
                animation = Animation.easeOut(duration: 1.1).repeatForever(autoreverses: false)
            default:
                animation = nil
            }
            guard let animation else { return }
            try? await Task.sleep(nanoseconds: 16_000_000)
            guard !Task.isCancelled else { return }
            withAnimation(animation) { pulsing = true }
        }
    }

    /// Accent ring; shows a smooth pie arc when progress is known, or a gentle
    /// breathing core when working without a numeric percentage.
    private var workingRing: some View {
        ZStack {
            Circle()
                .strokeBorder(theme.accentColor.opacity(0.32), lineWidth: 1.5)
            if let progress = status.progress {
                Circle()
                    .trim(from: 0, to: max(0.001, min(1, progress / 100)))
                    .stroke(theme.accentColor, style: StrokeStyle(lineWidth: 1.5, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                    .animation(Motion.snappy, value: progress)
            } else {
                Circle()
                    .fill(theme.accentColor)
                    .frame(width: size * 0.48, height: size * 0.48)
                    .scaleEffect(pulsing ? 1.18 : 0.72)
                    .opacity(pulsing ? 0.95 : 0.42)
            }
        }
        .frame(width: size, height: size)
    }

    /// Calm amber attention marker with a soft pulsing halo while active.
    private var blockedMarker: some View {
        ZStack {
            if shouldAnimate {
                Circle()
                    .stroke(theme.warningColor.opacity(0.45), lineWidth: 1)
                    .frame(width: size, height: size)
                    .scaleEffect(pulsing ? 1.55 : 1.0)
                    .opacity(pulsing ? 0.0 : 0.85)
            }
            AgentStatusGlyph.marker("exclamationmark", color: theme.warningColor, size: size)
        }
    }

    /// Filled circle with an SF Symbol marker (`!`, `✓`, `✕`). Below 14pt the
    /// symbol would typeset under ~7pt (unreadable), so small sizes keep the
    /// ring + a solid center dot and let the semantic color carry the meaning.
    static func marker(_ symbol: String, color: Color, size: CGFloat) -> some View {
        Circle()
            .fill(color.opacity(0.18))
            .overlay(Circle().strokeBorder(color, lineWidth: 1))
            .overlay {
                if size < 14 {
                    Circle()
                        .fill(color)
                        .frame(width: size * 0.5, height: size * 0.5)
                } else {
                    Image(systemName: symbol)
                        .font(DesignFonts.glyph(size * 0.55, weight: .semibold))
                        .foregroundStyle(color)
                }
            }
            .frame(width: size, height: size)
    }
}

/// Monochrome glyph identifying an AI tool (or generic agent). Uniform style,
/// tinted by the theme so it reads cleanly in light and dark.
struct AgentToolIcon: View {
    @Environment(ThemeManager.self) private var theme
    let tool: AgentTool
    var size: CGFloat = 11
    var emphasized = false

    private var tint: Color {
        emphasized ? theme.textPrimary : theme.textSecondary
    }

    var body: some View {
        Group {
            if tool == .antigravity {
                AntigravityMarkShape()
                    .fill(tint)
                    .frame(width: size, height: size)
            } else {
                Image(systemName: tool.descriptor.symbolName)
                    .font(DesignFonts.glyph(size, weight: .semibold))
                    .symbolRenderingMode(.monochrome)
                    .foregroundStyle(tint)
            }
        }
        .accessibilityLabel(tool.descriptor.displayName)
    }
}

/// Crisp geometric Λ mark for Antigravity panes, echoing the icon grammar in
/// `Quiet Precision` without introducing un-themed bitmap colors.
private struct AntigravityMarkShape: Shape {
    func path(in rect: CGRect) -> Path {
        let w = rect.width
        let h = rect.height
        var path = Path()
        path.move(to: CGPoint(x: rect.minX + w * 0.50, y: rect.minY + h * 0.08))
        path.addLine(to: CGPoint(x: rect.minX + w * 0.92, y: rect.minY + h * 0.92))
        path.addLine(to: CGPoint(x: rect.minX + w * 0.69, y: rect.minY + h * 0.92))
        path.addLine(to: CGPoint(x: rect.minX + w * 0.50, y: rect.minY + h * 0.52))
        path.addLine(to: CGPoint(x: rect.minX + w * 0.31, y: rect.minY + h * 0.92))
        path.addLine(to: CGPoint(x: rect.minX + w * 0.08, y: rect.minY + h * 0.92))
        path.closeSubpath()
        return path
    }
}

/// Pane-header badge: tool icon + status glyph, with the agent's one-line
/// message as tooltip / accessibility help. Renders nothing when there is
/// neither an identified tool nor a status worth showing.
struct AgentStatusBadge: View {
    @Environment(ThemeManager.self) private var theme
    let activity: SessionActivityState
    var showsToolIcon = true

    var body: some View {
        if let tool = activity.tool {
            HStack(spacing: Spacing.p4) {
                if showsToolIcon {
                    AgentToolIcon(tool: tool, size: 10)
                }
                statusPart
            }
            .help(tooltip)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(tooltip)
        } else if let status = activity.status, status.state != .working || status.source == .notification {
            statusPart
                .help(tooltip)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(tooltip)
        } else if activity.bellPending {
            bell
                .help(String(localized: "Terminal bell", bundle: L10n.bundle))
                .accessibilityLabel(Text("Terminal bell"))
        }
    }

    @ViewBuilder
    private var statusPart: some View {
        if let status = activity.status, status.state != .idle {
            AgentStatusGlyph(status: status)
        } else if activity.bellPending {
            bell
        }
    }

    private var bell: some View {
        Image(systemName: "bell.fill")
            // 10pt is the glyph floor (HIG); the pane-header icon size.
            .font(DesignFonts.glyph(10))
            .foregroundStyle(theme.textSecondary)
    }

    private var tooltip: String {
        let name = activity.tool?.descriptor.displayName ?? String(localized: "Agent", bundle: L10n.bundle)
        if let message = activity.status?.message, !message.isEmpty {
            return "\(name): \(message)"
        }
        if let status = activity.status {
            return "\(name): \(status.state.localizedName)"
        }
        return name
    }
}

extension AgentState {
    /// Single-word localized name for tooltips and notifications.
    var localizedName: String {
        switch self {
        case .idle: return String(localized: "Idle", bundle: L10n.bundle)
        case .working: return String(localized: "Working", bundle: L10n.bundle)
        case .blocked: return String(localized: "Waiting for you", bundle: L10n.bundle)
        case .done: return String(localized: "Finished", bundle: L10n.bundle)
        case .error: return String(localized: "Error", bundle: L10n.bundle)
        }
    }
}
