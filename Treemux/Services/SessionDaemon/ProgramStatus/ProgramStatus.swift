//
//  ProgramStatus.swift
//  Treemux
//
//  Consumer model for the OSC 7501 Program Status Protocol
//  (`OSC 7501 ; key=value:key=value ST`), plus the OSC 9;4 progress mapping.
//
//  Reports are untrusted input: every limit from the spec is enforced and any
//  violation discards the whole report. Nothing here touches the clock — the
//  caller passes `Date` values in.
//
//  This file is shared by the GUI app, the `treemux-helper` executable and the
//  test bundle. It must stay free of UI frameworks and of any other app code.
//

import Foundation

/// Program self-reported state (OSC 7501 `state=` values).
enum AgentState: String, Codable, Equatable, Sendable {
    case idle
    case working
    case blocked
    case done
    case error
}

/// Why a program is blocked (OSC 7501 `kind=` values; only valid for `blocked`).
enum AgentBlockedKind: String, Codable, Equatable, Sendable {
    case permission
    case question
    case auth
}

/// One parsed OSC 7501 report. `isClear` is `true` for `state=clear` (the
/// record `id` and all of its descendants must be removed); in that case
/// `state` is `nil`.
struct ProgramStatusReport: Equatable, Sendable, Codable {
    var isClear: Bool
    var state: AgentState?
    /// Record path `"segment(/segment)*"`; empty for the root record.
    var id: String = ""
    var kind: AgentBlockedKind?
    /// 0...100, `nil` = unknown.
    var progress: Double?
    /// Stable program identifier (`claude-code`, `codex`, `pi`, …).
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

    /// `true` when the report addresses the root record.
    var isRoot: Bool { id.isEmpty }
}

/// One entry of the per-terminal record tree. `state` is never `nil` for
/// records produced by `ProgramStatusTracker`; the optional purely mirrors
/// `ProgramStatusReport` so the two types stay drop-in compatible.
struct ProgramStatusRecord: Codable, Equatable, Sendable {
    var state: AgentState?
    var id: String = ""
    var kind: AgentBlockedKind?
    var progress: Double?
    var app: String?
    var title: String?
    var message: String?
    /// When the record entered its current state.
    var since: Date
    var children: [String: ProgramStatusRecord] = [:]
}

/// Flattened view of a record tree: root first (if any), then the remaining
/// records sorted by `id`. The hierarchy is encoded in `id`; `children` is left
/// empty on tracker-produced snapshots.
struct ProgramStatusSnapshot: Codable, Equatable, Sendable {
    var records: [ProgramStatusRecord]
}

// MARK: - Parser

enum ProgramStatusParser {

    static let maxReportBytes = 4096
    static let maxMessageBytes = 2048
    static let maxTitleBytes = 192
    static let maxAppLength = 32
    static let maxIDLength = 128
    static let maxIDSegmentLength = 32
    static let maxIDDepth = 8

    /// Feature-detection reply. Must reach the PTY before the DA1 response.
    static let probeReply = Data("\u{1B}]7501;?:states=idle,working,done,blocked,error:kinds=permission,question,auth\u{1B}\\".utf8)

    /// `true` when `payload` is exactly the probe body (`?`), i.e. the bytes
    /// between `7501;` and the terminator.
    static func isProbe(_ payload: Data) -> Bool {
        payload.count == 1 && payload[payload.startIndex] == 0x3F
    }

    /// Parses the `key=value:key=value` pairs that follow `7501;`.
    ///
    /// Returns `nil` for malformed, oversized or unknown-state reports so the
    /// whole report is ignored. Unknown keys are skipped (forward compatible);
    /// `kind` on a non-`blocked` state is ignored rather than rejected.
    static func parse(payload: Data) -> ProgramStatusReport? {
        guard !payload.isEmpty, payload.count <= maxReportBytes,
              let text = String(data: payload, encoding: .utf8) else { return nil }

        var fields: [String: String] = [:]
        for pair in text.split(separator: ":", omittingEmptySubsequences: false) {
            guard let equals = pair.firstIndex(of: "=") else { return nil }
            let key = pair[pair.startIndex..<equals]
            guard !key.isEmpty, fields[String(key)] == nil else { return nil }
            fields[String(key)] = String(pair[pair.index(after: equals)...])
        }

        guard let rawState = fields["state"] else { return nil }
        guard let id = parseID(fields["id"]) else { return nil }

        if rawState == "clear" {
            return ProgramStatusReport(isClear: true, state: nil, id: id)
        }
        guard let state = AgentState(rawValue: rawState) else { return nil }

        var app: String?
        if let rawApp = fields["app"] {
            guard isValidIdentifier(rawApp, maxLength: maxAppLength) else { return nil }
            app = rawApp
        }

        var kind: AgentBlockedKind?
        if let rawKind = fields["kind"], state == .blocked {
            guard let parsed = AgentBlockedKind(rawValue: rawKind) else { return nil }
            kind = parsed
        }

        var progress: Double?
        if let rawProgress = fields["progress"] {
            guard let parsed = Double(rawProgress), parsed.isFinite, (0...100).contains(parsed) else { return nil }
            progress = parsed
        }

        let title: String?
        let message: String?
        do {
            title = try decodeTextField(fields["title"], limit: maxTitleBytes)
            message = try decodeTextField(fields["msg"], limit: maxMessageBytes)
        } catch {
            return nil
        }

        return ProgramStatusReport(isClear: false, state: state, id: id, kind: kind,
                                   progress: progress, app: app, title: title, message: message)
    }

