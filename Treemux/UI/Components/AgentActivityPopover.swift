//
//  AgentActivityPopover.swift
//  Treemux
//

import SwiftUI

/// Chrome button + popover listing every pane that is working or waiting for
/// the user, across all workspaces. Clicking a row reveals the pane.
struct AgentActivityToolbarButton: View {
    @Environment(ThemeManager.self) private var theme
    @Environment(WorkspaceStore.self) private var store
    private var coordinator: AgentActivityCoordinator { AgentActivityCoordinator.shared }
    @State private var isPresented = false

    var body: some View {
        let unread = coordinator.unreadCount
        Button {
            isPresented = true
        } label: {
            if unread > 0 {
                Image(systemName: "bell.badge.fill")
                    .font(DesignFonts.glyph(13, weight: .regular))
                    .symbolRenderingMode(.palette)
                    .foregroundStyle(theme.accentColor, theme.textPrimary)
                    .frame(width: 24, height: 24)
            } else {
                Image(systemName: "bell")
                    .font(DesignFonts.glyph(13, weight: .regular))
                    .frame(width: 24, height: 24)
            }
        }
        .buttonStyle(.icon(.s, isActive: isPresented))
        .frame(width: 24, height: 24)
        .help("Agent Activity")
        .accessibilityLabel(Text("Agent Activity"))
        .popover(isPresented: $isPresented, arrowEdge: .bottom) {
            AgentActivityPopover { paneID in
                isPresented = false
                store.revealPane(paneID)
            }
            .environment(theme)
        }
    }
}

struct AgentActivityPopover: View {
    @Environment(ThemeManager.self) private var theme
    let onReveal: (UUID) -> Void

    var body: some View {
        let coordinator = AgentActivityCoordinator.shared
        let _ = coordinator.activityRevision
        // Fetch once per body pass and partition in a single O(N) sweep (was 6× `entries()`).
        let items = coordinator.entries()
        var attention: [AgentActivityCoordinator.Entry] = []
        var working: [AgentActivityCoordinator.Entry] = []
        var recent: [AgentActivityCoordinator.Entry] = []
        for entry in items {
            if entry.status?.state == .blocked || entry.status?.state == .error || entry.bellPending {
                attention.append(entry)
            } else if entry.status?.state == .working {
                working.append(entry)
            } else {
                recent.append(entry)
            }
        }
        return VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text("Agent Activity")
                    .font(DesignFonts.sectionTitle)
                    .foregroundStyle(theme.textPrimary)
                Spacer()
                Text("\(items.count)")
                    .font(DesignFonts.dataMicro)
                    .monospacedDigit()
                    .foregroundStyle(theme.textSecondary)
                    .frame(height: 16)
                    .padding(.horizontal, Spacing.p8)
                    .background(
                        theme.controlColor,
                        in: Capsule()
                    )
            }
            .padding(.horizontal, Spacing.p16)
            .padding(.top, Spacing.p16)
            .padding(.bottom, Spacing.p12)
            .hairline(.bottom)

            if items.isEmpty {
                VStack(spacing: Spacing.p8) {
                    Image(systemName: "bell.slash")
                        .font(DesignFonts.glyph(18))
                        .foregroundStyle(theme.textMuted)
                        .frame(width: 36, height: 36)
                        .background(
                            theme.controlColor,
                            in: RoundedRectangle(cornerRadius: Radius.md, style: .continuous)
                        )
                    Text("Nothing needs your attention")
                        .font(DesignFonts.callout)
                        .foregroundStyle(theme.textSecondary)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, Spacing.p24)
                .padding(.horizontal, Spacing.p16)
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: Spacing.p4) {
                        if !attention.isEmpty {
                            sectionHeader("Needs Attention", color: theme.warningColor)
                            ForEach(attention) { entry in
                                AgentActivityRow(entry: entry) { onReveal(entry.paneID) }
                            }
                        }
                        if !working.isEmpty {
                            sectionHeader("Working", color: theme.accentColor)
                            ForEach(working) { entry in
                                AgentActivityRow(entry: entry) { onReveal(entry.paneID) }
                            }
                        }
                        if !recent.isEmpty {
                            sectionHeader("Recent", color: theme.textSecondary)
                            ForEach(recent) { entry in
                                AgentActivityRow(entry: entry) { onReveal(entry.paneID) }
                            }
                        }
                    }
                    .padding(Spacing.p8)
                }
                .frame(maxHeight: 400)
            }
        }
        .frame(width: 348)
        .background(theme.elevatedColor)
        .presentationBackground(theme.elevatedColor)
    }

    private func sectionHeader(_ title: LocalizedStringKey, color: Color) -> some View {
        HStack(spacing: Spacing.p4) {
            Circle()
                .fill(color)
                .frame(width: 5, height: 5)
            Text(title)
                .font(DesignFonts.chromeStrong)
                .foregroundStyle(theme.textSecondary)
        }
        .padding(.horizontal, Spacing.p8)
        .padding(.top, Spacing.p8)
        .padding(.bottom, Spacing.p2)
    }
}

