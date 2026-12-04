//
//  WindowContext.swift
//  Treemux

import AppKit
import Combine
import Observation
import OSLog
import SwiftUI

/// Routes workspace-sensitive commands to the content displayed by one window.
/// Main-window commands follow the store selection, while detached windows keep
/// an independent workspace/worktree selection.
@MainActor
@Observable
final class WindowCommandContext {
    private let store: WorkspaceStore
    private let followsStoreSelection: Bool
    private let ownsWorkspaceSelection: Bool
    private let remoteGroupKey: String?
    private var workspaceID: UUID?
    private var worktreePath: String?

    /// Changes whenever a command mutates an inactive worktree's tab state.
    /// Detached views read this value so SwiftUI refreshes after the temporary
    /// worktree switch has restored the main window's selection.
    private(set) var revision = 0

    var showCommandPalette = false

    /// Mirrors `NSWindow` full-screen transitions so the custom top chrome bar
    /// can drop the traffic-light leading inset once macOS hides window buttons.
    var isWindowFullScreen = false

    /// Measured horizontal offset from the window's leading edge past the green
    /// zoom traffic light, updated from the live `NSWindow` so controls never
    /// collide with window buttons across macOS 15–26.
    var trafficLightLeadingInset: CGFloat = WindowChromeMetrics.trafficLightLeadingInset

    /// Measured vertical center of the macOS traffic lights measured from the
    /// top edge of the window so inline top-bar buttons align 1:1 on the exact
    /// same horizontal axis as the red/yellow/green window buttons.
    var trafficLightCenterY: CGFloat = WindowChromeMetrics.defaultTrafficLightCenterY

    /// Unified top chrome bar height hosting both the traffic-light-aligned
    /// controls and the workspace tab track.
    var topChromeHeight: CGFloat = WindowChromeMetrics.topBarHeight

    /// Effective leading inset for top-bar chrome controls (collapses in full screen).
    var resolvedLeadingInset: CGFloat {
        isWindowFullScreen ? Spacing.p8 : trafficLightLeadingInset
    }

    /// Effective vertical midpoint for top-bar buttons (aligned to traffic
    /// lights in windowed mode, centered in `topBarHeight` in full screen).
    var resolvedChromeRowHeight: CGFloat {
        isWindowFullScreen ? WindowChromeMetrics.topBarHeight : ceil(trafficLightCenterY * 2)
    }

    /// Effective height for the shared sidebar/detail top chrome row.
    var resolvedTopBarHeight: CGFloat {
        isWindowFullScreen ? WindowChromeMetrics.topBarHeight : topChromeHeight
    }

    var workspace: WorkspaceModel? {
        if followsStoreSelection {
            return store.selectedWorkspace
        }
        if let remoteGroupKey {
            let group = store.workspacesInRemoteGroup(remoteGroupKey)
            return group.first(where: { $0.id == workspaceID }) ?? group.first
        }
        guard let workspaceID else { return nil }
        return store.workspaces.first { $0.id == workspaceID }
    }

    /// The active tab rendered by this window's selected workspace/worktree.
    var activeTab: WorkspaceTabStateRecord? {
        guard let workspace else { return nil }
        if followsStoreSelection {
            guard let tabID = workspace.activeTabID else { return nil }
            return workspace.tabs.first { $0.id == tabID }
        }
        return workspace.activeTab(forWorktreePathReadOnly: resolvedWorktreePath(for: workspace))
    }

    /// The active file-browser controller in this window, if its selected tab
    /// is a file tab. Cmd+S calls this controller directly so the save never
    /// fans out to editors hosted by other windows.
    var activeFileBrowserController: FileBrowserTabController? {
        guard let workspace else { return nil }
        if followsStoreSelection {
            guard let tabID = workspace.activeTabID,
                  workspace.tabs.first(where: { $0.id == tabID })?.kind == .fileBrowser else {
                return nil
            }
            return workspace.fileBrowserController(forTabID: tabID)
        }
        return workspace.fileBrowserController(
            forWorktreePathReadOnly: resolvedWorktreePath(for: workspace)
        )
    }

    var activeSessionController: WorkspaceSessionController? {
        guard let workspace else { return nil }
        if followsStoreSelection {
            return workspace.sessionController
        }
        return workspace.sessionController(
            forWorktreePathReadOnly: resolvedWorktreePath(for: workspace)
        )
    }

