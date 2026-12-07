//
//  TerminalSurface.swift
//  Treemux
//

import AppKit
import Foundation

// MARK: - Terminal surface controller protocol

@MainActor
protocol TerminalSurfaceController: AnyObject {
    var view: NSView { get }
    var onResize: ((Int, Int) -> Void)? { get set }
    var onTitleChange: ((String) -> Void)? { get set }
    var onWorkingDirectoryChange: ((String?) -> Void)? { get set }
    var onFocus: (() -> Void)? { get set }
    /// Fired when the surface receives an OSC 777 desktop-notification escape.
    /// `title` is the OSC's first field (e.g. "treemux:done"); `body` is the
    /// optional second field. Always called on the main queue.
    var onDesktopNotification: ((String, String?) -> Void)? { get set }
    /// Fired the first time the user produces input (key press) into the
    /// surface. Used by ShellSession to clear AI attention state. Always
    /// called on the main queue.
    var onUserInput: (() -> Void)? { get set }
    func sendText(_ text: String)
    func focus()
    func setFocused(_ isFocused: Bool)
}

// MARK: - Managed terminal session surface controller protocol

@MainActor
protocol ManagedTerminalSessionSurfaceController: TerminalSurfaceController {
    var isManagedSessionRunning: Bool { get }
    var onProcessExit: ((Int32?) -> Void)? { get set }
    func updateLaunchConfiguration(_ configuration: TerminalLaunchConfiguration)
    func startManagedSessionIfNeeded()
    func restartManagedSession()
    func terminateManagedSession()
}

// MARK: - Text finder action helper

func treemuxTextFinderAction(for sender: Any?) -> NSTextFinder.Action? {
    guard let menuItem = sender as? NSMenuItem else { return nil }
    return NSTextFinder.Action(rawValue: menuItem.tag)
}

// MARK: - Search binding helpers

enum TreemuxGhosttySearchNavigation: String {
    case previous
    case next
}

func treemuxGhosttySearchNavigationBindingAction(_ direction: TreemuxGhosttySearchNavigation) -> String {
    "navigate_search:\(direction.rawValue)"
}

// MARK: - Drag-and-drop text helper

func treemuxTerminalDropText(fileURLs: [URL], plainText: String?) -> String? {
    let quotedPaths = fileURLs
        .filter(\.isFileURL)
        .map(\.path)
        .filter { !$0.isEmpty }
        .map(\.shellQuoted)

    if !quotedPaths.isEmpty {
        return quotedPaths.joined(separator: " ")
    }

    guard let plainText, !plainText.isEmpty else { return nil }
    return plainText
}
