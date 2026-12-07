//
//  SidebarActivityIndicatorTests.swift
//  TreemuxTests
//

import AppKit
import SwiftUI
import XCTest
@testable import Treemux

@MainActor
final class SidebarActivityIndicatorTests: XCTestCase {

    // MARK: - Fixtures

    private func makeDaemonSummary(
        id: UUID,
        alive: Bool = true,
        worktreePath: String = "/srv/repo",
        programState: AgentState? = nil
    ) -> SessionSummary {
        let snapshot: ProgramStatusSnapshot? = programState.map { state in
            ProgramStatusSnapshot(records: [
                ProgramStatusRecord(state: state, id: "", app: "claude-code", since: Date()),
            ])
        }
        return SessionSummary(
            sessionID: id,
            alive: alive,
            exitCode: alive ? nil : 0,
            title: "zsh",
            workingDirectory: worktreePath,
            backend: DaemonSpawnBackend(
                executable: "/bin/zsh",
                arguments: [],
                environment: [:],
                workingDirectory: worktreePath,
                displayName: "zsh"
            ),
            binding: nil,
            attachedClients: 0,
            createdAt: Date(),
            lastActivityAt: Date(),
            pendingEventCount: 0,
            programStatus: snapshot,
            resume: nil
        )
    }

    private func makeRestoredWorkspace(
        repoPath: String = "/srv/repo",
        worktreeDaemonIDs: [String: [UUID]]
    ) -> WorkspaceModel {
        let states: [WorktreeSessionStateRecord] = worktreeDaemonIDs.map { path, sessionIDs in
            let tabs = sessionIDs.enumerated().map { index, daemonID -> WorkspaceTabStateRecord in
                let paneID = UUID()
                return WorkspaceTabStateRecord(
                    title: "Tab \(index + 1)",
                    kind: .terminal,
                    layout: .pane(PaneLeaf(paneID: paneID)),
                    panes: [
                        PaneSnapshot(
                            id: paneID,
                            backend: .localShell(LocalShellConfig(shellPath: "/bin/zsh", arguments: [])),
                            workingDirectory: path,
                            sessionID: daemonID
                        ),
                    ],
                    focusedPaneID: paneID
                )
            }
            return WorktreeSessionStateRecord(
                worktreePath: path,
                branch: URL(fileURLWithPath: path).lastPathComponent,
                tabs: tabs,
                selectedTabID: tabs.first?.id
            )
        }
        let record = WorkspaceRecord(
            id: UUID(),
            kind: .repository,
            name: "repo",
            repositoryPath: repoPath,
            isPinned: false,
            isArchived: false,
            sshTarget: nil,
            worktreeStates: states,
            worktreeOrder: nil,
            workspaceIcon: nil,
            worktreeIconOverrides: nil
        )
        let ws = WorkspaceModel(from: record, restoreTabs: true)
        ws.worktrees = worktreeDaemonIDs.keys.sorted().enumerated().map { index, path in
            let url = URL(fileURLWithPath: path)
            return WorktreeModel(
                id: WorktreeModel.stableID(for: url),
                path: url,
                branch: index == 0 ? "main" : "wt-\(index)",
                headCommit: nil,
                isMainWorktree: index == 0
            )
        }
        return ws
    }

    // MARK: - Priority & Visual Semantics

    func testIndicatorPriorityOrdering() {
        let ordered: [SidebarIconActivityIndicator] = [
            .none,
            .backgroundSession,
            .sessionRunning,
            .working,
            .attention(.longCommand),
            .attention(.done),
            .attention(.error),
            .attention(.blocked),
        ]
        for index in 0..<(ordered.count - 1) {
            let lower = ordered[index]
            let higher = ordered[index + 1]
            XCTAssertLessThan(lower.priority, higher.priority)
            XCTAssertEqual(lower.merged(with: higher), higher)
            XCTAssertEqual(higher.merged(with: lower), higher)
        }
    }

    func testBadgeStyleAndPulseModes() {
        XCTAssertEqual(SidebarIconActivityIndicator.backgroundSession.badgeStyle, .hollow)
        XCTAssertEqual(SidebarIconActivityIndicator.sessionRunning.badgeStyle, .solid)
        XCTAssertEqual(SidebarIconActivityIndicator.working.badgeStyle, .solid)
        XCTAssertEqual(SidebarIconActivityIndicator.attention(.blocked).badgeStyle, .solid)
        XCTAssertEqual(SidebarIconActivityIndicator.attention(.error).badgeStyle, .solid)
        XCTAssertEqual(SidebarIconActivityIndicator.attention(.done).badgeStyle, .solid)

        XCTAssertEqual(SidebarIconActivityIndicator.none.pulseMode(isAnimated: true), .staticDot)
        XCTAssertEqual(SidebarIconActivityIndicator.backgroundSession.pulseMode(isAnimated: true), .staticDot)
        XCTAssertEqual(SidebarIconActivityIndicator.sessionRunning.pulseMode(isAnimated: true), .staticDot)
        XCTAssertEqual(SidebarIconActivityIndicator.working.pulseMode(isAnimated: true), .working)
        XCTAssertEqual(SidebarIconActivityIndicator.working.pulseMode(isAnimated: false), .staticDot)
        XCTAssertEqual(SidebarIconActivityIndicator.attention(.blocked).pulseMode(isAnimated: true), .attention)
        XCTAssertEqual(SidebarIconActivityIndicator.attention(.blocked).pulseMode(isAnimated: false), .staticDot)
        XCTAssertEqual(SidebarIconActivityIndicator.attention(.error).pulseMode(isAnimated: true), .staticDot)
        XCTAssertEqual(SidebarIconActivityIndicator.attention(.done).pulseMode(isAnimated: true), .staticDot)
    }

