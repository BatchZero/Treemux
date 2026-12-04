import UserNotifications
import XCTest
@testable import Treemux

final class AgentNotificationAndPollingTests: XCTestCase {

    // MARK: - Foreground notification presentation options

    func testPresentationOptionsIncludeSoundWhenPayloadRequestsAudio() {
        let withSound = UNMutableNotificationContent()
        withSound.sound = .default
        XCTAssertEqual(
            UserNotificationService.presentationOptions(for: withSound),
            [.banner, .list, .sound]
        )

        let silent = UNMutableNotificationContent()
        silent.sound = nil
        XCTAssertEqual(
            UserNotificationService.presentationOptions(for: silent),
            [.banner, .list]
        )
    }

    // MARK: - Coordinator localized fallback copy

    @MainActor
    func testLocalizedTextFormatsEmptyProgramStatusTitlesAndBlockedKinds() {
        let done = AgentActivityCoordinator.localizedText(
            for: AgentAttentionRequest(kind: .done, title: "", body: nil, appID: "claude-code"),
            tool: nil
        )
        XCTAssertTrue(done.title.contains("Claude Code"), "expected tool name in fallback done title: \(done.title)")
        XCTAssertEqual(done.body, "")

        let error = AgentActivityCoordinator.localizedText(
            for: AgentAttentionRequest(kind: .error, title: "", body: "boom", appID: "codex"),
            tool: nil
        )
        XCTAssertTrue(error.title.contains("Codex"), "expected tool name in fallback error title: \(error.title)")
        XCTAssertEqual(error.body, "boom")

        let permission = AgentActivityCoordinator.localizedText(
            for: AgentAttentionRequest(kind: .blocked, title: "", body: nil, appID: "pi", blockedKind: .permission),
            tool: nil
        )
        XCTAssertTrue(permission.title.contains("pi"))
        XCTAssertFalse(permission.body.isEmpty, "permission blocked kind should produce a localized body")

        let question = AgentActivityCoordinator.localizedText(
            for: AgentAttentionRequest(kind: .blocked, title: "", body: nil, blockedKind: .question),
            tool: .gemini
        )
        XCTAssertTrue(question.title.contains("Gemini CLI"))
        XCTAssertFalse(question.body.isEmpty)

        let auth = AgentActivityCoordinator.localizedText(
            for: AgentAttentionRequest(kind: .blocked, title: "", body: nil, blockedKind: .auth),
            tool: .codex
        )
        XCTAssertTrue(auth.title.contains("Codex"))
        XCTAssertFalse(auth.body.isEmpty)

        // Explicit title and body are preserved verbatim.
        let explicit = AgentActivityCoordinator.localizedText(
            for: AgentAttentionRequest(kind: .blocked, title: "Custom Title", body: "Custom Body", appID: "codex", blockedKind: .permission),
            tool: .codex
        )
        XCTAssertEqual(explicit.title, "Custom Title")
        XCTAssertEqual(explicit.body, "Custom Body")
    }

    // MARK: - ActivityPollPlan

    func testVisiblePanePollingSchedule() {
        // Plain visible shell: foreground polled (non-daemon), no screen reads.
        XCTAssertEqual(
            ActivityPollPlan.evaluate(
                tick: 2, isVisible: true, isDaemonManaged: false,
                hasAgentIdentity: false, usesProgramStatus: false, isStatusProtected: false
            ),
            ActivityPollPlan(pollForegroundProcess: true, pollScreenText: false)
        )

        // Visible non-7501 agent: screen read on even ticks only.
        XCTAssertEqual(
            ActivityPollPlan.evaluate(
                tick: 1, isVisible: true, isDaemonManaged: false,
                hasAgentIdentity: true, usesProgramStatus: false, isStatusProtected: false
            ),
            ActivityPollPlan(pollForegroundProcess: true, pollScreenText: false)
        )
        XCTAssertEqual(
            ActivityPollPlan.evaluate(
                tick: 2, isVisible: true, isDaemonManaged: true,
                hasAgentIdentity: true, usesProgramStatus: false, isStatusProtected: false
            ),
            ActivityPollPlan(pollForegroundProcess: false, pollScreenText: true)
        )

        // Visible OSC 7501 or protected agent skips screen heuristics.
        XCTAssertEqual(
            ActivityPollPlan.evaluate(
                tick: 2, isVisible: true, isDaemonManaged: true,
                hasAgentIdentity: true, usesProgramStatus: true, isStatusProtected: false
            ),
            ActivityPollPlan(pollForegroundProcess: false, pollScreenText: false)
        )
        XCTAssertEqual(
            ActivityPollPlan.evaluate(
                tick: 2, isVisible: true, isDaemonManaged: true,
                hasAgentIdentity: true, usesProgramStatus: false, isStatusProtected: true
            ),
            ActivityPollPlan(pollForegroundProcess: false, pollScreenText: false)
        )
    }

