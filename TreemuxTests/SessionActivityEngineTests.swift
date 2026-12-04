import XCTest
@testable import Treemux

final class SessionActivityEngineTests: XCTestCase {

    private let t0 = Date(timeIntervalSince1970: 1_000)

    private func at(_ offset: TimeInterval) -> Date { t0.addingTimeInterval(offset) }

    private func claudeProcess(pid: Int32 = 4242) -> ForegroundProcessSnapshot {
        ForegroundProcessSnapshot(pid: pid,
                                  name: "claude",
                                  executablePath: "/Users/me/.local/share/claude/versions/2.1.319",
                                  arguments: ["claude"],
                                  environmentMarkers: ["CLAUDECODE": "1"])
    }

    /// Two consistent title observations 0.6 s apart → confirmed heuristic state.
    private func confirmTitle(_ raw: String, startingAt start: TimeInterval, in state: inout SessionActivityState) {
        state.apply(.titleChanged(raw), at: at(start))
        state.apply(.titleChanged(raw), at: at(start + 0.6))
    }

    private func confirmScreen(_ lines: [String], startingAt start: TimeInterval, in state: inout SessionActivityState) {
        state.apply(.screenText(lines), at: at(start))
        state.apply(.screenText(lines), at: at(start + 0.6))
    }

    // MARK: - Initial state

    func testInitialState() {
        let state = SessionActivityState()
        XCTAssertNil(state.status)
        XCTAssertNil(state.tool)
        XCTAssertNil(state.attentionKind)
        XCTAssertNil(state.titleTool)
        XCTAssertNil(state.foregroundProcess)
        XCTAssertFalse(state.hasUnreadAttention)
        XCTAssertFalse(state.bellPending)
        XCTAssertFalse(state.isPaneVisible)
        XCTAssertFalse(state.isAppActive)
        XCTAssertEqual(state.configuration, .standard)
    }

    // MARK: - Heuristic debounce

    func testTitleHeuristicNeedsTwoConsistentObservations() {
        var state = SessionActivityState()
        XCTAssertTrue(state.apply(.titleChanged("◐ Fix the parser"), at: t0).isEmpty)
        XCTAssertNil(state.status, "first observation only arms the debounce")
        XCTAssertEqual(state.titleTool, .claudeCode, "identity is immediate")
        XCTAssertEqual(state.tool, .claudeCode)

        state.apply(.titleChanged("◑ Fix the parser"), at: at(0.5))
        XCTAssertNil(state.status, "+0.5s is inside the debounce window")

        state.apply(.titleChanged("◐ Fix the parser"), at: at(0.6))
        XCTAssertEqual(state.status, AgentStatusRecord(state: .working, since: at(0.6), source: .titleHeuristic))
        XCTAssertEqual(state.tool, .claudeCode)
        XCTAssertFalse(state.hasUnreadAttention, "working is not an attention status")
    }

    func testDebounceUsesConfiguration() {
        var state = SessionActivityState(configuration: SessionActivityConfiguration(longCommandThreshold: 10, heuristicDebounce: 2))
        state.apply(.titleChanged("◐ Fix"), at: t0)
        state.apply(.titleChanged("◑ Fix"), at: at(1.9))
        XCTAssertNil(state.status)
        state.apply(.titleChanged("◐ Fix"), at: at(2.0))
        XCTAssertEqual(state.status?.state, .working)
    }

    func testDifferentObservationResetsTheTracker() {
        var state = SessionActivityState()
        state.apply(.titleChanged("◐ Fix"), at: t0)
        state.apply(.titleChanged("[ ! ] Action Required"), at: at(0.3))   // different → restart
        state.apply(.titleChanged("[ . ] Action Required"), at: at(0.8))   // 0.5s after restart → ignored
        XCTAssertNil(state.status)
        XCTAssertEqual(state.tool, .codex, "titleTool follows the latest title")
        state.apply(.titleChanged("[ ! ] Action Required"), at: at(0.9))   // 0.6s after restart → accepted
        XCTAssertEqual(state.status, AgentStatusRecord(state: .blocked, since: at(0.9), source: .titleHeuristic))
        XCTAssertEqual(state.attentionKind, .blocked)
        XCTAssertTrue(state.hasUnreadAttention, "blocked while hidden is unread")
    }

    func testReturningToIdleIsImmediate() {
        var state = SessionActivityState()
        confirmTitle("◐ Fix", startingAt: 0, in: &state)
        XCTAssertEqual(state.status?.state, .working)
        state.apply(.titleChanged("✳ Fix"), at: at(1.0))
        XCTAssertNil(state.status, "idle does not need a second observation")
        XCTAssertEqual(state.titleTool, .claudeCode)
    }

