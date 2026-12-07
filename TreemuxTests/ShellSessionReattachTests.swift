//
//  ShellSessionReattachTests.swift
//  TreemuxTests
//
//  Self-healing of daemon-managed panes: when the attach client goes away
//  while the daemon session is alive, the surface is recreated with backoff
//  instead of the pane showing "exited" (handoff §5 W3).
//

import XCTest
import AppKit
@testable import Treemux

/// Surface fake that records lifecycle calls; no real terminal.
@MainActor
private final class RecordingSurfaceController: ManagedTerminalSessionSurfaceController {
    var calls: [String] = []
    var latestLaunchConfiguration: TerminalLaunchConfiguration?
    let view = NSView()
    var onResize: ((Int, Int) -> Void)?
    var onTitleChange: ((String) -> Void)?
    var onWorkingDirectoryChange: ((String?) -> Void)?
    var onFocus: (() -> Void)?
    var onDesktopNotification: ((String, String?) -> Void)?
    var onUserInput: (() -> Void)?
    var isManagedSessionRunning: Bool { true }
    var onProcessExit: ((Int32?) -> Void)?
    func sendText(_ text: String) {}
    func focus() {}
    func setFocused(_ isFocused: Bool) {}
    func updateLaunchConfiguration(_ configuration: TerminalLaunchConfiguration) {
        latestLaunchConfiguration = configuration
    }
    func startManagedSessionIfNeeded() { calls.append("start") }
    func restartManagedSession() { calls.append("restart") }
    func terminateManagedSession() { calls.append("terminate") }
}

@MainActor
final class ShellSessionReattachTests: XCTestCase {
    private var surface: RecordingSurfaceController!
    private var session: ShellSession!
    private var savedDelays: [TimeInterval]!
    private var savedGrace: TimeInterval!
    private var savedStable: TimeInterval!
    private var savedHelperProvider: (() -> String?)!
    private var savedLivenessProvider: ((UUID) async -> SessionDaemonController.SessionLiveness)!

    override func setUp() async throws {
        savedDelays = SessionDaemonController.reattachDelays
        savedGrace = SessionDaemonController.attachReconcileGrace
        savedStable = ShellSession.reattachStableInterval
        savedHelperProvider = SessionDaemonController.shared.helperPathProvider
        savedLivenessProvider = SessionDaemonController.shared.sessionLivenessProvider
        SessionDaemonController.shared.sessionLivenessProvider = nil
        SessionDaemonController.reattachDelays = [0.05, 0.05, 0.05]
        ShellSession.reattachStableInterval = 0
        // Stand-in helper path so attach launch configurations can be built.
        SessionDaemonController.shared.helperPathProvider = { "/usr/bin/true" }
    }

    override func tearDown() async throws {
        session?.terminate()
        // The controller is a shared singleton: drop every summary these tests
        // injected so no other test sees phantom "background sessions".
        SessionDaemonController.shared.applySessions([])
        SessionDaemonController.reattachDelays = savedDelays
        SessionDaemonController.attachReconcileGrace = savedGrace
        ShellSession.reattachStableInterval = savedStable
        SessionDaemonController.shared.helperPathProvider = savedHelperProvider
        SessionDaemonController.shared.sessionLivenessProvider = savedLivenessProvider
    }

    private func makeSession() -> (RecordingSurfaceController, ShellSession) {
        let surface = RecordingSurfaceController()
        let session = ShellSession(
            backendConfiguration: .localShell(LocalShellConfig(shellPath: "/bin/zsh", arguments: ["--login"])),
            preferredWorkingDirectory: "/tmp",
            surfaceController: surface
        )
        self.surface = surface
        self.session = session
        return (surface, session)
    }

    private func summary(id: UUID, alive: Bool, attachedClients: Int) -> SessionSummary {
        SessionSummary(
            sessionID: id,
            alive: alive,
            exitCode: nil,
            title: "zsh",
            workingDirectory: "/tmp",
            backend: DaemonSpawnBackend(
                executable: "/bin/zsh", arguments: [], environment: [:],
                workingDirectory: "/tmp", displayName: "zsh"
            ),
            binding: nil,
            attachedClients: attachedClients,
            createdAt: Date(),
            lastActivityAt: Date(),
            pendingEventCount: 0,
            programStatus: nil,
            resume: nil
        )
    }

