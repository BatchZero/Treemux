//
//  WindowToolbar.swift
//  Treemux
//

import AppKit
import SwiftUI

/// Shared window toolbar: custom sidebar toggle, the split / new-terminal
/// group, agent activity bell and the settings gear. Applied to the main
/// window and every detached window so the chrome is identical.
///
/// Actions go through `WindowCommandContext` so they act on the window that
/// owns the toolbar (the main window follows the store selection, detached
/// windows keep their own). They reuse the menu paths (`perform(_:)`), so the
/// toolbar buttons are guaranteed to do exactly what ⌘D / ⇧⌘D / ⌘T do.
struct TreemuxWindowToolbar: ViewModifier {
    @Environment(WorkspaceStore.self) private var store
    @Environment(\.windowCommandContext) private var commandContext

    private func tooltip(_ title: String, for action: ShortcutAction) -> String {
        TreemuxKeyboardShortcuts.helpText(title: title, action: action, in: store.settings)
    }

    /// The workspace this window acts on; `nil` when the window has nothing
    /// to split or create tabs in.
    private var workspaceExists: Bool {
        commandContext?.workspace != nil
    }

    func body(content: Content) -> some View {
        content
            // Drop the system sidebar button so the collapse action can call
            // NSSplitViewController.toggleSidebar directly (AGENTS.md).
            .toolbar(removing: .sidebarToggle)
            .toolbar { toolbarContent }
    }

    @ToolbarContentBuilder
    private var toolbarContent: some ToolbarContent {
        // Group 1 — navigation: the custom sidebar toggle.
        ToolbarItem(placement: .navigation) {
            Button {
                NSApp.keyWindow?.firstResponder?.tryToPerform(
                    #selector(NSSplitViewController.toggleSidebar(_:)),
                    with: nil
                )
            } label: {
                Image(systemName: "sidebar.leading")
            }
            .accessibilityLabel("Toggle Sidebar")
            .help(tooltip(String(localized: "Toggle Sidebar", bundle: L10n.bundle), for: .toggleSidebar))
        }

        // Group 2 — primary actions. Native toolbar buttons: let the Tahoe
        // glass capsule own sizing and tint; no custom style, no explicit
        // font, no foreground tint (the system dims inactive items itself).
        // `ToolbarItemGroup` takes a ViewBuilder, so the disabled flag goes on
        // a wrapping `Group` (ToolbarContent has no `disabled`). Disabled when
        // this window has no workspace; "+" is only built when one is
        // reachable.
        ToolbarItemGroup(placement: .primaryAction) {
            Group {
                Button {
                    commandContext?.perform(.splitVertical)
                } label: {
                    Image(systemName: "rectangle.split.2x1")
                }
                .help(tooltip(String(localized: "Split Right", bundle: L10n.bundle), for: .splitVertical))
                .accessibilityLabel("Split Right")

                Button {
                    commandContext?.perform(.splitHorizontal)
                } label: {
                    Image(systemName: "rectangle.split.1x2")
                }
                .help(tooltip(String(localized: "Split Down", bundle: L10n.bundle), for: .splitHorizontal))
                .accessibilityLabel("Split Down")

                if workspaceExists {
                    Button {
                        commandContext?.perform(.newTab)
                    } label: {
                        Image(systemName: "plus.rectangle")
                    }
                    .help(tooltip(String(localized: "New Terminal", bundle: L10n.bundle), for: .newTab))
                    .accessibilityLabel("New Terminal")
                }
            }
            .disabled(!workspaceExists)
        }

        // macOS 26 renders each group as its own glass capsule when a spacer
        // separates them; the API does not typecheck on 15. Status / settings
        // stay in the trailing area (`.secondaryAction` lands mid-titlebar on
        // macOS 26) so the toolbar reads as one row: [split split +] | [bell gear].
        if #available(macOS 26, *) {
            ToolbarSpacer(.fixed, placement: .primaryAction)
        }

        // Group 3 — status / settings, trailing after the primary group.
        ToolbarItemGroup(placement: .primaryAction) {
            AgentActivityToolbarButton()

            Button {
                store.showSettings = true
            } label: {
                Image(systemName: "gearshape")
            }
            .help(tooltip(String(localized: "Settings", bundle: L10n.bundle), for: .openSettings))
            .accessibilityLabel("Settings")
        }
    }
}

extension View {
    /// Applies the shared Treemux window toolbar (see `TreemuxWindowToolbar`).
    func treemuxWindowToolbar() -> some View {
        modifier(TreemuxWindowToolbar())
    }
}
