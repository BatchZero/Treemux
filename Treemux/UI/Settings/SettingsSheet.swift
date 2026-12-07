//
//  SettingsSheet.swift
//  Treemux
//

import AppKit
import SwiftUI
import UserNotifications

/// Sidebar-based settings window built entirely on Treemux surface tokens,
/// continuous card sections, and live appearance previews.
struct SettingsSheet: View {
    @Environment(WorkspaceStore.self) private var store
    @Environment(ThemeManager.self) private var theme
    @Environment(LanguageManager.self) private var languageManager
    @Environment(\.dismiss) private var dismiss

    @State private var draft = AppSettings()
    @State private var originalSettings = AppSettings()

    private var hasChanges: Bool {
        draft != originalSettings
    }

    enum SettingsSection: String, CaseIterable, Identifiable {
        case general, terminal, sessions, notifications, appearance, sidebarIcons, ssh, shortcuts, updates

        var id: String { rawValue }

        var title: LocalizedStringKey {
            switch self {
            case .general: return "General"
            case .terminal: return "Terminal"
            case .sessions: return "Sessions"
            case .notifications: return "Notifications"
            case .appearance: return "Appearance"
            case .sidebarIcons: return "Sidebar Icons"
            case .ssh: return "SSH"
            case .shortcuts: return "Shortcuts"
            case .updates: return "Updates"
            }
        }

        var subtitle: LocalizedStringKey {
            switch self {
            case .general: return "Language and startup behavior"
            case .terminal: return "Shell, font, and cursor settings"
            case .sessions: return "Background sessions and the session daemon"
            case .notifications: return "Agent activity, long commands, and Dock badge"
            case .appearance: return "Theme palette, light/dark mode, and workspace surfaces"
            case .sidebarIcons: return "Customize icons for workspaces and worktrees"
            case .ssh: return "SSH config file paths"
            case .shortcuts: return "Customize keyboard shortcuts"
            case .updates: return "Software update preferences"
            }
        }

        var icon: String {
            switch self {
            case .general: return "gear"
            case .terminal: return "apple.terminal"
            case .sessions: return "rectangle.on.rectangle.angled"
            case .notifications: return "bell.badge"
            case .appearance: return "circle.lefthalf.filled"
            case .sidebarIcons: return "paintpalette"
            case .ssh: return "network"
            case .shortcuts: return "keyboard"
            case .updates: return "arrow.triangle.2.circlepath"
            }
        }
    }

    @State private var selection: SettingsSection = .general

    var body: some View {
        HStack(spacing: 0) {
            SettingsSidebar(selection: $selection)
                .frame(width: 210)
                .frame(maxHeight: .infinity)
                .background(theme.sidebarBackground)
                .clipped()
                .hairline(.trailing)

            VStack(spacing: 0) {
                // Header
                VStack(alignment: .leading, spacing: Spacing.p4) {
                    Text(selection.title)
                        .font(DesignFonts.pageTitle)
                        .tracking(DesignFonts.pageTitleTracking)
                        .foregroundStyle(theme.textPrimary)
                    Text(selection.subtitle)
                        .font(DesignFonts.callout)
                        .foregroundStyle(theme.textSecondary)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, Spacing.p24)
                .padding(.top, Spacing.p20)
                .padding(.bottom, Spacing.p12)
                .background(theme.windowBackground)
                .hairline(.bottom)

                // Scrollable token-styled content canvas
                ScrollView {
                    settingsContent(for: selection)
                        .padding(.horizontal, Spacing.p24)
                        .padding(.vertical, Spacing.p16)
                        .frame(minWidth: 0, maxWidth: .infinity, alignment: .topLeading)
                        .background(SettingsScrollViewBridge(section: selection))
                }
                .frame(minWidth: 0, maxWidth: .infinity, maxHeight: .infinity)
                .clipped()
                .layoutPriority(1)

                // Footer with Save / Cancel
                HStack(spacing: Spacing.p8) {
                    Spacer()
                    Button("Cancel") {
                        rollbackLiveAppearancePreview()
                        dismiss()
                    }
                    .keyboardShortcut(.cancelAction)
                    .buttonStyle(.treemux(.secondary, size: .large))

                    Button("Save") {
                        store.updateSettings(draft)
                        languageManager.apply(languageCode: draft.language)
                        TreemuxToastCenter.shared.show(String(localized: "Settings saved", bundle: L10n.bundle))
                        dismiss()
                    }
                    .disabled(!hasChanges)
                    .keyboardShortcut(.defaultAction)
                    .buttonStyle(.treemux(.primary, size: .large))
                }
                .padding(.vertical, Spacing.p12)
                .padding(.horizontal, Spacing.p20)
                .frame(height: 56)
                .background(theme.paneBackground)
                .hairline(.top)
                .zIndex(1)
            }
            .frame(minWidth: 0, maxWidth: .infinity, maxHeight: .infinity)
            .background(theme.windowBackground)
            .clipped()
            .animation(nil, value: selection)
        }
        .frame(width: 780, height: 640)
        .task {
            draft = store.settings
            originalSettings = store.settings
        }
    }

    private func rollbackLiveAppearancePreview() {
        if draft.appearance != originalSettings.appearance {
            theme.setAppearance(originalSettings.appearance)
        }
        if draft.themePreset != originalSettings.themePreset {
            theme.setThemePreset(originalSettings.themePreset)
        }
        if draft.sidebarSurfaceStyle != originalSettings.sidebarSurfaceStyle {
            theme.setSidebarSurfaceStyle(originalSettings.sidebarSurfaceStyle)
        }
        if draft.dimInactivePanes != originalSettings.dimInactivePanes {
            theme.setDimInactivePanes(originalSettings.dimInactivePanes)
        }
    }

    // MARK: - Section Content

    @ViewBuilder
    private func settingsContent(for section: SettingsSection) -> some View {
        switch section {
        case .general:
            GeneralSettingsView(settings: $draft)
        case .terminal:
            TerminalSettingsView(settings: $draft)
        case .sessions:
            SessionSettingsView(settings: $draft, daemonStatus: SessionDaemonController.shared.lastError)
        case .notifications:
            NotificationSettingsView(settings: $draft)
        case .appearance:
            AppearanceSettingsView(settings: $draft, themeManager: theme)
        case .sidebarIcons:
            SidebarIconsSettingsView(settings: $draft)
        case .ssh:
            SSHSettingsView(settings: $draft)
        case .shortcuts:
            ShortcutsSettingsView(settings: $draft)
        case .updates:
            UpdateSettingsView(settings: $draft)
        }
    }
}

// MARK: - Settings Sidebar

private struct SettingsSidebar: View {
    fileprivate typealias SettingsSection = SettingsSheet.SettingsSection

    @Binding var selection: SettingsSection
    @Environment(ThemeManager.self) private var theme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @State private var hovered: SettingsSection?
    @FocusState private var focusedSection: SettingsSection?
    @Namespace private var navSliderNamespace

    private var shape: RoundedRectangle { RoundedRectangle(cornerRadius: Radius.md, style: .continuous) }

