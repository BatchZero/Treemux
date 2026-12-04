//
//  ThemeManager.swift
//  Treemux
//

import AppKit
import Combine
import Foundation
import Observation
import SwiftUI

/// Tint role for monochrome (template) file-tree icons. Resolved to a theme
/// color by `ThemeManager.fileIconTint(_:)`. Colorful asset icons carry no role.
enum FileIconTintRole: Equatable {
    case folder
    case muted
}

/// Publishes the active built-in appearance (`BuiltInThemes.light` / `.dark`)
/// to SwiftUI, AppKit and Ghostty, and keeps every window in sync.
///
/// There is one instance per window (`WindowContext`). `setAppearance(_:)`
/// updates all live instances before posting a single `.themeDidChange`, so
/// observers that are not SwiftUI views (the sidebar outline, the Ghostty
/// runtime) reload exactly once per change. `.system` follows macOS through a
/// KVO observation on `NSApplication.effectiveAppearance`.
@MainActor
@Observable
final class ThemeManager {

    /// The user-facing mode (light / dark / system) this window renders with.
    private(set) var appearance: AppearanceMode
    /// The selected curated palette preset.
    private(set) var preset: ThemePreset
    /// Sidebar surface style (`tinted` vs `matchCanvas`).
    private(set) var sidebarSurfaceStyle: SidebarSurfaceStyle
    /// Whether unfocused split panes softly dim.
    private(set) var dimInactivePanes: Bool

    /// The resolved theme for `appearance` + `preset`. Only changes when the colors change.
    private(set) var activeTheme: Theme {
        didSet { activeThemeSubject.send(activeTheme) }
    }

    /// Shared values across every window so newly opened detached windows inherit
    /// live previews immediately.
    private(set) static var currentAppearance: AppearanceMode?
    private(set) static var currentPreset: ThemePreset?
    private(set) static var currentSidebarSurfaceStyle: SidebarSurfaceStyle?
    private(set) static var currentDimInactivePanes: Bool?

    @ObservationIgnored private let activeThemeSubject = PassthroughSubject<Theme, Never>()
    /// Bridge for non-SwiftUI observers (WindowContext window chrome).
    /// Fires on every post-init activeTheme assignment; never replays.
    var activeThemePublisher: AnyPublisher<Theme, Never> { activeThemeSubject.eraseToAnyPublisher() }

    @ObservationIgnored private static var liveInstances: [WeakBox<ThemeManager>] = []
    @ObservationIgnored private static var systemObservation: NSKeyValueObservation?

    /// - Parameters:
    ///   - appearance: the mode to render with.
    ///   - systemAppearance: the system appearance used to resolve `.system`;
    ///     injectable for tests. Defaults to the application's effective appearance.
    init(
        appearance: AppearanceMode,
        preset: ThemePreset = .studio,
        sidebarSurfaceStyle: SidebarSurfaceStyle = .tinted,
        dimInactivePanes: Bool = true,
        systemAppearance: NSAppearance? = NSApp?.effectiveAppearance
    ) {
        self.appearance = appearance
        self.preset = preset
        self.sidebarSurfaceStyle = sidebarSurfaceStyle
        self.dimInactivePanes = dimInactivePanes
        self.activeTheme = BuiltInThemes.theme(
            for: appearance,
            preset: preset,
            systemAppearance: systemAppearance
        )
        Self.currentAppearance = appearance
        Self.currentPreset = preset
        Self.currentSidebarSurfaceStyle = sidebarSurfaceStyle
        Self.currentDimInactivePanes = dimInactivePanes
        Self.liveInstances.removeAll { $0.value == nil }
        Self.liveInstances.append(WeakBox(self))
        if appearance == .system { Self.installSystemObservation() }
    }

    // MARK: - Switching