    /// Non-creating variant of `activeSessionController` for view bodies, which
    /// must never start sessions mid-update (see
    /// `WorkspaceModel.existingSessionController`).
    var existingActiveSessionController: WorkspaceSessionController? {
        guard let workspace else { return nil }
        if followsStoreSelection {
            return workspace.existingSessionController
        }
        return workspace.existingSessionController(
            forWorktreePathReadOnly: resolvedWorktreePath(for: workspace)
        )
    }

    init(store: WorkspaceStore, kind: WindowContext.Kind) {
        self.store = store
        switch kind {
        case .main:
            followsStoreSelection = true
            ownsWorkspaceSelection = false
            remoteGroupKey = nil
            workspaceID = nil
            worktreePath = nil
        case .detached(let ref):
            followsStoreSelection = false
            switch ref {
            case .workspace(let id):
                ownsWorkspaceSelection = true
                remoteGroupKey = nil
                workspaceID = id
                worktreePath = nil
            case .worktree(let workspaceID, let worktreeID):
                ownsWorkspaceSelection = false
                remoteGroupKey = nil
                self.workspaceID = workspaceID
                worktreePath = store.workspaces
                    .first(where: { $0.id == workspaceID })?
                    .worktrees.first(where: { $0.id == worktreeID })?
                    .path.path
            case .remoteGroup(let key):
                ownsWorkspaceSelection = false
                remoteGroupKey = key
                workspaceID = store.workspacesInRemoteGroup(key).first?.id
                worktreePath = nil
            }
        }
    }

    /// Updates a detached window's local navigation selection without changing
    /// the main window's global store selection.
    func updateSelection(workspace: WorkspaceModel?, worktreePath: String?) {
        guard !followsStoreSelection else { return }
        workspaceID = workspace?.id
        self.worktreePath = worktreePath
        guard ownsWorkspaceSelection, let workspace else { return }

        let targetPath = worktreePath
            ?? workspace.repositoryRoot?.path
            ?? workspace.sshTarget?.remotePath
            ?? workspace.activeWorktreePath
        if targetPath != workspace.activeWorktreePath {
            workspace.switchToWorktree(targetPath)
        }
    }

    @discardableResult
    func perform(_ action: ShortcutAction) -> Bool {
        switch action {
        case .commandPalette:
            showCommandPalette.toggle()
            return true
        case .newTab:
            return performInSelectedWorktree { $0.createTab() }
        case .newFileBrowserTab:
            return performInSelectedWorktree { workspace in
                let root: String
                let kind: FileBrowserRootKind
                if !workspace.activeWorktreePath.isEmpty {
                    root = workspace.activeWorktreePath
                    kind = .worktree
                } else if let repositoryRoot = workspace.repositoryRoot?.path {
                    root = repositoryRoot
                    kind = .project
                } else {
                    return
                }
                let title = URL(fileURLWithPath: root).lastPathComponent
                workspace.createFileBrowserTab(rootPath: root, rootKind: kind, title: title)
            }
        case .closeTab:
            return performInSelectedWorktree { workspace in
                guard let tabID = workspace.activeTabID else { return }
                if workspace.handleCloseShortcut() { return }
                // Prompted path: unsaved files and daemon-owned processes.
                workspace.requestCloseTab(tabID)
            }
        case .nextTab:
            return performInSelectedWorktree { $0.selectNextTab() }
        case .previousTab:
            return performInSelectedWorktree { $0.selectPreviousTab() }
        case .splitHorizontal:
            return performWithSessionController { controller in
                guard let focused = controller.focusedPaneID else { return }
                controller.splitPane(focused, axis: .vertical)
            }
        case .splitVertical:
            return performWithSessionController { controller in
                guard let focused = controller.focusedPaneID else { return }
                controller.splitPane(focused, axis: .horizontal)
            }
        case .splitBestFit:
            return performWithSessionController { controller in
                guard let focused = controller.focusedPaneID else { return }
                controller.splitPaneBestFit(focused)
            }
        case .splitLeft:
            return performWithSessionController { controller in
                guard let focused = controller.focusedPaneID else { return }
                controller.splitPane(focused, axis: .horizontal, placement: .before)
            }
        case .splitUp:
            return performWithSessionController { controller in
                guard let focused = controller.focusedPaneID else { return }
                controller.splitPane(focused, axis: .vertical, placement: .before)
            }
        case .balanceSplits:
            return performWithSessionController { controller in
                controller.equalizeSplits()
            }
        case .movePaneToNewTab:
            return performInSelectedWorktree { workspace in
                guard let tabID = workspace.activeTabID,
                      let controller = workspace.existingSessionController,
                      let focused = controller.focusedPaneID else { return }
                _ = workspace.movePaneToNewTab(paneID: focused, fromTabID: tabID)
            }
        case .closeOtherPanes:
            return performWithSessionController { controller in
                guard let focused = controller.focusedPaneID else { return }
                controller.closeOtherPanes(keeping: focused)
            }
        case .closePane:
            return performWithSessionController { controller in
                guard let focused = controller.focusedPaneID else { return }
                _ = controller.closePane(focused)
            }
        case .focusNextPane:
            return performWithSessionController { $0.focusNext() }
        case .focusPreviousPane:
            return performWithSessionController { $0.focusPrevious() }
        case .zoomPane:
            return performWithSessionController { $0.toggleZoom() }
        case .reopenClosedPane:
            // Spans worktrees and windows, so it goes through the store rather than the selected worktree.
            return ClosedPaneHistory.shared.reopenLast { record in store.reopenClosedTab(record) }
        case .terminalFontSizeIncrease:
            return updateTerminalFontSizeOffset(store.settings.terminal.fontSizeOffset + 1)
        case .terminalFontSizeDecrease:
            return updateTerminalFontSizeOffset(store.settings.terminal.fontSizeOffset - 1)
        case .terminalFontSizeReset:
            return updateTerminalFontSizeOffset(0)
        case .openSettings, .toggleSidebar, .openProject:
            return false
        }
    }

