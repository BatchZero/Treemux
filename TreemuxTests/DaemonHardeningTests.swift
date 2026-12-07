//
//  DaemonHardeningTests.swift
//  TreemuxTests
//
//  Covers P0/P1 daemon hardening: log rotation, stale relay-log pruning,
//  idle version auto-upgrade policy, Sparkle update relaunch quit policy,
//  background App Nap guard, network recovery tracking, launchd plist/label
//  generation, SSH ControlMaster + SSH_AUTH_SOCK propagation, and end-to-end
//  WAKE / --idle-minutes 0 daemon handshakes.
//

import Foundation
import Network
import XCTest
@testable import Treemux

final class DaemonHardeningTests: XCTestCase {

    // MARK: - Log rotation & stale relay log cleanup

    func testRotateIfExceedingRotatesAndOverwritesPreviousBackup() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("treemux-log-rot-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)

        let logURL = dir.appendingPathComponent("server.log")
        let backupURL = logURL.appendingPathExtension("1")

        try Data(repeating: 0x41, count: 64).write(to: logURL)
        XCTAssertFalse(DaemonLogMaintenance.rotateIfExceeding(url: logURL, maxBytes: 128))
        XCTAssertTrue(FileManager.default.fileExists(atPath: logURL.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: backupURL.path))

        try Data(repeating: 0x42, count: 128).write(to: logURL)
        XCTAssertTrue(DaemonLogMaintenance.rotateIfExceeding(url: logURL, maxBytes: 128))
        XCTAssertFalse(FileManager.default.fileExists(atPath: logURL.path))
        XCTAssertEqual(try Data(contentsOf: backupURL), Data(repeating: 0x42, count: 128))

        // Second rotation overwrites the earlier .1 backup cleanly.
        try Data(repeating: 0x43, count: 200).write(to: logURL)
        XCTAssertTrue(DaemonLogMaintenance.rotateIfExceeding(url: logURL, maxBytes: 128))
        XCTAssertEqual(try Data(contentsOf: backupURL), Data(repeating: 0x43, count: 200))
    }

