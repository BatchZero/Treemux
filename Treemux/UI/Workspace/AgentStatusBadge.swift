//
//  AgentStatusBadge.swift
//  Treemux
//

import SwiftUI

/// Compact status glyph for one agent state, drawn with theme tokens only.
///
/// working → accent ring (pie slice when a progress value is known),
/// blocked → warning `!`, done → success `✓`, error → danger `✕`,
/// idle → neutral hollow dot, bell → neutral bell. No breathing animation
/// (the 2026-05 decision to drop pulses stands); everything is static.
struct AgentStatusGlyph: View {
    @Environment(ThemeManager.self) private var theme
    let status: AgentStatusRecord
    var size: CGFloat = 10

    var body: some View {
        switch status.state {
        case .working:
            workingRing
        case .blocked:
            AgentStatusGlyph.marker("exclamationmark", color: theme.warningColor, size: size)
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

    /// Static ring; a known progress value is shown as a filled pie sector.
    private var workingRing: some View {
        ZStack {
            Circle()
                .strokeBorder(theme.accentColor.opacity(0.35), lineWidth: 1.5)
            if let progress = status.progress {
                Circle()
                    .trim(from: 0, to: max(0.001, min(1, progress / 100)))
                    .stroke(theme.accentColor, style: StrokeStyle(lineWidth: 1.5, lineCap: .round))
                    .rotationEffect(.degrees(-90))
            } else {
                Circle()
                    .fill(theme.accentColor.opacity(0.6))
                    .frame(width: size * 0.5, height: size * 0.5)
            }
        }
        .frame(width: size, height: size)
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
/// no brand logos — tinted by the theme so it reads in light and dark.
struct AgentToolIcon: View {
    @Environment(ThemeManager.self) private var theme
    let tool: AgentTool
    var size: CGFloat = 11
    var emphasized = false

    var body: some View {
        Image(systemName: tool.descriptor.symbolName)
            .font(DesignFonts.glyph(size, weight: .semibold))
            .symbolRenderingMode(.monochrome)
            .foregroundStyle(emphasized ? theme.textPrimary : theme.textSecondary)
            .accessibilityLabel(tool.descriptor.displayName)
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
        if let status = activity.status {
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
