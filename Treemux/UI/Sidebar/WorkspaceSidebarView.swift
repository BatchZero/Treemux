//
//  WorkspaceSidebarView.swift
//  Treemux

import SwiftUI

/// Sidebar view displaying the list of workspaces with an "Open Project" button.
/// Uses an AppKit NSOutlineView (via WorkspaceOutlineSidebar) for rendering.
struct WorkspaceSidebarView: View {
    @Environment(WorkspaceStore.self) private var store
    @Environment(ThemeManager.self) private var theme
    @Environment(LanguageManager.self) private var languageManager
    @Environment(WindowManager.self) private var windowManager
    @Environment(\.windowCommandContext) private var commandContext

    // Rename dialog state
    @State private var renamingWorkspaceID: UUID?
    @State private var renameText: String = ""

    // Delete confirmation state
    @State private var deletingWorkspaceID: UUID?

    // Open project sheet state
    @State private var showOpenProjectSheet = false

    var body: some View {
        @Bindable var store = store
        VStack(spacing: 0) {
            SidebarTopChromeBar()

            WorkspaceOutlineSidebar(
                store: store,
                theme: theme,
                onRequestRename: { id, name in
                    renameText = name
                    renamingWorkspaceID = id
                },
                onRequestDelete: { id in
                    deletingWorkspaceID = id
                },
                onDetachNode: { [weak windowManager] ref in
                    // Tear off: hand the ref to the WindowManager, which creates
                    // the detached child window and records the node as detached
                    // so the sidebar filters it out. Weak capture keeps the
                    // coordinator closure from retaining the manager.
                    windowManager?.detach(ref)
                }
            )

            // Isolated bottom bar so hover state changes never re-run
            // `WorkspaceOutlineSidebar.updateNSView` across all sidebar rows.
            SidebarBottomActionBar(
                onOpenProject: { showOpenProjectSheet = true },
                onCommandPalette: { commandContext?.perform(.commandPalette) }
            )
        }
        .background(theme.sidebarBackground)
        // Rename alert
        .alert("Rename Project", isPresented: Binding(
            get: { renamingWorkspaceID != nil },
            set: { if !$0 { renamingWorkspaceID = nil } }
        )) {
            TextField("Project Name", text: $renameText)
            Button("Cancel", role: .cancel) {
                renamingWorkspaceID = nil
            }
            Button("Rename") {
                if let id = renamingWorkspaceID {
                    store.renameWorkspace(id, to: renameText)
                }
                renamingWorkspaceID = nil
            }
        }
        // Delete confirmation alert
        .alert("Delete Project?", isPresented: Binding(
            get: { deletingWorkspaceID != nil },
            set: { if !$0 { deletingWorkspaceID = nil } }
        )) {
            Button("Cancel", role: .cancel) {
                deletingWorkspaceID = nil
            }
            Button("Delete", role: .destructive) {
                if let id = deletingWorkspaceID {
                    store.removeWorkspace(id)
                }
                deletingWorkspaceID = nil
            }
        } message: {
            Text("This will remove the project from the sidebar. Files on disk will not be affected.")
        }
        .sheet(isPresented: $showOpenProjectSheet) {
            OpenProjectSheet()
                .environment(\.locale, languageManager.locale)
        }
        .sheet(item: $store.sidebarIconCustomizationRequest) { request in
            SidebarIconCustomizationSheet(request: request)
                .environment(store)
                .environment(theme)
                .environment(\.locale, languageManager.locale)
        }
    }
}

/// Bottom action bar isolated from `WorkspaceSidebarView` so button hover
/// updates never trigger `WorkspaceOutlineSidebar.updateNSView`.
private struct SidebarBottomActionBar: View {
    @Environment(WorkspaceStore.self) private var store
    @Environment(ThemeManager.self) private var theme
    let onOpenProject: () -> Void
    let onCommandPalette: () -> Void

    @State private var isOpenProjectHovered = false
    @State private var isCommandPaletteHovered = false

    var body: some View {
        VStack(spacing: 0) {
            theme.hairlineColor.frame(height: 1)
            HStack(spacing: Spacing.p8) {
                Button(action: onOpenProject) {
                    HStack(spacing: Spacing.p8) {
                        Image(systemName: "plus")
                            .font(DesignFonts.glyph(12, weight: .semibold))
                            .foregroundStyle(isOpenProjectHovered ? theme.accentColor : theme.textSecondary)
                        Text("Open Project…")
                            .font(DesignFonts.callout.weight(.medium))
                            .foregroundStyle(isOpenProjectHovered ? theme.textPrimary : theme.textSecondary)
                            .lineLimit(1)
                        Spacer(minLength: Spacing.p4)
                        if let shortcut = TreemuxKeyboardShortcuts.effectiveShortcut(for: .openProject, in: store.settings) {
                            TreemuxKeyCap(label: shortcut.displayString)
                        }
                    }
                    .padding(.horizontal, Spacing.p8)
                    .frame(maxWidth: .infinity)
                    .frame(height: 30)
                    .background {
                        RoundedRectangle(cornerRadius: Radius.md, style: .continuous)
                            .fill(isOpenProjectHovered ? theme.raisedColor : theme.controlColor)
                            .overlay {
                                if isOpenProjectHovered {
                                    TopSpecularHighlight(
                                        cornerRadius: Radius.md,
                                        highlightColor: theme.innerHighlightColor
                                    )
                                }
                            }
                            .overlay(
                                RoundedRectangle(cornerRadius: Radius.md, style: .continuous)
                                    .strokeBorder(
                                        isOpenProjectHovered ? theme.borderStrongColor : theme.hairlineColor,
                                        lineWidth: 1
                                    )
                            )
                    }
                    .contentShape(RoundedRectangle(cornerRadius: Radius.md, style: .continuous))
                }
                .buttonStyle(.plain)
                .onHover { isOpenProjectHovered = $0 }
                .animation(Motion.hoverAnimation(isOpenProjectHovered), value: isOpenProjectHovered)

                Button(action: onCommandPalette) {
                    Image(systemName: "command")
                        .font(DesignFonts.glyph(12, weight: .medium))
                        .foregroundStyle(isCommandPaletteHovered ? theme.accentColor : theme.textSecondary)
                        .frame(width: 30, height: 30)
                        .background {
                            RoundedRectangle(cornerRadius: Radius.md, style: .continuous)
                                .fill(isCommandPaletteHovered ? theme.raisedColor : theme.controlColor)
                                .overlay {
                                    if isCommandPaletteHovered {
                                        TopSpecularHighlight(
                                            cornerRadius: Radius.md,
                                            highlightColor: theme.innerHighlightColor
                                        )
                                    }
                                }
                                .overlay(
                                    RoundedRectangle(cornerRadius: Radius.md, style: .continuous)
                                        .strokeBorder(
                                            isCommandPaletteHovered ? theme.borderStrongColor : theme.hairlineColor,
                                            lineWidth: 1
                                        )
                                )
                        }
                        .contentShape(RoundedRectangle(cornerRadius: Radius.md, style: .continuous))
                }
                .buttonStyle(.plain)
                .onHover { isCommandPaletteHovered = $0 }
                .animation(Motion.hoverAnimation(isCommandPaletteHovered), value: isCommandPaletteHovered)
                .accessibilityLabel(Text("Command Palette"))
                .help(
                    TreemuxKeyboardShortcuts.helpText(
                        title: String(localized: "Command Palette", bundle: L10n.bundle),
                        action: .commandPalette,
                        in: store.settings
                    )
                )
            }
            .padding(.horizontal, Spacing.p8)
            .padding(.vertical, Spacing.p8)
        }
    }
}
