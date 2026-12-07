//
//  ShellSession.swift
//  Treemux
//

import AppKit
import Foundation
import Observation

// MARK: - Shell session lifecycle

enum ShellSessionLifecycle: Equatable {
    case idle
    case starting
    case running
    case exited

    var hasActiveProcess: Bool {
        switch self {
        case .starting, .running:
            return true
        case .idle, .exited:
            return false
        }
    }
}

// MARK: - Shell session

@MainActor
@Observable
final class ShellSession: Identifiable {
    let id: UUID
    let backendConfiguration: SessionBackendConfiguration

    var title: String {
        didSet {
            if title != oldValue {
                let normalized = TitleNormalizer.displayTitle(for: title)
                if normalized != displayTitle {
                    displayTitle = normalized
                }
            }
        }
    }
    var preferredWorkingDirectory: String
    var reportedWorkingDirectory: String?
    private(set) var lifecycle: ShellSessionLifecycle = .idle {
        didSet {
            if lifecycle != oldValue {
                AgentActivityCoordinator.shared.sessionActivityDidChange()
                AgentActivityCoordinator.shared.updateActivityPollingState()
            }
        }
    }
    var exitCode: Int32?
    var rows: Int = 24
    var cols: Int = 80
    private(set) var isReconnecting = false
    private(set) var reconnectError: String? {
        didSet {
            if reconnectError != oldValue {
                AgentActivityCoordinator.shared.sessionActivityDidChange()
            }
        }
    }

    /// Detected tmux session name, if the shell is running inside tmux.
    var detectedTmuxSession: String?

    /// Agent / command activity derived from terminal signals (titles, OSC
    /// notifications, bells, progress, foreground process, screen text). Drives
    /// the pane badge, tab dots, sidebar attention and system notifications.
    var activity = SessionActivityState()

    /// Title with status decorations stripped (Claude Code spinner glyphs,
    /// tmux `set-titles` wrapper) — cached on `title` mutations so tab bars,
    /// sidebar, and daemon META publishing avoid repeated normalization.
    private(set) var displayTitle: String

    @ObservationIgnored var onWorkspaceAction: ((TerminalWorkspaceAction) -> Void)?
    @ObservationIgnored var onFocus: (() -> Void)?
    @ObservationIgnored private var lastPublishedDaemonSessionID: UUID?
    @ObservationIgnored private var lastPublishedDaemonTitle: String?
    @ObservationIgnored private var lastPublishedDaemonCWD: String?

    /// Daemon session this pane is attached to (`treemux-helper attach <id>`
    /// is the surface command). Nil when libghostty spawned the process itself.
    private(set) var daemonSessionID: UUID?
    /// Snapshot's `sessionID` waiting to be re-attached on the first `start()`.
    /// Kept until `start()` attaches, spawns, falls back, or terminates so
    /// mid-startup `snapshot()` calls never transiently clear `sessionID`.
    @ObservationIgnored private var pendingDaemonSessionID: UUID?
    @ObservationIgnored private var startTask: Task<Void, Never>?

    // MARK: Self-healing (attach client of a live session went away)

    /// The attach client exited while the daemon session is alive: the surface
    /// is recreated with backoff and the pane shows "reconnecting" instead of
    /// "exited".
    private(set) var isReattaching = false
    /// Relay transport: the daemon's link to the remote Treemux Server is down
    /// and being re-established (`relayStateChanged` events).
    private(set) var isRelayReconnecting = false
    /// Why the attach client last exited (`attach.log`), for diagnostics.
    private(set) var lastAttachExitReason: String?
    @ObservationIgnored private var reattachTask: Task<Void, Never>?
    @ObservationIgnored private var reattachAttempt = 0
    @ObservationIgnored private var lastAttachAt: Date?
    /// The failure bar's "Retry" re-attaches instead of respawning.
    @ObservationIgnored private var reattachRetryable = false
    /// An attach client that stayed up this long resets the backoff.
    static var reattachStableInterval: TimeInterval = 10
    /// Supplies the workspace / worktree / tab binding for this pane so the
    /// daemon can list detached sessions under their origin. Set by
    /// `WorkspaceSessionController`.
    @ObservationIgnored var daemonBindingProvider: (() -> DaemonSessionBinding?)?
    /// Fired when `daemonSessionID` changes so the owning tab can persist its
    /// snapshot (the next launch re-attaches through that id).
    @ObservationIgnored var onDaemonSessionChanged: (() -> Void)?

    private let surfaceController: ManagedTerminalSessionSurfaceController
    @ObservationIgnored private var launchConfiguration: TerminalLaunchConfiguration
    /// Tracked (not ignored) so `TerminalPaneView` can draw the focus ring on
    /// the pane that currently owns keyboard focus.
    private(set) var isFocusedInWorkspace = false
    @ObservationIgnored private var reconnectBackend: SessionBackendConfiguration?
    @ObservationIgnored private var pendingInitialLaunchBackend: SessionBackendConfiguration?
    @ObservationIgnored private var activeLaunchBackend: SessionBackendConfiguration?

    // MARK: - Initialization

    init(
        id: UUID = UUID(),
        backendConfiguration: SessionBackendConfiguration,
        preferredWorkingDirectory: String,
        initialLaunchBackend: SessionBackendConfiguration? = nil,
        initialDetectedTmuxSession: String? = nil,
        initialDaemonSessionID: UUID? = nil
    ) {
        var baseEnv = ShellSession.defaultEnvironment()
        baseEnv["TREEMUX_PANE_ID"] = id.uuidString
        let launchBackend = initialLaunchBackend ?? backendConfiguration
        let launchConfiguration = launchBackend.makeLaunchConfiguration(
            preferredWorkingDirectory: preferredWorkingDirectory,
            baseEnvironment: baseEnv
        )

        let surface = TreemuxGhosttyController(launchConfiguration: launchConfiguration)
        self.id = id
        self.backendConfiguration = backendConfiguration
        self.preferredWorkingDirectory = preferredWorkingDirectory
        self.launchConfiguration = launchConfiguration
        self.title = launchConfiguration.command.displayName
        self.displayTitle = TitleNormalizer.displayTitle(for: launchConfiguration.command.displayName)
        self.surfaceController = surface
        self.pendingInitialLaunchBackend = initialLaunchBackend
        self.detectedTmuxSession = initialDetectedTmuxSession
        self.pendingDaemonSessionID = initialDaemonSessionID
        configureSurfaceCallbacks()
        AgentActivityCoordinator.shared.register(self)
    }

    init(
        id: UUID = UUID(),
        backendConfiguration: SessionBackendConfiguration,
        preferredWorkingDirectory: String,
        surfaceController: ManagedTerminalSessionSurfaceController,
        initialLaunchBackend: SessionBackendConfiguration? = nil,
        initialDetectedTmuxSession: String? = nil,
        initialDaemonSessionID: UUID? = nil
    ) {
        self.id = id
        self.backendConfiguration = backendConfiguration
        self.preferredWorkingDirectory = preferredWorkingDirectory
        var baseEnv = ShellSession.defaultEnvironment()
        baseEnv["TREEMUX_PANE_ID"] = id.uuidString
        let launchBackend = initialLaunchBackend ?? backendConfiguration
        self.launchConfiguration = launchBackend.makeLaunchConfiguration(
            preferredWorkingDirectory: preferredWorkingDirectory,
            baseEnvironment: baseEnv
        )
        self.title = launchConfiguration.command.displayName
        self.displayTitle = TitleNormalizer.displayTitle(for: launchConfiguration.command.displayName)
        self.surfaceController = surfaceController
        self.pendingInitialLaunchBackend = initialLaunchBackend
        self.detectedTmuxSession = initialDetectedTmuxSession
        self.pendingDaemonSessionID = initialDaemonSessionID
        configureSurfaceCallbacks()
        AgentActivityCoordinator.shared.register(self)
    }