    func testBadgeColorsResolveAcrossAllBuiltInThemes() {
        for preset in ThemePreset.allCases {
            for appearance in [AppearanceMode.light, .dark] {
                let theme = ThemeManager(
                    appearance: appearance,
                    preset: preset,
                    systemAppearance: NSAppearance(named: appearance == .dark ? .darkAqua : .aqua)
                )
                XCTAssertEqual(SidebarIconActivityIndicator.none.badgeColor(theme: theme), .clear)
                XCTAssertEqual(SidebarIconActivityIndicator.backgroundSession.badgeColor(theme: theme), theme.textSecondary)
                XCTAssertEqual(SidebarIconActivityIndicator.sessionRunning.badgeColor(theme: theme), theme.textSecondary)
                XCTAssertEqual(SidebarIconActivityIndicator.working.badgeColor(theme: theme), theme.accentColor)
                XCTAssertEqual(SidebarIconActivityIndicator.attention(.done).badgeColor(theme: theme), theme.successColor)
                XCTAssertEqual(SidebarIconActivityIndicator.attention(.error).badgeColor(theme: theme), theme.dangerColor)
                XCTAssertEqual(SidebarIconActivityIndicator.attention(.blocked).badgeColor(theme: theme), theme.warningColor)
            }
        }
    }

    // MARK: - Background Daemon Discovery

    func testUnvisitedBackgroundDaemonSessionsShowHollowIndicatorAndCounts() {
        let mainPath = "/srv/repo"
        let wtPath = "/srv/repo/.worktrees/feat"
        let s1 = UUID()
        let s2 = UUID()
        let deadID = UUID()

        let ws = makeRestoredWorkspace(worktreeDaemonIDs: [
            mainPath: [deadID],
            wtPath: [s1, s2],
        ])

        let daemonSessions: [UUID: SessionSummary] = [
            deadID: makeDaemonSummary(id: deadID, alive: false, worktreePath: mainPath),
            s1: makeDaemonSummary(id: s1, alive: true, worktreePath: wtPath),
            s2: makeDaemonSummary(id: s2, alive: true, worktreePath: wtPath),
        ]

        // Main worktree only has an exited ghost record -> .none.
        let mainSummary = ws.sidebarActivitySummary(forWorktreePath: mainPath, daemonSessions: daemonSessions, unattachedAttention: [:])
        XCTAssertEqual(mainSummary, .empty)

        // Feature worktree has 2 alive background daemon sessions -> .backgroundSession with count 2.
        let wtSummary = ws.sidebarActivitySummary(forWorktreePath: wtPath, daemonSessions: daemonSessions, unattachedAttention: [:])
        XCTAssertEqual(wtSummary.indicator, .backgroundSession)
        XCTAssertEqual(wtSummary.activeSessionCount, 0)
        XCTAssertEqual(wtSummary.backgroundSessionCount, 2)

        // Parent workspace aggregates across all worktrees.
        let wsSummary = ws.sidebarActivitySummary(daemonSessions: daemonSessions, unattachedAttention: [:])
        XCTAssertEqual(wsSummary.indicator, .backgroundSession)
        XCTAssertEqual(wsSummary.activeSessionCount, 0)
        XCTAssertEqual(wsSummary.backgroundSessionCount, 2)
    }

    func testBackgroundDaemonProgramStatusElevatesIndicator() {
        let path = "/srv/repo"
        let sessionID = UUID()
        let ws = makeRestoredWorkspace(worktreeDaemonIDs: [path: [sessionID]])

        let cases: [(AgentState, SidebarIconActivityIndicator)] = [
            (.idle, .backgroundSession),
            (.working, .working),
            (.done, .attention(.done)),
            (.error, .attention(.error)),
            (.blocked, .attention(.blocked)),
        ]
        for (state, expected) in cases {
            let daemonSessions = [
                sessionID: makeDaemonSummary(id: sessionID, alive: true, worktreePath: path, programState: state),
            ]
            let summary = ws.sidebarActivitySummary(forWorktreePath: path, daemonSessions: daemonSessions, unattachedAttention: [:])
            XCTAssertEqual(summary.indicator, expected, "unexpected indicator for background state \(state)")
            XCTAssertEqual(summary.backgroundSessionCount, 1)
        }
    }

