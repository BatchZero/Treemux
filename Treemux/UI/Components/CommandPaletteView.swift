//
//  CommandPaletteView.swift
//  Treemux
//

import SwiftUI

// MARK: - Command Definition

/// A single command that can be executed from the command palette.
struct PaletteCommand: Identifiable {
    let id = UUID()
    let title: String
    let subtitle: String?
    let icon: String
    let shortcut: String?
    let action: () -> Void
}

// MARK: - Command Palette View

/// Fuzzy-search overlay for executing commands. Activated by ⌘⇧P.
struct CommandPaletteView: View {
    @Environment(WorkspaceStore.self) private var store
    @Environment(ThemeManager.self) private var theme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let commandContext: WindowCommandContext
    @Binding var isPresented: Bool
    @State private var query: String = ""
    @State private var selectedIndex: Int = 0
    @FocusState private var isSearchFocused: Bool

    var body: some View {
        ZStack {
            // Scrim (spec §5.8): lighter than the old 0.35 so the terminal
            // stays readable behind the opaque palette card. It is its own
            // insertion so the full-window mask only ever fades — a scale on
            // this layer would leave a strip of unmasked content at the bottom.
            if isPresented {
                theme.scrimColor
                    .ignoresSafeArea()
                    .onTapGesture { isPresented = false }
                    .transition(.opacity)
            }

            if isPresented {
                paletteCard
                    .padding(.top, Spacing.p64)
                    .frame(maxHeight: .infinity, alignment: .top)
                    // Large surface: fade + a 2% scale from the top edge; Reduce
                    // Motion keeps the fade only. Dismissal is faster (the
                    // curve lives in WindowCommandHost).
                    .transition(.opacity.combined(with: reduceMotion
                        ? .opacity
                        : .scale(scale: 0.98, anchor: .top)))
                    .onAppear {
                        // The view is now hosted for the window's lifetime, so
                        // each presentation starts from an empty query.
                        query = ""
                        isSearchFocused = true
                        selectedIndex = 0
                    }
            }
        }
        .onKeyPress(.upArrow) {
            if selectedIndex > 0 { selectedIndex -= 1 }
            return .handled
        }
        .onKeyPress(.downArrow) {
            let count = filteredCommands.count
            if selectedIndex < count - 1 { selectedIndex += 1 }
            return .handled
        }
        .onKeyPress(.escape) {
            isPresented = false
            return .handled
        }
        .onChange(of: query) { _, _ in
            selectedIndex = 0
        }
    }

    // MARK: - Card

    private var paletteCard: some View {
        VStack(spacing: 0) {
            // Search field: 48pt tall, 15pt SF, inset 12 / 20 / 12. The 20pt
            // horizontal inset matches the rows (8pt list inset + 12pt row
            // padding) so the field text and the row titles share a column.
            HStack(spacing: Spacing.p8) {
                Image(systemName: "command")
                    .font(DesignFonts.glyph(16))
                    .foregroundStyle(theme.textMuted)
                    .frame(width: 20, height: 20)
                TextField(
                    "Search commands…",
                    text: $query
                )
                .textFieldStyle(.plain)
                .font(DesignFonts.searchField)
                .focused($isSearchFocused)
                .onSubmit { executeSelected() }
            }
            .padding(.horizontal, Spacing.p20)
            .padding(.vertical, Spacing.p12)
            .frame(minHeight: 48)
            .hairline(.bottom)

            // Results list
            ScrollView {
                LazyVStack(spacing: Spacing.p2) {
                    let filtered = filteredCommands
                    if filtered.isEmpty {
                        Text("No matching commands")
                            .font(DesignFonts.callout)
                            .foregroundStyle(theme.textMuted)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(Spacing.p16)
                    } else {
                        ForEach(Array(filtered.enumerated()), id: \.element.id) { index, command in
                            CommandRow(
                                command: command,
                                isSelected: index == selectedIndex,
                                theme: theme
                            )
                            .onTapGesture {
                                selectedIndex = index
                                executeSelected()
                            }
                        }
                    }
                }
                .padding(Spacing.p8)
            }

            // Raycast-inspired compact keyboard hint footer.
            HStack(spacing: Spacing.p12) {
                HStack(spacing: Spacing.p4) {
                    TreemuxKeyCap(label: "↑↓")
                    Text("Navigate")
                        .font(DesignFonts.caption)
                        .foregroundStyle(theme.textSecondary)
                }
                HStack(spacing: Spacing.p4) {
                    TreemuxKeyCap(label: "↵")
                    Text("Run")
                        .font(DesignFonts.caption)
                        .foregroundStyle(theme.textSecondary)
                }
                Spacer()
                HStack(spacing: Spacing.p4) {
                    TreemuxKeyCap(label: "esc")
                    Text("Close")
                        .font(DesignFonts.caption)
                        .foregroundStyle(theme.textSecondary)
                }
            }
            .padding(.horizontal, Spacing.p16)
            .frame(height: 32)
            .background(theme.paneBackground)
            .hairline(.top)
        }
        .frame(maxHeight: 452)
        .background(theme.elevatedColor)
        .clipShape(RoundedRectangle(cornerRadius: Radius.xl, style: .continuous))
        .overlay(
            TopSpecularHighlight(
                cornerRadius: Radius.xl,
                highlightColor: theme.innerHighlightColor
            )
        )
        .overlay(
            RoundedRectangle(cornerRadius: Radius.xl, style: .continuous)
                .strokeBorder(theme.borderStrongColor, lineWidth: 1)
        )
        .shadow(
            color: Shadow.popover.resolvedColor(isDark: theme.isDarkAppearance),
            radius: Shadow.popover.radius,
            y: Shadow.popover.y
        )
        .frame(width: 560)
    }