    func testStaticTitleClearsTitleHeuristic() {
        var state = SessionActivityState()
        confirmTitle("◐ Fix", startingAt: 0, in: &state)
        state.apply(.titleChanged("π - session - dir"), at: at(1.0))
        XCTAssertNil(state.status, "a static title carries no state")
        XCTAssertEqual(state.titleTool, .pi)
        XCTAssertEqual(state.tool, .pi)
    }

    func testScreenHeuristicDebounceAndTransition() {
        var state = SessionActivityState()
        state.apply(.screenText(["Working (3s • esc to interrupt)"]), at: t0)
        state.apply(.screenText(["Working (4s • esc to interrupt)"]), at: at(0.6))
        XCTAssertEqual(state.status, AgentStatusRecord(state: .working, since: at(0.6), source: .screenHeuristic))
        XCTAssertNil(state.tool, "screen text never provides identity")

        state.apply(.screenText(["Do you want to proceed?"]), at: at(1.0))
        XCTAssertEqual(state.status?.state, .working, "blocked needs the debounce too")
        state.apply(.screenText(["Do you want to proceed?"]), at: at(1.6))
        XCTAssertEqual(state.status?.state, .blocked)
        XCTAssertEqual(state.status?.source, .screenHeuristic)

        state.apply(.screenText(["prompt"]), at: at(2.0))
        XCTAssertNil(state.status, "no evidence → immediate idle")
    }

    func testHeuristicFallsBackToOtherConfirmedSource() {
        var state = SessionActivityState()
        // Title says working, screen then confirms blocked, screen clears → title's working is restored.
        confirmTitle("◐ Fix", startingAt: 0, in: &state)                      // working @0.6 (title)
        confirmScreen(["Do you want to proceed?"], startingAt: 1.0, in: &state) // blocked @1.6 (screen)
        XCTAssertEqual(state.status?.state, .blocked)
        XCTAssertEqual(state.status?.source, .screenHeuristic)

        state.apply(.titleChanged("◑ Fix"), at: at(2.0))
        XCTAssertEqual(state.status?.state, .blocked, "older title verdict loses to the more recent screen verdict")

        state.apply(.screenText(["prompt"]), at: at(2.5))
        XCTAssertEqual(state.status, AgentStatusRecord(state: .working, since: at(0.6), source: .titleHeuristic))

        state.apply(.titleChanged("✳ Fix"), at: at(3.0))
        XCTAssertNil(state.status)
    }

    func testScreenClearDoesNotTouchOtherSources() {
        var state = SessionActivityState()
        confirmTitle("◐ Fix", startingAt: 0, in: &state)
        state.apply(.screenText(["plain output"]), at: at(1.0))
        XCTAssertEqual(state.status?.source, .titleHeuristic)

        state.apply(.programStatus(ProgramStatusReport(state: .done, app: "claude-code")), at: at(1.5))
        state.apply(.screenText(["plain output"]), at: at(2.0))
        state.apply(.titleChanged("✳ Fix"), at: at(2.1))
        XCTAssertEqual(state.status?.state, .done, "idle heuristics never clear explicit records")
    }

    func testTmuxTitleDrivesHeuristic() {
        var state = SessionActivityState()
        confirmTitle("7:0:claude - \"◐ foo\"", startingAt: 0, in: &state)
        XCTAssertEqual(state.status?.state, .working)
        XCTAssertEqual(state.tool, .claudeCode)
    }

    // MARK: - OSC 7501

    func testProgramStatusTakesEffectImmediatelyAndBeatsHeuristics() {
        var state = SessionActivityState()
        confirmTitle("◐ Fix", startingAt: 0, in: &state)
        let report = ProgramStatusReport(state: .working, progress: 42, app: "claude-code", title: "Fix", message: "running tests")
        state.apply(.programStatus(report), at: at(1.0))
        XCTAssertEqual(state.status,
                       AgentStatusRecord(state: .working, progress: 42, app: "claude-code", title: "Fix",
                                         message: "running tests", since: at(1.0), source: .programStatus))

        // Heuristics never override .programStatus.
        state.apply(.titleChanged("✳ Fix"), at: at(1.1))
        XCTAssertEqual(state.status?.source, .programStatus)
        confirmTitle("[ ! ] Action Required", startingAt: 1.2, in: &state)
        XCTAssertEqual(state.status?.state, .working, "title heuristic is ignored while a 7501 record exists")
        XCTAssertEqual(state.titleTool, .codex, "titleTool is still tracked")
        XCTAssertEqual(state.tool, .codex)

        state.apply(.programStatus(.clear), at: at(2.0))
        XCTAssertNil(state.status)
    }

