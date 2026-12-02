//
//  WorkspaceTabBarView.swift
//  Treemux

import Observation
import SwiftUI

/// Tab bar above the workspace content, always shown while the workspace has
/// tabs. Shows tab buttons with title, pane count badge, close button, and
/// drag-to-reorder. With a single tab the bar also carries the lone pane's
/// cwd, right after that tab (the pane draws no header of its own).
///
/// Tab grammar (design spec §5.2): tabs are transparent by default, show a
/// `hover` fill while hovered, and the selected tab is marked by a 2pt accent
/// underline plus a semibold title — there is no selection fill. The underline
/// is one floating layer for the whole bar positioned under the selected tab
/// (see `TabUnderlineOverlay` / `TabAccentIndicator`); tabs are content-adaptive
/// (see `TabBarLayout`).
struct WorkspaceTabBarView: View {
    @Environment(ThemeManager.self) private var theme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let workspace: WorkspaceModel
    @State private var renamingTabID: UUID?
    @State private var renameText: String = ""
    @State private var hoveredTabID: UUID?
    @State private var draggedTabID: UUID?
    @State private var viewportWidth: CGFloat = 0
    @State private var contentWidth: CGFloat = 0
    @State private var scrollPosition = ScrollPosition()
    @State private var liveScrollX: CGFloat = 0
    @State private var isScrolling = false
    /// Tab frames reported by each tab; read only by the underline overlay so
    /// the per-frame writes a strip animation produces never re-evaluate this
    /// body.
    @State private var frameStore = TabFrameStore()

    /// Coordinate space shared by the tab frame reports and the underline overlay.
    private static let coordinateSpace = "TabBar"

    private var groups: (files: [WorkspaceTabStateRecord], shell: [WorkspaceTabStateRecord]) {
        TabGrouping.partition(workspace.tabs) { $0.kind }
    }

    /// The tab that carries the lone pane's header information, if any.
    private var singlePaneTab: WorkspaceTabStateRecord? {
        workspace.tabs.count == 1 ? workspace.tabs.first : nil
    }

    /// Group eyebrows only earn their place once there are two groups to
    /// tell apart; with one group every tab's own kind icon says the same.
    private var showsGroupEyebrows: Bool {
        !groups.files.isEmpty && !groups.shell.isEmpty
    }

    private var maxScrollX: CGFloat { max(0, contentWidth - viewportWidth) }

    var body: some View {
        HStack(spacing: 0) {
            tabStrip

            // New tab button ("+"): the icon style supplies the 28pt tile, hover
            // and pressed overlays; only the glyph size is set here.
            Button {
                workspace.createTab()
            } label: {
                Image(systemName: "plus")
                    .font(DesignFonts.glyph(12))
            }
            .buttonStyle(.iconLarge)
            .help("New Tab (⌘T)")
            .padding(.trailing, Spacing.p8)
        }
        .frame(height: 36)
        .overlay(alignment: .bottom) {
            Rectangle()
                .fill(theme.hairlineColor)
                .frame(height: 1)
        }
    }

    // MARK: - Strip