    // MARK: Private helpers

    /// Validates `segment(/segment)*`, each segment `[A-Za-z0-9_.+-]{1,32}`.
    private static func parseID(_ raw: String?) -> String? {
        guard let raw, !raw.isEmpty else { return "" }
        guard raw.count <= maxIDLength else { return nil }
        let segments = raw.split(separator: "/", omittingEmptySubsequences: false)
        guard segments.count <= maxIDDepth else { return nil }
        for segment in segments where !isValidIdentifier(segment, maxLength: maxIDSegmentLength) {
            return nil
        }
        return raw
    }

    private static func isValidIdentifier<S: StringProtocol>(_ value: S, maxLength: Int) -> Bool {
        guard !value.isEmpty, value.count <= maxLength else { return false }
        for scalar in value.unicodeScalars {
            switch scalar {
            case "A"..."Z", "a"..."z", "0"..."9", "_", ".", "+", "-":
                continue
            default:
                return false
            }
        }
        return true
    }

    private struct FieldError: Error {}

    /// Base64-decodes a text field and enforces the decoded size limit and the
    /// "no control characters" rule. Throws on violation so the caller discards
    /// the whole report.
    private static func decodeTextField(_ raw: String?, limit: Int) throws -> String? {
        guard let raw, !raw.isEmpty else { return nil }
        guard let bytes = decodeBase64(raw) else { throw FieldError() }
        guard bytes.count <= limit, let text = String(data: bytes, encoding: .utf8) else {
            throw FieldError()
        }
        for scalar in text.unicodeScalars {
            let value = scalar.value
            let isControl = value < 0x20 || value == 0x7F || (0x80...0x9F).contains(value)
                || scalar == "\u{2028}" || scalar == "\u{2029}"
            if isControl { throw FieldError() }
        }
        return text
    }

    /// Standard base64 with or without padding.
    static func decodeBase64(_ text: String) -> Data? {
        var padded = text
        let remainder = text.count % 4
        if remainder == 2 {
            padded += "=="
        } else if remainder == 3 {
            padded += "="
        } else if remainder == 1 {
            return nil
        }
        return Data(base64Encoded: padded)
    }
}

// MARK: - Tracker

/// Maintains the per-terminal record tree: a root record plus children keyed
/// by `id` path. Each report replaces its record wholesale (except `since`,
/// which is kept while the state is unchanged); `clear` removes a record and
/// its descendants; at most 256 records are kept. `working` / `blocked`
/// records are dropped on prompt start and process exit (`idle` too);
/// `done` / `error` survive.
struct ProgramStatusTracker: Sendable {

    static let maxRecords = 256

    private(set) var root: ProgramStatusRecord?
    private(set) var children: [String: ProgramStatusRecord] = [:]
    /// `false` once any OSC 7501 report was seen; OSC 9;4 progress is only
    /// mapped to the root record while this is `true`.
    private(set) var mapsProgressReports = true

    var recordCount: Int { (root == nil ? 0 : 1) + children.count }

    /// Applies a parsed report.
    mutating func apply(_ report: ProgramStatusReport, at now: Date) {
        mapsProgressReports = false

        if report.isClear {
            if report.isRoot {
                root = nil
                children.removeAll()
            } else {
                let prefix = report.id + "/"
                children = children.filter { $0.key != report.id && !$0.key.hasPrefix(prefix) }
            }
            return
        }

        guard let state = report.state else { return }
        let previous = report.isRoot ? root : children[report.id]
        let since = previous?.state == state ? previous?.since ?? now : now
        let record = ProgramStatusRecord(state: state, id: report.id, kind: state == .blocked ? report.kind : nil,
                                         progress: report.progress, app: report.app, title: report.title,
                                         message: report.message, since: since)
        if report.isRoot {
            root = record
        } else {
            if previous == nil, recordCount >= Self.maxRecords { return }
            children[report.id] = record
        }
    }

