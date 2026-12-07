//
//  WorkspaceModelsTests.swift
//  TreemuxTests
//

import XCTest
@testable import Treemux

final class WorkspaceModelsTests: XCTestCase {

    func testWorkspaceRecordCodableRoundTrip() throws {
        let record = WorkspaceRecord(
            id: UUID(),
            kind: .repository,
            name: "my-project",
            repositoryPath: "/Users/test/code/my-project",
            isPinned: false,
            isArchived: false,
            sshTarget: nil,
            worktreeStates: [],
            worktreeOrder: nil,
            workspaceIcon: nil,
            worktreeIconOverrides: nil
        )
        let data = try JSONEncoder().encode(record)
        let decoded = try JSONDecoder().decode(WorkspaceRecord.self, from: data)
        XCTAssertEqual(decoded.name, "my-project")
        XCTAssertEqual(decoded.kind, .repository)
    }

    func testRemoteWorkspaceRecordCodable() throws {
        let target = SSHTarget(
            host: "server1", port: 22, user: "user1",
            identityFile: nil, displayName: "server1", remotePath: "/home/user1/proj"
        )
        let record = WorkspaceRecord(
            id: UUID(),
            kind: .repository,
            name: "proj",
            repositoryPath: nil,
            isPinned: false,
            isArchived: false,
            sshTarget: target,
            worktreeStates: [],
            worktreeOrder: nil,
            workspaceIcon: nil,
            worktreeIconOverrides: nil
        )
        let data = try JSONEncoder().encode(record)
        let decoded = try JSONDecoder().decode(WorkspaceRecord.self, from: data)
        XCTAssertEqual(decoded.kind, .repository)
        XCTAssertEqual(decoded.sshTarget?.host, "server1")
    }

    func testLegacyRemoteKindDecodesToRepository() throws {
        // Simulate old JSON with "remote" kind
        let json = """
        {"id":"00000000-0000-0000-0000-000000000001","kind":"remote","name":"proj","isPinned":false,"isArchived":false,"sshTarget":{"host":"server1","port":22,"user":"user1","displayName":"server1"},"worktreeStates":[]}
        """
        let data = json.data(using: .utf8)!
        let decoded = try JSONDecoder().decode(WorkspaceRecord.self, from: data)
        XCTAssertEqual(decoded.kind, .repository)
        XCTAssertEqual(decoded.sshTarget?.host, "server1")
    }

    func testPersistedWorkspaceStateCodable() throws {
        let state = PersistedWorkspaceState(
            version: 1,
            selectedWorkspaceID: nil,
            workspaces: []
        )
        let data = try JSONEncoder().encode(state)
        let decoded = try JSONDecoder().decode(PersistedWorkspaceState.self, from: data)
        XCTAssertEqual(decoded.version, 1)
        XCTAssertTrue(decoded.workspaces.isEmpty)
    }

    func testTabStateRecordCodableRoundTrip() throws {
        let tab = WorkspaceTabStateRecord(
            id: UUID(),
            title: "My Tab",
            isManuallyNamed: true,
            layout: .pane(PaneLeaf(paneID: UUID())),
            panes: [],
            focusedPaneID: nil,
            zoomedPaneID: nil
        )
        let data = try JSONEncoder().encode(tab)
        let decoded = try JSONDecoder().decode(WorkspaceTabStateRecord.self, from: data)
        XCTAssertEqual(decoded.title, "My Tab")
        XCTAssertTrue(decoded.isManuallyNamed)
    }

    func testTabStateRecordDefaultIsManuallyNamed() throws {
        let tab = WorkspaceTabStateRecord(
            id: UUID(),
            title: "Tab 1",
            layout: nil,
            panes: [],
            focusedPaneID: nil,
            zoomedPaneID: nil
        )
        XCTAssertFalse(tab.isManuallyNamed)
    }

    func testTabStateRecordMakeDefault() throws {
        let tab = WorkspaceTabStateRecord.makeDefault(workingDirectory: "/tmp/test")
        XCTAssertEqual(tab.title, "Tab 1")
        XCTAssertFalse(tab.isManuallyNamed)
        XCTAssertNotNil(tab.layout)
        XCTAssertEqual(tab.panes.count, 1)
        XCTAssertNotNil(tab.focusedPaneID)
    }

    func testTabStateRecordBackwardCompatibleDecoding() throws {
        // Simulate old JSON without isManuallyNamed
        let json = """
        {"id":"00000000-0000-0000-0000-000000000001","title":"Old Tab","panes":[]}
        """
        let data = json.data(using: .utf8)!
        let decoded = try JSONDecoder().decode(WorkspaceTabStateRecord.self, from: data)
        XCTAssertEqual(decoded.title, "Old Tab")
        XCTAssertFalse(decoded.isManuallyNamed)
    }

    func testPaneSnapshotCodable() throws {
        let snapshot = PaneSnapshot(
            id: UUID(),
            backend: .localShell(LocalShellConfig.defaultShell()),
            workingDirectory: "/Users/test/code"
        )
        let data = try JSONEncoder().encode(snapshot)
        let decoded = try JSONDecoder().decode(PaneSnapshot.self, from: data)
        XCTAssertEqual(decoded.workingDirectory, "/Users/test/code")
    }

    // MARK: - WorkspaceModel Tab Management Tests