    var body: some View {
        ScrollView {
            VStack(spacing: Spacing.p2) {
                ForEach(SettingsSection.allCases) { section in
                    row(for: section)
                }
            }
            .animation(Motion.adaptive(Motion.indicator, reduceMotion: reduceMotion), value: selection)
            .padding(Spacing.p8)
            .frame(maxWidth: .infinity)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func row(for section: SettingsSection) -> some View {
        let isSelected = selection == section
        let isHovered = hovered == section
        return Button {
            selection = section
            focusedSection = section
        } label: {
            HStack(spacing: Spacing.p8) {
                Image(systemName: section.icon)
                    .font(DesignFonts.glyph(13))
                    .foregroundStyle(isSelected ? theme.accentColor : theme.textSecondary)
                    .frame(width: 18)
                Text(section.title)
                    .font(isSelected ? DesignFonts.body.weight(.medium) : DesignFonts.body)
                    .foregroundStyle(isSelected ? theme.textPrimary : theme.textSecondary)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, Spacing.p8)
            .frame(height: 30)
            .contentShape(shape)
        }
        .buttonStyle(.plain)
        .focusable()
        .focusEffectDisabled()
        .focused($focusedSection, equals: section)
        .onChange(of: focusedSection) { _, next in
            if let next, selection != next {
                selection = next
            }
        }
        .onKeyPress(.downArrow) { moveSelection(from: section, offset: 1) }
        .onKeyPress(.upArrow) { moveSelection(from: section, offset: -1) }
        .accessibilityAddTraits(isSelected ? AccessibilityTraits.isSelected : [])
        .background {
            ZStack {
                shape
                    .fill(theme.hoverColor)
                    .opacity(isHovered && !isSelected ? 1 : 0)
                    .animation(Motion.hoverAnimation(isHovered), value: isHovered)
                if isSelected {
                    shape
                        .fill(theme.raisedColor)
                        .overlay(
                            TopSpecularHighlight(
                                cornerRadius: Radius.md,
                                highlightColor: theme.innerHighlightColor
                            )
                        )
                        .overlay(
                            shape.strokeBorder(
                                theme.isDarkAppearance ? theme.borderStrongColor.opacity(0.65) : theme.hairlineColor,
                                lineWidth: 0.75
                            )
                        )
                        .shadow(
                            color: theme.isDarkAppearance ? .clear : Shadow.selection.color,
                            radius: theme.isDarkAppearance ? 0 : Shadow.selection.radius,
                            y: theme.isDarkAppearance ? 0 : Shadow.selection.y
                        )
                        .matchedGeometryEffect(id: "settings-nav-pill", in: navSliderNamespace)
                }
            }
        }
        .onHover { setHovered($0, for: section) }
    }

    private func moveSelection(from current: SettingsSection, offset: Int) -> KeyPress.Result {
        let all = SettingsSection.allCases
        guard let index = all.firstIndex(of: current) else { return .ignored }
        let next = all[(index + offset + all.count) % all.count]
        selection = next
        focusedSection = next
        return .handled
    }

    private func setHovered(_ isHovered: Bool, for section: SettingsSection) {
        if isHovered {
            hovered = section
        } else if hovered == section {
            hovered = nil
        }
    }
}

// MARK: - General Settings

private struct GeneralSettingsView: View {
    @Binding var settings: AppSettings

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.p16) {
            TreemuxSettingsSection(title: "Language & Startup") {
                TreemuxSettingsRow(title: "Language") {
                    Picker("Language", selection: $settings.language) {
                        Text("Follow System").tag("system")
                        Text("English").tag("en")
                        Text("中文").tag("zh-Hans")
                    }
                    .labelsHidden()
                    .frame(width: 170)
                }

                TreemuxSettingsRow(title: "On startup", showsDivider: false) {
                    Picker("On startup", selection: $settings.startup.restoreLastSession) {
                        Text("Restore Last Session").tag(true)
                        Text("Blank Window").tag(false)
                    }
                    .labelsHidden()
                    .frame(width: 170)
                }
            }

            TreemuxSettingsSection(
                title: "Dock & Menu Bar",
                footer: "With Menu bar only, the Dock icon is hidden while all Treemux windows are closed. Closing the main window keeps Treemux running in the background; use Quit Treemux (⌘Q) to exit."
            ) {
                TreemuxSettingsRow(title: "Show app icon in", showsDivider: false) {
                    Picker("Show app icon in", selection: $settings.appIconVisibility) {
                        Text("Menu bar only").tag(AppIconVisibility.menuBarOnly)
                        Text("Dock and menu bar").tag(AppIconVisibility.dockAndMenuBar)
                        Text("Dock only").tag(AppIconVisibility.dockOnly)
                    }
                    .labelsHidden()
                    .frame(width: 190)
                }
            }

            TreemuxSettingsSection(title: "Workspace & Editor") {
                TreemuxSettingsRow(
                    title: "Show default terminal (~)",
                    subtitle: "Always shown when no other workspace exists."
                ) {
                    Toggle("", isOn: $settings.showDefaultTerminal)
                        .labelsHidden()
                        .toggleStyle(.switch)
                        .controlSize(.small)
                }

                TreemuxSettingsRow(
                    title: "Enable code completion in the editor",
                    subtitle: "Suggestions are drawn from words already present in the buffer. LSP-based completion is not yet supported."
                ) {
                    Toggle("", isOn: $settings.enableCodeCompletion)
                        .labelsHidden()
                        .toggleStyle(.switch)
                        .controlSize(.small)
                }

                TreemuxSettingsRow(
                    title: "File tree density",
                    subtitle: "Row height and font size in the file browser tree.",
                    showsDivider: false
                ) {
                    TreemuxSegmentedControl(
                        options: TreeDensity.allCases,
                        selection: $settings.fileTree.density,
                        compact: true
                    ) { density in
                        densityTitle(density)
                    }
                    .frame(width: 240)
                }
            }
        }
    }

    private func densityTitle(_ density: TreeDensity) -> LocalizedStringKey {
        switch density {
        case .compact: return "Compact"
        case .comfortable: return "Comfortable"
        case .spacious: return "Spacious"
        }
    }
}

// MARK: - Terminal Settings

private struct TerminalSettingsView: View {
    @Binding var settings: AppSettings
    @Environment(ThemeManager.self) private var theme

    private var offsetLabel: String {
        let offset = settings.terminal.fontSizeOffset
        return offset >= 0 ? "+\(offset)" : "\(offset)"
    }

    private var canDecrease: Bool {
        settings.terminal.fontSizeOffset > AdaptiveFontSizeCalculator.offsetRange.lowerBound
    }

    private var canIncrease: Bool {
        settings.terminal.fontSizeOffset < AdaptiveFontSizeCalculator.offsetRange.upperBound
    }

    private var currentDisplayPointSize: Int {
        AdaptiveFontSizeCalculator.fontSize(
            for: NSScreen.main,
            offset: settings.terminal.fontSizeOffset
        )
    }

