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
    /// is unobserved, so the "current" indicator must arrive as a plain value.
    var isCurrentWorktree: Bool = false
    /// True when this worktree's parent workspace row itself is selected.
    /// Used to show the subtle "current" pill only when the parent is active
    /// (avoiding redundancy when the worktree row already has the selection card).
    var isParentWorkspaceSelected: Bool = false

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
                isCurrentWorktree: isCurrentWorktree,
                isParentWorkspaceSelected: isParentWorkspaceSelected
            )
        }
    }
}

// MARK: - SidebarRowActionButton

/// Hover-revealed "Open File Browser" action for a sidebar row. The glyph is
/// always rendered and faded via opacity; it only accepts hits while visible
/// so the invisible button never swallows clicks meant for the row.
///
/// `background` fills a 20pt circle behind the glyph: the worktree row
/// overlays the button on its trailing edge, on top of the "current" badge,
/// and passes the face color so the glyph stays legible.
///
/// Keeps `.buttonStyle(.plain)`: rows are hosted in an `NSHostingView` inside
/// an `NSOutlineView`, where the custom `ButtonStyle` environments are not
/// available.
private struct SidebarRowActionButton: View {
    let theme: ThemeManager
    let isHovered: Bool
    var background: Color? = nil
    let action: () -> Void
    @State private var isButtonHovered = false

    private var shape: RoundedRectangle {
        RoundedRectangle(cornerRadius: Radius.xs, style: .continuous)
    }

    var body: some View {
        Button(action: action) {
            Image(systemName: "folder.badge.plus")
                .font(DesignFonts.glyph(11.5, weight: .medium))
                .foregroundStyle(isButtonHovered ? theme.textPrimary : theme.textSecondary)
                .frame(width: 24, height: 22)
                .background {
                    ZStack {
                        if let background {
                            shape.fill(background)
                        }
                        shape
                            .fill(theme.hoverColor)
                            .opacity(isButtonHovered ? 1 : 0)
                    }
                }
                .contentShape(shape)
                .opacity(isHovered ? 1 : 0)
                .animation(Motion.hoverAnimation(isHovered), value: isHovered)
                .animation(Motion.hoverAnimation(isButtonHovered), value: isButtonHovered)
        }
        .buttonStyle(.plain)
        .onHover { isButtonHovered = $0 }
        .allowsHitTesting(isHovered)
        .accessibilityLabel("Open File Browser")
        .help(LocalizedStringKey("Open File Browser"))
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
    /// Width of the row as laid out (the outline cell's width). The branch
    /// label is dropped below 220pt so the name keeps room (§4.1 "workspace
    /// 行高"); 0 until the first layout pass, which hides it for one frame.
    @State private var rowWidth: CGFloat = 0

    var body: some View {
        // Single line (B2-2): tile, name, then the branch label at the
        // trailing edge with the hover action beside it (not replacing it).
        HStack(spacing: Spacing.p8) {
            SidebarItemIconView(
                icon: icon,
                size: 22,
                activityIndicator: activityIndicator,
                isEmphasized: isSelected,
                activityRingColor: isSelected ? theme.raisedColor : theme.sidebarBackground,
                attentionColor: activityIndicator.attentionColor(theme: theme),
                appearance: theme.activeTheme.appearance
            )
            // The name is the primary label and the branch is metadata. The
            // priority makes the HStack size the name first: without it the
            // stack splits the free width in half and truncates the name while
            // an equally wide gap sits next to it.
            Text(workspace.name)
                .font(DesignFonts.sectionTitle)
                .foregroundStyle(theme.textPrimary)
                .lineLimit(1)
                .layoutPriority(1)
            // Hidden once worktrees are listed as children: each child row
            // shows its own branch, so the parent's would be ambiguous.
            if rowWidth >= 220,
               workspace.worktrees.count <= 1,
               let branch = workspace.currentBranch, !branch.isEmpty {
                // A trailing-aligned flexible frame, not `Spacer` + `Text`:
                // it takes exactly the room the name leaves and the label
                // truncates inside it. A low-priority truncating Text beside
                // a Spacer makes the row overflow by the ellipsis width.
                Text(branch)
                    .font(DesignFonts.dataMeta)
                    .foregroundStyle(theme.textSecondary)
                    .lineLimit(1)
                    .frame(maxWidth: .infinity, alignment: .trailing)
            } else {
                Spacer(minLength: Spacing.p8)
            }
            SidebarRowActionButton(theme: theme, isHovered: isHovered) {
                let root = workspace.repositoryRoot?.path ?? workspace.activeWorktreePath
                workspace.createFileBrowserTab(rootPath: root, rootKind: .project,
                                              title: workspace.name)
            }
            .padding(.trailing, Spacing.p2)
        }
        // 8pt on each side keeps the icon and the action inside the selection
        // face (itself inset 8pt), i.e. the icon starts at x = 16 (§4.1
        // "行内 inset").
        .padding(.leading, Spacing.p8)
        .padding(.trailing, Spacing.p8)
        // Fill the row (its height comes from the coordinator's heightOfRow,
        // 36) so the highlight layers are sized from the row bounds and the
        // content is centered inside it.
        .frame(maxWidth: .infinity, minHeight: 36, maxHeight: .infinity)
                .contentShape(Rectangle())
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { rowWidth = $0 }
        .onHover { hovering in
            isHovered = hovering
        }
    }
}

// MARK: - WorktreeRowContent

/// Visual treatment for a worktree row's active/current indicator so the
/// sidebar never duplicates the white selection card with a redundant "current"
/// pill, yet clearly identifies which worktree backs a selected parent project.
enum WorktreeRowHighlightRole: Equatable, Sendable {
    /// The worktree row itself is selected (white raised card + accent rail).
    case selectedDirectly
    /// The parent project row is selected and this child is its active worktree
    /// (subtle success rail + non-squishable "current" pill).
    case activeUnderSelectedParent
    /// Passive sibling or worktree under an unselected project.
    case passive