    @MainActor
    func testWorkspaceModelInitializesWithOneDefaultTab() {
        let ws = WorkspaceModel(name: "test", kind: .localTerminal)
        XCTAssertEqual(ws.tabs.count, 1)
        XCTAssertNotNil(ws.activeTabID)
        XCTAssertEqual(ws.tabs.first?.id, ws.activeTabID)
    }

    @MainActor
    func testCreateTabAddsAndActivates() {
        let ws = WorkspaceModel(name: "test", kind: .localTerminal)
        let originalTabID = ws.activeTabID
        ws.createTab()
        XCTAssertEqual(ws.tabs.count, 2)
        XCTAssertNotEqual(ws.activeTabID, originalTabID)
    }

    @MainActor
    func testCloseTabRemovesAndSelectsAdjacent() {
        let ws = WorkspaceModel(name: "test", kind: .localTerminal)
        ws.createTab()
        ws.createTab()
        XCTAssertEqual(ws.tabs.count, 3)
        let middleTab = ws.tabs[1]
        ws.selectTab(middleTab.id)
        ws.closeTab(middleTab.id)
        XCTAssertEqual(ws.tabs.count, 2)
        XCTAssertNotNil(ws.activeTabID)
        XCTAssertFalse(ws.tabs.contains { $0.id == middleTab.id })
    }

    @MainActor
    func testCloseLastTabResultsInEmptyState() {
        let ws = WorkspaceModel(name: "test", kind: .localTerminal)
        let tabID = ws.tabs[0].id
        ws.closeTab(tabID)
        XCTAssertTrue(ws.tabs.isEmpty)
        XCTAssertNil(ws.activeTabID)
    }

    @MainActor
    func testRequestCloseOtherTabsKeepsContextTab() {
        let ws = WorkspaceModel(name: "test", kind: .localTerminal)
        ws.createTab()
        ws.createTab()
        let contextTabID = ws.tabs[1].id

        ws.requestCloseOtherTabs(keeping: contextTabID)

        XCTAssertEqual(ws.tabs.map(\.id), [contextTabID])
        XCTAssertEqual(ws.activeTabID, contextTabID)
    }

    @MainActor
    func testRequestCloseAllTabsResultsInEmptyState() {
        let ws = WorkspaceModel(name: "test", kind: .localTerminal)
        ws.createTab()
        ws.createTab()

        ws.requestCloseAllTabs()

        XCTAssertTrue(ws.tabs.isEmpty)
        XCTAssertNil(ws.activeTabID)
    }

    @MainActor
    func testRenameTabSetsManuallyNamed() {
        let ws = WorkspaceModel(name: "test", kind: .localTerminal)
        let tabID = ws.tabs[0].id
        ws.renameTab(tabID, title: "My Terminal")
        XCTAssertEqual(ws.tabs[0].title, "My Terminal")
        XCTAssertTrue(ws.tabs[0].isManuallyNamed)
    }

    @MainActor
    func testMoveTab() {
        let ws = WorkspaceModel(name: "test", kind: .localTerminal)
        ws.createTab()
        ws.createTab()
        let firstID = ws.tabs[0].id
        ws.moveTab(fromOffsets: IndexSet(integer: 0), toOffset: 3)
        XCTAssertEqual(ws.tabs.last?.id, firstID)
    }

    @MainActor
    func testSelectNextAndPreviousTabWraps() {
        let ws = WorkspaceModel(name: "test", kind: .localTerminal)
        ws.createTab()
        ws.createTab()
        ws.selectTab(ws.tabs[0].id)
        ws.selectPreviousTab()
        XCTAssertEqual(ws.activeTabID, ws.tabs[2].id)
        ws.selectNextTab()
        XCTAssertEqual(ws.activeTabID, ws.tabs[0].id)
    }

    @MainActor
    func testSelectTabByNumber() {
        let ws = WorkspaceModel(name: "test", kind: .localTerminal)
        ws.createTab()
        ws.createTab()
        let secondTabID = ws.tabs[1].id
        ws.selectTabByNumber(2)
        XCTAssertEqual(ws.activeTabID, secondTabID)
    }

    @MainActor
    func testRestoreTabStatePopulatesAllWorktrees() {
        let mainTab = WorkspaceTabStateRecord.makeDefault(workingDirectory: "/tmp/project", title: "Main Tab")
        let featureTab = WorkspaceTabStateRecord.makeDefault(workingDirectory: "/tmp/project-feature", title: "Feature Tab")

        let record = WorkspaceRecord(
            id: UUID(),
            kind: .repository,
            name: "test",
            repositoryPath: "/tmp/project",
            isPinned: false,
            isArchived: false,
            sshTarget: nil,
            worktreeStates: [
                WorktreeSessionStateRecord(
                    worktreePath: "/tmp/project",
                    branch: "main",
                    tabs: [mainTab],
                    selectedTabID: mainTab.id
                ),
                WorktreeSessionStateRecord(
                    worktreePath: "/tmp/project-feature",
                    branch: "feature",
                    tabs: [featureTab],
                    selectedTabID: featureTab.id
                )
            ],
            worktreeOrder: nil,
            workspaceIcon: nil,
            worktreeIconOverrides: nil
        )

        let ws = WorkspaceModel(from: record)

        // Active worktree (main) should have its tabs loaded
        XCTAssertEqual(ws.tabs.count, 1)
        XCTAssertEqual(ws.tabs[0].title, "Main Tab")

        // Switch to feature worktree — should restore saved tabs, not create default
        ws.switchToWorktree("/tmp/project-feature")
        XCTAssertEqual(ws.tabs.count, 1)
        XCTAssertEqual(ws.tabs[0].title, "Feature Tab")
    }

