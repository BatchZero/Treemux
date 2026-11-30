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
                .navigationSplitViewColumnWidth(min: 180, ideal: 276, max: 400)
        } detail: {
            VStack(spacing: 0) {
                BackgroundSessionsBanner()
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
                }
            }
        }
        .navigationSplitViewStyle(.prominentDetail)
        .toolbar(removing: .sidebarToggle)
        .toolbar {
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

            ToolbarItemGroup(placement: .primaryAction) {
                // Native (default) toolbar buttons: let the Tahoe glass capsule own
                // sizing and vertical centering via the symbol's alignment rect.
                // A custom ButtonStyle (font + manual padding + frame) places the
                // glyph by its text layout box, which carries descender space and
                // pushes the icon visually upward — so we drop it here and only
                // tint via foregroundStyle.
                Button {
                    if let sc = store.activeSessionController,
                       let focused = sc.focusedPaneID {
                        sc.splitPane(focused, axis: .vertical)
                    }
                } label: {
                    Image(systemName: "rectangle.split.1x2")
                        .foregroundStyle(theme.textSecondary)
                }
                .help("Split Down (⌘D)")

                Button {
                    if let sc = store.activeSessionController,
                       let focused = sc.focusedPaneID {
                        sc.splitPane(focused, axis: .horizontal)
                    }
                } label: {
                    Image(systemName: "rectangle.split.2x1")
                        .foregroundStyle(theme.textSecondary)
                }
                .help("Split Right (⌘⇧D)")

                Button {
                    store.selectedWorkspace?.createTab()
                } label: {
                    Image(systemName: "plus.rectangle")
                        .foregroundStyle(theme.textSecondary)
                }
                .help("New Terminal (⌘T)")

                AgentActivityToolbarButton()

                Button {
                    store.showSettings = true
                } label: {
                    Image(systemName: "gearshape")
                        .foregroundStyle(store.showSettings ? theme.accentColor : theme.textSecondary)
                }
                .help("Settings (⌘,)")
            }
        }
        .sheet(isPresented: $store.showSettings) {
            SettingsSheet()
                .environment(\.locale, languageManager.locale)
        }
    }
}
