//
//  SheetDismisser.swift
//  Treemux
//

import AppKit

/// Closes every sheet attached to the app's windows so the app can quit.
///
/// AppKit refuses to terminate while any window has a sheet attached: the
/// quit Apple Event (and `NSApp.terminate(_:)`) returns without consulting
/// `applicationShouldTerminate`, and the request is dropped rather than
/// queued. Sparkle relaunches the app with exactly such a quit event, so
/// "Install and Relaunch" silently did nothing while Settings (or any other
/// sheet) was open.
///
/// `NSWindow.endSheet(_:)` does not help with SwiftUI sheets: SwiftUI shows
/// the sheet again on its next update because the presenting binding is
/// still true. Each sheet is instead closed the way an Esc key press closes
/// it, so SwiftUI resets its binding and alerts run their cancel action.
@MainActor
enum SheetDismisser {
    /// A sheet still attached this long after it was asked to close is asked
    /// again, this time with `cancelOperation(_:)` directly.
    static let retryInterval: TimeInterval = 1

    /// When each sheet was last asked to close. A sheet stays attached while
    /// its close animation runs, and asking again during that time would run
    /// an alert's cancel action twice. Weak keys, so closed sheets drop out.
    private static let lastRequests = NSMapTable<NSWindow, NSDate>.weakToStrongObjects()

    /// Every attached sheet, nested sheets before the sheet they sit on.
    static func attachedSheets(in windows: [NSWindow]) -> [NSWindow] {
        var result: [NSWindow] = []
        for window in windows where window.sheetParent == nil {
            var chain: [NSWindow] = []
            var current = window.attachedSheet
            while let sheet = current {
                chain.append(sheet)
                current = sheet.attachedSheet
            }
            result.append(contentsOf: chain.reversed())
        }
        return result
    }

    /// Asks every attached sheet to close, deepest first, and returns at
    /// once; sheets go away when their close animation finishes.
    static func dismissAll(in windows: [NSWindow]? = nil) {
        let now = Date()
        for sheet in attachedSheets(in: windows ?? NSApp.windows) {
            if let last = lastRequests.object(forKey: sheet) as Date? {
                guard now.timeIntervalSince(last) >= retryInterval else { continue }
                // The Esc key equivalent was taken without closing the sheet.
                lastRequests.setObject(now as NSDate, forKey: sheet)
                sheet.cancelOperation(nil)
            } else {
                lastRequests.setObject(now as NSDate, forKey: sheet)
                closeAsIfEscapePressed(sheet)
            }
        }
    }

    /// Closes all sheets, then calls `completion` once none is attached, or
    /// after `timeout` if one refuses to close. Sheets that appear while
    /// waiting (a queued sheet, a new alert) are closed too.
    static func dismissAll(
        in windows: (() -> [NSWindow])? = nil,
        timeout: TimeInterval,
        pollInterval: TimeInterval = 0.05,
        completion: @escaping @MainActor () -> Void
    ) {
        let deadline = Date().addingTimeInterval(timeout)
        func poll() {
            let current = windows?() ?? NSApp.windows
            if attachedSheets(in: current).isEmpty || Date() >= deadline {
                completion()
                return
            }
            dismissAll(in: current)
            DispatchQueue.main.asyncAfter(deadline: .now() + pollInterval) {
                MainActor.assumeIsolated { poll() }
            }
        }
        poll()
    }

    /// Sends `sheet` what a real Esc key press sends: the key-equivalent pass
    /// first, so a `.cancelAction` button runs its own action (Settings
    /// reverts its theme preview there), then `cancelOperation(_:)`, which
    /// SwiftUI sheets and alerts handle by dismissing themselves. Both go to
    /// the sheet window itself; routed through a focused text view, the
    /// cancel would end editing instead of closing the sheet.
    private static func closeAsIfEscapePressed(_ sheet: NSWindow) {
        if let escape = NSEvent.keyEvent(
            with: .keyDown,
            location: .zero,
            modifierFlags: [],
            timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: sheet.windowNumber,
            context: nil,
            characters: "\u{1b}",
            charactersIgnoringModifiers: "\u{1b}",
            isARepeat: false,
            keyCode: 53
        ), sheet.performKeyEquivalent(with: escape) {
            return
        }
        sheet.cancelOperation(nil)
    }
}