    static func resolve(
        isSelected: Bool,
        isCurrentWorktree: Bool,
        isParentWorkspaceSelected: Bool
    ) -> WorktreeRowHighlightRole {
        if isSelected {
            return .selectedDirectly
        }
        if isCurrentWorktree && isParentWorkspaceSelected {
            return .activeUnderSelectedParent
        }
        return .passive
    }
}

/// Displays worktree icon, branch name, and contextual active indicator.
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
    /// Precomputed by the caller; see `SidebarNodeRow.isParentWorkspaceSelected`.
    var isParentWorkspaceSelected: Bool = false

    @State private var isHovered = false

    private var highlightRole: WorktreeRowHighlightRole {
        WorktreeRowHighlightRole.resolve(
            isSelected: isSelected,
            isCurrentWorktree: isCurrentWorktree,
            isParentWorkspaceSelected: isParentWorkspaceSelected
        )
    }

    private var trunkColor: Color {
        switch highlightRole {
        case .selectedDirectly:
            return theme.accentColor
        case .activeUnderSelectedParent:
            return theme.successColor
        case .passive:
            return theme.hairlineColor
        }
    }

    private var trunkWidth: CGFloat {
        highlightRole == .passive ? 1 : 2
    }

    private var labelColor: Color {
        switch highlightRole {
        case .selectedDirectly, .activeUnderSelectedParent:
            return theme.textPrimary
        case .passive:
            return isHovered ? theme.textPrimary : theme.textSecondary
        }
    }