private struct AgentActivityRow: View {
    @Environment(ThemeManager.self) private var theme
    let entry: AgentActivityCoordinator.Entry
    let onReveal: () -> Void
    @State private var isHovered = false

    var body: some View {
        Button(action: onReveal) {
            HStack(spacing: Spacing.p8) {
                // Leading icon: the tool that owns the pane, else a bell for a
                // pending terminal bell, else a plain terminal glyph. The status
                // glyph is trailing-only, so it is never drawn twice.
                if let tool = entry.tool {
                    AgentToolIcon(tool: tool, size: 14)
                } else {
                    Image(systemName: entry.bellPending ? "bell" : "terminal")
                        .font(DesignFonts.glyph(14))
                        .foregroundStyle(theme.textMuted)
                }
                VStack(alignment: .leading, spacing: Spacing.p2) {
                    Text(entry.title)
                        .font(DesignFonts.callout.weight(.medium))
                        .foregroundStyle(theme.textPrimary)
                        .lineLimit(1)
                    Text(subtitle)
                        .font(DesignFonts.caption)
                        .foregroundStyle(theme.textSecondary)
                        .lineLimit(1)
                }
                Spacer()
                if let status = entry.status {
                    AgentStatusGlyph(status: status, size: 12)
                }
            }
            .padding(.horizontal, Spacing.p8)
            .padding(.vertical, Spacing.p8)
            .frame(minHeight: 44)
            .background(
                RoundedRectangle(cornerRadius: Radius.md, style: .continuous)
                    .fill(theme.hoverColor)
                    .opacity(isHovered ? 1 : 0)
                    .animation(Motion.hoverAnimation(isHovered), value: isHovered)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
        .help(entry.status?.message ?? String(localized: "Reveal this pane", bundle: L10n.bundle))
    }

    private var subtitle: String {
        var parts: [String] = []
        if let state = entry.status?.state {
            parts.append(state.localizedName)
        } else if entry.bellPending {
            parts.append(String(localized: "Terminal bell", bundle: L10n.bundle))
        }
        if !entry.workspaceName.isEmpty { parts.append(entry.workspaceName) }
        return parts.joined(separator: " · ")
    }
}

// MARK: - In-app floating notification banners

/// Floating notification cards anchored at the top-trailing edge of an active
/// Treemux window. Click a card to jump directly to its source pane.
struct AgentNotificationBannerOverlay: View {
    @Environment(ThemeManager.self) private var theme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.controlActiveState) private var controlActiveState
    private var coordinator: AgentActivityCoordinator { AgentActivityCoordinator.shared }

    /// Distance from the window's top edge to the first banner card, aligned
    /// with the top-chrome outer inset (`8pt`) so notifications float cleanly
    /// in the window's top-right corner rather than inside the pane canvas.
    static let topInset: CGFloat = WindowChromeMetrics.topOuterInset

    /// Distance from the window's trailing edge, matching the stage card and
    /// concentric with the `Radius.lg` card inside the window corner.
    static let trailingInset: CGFloat = Spacing.p8

    var body: some View {
        let banners = controlActiveState == .inactive ? [] : coordinator.activeBanners
        VStack(alignment: .trailing, spacing: Spacing.p8) {
            ForEach(banners) { item in
                AgentNotificationBannerCard(
                    item: item,
                    onActivate: { coordinator.activateBanner(item) },
                    onDismiss: { coordinator.dismissBanner(item.id) }
                )
                .transition(
                    reduceMotion
                        ? .opacity
                        : .asymmetric(
                            insertion: .opacity.combined(with: .move(edge: .top)),
                            removal: .opacity
                        )
                )
            }
        }
        .padding(.top, Self.topInset)
        .padding(.trailing, Self.trailingInset)
        .animation(
            Motion.adaptive(Motion.smooth, reduceMotion: reduceMotion),
            value: banners.map(\.id)
        )
        .ignoresSafeArea(.container, edges: .top)
    }
}

private struct AgentNotificationBannerCard: View {
    @Environment(ThemeManager.self) private var theme
    let item: AgentActivityCoordinator.AgentBannerItem
    let onActivate: () -> Void
    let onDismiss: () -> Void
    @State private var isHovered = false