    private func configureSurfaceCallbacks() {
        surfaceController.onResize = { [weak self] cols, rows in
            guard let self else { return }
            // Resize callbacks fire per-frame during window drags even when
            // the grid did not change; skip no-op publishes.
            let c = max(cols, 2)
            let r = max(rows, 2)
            if self.cols != c { self.cols = c }
            if self.rows != r { self.rows = r }
        }
        surfaceController.onTitleChange = { [weak self] title in
            guard let self, !title.isEmpty else { return }
            let changed = title != self.title
            // Same-value assignment would still notify Observation; skip it.
            if changed {
                self.title = title
                self.detectTmux(fromTitle: title)
                self.publishDaemonMeta()
            }
            // Always feed the engine: Claude Code alternates ◐/◑ every 960 ms
            // while working, so every title event is a fresh observation.
            self.applyActivity(.titleChanged(title))
        }
        surfaceController.onWorkingDirectoryChange = { [weak self] directory in
            guard let self, directory != self.reportedWorkingDirectory else { return }
            self.reportedWorkingDirectory = directory
            self.publishDaemonMeta()
        }
        surfaceController.onFocus = { [weak self] in
            guard let self else { return }
            self.onFocus?()
            // Focus is the "user is looking at this pane" moment: refresh the
            // visibility context and foreground process immediately instead of waiting for the poll.
            self.pollActivity(tick: 1, allowScreenText: false)
        }

        surfaceController.onProcessExit = { [weak self] exitCode in
            guard let self else { return }
            self.applyProcessExit(exitCode)
        }
        if let ghosttySurface = surfaceController as? TreemuxGhosttyController {
            ghosttySurface.remoteSSHTarget = backendConfiguration.remoteSSHTarget
            ghosttySurface.onWorkspaceAction = { [weak self] action in
                self?.onWorkspaceAction?(action)
            }
            // OSC 9 / OSC 777 desktop notifications (Claude Code, Codex, hooks).
            ghosttySurface.onDesktopNotification = { [weak self] title, body in
                self?.applyActivity(.desktopNotification(title: title, body: body))
            }
            // Any key press acknowledges attention (done / error / blocked).
            ghosttySurface.onUserInput = { [weak self] in
                self?.applyActivity(.userInput)
            }
            ghosttySurface.onBell = { [weak self] in
                self?.applyActivity(.bell)
            }
            ghosttySurface.onCommandFinished = { [weak self] exitCode, duration in
                self?.applyActivity(.commandFinished(exitCode: exitCode, duration: duration))
            }
            ghosttySurface.onProgressReport = { [weak self] state in
                self?.applyActivity(.progressReport(state))
            }
        }
    }

    // MARK: - Activity

    /// Live screen-visibility check backed by the Ghostty view hierarchy
    /// (falling back to the cached activity state for headless test stubs).
    var isCurrentlyVisibleOnScreen: Bool {
        (surfaceController as? TreemuxGhosttyController)?.isViewVisibleOnScreen ?? activity.isPaneVisible
    }

    /// Live app-active check aligned with `isCurrentlyVisibleOnScreen`.
    var isCurrentlyAppActive: Bool {
        surfaceController is TreemuxGhosttyController ? NSApp.isActive : activity.isAppActive
    }

    /// Feeds one signal into the activity engine and forwards any attention
    /// requests (notifications) to the coordinator. Only bumps the coordinator's
    /// revision when UI-visible activity metadata actually changed.
    func applyActivity(_ event: SessionActivityEvent) {
        if case .userInput = event {
            hasReceivedUserInput = true
            AgentActivityCoordinator.shared.resetRateLimit(for: id)
        }
        let previousStatus = activity.status
        let previousTool = activity.tool
        let previousUnread = activity.hasUnreadAttention
        let previousBell = activity.bellPending

        // Mutate a local copy and only assign back when the value changed so
        // no-op events (e.g. normal keystrokes, idle spinner ticks) never fire
        // `@Observable` invalidations on `TerminalPaneView` / `WorkspaceTabBarView`.
        var next = activity

        // Refresh visibility/focus before applying the event so notifications
        // never read a stale 1-second poll snapshot when the user just switched
        // tabs or apps.
        if case .contextChanged = event {
            // Caller is already supplying context directly.
        } else if let ghostty = surfaceController as? TreemuxGhosttyController {
            let visible = ghostty.isViewVisibleOnScreen
            let active = NSApp.isActive
            if visible != next.isPaneVisible || active != next.isAppActive {
                _ = next.apply(.contextChanged(isPaneVisible: visible, isAppActive: active))
            }
        }

        let requests = next.apply(event)
        if next != activity {
            activity = next
        }
        AgentActivityCoordinator.shared.submit(requests, from: self)
        if activity.status != previousStatus
            || activity.tool != previousTool
            || activity.hasUnreadAttention != previousUnread
            || activity.bellPending != previousBell {
            AgentActivityCoordinator.shared.sessionActivityDidChange()
        }
    }

    /// Called when the pane was revealed (notification tap): everything the
    /// user is now looking at counts as seen.
    func markAttentionViewed() {
        var next = activity
        next.markViewed(at: Date())
        if next != activity {
            activity = next
        }
        AgentActivityCoordinator.shared.resetRateLimit(for: id)
        AgentActivityCoordinator.shared.sessionActivityDidChange()
    }

    /// Set when this pane attaches directly over a single-host SSH Unix-socket
    /// tunnel (P2-4) instead of a per-pane local daemon relay process.
    @ObservationIgnored private var remoteTunnelSocketPath: String?
    @ObservationIgnored private var remoteTunnelTarget: SSHTarget?

    /// True while all GUI windows are closed and this daemon-backed pane has
    /// released its local libghostty surface + `treemux-helper attach` process.
    /// Re-attaches transparently when a window displays this pane again.
    private(set) var isSurfaceSuspended = false

    /// True while this pane has an active Ghostty surface and should be driven
    /// by `AgentActivityCoordinator`'s shared 1 Hz timer.
    var needsActivityPolling: Bool {
        !isSurfaceSuspended && hasActiveProcess && surfaceController is TreemuxGhosttyController
    }

    /// Invoked by `AgentActivityCoordinator`'s shared 1 Hz timer.
    func pollActivityTick(_ tick: UInt64) {
        guard hasActiveProcess else { return }
        pollActivity(tick: tick, allowScreenText: true)
    }

    private func startActivityPolling() {
        AgentActivityCoordinator.shared.updateActivityPollingState()
    }

    private func stopActivityPolling() {
        AgentActivityCoordinator.shared.updateActivityPollingState()
    }

    /// Samples the foreground process and viewport text according to
    /// `ActivityPollPlan`: visible panes poll at 1 Hz / 0.5 Hz, while hidden
    /// panes poll at a low cadence (every 3 s) only when an identified agent
    /// is running without OSC 7501 status reporting. Plain hidden shells cost nothing.
    private func pollActivity(tick: UInt64, allowScreenText: Bool) {
        guard let ghostty = surfaceController as? TreemuxGhosttyController else { return }
        let visible = ghostty.isViewVisibleOnScreen
        let active = NSApp.isActive
        if visible != activity.isPaneVisible || active != activity.isAppActive {
            applyActivity(.contextChanged(isPaneVisible: visible, isAppActive: active))
        }

        let canInspectScreenWithoutIdentity = isRemoteBackend || detectedTmuxSession != nil
        let initialHasIdentity = activity.tool != nil || activity.titleTool != nil
        let plan = ActivityPollPlan.evaluate(
            tick: tick,
            isVisible: visible,
            isDaemonManaged: daemonSessionID != nil,
            hasAgentIdentity: initialHasIdentity,
            usesProgramStatus: activity.usesProgramStatus,
            isStatusProtected: activity.isStatusProtectedFromHeuristics,
            canInspectScreenWithoutIdentity: canInspectScreenWithoutIdentity
        )

        if plan.pollForegroundProcess {
            let currentPID = ghostty.foregroundPID
            // Skip repeated KERN_PROCARGS2 sysctls when the foreground PID is
            // unchanged and already snapshotted.
            if currentPID != activity.foregroundProcess?.pid {
                let foreground = currentPID.flatMap { ForegroundProcessInspector.snapshot(pid: $0) }
                if foreground != activity.foregroundProcess {
                    applyActivity(.foregroundProcessChanged(foreground))
                }
            }
        }

        // Re-check agent identity after refreshing the foreground process so a
        // freshly started local agent can be sampled immediately, and an agent
        // that exited back to a plain local shell skips viewport reads.
        let postPollHasIdentity = activity.tool != nil || activity.titleTool != nil
        let effectivePollScreenText: Bool
        if postPollHasIdentity != initialHasIdentity {
            effectivePollScreenText = ActivityPollPlan.evaluate(
                tick: tick,
                isVisible: visible,
                isDaemonManaged: daemonSessionID != nil,
                hasAgentIdentity: postPollHasIdentity,
                usesProgramStatus: activity.usesProgramStatus,
                isStatusProtected: activity.isStatusProtectedFromHeuristics,
                canInspectScreenWithoutIdentity: canInspectScreenWithoutIdentity
            ).pollScreenText
        } else {
            effectivePollScreenText = plan.pollScreenText
        }

        if allowScreenText,
           effectivePollScreenText,
           !activity.usesProgramStatus,
           !activity.isStatusProtectedFromHeuristics {
            applyActivity(.screenText(ghostty.readViewportText(maxLines: 30)))
        }
    }

