//
//  PaneHeaderPresentation.swift
//  Treemux
//

import Foundation

/// Visual icon displayed on the leading edge of a terminal pane header.
enum PaneHeaderIcon: Equatable, Sendable {
    case agent(AgentTool)
    case symbol(String)
}

/// Enablement and visibility state for the trailing pane-header actions.
struct PaneHeaderActionsState: Equatable, Sendable {
    /// Shows the split right, split down, and move-to-new-tab buttons.
    /// Hidden while the pane is zoomed (matching Rex) and restored on unzoom.
    let showsSplitAndMoveActions: Bool
    let canSplitRight: Bool
    let canSplitDown: Bool
    let canMoveToNewTab: Bool
    let canToggleZoom: Bool
    let canClose: Bool
    let isZoomed: Bool
    let showsActions: Bool

    static func resolve(
        isMultiPane: Bool,
        isZoomed: Bool,
        isFocused: Bool,
        isHeaderHovered: Bool,
        hasSplitRight: Bool,
        hasSplitDown: Bool,
        hasMoveToNewTab: Bool,
        hasToggleZoom: Bool
    ) -> PaneHeaderActionsState {
        let multiOrZoomed = isMultiPane || isZoomed
        let showsSplitAndMove = !isZoomed
        return PaneHeaderActionsState(
            showsSplitAndMoveActions: showsSplitAndMove,
            canSplitRight: showsSplitAndMove && hasSplitRight,
            canSplitDown: showsSplitAndMove && hasSplitDown,
            canMoveToNewTab: showsSplitAndMove && isMultiPane && hasMoveToNewTab,
            canToggleZoom: multiOrZoomed && hasToggleZoom,
            canClose: multiOrZoomed,
            isZoomed: isZoomed,
            // Single panes and zoomed panes always show the action strip (with
            // pane-only actions disabled on a lone pane, matching Rex). In a
            // split layout, show actions on the focused pane or on hover.
            showsActions: !isMultiPane || isZoomed || isFocused || isHeaderHovered
        )
    }
}

/// Visual and cursor affordance state for the pane header's top-left draggable
/// title handle (Rex-inspired: hover capsule + 4-way move glyph swap +
/// open-hand cursor when the pane can be dragged).
struct PaneHeaderDragAffordanceState: Equatable, Sendable {
    /// Swaps the leading program/tool icon to the 4-way move symbol.
    let showsDragIcon: Bool
    /// Reveals the subtle hover/active capsule behind the leading title handle.
    let showsHandleSurface: Bool
    /// Uses the pressed surface fill while this pane is actively being dragged.
    let isPressedSurface: Bool
    /// Elevates unfocused split titles to primary contrast while hovered/dragged.
    let emphasizesTitle: Bool
    /// Installs an `openHand` cursor rect over the top-left drag handle.
    let showsOpenHandCursor: Bool

    static func resolve(
        canDrag: Bool,
        isTitleHovered: Bool,
        isBeingDragged: Bool,
        isAnotherPaneDragging: Bool
    ) -> PaneHeaderDragAffordanceState {
        guard canDrag else {
            return PaneHeaderDragAffordanceState(
                showsDragIcon: false,
                showsHandleSurface: false,
                isPressedSurface: false,
                emphasizesTitle: false,
                showsOpenHandCursor: false
            )
        }

        if isBeingDragged {
            return PaneHeaderDragAffordanceState(
                showsDragIcon: true,
                showsHandleSurface: true,
                isPressedSurface: true,
                emphasizesTitle: true,
                showsOpenHandCursor: false
            )
        }

        if isAnotherPaneDragging {
            return PaneHeaderDragAffordanceState(
                showsDragIcon: false,
                showsHandleSurface: false,
                isPressedSurface: false,
                emphasizesTitle: false,
                showsOpenHandCursor: false
            )
        }

        return PaneHeaderDragAffordanceState(
            showsDragIcon: isTitleHovered,
            showsHandleSurface: isTitleHovered,
            isPressedSurface: false,
            emphasizesTitle: isTitleHovered,
            showsOpenHandCursor: true
        )
    }
}

