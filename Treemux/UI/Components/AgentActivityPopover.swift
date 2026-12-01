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
                .foregroundStyle(unread > 0 ? theme.accentColor : theme.textSecondary)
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
            HStack {
                Text("Agent Activity")
                    .font(DesignFonts.sectionTitle)
                Spacer()
                Text("\(items.count)")
                    .font(DesignFonts.chromeCaption)
                    .foregroundStyle(theme.textSecondary)
            }
            .padding(.horizontal, Spacing.sm)
            .padding(.vertical, Spacing.xs)
            Divider()
            if items.isEmpty {
                Text("Nothing needs your attention")
                    .font(DesignFonts.chromeCaption)
                    .foregroundStyle(theme.textSecondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(Spacing.sm)
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 2) {
                        ForEach(items) { entry in
                            AgentActivityRow(entry: entry) { onReveal(entry.paneID) }
                        }
                    }
                    .padding(.vertical, 4)
                }
                .frame(maxHeight: 360)
            }
        }
        .frame(width: 340)
        .background(theme.paneBackground)
    }
}

private struct AgentActivityRow: View {
    @Environment(ThemeManager.self) private var theme
    let entry: AgentActivityCoordinator.Entry
    let onReveal: () -> Void
    @State private var isHovered = false

    var body: some View {
        Button(action: onReveal) {
            HStack(spacing: Spacing.xs) {
                if let tool = entry.tool {
                    AgentToolIcon(tool: tool, size: 12)
                } else if let status = entry.status {
                    AgentStatusGlyph(status: status, size: 11)
                } else {
                    Image(systemName: "bell.fill")
                        .font(.system(size: 10))
                        .foregroundStyle(theme.textSecondary)
                }
                VStack(alignment: .leading, spacing: 1) {
                    Text(entry.title)
                        .font(DesignFonts.chrome(size: 12, weight: .medium))
                        .foregroundStyle(theme.textPrimary)
                        .lineLimit(1)
                    Text(subtitle)
                        .font(DesignFonts.chromeCaption)
                        .foregroundStyle(theme.textSecondary)
                        .lineLimit(1)
                }
                Spacer()
                if let status = entry.status {
                    AgentStatusGlyph(status: status, size: 11)
                }
            }
            .padding(.horizontal, Spacing.sm)
            .padding(.vertical, 5)
            .background(
                RoundedRectangle(cornerRadius: Radius.sm)
                    .fill(isHovered ? theme.sidebarSelection.opacity(0.3) : Color.clear)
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