    func testProgramStatusIgnoresNonRootRecords() {
        var state = SessionActivityState()
        let teammate = ProgramStatusReport(state: .blocked, id: "teammate-1", kind: .question, title: "Reviewer", message: "needs input")
        state.apply(.programStatus(teammate), at: t0)
        XCTAssertNil(state.status)
        // Non-root reports do not lock out OSC 9;4 either.
        state.apply(.progressReport(.set(30)), at: at(0.1))
        XCTAssertEqual(state.status?.state, .working)
        XCTAssertEqual(state.status?.progress, 30)
    }

    func testBlockedWhileWatchingIsNotUnread() {
        var state = SessionActivityState(isPaneVisible: true, isAppActive: true)
        state.apply(.programStatus(ProgramStatusReport(state: .blocked, kind: .permission, app: "codex", message: "Approve command?")),
                    at: t0)
        XCTAssertEqual(state.status?.state, .blocked)
        XCTAssertEqual(state.status?.kind, .permission)
        XCTAssertFalse(state.hasUnreadAttention, "user is watching")
        // Becoming hidden changes nothing by itself.
        state.apply(.contextChanged(isPaneVisible: false, isAppActive: true), at: at(0.1))
        XCTAssertFalse(state.hasUnreadAttention)
        XCTAssertEqual(state.status?.state, .blocked)
    }

    func testProgramStatusLocksOutProgressReports() {
        var state = SessionActivityState()
        state.apply(.programStatus(ProgramStatusReport(state: .working, app: "codex")), at: t0)
        state.apply(.progressReport(.set(50)), at: at(0.1))
        XCTAssertEqual(state.status?.source, .programStatus)
        XCTAssertNil(state.status?.progress)
        state.apply(.progressReport(.remove), at: at(0.2))
        XCTAssertEqual(state.status?.state, .working, ".remove only clears progress-sourced records")

        // A new program may speak OSC 9;4 only: the lock ends with the process.
        state.apply(.processExited(exitCode: 0), at: at(0.3))
        state.apply(.progressReport(.set(50)), at: at(0.4))
        XCTAssertEqual(state.status, AgentStatusRecord(state: .working, progress: 50, since: at(0.4), source: .progressReport))
    }

    func testForegroundProcessChangeEndsProgramStatusLock() {
        var state = SessionActivityState()
        state.apply(.foregroundProcessChanged(claudeProcess(pid: 1)), at: t0)
        state.apply(.programStatus(ProgramStatusReport(state: .working, app: "claude-code")), at: at(0.1))
        state.apply(.progressReport(.set(10)), at: at(0.2))
        XCTAssertEqual(state.status?.source, .programStatus)
        let copilot = ForegroundProcessSnapshot(pid: 2, name: "copilot", executablePath: "/bin/copilot",
                                                arguments: ["copilot"], environmentMarkers: [:])
        state.apply(.foregroundProcessChanged(copilot), at: at(0.3))
        state.apply(.progressReport(.set(10)), at: at(0.4))
        XCTAssertEqual(state.status?.source, .progressReport)
        XCTAssertEqual(state.tool, .copilot)
    }

    // MARK: - OSC 9;4

    func testProgressReportMapping() {
        var state = SessionActivityState()
        state.apply(.progressReport(.set(40)), at: t0)
        XCTAssertEqual(state.status, AgentStatusRecord(state: .working, progress: 40, since: t0, source: .progressReport))
        state.apply(.progressReport(.indeterminate), at: at(0.1))
        XCTAssertEqual(state.status, AgentStatusRecord(state: .working, since: at(0.1), source: .progressReport))
        state.apply(.progressReport(.pause), at: at(0.2))
        XCTAssertEqual(state.status?.state, .working, "pause changes nothing")
        state.apply(.progressReport(.error), at: at(0.3))
        XCTAssertEqual(state.status,
                       AgentStatusRecord(state: .error, message: "Progress report: error", since: at(0.3), source: .progressReport))
        XCTAssertTrue(state.hasUnreadAttention)
        state.apply(.progressReport(.remove), at: at(0.4))
        XCTAssertNil(state.status)
        // .remove does not touch other sources.
        state.apply(.desktopNotification(title: "Done", body: nil), at: at(0.5))
        state.apply(.progressReport(.remove), at: at(0.6))
        XCTAssertEqual(state.status?.source, .notification)
    }

    func testProgressReportIsOverriddenByHeuristics() {
        var state = SessionActivityState()
        state.apply(.progressReport(.set(40)), at: t0)
        confirmTitle("◐ Fix", startingAt: 0.1, in: &state)   // working @0.7
        XCTAssertEqual(state.status?.source, .titleHeuristic)
        XCTAssertNil(state.status?.progress)
    }