    // MARK: - Public interface

    var nsView: NSView {
        surfaceController.view
    }

    var effectiveWorkingDirectory: String {
        reportedWorkingDirectory ?? preferredWorkingDirectory
    }

    var backendLabel: String {
        backendConfiguration.displayName
    }

    var hasActiveProcess: Bool {
        lifecycle.hasActiveProcess
    }

    // MARK: - Session lifecycle

    func startIfNeeded() {
        guard lifecycle == .idle else { return }
        start()
    }

    /// Starts the pane. With the session daemon enabled (default) the process
    /// is created by the daemon and the surface runs `treemux-helper attach`;
    /// the pane re-attaches to a live session recorded in its snapshot first.
    /// Falls back to a direct libghostty spawn when the daemon is unavailable.
    func start() {
        startTask?.cancel()
        startTask = nil
        var baseEnv = Self.defaultEnvironment()
        baseEnv["TREEMUX_PANE_ID"] = id.uuidString
        let launchBackend = pendingInitialLaunchBackend ?? backendConfiguration
        if case .tmuxAttach = launchBackend {
            reconnectBackend = launchBackend
        }
        pendingInitialLaunchBackend = nil
        activeLaunchBackend = launchBackend
        exitCode = nil
        lifecycle = .starting
        activity.configuration.longCommandThreshold = AgentActivityCoordinator.shared.store?.settings.notifications.longCommandThreshold ?? activity.configuration.longCommandThreshold

        let daemon = SessionDaemonController.shared
        let directLaunch = makeDirectLaunch(for: launchBackend, baseEnvironment: baseEnv)
        guard daemon.configuration.enabled else {
            pendingDaemonSessionID = nil
            launchConfiguration = directLaunch
            title = directLaunch.command.displayName
            beginSurface(with: directLaunch)
            return
        }

        let sessionID = pendingDaemonSessionID
        title = directLaunch.command.displayName
        startTask = Task { [weak self] in
            guard let self else { return }
            defer { self.startTask = nil }
            let ready = await daemon.ensureConnected()
            guard !Task.isCancelled, self.lifecycle == .starting else { return }
            if ready, let sessionID {
                // If the saved session isn't in the cached snapshot yet, force a
                // fresh LIST once before deciding it is gone and spawning anew.
                if daemon.sessions[sessionID] == nil {
                    _ = await daemon.refreshSessions()
                    guard !Task.isCancelled, self.lifecycle == .starting else { return }
                }
                if daemon.isSessionAlive(sessionID),
                   self.attachToDaemonSession(sessionID, baseEnvironment: baseEnv) {
                    return
                }
            }
            if ready {
                let spec = self.daemonBackend(for: directLaunch, launchBackend: launchBackend)
                if spec.isRelay {
                    // Prefer the single-host SSH Unix-socket tunnel (P2-4): all
                    // panes for this host share 1 ssh -N -T -L tunnel instead of
                    // spawning a per-pane ssh relay child inside the local daemon.
                    if case .ssh(let sshConfig) = launchBackend {
                        let remoteDir = sshConfig.target.remotePath ?? self.preferredWorkingDirectory
                        if let tunneled = await RemoteTunnelManager.shared.spawnOrReuseRemoteSession(
                            target: sshConfig.target,
                            identityArguments: sshConfig.sshIdentityArguments,
                            workingDirectory: remoteDir,
                            binding: self.daemonBindingProvider?(),
                            rows: UInt16(clamping: self.rows),
                            cols: UInt16(clamping: self.cols),
                            existingSessionID: sessionID,
                            replacesSessionID: sessionID
                        ) {
                            guard !Task.isCancelled, self.lifecycle == .starting else { return }
                            if self.attachToRemoteTunnelSession(
                                tunneled.sessionID,
                                socketPath: tunneled.socketPath,
                                target: sshConfig.target,
                                baseEnvironment: baseEnv
                            ) {
                                return
                            }
                        }
                        guard !Task.isCancelled, self.lifecycle == .starting else { return }
                    }
                    // Fallback: legacy per-pane relay transport.
                    if let id = try? await daemon.spawn(
                        backend: spec,
                        binding: self.daemonBindingProvider?(),
                        rows: self.rows,
                        cols: self.cols,
                        sessionID: sessionID,
                        replacesSessionID: sessionID
                    ) {
                        guard !Task.isCancelled, self.lifecycle == .starting else { return }
                        if self.attachToDaemonSession(id, baseEnvironment: baseEnv) {
                            return
                        }
                    }
                } else {
                    if let sessionID,
                       let resume = daemon.sessions[sessionID]?.resume,
                       let id = try? await daemon.spawnResume(
                            resume,
                            environment: directLaunch.environment,
                            binding: self.daemonBindingProvider?(),
                            rows: self.rows,
                            cols: self.cols,
                            replacesSessionID: sessionID
                       ) {
                        guard !Task.isCancelled, self.lifecycle == .starting else { return }
                        if self.attachToDaemonSession(id, baseEnvironment: baseEnv) {
                            // The program resumed itself (OSC 7577 or detect rule) in place of the shell.
                            return
                        }
                    }
                    if let id = try? await daemon.spawn(
                        backend: spec,
                        binding: self.daemonBindingProvider?(),
                        rows: self.rows,
                        cols: self.cols,
                        replacesSessionID: sessionID
                    ) {
                        guard !Task.isCancelled, self.lifecycle == .starting else { return }
                        if self.attachToDaemonSession(id, baseEnvironment: baseEnv) {
                            return
                        }
                    }
                }
            }
            guard !Task.isCancelled, self.lifecycle == .starting else { return }
            if ready {
                SessionDaemonController.log.warning("pane \(self.id): daemon connected but attach/spawn failed (saved session \(sessionID?.uuidString ?? "nil")); falling back to direct shell")
            }
            // Daemon unavailable or failed to spawn: run directly.
            self.pendingDaemonSessionID = nil
            self.daemonSessionID = nil
            self.launchConfiguration = directLaunch
            self.beginSurface(with: directLaunch)
        }
    }

    func restart(in workingDirectory: String? = nil) {
        if let workingDirectory {
            preferredWorkingDirectory = workingDirectory
            reportedWorkingDirectory = nil
        }
        cancelReattach()
        stopActivityPolling()
        teardownDaemonSession()
        activeLaunchBackend = nil
        pendingInitialLaunchBackend = nil
        shouldRecreateSurface = true
        start()
    }

    func reconnect() {
        let backend = ReconnectBackendResolver.resolve(
            originalBackend: backendConfiguration,
            detectedTmuxSession: detectedTmuxSession
        )
        performReconnect(using: backend)
    }

    func retryReconnect() {
        guard reconnectError != nil else { return }
        if reattachRetryable, let sessionID = daemonSessionID {
            // The session still lives in the daemon: try the attach again.
            reattachAttempt = 0
            reconnectError = nil
            beginReattach(to: sessionID, attachExitCode: nil)
            return
        }
        guard let reconnectBackend else { return }
        performReconnect(using: reconnectBackend)
    }

