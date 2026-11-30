//
//  WorkspaceSessionController.swift
//  Treemux
//

import Foundation
import Observation

/// Manages multiple ShellSessions for a workspace's split pane layout.
/// Each pane in the layout tree has a corresponding ShellSession that is
/// lazily created and started when the pane first becomes visible.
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
    /// Close behavior for pane-level requests routed through the controller
    /// (keyboard shortcuts). Falls back to "ask".
    @ObservationIgnored var closeBehaviorProvider: (() -> PaneCloseBehavior)?
    /// Fired when a pane's daemon session id changes so the tab snapshot
    /// (which persists that id) is written to disk.
    @ObservationIgnored var onDaemonSessionChanged: (() -> Void)?

    private let workingDirectory: String
    private let sshTarget: SSHTarget?

    // MARK: - Initialization

    init(workingDirectory: String, sshTarget: SSHTarget? = nil) {
        self.workingDirectory = workingDirectory
        self.sshTarget = sshTarget
        let initialPaneID = UUID()
        self.layout = .pane(PaneLeaf(paneID: initialPaneID))
        self.focusedPaneID = initialPaneID
    }

    /// Creates a controller restoring a previously saved layout and pane snapshots.
    /// If savedLayout is nil or paneSnapshots is empty, falls back to single-pane default.
    convenience init(
        workingDirectory: String,
        sshTarget: SSHTarget? = nil,
        savedLayout: SessionLayoutNode?,
        paneSnapshots: [PaneSnapshot],
        focusedPaneID: UUID?,
        zoomedPaneID: UUID?
    ) {
        self.init(workingDirectory: workingDirectory, sshTarget: sshTarget)

        guard let savedLayout = savedLayout, !paneSnapshots.isEmpty else { return }

        // Restore the saved layout tree
        self.layout = savedLayout

        // Create sessions from saved snapshots
        let snapshotMap = Dictionary(paneSnapshots.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        for paneID in savedLayout.paneIDs {
            let snapshot = snapshotMap[paneID]
            let backend = snapshot?.backend ?? .defaultBackend(for: sshTarget)
            let detectedTmuxSession = snapshot?.detectedTmuxSession
            let reconnectBackend = ReconnectBackendResolver.resolve(
                originalBackend: backend,
                detectedTmuxSession: detectedTmuxSession
            )
            let initialLaunchBackend = reconnectBackend == backend ? nil : reconnectBackend

            let session = ShellSession(
                id: paneID,
                backendConfiguration: backend,
                preferredWorkingDirectory: snapshot?.workingDirectory ?? workingDirectory,
                initialLaunchBackend: initialLaunchBackend,
                initialDetectedTmuxSession: detectedTmuxSession == "tmux" ? nil : detectedTmuxSession,
                initialDaemonSessionID: snapshot?.sessionID
            )
            configure(session, paneID: paneID)
            session.startIfNeeded()
            sessions[paneID] = session
        }

        // Restore focus and zoom state
        self.focusedPaneID = focusedPaneID ?? savedLayout.paneIDs.first
        self.zoomedPaneID = zoomedPaneID
    }

    // MARK: - Session management

    /// Returns the session for the given pane, creating and starting it if needed.
    func ensureSession(for paneID: UUID) -> ShellSession {
        if let existing = sessions[paneID] { return existing }
        let session = ShellSession(
            id: paneID,
            backendConfiguration: .defaultBackend(for: sshTarget),
            preferredWorkingDirectory: workingDirectory
        )
        configure(session, paneID: paneID)
        session.startIfNeeded()
        sessions[paneID] = session
        return session
    }

    private func configure(_ session: ShellSession, paneID: UUID) {
        session.onFocus = { [weak self] in
            self?.focusedPaneID = paneID
            self?.onPaneStateChanged?()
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
            focusedPaneID = newPaneID
        }
        onPaneStateChanged?()
    }

    // MARK: - Pane closing

    /// Closes the given pane, terminating its session and collapsing the layout.
    /// Returns `true` if this was the last pane (caller should close the tab
    /// via `Workspace.closeTab`, which handles session termination).
    /// `detaching` keeps a daemon-owned process alive in the background.
    @discardableResult
    func closePane(_ paneID: UUID, detaching: Bool = false) -> Bool {
        let allIDs = layout.paneIDs
        if allIDs.count <= 1 {
            // Last pane — signal the caller to close the tab instead.
            // Don't terminate here; closeTab() handles full cleanup.
            return true
        }

        if detaching, let session = sessions[paneID], session.daemonSessionID != nil {
            session.detachKeepingDaemonSession()
        } else {
            sessions[paneID]?.terminate()
        }
        sessions.removeValue(forKey: paneID)
        layout.removePane(paneID)

        if focusedPaneID == paneID {
            focusedPaneID = layout.paneIDs.first
        }
        if zoomedPaneID == paneID {
            zoomedPaneID = nil
        }
        onPaneStateChanged?()
        return false
    }

    // MARK: - Focus navigation

    /// Moves focus to the next pane in traversal order.
    func focusNext() {
        guard let current = focusedPaneID else { return }
        focusedPaneID = layout.paneID(in: .next, from: current)
        onPaneStateChanged?()
    }

    /// Moves focus to the previous pane in traversal order.
    func focusPrevious() {
        guard let current = focusedPaneID else { return }
        focusedPaneID = layout.paneID(in: .previous, from: current)
        onPaneStateChanged?()
    }

    /// Moves focus in a directional manner (left/right/up/down).
    func focusDirection(_ direction: PaneFocusDirection) {
        guard let current = focusedPaneID else { return }
        if let target = layout.paneID(in: direction, from: current) {
            focusedPaneID = target
        }
        onPaneStateChanged?()
    }

    /// Focuses the given pane directly.
    func focus(_ paneID: UUID) {
        focusedPaneID = paneID
        sessions[paneID]?.focus()
        onPaneStateChanged?()
    }

    // MARK: - Zoom

    /// Toggles zoom on the currently focused pane.
    func toggleZoom() {
        if zoomedPaneID != nil {
            zoomedPaneID = nil
        } else {
            zoomedPaneID = focusedPaneID
        }
        onPaneStateChanged?()
    }

    // MARK: - Layout manipulation

    /// Updates the fraction of a split divider.
    func updateSplitFraction(splitID: UUID, fraction: Double) {
        if layout.updateFraction(splitID: splitID, fraction: fraction) {
            onPaneStateChanged?()
        }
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
        focusedPaneID = paneID
        onPaneStateChanged?()
        return true
    }

    /// Equalizes all split fractions.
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

    // MARK: - Snapshots

    /// Returns pane snapshots for all panes in layout traversal order.
    func sessionSnapshots() -> [PaneSnapshot] {
        layout.paneIDs.compactMap { paneID in
            sessions[paneID]?.snapshot()
        }
    }

    // MARK: - Close semantics (daemon sessions)

    /// Panes whose foreground program is not the plain shell.
    var panesNeedingCloseConfirmation: [ShellSession] {
        sessions.values.filter(\.needsCloseConfirmation)
    }

    /// Closes a single pane with the close policy applied (prompt when a program
    /// is running and the preference is "ask"). Returns `true` when this was the
    /// last pane and the caller should close the tab.
    @discardableResult
    func requestClosePane(_ paneID: UUID) -> Bool {
        guard let session = session(for: paneID) else { return closePane(paneID) }
        let behavior = closeBehaviorProvider?() ?? .ask
        let decision = PaneClosePolicy.decision(
            needsConfirmation: session.needsCloseConfirmation,
            daemonManaged: session.daemonSessionID != nil,
            behavior: behavior
        )
        switch decision {
        case .terminate:
            return closePane(paneID)
        case .keepInBackground:
            return closePane(paneID, detaching: true)
        case .ask:
            switch PaneClosePrompt.present(runningCount: 1, isTab: false) {
            case .terminate: return closePane(paneID)
            case .keepInBackground: return closePane(paneID, detaching: true)
            case .cancel: return false
            }
        }
    }

    /// Resolves the close decision for every pane using the user's preference.
    func closeDecision(behavior: PaneCloseBehavior) -> PaneCloseDecision {
        PaneClosePolicy.decision(
            panes: sessions.values.map { ($0.needsCloseConfirmation, $0.daemonSessionID != nil) },
            behavior: behavior
        )
    }

    // MARK: - Termination

    /// Terminates all sessions (`detaching` keeps daemon-owned processes alive).
    func terminateAll(detaching: Bool = false) {
        for session in sessions.values {
            if detaching, session.daemonSessionID != nil {
                session.detachKeepingDaemonSession()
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
            _ = requestClosePane(paneID)
        }
    }
}