    private func updateTerminalFontSizeOffset(_ value: Int) -> Bool {
        var draft = store.settings
        draft.terminal.fontSizeOffset = TerminalSettings.clamp(value)
        guard draft.terminal != store.settings.terminal else { return true }
        store.updateSettings(draft)
        return true
    }

    private func performWithSessionController(
        _ action: (WorkspaceSessionController) -> Void
    ) -> Bool {
        guard let controller = activeSessionController else { return false }
        action(controller)
        revision += 1
        return true
    }

    private func performInSelectedWorktree(
        _ action: (WorkspaceModel) -> Void
    ) -> Bool {
        guard withSelectedWorktree(action) != nil else { return false }
        revision += 1
        return true
    }

    private func withSelectedWorktree<Result>(
        _ action: (WorkspaceModel) -> Result
    ) -> Result? {
        guard let workspace else { return nil }
        let originalPath = workspace.activeWorktreePath
        let targetPath = resolvedWorktreePath(for: workspace)
        if targetPath != originalPath {
            workspace.switchToWorktree(targetPath)
        }
        defer {
            if workspace.activeWorktreePath != originalPath {
                workspace.switchToWorktree(originalPath)
            }
        }
        return action(workspace)
    }

    private func resolvedWorktreePath(for workspace: WorkspaceModel) -> String {
        if followsStoreSelection {
            return store.selectedWorktree?.path.path ?? workspace.activeWorktreePath
        }
        if let worktreePath,
           workspace.worktrees.contains(where: { $0.path.path == worktreePath }) {
            return worktreePath
        }
        return workspace.repositoryRoot?.path
            ?? workspace.sshTarget?.remotePath
            ?? workspace.activeWorktreePath
    }
}

private struct WindowCommandContextEnvironmentKey: EnvironmentKey {
    static let defaultValue: WindowCommandContext? = nil
}

extension EnvironmentValues {
    var windowCommandContext: WindowCommandContext? {
        get { self[WindowCommandContextEnvironmentKey.self] }
        set { self[WindowCommandContextEnvironmentKey.self] = newValue }
    }
}

private struct WindowCommandHost: View {
    let content: AnyView
    @Bindable var commandContext: WindowCommandContext

    var body: some View {
        content
            .environment(\.windowCommandContext, commandContext)
            .overlay {
                // The palette owns its own insertions (scrim: opacity, card:
                // opacity + 2% top-anchored scale) so the full-window mask
                // never scales with the card. The curve for both lives here.
                CommandPaletteView(
                    commandContext: commandContext,
                    isPresented: $commandContext.showCommandPalette
                )
            }
            .animation(commandContext.showCommandPalette ? Motion.emphasized : Motion.exit,
                       value: commandContext.showCommandPalette)
    }
}