    private var tabStrip: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            AdaptiveTabBarLayout(
                availableWidth: viewportWidth - Spacing.p8 * 2,
                spacing: Spacing.p2
            ) {
                if !groups.files.isEmpty {
                    if showsGroupEyebrows {
                        groupIcon("folder", "Files")
                    }
                    ForEach(groups.files) { tab in tabItem(tab) }
                }
                if showsGroupEyebrows {
                    groupHairline
                }
                if !groups.shell.isEmpty {
                    if showsGroupEyebrows {
                        groupIcon("terminal", "Shell")
                    }
                    ForEach(groups.shell) { tab in tabItem(tab) }
                }
                if let tab = singlePaneTab, let path = singlePaneInfo(for: tab).path {
                    cwdLabel(path)
                }
            }
            .padding(.horizontal, Spacing.p8)
            .background(
                GeometryReader { g in
                    Color.clear.preference(key: TabBarContentWidthKey.self, value: g.size.width)
                }
            )
            // Tab insert / remove fade (spec §6.2 #14); skipped under Reduce Motion.
            .animation(reduceMotion ? nil : Motion.emphasized, value: workspace.tabs.count)
        }
        .scrollPosition($scrollPosition)
        .onScrollGeometryChange(for: CGFloat.self) { $0.contentOffset.x } action: { _, x in
            liveScrollX = x
        }
        .onScrollPhaseChange { _, phase in
            isScrolling = phase != .idle
        }
        .background(
            GeometryReader { g in
                Color.clear.preference(key: TabBarViewportWidthKey.self, value: g.size.width)
            }
        )
        .onPreferenceChange(TabBarViewportWidthKey.self) { viewportWidth = $0 }
        .onPreferenceChange(TabBarContentWidthKey.self) { contentWidth = $0 }
        .overlay(
            ScrollWheelHorizontalRedirect { deltaY in
                // Wheel down scrolls toward the trailing edge. Sign/step
                // calibrated during GUI smoke; flip the sign if inverted.
                let target = min(max(liveScrollX - deltaY * 3, 0), maxScrollX)
                scrollPosition.scrollTo(x: target)
            }
        )
        .overlay(alignment: .topLeading) {
            TabUnderlineOverlay(
                store: frameStore,
                selectedTabID: workspace.activeTabID,
                reduceMotion: reduceMotion,
                isScrolling: isScrolling
            )
        }
        .clipShape(Rectangle())
        .coordinateSpace(.named(Self.coordinateSpace))
    }

    /// Kind icon marking a tab group. Fixed chrome for the strip layout.
    private func groupIcon(_ systemImage: String, _ title: LocalizedStringKey) -> some View {
        TabGroupEyebrow(systemImage: systemImage, title: title)
            .layoutValue(key: TabBarItemKey.self, value: false)
    }

    /// 1×16 hairline between the two tab groups (spec §4.1).
    private var groupHairline: some View {
        Rectangle()
            .fill(theme.hairlineColor)
            .frame(width: 1, height: 16)
            .padding(.horizontal, Spacing.p4)
            .layoutValue(key: TabBarItemKey.self, value: false)
    }

    /// Lone-pane cwd, placed right after its tab. A fill item: it only takes
    /// leftover strip width (capped by `TabBarLayout.maxFillWidth`), so a long
    /// path can neither shrink nor scroll the tabs. Same abbreviation as the
    /// pane header (`TerminalPaneView.abbreviatedPath`).
    private func cwdLabel(_ path: String) -> some View {
        Text(path)
            .font(DesignFonts.dataMeta)
            .foregroundStyle(theme.textSecondary)
            .lineLimit(1)
            .truncationMode(.middle)
            .frame(maxWidth: TabBarLayout.maxFillWidth)
            .help(path)
            .padding(.leading, Spacing.p12)
            .layoutValue(key: TabBarFillItemKey.self, value: true)
    }

    /// Header information the tab carries for a lone terminal pane. Same
    /// source as the pane header: the focused pane's live `ShellSession`.
    private func singlePaneInfo(for tab: WorkspaceTabStateRecord) -> (path: String?, tmuxSession: String?) {
        guard tab.kind == .terminal,
              let controller = workspace.existingController(forTabID: tab.id, worktreePath: workspace.activeWorktreePath),
              let paneID = controller.focusedPaneID ?? controller.layout.firstPaneID,
              let session = controller.session(for: paneID) else {
            return (nil, nil)
        }
        return (
            session.reportedWorkingDirectory.map(TerminalPaneView.abbreviatedPath),
            session.detectedTmuxSession
        )
    }

    @ViewBuilder
    private func tabItem(_ tab: WorkspaceTabStateRecord) -> some View {
        Group {
            if renamingTabID == tab.id {
                TabRenameField(
                    text: $renameText,
                    onCommit: {
                        workspace.renameTab(tab.id, title: renameText)
                        renamingTabID = nil
                    },
                    onCancel: {
                        renamingTabID = nil
                    }
                )
                .frame(minWidth: TabBarLayout.minTabWidth, maxWidth: TabBarLayout.maxTabWidth)
            } else {
                TabButton(
                    tab: tab,
                    isSelected: tab.id == workspace.activeTabID,
                    isHovered: hoveredTabID == tab.id,
                    paneCount: paneCount(for: tab),
                    isDirty: dirtyState(for: tab),
                    dotKind: dotKind(for: tab),
                    toolIcons: Array(workspace.agentTools(forTabID: tab.id).prefix(2)),
                    tmuxSession: singlePaneTab?.id == tab.id ? singlePaneInfo(for: tab).tmuxSession : nil,
                    onSelect: { workspace.selectTab(tab.id) },
                    onClose: { workspace.requestCloseTab(tab.id) },
                    onCloseOthers: { workspace.requestCloseOtherTabs(keeping: tab.id) },
                    onCloseAll: { workspace.requestCloseAllTabs() },
                    onRename: {
                        renameText = tab.title
                        renamingTabID = tab.id
                    }
                )
                .onHover { isHovered in
                    hoveredTabID = isHovered ? tab.id : nil
                }
                .onDrag {
                    draggedTabID = tab.id
                    return NSItemProvider(object: tab.id.uuidString as NSString)
                }
                .onDrop(of: [.text], delegate: TabDropDelegate(
                    targetTabID: tab.id,
                    workspace: workspace,
                    draggedTabID: $draggedTabID,
                    animatesReorder: !reduceMotion
                ))
            }
        }
        .transition(reduceMotion ? AnyTransition.identity : AnyTransition.asymmetric(
            insertion: .opacity.combined(with: .scale(scale: 0.96)),
            removal: .opacity
        ))
        .onGeometryChange(for: CGRect.self) { proxy in
            proxy.frame(in: .named(Self.coordinateSpace))
        } action: { frame in
            frameStore.frames[tab.id] = frame
        }
    }

    private func paneCount(for tab: WorkspaceTabStateRecord) -> Int {
        tab.layout?.paneIDs.count ?? 1
    }

    private func dirtyState(for tab: WorkspaceTabStateRecord) -> Bool {
        guard tab.kind == .fileBrowser else { return false }
        return workspace.existingFileBrowserController(forTabID: tab.id)?.isDirty ?? false
    }

    /// Status dot precedence: unviewed attention (blocked / error / done) >
    /// agent working > a pane that exited or failed to reconnect. There is no
    /// plain "running" dot: every terminal tab has a session, and the
    /// worktree-level check that used to back it was true for every tab —
    /// file browsers included — forever.
    private func dotKind(for tab: WorkspaceTabStateRecord) -> TabActivityDot.Kind? {
        if let attention = workspace.attentionKind(forTabID: tab.id) {
            return .attention(attention)
        }
        if workspace.hasWorkingAgent(forTabID: tab.id) {
            return .working
        }
        return tab.kind == .terminal && hasUnhealthyPane(tab.id) ? .unhealthy : nil
    }

    /// True when a live pane of this tab exited or sits on a reconnect
    /// failure — the states where the pane shows its reconnect controls.
    /// Transient reconnects are left out so the dot does not blink. Reads the
    /// existing controller only; never creates one inside `body`.
    private func hasUnhealthyPane(_ tabID: UUID) -> Bool {
        guard let controller = workspace.existingController(forTabID: tabID, worktreePath: workspace.activeWorktreePath) else {
            return false
        }
        return controller.sessions.values.contains { $0.lifecycle == .exited || $0.reconnectError != nil }
    }
}