    func testHiddenPanePollingSchedule() {
        // Plain hidden shell stays completely idle on every tick.
        for tick: UInt64 in 1...6 {
            XCTAssertEqual(
                ActivityPollPlan.evaluate(
                    tick: tick, isVisible: false, isDaemonManaged: false,
                    hasAgentIdentity: false, usesProgramStatus: false, isStatusProtected: false
                ),
                ActivityPollPlan(pollForegroundProcess: false, pollScreenText: false)
            )
        }

        // Hidden non-7501 agent polls every 3 ticks (non-daemon also refreshes foreground process).
        XCTAssertEqual(
            ActivityPollPlan.evaluate(
                tick: 1, isVisible: false, isDaemonManaged: false,
                hasAgentIdentity: true, usesProgramStatus: false, isStatusProtected: false
            ),
            ActivityPollPlan(pollForegroundProcess: false, pollScreenText: false)
        )
        XCTAssertEqual(
            ActivityPollPlan.evaluate(
                tick: 2, isVisible: false, isDaemonManaged: false,
                hasAgentIdentity: true, usesProgramStatus: false, isStatusProtected: false
            ),
            ActivityPollPlan(pollForegroundProcess: false, pollScreenText: false)
        )
        XCTAssertEqual(
            ActivityPollPlan.evaluate(
                tick: 3, isVisible: false, isDaemonManaged: false,
                hasAgentIdentity: true, usesProgramStatus: false, isStatusProtected: false
            ),
            ActivityPollPlan(pollForegroundProcess: true, pollScreenText: true)
        )
        XCTAssertEqual(
            ActivityPollPlan.evaluate(
                tick: 3, isVisible: false, isDaemonManaged: true,
                hasAgentIdentity: true, usesProgramStatus: false, isStatusProtected: false
            ),
            ActivityPollPlan(pollForegroundProcess: false, pollScreenText: true)
        )

        // Hidden OSC 7501 agent skips viewport text reads while non-daemon can still observe exit.
        XCTAssertEqual(
            ActivityPollPlan.evaluate(
                tick: 3, isVisible: false, isDaemonManaged: true,
                hasAgentIdentity: true, usesProgramStatus: true, isStatusProtected: false
            ),
            ActivityPollPlan(pollForegroundProcess: false, pollScreenText: false)
        )
        XCTAssertEqual(
            ActivityPollPlan.evaluate(
                tick: 3, isVisible: false, isDaemonManaged: false,
                hasAgentIdentity: true, usesProgramStatus: true, isStatusProtected: false
            ),
            ActivityPollPlan(pollForegroundProcess: true, pollScreenText: false)
        )
    }

    // MARK: - Daemon cold-start retry

    @MainActor
    func testRetryConnectSucceedsAfterTransientFailures() async throws {
        var attempts = 0
        try await SessionDaemonController.retryConnect(maxAttempts: 5, retryIntervalNanoseconds: 1_000_000) {
            attempts += 1
            if attempts < 3 {
                throw DaemonControlError.closed
            }
        }
        XCTAssertEqual(attempts, 3)
    }

    @MainActor
    func testRetryConnectFailsImmediatelyOnProtocolMismatch() async {
        var attempts = 0
        do {
            try await SessionDaemonController.retryConnect(maxAttempts: 5, retryIntervalNanoseconds: 1_000_000) {
                attempts += 1
                throw DaemonControlError.protocolMismatch(server: 99, client: 1)
            }
            XCTFail("Expected protocolMismatch error")
        } catch DaemonControlError.protocolMismatch(let server, let client) {
            XCTAssertEqual(server, 99)
            XCTAssertEqual(client, 1)
            XCTAssertEqual(attempts, 1)
        } catch {
            XCTFail("Unexpected error: \(error)")
        }
    }

    @MainActor
    func testRetryConnectThrowsLastErrorWhenBudgetExhausted() async {
        var attempts = 0
        do {
            try await SessionDaemonController.retryConnect(maxAttempts: 3, retryIntervalNanoseconds: 1_000_000) {
                attempts += 1
                throw DaemonControlError.timeout
            }
            XCTFail("Expected timeout error")
        } catch DaemonControlError.timeout {
            XCTAssertEqual(attempts, 3)
        } catch {
            XCTFail("Unexpected error: \(error)")
        }
    }

    // MARK: - Restored controller session count (no leaked initial pane)

    @MainActor
    func testRestoredControllerDoesNotLeakExtraInitialPane() {
        let paneA = UUID()
        let paneB = UUID()
        let layout: SessionLayoutNode = .split(
            PaneSplitNode(
                id: UUID(),
                axis: .horizontal,
                fraction: 0.5,
                first: .pane(PaneLeaf(paneID: paneA)),
                second: .pane(PaneLeaf(paneID: paneB))
            )
        )
        let backend: SessionBackendConfiguration = .defaultBackend(for: nil)
        let snapshots = [
            PaneSnapshot(id: paneA, backend: backend, workingDirectory: "/tmp"),
            PaneSnapshot(id: paneB, backend: backend, workingDirectory: "/tmp")
        ]
        let controller = WorkspaceSessionController(
            workingDirectory: "/tmp",
            savedLayout: layout,
            paneSnapshots: snapshots,
            focusedPaneID: paneA,
            zoomedPaneID: nil
        )
        XCTAssertEqual(Set(controller.sessions.keys), Set([paneA, paneB]))
        XCTAssertEqual(controller.sessions.count, 2)
        controller.terminateAll()
    }

    // MARK: - Notification settings defaults

    func testNotificationSettingsDefaultsEnableSoundAndAnyEnabled() {
        var settings = NotificationSettings()
        XCTAssertTrue(settings.playSound)
        XCTAssertTrue(settings.anyEnabled)

        settings.notifyOnDone = false
        settings.notifyOnBlocked = false
        settings.notifyOnError = false
        settings.notifyLongCommands = false
        XCTAssertFalse(settings.anyEnabled)
    }
}
