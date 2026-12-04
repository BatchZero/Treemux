//
//  AgentActivityCoordinator.swift
//  Treemux
//

import AppKit
import Foundation
import Observation

/// Central hub that turns per-pane attention requests produced by
/// `SessionActivityEngine` into system notifications, Dock badge updates and
/// "jump back to the pane" routing when a notification is tapped.
///
/// Sessions register themselves so the coordinator can derive the global
/// unviewed-attention count without owning the session objects.
@MainActor
@Observable
final class AgentActivityCoordinator {
    static let shared = AgentActivityCoordinator()

    /// Set by `WorkspaceStore.init`; used for settings and pane routing.
    weak var store: WorkspaceStore?

    /// Set by `TreemuxApp.launch`; restores the main window when a user taps a
    /// notification while all Treemux windows are closed in menu-bar mode.
    @ObservationIgnored var onEnsureMainWindowVisible: (() -> Void)?

    private init() {
        UserNotificationService.shared.onActivate = { [weak self] userInfo in
            self?.handleActivation(userInfo: userInfo)
        }
    }

    /// Number of panes with unviewed attention (blocked / done / error / bell).
    private(set) var unreadCount = 0

    /// Bumped on every activity mutation of any registered pane. Read by the
    /// sidebar / tab bar update paths (which do not observe sessions) so a
    /// status change refreshes dots without structural reloads.
    private(set) var activityRevision: Int = 0

    @ObservationIgnored private var sessions: [UUID: WeakShellSessionBox] = [:]
    @ObservationIgnored private var lastNotificationAt: [UUID: Date] = [:]

    // MARK: - Registration

    func register(_ session: ShellSession) {
        sessions[session.id] = WeakShellSessionBox(session)
        sessionActivityDidChange()
    }

    func unregister(_ paneID: UUID) {
        sessions.removeValue(forKey: paneID)
        lastNotificationAt.removeValue(forKey: paneID)
        sessionActivityDidChange()
    }

    /// Clears the per-pane notification cooldown once the user interacts with
    /// or acknowledges the pane, so the next agent turn can alert promptly.
    func resetRateLimit(for paneID: UUID) {
        lastNotificationAt.removeValue(forKey: paneID)
    }

    // MARK: - Activity list

    /// One row of the Activity view.
    struct Entry: Identifiable, Equatable {
        var id: UUID { paneID }
        var paneID: UUID
        var title: String
        var workspaceName: String
        var tool: AgentTool?
        var status: AgentStatusRecord?
        var attention: AgentAttentionKind?
        var bellPending: Bool
    }

    /// Live panes that are working or need attention, blocked first.
    func entries() -> [Entry] {
        let priority: (Entry) -> Int = { entry in
            switch entry.attention {
            case .blocked: return 3
            case .error: return 2
            case .done, .longCommand: return 1
            case nil: return entry.status?.state == .working ? 0 : -1
            }
        }
        return sessions.values.compactMap(\.session).compactMap { session -> Entry? in
            let activity = session.activity
            guard activity.attentionKind != nil || activity.status?.state == .working else { return nil }
            return Entry(
                paneID: session.id,
                title: session.displayTitle.nilIfEmpty ?? session.backendLabel,
                workspaceName: store?.workspaceName(containingPane: session.id) ?? "",
                tool: activity.tool,
                status: activity.status,
                attention: activity.attentionKind,
                bellPending: activity.bellPending
            )
        }
        .sorted { priority($0) > priority($1) }
    }

    // MARK: - Badge

    /// Recomputes the Dock badge from every registered session's state.
    /// Called by `ShellSession` after each activity mutation.
    func sessionActivityDidChange() {
        activityRevision &+= 1
        refreshUnreadCount()
    }

    private func refreshUnreadCount() {
        let count = sessions.values.compactMap(\.session).filter {
            $0.activity.hasUnreadAttention || $0.activity.bellPending
        }.count
        guard count != unreadCount else { return }
        unreadCount = count
        applyDockBadge()
    }

    func applyDockBadge() {
        let enabled = store?.settings.notifications.dockBadge ?? true
        UserNotificationService.shared.setDockBadge(enabled ? unreadCount : 0)
    }

    // MARK: - Notifications

