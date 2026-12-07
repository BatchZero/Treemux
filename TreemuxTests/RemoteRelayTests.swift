//
//  RemoteRelayTests.swift
//  TreemuxTests
//
//  W1 M2: the daemon backend of an SSH pane served by a remote Treemux Server.
//

import XCTest
@testable import Treemux

final class RemoteRelayTests: XCTestCase {
    private let target = SSHTarget(host: "example.com", port: 2222, user: "me", identityFile: "/Users/me/.ssh/id_rsa", displayName: "me@example.com", remotePath: "/srv/app")

    func testBackendCarriesRelayCommandAndKillCommand() throws {
        let backend = try XCTUnwrap(RemoteRelay.backend(
            config: SSHSessionConfig(target: target, remoteCommand: nil),
            workingDirectory: "/srv/app"
        ))
        XCTAssertTrue(backend.isRelay)
        XCTAssertEqual(backend.transport, DaemonSpawnBackend.transportRelay)
        XCTAssertEqual(backend.relayCommand?.first, "/usr/bin/ssh")
        // no tty, keep-alive, port and identity, then the remote helper with the id placeholder
        let command = try XCTUnwrap(backend.relayCommand)
        XCTAssertTrue(command.contains("-T"))
        XCTAssertTrue(command.contains("ServerAliveInterval=30"))
        XCTAssertTrue(command.contains("-p"))
        XCTAssertEqual(command[command.firstIndex(of: "-p")! + 1], "2222")
        XCTAssertTrue(command.contains("/Users/me/.ssh/id_rsa"))
        XCTAssertTrue(command.contains("me@example.com"))
        XCTAssertTrue(command.contains("~/.treemux/server/current/treemux-helper"))
        XCTAssertTrue(command.contains("attach"))
        XCTAssertTrue(command.contains(RemoteRelay.sessionPlaceholder))
        XCTAssertTrue(command.contains("--relay"))
        let payloadIndex = try XCTUnwrap(command.firstIndex(of: "--spawn")) + 1
        let payload = try XCTUnwrap(Data(base64Encoded: command[payloadIndex]))
        let remote = try JSONDecoder().decode(DaemonSpawnBackend.self, from: payload)
        XCTAssertEqual(remote.executable, "", "empty executable = the remote login shell")
        XCTAssertEqual(remote.workingDirectory, "/srv/app")
        XCTAssertEqual(remote.displayName, "me@example.com")
        XCTAssertEqual(remote.environment["TERM"], "xterm-256color")
        XCTAssertEqual(remote.environment["COLORTERM"], "truecolor")
        XCTAssertEqual(remote.environment["TERM_PROGRAM"], "Treemux")
        // one-shot kill command for when the link is down
        let kill = try XCTUnwrap(backend.relayKillCommand)
        XCTAssertTrue(kill.contains("kill"))
        XCTAssertTrue(kill.contains(RemoteRelay.sessionPlaceholder))
    }

    func testRemoteBackendRunsTheConfiguredCommandThroughSh() {
        let remote = RemoteRelay.remoteBackend(
            for: SSHSessionConfig(target: target, remoteCommand: "cd /srv && npm run dev"),
            workingDirectory: nil
        )
        XCTAssertEqual(remote.executable, "/bin/sh")
        XCTAssertEqual(remote.arguments, ["-c", "cd /srv && npm run dev"])
        XCTAssertNil(remote.workingDirectory)
        XCTAssertEqual(remote.environment["TERM"], "xterm-256color")
        XCTAssertEqual(remote.environment["COLORTERM"], "truecolor")
        XCTAssertEqual(remote.environment["TERM_PROGRAM"], "Treemux")
    }

    func testSpawnBackendCodingRoundTripsRelayFields() throws {
        let backend = try XCTUnwrap(RemoteRelay.backend(config: SSHSessionConfig(target: target, remoteCommand: nil), workingDirectory: "/tmp"))
        let data = try JSONEncoder().encode(backend)
        let decoded = try JSONDecoder().decode(DaemonSpawnBackend.self, from: data)
        XCTAssertEqual(decoded, backend)
        XCTAssertTrue(decoded.isRelay)
        // Records written before the relay existed decode with the transport absent.
        let legacy = #"{"executable":"/bin/zsh","arguments":["-l"],"environment":{},"workingDirectory":null,"displayName":"zsh"}"#.data(using: .utf8)!
        let plain = try JSONDecoder().decode(DaemonSpawnBackend.self, from: legacy)
        XCTAssertFalse(plain.isRelay)
        XCTAssertNil(plain.transport)
    }

