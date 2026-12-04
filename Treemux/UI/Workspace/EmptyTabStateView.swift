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
    @Environment(WorkspaceStore.self) private var store: WorkspaceStore?
    let onCreateTab: () -> Void

    private var newTabShortcut: StoredShortcut? {
        TreemuxKeyboardShortcuts.effectiveShortcut(for: .newTab, in: store?.settings ?? AppSettings())
    }

    var body: some View {
        TreemuxEmptyState(
            title: "No open terminals",
            systemImage: "terminal",
            action: (title: "New Terminal", handler: onCreateTab)
        ) {
            if let shortcut = newTabShortcut {
                HStack(spacing: Spacing.p4) {
                    ShortcutKeyCaps(shortcut: shortcut, theme: theme)
                    Text("New Terminal")
                        .font(DesignFonts.dataCaption)
                        .foregroundStyle(theme.textSecondary)
                }
                .accessibilityElement(children: .combine)
            }
        }
    }
}
