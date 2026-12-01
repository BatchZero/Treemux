//
//  WorkspaceTabBarView.swift
//  Treemux

import SwiftUI

/// Tab bar displayed above the terminal area when 2+ tabs exist.
/// Shows tab buttons with title, pane count badge, close button, and drag-to-reorder.
///
/// Tab grammar (design spec §5.2): tabs are transparent by default, show a
/// `hover` fill while hovered, and the selected tab is marked by a 2pt accent
/// underline plus a semibold title — there is no selection fill.
struct WorkspaceTabBarView: View {
    @Environment(ThemeManager.self) private var theme
    let workspace: WorkspaceModel
    @State private var renamingTabID: UUID?
    @State private var renameText: String = ""
    @State private var hoveredTabID: UUID?
    @State private var draggedTabID: UUID?
    @State private var viewportWidth: CGFloat = 0
    @State private var chromeWidth: CGFloat = 0
    @State private var contentWidth: CGFloat = 0
    @State private var scrollPosition = ScrollPosition()
    @State private var liveScrollX: CGFloat = 0

    private var groups: (files: [WorkspaceTabStateRecord], shell: [WorkspaceTabStateRecord]) {
        TabGrouping.partition(workspace.tabs) { $0.kind }
    }

    private var tabCount: Int { groups.files.count + groups.shell.count }

    private var uniformTabWidth: CGFloat {
        TabBarLayout.uniformWidth(
            viewport: viewportWidth,
            tabCount: tabCount,
            reservedChrome: chromeWidth + Spacing.p8 * 2,
            minWidth: TabBarLayout.minTabWidth,
            maxWidth: TabBarLayout.maxTabWidth
        )
    }

    private var maxScrollX: CGFloat { max(0, contentWidth - viewportWidth) }

    var body: some View {
        HStack(spacing: 0) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: Spacing.p2) {
                    if !groups.files.isEmpty {
                        TabGroupEyebrow(title: "Files")
                            .background(chromeWidthReporter)
                        ForEach(groups.files) { tab in tabView(tab) }
                    }
                    if !groups.files.isEmpty && !groups.shell.isEmpty {
                        Rectangle()
                            .fill(theme.hairlineColor)
                            .frame(width: 1, height: 18)
                            .padding(.horizontal, Spacing.p4)
                            .background(chromeWidthReporter)
                    }
                    if !groups.shell.isEmpty {
                        TabGroupEyebrow(title: "Shell")
                            .background(chromeWidthReporter)
                        ForEach(groups.shell) { tab in tabView(tab) }
                    }
                }
                .padding(.horizontal, Spacing.p8)
                .background(
                    GeometryReader { g in
                        Color.clear.preference(key: TabBarContentWidthKey.self, value: g.size.width)
                    }
                )
            }
            .scrollPosition($scrollPosition)
            .onScrollGeometryChange(for: CGFloat.self) { $0.contentOffset.x } action: { _, x in
                liveScrollX = x
            }
            .background(
                GeometryReader { g in
                    Color.clear.preference(key: TabBarViewportWidthKey.self, value: g.size.width)
                }
            )
            .onPreferenceChange(TabBarViewportWidthKey.self) { viewportWidth = $0 }
            .onPreferenceChange(TabBarContentWidthKey.self) { contentWidth = $0 }
            .onPreferenceChange(TabBarChromeWidthKey.self) { chromeWidth = $0 }
            .overlay(
                ScrollWheelHorizontalRedirect { deltaY in
                    // Wheel down scrolls toward the trailing edge. Sign/step
                    // calibrated during GUI smoke; flip the sign if inverted.
                    let target = min(max(liveScrollX - deltaY * 3, 0), maxScrollX)
                    scrollPosition.scrollTo(x: target)
                }
            )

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
        .background(theme.tabBarBackground)
        .overlay(alignment: .bottom) {
            Rectangle()
                .fill(theme.hairlineColor)
                .frame(height: 1)
        }
    }

    // Reports a chrome element's width into TabBarChromeWidthKey (summed).
    private var chromeWidthReporter: some View {
        GeometryReader { g in
            Color.clear.preference(key: TabBarChromeWidthKey.self, value: g.size.width)
        }
    }

    @ViewBuilder
    private func tabView(_ tab: WorkspaceTabStateRecord) -> some View {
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
            .frame(width: uniformTabWidth)
        } else {
            TabButton(
                tab: tab,
                isSelected: tab.id == workspace.activeTabID,
                isHovered: hoveredTabID == tab.id,
                paneCount: paneCount(for: tab),
                isDirty: dirtyState(for: tab),
                dotKind: dotKind(for: tab),
                toolIcons: Array(workspace.agentTools(forTabID: tab.id).prefix(2)),
                onSelect: { workspace.selectTab(tab.id) },
                onClose: { workspace.requestCloseTab(tab.id) },
                onCloseOthers: { workspace.requestCloseOtherTabs(keeping: tab.id) },
                onCloseAll: { workspace.requestCloseAllTabs() },
                onRename: {
                    renameText = tab.title
                    renamingTabID = tab.id
                },
                width: uniformTabWidth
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
                draggedTabID: $draggedTabID
            ))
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
    let onSelect: () -> Void
    let onClose: () -> Void
    let onCloseOthers: () -> Void
    let onCloseAll: () -> Void
    let onRename: () -> Void
    let width: CGFloat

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
                // Leading tool glyphs (Claude Code, Codex, pi …) for quick scanning.
                ForEach(toolIcons, id: \.self) { tool in
                    AgentToolIcon(tool: tool, size: 10, emphasized: isSelected)
                }
                // Status dot: working (accent) or attention (warning / success / danger).
                // Static by design — no pulse (spec §6.4).
                if let dotKind {
                    TabActivityDot(kind: dotKind)
                        .padding(.trailing, Spacing.p2)
                }
                // Dirty marker for unsaved file-browser edits.
                if isDirty {
                    Circle()
                        .fill(theme.accentColor)
                        .frame(width: 5, height: 5)
                }
                Text(tab.title)
                    .font(isSelected ? DesignFonts.dataRowSelected : DesignFonts.dataRow)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .foregroundStyle(isSelected || isHovered ? theme.textPrimary : theme.textSecondary)
                    .frame(maxWidth: .infinity, alignment: .leading)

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
            .tabAccentIndicator(theme.accentColor, active: isSelected)
        }
        .buttonStyle(.plain)
        .frame(width: width)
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
/// a working agent, or unviewed attention. Colors come from theme tokens.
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

    var body: some View {
        Circle()
            .fill(color)
            .frame(width: 6, height: 6)
            .opacity(kind == .running ? 0.55 : 0.95)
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

// MARK: - Group Eyebrow

/// Tiny uppercase label marking a tab-kind group ("Files" / "Shell"):
/// 10pt semibold SF, tracking 0.4, `textSecondary` (spec §4.1 / §2.8).
private struct TabGroupEyebrow: View {
    @Environment(ThemeManager.self) private var theme
    let title: LocalizedStringKey

    var body: some View {
        Text(title)
            .font(DesignFonts.eyebrow)
            .tracking(DesignFonts.eyebrowTracking)
            .textCase(.uppercase)
            .foregroundStyle(theme.textSecondary)
            .padding(.horizontal, 6)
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
        withAnimation(Motion.reorder) {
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
