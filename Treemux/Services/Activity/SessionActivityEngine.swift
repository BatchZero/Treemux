//
//  SessionActivityEngine.swift
//  Treemux
//

import Foundation

/// Abstract signals a pane can emit. The GUI (libghostty actions, foreground
/// process polling, screen reads) and, later, the session daemon both feed the
/// same events so `SessionActivityEngine` can be reused unchanged.
enum SessionActivityEvent: Equatable, Sendable {
    /// OSC 0/2 title change (raw title, possibly tmux `set-titles` decorated).
    case titleChanged(String)
    /// Foreground process changed; `nil` when unknown.
    case foregroundProcessChanged(ForegroundProcessSnapshot?)
    /// OSC 133 command finished (prompt returned).
    case commandFinished(exitCode: Int32?, duration: TimeInterval)
    /// OSC 133;A prompt start, reported by the session daemon. Per the OSC 7501
    /// lifecycle rules every working / blocked record is dropped here.
    case promptStarted
    /// OSC 9 / OSC 777 desktop notification.
    case desktopNotification(title: String, body: String?)
    /// BEL.
    case bell
    /// OSC 9;4 progress report.
    case progressReport(ProgressReportState)
    /// Text of the viewport (heuristic input).
    case screenText([String])
    /// OSC 7501 program status report.
    case programStatus(ProgramStatusReport)
    /// The pane's child process exited.
    case processExited(exitCode: Int32?)
    /// The user typed into the pane.
    case userInput
    /// Pane visibility / app focus changed.
    case contextChanged(isPaneVisible: Bool, isAppActive: Bool)
}

struct SessionActivityConfiguration: Equatable, Sendable {
    /// Minimum duration for a non-agent command to raise "command finished".
    var longCommandThreshold: TimeInterval = 10
    /// Minimum time between two consistent heuristic observations before they count.
    var heuristicDebounce: TimeInterval = 0.6

    static let standard = SessionActivityConfiguration()
}

/// Per-pane activity state. Pure value type: feed events with `apply`, read the
/// derived status. Dates are always passed in; `Date()` is only a default argument.
struct SessionActivityState: Equatable, Sendable {

    // MARK: Stored properties

    var configuration: SessionActivityConfiguration = .standard

    private(set) var status: AgentStatusRecord? {
        didSet {
            cachedStatusTool = status?.app.flatMap { ProgramCatalog.tool(forAppID: $0) }
        }
    }
    private(set) var foregroundProcess: ForegroundProcessSnapshot? {
        didSet {
            cachedForegroundTool = foregroundProcess.flatMap { ProgramCatalog.identify($0) }
        }
    }
    private(set) var isPaneVisible: Bool
    private(set) var isAppActive: Bool
    /// Status is blocked/done/error and has not been seen yet.
    private(set) var hasUnreadAttention: Bool = false
    /// BEL received and not acknowledged yet (in-app badge only).
    private(set) var bellPending: Bool = false
    /// Tool inferred from the title. Lower priority than the foreground process.
    private(set) var titleTool: AgentTool?

    /// Cached tool lookups so reading `tool` on hot paths (keystrokes, tab renders) is O(1).
    private var cachedForegroundTool: AgentTool?
    private var cachedStatusTool: AgentTool?

    private var titleTracker = HeuristicTracker()
    private var screenTracker = HeuristicTracker()
    /// Set once a root OSC 7501 report arrived: OSC 9;4 stops mapping to status.
    private var hasProgramStatus = false

    // MARK: Init

    init(configuration: SessionActivityConfiguration = .standard,
         isPaneVisible: Bool = false,
         isAppActive: Bool = false) {
        self.configuration = configuration
        self.isPaneVisible = isPaneVisible
        self.isAppActive = isAppActive
    }

    // MARK: Derived, read-only

    /// Identity of the tool in this pane: foreground process wins over title,
    /// falling back to the OSC 7501 `app=` identifier when neither is available.
    var tool: AgentTool? {
        cachedForegroundTool ?? titleTool ?? cachedStatusTool
    }

    /// True once a root OSC 7501 report has been observed for the current program.
    var usesProgramStatus: Bool { hasProgramStatus }

    /// True when the active status comes from an explicit source that heuristics cannot override.
    var isStatusProtectedFromHeuristics: Bool {
        status.map { Self.protectedSources.contains($0.source) } ?? false
    }

    /// `blocked` > `error` > `done` for the current status, then `done` for a
    /// pending bell, else `nil`.
    var attentionKind: AgentAttentionKind? {
        switch status?.state {
        case .blocked: return .blocked
        case .error: return .error
        case .done: return .done
        default: return bellPending ? .done : nil
        }
    }