    func startShellAfterReconnectFailure() {
        guard reconnectError != nil else { return }
        performReconnect(using: ReconnectBackendResolver.shellFallback(for: backendConfiguration))
    }

    /// Terminates the process behind this pane: kills the daemon session (if
    /// any) and destroys the surface. This is the "close pane" path.
    func terminate() {
        _ = finish(killProcess: true)
    }

    /// Closes the pane but leaves its process running in the daemon, so the
    /// close can be undone for a while (see `ClosedPaneHistory`). Returns the
    /// daemon session that stays alive, or nil when the pane had none: a
    /// process the daemon does not own ends with its surface either way.
    @discardableResult
    func release() -> UUID? {
        finish(killProcess: false)
    }

    private func finish(killProcess: Bool) -> UUID? {
        startTask?.cancel()
        startTask = nil
        cancelReattach()
        stopActivityPolling()
        isSurfaceSuspended = false
        let sessionID = daemonSessionID ?? pendingDaemonSessionID
        let tunnelTarget = remoteTunnelTarget
        remoteTunnelSocketPath = nil
        remoteTunnelTarget = nil
        pendingDaemonSessionID = nil
        if let sessionID {
            if let tunnelTarget {
                RemoteTunnelManager.shared.detachPane(sessionID)
                if killProcess {
                    Task { await RemoteTunnelManager.shared.killRemoteSession(target: tunnelTarget, sessionID: sessionID) }
                }
            } else {
                SessionDaemonController.shared.detachPane(sessionID)
                if killProcess {
                    Task { await SessionDaemonController.shared.kill(sessionID) }
                }
            }
            daemonSessionID = nil
        }
        surfaceController.terminateManagedSession()
        lifecycle = .exited
        isReconnecting = false
        activeLaunchBackend = nil
        AgentActivityCoordinator.shared.unregister(id)
        return killProcess ? nil : sessionID
    }

    /// Kills the daemon session (if any) in preparation for a restart.
    private func teardownDaemonSession() {
        startTask?.cancel()
        startTask = nil
        cancelReattach()
        isSurfaceSuspended = false
        let tunnelTarget = remoteTunnelTarget
        remoteTunnelSocketPath = nil
        remoteTunnelTarget = nil
        pendingDaemonSessionID = nil
        guard let sessionID = daemonSessionID else { return }
        daemonSessionID = nil
        if let tunnelTarget {
            RemoteTunnelManager.shared.detachPane(sessionID)
            Task { await RemoteTunnelManager.shared.killRemoteSession(target: tunnelTarget, sessionID: sessionID) }
        } else {
            SessionDaemonController.shared.detachPane(sessionID)
            Task { await SessionDaemonController.shared.kill(sessionID) }
        }
    }

    /// The daemon spawn spec for a pane: the launch command as-is, except SSH
    /// panes on hosts with a Treemux Server, which run through the relay
    /// (`RemoteRelay`) when the policy says so.
    private func daemonBackend(
        for launch: TerminalLaunchConfiguration,
        launchBackend: SessionBackendConfiguration
    ) -> DaemonSpawnBackend {
        let plain = DaemonSpawnBackend(
            executable: launch.command.executablePath,
            arguments: launch.command.arguments,
            environment: launch.environment,
            workingDirectory: launch.workingDirectory.nilIfEmpty,
            displayName: launch.command.displayName
        )
        guard case .ssh(let config) = launchBackend,
              config.remoteCommand.map({ !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }) != true,
              let mode = AgentActivityCoordinator.shared.store?.settings.sessions.remotePersistence,
              let record = RemoteHostStore().record(for: config.target.host),
              !RemotePersistencePolicy.needsProbe(record),
              RemotePersistencePolicy.verdict(mode: mode, record: record) == .server else {
            return plain
        }
        // `preferredWorkingDirectory` of an SSH pane is a path on the server.
        let remoteDirectory = preferredWorkingDirectory == NSHomeDirectory() ? nil : preferredWorkingDirectory
        return RemoteRelay.backend(config: config, workingDirectory: remoteDirectory) ?? plain
    }

    /// Builds the directly-spawnable launch for `backend`, wrapping SSH panes
    /// in a treemux-managed remote tmux session when the policy says so.
    private func makeDirectLaunch(for backend: SessionBackendConfiguration, baseEnvironment: [String: String]) -> TerminalLaunchConfiguration {
        backend.makeLaunchConfiguration(
            preferredWorkingDirectory: preferredWorkingDirectory,
            baseEnvironment: baseEnvironment,
            remoteTmuxSession: remoteTmuxSessionName(for: backend)
        )
    }

    /// nil → plain ssh; otherwise the managed tmux session name for this pane.
    private func remoteTmuxSessionName(for backend: SessionBackendConfiguration) -> String? {
        guard case .ssh(let config) = backend,
              config.remoteCommand.map({ !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }) != true else {
            return nil
        }
        let mode = AgentActivityCoordinator.shared.store?.settings.sessions.remotePersistence ?? .ask
        let store = RemoteHostStore()
        let record = store.record(for: config.target.host)
        if RemotePersistencePolicy.needsProbe(record) {
            // Unknown (or stale) host: plain ssh now, decide after the probe.
            probeRemoteHost(target: config.target, identityArguments: config.sshIdentityArguments, mode: mode)
            return nil
        }
        return resolveRemotePersistence(record, target: config.target, identityArguments: config.sshIdentityArguments, mode: mode)
    }

    /// Applies the decision matrix to a known record: the tmux session name
    /// to wrap this pane in, or nil for plain ssh / a Server (relay, W1 M2).
    private func resolveRemotePersistence(
        _ record: RemoteHostRecord?,
        target: SSHTarget,
        identityArguments: [String],
        mode: RemotePersistenceMode
    ) -> String? {
        switch RemotePersistencePolicy.verdict(mode: mode, record: record) {
        case .probe:
            probeRemoteHost(target: target, identityArguments: identityArguments, mode: mode)
            return nil
        case .plain, .server:
            return nil
        case .tmux:
            return RemoteTmuxPolicy.sessionName(paneID: id)
        case .ask:
            promptRemotePersistence(target: target, mode: mode)
            return nil
        case .suggestServer:
            showRemoteServerNotice(target: target)
            return nil
        }
    }

    /// Has the user typed into this pane yet (used to avoid restarting a pane
    /// that is already in use when a remote-host probe completes).
    @ObservationIgnored private var hasReceivedUserInput = false
    @ObservationIgnored private var remoteHostProbeTask: Task<Void, Never>?

    /// One-time, dismissable pane notice ("this server has no Treemux Server").
    private(set) var remoteServerNotice: RemoteServerNotice?

    func dismissRemoteServerNotice() {
        remoteServerNotice = nil
    }

    func installRemoteServer(notice: RemoteServerNotice) {
        remoteServerNotice = nil
        guard case .ssh(let config) = backendConfiguration, config.target.host == notice.host else { return }
        RemoteServerInstaller.shared.install(target: config.target, identityArguments: config.sshIdentityArguments) { [weak self] _ in
            // The installer re-probes on success; a fresh pane uses the Server.
            self?.restartIfUntouched()
        }
    }

    /// Probes the host once (Server + tmux in one ssh round trip), records the
    /// answer and applies the verdict: wrap this still-fresh pane in tmux,
    /// ask the user, or show the one-time Server notice.
    private func probeRemoteHost(target: SSHTarget, identityArguments: [String], mode: RemotePersistenceMode) {
        guard remoteHostProbeTask == nil else { return }
        let host = target.host
        remoteHostProbeTask = Task { [weak self] in
            let probe = await RemoteHostProbe.probe(target: target, identityArguments: identityArguments)
            guard let self else { return }
            self.remoteHostProbeTask = nil
            guard let probe else { return } // unreachable host: nothing to decide
            let store = RemoteHostStore()
            var record = store.record(for: host) ?? RemoteHostRecord.legacyNone
            record = RemoteHostRecord(probe: probe, previous: record)
            store.update(host: host) { $0 = record }
            let sessionName = self.resolveRemotePersistence(record, target: target, identityArguments: identityArguments, mode: mode)
            if sessionName != nil {
                self.restartIfUntouched()
            }
        }
    }

