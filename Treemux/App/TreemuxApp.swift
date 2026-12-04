//
//  TreemuxApp.swift
//  Treemux
//

import AppKit
import SwiftUI

/// Application orchestrator that owns the store and manages windows.
@MainActor
final class TreemuxApp {
    private(set) var windowManager: WindowManager?

    /// Invoked right before presenting or restoring the main window so
    /// `AppVisibilityController` can switch back to `.regular` first.
    var onBeforeShowMainWindow: (() -> Void)?

    /// The central workspace store, accessible after launch.
    var store: WorkspaceStore? { windowManager?.store }

    /// Initializes the store, creates the main window, restores any torn-off
    /// child windows from the previous session, and shows them.
    func launch() {
        let store = WorkspaceStore()
        let mgr = WindowManager(store: store)
        self.windowManager = mgr
        AgentActivityCoordinator.shared.onEnsureMainWindowVisible = { [weak self] in
            self?.showMainWindow()
        }
        // Request system notification authorization on launch when notifications
        // are enabled so first-run agent completions can alert immediately without
        // requiring a detour into Settings.
        if !DaemonLauncher.isRunningUnderTests, store.settings.notifications.anyEnabled {
            Task {
                await UserNotificationService.shared.requestAuthorizationIfNeeded()
            }
        }
        // Materialize the selected workspace's active-tab controller before the
        // main window's first body: views only read existing controllers
        // (creating one in `body` mutates observed state mid-update and crashes
        // AttributeGraph), so without this the terminal would show up one
        // update late. The store has configured the session daemon by now.
        _ = store.selectedWorkspace?.sessionController
        mgr.launchMain()
        // Workspace records load synchronously, but local git worktrees are
        // discovered asynchronously. Restore only after that discovery so a
        // valid persisted worktree ref is not mistaken for stale state.
        Task { [weak store, weak mgr] in
            guard let store, let mgr else { return }
            await store.waitForInitialWorkspaceRefresh()
            // Skip restoring children if the user already closed the main window.
            guard mgr.mainWindowContext != nil else { return }
            mgr.restoreChildWindows()
        }
    }

    /// Persists workspace state before the application terminates.
    func shutdown() {
        windowManager?.store.saveWorkspaceState()      // capture latest live tab state + clear caches
        windowManager?.store.flushPendingPersistence() // synchronous final write of both files
    }

    /// Called when the main window is about to close. Closes any detached
    /// child windows and leaves Treemux running in the background.
    func handleMainWindowWillClose() {
        windowManager?.handleMainWindowWillClose()
    }

    /// Restores or brings the main window to the front and activates Treemux.
    func showMainWindow() {
        onBeforeShowMainWindow?()
        windowManager?.showMainWindow()
        NSApp.activate(ignoringOtherApps: true)
    }

    /// Rebuilds the main window when no windows are currently open.
    func ensureMainWindowAfterCascadeIfNeeded() {
        windowManager?.recoverMainWindowIfCancelled()
    }
}
