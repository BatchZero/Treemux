//
//  TreemuxSplitWindowScaffold.swift
//  Treemux
//

import SwiftUI

/// Shared split-window chrome scaffold used by the main window and detached
/// workspace / remote-group child windows.
///
/// Centralizes the `NavigationSplitView` column sizing, `detailMinX` clamped
/// geometry sync (preventing 60–120 Hz full-window body re-evaluations while
/// resizing an open sidebar), native toolbar setup, and top-leading / toast /
/// notification-banner overlays.
struct TreemuxSplitWindowScaffold<Sidebar: View, Detail: View>: View {
    @Environment(\.windowCommandContext) private var commandContext
    @State private var columnVisibility: NavigationSplitViewVisibility = .all
    @State private var detailMinX: CGFloat = 240

    @ViewBuilder let sidebar: () -> Sidebar
    @ViewBuilder let detail: () -> Detail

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
        NavigationSplitView(columnVisibility: $columnVisibility) {
            sidebar()
                .ignoresSafeArea(.container, edges: .top)
                .environment(\.sidebarCollapsedProgress, collapsedProgress)
                .navigationSplitViewColumnWidth(min: 208, ideal: 240, max: 400)
        } detail: {
            detail()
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
    }
}
