//
//  MainWindowView.swift
//  Treemux

import SwiftUI

/// Main window view with a NavigationSplitView containing a sidebar and detail pane.
struct MainWindowView: View {
    @Environment(WorkspaceStore.self) private var store
    @Environment(LanguageManager.self) private var languageManager
    @Environment(\.windowCommandContext) private var commandContext
    @State private var columnVisibility: NavigationSplitViewVisibility = .all
    /// Live leading x-coordinate of the detail column inside the window,
    /// keeping the tab track and fixed top-leading chrome smoothly frame-synced.
    @State private var detailMinX: CGFloat = 240
    /// Presented by the empty state's hero button. The sidebar's bottom bar
    /// owns its own presentation of the same sheet.
    @State private var showOpenProjectSheet = false

    private var leadingInset: CGFloat {
        commandContext?.resolvedLeadingInset ?? WindowChromeMetrics.trafficLightLeadingInset
    }

    private var collapsedProgress: CGFloat {
        WindowChromeLayoutMath.collapsedAccessoryProgress(
            detailMinX: detailMinX,
            leadingInset: leadingInset,
            isSidebarCollapsed: columnVisibility == .detailOnly
        )
    }

    private var detailTopBarLeadingInset: CGFloat {
        WindowChromeLayoutMath.detailTopBarLeadingInset(
            detailMinX: detailMinX,
            leadingInset: leadingInset
        )
    }

    var body: some View {
        @Bindable var store = store
        NavigationSplitView(columnVisibility: $columnVisibility) {
            WorkspaceSidebarView()
                .ignoresSafeArea(.container, edges: .top)
                .environment(\.sidebarCollapsedProgress, collapsedProgress)
                .navigationSplitViewColumnWidth(min: 208, ideal: 240, max: 400)
        } detail: {
            VStack(spacing: 0) {
                if store.selectedWorkspace != nil {
                    WorkspaceDetailView()
                } else {
                    DetailEmptyTopChromeBar()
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
            .ignoresSafeArea(.container, edges: .top)
            .onGeometryChange(for: CGFloat.self) { proxy in
                let rawMinX = proxy.frame(in: .named(WindowChromeSpace.name)).minX
                // Both `collapsedProgress` and `detailTopBarLeadingInset` clamp
                // identically once `detailMinX >= trailingX`, so capping here avoids
                // 60–120 Hz full-window body re-evaluations while resizing the open sidebar.
                let clampX = WindowChromeLayoutMath.collapsedChromeTrailingX(leadingInset: leadingInset)
                return min(rawMinX, clampX)
            } action: { _, minX in
                if detailMinX != minX {
                    detailMinX = minX
                }
            }
            .environment(\.isSidebarCollapsed, columnVisibility == .detailOnly)
            .environment(\.detailTopBarLeadingInset, detailTopBarLeadingInset)
        }
        .coordinateSpace(name: WindowChromeSpace.name)
        .navigationSplitViewStyle(.prominentDetail)
        .treemuxWindowToolbar()
        .overlay(alignment: .topLeading) {
            WindowTopLeadingChromeOverlay(collapsedProgress: collapsedProgress)
                .ignoresSafeArea(.container, edges: .top)
        }
        .overlay {
            TreemuxToastOverlay()
        }
        .overlay(alignment: .topTrailing) {
            AgentNotificationBannerOverlay()
                .ignoresSafeArea(.container, edges: .top)
        }
        .sheet(isPresented: $store.showSettings) {
            SettingsSheet()
                .environment(\.locale, languageManager.locale)
        }
    }
}