    var isUserWatching: Bool { isPaneVisible && isAppActive }

    // MARK: Applying events

    /// Applies one event. Returns attention requests for the coordinator, which
    /// decides about suppression (focus, rate limits, user preferences).
    @discardableResult
    mutating func apply(_ event: SessionActivityEvent, at now: Date = Date()) -> [AgentAttentionRequest] {
        switch event {
        case .titleChanged(let raw):
            return titleChanged(raw, at: now)
        case .foregroundProcessChanged(let snapshot):
            foregroundProcessChanged(snapshot)
        case .commandFinished(let exitCode, let duration):
            return commandFinished(exitCode: exitCode, duration: duration, at: now)
        case .promptStarted:
            promptStarted()
        case .desktopNotification(let title, let body):
            return desktopNotification(title: title, body: body, at: now)
        case .bell:
            // In-app badge only; the status record is left untouched.
            bellPending = true
        case .progressReport(let report):
            progressReport(report, at: now)
        case .screenText(let lines):
            return observeHeuristic(ScreenTextHeuristics.classify(lines: lines), source: .screenHeuristic, at: now)
        case .programStatus(let report):
            return programStatus(report, at: now)
        case .processExited:
            processExited()
        case .userInput:
            userInput()
        case .contextChanged(let isPaneVisible, let isAppActive):
            contextChanged(isPaneVisible: isPaneVisible, isAppActive: isAppActive)
        }
        return []
    }

    /// Clears unread attention, a pending bell and any blocked/done/error status.
    mutating func markViewed(at now: Date = Date()) {
        _ = now
        hasUnreadAttention = false
        bellPending = false
        resetHeuristicTrackers()
        if let current = status, current.isAttention {
            status = nil
        }
    }

    // MARK: Equality (everything except `configuration`)

    static func == (lhs: SessionActivityState, rhs: SessionActivityState) -> Bool {
        lhs.status == rhs.status
            && lhs.foregroundProcess == rhs.foregroundProcess
            && lhs.isPaneVisible == rhs.isPaneVisible
            && lhs.isAppActive == rhs.isAppActive
            && lhs.hasUnreadAttention == rhs.hasUnreadAttention
            && lhs.bellPending == rhs.bellPending
            && lhs.titleTool == rhs.titleTool
            && lhs.titleTracker == rhs.titleTracker
            && lhs.screenTracker == rhs.screenTracker
            && lhs.hasProgramStatus == rhs.hasProgramStatus
    }

    // MARK: - Rule tables

    /// Sources cleared when the prompt returns (process exit / command finished).
    private static let softSources: Set<AgentStatusSource> = [.titleHeuristic, .screenHeuristic, .progressReport]
    /// Sources heuristic observations never override (explicit, event-driven signals).
    private static let protectedSources: Set<AgentStatusSource> = [.programStatus, .notification, .commandFinished]
    /// Notification texts meaning "waiting for the user" (lowercase).
    private static let notificationBlockedKeywords: [String] = [
        "permission", "needs your permission", "approval", "action required",
        "waiting for you", "waiting for input", "input required", "proceed?",
    ]
    /// Classifies desktop notification text as `.blocked` (waiting for user action) or `.done`.
    static func classifyNotificationAttentionKind(title: String, body: String?) -> AgentAttentionKind {
        let text = (title + " " + (body ?? "")).lowercased()
        return notificationBlockedKeywords.contains { text.contains($0) } ? .blocked : .done
    }

    /// Tolerance for floating point noise in `Date` arithmetic (µs).
    private static let debounceTolerance: TimeInterval = 1e-6

    // MARK: - Explicit signals

    private mutating func programStatus(_ report: ProgramStatusReport, at now: Date) -> [AgentAttentionRequest] {
        // Only the root record is tracked; sub-records (e.g. Claude Code teammates) are ignored.
        guard report.id.isEmpty else { return [] }
        hasProgramStatus = true
        if report.isClear {
            status = nil
            return []
        }
        guard let state = report.state else { return [] }
        let previous = status
        let record = AgentStatusRecord(
            state: state,
            kind: report.kind,
            progress: report.progress,
            app: report.app,
            title: report.title,
            message: report.message,
            since: now,
            source: .programStatus
        )
        setStatus(record)

        guard let attentionKind = Self.attentionKind(for: state) else { return [] }
        // Edge-trigger notifications so repeated snapshots (e.g. heartbeat or sibling sub-record updates)
        // with identical root payload do not spam the user.
        let isDuplicate = previous?.source == .programStatus
            && previous?.state == record.state
            && previous?.kind == record.kind
            && previous?.title == record.title
            && previous?.message == record.message
        guard !isDuplicate else { return [] }

        return [AgentAttentionRequest(
            kind: attentionKind,
            title: record.title ?? "",
            body: record.message,
            appID: record.app,
            blockedKind: record.kind
        )]
    }

