//
//  AppSettings.swift
//  Treemux
//

import Foundation
import CoreGraphics

// MARK: - File-Tree Density

/// File-tree row sizing density. Pure value type so the size maps are unit-testable.
enum TreeDensity: String, Codable, CaseIterable, Identifiable, Equatable {
    case compact
    case comfortable
    case spacious

    var id: String { rawValue }

    /// Row height in points.
    var rowHeight: CGFloat {
        switch self {
        case .compact: return 28
        case .comfortable: return 32
        case .spacious: return 38
        }
    }

    /// File-name font size in points.
    var fontSize: CGFloat {
        switch self {
        case .compact: return 12
        case .comfortable: return 13
        case .spacious: return 15
        }
    }
}

/// File-browser appearance settings (row density). Distinct from the top-level
/// `AppSettings.appearance` (light/dark/system) selector.
struct FileTreeSettings: Codable, Equatable {
    var density: TreeDensity = .comfortable
}

// MARK: - Appearance & Theme Presets

/// Which of the two built-in appearances the UI uses. `.system` follows the
/// macOS appearance; `ThemeManager` resolves it to `ThemeAppearance` at
/// runtime and re-resolves when the system flips.
enum AppearanceMode: String, Codable, CaseIterable, Identifiable, Equatable {
    case light
    case dark
    case system

    var id: String { rawValue }

    var themeAppearance: ThemeAppearance? {
        switch self {
        case .light: return .light
        case .dark: return .dark
        case .system: return nil
        }
    }
}

/// Curated built-in theme palettes, each shipping a coordinated light and dark skin.
enum ThemePreset: String, Codable, CaseIterable, Identifiable, Equatable {
    case studio
    case sand
    case nordic
    case midnight

    var id: String { rawValue }
}

/// Sidebar surface treatment relative to the detail canvas.
enum SidebarSurfaceStyle: String, Codable, CaseIterable, Identifiable, Equatable {
    /// Subtle tinted separation between sidebar and detail workspace.
    case tinted
    /// Seamless blend matching the main window canvas tone.
    case matchCanvas

    var id: String { rawValue }
}

/// Where Treemux displays its app icon (mirrors Rex's visibility model).
///
/// - `menuBarOnly`: shown in both Dock and menu bar while windows are open;
///   automatically hides the Dock icon (`.accessory`) once all windows close,
///   staying reachable from the macOS menu bar.
/// - `dockAndMenuBar`: always shown in both the Dock and the menu bar.
/// - `dockOnly`: shown in the Dock only (no menu bar status item).
enum AppIconVisibility: String, Codable, CaseIterable, Identifiable, Equatable {
    case menuBarOnly
    case dockAndMenuBar
    case dockOnly

    var id: String { rawValue }
}

// MARK: - Application Settings

/// Top-level application settings persisted as JSON.
struct AppSettings: Codable, Equatable {
    var version: Int = 1
    var language: String = "system"
    /// Built-in appearance. Light is the product default; every install before
    /// this field existed (which only had a theme id) is migrated to light too.
    var appearance: AppearanceMode = .light
    /// Curated built-in palette family (each has light and dark skins).
    var themePreset: ThemePreset = .studio
    /// Sidebar surface style (tinted separation vs. matching the canvas).
    var sidebarSurfaceStyle: SidebarSurfaceStyle = .tinted
    /// Softly dims unfocused split panes so the active pane stands out without loud borders.
    var dimInactivePanes: Bool = true
    /// Automatically rebalances same-axis splits when panes open, close, or move,
    /// while preserving dividers that the user manually dragged.
    var autobalanceSplits: Bool = true
    var terminal: TerminalSettings = TerminalSettings()
    var startup: StartupSettings = StartupSettings()
    var ssh: SSHSettings = SSHSettings()
    var shortcutOverrides: [String: ShortcutOverride] = [:]
    var defaultLocalTerminalIcon: SidebarItemIcon = .localTerminalDefault
    var updates: UpdateSettings = UpdateSettings()
    /// Controls whether the built-in `~` terminal workspace appears in the sidebar.
    /// True by default. When false and at least one other workspace exists, `~` is filtered out.
    /// When false and no other workspace exists, the filter is overridden as a fallback so the sidebar is never empty.
    var showDefaultTerminal: Bool = true