    func testUnattachedDaemonEventsTrackAndClearAttention() {
        let daemon = SessionDaemonController.shared
        defer { daemon.applySessions([]) }

        let sessionID = UUID()
        daemon.applySessions([makeDaemonSummary(id: sessionID, alive: true)])

        // Bell raises .done on an unattached session.
        daemon.handleEvent(DaemonEventMessage(type: .bell, timestamp: Date(), sessionID: sessionID))
        XCTAssertEqual(daemon.unattachedAttention[sessionID], .done)

        // Permission notification escalates to .blocked.
        daemon.handleEvent(DaemonEventMessage(
            type: .notify,
            timestamp: Date(),
            sessionID: sessionID,
            title: "Claude Code",
            body: "Needs your permission to run command"
        ))
        XCTAssertEqual(daemon.unattachedAttention[sessionID], .blocked)

        // Lower-priority bell does not downgrade .blocked.
        daemon.handleEvent(DaemonEventMessage(type: .bell, timestamp: Date(), sessionID: sessionID))
        XCTAssertEqual(daemon.unattachedAttention[sessionID], .blocked)

        // Starting a new working turn via OSC 7501 clears stale unattached attention.
        daemon.handleEvent(DaemonEventMessage(
            type: .programStatus,
            timestamp: Date(),
            sessionID: sessionID,
            programStatus: ProgramStatusSnapshot(records: [
                ProgramStatusRecord(state: .working, id: "", app: "claude-code", since: Date()),
            ])
        ))
        XCTAssertNil(daemon.unattachedAttention[sessionID])

        // Exited session also clears unattached attention.
        daemon.handleEvent(DaemonEventMessage(type: .bell, timestamp: Date(), sessionID: sessionID))
        XCTAssertEqual(daemon.unattachedAttention[sessionID], .done)
        daemon.handleEvent(DaemonEventMessage(type: .exited, timestamp: Date(), sessionID: sessionID, exitCode: 0))
        XCTAssertNil(daemon.unattachedAttention[sessionID])
    }

    // MARK: - Opened Sessions & Aggregation

    func testOpenedIdleSessionIsSessionRunningAndBeatsBackgroundSession() throws {
        let mainPath = "/srv/repo"
        let wtPath = "/srv/repo/.worktrees/feat"
        let bgID = UUID()

        let ws = makeRestoredWorkspace(worktreeDaemonIDs: [
            mainPath: [],
            wtPath: [bgID],
        ])
        defer { ws.terminateAllSessions() }

        let daemonSessions = [bgID: makeDaemonSummary(id: bgID, alive: true, worktreePath: wtPath)]

        // Initially only background session exists.
        XCTAssertEqual(
            ws.sidebarActivitySummary(daemonSessions: daemonSessions, unattachedAttention: [:]).indicator,
            .backgroundSession
        )

        // Open a live terminal in mainPath (idle shell -> .sessionRunning, NOT .working).
        _ = try XCTUnwrap(ws.sessionController(forWorktreePathReadOnly: mainPath))

        let mainSummary = ws.sidebarActivitySummary(forWorktreePath: mainPath, daemonSessions: daemonSessions, unattachedAttention: [:])
        XCTAssertEqual(mainSummary.indicator, .sessionRunning)
        XCTAssertEqual(mainSummary.activeSessionCount, 1)
        XCTAssertEqual(mainSummary.backgroundSessionCount, 0)

        let combined = ws.sidebarActivitySummary(daemonSessions: daemonSessions, unattachedAttention: [:])
        XCTAssertEqual(combined.indicator, .sessionRunning)
        XCTAssertEqual(combined.activeSessionCount, 1)
        XCTAssertEqual(combined.backgroundSessionCount, 1)
    }

    func testFileBrowserTabsNeverTriggerActivityIndicator() {
        let ws = WorkspaceModel(name: "docs", kind: .repository, repositoryRoot: URL(fileURLWithPath: "/srv/docs"))
        ws.tabs = [WorkspaceTabStateRecord.makeFileBrowser(rootPath: "/srv/docs", rootKind: .project, title: "docs")]
        ws.activeTabID = ws.tabs.first?.id

        let summary = ws.sidebarActivitySummary(daemonSessions: [:], unattachedAttention: [:])
        XCTAssertEqual(summary, .empty)
    }

