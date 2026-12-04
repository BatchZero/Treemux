//
//  AgentActivityPopover.swift
//  Treemux
//

import SwiftUI

/// Toolbar button + popover listing every pane that is working or waiting for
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
            Image(systemName: unread > 0 ? "bell.badge.fill" : "bell")
                // Resting toolbar icons use the label color; accent is reserved
                // for "there is something unread" (spec §5.7).
                .foregroundStyle(unread > 0 ? theme.accentColor : theme.textPrimary)
        }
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

    /// Reading `activityRevision` inside `body` keeps the list live: the
    /// coordinator bumps it on every status mutation of any pane.
    private var entries: [AgentActivityCoordinator.Entry] {
        let coordinator = AgentActivityCoordinator.shared
        _ = coordinator.activityRevision
        return coordinator.entries()
    }

    private var attentionEntries: [AgentActivityCoordinator.Entry] {
        entries.filter { $0.status?.state == .blocked || $0.status?.state == .error || $0.bellPending }
    }

    private var workingEntries: [AgentActivityCoordinator.Entry] {
        entries.filter { $0.status?.state == .working && !$0.bellPending }
    }

    private var recentEntries: [AgentActivityCoordinator.Entry] {
        let prioritized = Set(attentionEntries.map(\.id) + workingEntries.map(\.id))
        return entries.filter { !prioritized.contains($0.id) }
    }

    var body: some View {
        let items = entries
        let attention = attentionEntries
        let working = workingEntries
        let recent = recentEntries
        VStack(alignment: .leading, spacing: 0) {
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