// MARK: - Underline

/// Tab frames in the bar's coordinate space, reported by each tab. An
/// observable object rather than bar `@State` on purpose: frames change on
/// every layout frame while the strip animates (drag-reorder, neighbours
/// widening after a close), and only the overlay reading `frames` should be
/// invalidated for that — never the whole bar body.
@Observable
private final class TabFrameStore {
    var frames: [UUID: CGRect] = [:]
}

/// Floating selection marker, positioned from the selected tab's measured
/// frame so switching tabs animates its position rather than swapping two
/// per-tab underlines.
///
/// The spring is keyed on the selection alone. Frame changes from scroll,
/// reorder and resize are plain state writes with no animation, so the marker
/// snaps to each measured frame and stays glued to its tab; keying the
/// animation on the frame itself restarted the spring every frame and left
/// it lagging behind. Under Reduce Motion the marker is re-identified per
/// selection so the old one fades out where it was and the new one fades in.
private struct TabUnderlineOverlay: View {
    @Environment(ThemeManager.self) private var theme
    let store: TabFrameStore
    let selectedTabID: UUID?
    let reduceMotion: Bool
    /// While the strip is scrolling a selection change snaps rather than
    /// springing toward a target that is itself moving.
    let isScrolling: Bool

    private var selectedFrame: CGRect? { selectedTabID.flatMap { store.frames[$0] } }

