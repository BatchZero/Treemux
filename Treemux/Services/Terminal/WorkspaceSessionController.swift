//
//  WorkspaceSessionController.swift
//  Treemux
//

import Foundation
import Observation

/// Manages multiple ShellSessions for a workspace's split pane layout.
///
/// Invariant: every pane in `layout` has a live entry in `sessions` as soon as
/// the layout is mutated (`init`, `splitPane`), never while a view is being
/// rendered. Views resolve sessions with the non-mutating `session(for:)`; they
/// must not create one in `body`; starting a `ShellSession` registers with
/// `AgentActivityCoordinator` and bumps observed state, which AttributeGraph
/// rejects with "Modifying state during view update" (a fatal error) whenever
/// the sidebar is part of the same update pass — e.g. when closing a tab.
@MainActor
@Observable
final class WorkspaceSessionController {
    private(set) var sessions: [UUID: ShellSession] = [:]
    var layout: SessionLayoutNode
    var focusedPaneID: UUID? {
        didSet {
            updateSessionFocusStates()
        }
    }
    var zoomedPaneID: UUID?

    /// Called after pane operations to notify the workspace model of state changes.
    @ObservationIgnored var onPaneStateChanged: (() -> Void)?
    /// Resolves the daemon binding (workspace / worktree / tab / pane) for a
    /// pane, so daemon sessions created here can be listed under their origin.
    /// Set by `WorkspaceModel.controller(forTabID:worktreePath:)`.
    @ObservationIgnored var daemonBindingProvider: ((UUID) -> DaemonSessionBinding?)?
    /// Fired when a pane's daemon session id changes so the tab snapshot
    /// (which persists that id) is written to disk.
    @ObservationIgnored var onDaemonSessionChanged: (() -> Void)?
    /// Set by `WorkspaceModel.controller(forTabID:)`: offered a pane that is
    /// about to close together with the daemon session that owns its process.
    /// Return `true` to keep that process alive so the close can be undone
    /// (see `ClosedPaneHistory`); the pane is then released, not terminated.
    @ObservationIgnored var holdClosingPane: ((_ paneID: UUID, _ daemonSessionID: UUID) -> Bool)?
    /// Dynamic preference lookup for whether splits auto-balance on mutations.
    @ObservationIgnored var autobalanceSplitsProvider: (() -> Bool)?
    /// Local fallback used when `autobalanceSplitsProvider` is unset (e.g. unit tests).
    @ObservationIgnored var autobalanceSplits: Bool = true
    /// Last measured split-canvas size in points, used by `splitPaneBestFit(_:)`
    /// and cross-tab adoption to pick the natural split axis.
    @ObservationIgnored var lastMeasuredCanvasSize: CGSize = .zero

    private var shouldAutobalanceSplits: Bool {
        autobalanceSplitsProvider?() ?? autobalanceSplits
    }

    private let workingDirectory: String
    private let sshTarget: SSHTarget?

    // MARK: - Initialization

    init(workingDirectory: String, sshTarget: SSHTarget? = nil) {
        self.workingDirectory = workingDirectory
        self.sshTarget = sshTarget
        let initialPaneID = UUID()
        self.layout = .pane(PaneLeaf(paneID: initialPaneID))
        self.focusedPaneID = initialPaneID
        // See the type-level invariant: the initial pane's session exists before
        // any view renders this controller.
        sessions[initialPaneID] = makeSession(for: initialPaneID)
    }

