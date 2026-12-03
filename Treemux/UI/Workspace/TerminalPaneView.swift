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
    var onDrag: (() -> NSItemProvider)? = nil
    /// The focus ring only distinguishes panes from each other, so it is drawn
    /// in split layouts only (a lone pane is always "focused").
    var showsFocusRing: Bool = false
    /// Whether this pane is part of a split and therefore needs its own header.
    var showsHeader: Bool = true
    @State private var showsReconnectConfirmation = false

    private var drawsFocusRing: Bool { showsFocusRing && session.isFocusedInWorkspace }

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

            if let notice = session.remoteServerNotice {
                remoteServerNoticeBar(notice)
            } else if session.isReattaching || session.isRelayReconnecting {
                reattachBar
            } else if session.reconnectError != nil {
                reconnectFailureBar
            }

            // Terminal surface
            TerminalHostView(session: session, shouldRestoreFocus: true)
        }
        .clipShape(RoundedRectangle(cornerRadius: Radius.lg, style: .continuous))
        .overlay(
            // One stroke for both states: a hairline at rest, a 1.5pt focusRing on
            // the pane that owns keyboard focus. Only the color / width animate.
            RoundedRectangle(cornerRadius: Radius.lg, style: .continuous)
                .strokeBorder(
                    drawsFocusRing ? theme.focusRingColor : theme.hairlineColor,
                    lineWidth: drawsFocusRing ? 1.5 : 1
                )
                .animation(Motion.hover, value: drawsFocusRing)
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
        if let onDrag {
            paneHeaderContent
                .onDrag(onDrag)
        } else {
            paneHeaderContent
        }
    }

    private var paneHeaderContent: some View {
        HStack(spacing: Spacing.p4) {
            PaneStatusDot(color: statusColor)

            // Agent / command status: 12pt tool icon + state ring, message as tooltip.
            if let tool = session.activity.tool {
                AgentToolIcon(tool: tool, size: 12)
                    .help(tool.descriptor.displayName)
            }
            AgentStatusBadge(activity: session.activity, showsToolIcon: false)

            Text(session.displayTitle)
                .font(DesignFonts.dataTitle)
                .foregroundStyle(theme.textPrimary)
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
        HStack(spacing: Spacing.p8) {
            Image(systemName: "exclamationmark.triangle")
                .font(DesignFonts.glyph(10))
                .foregroundStyle(theme.dangerColor)
            Text(session.reconnectError ?? "")
                .font(DesignFonts.footnote)
                .foregroundStyle(theme.textSecondary)
                .lineLimit(1)
            Spacer()
            Button("Retry") {
                session.retryReconnect()
            }
            .font(DesignFonts.caption)
            .foregroundStyle(themeColor(for: TerminalReconnectPresentation.role(for: .retry)))
            Button("Start Shell") {
                session.startShellAfterReconnectFailure()
            }
            .font(DesignFonts.caption)
            .foregroundStyle(themeColor(for: TerminalReconnectPresentation.role(for: .startShell)))
        }
        .buttonStyle(.borderless)
        .padding(.horizontal, Spacing.p8)
        .padding(.vertical, Spacing.p4)
        .background(theme.paneBackground)
        .hairline(.bottom)
        .help(session.lastAttachExitReason ?? "")
    }

    /// One-time, dismissable notice for SSH hosts without Treemux Server or
    /// tmux (W1). Never a persistent banner.
    private func remoteServerNoticeBar(_ notice: RemoteServerNotice) -> some View {
        HStack(spacing: Spacing.p8) {
            Image(systemName: "server.rack")
                .font(DesignFonts.glyph(10))
                .foregroundStyle(theme.accentColor)
            Text("No Treemux Server or tmux on \(notice.displayName). Sessions on this server won’t survive disconnects.")
                .font(DesignFonts.footnote)
                .foregroundStyle(theme.textSecondary)
                .lineLimit(1)
            Spacer()
            Button("Install Treemux Server…") {
                session.installRemoteServer(notice: notice)
            }
            .font(DesignFonts.caption)
            .foregroundStyle(theme.accentColor)
            .disabled(RemoteServerInstaller.shared.isInstalling)
            Button("Not Now") {
                session.dismissRemoteServerNotice()
            }
            .font(DesignFonts.caption)
            .foregroundStyle(theme.textSecondary)
        }
        .buttonStyle(.borderless)
        .padding(.horizontal, Spacing.p8)
        .padding(.vertical, Spacing.p4)
        .background(theme.paneBackground)
        .hairline(.bottom)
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
                .font(DesignFonts.footnote)
                .foregroundStyle(theme.textSecondary)
                .lineLimit(1)
            Spacer()
        }
        .padding(.horizontal, Spacing.p8)
        .padding(.vertical, Spacing.p4)
        .background(theme.paneBackground)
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