    private var underlineAnimation: Animation? {
        if isScrolling { return nil }
        return reduceMotion ? Motion.reduced : Motion.move
    }

    var body: some View {
        Group {
            if let frame = selectedFrame {
                TabAccentIndicator(color: theme.accentColor, width: frame.width - Spacing.p16)
                    // Tab width minus 8pt per side, hugging the tab's bottom edge
                    // (= bar height − 4 − 2 for the 28pt tab in the 36pt bar).
                    .offset(x: frame.minX + Spacing.p8, y: frame.maxY - TabAccentIndicator.height)
                    .id(reduceMotion ? AnyHashable(selectedTabID) : AnyHashable("underline"))
                    .transition(.opacity)
            }
        }
        .animation(underlineAnimation, value: selectedTabID)
    }
}

// MARK: - Tab Button

private struct TabButton: View {
    @Environment(ThemeManager.self) private var theme
    let tab: WorkspaceTabStateRecord
    let isSelected: Bool
    let isHovered: Bool
    let paneCount: Int
    let isDirty: Bool
    let dotKind: TabActivityDot.Kind?
    /// AI tools identified in this tab (at most two are shown).
    let toolIcons: [AgentTool]
    /// tmux session badge, carried by the tab only for a lone pane.
    let tmuxSession: String?
    let onSelect: () -> Void
    let onClose: () -> Void
    let onCloseOthers: () -> Void
    let onCloseAll: () -> Void
    let onRename: () -> Void
    @FocusState private var isFocused: Bool

    /// Hover fill / clip shape: r8 continuous (design spec §5.2).
    private var shape: RoundedRectangle { RoundedRectangle(cornerRadius: Radius.md, style: .continuous) }

    /// Close affordance is revealed on hover and stays visible on the selected tab.
    private var showsClose: Bool { isHovered || isSelected }

