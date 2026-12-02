//
//  SettingsSheet.swift
//  Treemux
//

import AppKit
import SwiftUI

/// Sidebar-based settings sheet following macOS System Settings pattern.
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
            case .appearance: return "Light or dark interface"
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
            // Sidebar
            SettingsSidebar(selection: $selection)
                .frame(width: 220)
                .background(theme.sidebarBackground)
                .hairline(.trailing)

            // Detail
            VStack(spacing: 0) {
                // Header
                VStack(alignment: .leading, spacing: Spacing.p4) {
                    Text(selection.title)
                        .font(DesignFonts.pageTitle)
                        .tracking(DesignFonts.pageTitleTracking)
                    Text(selection.subtitle)
                        .font(DesignFonts.callout)
                        .foregroundStyle(theme.textSecondary)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, Spacing.p24)
                .padding(.top, Spacing.p20)
                .padding(.bottom, Spacing.p12)

                // Content. Every page scrolls itself: the grouped forms paint
                // an opaque system canvas that has to run edge to edge
                // (spec §5.8), so there is no outer scroll view or padding.
                settingsContent(for: selection)

                // Footer with Save / Cancel
                HStack(spacing: Spacing.p8) {
                    Spacer()
                    Button("Cancel") {
                        // Roll back the live appearance preview: every window
                        // switched the moment a card was clicked.
                        if draft.appearance != originalSettings.appearance {
                            theme.setAppearance(originalSettings.appearance)
                        }
                        dismiss()
                    }
                    .keyboardShortcut(.cancelAction)
                    .buttonStyle(.treemux(.secondary, size: .large))

                    Button("Save") {
                        store.updateSettings(draft)
                        languageManager.apply(languageCode: draft.language)
                        dismiss()
                    }
                    .disabled(!hasChanges)
                    .keyboardShortcut(.defaultAction)
                    .buttonStyle(.treemux(.primary, size: .large))
                }
                .padding(.vertical, Spacing.p12)
                .padding(.horizontal, Spacing.p20)
                .frame(height: 56)
                .hairline(.top)
            }
            // The grouped forms paint an opaque system canvas (measured
            // #ffffff light / #282828 dark), so the header, the footer and the
            // Form-less Appearance page sit on that very system color. A theme
            // `raised` here stepped under the header in dark and left a 4pt
            // frame around every Form. This is the one system color standing
            // in for a theme surface: it *is* the Form's canvas.
            .background(Self.formCanvasColor)
        }
        // 660 keeps the Appearance page (3 x 120pt cards + Spacing.p16 gaps +
        // Spacing.p12 padding = 416pt) inside the detail column next to the
        // 220pt sidebar with room to spare.
        .frame(minWidth: 660, idealWidth: 720, maxWidth: 900, minHeight: 460, idealHeight: 520, maxHeight: 800)
        .task {
            draft = store.settings
            originalSettings = store.settings
        }
    }

    /// Canvas of a grouped `Form`. Probed offscreen in both appearances: it
    /// renders identically to the Form's own background through SwiftUI's
    /// resolution path (`textBackgroundColor` / `controlBackgroundColor` tie;
    /// the raw AppKit catalog value does not).
    private static let formCanvasColor = Color(nsColor: .windowBackgroundColor)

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

/// Settings section list. Replaces the system `List(.sidebar)`, whose
/// selection drew the solid accent highlight, with the same neutral raised
/// selection face as the main window sidebar (design principle 5: accent
/// marks actions, never the current position). Hover and selection faces are
/// always rendered shapes whose opacity animates (spec §2.3); the system
/// focus ring is suppressed because the selection face already shows the
/// current row.
private struct SettingsSidebar: View {
    // `fileprivate` (not `private`) so it can appear in the `selection`
    // binding's signature without tripping the member-access rule.
    fileprivate typealias SettingsSection = SettingsSheet.SettingsSection

    @Binding var selection: SettingsSection
    @Environment(ThemeManager.self) private var theme

