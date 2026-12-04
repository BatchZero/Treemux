//
//  TerminalPaneView.swift
//  Treemux
//

import AppKit
import SwiftUI

enum TerminalReconnectControlState: Equatable {
    case enabled
    case reconnecting
    case failed

    static func resolve(isReconnecting: Bool, reconnectError: String?) -> Self {
        if reconnectError != nil { return .failed }
        if isReconnecting { return .reconnecting }
        return .enabled
    }
}

enum TerminalReconnectThemeRole: Equatable {
    case accent
    case secondaryText
}

enum TerminalReconnectRecoveryAction: Equatable {
    case retry
    case startShell
}

enum TerminalReconnectPresentation {
    static let progressRole = TerminalReconnectThemeRole.accent

    static func role(for action: TerminalReconnectRecoveryAction) -> TerminalReconnectThemeRole {
        switch action {
        case .retry:
            return .accent
        case .startShell:
            return .secondaryText
        }
    }
}

/// Lightweight target tab descriptor for the pane context menu's
/// "Move Pane to Tab" submenu.
struct PaneTransferTabTarget: Identifiable, Equatable {
    let id: UUID
    let title: String
}

/// Actions offered in a pane header's context menu, decoupled from
/// `WorkspaceModel` so `TerminalPaneView` works cleanly in both main and
/// detached windows.
struct PaneContextMenuActions {
    var isMultiPane: Bool = false
    var isZoomed: Bool = false
    var otherTerminalTabs: [PaneTransferTabTarget] = []
    var onSplitRight: (() -> Void)? = nil
    var onSplitDown: (() -> Void)? = nil
    var onSplitLeft: (() -> Void)? = nil
    var onSplitUp: (() -> Void)? = nil
    var onSplitBestFit: (() -> Void)? = nil
    var onBalanceSplits: (() -> Void)? = nil
    var onToggleZoom: (() -> Void)? = nil
    var onMoveToNewTab: (() -> Void)? = nil
    var onMoveToTab: ((UUID) -> Void)? = nil
    var onCloseOtherPanes: (() -> Void)? = nil
}

/// Displays a single terminal pane with a Rex-style header showing program
/// icon, title, working directory, and trailing pane actions (split right/down,
/// move to new tab, zoom, close), followed by the Ghostty terminal surface.
struct TerminalPaneView: View {
    @Environment(ThemeManager.self) private var theme
    @Environment(WorkspaceStore.self) private var store: WorkspaceStore?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let session: ShellSession
    var onClose: () -> Void
    /// Canvas-coordinated drag callbacks invoked while dragging the pane header.
    var onDragChanged: ((CGPoint) -> Void)? = nil
    var onDragEnded: (() -> Void)? = nil
    /// True while this pane is the active source of an in-flight drag gesture.
    var isBeingDragged: Bool = false
    /// Context menu actions attached to the pane header.
    var contextActions: PaneContextMenuActions? = nil
    /// The focus ring only distinguishes panes from each other, so it is drawn
    /// in split layouts only (a lone pane is always "focused").
    var showsFocusRing: Bool = false
    /// Whether this pane renders its header bar. Enabled for both single and
    /// split panes so program metadata and split/zoom/close controls are always
    /// directly reachable on the pane itself.
    var showsHeader: Bool = true
    @State private var showsReconnectConfirmation = false
    @State private var isHeaderHovered = false

    private var drawsFocusRing: Bool { showsFocusRing && session.isFocusedInWorkspace }
    private var isDimmedInactive: Bool {
        showsFocusRing && !session.isFocusedInWorkspace && theme.dimInactivePanes
    }
    private var cardShape: RoundedRectangle {
        RoundedRectangle(cornerRadius: Radius.lg, style: .continuous)
    }

    /// Disconnected / error / reconnecting states keep the header (and with it
    /// the reconnect button) reachable even in a single-pane layout.
    private var showsReconnectHeader: Bool {
        session.lifecycle == .exited
            || session.isReconnecting
            || session.isReattaching
            || session.isRelayReconnecting
            || session.reconnectError != nil
    }

    private var drawsHeader: Bool { showsHeader || showsReconnectHeader }

