//
//  WindowToolbar.swift
//  Treemux
//

import AppKit
import SwiftUI

/// Shared coordinate space spanning one window's `NavigationSplitView` so the
/// fixed top-leading chrome overlay and the detail tab bar stay frame-synced
/// during AppKit's sidebar collapse/expand animation.
enum WindowChromeSpace {
    static let name = "TreemuxWindowChromeSpace"
}

/// Shared layout metrics for Treemux's toolbarless full-size window chrome.
///
/// Vertical geometry (windowed mode):
/// - Top outer margin: `Spacing.p8` (8pt) — matches bottom & side stage insets.
/// - Top chrome icon height: `24pt` (y = 8...32pt, center y = 20pt, matching traffic lights).
/// - Integrated tab height: `27pt` (y = 8...35pt) => exact `8pt` gap to the `y = 43pt` stage top.
/// - Sidebar top bar = 34pt (+ AppKit outline's 9pt top inset => first card top at y = 43pt).
/// - Detail top bar = 39pt (+ 4pt top stage padding => pane/file stage top at y = 43pt).
enum WindowChromeMetrics {
    /// Outer breathing inset at the top edge, matching the 8pt bottom/side stage margins.
    static let topOuterInset: CGFloat = Spacing.p8

    /// Shared height for top-bar chrome buttons.
    static let chromeControlHeight: CGFloat = 24

    /// Height for integrated titlebar tabs (`8pt top + 27pt tab + 8pt gap = 43pt stage top`).
    static let tabHeight: CGFloat = 27

    /// Target vertical center for traffic lights and sidebar controls (`8 + 24/2 = 20pt`).
    static let defaultTrafficLightCenterY: CGFloat = topOuterInset + chromeControlHeight / 2

    /// Detail top bar height (`39pt + 4pt stage top inset = 43pt`, leaving clean room for tab shadows).
    static let detailTopBarHeight: CGFloat = 39

    /// Sidebar top bar height (`34pt + 9pt NSOutlineView top inset = 43pt`).
    static let sidebarTopBarHeight: CGFloat = 34

    /// Legacy alias kept for banner offset and tests.
    static let topBarHeight: CGFloat = detailTopBarHeight

    /// Leading space reserved for macOS traffic lights when not in full screen.
    static let trafficLightLeadingInset: CGFloat = 76

    /// Width of the single fixed `sidebar.leading` toggle button.
    static let sidebarToggleButtonWidth: CGFloat = 24

    /// Width occupied by the collapsed-only accessory controls (`bell`, `⌘`, `•••`)
    /// plus inter-item spacing to the right of the sidebar toggle.
    static let collapsedAccessoryWidth: CGFloat = 4 + 24 + 2 + 24 + 2 + 24
}

/// Pure geometry math keeping the detail tab bar's leading inset and the
/// collapsed-sidebar controls frame-synchronized with AppKit's split animation.
enum WindowChromeLayoutMath {
    /// Window-x coordinate where the collapsed top-leading chrome group ends
    /// (traffic lights + fixed sidebar toggle + collapsed controls + breathing gap).
    static func collapsedChromeTrailingX(leadingInset: CGFloat) -> CGFloat {
        leadingInset
            + WindowChromeMetrics.sidebarToggleButtonWidth
            + WindowChromeMetrics.collapsedAccessoryWidth
            + Spacing.p8
    }

    /// Leading inset inside the detail top bar so the tab track stays flush
    /// (`Spacing.p8`) while the sidebar is open and smoothly parks beside the
    /// fixed top-leading controls as the detail column slides toward `x = 0`.
    static func detailTopBarLeadingInset(
        detailMinX: CGFloat,
        leadingInset: CGFloat
    ) -> CGFloat {
        let trailingX = collapsedChromeTrailingX(leadingInset: leadingInset)
        return max(Spacing.p8, trailingX - detailMinX)
    }

    /// Cross-fade progress (`0` = sidebar open, `1` = sidebar collapsed) driven
    /// directly by the detail column's live `minX` during the split animation.
    static func collapsedAccessoryProgress(
        detailMinX: CGFloat,
        leadingInset: CGFloat,
        isSidebarCollapsed: Bool
    ) -> CGFloat {
        let trailingX = collapsedChromeTrailingX(leadingInset: leadingInset)
        if detailMinX <= 1 {
            return 1
        }
        if !isSidebarCollapsed, detailMinX >= trailingX {
            return 0
        }
        let span: CGFloat = 72
        let raw = (trailingX - detailMinX) / span
        return min(max(raw, 0), 1)
    }
}

/// Removes the standard macOS window toolbar so content rises cleanly to the
/// top edge of the window (Rex-style layout). Applied to both main and detached
/// windows so every window shares identical chrome.
struct TreemuxWindowToolbar: ViewModifier {
    func body(content: Content) -> some View {
        content
            // Drop the system sidebar toggle so our inline button calls
            // NSSplitViewController.toggleSidebar(_:) directly (AGENTS.md).
            .toolbar(removing: .sidebarToggle)
            .toolbar(.hidden, for: .windowToolbar)
    }
}