    func testLiveAgentStatesAndPriorityAcrossMultipleWorktrees() throws {
        let mainPath = "/srv/repo"
        let wtPath = "/srv/repo/.worktrees/wt1"
        let ws = WorkspaceModel(name: "repo", kind: .repository, repositoryRoot: URL(fileURLWithPath: mainPath))
        ws.worktrees = [
            WorktreeModel(id: WorktreeModel.stableID(for: URL(fileURLWithPath: mainPath)), path: URL(fileURLWithPath: mainPath), branch: "main", headCommit: nil, isMainWorktree: true),
            WorktreeModel(id: WorktreeModel.stableID(for: URL(fileURLWithPath: wtPath)), path: URL(fileURLWithPath: wtPath), branch: "wt1", headCommit: nil, isMainWorktree: false),
        ]
        defer { ws.terminateAllSessions() }

        let mainCtrl = try XCTUnwrap(ws.sessionController(forWorktreePathReadOnly: mainPath))
        let wtCtrl = try XCTUnwrap(ws.sessionController(forWorktreePathReadOnly: wtPath))
        let mainSession = try XCTUnwrap(mainCtrl.sessions.values.first)
        let wtSession = try XCTUnwrap(wtCtrl.sessions.values.first)

        // Both idle -> .sessionRunning, 2 active sessions total.
        var wsSummary = ws.sidebarActivitySummary(daemonSessions: [:], unattachedAttention: [:])
        XCTAssertEqual(wsSummary.indicator, .sessionRunning)
        XCTAssertEqual(wsSummary.activeSessionCount, 2)

        // Main starts working -> workspace becomes .working.
        mainSession.applyActivity(.programStatus(ProgramStatusReport(state: .working, app: "claude-code")))
        wsSummary = ws.sidebarActivitySummary(daemonSessions: [:], unattachedAttention: [:])
        XCTAssertEqual(wsSummary.indicator, .working)

        // Worktree finishes -> .attention(.done) beats .working.
        wtSession.applyActivity(.programStatus(ProgramStatusReport(state: .done, app: "codex")))
        wsSummary = ws.sidebarActivitySummary(daemonSessions: [:], unattachedAttention: [:])
        XCTAssertEqual(wsSummary.indicator, .attention(.done))

        // Main reports error -> .attention(.error) beats .done.
        mainSession.applyActivity(.programStatus(ProgramStatusReport(state: .error, app: "claude-code")))
        wsSummary = ws.sidebarActivitySummary(daemonSessions: [:], unattachedAttention: [:])
        XCTAssertEqual(wsSummary.indicator, .attention(.error))

        // Worktree gets blocked -> .attention(.blocked) beats .error.
        wtSession.applyActivity(.programStatus(ProgramStatusReport(state: .blocked, kind: .permission, app: "codex")))
        wsSummary = ws.sidebarActivitySummary(daemonSessions: [:], unattachedAttention: [:])
        XCTAssertEqual(wsSummary.indicator, .attention(.blocked))

        // User input clears attention on both sessions -> back to .sessionRunning.
        mainSession.applyActivity(.userInput)
        wtSession.applyActivity(.userInput)
        wsSummary = ws.sidebarActivitySummary(daemonSessions: [:], unattachedAttention: [:])
        XCTAssertEqual(wsSummary.indicator, .sessionRunning)
    }

    func testExitedLiveSessionClearsIndicator() throws {
        let ws = WorkspaceModel(name: "repo", kind: .repository, repositoryRoot: URL(fileURLWithPath: "/srv/repo"))
        defer { ws.terminateAllSessions() }

        let ctrl = try XCTUnwrap(ws.sessionController(forWorktreePathReadOnly: "/srv/repo"))
        let session = try XCTUnwrap(ctrl.sessions.values.first)
        XCTAssertEqual(ws.sidebarActivitySummary(daemonSessions: [:], unattachedAttention: [:]).indicator, .sessionRunning)

        session.terminate()
        let summary = ws.sidebarActivitySummary(daemonSessions: [:], unattachedAttention: [:])
        XCTAssertEqual(summary.indicator, .none)
        XCTAssertEqual(summary.activeSessionCount, 0)
    }

    // MARK: - Tooltips

    func testTooltipsIncludeCountsAndState() {
        XCTAssertNil(SidebarActivitySummary.empty.tooltipText)

        let bgOne = SidebarActivitySummary(indicator: .backgroundSession, activeSessionCount: 0, backgroundSessionCount: 1)
        XCTAssertNotNil(bgOne.tooltipText)
        XCTAssertFalse(bgOne.tooltipText?.isEmpty ?? true)

        let mixed = SidebarActivitySummary(indicator: .sessionRunning, activeSessionCount: 1, backgroundSessionCount: 2)
        XCTAssertTrue(mixed.tooltipText?.contains("1") == true)
        XCTAssertTrue(mixed.tooltipText?.contains("2") == true)

        let working = SidebarActivitySummary(indicator: .working, activeSessionCount: 0, backgroundSessionCount: 1)
        XCTAssertTrue(working.tooltipText?.contains("·") == true)

        let blocked = SidebarActivitySummary(indicator: .attention(.blocked), activeSessionCount: 1, backgroundSessionCount: 0)
        XCTAssertTrue(blocked.tooltipText?.contains("·") == true)
    }

    // MARK: - Pulse Halo Visibility Geometry

    func testPulseHaloExpandsClearlyBeyondCutoutRingForWorkspaceAndWorktreeSizes() {
        let iconSizes: [CGFloat] = [22, 16]
        for size in iconSizes {
            let badgeSize = max(6, size * 0.28)
            let cutoutDiameter = badgeSize + 2.5

            let workingDiameter = badgeSize * SidebarIconActivityBadge.PulseMode.working.haloTargetScale
            let attentionDiameter = badgeSize * SidebarIconActivityBadge.PulseMode.attention.haloTargetScale

            // Halo must clearly clear the cutout ring so breathing/attention pulses are visible.
            XCTAssertGreaterThan(workingDiameter, cutoutDiameter + 2.5, "working halo too small for icon size \(size)")
            XCTAssertGreaterThan(attentionDiameter, workingDiameter, "blocked pulse should expand wider than working")
            XCTAssertGreaterThan(
                SidebarIconActivityBadge.PulseMode.attention.haloStartOpacity,
                SidebarIconActivityBadge.PulseMode.working.haloStartOpacity
            )
            XCTAssertGreaterThanOrEqual(SidebarIconActivityBadge.PulseMode.working.haloStartOpacity, 0.5)
        }
    }