    @MainActor
    func testWorktreeStateRoundTripPersistence() {
        // Create workspace with two worktrees
        let mainTab = WorkspaceTabStateRecord.makeDefault(workingDirectory: "/tmp/project", title: "Main Tab")
        let featureTab1 = WorkspaceTabStateRecord.makeDefault(workingDirectory: "/tmp/project-feature", title: "Feature A")
        let featureTab2 = WorkspaceTabStateRecord.makeDefault(workingDirectory: "/tmp/project-feature", title: "Feature B")

        let record = WorkspaceRecord(
            id: UUID(),
            kind: .repository,
            name: "test",
            repositoryPath: "/tmp/project",
            isPinned: false,
            isArchived: false,
            sshTarget: nil,
            worktreeStates: [
                WorktreeSessionStateRecord(
                    worktreePath: "/tmp/project",
                    branch: "main",
                    tabs: [mainTab],
                    selectedTabID: mainTab.id
                ),
                WorktreeSessionStateRecord(
                    worktreePath: "/tmp/project-feature",
                    branch: "feature",
                    tabs: [featureTab1, featureTab2],
                    selectedTabID: featureTab2.id
                )
            ],
            worktreeOrder: nil,
            workspaceIcon: nil,
            worktreeIconOverrides: nil
        )

        // First load
        let ws = WorkspaceModel(from: record)

        // Serialize back
        let saved = ws.toRecord()

        // Verify both worktrees are in the serialized output
        XCTAssertEqual(saved.worktreeStates.count, 2)

        let mainState = saved.worktreeStates.first(where: { $0.worktreePath == "/tmp/project" })
        let featureState = saved.worktreeStates.first(where: { $0.worktreePath == "/tmp/project-feature" })

        XCTAssertNotNil(mainState)
        XCTAssertEqual(mainState?.tabs.count, 1)
        XCTAssertEqual(mainState?.tabs[0].title, "Main Tab")

        XCTAssertNotNil(featureState)
        XCTAssertEqual(featureState?.tabs.count, 2)
        XCTAssertEqual(featureState?.tabs[0].title, "Feature A")
        XCTAssertEqual(featureState?.tabs[1].title, "Feature B")
        XCTAssertEqual(featureState?.selectedTabID, featureTab2.id)
    }

    @MainActor
    func testSessionControllerRestoresLayout() {
        let paneA = UUID()
        let paneB = UUID()
        let savedLayout: SessionLayoutNode = .split(PaneSplitNode(
            axis: .horizontal,
            first: .pane(PaneLeaf(paneID: paneA)),
            second: .pane(PaneLeaf(paneID: paneB))
        ))
        let snapshots = [
            PaneSnapshot(id: paneA, backend: .localShell(LocalShellConfig.defaultShell()), workingDirectory: "/tmp/a"),
            PaneSnapshot(id: paneB, backend: .localShell(LocalShellConfig.defaultShell()), workingDirectory: "/tmp/b")
        ]

        let ctrl = WorkspaceSessionController(
            workingDirectory: "/tmp",
            savedLayout: savedLayout,
            paneSnapshots: snapshots,
            focusedPaneID: paneB,
            zoomedPaneID: nil
        )

        // Layout should be the saved split, not a single pane
        XCTAssertEqual(ctrl.layout.paneIDs.count, 2)
        XCTAssertTrue(ctrl.layout.paneIDs.contains(paneA))
        XCTAssertTrue(ctrl.layout.paneIDs.contains(paneB))
        XCTAssertEqual(ctrl.focusedPaneID, paneB)
    }

    @MainActor
    func testRestoringTmuxPanePreservesOriginalBackendInSnapshot() {
        let paneID = UUID()
        let originalBackend = SessionBackendConfiguration.localShell(LocalShellConfig(
            shellPath: "/bin/fish",
            arguments: ["-l"]
        ))
        let controller = WorkspaceSessionController(
            workingDirectory: "/tmp",
            savedLayout: .pane(PaneLeaf(paneID: paneID)),
            paneSnapshots: [PaneSnapshot(
                id: paneID,
                backend: originalBackend,
                workingDirectory: "/tmp",
                detectedTmuxSession: "dev"
            )],
            focusedPaneID: paneID,
            zoomedPaneID: nil
        )

        XCTAssertEqual(controller.sessionSnapshots().first?.backend, originalBackend)
    }

    @MainActor
    func testWorktreeSwitchPreservesAndRestoresState() {
        let ws = WorkspaceModel(
            name: "test",
            kind: .repository,
            repositoryRoot: URL(fileURLWithPath: "/tmp/project")
        )

        // Start on main worktree, create a second tab
        XCTAssertEqual(ws.tabs.count, 1)
        ws.createTab()
        XCTAssertEqual(ws.tabs.count, 2)
        let mainTabIDs = ws.tabs.map(\.id)

        // Switch to feature worktree
        ws.switchToWorktree("/tmp/project-feature")
        XCTAssertEqual(ws.tabs.count, 1) // New worktree starts with default tab
        let featureTabID = ws.tabs[0].id
        XCTAssertFalse(mainTabIDs.contains(featureTabID))

        // Switch back to main — should have 2 tabs again
        ws.switchToWorktree("/tmp/project")
        XCTAssertEqual(ws.tabs.count, 2)
        XCTAssertEqual(Set(ws.tabs.map(\.id)), Set(mainTabIDs))

        // Switch back to feature — should have 1 tab with correct ID
        ws.switchToWorktree("/tmp/project-feature")
        XCTAssertEqual(ws.tabs.count, 1)
        XCTAssertEqual(ws.tabs[0].id, featureTabID)
    }

