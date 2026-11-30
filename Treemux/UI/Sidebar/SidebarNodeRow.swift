//
//  SidebarNodeRow.swift
//  Treemux

import SwiftUI

/// Dispatches rendering to workspace or worktree row content
/// based on the SidebarNodeItem kind.
/// All dependencies are passed as parameters — no environment injection.
///
/// `activityIndicator` is precomputed by the coordinator from the workspace's
/// running-session state and passed in by value. The row is hosted inside
/// `NSHostingView<AnyView>`, where SwiftUI's diffing of the wrapped view can
/// suppress `@ObservedObject` re-evaluation. Plain-value props always force a
/// fresh view struct, so the body re-runs whenever the indicator changes.
// (Post-@Observable note: reads of theme/store/workspace reference props in
// these bodies are now auto-tracked by Observation — a benign extra refresh
// channel. The coordinator's manual fingerprint/.themeDidChange refresh
// remains the authoritative path. Environment injection of ANY kind is
// still forbidden here — see crash 678fda8.)
struct SidebarNodeRow: View {
    let node: SidebarNodeItem
    let store: WorkspaceStore
    let theme: ThemeManager
    let isSelected: Bool
    let activityIndicator: SidebarIconActivityIndicator
    /// Resolved by the caller (nil for section rows). A generated icon can
    /// change when a sibling is added, removed or reordered, which nothing
    /// inside the row observes, so it must arrive as a plain value too.
    let icon: SidebarItemIcon?
    /// Precomputed by the caller (worktree rows only): `activeWorktreePath`
    /// is unobserved, so the "current" badge must arrive as a plain value.
    var isCurrentWorktree: Bool = false

    /// Resolves the icon a caller should pass for `node`.
    static func icon(for node: SidebarNodeItem, store: WorkspaceStore) -> SidebarItemIcon? {
        switch node.kind {
        case .section:
            return nil
        case .workspace(let ws):
            return store.sidebarIcon(for: ws)
        case .worktree(let ws, let wt):
            return store.sidebarIcon(for: wt, in: ws)
        case .backgroundSessions, .backgroundSession:
            return nil
        }
    }

    var body: some View {
        switch node.kind {
        case .section(let section):
            SectionHeaderRow(section: section, theme: theme)
        case .backgroundSessions:
            BackgroundSessionsHeaderRow(theme: theme)
        case .backgroundSession(let summary):
            BackgroundSessionRow(
                summary: summary,
                theme: theme,
                isSelected: isSelected,
                activityIndicator: activityIndicator
            )
        case .workspace(let ws):
            WorkspaceRowContent(
                workspace: ws,
                icon: icon ?? store.sidebarIcon(for: ws),
                theme: theme,
                isSelected: isSelected,
                activityIndicator: activityIndicator
            )
        case .worktree(let ws, let wt):
            WorktreeRowContent(
                workspace: ws,
                worktree: wt,
                icon: icon ?? store.sidebarIcon(for: wt, in: ws),
                theme: theme,
                isSelected: isSelected,
                activityIndicator: activityIndicator,
                isCurrentWorktree: isCurrentWorktree
            )
        }
    }
}

// MARK: - WorkspaceRowContent

/// Displays workspace icon, name, and optional branch.
struct WorkspaceRowContent: View {
    let workspace: WorkspaceModel
    /// Resolved by the caller; see `SidebarNodeRow.icon`.
    let icon: SidebarItemIcon
    let theme: ThemeManager
    let isSelected: Bool
    /// Precomputed by the coordinator. See `SidebarNodeRow` for why we don't
    /// observe workspace state directly inside this row.
    let activityIndicator: SidebarIconActivityIndicator

    @State private var isHovered = false

    // Natural height of the two-line case (12pt name + 2pt spacing + 10pt branch).
    // Pinning the VStack to this minHeight keeps single-line rows (no git, or
    // multi-worktree) the same overall height as two-line rows so the project
    // name is vertically centered.
    private static let contentMinHeight: CGFloat = 24