    /// One hover state for the whole list so only a single row is hovered.
    @State private var hovered: SettingsSection?
    /// Keyboard focus of the list; arrow keys move it together with `selection`.
    @FocusState private var focusedSection: SettingsSection?

    private var shape: RoundedRectangle { RoundedRectangle(cornerRadius: Radius.md, style: .continuous) }

    var body: some View {
        ScrollView {
            VStack(spacing: 0) {
                ForEach(SettingsSection.allCases) { section in
                    row(for: section)
                }
            }
            .padding(Spacing.p8)
        }
    }

    // MARK: Row

    private func row(for section: SettingsSection) -> some View {
        let isSelected = selection == section
        let isHovered = hovered == section
        return Button {
            selection = section
            // Clicking also gives the row keyboard focus so the arrow keys
            // keep working from there.
            focusedSection = section
        } label: {
            HStack(spacing: Spacing.p8) {
                Image(systemName: section.icon)
                    .font(DesignFonts.glyph(13))
                    .foregroundStyle(isSelected ? theme.textPrimary : theme.textSecondary)
                    .frame(width: 16)
                Text(section.title)
                    .font(DesignFonts.body)
                    .foregroundStyle(theme.textPrimary)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, Spacing.p8)
            .frame(height: 28)
            .contentShape(shape)
        }
        .buttonStyle(.plain)
        .focusable()
        .focusEffectDisabled()
        .focused($focusedSection, equals: section)
        // Tab moves keyboard focus without triggering the row action, so
        // focus drives selection too; the selection face is the indicator.
        .onChange(of: focusedSection) { _, next in
            if let next { selection = next }
        }
        .onKeyPress(.downArrow) { moveSelection(from: section, offset: 1) }
        .onKeyPress(.upArrow) { moveSelection(from: section, offset: -1) }
        .accessibilityAddTraits(isSelected ? AccessibilityTraits.isSelected : [])
        .background {
            ZStack {
                // Hover layer: always rendered, opacity only. It fades out
                // when the hovered row becomes selected instead of snapping.
                shape
                    .fill(theme.hoverColor)
                    .opacity(isHovered && !isSelected ? 1 : 0)
                    .animation(Motion.hoverAnimation(isHovered), value: isHovered)
                    .animation(Motion.hover, value: isSelected)
                selectionLayer
                    .opacity(isSelected ? 1 : 0)
                    .animation(Motion.hover, value: isSelected)
            }
            // Vertical inset so neighbouring faces never touch: the row stays
            // 28pt, the face is 24pt (the main sidebar's (8, 2) inset).
            .padding(.vertical, Spacing.p2)
        }
        .onHover { setHovered($0, for: section) }
    }

    /// Raised card with a soft shadow in the light skin; the dark skin
    /// separates surfaces by tone and draws no shadow.
    @ViewBuilder
    private var selectionLayer: some View {
        if theme.isDarkAppearance {
            shape.fill(theme.raisedColor)
        } else {
            shape
                .fill(theme.raisedColor)
                .shadow(color: Shadow.selection.color, radius: Shadow.selection.radius, y: Shadow.selection.y)
        }
    }

    // MARK: Interaction

    /// Arrow keys move the selection to the neighbouring section (wrapping at
    /// the ends) and carry keyboard focus with it, so the list is usable
    /// without a mouse.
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
            // Only clear when this row is still the hovered one; another row
            // may already have taken over.
            hovered = nil
        }
    }
}

// MARK: - General Settings

private struct GeneralSettingsView: View {
    @Binding var settings: AppSettings
    @Environment(ThemeManager.self) private var theme