    // MARK: - Local & Remote All-State Coverage (including agy)

    func testLocalAgyAllIndicatorStatesViaOSC7501AndFallbackHeuristics() throws {
        let path = "/srv/repo"
        let ws = WorkspaceModel(name: "repo", kind: .repository, repositoryRoot: URL(fileURLWithPath: path))
        defer { ws.terminateAllSessions() }

        let ctrl = try XCTUnwrap(ws.sessionController(forWorktreePathReadOnly: path))
        let session = try XCTUnwrap(ctrl.sessions.values.first)

        // Idle opened terminal -> .sessionRunning.
        XCTAssertEqual(ws.sidebarActivitySummary(daemonSessions: [:], unattachedAttention: [:]).indicator, .sessionRunning)

        // agy OSC 7501 lifecycle: working -> blocked -> error -> done -> idle -> clear.
        session.applyActivity(.programStatus(ProgramStatusReport(state: .working, app: "antigravity")))
        XCTAssertEqual(session.activity.tool, .antigravity)
        XCTAssertEqual(ws.sidebarActivitySummary(daemonSessions: [:], unattachedAttention: [:]).indicator, .working)

        session.applyActivity(.programStatus(ProgramStatusReport(state: .blocked, kind: .permission, app: "antigravity", message: "Approve tool?")))
        XCTAssertEqual(ws.sidebarActivitySummary(daemonSessions: [:], unattachedAttention: [:]).indicator, .attention(.blocked))

        session.applyActivity(.programStatus(ProgramStatusReport(state: .error, app: "antigravity", message: "Failed")))
        XCTAssertEqual(ws.sidebarActivitySummary(daemonSessions: [:], unattachedAttention: [:]).indicator, .attention(.error))

        session.applyActivity(.programStatus(ProgramStatusReport(state: .done, app: "antigravity", message: "Done")))
        XCTAssertEqual(ws.sidebarActivitySummary(daemonSessions: [:], unattachedAttention: [:]).indicator, .attention(.done))

        session.applyActivity(.programStatus(ProgramStatusReport(state: .idle, app: "antigravity")))
        XCTAssertEqual(ws.sidebarActivitySummary(daemonSessions: [:], unattachedAttention: [:]).indicator, .sessionRunning)

        // Non-7501 fallback: agy command title + screen heuristics -> working / blocked.
        var fallback = SessionActivityState()
        let t0 = Date(timeIntervalSince1970: 2_000)
        fallback.apply(.titleChanged("agy --dangerously-skip-permissions"), at: t0)
        XCTAssertEqual(fallback.tool, .antigravity)
        fallback.apply(.screenText(["Thinking... (esc to cancel)"]), at: t0)
        fallback.apply(.screenText(["Thinking... (esc to cancel)"]), at: t0.addingTimeInterval(0.7))
        XCTAssertEqual(fallback.status?.state, .working)
        fallback.apply(.screenText(["Do you want to proceed?"]), at: t0.addingTimeInterval(1.4))
        fallback.apply(.screenText(["Do you want to proceed?"]), at: t0.addingTimeInterval(2.1))
        XCTAssertEqual(fallback.status?.state, .blocked)
    }

