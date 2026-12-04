//
//  UserNotificationService.swift
//  Treemux
//

import AppKit
import Foundation
import Observation
import OSLog
import UserNotifications

/// Thin wrapper over `UNUserNotificationCenter`, AppKit alert sounds, and the
/// Dock tile badge.
///
/// All decision-making (which state merits a notification, per-pane rate
/// limiting, visibility suppression) lives in `AgentActivityCoordinator`;
/// this type only talks to the system frameworks and routes taps back out.
@MainActor
@Observable
final class UserNotificationService: NSObject, UNUserNotificationCenterDelegate {
    static let shared = UserNotificationService()

    @ObservationIgnored private static let log = Logger(subsystem: "com.batchzero.treemux", category: "notifications")

    struct Payload: Equatable {
        var title: String
        var body: String?
        /// Groups notifications belonging to the same workspace in Notification Center.
        var threadIdentifier: String
        var userInfo: [String: String]
        var sound: Bool
    }

    /// Called on the main actor when the user activates a notification.
    /// Receives the `userInfo` dictionary of the tapped notification.
    @ObservationIgnored var onActivate: (([AnyHashable: Any]) -> Void)?

    private(set) var authorizationStatus: UNAuthorizationStatus = .notDetermined
    @ObservationIgnored private var activationObserver: NSObjectProtocol?

    private override init() {
        super.init()
        UNUserNotificationCenter.current().delegate = self
        refreshAuthorizationStatus()
        // Badge lifetime is tied to unviewed attention, not to app state, so
        // activation only refreshes the status for the settings UI.
        activationObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didBecomeActiveNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.refreshAuthorizationStatus() }
        }
    }

    deinit {
        if let activationObserver {
            NotificationCenter.default.removeObserver(activationObserver)
        }
    }

    // MARK: - Authorization

    func refreshAuthorizationStatus() {
        UNUserNotificationCenter.current().getNotificationSettings { [weak self] settings in
            let status = settings.authorizationStatus
            Task { @MainActor [weak self] in
                guard let self, self.authorizationStatus != status else { return }
                self.authorizationStatus = status
            }
        }
    }

    /// Requests authorization when not yet determined. No-op once the user has
    /// already granted or denied permission.
    func requestAuthorizationIfNeeded() async {
        let center = UNUserNotificationCenter.current()
        let settings = await center.notificationSettings()
        guard settings.authorizationStatus == .notDetermined else {
            authorizationStatus = settings.authorizationStatus
            return
        }
        do {
            _ = try await center.requestAuthorization(options: [.alert, .badge, .sound])
        } catch {
            Self.log.error("requestAuthorization failed: \(error.localizedDescription)")
        }
        refreshAuthorizationStatus()
    }

    /// Opens macOS System Settings directly to the Notifications pane so the
    /// user can re-enable alerts if previously denied.
    func openSystemNotificationSettings() {
        guard let url = URL(string: "x-apple.systempreferences:com.apple.Notifications-Settings.extension") else {
            return
        }
        NSWorkspace.shared.open(url)
    }

    // MARK: - Independent alert sounds

    /// Resolves the configured macOS system sound name, falling back to `Pop`
    /// when unset or unrecognized.
    static func resolvedSoundName(_ configuredName: String?) -> NSSound.Name {
        if let configuredName,
           let preset = NotificationSoundPreset(rawValue: configuredName) {
            return NSSound.Name(preset.rawValue)
        }
        return NSSound.Name(NotificationSoundPreset.defaultSound.rawValue)
    }

    /// Plays an independent AppKit alert sound so audio cues stay reliable even
    /// when macOS suppresses notification sounds (Focus mode, ad-hoc Debug
    /// builds, or active-pane audio). Skipped during unit tests.
    func playSound(named configuredName: String?) {
        guard !DaemonLauncher.isRunningUnderTests else { return }
        let name = Self.resolvedSoundName(configuredName)
        if let template = NSSound(named: name) {
            if let copy = template.copy() as? NSSound {
                copy.play()
                return
            }
            template.stop()
            template.play()
            return
        }
        NSSound.beep()
    }

    // MARK: - Posting

    func post(identifier: String, payload: Payload) {
        let content = UNMutableNotificationContent()
        content.title = payload.title
        if let body = payload.body, !body.isEmpty {
            content.body = body
        }
        content.threadIdentifier = payload.threadIdentifier
        content.userInfo = payload.userInfo
        if payload.sound {
            content.sound = .default
        }
        let request = UNNotificationRequest(identifier: identifier, content: content, trigger: nil)
        UNUserNotificationCenter.current().add(request) { [weak self] error in
            if let error {
                Self.log.error("notification delivery failed: \(error.localizedDescription)")
                Task { @MainActor [weak self] in self?.refreshAuthorizationStatus() }
            }
        }
    }

    /// Updates the Dock icon badge. `0` clears it.
    func setDockBadge(_ count: Int) {
        let label = count > 0 ? "\(count)" : ""
        if NSApp.dockTile.badgeLabel == label { return }
        NSApp.dockTile.badgeLabel = label
    }

    // MARK: - UNUserNotificationCenterDelegate

    /// Computes presentation options for a foreground notification. Includes
    /// `.sound` whenever the payload requested audio so notifications from
    /// hidden tabs or workspaces remain audible while Treemux is frontmost.
    nonisolated static func presentationOptions(for content: UNNotificationContent) -> UNNotificationPresentationOptions {
        var options: UNNotificationPresentationOptions = [.banner, .list]
        if content.sound != nil {
            options.insert(.sound)
        }
        return options
    }

    /// Always present banners; the coordinator already decided that the pane
    /// is not being looked at, so "app is frontmost" is not a reason to hide.
    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification
    ) async -> UNNotificationPresentationOptions {
        Self.presentationOptions(for: notification.request.content)
    }

    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        didReceive response: UNNotificationResponse
    ) async {
        let userInfo = response.notification.request.content.userInfo
        await MainActor.run {
            NSApp.activate(ignoringOtherApps: true)
            self.onActivate?(userInfo)
        }
    }
}
