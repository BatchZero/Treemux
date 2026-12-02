//
//  EmptyTabStateView.swift
//  Treemux

import SwiftUI

/// Empty state shown when all tabs have been closed.
/// Shares the `TreemuxEmptyState` layout (glyph, title, hero "New Terminal"
/// button) and adds a keyboard hint below it: the keystroke as kbd caps next
/// to the command name, so it reads as "this is the shortcut" rather than a
/// second call to action (design spec §4.1 空状态 / §5.4 kbd).
struct EmptyTabStateView: View {
    @Environment(ThemeManager.self) private var theme
    let onCreateTab: () -> Void

    var body: some View {
        TreemuxEmptyState(
            title: "No open terminals",
            systemImage: "terminal",
            action: (title: "New Terminal", handler: onCreateTab)
        ) {
            HStack(spacing: Spacing.p4) {
                ShortcutKeyCaps(shortcut: "⌘T", theme: theme)
                Text("New Terminal")
                    .font(DesignFonts.dataCaption)
                    .foregroundStyle(theme.textSecondary)
            }
            .accessibilityElement(children: .combine)
        }
    }
}
