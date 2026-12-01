//
//  SessionCloseSimplificationTests.swift
//  TreemuxTests
//
//  D2 / D3 / D4 (handoff §5 W2): closing always terminates, no "background
//  sessions" UI, "Blank Window" never keeps processes alive, and leaked
//  daemon sessions are swept at launch.
//  D7 (2026-12-01, quit like Rex): quitting is a detach and never asks; the
//  daemon is asked to exit when nothing is left.
//

import XCTest
@testable import Treemux

@MainActor
final class SessionCloseSimplificationTests: XCTestCase {
    private func summary(id: UUID, alive: Bool, bound: Bool, createdAt: Date) -> SessionSummary {
        SessionSummary(
            sessionID: id,
            alive: alive,
            exitCode: nil,
            title: nil,
            workingDirectory: nil,
            backend: DaemonSpawnBackend(executable: "/bin/zsh", arguments: [], environment: [:], workingDirectory: nil, displayName: "zsh"),
            binding: bound ? DaemonSessionBinding(workspaceID: UUID(), worktreePath: "/tmp", tabID: UUID(), paneID: UUID()) : nil,
            attachedClients: 0,
            createdAt: createdAt,
            lastActivityAt: createdAt,
            pendingEventCount: 0,
            programStatus: nil,
            resume: nil
        )
    }

    // MARK: Leaked-session sweep

    func testLeakedSessionsAreAliveBoundOldUnreferencedAndUnattached() {
        let now = Date()
        let leaked = UUID(), referenced = UUID(), attached = UUID(), fresh = UUID(), cli = UUID(), dead = UUID()
        let list = [
            summary(id: leaked, alive: true, bound: true, createdAt: now.addingTimeInterval(-60)),
            summary(id: referenced, alive: true, bound: true, createdAt: now.addingTimeInterval(-60)),
            summary(id: attached, alive: true, bound: true, createdAt: now.addingTimeInterval(-60)),
            summary(id: fresh, alive: true, bound: true, createdAt: now.addingTimeInterval(1)),
            summary(id: cli, alive: true, bound: false, createdAt: now.addingTimeInterval(-60)),
            summary(id: dead, alive: false, bound: true, createdAt: now.addingTimeInterval(-60)),
        ]
        let result = SessionDaemonController.leakedSessions(
            in: list, referenced: [referenced], attached: [attached], launchedAt: now
        )
        XCTAssertEqual(result.map(\.sessionID), [leaked])
    }

    // MARK: Settings

    func testLegacyClosePaneBehaviorKeyIsIgnored() throws {
        let json = #"{"keepSessionsAlive": true, "closePaneBehavior": "keepInBackground"}"#.data(using: .utf8)!
        let settings = try JSONDecoder().decode(SessionSettings.self, from: json)
        XCTAssertTrue(settings.keepSessionsAlive)
        XCTAssertTrue(settings.keepRunningOnQuit)
    }

    /// D7 (quit like Rex): the one-time quit hint is gone; a settings file that
    /// still carries the flag loads without it.
    func testLegacyShowQuitHintKeyIsIgnored() throws {
        let json = #"{"keepRunningOnQuit": false, "showQuitHint": false}"#.data(using: .utf8)!
        let settings = try JSONDecoder().decode(SessionSettings.self, from: json)
        XCTAssertFalse(settings.keepRunningOnQuit)
        let encoded = try JSONEncoder().encode(settings)
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: encoded) as? [String: Any])
        XCTAssertNil(object["showQuitHint"], "the flag is not written back")
    }

    // MARK: Quit (D7: quitting is a detach, never a question)

    func testQuitKeepsSessionsWhenThePreferenceAndRestoreModeAllowIt() {
        let settings = SessionSettings()
        XCTAssertEqual(
            QuitSessionsPolicy.decide(settings: settings, daemonEnabled: true, restoreLastSession: true, terminateAllRequested: false),
            .leaveRunning
        )
    }

    func testQuitKillsAttachedSessionsWhenOffBlankWindowOrAskedTo() {
        var settings = SessionSettings()
        settings.keepRunningOnQuit = false
        XCTAssertEqual(
            QuitSessionsPolicy.decide(settings: settings, daemonEnabled: true, restoreLastSession: true, terminateAllRequested: false),
            .killAttached
        )
        // Blank-window mode has no layout to re-attach to: keeping alive would only hide the processes.
        settings.keepRunningOnQuit = true
        XCTAssertEqual(
            QuitSessionsPolicy.decide(settings: settings, daemonEnabled: true, restoreLastSession: false, terminateAllRequested: false),
            .killAttached
        )
        // "Quit and Terminate All" overrides the preference for this quit only.
        XCTAssertEqual(
            QuitSessionsPolicy.decide(settings: settings, daemonEnabled: true, restoreLastSession: true, terminateAllRequested: true),
            .killAttached
        )
    }

    func testQuitWithoutDaemonHasNothingToDecide() {
        XCTAssertEqual(
            QuitSessionsPolicy.decide(settings: SessionSettings(), daemonEnabled: false, restoreLastSession: true, terminateAllRequested: true),
            .daemonDisabled
        )
    }

    // MARK: Referenced sessions

    func testReferencedDaemonSessionIDsCoverActiveAndSavedWorktrees() {
        let ws = WorkspaceModel(name: "repo", kind: .repository, repositoryRoot: URL(fileURLWithPath: "/tmp/repo"))
        let activePane = UUID()
        let savedPane = UUID()
        ws.tabs = [WorkspaceTabStateRecord(
            title: "active", panes: [PaneSnapshot(id: activePane, backend: .localShell(LocalShellConfig.defaultShell()), workingDirectory: nil, sessionID: activePane)]
        )]
        // Move to another worktree (its default tab gets a session id) and back.
        ws.switchToWorktree("/tmp/repo/.worktrees/wt1")
        ws.tabs = [WorkspaceTabStateRecord(
            title: "saved", panes: [PaneSnapshot(id: savedPane, backend: .localShell(LocalShellConfig.defaultShell()), workingDirectory: nil, sessionID: savedPane)]
        )]
        ws.switchToWorktree("/tmp/repo")

        let ids = ws.referencedDaemonSessionIDs()
        XCTAssertTrue(ids.contains(activePane))
        XCTAssertTrue(ids.contains(savedPane))
        XCTAssertEqual(ids.count, 2)
    }

    // MARK: Blank window

    func testBlankWindowKeepsWorkspaceButStartsWithFreshTabs() {
        let ws = WorkspaceModel(name: "repo", kind: .repository, repositoryRoot: URL(fileURLWithPath: "/tmp/repo"))
        let sessionID = UUID()
        ws.tabs = [
            WorkspaceTabStateRecord(title: "one", panes: [PaneSnapshot(id: UUID(), backend: .localShell(LocalShellConfig.defaultShell()), workingDirectory: nil, sessionID: sessionID)]),
            WorkspaceTabStateRecord(title: "two", panes: []),
        ]
        let record = ws.toRecord()

        let restored = WorkspaceModel(from: record)
        XCTAssertEqual(restored.tabs.map(\.title), ["one", "two"])
        XCTAssertEqual(restored.referencedDaemonSessionIDs(), [sessionID])

        let blank = WorkspaceModel(from: record, restoreTabs: false)
        XCTAssertEqual(blank.tabs.count, 1, "a fresh default tab replaces the saved ones")
        XCTAssertTrue(blank.referencedDaemonSessionIDs().isEmpty, "blank window references no daemon session")
        XCTAssertEqual(blank.name, "repo")
    }
}