/// Pure presentation model for a terminal pane's leading header info:
/// `[Program Icon] [Program / Title] [Working Directory]`.
struct PaneHeaderPresentation: Equatable, Sendable {
    let icon: PaneHeaderIcon
    let title: String
    let displayPath: String?
    let fullPath: String?

    /// Resolves icon, concise program title, and home-abbreviated working directory
    /// without duplicating the path when a shell sets its OSC title to the cwd.
    static func resolve(
        rawTitle: String,
        displayTitle: String,
        tool: AgentTool?,
        foregroundProcessName: String?,
        reportedWorkingDirectory: String?,
        preferredWorkingDirectory: String?,
        homeDirectory: String = NSHomeDirectory()
    ) -> PaneHeaderPresentation {
        let resolvedFullPath = reportedWorkingDirectory?.nilIfEmpty
            ?? preferredWorkingDirectory?.nilIfEmpty
        let abbreviatedPath = resolvedFullPath.map {
            homeAbbreviated($0, homeDirectory: homeDirectory)
        }

        let cleanProcess = normalizedProcessName(foregroundProcessName)
        let resolvedTitle = resolveTitle(
            displayTitle: displayTitle,
            rawTitle: rawTitle,
            tool: tool,
            processName: cleanProcess,
            fullPath: resolvedFullPath,
            abbreviatedPath: abbreviatedPath
        )
        let resolvedIcon = resolveIcon(
            tool: tool,
            processName: cleanProcess,
            title: resolvedTitle
        )

        return PaneHeaderPresentation(
            icon: resolvedIcon,
            title: resolvedTitle,
            displayPath: abbreviatedPath,
            fullPath: resolvedFullPath
        )
    }

    /// Replaces the user's home directory prefix with `~`.
    static func homeAbbreviated(_ path: String, homeDirectory: String = NSHomeDirectory()) -> String {
        guard !homeDirectory.isEmpty else { return path }
        let normalizedHome = homeDirectory.hasSuffix("/") ? String(homeDirectory.dropLast()) : homeDirectory
        if path == normalizedHome { return "~" }
        if path.hasPrefix(normalizedHome + "/") {
            return "~" + path.dropFirst(normalizedHome.count)
        }
        return path
    }

    // MARK: - Private helpers

    private static func normalizedProcessName(_ raw: String?) -> String? {
        guard let raw else { return nil }
        var name = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if name.hasPrefix("-") { name.removeFirst() }
        let base = (name as NSString).lastPathComponent
        guard !base.isEmpty, !isSyntheticPIDLabel(base) else { return nil }
        return base
    }

    /// Rejects synthetic fallback labels like `"pid 28114"` emitted when a
    /// short-lived foreground process exits before its name can be resolved.
    private static func isSyntheticPIDLabel(_ name: String) -> Bool {
        guard name.lowercased().hasPrefix("pid ") else { return false }
        let digits = name.dropFirst(4)
        return !digits.isEmpty && digits.allSatisfy(\.isNumber)
    }

    private static func resolveTitle(
        displayTitle: String,
        rawTitle: String,
        tool: AgentTool?,
        processName: String?,
        fullPath: String?,
        abbreviatedPath: String?
    ) -> String {
        let trimmed = displayTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        let looksLikePathOnly = isPathLikeTitle(trimmed, fullPath: fullPath, abbreviatedPath: abbreviatedPath)

        if let tool {
            if !trimmed.isEmpty,
               !looksLikePathOnly,
               !ProgramCatalog.isShell(processName: trimmed),
               !isRawCommandInvocation(of: tool, title: trimmed) {
                return trimmed
            }
            return tool.descriptor.displayName
        }

        if let processName, !ProgramCatalog.isShell(processName: processName) {
            if !trimmed.isEmpty,
               !looksLikePathOnly,
               !ProgramCatalog.isShell(processName: trimmed) {
                return trimmed
            }
            return processName
        }

        // At an interactive shell prompt: prefer the shell basename over a
        // redundant path-only OSC title so the header reads `zsh ~/path`
        // instead of `~/path ~/path`.
        if looksLikePathOnly || trimmed.isEmpty {
            if let processName {
                return processName
            }
            let fallback = rawTitle.trimmingCharacters(in: .whitespacesAndNewlines)
            return fallback.isEmpty ? "zsh" : fallback
        }

        return trimmed
    }