    private var offsetSliderBinding: Binding<Double> {
        Binding(
            get: { Double(settings.terminal.fontSizeOffset) },
            set: { settings.terminal.fontSizeOffset = TerminalSettings.clamp(Int($0.rounded())) }
        )
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.p16) {
            TreemuxSettingsSection(title: "Shell & Cursor") {
                TreemuxSettingsRow(title: "Default shell") {
                    TextField("Default shell", text: $settings.terminal.defaultShell)
                        .treemuxField(height: 28)
                        .frame(width: 220)
                }

                TreemuxSettingsRow(title: "Cursor style", showsDivider: false) {
                    Picker("Cursor style", selection: $settings.terminal.cursorStyle) {
                        Text("Block").tag("block")
                        Text("Bar").tag("bar")
                        Text("Underline").tag("underline")
                    }
                    .labelsHidden()
                    .frame(width: 160)
                }
            }

            TreemuxSettingsSection(
                title: "Terminal Font Size",
                footer: "The font size adjusts automatically per display so physical size stays consistent. Use ⌘= / ⌘- / ⌘0 to adjust quickly."
            ) {
                VStack(alignment: .leading, spacing: Spacing.p8) {
                    HStack(spacing: Spacing.p8) {
                        Slider(
                            value: offsetSliderBinding,
                            in: Double(AdaptiveFontSizeCalculator.offsetRange.lowerBound)
                                ... Double(AdaptiveFontSizeCalculator.offsetRange.upperBound),
                            step: 1
                        )

                        Button {
                            settings.terminal.fontSizeOffset = TerminalSettings.clamp(settings.terminal.fontSizeOffset - 1)
                        } label: {
                            Image(systemName: "minus.magnifyingglass")
                        }
                        .buttonStyle(.iconSmall)
                        .disabled(!canDecrease)
                        .accessibilityLabel(Text("Smaller"))
                        .help(Text("Smaller"))

                        Text(offsetLabel)
                            .font(DesignFonts.dataMeta)
                            .monospacedDigit()
                            .foregroundStyle(theme.textPrimary)
                            .frame(minWidth: Spacing.p32)
                            .multilineTextAlignment(.center)

                        Button {
                            settings.terminal.fontSizeOffset = TerminalSettings.clamp(settings.terminal.fontSizeOffset + 1)
                        } label: {
                            Image(systemName: "plus.magnifyingglass")
                        }
                        .buttonStyle(.iconSmall)
                        .disabled(!canIncrease)
                        .accessibilityLabel(Text("Larger"))
                        .help(Text("Larger"))

                        Button("Reset") {
                            settings.terminal.fontSizeOffset = 0
                        }
                        .buttonStyle(.treemux(.ghost, size: .compact))
                        .disabled(settings.terminal.fontSizeOffset == 0)
                    }

                    Text("Currently \(currentDisplayPointSize) pt on this display.")
                        .font(DesignFonts.caption)
                        .monospacedDigit()
                        .foregroundStyle(theme.textSecondary)
                }
                .padding(.horizontal, Spacing.p16)
                .padding(.vertical, Spacing.p12)
            }

            TreemuxSettingsSection(title: "Splits") {
                TreemuxSettingsRow(
                    title: "Autobalance splits",
                    subtitle: "Evenly resize panes when opening or closing splits while preserving dividers you drag.",
                    showsDivider: false
                ) {
                    Toggle("", isOn: $settings.autobalanceSplits)
                        .labelsHidden()
                        .toggleStyle(.switch)
                        .controlSize(.small)
                }
            }

            TreemuxSettingsSection(title: "Performance") {
                TreemuxSettingsRow(
                    title: "Pause rendering of hidden terminals",
                    subtitle: "Reduces memory and GPU usage for terminals not currently visible on screen.",
                    showsDivider: false
                ) {
                    Toggle("", isOn: $settings.terminal.suspendHiddenSurfaces)
                        .labelsHidden()
                        .toggleStyle(.switch)
                        .controlSize(.small)
                }
            }
        }
    }
}

// MARK: - Session Settings

private struct SessionSettingsView: View {
    @Binding var settings: AppSettings
    let daemonStatus: String?
    @Environment(ThemeManager.self) private var theme

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.p16) {
            TreemuxSettingsSection(
                title: "Persistence",
                footer: "Terminal processes are owned by a small background service (treemux-server). Quitting, crashing or updating Treemux no longer interrupts them; panes re-attach on the next launch. Turn off to let Treemux own every process directly."
            ) {
                TreemuxSettingsRow(
                    title: "Keep terminals running when Treemux quits",
                    showsDivider: false
                ) {
                    Toggle("", isOn: $settings.sessions.keepSessionsAlive)
                        .labelsHidden()
                        .toggleStyle(.switch)
                        .controlSize(.small)
                }
            }

            Group {
                TreemuxSettingsSection(
                    title: "Lifecycle & Remote",
                    footer: "SSH panes use Treemux Server when it is installed on the server (reconnect in place, screen replay, AI status). Servers with only tmux get a treemux-managed tmux session (-L treemux, your tmux configuration is ignored); servers with neither run plain ssh."
                ) {
                    TreemuxSettingsRow(
                        title: "Reopen panes on next launch",
                        subtitle: "Terminals keep running after Treemux quits and return to their panes on the next launch. Turn off to terminate every terminal when quitting. To end everything just once, hold Option and choose Quit and Terminate All from the app menu."
                    ) {
                        Toggle("", isOn: $settings.sessions.keepRunningOnQuit)
                            .labelsHidden()
                            .toggleStyle(.switch)
                            .controlSize(.small)
                    }

                    TreemuxSettingsRow(title: "Keep remote sessions alive", showsDivider: false) {
                        Picker("Keep remote sessions alive", selection: $settings.sessions.remotePersistence) {
                            Text("Ask once per server about tmux").tag(RemotePersistenceMode.ask)
                            Text("Always use tmux when available").tag(RemotePersistenceMode.always)
                            Text("Never").tag(RemotePersistenceMode.never)
                        }
                        .labelsHidden()
                        .frame(width: 220)
                    }
                }

                ResumeRulesSettingsSection(rulesURL: SessionDaemonController.shared.resumeRulesURL)

                TreemuxSettingsSection(
                    title: "Service",
                    footer: "Idle means no running sessions and no connected windows. The replay log is the output re-played when a pane re-attaches."
                ) {
                    TreemuxSettingsRow(title: "Background service exits after \(settings.sessions.daemonIdleMinutes) idle minutes") {
                        Stepper("", value: $settings.sessions.daemonIdleMinutes, in: 1...240)
                            .labelsHidden()
                    }

                    TreemuxSettingsRow(
                        title: "Replay log limit: \(settings.sessions.replayLogMiB) MiB per session",
                        showsDivider: false
                    ) {
                        Stepper("", value: $settings.sessions.replayLogMiB, in: 1...256)
                            .labelsHidden()
                    }
                }

                if let daemonStatus {
                    TreemuxInlineBanner(severity: .warning, verbatim: daemonStatus, rounded: true)
                }
            }
            .disabled(!settings.sessions.keepSessionsAlive)
            .opacity(settings.sessions.keepSessionsAlive ? 1 : 0.55)
        }
    }
}

// MARK: - Notification Settings

private struct NotificationSettingsView: View {
    @Environment(ThemeManager.self) private var theme
    @Binding var settings: AppSettings
    private var notificationService: UserNotificationService { UserNotificationService.shared }