    private static func attentionKind(for state: AgentState) -> AgentAttentionKind? {
        switch state {
        case .blocked: return .blocked
        case .done: return .done
        case .error: return .error
        case .idle, .working: return nil
        }
    }

    private mutating func progressReport(_ report: ProgressReportState, at now: Date) {
        // Per protocol: once OSC 7501 reports exist, OSC 9;4 no longer maps to the record.
        guard !hasProgramStatus else { return }
        switch report {
        case .set(let progress):
            setStatus(.init(state: .working, progress: progress, since: now, source: .progressReport))
        case .indeterminate:
            setStatus(.init(state: .working, since: now, source: .progressReport))
        case .error:
            setStatus(.init(state: .error, message: "Progress report: error", since: now, source: .progressReport))
        case .remove:
            if status?.source == .progressReport { status = nil }
        case .pause:
            break
        }
    }

    private mutating func desktopNotification(title: String, body: String?, at now: Date) -> [AgentAttentionRequest] {
        let kind = Self.classifyNotificationAttentionKind(title: title, body: body)
        let state: AgentState = kind == .blocked ? .blocked : .done
        setStatus(.init(state: state,
                        app: tool?.descriptor.appID,
                        message: body ?? title,
                        since: now,
                        source: .notification),
                  forceUnread: true)
        // Always surfaced: Claude Code only sends these when the user looks away.
        return [AgentAttentionRequest(kind: kind, title: title, body: body)]
    }

    private mutating func commandFinished(exitCode: Int32?, duration: TimeInterval, at now: Date) -> [AgentAttentionRequest] {
        // Agent tools (Claude Code, Codex, …) emit OSC 133 C/D around their
        // own turns; their state is driven by titles / screen / OSC 7501 and
        // cleared by process exit, so a prompt-return must not touch them.
        guard tool == nil else {
            resetHeuristicTrackers()
            return []
        }

        // (a) The prompt returned: transient statuses from soft sources are over.
        if let current = status, current.isTransient, Self.softSources.contains(current.source) {
            status = nil
        }
        resetHeuristicTrackers()

        // (b) Long-running, non-agent command finished while the user is away.
        guard duration >= configuration.longCommandThreshold,
              !isUserWatching else {
            return []
        }
        let exitText = exitCode.map { String($0) } ?? "unknown"
        let message = "Exit code \(exitText), duration \(String(format: "%.1f", duration))s"
        let state: AgentState = (exitCode ?? 0) == 0 ? .done : .error
        let title = foregroundProcess.map { "\($0.name) finished" } ?? "Command finished"
        setStatus(.init(state: state, title: title, message: message, since: now, source: .commandFinished))
        return [AgentAttentionRequest(kind: .longCommand, title: "Command finished", body: message, exitCode: exitCode, duration: duration)]
    }

    private mutating func promptStarted() {
        resetHeuristicTrackers()
        if let current = status, current.isTransient {
            status = nil
        }
    }

    private mutating func processExited() {
        foregroundProcess = nil
        titleTool = nil
        hasProgramStatus = false
        resetHeuristicTrackers()
        // `done` / `error` stay until the user views them.
        if let current = status, current.isTransient || current.state == .idle {
            status = nil
        }
    }

    // MARK: - Identity / context / user

    private mutating func titleChanged(_ raw: String, at now: Date) -> [AgentAttentionRequest] {
        let classification = TitleNormalizer.classify(raw: raw)
        titleTool = classification.tool
        return observeHeuristic(classification.state, source: .titleHeuristic, at: now)
    }

    private mutating func foregroundProcessChanged(_ snapshot: ForegroundProcessSnapshot?) {
        if let snapshot, let previous = foregroundProcess,
           previous.pid != snapshot.pid || (previous.pid == 0 && snapshot.pid == 0 && previous.name != snapshot.name) {
            // A different program may not speak OSC 7501; give OSC 9;4 a chance again.
            hasProgramStatus = false
        }
        foregroundProcess = snapshot
    }

    private mutating func userInput() {
        bellPending = false
        hasUnreadAttention = false
        resetHeuristicTrackers()
        if let current = status, current.isAttention {
            status = nil
        }
    }

