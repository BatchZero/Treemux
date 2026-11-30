//
//  RemotePersistencePolicyTests.swift
//  TreemuxTests
//
//  W1 M3: probe → remote-hosts.json → decision matrix → tmux / prompt / notice.
//

import XCTest
@testable import Treemux

final class RemotePersistencePolicyTests: XCTestCase {
    private let epoch = Date(timeIntervalSince1970: 0)

    private func record(
        server: Bool = false, tmux: Bool = true, prompted: Bool = false,
        choice: RemoteHostRecord.Choice? = nil, noticed: Bool = false, checkedAt: Date? = nil
    ) -> RemoteHostRecord {
        RemoteHostRecord(
            server: .init(present: server, version: server ? "treemux-helper 0.0.30 (protocol 1)" : nil),
            tmux: .init(present: tmux),
            checkedAt: checkedAt ?? Date(),
            prompted: prompted,
            choice: choice,
            noticeShown: noticed
        )
    }

    // MARK: Decision matrix

    func testServerIsAlwaysUsedWithoutPrompt() {
        for mode in RemotePersistenceMode.allCases {
            XCTAssertEqual(RemotePersistencePolicy.verdict(mode: mode, record: record(server: true, tmux: false)), .server)
            XCTAssertEqual(RemotePersistencePolicy.verdict(mode: mode, record: record(server: true, prompted: true, choice: .none)), .server)
        }
    }

    func testUnknownHostProbes() {
        for mode in RemotePersistenceMode.allCases {
            XCTAssertEqual(RemotePersistencePolicy.verdict(mode: mode, record: nil), .probe)
        }
    }

    func testTmuxOnlyUnansweredFollowsTheMode() {
        XCTAssertEqual(RemotePersistencePolicy.verdict(mode: .never, record: record()), .plain)
        XCTAssertEqual(RemotePersistencePolicy.verdict(mode: .always, record: record()), .tmux)
        XCTAssertEqual(RemotePersistencePolicy.verdict(mode: .ask, record: record()), .ask)
    }

    func testTmuxOnlyAnsweredHonoursTheChoice() {
        for mode in RemotePersistenceMode.allCases {
            XCTAssertEqual(RemotePersistencePolicy.verdict(mode: mode, record: record(prompted: true, choice: .tmux)), .tmux)
            XCTAssertEqual(RemotePersistencePolicy.verdict(mode: mode, record: record(prompted: true, choice: RemoteHostRecord.Choice.none)), .plain)
        }
        // Prompted without a recorded choice (should not happen): ask mode
        // never asks twice and falls back to plain ssh.
        XCTAssertEqual(RemotePersistencePolicy.verdict(mode: .ask, record: record(prompted: true)), .plain)
    }

    func testNeitherServerNorTmuxSuggestsTheServerOnce() {
        XCTAssertEqual(RemotePersistencePolicy.verdict(mode: .ask, record: record(tmux: false)), .suggestServer)
        XCTAssertEqual(RemotePersistencePolicy.verdict(mode: .always, record: record(tmux: false)), .suggestServer)
        XCTAssertEqual(RemotePersistencePolicy.verdict(mode: .never, record: record(tmux: false)), .plain)
        XCTAssertEqual(RemotePersistencePolicy.verdict(mode: .ask, record: record(tmux: false, noticed: true)), .plain)
    }

    // MARK: Probe freshness

    func testNeedsProbe() {
        XCTAssertTrue(RemotePersistencePolicy.needsProbe(nil))
        XCTAssertFalse(RemotePersistencePolicy.needsProbe(record()))
        XCTAssertTrue(RemotePersistencePolicy.needsProbe(record(checkedAt: epoch)))
        // A present Server is trusted without re-probing.
        XCTAssertFalse(RemotePersistencePolicy.needsProbe(record(server: true, checkedAt: epoch)))
    }

    // MARK: Probe parsing

    func testProbeParse() {
        XCTAssertEqual(RemoteHostStatus.parse("TREEMUX_SERVER=treemux-helper 0.0.30 (protocol 1)\nTREEMUX_TMUX=1\n"),
                       RemoteHostStatus(serverVersion: "treemux-helper 0.0.30 (protocol 1)", hasTmux: true))
        XCTAssertEqual(RemoteHostStatus.parse("TREEMUX_SERVER=none\nTREEMUX_TMUX=0\n"), .none)
        XCTAssertEqual(RemoteHostStatus.parse("motd banner\n  TREEMUX_SERVER=none\r\nTREEMUX_TMUX=1\r"), RemoteHostStatus(serverVersion: nil, hasTmux: true))
        XCTAssertTrue(RemoteHostProbe.command.contains("TREEMUX_SERVER="))
        XCTAssertTrue(RemoteHostProbe.command.contains("TREEMUX_TMUX="))
    }

