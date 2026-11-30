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
struct TerminalPaneView: View {
    @Environment(ThemeManager.self) private var theme
    let session: ShellSession
    var onClose: () -> Void
    var onDrag: (() -> NSItemProvider)? = nil
    @State private var isCloseHovered = false
    @State private var isReconnectHovered = false
    @State private var showsReconnectConfirmation = false

    var body: some View {
        VStack(spacing: 0) {
            // Pane header
            paneHeader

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
        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .strokeBorder(theme.dividerColor, lineWidth: 1)
        )
        .padding(2)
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

    private var paneHeader: some View {
        HStack(spacing: 6) {
            paneDragHandle

            Button {
                showsReconnectConfirmation = true
            } label: {
                Group {
                    if session.isReconnecting {
                        ProgressView()
                            .controlSize(.mini)
                            .tint(themeColor(for: TerminalReconnectPresentation.progressRole))
                    } else {
                        Image(systemName: "arrow.clockwise")
                            .font(.system(size: 9, weight: .medium))
                    }
                }
                .foregroundStyle(isReconnectHovered ? theme.accentColor : theme.textSecondary)
                .frame(width: 16, height: 16)
                .background(
                    Circle()
                        .fill(isReconnectHovered ? theme.dividerColor : .clear)
                )
            }
            .buttonStyle(.plain)
            .disabled(session.isReconnecting)
            .onHover { hovering in
                isReconnectHovered = hovering
            }
            .help("Reconnect Pane")
            .accessibilityLabel("Reconnect Pane")

            // Agent / command status: tool icon + state ring, message as tooltip.
            AgentStatusBadge(activity: session.activity)

            // Close button
            Button(action: onClose) {
                Image(systemName: "xmark")
                    .font(.system(size: 9, weight: .medium))
                    .foregroundStyle(isCloseHovered ? theme.textPrimary : theme.textSecondary)
                    .frame(width: 16, height: 16)
                    .background(
                        Circle()
                            .fill(isCloseHovered ? theme.dividerColor : .clear)
                    )
            }
            .buttonStyle(.plain)
            .onHover { hovering in
                isCloseHovered = hovering
            }
            .help("Close Pane")
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .background(theme.paneHeaderBackground)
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
        HStack(spacing: 6) {
            Circle()
                .fill(statusColor)
                .frame(width: 6, height: 6)

            if let tmuxSession = session.detectedTmuxSession {
                HStack(spacing: 3) {
                    Image(systemName: "paperclip")
                        .font(.system(size: 9))
                    Text("tmux: \(tmuxSession)")
                        .font(.system(size: 10, weight: .medium))
                }
                .foregroundStyle(theme.accentColor)
                .padding(.horizontal, 5)
                .padding(.vertical, 1)
                .background(theme.accentColor.opacity(0.12), in: Capsule())
            }

            Text(session.displayTitle)
                .font(.system(size: 11, weight: .medium))
                .lineLimit(1)
                .help(session.title)

            Spacer()

            if let cwd = session.reportedWorkingDirectory {
                Text(abbreviatedPath(cwd))
                    .font(.system(size: 10))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
        }
        .frame(maxWidth: .infinity)
        .contentShape(Rectangle())
    }

    private var reconnectFailureBar: some View {
        HStack(spacing: 8) {
            Image(systemName: "exclamationmark.triangle")
                .foregroundStyle(theme.dangerColor)
            Text(session.reconnectError ?? "")
                .font(.system(size: 10))
                .foregroundStyle(theme.textSecondary)
                .lineLimit(1)
            Spacer()
            Button("Retry") {
                session.retryReconnect()
            }
            .foregroundStyle(themeColor(for: TerminalReconnectPresentation.role(for: .retry)))
            Button("Start Shell") {
                session.startShellAfterReconnectFailure()
            }
            .foregroundStyle(themeColor(for: TerminalReconnectPresentation.role(for: .startShell)))
        }
        .buttonStyle(.borderless)
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .background(theme.paneHeaderBackground)
        .overlay(alignment: .bottom) {
            Rectangle()
                .fill(theme.dividerColor)
                .frame(height: 1)
        }
        .help(session.lastAttachExitReason ?? "")
    }

    /// One-time, dismissable notice for SSH hosts without Treemux Server or
    /// tmux (W1). Never a persistent banner.
    private func remoteServerNoticeBar(_ notice: RemoteServerNotice) -> some View {
        HStack(spacing: 8) {
            Image(systemName: "server.rack")
                .foregroundStyle(theme.accentColor)
            Text("No Treemux Server or tmux on \(notice.displayName). Sessions on this server won’t survive disconnects.")
                .font(.system(size: 10))
                .foregroundStyle(theme.textSecondary)
                .lineLimit(1)
            Spacer()
            Button("Install Treemux Server…") {
                session.installRemoteServer(notice: notice)
            }
            .foregroundStyle(theme.accentColor)
            .disabled(RemoteServerInstaller.shared.isInstalling)
            Button("Not Now") {
                session.dismissRemoteServerNotice()
            }
            .foregroundStyle(theme.textSecondary)
        }
        .buttonStyle(.borderless)
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .background(theme.paneHeaderBackground)
        .overlay(alignment: .bottom) {
            Rectangle()
                .fill(theme.dividerColor)
                .frame(height: 1)
        }
        .help("Treemux Server keeps remote terminals running and lets Treemux reconnect, replay the screen and show AI status.")
    }

    /// Self-healing: the attach client of a live daemon session went away and
    /// the pane is re-attaching with backoff.
    private var reattachBar: some View {
        HStack(spacing: 8) {
            ProgressView()
                .controlSize(.mini)
                .tint(theme.accentColor)
            Text("Reconnecting to session…")
                .font(.system(size: 10))
                .foregroundStyle(theme.textSecondary)
                .lineLimit(1)
            Spacer()
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .background(theme.paneHeaderBackground)
        .overlay(alignment: .bottom) {
            Rectangle()
                .fill(theme.dividerColor)
                .frame(height: 1)
        }
        .help(session.lastAttachExitReason ?? "")
        .accessibilityLabel("Reconnecting to session")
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

    /// Abbreviates the home directory prefix to "~".
    private func abbreviatedPath(_ path: String) -> String {
        let home = NSHomeDirectory()
        if path.hasPrefix(home) {
            return "~" + path.dropFirst(home.count)
        }
        return path
    }
}