    /// Switches every window to `mode`, posts one `.themeDidChange`, then
    /// aligns `NSApp.appearance` so menus, sheets and child windows match.
    /// Re-selecting the current mode is a no-op (windows are always in sync).
    func setAppearance(_ mode: AppearanceMode) {
        guard mode != appearance else { return }
        let system = NSApp?.effectiveAppearance
        Self.currentAppearance = mode
        for instance in Self.liveInstances where instance.value != nil {
            instance.value?.apply(mode, preset: preset, system: system)
        }
        NotificationCenter.default.post(name: .themeDidChange, object: activeTheme)
        NSApp?.appearance = Self.nsAppAppearance(for: mode)
    }

    /// Switches every window to a curated theme preset and notifies Ghostty + AppKit observers.
    func setThemePreset(_ newPreset: ThemePreset) {
        guard newPreset != preset else { return }
        let system = NSApp?.effectiveAppearance
        Self.currentPreset = newPreset
        for instance in Self.liveInstances where instance.value != nil {
            instance.value?.apply(appearance, preset: newPreset, system: system)
        }
        NotificationCenter.default.post(name: .themeDidChange, object: activeTheme)
    }

    /// Switches the sidebar surface treatment across all windows.
    func setSidebarSurfaceStyle(_ style: SidebarSurfaceStyle) {
        guard style != sidebarSurfaceStyle else { return }
        Self.currentSidebarSurfaceStyle = style
        for instance in Self.liveInstances where instance.value != nil {
            instance.value?.sidebarSurfaceStyle = style
        }
        NotificationCenter.default.post(name: .themeDidChange, object: activeTheme)
    }

    /// Toggles unfocused split-pane soft dimming across all windows.
    func setDimInactivePanes(_ enabled: Bool) {
        guard enabled != dimInactivePanes else { return }
        Self.currentDimInactivePanes = enabled
        for instance in Self.liveInstances where instance.value != nil {
            instance.value?.dimInactivePanes = enabled
        }
    }

    private func apply(_ mode: AppearanceMode, preset newPreset: ThemePreset, system: NSAppearance?) {
        let resolved = BuiltInThemes.theme(for: mode, preset: newPreset, systemAppearance: system)
        appearance = mode
        preset = newPreset
        if activeTheme != resolved {
            activeTheme = resolved
        } else {
            activeThemeSubject.send(activeTheme)
        }
        if mode == .system { Self.installSystemObservation() }
    }

    private static func nsAppAppearance(for mode: AppearanceMode) -> NSAppearance? {
        switch mode {
        case .light: return NSAppearance(named: .aqua)
        case .dark: return NSAppearance(named: .darkAqua)
        case .system: return nil
        }
    }

    // MARK: - System appearance tracking

    private static func installSystemObservation() {
        guard systemObservation == nil, let app = NSApp else { return }
        systemObservation = app.observe(\.effectiveAppearance, options: [.new]) { _, _ in
            MainActor.assumeIsolated { systemAppearanceDidChange() }
        }
    }

    /// Re-resolves every window that follows the system. Fires at most once
    /// per actual light/dark flip (KVO also fires on forced-mode changes and
    /// app activation, which are filtered out by the resolved-theme compare).
    private static func systemAppearanceDidChange() {
        let system = NSApp?.effectiveAppearance
        let followers = liveInstances.compactMap(\.value).filter { $0.appearance == .system }
        guard !followers.isEmpty else { return }
        let before = Set(followers.map(\.activeTheme.id))
        for instance in followers {
            instance.apply(.system, preset: instance.preset, system: system)
        }
        let after = Set(followers.map(\.activeTheme.id))
        if before != after {
            NotificationCenter.default.post(name: .themeDidChange, object: followers.first?.activeTheme)
        }
    }

    // MARK: - Test support

    #if DEBUG
    /// Drops the shared state so tests can start from a known mode.
    static func _resetForTesting() {
        currentAppearance = nil
        currentPreset = nil
        currentSidebarSurfaceStyle = nil
        currentDimInactivePanes = nil
        liveInstances.removeAll()
        systemObservation = nil
    }
    #endif

    // MARK: - Resolved SwiftUI Colors