    var body: some View {
        HStack(spacing: Spacing.xs) {
            SidebarItemIconView(
                icon: icon,
                size: 22,
                activityIndicator: activityIndicator,
                isEmphasized: isSelected,
                activityRingColor: theme.sidebarBackground,
                attentionColor: activityIndicator.attentionColor(theme: theme)
            )
            VStack(alignment: .leading, spacing: 2) {
                Text(workspace.name)
                    .font(DesignFonts.sectionTitle)
                    .foregroundStyle(theme.sidebarForeground)
                    .lineLimit(1)
                if workspace.worktrees.count <= 1, let branch = workspace.currentBranch, !branch.isEmpty {
                    Text(branch)
                        .font(DesignFonts.dataLayer(size: 11, weight: .medium))
                        .foregroundStyle(theme.textSecondary)
                        .lineLimit(1)
                }
            }
            .frame(minHeight: Self.contentMinHeight)
            Spacer()
            Button {
                let root = workspace.repositoryRoot?.path ?? workspace.activeWorktreePath
                workspace.createFileBrowserTab(rootPath: root, rootKind: .project,
                                              title: workspace.name)
            } label: {
                Image(systemName: "folder.badge.plus")
                    .font(DesignFonts.chrome(size: 11, weight: .medium))
                    // Hidden until the row is hovered, then revealed.
                    .foregroundStyle(theme.textSecondary.opacity(isHovered ? 1.0 : 0.0))
            }
            .buttonStyle(.plain)
            .help(LocalizedStringKey("Open File Browser"))
            .padding(.trailing, 2)
        }
        .padding(.vertical, Spacing.xs)
        .padding(.leading, 2)
        .padding(.trailing, Spacing.xxs)
        .background(
            RoundedRectangle(cornerRadius: Radius.sm)
                .fill(isHovered && !isSelected ? theme.sidebarSelection.opacity(0.3) : Color.clear)
        )
        .onHover { hovering in
            isHovered = hovering
        }
    }
}

// MARK: - WorktreeRowContent

/// Displays worktree icon, branch name, and current badge.
struct WorktreeRowContent: View {
    let workspace: WorkspaceModel
    let worktree: WorktreeModel
    /// Resolved by the caller; see `SidebarNodeRow.icon`.
    let icon: SidebarItemIcon
    let theme: ThemeManager
    let isSelected: Bool
    /// Precomputed by the coordinator. See `SidebarNodeRow` for why we don't
    /// observe workspace state directly inside this row.
    let activityIndicator: SidebarIconActivityIndicator
    /// Precomputed by the caller; see `SidebarNodeRow.isCurrentWorktree`.
    let isCurrentWorktree: Bool

    @State private var isHovered = false

    var body: some View {
        HStack(spacing: Spacing.xs) {
            SidebarItemIconView(
                icon: icon,
                size: 16,
                usesCircularShape: true,
                activityIndicator: activityIndicator,
                isEmphasized: isSelected,
                activityRingColor: theme.sidebarBackground,
                attentionColor: activityIndicator.attentionColor(theme: theme)
            )
            .frame(width: 24, alignment: .leading)
            Text(worktree.branch ?? worktree.path.lastPathComponent)
                .font(DesignFonts.chrome(size: 11, weight: .medium))
                .foregroundStyle(theme.sidebarForeground)
                .lineLimit(1)
            Spacer()
            // Badge follows the active worktree, not the activity indicator,
            // so it remains visible even when terminal sessions are running.
            if isCurrentWorktree {
                SidebarInfoBadge(text: "current", tone: .subtleSuccess)
            }
            Button {
                workspace.createFileBrowserTab(rootPath: worktree.path.path, rootKind: .worktree,
                                              title: worktree.path.lastPathComponent)
            } label: {
                Image(systemName: "folder.badge.plus")
                    .font(DesignFonts.chrome(size: 11, weight: .medium))
                    // Hidden until the row is hovered, then revealed.
                    .foregroundStyle(theme.textSecondary.opacity(isHovered ? 1.0 : 0.0))
            }
            .buttonStyle(.plain)
            .help(LocalizedStringKey("Open File Browser"))
            .padding(.trailing, 2)
        }
        .padding(.vertical, Spacing.xxs)
        .padding(.leading, Spacing.xxs)
        .padding(.trailing, Spacing.xxs)
        .frame(maxWidth: .infinity, minHeight: 24, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: Radius.sm)
                .fill(isHovered && !isSelected ? theme.sidebarSelection.opacity(0.3) : Color.clear)
        )
        .onHover { hovering in
            isHovered = hovering
        }
    }
}