/// Manages the main NSWindow and hosts the SwiftUI content view.
///
/// A `WindowContext` owns a single `NSWindow` plus its theme/locale observers.
/// `Kind` distinguishes the main workspace window from a torn-off detached
/// window so each can resolve its own root view and frame-autosave key.
@MainActor
final class WindowContext: NSObject, NSWindowDelegate {
    /// The kind of window this context owns. Drives root-view dispatch and the
    /// frame-autosave key so each torn-off window persists to its own slot.
    enum Kind {
        /// The primary workspace window hosting the full sidebar + tabs.
        case main
        /// A torn-off sidebar node shown in its own window. The associated
        /// `DetachedNodeRef` identifies which node was detached; later tasks
        /// swap in the real root view keyed off this ref.
        case detached(DetachedNodeRef)
    }

    let store: WorkspaceStore
    let themeManager: ThemeManager
    let languageManager: LanguageManager
    let kind: Kind
    let commandContext: WindowCommandContext
    private var window: NSWindow?
    private var themeCancellable: AnyCancellable?
    private var localeCancellable: AnyCancellable?

    /// Weak back-reference to the owning `WindowManager`, set by the manager
    /// right after creating the context. Injected into the SwiftUI environment
    /// so views (e.g. the sidebar) can call `windowManager.detach(_:)`. Weak to
    /// break the retain cycle WindowManager → WindowContext → WindowManager.
    weak var windowManager: WindowManager?

    /// Interval token spanning ThemeManager construction (init) through
    /// makeKeyAndOrderFront (show); nil once the interval has been closed.
    private var windowConstructSignpost: OSSignpostIntervalState?

    init(store: WorkspaceStore, kind: Kind = .main) {
        self.store = store
        self.kind = kind
        self.commandContext = WindowCommandContext(store: store, kind: kind)
        let sp = PerfSignpost.begin("window-construct")
        // The first window seeds the shared mode from settings; later windows
        // (detached) inherit whatever the main window currently shows, even if
        // it is an unsaved preview.
        self.themeManager = ThemeManager(
            appearance: ThemeManager.currentAppearance ?? store.settings.appearance,
            preset: ThemeManager.currentPreset ?? store.settings.themePreset,
            sidebarSurfaceStyle: ThemeManager.currentSidebarSurfaceStyle ?? store.settings.sidebarSurfaceStyle,
            dimInactivePanes: ThemeManager.currentDimInactivePanes ?? store.settings.dimInactivePanes,
            systemAppearance: NSApp.effectiveAppearance)
        self.languageManager = LanguageManager(languageCode: store.settings.language)
        self.windowConstructSignpost = sp
        super.init()
    }

    /// Stable per-window autosave key for system-managed frame persistence.
    /// The main window uses a fixed key; each detached window derives a unique
    /// key from its `DetachedNodeRef` so torn-off windows restore independently.
    private var frameAutosaveName: String {
        switch kind {
        case .main:
            return "treemux.main"
        case .detached(let ref):
            return "treemux.detach." + ref.autosaveKeySuffix
        }
    }

    /// Window title shown in the title bar. Detached windows show the node's
    /// name (workspace name, or the remote-group display title) so the title
    /// bar identifies what was torn off.
    private var windowTitle: String {
        switch kind {
        case .main:
            return "Treemux"
        case .detached(let ref):
            return detachedTitle(for: ref)
        }
    }

    /// Derives the window title for a detached window from its ref.
    /// Falls back to "Treemux" if the referenced node is missing.
    private func detachedTitle(for ref: DetachedNodeRef) -> String {
        switch ref {
        case .workspace(let id):
            return store.workspaces.first(where: { $0.id == id })?.name ?? "Treemux"
        case .worktree(let wsID, let wtID):
            guard let ws = store.workspaces.first(where: { $0.id == wsID }),
                  let wt = ws.worktrees.first(where: { $0.id == wtID }) else {
                return store.workspaces.first(where: { $0.id == wsID })?.name ?? "Treemux"
            }
            // "<workspace> — <branch/path>" so a torn-off worktree is identifiable.
            let branch = wt.branch ?? wt.path.lastPathComponent
            return "\(ws.name) — \(branch)"
        case .remoteGroup(let key):
            // remoteGroupDisplayTitle takes an SSHTarget; derive it from the
            // group's first workspace. Fall back to the raw group key.
            if let ws = store.workspacesInRemoteGroup(key).first,
               let target = ws.sshTarget {
                return WorkspaceStore.remoteGroupDisplayTitle(for: target)
            }
            return key
        }
    }

