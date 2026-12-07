//
//  ServerArchitectureP2Tests.swift
//  TreemuxTests
//
//  Unit tests covering P2-1 (headless server VT emulator, offline query
//  responses, SQLite WAL + `.snap` disk snapshots), P2-2 (server-authoritative
//  layout models, lossless bridge, quit policy decoupling), and P2-4 (single-
//  host SSH tunnel argument builder, GUI askpass prompt classification, and
//  cross-host wire frame coding).
//

import XCTest
@testable import Treemux

final class ServerArchitectureP2Tests: XCTestCase {

    // MARK: - P2-1: Headless VT Emulator & Offline Query Replies

    func testVTEmulatorPrimaryScreenSGRWideCharsAndScrollback() {
        let vt = VTEmulator(rows: 4, cols: 20, maxScrollback: 50)
        let stream = "\u{1B}[1;38;2;255;128;64mHello\u{1B}[0m 世界\r\n"
            + "Line 2\r\nLine 3\r\nLine 4\r\nLine 5\r\nLine 6"
        vt.feed(Data(stream.utf8))

        XCTAssertEqual(vt.primary.scrollbackCount, 2)
        XCTAssertEqual(vt.primary.scrollbackLines[0].plainText(), "Hello 世界")
        XCTAssertEqual(vt.primary.scrollbackLines[1].plainText(), "Line 2")
        XCTAssertEqual(vt.primary.lines[0].plainText(), "Line 3")
        XCTAssertEqual(vt.primary.lines[3].plainText(), "Line 6")

        // Verify truecolor + SGR bold preserved on first scrollback line.
        let firstCell = vt.primary.scrollbackLines[0].cells[0]
        XCTAssertEqual(firstCell.text, "H")
        XCTAssertEqual(firstCell.style.foreground, .rgb(255, 128, 64))
        XCTAssertTrue(firstCell.style.flags.contains(.sgrBold))

        // Verify wide CJK cell occupies width=2 followed by continuation width=0.
        let cjkCell = vt.primary.scrollbackLines[0].cells[6]
        let contCell = vt.primary.scrollbackLines[0].cells[7]
        XCTAssertEqual(cjkCell.text, "世")
        XCTAssertEqual(cjkCell.width, 2)
        XCTAssertEqual(contCell.width, 0)
    }

    func testVTEmulatorOfflineQueryReplies() {
        let vt = VTEmulator(rows: 24, cols: 80)
        // Move cursor to row 5, col 12 (1-based) and enable bracketed paste + kitty flags.
        vt.feed(Data("\u{1B}[5;12H\u{1B}[?2004h\u{1B}[>3u".utf8))

        let queries = [
            "\u{1B}[c",             // DA1
            "\u{1B}[>c",            // DA2
            "\u{1B}[5n",            // DSR
            "\u{1B}[6n",            // CPR
            "\u{1B}[>q",            // XTVERSION
            "\u{1B}[?2004$p",       // DECRQM (set -> 1)
            "\u{1B}[?u",            // Kitty keyboard query
            "\u{1B}[18t",           // Text area size
            "\u{1B}]10;?\u{1B}\\",  // OSC 10 fg color query
            "\u{1B}]11;?\u{07}",    // OSC 11 bg color query (BEL terminated)
        ].joined()

        let replies = vt.feed(Data(queries.utf8), generateOfflineReplies: true)
        let replyStrings = replies.compactMap { String(data: $0, encoding: .utf8) }

        XCTAssertEqual(replyStrings.count, 10)
        XCTAssertEqual(replyStrings[0], "\u{1B}[?62;22;52c")
        XCTAssertEqual(replyStrings[1], "\u{1B}[>1;10;0c")
        XCTAssertEqual(replyStrings[2], "\u{1B}[0n")
        XCTAssertEqual(replyStrings[3], "\u{1B}[5;12R")
        XCTAssertEqual(replyStrings[4], "\u{1B}P>|treemux(server)\u{1B}\\")
        XCTAssertEqual(replyStrings[5], "\u{1B}[?2004;1$y")
        XCTAssertEqual(replyStrings[6], "\u{1B}[?3u")
        XCTAssertEqual(replyStrings[7], "\u{1B}[8;24;80t")
        XCTAssertTrue(replyStrings[8].hasPrefix("\u{1B}]10;rgb:"))
        XCTAssertTrue(replyStrings[8].hasSuffix("\u{1B}\\"))
        XCTAssertTrue(replyStrings[9].hasPrefix("\u{1B}]11;rgb:"))
        XCTAssertTrue(replyStrings[9].hasSuffix("\u{07}"))

        // When online (generateOfflineReplies == false), server does not forge replies.
        let onlineReplies = vt.feed(Data("\u{1B}[c\u{1B}[6n".utf8), generateOfflineReplies: false)
        XCTAssertTrue(onlineReplies.isEmpty)
    }