// MARK: - SectionHeaderRow

/// Displays a section header for grouping local/remote workspaces.
struct SectionHeaderRow: View {
    let section: SidebarSection
    let theme: ThemeManager

    private var title: String {
        switch section {
        case .local:
            return String(localized: "Local")
        case .remote(_, let displayTitle):
            return displayTitle
        }
    }

    var body: some View {
        HStack {
            Text(title)
                .font(DesignFonts.chromeStrong)
                .foregroundStyle(theme.textSecondary)
                .lineLimit(1)
            Spacer()
        }
        .padding(.leading, 2)
        .padding(.vertical, Spacing.xxs)
    }
}


// MARK: - Background Sessions rows

/// Header of the "Background Sessions" group.
struct BackgroundSessionsHeaderRow: View {
    let theme: ThemeManager

    var body: some View {
        HStack {
            Text("Background Sessions")
                .font(DesignFonts.chromeStrong)
                .foregroundStyle(theme.textSecondary)
                .lineLimit(1)
            Spacer()
        }
        .padding(.leading, 2)
        .padding(.vertical, Spacing.xxs)
    }
}

/// One live daemon session that is not attached to any pane: tool icon or
/// terminal glyph, title, and how long it has been running.
struct BackgroundSessionRow: View {
    let summary: SessionSummary
    let theme: ThemeManager
    let isSelected: Bool
    let activityIndicator: SidebarIconActivityIndicator

    @State private var isHovered = false

    private var tool: AgentTool? {
        summary.programStatus?.records.first?.app.flatMap(ProgramCatalog.tool(forAppID:))
    }

    private var symbolName: String {
        if let tool { return tool.descriptor.symbolName }
        if summary.backend.executable.hasSuffix("/ssh") || summary.backend.displayName.contains("@") {
            return "network"
        }
        return "terminal"
    }

    private var title: String {
        (summary.title ?? "").nilIfEmpty ?? summary.backend.displayName
    }

    var body: some View {
        HStack(spacing: Spacing.xs) {
            SidebarItemIconView(
                icon: SidebarItemIcon(
                    symbolName: symbolName,
                    palette: tool == nil ? .amber : .indigo,
                    fillStyle: .solid
                ),
                size: 16,
                usesCircularShape: true,
                activityIndicator: activityIndicator,
                isEmphasized: isSelected,
                activityRingColor: theme.sidebarBackground,
                attentionColor: activityIndicator.attentionColor(theme: theme)
            )
            .frame(width: 24, alignment: .leading)
            VStack(alignment: .leading, spacing: 1) {
                Text(title)
                    .font(DesignFonts.chrome(size: 11, weight: .medium))
                    .foregroundStyle(theme.sidebarForeground)
                    .lineLimit(1)
                SubheadlineText(summary)
                    .font(DesignFonts.chrome(size: 10))
                    .foregroundStyle(theme.textSecondary)
                    .lineLimit(1)
            }
            Spacer()
        }
        .padding(.vertical, Spacing.xxs)
        .padding(.leading, Spacing.xxs)
        .padding(.trailing, Spacing.xxs)
        .frame(maxWidth: .infinity, minHeight: 28, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: Radius.sm)
                .fill(isHovered && !isSelected ? theme.sidebarSelection.opacity(0.3) : Color.clear)
        )
        .onHover { isHovered = $0 }
    }

    private struct SubheadlineText: View {
        let summary: SessionSummary
        init(_ summary: SessionSummary) { self.summary = summary }
        var body: some View {
            let duration = Self.durationText(from: summary.createdAt)
            let status = summary.programStatus?.records.first.flatMap { record in
                record.state.map { "\($0.localizedName)" }
            } ?? summary.backend.displayName
            Text("\(status) · \(duration)")
        }
        static func durationText(from date: Date) -> String {
            let seconds = Int(Date().timeIntervalSince(date))
            if seconds < 60 { return "\(seconds)s" }
            if seconds < 3600 { return "\(seconds / 60)m" }
            return "\(seconds / 3600)h"
        }
    }
}