    var body: some View {
        Button(action: onSelect) {
            HStack(spacing: Spacing.p4) {
                // Tab kind icon (folder for file browser, terminal for shell tabs).
                Image(systemName: tab.kind == .fileBrowser ? "folder" : "terminal")
                    .font(DesignFonts.glyph(11))
                    .foregroundStyle(isSelected ? theme.textPrimary : theme.textMuted)
                // Status dot: working (accent), attention (warning / success /
                // danger) or unhealthy pane (warning). Static — no pulse (spec §6.4).
                if let dotKind {
                    TabActivityDot(kind: dotKind)
                        .padding(.trailing, Spacing.p2)
                }
                // Leading tool glyphs (Claude Code, Codex, pi …) for quick scanning.
                ForEach(toolIcons, id: \.self) { tool in
                    AgentToolIcon(tool: tool, size: 11, emphasized: isSelected)
                }
                // Dirty marker for unsaved file-browser edits.
                if isDirty {
                    Circle()
                        .fill(theme.accentColor)
                        .frame(width: 6, height: 6)
                }
                Text(tab.title)
                    .font(isSelected ? DesignFonts.dataRowSelected : (isHovered ? DesignFonts.dataRowMedium : DesignFonts.dataRow))
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .foregroundStyle(isSelected || isHovered ? theme.textPrimary : theme.textSecondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .help(tab.title)

                // badge-label, neutral variant: `control` fill with `textSecondary`
                // content so the accent stays with the underline right below it.
                // Session name only — the kind icon already says "terminal".
                if let tmuxSession {
                    Text(tmuxSession)
                        .font(DesignFonts.badgeLabel)
                        .foregroundStyle(theme.textSecondary)
                        .lineLimit(1)
                        .padding(.horizontal, Spacing.p8)
                        .frame(height: 16)
                        .background(theme.controlColor, in: Capsule())
                }

                // badge-count (spec §5.4): 14pt tall, r4, `control` fill.
                if paneCount > 1 {
                    Text("\(paneCount)")
                        .font(DesignFonts.dataMicro)
                        .foregroundStyle(theme.textSecondary)
                        .frame(height: 14)
                        .padding(.horizontal, Spacing.p4)
                        .background(
                            theme.controlColor,
                            in: RoundedRectangle(cornerRadius: Radius.xs, style: .continuous)
                        )
                }

                // Close button: always laid out (16pt frame, 20pt hit area) so the
                // title width never shifts; only opacity and hit-testing follow
                // hover / selection. An invisible button must not eat clicks.
                Button(action: onClose) {
                    Image(systemName: "xmark")
                        .font(DesignFonts.glyph(10, weight: .semibold))
                        .foregroundStyle(theme.textSecondary)
                        .frame(width: 16, height: 16)
                        .contentShape(Rectangle().inset(by: -2))
                }
                .buttonStyle(.plain)
                .opacity(showsClose ? 1 : 0)
                .allowsHitTesting(showsClose)
                .animation(Motion.hoverAnimation(isHovered), value: isHovered)
            }
            .padding(.horizontal, Spacing.p8)
            .frame(height: 28)
            .background {
                // Hover fill is always rendered; only its opacity animates so the
                // interpolation is linear and cheap (spec §2.3 / §6.3).
                shape
                    .fill(theme.hoverColor)
                    .opacity(isHovered ? 1 : 0)
                    .animation(Motion.hoverAnimation(isHovered), value: isHovered)
            }
            .overlay {
                // Keyboard focus ring (1.5pt focusRing) drawn on the hover
                // shape; always rendered, opacity only.
                shape
                    .strokeBorder(theme.focusRingColor, lineWidth: 1.5)
                    .opacity(isFocused ? 1 : 0)
                    .animation(Motion.hover, value: isFocused)
            }
            .clipShape(shape)
        }
        .buttonStyle(.plain)
        // The custom ring above is the focus indicator; the system effect
        // would double up with it and the accent underline.
        .focusEffectDisabled()
        .focused($isFocused)
        // Content-adaptive width, clamped to the tab range; the strip layout
        // may propose less (never under the minimum) when the bar overflows.
        .frame(minWidth: TabBarLayout.minTabWidth, maxWidth: TabBarLayout.maxTabWidth)
        .contextMenu {
            Button("Rename…") { onRename() }
            Divider()
            Button("Close Tab") { onClose() }
            Button("Close Other Tabs") { onCloseOthers() }
            Button("Close All Tabs") { onCloseAll() }
        }
    }
}

// MARK: - Activity Dot

/// Small leading-edge dot on a `TabButton` indicating a working agent,
/// unviewed attention, or a pane that needs reconnecting. Solid semantic
/// color inside a 1pt ring of the parent surface color — the bar sits on
/// `windowBackground` (spec §5.4); never animated.
private struct TabActivityDot: View {
    enum Kind: Equatable {
        /// A pane exited or failed to reconnect; the reconnect controls wait on the pane.
        case unhealthy
        /// An agent is working (static accent dot).
        case working
        /// Unviewed blocked / error / done / long-command attention.
        case attention(AgentAttentionKind)
    }

