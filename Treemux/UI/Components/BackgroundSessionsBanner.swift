//
//  BackgroundSessionsBanner.swift
//  Treemux
//

import SwiftUI

/// Informational bar shown at the top of the main window while daemon
/// sessions are alive but not attached to any pane (e.g. after launching with
/// "Blank Window", or after closing panes with "Keep in Background").
struct BackgroundSessionsBanner: View {
    @Environment(ThemeManager.self) private var theme
    @Environment(WorkspaceStore.self) private var store

    var body: some View {
        let daemon = SessionDaemonController.shared
        let sessions = daemon.backgroundSessions.filter { !daemon.isBannerDismissed($0.sessionID) }
        if !sessions.isEmpty {
            HStack(spacing: Spacing.xs) {
                Image(systemName: "rectangle.on.rectangle.angled")
                    .foregroundStyle(theme.accentColor)
                Text(sessions.count == 1
                     ? String(localized: "1 terminal session is running in the background.")
                     : String.localizedStringWithFormat(
                        String(localized: "%lld terminal sessions are running in the background."),
                        sessions.count))
                    .font(DesignFonts.chromeCaption)
                    .foregroundStyle(theme.textPrimary)
                Text("Re-attach from Background Sessions in the sidebar.")
                    .font(DesignFonts.chromeCaption)
                    .foregroundStyle(theme.textSecondary)
                Spacer()
                ForEach(sessions.prefix(3)) { summary in
                    Button {
                        SessionDaemonController.shared.attachBackgroundSession(summary, in: store)
                    } label: {
                        Label((summary.title ?? "").nilIfEmpty ?? summary.backend.displayName,
                              systemImage: "arrow.down.forward.square")
                            .font(DesignFonts.chromeCaption)
                            .foregroundStyle(theme.accentColor)
                    }
                    .buttonStyle(.borderless)
                    .help(String(localized: "Attach in New Tab"))
                }
                Button {
                    for summary in sessions { daemon.dismissBanner(summary.sessionID) }
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 9, weight: .medium))
                        .foregroundStyle(theme.textSecondary)
                        .frame(width: 16, height: 16)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(Text("Dismiss"))
            }
            .padding(.horizontal, Spacing.sm)
            .padding(.vertical, 6)
            .background(theme.paneHeaderBackground)
            .overlay(alignment: .bottom) {
                Rectangle().fill(theme.dividerColor).frame(height: 1)
            }
        }
    }

}
