import AppKit
import SwiftUI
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

    func testRemoteAndTmuxPanesPollScreenWithoutForegroundIdentity() {
        // Visible remote/tmux pane without agent identity still samples screen
        // heuristics on even ticks when OSC 7501 is absent.
        XCTAssertEqual(
            ActivityPollPlan.evaluate(
                tick: 2, isVisible: true, isDaemonManaged: true,
                hasAgentIdentity: false, usesProgramStatus: false, isStatusProtected: false,
                canInspectScreenWithoutIdentity: true
            ),
            ActivityPollPlan(pollForegroundProcess: false, pollScreenText: true)
        )
        XCTAssertEqual(
            ActivityPollPlan.evaluate(
                tick: 1, isVisible: true, isDaemonManaged: true,
                hasAgentIdentity: false, usesProgramStatus: false, isStatusProtected: false,
                canInspectScreenWithoutIdentity: true
            ),
            ActivityPollPlan(pollForegroundProcess: false, pollScreenText: false)
        )
        // Once OSC 7501 is active, remote/tmux screen reads stop.
        XCTAssertEqual(
            ActivityPollPlan.evaluate(
                tick: 2, isVisible: true, isDaemonManaged: true,
                hasAgentIdentity: false, usesProgramStatus: true, isStatusProtected: false,
                canInspectScreenWithoutIdentity: true
            ),
            ActivityPollPlan(pollForegroundProcess: false, pollScreenText: false)
        )
        // Hidden remote/tmux pane polls screen on the 3-second cadence so
        // background remote agents can enter working / blocked or return to idle.
        XCTAssertEqual(
            ActivityPollPlan.evaluate(
                tick: 3, isVisible: false, isDaemonManaged: false,
                hasAgentIdentity: false, usesProgramStatus: false, isStatusProtected: false,
                canInspectScreenWithoutIdentity: true
            ),
            ActivityPollPlan(pollForegroundProcess: false, pollScreenText: true)
        )
        XCTAssertEqual(
            ActivityPollPlan.evaluate(
                tick: 2, isVisible: false, isDaemonManaged: false,
                hasAgentIdentity: false, usesProgramStatus: false, isStatusProtected: false,
                canInspectScreenWithoutIdentity: true
            ),
            ActivityPollPlan(pollForegroundProcess: false, pollScreenText: false)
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

    // MARK: - Notification settings defaults & legacy decoding

    func testNotificationSettingsDefaultsEnableSoundAndAnyEnabled() {
        var settings = NotificationSettings()
        XCTAssertTrue(settings.playSound)
        XCTAssertEqual(settings.soundName, "Pop")
        XCTAssertTrue(settings.playSoundWhenVisible)
        XCTAssertTrue(settings.anyEnabled)

        settings.notifyOnDone = false
        settings.notifyOnBlocked = false
        settings.notifyOnError = false
        settings.notifyLongCommands = false
        XCTAssertFalse(settings.anyEnabled)
    }

    func testNotificationSettingsDecodesLegacyJSONWithoutPlaySoundWhenVisible() throws {
        let legacyJSON = Data("""
        {
          "notifyOnDone": true,
          "notifyOnBlocked": true,
          "notifyOnError": false,
          "notifyLongCommands": true,
          "longCommandThreshold": 15,
          "onlyWhenNotVisible": true,
          "playSound": false,
          "dockBadge": true,
          "perPaneRateLimit": 30
        }
        """.utf8)
        let decoded = try JSONDecoder().decode(NotificationSettings.self, from: legacyJSON)
        XCTAssertFalse(decoded.notifyOnError)
        XCTAssertFalse(decoded.playSound)
        XCTAssertEqual(decoded.soundName, "Pop")
        XCTAssertTrue(decoded.playSoundWhenVisible)
        XCTAssertEqual(decoded.longCommandThreshold, 15)
        XCTAssertEqual(decoded.perPaneRateLimit, 30)
    }

    // MARK: - Delivery channel decisions & sound mapping

    @MainActor
    func testDeliveryDecisionChannels() {
        let defaults = NotificationSettings()

        // Watching active pane with defaults: banners suppressed, sound still plays.
        XCTAssertEqual(
            AgentActivityCoordinator.deliveryDecision(
                for: .done, settings: defaults, isPaneVisible: true, isAppActive: true, isRateLimited: false
            ),
            AgentActivityCoordinator.DeliveryDecision(
                shouldPostSystemNotification: false,
                shouldShowInAppBanner: false,
                shouldPlaySound: true
            )
        )

        // Watching active pane with `playSoundWhenVisible == false`: everything silent.
        var silentWhenVisible = defaults
        silentWhenVisible.playSoundWhenVisible = false
        XCTAssertEqual(
            AgentActivityCoordinator.deliveryDecision(
                for: .done, settings: silentWhenVisible, isPaneVisible: true, isAppActive: true, isRateLimited: false
            ),
            AgentActivityCoordinator.DeliveryDecision(
                shouldPostSystemNotification: false,
                shouldShowInAppBanner: false,
                shouldPlaySound: false
            )
        )

        // Hidden tab while Treemux is frontmost: in-app banner + sound ONLY (no duplicate system banner).
        XCTAssertEqual(
            AgentActivityCoordinator.deliveryDecision(
                for: .blocked, settings: defaults, isPaneVisible: false, isAppActive: true, isRateLimited: false
            ),
            AgentActivityCoordinator.DeliveryDecision(
                shouldPostSystemNotification: false,
                shouldShowInAppBanner: true,
                shouldPlaySound: true
            )
        )

        // Treemux in background: system banner + sound ONLY (no in-app banner).
        XCTAssertEqual(
            AgentActivityCoordinator.deliveryDecision(
                for: .done, settings: defaults, isPaneVisible: true, isAppActive: false, isRateLimited: false
            ),
            AgentActivityCoordinator.DeliveryDecision(
                shouldPostSystemNotification: true,
                shouldShowInAppBanner: false,
                shouldPlaySound: true
            )
        )

        // Rate-limited: all channels suppressed.
        XCTAssertEqual(
            AgentActivityCoordinator.deliveryDecision(
                for: .done, settings: defaults, isPaneVisible: false, isAppActive: false, isRateLimited: true
            ),
            AgentActivityCoordinator.DeliveryDecision(
                shouldPostSystemNotification: false,
                shouldShowInAppBanner: false,
                shouldPlaySound: false
            )
        )
    }

    @MainActor
    func testResolvedSoundNameDefaultsToPopAndHonorsValidPresets() {
        XCTAssertEqual(UserNotificationService.resolvedSoundName(nil), NSSound.Name("Pop"))
        XCTAssertEqual(UserNotificationService.resolvedSoundName("UnknownSound"), NSSound.Name("Pop"))
        XCTAssertEqual(UserNotificationService.resolvedSoundName("Tink"), NSSound.Name("Tink"))
        XCTAssertEqual(UserNotificationService.resolvedSoundName("Hero"), NSSound.Name("Hero"))
    }

    @MainActor
    func testInAppBannerStackDeduplicatesSamePaneAndCapsAtThree() {
        let coordinator = AgentActivityCoordinator.shared
        for existing in coordinator.activeBanners {
            coordinator.dismissBanner(existing.id)
        }

        let pane1 = UUID()
        let pane2 = UUID()
        let pane3 = UUID()
        let pane4 = UUID()

        coordinator.presentBanner(.init(paneID: pane1, kind: .done, tool: .pi, title: "First", body: nil, workspaceName: "ws"))
        coordinator.presentBanner(.init(paneID: pane1, kind: .blocked, tool: .pi, title: "Updated", body: nil, workspaceName: "ws"))
        XCTAssertEqual(coordinator.activeBanners.count, 1)
        XCTAssertEqual(coordinator.activeBanners.first?.title, "Updated")

        coordinator.presentBanner(.init(paneID: pane2, kind: .done, tool: .codex, title: "Two", body: nil, workspaceName: "ws"))
        coordinator.presentBanner(.init(paneID: pane3, kind: .done, tool: .claudeCode, title: "Three", body: nil, workspaceName: "ws"))
        coordinator.presentBanner(.init(paneID: pane4, kind: .error, tool: .gemini, title: "Four", body: nil, workspaceName: "ws"))
        XCTAssertEqual(coordinator.activeBanners.count, 3)
        XCTAssertEqual(coordinator.activeBanners.map(\.title), ["Four", "Three", "Two"])

        for existing in coordinator.activeBanners {
            coordinator.dismissBanner(existing.id)
        }
    }

    @MainActor
    func testNotificationBannerAnchorsAtTopTrailingWindowChromeCorner() {
        XCTAssertEqual(AgentNotificationBannerOverlay.topInset, WindowChromeMetrics.topOuterInset)
        XCTAssertEqual(AgentNotificationBannerOverlay.trailingInset, Spacing.p8)

        var measuredOverlayMinY: CGFloat?
        var measuredSafeAreaTop: CGFloat?
        let theme = ThemeManager(appearance: .light, systemAppearance: NSAppearance(named: .aqua))
        let rootView = NavigationSplitView {
            Color.clear
                .ignoresSafeArea(.container, edges: .top)
        } detail: {
            Color.clear
                .ignoresSafeArea(.container, edges: .top)
        }
        .navigationSplitViewStyle(.prominentDetail)
        .treemuxWindowToolbar()
        .overlay(alignment: .topLeading) {
            Color.clear
                .frame(width: 1, height: 1)
                .onGeometryChange(for: CGFloat.self) { proxy in
                    proxy.frame(in: .global).minY
                } action: { _, minY in
                    measuredSafeAreaTop = minY
                }
        }
        .overlay(alignment: .topTrailing) {
            AgentNotificationBannerOverlay()
                .onGeometryChange(for: CGFloat.self) { proxy in
                    proxy.frame(in: .global).minY
                } action: { _, minY in
                    measuredOverlayMinY = minY
                }
                .ignoresSafeArea(.container, edges: .top)
        }
        .environment(theme)

        let host = NSHostingController(rootView: rootView)
        let window = NSWindow(contentViewController: host)
        window.setContentSize(NSSize(width: 800, height: 500))
        window.styleMask.insert(.fullSizeContentView)
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.titlebarSeparatorStyle = .none
        window.layoutIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        window.layoutIfNeeded()

        XCTAssertNotNil(measuredSafeAreaTop)
        if let measuredSafeAreaTop {
            XCTAssertGreaterThan(
                measuredSafeAreaTop,
                0,
                "Full-size toolbarless window still carries a non-zero top titlebar safe area inset"
            )
        }
        XCTAssertNotNil(measuredOverlayMinY, "Expected banner overlay geometry to be measured")
        if let measuredOverlayMinY {
            XCTAssertEqual(
                measuredOverlayMinY,
                0,
                accuracy: 1.0,
                "Banner overlay origin should sit at window top (0pt) so cards anchor at \(AgentNotificationBannerOverlay.topInset)pt, got \(measuredOverlayMinY)pt"
            )
        }
        window.close()
    }

    @MainActor
    func testActivatingNotificationBannerAndSystemNotificationExitsZoomAndRevealsTargetPane() {
        let store = WorkspaceStore()
        let coordinator = AgentActivityCoordinator.shared
        let previousStore = coordinator.store
        coordinator.store = store
        defer {
            for workspace in store.workspaces {
                workspace.terminateAllSessions()
            }
            for existing in coordinator.activeBanners {
                coordinator.dismissBanner(existing.id)
            }
            coordinator.store = previousStore
        }

        guard let workspace = store.selectedWorkspace,
              let controller = workspace.sessionController else {
            return XCTFail("Expected a selected workspace with a terminal session controller")
        }
        let firstPaneID = controller.layout.paneIDs[0]
        controller.splitPane(firstPaneID, axis: .horizontal)
        let secondPaneID = controller.layout.paneIDs[1]

        // Zoom the first pane so the second pane is hidden behind the zoomed view.
        controller.toggleZoom(for: firstPaneID)
        XCTAssertEqual(controller.zoomedPaneID, firstPaneID)
        XCTAssertEqual(controller.focusedPaneID, firstPaneID)

        // Clicking an in-app banner for the hidden pane must unzoom and jump to it.
        let banner = AgentActivityCoordinator.AgentBannerItem(
            paneID: secondPaneID,
            kind: .done,
            tool: .codex,
            title: "Codex finished",
            body: nil,
            workspaceName: workspace.name
        )
        coordinator.presentBanner(banner)
        coordinator.activateBanner(banner)

        XCTAssertNil(controller.zoomedPaneID)
        XCTAssertEqual(controller.focusedPaneID, secondPaneID)
        XCTAssertTrue(controller.session(for: secondPaneID)?.isFocusedInWorkspace == true)
        XCTAssertFalse(controller.session(for: firstPaneID)?.isFocusedInWorkspace == true)
        XCTAssertFalse(coordinator.activeBanners.contains(where: { $0.id == banner.id }))

        // Tapping a system notification while the second pane is zoomed must also unzoom and reveal the first pane.
        controller.toggleZoom(for: secondPaneID)
        XCTAssertEqual(controller.zoomedPaneID, secondPaneID)
        coordinator.handleActivation(userInfo: [NotificationRoutingKey.paneID: firstPaneID.uuidString])

        XCTAssertNil(controller.zoomedPaneID)
        XCTAssertEqual(controller.focusedPaneID, firstPaneID)
        XCTAssertTrue(controller.session(for: firstPaneID)?.isFocusedInWorkspace == true)
    }
}