    /// Applies user settings, visibility suppression and a per-pane rate limit,
    /// then posts the surviving requests as system notifications.
    func submit(_ requests: [AgentAttentionRequest], from session: ShellSession) {
        guard !requests.isEmpty else { return }
        let settings = (store?.settings.notifications ?? NotificationSettings()).clamped()
        let activity = session.activity

        for request in requests {
            guard isEnabled(request.kind, settings: settings) else { continue }
            if settings.onlyWhenNotVisible, activity.isPaneVisible, activity.isAppActive {
                continue
            }
            let now = Date()
            if let last = lastNotificationAt[session.id] {
                let limit = request.kind == .blocked
                    ? min(settings.perPaneRateLimit, 30)
                    : settings.perPaneRateLimit
                if now.timeIntervalSince(last) < limit { continue }
            }
            lastNotificationAt[session.id] = now

            let workspaceName = store?.workspaceName(containingPane: session.id) ?? "Treemux"
            let info: [String: String] = [
                NotificationRoutingKey.paneID: session.id.uuidString,
                NotificationRoutingKey.kind: request.kind.rawIdentifier
            ]
            let (title, body) = Self.localizedText(for: request, tool: session.activity.tool)
            let payload = UserNotificationService.Payload(
                title: title,
                body: body,
                threadIdentifier: workspaceName,
                userInfo: info,
                sound: settings.playSound
            )
            UserNotificationService.shared.post(
                identifier: "\(session.id.uuidString)-\(request.kind.rawIdentifier)-\(Int(now.timeIntervalSince1970))",
                payload: payload
            )
        }
    }

    /// Localized notification copy. Program-sent notifications (OSC 9 / 777)
    /// and OSC 7501 reports with explicit titles keep their original text;
    /// empty titles and structured blocked reasons fall back to localized copy.
    static func localizedText(for request: AgentAttentionRequest, tool: AgentTool?) -> (title: String, body: String) {
        let resolvedTool = request.appID.flatMap { ProgramCatalog.tool(forAppID: $0) } ?? tool
        let toolName = resolvedTool?.descriptor.displayName ?? String(localized: "Agent", bundle: L10n.bundle)

        switch request.kind {
        case .longCommand:
            let code = request.exitCode.map { Int($0) } ?? -1
            let duration = request.duration ?? 0
            let body = code >= 0
                ? String.localizedStringWithFormat(String(localized: "Exit code %lld, duration %.1f s", bundle: L10n.bundle), code, duration)
                : String.localizedStringWithFormat(String(localized: "Duration %.1f s", bundle: L10n.bundle), duration)
            return (String(localized: "Command finished", bundle: L10n.bundle), body)
        case .blocked:
            let title = request.title.isEmpty
                ? String.localizedStringWithFormat(String(localized: "%@ needs your attention", bundle: L10n.bundle), toolName)
                : request.title
            let body: String
            if let explicit = request.body, !explicit.isEmpty {
                body = explicit
            } else {
                body = localizedBlockedBody(for: request.blockedKind)
            }
            return (title, body)
        case .done:
            let title = request.title.isEmpty
                ? String.localizedStringWithFormat(String(localized: "%@ finished", bundle: L10n.bundle), toolName)
                : request.title
            return (title, request.body ?? "")
        case .error:
            let title = request.title.isEmpty
                ? String.localizedStringWithFormat(String(localized: "%@ encountered an error", bundle: L10n.bundle), toolName)
                : request.title
            return (title, request.body ?? "")
        }
    }

    private static func localizedBlockedBody(for kind: AgentBlockedKind?) -> String {
        switch kind {
        case .permission:
            return String(localized: "Permission required", bundle: L10n.bundle)
        case .question:
            return String(localized: "Waiting for your answer", bundle: L10n.bundle)
        case .auth:
            return String(localized: "Authentication required", bundle: L10n.bundle)
        case nil:
            return ""
        }
    }

    private func isEnabled(_ kind: AgentAttentionKind, settings: NotificationSettings) -> Bool {
        switch kind {
        case .done: return settings.notifyOnDone
        case .error: return settings.notifyOnError
        case .blocked: return settings.notifyOnBlocked
        case .longCommand: return settings.notifyLongCommands
        }
    }

    // MARK: - Routing

    /// Activated from a tapped notification: select the owning workspace, tab
    /// and worktree, then focus the pane and mark its attention as viewed.
    func handleActivation(userInfo: [AnyHashable: Any]) {
        guard let raw = userInfo[NotificationRoutingKey.paneID] as? String,
              let paneID = UUID(uuidString: raw),
              let store else { return }
        onEnsureMainWindowVisible?()
        store.revealPane(paneID)
        sessions[paneID]?.session?.markAttentionViewed()
    }
}

/// Keys placed in `UNNotificationContent.userInfo` for tap routing.
enum NotificationRoutingKey {
    static let paneID = "treemux.paneID"
    static let kind = "treemux.kind"
}

/// Weak box so the coordinator never keeps a closed pane's session alive.
@MainActor
private final class WeakShellSessionBox {
    weak var session: ShellSession?
    init(_ session: ShellSession) { self.session = session }
}

extension AgentAttentionKind {
    var rawIdentifier: String {
        switch self {
        case .done: return "done"
        case .error: return "error"
        case .blocked: return "blocked"
        case .longCommand: return "long-command"
        }
    }
}
