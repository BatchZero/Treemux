//
//  LayoutStore.swift
//  treemux-helper
//
//  Server-owned single source of truth for window / workspace / worktree / tab /
//  split layout state (`<stateDir>/server/layout.json`).
//  Supports atomic mutations, optimistic-concurrency revision checks, debounced
//  atomic persistence, and multi-client change replication.
//

#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#else
import Musl
#endif
import Foundation

final class LayoutStore {

    enum MutationError: Error, Equatable {
        case revisionConflict(expected: UInt64, actual: UInt64)
        case workspaceNotFound(UUID)
        case worktreeNotFound(String)
        case tabNotFound(UUID)
        case paneNotFound(UUID)
        case cannotCloseLastPane
        case invalidSplitTarget(UUID)

        var code: String {
            switch self {
            case .revisionConflict: return "layout_conflict"
            case .workspaceNotFound: return "workspace_not_found"
            case .worktreeNotFound: return "worktree_not_found"
            case .tabNotFound: return "tab_not_found"
            case .paneNotFound: return "pane_not_found"
            case .cannotCloseLastPane: return "cannot_close_last_pane"
            case .invalidSplitTarget: return "invalid_split_target"
            }
        }

        var message: String {
            switch self {
            case .revisionConflict(let expected, let actual):
                return "layout revision conflict: expected \(expected), actual \(actual)"
            case .workspaceNotFound(let id):
                return "workspace not found: \(id)"
            case .worktreeNotFound(let path):
                return "worktree not found: \(path)"
            case .tabNotFound(let id):
                return "tab not found: \(id)"
            case .paneNotFound(let id):
                return "pane not found: \(id)"
            case .cannotCloseLastPane:
                return "cannot close the last pane in a tab; close the tab instead"
            case .invalidSplitTarget(let id):
                return "split target not found: \(id)"
            }
        }
    }

    static let persistDebounce: TimeInterval = 0.5

    let layoutURL: URL
    private let lock = NSLock()
    private let writeLock = NSLock()
    private var snapshot: ServerLayoutSnapshot
    private var dirty = false
    private var persistScheduled = false

    init(stateDirectory: URL) {
        self.layoutURL = DaemonPaths.layoutURL(stateDirectory: stateDirectory)
        if let loaded = Self.load(from: layoutURL) {
            self.snapshot = loaded
            DaemonLog.info("layout: loaded revision \(loaded.revision) (\(loaded.workspaces.count) workspace(s))")
        } else {
            self.snapshot = .empty
        }
    }

    func currentSnapshot() -> ServerLayoutSnapshot {
        lock.lock()
        defer { lock.unlock() }
        return snapshot
    }

    func referencedSessionIDs() -> Set<UUID> {
        lock.lock()
        defer { lock.unlock() }
        return snapshot.referencedSessionIDs
    }

    /// Applies an atomic layout mutation, bumps `revision`, schedules disk
    /// persistence, and returns the updated snapshot.
    func apply(_ request: LayoutMutateMessage) -> Result<ServerLayoutSnapshot, MutationError> {
        lock.lock()
        if let expected = request.expectedRevision, expected != snapshot.revision {
            let actual = snapshot.revision
            lock.unlock()
            return .failure(.revisionConflict(expected: expected, actual: actual))
        }

        var next = snapshot
        let applyResult = mutate(&next, with: request.mutation)
        switch applyResult {
        case .failure(let error):
            lock.unlock()
            return .failure(error)
        case .success:
            next.revision = snapshot.revision &+ 1
            next.updatedAt = Date()
            next.updatedByClientID = request.clientID
            snapshot = next
            dirty = true
            let shouldSchedule = !persistScheduled
            if shouldSchedule { persistScheduled = true }
            lock.unlock()
            if shouldSchedule {
                schedulePersist()
            }
            return .success(next)
        }
    }

    func persistIfDirty() {
        lock.lock()
        let isDirty = dirty
        lock.unlock()
        if isDirty { persistNow() }
    }