    func testRemoteSSHWorkspaceSupportsAllActivityIndicatorsAndIgnoresLocalPIDLookup() throws {
        let target = SSHTarget(
            host: "remote.example.com",
            port: 22,
            user: "dev",
            identityFile: nil,
            displayName: "dev@remote.example.com",
            remotePath: "/srv/remote-app"
        )
        let bgID = UUID()
        let paneID = UUID()
        let tab = WorkspaceTabStateRecord(
            title: "Remote",
            kind: .terminal,
            layout: .pane(PaneLeaf(paneID: paneID)),
            panes: [
                PaneSnapshot(
                    id: paneID,
                    backend: .ssh(SSHSessionConfig(target: target, remoteCommand: nil)),
                    workingDirectory: "/srv/remote-app",
                    sessionID: bgID
                ),
            ],
            focusedPaneID: paneID
        )
        let record = WorkspaceRecord(
            id: UUID(),
            kind: .repository,
            name: "remote-app",
            repositoryPath: nil,
            isPinned: false,
            isArchived: false,
            sshTarget: target,
            worktreeStates: [
                WorktreeSessionStateRecord(
                    worktreePath: "/srv/remote-app",
                    branch: nil,
                    tabs: [tab],
                    selectedTabID: tab.id
                ),
            ],
            worktreeOrder: nil,
            workspaceIcon: nil,
            worktreeIconOverrides: nil
        )
        let ws = WorkspaceModel(from: record, restoreTabs: true)
        defer { ws.terminateAllSessions() }

        // 0. No daemon sessions -> .none.
        XCTAssertEqual(ws.sidebarActivitySummary(daemonSessions: [:], unattachedAttention: [:]).indicator, .none)

        // 1. Unopened remote background relay session -> .backgroundSession (hollow ring).
        let relayBackend = try XCTUnwrap(RemoteRelay.backend(config: SSHSessionConfig(target: target, remoteCommand: nil), workingDirectory: "/srv/remote-app"))
        var remoteSummary = SessionSummary(
            sessionID: bgID,
            alive: true,
            exitCode: nil,
            title: "dev@remote.example.com",
            workingDirectory: "/srv/remote-app",
            backend: relayBackend,
            binding: nil,
            attachedClients: 0,
            createdAt: Date(),
            lastActivityAt: Date(),
            pendingEventCount: 0,
            programStatus: nil,
            resume: nil
        )
        XCTAssertEqual(ws.sidebarActivitySummary(daemonSessions: [bgID: remoteSummary], unattachedAttention: [:]).indicator, .backgroundSession)

        // Background remote agent working -> .working.
        remoteSummary.programStatus = ProgramStatusSnapshot(records: [
            ProgramStatusRecord(state: .working, id: "", app: "antigravity", since: Date()),
        ])
        XCTAssertEqual(ws.sidebarActivitySummary(daemonSessions: [bgID: remoteSummary], unattachedAttention: [:]).indicator, .working)

        // Background remote unattached bell -> .attention(.done), blocked notification -> .attention(.blocked).
        remoteSummary.programStatus = nil
        XCTAssertEqual(ws.sidebarActivitySummary(daemonSessions: [bgID: remoteSummary], unattachedAttention: [bgID: .done]).indicator, .attention(.done))
        XCTAssertEqual(ws.sidebarActivitySummary(daemonSessions: [bgID: remoteSummary], unattachedAttention: [bgID: .blocked]).indicator, .attention(.blocked))

        // 2. Opened remote session: verify foregroundChanged uses remote foregroundName
        //    rather than inspecting the local macOS process with the same PID (e.g. PID 1 / self PID).
        let ctrl = try XCTUnwrap(ws.sessionController(forWorktreePathReadOnly: "/srv/remote-app"))
        let session = try XCTUnwrap(ctrl.sessions.values.first)
        XCTAssertEqual(ws.sidebarActivitySummary(daemonSessions: [:], unattachedAttention: [:]).indicator, .sessionRunning)

        let localSelfPID = ProcessInfo.processInfo.processIdentifier
        session.applyDaemonEvent(DaemonEventMessage(
            type: .foregroundChanged,
            timestamp: Date(),
            sessionID: bgID,
            foregroundPID: localSelfPID,
            foregroundName: "agy"
        ))
        XCTAssertEqual(session.activity.foregroundProcess?.name, "agy", "remote foregroundChanged must never resolve the local PID")
        XCTAssertEqual(session.activity.tool, .antigravity)

        // Live remote states via daemon events: working, done, error, blocked, bell, longCommand.
        session.applyDaemonEvent(DaemonEventMessage(
            type: .programStatus,
            timestamp: Date(),
            sessionID: bgID,
            programStatus: ProgramStatusSnapshot(records: [
                ProgramStatusRecord(state: .working, id: "", app: "antigravity", since: Date()),
            ])
        ))
        XCTAssertEqual(ws.sidebarActivitySummary(daemonSessions: [:], unattachedAttention: [:]).indicator, .working)

        session.applyDaemonEvent(DaemonEventMessage(
            type: .programStatus,
            timestamp: Date(),
            sessionID: bgID,
            programStatus: ProgramStatusSnapshot(records: [
                ProgramStatusRecord(state: .done, id: "", app: "antigravity", since: Date()),
            ])
        ))
        XCTAssertEqual(ws.sidebarActivitySummary(daemonSessions: [:], unattachedAttention: [:]).indicator, .attention(.done))

        session.applyDaemonEvent(DaemonEventMessage(
            type: .programStatus,
            timestamp: Date(),
            sessionID: bgID,
            programStatus: ProgramStatusSnapshot(records: [
                ProgramStatusRecord(state: .error, id: "", app: "antigravity", since: Date()),
            ])
        ))
        XCTAssertEqual(ws.sidebarActivitySummary(daemonSessions: [:], unattachedAttention: [:]).indicator, .attention(.error))

        session.applyDaemonEvent(DaemonEventMessage(
            type: .programStatus,
            timestamp: Date(),
            sessionID: bgID,
            programStatus: ProgramStatusSnapshot(records: [
                ProgramStatusRecord(state: .blocked, id: "", kind: .permission, app: "antigravity", since: Date()),
            ])
        ))
        XCTAssertEqual(ws.sidebarActivitySummary(daemonSessions: [:], unattachedAttention: [:]).indicator, .attention(.blocked))

        // User input clears attention back to .sessionRunning.
        session.applyActivity(.userInput)
        XCTAssertEqual(ws.sidebarActivitySummary(daemonSessions: [:], unattachedAttention: [:]).indicator, .sessionRunning)

        // Pending offline bell on remote session -> .attention(.done).
        session.applyDaemonEvent(DaemonEventMessage(type: .bell, timestamp: Date(), sessionID: bgID, pending: true))
        XCTAssertEqual(ws.sidebarActivitySummary(daemonSessions: [:], unattachedAttention: [:]).indicator, .attention(.done))

        // Pending offline permission notify -> .attention(.blocked).
        session.applyDaemonEvent(DaemonEventMessage(
            type: .notify,
            timestamp: Date(),
            sessionID: bgID,
            title: "Antigravity",
            body: "Needs your permission",
            pending: true
        ))
        XCTAssertEqual(ws.sidebarActivitySummary(daemonSessions: [:], unattachedAttention: [:]).indicator, .attention(.blocked))
    }