    @MainActor
    func testReadOnlySessionResolutionReusesControllerForUnloadedRemoteWorktree() throws {
        let target = SSHTarget(
            host: "example.test",
            port: 22,
            user: "developer",
            identityFile: nil,
            displayName: "example.test",
            remotePath: "/srv/project"
        )
        let ws = WorkspaceModel(
            name: "test",
            kind: .repository,
            sshTarget: target
        )
        let featurePath = "/srv/project-feature-dashboard"

        let first = try XCTUnwrap(ws.sessionController(forWorktreePathReadOnly: featurePath))
        let second = try XCTUnwrap(ws.sessionController(forWorktreePathReadOnly: featurePath))

        XCTAssertTrue(first === second)
        XCTAssertEqual(ws.activeWorktreePath, "/srv/project")
    }

    @MainActor
    func testReadOnlyInactiveWorktreePaneChangesPersistAndRestore() throws {
        let mainPath = "/tmp/project"
        let featurePath = "/tmp/project-feature"
        let mainTab = WorkspaceTabStateRecord.makeDefault(workingDirectory: mainPath)
        let featureTab = WorkspaceTabStateRecord.makeDefault(workingDirectory: featurePath)
        let record = WorkspaceRecord(
            id: UUID(),
            kind: .repository,
            name: "test",
            repositoryPath: mainPath,
            isPinned: false,
            isArchived: false,
            sshTarget: nil,
            worktreeStates: [
                WorktreeSessionStateRecord(
                    worktreePath: mainPath,
                    branch: "main",
                    tabs: [mainTab],
                    selectedTabID: mainTab.id
                ),
                WorktreeSessionStateRecord(
                    worktreePath: featurePath,
                    branch: "feature",
                    tabs: [featureTab],
                    selectedTabID: featureTab.id
                )
            ],
            worktreeOrder: nil,
            workspaceIcon: nil,
            worktreeIconOverrides: nil
        )
        let workspace = WorkspaceModel(from: record)
        let controller = try XCTUnwrap(
            workspace.sessionController(forWorktreePathReadOnly: featurePath)
        )
        let originalPane = try XCTUnwrap(controller.focusedPaneID)

        controller.splitPane(originalPane, axis: .vertical)
        controller.toggleZoom()
        guard case .split(let split) = controller.layout else {
            return XCTFail("expected split layout")
        }
        controller.updateSplitFraction(splitID: split.id, fraction: 0.72)
        try XCTUnwrap(controller.session(for: originalPane)).onFocus?()

        XCTAssertEqual(workspace.activeWorktreePath, mainPath)
        let saved = workspace.toRecord()
        let featureState = try XCTUnwrap(
            saved.worktreeStates.first { $0.worktreePath == featurePath }
        )
        XCTAssertEqual(featureState.tabs.first?.layout?.paneIDs.count, 2)
        XCTAssertEqual(featureState.tabs.first?.focusedPaneID, originalPane)
        let savedLayout = try XCTUnwrap(featureState.tabs.first?.layout)
        guard case .split(let savedSplit) = savedLayout else {
            return XCTFail("expected saved split layout")
        }
        XCTAssertEqual(savedSplit.fraction, 0.72, accuracy: 0.001)

        let restored = WorkspaceModel(from: saved)
        let restoredController = try XCTUnwrap(
            restored.sessionController(forWorktreePathReadOnly: featurePath)
        )
        XCTAssertEqual(restoredController.layout.paneIDs.count, 2)
        XCTAssertEqual(restoredController.focusedPaneID, originalPane)
        guard case .split(let restoredSplit) = restoredController.layout else {
            return XCTFail("expected restored split layout")
        }
        XCTAssertEqual(restoredSplit.fraction, 0.72, accuracy: 0.001)
    }

    @MainActor
    func testToRecordSerializesTabs() {
        let ws = WorkspaceModel(name: "test", kind: .localTerminal)
        ws.createTab()
        let record = ws.toRecord()
        XCTAssertFalse(record.worktreeStates.isEmpty)
        XCTAssertEqual(record.worktreeStates[0].tabs.count, 2)
        XCTAssertNotNil(record.worktreeStates[0].selectedTabID)
    }

    // MARK: - SessionBackendConfiguration.defaultBackend(for:)

    func testDefaultBackendWithNilTargetReturnsLocalShell() {
        let backend = SessionBackendConfiguration.defaultBackend(for: nil)
        if case .localShell = backend {
            // expected
        } else {
            XCTFail("Expected .localShell, got \(backend)")
        }
    }