    private mutating func contextChanged(isPaneVisible: Bool, isAppActive: Bool) {
        self.isPaneVisible = isPaneVisible
        self.isAppActive = isAppActive
        // Becoming hidden / inactive changes nothing else.
        guard isPaneVisible && isAppActive else { return }
        bellPending = false
        hasUnreadAttention = false
        if status?.state == .blocked {
            status = nil
        }
    }

    // MARK: - Heuristics

    /// Debounce logic shared by title and screen observations.
    ///
    /// Entering working/blocked needs two consecutive consistent observations at
    /// least `configuration.heuristicDebounce` apart; a different observation
    /// restarts the window. Returning to idle (or "no evidence") is immediate and
    /// falls back to the other heuristic's confirmed state if there is one.
    private mutating func observeHeuristic(_ observed: AgentState?, source: AgentStatusSource, at now: Date) -> [AgentAttentionRequest] {
        var tracker = tracker(for: source)
        // An explicit `idle` verdict (Claude Code's `✳`, Gemini's `◇ Ready`) is
        // "no evidence": it applies immediately instead of being debounced.
        let observed: AgentState? = observed == .idle ? nil : observed

        guard let observed else {
            tracker = HeuristicTracker()
            setTracker(tracker, for: source)
            guard status?.source == source else { return [] }
            let other = self.tracker(for: otherSource(of: source))
            if let state = other.confirmed, let since = other.confirmedSince {
                setStatus(.init(state: state, since: since, source: otherSource(of: source)))
            } else {
                status = nil
            }
            return []
        }

        if tracker.confirmed == observed {
            // Already confirmed: re-apply unless the other heuristic confirmed a
            // different state more recently.
            return applyHeuristic(observed, from: source, confirmedAt: tracker.confirmedSince ?? now, at: now)
        }

        if tracker.pending == observed, let since = tracker.pendingSince, hasDebounceElapsed(since: since, now: now) {
            tracker.confirmed = observed
            tracker.confirmedSince = now
            tracker.pending = nil
            tracker.pendingSince = nil
            setTracker(tracker, for: source)
            return applyHeuristic(observed, from: source, confirmedAt: now, at: now)
        } else if tracker.pending != observed {
            tracker.pending = observed
            tracker.pendingSince = now
            setTracker(tracker, for: source)
        }
        // Same pending state inside the debounce window: ignored.
        return []
    }

    private mutating func applyHeuristic(_ state: AgentState, from source: AgentStatusSource, confirmedAt: Date, at now: Date) -> [AgentAttentionRequest] {
        if let current = status {
            guard !Self.protectedSources.contains(current.source) else { return [] }
            if current.source == .titleHeuristic || current.source == .screenHeuristic {
                if current.state == state { return [] }
                let other = tracker(for: otherSource(of: source))
                if let otherSince = other.confirmedSince, otherSince > confirmedAt { return [] }
            }
        }
        let previousState = status?.state
        setStatus(.init(state: state, since: confirmedAt, source: source))
        // Only emit a notification when heuristics newly enter `blocked` (never for `working -> idle`).
        guard state == .blocked, previousState != .blocked else { return [] }
        return [AgentAttentionRequest(kind: .blocked, title: "", body: nil)]
    }

    private func hasDebounceElapsed(since: Date, now: Date) -> Bool {
        now.timeIntervalSince(since) >= configuration.heuristicDebounce - Self.debounceTolerance
    }

    // MARK: - Helpers

    private func tracker(for source: AgentStatusSource) -> HeuristicTracker {
        source == .titleHeuristic ? titleTracker : screenTracker
    }

    private mutating func setTracker(_ tracker: HeuristicTracker, for source: AgentStatusSource) {
        if source == .titleHeuristic { titleTracker = tracker } else { screenTracker = tracker }
    }

    private mutating func resetHeuristicTrackers() {
        titleTracker = HeuristicTracker()
        screenTracker = HeuristicTracker()
    }

    private func otherSource(of source: AgentStatusSource) -> AgentStatusSource {
        source == .titleHeuristic ? .screenHeuristic : .titleHeuristic
    }

    /// Single write path for status records: applies the "unread while not watching" rule.
    private mutating func setStatus(_ record: AgentStatusRecord, forceUnread: Bool = false) {
        status = record
        if record.isAttention, forceUnread || !isUserWatching {
            hasUnreadAttention = true
        }
    }

    /// Pending / confirmed observations of one heuristic source.
    private struct HeuristicTracker: Equatable, Sendable {
        var confirmed: AgentState?
        var confirmedSince: Date?
        var pending: AgentState?
        var pendingSince: Date?
    }
}