    /// Maps an OSC 9;4 progress report onto the root `working` record while no
    /// OSC 7501 report has been seen. `percent` is 0...100 or `nil` when
    /// indeterminate.
    mutating func progressReport(state percent: Double?, at now: Date) {
        guard mapsProgressReports else { return }
        let value: Double?
        if let percent, percent.isFinite {
            value = min(max(percent, 0), 100)
        } else {
            value = nil
        }
        if let current = root, current.state == .working, current.app == nil {
            root?.progress = value
            return
        }
        root = ProgramStatusRecord(state: .working, id: "", kind: nil, progress: value, app: nil,
                                   title: nil, message: nil, since: now)
    }

    /// OSC 9;4 with state 2: maps a progress error onto the root `error` record
    /// while no OSC 7501 report has been seen, preserving any reported percentage.
    mutating func progressError(state percent: Double?, at now: Date) {
        guard mapsProgressReports else { return }
        let value: Double?
        if let percent, percent.isFinite {
            value = min(max(percent, 0), 100)
        } else {
            value = nil
        }
        let since = (root?.state == .error && root?.app == nil) ? (root?.since ?? now) : now
        root = ProgramStatusRecord(state: .error, id: "", kind: nil, progress: value, app: nil,
                                   title: nil, message: "Progress report: error", since: since)
    }

    /// OSC 9;4 with state 0: removes the progress-derived root record.
    mutating func progressCleared(at now: Date) {
        guard mapsProgressReports, let current = root, current.app == nil else { return }
        root = nil
    }

    /// Replaces the tracked record tree with an authoritative remote snapshot
    /// (used by relay sessions when syncing `ATTACHING.meta.programStatus` or
    /// forwarded `programStatus` events from the remote server).
    /// Returns `true` when the semantic content differs from the previous one
    /// (ignoring clock/timestamp drift in `since` between remote and local parsing).
    @discardableResult
    mutating func replace(with snapshot: ProgramStatusSnapshot?) -> Bool {
        let before = self.snapshot()
        guard !Self.semanticallyEqual(before, snapshot) else { return false }
        root = nil
        children.removeAll()
        if let snapshot {
            for record in snapshot.records {
                if record.id.isEmpty {
                    root = record
                } else if recordCount < Self.maxRecords {
                    children[record.id] = record
                }
            }
            if root?.app != nil || !children.isEmpty {
                mapsProgressReports = false
            }
        }
        return true
    }

    private static func semanticallyEqual(_ lhs: ProgramStatusSnapshot?, _ rhs: ProgramStatusSnapshot?) -> Bool {
        switch (lhs, rhs) {
        case (nil, nil):
            return true
        case let (a?, b?):
            guard a.records.count == b.records.count else { return false }
            for (r1, r2) in zip(a.records, b.records) {
                if r1.id != r2.id
                    || r1.state != r2.state
                    || r1.kind != r2.kind
                    || r1.progress != r2.progress
                    || r1.app != r2.app
                    || r1.title != r2.title
                    || r1.message != r2.message {
                    return false
                }
            }
            return true
        default:
            return false
        }
    }

    /// OSC 133;A — a new prompt started: drop `working` / `blocked` / `idle`.
    /// Returns `true` when at least one record was removed.
    @discardableResult
    mutating func promptStarted(at now: Date) -> Bool {
        dropTransientRecords()
    }

    /// The foreground process exited: drop `working` / `blocked` / `idle`.
    @discardableResult
    mutating func processExited(at now: Date) -> Bool {
        dropTransientRecords()
    }

    /// `nil` when there is no record at all.
    func snapshot() -> ProgramStatusSnapshot? {
        guard root != nil || !children.isEmpty else { return nil }
        var records: [ProgramStatusRecord] = []
        if let root { records.append(root) }
        records.append(contentsOf: children.sorted { $0.key < $1.key }.map(\.value))
        return ProgramStatusSnapshot(records: records)
    }

    @discardableResult
    private mutating func dropTransientRecords() -> Bool {
        func isTransient(_ record: ProgramStatusRecord) -> Bool {
            record.state == .working || record.state == .blocked || record.state == .idle
        }
        var changed = false
        if let current = root, isTransient(current) {
            root = nil
            changed = true
        }
        if !children.isEmpty {
            let before = children.count
            children = children.filter { !isTransient($0.value) }
            if children.count != before { changed = true }
        }
        return changed
    }
}

extension ProgramStatusSnapshot {

    /// `app` of `record`, falling back to the nearest ancestor that declares
    /// one (child records inherit `app` from their closest ancestor).
    func effectiveApp(for record: ProgramStatusRecord) -> String? {
        if let app = record.app { return app }
        var path = Substring(record.id)
        while let slash = path.lastIndex(of: "/") {
            path = path[..<slash]
            if let parent = records.first(where: { $0.id == String(path) }), let app = parent.app {
                return app
            }
        }
        return records.first(where: { $0.id.isEmpty })?.app
    }
}