    /// Whether the editor shows a word-completion popover while typing.
    /// Backed by `BufferWordIndex` (Tier 3a per the P1 design doc); LSP-based
    /// completion is deferred to P2.
    var enableCodeCompletion: Bool = true

    /// File-browser tree appearance (row density). See `FileTreeSettings`.
    var fileTree: FileTreeSettings = FileTreeSettings()

    /// Agent / terminal attention notifications. See `NotificationSettings`.
    var notifications: NotificationSettings = NotificationSettings()
    /// Session persistence (the `treemux-server` daemon). See `SessionSettings`.
    var sessions: SessionSettings = SessionSettings()
    /// Dock and menu bar icon visibility. Defaults to `.menuBarOnly` so closing
    /// windows hides the Dock icon and keeps Treemux in the top menu bar.
    var appIconVisibility: AppIconVisibility = .menuBarOnly

    private enum LegacyCodingKeys: String, CodingKey {
        case activeThemeID
    }

    enum CodingKeys: String, CodingKey {
        case version, language, appearance, themePreset, sidebarSurfaceStyle, dimInactivePanes,
             autobalanceSplits, terminal, startup, ssh, shortcutOverrides, defaultLocalTerminalIcon, updates,
             showDefaultTerminal, enableCodeCompletion, fileTree, notifications, sessions,
             appIconVisibility
    }

    init() {}

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        version = try container.decodeIfPresent(Int.self, forKey: .version) ?? 1
        language = try container.decodeIfPresent(String.self, forKey: .language) ?? "system"
        appearance = Self.decodeAppearance(from: decoder)
        themePreset = try container.decodeIfPresent(ThemePreset.self, forKey: .themePreset) ?? .studio
        sidebarSurfaceStyle = try container.decodeIfPresent(SidebarSurfaceStyle.self, forKey: .sidebarSurfaceStyle) ?? .tinted
        dimInactivePanes = try container.decodeIfPresent(Bool.self, forKey: .dimInactivePanes) ?? true
        autobalanceSplits = try container.decodeIfPresent(Bool.self, forKey: .autobalanceSplits) ?? true
        terminal = try container.decodeIfPresent(TerminalSettings.self, forKey: .terminal) ?? TerminalSettings()
        startup = try container.decodeIfPresent(StartupSettings.self, forKey: .startup) ?? StartupSettings()
        ssh = try container.decodeIfPresent(SSHSettings.self, forKey: .ssh) ?? SSHSettings()
        shortcutOverrides = try container.decodeIfPresent([String: ShortcutOverride].self, forKey: .shortcutOverrides) ?? [:]
        defaultLocalTerminalIcon = try container.decodeIfPresent(SidebarItemIcon.self, forKey: .defaultLocalTerminalIcon) ?? .localTerminalDefault
        updates = try container.decodeIfPresent(UpdateSettings.self, forKey: .updates) ?? UpdateSettings()
        showDefaultTerminal = try container.decodeIfPresent(Bool.self, forKey: .showDefaultTerminal) ?? true
        enableCodeCompletion = try container.decodeIfPresent(Bool.self, forKey: .enableCodeCompletion) ?? true
        fileTree = try container.decodeIfPresent(FileTreeSettings.self, forKey: .fileTree) ?? FileTreeSettings()
        notifications = try container.decodeIfPresent(NotificationSettings.self, forKey: .notifications) ?? NotificationSettings()
        sessions = try container.decodeIfPresent(SessionSettings.self, forKey: .sessions) ?? SessionSettings()
        appIconVisibility = try container.decodeIfPresent(AppIconVisibility.self, forKey: .appIconVisibility) ?? .menuBarOnly
    }

    /// Settings written before the visual refresh carried a `activeThemeID`
    /// (defaulting to the old dark theme) plus an ignored `appearance: "system"`
    /// string. Those themes no longer exist and the old default cannot be told
    /// apart from an explicit choice, so the presence of the legacy key resets
    /// the file to the new default (light). Files in the new format decode
    /// `appearance` as an `AppearanceMode`; unknown values fall back to light.
    private static func decodeAppearance(from decoder: Decoder) -> AppearanceMode {
        if let legacy = try? decoder.container(keyedBy: LegacyCodingKeys.self),
           legacy.contains(.activeThemeID) {
            return .light
        }
        guard let container = try? decoder.container(keyedBy: CodingKeys.self),
              let raw = try? container.decodeIfPresent(String.self, forKey: .appearance),
              let mode = AppearanceMode(rawValue: raw) else {
            return .light
        }
        return mode
    }
}

