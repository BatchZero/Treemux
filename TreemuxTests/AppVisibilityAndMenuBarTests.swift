//
//  AppVisibilityAndMenuBarTests.swift
//  TreemuxTests
//

import AppKit
import XCTest
@testable import Treemux

@MainActor
final class AppVisibilityAndMenuBarTests: XCTestCase {

    // MARK: - AppIconVisibility settings persistence

    func testAppSettingsDefaultsToMenuBarOnlyWhenKeyMissing() throws {
        let legacyJSON = Data("{\"version\": 1}".utf8)
        let decoded = try JSONDecoder().decode(AppSettings.self, from: legacyJSON)
        XCTAssertEqual(decoded.appIconVisibility, .menuBarOnly)
    }

    func testAppSettingsRoundTripsAllIconVisibilityModes() throws {
        for mode in AppIconVisibility.allCases {
            var settings = AppSettings()
            settings.appIconVisibility = mode
            let data = try JSONEncoder().encode(settings)
            let decoded = try JSONDecoder().decode(AppSettings.self, from: data)
            XCTAssertEqual(decoded.appIconVisibility, mode)
        }
    }

    // MARK: - AppVisibilityPolicy

    func testActivationPolicyMatrix() {
        XCTAssertEqual(AppVisibilityPolicy.activationPolicy(for: .menuBarOnly, hasOpenWindows: true), .regular)
        XCTAssertEqual(AppVisibilityPolicy.activationPolicy(for: .menuBarOnly, hasOpenWindows: false), .accessory)

        XCTAssertEqual(AppVisibilityPolicy.activationPolicy(for: .dockAndMenuBar, hasOpenWindows: true), .regular)
        XCTAssertEqual(AppVisibilityPolicy.activationPolicy(for: .dockAndMenuBar, hasOpenWindows: false), .regular)

        XCTAssertEqual(AppVisibilityPolicy.activationPolicy(for: .dockOnly, hasOpenWindows: true), .regular)
        XCTAssertEqual(AppVisibilityPolicy.activationPolicy(for: .dockOnly, hasOpenWindows: false), .regular)
    }

    func testMenuBarItemVisibilityMatrix() {
        XCTAssertTrue(AppVisibilityPolicy.showsMenuBarItem(for: .menuBarOnly))
        XCTAssertTrue(AppVisibilityPolicy.showsMenuBarItem(for: .dockAndMenuBar))
        XCTAssertFalse(AppVisibilityPolicy.showsMenuBarItem(for: .dockOnly))
    }

    // MARK: - AppVisibilityController

    func testVisibilityControllerTransitionsOnWindowCloseAndReopen() {
        var appliedPolicies: [NSApplication.ActivationPolicy] = []
        var menuBarStates: [Bool] = []

        let controller = AppVisibilityController(
            visibility: .menuBarOnly,
            hasOpenWindows: true,
            applyActivationPolicy: { appliedPolicies.append($0) },
            applyMenuBarVisibility: { menuBarStates.append($0) }
        )

        XCTAssertEqual(appliedPolicies, [.regular])
        XCTAssertEqual(menuBarStates, [true])

        // Closing all windows switches to .accessory while keeping the menu bar item.
        controller.setHasOpenWindows(false)
        XCTAssertEqual(appliedPolicies, [.regular, .accessory])
        XCTAssertEqual(menuBarStates, [true])

        // Preparing to show a window restores .regular immediately.
        controller.prepareForWindowPresentation()
        XCTAssertEqual(appliedPolicies, [.regular, .accessory, .regular])
        XCTAssertEqual(menuBarStates, [true])

        // Switching to .dockOnly hides the menu bar item and keeps Dock regular.
        controller.setHasOpenWindows(false)
        controller.setVisibility(.dockOnly)
        XCTAssertEqual(appliedPolicies.last, .regular)
        XCTAssertEqual(menuBarStates, [true, false])
    }

    // MARK: - Helper staging outside Treemux.app