    private var anyEnabled: Bool {
        settings.notifications.anyEnabled
    }

    private var permissionLabel: LocalizedStringKey {
        switch notificationService.authorizationStatus {
        case .authorized, .provisional, .ephemeral:
            return "Allowed"
        case .denied:
            return "Disabled in macOS"
        case .notDetermined:
            return "Not requested"
        @unknown default:
            return "Unknown"
        }
    }

    private var permissionColor: Color {
        switch notificationService.authorizationStatus {
        case .authorized, .provisional, .ephemeral:
            return theme.successColor
        case .denied:
            return theme.warningColor
        default:
            return theme.textSecondary
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.p16) {
            if notificationService.authorizationStatus == .denied {
                TreemuxInlineBanner(
                    severity: .warning,
                    message: "macOS notifications are turned off for Treemux. In-app banners and sounds still work.",
                    rounded: true
                ) {
                    Button("Open System Settings") {
                        notificationService.openSystemNotificationSettings()
                    }
                    .buttonStyle(.treemux(.ghost, size: .compact))
                }
            } else if notificationService.authorizationStatus == .notDetermined {
                TreemuxInlineBanner(
                    severity: .info,
                    message: "Allow macOS notifications to receive banners while Treemux is in the background.",
                    rounded: true
                ) {
                    Button("Allow Notifications") {
                        Task { await notificationService.requestAuthorizationIfNeeded() }
                    }
                    .buttonStyle(.treemux(.ghost, size: .compact))
                }
            }

            TreemuxSettingsSection(
                title: "AI Agent Activity",
                footer: "State comes from the OSC 7501 program status protocol (Claude Code, Codex, pi, Qwen Code, Goose, Kiro) and from terminal notifications. No hooks are installed in your tool configuration."
            ) {
                TreemuxSettingsRow(title: "Notify when a task finishes") {
                    Toggle("", isOn: $settings.notifications.notifyOnDone)
                        .labelsHidden()
                        .toggleStyle(.switch)
                        .controlSize(.small)
                }
                TreemuxSettingsRow(title: "Notify when input or confirmation is required") {
                    Toggle("", isOn: $settings.notifications.notifyOnBlocked)
                        .labelsHidden()
                        .toggleStyle(.switch)
                        .controlSize(.small)
                }
                TreemuxSettingsRow(title: "Notify on errors", showsDivider: false) {
                    Toggle("", isOn: $settings.notifications.notifyOnError)
                        .labelsHidden()
                        .toggleStyle(.switch)
                        .controlSize(.small)
                }
            }

            TreemuxSettingsSection(
                title: "Shell Commands",
                footer: "Applies to plain shell commands. AI tools that report their own state are not notified twice."
            ) {
                TreemuxSettingsRow(title: "Notify when long commands finish") {
                    Toggle("", isOn: $settings.notifications.notifyLongCommands)
                        .labelsHidden()
                        .toggleStyle(.switch)
                        .controlSize(.small)
                }
                TreemuxSettingsRow(
                    title: "Minimum duration: \(Int(settings.notifications.longCommandThreshold)) s",
                    showsDivider: false
                ) {
                    Stepper(
                        "",
                        value: $settings.notifications.longCommandThreshold,
                        in: 1...3600,
                        step: settings.notifications.longCommandThreshold >= 60 ? 30 : 5
                    )
                    .labelsHidden()
                    .disabled(!settings.notifications.notifyLongCommands)
                }
            }

            TreemuxSettingsSection(
                title: "Delivery",
                footer: "Clicking a notification reveals the pane it came from."
            ) {
                TreemuxSettingsRow(title: "Only when the pane is not visible") {
                    Toggle("", isOn: $settings.notifications.onlyWhenNotVisible)
                        .labelsHidden()
                        .toggleStyle(.switch)
                        .controlSize(.small)
                }
                TreemuxSettingsRow(title: "Play a sound") {
                    Toggle("", isOn: $settings.notifications.playSound)
                        .labelsHidden()
                        .toggleStyle(.switch)
                        .controlSize(.small)
                }
                TreemuxSettingsRow(title: "Alert sound") {
                    HStack(spacing: Spacing.p8) {
                        Picker("Alert sound", selection: $settings.notifications.soundName) {
                            ForEach(NotificationSoundPreset.allCases) { preset in
                                Text(preset.displayName).tag(preset.rawValue)
                            }
                        }
                        .labelsHidden()
                        .frame(width: 140)
                        .disabled(!settings.notifications.playSound)
                        .onChange(of: settings.notifications.soundName) { _, newValue in
                            if settings.notifications.playSound {
                                notificationService.playSound(named: newValue)
                            }
                        }

                        Button {
                            notificationService.playSound(named: settings.notifications.soundName)
                        } label: {
                            Image(systemName: "speaker.wave.2")
                                .font(DesignFonts.glyph(12))
                        }
                        .buttonStyle(.iconSmall)
                        .disabled(!settings.notifications.playSound)
                        .help(String(localized: "Preview sound", bundle: L10n.bundle))
                        .accessibilityLabel(Text("Preview sound"))
                    }
                }
                TreemuxSettingsRow(title: "Play sound even when visible") {
                    Toggle("", isOn: $settings.notifications.playSoundWhenVisible)
                        .labelsHidden()
                        .toggleStyle(.switch)
                        .controlSize(.small)
                        .disabled(!settings.notifications.playSound)
                }
                TreemuxSettingsRow(title: "Show unread count on the Dock icon") {
                    Toggle("", isOn: $settings.notifications.dockBadge)
                        .labelsHidden()
                        .toggleStyle(.switch)
                        .controlSize(.small)
                }
                TreemuxSettingsRow(title: "macOS Notification Permission") {
                    Text(permissionLabel)
                        .font(DesignFonts.callout)
                        .foregroundStyle(permissionColor)
                }
                TreemuxSettingsRow(title: "Test Notification", showsDivider: false) {
                    Button("Send Test") {
                        AgentActivityCoordinator.shared.sendTestNotification(using: settings.notifications)
                    }
                    .buttonStyle(.treemux(.secondary, size: .regular))
                }
            }
        }
        .task {
            notificationService.refreshAuthorizationStatus()
            if anyEnabled {
                await notificationService.requestAuthorizationIfNeeded()
            }
        }
        .onChange(of: settings.notifications) { _, _ in
            if anyEnabled {
                Task { await notificationService.requestAuthorizationIfNeeded() }
            }
        }
    }
}

// MARK: - Appearance Settings

private struct AppearanceSettingsView: View {
    @Binding var settings: AppSettings
    let themeManager: ThemeManager