    // MARK: Store

    func testStoreRoundTripsAndMigratesLegacyFile() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("remote-hosts-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let legacy = dir.appendingPathComponent("remote-tmux.json")
        let legacyJSON = #"{"h1":{"hasTmux":true,"prompted":true,"enabled":true,"checkedAt":0},"h2":{"hasTmux":false,"prompted":false,"enabled":false,"checkedAt":0}}"#
        try legacyJSON.data(using: .utf8)!.write(to: legacy)

        let store = RemoteHostStore(stateDirectory: dir)
        let loaded = store.load()
        XCTAssertEqual(loaded["h1"]?.tmux.present, true)
        XCTAssertEqual(loaded["h1"]?.choice, .tmux)
        XCTAssertEqual(loaded["h2"]?.choice, nil)
        XCTAssertFalse(FileManager.default.fileExists(atPath: legacy.path), "legacy file is consumed")
        XCTAssertTrue(FileManager.default.fileExists(atPath: dir.appendingPathComponent("remote-hosts.json").path))

        store.update(host: "h3") { record in
            record.server = .init(present: true, version: "treemux-helper 1 (protocol 1)")
        }
        XCTAssertEqual(store.record(for: "h3")?.server.version, "treemux-helper 1 (protocol 1)")
        XCTAssertEqual(store.load().count, 3)
    }

    // MARK: Record from probe

    func testRecordFromProbeKeepsTheUsersAnswers() {
        let previous = record(prompted: true, choice: RemoteHostRecord.Choice.none, noticed: true)
        let next = RemoteHostRecord(probe: RemoteHostStatus(serverVersion: "v1", hasTmux: true), previous: previous)
        XCTAssertTrue(next.server.present)
        XCTAssertEqual(next.tmux.present, true)
        XCTAssertEqual(next.choice, RemoteHostRecord.Choice.none)
        XCTAssertTrue(next.prompted)
        XCTAssertTrue(next.noticeShown)
    }

    // MARK: tmux wrapper

    func testSessionNameIsStablePerPane() {
        let pane = UUID(uuidString: "AB12CD34-0000-4000-8000-000000000000")!
        XCTAssertEqual(RemoteTmuxPolicy.sessionName(paneID: pane), "treemux-ab12cd34")
    }

    func testRemoteCommandUsesIsolatedSocketAndSkipsUserConfig() {
        let command = RemoteTmuxPolicy.remoteCommand(sessionName: "treemux-ab12cd34", workingDirectory: "/srv/app")
        XCTAssertTrue(command.hasPrefix("tmux -L 'treemux' -f /dev/null new -A -s 'treemux-ab12cd34'"))
        XCTAssertTrue(command.contains("-c '/srv/app'"))
        XCTAssertTrue(command.contains("set -g allow-passthrough on"))
        XCTAssertTrue(command.contains("set -g set-titles on"))
        XCTAssertFalse(RemoteTmuxPolicy.remoteCommand(sessionName: "s", workingDirectory: NSHomeDirectory()).contains(" -c "))
        XCTAssertFalse(RemoteTmuxPolicy.remoteCommand(sessionName: "s", workingDirectory: nil).contains(" -c "))
    }

    func testSSHLaunchConfigurationWrapsInTmuxWhenRequested() {
        let target = SSHTarget(host: "example.com", port: 22, user: "me", identityFile: nil, displayName: "me@example.com", remotePath: nil)
        let backend = SessionBackendConfiguration.ssh(SSHSessionConfig(target: target, remoteCommand: nil))
        let launch = backend.makeLaunchConfiguration(
            preferredWorkingDirectory: "/srv/app",
            baseEnvironment: ["TERM": "xterm-ghostty"],
            remoteTmuxSession: "treemux-ab12cd34"
        )
        XCTAssertEqual(launch.command.arguments.first, "-t")
        XCTAssertTrue(launch.command.arguments.last?.hasPrefix("tmux -L 'treemux' -f /dev/null new -A -s 'treemux-ab12cd34'") == true)
        let plain = backend.makeLaunchConfiguration(preferredWorkingDirectory: "/srv/app", baseEnvironment: [:])
        XCTAssertTrue(plain.command.arguments.last?.contains("set-titles on") == true)
        XCTAssertFalse(plain.command.arguments.last?.hasPrefix("tmux -L") == true)
    }
}