    /// The one-time "tmux / install Treemux Server… / don't keep" question.
    private func promptRemotePersistence(target: SSHTarget, mode: RemotePersistenceMode) {
        let store = RemoteHostStore()
        let host = target.host
        guard store.record(for: host)?.prompted != true else { return }
        let choice = RemotePersistencePrompt.present(host: target.displayName)
        var useTmux = false
        switch choice {
        case .tmux, .installServer:
            // Until the Server is installed, tmux keeps the sessions alive.
            useTmux = true
            store.update(host: host) { record in
                record.prompted = true
                record.choice = .tmux
            }
        case .none:
            store.update(host: host) { record in
                record.prompted = true
                // Spelled out: `.none` on an Optional would be nil, not the choice.
                record.choice = RemoteHostRecord.Choice.none
            }
        }
        if choice == .installServer, case .ssh(let config) = backendConfiguration {
            RemoteServerInstaller.shared.install(target: config.target, identityArguments: config.sshIdentityArguments) { [weak self] _ in
                self?.restartIfUntouched()
            }
        }
        if useTmux {
            restartIfUntouched()
        }
    }

    private func showRemoteServerNotice(target: SSHTarget) {
        RemoteHostStore().update(host: target.host) { $0.noticeShown = true }
        remoteServerNotice = RemoteServerNotice(host: target.host, displayName: target.displayName)
    }

    /// Re-launches this pane (still untouched by the user) so a decision made
    /// after launch (tmux wrapping, Server install) applies right away.
    private func restartIfUntouched() {
        guard !hasReceivedUserInput, hasActiveProcess else { return }
        restart()
    }

    /// Points the surface at `treemux-helper attach <sessionID>` and creates it.
    private func attachToDaemonSession(_ sessionID: UUID, baseEnvironment: [String: String]) -> Bool {
        remoteTunnelSocketPath = nil
        remoteTunnelTarget = nil
        guard let launch = SessionDaemonController.shared.attachLaunchConfiguration(
            sessionID: sessionID,
            baseEnvironment: baseEnvironment,
            workingDirectory: preferredWorkingDirectory
        ) else { return false }
        adoptDaemonSession(sessionID)
        beginSurface(with: launch)
        onDaemonSessionChanged?()
        return true
    }

    /// Points the surface at `treemux-helper attach <sessionID> --socket <tunnelSock>`
    /// multiplexed over the host's single SSH Unix-socket tunnel (P2-4).
    private func attachToRemoteTunnelSession(
        _ sessionID: UUID,
        socketPath: String,
        target: SSHTarget,
        baseEnvironment: [String: String]
    ) -> Bool {
        guard let launch = SessionDaemonController.shared.attachLaunchConfiguration(
            sessionID: sessionID,
            socketPath: socketPath,
            baseEnvironment: baseEnvironment,
            workingDirectory: preferredWorkingDirectory
        ) else { return false }
        adoptRemoteTunnelSession(sessionID, socketPath: socketPath, target: target)
        beginSurface(with: launch)
        onDaemonSessionChanged?()
        return true
    }

    /// Registers this pane on `RemoteTunnelManager` so remote daemon events
    /// (`programStatus`, `foregroundChanged`, `promptStarted`, pending events)
    /// are routed here, and hydrates any live OSC 7501 status already recorded
    /// by the remote server without re-firing historical OS notifications.
    func adoptRemoteTunnelSession(_ sessionID: UUID, socketPath: String, target: SSHTarget) {
        pendingDaemonSessionID = nil
        remoteTunnelSocketPath = socketPath
        remoteTunnelTarget = target
        daemonSessionID = sessionID
        let hostKey = RemoteTunnelManager.hostKey(for: target)
        RemoteTunnelManager.shared.attachPane(self, to: sessionID, hostKey: hostKey)
        if activity.status == nil,
           let root = RemoteTunnelManager.shared.sessions[sessionID]?.programStatus?.records.first(where: { $0.id.isEmpty }) {
            _ = activity.apply(.programStatus(ProgramStatusReport(root: root)))
            AgentActivityCoordinator.shared.sessionActivityDidChange()
        }
    }

    /// Marks the pane as attached to `sessionID` (events routed here, LIST
    /// reconciliation armed). The surface must follow via `beginSurface`.
    func adoptDaemonSession(_ sessionID: UUID) {
        pendingDaemonSessionID = nil
        daemonSessionID = sessionID
        SessionDaemonController.shared.attachPane(self, to: sessionID)
        // Hydrate any live OSC 7501 status already recorded by the daemon
        // (e.g. when re-attaching to a session that ran while the GUI was
        // closed) without re-firing historical OS notifications.
        if activity.status == nil,
           let root = SessionDaemonController.shared.sessions[sessionID]?.programStatus?.records.first(where: { $0.id.isEmpty }) {
            _ = activity.apply(.programStatus(ProgramStatusReport(root: root)))
            AgentActivityCoordinator.shared.sessionActivityDidChange()
        }
    }

    /// Set by `restart()`: the existing surface must be destroyed and recreated.
    @ObservationIgnored private var shouldRecreateSurface = false

    /// Creates (or recreates, after `restart()`) the libghostty surface with `launch`.
    private func beginSurface(with launch: TerminalLaunchConfiguration) {
        launchConfiguration = launch
        exitCode = nil
        lifecycle = .starting
        if daemonSessionID != nil { lastAttachAt = Date() }
        surfaceController.updateLaunchConfiguration(launch)
        if shouldRecreateSurface {
            shouldRecreateSurface = false
            surfaceController.restartManagedSession()
        } else {
            surfaceController.startManagedSessionIfNeeded()
        }
        surfaceController.setFocused(isFocusedInWorkspace)
        syncManagedProcessStateAfterLaunch()
        startActivityPolling()
        publishDaemonMeta()
    }

    /// Keeps the daemon's session summary (title / cwd) current while attached.
    /// Publishes the normalized `displayTitle` and deduplicates against the last
    /// sent tuple so AI agent spinner glyphs never trigger a `META` IPC storm.
    private func publishDaemonMeta() {
        guard let sessionID = daemonSessionID else { return }
        let normalizedTitle = displayTitle.nilIfEmpty ?? title
        let cwd = reportedWorkingDirectory
        if sessionID == lastPublishedDaemonSessionID,
           normalizedTitle == lastPublishedDaemonTitle,
           cwd == lastPublishedDaemonCWD {
            return
        }
        lastPublishedDaemonSessionID = sessionID
        lastPublishedDaemonTitle = normalizedTitle
        lastPublishedDaemonCWD = cwd
        if let tunnelTarget = remoteTunnelTarget {
            RemoteTunnelManager.shared.publishMeta(
                target: tunnelTarget,
                sessionID: sessionID,
                title: normalizedTitle,
                workingDirectory: cwd
            )
        } else {
            SessionDaemonController.shared.publishMeta(
                sessionID: sessionID,
                title: normalizedTitle,
                workingDirectory: cwd
            )
        }
    }

    // MARK: - Focus

    func focus() {
        surfaceController.focus()
    }

    func setFocused(_ isFocused: Bool) {
        if isFocusedInWorkspace != isFocused {
            isFocusedInWorkspace = isFocused
        }
        surfaceController.setFocused(isFocused)
    }

    // MARK: - Snapshot

    func snapshot() -> PaneSnapshot {
        // Use the cached tmux session name resolved during runtime.
        // Filter out the generic "tmux" fallback — only save real session names.
        let tmuxSession: String? = {
            guard let name = detectedTmuxSession, name != "tmux" else { return nil }
            return name
        }()
        return PaneSnapshot(
            id: id,
            backend: backendConfiguration,
            workingDirectory: preferredWorkingDirectory,
            detectedTmuxSession: tmuxSession,
            sessionID: daemonSessionID ?? pendingDaemonSessionID
        )
    }