    var body: some View {
        Form {
            Picker("Language", selection: $settings.language) {
                Text("Follow System").tag("system")
                Text("English").tag("en")
                Text("中文").tag("zh-Hans")
            }

            Picker("On startup", selection: $settings.startup.restoreLastSession) {
                Text("Restore Last Session").tag(true)
                Text("Blank Window").tag(false)
            }

            Section {
                Toggle("Show default terminal (~)", isOn: $settings.showDefaultTerminal)
            } footer: {
                Text("Always shown when no other workspace exists.")
                    .font(DesignFonts.callout)
                    .foregroundStyle(theme.textSecondary)
            }

            Section {
                Toggle("Enable code completion in the editor", isOn: $settings.enableCodeCompletion)
            } footer: {
                Text("Suggestions are drawn from words already present in the buffer. LSP-based completion is not yet supported.")
                    .font(DesignFonts.callout)
                    .foregroundStyle(theme.textSecondary)
            }

            Section {
                Picker("File tree density", selection: $settings.fileTree.density) {
                    ForEach(TreeDensity.allCases) { density in
                        Text(densityTitle(density)).tag(density)
                    }
                }
            } footer: {
                Text("Row height and font size in the file browser tree.")
                    .font(DesignFonts.callout)
                    .foregroundStyle(theme.textSecondary)
            }
        }
        .formStyle(.grouped)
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

    // Bridges the integer offset to Slider's Double API; the setter rounds and
    // clamps through the single source of truth so drags never escape the range.
    private var offsetSliderBinding: Binding<Double> {
        Binding(
            get: { Double(settings.terminal.fontSizeOffset) },
            set: { settings.terminal.fontSizeOffset = TerminalSettings.clamp(Int($0.rounded())) }
        )
    }

    var body: some View {
        Form {
            TextField("Default shell", text: $settings.terminal.defaultShell)

            Section {
                // One row: the slider, icon steppers around the mono offset,
                // and a quiet Reset. The steppers keep their text labels for
                // accessibility and tooltips.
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

                    Spacer()

                    Button("Reset") {
                        settings.terminal.fontSizeOffset = 0
                    }
                    .buttonStyle(.ghost)
                    .disabled(settings.terminal.fontSizeOffset == 0)
                }
            } header: {
                Text("Terminal Font Size")
            } footer: {
                VStack(alignment: .leading, spacing: Spacing.p2) {
                    Text("Currently \(currentDisplayPointSize) pt on this display.")
                    Text("The font size adjusts automatically per display so physical size stays consistent. Use ⌘= / ⌘- / ⌘0 to adjust quickly.")
                }
                .font(DesignFonts.callout)
                .foregroundStyle(theme.textSecondary)
            }

            Picker("Cursor style", selection: $settings.terminal.cursorStyle) {
                Text("Block").tag("block")
                Text("Bar").tag("bar")
                Text("Underline").tag("underline")
            }

            Section {
                Toggle("Pause rendering of hidden terminals", isOn: $settings.terminal.suspendHiddenSurfaces)
            } footer: {
                Text("Reduces memory and GPU usage for terminals not currently visible on screen.")
                    .font(DesignFonts.callout)
                    .foregroundStyle(theme.textSecondary)
            }
        }
        .formStyle(.grouped)
    }
}

// MARK: - Session Settings

private struct SessionSettingsView: View {
    @Binding var settings: AppSettings
    let daemonStatus: String?
    @Environment(ThemeManager.self) private var theme

