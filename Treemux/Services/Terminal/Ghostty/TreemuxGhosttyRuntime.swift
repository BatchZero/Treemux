//
//  TreemuxGhosttyRuntime.swift
//  Treemux
//

@preconcurrency import AppKit
import Foundation
import GhosttyKit
import os
import SwiftUI

/// Singleton runtime that manages ghostty_config_t and ghostty_app_t.
@MainActor
final class TreemuxGhosttyRuntime: NSObject {
    static let shared = TreemuxGhosttyRuntime()

    var config: ghostty_config_t!
    var app: ghostty_app_t!

    /// Kill switch for the P3 occlusion experiment. When true, surfaces detached
    /// from any window (hidden tabs/worktrees) or in fully occluded windows report
    /// non-visible to libghostty so its renderer can throttle them. Updated live from
    /// `.treemuxTerminalSettingsDidChange`; read by `TreemuxGhosttySurfaceView.updateSurfaceOcclusion()`.
    /// Default `false` here is overwritten by the init-time settings load below.
    private(set) var suspendHiddenSurfaces: Bool = false

    /// In-memory copy of the active terminal settings, kept in sync via
    /// `.treemuxTerminalSettingsDidChange` so new panes and theme switches
    /// never perform synchronous `settings.json` disk reads on `@MainActor`.
    private(set) var terminalSettings: TerminalSettings

    /// Coalesces burst IO-thread wakeup callbacks into a single queued main-thread `tick()`.
    private nonisolated let wakeupPending = OSAllocatedUnfairLock(initialState: false)

    /// The appearance whose terminal colors are currently loaded into the
    /// ghostty config. Updated on `.themeDidChange`; the id compare there
    /// keeps N windows from rewriting the config N times per change.
    private(set) var activeTheme: Theme

    private override init() {
        // Resolve the startup appearance before super.init: the theme must be
        // set for every stored property by the time NSObject is initialized.
        // The appearance comes from the settings file unless a window already
        // picked a (possibly unsaved) mode, in which case that mode wins so new
        // surfaces match the UI.
        let loadedSettings = AppSettingsPersistence().load()
        self.terminalSettings = loadedSettings.terminal
        let startupAppearance = ThemeManager.currentAppearance ?? loadedSettings.appearance
        let startupPreset = ThemeManager.currentPreset ?? loadedSettings.themePreset
        self.activeTheme = BuiltInThemes.theme(
            for: startupAppearance,
            preset: startupPreset,
            systemAppearance: NSApp?.effectiveAppearance)

        super.init()
        TreemuxGhosttyBootstrap.initialize()

        guard let configuration = ghostty_config_new() else {
            fatalError("Unable to allocate libghostty config")
        }
        ghostty_config_load_default_files(configuration)

        // Override with Treemux terminal settings.
        suspendHiddenSurfaces = loadedSettings.terminal.suspendHiddenSurfaces
        if let tempURL = writeTemporaryGhosttyConfig(for: loadedSettings.terminal) {
            ghostty_config_load_file(configuration, tempURL.path)
            try? FileManager.default.removeItem(at: tempURL)
        }

        ghostty_config_finalize(configuration)
        config = configuration

        var runtimeConfiguration = ghostty_runtime_config_s(
            userdata: Unmanaged.passUnretained(self).toOpaque(),
            supports_selection_clipboard: true,
            wakeup_cb: treemuxGhosttyWakeupCallback,
            action_cb: treemuxGhosttyActionCallback,
            read_clipboard_cb: treemuxGhosttyReadClipboardCallback,
            confirm_read_clipboard_cb: treemuxGhosttyConfirmReadClipboardCallback,
            write_clipboard_cb: treemuxGhosttyWriteClipboardCallback,
            close_surface_cb: treemuxGhosttyCloseSurfaceCallback
        )

        guard let app = ghostty_app_new(&runtimeConfiguration, configuration) else {
            fatalError("Unable to initialize libghostty runtime")
        }
        self.app = app
        ghostty_app_set_focus(app, NSApp.isActive)
        installObservers()
    }