    /// Returns `true` when `title` merely repeats the working directory (e.g.
    /// `~/code/treemux`, `/Users/x/code`, or `user@host: ~/code`).
    private static func isPathLikeTitle(
        _ title: String,
        fullPath: String?,
        abbreviatedPath: String?
    ) -> Bool {
        guard !title.isEmpty else { return true }
        if title == "~" || title.hasPrefix("~/") || title.hasPrefix("/") {
            return true
        }
        if let fullPath, title == fullPath { return true }
        if let abbreviatedPath, title == abbreviatedPath { return true }
        if let fullPath {
            let lastComponent = (fullPath as NSString).lastPathComponent
            if !lastComponent.isEmpty, title == lastComponent {
                return true
            }
        }
        // Common shell OSC title format: "user@host: ~/path" or "host:~/path"
        if let colonIndex = title.firstIndex(of: ":") {
            let afterColon = title[title.index(after: colonIndex)...]
                .trimmingCharacters(in: .whitespaces)
            if afterColon == "~" || afterColon.hasPrefix("~/") || afterColon.hasPrefix("/") {
                return true
            }
        }
        return false
    }

    private static func resolveIcon(
        tool: AgentTool?,
        processName: String?,
        title: String
    ) -> PaneHeaderIcon {
        if let tool {
            return .agent(tool)
        }

        let lowerProc = processName?.lowercased() ?? ""
        let lowerTitle = title.lowercased()

        if gitProcesses.contains(lowerProc) || lowerTitle.hasPrefix("git ") || lowerTitle == "git" || lowerTitle.contains("lazygit") {
            return .symbol("arrow.triangle.branch")
        }
        if editorProcesses.contains(lowerProc) {
            return .symbol("doc.text")
        }
        if remoteProcesses.contains(lowerProc) {
            return .symbol("network")
        }
        if monitorProcesses.contains(lowerProc) {
            return .symbol("gauge.with.dots.needle.bottom.50percent")
        }
        if containerProcesses.contains(lowerProc) {
            return .symbol("shippingbox")
        }
        if multiplexerProcesses.contains(lowerProc) {
            return .symbol("rectangle.split.2x2")
        }
        if devToolProcesses.contains(lowerProc) {
            return .symbol("chevron.left.forwardslash.chevron.right")
        }
        return .symbol("terminal")
    }

    /// Returns `true` when a shell's `preexec` hook wrote the raw CLI command
    /// invocation into the OSC title (e.g. `agy --dangerously-skip-permissions`
    /// or `claude --resume`). In that case, the clean tool display name reads
    /// far better than raw flags in pane headers and tabs.
    private static func isRawCommandInvocation(of tool: AgentTool, title: String) -> Bool {
        let lower = title.lowercased()
        let firstToken = lower.split(whereSeparator: \.isWhitespace).first.map(String.init) ?? lower
        let executableBasename = (firstToken as NSString).lastPathComponent
        if tool.descriptor.processNames.contains(executableBasename) {
            return true
        }
        return false
    }

    private static let gitProcesses: Set<String> = [
        "git", "lazygit", "tig", "gitui", "gh", "delta", "jj",
    ]
    private static let editorProcesses: Set<String> = [
        "vim", "nvim", "vi", "nano", "hx", "helix", "emacs", "micro", "less", "bat",
    ]
    private static let remoteProcesses: Set<String> = [
        "ssh", "mosh", "mosh-client", "sftp", "scp", "rsync", "curl", "http", "xh",
    ]
    private static let monitorProcesses: Set<String> = [
        "top", "htop", "btop", "glances", "asitop", "btm",
    ]
    private static let containerProcesses: Set<String> = [
        "docker", "podman", "kubectl", "k9s", "helm", "orb", "colima",
    ]
    private static let multiplexerProcesses: Set<String> = [
        "tmux", "screen", "zellij",
    ]
    private static let devToolProcesses: Set<String> = [
        "swift", "xcodebuild", "cargo", "rustc", "go", "node", "bun", "deno",
        "python", "python3", "ruby", "java", "npm", "pnpm", "yarn", "make", "cmake", "zig",
    ]
}