    var body: some View {
        Form {
            Section {
                Toggle("Keep terminals running when Treemux quits", isOn: $settings.sessions.keepSessionsAlive)
            } footer: {
                Text("Terminal processes are owned by a small background service (treemux-server). Quitting, crashing or updating Treemux no longer interrupts them; panes re-attach on the next launch. Turn off to let Treemux own every process directly.")
                    .font(DesignFonts.callout)
                    .foregroundStyle(theme.textSecondary)
            }

            // Only the dependent sections follow the switch. Disabling the
            // whole Form also disabled the Toggle above, so the page locked
            // the moment "Keep terminals running" was turned off.
            Group {
                Section {
                    Toggle("Reopen panes on next launch", isOn: $settings.sessions.keepRunningOnQuit)
                } footer: {
                    Text("Terminals keep running after Treemux quits and return to their panes on the next launch. Turn off to terminate every terminal when quitting. To end everything just once, hold Option and choose Quit and Terminate All from the app menu.")
                        .font(DesignFonts.callout)
                        .foregroundStyle(theme.textSecondary)
                }

                Section {
                    Picker("Keep remote sessions alive", selection: $settings.sessions.remotePersistence) {
                        Text("Ask once per server about tmux").tag(RemotePersistenceMode.ask)
                        Text("Always use tmux when available").tag(RemotePersistenceMode.always)
                        Text("Never").tag(RemotePersistenceMode.never)
                    }
                } footer: {
                    Text("SSH panes use Treemux Server when it is installed on the server (reconnect in place, screen replay, AI status). Servers with only tmux get a treemux-managed tmux session (-L treemux, your tmux configuration is ignored); servers with neither run plain ssh.")
                        .font(DesignFonts.callout)
                        .foregroundStyle(theme.textSecondary)
                }

                Section {
                    Stepper(value: $settings.sessions.daemonIdleMinutes, in: 1...240) {
                        Text("Background service exits after \(settings.sessions.daemonIdleMinutes) idle minutes")
                    }
                    Stepper(value: $settings.sessions.replayLogMiB, in: 1...256) {
                        Text("Replay log limit: \(settings.sessions.replayLogMiB) MiB per session")
                    }
                } header: {
                    Text("Service")
                } footer: {
                    Text("Idle means no running sessions and no connected windows. The replay log is the output re-played when a pane re-attaches.")
                        .font(DesignFonts.callout)
                        .foregroundStyle(theme.textSecondary)
                }

                if let daemonStatus {
                    Section {
                        Label(daemonStatus, systemImage: "exclamationmark.triangle")
                            .foregroundStyle(theme.warningColor)
                            .font(DesignFonts.callout)
                    } header: {
                        Text("Service Status")
                    }
                }
            }
            .disabled(!settings.sessions.keepSessionsAlive)
        }
        .formStyle(.grouped)
    }
}

// MARK: - Notification Settings

private struct NotificationSettingsView: View {
    @Binding var settings: AppSettings
    @Environment(ThemeManager.self) private var theme

    private var anyEnabled: Bool {
        settings.notifications.notifyOnDone
            || settings.notifications.notifyOnBlocked
            || settings.notifications.notifyOnError
            || settings.notifications.notifyLongCommands
    }

    var body: some View {
        Form {
            Section {
                Toggle("Notify when a task finishes", isOn: $settings.notifications.notifyOnDone)
                Toggle("Notify when input or confirmation is required", isOn: $settings.notifications.notifyOnBlocked)
                Toggle("Notify on errors", isOn: $settings.notifications.notifyOnError)
            } header: {
                Text("AI Agent Activity")
            } footer: {
                Text("State comes from the OSC 7501 program status protocol (Claude Code, Codex, pi, Qwen Code, Goose, Kiro) and from terminal notifications. No hooks are installed in your tool configuration.")
                    .font(DesignFonts.callout)
                    .foregroundStyle(theme.textSecondary)
            }

            Section {
                Toggle("Notify when long commands finish", isOn: $settings.notifications.notifyLongCommands)
                Stepper(
                    value: $settings.notifications.longCommandThreshold,
                    in: 1...3600,
                    step: settings.notifications.longCommandThreshold >= 60 ? 30 : 5
                ) {
                    Text("Minimum duration: \(Int(settings.notifications.longCommandThreshold)) s")
                }
                .disabled(!settings.notifications.notifyLongCommands)
            } header: {
                Text("Shell Commands")
            } footer: {
                Text("Applies to plain shell commands. AI tools that report their own state are not notified twice.")
                    .font(DesignFonts.callout)
                    .foregroundStyle(theme.textSecondary)
            }

            Section {
                Toggle("Only when the pane is not visible", isOn: $settings.notifications.onlyWhenNotVisible)
                Toggle("Play a sound", isOn: $settings.notifications.playSound)
                Toggle("Show unread count on the Dock icon", isOn: $settings.notifications.dockBadge)
            } header: {
                Text("Delivery")
            } footer: {
                Text("Clicking a notification reveals the pane it came from.")
                    .font(DesignFonts.callout)
                    .foregroundStyle(theme.textSecondary)
            }
        }
        .formStyle(.grouped)
        .task {
            if anyEnabled {
                await UserNotificationService.shared.requestAuthorizationIfNeeded()
            }
        }
        .onChange(of: settings.notifications) { _, _ in
            if anyEnabled {
                Task { await UserNotificationService.shared.requestAuthorizationIfNeeded() }
            }
        }
    }
}