extension View {
    /// Applies Treemux's toolbarless full-size window chrome.
    func treemuxWindowToolbar() -> some View {
        modifier(TreemuxWindowToolbar())
    }
}

/// Transparent AppKit backing view that makes empty top-chrome regions behave
/// like a native macOS titlebar: drag to move the window, double-click to zoom.
struct WindowDragRegion: NSViewRepresentable {
    func makeNSView(context: Context) -> WindowDragRegionNSView {
        WindowDragRegionNSView()
    }

    func updateNSView(_ nsView: WindowDragRegionNSView, context: Context) {}
}

final class WindowDragRegionNSView: NSView {
    override var mouseDownCanMoveWindow: Bool { true }

    override func mouseDown(with event: NSEvent) {
        if event.clickCount == 2 {
            window?.performZoom(nil)
            return
        }
        window?.performDrag(with: event)
    }
}

/// Shared action helpers used by inline top-chrome controls.
@MainActor
enum WindowChromeActions {
    static func toggleSidebar() {
        NSApp.keyWindow?.firstResponder?.tryToPerform(
            #selector(NSSplitViewController.toggleSidebar(_:)),
            with: nil
        )
    }
}

/// Window-anchored top-leading chrome overlay. Pins the single `sidebar.leading`
/// toggle directly beside the traffic lights so it never slides, jumps, or
/// double-renders when AppKit animates the sidebar open/closed. As the sidebar
/// collapses, the compact bell / `⌘` / `•••` controls cross-fade in smoothly.
struct WindowTopLeadingChromeOverlay: View {
    @Environment(\.windowCommandContext) private var commandContext
    let collapsedProgress: CGFloat

    private var leadingInset: CGFloat {
        commandContext?.resolvedLeadingInset ?? WindowChromeMetrics.trafficLightLeadingInset
    }

    private var topInset: CGFloat {
        WindowChromeMetrics.topOuterInset
    }

    var body: some View {
        HStack(spacing: Spacing.p4) {
            SidebarToggleChromeButton()

            HStack(spacing: Spacing.p2) {
                AgentActivityToolbarButton()
                CommandPaletteChromeButton()
                SidebarActionsMenuButton()
            }
            .opacity(collapsedProgress)
            .allowsHitTesting(collapsedProgress > 0.5)
            .animation(Motion.hover, value: collapsedProgress > 0.5)
        }
        .padding(.leading, leadingInset)
        .padding(.top, topInset)
        .frame(height: topInset + WindowChromeMetrics.chromeControlHeight, alignment: .top)
    }
}

/// Compact inline top bar inside the sidebar, aligned on the same horizontal
/// baseline as macOS traffic lights and the detail tab strip. Leaves space on
/// the leading side for the window-anchored `SidebarToggleChromeButton` so the
/// toggle stays motionless during sidebar collapse/expand transitions.
struct SidebarTopChromeBar: View {
    @Environment(ThemeManager.self) private var theme
    @Environment(\.windowCommandContext) private var commandContext
    @Environment(\.sidebarCollapsedProgress) private var collapsedProgress

    /// Optional subtitle shown in detached windows (e.g. workspace or server name).
    var title: String? = nil

    private var leadingReservation: CGFloat {
        let base = commandContext?.resolvedLeadingInset ?? WindowChromeMetrics.trafficLightLeadingInset
        return base + WindowChromeMetrics.sidebarToggleButtonWidth + Spacing.p8
    }

    private var barHeight: CGFloat {
        WindowChromeMetrics.sidebarTopBarHeight
    }

    var body: some View {
        let trailingOpacity = max(0, 1 - collapsedProgress)
        HStack(spacing: Spacing.p4) {
            if let title, !title.isEmpty {
                Text(title)
                    .font(DesignFonts.chromeStrong)
                    .foregroundStyle(theme.textSecondary)
                    .lineLimit(1)
                    .truncationMode(.tail)
            }

            Spacer(minLength: Spacing.p4)

            HStack(spacing: Spacing.p2) {
                AgentActivityToolbarButton()
                SidebarActionsMenuButton()
            }
            .opacity(trailingOpacity)
            .allowsHitTesting(trailingOpacity > 0.5)
            .animation(Motion.hover, value: trailingOpacity > 0.5)
        }
        .padding(.leading, leadingReservation)
        .padding(.trailing, Spacing.p8)
        .padding(.top, WindowChromeMetrics.topOuterInset)
        .frame(height: barHeight, alignment: .top)
        .background { WindowDragRegion() }
    }
}

/// Sidebar collapse/expand button calling AppKit's `toggleSidebar(_:)` directly.
struct SidebarToggleChromeButton: View {
    @Environment(WorkspaceStore.self) private var store

