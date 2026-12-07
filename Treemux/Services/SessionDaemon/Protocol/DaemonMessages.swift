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
    /// Optional current `SSH_AUTH_SOCK` from the GUI so a long-lived daemon
    /// can refresh its agent socket for SSH relays without a restart.
    var sshAuthSock: String?

    init(
        protocolVersion: Int,
        clientVersion: String,
        pid: Int32,
        uid: UInt32,
        client: String,
        sshAuthSock: String? = nil
    ) {
        self.protocolVersion = protocolVersion
        self.clientVersion = clientVersion
        self.pid = pid
        self.uid = uid
        self.client = client
        self.sshAuthSock = sshAuthSock
    }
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

    /// `DaemonSpawnBackend.transportRelay`: the daemon does not open a PTY but
    /// runs `relayCommand` — an ssh client whose remote end is
    /// `treemux-helper attach --relay` speaking the frame protocol on stdio
    /// (Treemux Server on a remote host, handoff §5 W1). Nil / absent = PTY.
    var transport: String?
    /// Full argv of the relay process (relay transport only).
    var relayCommand: [String]?
    /// One-shot `ssh <host> treemux-helper kill <id>` used to terminate the
    /// remote session when the relay link is down (relay transport only).
    var relayKillCommand: [String]?

    static let transportRelay = "ssh-relay"

    init(
        executable: String, arguments: [String], environment: [String: String],
        workingDirectory: String?, displayName: String,
        transport: String? = nil, relayCommand: [String]? = nil, relayKillCommand: [String]? = nil
    ) {
        self.executable = executable
        self.arguments = arguments
        self.environment = environment
        self.workingDirectory = workingDirectory
        self.displayName = displayName
        self.transport = transport
        self.relayCommand = relayCommand
        self.relayKillCommand = relayKillCommand
    }

    var isRelay: Bool { transport == Self.transportRelay && relayCommand != nil }

    /// Compact copy for `SessionSummary` broadcasts: omits the large `environment`
    /// dictionary (3–6 KiB per session) which no `SESSIONS` consumer reads, while
    /// preserving full wire compatibility (`"environment": {}`).
    var summaryCopy: DaemonSpawnBackend {
        guard !environment.isEmpty else { return self }
        var copy = self
        copy.environment = [:]
        return copy
    }

    /// `RemoteRelay.sessionPlaceholder` (`{session}`) in the relay commands is
    /// replaced by the daemon with the session's UUID, so the local and the
    /// remote session ids match (KILL through the relay targets its own session).
    static let relaySessionPlaceholder = "{session}"

    static func substitute(_ command: [String], sessionID: UUID) -> [String] {
        command.map { $0.replacingOccurrences(of: relaySessionPlaceholder, with: sessionID.uuidString) }
    }

    func relayCommand(resolving sessionID: UUID) -> [String]? {
        relayCommand.map { DaemonSpawnBackend.substitute($0, sessionID: sessionID) }
    }

    func relayKillCommand(resolving sessionID: UUID) -> [String]? {
        relayKillCommand.map { DaemonSpawnBackend.substitute($0, sessionID: sessionID) }
    }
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
    /// Optional previous ghost session ID superseded by this spawn so the
    /// daemon can discard the consumed ghost record immediately.
    var replacesSessionID: UUID?

    init(
        sessionID: UUID? = nil,
        backend: DaemonSpawnBackend,
        binding: DaemonSessionBinding? = nil,
        rows: UInt16,
        cols: UInt16,
        replacesSessionID: UUID? = nil
    ) {
        self.sessionID = sessionID
        self.backend = backend
        self.binding = binding
        self.rows = rows
        self.cols = cols
        self.replacesSessionID = replacesSessionID
    }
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
    /// Relay clients set this to `true` so the remote server forwards session
    /// activity events (`programStatus`, `foregroundChanged`) over the attach stream.
    var forwardEvents: Bool?

    init(
        sessionID: UUID,
        rows: UInt16,
        cols: UInt16,
        binding: DaemonSessionBinding?,
        forwardEvents: Bool? = nil
    ) {
        self.sessionID = sessionID
        self.rows = rows
        self.cols = cols
        self.binding = binding
        self.forwardEvents = forwardEvents
    }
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
    /// Relay transport only: the link to the remote server changed
    /// (`state`: `connecting` / `connected` / `disconnected`).
    case relayStateChanged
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
    static let sourceOSC7577 = "osc7577"
    static let sourceDetect = "detect"

    var argv: [String]
    var workingDirectory: String?
    /// Program identifier from the trust or detect rule (`pi`, `claude`, `lazygit`, …).
    var app: String?
    /// Origin of this resume record (`"osc7577"` or `"detect"`). Absent in legacy records.
    var source: String?

    init(argv: [String], workingDirectory: String?, app: String?, source: String? = nil) {
        self.argv = argv
        self.workingDirectory = workingDirectory
        self.app = app
        self.source = source
    }
}

