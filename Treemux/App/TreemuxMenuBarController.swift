//
//  TreemuxMenuBarController.swift
//  Treemux
//

import AppKit
import SwiftUI

/// Snapshot of version and daemon state rendered inside the menu bar dropdown.
struct MenuBarStatusSnapshot: Equatable {
    enum ServerState: Equatable {
        case running(activeSessions: Int)
        case stopped
        case disabled
    }

    var appVersion: String
    var buildNumber: String
    var serverState: ServerState
    var runningServerVersion: String?
    var bundledServerVersion: String
    var serverPID: Int32?
    var hasOpenWindows: Bool

    /// True when the daemon is running a different version than the bundled app.
    var hasVersionUpdate: Bool {
        guard case .running = serverState,
              let running = runningServerVersion,
              !running.isEmpty else {
            return false
        }
        return running != bundledServerVersion
    }

    /// Compact server version summary displayed in the Version row.
    /// Matches Rex's "X running, Y included" wording when versions diverge.
    var serverVersionDisplay: String {
        switch serverState {
        case .running:
            guard let running = runningServerVersion, !running.isEmpty else {
                return bundledServerVersion
            }
            if running == bundledServerVersion {
                return running
            }
            let format = String(localized: "%@ running, %@ included", bundle: L10n.bundle)
            return String(format: format, running, bundledServerVersion)
        case .stopped, .disabled:
            let format = String(localized: "%@ included", bundle: L10n.bundle)
            return String(format: format, bundledServerVersion)
        }
    }

    /// Multi-line plain-text summary placed on the pasteboard by Copy Version Info.
    var copyableVersionSummary: String {
        let appLine = buildNumber.isEmpty
            ? "Treemux \(appVersion)"
            : "Treemux \(appVersion) (\(buildNumber))"
        let stateDescription: String
        switch serverState {
        case .running(let sessions):
            let version = runningServerVersion ?? bundledServerVersion
            let pidPart = serverPID.map { ", PID \($0)" } ?? ""
            let includedPart = version == bundledServerVersion ? "" : ", included \(bundledServerVersion)"
            stateDescription = "running (\(version)\(includedPart)\(pidPart), \(sessions) active sessions)"
        case .stopped:
            stateDescription = "stopped (included \(bundledServerVersion))"
        case .disabled:
            stateDescription = "disabled (included \(bundledServerVersion))"
        }
        return "\(appLine)\nTreemux Server: \(stateDescription)"
    }
}

/// Visual indicator state overlaid on the macOS menu bar icon so background
/// agent attention and server health remain visible even when the Dock icon
/// is hidden (`menuBarOnly`).
enum MenuBarIconBadgeState: Equatable {
    case none
    case attention(kind: AgentAttentionKind, count: Int)
    case serverIssue

    static func resolve(
        unreadCount: Int,
        highestKind: AgentAttentionKind?,
        serverHasIssue: Bool
    ) -> MenuBarIconBadgeState {
        if unreadCount > 0 {
            return .attention(kind: highestKind ?? .done, count: unreadCount)
        }
        if serverHasIssue {
            return .serverIssue
        }
        return .none
    }

    var toolTip: String {
        switch self {
        case .none:
            return String(localized: "Treemux", bundle: L10n.bundle)
        case .attention(_, let count):
            let format = String(localized: "Treemux — %lld notifications", bundle: L10n.bundle)
            return String(format: format, Int64(count))
        case .serverIssue:
            return String(localized: "Treemux — Server unavailable", bundle: L10n.bundle)
        }
    }
}

/// Draws the monochrome template glyph used in the macOS menu bar (`NSStatusItem`),
/// echoing Treemux's iconic `Λ` mark from `AppIcon.appiconset`, with an optional
/// semantic status dot when background attention or server issues need visibility.
enum TreemuxMenuBarIcon {
    static func makeTemplateImage() -> NSImage {
        let size = NSSize(width: 18, height: 18)
        let image = NSImage(size: size, flipped: false) { _ in
            NSColor.black.setFill()
            drawLambdaPath().fill()
            return true
        }
        image.isTemplate = true
        image.accessibilityDescription = "Treemux"
        return image
    }