    // MARK: - Command lifecycle

    func testCommandFinishedClearsTransientSoftStatuses() {
        // Screen heuristic on a pane with no identified agent.
        var state = SessionActivityState()
        confirmScreen(["Working (esc to interrupt)"], startingAt: 0, in: &state)
        XCTAssertEqual(state.status?.state, .working)
        XCTAssertTrue(state.apply(.commandFinished(exitCode: 0, duration: 1), at: at(1.0)).isEmpty,
                      "short commands raise no request")
        XCTAssertNil(state.status)

        // Progress report.
        state.apply(.progressReport(.set(10)), at: at(2.0))
        state.apply(.commandFinished(exitCode: 0, duration: 1), at: at(2.5))
        XCTAssertNil(state.status)

        // Explicit sources are kept.
        state.apply(.programStatus(ProgramStatusReport(state: .blocked, kind: .permission, app: "claude-code")), at: at(3.0))
        state.apply(.commandFinished(exitCode: 0, duration: 1), at: at(3.5))
        XCTAssertEqual(state.status?.state, .blocked)
        state.apply(.desktopNotification(title: "Claude Code", body: "Waiting for your permission"), at: at(4.0))
        state.apply(.commandFinished(exitCode: 0, duration: 1), at: at(4.5))
        XCTAssertEqual(state.status?.source, .notification)
    }

    func testLongCommandAttentionWhenHidden() {
        var state = SessionActivityState()
        let sleep = ForegroundProcessSnapshot(pid: 7, name: "sleep", executablePath: "/bin/sleep",
                                              arguments: ["sleep", "10"], environmentMarkers: [:])
        state.apply(.foregroundProcessChanged(sleep), at: t0)
        let requests = state.apply(.commandFinished(exitCode: 0, duration: 10), at: at(10))
        XCTAssertEqual(requests, [AgentAttentionRequest(kind: .longCommand, title: "Command finished",
                                                        body: "Exit code 0, duration 10.0s",
                                                        exitCode: 0, duration: 10)])
        XCTAssertEqual(state.status, AgentStatusRecord(state: .done, title: "sleep finished",
                                                       message: "Exit code 0, duration 10.0s",
                                                       since: at(10), source: .commandFinished))
        XCTAssertEqual(state.attentionKind, .done)
        XCTAssertTrue(state.hasUnreadAttention)
    }

    func testCommandFinishedLeavesIdentifiedAgentStatusUntouched() {
        // Claude Code emits OSC 133 C/D around its own turns; a prompt-return
        // must not clear a working state derived from its title.
        var state = SessionActivityState()
        confirmTitle("◐ Fixing the bug", startingAt: 0, in: &state)
        XCTAssertEqual(state.tool, .claudeCode)
        XCTAssertEqual(state.status?.state, .working)
        XCTAssertTrue(state.apply(.commandFinished(exitCode: 0, duration: 30), at: at(1.0)).isEmpty,
                      "agent panes never raise long-command notifications")
        XCTAssertEqual(state.status?.state, .working)

        // Process exit is what clears it.
        state.apply(.processExited(exitCode: 0), at: at(2.0))
        XCTAssertNil(state.status)
        XCTAssertNil(state.tool)
    }

    func testLongCommandFailureUsesErrorAndUnknownExitCode() {
        var state = SessionActivityState()
        let requests = state.apply(.commandFinished(exitCode: 3, duration: 12.34), at: at(20))
        XCTAssertEqual(state.status?.state, .error)
        XCTAssertEqual(state.status?.message, "Exit code 3, duration 12.3s")
        XCTAssertEqual(state.status?.title, "Command finished")
        XCTAssertEqual(state.attentionKind, .error)
        XCTAssertEqual(requests.first?.kind, .longCommand)

        var unknown = SessionActivityState()
        unknown.apply(.commandFinished(exitCode: nil, duration: 12.34), at: at(20))
        XCTAssertEqual(unknown.status?.state, .done)
        XCTAssertEqual(unknown.status?.message, "Exit code unknown, duration 12.3s")
    }