/// Curated macOS system alert sounds exposed in Notification Settings.
enum NotificationSoundPreset: String, CaseIterable, Identifiable, Codable, Sendable {
    case pop = "Pop"
    case tink = "Tink"
    case hero = "Hero"
    case purr = "Purr"
    case submarine = "Submarine"
    case bottle = "Bottle"
    case glass = "Glass"
    case ping = "Ping"
    case morse = "Morse"
    case blow = "Blow"
    case frog = "Frog"
    case funk = "Funk"
    case sosumi = "Sosumi"
    case basso = "Basso"

    static let defaultSound: NotificationSoundPreset = .pop

    var id: String { rawValue }
    var displayName: String { rawValue }
}

/// Settings controlling how terminal activity (AI agent state, long commands,
/// bells) is surfaced as system notifications, Dock badge and sounds.
struct NotificationSettings: Codable, Equatable {
    /// Notify when an agent reports `done` (task finished).
    var notifyOnDone: Bool = true
    /// Notify when an agent reports `blocked` (needs confirmation / input).
    var notifyOnBlocked: Bool = true
    /// Notify when an agent reports `error`.
    var notifyOnError: Bool = true
    /// Notify when a long-running non-agent command finishes.
    var notifyLongCommands: Bool = true
    /// Minimum duration (seconds) for a command to count as "long".
    var longCommandThreshold: Double = 10
    /// Only notify when the pane is not visible or the app is not frontmost.
    var onlyWhenNotVisible: Bool = true
    /// Play a sound with each notification.
    var playSound: Bool = true
    /// Selected macOS system sound name (see `NotificationSoundPreset`).
    var soundName: String = NotificationSoundPreset.defaultSound.rawValue
    /// Continue playing the alert sound even while the pane is visible and active.
    var playSoundWhenVisible: Bool = true
    /// Show the number of unviewed attention items on the Dock icon.
    var dockBadge: Bool = true
    /// Rate limit per pane: at most one notification per this many seconds.
    var perPaneRateLimit: Double = 60

    init(
        notifyOnDone: Bool = true,
        notifyOnBlocked: Bool = true,
        notifyOnError: Bool = true,
        notifyLongCommands: Bool = true,
        longCommandThreshold: Double = 10,
        onlyWhenNotVisible: Bool = true,
        playSound: Bool = true,
        soundName: String = NotificationSoundPreset.defaultSound.rawValue,
        playSoundWhenVisible: Bool = true,
        dockBadge: Bool = true,
        perPaneRateLimit: Double = 60
    ) {
        self.notifyOnDone = notifyOnDone
        self.notifyOnBlocked = notifyOnBlocked
        self.notifyOnError = notifyOnError
        self.notifyLongCommands = notifyLongCommands
        self.longCommandThreshold = longCommandThreshold
        self.onlyWhenNotVisible = onlyWhenNotVisible
        self.playSound = playSound
        self.soundName = soundName
        self.playSoundWhenVisible = playSoundWhenVisible
        self.dockBadge = dockBadge
        self.perPaneRateLimit = perPaneRateLimit
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        notifyOnDone = try container.decodeIfPresent(Bool.self, forKey: .notifyOnDone) ?? true
        notifyOnBlocked = try container.decodeIfPresent(Bool.self, forKey: .notifyOnBlocked) ?? true
        notifyOnError = try container.decodeIfPresent(Bool.self, forKey: .notifyOnError) ?? true
        notifyLongCommands = try container.decodeIfPresent(Bool.self, forKey: .notifyLongCommands) ?? true
        longCommandThreshold = try container.decodeIfPresent(Double.self, forKey: .longCommandThreshold) ?? 10
        onlyWhenNotVisible = try container.decodeIfPresent(Bool.self, forKey: .onlyWhenNotVisible) ?? true
        playSound = try container.decodeIfPresent(Bool.self, forKey: .playSound) ?? true
        let decodedSound = try container.decodeIfPresent(String.self, forKey: .soundName) ?? NotificationSoundPreset.defaultSound.rawValue
        soundName = NotificationSoundPreset(rawValue: decodedSound)?.rawValue ?? NotificationSoundPreset.defaultSound.rawValue
        playSoundWhenVisible = try container.decodeIfPresent(Bool.self, forKey: .playSoundWhenVisible) ?? true
        dockBadge = try container.decodeIfPresent(Bool.self, forKey: .dockBadge) ?? true
        perPaneRateLimit = try container.decodeIfPresent(Double.self, forKey: .perPaneRateLimit) ?? 60
    }