    /// Drives the pane into the daemon-managed state without a real daemon.
    private func adoptDaemonSession(alive: Bool) -> UUID {
        let (surface, session) = makeSession()
        let id = UUID()
        session.adoptDaemonSession(id)
        SessionDaemonController.shared.applySessions([summary(id: id, alive: alive, attachedClients: 1)])
        // The daemon would answer LIST with exactly this state.
        SessionDaemonController.shared.sessionLivenessProvider = { [weak self] lookup in
            guard let self else { return .exited }
            return self.session.daemonSessionID == lookup && alive ? .alive : .exited
        }
        surface.calls.removeAll()
        return id
    }

    private func waitUntil(_ timeout: TimeInterval = 2, _ condition: @MainActor () -> Bool) async -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if condition() { return true }
            try? await Task.sleep(nanoseconds: 20_000_000)
        }
        return condition()
    }

    // MARK: Tests

    func testAttachExitWithLiveSessionRecreatesTheSurface() async {
        let id = adoptDaemonSession(alive: true)

        surface.onProcessExit?(1)

        XCTAssertTrue(session.isReattaching, "a live session must not show as exited")
        XCTAssertEqual(session.lifecycle, .starting)
        XCTAssertEqual(session.daemonSessionID, id)
        XCTAssertTrue(session.reconnectError == nil)

        let restarted = await waitUntil { self.surface.calls.contains("restart") }
        XCTAssertTrue(restarted, "surface must be recreated: \(surface.calls)")
        let reattached = await waitUntil { !self.session.isReattaching }
        XCTAssertTrue(reattached)
        XCTAssertEqual(session.daemonSessionID, id, "the same daemon session is kept")
        XCTAssertTrue(surface.latestLaunchConfiguration?.command.arguments.contains(id.uuidString) ?? false)
        XCTAssertTrue(SessionDaemonController.shared.attachedSessionIDs.contains(id))
    }

    func testAttachExitWithDeadSessionShowsExited() async {
        let id = adoptDaemonSession(alive: false)

        surface.onProcessExit?(0)

        let exited = await waitUntil { self.session.lifecycle == .exited }
        XCTAssertTrue(exited, "a dead session is a real exit")
        XCTAssertFalse(session.isReattaching)
        XCTAssertTrue(session.reconnectError == nil)
        XCTAssertTrue(surface.calls.isEmpty, "no surface recreation for a dead session: \(surface.calls)")
        XCTAssertEqual(session.daemonSessionID, id)
    }

    func testGiveUpAfterConfiguredAttemptsOffersReattachRetry() async {
        let id = adoptDaemonSession(alive: true)
        SessionDaemonController.shared.helperPathProvider = { nil } // every attempt fails to build a launch

        surface.onProcessExit?(1)

        let failed = await waitUntil { self.session.reconnectError != nil }
        XCTAssertTrue(failed, "the failure bar must appear once the attempts are exhausted")
        XCTAssertFalse(session.isReattaching)
        XCTAssertEqual(session.lifecycle, .exited)
        XCTAssertEqual(session.daemonSessionID, id, "the session is still referenced so Retry can re-attach")

        SessionDaemonController.shared.helperPathProvider = { "/usr/bin/true" }
        session.retryReconnect()
        XCTAssertTrue(session.isReattaching, "Retry re-attaches instead of respawning")
        XCTAssertTrue(session.reconnectError == nil)
        let restarted = await waitUntil { self.surface.calls.contains("restart") }
        XCTAssertTrue(restarted, "\(surface.calls)")
    }

    func testTerminatingThePaneCancelsAPendingReattach() async {
        let id = adoptDaemonSession(alive: true)
        surface.onProcessExit?(1)
        XCTAssertTrue(session.isReattaching)

        session.terminate()
        try? await Task.sleep(nanoseconds: 150_000_000)

        XCTAssertFalse(session.isReattaching)
        XCTAssertNil(session.daemonSessionID)
        XCTAssertEqual(session.lifecycle, .exited)
        XCTAssertFalse(surface.calls.contains("restart"), "no late re-attach after close: \(surface.calls)")
        XCTAssertFalse(SessionDaemonController.shared.attachedSessionIDs.contains(id))
    }

    func testDoubleExitReportIsIgnored() async {
        _ = adoptDaemonSession(alive: false)
        surface.onProcessExit?(0)
        let exited = await waitUntil { self.session.lifecycle == .exited }
        XCTAssertTrue(exited)
        surface.onProcessExit?(0)
        try? await Task.sleep(nanoseconds: 100_000_000)
        XCTAssertEqual(session.lifecycle, .exited)
        XCTAssertTrue(session.reconnectError == nil)
    }

    // MARK: Controller reconciliation

    func testReconciliationReattachesWhenDaemonReportsNoAttachedClient() async {
        SessionDaemonController.attachReconcileGrace = 0
        let id = adoptDaemonSession(alive: true)

        // The daemon lists the session as alive with nobody attached: the
        // attach client died without libghostty noticing.
        SessionDaemonController.shared.applySessions([summary(id: id, alive: true, attachedClients: 0)])
        XCTAssertTrue(session.isReattaching, "the pane must be handed to its re-attach path")

        let restarted = await waitUntil { self.surface.calls.contains("restart") }
        XCTAssertTrue(restarted, "\(surface.calls)")

        // Re-attached and listed with a client again: nothing more happens.
        SessionDaemonController.shared.applySessions([summary(id: id, alive: true, attachedClients: 1)])
        let settled = await waitUntil { !self.session.isReattaching }
        XCTAssertTrue(settled)
    }

    func testReconciliationSkipsFreshlyAttachedPanes() async {
        SessionDaemonController.attachReconcileGrace = 60
        _ = adoptDaemonSession(alive: true)
        SessionDaemonController.shared.applySessions([summary(id: session.daemonSessionID!, alive: true, attachedClients: 0)])
        XCTAssertFalse(session.isReattaching, "the attach client may still be starting")
    }

    func testReconciliationSkipsPanesWithAttachedClients() async {
        SessionDaemonController.attachReconcileGrace = 0
        let id = adoptDaemonSession(alive: true)
        SessionDaemonController.shared.applySessions([summary(id: id, alive: true, attachedClients: 1)])
        XCTAssertFalse(session.isReattaching)
    }

    func testControlDisconnectKeepsAttachedSessions() {
        let id = adoptDaemonSession(alive: true)
        XCTAssertTrue(SessionDaemonController.shared.attachedSessionIDs.contains(id))
        // The daemon dropped the control connection only.
        SessionDaemonController.shared.handleControlDisconnect()
        XCTAssertTrue(SessionDaemonController.shared.attachedSessionIDs.contains(id),
                      "attached sessions stay attached when the control connection drops")
        XCTAssertFalse(SessionDaemonController.shared.isAvailable)
    }

    func testSnapshotPreservesPendingDaemonSessionIDAndTerminateCancelsInFlightStart() async {
        let savedID = UUID()
        let surface = RecordingSurfaceController()
        let session = ShellSession(
            backendConfiguration: .localShell(LocalShellConfig(shellPath: "/bin/zsh", arguments: ["--login"])),
            preferredWorkingDirectory: "/tmp",
            surfaceController: surface,
            initialDaemonSessionID: savedID
        )
        self.surface = surface
        self.session = session

        XCTAssertEqual(session.snapshot().sessionID, savedID, "snapshot before start must retain saved daemon sessionID")

        session.start()
        // Immediately after start(), while the async daemon connect task is still
        // queued, snapshot() must continue reporting the pending sessionID so
        // mid-launch saves never overwrite workspace-state.json with nil.
        XCTAssertEqual(session.snapshot().sessionID, savedID)

        // Terminating before the async start task resolves must cancel it so it
        // never resurrects a surface on the closed pane.
        session.terminate()
        try? await Task.sleep(nanoseconds: 100_000_000)

        XCTAssertEqual(session.lifecycle, .exited)
        XCTAssertNil(session.snapshot().sessionID)
        XCTAssertFalse(surface.calls.contains("start"), "cancelled start must not begin surface: \(surface.calls)")
    }
}