    func testDefaultBackendWithSSHTargetReturnsSSH() {
        let target = SSHTarget(
            host: "server1", port: 22, user: "user1",
            identityFile: nil, displayName: "server1", remotePath: "/home/user1"
        )
        let backend = SessionBackendConfiguration.defaultBackend(for: target)
        if case .ssh(let config) = backend {
            XCTAssertEqual(config.target.host, "server1")
            XCTAssertNil(config.remoteCommand)
        } else {
            XCTFail("Expected .ssh, got \(backend)")
        }
    }

    // MARK: - makeDefault(sshTarget:)

    func testMakeDefaultWithSSHTargetCreatesSSHBackend() {
        let target = SSHTarget(
            host: "server1", port: 22, user: "user1",
            identityFile: nil, displayName: "server1", remotePath: "/home/user1"
        )
        let tab = WorkspaceTabStateRecord.makeDefault(
            workingDirectory: "/home/user1",
            sshTarget: target
        )
        XCTAssertEqual(tab.panes.count, 1)
        if case .ssh(let config) = tab.panes[0].backend {
            XCTAssertEqual(config.target.host, "server1")
        } else {
            XCTFail("Expected .ssh backend, got \(tab.panes[0].backend)")
        }
    }

    func testMakeDefaultWithoutSSHTargetCreatesLocalShell() {
        let tab = WorkspaceTabStateRecord.makeDefault(workingDirectory: "/tmp/test")
        XCTAssertEqual(tab.panes.count, 1)
        if case .localShell = tab.panes[0].backend {
            // expected
        } else {
            XCTFail("Expected .localShell backend")
        }
    }

    // MARK: - WorkspaceSessionController sshTarget tests

    @MainActor
    func testEnsureSessionWithSSHTargetCreatesSSHSession() {
        let target = SSHTarget(
            host: "server1", port: 22, user: "user1",
            identityFile: nil, displayName: "server1", remotePath: "/home/user1"
        )
        let ctrl = WorkspaceSessionController(workingDirectory: "/home/user1", sshTarget: target)
        let paneID = ctrl.layout.paneIDs.first!
        let session = ctrl.ensureSession(for: paneID)
        if case .ssh(let config) = session.backendConfiguration {
            XCTAssertEqual(config.target.host, "server1")
        } else {
            XCTFail("Expected .ssh backend, got \(session.backendConfiguration)")
        }
    }

    @MainActor
    func testEnsureSessionWithoutSSHTargetCreatesLocalShell() {
        let ctrl = WorkspaceSessionController(workingDirectory: "/tmp/test")
        let paneID = ctrl.layout.paneIDs.first!
        let session = ctrl.ensureSession(for: paneID)
        if case .localShell = session.backendConfiguration {
            // expected
        } else {
            XCTFail("Expected .localShell backend")
        }
    }

    @MainActor
    func testConvenienceInitFallbackUsesSSHTarget() {
        let target = SSHTarget(
            host: "server1", port: 22, user: "user1",
            identityFile: nil, displayName: "server1", remotePath: "/home/user1"
        )
        let paneID = UUID()
        let savedLayout: SessionLayoutNode = .pane(PaneLeaf(paneID: paneID))
        // Empty snapshots to trigger fallback path
        let ctrl = WorkspaceSessionController(
            workingDirectory: "/home/user1",
            sshTarget: target,
            savedLayout: savedLayout,
            paneSnapshots: [],
            focusedPaneID: paneID,
            zoomedPaneID: nil
        )
        defer { ctrl.terminateAll() }
        // The pane exists in layout but had no snapshot, so ensureSession creates it
        let session = ctrl.ensureSession(for: paneID)
        if case .ssh(let config) = session.backendConfiguration {
            XCTAssertEqual(config.target.host, "server1")
        } else {
            XCTFail("Expected .ssh backend from fallback, got \(session.backendConfiguration)")
        }
    }

    @MainActor
    func testOnPaneStateChangedFiringOnPaneOperations() {
        let ctrl = WorkspaceSessionController(workingDirectory: "/tmp/test")
        defer { ctrl.terminateAll() }
        var callbackCount = 0
        ctrl.onPaneStateChanged = { callbackCount += 1 }

        let paneID = ctrl.layout.paneIDs.first!

        // splitPane should fire callback
        ctrl.splitPane(paneID, axis: .horizontal)
        XCTAssertEqual(callbackCount, 1)

        // toggleZoom should fire callback
        ctrl.toggleZoom()
        XCTAssertEqual(callbackCount, 2)

        // focusNext should fire callback (now 2 panes to cycle through)
        ctrl.focusNext()
        XCTAssertEqual(callbackCount, 3)
    }

    // MARK: - Sessions exist before views render (no creation in body)

    /// Views resolve sessions with the non-mutating `session(for:)`; a session
    /// created inside `body` bumps `AgentActivityCoordinator.activityRevision`
    /// mid-update, which crashes AttributeGraph when the sidebar is in the same
    /// pass. So every pane must already have its session once the layout is
    /// mutated, and `ensureSession` must only ever return an existing one.
    @MainActor
    func testEveryLayoutPaneHasASessionWithoutEnsureSession() throws {
        let ctrl = WorkspaceSessionController(workingDirectory: "/tmp/test")
        defer { ctrl.terminateAll() }

        // Initial pane: created together with the controller.
        let initialPane = try XCTUnwrap(ctrl.layout.paneIDs.first)
        let initialSession = try XCTUnwrap(ctrl.session(for: initialPane))

        // Split: the new pane is rendered in the very next update pass, so its
        // session must exist before `splitPane` returns.
        ctrl.splitPane(initialPane, axis: .horizontal)
        let newPane = try XCTUnwrap(ctrl.focusedPaneID)
        let newSession = try XCTUnwrap(ctrl.session(for: newPane))
        XCTAssertFalse(newSession === initialSession)
        for pane in ctrl.layout.paneIDs {
            XCTAssertNotNil(ctrl.session(for: pane), "pane \(pane) has no session")
        }

        // ensureSession is identity-preserving from here on.
        XCTAssertTrue(ctrl.ensureSession(for: newPane) === newSession)
    }