    /// True when at least one notification trigger is enabled.
    var anyEnabled: Bool {
        notifyOnDone || notifyOnBlocked || notifyOnError || notifyLongCommands
    }

    /// Clamps user-editable values into sane ranges.
    func clamped() -> NotificationSettings {
        var copy = self
        copy.longCommandThreshold = min(max(longCommandThreshold, 1), 3600)
        copy.perPaneRateLimit = min(max(perPaneRateLimit, 0), 3600)
        return copy
    }
}

/// Terminal emulator appearance and behavior settings.
///
/// Note: the user-facing font size is expressed as `fontSizeOffset` — an
/// integer relative to a hidden base. The actual point size used by Ghostty
/// is computed at render time from the active display's PPI via
/// `AdaptiveFontSizeCalculator`. The legacy `fontSize` JSON key is migrated to
/// `fontSizeOffset` on first decode and never re-encoded.
struct TerminalSettings: Equatable {
    var defaultShell: String
    /// User-facing terminal font offset. Always within
    /// `AdaptiveFontSizeCalculator.offsetRange` (-10 ... +39); enforced on
    /// construction and on every Codable decode.
    var fontSizeOffset: Int
    var cursorStyle: String
    /// When true, surfaces detached from any window (hidden tabs/worktrees)
    /// and surfaces in fully occluded windows report non-visible to libghostty
    /// so its renderer can throttle them. Kill switch for the P3 occlusion
    /// experiment — turning it off restores the pre-P3 behavior at runtime.
    /// Off by default; opt-in via Settings.
    var suspendHiddenSurfaces: Bool

    init(
        defaultShell: String = "/bin/zsh",
        fontSizeOffset: Int = 0,
        cursorStyle: String = "bar",
        suspendHiddenSurfaces: Bool = false
    ) {
        self.defaultShell = defaultShell
        self.fontSizeOffset = TerminalSettings.clamp(fontSizeOffset)
        self.cursorStyle = cursorStyle
        self.suspendHiddenSurfaces = suspendHiddenSurfaces
    }

    /// Clamps a candidate offset into the valid range. Delegates to the
    /// calculator so the bounds have a single source of truth.
    static func clamp(_ value: Int) -> Int {
        AdaptiveFontSizeCalculator.clampOffset(value)
    }
}

extension TerminalSettings: Codable {
    private enum CodingKeys: String, CodingKey {
        case defaultShell
        case fontSizeOffset
        case cursorStyle
        case fontSize  // legacy, decode-only
        case suspendHiddenSurfaces
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let shell = try container.decodeIfPresent(String.self, forKey: .defaultShell) ?? "/bin/zsh"
        let cursor = try container.decodeIfPresent(String.self, forKey: .cursorStyle) ?? "bar"
        let suspendHiddenSurfaces = try container.decodeIfPresent(Bool.self, forKey: .suspendHiddenSurfaces) ?? false

        let offset: Int
        if let stored = try container.decodeIfPresent(Int.self, forKey: .fontSizeOffset) {
            offset = stored
        } else if let legacy = try container.decodeIfPresent(Int.self, forKey: .fontSize) {
            // The legacy key was an absolute point size at reference PPI. Convert
            // it relative to the *current* base (not a frozen 14) so the rendered
            // size a legacy user picked is preserved after migration.
            offset = legacy - AdaptiveFontSizeCalculator.base
        } else {
            offset = 0
        }
        self.init(defaultShell: shell, fontSizeOffset: offset, cursorStyle: cursor, suspendHiddenSurfaces: suspendHiddenSurfaces)
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(defaultShell, forKey: .defaultShell)
        try container.encode(fontSizeOffset, forKey: .fontSizeOffset)
        try container.encode(cursorStyle, forKey: .cursorStyle)
        try container.encode(suspendHiddenSurfaces, forKey: .suspendHiddenSurfaces)
    }
}

