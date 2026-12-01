//
//  RemotePersistencePromptTests.swift
//  TreemuxTests
//
//  The tmux prompt must show exactly one prominent (default) button and its
//  titles must come from the AppKit localization bundle.
//

import XCTest
@testable import Treemux

@MainActor
final class RemotePersistencePromptTests: XCTestCase {

    func testPromptHasExactlyOneDefaultButtonAndItIsTheConservativeAnswer() {
        let alert = RemotePersistencePrompt.makeAlert(host: "example.com")

        XCTAssertEqual(alert.buttons.count, 3)
        XCTAssertEqual(
            alert.buttons.filter { $0.keyEquivalent == "\r" }.count, 1,
            "`addButton` marks the first button as default; a second Return button renders two blue buttons"
        )
        XCTAssertEqual(alert.buttons[RemotePersistencePrompt.ButtonIndex.none.rawValue].keyEquivalent, "\r")
        XCTAssertTrue(alert.messageText.contains("example.com"))
    }

    func testPromptTitlesFollowAppKitBundle() {
        let previous = L10n.bundle
        defer { L10n.bundle = previous }

        L10n.setLanguage("zh-Hans")
        let alert = RemotePersistencePrompt.makeAlert(host: "host")
        XCTAssertEqual(alert.messageText, "使用 tmux 保持「host」上的会话？")
        XCTAssertEqual(alert.buttons.map(\.title), ["使用 tmux", "安装 Treemux Server…", "不保持会话"])
    }
}
