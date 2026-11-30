//
//  AttachDiagnosticsTests.swift
//  TreemuxTests
//

import XCTest
@testable import Treemux

final class AttachDiagnosticsTests: XCTestCase {
    private var temporaryDirectory: URL!

    override func setUpWithError() throws {
        temporaryDirectory = FileManager.default.temporaryDirectory
            .appendingPathComponent("attach-diag-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: temporaryDirectory, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: temporaryDirectory)
    }

    func testExitReasonLogValueRoundTrips() {
        let reasons: [AttachExitReason] = [
            .exited, .stdinEOF, .stdinError(5), .signal(15), .socketClosed, .socketError(54),
            .backlogOverflow, .writeError(9), .inputSendFailed, .pollError(22), .sessionGone,
            .rejected(code: "forbidden"), .failed("stdin is not a tty"),
        ]
        for reason in reasons {
            let parsed = AttachExitReason(logValue: reason.logValue)
            XCTAssertEqual(parsed, reason, "\(reason.logValue) must round-trip")
        }
    }

    func testUnknownLogValueIsKeptVerbatim() {
        let parsed = AttachExitReason(logValue: "something-new:42")
        XCTAssertEqual(parsed, .failed("something-new:42"))
        XCTAssertFalse(parsed.isSessionEnd)
    }

    func testOnlySessionEndsAreSessionEnds() {
        XCTAssertTrue(AttachExitReason.exited.isSessionEnd)
        XCTAssertTrue(AttachExitReason.sessionGone.isSessionEnd)
        XCTAssertFalse(AttachExitReason.stdinEOF.isSessionEnd)
        XCTAssertFalse(AttachExitReason.signal(15).isSessionEnd)
    }

    func testFormatPutsReasonLastAndParseReadsItBack() throws {
        let id = UUID()
        let line = AttachLog.format(
            timestamp: "2026-11-30T06:26:11.159Z", pid: 42, sessionID: id, event: "exit",
            fields: ["code": "1", "reason": AttachExitReason.failed("handshake failed: timeout").logValue, "uptime": "0.500"]
        )
        XCTAssertTrue(line.hasSuffix(" reason=failed:handshake failed: timeout"), line)
        let entry = try XCTUnwrap(AttachLog.parse(line))
        XCTAssertEqual(entry.sessionID, id)
        XCTAssertEqual(entry.event, "exit")
        XCTAssertEqual(entry.fields["code"], "1")
        XCTAssertEqual(entry.fields["uptime"], "0.500")
        XCTAssertEqual(entry.fields["reason"], "failed:handshake failed: timeout")
        XCTAssertEqual(AttachExitReason(logValue: entry.fields["reason"] ?? ""), .failed("handshake failed: timeout"))
        XCTAssertNotNil(entry.timestamp)
    }

    func testParseIgnoresNonAttachLines() {
        XCTAssertNil(AttachLog.parse("2026-11-30T06:26:11.159Z [INFO] [pid 32447] server 0.0.30 listening"))
        XCTAssertNil(AttachLog.parse(""))
    }

    func testLastExitFindsTheLatestEntryOfTheSession() throws {
        let id = UUID()
        let other = UUID()
        let url = temporaryDirectory.appendingPathComponent("attach.log")
        let lines = [
            AttachLog.format(timestamp: "2026-11-30T06:26:11.159Z", pid: 1, sessionID: id, event: "start", fields: ["ppid": "2"]),
            AttachLog.format(timestamp: "2026-11-30T06:26:11.200Z", pid: 1, sessionID: id, event: "attached", fields: ["replay": "10"]),
            AttachLog.format(timestamp: "2026-11-30T06:26:12.000Z", pid: 1, sessionID: id, event: "exit", fields: ["code": "1", "reason": "socket-closed"]),
            AttachLog.format(timestamp: "2026-11-30T06:26:13.000Z", pid: 2, sessionID: other, event: "exit", fields: ["code": "0", "reason": "stdin-eof"]),
            AttachLog.format(timestamp: "2026-11-30T06:26:14.000Z", pid: 3, sessionID: id, event: "exit", fields: ["code": "15", "reason": "signal:15"]),
        ]
        try (lines.joined(separator: "\n") + "\n").write(to: url, atomically: true, encoding: .utf8)

        let entry = try XCTUnwrap(AttachLog.lastExit(of: id, in: url))
        XCTAssertEqual(entry.fields["reason"], "signal:15")
        XCTAssertEqual(entry.fields["code"], "15")
        XCTAssertEqual(AttachLog.lastExit(of: other, in: url)?.fields["reason"], "stdin-eof")
        XCTAssertNil(AttachLog.lastExit(of: UUID(), in: url))
    }

    func testLastExitToleratesMissingFile() {
        XCTAssertNil(AttachLog.lastExit(of: UUID(), in: temporaryDirectory.appendingPathComponent("missing.log")))
    }

    func testAttachLogURLLivesNextToTheServerLog() {
        let state = URL(fileURLWithPath: "/tmp/state", isDirectory: true)
        XCTAssertEqual(DaemonPaths.attachLogURL(stateDirectory: state).path, "/tmp/state/server/attach.log")
    }
}