    /// `existingSessionController` is the body-safe lookup: it never creates a
    /// controller (which would start sessions and bump `sessionActivityRevision`).
    @MainActor
    func testExistingSessionControllerNeverCreatesAController() throws {
        let ws = WorkspaceModel(name: "term", kind: .localTerminal)
        let tabID = try XCTUnwrap(ws.activeTabID)
        let revision = ws.sessionActivityRevision

        XCTAssertNil(ws.existingSessionController)
        XCTAssertNil(ws.existingController(forTabID: tabID, worktreePath: ws.activeWorktreePath))
        XCTAssertFalse(ws.hasAnyRunningSessions)
        XCTAssertEqual(ws.sessionActivityRevision, revision, "lookup must not create anything")

        // Event-time creation still goes through the creating accessor.
        XCTAssertNotNil(ws.sessionController)
        XCTAssertTrue(
            ws.existingSessionController
                === ws.existingController(forTabID: tabID, worktreePath: ws.activeWorktreePath)
        )
        ws.terminateAllSessions()
    }

    /// Regression for the "closing a tab quits the app" crash: after Cmd+W the
    /// next tab becomes active in the same update pass as the sidebar, so its
    /// controller must be resolvable without creating anything from `body`.
    @MainActor
    func testClosingActiveTabLetsNextTabResolveWithoutCreatingSessions() throws {
        let ws = WorkspaceModel(name: "term", kind: .localTerminal)
        defer { ws.terminateAllSessions() }
        let first = try XCTUnwrap(ws.activeTabID)
        _ = ws.sessionController // first tab is on screen → has a controller
        ws.createTab()
        ws.selectTab(first)
        let second = try XCTUnwrap(ws.tabs.last?.id)

        ws.closeTab(first)
        XCTAssertEqual(ws.activeTabID, second)

        // What `WorkspaceTabContainerView.body` does: lookup only. The second
        // tab was never rendered, so no controller exists yet.
        let revision = ws.sessionActivityRevision
        XCTAssertNil(ws.existingSessionController)
        XCTAssertEqual(ws.sessionActivityRevision, revision, "body lookup must not create the controller")

        // The deferred `.task` fallback then creates it outside the update.
        XCTAssertNotNil(ws.sessionController)
        XCTAssertTrue(ws.existingSessionController === ws.existingController(forTabID: second, worktreePath: ws.activeWorktreePath))
    }

    // MARK: - closePane last-pane detection

    @MainActor
    func testClosePaneReturnsWasLastPane() {
        let ws = WorkspaceModel(name: "test", kind: .localTerminal)
        let tabID = ws.tabs[0].id
        ws.selectTab(tabID)
        guard let controller = ws.sessionController else {
            XCTFail("Expected session controller")
            return
        }
        let paneIDs = controller.layout.paneIDs
        XCTAssertEqual(paneIDs.count, 1)

        let wasLast = controller.closePane(paneIDs[0])
        XCTAssertTrue(wasLast)
    }

    @MainActor
    func testClosePaneReturnsFalseWhenMultiplePanes() {
        let ws = WorkspaceModel(name: "test", kind: .localTerminal)
        let tabID = ws.tabs[0].id
        ws.selectTab(tabID)
        guard let controller = ws.sessionController else {
            XCTFail("Expected session controller")
            return
        }
        let firstPaneID = controller.layout.paneIDs[0]
        controller.splitPane(firstPaneID, axis: .horizontal)
        XCTAssertEqual(controller.layout.paneIDs.count, 2)

        let wasLast = controller.closePane(firstPaneID)
        XCTAssertFalse(wasLast)
    }

    // MARK: - Section Persistence & Remote Group Display Title Tests

    func testPersistedWorkspaceStateWithCollapsedSections() throws {
        let state = PersistedWorkspaceState(
            version: 1,
            selectedWorkspaceID: nil,
            workspaces: [],
            collapsedSections: ["local", "myserver|root"]
        )
        let data = try JSONEncoder().encode(state)
        let decoded = try JSONDecoder().decode(PersistedWorkspaceState.self, from: data)
        XCTAssertEqual(decoded.collapsedSections, ["local", "myserver|root"])
    }

    func testPersistedWorkspaceStateNilCollapsedSections() throws {
        let state = PersistedWorkspaceState(
            version: 1,
            selectedWorkspaceID: nil,
            workspaces: [],
            collapsedSections: nil
        )
        let data = try JSONEncoder().encode(state)
        let decoded = try JSONDecoder().decode(PersistedWorkspaceState.self, from: data)
        XCTAssertNil(decoded.collapsedSections)
    }

