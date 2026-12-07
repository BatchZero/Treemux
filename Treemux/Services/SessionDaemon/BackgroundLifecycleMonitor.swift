//
//  BackgroundLifecycleMonitor.swift
//  Treemux
//
//  Coordinates macOS background-mode resilience:
//  1. Observes system wake (`NSWorkspace.didWakeNotification`) so the session
//     daemon can immediately probe/reconnect SSH relays after sleep.
//  2. Observes network reachability changes (`NWPathMonitor`) so Wi-Fi/VPN
//     switches trigger fast relay recovery instead of waiting for SSH timeouts.
//  3. Holds a `ProcessInfo` user-initiated activity assertion while all windows
//     are closed AND live sessions/agents are active, preventing macOS App Nap
//     from throttling background polling and notifications (while still allowing
//     normal idle system sleep).
//

import AppKit
import Foundation
import Network
import OSLog

/// Holds an App Nap prevention assertion only when Treemux is running with no
/// open windows AND has active background sessions/agents to monitor.
@MainActor
final class BackgroundActivityGuard {
    private(set) var hasOpenWindows: Bool
    private(set) var hasActiveWork: Bool
    private(set) var isAssertionActive = false

    private var token: NSObjectProtocol?
    private let beginActivity: () -> NSObjectProtocol
    private let endActivity: (NSObjectProtocol) -> Void

    init(
        hasOpenWindows: Bool = true,
        hasActiveWork: Bool = false,
        beginActivity: @escaping () -> NSObjectProtocol = {
            ProcessInfo.processInfo.beginActivity(
                options: [.userInitiatedAllowingIdleSystemSleep],
                reason: "Monitoring active background terminal sessions and agent notifications"
            )
        },
        endActivity: @escaping (NSObjectProtocol) -> Void = { token in
            ProcessInfo.processInfo.endActivity(token)
        }
    ) {
        self.hasOpenWindows = hasOpenWindows
        self.hasActiveWork = hasActiveWork
        self.beginActivity = beginActivity
        self.endActivity = endActivity
        reconcile()
    }

    deinit {
        if let token {
            endActivity(token)
        }
    }

    func setHasOpenWindows(_ open: Bool) {
        guard hasOpenWindows != open else { return }
        hasOpenWindows = open
        reconcile()
    }

    func setHasActiveWork(_ active: Bool) {
        guard hasActiveWork != active else { return }
        hasActiveWork = active
        reconcile()
    }

    func invalidate() {
        hasActiveWork = false
        reconcile()
    }

    private func reconcile() {
        let shouldHold = !hasOpenWindows && hasActiveWork
        if shouldHold && token == nil {
            token = beginActivity()
            isAssertionActive = true
        } else if !shouldHold, let current = token {
            endActivity(current)
            token = nil
            isAssertionActive = false
        }
    }
}

/// Pure classifier deciding whether an `NWPath` transition represents a real
/// network recovery or active-interface switch worth nudging relays for.
struct NetworkRecoveryTracker {
    private(set) var hasObservedInitialPath = false
    private(set) var lastSatisfied = false
    private(set) var lastInterfaces: Set<NWInterface.InterfaceType> = []

    /// Feeds the next path snapshot and returns `true` when connectivity
    /// recovered from an unsatisfied state or switched active interfaces.
    mutating func observe(satisfied: Bool, interfaces: Set<NWInterface.InterfaceType>) -> Bool {
        defer {
            hasObservedInitialPath = true
            lastSatisfied = satisfied
            lastInterfaces = interfaces
        }
        guard hasObservedInitialPath else { return false }
        guard satisfied else { return false }
        if !lastSatisfied { return true }
        return !interfaces.isEmpty && interfaces != lastInterfaces
    }
}

/// Owns sleep/wake observers, network path monitoring, and the App Nap guard.
@MainActor
final class BackgroundLifecycleMonitor {
    private static let log = Logger(subsystem: "com.batchzero.treemux", category: "lifecycle")

    private let onRecovery: (String) -> Void
    private let activityGuard: BackgroundActivityGuard
    private var wakeObserver: NSObjectProtocol?
    private var pathMonitor: NWPathMonitor?
    private let monitorQueue = DispatchQueue(label: "treemux.network-monitor", qos: .utility)
    private var recoveryTracker = NetworkRecoveryTracker()
    private var networkDebounceWork: DispatchWorkItem?

    init(
        hasOpenWindows: Bool,
        onRecovery: @escaping (String) -> Void
    ) {
        self.onRecovery = onRecovery
        self.activityGuard = BackgroundActivityGuard(hasOpenWindows: hasOpenWindows)
    }

    func start() {
        guard !DaemonLauncher.isRunningUnderTests else { return }
        if wakeObserver == nil {
            wakeObserver = NSWorkspace.shared.notificationCenter.addObserver(
                forName: NSWorkspace.didWakeNotification,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                Task { @MainActor [weak self] in
                    Self.log.info("macOS woke from sleep; triggering daemon recovery")
                    self?.onRecovery("system-wake")
                }
            }
        }
        if pathMonitor == nil {
            let monitor = NWPathMonitor()
            monitor.pathUpdateHandler = { [weak self] path in
                let satisfied = path.status == .satisfied
                let interfaces = Set(path.availableInterfaces.map(\.type))
                DispatchQueue.main.async { [weak self] in
                    self?.handlePathUpdate(satisfied: satisfied, interfaces: interfaces)
                }
            }
            monitor.start(queue: monitorQueue)
            pathMonitor = monitor
        }
    }

    func stop() {
        if let wakeObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(wakeObserver)
            self.wakeObserver = nil
        }
        networkDebounceWork?.cancel()
        networkDebounceWork = nil
        pathMonitor?.cancel()
        pathMonitor = nil
        activityGuard.invalidate()
    }

    func setHasOpenWindows(_ open: Bool) {
        activityGuard.setHasOpenWindows(open)
    }

    func setHasActiveWork(_ active: Bool) {
        activityGuard.setHasActiveWork(active)
    }

    private func handlePathUpdate(satisfied: Bool, interfaces: Set<NWInterface.InterfaceType>) {
        guard recoveryTracker.observe(satisfied: satisfied, interfaces: interfaces) else { return }
        networkDebounceWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            Self.log.info("network path recovered or changed; triggering daemon recovery")
            self?.onRecovery("network-change")
        }
        networkDebounceWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.0, execute: work)
    }
}