    // MARK: - Commands

    private var allCommands: [PaletteCommand] {
        [
            PaletteCommand(
                title: "New Tab",
                subtitle: nil, icon: "plus.rectangle",
                shortcut: "⌘T",
                action: { commandContext.perform(.newTab) }
            ),
            PaletteCommand(
                title: "New File Browser Tab",
                subtitle: "Open the active worktree as a file browser",
                icon: "folder.badge.plus",
                shortcut: "⌘⇧T",
                action: { commandContext.perform(.newFileBrowserTab) }
            ),
            PaletteCommand(
                title: "Close Tab",
                subtitle: nil, icon: "xmark.rectangle",
                shortcut: "⌘⇧W",
                action: { commandContext.perform(.closeTab) }
            ),
            PaletteCommand(
                title: "Next Tab",
                subtitle: nil, icon: "arrow.right.square",
                shortcut: "⌘⇧]",
                action: { commandContext.perform(.nextTab) }
            ),
            PaletteCommand(
                title: "Previous Tab",
                subtitle: nil, icon: "arrow.left.square",
                shortcut: "⌘⇧[",
                action: { commandContext.perform(.previousTab) }
            ),
            PaletteCommand(
                title: "Split Best Fit",
                subtitle: "Automatically split along the longer edge",
                icon: "rectangle.split.2x2",
                shortcut: "⌥⌘D",
                action: { commandContext.perform(.splitBestFit) }
            ),
            PaletteCommand(
                title: "Split Down",
                subtitle: nil, icon: "rectangle.split.1x2",
                shortcut: "⌘D",
                action: { commandContext.perform(.splitHorizontal) }
            ),
            PaletteCommand(
                title: "Split Right",
                subtitle: nil, icon: "rectangle.split.2x1",
                shortcut: "⌘⇧D",
                action: { commandContext.perform(.splitVertical) }
            ),
            PaletteCommand(
                title: "Split Left",
                subtitle: nil, icon: "rectangle.lefthalf.inset.filled",
                shortcut: nil,
                action: { commandContext.perform(.splitLeft) }
            ),
            PaletteCommand(
                title: "Split Up",
                subtitle: nil, icon: "rectangle.tophalf.inset.filled",
                shortcut: nil,
                action: { commandContext.perform(.splitUp) }
            ),
            PaletteCommand(
                title: "Balance Splits",
                subtitle: "Evenly distribute all panes in the current tab",
                icon: "equal.square",
                shortcut: nil,
                action: { commandContext.perform(.balanceSplits) }
            ),
            PaletteCommand(
                title: "Move Pane to New Tab",
                subtitle: "Detach the focused pane into its own tab",
                icon: "arrow.up.right.square",
                shortcut: nil,
                action: { commandContext.perform(.movePaneToNewTab) }
            ),
            PaletteCommand(
                title: "Close Other Panes",
                subtitle: "Keep only the focused pane in this tab",
                icon: "rectangle.inset.filled",
                shortcut: nil,
                action: { commandContext.perform(.closeOtherPanes) }
            ),
            PaletteCommand(
                title: "Close Pane",
                subtitle: nil, icon: "xmark.square",
                shortcut: "⌘W",
                action: { commandContext.perform(.closePane) }
            ),
            PaletteCommand(
                title: "Reopen Closed Pane",
                subtitle: "Undo the last close within a minute",
                icon: "arrow.uturn.backward.square",
                shortcut: "⌥⌘T",
                action: { commandContext.perform(.reopenClosedPane) }
            ),
            PaletteCommand(
                title: "Toggle Sidebar",
                subtitle: nil, icon: "sidebar.leading",
                shortcut: "⌘B",
                action: {
                    NSApp.keyWindow?.firstResponder?.tryToPerform(
                        #selector(NSSplitViewController.toggleSidebar(_:)),
                        with: nil
                    )
                }
            ),
            PaletteCommand(
                title: "Switch Appearance",
                subtitle: "Toggle between light and dark mode",
                icon: "circle.lefthalf.filled",
                shortcut: nil,
                action: {
                    let next: AppearanceMode = theme.isDarkAppearance ? .light : .dark
                    theme.setAppearance(next)
                    var updated = store.settings
                    updated.appearance = next
                    store.updateSettings(updated)
                }
            ),
            PaletteCommand(
                title: "Settings…",
                subtitle: nil,
                icon: "gear",
                shortcut: "⌘,",
                action: {
                    store.showSettings = true
                }
            ),
        ]
    }