    @Namespace private var ringNamespace
    @Namespace private var presetRingNamespace
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var ringAnimation: Animation { Motion.adaptive(Motion.indicator, reduceMotion: reduceMotion) }

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.p16) {
            TreemuxSettingsSection(
                title: "Mode",
                footer: settings.appearance == .system
                    ? "Auto follows the macOS appearance in System Settings."
                    : nil
            ) {
                HStack(spacing: Spacing.p12) {
                    ForEach(AppearanceMode.allCases) { mode in
                        appearanceCard(for: mode)
                            .frame(maxWidth: .infinity)
                    }
                }
                .padding(Spacing.p12)
                .animation(ringAnimation, value: settings.appearance)
            }

            TreemuxSettingsSection(title: "Theme Palette") {
                let presets = ThemePreset.allCases
                Grid(horizontalSpacing: Spacing.p12, verticalSpacing: Spacing.p8) {
                    ForEach(Array(stride(from: 0, to: presets.count, by: 2)), id: \.self) { rowStart in
                        GridRow {
                            presetCard(for: presets[rowStart])
                                .frame(maxWidth: .infinity)
                            if rowStart + 1 < presets.count {
                                presetCard(for: presets[rowStart + 1])
                                    .frame(maxWidth: .infinity)
                            } else {
                                Color.clear
                            }
                        }
                    }
                }
                .padding(Spacing.p12)
                .animation(ringAnimation, value: settings.themePreset)
            }

            TreemuxSettingsSection(title: "Workspace Surfaces") {
                TreemuxSettingsRow(
                    title: "Sidebar surface",
                    subtitle: "Choose subtle tinted separation or blend seamlessly with the workspace canvas."
                ) {
                    TreemuxSegmentedControl(
                        options: SidebarSurfaceStyle.allCases,
                        selection: Binding(
                            get: { settings.sidebarSurfaceStyle },
                            set: { newValue in
                                settings.sidebarSurfaceStyle = newValue
                                themeManager.setSidebarSurfaceStyle(newValue)
                            }
                        ),
                        compact: true
                    ) { style in
                        switch style {
                        case .tinted: return "Tinted"
                        case .matchCanvas: return "Seamless"
                        }
                    }
                    .frame(width: 180)
                }

                TreemuxSettingsRow(
                    title: "Dim unfocused split panes",
                    subtitle: "Softly lowers contrast on inactive panes so keyboard focus stays obvious without heavy borders.",
                    showsDivider: false
                ) {
                    Toggle(
                        "",
                        isOn: Binding(
                            get: { settings.dimInactivePanes },
                            set: { newValue in
                                settings.dimInactivePanes = newValue
                                themeManager.setDimInactivePanes(newValue)
                            }
                        )
                    )
                    .labelsHidden()
                    .toggleStyle(.switch)
                    .controlSize(.small)
                }
            }
        }
    }

    private func appearanceCard(for mode: AppearanceMode) -> some View {
        let isSelected = settings.appearance == mode
        let label = Self.label(for: mode)
        return Button {
            settings.appearance = mode
            themeManager.setAppearance(mode)
        } label: {
            VStack(spacing: Spacing.p8) {
                AppearancePreview(
                    mode: mode,
                    preset: settings.themePreset,
                    borderColor: themeManager.borderStrongColor
                )
                .padding(Spacing.p2)
                .background {
                    if isSelected {
                        RoundedRectangle(cornerRadius: Radius.md + Spacing.p2, style: .continuous)
                            .strokeBorder(themeManager.accentColor, lineWidth: 2)
                            .matchedGeometryEffect(id: reduceMotion ? nil : "appearance-ring", in: ringNamespace)
                    }
                }

                Text(label)
                    .font(isSelected ? DesignFonts.caption.weight(.semibold) : DesignFonts.caption)
                    .foregroundStyle(isSelected ? themeManager.textPrimary : themeManager.textSecondary)
            }
        }
        .buttonStyle(.plain)
        .focusEffectDisabled()
        .accessibilityLabel(Text(label))
        .accessibilityAddTraits(isSelected ? AccessibilityTraits.isSelected : [])
    }

    private func presetCard(for preset: ThemePreset) -> some View {
        let isSelected = settings.themePreset == preset
        let resolvedAppearance = BuiltInThemes.theme(
            for: settings.appearance,
            preset: preset,
            systemAppearance: NSApp?.effectiveAppearance
        )
        let cardShape = RoundedRectangle(cornerRadius: Radius.md, style: .continuous)

        return Button {
            settings.themePreset = preset
            themeManager.setThemePreset(preset)
        } label: {
            HStack(spacing: Spacing.p12) {
                // Four-swatch strip showing sidebar, canvas, raised, and accent
                HStack(spacing: 0) {
                    Color(hex: resolvedAppearance.ui.sidebar)
                    Color(hex: resolvedAppearance.terminal.background)
                    Color(hex: resolvedAppearance.ui.raised)
                    Color(hex: resolvedAppearance.ui.accentSolid)
                }
                .frame(width: 48, height: 28)
                .clipShape(RoundedRectangle(cornerRadius: Radius.sm, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: Radius.sm, style: .continuous)
                        .strokeBorder(themeManager.hairlineColor, lineWidth: 1)
                )

                VStack(alignment: .leading, spacing: Spacing.p2) {
                    Text(Self.presetTitle(for: preset))
                        .font(DesignFonts.callout.weight(.medium))
                        .foregroundStyle(themeManager.textPrimary)
                    Text(Self.presetSubtitle(for: preset))
                        .font(DesignFonts.footnote)
                        .foregroundStyle(themeManager.textSecondary)
                        .lineLimit(1)
                }

                Spacer(minLength: 0)

                if isSelected {
                    Image(systemName: "checkmark.circle.fill")
                        .font(DesignFonts.glyph(14))
                        .foregroundStyle(themeManager.accentColor)
                }
            }
            .padding(Spacing.p8)
            .background(themeManager.paneBackground, in: cardShape)
            .overlay {
                if isSelected {
                    cardShape
                        .strokeBorder(themeManager.accentColor, lineWidth: 1.5)
                        .matchedGeometryEffect(id: reduceMotion ? nil : "preset-ring", in: presetRingNamespace)
                } else {
                    cardShape.strokeBorder(themeManager.hairlineColor, lineWidth: 1)
                }
            }
            .contentShape(cardShape)
        }
        .buttonStyle(.plain)
        .focusEffectDisabled()
    }

    private static func label(for mode: AppearanceMode) -> LocalizedStringKey {
        switch mode {
        case .light: return "Light"
        case .dark: return "Dark"
        case .system: return "Auto"
        }
    }

    private static func presetTitle(for preset: ThemePreset) -> LocalizedStringKey {
        switch preset {
        case .studio: return "Studio"
        case .sand: return "Warm Sand"
        case .nordic: return "Nordic Mist"
        case .midnight: return "Midnight"
        }
    }

    private static func presetSubtitle(for preset: ThemePreset) -> LocalizedStringKey {
        switch preset {
        case .studio: return "Crisp graphite & cobalt"
        case .sand: return "Warm paper & espresso"
        case .nordic: return "Cool arctic slate"
        case .midnight: return "True-black OLED indigo"
        }
    }
}

private struct AppearancePreview: View {
    static let size = CGSize(width: 120, height: 68)

    let mode: AppearanceMode
    let preset: ThemePreset
    let borderColor: Color

    var body: some View {
        content
            .frame(width: Self.size.width, height: Self.size.height)
            .clipShape(RoundedRectangle(cornerRadius: Radius.md, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: Radius.md, style: .continuous)
                    .strokeBorder(borderColor, lineWidth: 1)
            )
    }

