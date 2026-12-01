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
        }
    }

    var body: some View {
        switch node.kind {
        case .section(let section):
            SectionHeaderRow(section: section, theme: theme)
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

// MARK: - Row highlight layers

/// Selection and hover highlights for a sidebar row, drawn in SwiftUI (the
/// AppKit row view no longer paints anything). Both layers are always
/// rendered and share the same geometry — the row inset by 8pt horizontally
/// and 2pt vertically — so only opacity is animated and hover -> selected is
/// a linear crossfade (design spec §2.3, §5.3, §6.3).
///
/// - hover: 5% overlay, visible only while hovered and not selected (on top
///   of the raised face it would cancel the "lifted" look in the light theme).
/// - selected: opaque `raised` face; the light appearance adds the selection
///   drop shadow, the dark appearance none (dark surfaces separate by tone).
///
/// Text and icon colors are deliberately untouched by selection.
private struct SidebarRowHighlight: View {
    let theme: ThemeManager
    let isHovered: Bool
    let isSelected: Bool

    private var shape: RoundedRectangle {
        RoundedRectangle(cornerRadius: Radius.md, style: .continuous)
    }

    var body: some View {
        ZStack {
            shape
                .fill(theme.hoverColor)
                .opacity(isHovered && !isSelected ? 1 : 0)
                .animation(Motion.hoverAnimation(isHovered), value: isHovered)
                // Clicking a hovered row swaps hover for selection; fade the
                // hover layer out instead of snapping it off.
                .animation(Motion.hover, value: isSelected)

            selectionLayer
                .opacity(isSelected ? 1 : 0)
                .animation(Motion.hover, value: isSelected)
        }
        .padding(.horizontal, Spacing.p8)
        .padding(.vertical, Spacing.p2)
    }

    @ViewBuilder
    private var selectionLayer: some View {
        if theme.activeTheme.appearance == .light {
            shape
                .fill(theme.raisedColor)
                .shadow(color: Shadow.selection.color, radius: Shadow.selection.radius, y: Shadow.selection.y)
        } else {
            shape.fill(theme.raisedColor)
        }
    }
}

// MARK: - SidebarRowActionButton

/// Hover-revealed "Open File Browser" action for a sidebar row. The glyph is
/// always rendered and faded via opacity; it only accepts hits while visible
/// so the invisible button never swallows clicks meant for the row.
///
/// Keeps `.buttonStyle(.plain)`: rows are hosted in an `NSHostingView` inside
/// an `NSOutlineView`, where the custom `ButtonStyle` environments are not
/// available.
private struct SidebarRowActionButton: View {
    let theme: ThemeManager
    let isHovered: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: "folder.badge.plus")
                .font(DesignFonts.glyph(12))
                .foregroundStyle(theme.textSecondary)
                .frame(width: 20, height: 20)
                .opacity(isHovered ? 1 : 0)
                .animation(Motion.hoverAnimation(isHovered), value: isHovered)
        }
        .buttonStyle(.plain)
        .allowsHitTesting(isHovered)
        .help(LocalizedStringKey("Open File Browser"))
        .padding(.trailing, Spacing.p2)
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
        HStack(spacing: Spacing.p8) {
            SidebarItemIconView(
                icon: icon,
                size: 22,
                activityIndicator: activityIndicator,
                isEmphasized: isSelected,
                activityRingColor: theme.sidebarBackground,
                attentionColor: activityIndicator.attentionColor(theme: theme)
            )
            VStack(alignment: .leading, spacing: Spacing.p2) {
                Text(workspace.name)
                    .font(DesignFonts.sectionTitle)
                    .foregroundStyle(theme.sidebarForeground)
                    .lineLimit(1)
                if workspace.worktrees.count <= 1, let branch = workspace.currentBranch, !branch.isEmpty {
                    Text(branch)
                        .font(DesignFonts.dataMeta)
                        .foregroundStyle(theme.textSecondary)
                        .lineLimit(1)
                }
            }
            .frame(minHeight: Self.contentMinHeight)
            Spacer()
            SidebarRowActionButton(theme: theme, isHovered: isHovered) {
                let root = workspace.repositoryRoot?.path ?? workspace.activeWorktreePath
                workspace.createFileBrowserTab(rootPath: root, rootKind: .project,
                                              title: workspace.name)
            }
        }
        .padding(.vertical, Spacing.p8)
        .padding(.leading, Spacing.p2)
        .padding(.trailing, Spacing.p4)
        // Fill the row (its height comes from the coordinator's
        // heightOfRow) so the highlight layers are sized from the row bounds,
        // not from the content's own height.
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background { SidebarRowHighlight(theme: theme, isHovered: isHovered, isSelected: isSelected) }
        .contentShape(Rectangle())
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
        HStack(spacing: Spacing.p8) {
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
                .font(DesignFonts.dataMeta)
                .foregroundStyle(theme.sidebarForeground)
                .lineLimit(1)
            Spacer()
            // Badge follows the active worktree, not the activity indicator,
            // so it remains visible even when terminal sessions are running.
            if isCurrentWorktree {
                SidebarInfoBadge(text: "current", tone: .subtleSuccess, theme: theme)
            }
            SidebarRowActionButton(theme: theme, isHovered: isHovered) {
                workspace.createFileBrowserTab(rootPath: worktree.path.path, rootKind: .worktree,
                                              title: worktree.path.lastPathComponent)
            }
        }
        .padding(.vertical, Spacing.p4)
        .padding(.leading, Spacing.p4)
        .padding(.trailing, Spacing.p4)
        .frame(maxWidth: .infinity, minHeight: 24, maxHeight: .infinity, alignment: .leading)
        .background { SidebarRowHighlight(theme: theme, isHovered: isHovered, isSelected: isSelected) }
        .contentShape(Rectangle())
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
            return String(localized: "Local", bundle: L10n.bundle)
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
