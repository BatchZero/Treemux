// Treemux/AppDelegate.swift
import Cocoa
import Combine

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private var treemuxApp: TreemuxApp?
    private var menuBarController: TreemuxMenuBarController?
    private var visibilityController: AppVisibilityController?
    private var lifecycleMonitor: BackgroundLifecycleMonitor?
    private var settingsCancellable: AnyCancellable?
    private var lastAppliedLanguage: String?
    private var lastAppliedShortcutOverrides: [String: ShortcutOverride]?
    private var lastAppliedUpdates: UpdateSettings?
    private var lastAppliedVisibility: AppIconVisibility?

    func applicationDidFinishLaunching(_ notification: Notification) {
        TreemuxGhosttyBootstrap.initialize()
        SSHAskpassBroker.shared.start()
        let app = TreemuxApp()
        app.launch()
        self.treemuxApp = app
        configureMenuBarAndVisibility(for: app)
        if let initialSettings = app.store?.settings {
            lastAppliedLanguage = initialSettings.language
            lastAppliedShortcutOverrides = initialSettings.shortcutOverrides
            lastAppliedUpdates = initialSettings.updates
            lastAppliedVisibility = initialSettings.appIconVisibility
        }
        buildMainMenu()
        // Defer Sparkle startup off the synchronous launch path so the first
        // window frame paints immediately.
        DispatchQueue.main.async { [weak self] in
            self?.configureUpdater(checkInBackground: true)
        }

        // Observe window close events to detect main-window closure and route
        // it through `WindowManager.handleMainWindowWillClose` (closes children
        // and updates Dock/menu-bar visibility while keeping Treemux running in
        // the background). Identification by frameAutosaveName avoids extra
        // state — "treemux.main" is assigned in WindowContext for the main
        // window only.
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(windowWillClose(_:)),
            name: NSWindow.willCloseNotification,
            object: nil
        )

        if let store = treemuxApp?.store {
            // Debounce and diff against last applied values so font zoom,
            // theme switches, or notification edits never rebuild all 6 NSMenus
            // or reconfigure Sparkle unnecessarily.
            settingsCancellable = store.settingsPublisher
                .debounce(for: .milliseconds(150), scheduler: RunLoop.main)
                .sink { [weak self] newSettings in
                    guard let self else { return }
                    if self.lastAppliedLanguage != newSettings.language
                        || self.lastAppliedShortcutOverrides != newSettings.shortcutOverrides {
                        self.lastAppliedLanguage = newSettings.language
                        self.lastAppliedShortcutOverrides = newSettings.shortcutOverrides
                        self.buildMainMenu()
                    }
                    if self.lastAppliedUpdates != newSettings.updates {
                        self.lastAppliedUpdates = newSettings.updates
                        self.configureUpdater(checkInBackground: false)
                    }
                    if self.lastAppliedVisibility != newSettings.appIconVisibility {
                        self.lastAppliedVisibility = newSettings.appIconVisibility
                        self.visibilityController?.setVisibility(newSettings.appIconVisibility)
                    }
                }
        }
    }

    private func configureMenuBarAndVisibility(for app: TreemuxApp) {
        let menuBar = TreemuxMenuBarController(
            actions: TreemuxMenuBarController.Actions(
                showMainWindow: { [weak self] in
                    self?.treemuxApp?.showMainWindow()
                },
                openSettings: { [weak self] in
                    self?.openSettings()
                },
                checkForUpdates: { [weak self] in
                    self?.checkForUpdates()
                },
                quit: {
                    NSApp.terminate(nil)
                },
                quitAndTerminateAll: { [weak self] in
                    self?.quitAndTerminateAll()
                },
                settingsShortcut: { [weak self] in
                    self?.menuShortcut(for: .openSettings)
                },
                currentThemeManager: { [weak self] in
                    if let existing = self?.treemuxApp?.windowManager?.mainWindowContext?.themeManager {
                        return existing
                    }
                    let settings = self?.store?.settings ?? AppSettings()
                    return ThemeManager(
                        appearance: ThemeManager.currentAppearance ?? settings.appearance,
                        preset: ThemeManager.currentPreset ?? settings.themePreset,
                        sidebarSurfaceStyle: ThemeManager.currentSidebarSurfaceStyle ?? settings.sidebarSurfaceStyle,
                        dimInactivePanes: ThemeManager.currentDimInactivePanes ?? settings.dimInactivePanes,
                        systemAppearance: NSApp.effectiveAppearance
                    )
                },
                currentLocale: { [weak self] in
                    if let existing = self?.treemuxApp?.windowManager?.mainWindowContext?.languageManager.locale {
                        return existing
                    }
                    let code = self?.store?.settings.language ?? "system"
                    return LanguageManager.effectiveLocale(for: code)
                },
                hasOpenWindows: { [weak self] in
                    self?.treemuxApp?.windowManager?.hasOpenWindows ?? false
                }
            )
        )
        self.menuBarController = menuBar

        let initialVisibility = app.store?.settings.appIconVisibility ?? .menuBarOnly
        let initialHasWindows = app.windowManager?.hasOpenWindows ?? true
        let visibility = AppVisibilityController(
            visibility: initialVisibility,
            hasOpenWindows: initialHasWindows,
            applyMenuBarVisibility: { [weak menuBar] visible in
                menuBar?.setVisible(visible)
            }
        )
        self.visibilityController = visibility

        let monitor = BackgroundLifecycleMonitor(
            hasOpenWindows: initialHasWindows,
            onRecovery: { reason in
                SessionDaemonController.shared.handleWakeOrNetworkRecovery(reason: reason)
                RemoteTunnelManager.shared.handleWakeOrNetworkRecovery(reason: reason)
            }
        )
        monitor.start()
        self.lifecycleMonitor = monitor

        app.onBeforeShowMainWindow = { [weak visibility, weak monitor] in
            visibility?.prepareForWindowPresentation()
            monitor?.setHasOpenWindows(true)
        }
        app.windowManager?.onWindowVisibilityChanged = { [weak visibility, weak monitor] hasOpen in
            visibility?.setHasOpenWindows(hasOpen)
            monitor?.setHasOpenWindows(hasOpen)
        }

        let syncBackgroundIndicators: @MainActor () -> Void = { [weak menuBar, weak monitor] in
            let activity = AgentActivityCoordinator.shared
            let daemon = SessionDaemonController.shared
            let serverHasIssue = daemon.configuration.enabled && !daemon.isAvailable && daemon.lastError != nil
            let badge = MenuBarIconBadgeState.resolve(
                unreadCount: activity.unreadCount,
                highestKind: activity.highestUnreadAttentionKind,
                serverHasIssue: serverHasIssue
            )
            menuBar?.updateBadgeState(badge)
            let hasActiveWork = activity.hasActiveSessions
                || daemon.aliveSessionCount > 0
                || RemoteTunnelManager.shared.totalAliveSessionCount > 0
            monitor?.setHasActiveWork(hasActiveWork)
        }
        AgentActivityCoordinator.shared.onAttentionSummaryChanged = { _, _, _ in
            syncBackgroundIndicators()
        }
        SessionDaemonController.shared.onStatusChanged = {
            syncBackgroundIndicators()
        }
        SessionDaemonController.shared.onOpenRequest = { request in
            Self.handleRemoteOpenRequest(request)
        }
        RemoteTunnelManager.shared.onOpenRequest = { request in
            Self.handleRemoteOpenRequest(request)
        }
        RemoteTunnelManager.shared.onStatusChanged = {
            syncBackgroundIndicators()
        }
        syncBackgroundIndicators()
    }

    func applicationWillTerminate(_ notification: Notification) {
        lifecycleMonitor?.stop()
        RemoteTunnelManager.shared.shutdownAllTunnels()
        SSHAskpassBroker.shared.stop()
        treemuxApp?.shutdown()
    }

    /// Reopens the main window when the user clicks the Dock icon, launches
    /// Treemux from Spotlight/Finder, or runs `open Treemux.app` while all
    /// windows are closed in menu-bar background mode.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !flag || treemuxApp?.windowManager?.mainWindowContext == nil {
            treemuxApp?.showMainWindow()
        }
        return true
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard let store else { return .terminateNow }
        if let prompt = UnsavedQuitPrompt.build(paths: store.unsavedFilePaths) {
            let alert = NSAlert()
            alert.alertStyle = .warning
            alert.messageText = prompt.message
            alert.informativeText = prompt.informative
            let quit = alert.addButton(withTitle: String(localized: "Quit Anyway", bundle: L10n.bundle))
            quit.hasDestructiveAction = true
            // Return = Cancel (prevents an accidental quit). The first button
            // is the default unless its key equivalent is cleared.
            quit.keyEquivalent = ""
            let cancel = alert.addButton(withTitle: String(localized: "Cancel", bundle: L10n.bundle))
            cancel.keyEquivalent = "\r"
            if alert.runModal() != .alertFirstButtonReturn {
                terminateAllOnQuit = false
                AppUpdaterController.shared.clearRelaunchingForUpdate()
                return .terminateCancel
            }
        }
        settleDaemonSessionsOnQuit(store: store)
        return .terminateNow
    }

    /// Set by "Quit and Terminate All" (the Option alternate of Quit) so the
    /// next quit kills every attached session regardless of the preference.
    private var terminateAllOnQuit = false

    /// Terminal processes owned by the session daemon outlive the GUI, so
    /// quitting is a detach and nothing is asked. Afterwards the daemon is
    /// asked to exit if nothing is left running, so an idle server never
    /// lingers until its idle timer (see `stopIfIdleSync()`).
    private func settleDaemonSessionsOnQuit(store: WorkspaceStore) {
        let daemon = SessionDaemonController.shared
        let isUpdateRelaunch = AppUpdaterController.shared.isRelaunchingForUpdate
        let decision = QuitSessionsPolicy.decide(
            settings: store.settings.sessions,
            daemonEnabled: daemon.configuration.enabled,
            restoreLastSession: store.settings.startup.restoreLastSession,
            terminateAllRequested: terminateAllOnQuit,
            isUpdateRelaunch: isUpdateRelaunch,
            serverLayoutAuthoritative: daemon.supportsServerLayout
        )
        terminateAllOnQuit = false
        AppUpdaterController.shared.clearRelaunchingForUpdate()
        // Closes still undoable end with the app: their processes were released, not killed.
        ClosedPaneHistory.shared.terminateHeld()
        if decision == .killAttached { daemon.killAllAttachedSync() }
        if decision != .daemonDisabled { daemon.stopIfIdleSync() }
    }

    /// Handles a `treemux-helper open` request broadcast from local or remote
    /// terminals over the daemon protocol. Strictly allow-lists URL schemes so
    /// untrusted terminal output cannot invoke arbitrary macOS URL handlers.
    static func handleRemoteOpenRequest(_ request: OpenRequestMessage) {
        let trimmed = request.target.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        if request.kind == "url" {
            guard let url = URL(string: trimmed),
                  let scheme = url.scheme?.lowercased(),
                  ["http", "https", "mailto"].contains(scheme) else { return }
            NSWorkspace.shared.open(url)
            return
        }
        if request.kind == "file" {
            let expanded = (trimmed as NSString).expandingTildeInPath
            let url = URL(fileURLWithPath: expanded)
            if FileManager.default.fileExists(atPath: url.path) {
                NSWorkspace.shared.open(url)
            }
        }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        // Closing all windows keeps Treemux running in the background (with
        // its top menu bar icon, matching Rex). Quitting is always explicit
        // via ⌘Q / "Quit Treemux".
        false
    }

    @objc private func windowWillClose(_ notification: Notification) {
        guard let window = notification.object as? NSWindow else { return }
        // Identify the main window by its autosave name ("treemux.main"), set
        // in WindowContext. Closing it cascades to all children and quits.
        // Detached child windows (autosave name "treemux.detach.*") are handled
        // by WindowManager's OWN willCloseNotification observer, which routes
        // the close through `closeChild(_:)` so the node is restored in the
        // main sidebar — this AppDelegate observer only drives the main-window
        // cascade path.
        guard window.frameAutosaveName == "treemux.main" else { return }
        treemuxApp?.handleMainWindowWillClose()
    }

    // MARK: - Menu Bar

    /// Returns the key equivalent and modifier mask for a shortcut action.
    private func menuShortcut(for action: ShortcutAction) -> (key: String, modifiers: NSEvent.ModifierFlags)? {
        guard let store,
              let shortcut = TreemuxKeyboardShortcuts.effectiveShortcut(for: action, in: store.settings),
              let keyEquiv = shortcut.menuItemKeyEquivalent else {
            return nil
        }
        return (keyEquiv, shortcut.modifierFlags)
    }

    /// Applies a shortcut binding to a menu item.
    private func applyShortcut(_ action: ShortcutAction, to item: NSMenuItem) {
        if let binding = menuShortcut(for: action) {
            item.keyEquivalent = binding.key
            item.keyEquivalentModifierMask = binding.modifiers
        } else {
            item.keyEquivalent = ""
            item.keyEquivalentModifierMask = []
        }
    }

    private func buildMainMenu() {
        let mainMenu = NSMenu()

        // App menu
        let appMenu = NSMenu()
        appMenu.addItem(withTitle: String(localized: "About Treemux", bundle: L10n.bundle), action: #selector(NSApplication.orderFrontStandardAboutPanel(_:)), keyEquivalent: "")
        appMenu.addItem(.separator())
        let settingsItem = NSMenuItem(title: String(localized: "Settings…", bundle: L10n.bundle), action: #selector(openSettings), keyEquivalent: "")
        settingsItem.target = self
        applyShortcut(.openSettings, to: settingsItem)
        appMenu.addItem(settingsItem)
        let checkUpdatesItem = NSMenuItem(title: String(localized: "Check for Updates…", bundle: L10n.bundle), action: #selector(checkForUpdates), keyEquivalent: "")
        checkUpdatesItem.target = self
        appMenu.addItem(checkUpdatesItem)
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: String(localized: "Hide Treemux", bundle: L10n.bundle), action: #selector(NSApplication.hide(_:)), keyEquivalent: "h")
        let hideOthersItem = NSMenuItem(title: String(localized: "Hide Others", bundle: L10n.bundle), action: #selector(NSApplication.hideOtherApplications(_:)), keyEquivalent: "h")
        hideOthersItem.keyEquivalentModifierMask = [.command, .option]
        appMenu.addItem(hideOthersItem)
        appMenu.addItem(withTitle: String(localized: "Show All", bundle: L10n.bundle), action: #selector(NSApplication.unhideAllApplications(_:)), keyEquivalent: "")
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: String(localized: "Quit Treemux", bundle: L10n.bundle), action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        // Holding Option reveals "Quit and Terminate All": the explicit way to
        // end every session, kept apart from quitting itself.
        let quitAllItem = NSMenuItem(title: String(localized: "Quit and Terminate All", bundle: L10n.bundle), action: #selector(quitAndTerminateAll), keyEquivalent: "q")
        quitAllItem.keyEquivalentModifierMask = [.command, .option]
        quitAllItem.isAlternate = true
        quitAllItem.target = self
        appMenu.addItem(quitAllItem)
        let appMenuItem = NSMenuItem()
        appMenuItem.submenu = appMenu
        mainMenu.addItem(appMenuItem)

        // File menu
        let fileMenu = NSMenu(title: String(localized: "File", bundle: L10n.bundle))
        let openItem = NSMenuItem(title: String(localized: "Open Project…", bundle: L10n.bundle), action: #selector(openProject), keyEquivalent: "")
        openItem.target = self
        applyShortcut(.openProject, to: openItem)
        fileMenu.addItem(openItem)
        fileMenu.addItem(.separator())
        let closeItem = NSMenuItem(title: String(localized: "Close Pane", bundle: L10n.bundle), action: #selector(closePane), keyEquivalent: "")
        closeItem.target = self
        applyShortcut(.closePane, to: closeItem)
        fileMenu.addItem(closeItem)
        let fileMenuItem = NSMenuItem()
        fileMenuItem.submenu = fileMenu
        mainMenu.addItem(fileMenuItem)

        // Edit menu (standard)
        let editMenu = NSMenu(title: String(localized: "Edit", bundle: L10n.bundle))
        editMenu.addItem(withTitle: String(localized: "Undo", bundle: L10n.bundle), action: Selector(("undo:")), keyEquivalent: "z")
        editMenu.addItem(withTitle: String(localized: "Redo", bundle: L10n.bundle), action: Selector(("redo:")), keyEquivalent: "Z")
        editMenu.addItem(.separator())
        editMenu.addItem(withTitle: String(localized: "Cut", bundle: L10n.bundle), action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        editMenu.addItem(withTitle: String(localized: "Copy", bundle: L10n.bundle), action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        editMenu.addItem(withTitle: String(localized: "Paste", bundle: L10n.bundle), action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        editMenu.addItem(withTitle: String(localized: "Select All", bundle: L10n.bundle), action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        editMenu.addItem(.separator())
        let saveFileItem = NSMenuItem(title: String(localized: "Save", bundle: L10n.bundle), action: #selector(saveCurrentFile), keyEquivalent: "s")
        saveFileItem.keyEquivalentModifierMask = [.command]
        saveFileItem.target = self
        editMenu.addItem(saveFileItem)
        let editMenuItem = NSMenuItem()
        editMenuItem.submenu = editMenu
        mainMenu.addItem(editMenuItem)

        // View menu
        let viewMenu = NSMenu(title: String(localized: "View", bundle: L10n.bundle))
        let sidebarItem = NSMenuItem(title: String(localized: "Toggle Sidebar", bundle: L10n.bundle), action: #selector(toggleSidebar), keyEquivalent: "")
        sidebarItem.target = self
        applyShortcut(.toggleSidebar, to: sidebarItem)
        viewMenu.addItem(sidebarItem)
        viewMenu.addItem(.separator())
        let commandPaletteItem = NSMenuItem(title: String(localized: "Command Palette", bundle: L10n.bundle), action: #selector(toggleCommandPalette), keyEquivalent: "")
        commandPaletteItem.target = self
        applyShortcut(.commandPalette, to: commandPaletteItem)
        viewMenu.addItem(commandPaletteItem)
        viewMenu.addItem(.separator())
        let fontIncreaseItem = NSMenuItem(title: String(localized: "Increase Terminal Font Size", bundle: L10n.bundle), action: #selector(terminalFontSizeIncrease), keyEquivalent: "")
        fontIncreaseItem.target = self
        applyShortcut(.terminalFontSizeIncrease, to: fontIncreaseItem)
        viewMenu.addItem(fontIncreaseItem)
        // Also accept ⌘+ (⇧⌘=) as an alternate zoom-in key when ⌘= is active
        // and no other action claims ⇧⌘=.
        if let settings = store?.settings,
           TreemuxKeyboardShortcuts.effectiveShortcut(for: .terminalFontSizeIncrease, in: settings)
               == StoredShortcut(key: "=", command: true, shift: false, option: false, control: false) {
            let shiftedEquals = StoredShortcut(key: "=", command: true, shift: true, option: false, control: false)
            if TreemuxKeyboardShortcuts.action(boundTo: shiftedEquals, in: settings) == nil {
                let fontIncreasePlusItem = NSMenuItem(
                    title: String(localized: "Increase Terminal Font Size", bundle: L10n.bundle),
                    action: #selector(terminalFontSizeIncrease),
                    keyEquivalent: "="
                )
                fontIncreasePlusItem.keyEquivalentModifierMask = [.command, .shift]
                fontIncreasePlusItem.isAlternate = true
                fontIncreasePlusItem.target = self
                viewMenu.addItem(fontIncreasePlusItem)
            }
        }
        let fontDecreaseItem = NSMenuItem(title: String(localized: "Decrease Terminal Font Size", bundle: L10n.bundle), action: #selector(terminalFontSizeDecrease), keyEquivalent: "")
        fontDecreaseItem.target = self
        applyShortcut(.terminalFontSizeDecrease, to: fontDecreaseItem)
        viewMenu.addItem(fontDecreaseItem)
        let fontResetItem = NSMenuItem(title: String(localized: "Reset Terminal Font Size", bundle: L10n.bundle), action: #selector(terminalFontSizeReset), keyEquivalent: "")
        fontResetItem.target = self
        applyShortcut(.terminalFontSizeReset, to: fontResetItem)
        viewMenu.addItem(fontResetItem)
        let viewMenuItem = NSMenuItem()
        viewMenuItem.submenu = viewMenu
        mainMenu.addItem(viewMenuItem)

        // Pane menu
        let paneMenu = NSMenu(title: String(localized: "Pane", bundle: L10n.bundle))
        let splitVItem = NSMenuItem(title: String(localized: "Split Right", bundle: L10n.bundle), action: #selector(splitVertical), keyEquivalent: "")
        splitVItem.target = self
        applyShortcut(.splitVertical, to: splitVItem)
        paneMenu.addItem(splitVItem)
        let splitHItem = NSMenuItem(title: String(localized: "Split Down", bundle: L10n.bundle), action: #selector(splitHorizontal), keyEquivalent: "")
        splitHItem.target = self
        applyShortcut(.splitHorizontal, to: splitHItem)
        paneMenu.addItem(splitHItem)
        let splitBestFitItem = NSMenuItem(title: String(localized: "Split Best Fit", bundle: L10n.bundle), action: #selector(splitBestFit), keyEquivalent: "")
        splitBestFitItem.target = self
        applyShortcut(.splitBestFit, to: splitBestFitItem)
        paneMenu.addItem(splitBestFitItem)
        let splitLeftItem = NSMenuItem(title: String(localized: "Split Left", bundle: L10n.bundle), action: #selector(splitLeft), keyEquivalent: "")
        splitLeftItem.target = self
        applyShortcut(.splitLeft, to: splitLeftItem)
        paneMenu.addItem(splitLeftItem)
        let splitUpItem = NSMenuItem(title: String(localized: "Split Up", bundle: L10n.bundle), action: #selector(splitUp), keyEquivalent: "")
        splitUpItem.target = self
        applyShortcut(.splitUp, to: splitUpItem)
        paneMenu.addItem(splitUpItem)
        paneMenu.addItem(.separator())
        let balanceSplitsItem = NSMenuItem(title: String(localized: "Balance Splits", bundle: L10n.bundle), action: #selector(balanceSplits), keyEquivalent: "")
        balanceSplitsItem.target = self
        applyShortcut(.balanceSplits, to: balanceSplitsItem)
        paneMenu.addItem(balanceSplitsItem)
        let movePaneToNewTabItem = NSMenuItem(title: String(localized: "Move Pane to New Tab", bundle: L10n.bundle), action: #selector(movePaneToNewTab), keyEquivalent: "")
        movePaneToNewTabItem.target = self
        applyShortcut(.movePaneToNewTab, to: movePaneToNewTabItem)
        paneMenu.addItem(movePaneToNewTabItem)
        paneMenu.addItem(.separator())
        let nextPaneItem = NSMenuItem(title: String(localized: "Next Pane", bundle: L10n.bundle), action: #selector(focusNextPane), keyEquivalent: "")
        nextPaneItem.target = self
        applyShortcut(.focusNextPane, to: nextPaneItem)
        paneMenu.addItem(nextPaneItem)
        let prevPaneItem = NSMenuItem(title: String(localized: "Previous Pane", bundle: L10n.bundle), action: #selector(focusPreviousPane), keyEquivalent: "")
        prevPaneItem.target = self
        applyShortcut(.focusPreviousPane, to: prevPaneItem)
        paneMenu.addItem(prevPaneItem)
        paneMenu.addItem(.separator())
        let zoomItem = NSMenuItem(title: String(localized: "Zoom Pane", bundle: L10n.bundle), action: #selector(zoomPane), keyEquivalent: "")
        zoomItem.target = self
        applyShortcut(.zoomPane, to: zoomItem)
        paneMenu.addItem(zoomItem)
        let closeOtherPanesItem = NSMenuItem(title: String(localized: "Close Other Panes", bundle: L10n.bundle), action: #selector(closeOtherPanes), keyEquivalent: "")
        closeOtherPanesItem.target = self
        applyShortcut(.closeOtherPanes, to: closeOtherPanesItem)
        paneMenu.addItem(closeOtherPanesItem)
        paneMenu.addItem(.separator())
        let reopenItem = NSMenuItem(title: String(localized: "Reopen Closed Pane", bundle: L10n.bundle), action: #selector(reopenClosedPane), keyEquivalent: "")
        reopenItem.target = self
        applyShortcut(.reopenClosedPane, to: reopenItem)
        paneMenu.addItem(reopenItem)
        let paneMenuItem = NSMenuItem()
        paneMenuItem.submenu = paneMenu
        mainMenu.addItem(paneMenuItem)

        // Tab menu
        let tabMenu = NSMenu(title: String(localized: "Tab", bundle: L10n.bundle))
        let newTabItem = NSMenuItem(title: String(localized: "New Tab", bundle: L10n.bundle), action: #selector(newTab), keyEquivalent: "")
        newTabItem.target = self
        applyShortcut(.newTab, to: newTabItem)
        tabMenu.addItem(newTabItem)
        let newFBTabItem = NSMenuItem(title: String(localized: "New File Browser Tab", bundle: L10n.bundle), action: #selector(newFileBrowserTab), keyEquivalent: "")
        newFBTabItem.target = self
        applyShortcut(.newFileBrowserTab, to: newFBTabItem)
        tabMenu.addItem(newFBTabItem)
        let closeTabItem = NSMenuItem(title: String(localized: "Close Tab", bundle: L10n.bundle), action: #selector(closeTab), keyEquivalent: "")
        closeTabItem.target = self
        applyShortcut(.closeTab, to: closeTabItem)
        tabMenu.addItem(closeTabItem)
        tabMenu.addItem(.separator())
        let nextTabItem = NSMenuItem(title: String(localized: "Next Tab", bundle: L10n.bundle), action: #selector(nextTab), keyEquivalent: "")
        nextTabItem.target = self
        applyShortcut(.nextTab, to: nextTabItem)
        tabMenu.addItem(nextTabItem)
        let prevTabItem = NSMenuItem(title: String(localized: "Previous Tab", bundle: L10n.bundle), action: #selector(previousTab), keyEquivalent: "")
        prevTabItem.target = self
        applyShortcut(.previousTab, to: prevTabItem)
        tabMenu.addItem(prevTabItem)
        let tabMenuItem = NSMenuItem()
        tabMenuItem.submenu = tabMenu
        mainMenu.addItem(tabMenuItem)

        // Window menu
        let windowMenu = NSMenu(title: String(localized: "Window", bundle: L10n.bundle))
        windowMenu.addItem(withTitle: String(localized: "Minimize", bundle: L10n.bundle), action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m")
        windowMenu.addItem(withTitle: String(localized: "Zoom", bundle: L10n.bundle), action: #selector(NSWindow.performZoom(_:)), keyEquivalent: "")
        let windowMenuItem = NSMenuItem()
        windowMenuItem.submenu = windowMenu
        mainMenu.addItem(windowMenuItem)
        NSApp.windowsMenu = windowMenu

        NSApp.mainMenu = mainMenu
    }

    // MARK: - Menu Actions

    private var store: WorkspaceStore? {
        treemuxApp?.store
    }

    private var windowCommandContext: WindowCommandContext? {
        guard let window = NSApp.keyWindow else { return nil }
        return treemuxApp?.windowManager?.commandContext(for: window)
    }

    @objc private func openSettings() {
        treemuxApp?.showMainWindow()
        store?.showSettings = true
    }

    @objc private func quitAndTerminateAll() {
        terminateAllOnQuit = true
        NSApp.terminate(nil)
    }

    @objc private func openProject() {
        treemuxApp?.showMainWindow()
        store?.addWorkspaceFromOpenPanel()
    }

    @objc private func closePane() {
        windowCommandContext?.perform(.closePane)
    }

    @objc private func toggleSidebar() {
        NSApp.keyWindow?.firstResponder?.tryToPerform(
            #selector(NSSplitViewController.toggleSidebar(_:)),
            with: nil
        )
    }

    @objc private func toggleCommandPalette() {
        windowCommandContext?.perform(.commandPalette)
    }

    @objc private func splitHorizontal() {
        windowCommandContext?.perform(.splitHorizontal)
    }

    @objc private func splitVertical() {
        windowCommandContext?.perform(.splitVertical)
    }

    @objc private func splitBestFit() {
        windowCommandContext?.perform(.splitBestFit)
    }

    @objc private func splitLeft() {
        windowCommandContext?.perform(.splitLeft)
    }

    @objc private func splitUp() {
        windowCommandContext?.perform(.splitUp)
    }

    @objc private func balanceSplits() {
        windowCommandContext?.perform(.balanceSplits)
    }

    @objc private func movePaneToNewTab() {
        windowCommandContext?.perform(.movePaneToNewTab)
    }

    @objc private func closeOtherPanes() {
        windowCommandContext?.perform(.closeOtherPanes)
    }

    @objc private func focusNextPane() {
        windowCommandContext?.perform(.focusNextPane)
    }

    @objc private func focusPreviousPane() {
        windowCommandContext?.perform(.focusPreviousPane)
    }

    @objc private func zoomPane() {
        windowCommandContext?.perform(.zoomPane)
    }

    @objc private func reopenClosedPane() {
        windowCommandContext?.perform(.reopenClosedPane)
    }

    /// Dim "Reopen Closed Pane" while there is nothing left to reopen.
    func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        if menuItem.action == #selector(reopenClosedPane) {
            return ClosedPaneHistory.shared.canReopen
        }
        return true
    }

    @objc private func newTab() {
        windowCommandContext?.perform(.newTab)
    }

    @objc private func newFileBrowserTab() {
        windowCommandContext?.perform(.newFileBrowserTab)
    }

    @objc private func closeTab() {
        windowCommandContext?.perform(.closeTab)
    }

    @objc private func nextTab() {
        windowCommandContext?.perform(.nextTab)
    }

    @objc private func previousTab() {
        windowCommandContext?.perform(.previousTab)
    }

    @objc private func saveCurrentFile() {
        guard let controller = windowCommandContext?.activeFileBrowserController else { return }
        Task { try? await controller.saveCurrentFile() }
    }

    @objc private func terminalFontSizeIncrease() {
        adjustTerminalFontSizeOffset(by: +1)
    }

    @objc private func terminalFontSizeDecrease() {
        adjustTerminalFontSizeOffset(by: -1)
    }

    @objc private func terminalFontSizeReset() {
        applyTerminalFontSizeOffset(0)
    }

    private func adjustTerminalFontSizeOffset(by delta: Int) {
        guard let store else { return }
        let next = store.settings.terminal.fontSizeOffset + delta
        applyTerminalFontSizeOffset(next)
    }

    private func applyTerminalFontSizeOffset(_ value: Int) {
        guard let store else { return }
        var draft = store.settings
        draft.terminal.fontSizeOffset = TerminalSettings.clamp(value)
        guard draft.terminal != store.settings.terminal else { return }
        store.updateSettings(draft)
    }

    // MARK: - Updates

    private func configureUpdater(checkInBackground: Bool) {
        guard let settings = store?.settings.updates else { return }
        AppUpdaterController.shared.configure(
            automaticallyChecks: settings.automaticallyChecksForUpdates,
            automaticallyDownloads: settings.automaticallyDownloadsUpdates,
            checkInBackground: checkInBackground
        )
    }

    @objc private func checkForUpdates() {
        AppUpdaterController.shared.checkForUpdates()
    }
}