    @ViewBuilder
    private var content: some View {
        if mode == .system {
            let half = Self.size.width / 2
            HStack(spacing: 0) {
                miniWindow(BuiltInThemes.theme(for: .light, preset: preset), width: half).frame(width: half)
                miniWindow(BuiltInThemes.theme(for: .dark, preset: preset), width: half).frame(width: half)
            }
        } else {
            miniWindow(
                BuiltInThemes.theme(for: mode, preset: preset, systemAppearance: NSApp?.effectiveAppearance),
                width: Self.size.width
            )
        }
    }

    private func miniWindow(_ palette: Theme, width: CGFloat) -> some View {
        let scale = width / Self.size.width
        let sidebarWidth = 28 * scale
        let inset = Spacing.p8 * scale
        let textWidth = width - sidebarWidth - inset * 2
        return HStack(spacing: 0) {
            Color(hex: palette.ui.sidebar)
                .frame(width: sidebarWidth)

            VStack(spacing: 0) {
                Color(hex: palette.ui.pane)
                    .frame(height: 10)

                VStack(alignment: .leading, spacing: Spacing.p8) {
                    Capsule()
                        .fill(Color(hex: palette.ui.accentSolid))
                        .frame(width: textWidth * 0.45, height: 3)
                    Capsule()
                        .fill(Color(hex: palette.ui.textSecondary))
                        .frame(width: textWidth * 0.65, height: 3)
                    Capsule()
                        .fill(Color(hex: palette.ui.textMuted))
                        .frame(width: textWidth * 0.4, height: 3)
                }
                .padding(.leading, inset)
                .padding(.top, Spacing.p12)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Color(hex: palette.terminal.background))
        }
    }
}

// MARK: - SSH Settings

private struct SSHSettingsView: View {
    @Binding var settings: AppSettings
    @Environment(ThemeManager.self) private var theme

    @State private var entries: [ManagedSSHEntry] = []
    @State private var editSheet: SSHServerEditSheet.Mode?
    @State private var showRawEditor = false
    @State private var pendingDelete: ManagedSSHEntry?
    @State private var deleteError: String?

    private var service: SSHConfigService {
        SSHConfigService(configPaths: settings.ssh.configPaths)
    }

    private var primaryPath: String {
        ((settings.ssh.configPaths.first ?? "~/.ssh/config") as NSString).expandingTildeInPath
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.p16) {
            TreemuxSettingsSection(title: "SSH Servers") {
                if entries.isEmpty {
                    Text("No SSH hosts found")
                        .font(DesignFonts.body)
                        .foregroundStyle(theme.textSecondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, Spacing.p16)
                        .padding(.vertical, Spacing.p12)
                } else {
                    ForEach(Array(entries.enumerated()), id: \.element.id) { index, entry in
                        serverRow(entry)
                            .padding(.horizontal, Spacing.p16)
                            .padding(.vertical, Spacing.p12)
                        if index + 1 < entries.count {
                            theme.hairlineColor.frame(height: 1).padding(.leading, Spacing.p16)
                        }
                    }
                }

                theme.hairlineColor.frame(height: 1)

                HStack {
                    Button {
                        editSheet = .add
                    } label: {
                        Label("New Server", systemImage: "plus")
                    }
                    .buttonStyle(.treemux(.secondary, size: .regular))
                    Spacer()
                }
                .padding(.horizontal, Spacing.p16)
                .padding(.vertical, Spacing.p12)
            }

            TreemuxSettingsSection(title: "SSH Config Paths") {
                ForEach(settings.ssh.configPaths.indices, id: \.self) { index in
                    VStack(spacing: 0) {
                        HStack(spacing: Spacing.p12) {
                            Text("Path")
                                .font(DesignFonts.body)
                                .foregroundStyle(theme.textPrimary)
                            Spacer()
                            TextField("Path", text: $settings.ssh.configPaths[index])
                                .treemuxField(height: 28)
                                .frame(width: 280)
                        }
                        .padding(.horizontal, Spacing.p16)
                        .padding(.vertical, Spacing.p12)

                        if index + 1 < settings.ssh.configPaths.count {
                            theme.hairlineColor.frame(height: 1).padding(.leading, Spacing.p16)
                        }
                    }
                }
            }

            TreemuxSettingsSection(title: "Advanced") {
                TreemuxSettingsRow(title: "Raw SSH Configuration", showsDivider: false) {
                    Button("Edit Raw Config File…") { showRawEditor = true }
                        .buttonStyle(.treemux(.secondary, size: .regular))
                }
            }
        }
        .task { await reload() }
        .sheet(item: $editSheet) { mode in
            SSHServerEditSheet(
                mode: mode,
                existingAliases: entries.map { $0.draft.alias },
                service: service
            ) { _ in
                Task { await reload() }
            }
        }
        .sheet(isPresented: $showRawEditor, onDismiss: { Task { await reload() } }) {
            SSHRawConfigSheet(path: primaryPath)
        }
        .confirmationDialog(
            "Delete this server?",
            isPresented: Binding(get: { pendingDelete != nil },
                                 set: { if !$0 { pendingDelete = nil } }),
            presenting: pendingDelete
        ) { entry in
            Button("Delete", role: .destructive) {
                Task {
                    do {
                        try await service.remove(alias: entry.draft.alias, atSourcePath: entry.sourcePath)
                    } catch {
                        deleteError = error.localizedDescription
                    }
                    await reload()
                }
            }
        }
        .alert("Delete failed",
               isPresented: Binding(get: { deleteError != nil },
                                    set: { if !$0 { deleteError = nil } }),
               presenting: deleteError) { _ in
            Button("OK", role: .cancel) { }
        } message: { msg in
            Text(verbatim: msg)
        }
    }

    @ViewBuilder
    private func serverRow(_ entry: ManagedSSHEntry) -> some View {
        let primary = entry.isEditable ? theme.textPrimary : theme.textMuted
        let secondary = entry.isEditable ? theme.textSecondary : theme.textMuted
        HStack {
            VStack(alignment: .leading, spacing: Spacing.p2) {
                Text(entry.draft.alias)
                    .font(DesignFonts.body.weight(.medium))
                    .foregroundStyle(primary)
                Text(subtitle(for: entry))
                    .font(DesignFonts.caption)
                    .foregroundStyle(secondary)
            }
            Spacer()
            if entry.isEditable {
                Button("Edit") { editSheet = .edit(entry) }
                    .buttonStyle(.ghost)
                Button(role: .destructive) { pendingDelete = entry } label: {
                    Image(systemName: "trash")
                        .foregroundStyle(theme.dangerColor)
                }
                .buttonStyle(.iconSmall)
            } else {
                Text("Read-only · edit in raw file")
                    .font(DesignFonts.footnote)
                    .foregroundStyle(theme.textMuted)
            }
        }
    }

    private func subtitle(for entry: ManagedSSHEntry) -> String {
        let d = entry.draft
        let host = d.hostName.isEmpty ? d.alias : d.hostName
        var parts: [String] = []
        if !d.user.isEmpty { parts.append("\(d.user)@\(host)") } else { parts.append(host) }
        if d.port != 22 { parts.append(String(localized: "Port \(d.port)", bundle: L10n.bundle)) }
        if !d.identityFile.isEmpty { parts.append(d.identityFile) }
        return parts.joined(separator: " · ")
    }

    private func reload() async {
        entries = await service.loadManagedEntries()
    }
}