// MARK: - Appearance Settings

/// Light / Dark / Auto selector. Every card is drawn with the tokens of the
/// appearance it represents (never the active theme), so the previews stay
/// stable while the user previews another look. Clicking a card switches all
/// windows immediately; the sheet's Cancel rolls that live preview back.
private struct AppearanceSettingsView: View {
    @Binding var settings: AppSettings
    let themeManager: ThemeManager

    @Namespace private var ringNamespace
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private static let ringID = "appearance-ring"

    /// Reduce Motion keeps the ring in place and crossfades it (spec §6.5).
    private var matchedRingID: String? { reduceMotion ? nil : Self.ringID }
    private var ringAnimation: Animation { reduceMotion ? Motion.reduced : Motion.move }

    /// Plain layout (no `Form`): the page title already says "Appearance", so
    /// a grouped section header would repeat it, and the cards sit directly on
    /// the Form canvas with the Auto hint beneath them.
    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.p16) {
            HStack(spacing: Spacing.p16) {
                ForEach(AppearanceMode.allCases) { mode in
                    appearanceCard(for: mode)
                }
            }
            // The row spans the column and keeps the cards leading. At the
            // sheet's 660pt minimum the 392pt of cards still clear the
            // Spacing.p12 padding on both sides.
            .frame(maxWidth: .infinity, alignment: .leading)
            .animation(ringAnimation, value: settings.appearance)

            if settings.appearance == .system {
                Text("Auto follows the macOS appearance in System Settings.")
                    .font(DesignFonts.callout)
                    .foregroundStyle(themeManager.textSecondary)
            }
        }
        .padding(.horizontal, Spacing.p12)
        .padding(.top, Spacing.p24)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func appearanceCard(for mode: AppearanceMode) -> some View {
        let isSelected = settings.appearance == mode
        let label = Self.label(for: mode)
        return Button {
            settings.appearance = mode
            themeManager.setAppearance(mode)
        } label: {
            VStack(spacing: Spacing.p8) {
                AppearancePreview(mode: mode, borderColor: themeManager.borderStrongColor)
                    .padding(Spacing.p2)
                    .background { selectionRing(isSelected: isSelected) }

                Text(label)
                    .font(DesignFonts.caption)
                    .foregroundStyle(themeManager.textPrimary)
            }
        }
        .buttonStyle(.plain)
        // The custom accent ring is the focus indicator; the system halo
        // would draw a second ring around the card and its caption.
        .focusEffectDisabled()
        .accessibilityLabel(Text(label))
        .accessibilityAddTraits(isSelected ? AccessibilityTraits.isSelected : [])
    }

    /// 2pt accent ring around the selected card, concentric with it
    /// (Radius.md + the Spacing.p2 padding around the Radius.md card). The ring
    /// exists only on the selected card so `matchedGeometryEffect` slides it
    /// between cards; without a matched id it simply fades in place.
    @ViewBuilder
    private func selectionRing(isSelected: Bool) -> some View {
        if isSelected {
            RoundedRectangle(cornerRadius: Radius.md + Spacing.p2, style: .continuous)
                .strokeBorder(themeManager.accentColor, lineWidth: 2)
                .matchedGeometryEffect(id: matchedRingID, in: ringNamespace)
        }
    }

    private static func label(for mode: AppearanceMode) -> LocalizedStringKey {
        switch mode {
        case .light: return "Light"
        case .dark: return "Dark"
        case .system: return "Auto"
        }
    }
}