    func testSessionPlaceholderIsSubstitutedEverywhere() {
        let id = UUID(uuidString: "AB12CD34-0000-4000-8000-000000000000")!
        let resolved = DaemonSpawnBackend.substitute(["ssh", "host", "attach", RemoteRelay.sessionPlaceholder, "--relay"], sessionID: id)
        XCTAssertEqual(resolved, ["ssh", "host", "attach", "AB12CD34-0000-4000-8000-000000000000", "--relay"])
    }

    func testRelayCommandsResolveThroughTheBackend() throws {
        let backend = try XCTUnwrap(RemoteRelay.backend(config: SSHSessionConfig(target: target, remoteCommand: nil), workingDirectory: nil))
        let id = UUID()
        let command = try XCTUnwrap(backend.relayCommand(resolving: id))
        XCTAssertFalse(command.contains { $0.contains(RemoteRelay.sessionPlaceholder) })
        XCTAssertTrue(command.contains(id.uuidString))
        XCTAssertTrue(try XCTUnwrap(backend.relayKillCommand(resolving: id)).contains(id.uuidString))
    }

    func testRelayStateChangedEventDecodes() throws {
        let json = #"{"type":"relayStateChanged","timestamp":0,"sessionID":"AB12CD34-0000-4000-8000-000000000000","state":"connecting"}"#.data(using: .utf8)!
        let event = try JSONDecoder().decode(DaemonEventMessage.self, from: json)
        XCTAssertEqual(event.type, .relayStateChanged)
        XCTAssertEqual(event.state, "connecting")
    }

    func testSpawnMessageReplacesSessionIDAndResumeSourceAreBackwardCompatible() throws {
        let id = UUID()
        let oldID = UUID()
        let backend = DaemonSpawnBackend(executable: "/bin/zsh", arguments: ["-l"], environment: [:], workingDirectory: "/tmp", displayName: "zsh")
        let spawn = SpawnMessage(sessionID: id, backend: backend, binding: nil, rows: 24, cols: 80, replacesSessionID: oldID)
        let data = try DaemonMessageCoding.encode(spawn)
        let decoded = try DaemonMessageCoding.decode(SpawnMessage.self, from: data)
        XCTAssertEqual(decoded.sessionID, id)
        XCTAssertEqual(decoded.replacesSessionID, oldID)

        // Legacy SpawnMessage without replacesSessionID still decodes cleanly.
        let legacySpawnJSON = #"{"backend":{"arguments":["-l"],"displayName":"zsh","environment":{},"executable":"/bin/zsh"},"cols":80,"rows":24}"#.data(using: .utf8)!
        let legacySpawn = try DaemonMessageCoding.decode(SpawnMessage.self, from: legacySpawnJSON)
        XCTAssertNil(legacySpawn.sessionID)
        XCTAssertNil(legacySpawn.replacesSessionID)

        // DaemonResumeRecord with source and legacy record without source.
        let resume = DaemonResumeRecord(argv: ["lazygit"], workingDirectory: "/tmp", app: "lazygit", source: DaemonResumeRecord.sourceDetect)
        let resumeData = try DaemonMessageCoding.encode(resume)
        let decodedResume = try DaemonMessageCoding.decode(DaemonResumeRecord.self, from: resumeData)
        XCTAssertEqual(decodedResume.source, DaemonResumeRecord.sourceDetect)

        let legacyResumeJSON = #"{"app":"pi","argv":["pi","--session","abc"],"workingDirectory":"/tmp"}"#.data(using: .utf8)!
        let legacyResume = try DaemonMessageCoding.decode(DaemonResumeRecord.self, from: legacyResumeJSON)
        XCTAssertNil(legacyResume.source)
        XCTAssertEqual(legacyResume.argv, ["pi", "--session", "abc"])
    }

}