    func testLongCommandGating() {
        // Below threshold.
        var state = SessionActivityState()
        XCTAssertTrue(state.apply(.commandFinished(exitCode: 0, duration: 9.9), at: t0).isEmpty)
        XCTAssertNil(state.status)

        // Exactly at threshold counts.
        XCTAssertFalse(state.apply(.commandFinished(exitCode: 0, duration: 10), at: at(0.1)).isEmpty)
        XCTAssertEqual(state.status?.source, .commandFinished)

        // Visible + active: no attention.
        var watching = SessionActivityState(isPaneVisible: true, isAppActive: true)
        XCTAssertTrue(watching.apply(.commandFinished(exitCode: 0, duration: 30), at: t0).isEmpty)
        XCTAssertNil(watching.status)
        XCTAssertFalse(watching.hasUnreadAttention)

        // Only one of the two is not enough.
        var visibleOnly = SessionActivityState(isPaneVisible: true, isAppActive: false)
        XCTAssertFalse(visibleOnly.apply(.commandFinished(exitCode: 0, duration: 30), at: t0).isEmpty)

        // An identified agent suppresses long-command attention (title identity) …
        var agent = SessionActivityState()
        agent.apply(.titleChanged("π - session - dir"), at: t0)
        XCTAssertEqual(agent.tool, .pi)
        XCTAssertTrue(agent.apply(.commandFinished(exitCode: 0, duration: 30), at: at(0.1)).isEmpty)
        XCTAssertNil(agent.status)

        // … and process identity.
        var process = SessionActivityState()
        process.apply(.foregroundProcessChanged(claudeProcess()), at: t0)
        XCTAssertEqual(process.tool, .claudeCode)
        XCTAssertTrue(process.apply(.commandFinished(exitCode: 1, duration: 30), at: at(0.1)).isEmpty)
        XCTAssertNil(process.status)

        // Custom threshold.
        var custom = SessionActivityState(configuration: SessionActivityConfiguration(longCommandThreshold: 2))
        XCTAssertFalse(custom.apply(.commandFinished(exitCode: 0, duration: 2.5), at: t0).isEmpty)
    }

    func testLongCommandStatusIsProtectedFromHeuristics() {
        var state = SessionActivityState()
        state.apply(.commandFinished(exitCode: 0, duration: 20), at: t0)
        XCTAssertEqual(state.status?.state, .done)
        confirmTitle("◐ stale title", startingAt: 0.1, in: &state)
        XCTAssertEqual(state.status?.source, .commandFinished)
    }

    // MARK: - Identity & process exit

    func testForegroundProcessWinsOverTitle() {
        var state = SessionActivityState()
        state.apply(.titleChanged("π - session - dir"), at: t0)
        XCTAssertEqual(state.tool, .pi)
        state.apply(.foregroundProcessChanged(claudeProcess()), at: at(0.1))
        XCTAssertEqual(state.tool, .claudeCode)
        XCTAssertEqual(state.titleTool, .pi)
        // `nil` means "unknown" and keeps the title identity.
        state.apply(.foregroundProcessChanged(nil), at: at(0.2))
        XCTAssertEqual(state.tool, .pi)
        XCTAssertNil(state.foregroundProcess)
    }

    func testProcessExitedResetsIdentityAndTransientStatus() {
        var state = SessionActivityState()
        state.apply(.foregroundProcessChanged(claudeProcess()), at: t0)
        confirmTitle("◐ Fix", startingAt: 0.1, in: &state)   // working @0.7
        XCTAssertEqual(state.status?.state, .working)
        state.apply(.processExited(exitCode: 0), at: at(1.0))
        XCTAssertNil(state.status)
        XCTAssertNil(state.foregroundProcess)
        XCTAssertNil(state.tool)
        XCTAssertNil(state.titleTool)
    }

    func testProcessExitedKeepsDoneAndError() {
        var state = SessionActivityState()
        state.apply(.programStatus(ProgramStatusReport(state: .done, app: "claude-code", message: "Finished")), at: t0)
        state.apply(.processExited(exitCode: 0), at: at(0.5))
        XCTAssertEqual(state.status?.state, .done)
        XCTAssertEqual(state.status?.source, .programStatus)

        var failed = SessionActivityState()
        failed.apply(.programStatus(ProgramStatusReport(state: .error, app: "codex", message: "boom")), at: t0)
        failed.apply(.processExited(exitCode: 1), at: at(0.5))
        XCTAssertEqual(failed.status?.state, .error)
    }

    func testProcessExitedClearsIdleReport() {
        var state = SessionActivityState()
        state.apply(.programStatus(ProgramStatusReport(state: .idle, app: "pi")), at: t0)
        XCTAssertEqual(state.status?.state, .idle)
        XCTAssertEqual(state.status?.isTransient, false)
        state.apply(.processExited(exitCode: 0), at: at(0.5))
        XCTAssertNil(state.status)
    }

    // MARK: - Notifications

