//
//  WorkspaceTabBarView.swift
//  Treemux

import SwiftUI

/// Tab bar above the workspace content, always shown while the workspace has
/// tabs. Shows tab buttons with title, pane count badge, close button, and
/// drag-to-reorder. With a single tab the bar also carries the lone pane's
/// header information (tmux badge, cwd at the trailing end) because that pane
/// draws no header of its own.
///
/// Tab grammar (design spec §5.2): tabs are transparent by default, show a
/// `hover` fill while hovered, and the selected tab is marked by a 2pt accent
/// underline plus a semibold title — there is no selection fill. The underline
/// is one floating layer for the whole bar positioned under the selected tab
/// (see `TabAccentIndicator`); tabs are content-adaptive (see `TabBarLayout`).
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
    /// Tab frames in the bar's coordinate space, reported by each tab; feeds
    /// the floating underline so it tracks scroll, reorder and resize.
    @State private var tabFrames: [UUID: CGRect] = [:]
    @State private var isScrolling = false

    /// Coordinate space shared by the tab frame reports and the underline overlay.
    private static let coordinateSpace = "TabBar"

    private var groups: (files: [WorkspaceTabStateRecord], shell: [WorkspaceTabStateRecord]) {
        TabGrouping.partition(workspace.tabs) { $0.kind }
    }

    /// The tab that carries the lone pane's header information, if any.
    private var singlePaneTab: WorkspaceTabStateRecord? {
        workspace.tabs.count == 1 ? workspace.tabs.first : nil
    }

    private var selectedFrame: CGRect? {
        workspace.activeTabID.flatMap { tabFrames[$0] }
    }

    private var maxScrollX: CGFloat { max(0, contentWidth - viewportWidth) }

    /// The underline slides with a spring; while the strip scrolls it is glued
    /// to its tab (no animation), and with Reduce Motion the bar crossfades
    /// between positions instead of moving.
    private var underlineAnimation: Animation? {
        if reduceMotion { return Motion.reduced }
        return isScrolling ? nil : Motion.move
    }

    var body: some View {
        HStack(spacing: 0) {
            tabStrip

            // Lone-pane header information at the trailing end of the bar.
            if let tab = singlePaneTab, let path = singlePaneInfo(for: tab).path {
                cwdLabel(path)
            }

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
                    groupIcon("folder", "Files")
                    ForEach(groups.files) { tab in tabItem(tab) }
                }
                if !groups.files.isEmpty && !groups.shell.isEmpty {
                    groupHairline
                }
                if !groups.shell.isEmpty {
                    groupIcon("terminal", "Shell")
                    ForEach(groups.shell) { tab in tabItem(tab) }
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
            underline
        }
        .animation(underlineAnimation, value: selectedFrame)
        .clipShape(Rectangle())
        .coordinateSpace(.named(Self.coordinateSpace))
    }

    /// Floating selection marker: positioned from the selected tab's measured
    /// frame, so switching tabs animates its position rather than swapping two
    /// per-tab underlines. Re-identified per selection under Reduce Motion so
    /// the old marker fades out where it was and the new one fades in.
    @ViewBuilder
    private var underline: some View {
        if let frame = selectedFrame {
            TabAccentIndicator(color: theme.accentColor, width: frame.width - Spacing.p16)
                // Tab width minus 8pt per side, hugging the tab's bottom edge
                // (= bar height − 4 − 2 for the 28pt tab in the 36pt bar).
                .offset(x: frame.minX + Spacing.p8, y: frame.maxY - TabAccentIndicator.height)
                .id(reduceMotion ? AnyHashable(workspace.activeTabID) : AnyHashable("underline"))
                .transition(.opacity)
        }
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

    private func cwdLabel(_ path: String) -> some View {
        Text(path)
            .font(DesignFonts.dataMeta)
            .foregroundStyle(theme.textSecondary)
            .lineLimit(1)
            .truncationMode(.middle)
            .help(path)
            .padding(.trailing, Spacing.p12)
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
            session.reportedWorkingDirectory.map(TerminalPaneView.homeAbbreviated),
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
            tabFrames[tab.id] = frame
        }
    }

    private func paneCount(for tab: WorkspaceTabStateRecord) -> Int {
        tab.layout?.paneIDs.count ?? 1
    }

    private func dirtyState(for tab: WorkspaceTabStateRecord) -> Bool {
        guard tab.kind == .fileBrowser else { return false }
        return workspace.fileBrowserController(forTabID: tab.id)?.isDirty ?? false
    }

    /// Status dot precedence: unviewed attention (blocked / error / done) >
    /// agent working > plain running session.
    private func dotKind(for tab: WorkspaceTabStateRecord) -> TabActivityDot.Kind? {
        if let attention = workspace.attentionKind(forTabID: tab.id) {
            return .attention(attention)
        }
        if workspace.hasWorkingAgent(forTabID: tab.id) {
            return .working
        }
        let path = workspace.activeWorktreePath
        return workspace.hasRunningSessions(forWorktreePath: path) ? .running : nil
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
                // Status dot: working (accent) or attention (warning / success / danger).
                // Static by design — no pulse (spec §6.4).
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

                // badge-label: solid accentContainer with onAccentContainer content.
                if let tmuxSession {
                    HStack(spacing: Spacing.p2) {
                        Image(systemName: "paperclip")
                            .font(DesignFonts.glyph(10))
                        Text("tmux: \(tmuxSession)")
                            .font(DesignFonts.dataMeta)
                            .lineLimit(1)
                    }
                    .foregroundStyle(theme.onAccentContainerColor)
                    .padding(.horizontal, Spacing.p8)
                    .frame(height: 16)
                    .background(theme.accentContainerColor, in: Capsule())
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
            .clipShape(shape)
        }
        .buttonStyle(.plain)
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

/// Small leading-edge dot on a `TabButton` indicating an active session,
/// a working agent, or unviewed attention. Solid semantic color inside a 1pt
/// ring of the parent surface color (spec §5.4); never animated.
private struct TabActivityDot: View {
    enum Kind: Equatable {
        /// A terminal session exists but no agent state is known.
        case running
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
                .fill(theme.paneBackground)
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
        case .running:
            return theme.textMuted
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
        case .running: return Text("Session running")
        case .working: return Text("Agent working")
        case .attention(.blocked): return Text("Needs your attention")
        case .attention(.error): return Text("Agent reported an error")
        case .attention: return Text("Agent finished")
        }
    }
}

// MARK: - Group Icon

/// Kind icon marking a tab-kind group ("Files" / "Shell"): icon only, no text
/// (design spec §4.1, Phase B). 11pt medium, `textMuted`.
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