    func testPersistedWorkspaceStateBackwardsCompatibility() throws {
        let json = """
        {"version":1,"selectedWorkspaceID":null,"workspaces":[]}
        """
        let data = json.data(using: .utf8)!
        let decoded = try JSONDecoder().decode(PersistedWorkspaceState.self, from: data)
        XCTAssertNil(decoded.collapsedSections)
        XCTAssertNil(decoded.collapsedWorkspaces)
        XCTAssertNil(decoded.remoteGroupOrder)
    }

    func testPersistedWorkspaceStateWithCollapsedWorkspaces() throws {
        let wsA = UUID()
        let wsB = UUID()
        let state = PersistedWorkspaceState(
            version: 1,
            selectedWorkspaceID: nil,
            workspaces: [],
            collapsedWorkspaces: [wsA, wsB]
        )
        let data = try JSONEncoder().encode(state)
        let decoded = try JSONDecoder().decode(PersistedWorkspaceState.self, from: data)
        XCTAssertEqual(decoded.collapsedWorkspaces, [wsA, wsB])
    }

    func testPersistedWorkspaceStateNilCollapsedWorkspaces() throws {
        let state = PersistedWorkspaceState(
            version: 1,
            selectedWorkspaceID: nil,
            workspaces: [],
            collapsedWorkspaces: nil
        )
        let data = try JSONEncoder().encode(state)
        let decoded = try JSONDecoder().decode(PersistedWorkspaceState.self, from: data)
        XCTAssertNil(decoded.collapsedWorkspaces)
    }

    func testPersistedWorkspaceStateRemoteGroupOrderRoundTrip() throws {
        let state = PersistedWorkspaceState(
            version: 1,
            selectedWorkspaceID: nil,
            workspaces: [],
            remoteGroupOrder: ["beta|root", "alpha|root"]
        )
        let data = try JSONEncoder().encode(state)
        let decoded = try JSONDecoder().decode(PersistedWorkspaceState.self, from: data)

        XCTAssertEqual(decoded.remoteGroupOrder, ["beta|root", "alpha|root"])
    }

    func testSidebarSectionPersistenceKey() {
        let local = SidebarSection.local
        XCTAssertEqual(local.persistenceKey, "local")

        let remote = SidebarSection.remote(groupKey: "server1|root", displayTitle: "server1 (root@10.0.0.1)")
        XCTAssertEqual(remote.persistenceKey, "server1|root")
    }

    @MainActor
    func testRemoteGroupDisplayTitle() {
        let targetWithUser = SSHTarget(
            host: "192.168.1.100", port: 22, user: "root",
            identityFile: nil, displayName: "my-server", remotePath: nil
        )
        XCTAssertEqual(
            WorkspaceStore.remoteGroupDisplayTitle(for: targetWithUser),
            "my-server (root@192.168.1.100)"
        )

        let targetWithoutUser = SSHTarget(
            host: "192.168.1.100", port: 22, user: nil,
            identityFile: nil, displayName: "my-server", remotePath: nil
        )
        XCTAssertEqual(
            WorkspaceStore.remoteGroupDisplayTitle(for: targetWithoutUser),
            "my-server (192.168.1.100)"
        )
    }

    // MARK: - Built-in Default Terminal Tests

    func testWorkspaceRecordBuiltInFlagRoundTrip() throws {
        let record = WorkspaceRecord(
            id: WorkspaceModel.builtInDefaultTerminalID,
            kind: .localTerminal,
            name: "~",
            repositoryPath: NSHomeDirectory(),
            isPinned: false,
            isArchived: false,
            sshTarget: nil,
            worktreeStates: [],
            worktreeOrder: nil,
            workspaceIcon: nil,
            worktreeIconOverrides: nil,
            isBuiltInDefaultTerminal: true
        )
        let data = try JSONEncoder().encode(record)
        let decoded = try JSONDecoder().decode(WorkspaceRecord.self, from: data)
        XCTAssertTrue(decoded.isBuiltInDefaultTerminal)
        XCTAssertEqual(decoded.id, WorkspaceModel.builtInDefaultTerminalID)
    }

    func testWorkspaceRecordLegacyDecodingDefaultsBuiltInFalse() throws {
        let json = """
        {"id":"00000000-0000-0000-0000-000000000099","kind":"repository","name":"proj","isPinned":false,"isArchived":false,"worktreeStates":[]}
        """
        let data = json.data(using: .utf8)!
        let decoded = try JSONDecoder().decode(WorkspaceRecord.self, from: data)
        XCTAssertFalse(decoded.isBuiltInDefaultTerminal)
    }

    // MARK: - Undo Close (D6)

    private func pane(_ id: UUID) -> PaneSnapshot {
        PaneSnapshot(id: id, backend: .localShell(LocalShellConfig(shellPath: "/bin/zsh", arguments: [])), workingDirectory: "/tmp")
    }

    @MainActor
    func testReopenPutsAClosedTabBackAtItsOldPosition() {
        let ws = WorkspaceModel(name: "repo", kind: .repository, repositoryRoot: URL(fileURLWithPath: "/tmp/repo"))
        func tab(_ title: String) -> WorkspaceTabStateRecord {
            let paneID = UUID()
            return WorkspaceTabStateRecord(title: title, layout: .pane(PaneLeaf(paneID: paneID)), panes: [pane(paneID)], focusedPaneID: paneID)
        }
        let t1 = tab("a"), closedTab = tab("b"), t3 = tab("c")
        ws.tabs = [t1, closedTab, t3]
        ws.tabs.remove(at: 1)

        let record = ClosedTabRecord(workspaceID: ws.id, worktreePath: ws.activeWorktreePath, tab: closedTab, closedPaneID: nil, tabIndex: 1)
        XCTAssertTrue(ws.reopen(record))
        XCTAssertEqual(ws.tabs.map(\.id), [t1.id, closedTab.id, t3.id], "the tab returns between its old neighbours")
        XCTAssertEqual(ws.activeTabID, closedTab.id)
    }