    @MainActor
    static func makeImage(badge: MenuBarIconBadgeState, theme: ThemeManager) -> NSImage {
        guard badge != .none else { return makeTemplateImage() }
        let dotColor: Color = switch badge {
        case .none:
            theme.accentColor
        case .attention(let kind, _):
            switch kind {
            case .blocked: theme.warningColor
            case .error: theme.dangerColor
            case .done, .longCommand: theme.successColor
            }
        case .serverIssue:
            theme.dangerColor
        }
        let nsDotColor = NSColor(dotColor)
        let size = NSSize(width: 18, height: 18)
        let image = NSImage(size: size, flipped: false) { _ in
            NSColor.labelColor.setFill()
            drawLambdaPath().fill()

            // Punch a subtle cutout around the top-right badge dot so it stays crisp
            // against both Light and Dark macOS menu bars.
            let dotDiameter: CGFloat = 5.5
            let dotOrigin = NSPoint(x: 18.0 - dotDiameter - 0.75, y: 18.0 - dotDiameter - 0.75)
            let dotRect = NSRect(origin: dotOrigin, size: NSSize(width: dotDiameter, height: dotDiameter))
            let cutoutRect = dotRect.insetBy(dx: -1.1, dy: -1.1)
            NSGraphicsContext.current?.compositingOperation = .clear
            NSBezierPath(ovalIn: cutoutRect).fill()
            NSGraphicsContext.current?.compositingOperation = .sourceOver

            nsDotColor.setFill()
            NSBezierPath(ovalIn: dotRect).fill()
            return true
        }
        image.isTemplate = false
        image.accessibilityDescription = badge.toolTip
        return image
    }

    private static func drawLambdaPath() -> NSBezierPath {
        let path = NSBezierPath()
        path.move(to: NSPoint(x: 9.0, y: 15.4))
        path.line(to: NSPoint(x: 15.0, y: 2.6))
        path.line(to: NSPoint(x: 11.6, y: 2.6))
        path.line(to: NSPoint(x: 9.0, y: 8.2))
        path.line(to: NSPoint(x: 6.4, y: 2.6))
        path.line(to: NSPoint(x: 3.0, y: 2.6))
        path.close()
        return path
    }
}

/// Owns the macOS menu bar (`NSStatusItem`) icon and its Rex-style status menu.
@MainActor
final class TreemuxMenuBarController: NSObject, NSMenuDelegate {
    struct Actions {
        var showMainWindow: () -> Void
        var openSettings: () -> Void
        var checkForUpdates: () -> Void
        var quit: () -> Void
        var quitAndTerminateAll: () -> Void
        var settingsShortcut: () -> (key: String, modifiers: NSEvent.ModifierFlags)?
        var currentThemeManager: () -> ThemeManager
        var currentLocale: () -> Locale
        var hasOpenWindows: () -> Bool
    }

    private let actions: Actions
    private let daemon: SessionDaemonController
    private var statusItem: NSStatusItem?
    private var badgeState: MenuBarIconBadgeState = .none
    private let menu = NSMenu()

    init(
        actions: Actions,
        daemon: SessionDaemonController = .shared
    ) {
        self.actions = actions
        self.daemon = daemon
        super.init()
        menu.delegate = self
        menu.autoenablesItems = false
    }

    deinit {
        if let statusItem {
            NSStatusBar.system.removeStatusItem(statusItem)
        }
    }

    func setVisible(_ visible: Bool) {
        guard !DaemonLauncher.isRunningUnderTests else { return }
        if visible {
            if statusItem == nil {
                let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
                item.menu = menu
                statusItem = item
                applyStatusItemIcon()
            }
        } else if let item = statusItem {
            NSStatusBar.system.removeStatusItem(item)
            statusItem = nil
        }
    }

