//
//  ProcessTreeTests.swift
//  TreemuxTests
//

import XCTest
@testable import Treemux

final class ProcessTreeTests: XCTestCase {

    // MARK: - processEnvironment

    func testProcessEnvironmentReadsOwnEnvVars() {
        let myPID = ProcessInfo.processInfo.processIdentifier
        let env = ProcessTree.processEnvironment(pid: myPID)
        XCTAssertNotNil(env, "Must be able to read own process environment")
        // PATH is present in virtually every process.
        XCTAssertNotNil(env?["PATH"], "Environment must contain PATH")
    }

    func testProcessEnvironmentReturnsNilForInvalidPID() {
        let env = ProcessTree.processEnvironment(pid: -999)
        XCTAssertNil(env)
    }

    // MARK: - parseTmuxClientList

    func testParseTmuxClientListValid() {
        let output = """
        12345 mysession
        67890 another
        """
        let clients = ProcessTree.parseTmuxClientList(output)
        XCTAssertEqual(clients.count, 2)
        XCTAssertEqual(clients[0].clientPID, 12345)
        XCTAssertEqual(clients[0].sessionName, "mysession")
        XCTAssertEqual(clients[1].clientPID, 67890)
        XCTAssertEqual(clients[1].sessionName, "another")
    }

    func testParseTmuxClientListEmpty() {
        XCTAssertTrue(ProcessTree.parseTmuxClientList("").isEmpty)
    }

    func testParseTmuxClientListMalformedLinesSkipped() {
        let output = """
        12345 ok
        not-a-pid bad
        99999 fine
        """
        let clients = ProcessTree.parseTmuxClientList(output)
        XCTAssertEqual(clients.count, 2)
        XCTAssertEqual(clients[0].sessionName, "ok")
        XCTAssertEqual(clients[1].sessionName, "fine")
    }

    // MARK: - tmuxSessionForPane

    func testTmuxSessionForPaneMatchesClientByEnv() {
        let clients: [(clientPID: pid_t, sessionName: String)] = [
            (90475, "2"),
            (91092, "4")
        ]
        let env: (pid_t) -> [String: String]? = { pid in
            switch pid {
            case 90475: return ["TREEMUX_PANE_ID": "pane-A"]
            case 91092: return ["TREEMUX_PANE_ID": "pane-B"]
            default: return nil
            }
        }
        XCTAssertEqual(ProcessTree.tmuxSessionForPane(paneID: "pane-B", clients: clients, env: env), "4")
        XCTAssertEqual(ProcessTree.tmuxSessionForPane(paneID: "pane-A", clients: clients, env: env), "2")
    }

    func testTmuxSessionForPaneReturnsNilWhenNoEnvMatch() {
        let clients: [(clientPID: pid_t, sessionName: String)] = [(1, "s")]
        let env: (pid_t) -> [String: String]? = { _ in ["TREEMUX_PANE_ID": "other"] }
        XCTAssertNil(ProcessTree.tmuxSessionForPane(paneID: "mine", clients: clients, env: env))
    }

    func testTmuxSessionForPaneSkipsUnreadableEnv() {
        // Simulates a client whose environment can't be read (nil), followed by a
        // readable client that matches — mirrors the real case where some processes'
        // env is hidden from KERN_PROCARGS2.
        let clients: [(clientPID: pid_t, sessionName: String)] = [(10, "x"), (20, "y")]
        let env: (pid_t) -> [String: String]? = { pid in
            pid == 20 ? ["TREEMUX_PANE_ID": "mine"] : nil
        }
        XCTAssertEqual(ProcessTree.tmuxSessionForPane(paneID: "mine", clients: clients, env: env), "y")
    }
}