    /// True when this pane connects to a remote host (SSH or Treemux Server relay).
    /// Remote PIDs belong to the remote kernel and must never be inspected locally.
    private var isRemoteBackend: Bool {
        if remoteTunnelTarget != nil { return true }
        if case .ssh = backendConfiguration { return true }
        if let daemonSessionID,
           SessionDaemonController.shared.sessions[daemonSessionID]?.backend.isRelay == true {
            return true
        }
        return false
    }

    // MARK: - Daemon events

    /// Applies a daemon `EVENT` frame addressed to this pane. Online, the
    /// OSC 9 / 777 / BEL signals are handled by libghostty (same bytes), so
    /// only program-status reports and replayed ("while you were away")
    /// events are consumed here.
    func applyDaemonEvent(_ event: DaemonEventMessage) {
        let pending = event.pending ?? false
        switch event.type {
        case .programStatus:
            if let root = event.programStatus?.records.first(where: { $0.id.isEmpty }) {
                applyActivity(.programStatus(ProgramStatusReport(root: root)))
            } else if activity.status?.source == .programStatus {
                applyActivity(.programStatus(.clear))
            }
        case .promptStarted:
            applyActivity(.promptStarted)
            if !isRemoteBackend, let current = activity.foregroundProcess, current.pid > 0, kill(current.pid, 0) != 0 {
                applyActivity(.foregroundProcessChanged(nil))
            }
        case .notify where pending:
            applyActivity(.desktopNotification(title: event.title ?? "", body: event.body))
        case .bell where pending:
            applyActivity(.bell)
        case .commandFinished where pending:
            applyActivity(.commandFinished(exitCode: event.exitCode, duration: event.duration ?? 0))
        case .foregroundChanged:
            let trimmedName = event.foregroundName?.trimmingCharacters(in: .whitespacesAndNewlines)
            let remote = isRemoteBackend
            if remote {
                guard let name = trimmedName, !name.isEmpty else { return }
                let snapshot = ForegroundProcessSnapshot(
                    pid: event.foregroundPID ?? 0,
                    name: name,
                    executablePath: "",
                    arguments: [],
                    environmentMarkers: [:]
                )
                if snapshot != activity.foregroundProcess {
                    applyActivity(.foregroundProcessChanged(snapshot))
                }
                return
            }
            // Local session: `tcgetpgrp` observed by the daemon; enrich with argv / env markers.
            guard let pid = event.foregroundPID else { return }
            let snapshot: ForegroundProcessSnapshot
            if let live = ForegroundProcessInspector.snapshot(pid: pid) {
                snapshot = live
            } else if let name = trimmedName, !name.isEmpty {
                snapshot = ForegroundProcessSnapshot(
                    pid: pid,
                    name: name,
                    executablePath: "",
                    arguments: [],
                    environmentMarkers: [:]
                )
            } else {
                // Short-lived process exited before either side could name it.
                // Clear any stale dead snapshot instead of displaying "pid <n>".
                if let current = activity.foregroundProcess, current.pid > 0, kill(current.pid, 0) != 0 {
                    applyActivity(.foregroundProcessChanged(nil))
                }
                return
            }
            if snapshot != activity.foregroundProcess {
                applyActivity(.foregroundProcessChanged(snapshot))
            }
        case .relayStateChanged:
            isRelayReconnecting = event.state != "connected"
        case .notify, .bell, .commandFinished, .exited, .programResume:
            break
        }
    }

    // MARK: - Private helpers

    static func baseEnvironment(paneID: UUID) -> [String: String] {
        var environment = defaultEnvironment()
        environment["TREEMUX_PANE_ID"] = paneID.uuidString
        return environment
    }

    private static func defaultEnvironment() -> [String: String] {
        var environment = ProcessInfo.processInfo.environment
        environment["TERM"] = "xterm-256color"
        environment["COLORTERM"] = "truecolor"
        environment["TERM_PROGRAM"] = "Treemux"
        environment["TERM_PROGRAM_VERSION"] = currentVersion()
        // Enable Ghostty shell integration features: title reporting lets us detect
        // foreground processes (e.g. tmux) from the terminal title set by preexec.
        // Note: "cursor" feature is intentionally omitted — it overrides cursor-style
        // set via Ghostty config. Cursor shape is controlled by AppSettings instead.
        environment["GHOSTTY_SHELL_FEATURES"] = "title,sudo"
        environment["LANG"] = environment["LANG"] ?? "en_US.UTF-8"
        return environment
    }

    private static func currentVersion() -> String {
        let shortVersion = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String
        return shortVersion?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty ?? "0.0.0"
    }

    private func syncManagedProcessStateAfterLaunch() {
        lifecycle = surfaceController.isManagedSessionRunning ? .running : .starting
        isReconnecting = false
    }

    private func performReconnect(using backend: SessionBackendConfiguration) {
        guard !isReconnecting else { return }
        startTask?.cancel()
        startTask = nil
        pendingDaemonSessionID = nil
        cancelReattach()

        isReconnecting = true
        reconnectError = nil
        reconnectBackend = backend
        activeLaunchBackend = backend
        let wasDaemonManaged = daemonSessionID != nil
        let previousTunnelTarget = remoteTunnelTarget
        remoteTunnelSocketPath = nil
        remoteTunnelTarget = nil
        if let sessionID = daemonSessionID {
            // A daemon session is a real process: reconnecting means killing
            // it and spawning the resolved backend again (see report §6.9).
            daemonSessionID = nil
            if let previousTunnelTarget {
                RemoteTunnelManager.shared.detachPane(sessionID)
                Task { await RemoteTunnelManager.shared.killRemoteSession(target: previousTunnelTarget, sessionID: sessionID) }
            } else {
                SessionDaemonController.shared.detachPane(sessionID)
                Task { await SessionDaemonController.shared.kill(sessionID) }
            }
        }

        var baseEnvironment = Self.defaultEnvironment()
        baseEnvironment["TREEMUX_PANE_ID"] = id.uuidString
        launchConfiguration = makeDirectLaunch(for: backend, baseEnvironment: baseEnvironment)

        title = launchConfiguration.command.displayName
        reportedWorkingDirectory = nil
        detectedTmuxSession = nil
        activity = SessionActivityState()
        exitCode = nil
        lifecycle = .starting

        surfaceController.terminateManagedSession()
        let daemon = SessionDaemonController.shared
        // Only route through the daemon when this pane was daemon-managed or the
        // daemon is already up; otherwise keep the synchronous direct path so a
        // pane can always reconnect even when the daemon cannot be started.
        if daemon.configuration.enabled, wasDaemonManaged || daemon.isAvailable {
            // `isReconnecting` is cleared by syncManagedProcessStateAfterLaunch()
            // once the new surface is up.
            let direct = launchConfiguration
            Task { [weak self] in
                guard let self else { return }
                let ready = await daemon.ensureConnected()
                if ready {
                    let spec = self.daemonBackend(for: direct, launchBackend: backend)
                    if spec.isRelay, case .ssh(let sshConfig) = backend {
                        let remoteDir = sshConfig.target.remotePath ?? self.preferredWorkingDirectory
                        if let tunneled = await RemoteTunnelManager.shared.spawnOrReuseRemoteSession(
                            target: sshConfig.target,
                            identityArguments: sshConfig.sshIdentityArguments,
                            workingDirectory: remoteDir,
                            binding: self.daemonBindingProvider?(),
                            rows: UInt16(clamping: self.rows),
                            cols: UInt16(clamping: self.cols),
                            existingSessionID: nil,
                            replacesSessionID: nil
                        ), self.attachToRemoteTunnelSession(
                            tunneled.sessionID,
                            socketPath: tunneled.socketPath,
                            target: sshConfig.target,
                            baseEnvironment: Self.baseEnvironment(paneID: self.id)
                        ) {
                            return
                        }
                    }
                    if let id = try? await daemon.spawn(
                        backend: spec,
                        binding: self.daemonBindingProvider?(),
                        rows: self.rows,
                        cols: self.cols
                    ), self.attachToDaemonSession(id, baseEnvironment: Self.baseEnvironment(paneID: self.id)) {
                        return
                    }
                }
                self.daemonSessionID = nil
                self.beginSurface(with: direct)
            }
            surfaceController.setFocused(isFocusedInWorkspace)
            if isFocusedInWorkspace {
                surfaceController.focus()
            }
            return
        }
        surfaceController.updateLaunchConfiguration(launchConfiguration)
        surfaceController.startManagedSessionIfNeeded()
        surfaceController.setFocused(isFocusedInWorkspace)
        if isFocusedInWorkspace {
            surfaceController.focus()
        }
        syncManagedProcessStateAfterLaunch()
        startActivityPolling()
    }