    func testStageServerHelperCopiesAndUpdatesOutsideAppBundle() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("treemux-stage-test-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)

        let fakeBundled = root.appendingPathComponent("bundled-helper")
        try Data("#!/bin/sh\necho v1\n".utf8).write(to: fakeBundled)
        _ = chmod(fakeBundled.path, 0o755)

        let stateDir = root.appendingPathComponent("state", isDirectory: true)

        // Pre-seed an old staged version to verify cleanup.
        let oldDir = DaemonPaths.stagedBinDirectory(stateDirectory: stateDir)
            .appendingPathComponent("0.0.29", isDirectory: true)
        try FileManager.default.createDirectory(at: oldDir, withIntermediateDirectories: true)
        try Data("old".utf8).write(to: oldDir.appendingPathComponent("treemux-helper"))

        let staged1 = DaemonLauncher.stageServerHelper(
            from: fakeBundled.path,
            stateDirectory: stateDir,
            version: "0.0.30",
            environment: [:]
        )
        let expectedPath = DaemonPaths.stagedHelperURL(stateDirectory: stateDir, version: "0.0.30").path
        let appURL = DaemonPaths.stagedServerAppURL(stateDirectory: stateDir, version: "0.0.30")
        let plistURL = appURL.appendingPathComponent("Contents/Info.plist")
        XCTAssertEqual(staged1, expectedPath)
        XCTAssertTrue(FileManager.default.isExecutableFile(atPath: staged1))
        XCTAssertTrue(FileManager.default.fileExists(atPath: plistURL.path), "staged server bundle should include Info.plist")
        let plistData = try Data(contentsOf: plistURL)
        let plist = try XCTUnwrap(PropertyListSerialization.propertyList(from: plistData, format: nil) as? [String: Any])
        XCTAssertEqual(plist["CFBundleIdentifier"] as? String, "com.batchzero.treemux.server")
        XCTAssertEqual(plist["LSUIElement"] as? Bool, true)
        XCTAssertNotNil(plist["NSMicrophoneUsageDescription"])
        XCTAssertEqual(try Data(contentsOf: URL(fileURLWithPath: staged1)), Data("#!/bin/sh\necho v1\n".utf8))
        XCTAssertFalse(FileManager.default.fileExists(atPath: oldDir.path), "older staged versions should be pruned")

        // Replacing the bundled binary with same version atomically updates the staged copy.
        try Data("#!/bin/sh\necho v1-rebuilt\n".utf8).write(to: fakeBundled)
        let staged2 = DaemonLauncher.stageServerHelper(
            from: fakeBundled.path,
            stateDirectory: stateDir,
            version: "0.0.30",
            environment: [:]
        )
        XCTAssertEqual(staged2, expectedPath)
        XCTAssertEqual(try Data(contentsOf: URL(fileURLWithPath: staged2)), Data("#!/bin/sh\necho v1-rebuilt\n".utf8))

        // Explicit TREEMUX_HELPER_PATH override bypasses staging.
        let bypassed = DaemonLauncher.stageServerHelper(
            from: fakeBundled.path,
            stateDirectory: stateDir,
            version: "0.0.30",
            environment: ["TREEMUX_HELPER_PATH": fakeBundled.path]
        )
        XCTAssertEqual(bypassed, fakeBundled.path)
    }

    // MARK: - Menu bar snapshot & icon

    func testMenuBarSnapshotFormatsMatchingAndMismatchedServerVersions() {
        let matching = MenuBarStatusSnapshot(
            appVersion: "0.0.30",
            buildNumber: "30",
            serverState: .running(activeSessions: 2),
            runningServerVersion: "0.0.30",
            bundledServerVersion: "0.0.30",
            serverPID: 4242,
            hasOpenWindows: true
        )
        XCTAssertEqual(matching.serverVersionDisplay, "0.0.30")
        XCTAssertFalse(matching.hasVersionUpdate)
        XCTAssertTrue(matching.copyableVersionSummary.contains("Treemux 0.0.30 (30)"))
        XCTAssertTrue(matching.copyableVersionSummary.contains("PID 4242"))

        let mismatched = MenuBarStatusSnapshot(
            appVersion: "0.0.31",
            buildNumber: "31",
            serverState: .running(activeSessions: 1),
            runningServerVersion: "0.0.30",
            bundledServerVersion: "0.0.31",
            serverPID: 1001,
            hasOpenWindows: false
        )
        XCTAssertTrue(mismatched.hasVersionUpdate)
        XCTAssertTrue(mismatched.serverVersionDisplay.contains("0.0.30"))
        XCTAssertTrue(mismatched.serverVersionDisplay.contains("0.0.31"))
        XCTAssertTrue(mismatched.copyableVersionSummary.contains("included 0.0.31"))

        let stopped = MenuBarStatusSnapshot(
            appVersion: "0.0.30",
            buildNumber: "30",
            serverState: .stopped,
            runningServerVersion: nil,
            bundledServerVersion: "0.0.30",
            serverPID: nil,
            hasOpenWindows: false
        )
        XCTAssertFalse(stopped.hasVersionUpdate)
        XCTAssertTrue(stopped.serverVersionDisplay.contains("0.0.30"))
        XCTAssertTrue(stopped.copyableVersionSummary.contains("stopped"))
    }

    func testMenuBarIconIsSquareTemplateImage() {
        let icon = TreemuxMenuBarIcon.makeTemplateImage()
        XCTAssertTrue(icon.isTemplate)
        XCTAssertEqual(icon.size, NSSize(width: 18, height: 18))
    }

    func testMenuBarIconBadgeResolutionAndRendering() {
        XCTAssertEqual(
            MenuBarIconBadgeState.resolve(unreadCount: 0, highestKind: nil, serverHasIssue: false),
            .none
        )
        XCTAssertEqual(
            MenuBarIconBadgeState.resolve(unreadCount: 0, highestKind: nil, serverHasIssue: true),
            .serverIssue
        )
        XCTAssertEqual(
            MenuBarIconBadgeState.resolve(unreadCount: 3, highestKind: .blocked, serverHasIssue: true),
            .attention(kind: .blocked, count: 3)
        )

        let theme = ThemeManager(appearance: .light, preset: .studio, systemAppearance: nil)
        let plain = TreemuxMenuBarIcon.makeImage(badge: .none, theme: theme)
        XCTAssertTrue(plain.isTemplate)

        let attention = TreemuxMenuBarIcon.makeImage(badge: .attention(kind: .blocked, count: 2), theme: theme)
        XCTAssertFalse(attention.isTemplate)
        XCTAssertEqual(attention.size, NSSize(width: 18, height: 18))

        let serverIssue = TreemuxMenuBarIcon.makeImage(badge: .serverIssue, theme: theme)
        XCTAssertFalse(serverIssue.isTemplate)
        XCTAssertEqual(serverIssue.size, NSSize(width: 18, height: 18))
    }
}