    var body: some View {
        VStack(spacing: 0) {
            // Pane header. In a split the full header is always drawn; a lone
            // pane only gets the compact reconnect row while it is unhealthy,
            // fading in / out instead of popping the 28pt row. Opacity only,
            // so the fade survives Reduce Motion; the terminal below is sized
            // by the plain (un-animated) transaction and snaps once.
            Group {
                if drawsHeader {
                    if showsHeader {
                        paneHeader
                    } else {
                        lonePaneReconnectRow
                    }
                }
            }
            .transition(.opacity)
            .animation(reduceMotion ? Motion.reduced : Motion.hover, value: drawsHeader)

            Group {
                if let notice = session.remoteServerNotice {
                    remoteServerNoticeBar(notice)
                } else if session.isReattaching || session.isRelayReconnecting {
                    reattachBar
                } else if session.reconnectError != nil {
                    reconnectFailureBar
                }
            }
            .transition(.opacity.combined(with: .move(edge: .top)))
            .animation(
                Motion.adaptive(Motion.smooth, reduceMotion: reduceMotion),
                value: session.remoteServerNotice?.displayName ?? session.reconnectError ?? (session.isReattaching || session.isRelayReconnecting ? "reattach" : "")
            )

            // Terminal surface with optional soft inactive-pane dimming.
            // Only the focused pane restores first responder on reparent so a
            // split source pane never steals focus from the newly created pane.
            TerminalHostView(session: session, shouldRestoreFocus: session.isFocusedInWorkspace)
                .opacity(isDimmedInactive ? 0.88 : 1.0)
                .animation(Motion.hover, value: isDimmedInactive)
        }
        .opacity(isBeingDragged ? 0.42 : 1.0)
        .animation(Motion.hover, value: isBeingDragged)
        .clipShape(cardShape)
        .overlay(
            TopSpecularHighlight(
                cornerRadius: Radius.lg,
                highlightColor: theme.innerHighlightColor.opacity(drawsFocusRing ? 0.9 : 0.65)
            )
        )
        .overlay(
            // Refined focus indicator: calm tinted accent border when focused
            // in a split layout, crisp hairline at rest, and subtle dashed
            // placeholder outline while this pane is being dragged.
            Group {
                if isBeingDragged {
                    cardShape
                        .strokeBorder(
                            theme.borderStrongColor,
                            style: StrokeStyle(lineWidth: 1.25, dash: [5, 4])
                        )
                } else {
                    cardShape
                        .strokeBorder(
                            drawsFocusRing ? theme.focusRingColor.opacity(0.75) : theme.hairlineColor,
                            lineWidth: drawsFocusRing ? 1.25 : 1
                        )
                }
            }
            .animation(Motion.hover, value: drawsFocusRing)
            .animation(Motion.hover, value: isBeingDragged)
        )
        .confirmationDialog(
            "Reconnect this pane?",
            isPresented: $showsReconnectConfirmation,
            titleVisibility: .visible
        ) {
            Button("Reconnect", role: .destructive) {
                session.reconnect()
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Reconnect the terminal in this pane. The current foreground process will stop. Programs running in tmux will stay alive and Treemux will reattach when possible.")
        }
    }

    // MARK: - Pane header

    private var headerPresentation: PaneHeaderPresentation {
        PaneHeaderPresentation.resolve(
            rawTitle: session.title,
            displayTitle: session.displayTitle,
            tool: session.activity.tool,
            foregroundProcessName: session.activity.foregroundProcess?.name,
            reportedWorkingDirectory: session.reportedWorkingDirectory,
            preferredWorkingDirectory: session.preferredWorkingDirectory
        )
    }

    private var actionsState: PaneHeaderActionsState {
        PaneHeaderActionsState.resolve(
            isMultiPane: contextActions?.isMultiPane ?? false,
            isZoomed: contextActions?.isZoomed ?? false,
            isFocused: session.isFocusedInWorkspace,
            isHeaderHovered: isHeaderHovered,
            hasSplitRight: contextActions?.onSplitRight != nil,
            hasSplitDown: contextActions?.onSplitDown != nil,
            hasMoveToNewTab: contextActions?.onMoveToNewTab != nil,
            hasToggleZoom: contextActions?.onToggleZoom != nil
        )
    }

    private func shortcutHelp(_ title: String, action: ShortcutAction) -> String {
        TreemuxKeyboardShortcuts.helpText(
            title: title,
            action: action,
            in: store?.settings ?? AppSettings()
        )
    }

    // Header order (Rex-inspired, Quiet Precision tokens):
    // leading: [program icon] [agent/health indicator] [title] [path] [tmux]
    // trailing: [reconnect (when unhealthy)] [split right] [split down] [move to new tab] [zoom] [close]
    private var paneHeader: some View {
        let state = actionsState
        return HStack(spacing: Spacing.p4) {
            paneDragHandle

            HStack(spacing: Spacing.p2) {
                if showsReconnectHeader {
                    reconnectButton
                }
                paneActionButtons(state: state)
            }
            .opacity(state.showsActions || showsReconnectHeader ? 1 : 0)
            .allowsHitTesting(state.showsActions || showsReconnectHeader)
            .animation(Motion.hoverAnimation(state.showsActions), value: state.showsActions)
        }
        .padding(.horizontal, Spacing.p8)
        .frame(height: 30)
        .background(theme.paneBackground)
        .hairline(.bottom)
        .onHover { isHeaderHovered = $0 }
        .contextMenu {
            paneContextMenu
        }
    }

    @ViewBuilder
    private func paneActionButtons(state: PaneHeaderActionsState) -> some View {
        Button {
            contextActions?.onSplitRight?()
        } label: {
            Image(systemName: "rectangle.split.2x1")
                .font(DesignFonts.glyph(11))
        }
        .buttonStyle(.iconSmall)
        .disabled(!state.canSplitRight)
        .help(shortcutHelp(String(localized: "Split Right", bundle: L10n.bundle), action: .splitVertical))
        .accessibilityLabel(Text("Split Right"))

        Button {
            contextActions?.onSplitDown?()
        } label: {
            Image(systemName: "rectangle.split.1x2")
                .font(DesignFonts.glyph(11))
        }
        .buttonStyle(.iconSmall)
        .disabled(!state.canSplitDown)
        .help(shortcutHelp(String(localized: "Split Down", bundle: L10n.bundle), action: .splitHorizontal))
        .accessibilityLabel(Text("Split Down"))

        Button {
            contextActions?.onMoveToNewTab?()
        } label: {
            Image(systemName: "rectangle.on.rectangle")
                .font(DesignFonts.glyph(11))
        }
        .buttonStyle(.iconSmall)
        .disabled(!state.canMoveToNewTab)
        .help(shortcutHelp(String(localized: "Move Pane to New Tab", bundle: L10n.bundle), action: .movePaneToNewTab))
        .accessibilityLabel(Text("Move Pane to New Tab"))

        Button {
            contextActions?.onToggleZoom?()
        } label: {
            Image(
                systemName: state.isZoomed
                    ? "arrow.down.right.and.arrow.up.left"
                    : "arrow.up.left.and.arrow.down.right"
            )
            .font(DesignFonts.glyph(10.5))
        }
        .buttonStyle(.icon(.s, isActive: state.isZoomed))
        .disabled(!state.canToggleZoom)
        .help(
            shortcutHelp(
                state.isZoomed
                    ? String(localized: "Restore Pane Size", bundle: L10n.bundle)
                    : String(localized: "Zoom Pane", bundle: L10n.bundle),
                action: .zoomPane
            )
        )
        .accessibilityLabel(state.isZoomed ? Text("Restore Pane Size") : Text("Zoom Pane"))

        Button(action: onClose) {
            Image(systemName: "xmark")
                .font(DesignFonts.glyph(10.5))
        }
        .buttonStyle(.iconSmall)
        .disabled(!state.canClose)
        .help(shortcutHelp(String(localized: "Close Pane", bundle: L10n.bundle), action: .closePane))
        .accessibilityLabel(Text("Close Pane"))
    }

    @ViewBuilder
    private var paneContextMenu: some View {
        if let actions = contextActions {
            if let onSplitBestFit = actions.onSplitBestFit {
                Button("Split Best Fit", action: onSplitBestFit)
            }
            if let onSplitRight = actions.onSplitRight {
                Button("Split Right", action: onSplitRight)
            }
            if let onSplitDown = actions.onSplitDown {
                Button("Split Down", action: onSplitDown)
            }
            if let onSplitLeft = actions.onSplitLeft {
                Button("Split Left", action: onSplitLeft)
            }
            if let onSplitUp = actions.onSplitUp {
                Button("Split Up", action: onSplitUp)
            }

            Divider()

            if actions.isMultiPane, let onBalanceSplits = actions.onBalanceSplits {
                Button("Balance Splits", action: onBalanceSplits)
            }
            if let onToggleZoom = actions.onToggleZoom, actions.isMultiPane || actions.isZoomed {
                Button(actions.isZoomed ? "Restore Pane Size" : "Zoom Pane", action: onToggleZoom)
            }

            if (actions.isMultiPane && actions.onMoveToNewTab != nil)
                || (!actions.otherTerminalTabs.isEmpty && actions.onMoveToTab != nil) {
                Divider()
                if actions.isMultiPane, let onMoveToNewTab = actions.onMoveToNewTab {
                    Button("Move Pane to New Tab", action: onMoveToNewTab)
                }
                if !actions.otherTerminalTabs.isEmpty, let onMoveToTab = actions.onMoveToTab {
                    Menu("Move Pane to Tab") {
                        ForEach(actions.otherTerminalTabs) { target in
                            Button(target.title) {
                                onMoveToTab(target.id)
                            }
                        }
                    }
                }
            }

            Divider()
        }

        Button("Reconnect Pane") {
            showsReconnectConfirmation = true
        }
        .disabled(session.isReconnecting)

        if let actions = contextActions, actions.isMultiPane,
           let onCloseOtherPanes = actions.onCloseOtherPanes {
            Button("Close Other Panes", action: onCloseOtherPanes)
        }

        Button("Close Pane", action: onClose)
    }

    /// Lone-pane stand-in for the header while the session is unhealthy: the
    /// tab already carries title / cwd / tmux, so this is only the status dot
    /// and the reconnect / close controls, right-aligned on the 28pt row.
    private var lonePaneReconnectRow: some View {
        HStack(spacing: Spacing.p4) {
            Spacer(minLength: 0)
            PaneStatusDot(color: statusColor)
            reconnectButton
            closeButton
        }
        .padding(.horizontal, Spacing.p8)
        .frame(height: 28)
        .background(theme.paneBackground)
        .hairline(.bottom)
    }

    private var reconnectButton: some View {
        Button {
            showsReconnectConfirmation = true
        } label: {
            if session.isReconnecting {
                ProgressView()
                    .controlSize(.mini)
                    .tint(themeColor(for: TerminalReconnectPresentation.progressRole))
            } else {
                Image(systemName: "arrow.clockwise")
                    .font(DesignFonts.glyph(10))
            }
        }
        .buttonStyle(.iconSmall)
        .disabled(session.isReconnecting)
        .help("Reconnect Pane")
        .accessibilityLabel("Reconnect Pane")
    }

    private var closeButton: some View {
        Button(action: onClose) {
            Image(systemName: "xmark")
                .font(DesignFonts.glyph(10))
        }
        .buttonStyle(.iconSmall)
        .help("Close Pane")
        .accessibilityLabel("Close Pane")
    }

    @ViewBuilder
    private var paneDragHandle: some View {
        if let onDragChanged, let onDragEnded {
            paneHeaderContent
                .gesture(
                    DragGesture(minimumDistance: 5, coordinateSpace: .named(PaneDragSpace.name))
                        .onChanged { value in
                            onDragChanged(value.location)
                        }
                        .onEnded { _ in
                            onDragEnded()
                        }
                )
        } else {
            paneHeaderContent
        }
    }

    private var paneHeaderContent: some View {
        let presentation = headerPresentation
        let showsHealthDot = session.lifecycle == .exited || session.lifecycle == .starting
        let isUnfocusedSplit = showsFocusRing && !session.isFocusedInWorkspace
        return HStack(spacing: Spacing.p4) {
            PaneHeaderIconView(icon: presentation.icon, emphasized: !isUnfocusedSplit)

            if showsHealthDot {
                PaneStatusDot(color: statusColor)
            }

            AgentStatusBadge(activity: session.activity, showsToolIcon: false)

            Text(presentation.title)
                .font(DesignFonts.dataRowMedium)
                .foregroundStyle(isUnfocusedSplit ? theme.textSecondary : theme.textPrimary)
                .lineLimit(1)
                .truncationMode(.tail)
                .layoutPriority(1)
                .help(session.title)

            if let path = presentation.displayPath {
                Text(path)
                    .font(DesignFonts.dataCaption)
                    .foregroundStyle(isUnfocusedSplit ? theme.textMuted : theme.textSecondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .padding(.leading, Spacing.p4)
                    .help(presentation.fullPath ?? path)
            }

            // badge-label: solid accentContainer with onAccentContainer content.
            if let tmuxSession = session.detectedTmuxSession {
                HStack(spacing: Spacing.p4) {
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
                .padding(.leading, Spacing.p2)
            }

            Spacer(minLength: Spacing.p4)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
    }

    private var reconnectFailureBar: some View {
        TreemuxInlineBanner(
            severity: .danger,
            symbol: "exclamationmark.triangle.fill",
            verbatim: session.reconnectError ?? ""
        ) {
            Button("Retry") {
                session.retryReconnect()
            }
            .buttonStyle(.treemux(.secondary, size: .compact))
            Button("Start Shell") {
                session.startShellAfterReconnectFailure()
            }
            .buttonStyle(.treemux(.ghost, size: .compact))
        }
        .help(session.lastAttachExitReason ?? "")
    }

    /// One-time, dismissable notice for SSH hosts without Treemux Server or
    /// tmux (W1). Never a persistent banner.
    private func remoteServerNoticeBar(_ notice: RemoteServerNotice) -> some View {
        TreemuxInlineBanner(
            severity: .info,
            symbol: "server.rack",
            message: "No Treemux Server or tmux on \(notice.displayName). Sessions on this server won’t survive disconnects."
        ) {
            Button("Install Treemux Server…") {
                session.installRemoteServer(notice: notice)
            }
            .buttonStyle(.treemux(.secondary, size: .compact))
            .disabled(RemoteServerInstaller.shared.isInstalling)
            Button("Not Now") {
                session.dismissRemoteServerNotice()
            }
            .buttonStyle(.treemux(.ghost, size: .compact))
        }
        .help("Treemux Server keeps remote terminals running and lets Treemux reconnect, replay the screen and show AI status.")
    }

    /// Self-healing: the attach client of a live daemon session went away and
    /// the pane is re-attaching with backoff.
    private var reattachBar: some View {
        HStack(spacing: Spacing.p8) {
            ProgressView()
                .controlSize(.mini)
                .tint(theme.accentColor)
            Text("Reconnecting to session…")
                .font(DesignFonts.callout)
                .foregroundStyle(theme.textSecondary)
                .lineLimit(1)
            Spacer()
        }
        .padding(.horizontal, Spacing.p12)
        .padding(.vertical, Spacing.p8)
        .background(theme.accentContainerColor)
        .hairline(.bottom)
        .help(session.lastAttachExitReason ?? "")
        .accessibilityLabel("Reconnecting to session")
    }

    // MARK: - Path display

    /// Replaces the home-directory prefix with "~".
    static func homeAbbreviated(_ path: String) -> String {
        PaneHeaderPresentation.homeAbbreviated(path)
    }

    /// `homeAbbreviated(_:)`, reduced to the last two components behind an
    /// explicit ellipsis (`…/Sources/Feature`) whenever the path spans more
    /// than two — so the informative tail is what survives the header's narrow
    /// width instead of being cut off by truncation. Shared with the tab bar's
    /// lone-pane cwd label so the two never abbreviate differently.
    static func abbreviatedPath(_ path: String) -> String {
        let base = homeAbbreviated(path)
        let components = base.split(separator: "/", omittingEmptySubsequences: true)
        guard components.count > 2 else { return base }
        return "…/" + components.suffix(2).joined(separator: "/")
    }

    // MARK: - Helpers

    private func themeColor(for role: TerminalReconnectThemeRole) -> Color {
        switch role {
        case .accent:
            return theme.accentColor
        case .secondaryText:
            return theme.textSecondary
        }
    }

    /// Lifecycle dot, mapped onto theme tokens (never hard-coded colors).
    private var statusColor: Color {
        switch session.lifecycle {
        case .running:
            return theme.successColor
        case .starting:
            return theme.warningColor
        case .exited:
            return theme.dangerColor
        case .idle:
            return theme.textMuted
        }
    }
}

/// Leading program/tool icon inside a terminal pane header (fixed 14pt slot so
/// titles align vertically across stacked splits).
private struct PaneHeaderIconView: View {
    @Environment(ThemeManager.self) private var theme
    let icon: PaneHeaderIcon
    let emphasized: Bool

    var body: some View {
        Group {
            switch icon {
            case .agent(let tool):
                AgentToolIcon(tool: tool, size: 12, emphasized: emphasized)
                    .help(tool.descriptor.displayName)
            case .symbol(let symbolName):
                Image(systemName: symbolName)
                    .font(DesignFonts.glyph(11.5, weight: .medium))
                    .foregroundStyle(emphasized ? theme.textSecondary : theme.textMuted)
            }
        }
        .frame(width: 14, height: 14)
    }
}

/// Lifecycle dot for a pane header row: 6pt semantic fill inside a 1pt ring of
/// the parent surface (`paneBackground`); never animated (spec §5.4 / §6.4).
private struct PaneStatusDot: View {
    @Environment(ThemeManager.self) private var theme
    let color: Color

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
    }
}
