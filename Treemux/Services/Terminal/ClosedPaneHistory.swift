//
//  ClosedPaneHistory.swift
//  Treemux
//

import Foundation
import Observation

/// One close that can still be undone: the tab as it was right before the
/// pane (or the whole tab) closed, plus the daemon sessions kept alive for it.
/// In memory only — never persisted, never re-attached on the next launch.
struct ClosedTabRecord {
    let id: UUID
    let workspaceID: UUID
    let worktreePath: String
    /// The tab the close happened in, as it was before the close.
    let tab: WorkspaceTabStateRecord
    /// The pane that closed; nil when the whole tab closed.
    let closedPaneID: UUID?
    /// Where the tab sat in the tab bar when it closed.
    let tabIndex: Int

    init(workspaceID: UUID, worktreePath: String, tab: WorkspaceTabStateRecord, closedPaneID: UUID?, tabIndex: Int) {
        self.id = UUID()
        self.workspaceID = workspaceID
        self.worktreePath = worktreePath
        self.tab = tab
        self.closedPaneID = closedPaneID
        self.tabIndex = tabIndex
    }

    /// The panes whose processes were kept alive: the closed pane, or every
    /// pane of a closed tab.
    var heldPanes: [PaneSnapshot] {
        guard let closedPaneID else { return tab.panes }
        return tab.panes.filter { $0.id == closedPaneID }
    }
}

/// Undo Close, the way Rex does it: a pane the user closes keeps its process
/// alive in the daemon for `holdDuration`, so the close can be taken back with
/// the pane where it was; after that the process is terminated exactly as the
/// close would have done at once. Nothing is asked before the close.
@MainActor
@Observable
final class ClosedPaneHistory {
    struct Entry: Identifiable {
        let record: ClosedTabRecord
        /// Daemon sessions released (not killed) on close. They end when the
        /// entry expires, is dropped, or the app quits.
        let heldSessionIDs: Set<UUID>
        var id: UUID { record.id }
    }

    static let shared = ClosedPaneHistory()
    /// How long a close stays undoable (Rex keeps a closed block for about a minute).
    static let holdDuration: TimeInterval = 60
    static let maxEntries = 10

    /// Undoable closes, oldest first; "reopen" takes the last.
    private(set) var entries: [Entry] = []

    // Test seams.
    @ObservationIgnored var scheduleExpiry: (_ delay: TimeInterval, _ work: @escaping @MainActor () -> Void) -> Void = { delay, work in
        Task {
            try? await Task.sleep(for: .seconds(delay))
            work()
        }
    }
    @ObservationIgnored var isSessionAlive: (UUID) -> Bool = { SessionDaemonController.shared.isSessionAlive($0) }
    @ObservationIgnored var killSession: (UUID) -> Void = { id in
        Task { await SessionDaemonController.shared.kill(id) }
    }
    @ObservationIgnored var killSessionsSync: ([UUID]) -> Void = { SessionDaemonController.shared.killSync($0) }

    /// Closing can only be held for processes the daemon owns: any other
    /// process ends with its pane.
    var isHoldingEnabled: Bool { SessionDaemonController.shared.configuration.enabled }

    var canReopen: Bool {
        entries.contains { $0.heldSessionIDs.contains(where: isSessionAlive) }
    }

    /// Records a close. `heldSessionIDs` are the daemon sessions that were
    /// released for it; nothing is recorded when there are none.
    func record(_ record: ClosedTabRecord, heldSessionIDs: Set<UUID>) {
        guard !heldSessionIDs.isEmpty else { return }
        let entry = Entry(record: record, heldSessionIDs: heldSessionIDs)
        entries.append(entry)
        while entries.count > Self.maxEntries {
            end(entries.removeFirst())
        }
        let id = entry.id
        scheduleExpiry(Self.holdDuration) { [weak self] in self?.expire(id) }
    }

    /// Reopens the most recent close that still can be, through `reopen`.
    /// Closes it passes over (every process already ended, or `reopen`
    /// refused) are dropped and their processes ended.
    @discardableResult
    func reopenLast(_ reopen: (ClosedTabRecord) -> Bool) -> Bool {
        while let entry = entries.popLast() {
            guard entry.heldSessionIDs.contains(where: isSessionAlive), reopen(entry.record) else {
                end(entry)
                continue
            }
            return true
        }
        return false
    }

    /// Ends every held process at once: the quit path, where the undo window
    /// closes with the app (Rex: leaving the session frees the held blocks).
    func terminateHeld() {
        let all = entries.flatMap(\.heldSessionIDs)
        entries.removeAll()
        guard !all.isEmpty else { return }
        killSessionsSync(Array(all))
    }

    private func expire(_ id: UUID) {
        guard let index = entries.firstIndex(where: { $0.id == id }) else { return }
        end(entries.remove(at: index))
    }

    /// Ends the processes an entry kept alive once it can no longer be undone.
    private func end(_ entry: Entry) {
        for sessionID in entry.heldSessionIDs {
            killSession(sessionID)
        }
    }
}