    func persistNow() {
        writeLock.lock()
        defer { writeLock.unlock() }
        lock.lock()
        let snap = snapshot
        let rev = snap.revision
        lock.unlock()

        do {
            let data = try DaemonMessageCoding.encode(snap)
            let tmpURL = layoutURL.appendingPathExtension("tmp.\(getpid())")
            guard FileManager.default.createFile(
                atPath: tmpURL.path,
                contents: data,
                attributes: [.posixPermissions: 0o600]
            ) else {
                DaemonLog.error("layout: cannot write \(tmpURL.path)")
                return
            }
            if rename(tmpURL.path, layoutURL.path) != 0 {
                DaemonLog.error("layout: rename failed: \(String(cString: strerror(errno)))")
                try? FileManager.default.removeItem(at: tmpURL)
                return
            }
            lock.lock()
            if snapshot.revision == rev { dirty = false }
            lock.unlock()
        } catch {
            DaemonLog.error("layout: encoding failed: \(error.localizedDescription)")
        }
    }

    // MARK: - Mutation implementation

    private func mutate(
        _ state: inout ServerLayoutSnapshot,
        with mutation: ServerLayoutMutation
    ) -> Result<Void, MutationError> {
        switch mutation {
        case .replaceSnapshot(let replacement):
            state = replacement
            return .success(())

        case .createTab(let workspaceID, let worktreePath, let tab):
            return mutateWorktree(&state, workspaceID: workspaceID, worktreePath: worktreePath) { wt in
                wt.tabs.append(tab)
                wt.selectedTabID = tab.id
                return .success(())
            }

        case .closeTab(let workspaceID, let worktreePath, let tabID):
            return mutateWorktree(&state, workspaceID: workspaceID, worktreePath: worktreePath) { wt in
                guard let idx = wt.tabs.firstIndex(where: { $0.id == tabID }) else {
                    return .failure(.tabNotFound(tabID))
                }
                wt.tabs.remove(at: idx)
                if wt.selectedTabID == tabID {
                    if wt.tabs.isEmpty {
                        wt.selectedTabID = nil
                    } else {
                        let nextIdx = min(idx, wt.tabs.count - 1)
                        wt.selectedTabID = wt.tabs[nextIdx].id
                    }
                }
                return .success(())
            }

        case .selectTab(let workspaceID, let worktreePath, let tabID):
            return mutateWorktree(&state, workspaceID: workspaceID, worktreePath: worktreePath) { wt in
                guard wt.tabs.contains(where: { $0.id == tabID }) else {
                    return .failure(.tabNotFound(tabID))
                }
                wt.selectedTabID = tabID
                return .success(())
            }

        case .renameTab(let workspaceID, let worktreePath, let tabID, let title):
            return mutateTab(&state, workspaceID: workspaceID, worktreePath: worktreePath, tabID: tabID) { tab in
                tab.title = title
                tab.isManuallyNamed = true
                return .success(())
            }

        case .splitPane(let workspaceID, let worktreePath, let tabID, let targetPaneID, let newPane, let axis, let newFirst, let fraction):
            return mutateTab(&state, workspaceID: workspaceID, worktreePath: worktreePath, tabID: tabID) { tab in
                var layout = tab.layout ?? .pane(targetPaneID)
                guard layout.splitPane(
                    targetPaneID: targetPaneID,
                    newPaneID: newPane.id,
                    axis: axis,
                    newFirst: newFirst,
                    fraction: fraction
                ) else {
                    return .failure(.paneNotFound(targetPaneID))
                }
                tab.layout = layout
                tab.panes.removeAll { $0.id == newPane.id }
                tab.panes.append(newPane)
                tab.focusedPaneID = newPane.id
                tab.zoomedPaneID = nil
                return .success(())
            }

        case .closePane(let workspaceID, let worktreePath, let tabID, let paneID):
            return mutateTab(&state, workspaceID: workspaceID, worktreePath: worktreePath, tabID: tabID) { tab in
                guard var layout = tab.layout else { return .failure(.paneNotFound(paneID)) }
                let existing = layout.paneIDs
                guard existing.contains(paneID) else { return .failure(.paneNotFound(paneID)) }
                guard existing.count > 1 else { return .failure(.cannotCloseLastPane) }
                guard layout.removePane(paneID) else { return .failure(.paneNotFound(paneID)) }
                tab.layout = layout
                tab.panes.removeAll { $0.id == paneID }
                if tab.focusedPaneID == paneID {
                    tab.focusedPaneID = layout.paneIDs.first
                }
                if tab.zoomedPaneID == paneID {
                    tab.zoomedPaneID = nil
                }
                return .success(())
            }

        case .focusPane(let workspaceID, let worktreePath, let tabID, let paneID):
            return mutateTab(&state, workspaceID: workspaceID, worktreePath: worktreePath, tabID: tabID) { tab in
                let valid = tab.layout?.paneIDs.contains(paneID) ?? tab.panes.contains(where: { $0.id == paneID })
                guard valid else { return .failure(.paneNotFound(paneID)) }
                tab.focusedPaneID = paneID
                return .success(())
            }

        case .zoomPane(let workspaceID, let worktreePath, let tabID, let paneID):
            return mutateTab(&state, workspaceID: workspaceID, worktreePath: worktreePath, tabID: tabID) { tab in
                if let paneID {
                    let valid = tab.layout?.paneIDs.contains(paneID) ?? tab.panes.contains(where: { $0.id == paneID })
                    guard valid else { return .failure(.paneNotFound(paneID)) }
                }
                tab.zoomedPaneID = paneID
                return .success(())
            }

        case .resizeSplit(let workspaceID, let worktreePath, let tabID, let splitID, let fraction):
            return mutateTab(&state, workspaceID: workspaceID, worktreePath: worktreePath, tabID: tabID) { tab in
                guard var layout = tab.layout,
                      layout.updateFraction(splitID: splitID, fraction: fraction, isManual: true) else {
                    return .failure(.invalidSplitTarget(splitID))
                }
                tab.layout = layout
                return .success(())
            }

        case .swapPanes(let workspaceID, let worktreePath, let tabID, let firstPaneID, let secondPaneID):
            return mutateTab(&state, workspaceID: workspaceID, worktreePath: worktreePath, tabID: tabID) { tab in
                guard var layout = tab.layout,
                      layout.swapPanes(firstPaneID, secondPaneID) else {
                    return .failure(.paneNotFound(firstPaneID))
                }
                tab.layout = layout
                return .success(())
            }
        }
    }