    /// Writes Treemux terminal settings as a temporary Ghostty config file.
    /// Caller must delete the returned URL after use.
    ///
    /// Note: `font-size` is intentionally omitted. Each surface picks its own
    /// `font_size` at creation and on every screen change, derived from the
    /// active display's PPI via `AdaptiveFontSizeCalculator`. Pushing a single
    /// global `font-size` would fight with the per-surface override.
    /// Resolves the active theme's terminal colors.
    private func writeTemporaryGhosttyConfig(for terminal: TerminalSettings) -> URL? {
        let lines = GhosttyTerminalConfig.lines(
            for: activeTheme.terminal, cursorStyle: terminal.cursorStyle,
            appearance: activeTheme.appearance) + GhosttyTerminalConfig.keybindLines()
        let content = lines.joined(separator: "\n") + "\n"
        let url = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("treemux-ghostty-\(UUID().uuidString).conf")
        do {
            try content.write(to: url, atomically: true, encoding: .utf8)
            return url
        } catch {
            return nil
        }
    }

    func tick() {
        ghostty_app_tick(app)
    }

    /// Background of the loaded terminal palette. Used to seed a new surface's
    /// layer so the pane surface never flashes a different tone before ghostty
    /// reports its first color change.
    var currentTerminalBackground: NSColor {
        NSColor(Color(hex: activeTheme.terminal.background))
    }

    // MARK: - Notification observers

    private func installObservers() {
        let center = NotificationCenter.default
        center.addObserver(
            self,
            selector: #selector(keyboardSelectionDidChange(_:)),
            name: NSTextInputContext.keyboardSelectionDidChangeNotification,
            object: nil
        )
        center.addObserver(
            self,
            selector: #selector(applicationDidBecomeActive(_:)),
            name: NSApplication.didBecomeActiveNotification,
            object: nil
        )
        center.addObserver(
            self,
            selector: #selector(applicationDidResignActive(_:)),
            name: NSApplication.didResignActiveNotification,
            object: nil
        )
        center.addObserver(
            self,
            selector: #selector(terminalSettingsDidChange(_:)),
            name: .treemuxTerminalSettingsDidChange,
            object: nil
        )
        center.addObserver(
            self,
            selector: #selector(themeDidChange(_:)),
            name: .themeDidChange,
            object: nil
        )
    }

    @objc private func keyboardSelectionDidChange(_ notification: Notification) {
        ghostty_app_keyboard_changed(app)
    }

    @objc private func applicationDidBecomeActive(_ notification: Notification) {
        ghostty_app_set_focus(app, true)
    }

    @objc private func applicationDidResignActive(_ notification: Notification) {
        ghostty_app_set_focus(app, false)
    }

    @objc private func terminalSettingsDidChange(_ notification: Notification) {
        guard let terminal = notification.object as? TerminalSettings else { return }
        let cursorStyleChanged = terminal.cursorStyle != terminalSettings.cursorStyle
        terminalSettings = terminal
        suspendHiddenSurfaces = terminal.suspendHiddenSurfaces
        // Temporary Ghostty config only encodes cursorStyle and theme colors;
        // font zoom and occlusion toggles do not require rewriting/reloading it.
        if cursorStyleChanged {
            reloadGhosttyConfig(with: terminal)
        }
    }

    @objc private func themeDidChange(_ notification: Notification) {
        // Every window's ThemeManager posts once; only the first one for a new
        // appearance needs to rewrite the config.
        guard let theme = notification.object as? Theme, theme.id != activeTheme.id else { return }
        activeTheme = theme
        reloadGhosttyConfig(with: terminalSettings)
    }

    private func reloadGhosttyConfig(with terminal: TerminalSettings) {
        guard let newConfig = ghostty_config_new() else { return }
        ghostty_config_load_default_files(newConfig)

        if let tempURL = writeTemporaryGhosttyConfig(for: terminal) {
            ghostty_config_load_file(newConfig, tempURL.path)
            try? FileManager.default.removeItem(at: tempURL)
        }

        ghostty_config_finalize(newConfig)
        ghostty_app_update_config(app, newConfig)
        if let oldConfig = config {
            ghostty_config_free(oldConfig)
        }
        config = newConfig
    }

