//
//  DaemonMessages.swift
//  Treemux
//
//  JSON payloads of the daemon control frames. Keys are camelCase, dates use
//  the encoder's default strategy, durations are `Double` seconds.
//
//  This file is shared by the GUI app, the `treemux-helper` executable and the
//  test bundle. It must stay free of UI frameworks and of any other app code.
//

import Foundation

// MARK: - Handshake

/// `HELLO` — first frame of every connection.
struct HelloMessage: Codable, Equatable, Sendable {
    var protocolVersion: Int
    var clientVersion: String
    var pid: Int32
    var uid: UInt32
    /// `"gui"` | `"attach"` | `"cli"`
    var client: String
}

/// `HELLO_ACK` — sent by the server once the protocol version is accepted.
struct HelloAckMessage: Codable, Equatable, Sendable {
    var protocolVersion: Int
    var serverVersion: String
    var serverPID: Int32
    /// e.g. `["program-status", "program-resume", "replay-v1"]`
    var features: [String]
}

/// `ERROR` — protocol or request failure.
struct ErrorMessage: Codable, Equatable, Sendable {
    var code: String
    var message: String
}

// MARK: - Session creation

/// Description of how to create a session. Mirrors the GUI's backend
/// configuration; the environment is passed in full by the GUI.
struct DaemonSpawnBackend: Codable, Equatable, Hashable, Sendable {
    var executable: String
    var arguments: [String]
    var environment: [String: String]
    var workingDirectory: String?
    var displayName: String
}

/// Where a session is displayed in the GUI.
struct DaemonSessionBinding: Codable, Equatable, Hashable, Sendable {
    var workspaceID: UUID
    var worktreePath: String
    var tabID: UUID
    var paneID: UUID
}

/// `SPAWN` — create a session (optionally with a caller-chosen ID).
struct SpawnMessage: Codable, Equatable, Sendable {
    var sessionID: UUID?
    var backend: DaemonSpawnBackend
    var binding: DaemonSessionBinding?
    var rows: UInt16
    var cols: UInt16
}

/// `SPAWNED` — reply to `SPAWN`.
struct SpawnedMessage: Codable, Equatable, Sendable {
    var sessionID: UUID
    var pid: Int32
}

// MARK: - Attach / replay

/// `ATTACH` — attach a client to a session.
struct AttachMessage: Codable, Equatable, Sendable {
    var sessionID: UUID
    var rows: UInt16
    var cols: UInt16
    var binding: DaemonSessionBinding?
}

/// Session metadata tracked by the daemon.
struct DaemonSessionMeta: Codable, Equatable, Sendable {
    var title: String?
    var workingDirectory: String?
    var programStatus: ProgramStatusSnapshot?
    var foregroundName: String?
}

/// `ATTACHING` — sent before the replay byte stream.
struct AttachingMessage: Codable, Equatable, Sendable {
    var sessionID: UUID
    var replayBytes: UInt64
    var rows: UInt16
    var cols: UInt16
    var alive: Bool
    var exitCode: Int32?
    var meta: DaemonSessionMeta
}

/// Kinds of daemon-side events (`EVENT` frames).
enum DaemonEventType: String, Codable, Sendable {
    case bell
    case notify
    case commandFinished
    case promptStarted
    case programStatus
    case programResume
    case foregroundChanged
    case exited
}

/// `EVENT` — one daemon-side event. Only the fields relevant to `type` are set.
struct DaemonEventMessage: Codable, Equatable, Sendable {
    var type: DaemonEventType
    var timestamp: Date
    /// Session the event belongs to (every event the daemon emits is scoped).
    var sessionID: UUID?
    var title: String?
    var body: String?
    var exitCode: Int32?
    var duration: Double?
    var state: String?
    var app: String?
    var kind: String?
    var progress: Double?
    var message: String?
    var foregroundPID: Int32?
    var foregroundName: String?
    /// True for events that happened while no client was attached and are
    /// being re-delivered after an attach ("while you were away").
    var pending: Bool?
    /// Full record tree for `programStatus` events.
    var programStatus: ProgramStatusSnapshot?
}

/// `REPLAY_END` — marks the switch from replay to live output.
struct ReplayEndMessage: Codable, Equatable, Sendable {
    var pendingEvents: [DaemonEventMessage]
}

// MARK: - Data path

/// `RESIZE` — client-side terminal size.
struct ResizeMessage: Codable, Equatable, Sendable {
    var rows: UInt16
    var cols: UInt16
}

/// `META` — GUI writes back titles / cwd observed by libghostty.
struct MetaMessage: Codable, Equatable, Sendable {
    var sessionID: UUID
    var title: String?
    var workingDirectory: String?
}

/// `DETACH` — client leaves; the session keeps running.
struct DetachMessage: Codable, Equatable, Sendable {}

// MARK: - Enumeration / termination

/// `LIST` — enumerate sessions.
struct ListMessage: Codable, Equatable, Sendable {}

/// One entry of `SESSIONS`.
struct SessionSummary: Codable, Equatable, Identifiable, Sendable {
    var id: UUID { sessionID }

    var sessionID: UUID
    var alive: Bool
    var exitCode: Int32?
    var title: String?
    var workingDirectory: String?
    var backend: DaemonSpawnBackend
    var binding: DaemonSessionBinding?
    var attachedClients: Int
    var createdAt: Date
    var lastActivityAt: Date
    var pendingEventCount: Int
    var programStatus: ProgramStatusSnapshot?
    /// Trust-evaluated OSC 7577 resume command (e.g. `pi --session <uuid>`),
    /// present once the program reported it; used to revive agent sessions
    /// after the daemon or the machine restarted.
    var resume: DaemonResumeRecord?
}

/// A verified program-resume command recorded for a session.
struct DaemonResumeRecord: Codable, Equatable, Hashable, Sendable {
    var argv: [String]
    var workingDirectory: String?
    /// Program identifier from the trust rule (`pi`, `claude`, …).
    var app: String?
}

/// `SESSIONS` — reply to `LIST`.
struct SessionsMessage: Codable, Equatable, Sendable {
    var sessions: [SessionSummary]
}

/// `KILL` — terminate a session.
struct KillMessage: Codable, Equatable, Sendable {
    var sessionID: UUID
}

// MARK: - Liveness

/// `PING`
struct PingMessage: Codable, Equatable, Sendable {}

/// `PONG`
struct PongMessage: Codable, Equatable, Sendable {}

// MARK: - Coding

enum DaemonMessageCoding {
    /// Shared JSON encoder: camelCase keys, default date strategy, sorted keys for stable output.
    static let encoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return encoder
    }()

    /// Shared JSON decoder (default strategies, matching `encoder`).
    static let decoder = JSONDecoder()

    static func encode<T: Encodable>(_ value: T) throws -> Data {
        try encoder.encode(value)
    }

    static func decode<T: Decodable>(_ type: T.Type, from data: Data) throws -> T {
        try decoder.decode(type, from: data)
    }
}
