//
//  MainWindowView.swift
//  Treemux

import SwiftUI

/// Main window view with a NavigationSplitView containing a sidebar and detail pane.
struct MainWindowView: View {
    @Environment(WorkspaceStore.self) private var store
    @Environment(LanguageManager.self) private var languageManager
    @State private var columnVisibility: NavigationSplitViewVisibility = .all
    /// Presented by the empty state's hero button. The sidebar's bottom bar
    /// owns its own presentation of the same sheet.
    @State private var showOpenProjectSheet = false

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
                    TreemuxEmptyState(
                        title: "No Project Selected",
                        systemImage: "folder",
                        description: "Select or open a project to get started",
                        action: (title: "Open Project…", handler: { showOpenProjectSheet = true })
                    )
                    .sheet(isPresented: $showOpenProjectSheet) {
                        OpenProjectSheet()
                            .environment(\.locale, languageManager.locale)
                    }
                }
            }
        }
        .navigationSplitViewStyle(.prominentDetail)
        .treemuxWindowToolbar()
        .overlay {
            TreemuxToastOverlay()
        }
        .overlay(alignment: .topTrailing) {
            AgentNotificationBannerOverlay()
        }
        .sheet(isPresented: $store.showSettings) {
            SettingsSheet()
                .environment(\.locale, languageManager.locale)
        }
    }
}
