//
//  EmptyTabStateView.swift
//  Treemux

import SwiftUI

/// Empty state shown when all tabs have been closed.
/// Displays an icon, message, and "New Terminal" button.
struct EmptyTabStateView: View {
    @Environment(ThemeManager.self) private var theme
    let onCreateTab: () -> Void

    var body: some View {
        // 16 between icon and title, 12 on both sides of the hero button.
        VStack(spacing: Spacing.p12) {
            VStack(spacing: Spacing.p16) {
                Image(systemName: "terminal")
                    .font(DesignFonts.emptyGlyph)
                    .foregroundStyle(theme.textMuted)

                Text("No open terminals")
                    .font(DesignFonts.emptyTitle)
                    .foregroundStyle(theme.textPrimary)
            }

            Button(action: onCreateTab) {
                Label("New Terminal", systemImage: "plus")
            }
            .buttonStyle(.hero)

            // Tip line: 11pt mono so the kbd-style hint reads as a keystroke.
            Text("⌘T to create a new tab")
                .font(DesignFonts.dataCaption)
                .foregroundStyle(theme.textSecondary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
