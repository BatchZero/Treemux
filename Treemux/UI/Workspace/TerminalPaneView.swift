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

/// Displays a single terminal pane with a compact header showing status,
/// title, and working directory, followed by the Ghostty terminal surface.
///
/// The header is only drawn in split layouts (a lone pane's tab carries its
/// header information, see `WorkspaceTabBarView`) — except while the session
/// is not healthy, when a lone pane gets a compact reconnect row instead so
/// the reconnect control never disappears on a dead pane.
struct TerminalPaneView: View {
    @Environment(ThemeManager.self) private var theme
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
    /// Whether this pane is part of a split and therefore needs its own header.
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
            TerminalHostView(session: session, shouldRestoreFocus: true)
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

    // Header order (design spec §4.1): status dot → tool icon → title →
    // cwd → tmux badge → reconnect / close.
    private var paneHeader: some View {
        HStack(spacing: Spacing.p4) {
            paneDragHandle
            reconnectButton
            closeButton
        }
        .padding(.horizontal, Spacing.p8)
        .frame(height: 28)
        .background(theme.paneBackground)
        .hairline(.bottom)
        .contextMenu {
            paneContextMenu
        }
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
            if let onToggleZoom = actions.onToggleZoom {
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
                .onHover { isHeaderHovered = $0 }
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
        HStack(spacing: Spacing.p4) {
            if onDragChanged != nil {
                Image(systemName: "line.3.horizontal")
                    .font(DesignFonts.glyph(9, weight: .medium))
                    .foregroundStyle(isHeaderHovered || isBeingDragged ? theme.textSecondary : theme.textMuted.opacity(0.6))
                    .animation(Motion.hoverAnimation(isHeaderHovered), value: isHeaderHovered)
            }

            PaneStatusDot(color: statusColor)

            // Agent / command status: 12pt tool icon + state ring, message as tooltip.
            if let tool = session.activity.tool {
                AgentToolIcon(tool: tool, size: 12)
                    .help(tool.descriptor.displayName)
            }
            AgentStatusBadge(activity: session.activity, showsToolIcon: false)

            Text(session.displayTitle)
                .font(DesignFonts.dataTitle)
                .foregroundStyle(isDimmedInactive ? theme.textSecondary : theme.textPrimary)
                .lineLimit(1)
                .help(session.title)

            Spacer()

            if let cwd = session.reportedWorkingDirectory {
                Text(Self.abbreviatedPath(cwd))
                    .font(DesignFonts.dataMeta)
                    .foregroundStyle(theme.textSecondary)
                    .lineLimit(1)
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
            }
        }
        .frame(maxWidth: .infinity)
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
        let home = NSHomeDirectory()
        guard path == home || path.hasPrefix(home + "/") else { return path }
        return "~" + path.dropFirst(home.count)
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