    func testNotificationClassification() {
        let blockedTitles = [
            "Claude Code needs your permission", "Approval requested", "Action Required", "Waiting for you",
            "Waiting for input", "Input required", "Proceed?",
        ]
        for title in blockedTitles {
            var state = SessionActivityState()
            let requests = state.apply(.desktopNotification(title: title, body: "body"), at: t0)
            XCTAssertEqual(state.status?.state, .blocked, title)
            XCTAssertEqual(state.status?.message, "body")
            XCTAssertEqual(state.status?.source, .notification)
            XCTAssertEqual(requests, [AgentAttentionRequest(kind: .blocked, title: title, body: "body")], title)
        }

        var state = SessionActivityState()
        let requests = state.apply(.desktopNotification(title: "Task complete", body: nil), at: t0)
        XCTAssertEqual(state.status?.state, .done)
        XCTAssertEqual(state.status?.message, "Task complete", "falls back to the title when there is no body")
        XCTAssertEqual(requests, [AgentAttentionRequest(kind: .done, title: "Task complete", body: nil)])
    }

    func testNotificationCarriesToolAppAndAlwaysMarksUnread() {
        var state = SessionActivityState(isPaneVisible: true, isAppActive: true)
        state.apply(.foregroundProcessChanged(claudeProcess()), at: t0)
        state.apply(.desktopNotification(title: "Claude Code", body: "Task complete"), at: at(0.1))
        XCTAssertEqual(state.status?.app, "claude-code")
        XCTAssertTrue(state.hasUnreadAttention, "notifications are unread even while watching")
        XCTAssertEqual(state.attentionKind, .done)

        // Heuristics never override .notification.
        confirmTitle("◐ Fix", startingAt: 0.2, in: &state)
        XCTAssertEqual(state.status?.source, .notification)

        // Watching the pane clears the unread flag but not `done`.
        state.apply(.contextChanged(isPaneVisible: true, isAppActive: true), at: at(1.0))
        XCTAssertEqual(state.status?.state, .done)
        XCTAssertFalse(state.hasUnreadAttention)
        XCTAssertEqual(state.attentionKind, .done)
    }

    // MARK: - Bell

    func testBellOnlyRaisesBadge() {
        var state = SessionActivityState()
        XCTAssertTrue(state.apply(.bell, at: t0).isEmpty)
        XCTAssertTrue(state.bellPending)
        XCTAssertEqual(state.attentionKind, .done)
        XCTAssertNil(state.status)
        XCTAssertFalse(state.hasUnreadAttention)

        // Status attention outranks the bell.
        state.apply(.programStatus(ProgramStatusReport(state: .blocked, kind: .question, app: "pi")), at: at(0.1))
        XCTAssertEqual(state.attentionKind, .blocked)

        // User input acknowledges the bell.
        state.apply(.userInput, at: at(0.2))
        XCTAssertFalse(state.bellPending)
        XCTAssertNil(state.status)
        XCTAssertNil(state.attentionKind)

        // Visible + active acknowledges the bell too, visible alone does not.
        state.apply(.bell, at: at(0.3))
        state.apply(.contextChanged(isPaneVisible: true, isAppActive: true), at: at(0.4))
        XCTAssertFalse(state.bellPending)
        state.apply(.bell, at: at(0.5))
        state.apply(.contextChanged(isPaneVisible: true, isAppActive: false), at: at(0.6))
        XCTAssertTrue(state.bellPending)
    }

    // MARK: - User input / markViewed / context

    func testUserInputClearsAttentionStatusesButNotWorking() {
        var state = SessionActivityState()
        state.apply(.programStatus(ProgramStatusReport(state: .working, app: "claude-code")), at: t0)
        state.apply(.userInput, at: at(0.1))
        XCTAssertEqual(state.status?.state, .working, "working survives user input")

        state.apply(.programStatus(ProgramStatusReport(state: .done, app: "claude-code")), at: at(0.2))
        XCTAssertTrue(state.hasUnreadAttention)
        state.apply(.userInput, at: at(0.3))
        XCTAssertNil(state.status)
        XCTAssertFalse(state.hasUnreadAttention)

        state.apply(.programStatus(ProgramStatusReport(state: .error, app: "codex")), at: at(0.4))
        state.apply(.userInput, at: at(0.5))
        XCTAssertNil(state.status)
    }

    func testMarkViewed() {
        var state = SessionActivityState()
        state.apply(.programStatus(ProgramStatusReport(state: .blocked, kind: .permission, app: "codex")), at: t0)
        state.apply(.bell, at: at(0.1))
        XCTAssertTrue(state.hasUnreadAttention)
        XCTAssertTrue(state.bellPending)
        state.markViewed(at: at(0.2))
        XCTAssertNil(state.status)
        XCTAssertFalse(state.hasUnreadAttention)
        XCTAssertFalse(state.bellPending)

        state.apply(.programStatus(ProgramStatusReport(state: .working, app: "codex")), at: at(0.3))
        state.markViewed(at: at(0.4))
        XCTAssertEqual(state.status?.state, .working, "working is not an attention status")
    }