    /// Releases the local libghostty surface and `treemux-helper attach` child
    /// process when the GUI enters windowless menu-bar residency, while keeping
    /// the daemon session alive and subscribed to daemon control events.
    func suspendSurfaceForBackground() {
        guard daemonSessionID != nil, hasActiveProcess, !isSurfaceSuspended else { return }
        isSurfaceSuspended = true
        cancelReattach()
        stopActivityPolling()
        surfaceController.terminateManagedSession()
    }

    /// Re-attaches a previously suspended daemon-backed pane to the daemon's
    /// headless VT emulator when a window brings this pane back on screen.
    func resumeSurfaceFromBackground() {
        guard isSurfaceSuspended, let sessionID = daemonSessionID else { return }
        isSurfaceSuspended = false
        shouldRecreateSurface = true
        if let socketPath = remoteTunnelSocketPath, let target = remoteTunnelTarget {
            _ = attachToRemoteTunnelSession(
                sessionID,
                socketPath: socketPath,
                target: target,
                baseEnvironment: Self.baseEnvironment(paneID: id)
            )
        } else {
            _ = attachToDaemonSession(sessionID, baseEnvironment: Self.baseEnvironment(paneID: id))
        }
    }

    /// libghostty reported that the process behind the surface (for daemon
    /// panes: the `treemux-helper attach` client) exited. A daemon session that
    /// is still alive is re-attached with backoff instead of showing "exited".
    private func applyProcessExit(_ exitCode: Int32?) {
        guard lifecycle != .exited, !isSurfaceSuspended else { return }
        if let sessionID = daemonSessionID {
            beginReattach(to: sessionID, attachExitCode: exitCode)
            return
        }
        finishProcessExit(exitCode: exitCode, daemonReachable: SessionDaemonController.shared.isAvailable)
    }

    // MARK: Self-healing

    /// Entry point used by `SessionDaemonController` when a LIST shows nobody
    /// attached to a session this pane believes it is attached to (the attach
    /// client vanished without libghostty reporting an exit).
    func daemonAttachLost() {
        guard !isReattaching, lifecycle != .exited, let sessionID = daemonSessionID else { return }
        beginReattach(to: sessionID, attachExitCode: nil)
    }

    /// Checks the daemon, then recreates the surface with `reattachDelays`
    /// backoff. The pane shows "reconnecting" meanwhile.
    private func beginReattach(to sessionID: UUID, attachExitCode: Int32?) {
        if let lastAttachAt, Date().timeIntervalSince(lastAttachAt) > Self.reattachStableInterval {
            // The previous client was up for a while: a fresh problem, fresh backoff.
            reattachAttempt = 0
        }
        reattachTask?.cancel()
        stopActivityPolling()
        exitCode = nil
        lifecycle = .starting
        isReattaching = true
        reattachRetryable = false
        reconnectError = nil

        reattachTask = Task { [weak self] in
            guard let self else { return }
            let attachLogURL = SessionDaemonController.shared.attachLogURL
            let reason = await Task.detached(priority: .utility) {
                AttachLog.lastExit(of: sessionID, in: attachLogURL)?.fields["reason"]
            }.value
            guard !Task.isCancelled, self.daemonSessionID == sessionID else { return }
            self.lastAttachExitReason = reason
            SessionDaemonController.log.info("pane \(self.id): attach client of session \(sessionID) went away (code \(attachExitCode.map(String.init) ?? "nil"), reason \(reason ?? "unknown")); attempt \(self.reattachAttempt + 1)")
            let tunnelTarget = self.remoteTunnelTarget
            let liveness: SessionDaemonController.SessionLiveness
            if let tunnelTarget {
                liveness = await RemoteTunnelManager.shared.sessionLiveness(target: tunnelTarget, sessionID: sessionID)
            } else {
                liveness = await SessionDaemonController.shared.sessionLiveness(sessionID)
            }
            guard !Task.isCancelled, self.daemonSessionID == sessionID else { return }
            let daemonReachable = liveness != .unknown
            // Unknown (daemon unreachable): the last snapshot decides. The
            // daemon owns the PTY, so an alive snapshot usually means a
            // transient control-connection problem; the fresh attach client
            // then acts as the probe and fails fast if the daemon is gone.
            let alive: Bool
            switch liveness {
            case .alive: alive = true
            case .exited: alive = false
            case .unknown:
                alive = tunnelTarget != nil
                    ? RemoteTunnelManager.shared.isSessionAlive(sessionID)
                    : SessionDaemonController.shared.isSessionAlive(sessionID)
            }
            guard alive else {
                // The session ended: a real exit.
                self.isReattaching = false
                self.finishProcessExit(exitCode: attachExitCode, daemonReachable: daemonReachable)
                return
            }
            let delays = SessionDaemonController.reattachDelays
            guard self.reattachAttempt < delays.count else {
                self.giveUpReattach(retryReattachs: liveness == .alive)
                return
            }
            let delay = delays[self.reattachAttempt]
            self.reattachAttempt += 1
            try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
            guard !Task.isCancelled, self.daemonSessionID == sessionID else { return }
            self.isReattaching = false
            self.reattach(to: sessionID)
        }
    }

    /// Recreates the surface so libghostty spawns a fresh attach client; the
    /// daemon replays the screen.
    private func reattach(to sessionID: UUID) {
        if let socketPath = remoteTunnelSocketPath, let target = remoteTunnelTarget {
            guard let launch = SessionDaemonController.shared.attachLaunchConfiguration(
                sessionID: sessionID,
                socketPath: socketPath,
                baseEnvironment: Self.baseEnvironment(paneID: id),
                workingDirectory: preferredWorkingDirectory
            ) else {
                giveUpReattach(retryReattachs: RemoteTunnelManager.shared.isSessionAlive(sessionID))
                return
            }
            adoptRemoteTunnelSession(sessionID, socketPath: socketPath, target: target)
            shouldRecreateSurface = true
            beginSurface(with: launch)
            return
        }
        guard let launch = SessionDaemonController.shared.attachLaunchConfiguration(
            sessionID: sessionID,
            baseEnvironment: Self.baseEnvironment(paneID: id),
            workingDirectory: preferredWorkingDirectory
        ) else {
            giveUpReattach(retryReattachs: SessionDaemonController.shared.isSessionAlive(sessionID))
            return
        }
        adoptDaemonSession(sessionID)
        shouldRecreateSurface = true
        beginSurface(with: launch)
    }

    /// Every attempt failed: show the failure bar. With a live session "Retry"
    /// re-attaches and "Start Shell" replaces it; otherwise the bar behaves as
    /// for any lost daemon (Retry respawns).
    private func giveUpReattach(retryReattachs: Bool) {
        isReattaching = false
        reattachRetryable = retryReattachs && daemonSessionID != nil
        reconnectBackend = backendConfiguration
        reconnectError = String(localized: "The connection to this session was lost.", bundle: L10n.bundle)
        applyActivity(.processExited(exitCode: nil))
        lifecycle = .exited
        isReconnecting = false
        activeLaunchBackend = nil
    }

    private func cancelReattach() {
        reattachTask?.cancel()
        reattachTask = nil
        isReattaching = false
        reattachAttempt = 0
        reattachRetryable = false
    }