    // MARK: - Callback implementations

    nonisolated fileprivate static func wakeup(_ userdata: UnsafeMutableRawPointer?) {
        guard let userdata else { return }
        let runtime = Unmanaged<TreemuxGhosttyRuntime>.fromOpaque(userdata).takeUnretainedValue()
        let shouldSchedule = runtime.wakeupPending.withLock { pending -> Bool in
            if pending { return false }
            pending = true
            return true
        }
        guard shouldSchedule else { return }
        DispatchQueue.main.async {
            runtime.wakeupPending.withLock { $0 = false }
            MainActor.assumeIsolated {
                runtime.tick()
            }
        }
    }

    nonisolated fileprivate static func handleAction(
        _ app: ghostty_app_t?,
        target: ghostty_target_s,
        action: ghostty_action_s
    ) -> Bool {
        let appAddress = pointerAddress(app)
        return onMainSync {
            switch target.tag {
            case GHOSTTY_TARGET_SURFACE:
                guard let surface = target.target.surface else {
                    return false
                }
                let userdataAddress = pointerAddress(ghostty_surface_userdata(surface))
                guard let controller = TreemuxGhosttyControllerRegistry.shared.controller(for: userdataAddress) else {
                    return false
                }
                return controller.handleGhosttyAction(action, on: surface)

            case GHOSTTY_TARGET_APP:
                return handleAppAction(pointer(from: appAddress), action: action)

            default:
                return false
            }
        }
    }

    private static func handleAppAction(_ app: ghostty_app_t?, action: ghostty_action_s) -> Bool {
        switch action.tag {
        case GHOSTTY_ACTION_OPEN_URL:
            guard let urlCString = action.action.open_url.url else { return false }
            let value = String(cString: urlCString)
            let url: URL
            if let candidate = URL(string: value), candidate.scheme != nil {
                url = candidate
            } else {
                url = URL(fileURLWithPath: NSString(string: value).expandingTildeInPath)
            }
            NSWorkspace.shared.open(url)
            return true

        case GHOSTTY_ACTION_RING_BELL:
            NSSound.beep()
            return true

        case GHOSTTY_ACTION_OPEN_CONFIG:
            if let app {
                ghostty_app_open_config(app)
                return true
            }
            return false

        default:
            return false
        }
    }

    /// Ghostty 1.4 clipboard read entry point. libghostty asks for specific MIME
    /// representations (Kitty clipboard protocol) and optionally a listing of
    /// the available types. Only a `.started` result keeps the request state
    /// alive on the libghostty side, so every other result must NOT complete.
    nonisolated fileprivate static func readClipboard(
        _ userdata: UnsafeMutableRawPointer?,
        location: ghostty_clipboard_e,
        state: UnsafeMutableRawPointer?,
        mimes: UnsafePointer<UnsafePointer<CChar>?>?,
        mimesLen: Int,
        list: Bool
    ) -> ghostty_clipboard_read_result_e {
        let controllerAddress = pointerAddress(userdata)
        let stateAddress = pointerAddress(state)
        return onMainSync {
            guard let controller = controller(fromAddress: controllerAddress),
                  let surface = controller.currentSurface,
                  let pasteboard = treemuxGhosttyPasteboard(for: location) else {
                return GHOSTTY_CLIPBOARD_READ_UNSUPPORTED
            }

            // Gather the representation for each requested MIME type that the
            // pasteboard can serve. Only requested representations are read so
            // unrelated (potentially large) clipboard contents are never loaded.
            var contents: [TreemuxGhosttyClipboardPayload] = []
            var seen = Set<String>()
            if let mimes {
                for index in 0..<mimesLen {
                    guard let pointer = mimes[index] else { continue }
                    let mime = String(cString: pointer)
                    guard !seen.contains(mime) else { continue }
                    seen.insert(mime)
                    guard let data = pasteboard.treemuxGhosttyData(forMime: mime) else { continue }
                    contents.append(TreemuxGhosttyClipboardPayload(mimeType: mime, data: data))
                }
            }

            // The listing of available types is only gathered when requested.
            let available = list ? pasteboard.treemuxGhosttyAvailableMimes() : []

            // Nothing to serve and no listing requested: nothing to complete with.
            if contents.isEmpty && !list {
                return GHOSTTY_CLIPBOARD_READ_UNAVAILABLE
            }

            treemuxGhosttyCompleteClipboardRequest(
                surface,
                contents: contents,
                available: available,
                state: pointer(from: stateAddress)
            )
            return GHOSTTY_CLIPBOARD_READ_STARTED
        }
    }

