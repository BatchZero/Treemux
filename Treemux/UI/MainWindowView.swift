//
//  MainWindowView.swift
//  Treemux

import AppKit
import SwiftUI

/// Main window view with a NavigationSplitView containing a sidebar and detail pane.
struct MainWindowView: View {
    @Environment(ThemeManager.self) private var theme
    @Environment(WorkspaceStore.self) private var store
    @Environment(LanguageManager.self) private var languageManager
    @State private var columnVisibility: NavigationSplitViewVisibility = .all

    var body: some View {
        @Bindable var store = store
        NavigationSplitView(columnVisibility: $columnVisibility) {
            WorkspaceSidebarView()
                .navigationSplitViewColumnWidth(min: 208, ideal: 240, max: 400)
        } detail: {
            VStack(spacing: 0) {
                if store.selectedWorkspace != nil {
                    WorkspaceDetailView()
                } else {
                    ContentUnavailableView {
                        Label(
                            "No Project Selected",
                            systemImage: "folder"
                        )
                    } description: {
                        Text("Select or open a project to get started")
                    }
                    .foregroundStyle(theme.textSecondary)
                }
            }
        }
        .navigationSplitViewStyle(.prominentDetail)
        .toolbar(removing: .sidebarToggle)
        .toolbar {
            // Group 1 — navigation: the custom sidebar toggle (system button
            // removed above so the collapse action can call
            // NSSplitViewController.toggleSidebar directly).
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
                .help("Toggle Sidebar")
            }

            // Group 2 — primary actions. Native toolbar buttons: let the
            // Tahoe glass capsule own sizing and tint; no custom style, no
            // explicit font, no foreground tint (the system dims inactive
            // items itself).
            ToolbarItemGroup(placement: .primaryAction) {
                Button {
                    if let sc = store.activeSessionController,
                       let focused = sc.focusedPaneID {
                        sc.splitPane(focused, axis: .vertical)
                    }
                } label: {
                    Image(systemName: "rectangle.split.1x2")
                }
                .help("Split Down (⌘D)")

                Button {
                    if let sc = store.activeSessionController,
                       let focused = sc.focusedPaneID {
                        sc.splitPane(focused, axis: .horizontal)
                    }
                } label: {
                    Image(systemName: "rectangle.split.2x1")
                }
                .help("Split Right (⌘⇧D)")

                Button {
                    store.selectedWorkspace?.createTab()
                } label: {
                    Image(systemName: "plus.rectangle")
                }
                .help("New Terminal (⌘T)")
            }

            // Group 3 — status / settings.
            ToolbarItemGroup(placement: .secondaryAction) {
                AgentActivityToolbarButton()

                Button {
                    store.showSettings = true
                } label: {
                    Image(systemName: "gearshape")
                }
                .help("Settings (⌘,)")
            }

            // macOS 26 renders each group as its own glass capsule when a
            // spacer separates them; the API does not typecheck on 15.
            if #available(macOS 26, *) {
                ToolbarSpacer(.fixed, placement: .primaryAction)
            }
        }
        .sheet(isPresented: $store.showSettings) {
            SettingsSheet()
                .environment(\.locale, languageManager.locale)
        }
    }
}