// MARK: - Shortcuts Settings

private struct ShortcutFeedback: Equatable {
    enum Tone: Equatable {
        case info
        case warning
    }

    let message: String
    let tone: Tone
}

private struct ShortcutsSettingsView: View {
    @Binding var settings: AppSettings
    @Environment(ThemeManager.self) private var theme
    @State private var filterText: String = ""
    @State private var feedback: ShortcutFeedback?

    private var visibleCategories: [(category: ShortcutCategory, actions: [ShortcutAction])] {
        let query = filterText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return ShortcutCategory.allCases.compactMap { category in
            let actions = ShortcutAction.allCases.filter { action in
                guard action.category == category else { return false }
                guard !query.isEmpty else { return true }
                let shortcutText = TreemuxKeyboardShortcuts.effectiveShortcut(for: action, in: settings)?
                    .displayString.lowercased() ?? ""
                return action.title.lowercased().contains(query)
                    || action.subtitle.lowercased().contains(query)
                    || action.localizedTitle.lowercased().contains(query)
                    || action.localizedSubtitle.lowercased().contains(query)
                    || shortcutText.contains(query)
            }
            return actions.isEmpty ? nil : (category, actions)
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.p16) {
            HStack(spacing: Spacing.p8) {
                TextField("Filter shortcuts…", text: $filterText)
                    .treemuxField(height: 28)

                Button("Reset All to Defaults") {
                    TreemuxKeyboardShortcuts.resetAll(in: &settings)
                    feedback = nil
                }
                .buttonStyle(.treemux(.secondary, size: .regular))
            }

            if let feedback {
                TreemuxInlineBanner(
                    severity: feedback.tone == .warning ? .warning : .info,
                    verbatim: feedback.message,
                    rounded: true
                ) {
                    Button {
                        self.feedback = nil
                    } label: {
                        Image(systemName: "xmark")
                            .font(DesignFonts.glyph(10, weight: .semibold))
                    }
                    .buttonStyle(.iconSmall)
                    .accessibilityLabel("Dismiss")
                }
            }

            ForEach(visibleCategories, id: \.category.id) { item in
                TreemuxSettingsSection(title: LocalizedStringKey(item.category.title)) {
                    ForEach(Array(item.actions.enumerated()), id: \.element.id) { index, action in
                        ShortcutRow(
                            action: action,
                            settings: $settings,
                            onFeedback: { feedback = $0 }
                        )
                        .padding(.horizontal, Spacing.p16)
                        .padding(.vertical, Spacing.p8)
                        if index + 1 < item.actions.count {
                            theme.hairlineColor.frame(height: 1).padding(.leading, Spacing.p16)
                        }
                    }
                }
            }
        }
    }
}

private struct ShortcutRow: View {
    let action: ShortcutAction
    @Binding var settings: AppSettings
    let onFeedback: (ShortcutFeedback?) -> Void
    @Environment(ThemeManager.self) private var theme

    private var state: ShortcutState {
        TreemuxKeyboardShortcuts.state(for: action, in: settings)
    }

    private var effectiveShortcut: StoredShortcut? {
        TreemuxKeyboardShortcuts.effectiveShortcut(for: action, in: settings)
    }

    private var canReset: Bool {
        state == .custom || (state == .disabled && action.defaultShortcut != nil)
    }

    var body: some View {
        HStack(spacing: Spacing.p8) {
            VStack(alignment: .leading, spacing: Spacing.p2) {
                Text(LocalizedStringKey(action.title))
                    .font(DesignFonts.body)
                    .foregroundStyle(theme.textPrimary)
                Text(LocalizedStringKey(action.subtitle))
                    .font(DesignFonts.caption)
                    .foregroundStyle(theme.textSecondary)
            }

            Spacer(minLength: 0)

            if canReset {
                Button("Reset") {
                    let displaced = TreemuxKeyboardShortcuts.resetShortcut(for: action, in: &settings)
                    if let displaced, let restored = action.defaultShortcut {
                        let format = String(localized: "Restored %@ to \"%@\" and cleared \"%@\".", bundle: L10n.bundle)
                        onFeedback(ShortcutFeedback(
                            message: String(format: format, restored.displayString, action.localizedTitle, displaced.localizedTitle),
                            tone: .info
                        ))
                    } else {
                        onFeedback(nil)
                    }
                }
                .buttonStyle(.treemux(.ghost, size: .compact))
            }

            if effectiveShortcut != nil {
                Button("Disable") {
                    TreemuxKeyboardShortcuts.disableShortcut(for: action, in: &settings)
                    onFeedback(nil)
                }
                .buttonStyle(.treemux(.ghost, size: .compact))
            }

            ShortcutRecorderButton(
                shortcut: effectiveShortcut,
                emptyTitle: state == .disabled
                    ? String(localized: "Disabled", bundle: L10n.bundle)
                    : String(localized: "Not Set", bundle: L10n.bundle),
                isDisabled: state == .disabled,
                onRecord: { newShortcut in
                    let result = TreemuxKeyboardShortcuts.setShortcut(newShortcut, for: action, in: &settings)
                    switch result {
                    case .assigned:
                        onFeedback(nil)
                    case .reassigned(let previousOwner):
                        let format = String(localized: "Reassigned %@ from \"%@\" to \"%@\".", bundle: L10n.bundle)
                        onFeedback(ShortcutFeedback(
                            message: String(format: format, newShortcut.displayString, previousOwner.localizedTitle, action.localizedTitle),
                            tone: .info
                        ))
                    case .rejected(let conflict):
                        let format = String(localized: "%@ is reserved for %@ and cannot be reassigned.", bundle: L10n.bundle)
                        onFeedback(ShortcutFeedback(
                            message: String(format: format, conflict.shortcut.displayString, conflict.localizedOwnerTitle),
                            tone: .warning
                        ))
                    }
                }
            )
            .frame(width: 120)
        }
        .padding(.vertical, Spacing.p2)
    }
}

// MARK: - Update Settings

private struct UpdateSettingsView: View {
    @Binding var settings: AppSettings
    @Environment(ThemeManager.self) private var theme

    private var appVersion: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "–"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.p16) {
            TreemuxSettingsSection(title: "Automatic Updates") {
                TreemuxSettingsRow(title: "Automatically check for updates") {
                    Toggle("", isOn: $settings.updates.automaticallyChecksForUpdates)
                        .labelsHidden()
                        .toggleStyle(.switch)
                        .controlSize(.small)
                }

                TreemuxSettingsRow(title: "Automatically download updates", showsDivider: false) {
                    Toggle("", isOn: $settings.updates.automaticallyDownloadsUpdates)
                        .labelsHidden()
                        .toggleStyle(.switch)
                        .controlSize(.small)
                        .disabled(!settings.updates.automaticallyChecksForUpdates)
                }
            }

            TreemuxSettingsSection(title: "About") {
                TreemuxSettingsRow(title: "Version") {
                    Text(appVersion)
                        .font(DesignFonts.dataMeta)
                        .monospacedDigit()
                        .foregroundStyle(theme.textSecondary)
                }

                TreemuxSettingsRow(title: "Software Updates", showsDivider: false) {
                    Button("Check for Updates…") {
                        AppUpdaterController.shared.checkForUpdates()
                    }
                    .buttonStyle(.treemux(.secondary, size: .regular))
                }
            }
        }
    }
}