    /// Called by libghostty when a read attempted by `readClipboard` requires
    /// user confirmation (paste protection, OSC 52 / Kitty permission). The
    /// payload holds exactly what the user is about to disclose; it must be
    /// copied because the confirmation is asynchronous.
    nonisolated fileprivate static func confirmReadClipboard(
        _ userdata: UnsafeMutableRawPointer?,
        confirm: UnsafePointer<ghostty_clipboard_confirm_s>?,
        state: UnsafeMutableRawPointer?,
        request: ghostty_clipboard_request_e
    ) {
        let controllerAddress = pointerAddress(userdata)
        let stateAddress = pointerAddress(state)

        // Without a payload there is nothing to approve: deny so the pending
        // request is resolved instead of leaking its state in libghostty.
        guard let confirm else {
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let controller = controller(fromAddress: controllerAddress),
                          let surface = controller.currentSurface else { return }
                    ghostty_surface_deny_clipboard_request(surface, pointer(from: stateAddress))
                }
            }
            return
        }

        let payload = confirm.pointee
        let contents = TreemuxGhosttyClipboardPayload.copy(payload.contents, count: payload.contents_len)
        var available: [String] = []
        if let pointers = payload.available {
            for index in 0..<payload.available_len {
                guard let pointer = pointers[index] else { continue }
                available.append(String(cString: pointer))
            }
        }

        DispatchQueue.main.async {
            MainActor.assumeIsolated {
                guard let controller = controller(fromAddress: controllerAddress) else { return }
                controller.confirmClipboardRead(
                    contents: contents,
                    available: available,
                    state: pointer(from: stateAddress),
                    request: request
                )
            }
        }
    }

    nonisolated fileprivate static func writeClipboard(
        _ userdata: UnsafeMutableRawPointer?,
        location: ghostty_clipboard_e,
        content: UnsafePointer<ghostty_clipboard_content_s>?,
        count: Int,
        confirm: Bool
    ) {
        guard let content, count > 0 else { return }

        // Since Ghostty 1.4 `data` is length-delimited, not NUL-terminated.
        let items = TreemuxGhosttyClipboardPayload.copy(content, count: count)
        guard !items.isEmpty else { return }

        if confirm {
            let controllerAddress = pointerAddress(userdata)
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let controller = controller(fromAddress: controllerAddress) else { return }
                    controller.confirmClipboardWrite(items: items, location: location)
                }
            }
            return
        }

        onMainSync {
            guard let pasteboard = treemuxGhosttyPasteboard(for: location) else { return }
            writeClipboard(items, to: pasteboard)
        }
    }

    private static func writeClipboard(_ items: [TreemuxGhosttyClipboardPayload], to pasteboard: NSPasteboard) {
        treemuxGhosttyWriteClipboard(items, to: pasteboard)
    }

    nonisolated fileprivate static func closeSurface(_ userdata: UnsafeMutableRawPointer?, processAlive: Bool) {
        let controllerAddress = pointerAddress(userdata)
        DispatchQueue.main.async {
            MainActor.assumeIsolated {
                guard let controller = controller(fromAddress: controllerAddress) else { return }
                controller.handleSurfaceClose(processAlive: processAlive)
            }
        }
    }

    // MARK: - Controller lookup helpers

    private static func controller(from userdata: UnsafeMutableRawPointer?) -> TreemuxGhosttyController? {
        TreemuxGhosttyControllerRegistry.shared.controller(for: pointerAddress(userdata))
    }

    private static func controller(fromAddress address: UInt?) -> TreemuxGhosttyController? {
        controller(from: pointer(from: address))
    }

    // MARK: - Pointer address utilities

    nonisolated private static func pointerAddress<T>(_ pointer: UnsafeMutablePointer<T>?) -> UInt? {
        pointer.map { UInt(bitPattern: $0) }
    }

    nonisolated private static func pointerAddress<T>(_ pointer: UnsafePointer<T>?) -> UInt? {
        pointer.map { UInt(bitPattern: $0) }
    }

    nonisolated private static func pointerAddress(_ pointer: UnsafeMutableRawPointer?) -> UInt? {
        pointer.map { UInt(bitPattern: $0) }
    }

    nonisolated private static func pointer<T>(from address: UInt?) -> UnsafeMutablePointer<T>? {
        guard let address else { return nil }
        return UnsafeMutablePointer<T>(bitPattern: address)
    }

    nonisolated private static func pointer(from address: UInt?) -> UnsafeMutableRawPointer? {
        guard let address else { return nil }
        return UnsafeMutableRawPointer(bitPattern: address)
    }

    // MARK: - Main thread synchronization

    nonisolated private static func onMainSync<T: Sendable>(_ body: @MainActor () -> T) -> T {
        if Thread.isMainThread {
            return MainActor.assumeIsolated {
                body()
            }
        }
        return DispatchQueue.main.sync {
            MainActor.assumeIsolated {
                body()
            }
        }
    }
}