    private func finishProcessExit(exitCode: Int32?, daemonReachable: Bool) {
        let exitedBackend = activeLaunchBackend
        stopActivityPolling()
        applyActivity(.processExited(exitCode: exitCode))
        self.exitCode = exitCode
        lifecycle = .exited
        isReconnecting = false
        activeLaunchBackend = nil
        if case .tmuxAttach = exitedBackend {
            reconnectBackend = exitedBackend
            reconnectError = String(localized: "Unable to reattach to the tmux session.", bundle: L10n.bundle)
        } else if daemonSessionID != nil, !daemonReachable {
            // The attach client exits with 1 when the daemon goes away without
            // an `exited` event; offer a reconnect that re-spawns via a fresh
            // daemon (or directly if it cannot be started).
            reconnectBackend = backendConfiguration
            reconnectError = String(localized: "The session daemon connection was lost.", bundle: L10n.bundle)
        }
    }

    /// Detect if the shell is running inside tmux based on the terminal title.
    /// Title can be a command string from preexec (e.g. "tmux new -s hello"),
    /// a tmux status format like "[session-name] ...", or a tmux set-titles
    /// format like "session:0:bash - \"hostname\"".
    private func detectTmux(fromTitle title: String) {
        let lower = title.lowercased()

        // Treemux-managed remote tmux sessions re-attach through their own
        // launch command; the generic tmux reconnect path must not hijack them.
        if lower.hasPrefix(RemoteTmuxPolicy.sessionNamePrefix) { return }

        // Pattern 1: tmux status bar format "[session-name] ..."
        if lower.hasPrefix("[") {
            if let closeBracket = title.firstIndex(of: "]") {
                let sessionName = String(title[title.index(after: title.startIndex)..<closeBracket])
                if !sessionName.isEmpty {
                    detectedTmuxSession = sessionName
                    return
                }
            }
        }

        // Pattern 2: preexec title showing the tmux command being run
        // e.g. "tmux", "tmux new -s hello", "tmux attach -t mysession"
        if lower.hasPrefix("tmux") {
            let args = title.split(separator: " ").map(String.init)
            if args.first?.lowercased() == "tmux" {
                if let sessionName = Self.parseTmuxSessionName(from: Array(args.dropFirst())) {
                    detectedTmuxSession = sessionName
                } else {
                    // Bare "tmux" or unrecognized args — resolve the session name after tmux starts.
                    detectedTmuxSession = "tmux"
                    resolveExactTmuxSession()
                }
                return
            }
        }

        // Pattern 3: tmux set-titles format "#S:#I:#W - \"#T\""
        // e.g. "13:0:bash - \"hostname\"", "dev:1:vim - \"file.txt\""
        // Enabled by injecting `tmux set-option -g set-titles on` on SSH launch.
        let parts = title.split(separator: ":", maxSplits: 2).map(String.init)
        if parts.count == 3,
           let _ = Int(parts[1]),
           parts[2].contains(" - ") {
            let sessionName = parts[0]
            if !sessionName.isEmpty {
                detectedTmuxSession = sessionName
                return
            }
        }
    }

    /// Parses the session name from tmux command arguments.
    /// Handles: new -s <name>, new-session -s <name>, attach -t <name>, attach-session -t <name>, a -t <name>
    private static func parseTmuxSessionName(from args: [String]) -> String? {
        var i = 0
        while i < args.count {
            let arg = args[i]
            // -s flag: session name for new/new-session
            if arg == "-s", i + 1 < args.count {
                return args[i + 1]
            }
            // -t flag: target session for attach/attach-session
            if arg == "-t", i + 1 < args.count {
                // Target may contain "session:window.pane", extract just session
                let target = args[i + 1]
                if let colonIdx = target.firstIndex(of: ":") {
                    return String(target[target.startIndex..<colonIdx])
                }
                return target
            }
            i += 1
        }
        return nil
    }

    /// When bare `tmux` is detected, resolve the exact session by matching the
    /// tmux client whose process environment carries this pane's `TREEMUX_PANE_ID`.
    ///
    /// This deliberately does NOT walk the process tree from the shell PID: the
    /// pane's login shell (`/bin/zsh` via `/usr/bin/login`) is a SIP-protected
    /// platform binary whose environment macOS hides from `KERN_PROCARGS2` for
    /// non-root callers, so the shell can never be located by `TREEMUX_PANE_ID`.
    /// The tmux client is a Homebrew binary whose environment *is* readable and
    /// inherits `TREEMUX_PANE_ID`, so we anchor on the client directly.
    private func resolveExactTmuxSession() {
        let paneID = id.uuidString
        Task.detached(priority: .utility) { [weak self] in
            guard let tmuxPath = Self.resolveTmuxExecutablePath() else { return }
            let envFilter: Set<String> = ["TREEMUX_PANE_ID"]
            // Poll for our tmux client to register, then match it by env.
            for _ in 0..<15 {  // 15 × 300ms = 4.5s
                try? await Task.sleep(nanoseconds: 300_000_000)

                guard let result = Self.queryTmuxClients(tmuxPath: tmuxPath) else { continue }
                let clients = ProcessTree.parseTmuxClientList(result)
                guard let sessionName = ProcessTree.tmuxSessionForPane(
                    paneID: paneID,
                    clients: clients,
                    env: { ProcessTree.processArguments(pid: $0, environmentKeys: envFilter)?.environment }
                ) else { continue }

                await MainActor.run { [weak self] in
                    guard let self, self.detectedTmuxSession == "tmux" else { return }
                    self.detectedTmuxSession = sessionName
                }
                return
            }
        }
    }

    /// Resolves `tmux` directly without spawning an interactive/login shell.
    private nonisolated static func resolveTmuxExecutablePath() -> String? {
        let fm = FileManager.default
        let candidates = ["/opt/homebrew/bin/tmux", "/usr/local/bin/tmux", "/usr/bin/tmux"]
        for path in candidates where fm.isExecutableFile(atPath: path) {
            return path
        }
        if let envPath = ProcessInfo.processInfo.environment["PATH"] {
            for dir in envPath.split(separator: ":") {
                let path = String(dir) + "/tmux"
                if fm.isExecutableFile(atPath: path) {
                    return path
                }
            }
        }
        return nil
    }

    /// Queries tmux directly for connected clients and their session names.
    private nonisolated static func queryTmuxClients(tmuxPath: String) -> String? {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: tmuxPath)
        process.arguments = ["list-clients", "-F", "#{client_pid} #{session_name}"]
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        do {
            try process.run()
        } catch {
            return nil
        }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else { return nil }
        return String(data: data, encoding: .utf8)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

/// Pure scheduling policy deciding which activity probes run on each 1 Hz tick.
///
/// Visible panes check the foreground process every second (when not backed by
/// the session daemon) and viewport heuristics every 2 seconds. Hidden panes
/// stay completely idle for plain shells and OSC 7501 panes, and drop to a low
/// 3-second cadence for non-7501 agents so background approval prompts are still
/// caught without unnecessary CPU wakeups.
struct ActivityPollPlan: Equatable, Sendable {
    let pollForegroundProcess: Bool
    let pollScreenText: Bool

    static let visibleScreenInterval: UInt64 = 2
    static let hiddenAgentInterval: UInt64 = 3

    static func evaluate(
        tick: UInt64,
        isVisible: Bool,
        isDaemonManaged: Bool,
        hasAgentIdentity: Bool,
        usesProgramStatus: Bool,
        isStatusProtected: Bool,
        canInspectScreenWithoutIdentity: Bool = false
    ) -> ActivityPollPlan {
        let canReadScreen = (hasAgentIdentity || canInspectScreenWithoutIdentity)
            && !usesProgramStatus
            && !isStatusProtected
        if isVisible {
            return ActivityPollPlan(
                pollForegroundProcess: !isDaemonManaged,
                pollScreenText: tick % visibleScreenInterval == 0 && canReadScreen
            )
        }
        guard hasAgentIdentity || canInspectScreenWithoutIdentity,
              tick % hiddenAgentInterval == 0 else {
            return ActivityPollPlan(pollForegroundProcess: false, pollScreenText: false)
        }
        return ActivityPollPlan(
            pollForegroundProcess: !isDaemonManaged && hasAgentIdentity,
            pollScreenText: canReadScreen
        )
    }
}
