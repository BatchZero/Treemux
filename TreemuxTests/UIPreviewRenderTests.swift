//
//  UIPreviewRenderTests.swift
//  TreemuxTests
//
//  DEVELOPMENT-ONLY preview harness (skipped unless TREEMUX_UI_PREVIEWS is
//  set): renders the sidebar, the tab bar and a whole-window mock offscreen
//  in both skins and writes PNGs to /tmp/treemux-preview so layout can be
//  judged without launching the app. Run with:
//    TREEMUX_UI_PREVIEWS=1 xcodebuild … test \
//      -only-testing:TreemuxTests/UIPreviewRenderTests
//

import AppKit
import SwiftUI
import XCTest
@testable import Treemux

@MainActor
final class UIPreviewRenderTests: XCTestCase {
    private let outDir = "/tmp/treemux-preview"

    func testRenderPreviews() throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["TREEMUX_UI_PREVIEWS"] != nil,
                          "set TREEMUX_UI_PREVIEWS=1 to render UI previews")
        try FileManager.default.createDirectory(atPath: outDir, withIntermediateDirectories: true)
        for (skin, nsAppearance) in [("light", NSAppearance(named: .aqua)), ("dark", NSAppearance(named: .darkAqua))] {
            let mode: AppearanceMode = skin == "light" ? .light : .dark
            let theme = ThemeManager(appearance: mode, systemAppearance: nsAppearance)

            let store = WorkspaceStore()
            let builtin = WorkspaceModel(
                id: WorkspaceModel.builtInDefaultTerminalID,
                name: "~",
                kind: .localTerminal,
                repositoryRoot: URL(fileURLWithPath: NSHomeDirectory()),
                isBuiltInDefaultTerminal: true
            )
            let root = "/Users/yanu/Documents/code/Terminal/treemux"
            let repo = WorkspaceModel(name: "treemux", kind: .repository,
                                      repositoryRoot: URL(fileURLWithPath: root))
            repo.currentBranch = "main"
            repo.worktrees = [
                worktree(root, "main", true),
                worktree(root + "/.worktrees/feat+ui", "feat/ui", false),
            ]
            repo.tabs = [
                .makeDefault(workingDirectory: root, title: "zsh"),
                .makeDefault(workingDirectory: root + "/Sources", title: "nvim"),
                .makeDefault(workingDirectory: root + "/docs", title: "vim docs"),
                .makeDefault(workingDirectory: root, title: "lazygit"),
                .makeFileBrowser(rootPath: root, rootKind: .project, title: "treemux"),
            ]
            repo.activeTabID = repo.tabs[0].id
            store.workspaces = [builtin, repo]
            store.selectedWorkspaceID = repo.id

            let language = LanguageManager(languageCode: "en")

            // Sidebar, selected workspace row.
            render(
                WorkspaceSidebarView()
                    .environment(store)
                    .environment(theme)
                    .environment(language)
                    .environment(WindowManager(store: store)),
                size: CGSize(width: 240, height: 260),
                appearance: nsAppearance,
                to: "\(outDir)/sidebar-\(skin).png"
            )

            // Tab bar composition: bar + a terminal card below, on the canvas.
            let card = RoundedRectangle(cornerRadius: Radius.lg, style: .continuous)
            render(
                VStack(spacing: 0) {
                    WorkspaceTabBarView(workspace: repo)
                    Color(hex: theme.activeTheme.terminal.background)
                        .frame(height: 72)
                        .clipShape(card)
                        .overlay(card.strokeBorder(theme.hairlineColor, lineWidth: 1))
                        .padding(.horizontal, Spacing.p8)
                        .padding(.bottom, Spacing.p8)
                }
                .background(theme.windowBackground)
                .environment(theme)
                .environment(store)
                .environment(language)
                .frame(width: 640),
                size: CGSize(width: 640, height: 120),
                appearance: nsAppearance,
                to: "\(outDir)/tabs3-\(skin).png"
            )

            // Whole-window mock: sidebar + tab bar + card, on the canvas.
            let sidebar = WorkspaceSidebarView()
                .environment(store)
                .environment(theme)
                .environment(language)
                .environment(WindowManager(store: store))
            render(
                HStack(spacing: 0) {
                    sidebar.frame(width: 240)
                    Rectangle().fill(theme.hairlineColor).frame(width: 1)
                    VStack(spacing: 0) {
                        WorkspaceTabBarView(workspace: repo)
                        Color(hex: theme.activeTheme.terminal.background)
                            .frame(maxHeight: .infinity)
                            .clipShape(card)
                            .overlay(card.strokeBorder(theme.hairlineColor, lineWidth: 1))
                            .padding(.horizontal, Spacing.p8)
                            .padding(.bottom, Spacing.p8)
                    }
                    .padding(.top, Spacing.p2)
                }
                .background(theme.windowBackground)
                .environment(theme)
                .environment(store)
                .environment(language)
                .frame(width: 900, height: 320),
                size: CGSize(width: 900, height: 320),
                appearance: nsAppearance,
                to: "\(outDir)/window-\(skin).png"
            )

            // Open Project sheet (content column alignment), local mode.
            render(
                OpenProjectSheet()
                    .environment(store).environment(theme).environment(language)
                    .background(theme.raisedColor)
                    .frame(width: 420, height: 240),
                size: CGSize(width: 420, height: 240),
                appearance: nsAppearance,
                to: "\(outDir)/open-project-\(skin).png"
            )

            // Single tab with the built-in workspace ("~").
            builtin.tabs = [.makeDefault(workingDirectory: NSHomeDirectory(), title: "zsh")]
            builtin.activeTabID = builtin.tabs[0].id
            render(
                VStack(spacing: 0) {
                    WorkspaceTabBarView(workspace: builtin)
                    Color(hex: theme.activeTheme.terminal.background)
                        .frame(height: 72)
                        .clipShape(card)
                        .overlay(card.strokeBorder(theme.hairlineColor, lineWidth: 1))
                        .padding(.horizontal, Spacing.p8)
                        .padding(.bottom, Spacing.p8)
                }
                .background(theme.windowBackground)
                .environment(theme)
                .environment(store)
                .environment(language)
                .frame(width: 640),
                size: CGSize(width: 640, height: 120),
                appearance: nsAppearance,
                to: "\(outDir)/tabs1-\(skin).png"
            )
        }
    }

    private func worktree(_ path: String, _ branch: String, _ isMain: Bool) -> WorktreeModel {
        let url = URL(fileURLWithPath: path)
        return WorktreeModel(id: WorktreeModel.stableID(for: url), path: url, branch: branch,
                             headCommit: nil, isMainWorktree: isMain)
    }

    /// Hosts `view` in an offscreen borderless window so AppKit-backed
    /// subviews (the outline view) lay out, then caches the display to PNG.
    private func render<V: View>(_ view: V, size: CGSize, appearance: NSAppearance?, to file: String) {
        let host = NSHostingView(rootView: view)
        host.frame = NSRect(origin: .zero, size: size)
        let window = NSWindow(contentRect: host.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.appearance = appearance
        window.contentView = host
        window.orderFrontRegardless()
        host.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.35))
        host.layoutSubtreeIfNeeded()
        guard let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { return }
        host.cacheDisplay(in: host.bounds, to: rep)
        if let data = rep.representation(using: .png, properties: [:]) {
            try? data.write(to: URL(fileURLWithPath: file))
        }
        window.close()
    }
}
