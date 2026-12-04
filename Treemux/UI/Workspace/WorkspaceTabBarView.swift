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
/// Tab grammar (revised 2026-12 after three user reviews; see the design
/// doc's amendment note). The bar is one rounded **track** — a subtle 8%
/// `selected` fill — inset 2pt vertically in the 32pt bar and 8pt
/// horizontally so its ends line up with the pane card below — in the
/// macOS 26 compact-tab-bar / segmented-control idiom, so the tabs read as
/// one control instead of chips floating on the canvas. The selected tab is
/// a raised white capsule inside the track (1px `borderStrong` stroke, soft
/// shadow in the light skin; `raised` + 8% and a hairline stroke in dark).
/// Inactive tabs are transparent on the track with a `hover` fill, separated
/// from each other by a 1×14pt hairline that fades on hover and never
/// changes layout. "+" is pinned at the end of the track; the single-tab cwd
/// fills the rest of it. No accent underline: blue stays with focus rings,
/// primary buttons and the unread bell. All tabs are the same width
/// (`TabBarLayout`, an equal share of the bar).
struct WorkspaceTabBarView: View {
    @Environment(ThemeManager.self) private var theme
    @Environment(WorkspaceStore.self) private var store: WorkspaceStore?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.paneDragCoordinator) private var paneDragCoordinator
    @Environment(\.detailTopBarLeadingInset) private var detailTopBarLeadingInset
    @Environment(\.windowCommandContext) private var commandContext
    let workspace: WorkspaceModel
    @State private var renamingTabID: UUID?
    @State private var renameText: String = ""
    @State private var hoveredTabID: UUID?
    @State private var draggedTabID: UUID?
    @Namespace private var activeTabSliderNamespace
    @State private var viewportWidth: CGFloat = 0
    @State private var contentWidth: CGFloat = 0
    @State private var scrollPosition = ScrollPosition()
    @State private var liveScrollX: CGFloat = 0
    /// Last overflow decision, so the pinned / inline "+" never flip-flops
    /// around the threshold (the inline button is part of the measured width).
    @State private var overflowing = false

    /// Width of the pinned "+" slot (26pt tile + the strip gap), subtracted
    /// from the measured strip width when the button sits inside the strip so
    /// the overflow decision is the same in both positions (no toggling).
    private static let newTabSlotWidth: CGFloat = 26 + Spacing.p4

    /// True once the tabs alone need more width than the viewport: the strip
    /// scrolls and the "+" button is pinned at the trailing edge. Computed
    /// from the measured width minus the inline "+" slot so the decision is
    /// the same whichever position the button is in.
    private func tabsOverflow() -> Bool {
        contentWidth - (overflowing ? 0 : Self.newTabSlotWidth) > viewportWidth + 0.5
    }

    private func updateOverflow() {
        let next = tabsOverflow()
        if next != overflowing { overflowing = next }
    }

    private var maxScrollX: CGFloat { max(0, contentWidth - viewportWidth) }

    /// Snapshot computed once per `body` evaluation in O(T * P), replacing the
    /// previous O(T^2 * P) nested tab-presentation recomputation and 6× partition calls.
    private struct TabBarRenderSnapshot {
        let files: [WorkspaceTabStateRecord]
        let shell: [WorkspaceTabStateRecord]
        let presentations: [UUID: WorkspaceTabPresentation]
        let terminalTargets: [PaneTransferTabTarget]
        var showsGroupHairline: Bool { !files.isEmpty && !shell.isEmpty }
    }

    private func makeRenderSnapshot() -> TabBarRenderSnapshot {
        let tabs = workspace.tabs
        let partitioned = TabGrouping.partition(tabs) { $0.kind }
        var presentations: [UUID: WorkspaceTabPresentation] = [:]
        presentations.reserveCapacity(tabs.count)
        var terminalTargets: [PaneTransferTabTarget] = []
        terminalTargets.reserveCapacity(partitioned.shell.count)
        let activeWorktreePath = workspace.activeWorktreePath

        for tab in tabs {
            let controller = tab.kind == .terminal
                ? workspace.existingController(forTabID: tab.id, worktreePath: activeWorktreePath)
                : nil
            let presentation = WorkspaceTabPresentation.resolve(tab: tab, controller: controller)
            presentations[tab.id] = presentation
            if tab.kind == .terminal {
                terminalTargets.append(PaneTransferTabTarget(id: tab.id, title: presentation.title))
            }
        }
        return TabBarRenderSnapshot(
            files: partitioned.files,
            shell: partitioned.shell,
            presentations: presentations,
            terminalTargets: terminalTargets
        )
    }

    var body: some View {
        // Subscribe to session lifecycle and agent activity revisions so tab
        // dots and tool icons refresh even though `WorkspaceModel.tabControllers`
        // is `@ObservationIgnored`.
        let _ = workspace.sessionActivityRevision
        let _ = AgentActivityCoordinator.shared.activityRevision
        let snapshot = makeRenderSnapshot()
        HStack(spacing: 0) {
            tabStrip(snapshot: snapshot)

            if overflowing {
                // Pinned "+" once the strip overflows horizontally.
                newTabButton.padding(.leading, Spacing.p4)
            }
        }
        // Trackless integrated titlebar tabs (Scheme A): 8pt top inset matches
        // the window's bottom/side 8pt outer margins, and the 24pt tabs share
        // the exact y = 20pt centerline of the traffic lights and sidebar icons.
        .padding(.leading, detailTopBarLeadingInset)
        .padding(.trailing, Spacing.p8)
        .padding(.top, WindowChromeMetrics.topOuterInset - Spacing.p2)
        .animation(reduceMotion ? nil : Motion.smooth, value: detailTopBarLeadingInset)
        .frame(height: WindowChromeMetrics.detailTopBarHeight, alignment: .top)
        .background { WindowDragRegion() }
        .onGeometryChange(for: CGRect.self) { proxy in
            proxy.frame(in: .named(PaneDragSpace.name))
        } action: { _, frame in
            paneDragCoordinator?.tabBarFrame = frame
        }
        .onChange(of: workspace.tabs.map(\.id)) { _, ids in
            paneDragCoordinator?.pruneTabFrames(keeping: Set(ids))
        }
    }

    /// True while a dragged pane is targeting the "+" button / open tab bar
    /// area to detach into a brand-new terminal tab.
    private var isNewTabDropTarget: Bool {
        paneDragCoordinator?.destination == .newTab
    }

    /// New tab button ("+"): 26pt `.iconMedium` centered beside the 27pt tabs.
    private var newTabButton: some View {
        let dropShape = RoundedRectangle(cornerRadius: Radius.sm, style: .continuous)
        return Button {
            workspace.createTab()
        } label: {
            Image(systemName: "plus")
                .font(DesignFonts.glyph(13, weight: .regular))
        }
        .buttonStyle(.iconMedium)
        .overlay {
            ZStack {
                dropShape.fill(theme.dropTargetColor)
                dropShape.strokeBorder(theme.accentColor, lineWidth: 1.5)
            }
            .opacity(isNewTabDropTarget ? 1 : 0)
            .animation(Motion.hoverAnimation(isNewTabDropTarget), value: isNewTabDropTarget)
            .allowsHitTesting(false)
        }
        .onGeometryChange(for: CGRect.self) { proxy in
            proxy.frame(in: .named(PaneDragSpace.name))
        } action: { _, frame in
            paneDragCoordinator?.newTabDropFrame = frame
        }
        .help(
            TreemuxKeyboardShortcuts.helpText(
                title: String(localized: "New Tab", bundle: L10n.bundle),
                action: .newTab,
                in: store?.settings ?? AppSettings()
            )
        )
        .accessibilityLabel(Text("New Tab"))
    }

    // MARK: - Strip

    private func tabStrip(snapshot: TabBarRenderSnapshot) -> some View {
        ScrollView(.horizontal, showsIndicators: false) {
            AdaptiveTabBarLayout(
                availableWidth: viewportWidth,
                spacing: Spacing.p2
            ) {
                if !snapshot.files.isEmpty {
                    tabGroup(snapshot.files, snapshot: snapshot)
                }
                if snapshot.showsGroupHairline {
                    groupHairline
                }
                if !snapshot.shell.isEmpty {
                    tabGroup(snapshot.shell, snapshot: snapshot)
                }
                // Inline "+" right after the last tab; pinned at the trailing
                // edge by `body` once the strip overflows.
                if !overflowing {
                    newTabButton
                        .padding(.leading, Spacing.p4)
                        .layoutValue(key: TabBarItemKey.self, value: false)
                }
            }
            .padding(.vertical, Spacing.p2)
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
        .background(
            GeometryReader { g in
                Color.clear.preference(key: TabBarViewportWidthKey.self, value: g.size.width)
            }
        )
        .onPreferenceChange(TabBarViewportWidthKey.self) { viewportWidth = $0; updateOverflow() }
        .onPreferenceChange(TabBarContentWidthKey.self) { contentWidth = $0; updateOverflow() }
        .overlay(
            ScrollWheelHorizontalRedirect { deltaY in
                // Wheel down scrolls toward the trailing edge. Sign/step
                // calibrated during GUI smoke; flip the sign if inverted.
                let target = min(max(liveScrollX - deltaY * 3, 0), maxScrollX)
                scrollPosition.scrollTo(x: target)
            }
        )
        .clipShape(Rectangle())
    }

    /// Tabs of one kind with a hairline between two adjacent inactive tabs.
    /// The separator is always laid out (1pt) so fading it never moves the
    /// tabs; it is hidden next to the selected tab or while either neighbour
    /// is hovered.
    @ViewBuilder
    private func tabGroup(
        _ tabs: [WorkspaceTabStateRecord],
        snapshot: TabBarRenderSnapshot
    ) -> some View {
        ForEach(Array(tabs.enumerated()), id: \.element.id) { index, tab in
            tabItem(tab, snapshot: snapshot)
            if index + 1 < tabs.count {
                tabSeparator(between: tab, and: tabs[index + 1])
            }
        }
    }

    private func tabSeparator(
        between lhs: WorkspaceTabStateRecord,
        and rhs: WorkspaceTabStateRecord
    ) -> some View {
        let visible = lhs.id != workspace.activeTabID
            && rhs.id != workspace.activeTabID
            && hoveredTabID != lhs.id
            && hoveredTabID != rhs.id
        return Rectangle()
            .fill(theme.hairlineColor)
            .frame(width: 1, height: 12)
            .opacity(visible ? 1 : 0)
            .animation(Motion.hoverAnimation(visible), value: visible)
            .layoutValue(key: TabBarItemKey.self, value: false)
            .accessibilityHidden(true)
    }

    /// 1×16 hairline between the two tab groups (spec §4.1).
    private var groupHairline: some View {
        Rectangle()
            .fill(theme.hairlineColor)
            .frame(width: 1, height: 16)
            .padding(.horizontal, Spacing.p4)
            .layoutValue(key: TabBarItemKey.self, value: false)
    }

    private func tabPresentation(for tab: WorkspaceTabStateRecord) -> WorkspaceTabPresentation {
        let controller = tab.kind == .terminal
            ? workspace.existingController(forTabID: tab.id, worktreePath: workspace.activeWorktreePath)
            : nil
        return WorkspaceTabPresentation.resolve(tab: tab, controller: controller)
    }

    @ViewBuilder
    private func tabItem(
        _ tab: WorkspaceTabStateRecord,
        snapshot: TabBarRenderSnapshot
    ) -> some View {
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
                let presentation = snapshot.presentations[tab.id] ?? tabPresentation(for: tab)
                let tabPaneCount = paneCount(for: tab)
                let otherTerminalTabs: [PaneTransferTabTarget] = (tab.kind == .terminal && tabPaneCount == 1)
                    ? snapshot.terminalTargets.filter { $0.id != tab.id }
                    : []
                TabButton(
                    title: presentation.title,
                    leadingIcon: presentation.icon,
                    isSelected: tab.id == workspace.activeTabID,
                    isHovered: hoveredTabID == tab.id,
                    isPaneDropTarget: paneDragCoordinator?.destination == .existingTab(tabID: tab.id),
                    paneCount: tabPaneCount,
                    isDirty: dirtyState(for: tab),
                    dotKind: dotKind(for: tab),
                    tmuxSession: nil,
                    isOnlyTab: workspace.tabs.count == 1,
                    otherTerminalTabs: otherTerminalTabs,
                    sliderNamespace: activeTabSliderNamespace,
                    onSelect: {
                        withAnimation(Motion.adaptive(Motion.indicator, reduceMotion: reduceMotion)) {
                            workspace.selectTab(tab.id)
                        }
                    },
                    onClose: { workspace.requestCloseTab(tab.id) },
                    onCloseOthers: { workspace.requestCloseOtherTabs(keeping: tab.id) },
                    onCloseAll: { workspace.requestCloseAllTabs() },
                    onRename: {
                        renameText = presentation.title
                        renamingTabID = tab.id
                    },
                    onSplitBestFit: tab.kind == .terminal ? {
                        workspace.selectTab(tab.id)
                        if let ctrl = workspace.sessionController,
                           let paneID = ctrl.focusedPaneID ?? ctrl.layout.firstPaneID {
                            ctrl.splitPaneBestFit(paneID)
                        }
                    } : nil,
                    onBalanceSplits: tab.kind == .terminal && tabPaneCount > 1 ? {
                        let ctrl = workspace.controller(forTabID: tab.id, worktreePath: workspace.activeWorktreePath)
                        ctrl.equalizeSplits()
                    } : nil,
                    onMoveSinglePaneToTab: tab.kind == .terminal && tabPaneCount == 1 ? { targetTabID in
                        let ctrl = workspace.controller(forTabID: tab.id, worktreePath: workspace.activeWorktreePath)
                        if let paneID = ctrl.focusedPaneID ?? ctrl.layout.firstPaneID {
                            _ = workspace.movePane(paneID, fromTabID: tab.id, toTabID: targetTabID)
                        }
                    } : nil
                )
                .onGeometryChange(for: CGRect.self) { proxy in
                    proxy.frame(in: .named(PaneDragSpace.name))
                } action: { _, frame in
                    paneDragCoordinator?.registerTabFrame(frame, for: tab.id, isTerminal: tab.kind == .terminal)
                }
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
    }

    private func paneCount(for tab: WorkspaceTabStateRecord) -> Int {
        if tab.kind == .terminal,
           let controller = workspace.existingController(forTabID: tab.id, worktreePath: workspace.activeWorktreePath) {
            return controller.layout.paneCount
        }
        return tab.layout?.paneCount ?? 1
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

// MARK: - Tab Button

private struct TabButton: View {
    @Environment(ThemeManager.self) private var theme
    let title: String
    let leadingIcon: WorkspaceTabLeadingIcon
    let isSelected: Bool
    let isHovered: Bool
    var isPaneDropTarget: Bool = false
    let paneCount: Int
    let isDirty: Bool
    let dotKind: TabActivityDot.Kind?
    /// tmux session badge, carried by the tab only for a lone pane.
    let tmuxSession: String?
    /// True when this is the workspace's only tab (no close affordance).
    var isOnlyTab: Bool = false
    var otherTerminalTabs: [PaneTransferTabTarget] = []
    let sliderNamespace: Namespace.ID
    let onSelect: () -> Void
    let onClose: () -> Void
    let onCloseOthers: () -> Void
    let onCloseAll: () -> Void
    let onRename: () -> Void
    var onSplitBestFit: (() -> Void)? = nil
    var onBalanceSplits: (() -> Void)? = nil
    var onMoveSinglePaneToTab: ((UUID) -> Void)? = nil
    @FocusState private var isFocused: Bool

    /// Tab card shape: r8 continuous, matching the sidebar's selected card
    /// curvature for visual continuity across the split divider.
    private var shape: RoundedRectangle { RoundedRectangle(cornerRadius: Radius.md, style: .continuous) }

    /// Close affordance is revealed on hover and stays visible on the selected
    /// tab. A lone tab has no × at all: nothing to tell apart, and the tab
    /// keeps its compact width.
    private var showsClose: Bool { isHovered || isSelected }

    var body: some View {
        Button(action: onSelect) {
            HStack(spacing: Spacing.p4) {
                // Unified leading icon strip: displays all distinct program & AI
                // tool icons across split panes (up to 4) without duplicating a
                // generic terminal icon alongside them.
                switch leadingIcon {
                case .icons(let icons):
                    HStack(spacing: isHovered && icons.count > 1 ? Spacing.p4 : Spacing.p2) {
                        ForEach(Array(icons.enumerated()), id: \.offset) { _, icon in
                            switch icon {
                            case .agent(let tool):
                                AgentToolIcon(tool: tool, size: 11, emphasized: isSelected)
                            case .symbol(let symbolName):
                                Image(systemName: symbolName)
                                    .font(DesignFonts.glyph(11))
                                    .foregroundStyle(isSelected ? theme.textPrimary : theme.textSecondary)
                            }
                        }
                    }
                    .animation(Motion.snappy, value: isHovered)
                case .symbol(let symbolName):
                    Image(systemName: symbolName)
                        .font(DesignFonts.glyph(11))
                        .foregroundStyle(isSelected ? theme.textPrimary : theme.textMuted)
                }
                // Status dot: working (accent), attention (warning / success /
                // danger) or unhealthy pane (warning).
                if let dotKind {
                    TabActivityDot(kind: dotKind)
                        .padding(.trailing, Spacing.p2)
                }
                // Dirty marker for unsaved file-browser edits.
                if isDirty {
                    Circle()
                        .fill(theme.accentColor)
                        .frame(width: 6, height: 6)
                }
                Text(title)
                    .font(isSelected ? DesignFonts.dataRowSelected : (isHovered ? DesignFonts.dataRowMedium : DesignFonts.dataRow))
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .foregroundStyle(isSelected || isHovered ? theme.textPrimary : theme.textSecondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .help(title)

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
                        .monospacedDigit()
                        .foregroundStyle(theme.textSecondary)
                        .frame(height: 15)
                        .padding(.horizontal, Spacing.p4)
                        .background(
                            theme.controlColor,
                            in: RoundedRectangle(cornerRadius: Radius.xs, style: .continuous)
                        )
                }

                // Close button: always laid out (16pt frame, 20pt hit area) so the
                // title width never shifts; only opacity and hit-testing follow
                // hover / selection.
                if !isOnlyTab {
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
                    .animation(Motion.hoverAnimation(showsClose), value: showsClose)
                }
            }
            .padding(.horizontal, Spacing.p8)
            .frame(height: WindowChromeMetrics.tabHeight)
            .background {
                ZStack {
                    shape
                        .fill(theme.hoverColor)
                        .opacity(isHovered && !isSelected ? 1 : 0)
                        .animation(Motion.hoverAnimation(isHovered), value: isHovered)
                    if isSelected {
                        shape
                            .fill(theme.raisedColor)
                            .overlay { shape.fill(theme.selectedColor).opacity(theme.isDarkAppearance ? 0.45 : 0) }
                            .overlay {
                                TopSpecularHighlight(
                                    cornerRadius: Radius.md,
                                    highlightColor: theme.innerHighlightColor
                                )
                            }
                            .overlay {
                                shape.strokeBorder(
                                    theme.isDarkAppearance ? theme.borderStrongColor.opacity(0.65) : theme.hairlineColor,
                                    lineWidth: 0.75
                                )
                            }
                            .shadow(
                                color: Shadow.selection.resolvedColor(isDark: theme.isDarkAppearance),
                                radius: Shadow.selection.radius,
                                y: Shadow.selection.y
                            )
                            .matchedGeometryEffect(id: "active-tab-pill", in: sliderNamespace)
                    }
                }
            }
            .overlay {
                // Pane-merge drop highlight when dragging a pane onto this tab.
                ZStack {
                    shape.fill(theme.dropTargetColor)
                    shape.strokeBorder(theme.accentColor, lineWidth: 1.5)
                }
                .opacity(isPaneDropTarget ? 1 : 0)
                .animation(Motion.hoverAnimation(isPaneDropTarget), value: isPaneDropTarget)
                .allowsHitTesting(false)
            }
            .overlay {
                // Keyboard focus ring (1.5pt focusRing) drawn on the same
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
        // would double up with it.
        .focusEffectDisabled()
        .focused($isFocused)
        // Content-adaptive width, clamped to the tab range; the strip layout
        // may propose less (never under the minimum) when the bar overflows.
        .frame(minWidth: TabBarLayout.minTabWidth, maxWidth: TabBarLayout.maxTabWidth)
        .contextMenu {
            Button("Rename…") { onRename() }
            if onSplitBestFit != nil || onBalanceSplits != nil || (!otherTerminalTabs.isEmpty && onMoveSinglePaneToTab != nil) {
                Divider()
                if let onSplitBestFit {
                    Button("Split Best Fit", action: onSplitBestFit)
                }
                if let onBalanceSplits {
                    Button("Balance Splits", action: onBalanceSplits)
                }
                if !otherTerminalTabs.isEmpty, let onMoveSinglePaneToTab {
                    Menu("Move Pane to Tab") {
                        ForEach(otherTerminalTabs) { target in
                            Button(target.title) {
                                onMoveSinglePaneToTab(target.id)
                            }
                        }
                    }
                }
            }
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
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.controlActiveState) private var controlActiveState
    let kind: Kind
    @State private var pulsing = false

    private static let diameter: CGFloat = 6
    private static let ringWidth: CGFloat = 1

    private var pulseAnimation: Animation? {
        guard !reduceMotion, controlActiveState != .inactive else { return nil }
        switch kind {
        case .working: return Motion.breathing
        case .attention(.blocked): return Motion.attention
        default: return nil
        }
    }

    var body: some View {
        ZStack {
            if pulseAnimation != nil {
                Circle()
                    .fill(color.opacity(kind == .working ? 0.25 : 0.35))
                    .frame(width: Self.diameter, height: Self.diameter)
                    .scaleEffect(pulsing ? 1.85 : 1.0)
                    .opacity(pulsing ? 0.0 : 0.85)
            }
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
        .onAppear { syncPulse() }
        .onChange(of: kind) { _, _ in syncPulse() }
        .onChange(of: controlActiveState) { _, _ in syncPulse() }
        .onChange(of: reduceMotion) { _, _ in syncPulse() }
        .accessibilityLabel(accessibilityText)
    }

    private func syncPulse() {
        guard let anim = pulseAnimation else {
            pulsing = false
            return
        }
        pulsing = false
        withAnimation(anim) { pulsing = true }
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
            .frame(height: WindowChromeMetrics.tabHeight)
            .background(
                theme.raisedColor,
                in: RoundedRectangle(cornerRadius: Radius.md, style: .continuous)
            )
            .overlay(
                RoundedRectangle(cornerRadius: Radius.md, style: .continuous)
                    .strokeBorder(theme.focusRingColor, lineWidth: 1.5)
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