    func testVTEmulatorAlternateScreenAndLosslessReplayRoundTrip() {
        let source = VTEmulator(rows: 6, cols: 30)
        let input = "\u{1B}]0;vim-edit\u{1B}\\"
            + "Primary history line\r\nPrompt $ "
            + "\u{1B}[?1049h\u{1B}[?1000h\u{1B}[?1006h\u{1B}[?2004h\u{1B}[>5u"
            + "\u{1B}[2;4H\u{1B}[32mTUI Content\u{1B}[0m"
            + "\u{1B}[4;10H"
        source.feed(Data(input.utf8))

        XCTAssertTrue(source.inAlternateScreen)
        XCTAssertEqual(source.title, "vim-edit")
        XCTAssertEqual(source.modes.mouseTracking, .normal)
        XCTAssertEqual(source.modes.mouseEncoding, .sgr)
        XCTAssertTrue(source.modes.bracketedPaste)
        XCTAssertEqual(source.modes.currentKittyKeyboardFlags, 5)

        // Feed serialized replay into a fresh emulator (simulating a freshly attached Ghostty surface).
        let replay = source.serializeReplay()
        let client = VTEmulator(rows: 6, cols: 30)
        client.feed(replay)

        XCTAssertTrue(client.inAlternateScreen)
        XCTAssertEqual(client.title, "vim-edit")
        XCTAssertEqual(client.modes.mouseTracking, .normal)
        XCTAssertEqual(client.modes.mouseEncoding, .sgr)
        XCTAssertTrue(client.modes.bracketedPaste)
        XCTAssertEqual(client.modes.currentKittyKeyboardFlags, 5)
        XCTAssertEqual(client.cursorRow, 3)
        XCTAssertEqual(client.cursorCol, 9)
        XCTAssertEqual(client.alternate.lines[1].plainText().trimmingCharacters(in: .whitespaces), "TUI Content")
    }