    var body: some View {
        HStack(spacing: Spacing.p8) {
            // Vertical trunk rail tying worktree rows to their parent workspace;
            // softly illuminates to anchor the active worktree without noise.
            Capsule()
                .fill(trunkColor)
                .frame(width: trunkWidth, height: 14)
                .frame(width: 2, alignment: .center)

            // No fixed-width slot: the icon view is exactly the circle's frame
            // (16 + 2pt for the activity dot), so the gap to the label is the
            // stack spacing and nothing more.
            SidebarItemIconView(
                icon: icon,
                size: 16,
                usesCircularShape: true,
                activityIndicator: activityIndicator,
                isEmphasized: highlightRole != .passive,
                activityRingColor: isSelected ? theme.raisedColor : theme.sidebarBackground,
                attentionColor: activityIndicator.attentionColor(theme: theme),
                appearance: theme.activeTheme.appearance
            )
            Text(worktree.branch ?? worktree.path.lastPathComponent)
                .font(highlightRole == .passive ? DesignFonts.dataCaption : DesignFonts.dataMeta)
                .foregroundStyle(labelColor)
                .lineLimit(1)
                .truncationMode(.tail)
                .frame(maxWidth: .infinity, alignment: .leading)
            // Show the "current" pill only when the parent project row is
            // selected (so the user sees which worktree it points to) and hide
            // it when this row itself already has the selection highlight — or
            // while hovered so the trailing file-browser button replaces it cleanly.
            if highlightRole == .activeUnderSelectedParent {
                SidebarInfoBadge(text: "current", tone: .subtleSuccess, theme: theme)
                    .opacity(isHovered ? 0 : 1)
                    .animation(Motion.hoverAnimation(isHovered), value: isHovered)
            }
        }
        // Same 8pt side insets as the workspace row (§4.1 "行内 inset").
        .padding(.leading, Spacing.p8)
        .padding(.trailing, Spacing.p8)
        // 30 mirrors the coordinator's heightOfRow for worktrees; the content
        // is centered inside it.
        .frame(maxWidth: .infinity, minHeight: 30, maxHeight: .infinity)
                // The action overlays the trailing edge instead of taking stack room,
        // so at rest the badge sits 8pt from the face edge. On hover the
        // button fades in above it on a 20pt face-colored circle.
        .overlay(alignment: .trailing) {
            SidebarRowActionButton(
                theme: theme,
                isHovered: isHovered,
                background: isSelected ? theme.raisedColor : theme.sidebarBackground
            ) {
                workspace.createFileBrowserTab(rootPath: worktree.path.path, rootKind: .worktree,
                                              title: worktree.path.lastPathComponent)
            }
            .padding(.trailing, Spacing.p8)
        }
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
                .tracking(0.35)
                .foregroundStyle(theme.textSecondary)
                .lineLimit(1)
            Spacer()
        }
        // Vertically centered to share the exact midline of AppKit's disclosure
        // triangle; leading 16 aligns the title with workspace row icons.
        .padding(.leading, Spacing.p16)
        .padding(.trailing, Spacing.p16)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
    }
}

// MARK: - Detached Sidebar Row Highlight

/// Restores matching selection and hover faces for SwiftUI `List`-based
/// detached window sidebars (`SingleWorkspaceWindowView`, `RemoteGroupWindowView`).
struct DetachedSidebarRowSurface: ViewModifier {
    let isSelected: Bool
    let theme: ThemeManager
    @State private var isHovered = false

    private var shape: RoundedRectangle {
        RoundedRectangle(cornerRadius: Radius.md, style: .continuous)
    }

    func body(content: Content) -> some View {
        content
            .background {
                ZStack {
                    shape
                        .fill(theme.hoverColor)
                        .opacity(isHovered && !isSelected ? 1 : 0)
                        .animation(Motion.hoverAnimation(isHovered), value: isHovered)
                    shape
                        .fill(theme.raisedColor)
                        .overlay(
                            TopSpecularHighlight(
                                cornerRadius: Radius.md,
                                highlightColor: theme.innerHighlightColor
                            )
                        )
                        .overlay(
                            shape.strokeBorder(
                                theme.isDarkAppearance ? theme.borderStrongColor.opacity(0.65) : theme.hairlineColor,
                                lineWidth: 0.75
                            )
                        )
                        .shadow(
                            color: theme.isDarkAppearance ? .clear : Shadow.selection.color,
                            radius: theme.isDarkAppearance ? 0 : Shadow.selection.radius,
                            y: theme.isDarkAppearance ? 0 : Shadow.selection.y
                        )
                        .opacity(isSelected ? 1 : 0)
                        .animation(Motion.hover, value: isSelected)
                }
                .padding(.horizontal, Spacing.p8)
                .padding(.vertical, Spacing.p2)
            }
            .onHover { isHovered = $0 }
    }
}

extension View {
    func detachedSidebarRowSurface(isSelected: Bool, theme: ThemeManager) -> some View {
        modifier(DetachedSidebarRowSurface(isSelected: isSelected, theme: theme))
    }
}