    /// Creates a controller restoring a previously saved layout and pane snapshots.
    /// If savedLayout is nil or paneSnapshots is empty, falls back to single-pane default.
    init(
        workingDirectory: String,
        sshTarget: SSHTarget? = nil,
        savedLayout: SessionLayoutNode?,
        paneSnapshots: [PaneSnapshot],
        focusedPaneID: UUID?,
        zoomedPaneID: UUID?
    ) {
        self.workingDirectory = workingDirectory
        self.sshTarget = sshTarget

        guard let savedLayout, !paneSnapshots.isEmpty else {
            let initialPaneID = UUID()
            self.layout = .pane(PaneLeaf(paneID: initialPaneID))
            self.focusedPaneID = initialPaneID
            sessions[initialPaneID] = makeSession(for: initialPaneID)
            return
        }

        // Restore the saved layout tree without spawning a throwaway initial pane.
        self.layout = savedLayout

        // Create sessions from saved snapshots
        let snapshotMap = Dictionary(paneSnapshots.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        for paneID in savedLayout.paneIDs {
            let session = makeRestoredSession(snapshotMap[paneID], paneID: paneID)
            configure(session, paneID: paneID)
            session.startIfNeeded()
            sessions[paneID] = session
        }

        // Restore focus and zoom state
        self.focusedPaneID = focusedPaneID ?? savedLayout.paneIDs.first
        self.zoomedPaneID = zoomedPaneID
    }

    /// Creates a controller that adopts an already-running session moved out of
    /// another tab, keeping its shell process and terminal buffer untouched.
    init(
        workingDirectory: String,
        sshTarget: SSHTarget? = nil,
        adoptingSession session: ShellSession,
        paneID: UUID
    ) {
        self.workingDirectory = workingDirectory
        self.sshTarget = sshTarget
        self.layout = .pane(PaneLeaf(paneID: paneID))
        self.focusedPaneID = paneID
        configure(session, paneID: paneID)
        sessions[paneID] = session
        updateSessionFocusStates()
    }

    // MARK: - Session management

    /// Returns the session for the given pane, creating and starting it if needed.
    /// Only for event-time callers (menu actions, deferred `.task` fallbacks,
    /// tests) — never call this from a view `body`; use `session(for:)` there.
    func ensureSession(for paneID: UUID) -> ShellSession {
        if let existing = sessions[paneID] { return existing }
        let session = makeSession(for: paneID)
        sessions[paneID] = session
        return session
    }

    /// Builds and starts a fresh session for `paneID` without storing it.
    private func makeSession(for paneID: UUID) -> ShellSession {
        let session = ShellSession(
            id: paneID,
            backendConfiguration: .defaultBackend(for: sshTarget),
            preferredWorkingDirectory: workingDirectory
        )
        configure(session, paneID: paneID)
        session.startIfNeeded()
        return session
    }

    /// Builds a session for a pane that comes back from a snapshot: it
    /// re-attaches to the daemon session the snapshot records when that is
    /// still alive, otherwise `start()` spawns the recorded backend anew.
    private func makeRestoredSession(_ snapshot: PaneSnapshot?, paneID: UUID) -> ShellSession {
        let backend = snapshot?.backend ?? .defaultBackend(for: sshTarget)
        let detectedTmuxSession = snapshot?.detectedTmuxSession
        let reconnectBackend = ReconnectBackendResolver.resolve(
            originalBackend: backend,
            detectedTmuxSession: detectedTmuxSession
        )
        let initialLaunchBackend = reconnectBackend == backend ? nil : reconnectBackend

        return ShellSession(
            id: paneID,
            backendConfiguration: backend,
            preferredWorkingDirectory: snapshot?.workingDirectory ?? workingDirectory,
            initialLaunchBackend: initialLaunchBackend,
            initialDetectedTmuxSession: detectedTmuxSession == "tmux" ? nil : detectedTmuxSession,
            initialDaemonSessionID: snapshot?.sessionID
        )
    }

    private func configure(_ session: ShellSession, paneID: UUID) {
        session.onFocus = { [weak self] in
            guard let self, self.focusedPaneID != paneID else { return }
            self.focusedPaneID = paneID
            self.onPaneStateChanged?()
        }
        session.onWorkspaceAction = { [weak self] action in
            self?.handleWorkspaceAction(action, from: paneID)
        }
        session.daemonBindingProvider = { [weak self] in
            self?.daemonBindingProvider?(paneID)
        }
        session.onDaemonSessionChanged = { [weak self] in
            self?.onPaneStateChanged?()
            self?.onDaemonSessionChanged?()
        }
    }

    /// Returns the session for the given pane without creating it.
    func session(for paneID: UUID) -> ShellSession? {
        sessions[paneID]
    }

    // MARK: - Pane splitting

    /// Splits the given pane along the specified axis, inserting a new pane.
    func splitPane(_ paneID: UUID, axis: SplitAxis, placement: PaneSplitPlacement = .after) {
        let newPaneID = UUID()
        if layout.split(paneID: paneID, axis: axis, newPaneID: newPaneID, placement: placement) {
            if shouldAutobalanceSplits {
                layout.autobalance(respectingManual: true)
            }
            // The new pane is rendered in the next update pass; its session must
            // already exist by then (see the type-level invariant).
            sessions[newPaneID] = makeSession(for: newPaneID)
            zoomedPaneID = nil
            focusedPaneID = newPaneID
        }
        onPaneStateChanged?()
    }

    /// Splits the given pane along its longer dimension (horizontal when wider
    /// than tall, vertical when taller than wide).
    func splitPaneBestFit(_ paneID: UUID, paneSize: CGSize? = nil) {
        let resolvedSize = paneSize ?? measuredSize(for: paneID)
        let axis = resolvedSize.map(SessionLayoutNode.bestFitAxis(for:)) ?? .horizontal
        splitPane(paneID, axis: axis, placement: .after)
    }

    /// Returns the measured frame size for `paneID` using the last recorded
    /// canvas dimensions, or nil if no canvas size has been recorded yet.
    func measuredSize(for paneID: UUID) -> CGSize? {
        guard lastMeasuredCanvasSize.width > 0, lastMeasuredCanvasSize.height > 0 else {
            return nil
        }
        let bounds = CGRect(origin: .zero, size: lastMeasuredCanvasSize)
        return PaneLayoutGeometry.paneFrames(for: layout, in: bounds)[paneID]?.size
    }

    // MARK: - Pane closing

    /// Closes the given pane, terminating its session and collapsing the layout.
    /// Returns `true` if this was the last pane (caller should close the tab
    /// via `Workspace.closeTab`, which handles session termination).
    @discardableResult
    func closePane(_ paneID: UUID) -> Bool {
        let allIDs = layout.paneIDs
        if allIDs.count <= 1 {
            // Last pane — signal the caller to close the tab instead.
            // Don't terminate here; closeTab() handles full cleanup.
            return true
        }

        if let session = sessions[paneID], let daemonSessionID = session.daemonSessionID,
           holdClosingPane?(paneID, daemonSessionID) == true {
            // The close is being held for undo: the process stays with the daemon.
            session.release()
        } else {
            sessions[paneID]?.terminate()
        }
        sessions.removeValue(forKey: paneID)
        layout.removePane(paneID)
        if shouldAutobalanceSplits {
            layout.autobalance(respectingManual: true)
        }

        if focusedPaneID == paneID {
            focusedPaneID = layout.paneIDs.first
        }
        if zoomedPaneID == paneID {
            zoomedPaneID = nil
        }
        onPaneStateChanged?()
        return false
    }

    /// Closes every pane in this tab except `keptPaneID`.
    func closeOtherPanes(keeping keptPaneID: UUID) {
        let otherIDs = layout.paneIDs.filter { $0 != keptPaneID }
        guard !otherIDs.isEmpty else { return }
        for paneID in otherIDs {
            if let session = sessions[paneID], let daemonSessionID = session.daemonSessionID,
               holdClosingPane?(paneID, daemonSessionID) == true {
                session.release()
            } else {
                sessions[paneID]?.terminate()
            }
            sessions.removeValue(forKey: paneID)
            layout.removePane(paneID)
        }
        zoomedPaneID = nil
        focusedPaneID = keptPaneID
        onPaneStateChanged?()
    }

    // MARK: - Focus navigation

    /// Moves focus to the next pane in traversal order, exiting zoom if
    /// another pane is currently zoomed.
    func focusNext() {
        guard let current = focusedPaneID else { return }
        let target = layout.paneID(in: .next, from: current)
        if zoomedPaneID != nil, zoomedPaneID != target {
            zoomedPaneID = nil
        }
        focusedPaneID = target
        onPaneStateChanged?()
    }

    /// Moves focus to the previous pane in traversal order, exiting zoom if
    /// another pane is currently zoomed.
    func focusPrevious() {
        guard let current = focusedPaneID else { return }
        let target = layout.paneID(in: .previous, from: current)
        if zoomedPaneID != nil, zoomedPaneID != target {
            zoomedPaneID = nil
        }
        focusedPaneID = target
        onPaneStateChanged?()
    }

    /// Moves focus in a directional manner (left/right/up/down), exiting zoom
    /// if another pane is currently zoomed.
    func focusDirection(_ direction: PaneFocusDirection) {
        guard let current = focusedPaneID else { return }
        if let target = layout.paneID(in: direction, from: current) {
            if zoomedPaneID != nil, zoomedPaneID != target {
                zoomedPaneID = nil
            }
            focusedPaneID = target
        }
        onPaneStateChanged?()
    }

    /// Focuses the given pane directly, exiting zoom if another pane is zoomed
    /// so the target pane becomes visible and can receive keyboard focus.
    func focus(_ paneID: UUID) {
        guard layout.paneIDs.contains(paneID) else { return }
        let unzoomed = zoomedPaneID != nil && zoomedPaneID != paneID
        if unzoomed {
            zoomedPaneID = nil
        }
        let changed = focusedPaneID != paneID
        if changed {
            focusedPaneID = paneID
        }
        sessions[paneID]?.focus()
        if changed || unzoomed {
            onPaneStateChanged?()
        }
    }

    // MARK: - Zoom

    /// Toggles zoom on the currently focused pane. Ignored for a single pane
    /// because a lone pane already fills the entire canvas.
    func toggleZoom() {
        if zoomedPaneID != nil {
            zoomedPaneID = nil
        } else if layout.paneIDs.count > 1 {
            zoomedPaneID = focusedPaneID ?? layout.firstPaneID
        }
        onPaneStateChanged?()
    }

    /// Toggles zoom for a specific pane (used by the per-pane zoom button).
    func toggleZoom(for paneID: UUID) {
        if zoomedPaneID == paneID {
            zoomedPaneID = nil
        } else if layout.paneIDs.count > 1 {
            focusedPaneID = paneID
            zoomedPaneID = paneID
        }
        onPaneStateChanged?()
    }

    // MARK: - Layout manipulation

    /// Updates the fraction of a split divider.
    /// Pass `notifyStateChange: false` during continuous drag frames so the
    /// workspace tab bar isn't rebuilt at 60–120 Hz, then call
    /// `commitSplitFractionChange()` on drag end.
    func updateSplitFraction(
        splitID: UUID,
        fraction: Double,
        markManual: Bool = true,
        notifyStateChange: Bool = true
    ) {
        if layout.updateFraction(splitID: splitID, fraction: fraction, markManual: markManual),
           notifyStateChange {
            onPaneStateChanged?()
        }
    }

    /// Commits a finished split-divider drag to workspace persistence.
    func commitSplitFractionChange() {
        onPaneStateChanged?()
    }

    /// Resets a manually dragged split divider back to its balanced ratio.
    func resetSplitFraction(splitID: UUID) {
        guard layout.resetSplitFraction(splitID: splitID) else { return }
        if shouldAutobalanceSplits {
            layout.autobalance(respectingManual: true)
        }
        onPaneStateChanged?()
    }

    /// Moves or swaps an existing pane without recreating its shell session.
    @discardableResult
    func rearrangePane(
        _ paneID: UUID,
        relativeTo targetPaneID: UUID,
        dropZone: PaneDropZone
    ) -> Bool {
        guard layout.rearrangePane(
            paneID,
            relativeTo: targetPaneID,
            dropZone: dropZone
        ) else {
            return false
        }
        if dropZone != .center, shouldAutobalanceSplits {
            layout.autobalance(respectingManual: true)
        }
        zoomedPaneID = nil
        focusedPaneID = paneID
        onPaneStateChanged?()
        return true
    }

    /// Moves an existing pane to a full-width or full-height edge at the root of
    /// the layout tree without recreating its shell session.
    @discardableResult
    func rearrangePane(_ paneID: UUID, toRootEdge edge: PaneRootEdge) -> Bool {
        guard layout.rearrangePane(paneID, toRootEdge: edge) else {
            return false
        }
        if shouldAutobalanceSplits {
            layout.autobalance(respectingManual: true)
        }
        zoomedPaneID = nil
        focusedPaneID = paneID
        onPaneStateChanged?()
        return true
    }

    /// Removes a live pane from this controller without terminating its session,
    /// so it can be moved cleanly to another tab.
    func extractPane(_ paneID: UUID) -> (session: ShellSession, wasLastPane: Bool)? {
        guard layout.paneIDs.contains(paneID), let session = sessions.removeValue(forKey: paneID) else {
            return nil
        }

        if layout.paneIDs.count <= 1 {
            zoomedPaneID = nil
            focusedPaneID = nil
            return (session, true)
        }

        layout.removePane(paneID)
        if shouldAutobalanceSplits {
            layout.autobalance(respectingManual: true)
        }
        if focusedPaneID == paneID {
            focusedPaneID = layout.paneIDs.first
        }
        if zoomedPaneID == paneID {
            zoomedPaneID = nil
        }
        onPaneStateChanged?()
        return (session, false)
    }

    /// Adopts an existing live session into this tab's layout without spawning
    /// a new shell process.
    @discardableResult
    func adoptPane(
        _ session: ShellSession,
        paneID: UUID,
        relativeTo targetPaneID: UUID? = nil,
        axis: SplitAxis? = nil,
        placement: PaneSplitPlacement = .after
    ) -> Bool {
        guard let anchorID = targetPaneID ?? focusedPaneID ?? layout.firstPaneID else {
            return false
        }
        let resolvedAxis = axis
            ?? measuredSize(for: anchorID).map(SessionLayoutNode.bestFitAxis(for:))
            ?? .horizontal
        guard layout.split(
            paneID: anchorID,
            axis: resolvedAxis,
            newPaneID: paneID,
            placement: placement
        ) else {
            return false
        }
        if shouldAutobalanceSplits {
            layout.autobalance(respectingManual: true)
        }
        configure(session, paneID: paneID)
        sessions[paneID] = session
        zoomedPaneID = nil
        focusedPaneID = paneID
        onPaneStateChanged?()
        return true
    }

    /// Equalizes all split fractions and clears manual divider overrides.
    func equalizeSplits() {
        layout.equalizeSplits()
        onPaneStateChanged?()
    }

    /// Resizes the split containing the focused pane in the given direction.
    func resizeFocusedSplit(direction: PaneFocusDirection, amount: UInt16) {
        guard let current = focusedPaneID else { return }
        _ = layout.resizeSplit(containing: current, toward: direction, amount: amount)
        onPaneStateChanged?()
    }

    /// Brings back a pane whose process a close kept alive: installs `layout`
    /// (the tab's layout from before the close, or wherever the caller placed
    /// the pane) and attaches a fresh session to the daemon session recorded in
    /// `snapshot`. Event-time only, like every other mutation here.
    func reopenPane(_ snapshot: PaneSnapshot, restoring layout: SessionLayoutNode) {
        self.layout = layout
        let session = makeRestoredSession(snapshot, paneID: snapshot.id)
        configure(session, paneID: snapshot.id)
        session.startIfNeeded()
        sessions[snapshot.id] = session
        focusedPaneID = snapshot.id
        zoomedPaneID = nil
        onPaneStateChanged?()
    }

    // MARK: - Snapshots

    /// Returns pane snapshots for all panes in layout traversal order.
    func sessionSnapshots() -> [PaneSnapshot] {
        layout.paneIDs.compactMap { paneID in
            sessions[paneID]?.snapshot()
        }
    }

    /// Applies an authoritative layout update pushed from the server (e.g. from
    /// another window, CLI, or remote client) without recreating existing panes.
    func applyServerTabUpdate(_ record: WorkspaceTabStateRecord) {
        if let newLayout = record.layout, newLayout != layout {
            let newPaneIDs = Set(newLayout.paneIDs)
            let oldPaneIDs = Set(sessions.keys)
            // Release panes removed remotely (do not kill — the remote mutator owns termination).
            for removedID in oldPaneIDs.subtracting(newPaneIDs) {
                if let session = sessions.removeValue(forKey: removedID) {
                    session.release()
                }
            }
            // Instantiate panes added remotely.
            let snapshotsByID = Dictionary(uniqueKeysWithValues: record.panes.map { ($0.id, $0) })
            let fallbackBackend: SessionBackendConfiguration = sshTarget.map {
                .ssh(SSHSessionConfig(target: $0, remoteCommand: nil))
            } ?? .localShell(.defaultShell())
            for addedID in newPaneIDs.subtracting(oldPaneIDs) {
                let snap = snapshotsByID[addedID] ?? PaneSnapshot(
                    id: addedID,
                    backend: fallbackBackend,
                    workingDirectory: workingDirectory
                )
                let session = makeRestoredSession(snap, paneID: addedID)
                configure(session, paneID: addedID)
                session.startIfNeeded()
                sessions[addedID] = session
            }
            layout = newLayout
        }
        if let focus = record.focusedPaneID, layout.paneIDs.contains(focus), focusedPaneID != focus {
            focusedPaneID = focus
            updateSessionFocusStates()
        }
        if zoomedPaneID != record.zoomedPaneID {
            zoomedPaneID = record.zoomedPaneID
        }
    }

    /// Releases local libghostty surfaces and attach child processes for all
    /// daemon-backed panes while all GUI windows are closed.
    func suspendDaemonSurfacesForBackground() {
        for session in sessions.values {
            session.suspendSurfaceForBackground()
        }
    }

    // MARK: - Termination

    /// Terminates every session of this tab. Sessions whose daemon session is
    /// in `keepingAlive` are released instead of terminated, so the tab can be
    /// reopened with its processes still running (see `ClosedPaneHistory`).
    func terminateAll(keepingAlive: Set<UUID> = []) {
        for session in sessions.values {
            if let id = session.daemonSessionID, keepingAlive.contains(id) {
                session.release()
            } else {
                session.terminate()
            }
        }
        sessions.removeAll()
    }

    // MARK: - Private

    private func updateSessionFocusStates() {
        for (paneID, session) in sessions {
            session.setFocused(paneID == focusedPaneID)
        }
    }

    private func handleWorkspaceAction(_ action: TerminalWorkspaceAction, from paneID: UUID) {
        switch action {
        case .createSplit(let axis, let placement):
            splitPane(paneID, axis: axis, placement: placement)
        case .focusPane(let direction):
            focusDirection(direction)
        case .focusNextPane:
            focusNext()
        case .focusPreviousPane:
            focusPrevious()
        case .resizeFocusedSplit(let direction, let amount):
            resizeFocusedSplit(direction: direction, amount: amount)
        case .equalizeSplits:
            equalizeSplits()
        case .togglePaneZoom:
            toggleZoom()
        case .closePane:
            // A last pane is never closed from here; the tab close path owns it.
            _ = closePane(paneID)
        }
    }
}
