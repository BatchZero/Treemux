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
        didSet {
            _cachedPalette = ResolvedPalette(theme: activeTheme)
            activeThemeSubject.send(activeTheme)
        }
    }

    /// Pre-resolved SwiftUI / AppKit colors for `activeTheme`, rebuilt only on
    /// theme switches so hot-path view reads pay zero hex parsing overhead.
    @ObservationIgnored private var _cachedPalette: ResolvedPalette

    /// Reads `activeTheme` first so SwiftUI `@Observable` tracking still
    /// registers a dependency on `activeTheme` for every derived color accessor.
    private var palette: ResolvedPalette {
        _ = activeTheme
        return _cachedPalette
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
        let initialTheme = BuiltInThemes.theme(
            for: appearance,
            preset: preset,
            systemAppearance: systemAppearance
        )
        self.activeTheme = initialTheme
        self._cachedPalette = ResolvedPalette(theme: initialTheme)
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
    var windowBackground: Color { palette.windowBackground }
    var sidebarBackground: Color {
        switch sidebarSurfaceStyle {
        case .tinted:
            return palette.sidebarBackgroundTinted
        case .matchCanvas:
            return palette.windowBackground
        }
    }
    var raisedColor: Color { palette.raisedColor }
    var elevatedColor: Color { palette.elevatedColor }
    var paneBackground: Color { palette.paneBackground }
    var terminalBackgroundColor: Color { palette.terminalBackgroundColor }

    /// Whether the resolved skin is the dark one. Used where an overlay has
    /// to flip direction between skins (shadows, filled-button washes).
    var isDarkAppearance: Bool { activeTheme.appearance == .dark }

    // Structure
    var hairlineColor: Color { palette.hairlineColor }
    var borderStrongColor: Color { palette.borderStrongColor }
    var innerHighlightColor: Color { palette.innerHighlightColor }
    var scrimColor: Color { palette.scrimColor }
    var dropTargetColor: Color { palette.dropTargetColor }

    // Overlays
    var controlColor: Color { palette.controlColor }
    var hoverColor: Color { palette.hoverColor }
    var selectedColor: Color { palette.selectedColor }
    var pressedColor: Color { palette.pressedColor }

    // Text
    var textPrimary: Color { palette.textPrimary }
    var textSecondary: Color { palette.textSecondary }
    var textMuted: Color { palette.textMuted }
    var sidebarForeground: Color { palette.textPrimary }

    // Accent
    var accentColor: Color { palette.accentColor }
    var accentSolidColor: Color { palette.accentSolidColor }
    var onAccentColor: Color { palette.onAccentColor }
    var accentContainerColor: Color { palette.accentContainerColor }
    var onAccentContainerColor: Color { palette.onAccentContainerColor }
    var focusRingColor: Color { palette.focusRingColor }

    // Semantic
    var successColor: Color { palette.successColor }
    var successContainerColor: Color { palette.successContainerColor }
    var warningColor: Color { palette.warningColor }
    var warningContainerColor: Color { palette.warningContainerColor }
    var dangerColor: Color { palette.dangerColor }
    var dangerContainerColor: Color { palette.dangerContainerColor }

    // MARK: - Derived palette (file browser / syntax)

    /// A color from the active theme's 16-entry ANSI palette, bounds-safe.
    func ansiColor(_ index: Int) -> Color {
        let p = palette
        guard p.ansiColors.indices.contains(index) else { return p.textPrimary }
        return p.ansiColors[index]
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
        palette.nsWindowBackgroundColor
    }
}

/// Pre-parsed color table for a single resolved `Theme`.
private struct ResolvedPalette {
    let windowBackground: Color
    let sidebarBackgroundTinted: Color
    let raisedColor: Color
    let elevatedColor: Color
    let paneBackground: Color
    let terminalBackgroundColor: Color

    let hairlineColor: Color
    let borderStrongColor: Color
    let innerHighlightColor: Color
    let scrimColor: Color
    let dropTargetColor: Color

    let controlColor: Color
    let hoverColor: Color
    let selectedColor: Color
    let pressedColor: Color

    let textPrimary: Color
    let textSecondary: Color
    let textMuted: Color

    let accentColor: Color
    let accentSolidColor: Color
    let onAccentColor: Color
    let accentContainerColor: Color
    let onAccentContainerColor: Color
    let focusRingColor: Color

    let successColor: Color
    let successContainerColor: Color
    let warningColor: Color
    let warningContainerColor: Color
    let dangerColor: Color
    let dangerContainerColor: Color

    let ansiColors: [Color]
    let nsWindowBackgroundColor: NSColor

    init(theme: Theme) {
        let ui = theme.ui
        let windowBg = Color(hex: ui.window)
        self.windowBackground = windowBg
        self.sidebarBackgroundTinted = Color(hex: ui.sidebar)
        self.raisedColor = Color(hex: ui.raised)
        self.elevatedColor = Color(hex: ui.elevated)
        self.paneBackground = Color(hex: ui.pane)
        self.terminalBackgroundColor = Color(hex: theme.terminal.background)

        self.hairlineColor = Color(hex: ui.hairline)
        self.borderStrongColor = Color(hex: ui.borderStrong)
        self.innerHighlightColor = Color(hex: ui.innerHighlight)
        self.scrimColor = Color(hex: ui.scrim)
        self.dropTargetColor = Color(hex: ui.dropTarget)

        self.controlColor = Color(hex: ui.control)
        self.hoverColor = Color(hex: ui.hover)
        self.selectedColor = Color(hex: ui.selected)
        self.pressedColor = Color(hex: ui.pressed)

        self.textPrimary = Color(hex: ui.textPrimary)
        self.textSecondary = Color(hex: ui.textSecondary)
        self.textMuted = Color(hex: ui.textMuted)

        self.accentColor = Color(hex: ui.accent)
        self.accentSolidColor = Color(hex: ui.accentSolid)
        self.onAccentColor = Color(hex: ui.onAccent)
        self.accentContainerColor = Color(hex: ui.accentContainer)
        self.onAccentContainerColor = Color(hex: ui.onAccentContainer)
        self.focusRingColor = Color(hex: ui.focusRing)

        self.successColor = Color(hex: ui.success)
        self.successContainerColor = Color(hex: ui.successContainer)
        self.warningColor = Color(hex: ui.warning)
        self.warningContainerColor = Color(hex: ui.warningContainer)
        self.dangerColor = Color(hex: ui.danger)
        self.dangerContainerColor = Color(hex: ui.dangerContainer)

        self.ansiColors = theme.terminal.ansi.map { Color(hex: $0) }
        self.nsWindowBackgroundColor = NSColor(windowBg)
    }
}

/// Weak reference box used to keep track of the per-window managers without
/// extending their lifetime.
private final class WeakBox<T: AnyObject> {
    weak var value: T?
    init(_ value: T) { self.value = value }
}
