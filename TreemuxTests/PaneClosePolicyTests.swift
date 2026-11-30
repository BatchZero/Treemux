//
//  PaneClosePolicyTests.swift
//  TreemuxTests
//

import XCTest
@testable import Treemux

final class PaneClosePolicyTests: XCTestCase {
    func testNonDaemonPanesAlwaysTerminate() {
        XCTAssertEqual(PaneClosePolicy.decision(needsConfirmation: true, daemonManaged: false, behavior: .ask), .terminate)
        XCTAssertEqual(PaneClosePolicy.decision(needsConfirmation: true, daemonManaged: false, behavior: .keepInBackground), .terminate)
    }

    func testAskOnlyWhenAProgramIsRunning() {
        XCTAssertEqual(PaneClosePolicy.decision(needsConfirmation: true, daemonManaged: true, behavior: .ask), .ask)
        XCTAssertEqual(PaneClosePolicy.decision(needsConfirmation: false, daemonManaged: true, behavior: .ask), .terminate)
    }

    func testFixedBehaviorsNeverAsk() {
        XCTAssertEqual(PaneClosePolicy.decision(needsConfirmation: true, daemonManaged: true, behavior: .keepInBackground), .keepInBackground)
        XCTAssertEqual(PaneClosePolicy.decision(needsConfirmation: true, daemonManaged: true, behavior: .terminate), .terminate)
    }

    func testTabAggregationPrefersAskThenKeep() {
        let panes = [(needsConfirmation: false, daemonManaged: true), (needsConfirmation: true, daemonManaged: true)]
        XCTAssertEqual(PaneClosePolicy.decision(panes: panes, behavior: .ask), .ask)
        let keepOnly = [(needsConfirmation: false, daemonManaged: true), (needsConfirmation: true, daemonManaged: false)]
        XCTAssertEqual(PaneClosePolicy.decision(panes: keepOnly, behavior: .keepInBackground), .keepInBackground)
        XCTAssertEqual(PaneClosePolicy.decision(panes: [], behavior: .keepInBackground), .terminate)
    }
}