    private var filteredCommands: [PaletteCommand] {
        guard !query.isEmpty else { return allCommands }
        let lower = query.lowercased()
        return allCommands.filter { cmd in
            cmd.title.lowercased().contains(lower) ||
            (cmd.subtitle?.lowercased().contains(lower) ?? false)
        }
    }

    private func executeSelected() {
        let filtered = filteredCommands
        guard selectedIndex < filtered.count else { return }
        filtered[selectedIndex].action()
        isPresented = false
    }
}

// MARK: - Command Row

/// One palette row (spec §4.1 / §5.8): 36pt single-line / 40pt two-line,
/// r8 selection fill inset 12 horizontally, 16pt glyph in a 20pt tile,
/// 13pt title + 11pt subtitle, kbd caps on the trailing edge.
private struct CommandRow: View {
    let command: PaletteCommand
    let isSelected: Bool
    let theme: ThemeManager

    var body: some View {
        HStack(spacing: Spacing.p8) {
            Image(systemName: command.icon)
                .font(DesignFonts.glyph(16))
                .foregroundStyle(isSelected ? theme.accentColor : theme.textSecondary)
                .frame(width: 20, height: 20)

            VStack(alignment: .leading, spacing: Spacing.p2) {
                Text(LocalizedStringKey(command.title))
                    .font(DesignFonts.body)
                    .foregroundStyle(theme.textPrimary)
                if let subtitle = command.subtitle {
                    Text(LocalizedStringKey(subtitle))
                        .font(DesignFonts.caption)
                        .foregroundStyle(theme.textSecondary)
                }
            }

            Spacer()

            if let shortcut = command.shortcut {
                ShortcutKeyCaps(shortcut: shortcut, theme: theme)
            }
        }
        .padding(.horizontal, Spacing.p12)
        .padding(.vertical, Spacing.p4)
        .frame(minHeight: command.subtitle == nil ? 36 : 40)
        .background(
            // Selected row: `accentContainer` fill (spec §2.8); the icon above
            // switches to `accent`. No hover-to-select: the row under an idle
            // cursor would steal the keyboard selection whenever the query
            // re-lays the list out.
            RoundedRectangle(cornerRadius: Radius.md, style: .continuous)
                .fill(isSelected ? theme.accentContainerColor : Color.clear)
        )
        .contentShape(Rectangle())
    }
}

// MARK: - Shortcut Key Caps

/// kbd badge (spec §5.4): one cap per key, 16pt tall, r4, `control` fill with
/// a 0.5pt `hairline` stroke, 10pt mono `textSecondary` glyph. Shared by the
/// command palette rows and the empty-state keyboard hint.
struct ShortcutKeyCaps: View {
    let shortcut: String
    let theme: ThemeManager

    var body: some View {
        HStack(spacing: Spacing.p2) {
            ForEach(Array(shortcut.enumerated()), id: \.offset) { _, key in
                Text(String(key))
                    .font(DesignFonts.dataMicro)
                    .foregroundStyle(theme.textSecondary)
                    .padding(.horizontal, Spacing.p4)
                    .frame(minWidth: 16, minHeight: 16)
                    .background(
                        RoundedRectangle(cornerRadius: Radius.xs, style: .continuous)
                            .fill(theme.controlColor)
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: Radius.xs, style: .continuous)
                            .strokeBorder(theme.hairlineColor, lineWidth: 0.75)
                    )
            }
        }
    }
}