    // Surfaces
    var windowBackground: Color { Color(hex: activeTheme.ui.window) }
    var sidebarBackground: Color {
        switch sidebarSurfaceStyle {
        case .tinted:
            return Color(hex: activeTheme.ui.sidebar)
        case .matchCanvas:
            return Color(hex: activeTheme.ui.window)
        }
    }
    var raisedColor: Color { Color(hex: activeTheme.ui.raised) }
    var elevatedColor: Color { Color(hex: activeTheme.ui.elevated) }
    var paneBackground: Color { Color(hex: activeTheme.ui.pane) }
    var terminalBackgroundColor: Color { Color(hex: activeTheme.terminal.background) }

    /// Whether the resolved skin is the dark one. Used where an overlay has
    /// to flip direction between skins (shadows, filled-button washes).
    var isDarkAppearance: Bool { activeTheme.appearance == .dark }

    // Structure
    var hairlineColor: Color { Color(hex: activeTheme.ui.hairline) }
    var borderStrongColor: Color { Color(hex: activeTheme.ui.borderStrong) }
    var innerHighlightColor: Color { Color(hex: activeTheme.ui.innerHighlight) }
    var scrimColor: Color { Color(hex: activeTheme.ui.scrim) }
    var dropTargetColor: Color { Color(hex: activeTheme.ui.dropTarget) }

    // Overlays
    var controlColor: Color { Color(hex: activeTheme.ui.control) }
    var hoverColor: Color { Color(hex: activeTheme.ui.hover) }
    var selectedColor: Color { Color(hex: activeTheme.ui.selected) }
    var pressedColor: Color { Color(hex: activeTheme.ui.pressed) }

    // Text
    var textPrimary: Color { Color(hex: activeTheme.ui.textPrimary) }
    var textSecondary: Color { Color(hex: activeTheme.ui.textSecondary) }
    var textMuted: Color { Color(hex: activeTheme.ui.textMuted) }
    var sidebarForeground: Color { textPrimary }

    // Accent
    var accentColor: Color { Color(hex: activeTheme.ui.accent) }
    var accentSolidColor: Color { Color(hex: activeTheme.ui.accentSolid) }
    var onAccentColor: Color { Color(hex: activeTheme.ui.onAccent) }
    var accentContainerColor: Color { Color(hex: activeTheme.ui.accentContainer) }
    var onAccentContainerColor: Color { Color(hex: activeTheme.ui.onAccentContainer) }
    var focusRingColor: Color { Color(hex: activeTheme.ui.focusRing) }

    // Semantic
    var successColor: Color { Color(hex: activeTheme.ui.success) }
    var successContainerColor: Color { Color(hex: activeTheme.ui.successContainer) }
    var warningColor: Color { Color(hex: activeTheme.ui.warning) }
    var warningContainerColor: Color { Color(hex: activeTheme.ui.warningContainer) }
    var dangerColor: Color { Color(hex: activeTheme.ui.danger) }
    var dangerContainerColor: Color { Color(hex: activeTheme.ui.dangerContainer) }

    // MARK: - Derived palette (file browser / syntax)

    /// A color from the active theme's 16-entry ANSI palette, bounds-safe.
    func ansiColor(_ index: Int) -> Color {
        let ansi = activeTheme.terminal.ansi
        guard ansi.indices.contains(index) else { return textPrimary }
        return Color(hex: ansi[index])
    }

    /// Resolves a file-tree icon tint role to a theme color.
    func fileIconTint(_ role: FileIconTintRole) -> Color {
        switch role {
        case .folder: return accentColor
        case .muted: return textSecondary
        }
    }

    // MARK: - Window appearance

    /// Per-window `NSAppearance`. Forced modes pin the window; `.system`
    /// returns nil so the window follows macOS.
    var windowAppearance: NSAppearance? {
        Self.nsAppAppearance(for: appearance)
    }

    var nsWindowBackgroundColor: NSColor {
        NSColor(Color(hex: activeTheme.ui.window))
    }
}

/// Weak reference box used to keep track of the per-window managers without
/// extending their lifetime.
private final class WeakBox<T: AnyObject> {
    weak var value: T?
    init(_ value: T) { self.value = value }
}