// MARK: - C callback trampolines

nonisolated private func treemuxGhosttyWakeupCallback(_ userdata: UnsafeMutableRawPointer?) {
    TreemuxGhosttyRuntime.wakeup(userdata)
}

nonisolated private func treemuxGhosttyActionCallback(
    _ app: ghostty_app_t?,
    _ target: ghostty_target_s,
    _ action: ghostty_action_s
) -> Bool {
    TreemuxGhosttyRuntime.handleAction(app, target: target, action: action)
}

nonisolated private func treemuxGhosttyReadClipboardCallback(
    _ userdata: UnsafeMutableRawPointer?,
    _ location: ghostty_clipboard_e,
    _ state: UnsafeMutableRawPointer?,
    _ mimes: UnsafePointer<UnsafePointer<CChar>?>?,
    _ mimesLen: Int,
    _ list: Bool
) -> ghostty_clipboard_read_result_e {
    TreemuxGhosttyRuntime.readClipboard(
        userdata, location: location, state: state, mimes: mimes, mimesLen: mimesLen, list: list)
}

nonisolated private func treemuxGhosttyConfirmReadClipboardCallback(
    _ userdata: UnsafeMutableRawPointer?,
    _ confirm: UnsafePointer<ghostty_clipboard_confirm_s>?,
    _ state: UnsafeMutableRawPointer?,
    _ request: ghostty_clipboard_request_e
) {
    TreemuxGhosttyRuntime.confirmReadClipboard(userdata, confirm: confirm, state: state, request: request)
}

nonisolated private func treemuxGhosttyWriteClipboardCallback(
    _ userdata: UnsafeMutableRawPointer?,
    _ location: ghostty_clipboard_e,
    _ content: UnsafePointer<ghostty_clipboard_content_s>?,
    _ count: Int,
    _ confirm: Bool
) {
    TreemuxGhosttyRuntime.writeClipboard(userdata, location: location, content: content, count: count, confirm: confirm)
}

nonisolated private func treemuxGhosttyCloseSurfaceCallback(_ userdata: UnsafeMutableRawPointer?, processAlive: Bool) {
    TreemuxGhosttyRuntime.closeSurface(userdata, processAlive: processAlive)
}