    private func mutateWorktree(
        _ state: inout ServerLayoutSnapshot,
        workspaceID: UUID,
        worktreePath: String,
        body: (inout ServerWorktreeRecord) -> Result<Void, MutationError>
    ) -> Result<Void, MutationError> {
        guard let wsIdx = state.workspaces.firstIndex(where: { $0.id == workspaceID }) else {
            return .failure(.workspaceNotFound(workspaceID))
        }
        if let wtIdx = state.workspaces[wsIdx].worktreeStates.firstIndex(where: { $0.worktreePath == worktreePath }) {
            return body(&state.workspaces[wsIdx].worktreeStates[wtIdx])
        }
        // Allow creating the worktree record on demand when adding tabs.
        var created = ServerWorktreeRecord(worktreePath: worktreePath, branch: nil, tabs: [], selectedTabID: nil)
        let res = body(&created)
        if case .success = res {
            state.workspaces[wsIdx].worktreeStates.append(created)
        }
        return res
    }

    private func mutateTab(
        _ state: inout ServerLayoutSnapshot,
        workspaceID: UUID,
        worktreePath: String,
        tabID: UUID,
        body: (inout ServerTabRecord) -> Result<Void, MutationError>
    ) -> Result<Void, MutationError> {
        mutateWorktree(&state, workspaceID: workspaceID, worktreePath: worktreePath) { wt in
            guard let tabIdx = wt.tabs.firstIndex(where: { $0.id == tabID }) else {
                return .failure(.tabNotFound(tabID))
            }
            return body(&wt.tabs[tabIdx])
        }
    }

    private func schedulePersist() {
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + Self.persistDebounce) { [weak self] in
            guard let self else { return }
            self.lock.lock()
            self.persistScheduled = false
            let shouldWrite = self.dirty
            self.lock.unlock()
            if shouldWrite {
                self.persistNow()
            }
        }
    }

    private static func load(from url: URL) -> ServerLayoutSnapshot? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        return try? DaemonMessageCoding.decode(ServerLayoutSnapshot.self, from: data)
    }
}
