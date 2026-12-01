//
//  ClosedPaneHistoryTests.swift
//  TreemuxTests
//
//  Undo Close (D6): a close is held for a minute, reopens newest first, and
//  its process ends when the hold expires, is passed over, or the app quits.
//

import XCTest
@testable import Treemux

@MainActor
final class ClosedPaneHistoryTests: XCTestCase {
    private var history: ClosedPaneHistory!
    private var alive: Set<UUID> = []
    private var killed: [UUID] = []
    private var killedSync: [UUID] = []
    private var scheduled: [(delay: TimeInterval, work: () -> Void)] = []

    override func setUp() async throws {
        history = ClosedPaneHistory()
        history.isSessionAlive = { [weak self] in self?.alive.contains($0) ?? false }
        history.killSession = { [weak self] in self?.killed.append($0) }
        history.killSessionsSync = { [weak self] in self?.killedSync += $0 }
        history.scheduleExpiry = { [weak self] delay, work in self?.scheduled.append((delay, work)) }
    }

    /// A single-pane tab; `pane` defaults to that pane.
    private func record() -> (ClosedTabRecord, UUID) {
        let tab = WorkspaceTabStateRecord.makeDefault(workingDirectory: "/tmp")
        let pane = tab.panes[0]
        return (
            ClosedTabRecord(workspaceID: UUID(), worktreePath: "/tmp", tab: tab, closedPaneID: pane.id, tabIndex: 0),
            UUID()
        )
    }

    @discardableResult
    private func recordAndHold() -> (ClosedTabRecord, UUID) {
        let (record, session) = record()
        alive.insert(session)
        history.record(record, heldSessionIDs: [session])
        return (record, session)
    }

    func testNothingIsRecordedWithoutAHeldProcess() {
        let (record, _) = record()
        history.record(record, heldSessionIDs: [])
        XCTAssertTrue(history.entries.isEmpty)
        XCTAssertFalse(history.canReopen)
        XCTAssertTrue(scheduled.isEmpty, "no expiry timer for a final close")
    }

    func testReopenTakesTheNewestCloseFirst() {
        let (older, olderSession) = recordAndHold()
        let (newer, newerSession) = recordAndHold()
        XCTAssertTrue(history.canReopen)

        var reopened: [ClosedTabRecord] = []
        XCTAssertTrue(history.reopenLast { reopened.append($0); return true })
        XCTAssertTrue(history.reopenLast { reopened.append($0); return true })
        XCTAssertFalse(history.reopenLast { _ in true }, "the stack is empty")
        XCTAssertFalse(history.canReopen)

        XCTAssertEqual(reopened.map(\.id), [newer.id, older.id])
        XCTAssertTrue(killed.isEmpty, "reopened closes keep their processes")
        XCTAssertTrue(alive.contains(olderSession) && alive.contains(newerSession))
    }

    func testACloseWhoseProcessEndedIsPassedOver() {
        let (gone, goneSession) = recordAndHold()
        let (live, _) = recordAndHold()
        alive.remove(goneSession)

        var reopened: [UUID] = []
        XCTAssertTrue(history.reopenLast { reopened.append($0.id); return true })
        XCTAssertEqual(reopened, [live.id], "the newest close wins; the dead one below it is not reached yet")
        XCTAssertTrue(killed.isEmpty, "the dead close still waits for its own expiry")

        XCTAssertFalse(history.reopenLast { _ in true }, "nothing left to reopen")
        XCTAssertEqual(killed, [goneSession], "the dead close is passed over and its leftover ended")
        XCTAssertFalse(history.canReopen)
        XCTAssertEqual(gone.closedPaneID, gone.tab.panes[0].id)
    }

    func testExpiryEndsTheHeldProcessAfterTheHoldDuration() {
        let (_, session) = recordAndHold()
        XCTAssertEqual(scheduled.map(\.delay), [ClosedPaneHistory.holdDuration])

        scheduled[0].work()
        XCTAssertTrue(history.entries.isEmpty)
        XCTAssertEqual(killed, [session])
        XCTAssertFalse(history.canReopen)
    }

    func testExpiryAfterAReopenEndsNothing() {
        recordAndHold()
        XCTAssertTrue(history.reopenLast { _ in true })

        scheduled[0].work()
        XCTAssertTrue(killed.isEmpty, "the reopened process belongs to its pane again")
    }

    func testHistoryIsCappedAndDropsTheOldest() {
        var sessions: [UUID] = []
        for _ in 0..<(ClosedPaneHistory.maxEntries + 2) {
            let (_, session) = recordAndHold()
            sessions.append(session)
        }
        XCTAssertEqual(history.entries.count, ClosedPaneHistory.maxEntries)
        XCTAssertEqual(killed, Array(sessions.prefix(2)), "the two oldest closes were ended")
    }

    func testARefusedReopenEndsTheProcess() {
        let (_, session) = recordAndHold()
        XCTAssertFalse(history.reopenLast { _ in false })
        XCTAssertEqual(killed, [session], "a close that cannot be placed is not left running")
        XCTAssertTrue(history.entries.isEmpty)
    }

    func testQuitEndsEveryHeldProcessAtOnce() {
        let (_, first) = recordAndHold()
        let (_, second) = recordAndHold()
        history.terminateHeld()
        XCTAssertEqual(Set(killedSync), [first, second])
        XCTAssertTrue(history.entries.isEmpty)
        XCTAssertFalse(history.canReopen)
    }

    func testHeldPanesCoverTheClosedPaneOrTheWholeTab() {
        let (paneRecord, _) = record()
        XCTAssertEqual(paneRecord.heldPanes.map(\.id), [paneRecord.closedPaneID!])
        let tabRecord = ClosedTabRecord(
            workspaceID: paneRecord.workspaceID, worktreePath: "/tmp",
            tab: paneRecord.tab, closedPaneID: nil, tabIndex: 0
        )
        XCTAssertEqual(tabRecord.heldPanes.map(\.id), paneRecord.tab.panes.map(\.id))
    }
}