    /// Creates and shows the window, dispatching the root view by `kind`.
    func show() {
        let host = NSHostingController(
            rootView: makeRootViewWithEnvironment(locale: languageManager.locale)
        )

        let window = NSWindow(contentViewController: host)
        window.delegate = self
        window.title = windowTitle
        window.setContentSize(NSSize(width: 1200, height: 800))

        // Disable macOS window tabbing so the title bar stays focused on the
        // workspace controls we actually use.
        window.tabbingMode = .disallowed

        // Toolbarless full-size chrome (Rex-style): let content run cleanly to
        // the top edge so traffic lights sit inline with the sidebar top bar
        // and the workspace tab bar rises to the top without a tall toolbar.
        window.styleMask.insert(.fullSizeContentView)
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.titlebarSeparatorStyle = .none

        // System-managed frame persistence: setFrameAutosaveName returns true
        // when it synchronously restored a saved frame. Only center on a fresh
        // launch (no saved frame) so a restored position is respected.
        let restored = window.setFrameAutosaveName(frameAutosaveName)
        if !restored {
            window.center()
        }

        applyThemeAppearance(to: window)
        window.makeKeyAndOrderFront(nil)
        if let sp = windowConstructSignpost {
            PerfSignpost.end("window-construct", sp)
            windowConstructSignpost = nil
        }

        self.window = window
        syncTrafficLightMetrics()
        DispatchQueue.main.async { [weak self] in
            self?.syncTrafficLightMetrics()
        }

        // Observe theme changes to keep the window appearance in sync.
        themeCancellable = themeManager.activeThemePublisher
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in
                self?.updateAppearance()
            }