    @MainActor
    func testReopenRefusesARecordWhoseWorktreeIsGone() {
        let ws = WorkspaceModel(name: "repo", kind: .repository, repositoryRoot: URL(fileURLWithPath: "/tmp/repo"))
        let record = ClosedTabRecord(workspaceID: ws.id, worktreePath: "/tmp/repo/.worktrees/removed", tab: ws.tabs[0], closedPaneID: nil, tabIndex: 0)
        XCTAssertFalse(ws.reopen(record))
        XCTAssertEqual(ws.tabs.count, 1)
    }

    @MainActor
    func testReopenRestoresThePaneExactlyWhenNothingElseMoved() throws {
        let ws = WorkspaceModel(name: "repo", kind: .repository, repositoryRoot: URL(fileURLWithPath: "/tmp/repo"))
        let tabID = ws.tabs[0].id
        let ctrl = ws.controller(forTabID: tabID, worktreePath: ws.activeWorktreePath)
        defer { ctrl.terminateAll() }
        let a = try XCTUnwrap(ctrl.focusedPaneID)
        ctrl.splitPane(a, axis: .vertical)
        let b = try XCTUnwrap(ctrl.focusedPaneID)
        let before = ctrl.layout
        XCTAssertEqual(before.paneIDs, [a, b])

        // Close b (final here: the test daemon owns nothing), then take it back.
        let tabBeforeClose = try XCTUnwrap(ws.toRecord().worktreeStates.first?.tabs.first)
        XCTAssertEqual(tabBeforeClose.panes.map(\.id), [a, b])
        XCTAssertFalse(ctrl.closePane(b))
        XCTAssertEqual(ctrl.layout.paneIDs, [a])

        let record = ClosedTabRecord(workspaceID: ws.id, worktreePath: ws.activeWorktreePath, tab: tabBeforeClose, closedPaneID: b, tabIndex: 0)
        XCTAssertTrue(ws.reopen(record))
        XCTAssertEqual(ctrl.layout, before, "same split, same fraction, same place")
        XCTAssertNotNil(ctrl.session(for: b))
        XCTAssertEqual(ctrl.focusedPaneID, b)
        XCTAssertEqual(ws.activeTabID, tabID)
    }

    @MainActor
    func testReopenFallsBackToASplitNextToTheFocusedPaneWhenTheLayoutChanged() throws {
        let ws = WorkspaceModel(name: "repo", kind: .repository, repositoryRoot: URL(fileURLWithPath: "/tmp/repo"))
        let tabID = ws.tabs[0].id
        let ctrl = ws.controller(forTabID: tabID, worktreePath: ws.activeWorktreePath)
        defer { ctrl.terminateAll() }
        let a = try XCTUnwrap(ctrl.focusedPaneID)
        ctrl.splitPane(a, axis: .vertical)
        let b = try XCTUnwrap(ctrl.focusedPaneID)
        let tabBeforeClose = try XCTUnwrap(ws.toRecord().worktreeStates.first?.tabs.first)
        XCTAssertFalse(ctrl.closePane(b))

        // The user keeps working: a new pane appears where b was.
        ctrl.splitPane(a, axis: .vertical)
        let c = try XCTUnwrap(ctrl.focusedPaneID)
        XCTAssertEqual(Set(ctrl.layout.paneIDs), [a, c])

        let record = ClosedTabRecord(workspaceID: ws.id, worktreePath: ws.activeWorktreePath, tab: tabBeforeClose, closedPaneID: b, tabIndex: 0)
        XCTAssertTrue(ws.reopen(record))
        XCTAssertEqual(Set(ctrl.layout.paneIDs), [a, b, c])
        XCTAssertEqual(ctrl.focusedPaneID, b, "the reopened pane takes focus")
        // b landed next to the focused pane (c), on a new horizontal split.
        XCTAssertEqual(ctrl.layout.paneID(in: .left, from: b), c)
    }

    @MainActor
    func testReopenWhenThePaneIsAlreadyBackOnlyShowsIt() throws {
        let ws = WorkspaceModel(name: "repo", kind: .repository, repositoryRoot: URL(fileURLWithPath: "/tmp/repo"))
        let tabID = ws.tabs[0].id
        let ctrl = ws.controller(forTabID: tabID, worktreePath: ws.activeWorktreePath)
        defer { ctrl.terminateAll() }
        let a = try XCTUnwrap(ctrl.focusedPaneID)
        let tab = try XCTUnwrap(ws.toRecord().worktreeStates.first?.tabs.first)
        let record = ClosedTabRecord(workspaceID: ws.id, worktreePath: ws.activeWorktreePath, tab: tab, closedPaneID: a, tabIndex: 0)
        ws.selectTab(tabID)
        XCTAssertTrue(ws.reopen(record))
        XCTAssertEqual(ctrl.layout.paneIDs, [a], "no duplicate pane")
        XCTAssertEqual(ctrl.focusedPaneID, a)
    }
}
