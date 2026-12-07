//
//  ServerNotifier.swift
//  treemux-helper
//
//  Delivers native macOS desktop notifications directly from `Treemux Server.app`
//  when a background session emits an attention event (`OSC 9/777/99`, `BEL`, or
//  `OSC 7501` blocked/error/done) while NO GUI client is connected (e.g. after
//  the user quit Treemux with Cmd+Q while leaving sessions running).
//
//  No-op on Linux so the static musl build stays completely dependency-free.
//

import Foundation

final class ServerNotifier {
    /// Minimum seconds between server-originated notifications for the same session.
    static let rateLimitSeconds: TimeInterval = 10

    private let lock = NSLock()
    private var lastNotifiedAt: [UUID: Date] = [:]

    func deliverIfNeeded(event: DaemonEventMessage, sessionTitle: String?) {
        #if canImport(Darwin)
        guard let sessionID = event.sessionID else { return }
        guard let payload = notificationPayload(for: event, sessionTitle: sessionTitle) else { return }

        let now = Date()
        lock.lock()
        if let last = lastNotifiedAt[sessionID], now.timeIntervalSince(last) < Self.rateLimitSeconds {
            lock.unlock()
            return
        }
        lastNotifiedAt[sessionID] = now
        lock.unlock()

        // Avoid blocking the PTY reader or broadcast path; pass all user-provided
        // strings as argv parameters (never interpolated into AppleScript code).
        DispatchQueue.global(qos: .utility).async {
            Self.postMacOSNotification(title: payload.title, subtitle: payload.subtitle, body: payload.body)
        }
        #endif
    }

    #if canImport(Darwin)
    private struct Payload {
        var title: String
        var subtitle: String
        var body: String
    }

    private func notificationPayload(for event: DaemonEventMessage, sessionTitle: String?) -> Payload? {
        let label = sessionTitle?.trimmingCharacters(in: .whitespacesAndNewlines)
        let subtitle = (label?.isEmpty == false ? label! : "Background Session")
        switch event.type {
        case .notify:
            let title = event.title?.trimmingCharacters(in: .whitespacesAndNewlines)
            let body = event.body?.trimmingCharacters(in: .whitespacesAndNewlines)
            return Payload(
                title: (title?.isEmpty == false) ? title! : "Treemux",
                subtitle: subtitle,
                body: (body?.isEmpty == false) ? body! : "Notification received"
            )
        case .bell:
            return Payload(
                title: "Treemux",
                subtitle: subtitle,
                body: "Terminal bell"
            )
        case .programStatus:
            guard let root = event.programStatus?.records.first(where: { $0.id.isEmpty }) else { return nil }
            switch root.state {
            case .blocked:
                return Payload(
                    title: "Action Required",
                    subtitle: root.app ?? subtitle,
                    body: root.message ?? "A background agent is waiting for your input."
                )
            case .error:
                return Payload(
                    title: "Background Task Failed",
                    subtitle: root.app ?? subtitle,
                    body: root.message ?? "A background agent reported an error."
                )
            case .done:
                return Payload(
                    title: "Background Task Completed",
                    subtitle: root.app ?? subtitle,
                    body: root.message ?? "A background agent finished running."
                )
            default:
                return nil
            }
        default:
            return nil
        }
    }

    /// Posts a macOS notification via `/usr/bin/osascript` using positional `argv`
    /// arguments so arbitrary terminal output cannot inject AppleScript syntax.
    private static func postMacOSNotification(title: String, subtitle: String, body: String) {
        let script = """
        on run argv
            set nTitle to item 1 of argv
            set nSubtitle to item 2 of argv
            set nBody to item 3 of argv
            display notification nBody with title nTitle subtitle nSubtitle sound name "Submarine"
        end run
        """
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
        process.arguments = ["-e", script, "--", title, subtitle, body]
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try? process.run()
        process.waitUntilExit()
    }
    #endif
}
