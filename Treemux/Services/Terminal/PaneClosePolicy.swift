//
//  PaneClosePolicy.swift
//  Treemux
//

import AppKit
import Foundation

/// How a pane close is resolved for a daemon-managed session.
enum PaneCloseDecision: Equatable {
    case terminate
    case keepInBackground
    case ask
}

/// Pure decision table for closing panes / tabs (unit-testable).
enum PaneClosePolicy {
    /// `needsConfirmation`: a program other than the shell is in the foreground
    /// (libghostty's `needs_confirm_quit`). `daemonManaged`: the process is owned
    /// by the daemon, i.e. it *can* survive the pane being closed.
    static func decision(
        needsConfirmation: Bool,
        daemonManaged: Bool,
        behavior: PaneCloseBehavior
    ) -> PaneCloseDecision {
        guard daemonManaged else { return .terminate }
        switch behavior {
        case .terminate: return .terminate
        case .keepInBackground: return .keepInBackground
        case .ask: return needsConfirmation ? .ask : .terminate
        }
    }

    /// Aggregates several panes (tab close): ask if any pane would ask.
    static func decision(
        panes: [(needsConfirmation: Bool, daemonManaged: Bool)],
        behavior: PaneCloseBehavior
    ) -> PaneCloseDecision {
        let decisions = panes.map {
            decision(needsConfirmation: $0.needsConfirmation, daemonManaged: $0.daemonManaged, behavior: behavior)
        }
        if decisions.contains(.ask) { return .ask }
        if decisions.contains(.keepInBackground) { return .keepInBackground }
        return .terminate
    }
}

/// Modal prompt shown when closing panes whose processes would keep running.
/// Follows the existing `NSAlert.runModal()` convention used for unsaved files.
enum PaneCloseChoice: Equatable {
    case terminate
    case keepInBackground
    case cancel
}

@MainActor
enum PaneClosePrompt {
    static func present(runningCount: Int, isTab: Bool) -> PaneCloseChoice {
        let alert = NSAlert()
        alert.alertStyle = .warning
        let format = isTab
            ? String(localized: "This tab has %lld running session(s).")
            : String(localized: "This pane has %lld running program(s).")
        alert.messageText = String.localizedStringWithFormat(format, runningCount)
        alert.informativeText = String(localized: "Keep them running in the background to re-attach later from the sidebar, or terminate them now.")
        alert.addButton(withTitle: String(localized: "Keep in Background"))
        alert.addButton(withTitle: String(localized: "Terminate"))
        alert.addButton(withTitle: String(localized: "Cancel"))
        alert.buttons[2].keyEquivalent = "\\r"
        switch alert.runModal() {
        case .alertFirstButtonReturn: return .keepInBackground
        case .alertSecondButtonReturn: return .terminate
        default: return .cancel
        }
    }
}