    /// Verifies that single-host remote tunnel sessions (`RemoteTunnelManager`)
    /// drive all 8 sidebar indicator states (0..7) for both unopened background
    /// remote tabs and attached live remote panes without passing explicit
    /// overrides to `sidebarActivitySummary()`.
    func testRemoteTunnelManagerDrivesAllEightIndicatorStates() throws {
        let tunnelManager = RemoteTunnelManager.shared
        let localDaemon = SessionDaemonController.shared
        let target = SSHTarget(
            host: "tunnel-test.example.com",
            port: 22,
            user: "dev",
            identityFile: nil,
            displayName: "dev@tunnel-test.example.com",
            remotePath: "/srv/tunnel-app"
        )
        let hostKey = RemoteTunnelManager.hostKey(for: target)
        defer {
            tunnelManager.applySessions([], forHostKey: hostKey)
            localDaemon.applySessions([])
        }
        localDaemon.applySessions([])
        tunnelManager.applySessions([], forHostKey: hostKey)

        let bgID = UUID()
        let paneID = UUID()
        let tab = WorkspaceTabStateRecord(
            title: "Remote Tunnel",
            kind: .terminal,
            layout: .pane(PaneLeaf(paneID: paneID)),
            panes: [
                PaneSnapshot(
                    id: paneID,
                    backend: .ssh(SSHSessionConfig(target: target, remoteCommand: nil)),
                    workingDirectory: "/srv/tunnel-app",
                    sessionID: bgID
                ),
            ],
            focusedPaneID: paneID
        )
        let record = WorkspaceRecord(
            id: UUID(),
            kind: .repository,
            name: "tunnel-app",
            repositoryPath: nil,
            isPinned: false,
            isArchived: false,
            sshTarget: target,
            worktreeStates: [
                WorktreeSessionStateRecord(
                    worktreePath: "/srv/tunnel-app",
                    branch: nil,
                    tabs: [tab],
                    selectedTabID: tab.id
                ),
            ],
            worktreeOrder: nil,
            workspaceIcon: nil,
            worktreeIconOverrides: nil
        )
        let ws = WorkspaceModel(from: record, restoreTabs: true)
        defer { ws.terminateAllSessions() }

        // 0. No remote sessions -> .none.
        XCTAssertEqual(ws.sidebarActivitySummary().indicator, .none)

        // 1. Unopened alive remote tunnel session -> .backgroundSession (hollow ring).
        let remoteSummary = makeDaemonSummary(id: bgID, alive: true, worktreePath: "/srv/tunnel-app")
        tunnelManager.applySessions([remoteSummary], forHostKey: hostKey)
        XCTAssertEqual(ws.sidebarActivitySummary().indicator, .backgroundSession)
        XCTAssertEqual(ws.sidebarActivitySummary().backgroundSessionCount, 1)

        // 3. Background remote agent working via tunnel EVENT -> .working (breathing dot).
        tunnelManager.handleEvent(
            DaemonEventMessage(
                type: .programStatus,
                timestamp: Date(),
                sessionID: bgID,
                programStatus: ProgramStatusSnapshot(records: [
                    ProgramStatusRecord(state: .working, id: "", app: "antigravity", since: Date()),
                ])
            ),
            hostKey: hostKey
        )
        XCTAssertEqual(ws.sidebarActivitySummary().indicator, .working)

        // 4. Clear agent status, then background long command (exit 0, >=10s) -> .attention(.longCommand).
        tunnelManager.handleEvent(
            DaemonEventMessage(type: .programStatus, timestamp: Date(), sessionID: bgID, programStatus: nil),
            hostKey: hostKey
        )
        XCTAssertEqual(ws.sidebarActivitySummary().indicator, .backgroundSession)
        tunnelManager.handleEvent(
            DaemonEventMessage(type: .commandFinished, timestamp: Date(), sessionID: bgID, exitCode: 0, duration: 15),
            hostKey: hostKey
        )
        XCTAssertEqual(ws.sidebarActivitySummary().indicator, .attention(.longCommand))

        // 5. Unattached bell escalates to .attention(.done).
        tunnelManager.handleEvent(
            DaemonEventMessage(type: .bell, timestamp: Date(), sessionID: bgID),
            hostKey: hostKey
        )
        XCTAssertEqual(ws.sidebarActivitySummary().indicator, .attention(.done))

        // 6. Background failed long command (exit 1, >=10s) escalates to .attention(.error).
        tunnelManager.handleEvent(
            DaemonEventMessage(type: .commandFinished, timestamp: Date(), sessionID: bgID, exitCode: 1, duration: 12),
            hostKey: hostKey
        )
        XCTAssertEqual(ws.sidebarActivitySummary().indicator, .attention(.error))

        // 7. Unattached blocked notification escalates to .attention(.blocked).
        tunnelManager.handleEvent(
            DaemonEventMessage(
                type: .notify,
                timestamp: Date(),
                sessionID: bgID,
                title: "Antigravity",
                body: "Permission required"
            ),
            hostKey: hostKey
        )
        XCTAssertEqual(ws.sidebarActivitySummary().indicator, .attention(.blocked))

        // Open and attach pane via adoptRemoteTunnelSession: clears unattached attention
        // and hydrates any live remote programStatus.
        tunnelManager.handleEvent(
            DaemonEventMessage(
                type: .programStatus,
                timestamp: Date(),
                sessionID: bgID,
                programStatus: ProgramStatusSnapshot(records: [
                    ProgramStatusRecord(state: .working, id: "", app: "antigravity", since: Date()),
                ])
            ),
            hostKey: hostKey
        )
        let ctrl = try XCTUnwrap(ws.sessionController(forWorktreePathReadOnly: "/srv/tunnel-app"))
        let session = try XCTUnwrap(ctrl.sessions.values.first)
        session.adoptRemoteTunnelSession(bgID, socketPath: "/tmp/test-tunnel.sock", target: target)
        defer { tunnelManager.detachPane(bgID) }

        // Hydrated working state immediately visible on live pane.
        XCTAssertEqual(ws.sidebarActivitySummary().indicator, .working)
        XCTAssertEqual(session.activity.tool, .antigravity)

        // Live tunnel events route straight into the attached ShellSession.
        tunnelManager.handleEvent(
            DaemonEventMessage(
                type: .programStatus,
                timestamp: Date(),
                sessionID: bgID,
                programStatus: ProgramStatusSnapshot(records: [
                    ProgramStatusRecord(state: .done, id: "", app: "antigravity", since: Date()),
                ])
            ),
            hostKey: hostKey
        )
        XCTAssertEqual(ws.sidebarActivitySummary().indicator, .attention(.done))

        tunnelManager.handleEvent(
            DaemonEventMessage(
                type: .programStatus,
                timestamp: Date(),
                sessionID: bgID,
                programStatus: ProgramStatusSnapshot(records: [
                    ProgramStatusRecord(state: .blocked, id: "", kind: .permission, app: "antigravity", since: Date()),
                ])
            ),
            hostKey: hostKey
        )
        XCTAssertEqual(ws.sidebarActivitySummary().indicator, .attention(.blocked))

        // 2. User input clears attention -> idle opened session (.sessionRunning).
        session.applyActivity(.userInput)
        XCTAssertEqual(ws.sidebarActivitySummary().indicator, .sessionRunning)

        // Real Antigravity screen-heuristic fallback also drives .working without OSC 7501.
        var fallback = SessionActivityState()
        let t0 = Date(timeIntervalSince1970: 5_000)
        fallback.apply(.titleChanged("Antigravity"), at: t0)
        fallback.apply(.screenText(["╭ working | Gemini 4 Neon (High) | auto", "╰ quota gemini-5h:37%"]), at: t0)
        fallback.apply(.screenText(["╭ working | Gemini 4 Neon (High) | auto", "╰ quota gemini-5h:37%"]), at: t0.addingTimeInterval(0.7))
        XCTAssertEqual(fallback.status?.state, .working)
        fallback.apply(.screenText(["Thinking (stale)", "╭ idle | Gemini 4 Neon (High) | auto"]), at: t0.addingTimeInterval(1.4))
        XCTAssertNil(fallback.status)
    }

    func testLocalDaemonUnattachedLongCommandSetsLongCommandAndErrorAttention() {
        let daemon = SessionDaemonController.shared
        defer { daemon.applySessions([]) }

        let sessionID = UUID()
        daemon.applySessions([makeDaemonSummary(id: sessionID, alive: true)])

        // Below threshold -> ignored.
        daemon.handleEvent(DaemonEventMessage(type: .commandFinished, timestamp: Date(), sessionID: sessionID, exitCode: 0, duration: 3))
        XCTAssertNil(daemon.unattachedAttention[sessionID])

        // Long command exit 0 -> .longCommand.
        daemon.handleEvent(DaemonEventMessage(type: .commandFinished, timestamp: Date(), sessionID: sessionID, exitCode: 0, duration: 15))
        XCTAssertEqual(daemon.unattachedAttention[sessionID], .longCommand)

        // Long command non-zero exit -> escalates to .error.
        daemon.handleEvent(DaemonEventMessage(type: .commandFinished, timestamp: Date(), sessionID: sessionID, exitCode: 2, duration: 15))
        XCTAssertEqual(daemon.unattachedAttention[sessionID], .error)
    }
}
