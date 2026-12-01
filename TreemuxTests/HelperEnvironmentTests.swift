//
//  HelperEnvironmentTests.swift
//  TreemuxTests
//
//  Every helper process the GUI starts carries `LLVM_PROFILE_FILE=/dev/null`:
//  a coverage-instrumented Debug build otherwise fails to write its profile
//  (cwd `/` is read-only) and prefixes "LLVM Profile Error" to the install
//  alert, or litters `.profraw` files into the terminal's cwd.
//

import XCTest
@testable import Treemux

@MainActor
final class HelperEnvironmentTests: XCTestCase {
    func testHelperEnvironmentOverridesAnExistingProfileFile() {
        let base = ["PATH": "/usr/bin", "LLVM_PROFILE_FILE": "/tmp/keep.profraw"]
        let environment = DaemonLauncher.helperEnvironment(base)
        XCTAssertEqual(environment["PATH"], "/usr/bin")
        XCTAssertEqual(environment["LLVM_PROFILE_FILE"], "/dev/null")
    }

    func testAttachLaunchConfigurationCarriesTheProfileSilencer() {
        let saved = SessionDaemonController.shared.helperPathProvider
        defer { SessionDaemonController.shared.helperPathProvider = saved }
        SessionDaemonController.shared.helperPathProvider = { "/usr/bin/true" }

        let configuration = SessionDaemonController.shared.attachLaunchConfiguration(
            sessionID: UUID(),
            baseEnvironment: ["TERM": "xterm-ghostty"],
            workingDirectory: "/tmp"
        )
        XCTAssertEqual(configuration?.environment["TERM"], "xterm-ghostty")
        XCTAssertEqual(configuration?.environment["LLVM_PROFILE_FILE"], "/dev/null")
    }
}