/// `SESSIONS` — reply to `LIST`.
struct SessionsMessage: Codable, Equatable, Sendable {
    var sessions: [SessionSummary]
}

/// `KILL` — terminate a session.
struct KillMessage: Codable, Equatable, Sendable {
    var sessionID: UUID
}

/// `STOP` — shut the server down (every alive session ends). With `ifIdle`
/// the server only goes when nothing uses it — no alive session and no other
/// control client — and refuses with `in_use` otherwise, so a GUI that quits
/// can ask for a clean exit without ending what the user left running.
struct StopMessage: Codable, Equatable, Sendable {
    var ifIdle: Bool

    init(ifIdle: Bool = false) {
        self.ifIdle = ifIdle
    }
}

// MARK: - Liveness

/// `PING`
struct PingMessage: Codable, Equatable, Sendable {}

/// `PONG`
struct PongMessage: Codable, Equatable, Sendable {}

/// `WAKE` — sent by the GUI after macOS wakes from sleep or network connectivity
/// recovers, prompting the daemon to probe or reconnect SSH relays immediately.
struct WakeMessage: Codable, Equatable, Sendable {}

// MARK: - VT Screen Capture & Input Injection (P2-1)

/// `CAPTURE` — requests plain screen (and optional scrollback) text from the server VT.
struct CaptureMessage: Codable, Equatable, Sendable {
    var sessionID: UUID
    var includeScrollback: Bool
    var maxLines: Int?

    init(sessionID: UUID, includeScrollback: Bool = false, maxLines: Int? = nil) {
        self.sessionID = sessionID
        self.includeScrollback = includeScrollback
        self.maxLines = maxLines
    }
}

/// `CAPTURED` — reply to `CAPTURE`.
struct CapturedMessage: Codable, Equatable, Sendable {
    var sessionID: UUID
    var text: String
    var rows: UInt16
    var cols: UInt16
    var inAlternateScreen: Bool
}

/// `SEND_INPUT` — injects raw bytes (Base64) into a running session without attaching.
struct SendInputMessage: Codable, Equatable, Sendable {
    var sessionID: UUID
    var dataBase64: String
}

// MARK: - Cross-Host Tooling over Single-Host Tunnel (P2-4)

/// `FORWARD_OPEN` — opens a TCP or Unix domain connection from the server side.
struct ForwardOpenMessage: Codable, Equatable, Sendable {
    var channelID: UInt32
    var targetHost: String?
    var targetPort: UInt16?
    var unixSocketPath: String?
}

/// `FORWARD_OPENED` — reply to `FORWARD_OPEN`.
struct ForwardOpenedMessage: Codable, Equatable, Sendable {
    var channelID: UInt32
    var ok: Bool
    var error: String?
}

/// `FORWARD_DATA` — bidirectional payload chunk for an active forwarded stream.
struct ForwardDataMessage: Codable, Equatable, Sendable {
    var channelID: UInt32
    var dataBase64: String
}

/// `FORWARD_CLOSE` — closes one side of a forwarded stream.
struct ForwardCloseMessage: Codable, Equatable, Sendable {
    var channelID: UInt32
    var reason: String?
}

/// `OPEN_REQUEST` — asks the attached local GUI to open a URL or remote file.
struct OpenRequestMessage: Codable, Equatable, Sendable {
    /// `"url"` | `"file"`
    var kind: String
    var target: String
    var host: String?
    var sourceSessionID: UUID?
}

/// `FILE_TRANSFER_BEGIN` — starts an atomic upload or download over the server protocol.
struct FileTransferBeginMessage: Codable, Equatable, Sendable {
    var transferID: UUID
    /// `"upload"` (client -> server) | `"download"` (server -> client)
    var direction: String
    var remotePath: String
    var permissions: UInt16?
    var expectedBytes: UInt64?
}

/// `FILE_TRANSFER_CHUNK` — one sequential chunk of a file transfer.
struct FileTransferChunkMessage: Codable, Equatable, Sendable {
    var transferID: UUID
    var offset: UInt64
    var dataBase64: String
}

/// `FILE_TRANSFER_END` — finalizes an upload or download and verifies SHA-256.
struct FileTransferEndMessage: Codable, Equatable, Sendable {
    var transferID: UUID
    var sha256: String?
}

/// `FILE_TRANSFER_ACK` — server acknowledgement for begin / end / failure.
struct FileTransferAckMessage: Codable, Equatable, Sendable {
    var transferID: UUID
    var ok: Bool
    var totalBytes: UInt64?
    var permissions: UInt16?
    var sha256: String?
    var error: String?
}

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