    private var shape: RoundedRectangle {
        RoundedRectangle(cornerRadius: Radius.lg, style: .continuous)
    }

    private var accentColor: Color {
        switch item.kind {
        case .blocked: return theme.warningColor
        case .error: return theme.dangerColor
        case .done, .longCommand: return theme.successColor
        }
    }

    private var accentSymbol: String {
        switch item.kind {
        case .blocked: return "exclamationmark.circle.fill"
        case .error: return "xmark.circle.fill"
        case .done, .longCommand: return "checkmark.circle.fill"
        }
    }

    private var detailText: String? {
        if let body = item.body, !body.isEmpty {
            return body
        }
        return item.workspaceName.isEmpty ? nil : item.workspaceName
    }

    var body: some View {
        HStack(alignment: .top, spacing: Spacing.p12) {
            Button(action: onActivate) {
                HStack(alignment: .top, spacing: Spacing.p8) {
                    ZStack(alignment: .bottomTrailing) {
                        if let tool = item.tool {
                            AgentToolIcon(tool: tool, size: 15, emphasized: true)
                                .frame(width: 24, height: 24)
                                .background(
                                    theme.controlColor,
                                    in: RoundedRectangle(cornerRadius: Radius.sm, style: .continuous)
                                )
                        } else {
                            Image(systemName: accentSymbol)
                                .font(DesignFonts.glyph(15))
                                .foregroundStyle(accentColor)
                                .frame(width: 24, height: 24)
                        }
                        if item.tool != nil {
                            Circle()
                                .fill(accentColor)
                                .frame(width: 8, height: 8)
                                .overlay(Circle().strokeBorder(theme.elevatedColor, lineWidth: 1.5))
                                .offset(x: 2, y: 2)
                        }
                    }

                    VStack(alignment: .leading, spacing: Spacing.p2) {
                        HStack(spacing: Spacing.p4) {
                            Text(item.title)
                                .font(DesignFonts.chromeStrong)
                                .foregroundStyle(theme.textPrimary)
                                .lineLimit(1)
                            if !item.workspaceName.isEmpty, item.body != nil {
                                let workspaceTag = "· \(item.workspaceName)"
                                Text(workspaceTag)
                                    .font(DesignFonts.caption)
                                    .foregroundStyle(theme.textMuted)
                                    .lineLimit(1)
                            }
                        }
                        if let detail = detailText {
                            Text(detail)
                                .font(DesignFonts.caption)
                                .foregroundStyle(theme.textSecondary)
                                .lineLimit(2)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            Button(action: onDismiss) {
                Image(systemName: "xmark")
                    .font(DesignFonts.glyph(10, weight: .semibold))
                    .foregroundStyle(theme.textMuted)
                    .frame(width: 18, height: 18)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(Text("Dismiss notification"))
        }
        .padding(.horizontal, Spacing.p12)
        .padding(.vertical, Spacing.p12)
        .frame(width: 320)
        .background(theme.elevatedColor, in: shape)
        .overlay(
            TopSpecularHighlight(
                cornerRadius: Radius.lg,
                highlightColor: theme.innerHighlightColor
            )
        )
        .overlay(
            shape.strokeBorder(
                isHovered ? theme.accentColor.opacity(0.6) : theme.borderStrongColor,
                lineWidth: 1
            )
        )
        .shadow(
            color: Shadow.popover.resolvedColor(isDark: theme.isDarkAppearance),
            radius: Shadow.popover.radius,
            y: Shadow.popover.y
        )
        .onHover { isHovered = $0 }
    }
}