/// Miniature window for one appearance, drawn only from that appearance's own
/// `BuiltInThemes` tokens (so `Color(hex:)` never sees a non-token value). The
/// Auto card is two half-width windows side by side: Light left, Dark right.
private struct AppearancePreview: View {
    /// Preview size from the design spec (§4.1 "外观预览卡").
    static let size = CGSize(width: 120, height: 76)

    let mode: AppearanceMode
    /// Card stroke; the active theme's `borderStrong` is shared by all cards.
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
                miniWindow(BuiltInThemes.light, width: half).frame(width: half)
                miniWindow(BuiltInThemes.dark, width: half).frame(width: half)
            }
        } else {
            miniWindow(
                BuiltInThemes.theme(for: mode, systemAppearance: NSApp?.effectiveAppearance),
                width: Self.size.width
            )
        }
    }

    /// Sidebar strip on the left, terminal area with a tab strip and two text
    /// lines on the right. Horizontal metrics scale with `width` so the
    /// half-width Auto card keeps the same proportions.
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
                        .fill(Color(hex: palette.ui.textSecondary))
                        .frame(width: textWidth * 0.6, height: 3)
                    Capsule()
                        .fill(Color(hex: palette.ui.textSecondary))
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
        Form {
            Section("SSH Servers") {
                if entries.isEmpty {
                    Text("No SSH hosts found")
                        .foregroundStyle(theme.textSecondary)
                }
                ForEach(entries) { entry in
                    serverRow(entry)
                }
                Button {
                    editSheet = .add
                } label: {
                    Label("New Server", systemImage: "plus")
                }
            }

            Section("SSH Config Paths") {
                ForEach(settings.ssh.configPaths.indices, id: \.self) { index in
                    TextField("Path", text: $settings.ssh.configPaths[index])
                }
            }

            Section("Advanced") {
                Button("Edit Raw Config File…") { showRawEditor = true }
            }
        }
        .formStyle(.grouped)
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
        // Read-only rows are marked by muted text only: the former 0.55
        // opacity pulled the alias down to ≈2.3:1 on the Form canvas.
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

private struct ShortcutsSettingsView: View {
    @Binding var settings: AppSettings

    var body: some View {
        Form {
            ForEach(ShortcutCategory.allCases.filter { cat in
                ShortcutAction.allCases.contains { $0.category == cat }
            }) { category in
                Section(LocalizedStringKey(category.title)) {
                    let actions = ShortcutAction.allCases.filter { $0.category == category }
                    ForEach(actions) { action in
                        ShortcutRow(action: action, settings: $settings)
                    }
                }
            }

            Section {
                Button("Reset All to Defaults") {
                    TreemuxKeyboardShortcuts.resetAll(in: &settings)
                }
            }
        }
        .formStyle(.grouped)
    }
}

private struct ShortcutRow: View {
    let action: ShortcutAction
    @Binding var settings: AppSettings
    @Environment(ThemeManager.self) private var theme

    private var state: ShortcutState {
        TreemuxKeyboardShortcuts.state(for: action, in: settings)
    }

    private var effectiveShortcut: StoredShortcut? {
        TreemuxKeyboardShortcuts.effectiveShortcut(for: action, in: settings)
    }