    func testVTSnapshotStoreSQLiteWALAndRestoreSeeding() throws {
        let tmpDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("treemux-vt-snap-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tmpDir) }

        let store = VTSnapshotStore(stateDirectory: tmpDir)
        let sessionID = UUID()

        let original = VTEmulator(rows: 5, cols: 40)
        original.feed(Data("\u{1B}]0;build-session\u{07}Step 1 ok\r\nStep 2 ok\r\nStep 3 done".utf8))
        XCTAssertTrue(store.saveSnapshot(sessionID: sessionID, emulator: original))

        // Verify SQLite WAL DB and `.snap` payload exist on disk.
        XCTAssertTrue(FileManager.default.fileExists(atPath: DaemonPaths.snapshotDBURL(stateDirectory: tmpDir).path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: DaemonPaths.snapshotFileURL(stateDirectory: tmpDir, sessionID: sessionID).path))
        XCTAssertEqual(store.listEntries().map { $0.sessionID }, [sessionID])

        // Reopen store from scratch (simulating daemon/OS restart) and load `.snap`.
        let reopened = VTSnapshotStore(stateDirectory: tmpDir)
        let loaded = try XCTUnwrap(reopened.loadSnapshot(sessionID: sessionID))
        XCTAssertEqual(loaded.title, "build-session")
        XCTAssertEqual(loaded.captureText(includeScrollback: true), original.captureText(includeScrollback: true))

        // Seed a brand-new session with the restored snapshot + divider banner.
        let revived = VTEmulator(rows: 5, cols: 40)
        revived.seedFromRestoredSnapshot(loaded, dividerLabel: "─── Session restored ───")
        let captured = revived.captureText(includeScrollback: true)
        XCTAssertTrue(captured.contains("Step 1 ok"))
        XCTAssertTrue(captured.contains("Step 3 done"))
        XCTAssertTrue(captured.contains("Session restored"))

        reopened.removeSnapshot(sessionID: sessionID)
        XCTAssertTrue(reopened.listEntries().isEmpty)
        XCTAssertNil(reopened.loadSnapshot(sessionID: sessionID))
    }

    // MARK: - P2-2: Server Layout Single Source of Truth & Quit Decoupling

    func testServerLayoutNodeSplitResizeSwapRemove() {
        let p1 = UUID()
        let p2 = UUID()
        let p3 = UUID()

        var node: ServerLayoutNode = .pane(p1)
        XCTAssertTrue(node.splitPane(targetPaneID: p1, newPaneID: p2, axis: .horizontal, newFirst: false, fraction: 0.6))
        XCTAssertEqual(node.paneIDs, [p1, p2])

        XCTAssertTrue(node.splitPane(targetPaneID: p2, newPaneID: p3, axis: .vertical, newFirst: false, fraction: 0.5))
        XCTAssertEqual(node.paneIDs, [p1, p2, p3])

        XCTAssertTrue(node.swapPanes(p1, p3))
        XCTAssertEqual(node.paneIDs, [p3, p2, p1])

        XCTAssertTrue(node.removePane(p2))
        XCTAssertEqual(node.paneIDs, [p3, p1])
    }

    func testLayoutBridgeLosslessRoundTrip() {
        let wsID = UUID()
        let tabID = UUID()
        let p1 = UUID()
        let p2 = UUID()
        let s1 = UUID()
        let s2 = UUID()

        let guiLayout = SessionLayoutNode.split(PaneSplitNode(
            id: UUID(),
            axis: .horizontal,
            fraction: 0.42,
            first: .pane(PaneLeaf(paneID: p1)),
            second: .pane(PaneLeaf(paneID: p2)),
            isFractionManual: true
        ))
        let state = PersistedWorkspaceState(
            version: 1,
            selectedWorkspaceID: wsID,
            workspaces: [
                WorkspaceRecord(
                    id: wsID,
                    kind: .repository,
                    name: "treemux",
                    repositoryPath: "/tmp/treemux",
                    isPinned: true,
                    isArchived: false,
                    sshTarget: nil,
                    worktreeStates: [
                        WorktreeSessionStateRecord(
                            worktreePath: "/tmp/treemux",
                            branch: "main",
                            tabs: [
                                WorkspaceTabStateRecord(
                                    id: tabID,
                                    title: "Terminal 1",
                                    isManuallyNamed: true,
                                    kind: .terminal,
                                    layout: guiLayout,
                                    panes: [
                                        PaneSnapshot(id: p1, backend: .localShell(.defaultShell()), workingDirectory: "/tmp/treemux", sessionID: s1),
                                        PaneSnapshot(id: p2, backend: .localShell(.defaultShell()), workingDirectory: "/tmp/treemux", sessionID: s2),
                                    ],
                                    focusedPaneID: p2,
                                    zoomedPaneID: p1
                                )
                            ],
                            selectedTabID: tabID
                        )
                    ],
                    worktreeOrder: nil,
                    workspaceIcon: nil,
                    worktreeIconOverrides: nil,
                    isBuiltInDefaultTerminal: false
                )
            ]
        )

        let serverSnapshot = LayoutBridge.toServerSnapshot(state, revision: 7, updatedByClientID: "gui-1")
        XCTAssertEqual(serverSnapshot.revision, 7)
        XCTAssertEqual(serverSnapshot.referencedSessionIDs, Set([s1, s2]))

        let roundTripped = LayoutBridge.toPersistedWorkspaceState(serverSnapshot)
        XCTAssertEqual(roundTripped.selectedWorkspaceID, wsID)
        XCTAssertEqual(roundTripped.workspaces.count, 1)
        let rtTab = roundTripped.workspaces[0].worktreeStates[0].tabs[0]
        XCTAssertEqual(rtTab.layout, guiLayout)
        XCTAssertEqual(rtTab.focusedPaneID, p2)
        XCTAssertEqual(rtTab.zoomedPaneID, p1)
        XCTAssertEqual(rtTab.panes.map(\.sessionID), [s1, s2])
    }

    func testQuitSessionsPolicyDecoupledWhenServerLayoutIsAuthoritative() {
        var settings = SessionSettings()
        settings.keepRunningOnQuit = true

        // Legacy mode (no server layout): blank-window startup forces killAttached.
        XCTAssertEqual(
            QuitSessionsPolicy.decide(
                settings: settings,
                daemonEnabled: true,
                restoreLastSession: false,
                terminateAllRequested: false,
                serverLayoutAuthoritative: false
            ),
            .killAttached
        )

        // P2-2 server-authoritative layout: Cmd+Q keeps sessions alive independently.
        XCTAssertEqual(
            QuitSessionsPolicy.decide(
                settings: settings,
                daemonEnabled: true,
                restoreLastSession: false,
                terminateAllRequested: false,
                serverLayoutAuthoritative: true
            ),
            .leaveRunning
        )

        // Explicit Option+Cmd+Q still terminates everything.
        XCTAssertEqual(
            QuitSessionsPolicy.decide(
                settings: settings,
                daemonEnabled: true,
                restoreLastSession: false,
                terminateAllRequested: true,
                serverLayoutAuthoritative: true
            ),
            .killAttached
        )
    }

    // MARK: - P2-4: Single-Host Tunnel, Askpass & Cross-Host Wire Coding

    func testSSHAskpassClassifier() {
        XCTAssertEqual(
            SSHAskpassClassifier.classify(prompt: "The authenticity of host 'prod.example.com' can't be established.\nAre you sure you want to continue connecting (yes/no/[fingerprint])?"),
            .hostKeyConfirm
        )
        XCTAssertEqual(
            SSHAskpassClassifier.classify(prompt: "Enter passphrase for key '/Users/alice/.ssh/id_ed25519':"),
            .passphrase
        )
        XCTAssertEqual(
            SSHAskpassClassifier.classify(prompt: "Verification code: "),
            .verificationCode
        )
        XCTAssertEqual(
            SSHAskpassClassifier.classify(prompt: "alice@prod.example.com's password:"),
            .password
        )
    }

    func testRemoteTunnelSSHArgumentsAndBootstrapParsing() {
        let target = SSHTarget(
            host: "dev.example.com",
            port: 2222,
            user: "yanu",
            identityFile: "~/.ssh/id_ed25519",
            displayName: "dev.example.com",
            remotePath: nil
        )
        let key = RemoteTunnelManager.hostKey(for: target)
        XCTAssertEqual(key, "yanu@dev.example.com:2222")

        let args = RemoteTunnelManager.tunnelSSHArguments(
            target: target,
            identityArguments: ["-p", "2222", "-i", "~/.ssh/id_ed25519"],
            localSocketPath: "/tmp/local.sock",
            remoteSocketPath: "/home/yanu/.treemux/server/treemux.sock"
        )
        XCTAssertTrue(args.contains("-N"))
        XCTAssertTrue(args.contains("-T"))
        XCTAssertTrue(args.contains("ExitOnForwardFailure=yes"))
        XCTAssertTrue(args.contains("/tmp/local.sock:/home/yanu/.treemux/server/treemux.sock"))
        XCTAssertEqual(args.last, target.displayName)

        let parsed = RemoteTunnelManager.parseRemoteSocketPath(
            from: "welcome\nTREEMUX_REMOTE_SOCK=/home/yanu/.treemux/server/treemux.sock\n"
        )
        XCTAssertEqual(parsed, "/home/yanu/.treemux/server/treemux.sock")
    }

    func testCrossHostAndLayoutFramesEncodeDecode() throws {
        let openReq = OpenRequestMessage(kind: "url", target: "https://example.com/docs", host: "devbox", sourceSessionID: nil)
        let frame = DaemonFrame(type: .openRequest, payload: try DaemonMessageCoding.encode(openReq))
        let wire = DaemonFrameCodec.encode(frame)

        var decoder = DaemonFrameCodec.Decoder()
        let decoded = try decoder.feed(wire)
        XCTAssertEqual(decoded.count, 1)
        XCTAssertEqual(decoded[0].type, .openRequest)
        let roundTrip = try DaemonMessageCoding.decode(OpenRequestMessage.self, from: decoded[0].payload)
        XCTAssertEqual(roundTrip, openReq)
    }
}
