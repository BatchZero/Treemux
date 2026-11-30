//
//  RemoteTmuxPolicyTests.swift
//  TreemuxTests
//

import XCTest
@testable import Treemux

final class RemoteTmuxPolicyTests: XCTestCase {
    private func record(hasTmux: Bool, prompted: Bool = true, enabled: Bool = true) -> RemoteTmuxHostRecord {
        RemoteTmuxHostRecord(hasTmux: hasTmux, prompted: prompted, enabled: enabled, checkedAt: Date(timeIntervalSince1970: 0))
    }

    func testNeverWraps() {
        XCTAssertEqual(RemoteTmuxPolicy.verdict(mode: .never, record: nil), .plain)
        XCTAssertEqual(RemoteTmuxPolicy.verdict(mode: .never, record: record(hasTmux: true)), .plain)
    }

    func testAlwaysProbesUnknownHostsAndWrapsWhenAvailable() {
        XCTAssertEqual(RemoteTmuxPolicy.verdict(mode: .always, record: nil), .probe)
        XCTAssertEqual(RemoteTmuxPolicy.verdict(mode: .always, record: record(hasTmux: true)), .wrap)
        XCTAssertEqual(RemoteTmuxPolicy.verdict(mode: .always, record: record(hasTmux: false)), .plain)
    }

    func testAskModePromptsOnceAndHonoursTheAnswer() {
        XCTAssertEqual(RemoteTmuxPolicy.verdict(mode: .ask, record: nil), .probe)
        XCTAssertEqual(RemoteTmuxPolicy.verdict(mode: .ask, record: record(hasTmux: true, prompted: false)), .probe)
        XCTAssertEqual(RemoteTmuxPolicy.verdict(mode: .ask, record: record(hasTmux: true, prompted: true, enabled: true)), .wrap)
        XCTAssertEqual(RemoteTmuxPolicy.verdict(mode: .ask, record: record(hasTmux: true, prompted: true, enabled: false)), .plain)
        XCTAssertEqual(RemoteTmuxPolicy.verdict(mode: .ask, record: record(hasTmux: false, prompted: false)), .plain)
    }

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
        // Home directory / empty → no -c flag.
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
        // Without the request the legacy set-titles injection is used.
        let plain = backend.makeLaunchConfiguration(preferredWorkingDirectory: "/srv/app", baseEnvironment: [:])
        XCTAssertTrue(plain.command.arguments.last?.contains("set-titles on") == true)
        XCTAssertFalse(plain.command.arguments.last?.hasPrefix("tmux -L") == true)
    }
}