    var body: some View {
        // One row: title, secondary actions, then the 120pt recorder they act
        // on, so Reset / Disable never drift away from the binding.
        HStack(spacing: Spacing.p8) {
            VStack(alignment: .leading, spacing: Spacing.p2) {
                Text(LocalizedStringKey(action.title))
                    .font(DesignFonts.body)
                Text(LocalizedStringKey(action.subtitle))
                    .font(DesignFonts.caption)
                    .foregroundStyle(theme.textSecondary)
            }

            Spacer(minLength: 0)

            if state == .custom {
                Button {
                    TreemuxKeyboardShortcuts.resetShortcut(for: action, in: &settings)
                } label: {
                    Text("Reset")
                        .font(DesignFonts.callout)
                }
                .buttonStyle(.ghost)
            }

            if state != .disabled {
                Button {
                    TreemuxKeyboardShortcuts.disableShortcut(for: action, in: &settings)
                } label: {
                    Text("Disable")
                        .font(DesignFonts.callout)
                }
                .buttonStyle(.ghost)
            }

            ShortcutRecorderButton(
                shortcut: Binding(
                    get: { effectiveShortcut },
                    set: { newShortcut in
                        if let shortcut = newShortcut {
                            TreemuxKeyboardShortcuts.setShortcut(shortcut, for: action, in: &settings)
                        }
                    }
                ),
                // A disabled binding is nil, so the recorder has to say so
                // instead of reading like an unbound action.
                emptyTitle: state == .disabled
                    ? String(localized: "Disabled", bundle: L10n.bundle)
                    : String(localized: "Not Set", bundle: L10n.bundle),
                isDisabled: state == .disabled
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
        Form {
            Section {
                Toggle("Automatically check for updates",
                       isOn: $settings.updates.automaticallyChecksForUpdates)

                Toggle("Automatically download updates",
                       isOn: $settings.updates.automaticallyDownloadsUpdates)
                    .disabled(!settings.updates.automaticallyChecksForUpdates)
            }

            Section {
                HStack {
                    Text("Version")
                    Spacer()
                    Text(appVersion)
                        .foregroundStyle(theme.textSecondary)
                }

                Button("Check for Updates…") {
                    AppUpdaterController.shared.checkForUpdates()
                }
            }
        }
        .formStyle(.grouped)
    }
}

// MARK: - Sidebar Icons Settings

private struct SidebarIconsSettingsView: View {
    @Binding var settings: AppSettings
    @Environment(WorkspaceStore.self) private var store

    /// Repository workspaces (non-archived) for the instance-level icon list.
    private var repositoryWorkspaces: [WorkspaceModel] {
        store.workspaces.filter { !$0.isArchived && $0.kind == .repository }
    }

    var body: some View {
        Form {
            // Global default: Terminal only
            Section("Default") {
                SidebarIconEditorCard(
                    title: "Terminal",
                    subtitle: "Default icon for local terminals",
                    icon: $settings.defaultLocalTerminalIcon,
                    randomizer: SidebarItemIcon.random
                )
            }

            // Per-repository instance icons
            ForEach(repositoryWorkspaces) { workspace in
                Section(workspace.name) {
                    // Workspace icon row
                    WorkspaceIconRow(workspace: workspace)

                    // Worktree icon rows
                    ForEach(workspace.worktrees) { worktree in
                        WorktreeIconRow(workspace: workspace, worktree: worktree)
                    }
                }
            }
        }
        .formStyle(.grouped)
    }
}

/// A clickable row showing a workspace's current icon. Tapping opens the customization sheet.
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
                SidebarItemIconView(icon: store.sidebarIcon(for: workspace), size: 22)
                Text(workspace.name)
                    .font(DesignFonts.callout.weight(.medium))
                Spacer()
                Image(systemName: "chevron.right")
                    .font(DesignFonts.glyph(10, weight: .semibold))
                    .foregroundStyle(theme.textMuted)
            }
        }
        .buttonStyle(.plain)
        .focusEffectDisabled()
        .modifier(IconRowHover())
    }
}

/// A clickable row showing a worktree's current icon. Tapping opens the customization sheet.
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
                SidebarItemIconView(icon: store.sidebarIcon(for: worktree, in: workspace), size: 18)
                    .padding(.leading, Spacing.p12)
                Text(worktree.branch ?? worktree.path.lastPathComponent)
                    .font(DesignFonts.callout)
                Spacer()
                Image(systemName: "chevron.right")
                    .font(DesignFonts.glyph(10, weight: .semibold))
                    .foregroundStyle(theme.textMuted)
            }
        }
        .buttonStyle(.plain)
        .focusEffectDisabled()
        .modifier(IconRowHover())
    }
}

/// Hover feedback for the plain-styled sidebar-icon rows: an always-rendered
/// r8 `hover` face whose opacity animates (spec §2.3), inset Spacing.p2
/// vertically so it never touches the section box edges.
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
