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

    func testAttachMessageForwardEventsIsBackwardCompatible() throws {
        let withForward = AttachMessage(sessionID: UUID(), rows: 24, cols: 80, binding: nil, forwardEvents: true)
        let encoded = try DaemonMessageCoding.encode(withForward)
        let decoded = try DaemonMessageCoding.decode(AttachMessage.self, from: encoded)
        XCTAssertEqual(decoded.forwardEvents, true)

        let legacyJSON = #"{"cols":80,"rows":24,"sessionID":"AB12CD34-0000-4000-8000-000000000000"}"#.data(using: .utf8)!
        let legacy = try DaemonMessageCoding.decode(AttachMessage.self, from: legacyJSON)
        XCTAssertNil(legacy.forwardEvents)
    }

    /// Full two-process integration test: launches two isolated `treemux-helper server`
    /// instances (local daemon + simulated remote server) connected via a real
    /// `treemux-helper attach --relay` transport, and verifies that OSC 7501 states
    /// (`working`, `blocked`, `error`, `done`, `idle`), `foregroundChanged`, and
    /// reconnect `ATTACHING.meta.programStatus` + `REPLAY_END.pendingEvents` all
    /// propagate end-to-end into the local daemon's live events and `LIST` summaries.
    @MainActor
    func testRelayEndToEndPropagatesProgramStatusForegroundAndOfflineEvents() async throws {
        let helperURL = Bundle.main.bundleURL
            .appendingPathComponent("Contents/Helpers/treemux-helper")
        try XCTSkipUnless(FileManager.default.isExecutableFile(atPath: helperURL.path), "bundled treemux-helper not available")

        // Keep paths short so Unix socket paths stay well under macOS's 104-byte sun_path limit.
        let rootDir = URL(fileURLWithPath: "/tmp", isDirectory: true)
            .appendingPathComponent("tm-r-\(UUID().uuidString.prefix(8))", isDirectory: true)
        let remoteDir = rootDir.appendingPathComponent("remote", isDirectory: true)
        let localDir = rootDir.appendingPathComponent("local", isDirectory: true)
        try FileManager.default.createDirectory(at: remoteDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: localDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: rootDir) }

        func startServer(stateDir: URL) throws -> Process {
            let proc = Process()
            proc.executableURL = helperURL
            proc.arguments = ["server", "--state-dir", stateDir.path, "--idle-minutes", "2"]
            var env = ProcessInfo.processInfo.environment
            env["LLVM_PROFILE_FILE"] = "/dev/null"
            proc.environment = env
            proc.standardOutput = FileHandle.nullDevice
            proc.standardError = FileHandle.nullDevice
            try proc.run()
            return proc
        }

        let remoteServer = try startServer(stateDir: remoteDir)
        let localServer = try startServer(stateDir: localDir)
        defer {
            remoteServer.terminate()
            localServer.terminate()
            remoteServer.waitUntilExit()
            localServer.waitUntilExit()
        }

        let remoteSocket = DaemonPaths.socketURL(stateDirectory: remoteDir).path
        let localSocket = DaemonPaths.socketURL(stateDirectory: localDir).path

        let remoteClient = DaemonControlClient(socketPath: remoteSocket, clientVersion: "test")
        let localClient = DaemonControlClient(socketPath: localSocket, clientVersion: "test")
        defer {
            remoteClient.close()
            localClient.close()
        }

        try await SessionDaemonController.retryConnect(maxAttempts: 60, retryIntervalNanoseconds: 50_000_000) {
            try await remoteClient.connect()
        }
        try await SessionDaemonController.retryConnect(maxAttempts: 60, retryIntervalNanoseconds: 50_000_000) {
            try await localClient.connect()
        }

        var localEvents: [DaemonEventMessage] = []
        localClient.onEvent = { event in
            localEvents.append(event)
        }

        // Part 1: Live relay session emitting OSC 7501 states sequentially.
        let liveSessionID = UUID()
        let script = """
        printf '\\033]7501;state=working:app=antigravity\\033\\\\'
        sleep 0.25
        printf '\\033]7501;state=blocked:kind=permission:app=antigravity\\033\\\\'
        sleep 0.25
        printf '\\033]7501;state=error:app=antigravity\\033\\\\'
        sleep 0.25
        printf '\\033]7501;state=done:app=antigravity\\033\\\\'
        sleep 0.25
        printf '\\033]7501;state=idle:app=antigravity\\033\\\\'
        sleep 3
        """
        let remoteSpawn = DaemonSpawnBackend(
            executable: "/bin/sh",
            arguments: ["-c", script],
            environment: ["TERM": "xterm-256color"],
            workingDirectory: "/tmp",
            displayName: "remote-script"
        )
        let spawnB64 = try XCTUnwrap(RemoteRelay.spawnPayload(remoteSpawn))
        let relayBackend = DaemonSpawnBackend(
            executable: helperURL.path,
            arguments: [],
            environment: [:],
            workingDirectory: nil,
            displayName: "sim-remote",
            transport: DaemonSpawnBackend.transportRelay,
            relayCommand: [helperURL.path, "attach", DaemonSpawnBackend.relaySessionPlaceholder, "--relay", "--state-dir", remoteDir.path, "--spawn", spawnB64],
            relayKillCommand: [helperURL.path, "kill", DaemonSpawnBackend.relaySessionPlaceholder, "--state-dir", remoteDir.path]
        )

        let spawnMsg = SpawnMessage(sessionID: liveSessionID, backend: relayBackend, binding: nil, rows: 24, cols: 80)
        let spawned: SpawnedMessage = try await localClient.request(
            DaemonFrame(type: .spawn, payload: try DaemonMessageCoding.encode(spawnMsg)),
            expecting: .spawned,
            as: SpawnedMessage.self
        )
        XCTAssertEqual(spawned.sessionID, liveSessionID)

        // Wait until all 5 states have been observed on the local daemon control stream.
        let expectedStates: [AgentState] = [.working, .blocked, .error, .done, .idle]
        let deadline = Date().addingTimeInterval(6)
        while Date() < deadline {
            let observedStates = localEvents
                .filter { $0.sessionID == liveSessionID && $0.type == .programStatus }
                .compactMap { $0.programStatus?.records.first(where: { $0.id.isEmpty })?.state }
            if expectedStates.allSatisfy({ observedStates.contains($0) }) {
                break
            }
            try await Task.sleep(nanoseconds: 50_000_000)
        }

        let observedStates = localEvents
            .filter { $0.sessionID == liveSessionID && $0.type == .programStatus }
            .compactMap { $0.programStatus?.records.first(where: { $0.id.isEmpty })?.state }
        for state in expectedStates {
            XCTAssertTrue(observedStates.contains(state), "local daemon missed relayed OSC 7501 state \(state); got \(observedStates)")
        }

        // Verify local daemon LIST summary carries the synced remote programStatus.
        let listReply: SessionsMessage = try await localClient.request(
            DaemonFrame(type: .list, payload: try DaemonMessageCoding.encode(ListMessage())),
            expecting: .sessions,
            as: SessionsMessage.self
        )
        let summary = try XCTUnwrap(listReply.sessions.first(where: { $0.sessionID == liveSessionID }))
        XCTAssertEqual(summary.programStatus?.records.first(where: { $0.id.isEmpty })?.state, .idle)
        XCTAssertEqual(summary.programStatus?.records.first(where: { $0.id.isEmpty })?.app, "antigravity")

        // Verify foregroundChanged was forwarded over the relay from the remote server.
        let sawForeground = localEvents.contains { $0.sessionID == liveSessionID && $0.type == .foregroundChanged && !($0.foregroundName ?? "").isEmpty }
        let debugEvents = localEvents.filter { $0.sessionID == liveSessionID }.map { "\($0.type.rawValue)(fg=\($0.foregroundName ?? "nil"),state=\($0.state ?? "nil"))" }
        XCTAssertTrue(sawForeground, "expected remote foregroundChanged to propagate through relay; got: \(debugEvents)")

        // Part 2: Pre-existing remote session with offline blocked status + BEL,
        // attached later via relay -> must hydrate ATTACHING.meta.programStatus and REPLAY_END.pendingEvents.
        let offlineSessionID = UUID()
        let offlineScript = """
        printf '\\033]7501;state=blocked:kind=question:app=antigravity\\033\\\\\\007'
        sleep 4
        """
        let remoteOfflineSpawn = SpawnMessage(
            sessionID: offlineSessionID,
            backend: DaemonSpawnBackend(
                executable: "/bin/sh",
                arguments: ["-c", offlineScript],
                environment: ["TERM": "xterm-256color"],
                workingDirectory: "/tmp",
                displayName: "offline-remote"
            ),
            binding: nil,
            rows: 24,
            cols: 80
        )
        let _: SpawnedMessage = try await remoteClient.request(
            DaemonFrame(type: .spawn, payload: try DaemonMessageCoding.encode(remoteOfflineSpawn)),
            expecting: .spawned,
            as: SpawnedMessage.self
        )
        // Give the remote session a moment to emit its offline OSC 7501 + BEL before local relay attaches.
        try await Task.sleep(nanoseconds: 350_000_000)

        let attachRelayBackend = DaemonSpawnBackend(
            executable: helperURL.path,
            arguments: [],
            environment: [:],
            workingDirectory: nil,
            displayName: "sim-offline-remote",
            transport: DaemonSpawnBackend.transportRelay,
            relayCommand: [helperURL.path, "attach", DaemonSpawnBackend.relaySessionPlaceholder, "--relay", "--state-dir", remoteDir.path],
            relayKillCommand: [helperURL.path, "kill", DaemonSpawnBackend.relaySessionPlaceholder, "--state-dir", remoteDir.path]
        )
        let _: SpawnedMessage = try await localClient.request(
            DaemonFrame(type: .spawn, payload: try DaemonMessageCoding.encode(
                SpawnMessage(sessionID: offlineSessionID, backend: attachRelayBackend, binding: nil, rows: 24, cols: 80)
            )),
            expecting: .spawned,
            as: SpawnedMessage.self
        )

        let offlineDeadline = Date().addingTimeInterval(5)
        while Date() < offlineDeadline {
            let hasBlocked = localEvents.contains {
                $0.sessionID == offlineSessionID
                    && $0.type == .programStatus
                    && $0.programStatus?.records.first(where: { $0.id.isEmpty })?.state == .blocked
            }
            let hasPendingBell = localEvents.contains {
                $0.sessionID == offlineSessionID && $0.type == .bell && $0.pending == true
            }
            if hasBlocked && hasPendingBell { break }
            try await Task.sleep(nanoseconds: 50_000_000)
        }

        XCTAssertTrue(
            localEvents.contains {
                $0.sessionID == offlineSessionID
                    && $0.type == .programStatus
                    && $0.programStatus?.records.first(where: { $0.id.isEmpty })?.state == .blocked
            },
            "relay ATTACHING.meta.programStatus must hydrate blocked state into local daemon"
        )
        XCTAssertTrue(
            localEvents.contains { $0.sessionID == offlineSessionID && $0.type == .bell && $0.pending == true },
            "relay REPLAY_END.pendingEvents must forward offline bell into local daemon"
        )

        let listAfterOffline: SessionsMessage = try await localClient.request(
            DaemonFrame(type: .list, payload: try DaemonMessageCoding.encode(ListMessage())),
            expecting: .sessions,
            as: SessionsMessage.self
        )
        let offlineSummary = try XCTUnwrap(listAfterOffline.sessions.first(where: { $0.sessionID == offlineSessionID }))
        XCTAssertEqual(offlineSummary.programStatus?.records.first(where: { $0.id.isEmpty })?.state, .blocked)
    }

    /// End-to-end verification of three remote server fixes against a real
    /// `treemux-helper server` process:
    /// 1. Cross-OS SSH tunnel `HELLO` accepts a different `hello.uid` (e.g. macOS 501 -> Linux 1000)
    ///    once the Unix socket peer passes kernel `peerUID` verification.
    /// 2. Remote tunnel `SPAWN` with minimal terminal-only environment inherits
    ///    the server host's `HOME`/`PATH` and spawns cleanly.
    /// 3. `OSC 133;C` ... `OSC 133;D` emits `EVENT.commandFinished` with a real
    ///    measured `duration` and `exitCode`.
    @MainActor
    func testRemoteServerAcceptsCrossOSHelloInheritsEnvAndMeasuresOSC133Duration() async throws {
        let helperURL = Bundle.main.bundleURL
            .appendingPathComponent("Contents/Helpers/treemux-helper")
        try XCTSkipUnless(FileManager.default.isExecutableFile(atPath: helperURL.path), "bundled treemux-helper not available")

        // Keep path short so Unix socket path stays well under macOS's 104-byte sun_path limit.
        let dir = URL(fileURLWithPath: "/tmp", isDirectory: true)
            .appendingPathComponent("tm-tun-\(UUID().uuidString.prefix(8))", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let serverProc = Process()
        serverProc.executableURL = helperURL
        serverProc.arguments = ["server", "--state-dir", dir.path, "--idle-minutes", "1"]
        var env = ProcessInfo.processInfo.environment
        env["LLVM_PROFILE_FILE"] = "/dev/null"
        serverProc.environment = env
        serverProc.standardOutput = FileHandle.nullDevice
        serverProc.standardError = FileHandle.nullDevice
        try serverProc.run()
        defer {
            serverProc.terminate()
            serverProc.waitUntilExit()
        }

        let sockPath = DaemonPaths.socketURL(stateDirectory: dir).path
        let socketDeadline = Date().addingTimeInterval(5)
        while Date() < socketDeadline {
            if FileManager.default.fileExists(atPath: sockPath) { break }
            try await Task.sleep(nanoseconds: 50_000_000)
        }
        guard FileManager.default.fileExists(atPath: sockPath) else {
            XCTFail("treemux-helper server socket did not appear at \(sockPath)")
            return
        }

        // 1. Raw cross-OS HELLO with mismatched client uid (simulating macOS 501 -> Linux 1000).
        let rawFD = socket(AF_UNIX, SOCK_STREAM, 0)
        XCTAssertGreaterThanOrEqual(rawFD, 0)
        defer { Darwin.close(rawFD) }
        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        let bytes = Array(sockPath.utf8)
        withUnsafeMutableBytes(of: &addr.sun_path) { $0.copyBytes(from: bytes) }
        let connected = withUnsafePointer(to: &addr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.connect(rawFD, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) == 0
            }
        }
        XCTAssertTrue(connected, "must connect to server Unix socket")

        let mismatchedUID: uid_t = getuid() == 1000 ? 501 : 1000
        let helloPayload = try DaemonMessageCoding.encode(HelloMessage(
            protocolVersion: DaemonProtocol.version,
            clientVersion: "test",
            pid: ProcessInfo.processInfo.processIdentifier,
            uid: mismatchedUID,
            client: "gui"
        ))
        let encodedHello = DaemonFrameCodec.encode(DaemonFrame(type: .hello, payload: helloPayload))
        encodedHello.withUnsafeBytes { raw in
            _ = Darwin.send(rawFD, raw.baseAddress!, raw.count, 0)
        }
        var pfd = pollfd(fd: rawFD, events: Int16(POLLIN), revents: 0)
        XCTAssertGreaterThan(Darwin.poll(&pfd, 1, 3000), 0)
        var recvBuf = [UInt8](repeating: 0, count: 4096)
        let n = Darwin.recv(rawFD, &recvBuf, recvBuf.count, 0)
        XCTAssertGreaterThan(n, 0)
        var decoder = DaemonFrameCodec.Decoder()
        let frames = try recvBuf.withUnsafeBytes { raw in
            try decoder.feed(UnsafeRawBufferPointer(rebasing: raw[0..<n]))
        }
        XCTAssertEqual(frames.first?.type, .helloAck, "cross-OS tunnel HELLO with different uid must succeed when kernel peerUID matches")

        // 2 & 3. Control client: spawn with minimal terminal-only environment (no HOME/PATH)
        //        and verify server inherits HOME/PATH + measures OSC 133;C -> 133;D duration.
        let client = DaemonControlClient(socketPath: sockPath, clientVersion: "test")
        var receivedEvents: [DaemonEventMessage] = []
        client.onEvent = { event in
            receivedEvents.append(event)
        }
        try await client.connect(timeout: 5)
        defer { client.close() }

        let sessionID = UUID()
        let script = """
        [ -n "$HOME" ] && [ -n "$PATH" ] && [ "$TERM_PROGRAM" = "Treemux" ] || exit 42
        printf '\\033]133;C\\033\\\\'
        sleep 0.25
        printf '\\033]133;D;0\\033\\\\'
        sleep 1
        """
        let spawn = SpawnMessage(
            sessionID: sessionID,
            backend: DaemonSpawnBackend(
                executable: "/bin/sh",
                arguments: ["-c", script],
                environment: RemoteRelay.defaultRemoteEnvironment,
                workingDirectory: "/tmp",
                displayName: "remote-tunnel-test"
            ),
            binding: nil,
            rows: 24,
            cols: 80
        )
        let spawned: SpawnedMessage = try await client.request(
            DaemonFrame(type: .spawn, payload: try DaemonMessageCoding.encode(spawn)),
            expecting: .spawned,
            as: SpawnedMessage.self
        )
        XCTAssertEqual(spawned.sessionID, sessionID)

        let eventDeadline = Date().addingTimeInterval(5)
        while Date() < eventDeadline {
            if receivedEvents.contains(where: { $0.sessionID == sessionID && $0.type == .commandFinished }) {
                break
            }
            try await Task.sleep(nanoseconds: 50_000_000)
        }

        let cmdFinished = try XCTUnwrap(
            receivedEvents.first(where: { $0.sessionID == sessionID && $0.type == .commandFinished }),
            "expected commandFinished event from OSC 133;C/D; got \(receivedEvents.map(\.type))"
        )
        XCTAssertEqual(cmdFinished.exitCode, 0)
        XCTAssertGreaterThanOrEqual(cmdFinished.duration ?? 0, 0.15, "OSC 133;C -> 133;D must measure elapsed command duration")
    }

}