    func updateBadgeState(_ newState: MenuBarIconBadgeState) {
        guard newState != badgeState else { return }
        badgeState = newState
        applyStatusItemIcon()
    }

    private func applyStatusItemIcon() {
        guard let button = statusItem?.button else { return }
        button.image = TreemuxMenuBarIcon.makeImage(badge: badgeState, theme: actions.currentThemeManager())
        button.toolTip = badgeState.toolTip
    }

    // MARK: - NSMenuDelegate

    func menuWillOpen(_ menu: NSMenu) {
        rebuildMenu()
        // Refresh the live daemon snapshot asynchronously if the server is
        // already running; never auto-launch a stopped daemon just for viewing.
        if daemon.configuration.enabled {
            Task { [weak self] in
                guard let self else { return }
                let connected = await self.daemon.ensureConnected(launchIfNeeded: false)
                if connected {
                    await self.daemon.refreshSessions()
                }
            }
        }
    }

    // MARK: - Snapshot & Menu Construction

    func currentSnapshot() -> MenuBarStatusSnapshot {
        let info = Bundle.main.infoDictionary
        let appVersion = (info?["CFBundleShortVersionString"] as? String) ?? daemon.bundledVersion
        let buildNumber = (info?["CFBundleVersion"] as? String) ?? ""

        let state: MenuBarStatusSnapshot.ServerState
        if !daemon.configuration.enabled {
            state = .disabled
        } else if daemon.isAvailable {
            state = .running(activeSessions: daemon.aliveSessionCount)
        } else {
            state = .stopped
        }

        return MenuBarStatusSnapshot(
            appVersion: appVersion,
            buildNumber: buildNumber,
            serverState: state,
            runningServerVersion: daemon.serverVersion,
            bundledServerVersion: daemon.bundledVersion,
            serverPID: daemon.serverPID,
            hasOpenWindows: actions.hasOpenWindows()
        )
    }

