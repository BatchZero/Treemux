//
//  SidebarInfoBadge.swift
//  Treemux
//

import SwiftUI

/// A reusable capsule-shaped badge for sidebar row metadata (design spec §5.4
/// "badge-label": 16pt capsule, 10pt medium SF `badgeLabel`, semantic
/// container/text color pair from the active theme).
struct SidebarInfoBadge: View {
    enum Tone {
        case neutral
        case accent
        case success
        case subtleSuccess
        case warning
    }

    let text: LocalizedStringKey
    let tone: Tone
    /// Plain value, never `@Environment`: the badge renders inside the sidebar
    /// rows' NSHostingView, where environment injection is forbidden — see
    /// `SidebarNodeRow`.
    let theme: ThemeManager

    /// Semantic container fill + text pair for the tone. `success` and
    /// `subtleSuccess` both resolve to the tinted container pair; the container
    /// fill is already the "subtle" treatment on a themed surface.
    private var colors: (fill: Color, text: Color) {
        switch tone {
        case .neutral:
            return (theme.controlColor, theme.textSecondary)
        case .accent:
            return (theme.accentContainerColor, theme.onAccentContainerColor)
        case .success, .subtleSuccess:
            return (theme.successContainerColor, theme.successColor)
        case .warning:
            return (theme.warningContainerColor, theme.warningColor)
        }
    }

    var body: some View {
        Text(text)
            .font(DesignFonts.badgeLabel)
            .foregroundStyle(colors.text)
            .lineLimit(1)
            .fixedSize(horizontal: true, vertical: false)
            .padding(.horizontal, Spacing.p8)
            .frame(height: 16)
            .background(colors.fill, in: Capsule())
            .overlay(Capsule().strokeBorder(colors.text.opacity(0.18), lineWidth: 0.75))
            .fixedSize(horizontal: true, vertical: true)
    }
}
