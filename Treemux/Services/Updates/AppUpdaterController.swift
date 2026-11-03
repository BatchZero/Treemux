//
//  AppUpdaterController.swift
//  Treemux
//

import AppKit
import Foundation
import Sparkle

/// Internal (not private) so tests can drive the relaunch hooks directly.
@MainActor
final class SparkleUpdaterDelegate: NSObject, SPUUpdaterDelegate {
    nonisolated func feedURLString(for updater: SPUUpdater) -> String? {
        AppUpdaterController.resolveFeedURLString(infoDictionary: Bundle.main.infoDictionary)
    }

    /// How long to wait for open sheets to close before relaunching anyway.
    nonisolated static let sheetDismissalTimeout: TimeInterval = 2

    // Sparkle relaunches the app by sending it a quit Apple Event, and AppKit
    // drops that event while any window has a sheet attached (most often
    // Settings, where "Check for Updates…" lives). "Install and Relaunch"
    // therefore did nothing until the user closed the sheet by hand. Both
    // hooks below close the sheets first; Sparkle calls them on the main
    // thread.

    /// Runs on every "Install and Relaunch", including a retry after an
    /// earlier attempt was refused (Sparkle asks about postponing only once
    /// per update). Starts closing the sheets; the quit event comes from
    /// Sparkle's installer after another round of IPC, when they are gone.
    nonisolated func updaterShouldRelaunchApplication(_ updater: SPUUpdater) -> Bool {
        MainActor.assumeIsolated {
            SheetDismisser.dismissAll()
        }
        return true
    }

    /// First attempt: hold the relaunch until the sheets are actually gone.
    nonisolated func updater(
        _ updater: SPUUpdater,
        shouldPostponeRelaunchForUpdate item: SUAppcastItem,
        untilInvokingBlock installHandler: @escaping () -> Void
    ) -> Bool {
        MainActor.assumeIsolated {
            Self.postponeRelaunchUntilSheetsClose(resume: installHandler)
        }
    }

    /// Returns false (relaunch now) when no sheet is open. Otherwise closes
    /// the sheets, calls `resume` once they are gone (or after the timeout)
    /// and returns true. `windows` exists for tests.
    static func postponeRelaunchUntilSheetsClose(
        windows: (() -> [NSWindow])? = nil,
        timeout: TimeInterval = sheetDismissalTimeout,
        resume: @escaping () -> Void
    ) -> Bool {
        guard !SheetDismisser.attachedSheets(in: windows?() ?? NSApp.windows).isEmpty else { return false }
        SheetDismisser.dismissAll(in: windows, timeout: timeout) {
            resume()
        }
        return true
    }
}

@MainActor
final class AppUpdaterController {
    static let shared = AppUpdaterController()

    nonisolated static let repository = "BatchZero/Treemux"
    nonisolated static let feedURLInfoPlistKey = "SUFeedURL"
    nonisolated static let defaultFeedURLString =
        "https://raw.githubusercontent.com/\(repository)/stable/sparkle-feed.xml"

    private let delegate = SparkleUpdaterDelegate()
    private lazy var controller = SPUStandardUpdaterController(
        startingUpdater: true,
        updaterDelegate: delegate,
        userDriverDelegate: nil
    )

    func configure(
        automaticallyChecks: Bool,
        automaticallyDownloads: Bool,
        checkInBackground: Bool = false
    ) {
        let updater = controller.updater
        updater.automaticallyChecksForUpdates = automaticallyChecks
        updater.automaticallyDownloadsUpdates = automaticallyDownloads
        updater.updateCheckInterval = 3600

        if checkInBackground, automaticallyChecks {
            updater.checkForUpdatesInBackground()
        }
    }

    func checkForUpdates() {
        controller.updater.checkForUpdates()
    }

    nonisolated static func resolveFeedURLString(infoDictionary: [String: Any]?) -> String {
        guard
            let value = infoDictionary?[feedURLInfoPlistKey] as? String,
            !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        else {
            return defaultFeedURLString
        }
        return value
    }
}
