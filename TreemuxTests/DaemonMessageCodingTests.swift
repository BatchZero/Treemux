//
//  DaemonMessageCodingTests.swift
//  TreemuxTests
//

import XCTest
@testable import Treemux

final class DaemonMessageCodingTests: XCTestCase {

    private let sessionID = UUID(uuidString: "11111111-2222-3333-4444-555555555555")!
    private let paneID = UUID(uuidString: "AAAAAAAA-BBBB-CCCC-DDDD-EEEEEEEEEEEE")!
    private let date = Date(timeIntervalSince1970: 1_700_000_000)
    private let date2 = Date(timeIntervalSince1970: 1_700_000_500.25)

    private func roundTrip<T: Codable & Equatable>(_ value: T, file: StaticString = #filePath, line: UInt = #line) throws {
        let data = try DaemonMessageCoding.encode(value)
        let decoded = try DaemonMessageCoding.decode(T.self, from: data)
        XCTAssertEqual(decoded, value, file: file, line: line)
    }

    private func jsonObject(_ value: some Encodable) throws -> [String: Any] {
        let data = try DaemonMessageCoding.encode(value)
        return try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    // MARK: - Handshake

    func testHelloRoundTrip() throws {
        let message = HelloMessage(protocolVersion: 1, clientVersion: "0.0.30", pid: 4242, uid: 501, client: "gui")
        try roundTrip(message)
        let json = try jsonObject(message)
        XCTAssertEqual(json["protocolVersion"] as? Int, 1)
        XCTAssertEqual(json["clientVersion"] as? String, "0.0.30")
        XCTAssertEqual(json["pid"] as? Int, 4242)
        XCTAssertEqual(json["uid"] as? Int, 501)
        XCTAssertNil(json["protocol_version"], "keys are camelCase, not snake_case")
    }

    func testHelloAckRoundTrip() throws {
        let message = HelloAckMessage(protocolVersion: 1, serverVersion: "0.0.30", serverPID: 1, features: ["program-status", "program-resume", "replay-v1"])
        try roundTrip(message)
        XCTAssertEqual(try jsonObject(message)["features"] as? [String], ["program-status", "program-resume", "replay-v1"])
    }

    func testErrorRoundTrip() throws {
        try roundTrip(ErrorMessage(code: "unknown_session", message: "No session with that id"))
    }

    // MARK: - Spawn

    func testSpawnBackendRoundTrip() throws {
        let backend = DaemonSpawnBackend(
            executable: "/bin/zsh",
            arguments: ["-l"],
            environment: ["TERM": "xterm-ghostty", "TERM_PROGRAM": "Treemux"],
            workingDirectory: "/Users/demo/project",
            displayName: "zsh"
        )
        try roundTrip(backend)
        XCTAssertNotEqual(backend, DaemonSpawnBackend(executable: "/bin/zsh", arguments: ["-l"], environment: [:], workingDirectory: nil, displayName: "zsh"))
    }

    func testSessionBindingRoundTrip() throws {
        let binding = DaemonSessionBinding(
            workspaceID: sessionID,
            worktreePath: "/Users/demo/project",
            tabID: paneID,
            paneID: UUID(uuidString: "00000000-0000-0000-0000-000000000001")!
        )
        try roundTrip(binding)
    }

    func testSpawnRoundTripWithAndWithoutID() throws {
        let backend = DaemonSpawnBackend(executable: "/bin/zsh", arguments: [], environment: [:], workingDirectory: nil, displayName: "zsh")
        try roundTrip(SpawnMessage(sessionID: sessionID, backend: backend, binding: nil, rows: 24, cols: 80))
        try roundTrip(SpawnMessage(sessionID: nil, backend: backend, binding: nil, rows: 0, cols: 0))
        let json = try jsonObject(SpawnMessage(sessionID: nil, backend: backend, binding: nil, rows: 24, cols: 80))
        XCTAssertNil(json["sessionID"], "nil optionals are omitted")
        XCTAssertNotNil(json["backend"])
    }

    func testSpawnedRoundTrip() throws {
        try roundTrip(SpawnedMessage(sessionID: sessionID, pid: 12345))
    }

    // MARK: - Attach

    func testAttachRoundTrip() throws {
        try roundTrip(AttachMessage(sessionID: sessionID, rows: 48, cols: 160, binding: nil))
    }

    func testAttachingRoundTrip() throws {
        let snapshot = ProgramStatusSnapshot(records: [
            ProgramStatusRecord(state: .working, id: "", kind: nil, progress: 12.5, app: "pi", title: "π", message: "Thinking…", since: date),
        ])
        let meta = DaemonSessionMeta(title: "vim", workingDirectory: "/tmp", programStatus: snapshot, foregroundName: "node")
        try roundTrip(AttachingMessage(sessionID: sessionID, replayBytes: 1_024, rows: 24, cols: 80, alive: true, exitCode: nil, meta: meta))
        try roundTrip(AttachingMessage(sessionID: sessionID, replayBytes: 0, rows: 24, cols: 80, alive: false, exitCode: 127,
                                       meta: DaemonSessionMeta(title: nil, workingDirectory: nil, programStatus: nil, foregroundName: nil)))
    }

    func testReplayEndRoundTrip() throws {
        let events = [
            DaemonEventMessage(type: .bell, timestamp: date),
            DaemonEventMessage(type: .notify, timestamp: date, title: "Done", body: "Task finished"),
            DaemonEventMessage(type: .commandFinished, timestamp: date2, exitCode: 0, duration: 12.5),
            DaemonEventMessage(type: .programStatus, timestamp: date, state: "working", app: "claude-code", progress: 40),
            DaemonEventMessage(type: .programResume, timestamp: date, app: "pi", message: "--session"),
            DaemonEventMessage(type: .foregroundChanged, timestamp: date, foregroundPID: 77, foregroundName: "codex"),
            DaemonEventMessage(type: .exited, timestamp: date, exitCode: 130),
            DaemonEventMessage(type: .promptStarted, timestamp: date),
        ]
        try roundTrip(ReplayEndMessage(pendingEvents: events))
        try roundTrip(ReplayEndMessage(pendingEvents: []))
    }

    // MARK: - Events

    func testDaemonEventMessageWithNilOptionalsOmitsKeys() throws {
        let message = DaemonEventMessage(type: .bell, timestamp: date)
        try roundTrip(message)
        let json = try jsonObject(message)
        XCTAssertEqual(json["type"] as? String, "bell")
        XCTAssertEqual(json["timestamp"] as? Double, date.timeIntervalSinceReferenceDate, "dates use the default (double) strategy")
        for key in ["title", "body", "exitCode", "duration", "state", "app", "kind", "progress", "message", "foregroundPID", "foregroundName"] {
            XCTAssertNil(json[key], "\(key) must be omitted when nil")
        }
    }

    func testDaemonEventTypeRawValues() throws {
        for (type, raw) in [("bell", DaemonEventType.bell), ("notify", .notify), ("commandFinished", .commandFinished),
                            ("promptStarted", .promptStarted), ("programStatus", .programStatus), ("programResume", .programResume),
                            ("foregroundChanged", .foregroundChanged), ("exited", .exited)] {
            XCTAssertEqual(type, raw.rawValue)
            XCTAssertEqual(try DaemonMessageCoding.decode(DaemonEventType.self, from: Data("\"\(type)\"".utf8)), raw)
        }
    }

    // MARK: - Data path

    func testResizeMetaDetachRoundTrip() throws {
        try roundTrip(ResizeMessage(rows: 60, cols: 200))
        try roundTrip(MetaMessage(sessionID: sessionID, title: "nvim", workingDirectory: "/Users/demo"))
        try roundTrip(MetaMessage(sessionID: sessionID, title: nil, workingDirectory: nil))
        try roundTrip(DetachMessage())
        XCTAssertTrue(try jsonObject(DetachMessage()).isEmpty)
    }

    // MARK: - Sessions

    func testSessionSummaryRoundTrip() throws {
        let backend = DaemonSpawnBackend(executable: "/bin/zsh", arguments: ["-l"], environment: ["A": "b"], workingDirectory: "/tmp", displayName: "zsh")
        let summary = SessionSummary(
            sessionID: sessionID,
            alive: true,
            exitCode: nil,
            title: "✳ treemux",
            workingDirectory: "/Users/demo/code",
            backend: backend,
            binding: DaemonSessionBinding(workspaceID: sessionID, worktreePath: "/x", tabID: paneID, paneID: paneID),
            attachedClients: 2,
            createdAt: date,
            lastActivityAt: date2,
            pendingEventCount: 3,
            programStatus: ProgramStatusSnapshot(records: [
                ProgramStatusRecord(state: .done, id: "", kind: nil, progress: nil, app: "claude-code", title: nil, message: "Done", since: date),
            ])
        )
        try roundTrip(summary)
        XCTAssertEqual(summary.id, sessionID, "Identifiable id is the session id")
        let json = try jsonObject(summary)
        XCTAssertEqual(json["attachedClients"] as? Int, 2)
        XCTAssertEqual(json["pendingEventCount"] as? Int, 3)
        XCTAssertEqual(json["createdAt"] as? Double, date.timeIntervalSinceReferenceDate)
    }

    func testSessionsMessageRoundTrip() throws {
        try roundTrip(SessionsMessage(sessions: []))
        let summary = SessionSummary(
            sessionID: sessionID, alive: false, exitCode: 1, title: nil, workingDirectory: nil,
            backend: DaemonSpawnBackend(executable: "ssh", arguments: ["host"], environment: [:], workingDirectory: nil, displayName: "host"),
            binding: nil, attachedClients: 0, createdAt: date, lastActivityAt: date, pendingEventCount: 0, programStatus: nil
        )
        try roundTrip(SessionsMessage(sessions: [summary, summary]))
    }

    func testListAndKillRoundTrip() throws {
        try roundTrip(ListMessage())
        try roundTrip(KillMessage(sessionID: sessionID))
    }

    func testStopRoundTrip() throws {
        try roundTrip(StopMessage(ifIdle: false))
        try roundTrip(StopMessage(ifIdle: true))
        // The wire form spells the flag out, so an older peer never has to guess.
        XCTAssertEqual(try jsonObject(StopMessage(ifIdle: true))["ifIdle"] as? Bool, true)
    }

    // MARK: - Liveness

    func testPingPongRoundTrip() throws {
        try roundTrip(PingMessage())
        try roundTrip(PongMessage())
        XCTAssertTrue(try jsonObject(PingMessage()).isEmpty)
    }

    // MARK: - Coding errors

    func testDecodingRejectsWrongPayload() {
        // An empty struct ignores unknown keys, so use messages with required fields.
        XCTAssertThrowsError(try DaemonMessageCoding.decode(KillMessage.self, from: Data("{\"rows\":1}".utf8)), "missing sessionID")
        XCTAssertThrowsError(try DaemonMessageCoding.decode(ResizeMessage.self, from: Data("{\"rows\":\"a\"}".utf8)), "type mismatch")
        XCTAssertThrowsError(try DaemonMessageCoding.decode(ResizeMessage.self, from: Data("not json".utf8)))
        XCTAssertNoThrow(try DaemonMessageCoding.decode(PingMessage.self, from: Data("{}".utf8)))
    }

    func testEncoderSortsKeysForStableOutput() throws {
        let a = try DaemonMessageCoding.encode(ErrorMessage(code: "c", message: "m"))
        XCTAssertEqual(String(decoding: a, as: UTF8.self), "{\"code\":\"c\",\"message\":\"m\"}")
    }
}
