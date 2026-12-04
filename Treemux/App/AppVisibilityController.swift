//
//  AppVisibilityController.swift
//  Treemux
//

import AppKit
import Foundation

/// Pure policy mapping `AppIconVisibility` + open-window state to the macOS
/// activation policy (Dock icon) and menu bar status-item visibility.
enum AppVisibilityPolicy {
    /// Returns `.accessory` (hidden from Dock) only when the user chose
    /// `.menuBarOnly` and all windows are closed; `.regular` otherwise.
    static func activationPolicy(
        for visibility: AppIconVisibility,
        hasOpenWindows: Bool
    ) -> NSApplication.ActivationPolicy {
        switch visibility {
        case .menuBarOnly:
            return hasOpenWindows ? .regular : .accessory
        case .dockAndMenuBar, .dockOnly:
            return .regular
        }
    }

    /// Whether the top macOS menu bar status item should be shown.
    static func showsMenuBarItem(for visibility: AppIconVisibility) -> Bool {
        switch visibility {
        case .menuBarOnly, .dockAndMenuBar:
            return true
        case .dockOnly:
            return false
        }
    }
}

/// Coordinates the Dock icon (`NSApplication.ActivationPolicy`) and the top
/// macOS menu bar status item according to `AppSettings.appIconVisibility` and
/// whether any Treemux window is currently open.
@MainActor
final class AppVisibilityController {
    private(set) var visibility: AppIconVisibility
    private(set) var hasOpenWindows: Bool
    private(set) var appliedActivationPolicy: NSApplication.ActivationPolicy?
    private(set) var isMenuBarVisible: Bool?

    private let applyActivationPolicy: (NSApplication.ActivationPolicy) -> Void
    private let applyMenuBarVisibility: (Bool) -> Void

    init(
        visibility: AppIconVisibility,
        hasOpenWindows: Bool,
        applyActivationPolicy: @escaping (NSApplication.ActivationPolicy) -> Void = { policy in
            guard !DaemonLauncher.isRunningUnderTests else { return }
            NSApp.setActivationPolicy(policy)
        },
        applyMenuBarVisibility: @escaping (Bool) -> Void
    ) {
        self.visibility = visibility
        self.hasOpenWindows = hasOpenWindows
        self.applyActivationPolicy = applyActivationPolicy
        self.applyMenuBarVisibility = applyMenuBarVisibility
        reconcile()
    }

    func setVisibility(_ newVisibility: AppIconVisibility) {
        visibility = newVisibility
        reconcile()
    }

    func setHasOpenWindows(_ open: Bool) {
        hasOpenWindows = open
        reconcile()
    }

    /// Switches to `.regular` ahead of bringing a window forward so macOS
    /// shows the Dock icon and activates the app menu bar cleanly.
    func prepareForWindowPresentation() {
        hasOpenWindows = true
        reconcile()
    }

    private func reconcile() {
        let wantsMenuBar = AppVisibilityPolicy.showsMenuBarItem(for: visibility)
        if isMenuBarVisible != wantsMenuBar {
            isMenuBarVisible = wantsMenuBar
            applyMenuBarVisibility(wantsMenuBar)
        }

        let targetPolicy = AppVisibilityPolicy.activationPolicy(
            for: visibility,
            hasOpenWindows: hasOpenWindows
        )
        if appliedActivationPolicy != targetPolicy {
            appliedActivationPolicy = targetPolicy
            applyActivationPolicy(targetPolicy)
        }
    }
}
