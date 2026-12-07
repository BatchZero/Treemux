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

    /// Highest-priority attention kind among panes with unread attention.
    private(set) var highestUnreadAttentionKind: AgentAttentionKind?

    /// True while at least one registered pane has a running process or active agent.
    private(set) var hasActiveSessions = false

    /// Notified whenever `(unreadCount, highestUnreadAttentionKind, hasActiveSessions)` changes,
    /// allowing the menu bar badge and background App Nap guard to stay in sync without polling.
    @ObservationIgnored var onAttentionSummaryChanged: ((Int, AgentAttentionKind?, Bool) -> Void)?

    /// Bumped on every activity mutation of any registered pane. Read by the
    /// sidebar / tab bar update paths (which do not observe sessions) so a
    /// status change refreshes dots without structural reloads.
    private(set) var activityRevision: Int = 0

    /// Floating in-app notification cards shown at the top-trailing corner of
    /// frontmost Treemux windows when a background pane finishes or needs input.
    private(set) var activeBanners: [AgentBannerItem] = []

    @ObservationIgnored private var sessions: [UUID: WeakShellSessionBox] = [:]
    @ObservationIgnored private var lastNotificationAt: [UUID: Date] = [:]
    @ObservationIgnored private var bannerDismissTasks: [UUID: Task<Void, Never>] = [:]
    @ObservationIgnored private var activityPollTask: Task<Void, Never>?
    @ObservationIgnored private var activityPollTick: UInt64 = 0
    private static let maxVisibleBanners = 3

    // MARK: - Registration

    func register(_ session: ShellSession) {
        sessions[session.id] = WeakShellSessionBox(session)
        sessionActivityDidChange()
        updateActivityPollingState()
    }

    func unregister(_ paneID: UUID) {
        sessions.removeValue(forKey: paneID)
        lastNotificationAt.removeValue(forKey: paneID)
        sessionActivityDidChange()
        updateActivityPollingState()
    }

    /// Runs a single shared 1 Hz polling timer on behalf of all active Ghostty
    /// panes instead of spawning one `Task.sleep` loop per pane, and cancels it
    /// automatically when no pane needs polling (0 idle wakeups).
    func updateActivityPollingState() {
        let needsPolling = sessions.values.contains { $0.session?.needsActivityPolling == true }
        if needsPolling {
            guard activityPollTask == nil else { return }
            activityPollTask = Task { [weak self] in
                while !Task.isCancelled {
                    try? await Task.sleep(nanoseconds: 1_000_000_000)
                    guard !Task.isCancelled, let self else { break }
                    self.runActivityPollTick()
                }
            }
        } else {
            activityPollTask?.cancel()
            activityPollTask = nil
        }
    }

    private func runActivityPollTick() {
        activityPollTick &+= 1
        let tick = activityPollTick
        var hasActivePoller = false
        var deadKeys: [UUID]?
        for (id, box) in sessions {
            guard let session = box.session else {
                if deadKeys == nil { deadKeys = [id] } else { deadKeys?.append(id) }
                continue
            }
            if session.needsActivityPolling {
                hasActivePoller = true
                session.pollActivityTick(tick)
            }
        }
        if let deadKeys {
            for id in deadKeys {
                sessions.removeValue(forKey: id)
            }
        }
        if !hasActivePoller {
            activityPollTask?.cancel()
            activityPollTask = nil
        }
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
        var count = 0
        var highestKind: AgentAttentionKind?
        var anyActive = false
        var deadKeys: [UUID]?
        for (id, box) in sessions {
            guard let session = box.session else {
                if deadKeys == nil { deadKeys = [id] } else { deadKeys?.append(id) }
                continue
            }
            if session.lifecycle.hasActiveProcess || session.activity.status?.state == .working {
                anyActive = true
            }
            if session.activity.hasUnreadAttention || session.activity.bellPending {
                count += 1
                let kind = session.activity.attentionKind ?? .done
                if let current = highestKind {
                    if kind.priority > current.priority {
                        highestKind = kind
                    }
                } else {
                    highestKind = kind
                }
            }
        }
        if let deadKeys {
            for id in deadKeys {
                sessions.removeValue(forKey: id)
            }
        }
        let unreadChanged = count != unreadCount
        let summaryChanged = unreadChanged || highestKind != highestUnreadAttentionKind || anyActive != hasActiveSessions
        unreadCount = count
        highestUnreadAttentionKind = highestKind
        hasActiveSessions = anyActive
        if unreadChanged {
            applyDockBadge()
        }
        if summaryChanged {
            onAttentionSummaryChanged?(count, highestKind, anyActive)
        }
    }

    func applyDockBadge() {
        let enabled = store?.settings.notifications.dockBadge ?? true
        UserNotificationService.shared.setDockBadge(enabled ? unreadCount : 0)
    }

    // MARK: - In-app notification banners

    struct AgentBannerItem: Identifiable, Equatable {
        let id: UUID
        var paneID: UUID?
        var kind: AgentAttentionKind
        var tool: AgentTool?
        var title: String
        var body: String?
        var workspaceName: String

        init(
            id: UUID = UUID(),
            paneID: UUID?,
            kind: AgentAttentionKind,
            tool: AgentTool?,
            title: String,
            body: String?,
            workspaceName: String
        ) {
            self.id = id
            self.paneID = paneID
            self.kind = kind
            self.tool = tool
            self.title = title
            self.body = body
            self.workspaceName = workspaceName
        }
    }

    /// Presents a floating in-app notification card, deduplicating any earlier
    /// card for the same pane and capping the visible stack.
    func presentBanner(_ item: AgentBannerItem, duration: TimeInterval? = nil) {
        if let paneID = item.paneID {
            let replaced = activeBanners.filter { $0.paneID == paneID }
            for old in replaced {
                bannerDismissTasks.removeValue(forKey: old.id)?.cancel()
            }
            activeBanners.removeAll { $0.paneID == paneID }
        }
        activeBanners.insert(item, at: 0)
        while activeBanners.count > Self.maxVisibleBanners {
            let overflow = activeBanners.removeLast()
            bannerDismissTasks.removeValue(forKey: overflow.id)?.cancel()
        }
        let lifetime = duration ?? (item.kind == .blocked || item.kind == .error ? 8.0 : 5.0)
        bannerDismissTasks[item.id] = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(max(0.5, lifetime) * 1_000_000_000))
            guard !Task.isCancelled else { return }
            self?.dismissBanner(item.id)
        }
    }

    func dismissBanner(_ id: UUID) {
        bannerDismissTasks.removeValue(forKey: id)?.cancel()
        activeBanners.removeAll { $0.id == id }
    }

    /// Reveals the banner's source pane (when any) and dismisses the card.
    func activateBanner(_ item: AgentBannerItem) {
        dismissBanner(item.id)
        guard let paneID = item.paneID, let store else { return }
        onEnsureMainWindowVisible?()
        store.revealPane(paneID)
        sessions[paneID]?.session?.markAttentionViewed()
    }

    // MARK: - Notifications

    /// Decides which delivery channels fire for a single attention request.
    struct DeliveryDecision: Equatable {
        var shouldPostSystemNotification: Bool
        var shouldShowInAppBanner: Bool
        var shouldPlaySound: Bool

        var anyChannel: Bool {
            shouldPostSystemNotification || shouldShowInAppBanner || shouldPlaySound
        }
    }

    static func deliveryDecision(
        for kind: AgentAttentionKind,
        settings: NotificationSettings,
        isPaneVisible: Bool,
        isAppActive: Bool,
        isRateLimited: Bool
    ) -> DeliveryDecision {
        guard isEnabled(kind, settings: settings), !isRateLimited else {
            return DeliveryDecision(
                shouldPostSystemNotification: false,
                shouldShowInAppBanner: false,
                shouldPlaySound: false
            )
        }
        let isWatching = isPaneVisible && isAppActive
        let suppressVisual = settings.onlyWhenNotVisible && isWatching
        // Mutually exclusive banner routing: while Treemux is frontmost show
        // only the in-app floating card; when Treemux is in the background
        // post only the macOS system banner so the two never stack together.
        return DeliveryDecision(
            shouldPostSystemNotification: !suppressVisual && !isAppActive,
            shouldShowInAppBanner: !suppressVisual && isAppActive,
            shouldPlaySound: settings.playSound && (!suppressVisual || settings.playSoundWhenVisible)
        )
    }

    /// Applies user settings, live visibility suppression and a per-pane rate
    /// limit, then dispatches surviving requests to sound, in-app banner, and
    /// macOS Notification Center channels.
    func submit(_ requests: [AgentAttentionRequest], from session: ShellSession) {
        guard !requests.isEmpty else { return }
        let settings = (store?.settings.notifications ?? NotificationSettings()).clamped()
        let isPaneVisible = session.isCurrentlyVisibleOnScreen
        let isAppActive = session.isCurrentlyAppActive

        for request in requests {
            let now = Date()
            let isRateLimited: Bool
            if let last = lastNotificationAt[session.id] {
                let limit = request.kind == .blocked
                    ? min(settings.perPaneRateLimit, 30)
                    : settings.perPaneRateLimit
                isRateLimited = now.timeIntervalSince(last) < limit
            } else {
                isRateLimited = false
            }

            let decision = Self.deliveryDecision(
                for: request.kind,
                settings: settings,
                isPaneVisible: isPaneVisible,
                isAppActive: isAppActive,
                isRateLimited: isRateLimited
            )
            guard decision.anyChannel else { continue }
            lastNotificationAt[session.id] = now

            if decision.shouldPlaySound {
                UserNotificationService.shared.playSound(named: settings.soundName)
            }

            let workspaceName = store?.workspaceName(containingPane: session.id) ?? "Treemux"
            let (title, body) = Self.localizedText(for: request, tool: session.activity.tool)
            let resolvedTool = request.appID.flatMap { ProgramCatalog.tool(forAppID: $0) } ?? session.activity.tool

            if decision.shouldShowInAppBanner {
                presentBanner(
                    AgentBannerItem(
                        paneID: session.id,
                        kind: request.kind,
                        tool: resolvedTool,
                        title: title,
                        body: body.isEmpty ? nil : body,
                        workspaceName: workspaceName
                    )
                )
            }

            if decision.shouldPostSystemNotification {
                let info: [String: String] = [
                    NotificationRoutingKey.paneID: session.id.uuidString,
                    NotificationRoutingKey.kind: request.kind.rawIdentifier
                ]
                // Audio is played independently via `NSSound` so we never
                // double-chime when macOS also delivers the system banner.
                let payload = UserNotificationService.Payload(
                    title: title,
                    body: body,
                    threadIdentifier: workspaceName,
                    userInfo: info,
                    sound: false
                )
                UserNotificationService.shared.post(
                    identifier: "\(session.id.uuidString)-\(request.kind.rawIdentifier)-\(Int(now.timeIntervalSince1970))",
                    payload: payload
                )
            }
        }
    }

    /// Fires a one-shot test alert across sound, in-app banner, and macOS
    /// Notification Center so the user can verify delivery from Settings.
    func sendTestNotification(using settings: NotificationSettings) {
        Task {
            await UserNotificationService.shared.requestAuthorizationIfNeeded()
        }
        if settings.playSound {
            UserNotificationService.shared.playSound(named: settings.soundName)
        }
        let title = String(localized: "Test notification", bundle: L10n.bundle)
        let body = String(localized: "Agent alerts, banners, and sounds are working.", bundle: L10n.bundle)
        presentBanner(
            AgentBannerItem(
                paneID: nil,
                kind: .done,
                tool: .genericAgent,
                title: title,
                body: body,
                workspaceName: "Treemux"
            )
        )
        let payload = UserNotificationService.Payload(
            title: title,
            body: body,
            threadIdentifier: "Treemux",
            userInfo: [:],
            sound: false
        )
        UserNotificationService.shared.post(
            identifier: "treemux-test-\(Int(Date().timeIntervalSince1970))",
            payload: payload
        )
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

    private static func isEnabled(_ kind: AgentAttentionKind, settings: NotificationSettings) -> Bool {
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
