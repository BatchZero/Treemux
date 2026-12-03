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

    var body: some View {
        let items = entries
        VStack(alignment: .leading, spacing: 0) {
            // Header (spec §4.1): 16 top / 12 bottom, 13pt semibold title,
            // badge-count for the number of entries.
            HStack {
                Text("Agent Activity")
                    .font(DesignFonts.sectionTitle)
                    .foregroundStyle(theme.textPrimary)
                Spacer()
                Text("\(items.count)")
                    .font(DesignFonts.dataMicro)
                    .foregroundStyle(theme.textSecondary)
                    .frame(height: 14)
                    .padding(.horizontal, Spacing.p4)
                    .background(
                        theme.controlColor,
                        in: RoundedRectangle(cornerRadius: Radius.xs, style: .continuous)
                    )
            }
            .padding(.horizontal, Spacing.p12)
            .padding(.top, Spacing.p16)
            .padding(.bottom, Spacing.p12)
            .hairline(.bottom)
            if items.isEmpty {
                Text("Nothing needs your attention")
                    .font(DesignFonts.caption)
                    .foregroundStyle(theme.textSecondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(Spacing.p12)
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: Spacing.p2) {
                        ForEach(items) { entry in
                            AgentActivityRow(entry: entry) { onReveal(entry.paneID) }
                        }
                    }
                    .padding(.vertical, Spacing.p4)
                }
                .frame(maxHeight: 400)
            }
        }
        .frame(width: 340)
        // Popovers are `raised` surfaces (spec §2.2), not pane chrome. The
        // presentation background repaints the system arrow/ring too, which
        // would otherwise keep the material color and show a seam in dark.
        .background(theme.raisedColor)
        .presentationBackground(theme.raisedColor)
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
                VStack(alignment: .leading, spacing: 1) {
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
                // Trailing status indicator: static by design (2026-05 decision,
                // no pulse); only the hover layer below animates.
                if let status = entry.status {
                    AgentStatusGlyph(status: status, size: 11)
                }
            }
            .padding(.horizontal, Spacing.p12)
            .padding(.vertical, Spacing.p8)
            .frame(minHeight: 40)
            .background(
                // Always-rendered hover layer; only its opacity animates so
                // status glyph changes inside the row stay unanimated.
                RoundedRectangle(cornerRadius: Radius.md)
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