    func testRelayLogSessionIDParsingAndStalePruning() throws {
        let activeID = UUID()
        let recentDeadID = UUID()
        let staleID = UUID()

        XCTAssertEqual(DaemonLogMaintenance.relayLogSessionID(from: "relay-\(activeID.uuidString).log"), activeID)
        XCTAssertEqual(DaemonLogMaintenance.relayLogSessionID(from: "relay-\(staleID.uuidString).log.1"), staleID)
        XCTAssertNil(DaemonLogMaintenance.relayLogSessionID(from: "server.log"))
        XCTAssertNil(DaemonLogMaintenance.relayLogSessionID(from: "attach.log"))
        XCTAssertNil(DaemonLogMaintenance.relayLogSessionID(from: "relay-not-a-uuid.log"))

        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("treemux-relay-prune-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)

        let now = Date()
        let oldDate = now.addingTimeInterval(-7200)

        let activeURL = dir.appendingPathComponent("relay-\(activeID.uuidString).log")
        let recentURL = dir.appendingPathComponent("relay-\(recentDeadID.uuidString).log")
        let staleURL = dir.appendingPathComponent("relay-\(staleID.uuidString).log")
        let staleBackupURL = staleURL.appendingPathExtension("1")
        let serverLogURL = dir.appendingPathComponent("server.log")

        for url in [activeURL, recentURL, staleURL, staleBackupURL, serverLogURL] {
            try Data("log".utf8).write(to: url)
        }
        try FileManager.default.setAttributes([.modificationDate: oldDate], ofItemAtPath: activeURL.path)
        try FileManager.default.setAttributes([.modificationDate: oldDate], ofItemAtPath: staleURL.path)
        try FileManager.default.setAttributes([.modificationDate: oldDate], ofItemAtPath: staleBackupURL.path)
        try FileManager.default.setAttributes([.modificationDate: oldDate], ofItemAtPath: serverLogURL.path)

        let removed = DaemonLogMaintenance.pruneStaleRelayLogs(
            in: dir,
            activeSessionIDs: [activeID],
            now: now,
            maxAge: 3600
        )
        XCTAssertEqual(removed, 2)
        XCTAssertTrue(FileManager.default.fileExists(atPath: activeURL.path), "active session relay log must stay")
        XCTAssertTrue(FileManager.default.fileExists(atPath: recentURL.path), "recent dead relay log must stay")
        XCTAssertTrue(FileManager.default.fileExists(atPath: serverLogURL.path), "non-relay logs must stay")
        XCTAssertFalse(FileManager.default.fileExists(atPath: staleURL.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: staleBackupURL.path))
    }

    // MARK: - LaunchAgent labels & plist generation

    func testLaunchAgentLabelIsDeterministicAndDistinctPerStateDirectory() {
        let releaseDir = URL(fileURLWithPath: "/Users/example/.treemux", isDirectory: true)
        let debugDir = URL(fileURLWithPath: "/Users/example/.treemux-debug", isDirectory: true)

        let releaseLabel1 = DaemonPaths.launchAgentLabel(stateDirectory: releaseDir)
        let releaseLabel2 = DaemonPaths.launchAgentLabel(stateDirectory: releaseDir)
        let debugLabel = DaemonPaths.launchAgentLabel(stateDirectory: debugDir)

        XCTAssertEqual(releaseLabel1, releaseLabel2)
        XCTAssertNotEqual(releaseLabel1, debugLabel)
        XCTAssertTrue(releaseLabel1.hasPrefix(DaemonPaths.launchAgentLabelPrefix))

        let plist = DaemonLauncher.makeLaunchAgentPlist(
            label: releaseLabel1,
            arguments: ["/path/to/treemux-helper", "server"],
            environment: ["TREEMUX_SERVER": "1"],
            logPath: "/tmp/server.log"
        )
        XCTAssertEqual(plist["Label"] as? String, releaseLabel1)
        XCTAssertEqual(plist["RunAtLoad"] as? Bool, true)
        XCTAssertEqual(plist["KeepAlive"] as? Bool, false)
        XCTAssertEqual(plist["StandardOutPath"] as? String, "/tmp/server.log")
    }

    // MARK: - Idle version auto-upgrade policy

    func testIdleVersionUpgradePolicyOnlyTriggersWhenTrulyIdleAndOncePerPID() {
        XCTAssertTrue(IdleVersionUpgradePolicy.shouldAutoUpgrade(
            isAvailable: true,
            isVersionMismatch: true,
            aliveSessionCount: 0,
            attachedSessionCount: 0,
            heldClosedSessionCount: 0,
            lastAttemptedPID: nil,
            serverPID: 1234
        ))

        // Active session or attached pane or undo-close held session blocks upgrade.
        XCTAssertFalse(IdleVersionUpgradePolicy.shouldAutoUpgrade(
            isAvailable: true, isVersionMismatch: true,
            aliveSessionCount: 1, attachedSessionCount: 0, heldClosedSessionCount: 0,
            lastAttemptedPID: nil, serverPID: 1234
        ))
        XCTAssertFalse(IdleVersionUpgradePolicy.shouldAutoUpgrade(
            isAvailable: true, isVersionMismatch: true,
            aliveSessionCount: 0, attachedSessionCount: 1, heldClosedSessionCount: 0,
            lastAttemptedPID: nil, serverPID: 1234
        ))
        XCTAssertFalse(IdleVersionUpgradePolicy.shouldAutoUpgrade(
            isAvailable: true, isVersionMismatch: true,
            aliveSessionCount: 0, attachedSessionCount: 0, heldClosedSessionCount: 1,
            lastAttemptedPID: nil, serverPID: 1234
        ))

        // Never retry the same PID to avoid restart loops.
        XCTAssertFalse(IdleVersionUpgradePolicy.shouldAutoUpgrade(
            isAvailable: true, isVersionMismatch: true,
            aliveSessionCount: 0, attachedSessionCount: 0, heldClosedSessionCount: 0,
            lastAttemptedPID: 1234, serverPID: 1234
        ))

        // Matching version never upgrades.
        XCTAssertFalse(IdleVersionUpgradePolicy.shouldAutoUpgrade(
            isAvailable: true, isVersionMismatch: false,
            aliveSessionCount: 0, attachedSessionCount: 0, heldClosedSessionCount: 0,
            lastAttemptedPID: nil, serverPID: 1234
        ))
    }

    // MARK: - Quit policy across Sparkle update relaunch

    func testQuitSessionsPolicyPreservesSessionsDuringUpdateRelaunch() {
        var settings = SessionSettings()
        settings.keepRunningOnQuit = false

        // Explicit user quit honors keepRunningOnQuit = false.
        XCTAssertEqual(
            QuitSessionsPolicy.decide(
                settings: settings,
                daemonEnabled: true,
                restoreLastSession: true,
                terminateAllRequested: false,
                isUpdateRelaunch: false
            ),
            .killAttached
        )

        // Sparkle update relaunch keeps sessions alive so terminals survive the update.
        XCTAssertEqual(
            QuitSessionsPolicy.decide(
                settings: settings,
                daemonEnabled: true,
                restoreLastSession: true,
                terminateAllRequested: false,
                isUpdateRelaunch: true
            ),
            .leaveRunning
        )

        // Blank-window startup or explicit terminate-all still terminates sessions.
        XCTAssertEqual(
            QuitSessionsPolicy.decide(
                settings: settings,
                daemonEnabled: true,
                restoreLastSession: false,
                terminateAllRequested: false,
                isUpdateRelaunch: true
            ),
            .killAttached
        )
        XCTAssertEqual(
            QuitSessionsPolicy.decide(
                settings: settings,
                daemonEnabled: true,
                restoreLastSession: true,
                terminateAllRequested: true,
                isUpdateRelaunch: true
            ),
            .killAttached
        )
    }

    // MARK: - Background App Nap guard & network recovery tracker

    @MainActor
    func testBackgroundActivityGuardHoldsAssertionOnlyInBackgroundWithActiveWork() {
        var beginCount = 0
        var endCount = 0

        let guardObj = BackgroundActivityGuard(
            hasOpenWindows: true,
            hasActiveWork: false,
            beginActivity: {
                beginCount += 1
                return NSObject()
            },
            endActivity: { _ in
                endCount += 1
            }
        )

        XCTAssertFalse(guardObj.isAssertionActive)
        XCTAssertEqual(beginCount, 0)

        // Active work with an open window does not need a background assertion.
        guardObj.setHasActiveWork(true)
        XCTAssertFalse(guardObj.isAssertionActive)
        XCTAssertEqual(beginCount, 0)

        // Closing windows while work is active acquires the assertion.
        guardObj.setHasOpenWindows(false)
        XCTAssertTrue(guardObj.isAssertionActive)
        XCTAssertEqual(beginCount, 1)
        XCTAssertEqual(endCount, 0)

        // Reopening a window releases the assertion.
        guardObj.setHasOpenWindows(true)
        XCTAssertFalse(guardObj.isAssertionActive)
        XCTAssertEqual(endCount, 1)

        // Background with no active work stays idle (zero battery overhead).
        guardObj.setHasActiveWork(false)
        guardObj.setHasOpenWindows(false)
        XCTAssertFalse(guardObj.isAssertionActive)
        XCTAssertEqual(beginCount, 1)

        // Active work arriving while in background acquires and invalidate() releases.
        guardObj.setHasActiveWork(true)
        XCTAssertTrue(guardObj.isAssertionActive)
        XCTAssertEqual(beginCount, 2)
        guardObj.invalidate()
        XCTAssertFalse(guardObj.isAssertionActive)
        XCTAssertEqual(endCount, 2)
    }

    func testNetworkRecoveryTrackerDetectsRecoveryAndInterfaceSwitch() {
        var tracker = NetworkRecoveryTracker()

        // Initial path never triggers recovery.
        XCTAssertFalse(tracker.observe(satisfied: true, interfaces: [.wifi]))
        // Identical steady-state update is ignored.
        XCTAssertFalse(tracker.observe(satisfied: true, interfaces: [.wifi]))
        // Dropping offline does not trigger.
        XCTAssertFalse(tracker.observe(satisfied: false, interfaces: []))
        // Coming back online triggers recovery.
        XCTAssertTrue(tracker.observe(satisfied: true, interfaces: [.wifi]))
        // Switching active interface (e.g. Wi-Fi -> Ethernet) triggers recovery.
        XCTAssertTrue(tracker.observe(satisfied: true, interfaces: [.wiredEthernet]))
    }

    // MARK: - Protocol extensions & RemoteRelay ControlMaster / SSH_AUTH_SOCK

    func testHelloMessageSSHAuthSockAndWakeFrameAreBackwardCompatible() throws {
        let hello = HelloMessage(
            protocolVersion: DaemonProtocol.version,
            clientVersion: "0.0.33",
            pid: 42,
            uid: 501,
            client: "gui",
            sshAuthSock: "/tmp/agent.sock"
        )
        let data = try DaemonMessageCoding.encode(hello)
        let decoded = try DaemonMessageCoding.decode(HelloMessage.self, from: data)
        XCTAssertEqual(decoded.sshAuthSock, "/tmp/agent.sock")

        let legacyJSON = #"{"client":"gui","clientVersion":"0.0.32","pid":1,"protocolVersion":1,"uid":501}"#.data(using: .utf8)!
        let legacy = try DaemonMessageCoding.decode(HelloMessage.self, from: legacyJSON)
        XCTAssertNil(legacy.sshAuthSock)

        let wakeFrame = DaemonFrame(type: .wake, payload: try DaemonMessageCoding.encode(WakeMessage()))
        let wire = DaemonFrameCodec.encode(wakeFrame)
        var decoder = DaemonFrameCodec.Decoder()
        let parsed = try wire.withUnsafeBytes { try decoder.feed($0) }
        XCTAssertEqual(parsed, [wakeFrame])
    }

    func testRemoteRelayUsesControlMasterAndPropagatesSSHAuthSock() throws {
        let target = SSHTarget(
            host: "example.com",
            port: 22,
            user: "dev",
            identityFile: nil,
            displayName: "dev@example.com",
            remotePath: "/srv/app"
        )
        let stateDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("treemux-relay-mux-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: stateDir) }

        let muxArgs = RemoteRelay.sshArguments(target: target, stateDirectory: stateDir, enableMultiplexing: true)
        XCTAssertTrue(muxArgs.contains("ControlMaster=auto"))
        XCTAssertTrue(muxArgs.contains { $0.hasPrefix("ControlPath=") })
        XCTAssertTrue(muxArgs.contains("ControlPersist=60s"))

        let plainArgs = RemoteRelay.sshArguments(target: target, stateDirectory: stateDir, enableMultiplexing: false)
        XCTAssertFalse(plainArgs.contains("ControlMaster=auto"))

        let backend = try XCTUnwrap(RemoteRelay.backend(
            config: SSHSessionConfig(target: target, remoteCommand: nil),
            workingDirectory: "/srv/app",
            localSSHAuthSock: "/tmp/custom-ssh-agent.sock"
        ))
        XCTAssertEqual(backend.environment["SSH_AUTH_SOCK"], "/tmp/custom-ssh-agent.sock")
    }

    // MARK: - End-to-end helper integration: --idle-minutes 0 + WAKE + features

    @MainActor
    func testDaemonSupportsIdleMinutesZeroAndWakeFrame() async throws {
        let helperURL = Bundle.main.bundleURL
            .appendingPathComponent("Contents/Helpers/treemux-helper")
        try XCTSkipUnless(FileManager.default.isExecutableFile(atPath: helperURL.path), "bundled treemux-helper not available")

        let rootDir = URL(fileURLWithPath: "/tmp", isDirectory: true)
            .appendingPathComponent("tm-w-\(UUID().uuidString.prefix(8))", isDirectory: true)
        try FileManager.default.createDirectory(at: rootDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: rootDir) }

        let server = Process()
        server.executableURL = helperURL
        server.arguments = ["server", "--state-dir", rootDir.path, "--idle-minutes", "0", "--app-version", "0.0.33"]
        server.standardOutput = FileHandle.nullDevice
        server.standardError = FileHandle.nullDevice
        try server.run()
        defer {
            if server.isRunning {
                server.terminate()
                server.waitUntilExit()
            }
        }

        let socketPath = DaemonPaths.socketURL(stateDirectory: rootDir).path
        let client = DaemonControlClient(socketPath: socketPath, clientVersion: "0.0.33")
        defer { client.close() }

        try await SessionDaemonController.retryConnect(maxAttempts: 40, retryIntervalNanoseconds: 50_000_000) {
            try await client.connect()
        }

        XCTAssertTrue(client.supports(feature: "wake-reconnect"))
        XCTAssertTrue(client.supports(feature: "ssh-auth-sock-sync"))

        let pong: PongMessage = try await client.request(
            DaemonFrame(type: .wake, payload: try DaemonMessageCoding.encode(WakeMessage())),
            expecting: .pong,
            as: PongMessage.self
        )
        XCTAssertEqual(pong, PongMessage())

        // Clean stop via STOP frame.
        let _: PongMessage = try await client.request(
            DaemonFrame(type: .stop, payload: try DaemonMessageCoding.encode(StopMessage(ifIdle: true))),
            expecting: .pong,
            as: PongMessage.self
        )
    }
}