    func testUnreadSemantics() {
        // Hidden pane: attention statuses become unread.
        var state = SessionActivityState()
        state.apply(.programStatus(ProgramStatusReport(state: .done, app: "claude-code", message: "ok")), at: t0)
        XCTAssertTrue(state.hasUnreadAttention)

        // Watching clears unread; done/error stay until viewed explicitly.
        state.apply(.contextChanged(isPaneVisible: true, isAppActive: true), at: at(0.1))
        XCTAssertFalse(state.hasUnreadAttention)
        XCTAssertEqual(state.status?.state, .done)

        // Attention while watching is not unread.
        state.apply(.programStatus(ProgramStatusReport(state: .blocked, kind: .permission, app: "claude-code")), at: at(0.2))
        XCTAssertFalse(state.hasUnreadAttention)
        XCTAssertEqual(state.status?.state, .blocked)
        state.apply(.contextChanged(isPaneVisible: true, isAppActive: true), at: at(0.3))
        XCTAssertNil(state.status, "blocked clears when the user is looking at the prompt")

        // Hidden again: blocked becomes unread; focusing clears it.
        state.apply(.contextChanged(isPaneVisible: false, isAppActive: true), at: at(0.4))
        state.apply(.programStatus(ProgramStatusReport(state: .blocked, kind: .question, app: "claude-code")), at: at(0.5))
        XCTAssertTrue(state.hasUnreadAttention)
        XCTAssertEqual(state.attentionKind, .blocked)
        state.apply(.contextChanged(isPaneVisible: true, isAppActive: true), at: at(0.6))
        XCTAssertFalse(state.hasUnreadAttention)
        XCTAssertNil(state.status)

        // Visible but app inactive still counts as "not watching".
        state.apply(.contextChanged(isPaneVisible: true, isAppActive: false), at: at(0.7))
        state.apply(.programStatus(ProgramStatusReport(state: .done, app: "claude-code")), at: at(0.8))
        XCTAssertTrue(state.hasUnreadAttention)
    }

    // MARK: - attentionKind & equality

    func testAttentionKindPriority() {
        var state = SessionActivityState()
        state.apply(.bell, at: t0)
        XCTAssertEqual(state.attentionKind, .done)
        state.apply(.programStatus(ProgramStatusReport(state: .error, app: "codex")), at: at(0.1))
        XCTAssertEqual(state.attentionKind, .error)
        state.apply(.programStatus(ProgramStatusReport(state: .blocked, kind: .auth, app: "codex")), at: at(0.2))
        XCTAssertEqual(state.attentionKind, .blocked)
        state.apply(.programStatus(ProgramStatusReport(state: .done, app: "codex")), at: at(0.3))
        XCTAssertEqual(state.attentionKind, .done)
        state.apply(.programStatus(.clear), at: at(0.4))
        XCTAssertEqual(state.attentionKind, .done, "bell still pending")
        state.apply(.userInput, at: at(0.5))
        XCTAssertNil(state.attentionKind)
    }

    func testEqualityIgnoresConfiguration() {
        var a = SessionActivityState(configuration: .standard)
        var b = SessionActivityState(configuration: SessionActivityConfiguration(longCommandThreshold: 1, heuristicDebounce: 9))
        XCTAssertEqual(a, b)
        a.apply(.titleChanged("◐ Fix"), at: t0)
        b.apply(.titleChanged("◐ Fix"), at: t0)
        XCTAssertEqual(a, b, "pending trackers are compared")
        // `a` confirms after the standard 0.6 s debounce; `b` (9 s) does not.
        a.apply(.titleChanged("◐ Fix"), at: at(0.6))
        XCTAssertEqual(a.status?.state, .working)
        XCTAssertNil(b.status)
        XCTAssertNotEqual(a, b)
    }

    // MARK: - OSC 7501 & heuristic notification emission