/// Settings controlling application startup behavior.
struct StartupSettings: Codable, Equatable {
    var restoreLastSession: Bool = true
}

/// SSH connection configuration settings.
struct SSHSettings: Codable, Equatable {
    var configPaths: [String] = ["~/.ssh/config"]
}

/// Software update preferences.
struct UpdateSettings: Codable, Equatable {
    var automaticallyChecksForUpdates: Bool = true
    var automaticallyDownloadsUpdates: Bool = false
}


/// Session persistence settings. The daemon keeps terminal processes alive when
/// Treemux quits; panes re-attach on the next launch (research report §6.3–6.7).
struct SessionSettings: Codable, Equatable {
    /// Master switch. Off = pre-daemon behaviour (libghostty owns every PTY).
    var keepSessionsAlive: Bool = true
    /// Keep daemon sessions running when Treemux quits (otherwise kill them).
    var keepRunningOnQuit: Bool = true
    /// Daemon exits after this many idle minutes (no live sessions, no clients).
    var daemonIdleMinutes: Int = 10
    /// Per-session replay log cap (MiB).
    var replayLogMiB: Int = 16
    /// Keep SSH panes alive with a treemux-managed remote tmux session.
    var remotePersistence: RemotePersistenceMode = .ask

    init() {}

    private enum CodingKeys: String, CodingKey {
        case keepSessionsAlive, keepRunningOnQuit, daemonIdleMinutes, replayLogMiB, remotePersistence
    }

    /// Every key is optional on decode so settings files written before the
    /// daemon existed (or by a newer/older build) load with defaults; keys that
    /// no longer exist (`showQuitHint`, `closePaneBehavior`) are ignored.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        keepSessionsAlive = try c.decodeIfPresent(Bool.self, forKey: .keepSessionsAlive) ?? true
        keepRunningOnQuit = try c.decodeIfPresent(Bool.self, forKey: .keepRunningOnQuit) ?? true
        daemonIdleMinutes = try c.decodeIfPresent(Int.self, forKey: .daemonIdleMinutes) ?? 10
        replayLogMiB = try c.decodeIfPresent(Int.self, forKey: .replayLogMiB) ?? 16
        remotePersistence = try c.decodeIfPresent(RemotePersistenceMode.self, forKey: .remotePersistence) ?? .ask
    }
}

/// What happens to the daemon's sessions when the app quits.
///
/// Quitting is a detach, never a question: terminal processes are owned by the
/// session daemon and come back in their panes on the next launch, so nothing
/// is asked and nothing is killed unless a setting or an explicit request says
/// so (Rex's model; the one-time "sessions keep running" alert is gone).
enum QuitSessionsDecision: Equatable {
    /// The daemon is off (master switch): libghostty owns every PTY and they
    /// end with the process, as before the daemon existed.
    case daemonDisabled
    /// Sessions survive the quit; the daemon is asked to exit if nothing is left.
    case leaveRunning
    /// Terminate the attached sessions before the process goes.
    case killAttached
}

enum QuitSessionsPolicy {
    /// `restoreLastSession` off ("blank window") has nothing to re-attach to on
    /// the next launch, so keeping processes alive would only hide them.
    /// `terminateAllRequested` is the explicit "Quit and Terminate All".
    /// `isUpdateRelaunch` is true when Sparkle is restarting Treemux to install
    /// an update: as long as the daemon is enabled and sessions will be restored
    /// on relaunch, keep processes alive even if `keepRunningOnQuit` is off.
    /// When `serverLayoutAuthoritative` is true (P2-2), the session daemon owns
    /// the layout tree independently of the GUI's `restoreLastSession` setting,
    /// so `keepRunningOnQuit` is no longer coupled to `restoreLastSession`.
    static func decide(
        settings: SessionSettings,
        daemonEnabled: Bool,
        restoreLastSession: Bool,
        terminateAllRequested: Bool,
        isUpdateRelaunch: Bool = false,
        serverLayoutAuthoritative: Bool = false
    ) -> QuitSessionsDecision {
        guard daemonEnabled else { return .daemonDisabled }
        guard !terminateAllRequested else { return .killAttached }
        if !serverLayoutAuthoritative && !restoreLastSession { return .killAttached }
        if isUpdateRelaunch { return .leaveRunning }
        guard settings.keepRunningOnQuit else { return .killAttached }
        return .leaveRunning
    }
}