    @Environment(ThemeManager.self) private var theme
    let kind: Kind

    private static let diameter: CGFloat = 6
    private static let ringWidth: CGFloat = 1

    var body: some View {
        ZStack {
            Circle()
                .fill(theme.windowBackground)
                .frame(
                    width: Self.diameter + Self.ringWidth * 2,
                    height: Self.diameter + Self.ringWidth * 2
                )
            Circle()
                .fill(color)
                .frame(width: Self.diameter, height: Self.diameter)
        }
        .accessibilityLabel(accessibilityText)
    }

    private var color: Color {
        switch kind {
        case .unhealthy:
            return theme.warningColor
        case .working:
            return theme.accentColor
        case .attention(let attention):
            switch attention {
            case .blocked: return theme.warningColor
            case .error: return theme.dangerColor
            case .done, .longCommand: return theme.successColor
            }
        }
    }

    private var accessibilityText: Text {
        switch kind {
        case .unhealthy, .attention(.blocked): return Text("Needs your attention")
        case .working: return Text("Agent working")
        case .attention(.error): return Text("Agent reported an error")
        case .attention: return Text("Agent finished")
        }
    }
}

// MARK: - Group Icon

/// Kind icon marking a tab-kind group ("Files" / "Shell"): icon only, no text
/// (design spec §4.1, Phase B). 11pt medium, `textMuted`. Only shown when the
/// bar holds both groups.
private struct TabGroupEyebrow: View {
    @Environment(ThemeManager.self) private var theme
    let systemImage: String
    let title: LocalizedStringKey

    var body: some View {
        Image(systemName: systemImage)
            .font(DesignFonts.glyph(11))
            .foregroundStyle(theme.textMuted)
            .padding(.horizontal, Spacing.p8)
            .accessibilityLabel(Text(title))
            .help(Text(title))
    }
}

// MARK: - Rename Field

private struct TabRenameField: View {
    @Environment(ThemeManager.self) private var theme
    @Binding var text: String
    let onCommit: () -> Void
    let onCancel: () -> Void
    @FocusState private var isFocused: Bool

    var body: some View {
        TextField("Tab name", text: $text)
            .textFieldStyle(.plain)
            .font(DesignFonts.dataRow)
            .foregroundStyle(theme.textPrimary)
            .padding(.horizontal, Spacing.p8)
            .frame(height: 28)
            .background(
                theme.controlColor,
                in: RoundedRectangle(cornerRadius: Radius.md, style: .continuous)
            )
            .focused($isFocused)
            .onSubmit { onCommit() }
            .onExitCommand { onCancel() }
            .onAppear { isFocused = true }
    }
}

// MARK: - Drag & Drop

private struct TabDropDelegate: DropDelegate {
    let targetTabID: UUID
    let workspace: WorkspaceModel
    @Binding var draggedTabID: UUID?
    /// false under Reduce Motion: the reorder applies without the spring.
    var animatesReorder = true

    func performDrop(info: DropInfo) -> Bool {
        draggedTabID = nil
        return true
    }

    func dropEntered(info: DropInfo) {
        guard let dragged = draggedTabID,
              dragged != targetTabID,
              let fromIndex = workspace.tabs.firstIndex(where: { $0.id == dragged }),
              let toIndex = workspace.tabs.firstIndex(where: { $0.id == targetTabID }) else { return }
        // The tab bar groups by kind; only allow reordering within the same kind
        // group so a cross-group drag can't silently interleave kinds in the
        // canonical workspace.tabs order.
        guard workspace.tabs[fromIndex].kind == workspace.tabs[toIndex].kind else { return }
        withAnimation(animatesReorder ? Motion.reorder : nil) {
            workspace.moveTab(
                fromOffsets: IndexSet(integer: fromIndex),
                toOffset: toIndex > fromIndex ? toIndex + 1 : toIndex
            )
        }
    }

    func dropUpdated(info: DropInfo) -> DropProposal? {
        DropProposal(operation: .move)
    }
}