// MARK: - Tab bar live presentation

/// Leading icon grammar for a workspace tab: one or more distinct program/tool
/// icons representing the panes inside the tab (up to `maxIcons`), or a single
/// folder/terminal fallback glyph.
enum WorkspaceTabLeadingIcon: Equatable, Sendable {
    static let maxIcons = 4

    case icons([PaneHeaderIcon])
    case symbol(String)
}

/// Live title and icon resolved for one workspace tab. Reading the live
/// focused `ShellSession` directly lets SwiftUI Observation refresh the tab
/// immediately whenever the title, foreground process, tool, or focus changes,
/// instead of waiting for a state-save checkpoint.
struct WorkspaceTabPresentation: Equatable, Sendable {
    let title: String
    let icon: WorkspaceTabLeadingIcon

    static func resolve(
        kind: WorkspaceTabKind,
        storedTitle: String,
        isManuallyNamed: Bool,
        focusedPane: PaneHeaderPresentation?,
        paneIcons: [PaneHeaderIcon]
    ) -> WorkspaceTabPresentation {
        if kind == .fileBrowser {
            return WorkspaceTabPresentation(
                title: storedTitle,
                icon: .symbol("folder")
            )
        }

        let title: String
        if isManuallyNamed {
            title = storedTitle
        } else if let focusedTitle = focusedPane?.title, !focusedTitle.isEmpty {
            title = focusedTitle
        } else {
            title = storedTitle
        }

        // Deduplicate pane icons in layout order. When a tab mixes specialized
        // programs (agents, git, editors, ssh…) with plain shells, omit the
        // generic `terminal` icon so distinct tools stand out cleanly.
        var distinct: [PaneHeaderIcon] = []
        for candidate in paneIcons where !distinct.contains(candidate) {
            distinct.append(candidate)
        }
        let nonGeneric = distinct.filter { $0 != .symbol("terminal") }
        let chosen = nonGeneric.isEmpty ? distinct : nonGeneric

        let icon: WorkspaceTabLeadingIcon
        if !chosen.isEmpty {
            let limited = Array(chosen.prefix(WorkspaceTabLeadingIcon.maxIcons))
            if limited.count == 1, case .symbol(let symbolName) = limited[0] {
                icon = .symbol(symbolName)
            } else {
                icon = .icons(limited)
            }
        } else if let focusedIcon = focusedPane?.icon {
            switch focusedIcon {
            case .agent:
                icon = .icons([focusedIcon])
            case .symbol(let name):
                icon = .symbol(name)
            }
        } else {
            icon = .symbol("terminal")
        }

        return WorkspaceTabPresentation(title: title, icon: icon)
    }

    @MainActor
    static func resolve(
        tab: WorkspaceTabStateRecord,
        controller: WorkspaceSessionController?
    ) -> WorkspaceTabPresentation {
        guard tab.kind == .terminal, let controller else {
            return resolve(
                kind: tab.kind,
                storedTitle: tab.title,
                isManuallyNamed: tab.isManuallyNamed,
                focusedPane: nil,
                paneIcons: []
            )
        }

        let focusedPaneID = controller.focusedPaneID ?? controller.layout.firstPaneID
        var paneIcons: [PaneHeaderIcon] = []
        var focusedPane: PaneHeaderPresentation?

        for paneID in controller.layout.paneIDs {
            guard let session = controller.session(for: paneID) else { continue }
            let presentation = PaneHeaderPresentation.resolve(
                rawTitle: session.title,
                displayTitle: session.displayTitle,
                tool: session.activity.tool,
                foregroundProcessName: session.activity.foregroundProcess?.name,
                reportedWorkingDirectory: session.reportedWorkingDirectory,
                preferredWorkingDirectory: session.preferredWorkingDirectory
            )
            paneIcons.append(presentation.icon)
            if paneID == focusedPaneID {
                focusedPane = presentation
            }
        }

        return resolve(
            kind: tab.kind,
            storedTitle: tab.title,
            isManuallyNamed: tab.isManuallyNamed,
            focusedPane: focusedPane,
            paneIcons: paneIcons
        )
    }
}