    private func rebuildMenu() {
        menu.removeAllItems()

        let snapshot = currentSnapshot()
        let themeManager = actions.currentThemeManager()
        let locale = actions.currentLocale()

        // Measure the version row first so both custom rows share a width wide
        // enough for mismatched version strings without clipping.
        let versionContent = MenuBarVersionRowView(snapshot: snapshot) {
            Self.copyToPasteboard(snapshot.copyableVersionSummary)
        }
        .environment(themeManager)
        .environment(\.locale, locale)

        let versionHost = NSHostingView(rootView: versionContent)
        let versionFitting = versionHost.fittingSize
        let menuWidth = max(296, ceil(versionFitting.width))
        versionHost.frame = NSRect(origin: .zero, size: NSSize(width: menuWidth, height: max(54, ceil(versionFitting.height))))

        // 1. Server status header row with native submenu (`>`).
        let statusContent = MenuBarServerStatusRowView(snapshot: snapshot)
            .environment(themeManager)
            .environment(\.locale, locale)
        let statusHost = NSHostingView(rootView: statusContent)
        let statusFitting = statusHost.fittingSize
        statusHost.frame = NSRect(origin: .zero, size: NSSize(width: menuWidth, height: max(56, ceil(statusFitting.height))))

        let statusItem = NSMenuItem()
        statusItem.view = statusHost
        statusItem.submenu = buildServerSubmenu(snapshot: snapshot)
        menu.addItem(statusItem)

        // 1b. Active remote Treemux Server tunnels (P2-4).
        let remoteTunnels = RemoteTunnelManager.shared.sortedSnapshots
        if !remoteTunnels.isEmpty {
            menu.addItem(.separator())
            let header = NSMenuItem(
                title: String(localized: "Remote Servers", bundle: L10n.bundle),
                action: nil,
                keyEquivalent: ""
            )
            header.isEnabled = false
            menu.addItem(header)

            for tunnel in remoteTunnels {
                let stateLabel: String
                switch tunnel.state {
                case .connected:
                    let format = String(localized: "%@ — Connected (%lld)", bundle: L10n.bundle)
                    stateLabel = String(format: format, tunnel.displayName, Int64(tunnel.aliveSessionCount))
                case .connecting:
                    let format = String(localized: "%@ — Connecting…", bundle: L10n.bundle)
                    stateLabel = String(format: format, tunnel.displayName)
                case .reconnecting:
                    let format = String(localized: "%@ — Reconnecting…", bundle: L10n.bundle)
                    stateLabel = String(format: format, tunnel.displayName)
                case .disconnected:
                    let format = String(localized: "%@ — Disconnected", bundle: L10n.bundle)
                    stateLabel = String(format: format, tunnel.displayName)
                case .failed:
                    let format = String(localized: "%@ — Error", bundle: L10n.bundle)
                    stateLabel = String(format: format, tunnel.displayName)
                }
                let item = NSMenuItem(title: stateLabel, action: nil, keyEquivalent: "")
                item.submenu = buildRemoteTunnelSubmenu(tunnel: tunnel)
                menu.addItem(item)
            }
        }

        menu.addItem(.separator())

        // 2. Version info row with copy button.
        let versionItem = NSMenuItem()
        versionItem.view = versionHost
        menu.addItem(versionItem)

        menu.addItem(.separator())

        // 3. Window & app actions.
        let showTitle = snapshot.hasOpenWindows
            ? String(localized: "Show Treemux", bundle: L10n.bundle)
            : String(localized: "Open Treemux", bundle: L10n.bundle)
        let showItem = NSMenuItem(title: showTitle, action: #selector(handleShowMainWindow), keyEquivalent: "")
        showItem.target = self
        menu.addItem(showItem)

        let updatesItem = NSMenuItem(
            title: String(localized: "Check for Updates…", bundle: L10n.bundle),
            action: #selector(handleCheckForUpdates),
            keyEquivalent: ""
        )
        updatesItem.target = self
        menu.addItem(updatesItem)

        let settingsItem = NSMenuItem(
            title: String(localized: "Settings…", bundle: L10n.bundle),
            action: #selector(handleOpenSettings),
            keyEquivalent: ""
        )
        settingsItem.target = self
        if let shortcut = actions.settingsShortcut() {
            settingsItem.keyEquivalent = shortcut.key
            settingsItem.keyEquivalentModifierMask = shortcut.modifiers
        } else {
            settingsItem.keyEquivalent = ""
            settingsItem.keyEquivalentModifierMask = []
        }
        menu.addItem(settingsItem)

        menu.addItem(.separator())

        // 4. Quit + Option-alternate "Quit and Terminate All".
        let quitItem = NSMenuItem(
            title: String(localized: "Quit Treemux", bundle: L10n.bundle),
            action: #selector(handleQuit),
            keyEquivalent: "q"
        )
        quitItem.keyEquivalentModifierMask = [.command]
        quitItem.target = self
        menu.addItem(quitItem)

        let quitAllItem = NSMenuItem(
            title: String(localized: "Quit and Terminate All", bundle: L10n.bundle),
            action: #selector(handleQuitAndTerminateAll),
            keyEquivalent: "q"
        )
        quitAllItem.keyEquivalentModifierMask = [.command, .option]
        quitAllItem.isAlternate = true
        quitAllItem.target = self
        menu.addItem(quitAllItem)
    }

    private func buildServerSubmenu(snapshot: MenuBarStatusSnapshot) -> NSMenu {
        let submenu = NSMenu()
        submenu.autoenablesItems = false

        switch snapshot.serverState {
        case .running(let activeSessions):
            let sessionsFormat = String(localized: "Active sessions: %lld", bundle: L10n.bundle)
            let sessionsInfo = NSMenuItem(
                title: String(format: sessionsFormat, Int64(activeSessions)),
                action: nil,
                keyEquivalent: ""
            )
            sessionsInfo.isEnabled = false
            submenu.addItem(sessionsInfo)

            if let pid = snapshot.serverPID {
                let pidFormat = String(localized: "Process ID: %lld", bundle: L10n.bundle)
                let pidInfo = NSMenuItem(
                    title: String(format: pidFormat, Int64(pid)),
                    action: nil,
                    keyEquivalent: ""
                )
                pidInfo.isEnabled = false
                submenu.addItem(pidInfo)
            }

            submenu.addItem(.separator())

            let restartTitle: String
            if snapshot.hasVersionUpdate {
                let format = activeSessions > 0
                    ? String(localized: "Restart Server to Update to %@…", bundle: L10n.bundle)
                    : String(localized: "Restart Server to Update to %@", bundle: L10n.bundle)
                restartTitle = String(format: format, snapshot.bundledServerVersion)
            } else {
                restartTitle = activeSessions > 0
                    ? String(localized: "Restart Server…", bundle: L10n.bundle)
                    : String(localized: "Restart Server", bundle: L10n.bundle)
            }
            let restartItem = NSMenuItem(title: restartTitle, action: #selector(handleRestartServer), keyEquivalent: "")
            restartItem.target = self
            submenu.addItem(restartItem)

            let stopTitle = activeSessions > 0
                ? String(localized: "Stop Server…", bundle: L10n.bundle)
                : String(localized: "Stop Server", bundle: L10n.bundle)
            let stopItem = NSMenuItem(title: stopTitle, action: #selector(handleStopServer), keyEquivalent: "")
            stopItem.target = self
            submenu.addItem(stopItem)

        case .stopped:
            let startItem = NSMenuItem(
                title: String(localized: "Start Server", bundle: L10n.bundle),
                action: #selector(handleStartServer),
                keyEquivalent: ""
            )
            startItem.target = self
            submenu.addItem(startItem)

        case .disabled:
            let disabledItem = NSMenuItem(
                title: String(localized: "Session persistence is disabled in Settings", bundle: L10n.bundle),
                action: nil,
                keyEquivalent: ""
            )
            disabledItem.isEnabled = false
            submenu.addItem(disabledItem)
        }

        submenu.addItem(.separator())

        let logItem = NSMenuItem(
            title: String(localized: "Open Server Log", bundle: L10n.bundle),
            action: #selector(handleOpenServerLog),
            keyEquivalent: ""
        )
        logItem.target = self
        logItem.isEnabled = FileManager.default.fileExists(atPath: daemon.serverLogURL.path)
        submenu.addItem(logItem)

        return submenu
    }

    private func buildRemoteTunnelSubmenu(tunnel: RemoteTunnelSnapshot) -> NSMenu {
        let submenu = NSMenu()
        submenu.autoenablesItems = false

        if let version = tunnel.serverVersion {
            let verFormat = String(localized: "Server Version: %@", bundle: L10n.bundle)
            let verItem = NSMenuItem(title: String(format: verFormat, version), action: nil, keyEquivalent: "")
            verItem.isEnabled = false
            submenu.addItem(verItem)
        }
        let sessionsFormat = String(localized: "Active sessions: %lld", bundle: L10n.bundle)
        let sessionsInfo = NSMenuItem(
            title: String(format: sessionsFormat, Int64(tunnel.aliveSessionCount)),
            action: nil,
            keyEquivalent: ""
        )
        sessionsInfo.isEnabled = false
        submenu.addItem(sessionsInfo)

        submenu.addItem(.separator())

        let reconnectItem = NSMenuItem(
            title: String(localized: "Reconnect Tunnel", bundle: L10n.bundle),
            action: #selector(handleReconnectRemoteTunnel(_:)),
            keyEquivalent: ""
        )
        reconnectItem.target = self
        reconnectItem.representedObject = tunnel.hostKey
        submenu.addItem(reconnectItem)

        let disconnectItem = NSMenuItem(
            title: String(localized: "Disconnect Tunnel", bundle: L10n.bundle),
            action: #selector(handleDisconnectRemoteTunnel(_:)),
            keyEquivalent: ""
        )
        disconnectItem.target = self
        disconnectItem.representedObject = tunnel.hostKey
        disconnectItem.isEnabled = (tunnel.state != .disconnected)
        submenu.addItem(disconnectItem)

        return submenu
    }

    @objc private func handleReconnectRemoteTunnel(_ sender: NSMenuItem) {
        guard let hostKey = sender.representedObject as? String else { return }
        RemoteTunnelManager.shared.reconnect(hostKey: hostKey)
    }

    @objc private func handleDisconnectRemoteTunnel(_ sender: NSMenuItem) {
        guard let hostKey = sender.representedObject as? String else { return }
        RemoteTunnelManager.shared.disconnect(hostKey: hostKey)
    }

    // MARK: - Actions

    @objc private func handleShowMainWindow() {
        actions.showMainWindow()
    }

    @objc private func handleCheckForUpdates() {
        NSApp.activate(ignoringOtherApps: true)
        actions.checkForUpdates()
    }

    @objc private func handleOpenSettings() {
        actions.openSettings()
    }

    @objc private func handleQuit() {
        actions.quit()
    }

    @objc private func handleQuitAndTerminateAll() {
        actions.quitAndTerminateAll()
    }

    @objc private func handleStartServer() {
        Task { [weak self] in
            await self?.daemon.startServer()
        }
    }

    @objc private func handleRestartServer() {
        let activeSessions = daemon.aliveSessionCount
        if activeSessions > 0 {
            let format = String(localized: "Restarting the server will terminate %lld active terminal sessions.", bundle: L10n.bundle)
            guard confirmDestructiveServerAction(
                title: String(localized: "Restart Treemux Server?", bundle: L10n.bundle),
                message: String(format: format, Int64(activeSessions)),
                confirmTitle: String(localized: "Restart Server", bundle: L10n.bundle)
            ) else { return }
        }
        Task { [weak self] in
            await self?.daemon.restartServer()
        }
    }

    @objc private func handleStopServer() {
        let activeSessions = daemon.aliveSessionCount
        if activeSessions > 0 {
            let format = String(localized: "Stopping the server will terminate %lld active terminal sessions.", bundle: L10n.bundle)
            guard confirmDestructiveServerAction(
                title: String(localized: "Stop Treemux Server?", bundle: L10n.bundle),
                message: String(format: format, Int64(activeSessions)),
                confirmTitle: String(localized: "Stop Server", bundle: L10n.bundle)
            ) else { return }
        }
        Task { [weak self] in
            await self?.daemon.stopServer(ifIdle: false)
        }
    }

    @objc private func handleOpenServerLog() {
        let url = daemon.serverLogURL
        guard FileManager.default.fileExists(atPath: url.path) else { return }
        NSWorkspace.shared.open(url)
    }

    private func confirmDestructiveServerAction(
        title: String,
        message: String,
        confirmTitle: String
    ) -> Bool {
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = title
        alert.informativeText = message
        let confirm = alert.addButton(withTitle: confirmTitle)
        confirm.hasDestructiveAction = true
        // Clear default key equivalent on the destructive button so Return maps to Cancel.
        confirm.keyEquivalent = ""
        let cancel = alert.addButton(withTitle: String(localized: "Cancel", bundle: L10n.bundle))
        cancel.keyEquivalent = "\r"
        return alert.runModal() == .alertFirstButtonReturn
    }

    private static func copyToPasteboard(_ string: String) {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(string, forType: .string)
    }
}

// MARK: - SwiftUI Menu Row Views

private struct MenuBarServerStatusRowView: View {
    let snapshot: MenuBarStatusSnapshot
    @Environment(ThemeManager.self) private var theme
    @State private var isHovered = false

    private var statusDotColor: Color {
        switch snapshot.serverState {
        case .running:
            return theme.successColor
        case .stopped, .disabled:
            return theme.textMuted
        }
    }

    private var statusLabel: LocalizedStringKey {
        switch snapshot.serverState {
        case .running:
            return "Running"
        case .stopped:
            return "Stopped"
        case .disabled:
            return "Disabled"
        }
    }

    var body: some View {
        HStack(spacing: Spacing.p12) {
            Image(nsImage: NSApp.applicationIconImage)
                .resizable()
                .interpolation(.high)
                .frame(width: 34, height: 34)
                .clipShape(RoundedRectangle(cornerRadius: Radius.md, style: .continuous))

            VStack(alignment: .leading, spacing: Spacing.p2) {
                Text("Treemux Server")
                    .font(DesignFonts.sectionTitle)
                    .foregroundStyle(theme.textPrimary)

                HStack(spacing: Spacing.p8) {
                    Circle()
                        .fill(statusDotColor)
                        .frame(width: 7, height: 7)
                    Text(statusLabel)
                        .font(DesignFonts.callout)
                        .foregroundStyle(theme.textSecondary)
                }
            }

            Spacer(minLength: Spacing.p12)

            Image(systemName: "chevron.right")
                .font(DesignFonts.glyph(11, weight: .semibold))
                .foregroundStyle(theme.textMuted)
        }
        .padding(.horizontal, Spacing.p12)
        .padding(.vertical, Spacing.p8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: Radius.md, style: .continuous)
                .fill(isHovered ? theme.hoverColor : .clear)
                .padding(.horizontal, Spacing.p4)
        )
        .contentShape(Rectangle())
        .onHover { isHovered = $0 }
    }
}

private struct MenuBarVersionRowView: View {
    let snapshot: MenuBarStatusSnapshot
    let onCopy: () -> Void
    @Environment(ThemeManager.self) private var theme
    @State private var copied = false
    @State private var isCopyHovered = false

    var body: some View {
        HStack(alignment: .center, spacing: Spacing.p12) {
            Grid(alignment: .leading, horizontalSpacing: Spacing.p12, verticalSpacing: Spacing.p4) {
                GridRow {
                    Text("Treemux")
                        .font(DesignFonts.callout)
                        .foregroundStyle(theme.textSecondary)
                    Text(snapshot.appVersion)
                        .font(DesignFonts.callout)
                        .monospacedDigit()
                        .foregroundStyle(theme.textPrimary)
                        .lineLimit(1)
                }

                GridRow {
                    Text("Treemux Server")
                        .font(DesignFonts.callout)
                        .foregroundStyle(theme.textSecondary)
                    Text(snapshot.serverVersionDisplay)
                        .font(DesignFonts.callout)
                        .monospacedDigit()
                        .foregroundStyle(theme.textPrimary)
                        .lineLimit(1)
                }
            }

            Spacer(minLength: Spacing.p8)

            Button {
                onCopy()
                copied = true
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                    copied = false
                }
            } label: {
                Image(systemName: copied ? "checkmark" : "doc.on.doc")
                    .font(DesignFonts.glyph(13, weight: .regular))
                    .foregroundStyle(copied ? theme.successColor : theme.textSecondary)
                    .frame(width: 26, height: 26)
                    .background(
                        RoundedRectangle(cornerRadius: Radius.sm, style: .continuous)
                            .fill(isCopyHovered ? theme.hoverColor : .clear)
                    )
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .onHover { isCopyHovered = $0 }
            .help("Copy Version Info")
        }
        .padding(.horizontal, Spacing.p12)
        .padding(.vertical, Spacing.p8)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