        // Observe language changes to update the root view's locale environment.
        // Re-build via makeRootViewWithEnvironment() so detached windows update
        // their root too, and so the WindowManager environment stays injected.
        localeCancellable = languageManager.localePublisher
            .receive(on: RunLoop.main)
            .sink { [weak host, weak self] newLocale in
                guard let self, let host else { return }
                host.rootView = self.makeRootViewWithEnvironment(locale: newLocale)
            }
    }

    /// Deminiaturizes (if needed) and brings this window to the front.
    func bringToFront() {
        window?.deminiaturize(nil)
        window?.makeKeyAndOrderFront(nil)
    }

    /// Closes the window WITHOUT triggering detached-node restore side-effects.
    /// Used during cascade shutdown (a later task) so closing a detached window
    /// during teardown doesn't round-trip through the restore path.
    func closeImmediately() {
        window?.close()
        window = nil
    }

    /// Returns `true` if this context currently owns `candidate` (identity
    /// comparison). Used by `WindowManager` to locate the `WindowContext` whose
    /// window just posted `willCloseNotification` so it can route the close
    /// through `closeChild(_:)` and run the detached-ref restore side-effect.
    func ownsWindow(_ candidate: NSWindow) -> Bool {
        guard let window else { return false }
        return window === candidate
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        guard case .main = kind else { return true }
        return windowManager?.shouldCloseMainWindow() ?? true
    }

    /// Test-only accessor for the underlying `NSWindow`. Production code goes
    /// through `ownsWindow(_:)`; tests need the window itself to drive
    /// `handleChildWindowClose(_:)` against a real identity.
    internal func testWindow() -> NSWindow? { window }

    /// Builds the SwiftUI root view for this window based on `kind`.
    private func makeRootView() -> AnyView {
        let content: AnyView = switch kind {
        case .main:
            AnyView(MainWindowView())
        case .detached(let ref):
            AnyView(DetachedRootView(ref: ref))
        }
        return AnyView(WindowCommandHost(content: content, commandContext: commandContext))
    }

    /// Builds the root view and applies the full environment chain (store,
    /// theme, language, locale, and the owning `WindowManager` when present).
    /// Factored out so both the initial host and the locale-change rebuild
    /// inject the same environment set, keeping the WindowManager reachable
    /// from any view (e.g. the sidebar's `onDetachNode` wiring). Erased to
    /// `AnyView` so the conditional `WindowManager` injection yields a single
    /// opaque return type.
    private func makeRootViewWithEnvironment(locale: Locale) -> AnyView {
        var view = AnyView(
            makeRootView()
                .environment(store)
                .environment(themeManager)
                .environment(languageManager)
                .environment(\.locale, locale)
        )
        if let windowManager {
            view = AnyView(view.environment(windowManager))
        }
        return view
    }

    /// Applies the active theme's appearance to the given window and to the
    /// application (menus, sheets, popovers). `.system` clears both so macOS
    /// drives them.
    private func applyThemeAppearance(to window: NSWindow) {
        let appearance = themeManager.windowAppearance
        window.appearance = appearance
        window.backgroundColor = themeManager.nsWindowBackgroundColor
        NSApp.appearance = appearance
    }

    /// Restores the themed titlebar layer after AppKit rebuilds it for full screen.
    /// On macOS 26 the titlebar is drawn by the system (Liquid Glass) and
    /// recoloring its layer leaves a dead solid band, so only the window /
    /// app appearance is re-applied there.
    func refreshFullScreenTitlebar() {
        guard let window else { return }
        applyThemeAppearance(to: window)
        if #available(macOS 26, *) { return }
        var titlebarView = window.standardWindowButton(.closeButton)?.superview
        for _ in 0..<2 {
            guard let view = titlebarView else { break }
            view.wantsLayer = true
            view.layer?.backgroundColor = themeManager.nsWindowBackgroundColor.cgColor
            titlebarView = view.superview
        }
    }

    func windowWillEnterFullScreen(_ notification: Notification) {
        commandContext.isWindowFullScreen = true
        refreshFullScreenTitlebar()
    }

    func windowDidEnterFullScreen(_ notification: Notification) {
        commandContext.isWindowFullScreen = true
        refreshFullScreenTitlebar()
        DispatchQueue.main.async { [weak self] in
            self?.refreshFullScreenTitlebar()
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { [weak self] in
            self?.refreshFullScreenTitlebar()
        }
    }

    func windowWillExitFullScreen(_ notification: Notification) {
        commandContext.isWindowFullScreen = false
    }

    func windowDidExitFullScreen(_ notification: Notification) {
        commandContext.isWindowFullScreen = false
        refreshFullScreenTitlebar()
        syncTrafficLightMetrics()
    }

    func windowDidResize(_ notification: Notification) {
        syncTrafficLightMetrics()
    }

    func windowDidBecomeKey(_ notification: Notification) {
        syncTrafficLightMetrics()
    }

    func windowDidResignKey(_ notification: Notification) {
        syncTrafficLightMetrics()
    }

    /// Aligns the standard macOS traffic-light buttons vertically onto the same
    /// `y = 20pt` centerline as the `8pt`-inset `24pt` top chrome controls and
    /// integrated tabs, then records their live trailing edge.
    func syncTrafficLightMetrics() {
        guard let window,
              !commandContext.isWindowFullScreen,
              let closeButton = window.standardWindowButton(.closeButton),
              let miniButton = window.standardWindowButton(.miniaturizeButton),
              let zoomButton = window.standardWindowButton(.zoomButton),
              let superview = closeButton.superview else { return }

        let targetCenterFromTop = WindowChromeMetrics.defaultTrafficLightCenterY
        for button in [closeButton, miniButton, zoomButton] {
            let buttonHeight = button.frame.height
            let maxOrigin = max(0, superview.bounds.height - buttonHeight)
            let desiredOriginY: CGFloat
            if superview.isFlipped {
                desiredOriginY = min(max(0, targetCenterFromTop - buttonHeight / 2), maxOrigin)
            } else {
                desiredOriginY = min(max(0, superview.bounds.height - targetCenterFromTop - buttonHeight / 2), maxOrigin)
            }
            if abs(button.frame.origin.y - desiredOriginY) > 0.25 {
                button.setFrameOrigin(NSPoint(x: button.frame.origin.x, y: desiredOriginY))
            }
        }

        let rectInWindow = zoomButton.convert(zoomButton.bounds, to: nil)
        let trailingX = ceil(rectInWindow.maxX)
        let centerFromTop = window.frame.height - rectInWindow.midY

        if trailingX > 24, trailingX < 140 {
            let nextInset = trailingX + Spacing.p12
            if abs(commandContext.trafficLightLeadingInset - nextInset) > 0.5 {
                commandContext.trafficLightLeadingInset = nextInset
            }
        }
        if centerFromTop >= 12, centerFromTop <= 32 {
            if abs(commandContext.trafficLightCenterY - centerFromTop) > 0.25 {
                commandContext.trafficLightCenterY = centerFromTop
            }
        }
    }

    /// Re-applies appearance to the current window (call when theme changes).
    func updateAppearance() {
        refreshFullScreenTitlebar()
    }
}
