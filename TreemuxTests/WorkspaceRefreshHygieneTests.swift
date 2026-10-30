//
//  WorkspaceRefreshHygieneTests.swift
//  TreemuxTests
//

import XCTest
@testable import Treemux

/// Background git refreshes and session lifecycle must only invalidate the
/// sidebar when something it shows actually changed.
@MainActor
final class WorkspaceRefreshHygieneTests: XCTestCase {

    /// Removes only workspace state; shared theme fixtures must survive the suite.
    private func clearState() throws {
        let stateFile = treemuxStateDirectoryURL().appendingPathComponent("workspace-state.json")
        if FileManager.default.fileExists(atPath: stateFile.path) {
            try FileManager.default.removeItem(at: stateFile)
        }
    }

    override func setUp() async throws { try clearState() }
    override func tearDown() async throws { try clearState() }

    private func worktree(_ path: String, branch: String?, main: Bool = false) -> WorktreeModel {
        let url = URL(fileURLWithPath: path)
        return WorktreeModel(id: WorktreeModel.stableID(for: url), path: url, branch: branch,
                             headCommit: "abc123", isMainWorktree: main)
    }

    private func snapshot(branch: String, worktrees: [WorktreeModel]) -> RepositorySnapshot {
        RepositorySnapshot(
            currentBranch: branch,
            headCommit: "abc123",
            worktrees: worktrees,
            status: RepositoryStatusSnapshot(changedFileCount: 0, aheadCount: 0, behindCount: 0, untrackedCount: 0)
        )
    }

    private func makeRepository(worktreeOrder: [String] = []) -> WorkspaceModel {
        WorkspaceModel(name: "repo", kind: .repository,
                       repositoryRoot: URL(fileURLWithPath: "/srv/repo"),
                       worktreeOrder: worktreeOrder)
    }

    // MARK: - Snapshot merge

    func testRepeatedIdenticalSnapshotReportsNoVisibleChange() {
        let store = WorkspaceStore()
        let ws = makeRepository()
        let snap = snapshot(branch: "main", worktrees: [
            worktree("/srv/repo", branch: "main", main: true),
            worktree("/srv/repo/.worktrees/a", branch: "feat/a")
        ])
        XCTAssertTrue(store.applyRepositorySnapshot(snap, to: ws), "first merge sets branch + worktrees")
        let before = ws.worktrees
        XCTAssertFalse(store.applyRepositorySnapshot(snap, to: ws), "identical snapshot is a no-op")
        XCTAssertEqual(ws.worktrees, before)
    }

    func testBranchChangeReportsVisibleChange() {
        let store = WorkspaceStore()
        let ws = makeRepository()
        let worktrees = [worktree("/srv/repo", branch: "main", main: true)]
        store.applyRepositorySnapshot(snapshot(branch: "main", worktrees: worktrees), to: ws)
        XCTAssertTrue(store.applyRepositorySnapshot(snapshot(branch: "develop", worktrees: worktrees), to: ws))
        XCTAssertEqual(ws.currentBranch, "develop")
    }

    func testWorktreeBranchChangeReportsVisibleChangeAndKeepsID() {
        let store = WorkspaceStore()
        let ws = makeRepository()
        let original = worktree("/srv/repo/.worktrees/a", branch: "feat/a")
        store.applyRepositorySnapshot(snapshot(branch: "main", worktrees: [original]), to: ws)
        let renamed = WorktreeModel(id: UUID(), path: original.path, branch: "feat/renamed",
                                    headCommit: "abc123", isMainWorktree: false)
        XCTAssertTrue(store.applyRepositorySnapshot(snapshot(branch: "main", worktrees: [renamed]), to: ws))
        XCTAssertEqual(ws.worktrees.first?.id, original.id, "existing worktree keeps its ID")
        XCTAssertEqual(ws.worktrees.first?.branch, "feat/renamed")
    }

    func testStatusOnlyChangeIsNotAVisibleChange() {
        let store = WorkspaceStore()
        let ws = makeRepository()
        let worktrees = [worktree("/srv/repo", branch: "main", main: true)]
        store.applyRepositorySnapshot(snapshot(branch: "main", worktrees: worktrees), to: ws)
        let dirty = RepositorySnapshot(
            currentBranch: "main", headCommit: "abc123", worktrees: worktrees,
            status: RepositoryStatusSnapshot(changedFileCount: 3, aheadCount: 1, behindCount: 0, untrackedCount: 2)
        )
        XCTAssertFalse(store.applyRepositorySnapshot(dirty, to: ws))
        XCTAssertEqual(ws.repositoryStatus?.changedFileCount, 3, "status is still recorded")
    }

    // MARK: - Session activity signal

    func testSessionActivityRevisionTracksControllerLifecycle() throws {
        let ws = WorkspaceModel(name: "term", kind: .localTerminal)
        let start = ws.sessionActivityRevision
        XCTAssertFalse(ws.hasAnyRunningSessions)

        _ = try XCTUnwrap(ws.sessionController)   // lazily creates the controller
        XCTAssertTrue(ws.hasAnyRunningSessions)
        XCTAssertGreaterThan(ws.sessionActivityRevision, start)

        let afterCreate = ws.sessionActivityRevision
        _ = ws.sessionController                  // existing controller: no change
        XCTAssertEqual(ws.sessionActivityRevision, afterCreate)

        ws.closeTab(try XCTUnwrap(ws.activeTabID))
        XCTAssertFalse(ws.hasAnyRunningSessions)
        XCTAssertGreaterThan(ws.sessionActivityRevision, afterCreate)
    }