// MARK: - Sidebar Icons Settings

private struct SidebarIconsSettingsView: View {
    @Binding var settings: AppSettings
    @Environment(WorkspaceStore.self) private var store
    @Environment(ThemeManager.self) private var theme

    private var repositoryWorkspaces: [WorkspaceModel] {
        store.workspaces.filter { !$0.isArchived && $0.kind == .repository }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.p16) {
            TreemuxSettingsSection(title: "Default") {
                SidebarIconEditorCard(
                    title: "Terminal",
                    subtitle: "Default icon for local terminals",
                    icon: $settings.defaultLocalTerminalIcon,
                    randomizer: SidebarItemIcon.random
                )
                .padding(Spacing.p16)
            }

            ForEach(repositoryWorkspaces) { workspace in
                TreemuxSettingsSection(title: LocalizedStringKey(workspace.name)) {
                    WorkspaceIconRow(workspace: workspace)
                        .padding(.horizontal, Spacing.p12)
                        .padding(.vertical, Spacing.p4)

                    ForEach(workspace.worktrees) { worktree in
                        theme.hairlineColor.frame(height: 1).padding(.leading, Spacing.p16)
                        WorktreeIconRow(workspace: workspace, worktree: worktree)
                            .padding(.horizontal, Spacing.p12)
                            .padding(.vertical, Spacing.p4)
                    }
                }
            }
        }
    }
}

private struct WorkspaceIconRow: View {
    @Environment(WorkspaceStore.self) private var store
    @Environment(ThemeManager.self) private var theme
    let workspace: WorkspaceModel

    var body: some View {
        Button {
            store.sidebarIconCustomizationRequest = SidebarIconCustomizationRequest(
                target: .workspace(workspace.id)
            )
        } label: {
            HStack(spacing: Spacing.p8) {
                SidebarItemIconView(
                    icon: store.sidebarIcon(for: workspace),
                    size: 22,
                    appearance: theme.activeTheme.appearance
                )
                Text(workspace.name)
                    .font(DesignFonts.callout.weight(.medium))
                    .foregroundStyle(theme.textPrimary)
                Spacer()
                Image(systemName: "chevron.right")
                    .font(DesignFonts.glyph(10, weight: .semibold))
                    .foregroundStyle(theme.textMuted)
            }
            .padding(.horizontal, Spacing.p8)
            .padding(.vertical, Spacing.p4)
        }
        .buttonStyle(.plain)
        .focusEffectDisabled()
        .modifier(IconRowHover())
    }
}

private struct WorktreeIconRow: View {
    @Environment(WorkspaceStore.self) private var store
    @Environment(ThemeManager.self) private var theme
    let workspace: WorkspaceModel
    let worktree: WorktreeModel

    var body: some View {
        Button {
            store.sidebarIconCustomizationRequest = SidebarIconCustomizationRequest(
                target: .worktree(workspaceID: workspace.id, worktreePath: worktree.path.path)
            )
        } label: {
            HStack(spacing: Spacing.p8) {
                SidebarItemIconView(
                    icon: store.sidebarIcon(for: worktree, in: workspace),
                    size: 18,
                    usesCircularShape: true,
                    appearance: theme.activeTheme.appearance
                )
                .padding(.leading, Spacing.p12)
                Text(worktree.branch ?? worktree.path.lastPathComponent)
                    .font(DesignFonts.callout)
                    .foregroundStyle(theme.textPrimary)
                Spacer()
                Image(systemName: "chevron.right")
                    .font(DesignFonts.glyph(10, weight: .semibold))
                    .foregroundStyle(theme.textMuted)
            }
            .padding(.horizontal, Spacing.p8)
            .padding(.vertical, Spacing.p4)
        }
        .buttonStyle(.plain)
        .focusEffectDisabled()
        .modifier(IconRowHover())
    }
}

private struct IconRowHover: ViewModifier {
    @Environment(ThemeManager.self) private var theme
    @State private var isHovered = false

    private var shape: RoundedRectangle { RoundedRectangle(cornerRadius: Radius.md, style: .continuous) }

    func body(content: Content) -> some View {
        content
            .background {
                shape
                    .fill(theme.hoverColor)
                    .opacity(isHovered ? 1 : 0)
                    .animation(Motion.hoverAnimation(isHovered), value: isHovered)
                    .padding(.vertical, Spacing.p2)
            }
            .contentShape(shape)
            .onHover { isHovered = $0 }
    }
}

// MARK: - ScrollView Bridge

/// Keeps the settings content `NSScrollView` on overlay scrollers so switching
/// between tall and short sections never shifts content width by the legacy
/// scrollbar track (~17pt), and resets scroll position to the top on section change.
private struct SettingsScrollViewBridge: NSViewRepresentable {
    let section: SettingsSheet.SettingsSection

    func makeNSView(context: Context) -> HelperView {
        let view = HelperView()
        view.currentSection = section
        return view
    }

    func updateNSView(_ nsView: HelperView, context: Context) {
        let didChangeSection = nsView.currentSection != section
        nsView.currentSection = section
        nsView.configureScrollView(resetScroll: didChangeSection)
    }

    final class HelperView: NSView {
        var currentSection: SettingsSheet.SettingsSection = .general
        private var scrollerStyleObserver: NSObjectProtocol?

        override func viewDidMoveToSuperview() {
            super.viewDidMoveToSuperview()
            configureScrollView(resetScroll: false)
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            configureScrollView(resetScroll: false)
            installScrollerStyleObserverIfNeeded()
        }

        deinit {
            if let scrollerStyleObserver {
                NotificationCenter.default.removeObserver(scrollerStyleObserver)
            }
        }

        private func installScrollerStyleObserverIfNeeded() {
            guard scrollerStyleObserver == nil else { return }
            scrollerStyleObserver = NotificationCenter.default.addObserver(
                forName: NSScroller.preferredScrollerStyleDidChangeNotification,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                self?.configureScrollView(resetScroll: false)
            }
        }

        func configureScrollView(resetScroll: Bool) {
            guard let scrollView = enclosingScrollView else { return }
            if scrollView.scrollerStyle != .overlay {
                scrollView.scrollerStyle = .overlay
            }
            if resetScroll {
                let topOrigin: NSPoint
                if let documentView = scrollView.documentView, !documentView.isFlipped {
                    let y = max(0, documentView.bounds.height - scrollView.contentView.bounds.height)
                    topOrigin = NSPoint(x: 0, y: y)
                } else {
                    topOrigin = .zero
                }
                scrollView.contentView.setBoundsOrigin(topOrigin)
                scrollView.reflectScrolledClipView(scrollView.contentView)
            }
        }
    }
}
