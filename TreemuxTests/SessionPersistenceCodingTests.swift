//
//  SessionPersistenceCodingTests.swift
//  TreemuxTests
//

import XCTest
@testable import Treemux

/// Persistence of the daemon-related fields added in Phase 1: old state files
/// (without `sessionID`) must keep decoding, new ones must round-trip.
final class SessionPersistenceCodingTests: XCTestCase {
    private struct LegacyPane: Codable {
        let id: UUID
        let backend: SessionBackendConfiguration
        let workingDirectory: String?
        let detectedTmuxSession: String?
    }

    func testPaneSnapshotWithoutSessionIDDecodesAsNil() throws {
        let legacy = LegacyPane(
            id: UUID(),
            backend: .localShell(LocalShellConfig(shellPath: "/bin/zsh", arguments: ["--login"])),
            workingDirectory: "/tmp",
            detectedTmuxSession: nil
        )
        let data = try JSONEncoder().encode(legacy)
        let snapshot = try JSONDecoder().decode(PaneSnapshot.self, from: data)
        XCTAssertNil(snapshot.sessionID)
    }

    func testPaneSnapshotRoundTripsSessionID() throws {
        let id = UUID()
        let snapshot = PaneSnapshot(
            id: UUID(),
            backend: .localShell(LocalShellConfig(shellPath: "/bin/zsh", arguments: ["--login"])),
            workingDirectory: "/tmp",
            sessionID: id
        )
        let data = try JSONEncoder().encode(snapshot)
        let decoded = try JSONDecoder().decode(PaneSnapshot.self, from: data)
        XCTAssertEqual(decoded.sessionID, id)
        if case .localShell(let config) = decoded.backend {
            XCTAssertEqual(config.shellPath, "/bin/zsh")
        } else {
            XCTFail("Expected local shell backend")
        }
    }

    func testSessionSettingsDecodeWithDefaults() throws {
        let json = #"{"keepSessionsAlive": false}"#.data(using: .utf8)!
        let settings = try JSONDecoder().decode(SessionSettings.self, from: json)
        XCTAssertFalse(settings.keepSessionsAlive)
        XCTAssertTrue(settings.keepRunningOnQuit)
        XCTAssertEqual(settings.daemonIdleMinutes, 10)
        XCTAssertEqual(settings.replayLogMiB, 16)
    }

    func testAppSettingsWithoutSessionsKeyUsesDefaults() throws {
        let json = #"{"version": 1}"#.data(using: .utf8)!
        let settings = try JSONDecoder().decode(AppSettings.self, from: json)
        XCTAssertTrue(settings.sessions.keepSessionsAlive)
        XCTAssertTrue(settings.notifications.notifyOnDone)
    }

}
