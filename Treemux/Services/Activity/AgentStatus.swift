//
//  AgentStatus.swift
//  Treemux
//

import Foundation

/// Lifecycle state of an agent (or long-running command) attached to a pane.
///
/// The raw values intentionally mirror the OSC 7501 "Program Status Protocol"
/// (`idle|working|done|blocked|error`) so reports can be forwarded as-is.
enum AgentState: String, Codable, Equatable, Sendable {
    case idle
    case working
    case blocked
    case done
    case error
}

/// Why an agent is blocked. Only meaningful while `AgentState.blocked`.
enum AgentBlockedKind: String, Codable, Equatable, Sendable {
    case permission
    case question
    case auth
}

/// Which signal produced a status record. Used for confidence ordering:
/// explicit signals (`programStatus`, `notification`) beat heuristics.
enum AgentStatusSource: String, Codable, Equatable, Sendable {
    case programStatus
    case progressReport
    case notification
    case commandFinished
    case titleHeuristic
    case screenHeuristic
}

/// One status record per pane, modelled after the OSC 7501 record.
struct AgentStatusRecord: Equatable, Sendable, Codable {
    var state: AgentState
    /// Only set while `state == .blocked`.
    var kind: AgentBlockedKind?
    /// 0...100, `nil` when unknown/indeterminate.
    var progress: Double?
    /// Stable program identifier, e.g. "claude-code" (see `AgentToolDescriptor.appID`).
    var app: String?
    /// Single-line label.
    var title: String?
    /// Single-line description: what it is doing / waiting for / the result.
    var message: String?
    var since: Date
    var source: AgentStatusSource

    init(state: AgentState,
         kind: AgentBlockedKind? = nil,
         progress: Double? = nil,
         app: String? = nil,
         title: String? = nil,
         message: String? = nil,
         since: Date,
         source: AgentStatusSource) {
        self.state = state
        self.kind = kind
        self.progress = progress
        self.app = app
        self.title = title
        self.message = message
        self.since = since
        self.source = source
    }

    /// `working` / `blocked` are cleared when the process exits or a prompt returns.
    var isTransient: Bool { state == .working || state == .blocked }

    /// States that ask for the user's attention and stay until viewed.
    var isAttention: Bool { state == .blocked || state == .done || state == .error }
}

/// Category of an attention request handed to the coordinator (notification, badge, ...).
enum AgentAttentionKind: Equatable, Sendable, Codable {
    case done
    case error
    case blocked
    case longCommand
}

/// A one-shot "tell the user" request. The coordinator decides whether to suppress it
/// (the pane is focused, rate limits, user preferences, ...).
struct AgentAttentionRequest: Equatable, Sendable, Codable {
    var kind: AgentAttentionKind
    var title: String
    var body: String?
    /// Structured details for `longCommand` so the coordinator can format a
    /// localized body instead of the engine's English placeholder.
    var exitCode: Int32?
    var duration: TimeInterval?

    init(kind: AgentAttentionKind, title: String, body: String? = nil, exitCode: Int32? = nil, duration: TimeInterval? = nil) {
        self.kind = kind
        self.title = title
        self.body = body
        self.exitCode = exitCode
        self.duration = duration
    }
}

/// The process currently in the foreground of a pane, as read from
/// `proc_pidpath` + `KERN_PROCARGS2`. Only the environment variables used for
/// identification are kept (never the whole environment).
struct ForegroundProcessSnapshot: Equatable, Sendable, Codable {
    var pid: Int32
    /// Executable basename, e.g. "node", "claude", "python3.12".
    var name: String
    var executablePath: String
    /// Full argv, including argv[0] as invoked.
    var arguments: [String]
    /// Exact `key=value` pairs used by `ProgramCatalog.identify`, e.g. `CLAUDECODE=1`.
    var environmentMarkers: [String: String]

    init(pid: Int32,
         name: String,
         executablePath: String,
         arguments: [String],
         environmentMarkers: [String: String]) {
        self.pid = pid
        self.name = name
        self.executablePath = executablePath
        self.arguments = arguments
        self.environmentMarkers = environmentMarkers
    }
}

/// One OSC 7501 report, already parsed (`state=…:app=…:id=…` pairs decoded).
struct ProgramStatusReport: Equatable, Sendable, Codable {
    /// `true` for `state=clear`.
    var isClear: Bool
    /// `nil` when `isClear`.
    var state: AgentState?
    /// Record id; `""` is the root record (the one and only record this engine tracks).
    var id: String
    var kind: AgentBlockedKind?
    var progress: Double?
    var app: String?
    var title: String?
    var message: String?

    init(isClear: Bool = false,
         state: AgentState? = nil,
         id: String = "",
         kind: AgentBlockedKind? = nil,
         progress: Double? = nil,
         app: String? = nil,
         title: String? = nil,
         message: String? = nil) {
        self.isClear = isClear
        self.state = state
        self.id = id
        self.kind = kind
        self.progress = progress
        self.app = app
        self.title = title
        self.message = message
    }

    /// Convenience for `state=clear`.
    static let clear = ProgramStatusReport(isClear: true)
}

/// OSC 9;4 progress report (as surfaced by libghostty's `PROGRESS_REPORT` action),
/// mapped onto the root record unless OSC 7501 reports are already in use.
enum ProgressReportState: Equatable, Sendable, Codable {
    /// Remove the progress state.
    case remove
    /// Set the progress to a percentage (0...100).
    case set(Double)
    /// Progress reported in the error state (no percentage carried).
    case error
    /// Indeterminate progress (no percentage).
    case indeterminate
    /// Suspend progress reporting; nothing changes until a new report arrives.
    case pause
}
