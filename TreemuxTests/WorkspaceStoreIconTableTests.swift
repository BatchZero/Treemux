//
//  WorkspaceStoreIconTableTests.swift
//  TreemuxTests
//

import XCTest
@testable import Treemux

/// Locks in the icons the sidebar shows while `WorkspaceStore` switches from
/// per-row generation to batch-built tables.
@MainActor
final class WorkspaceStoreIconTableTests: XCTestCase {

    /// Removes only workspace state; shared theme fixtures must survive the suite.
    private func clearState() throws {
        let stateFile = treemuxStateDirectoryURL().appendingPathComponent("workspace-state.json")
        if FileManager.default.fileExists(atPath: stateFile.path) {
            try FileManager.default.removeItem(at: stateFile)
        }
    }

    override func setUp() async throws { try clearState() }
    override func tearDown() async throws { try clearState() }

    private func writeState(_ records: [WorkspaceRecord]) throws {
        let dir = treemuxStateDirectoryURL()
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let state = PersistedWorkspaceState(version: 1, selectedWorkspaceID: nil, workspaces: records)
        try JSONEncoder().encode(state).write(to: dir.appendingPathComponent("workspace-state.json"))
    }

    private func repo(
        _ name: String,
        path: String? = nil,
        ssh: SSHTarget? = nil,
        icon: SidebarItemIcon? = nil
    ) -> WorkspaceRecord {
        WorkspaceRecord(
            id: UUID(), kind: .repository, name: name,
            repositoryPath: path, isPinned: false, isArchived: false,
            sshTarget: ssh, worktreeStates: [], worktreeOrder: nil,
            workspaceIcon: icon, worktreeIconOverrides: nil
        )
    }

    private func ssh(_ host: String, _ remotePath: String) -> SSHTarget {
        SSHTarget(host: host, port: 22, user: "root", identityFile: nil,
                  displayName: host, remotePath: remotePath)
    }

    /// The pre-table per-row formula, computed independently with the
    /// reference scorer.
    private func expectedIcon(for workspace: WorkspaceModel, in store: WorkspaceStore) -> SidebarItemIcon {
        if let override = workspace.workspaceIcon { return override }
        func seed(_ ws: WorkspaceModel) -> String {
            if let remote = ws.sshTarget?.remotePath, !remote.isEmpty {
                return (remote as NSString).lastPathComponent
            }
            return ws.repositoryRoot?.lastPathComponent ?? ws.name
        }
        let existing = store.workspaces
            .filter { $0.id != workspace.id && !$0.isArchived && $0.kind == .repository }
            .map {
                $0.workspaceIcon
                    ?? SidebarItemIcon.referenceRandomRepository(preferredSeed: seed($0), avoiding: [])
            }
        return SidebarItemIcon.referenceRandomRepository(preferredSeed: seed(workspace), avoiding: existing)
    }

    func testWorkspaceIconsMatchPerRowFormula() throws {
        let override = SidebarItemIcon(symbolName: "star.fill", palette: .gold, fillStyle: .solid)
        try writeState([
            repo("alpha", path: "/tmp/p/widgets"),
            repo("beta", path: "/tmp/q/widgets"),
            repo("gamma", path: "/tmp/api-server"),
            repo("delta", path: "/tmp/docs-site", icon: override),
            repo("remote-a", ssh: ssh("lab", "/home/x/HALO-Drag")),
            repo("remote-b", ssh: ssh("lab", "/home/x/CPSTwin.jl"))
        ])
        let store = WorkspaceStore()
        let repositories = store.workspaces.filter { $0.kind == .repository }
        XCTAssertEqual(repositories.count, 6)
        for ws in repositories {
            XCTAssertEqual(store.sidebarIcon(for: ws), expectedIcon(for: ws, in: store), ws.name)
        }
    }

    func testWorkspaceIconsFollowSiblingChangesAfterSave() throws {
        try writeState([repo("alpha", path: "/tmp/p/widgets")])
        let store = WorkspaceStore()
        let ws = try XCTUnwrap(store.workspaces.first { $0.name == "alpha" })
        _ = store.sidebarIcon(for: ws)

        // Same seed ("widgets") as `ws`, so `ws` must move off its top candidate.
        store.addWorkspaceFromPath(URL(fileURLWithPath: "/tmp/q/widgets"))
        XCTAssertEqual(store.sidebarIcon(for: ws), expectedIcon(for: ws, in: store))

        let sibling = try XCTUnwrap(store.workspaces.first { $0.repositoryRoot?.path == "/tmp/q/widgets" })
        XCTAssertEqual(store.sidebarIcon(for: sibling), expectedIcon(for: sibling, in: store))
    }

    // MARK: - Worktree icons

    private func makeWorktree(_ name: String, branch: String?) -> WorktreeModel {
        let url = URL(fileURLWithPath: "/srv/HALO-Drag/.worktrees/\(name)")
        return WorktreeModel(id: WorktreeModel.stableID(for: url), path: url,
                             branch: branch, headCommit: nil, isMainWorktree: false)
    }

    private func expectedWorktreeIcons(in ws: WorkspaceModel) -> [SidebarItemIcon] {
        let repositoryName = ws.repositoryRoot.map { $0.lastPathComponent } ?? ws.name
        let seeds = Dictionary(uniqueKeysWithValues: ws.worktrees.map { candidate in
            (candidate.path.path,
             "\(repositoryName)|\(candidate.branch ?? candidate.path.lastPathComponent)|\(candidate.path.path)")
        })
        let table = SidebarItemIcon.generatedWorktreeIcons(
            seedSourcesByID: seeds, overrides: ws.worktreeIconOverrides
        )
        return ws.worktrees.map { table[$0.path.path]! }
    }

    func testWorktreeIconsTrackTheirInputs() throws {
        let store = WorkspaceStore()
        let ws = WorkspaceModel(name: "HALO-Drag", kind: .repository,
                                repositoryRoot: URL(fileURLWithPath: "/srv/HALO-Drag"))
        ws.worktrees = [
            makeWorktree("a", branch: "main"),
            makeWorktree("b", branch: "feat/b"),
            makeWorktree("c", branch: "fix/c"),
            makeWorktree("d", branch: nil),
            makeWorktree("e", branch: "chore/e")
        ]
        func current() -> [SidebarItemIcon] { ws.worktrees.map { store.sidebarIcon(for: $0, in: ws) } }

        let first = current()
        XCTAssertEqual(first, expectedWorktreeIcons(in: ws))
        XCTAssertEqual(current(), first, "stable on repeated reads")

        // Branch rename changes the seeds.
        ws.worktrees[1] = makeWorktree("b", branch: "feat/renamed")
        XCTAssertEqual(current(), expectedWorktreeIcons(in: ws))

        // An override is returned as-is and shifts the siblings' avoid list.
        let override = SidebarItemIcon(symbolName: "star.fill", palette: .gold, fillStyle: .solid)
        ws.worktreeIconOverrides[ws.worktrees[0].path.path] = override
        XCTAssertEqual(store.sidebarIcon(for: ws.worktrees[0], in: ws), override)
        XCTAssertEqual(current(), expectedWorktreeIcons(in: ws))

        // Removing a worktree drops it from everyone's avoid list.
        ws.worktrees.removeLast()
        XCTAssertEqual(current(), expectedWorktreeIcons(in: ws))

        // Renaming the repository changes every seed.
        ws.repositoryRoot = URL(fileURLWithPath: "/srv/HALO-Drag-renamed")
        XCTAssertEqual(current(), expectedWorktreeIcons(in: ws))
    }
}