    var body: some View {
        Button {
            WindowChromeActions.toggleSidebar()
        } label: {
            Image(systemName: "sidebar.leading")
                .font(DesignFonts.glyph(13.5, weight: .regular))
                .frame(width: 24, height: 24)
        }
        .buttonStyle(.iconSmall)
        .frame(width: 24, height: 24)
        .accessibilityLabel(Text("Toggle Sidebar"))
        .help(
            TreemuxKeyboardShortcuts.helpText(
                title: String(localized: "Toggle Sidebar", bundle: L10n.bundle),
                action: .toggleSidebar,
                in: store.settings
            )
        )
    }
}

/// Compact `⌘` button opening the window's command palette.
struct CommandPaletteChromeButton: View {
    @Environment(WorkspaceStore.self) private var store
    @Environment(\.windowCommandContext) private var commandContext

    var body: some View {
        Button {
            commandContext?.perform(.commandPalette)
        } label: {
            Image(systemName: "command")
                .font(DesignFonts.glyph(12.5, weight: .regular))
                .frame(width: 24, height: 24)
        }
        .buttonStyle(.iconSmall)
        .frame(width: 24, height: 24)
        .accessibilityLabel(Text("Command Palette"))
        .help(
            TreemuxKeyboardShortcuts.helpText(
                title: String(localized: "Command Palette", bundle: L10n.bundle),
                action: .commandPalette,
                in: store.settings
            )
        )
    }
}

/// Overflow (`•••`) actions menu in the sidebar chrome, providing direct access
/// to Command Palette, Open Project, Settings, and Updates.
struct SidebarActionsMenuButton: View {
    @Environment(WorkspaceStore.self) private var store
    @Environment(ThemeManager.self) private var theme
    @Environment(WindowManager.self) private var windowManager: WindowManager?
    @Environment(\.windowCommandContext) private var commandContext
    @State private var isHovered = false

    private var shape: RoundedRectangle {
        RoundedRectangle(cornerRadius: Radius.sm, style: .continuous)
    }

    var body: some View {
        Menu {
            Button {
                commandContext?.perform(.commandPalette)
            } label: {
                Label("Command Palette…", systemImage: "command")
            }

            Button {
                store.addWorkspaceFromOpenPanel()
            } label: {
                Label("Open Project…", systemImage: "folder.badge.plus")
            }

            Divider()

            Button {
                windowManager?.showMainWindow()
                store.showSettings = true
            } label: {
                Label("Settings…", systemImage: "gearshape")
            }

            Button {
                AppUpdaterController.shared.checkForUpdates()
            } label: {
                Label("Check for Updates…", systemImage: "arrow.triangle.2.circlepath")
            }
        } label: {
            Image(systemName: "ellipsis")
                .font(DesignFonts.glyph(13.5, weight: .regular))
                .foregroundStyle(isHovered ? theme.textPrimary : theme.textSecondary)
                .frame(width: 24, height: 24)
                .background {
                    shape
                        .fill(theme.hoverColor)
                        .opacity(isHovered ? 1 : 0)
                }
                .contentShape(shape)
        }
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
        .animation(Motion.hoverAnimation(isHovered), value: isHovered)
        .onHover { isHovered = $0 }
        .accessibilityLabel(Text("More Actions"))
        .help("More Actions")
    }
}

/// Lightweight top bar used when a detail view has no tab strip (empty
/// states or tabless detached worktree windows), preserving window dragging
/// along the shared top chrome baseline.
struct DetailEmptyTopChromeBar: View {
    @Environment(\.windowCommandContext) private var commandContext

    private var barHeight: CGFloat {
        commandContext?.resolvedTopBarHeight ?? WindowChromeMetrics.topBarHeight
    }

    var body: some View {
        Color.clear
            .frame(maxWidth: .infinity)
            .frame(height: barHeight)
            .background { WindowDragRegion() }
    }
}

/// Environment flag telling detail views whether the owning window's sidebar
/// is currently collapsed.
private struct IsSidebarCollapsedKey: EnvironmentKey {
    static let defaultValue = false
}

/// Live leading inset for the detail top bar, computed from `detailMinX` so
/// the tab track glides smoothly beside the fixed top-leading chrome overlay.
private struct DetailTopBarLeadingInsetKey: EnvironmentKey {
    static let defaultValue: CGFloat = Spacing.p8
}

/// Live sidebar collapse progress (`0` = open, `1` = collapsed) shared by the
/// sidebar top bar and fixed top-leading overlay to cross-fade seamlessly.
private struct SidebarCollapsedProgressKey: EnvironmentKey {
    static let defaultValue: CGFloat = 0
}

extension EnvironmentValues {
    var isSidebarCollapsed: Bool {
        get { self[IsSidebarCollapsedKey.self] }
        set { self[IsSidebarCollapsedKey.self] = newValue }
    }

    var detailTopBarLeadingInset: CGFloat {
        get { self[DetailTopBarLeadingInsetKey.self] }
        set { self[DetailTopBarLeadingInsetKey.self] = newValue }
    }

    var sidebarCollapsedProgress: CGFloat {
        get { self[SidebarCollapsedProgressKey.self] }
        set { self[SidebarCollapsedProgressKey.self] = newValue }
    }
}