    func testTerminateAllSessionsBumpsRevisionOnlyWhenSomethingWasRunning() throws {
        let ws = WorkspaceModel(name: "term", kind: .localTerminal)
        let idle = ws.sessionActivityRevision
        ws.terminateAllSessions()
        XCTAssertEqual(ws.sessionActivityRevision, idle, "nothing was running")

        _ = try XCTUnwrap(ws.sessionController)
        let running = ws.sessionActivityRevision
        ws.terminateAllSessions()
        XCTAssertFalse(ws.hasAnyRunningSessions)
        XCTAssertGreaterThan(ws.sessionActivityRevision, running)
    }

    func testRemovedWorktreeSessionsBumpRevision() throws {
        let ws = makeRepository()
        let featurePath = "/srv/repo/.worktrees/a"
        _ = try XCTUnwrap(ws.sessionController(forWorktreePathReadOnly: featurePath))
        XCTAssertTrue(ws.hasRunningSessions(forWorktreePath: featurePath))
        let before = ws.sessionActivityRevision

        ws.cleanupRemovedWorktrees(currentPaths: ["/srv/repo"], fallbackPath: "/srv/repo")
        XCTAssertFalse(ws.hasRunningSessions(forWorktreePath: featurePath))
        XCTAssertGreaterThan(ws.sessionActivityRevision, before)
        ws.terminateAllSessions()
    }

    // MARK: - Sidebar fingerprint

    func testFingerprintIgnoresActiveWorktreePath() {
        let ws = makeRepository()
        let feature = worktree("/srv/repo/.worktrees/a", branch: "feat/a")
        ws.worktrees = [worktree("/srv/repo", branch: "main", main: true), feature]
        let before = SidebarCoordinator.dataFingerprint(workspaces: [ws], remoteGroups: [], detached: [])
        ws.switchToWorktree(feature.path.path)
        let after = SidebarCoordinator.dataFingerprint(workspaces: [ws], remoteGroups: [], detached: [])
        XCTAssertEqual(before, after, "switching worktrees must not force a full sidebar reload")
    }

    func testFingerprintTracksBranchChanges() {
        let ws = makeRepository()
        let before = SidebarCoordinator.dataFingerprint(workspaces: [ws], remoteGroups: [], detached: [])
        ws.currentBranch = "develop"
        let after = SidebarCoordinator.dataFingerprint(workspaces: [ws], remoteGroups: [], detached: [])
        XCTAssertNotEqual(before, after)
    }

    // MARK: - Real git refresh

    private func makeGitRepository() async throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("treemux-hygiene-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        _ = try await ShellCommandRunner.shell(
            "git init -q && git -c user.email=t@t -c user.name=t commit -q --allow-empty -m init",
            workingDirectory: url
        )
        return url.resolvingSymlinksInPath()
    }

    func testRepeatedRefreshWithoutChangesDoesNotBumpGeneration() async throws {
        let repo = try await makeGitRepository()
        defer { try? FileManager.default.removeItem(at: repo) }
        let store = WorkspaceStore()
        let ws = WorkspaceModel(name: "git", kind: .repository, repositoryRoot: repo)
        store.workspaces = [ws]

        await store.refreshWorkspace(ws)
        XCTAssertFalse(ws.worktrees.isEmpty, "first refresh discovers the main worktree")
        let generation = store.workspaceMetadataGeneration

        await store.refreshWorkspace(ws)
        XCTAssertEqual(store.workspaceMetadataGeneration, generation,
                       "an unchanged repository must not invalidate the sidebar")
    }

    /// `cleanupRemovedWorktrees` can move the active worktree to the fallback
    /// path even when git reports no visible change (e.g. the active path is
    /// a spelling of the root that git does not list). The sidebar's
    /// "current" badge depends on it, so that move must still be signalled.
    func testActiveWorktreeFallbackStillBumpsGeneration() async throws {
        let repo = try await makeGitRepository()
        defer { try? FileManager.default.removeItem(at: repo) }
        let store = WorkspaceStore()
        let ws = WorkspaceModel(name: "git", kind: .repository, repositoryRoot: repo)
        store.workspaces = [ws]
        await store.refreshWorkspace(ws)
        let mainPath = try XCTUnwrap(ws.worktrees.first?.path.path)

        // Point the active worktree at a path git will not report.
        ws.switchToWorktree(repo.appendingPathComponent("not-a-worktree").path)
        let generation = store.workspaceMetadataGeneration

        await store.refreshWorkspace(ws)
        XCTAssertEqual(ws.activeWorktreePath, mainPath, "cleanup falls back to the main worktree")
        XCTAssertGreaterThan(store.workspaceMetadataGeneration, generation,
                             "the fallback moved the current badge, so the sidebar must refresh")
        ws.terminateAllSessions()
    }

    func testPersistedWorktreeOrderIsAppliedBeforeComparison() {
        let store = WorkspaceStore()
        let ws = makeRepository(worktreeOrder: ["/srv/repo/.worktrees/b", "/srv/repo/.worktrees/a"])
        let a = worktree("/srv/repo/.worktrees/a", branch: "a")
        let b = worktree("/srv/repo/.worktrees/b", branch: "b")
        store.applyRepositorySnapshot(snapshot(branch: "main", worktrees: [a, b]), to: ws)
        XCTAssertEqual(ws.worktrees.map(\.branch), ["b", "a"])
        XCTAssertFalse(store.applyRepositorySnapshot(snapshot(branch: "main", worktrees: [a, b]), to: ws),
                       "git order differs from display order, but the sorted result is unchanged")
    }
}