    func testProgramStatusEmitsAttentionRequestsOnTransitions() {
        var state = SessionActivityState()

        // Working / idle / clear / non-root reports emit no desktop notification requests.
        XCTAssertTrue(state.apply(.programStatus(ProgramStatusReport(state: .working, app: "codex")), at: t0).isEmpty)
        XCTAssertTrue(state.apply(.programStatus(ProgramStatusReport(state: .idle, app: "codex")), at: at(0.1)).isEmpty)
        XCTAssertTrue(state.apply(.programStatus(ProgramStatusReport(state: .blocked, id: "sub", kind: .permission, app: "codex")), at: at(0.2)).isEmpty)

        // Transition to blocked emits a structured request.
        let blocked = state.apply(
            .programStatus(ProgramStatusReport(state: .blocked, kind: .permission, app: "codex", title: "Codex", message: "Approve shell command?")),
            at: at(0.3)
        )
        XCTAssertEqual(blocked, [
            AgentAttentionRequest(kind: .blocked, title: "Codex", body: "Approve shell command?", appID: "codex", blockedKind: .permission),
        ])

        // Transition to done emits a done request even with empty title/message.
        let done = state.apply(
            .programStatus(ProgramStatusReport(state: .done, app: "claude-code")),
            at: at(0.4)
        )
        XCTAssertEqual(done, [
            AgentAttentionRequest(kind: .done, title: "", body: nil, appID: "claude-code", blockedKind: nil),
        ])

        // Transition to error emits an error request.
        let error = state.apply(
            .programStatus(ProgramStatusReport(state: .error, app: "pi", message: "API rate limit")),
            at: at(0.5)
        )
        XCTAssertEqual(error, [
            AgentAttentionRequest(kind: .error, title: "", body: "API rate limit", appID: "pi", blockedKind: nil),
        ])

        XCTAssertTrue(state.apply(.programStatus(.clear), at: at(0.6)).isEmpty)
    }

    func testProgramStatusDeduplicatesIdenticalRepeatedReports() {
        var state = SessionActivityState()
        let first = ProgramStatusReport(state: .blocked, kind: .permission, app: "codex", message: "Run tests?")
        XCTAssertEqual(state.apply(.programStatus(first), at: t0).count, 1)

        // Identical repeat (e.g. heartbeat or sibling sub-record refresh) produces no duplicate request.
        XCTAssertTrue(state.apply(.programStatus(first), at: at(1.0)).isEmpty)

        // Same state with a different question or message triggers a fresh notification.
        let updated = ProgramStatusReport(state: .blocked, kind: .question, app: "codex", message: "Select branch")
        XCTAssertEqual(state.apply(.programStatus(updated), at: at(2.0)), [
            AgentAttentionRequest(kind: .blocked, title: "", body: "Select branch", appID: "codex", blockedKind: .question),
        ])
    }

    func testHeuristicBlockedEmitsAttentionRequestOnce() {
        var state = SessionActivityState()

        // Screen heuristic: working does not emit; debounced blocked emits once.
        XCTAssertTrue(state.apply(.screenText(["Working (esc to interrupt)"]), at: t0).isEmpty)
        XCTAssertTrue(state.apply(.screenText(["Working (esc to interrupt)"]), at: at(0.6)).isEmpty)

        XCTAssertTrue(state.apply(.screenText(["Do you want to proceed?"]), at: at(1.0)).isEmpty)
        let firstBlocked = state.apply(.screenText(["Do you want to proceed?"]), at: at(1.6))
        XCTAssertEqual(firstBlocked, [AgentAttentionRequest(kind: .blocked, title: "", body: nil)])

        // Repeated blocked screen reads do not re-emit.
        XCTAssertTrue(state.apply(.screenText(["Do you want to proceed?"]), at: at(4.6)).isEmpty)

        // Returning to idle never emits a done notification.
        XCTAssertTrue(state.apply(.screenText(["plain prompt"]), at: at(5.0)).isEmpty)

        // Title heuristic blocked also emits once after debounce.
        XCTAssertTrue(state.apply(.titleChanged("[ ! ] Action Required"), at: at(6.0)).isEmpty)
        let titleBlocked = state.apply(.titleChanged("[ ! ] Action Required"), at: at(6.6))
        XCTAssertEqual(titleBlocked, [AgentAttentionRequest(kind: .blocked, title: "", body: nil)])
        XCTAssertTrue(state.apply(.titleChanged("[ . ] Action Required"), at: at(7.5)).isEmpty)

        // Explicit protected statuses suppress heuristic blocked notifications.
        state.apply(.desktopNotification(title: "Claude Code", body: "Done"), at: at(8.0))
        XCTAssertTrue(state.apply(.screenText(["Do you want to proceed?"]), at: at(9.0)).isEmpty)
        XCTAssertTrue(state.apply(.screenText(["Do you want to proceed?"]), at: at(9.6)).isEmpty)
    }

    func testProgramStatusAppIDProvidesFallbackToolIdentity() {
        var state = SessionActivityState()
        state.apply(.programStatus(ProgramStatusReport(state: .working, app: "claude-code")), at: t0)
        XCTAssertEqual(state.tool, .claudeCode)
        XCTAssertTrue(state.usesProgramStatus)
        XCTAssertTrue(state.isStatusProtectedFromHeuristics)

        // Title identity still outranks status.app.
        state.apply(.titleChanged("π - session - dir"), at: at(0.1))
        XCTAssertEqual(state.tool, .pi)
    }
}
