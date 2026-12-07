//
//  DaemonServer+Broadcast.swift
//  treemux-helper
//
//  Client registration / deregistration, EVENT and SESSIONS broadcasts, and
//  the `lastActivity` bookkeeping that drives the idle exit.
//
//  GUI / CLI control clients receive every daemon-side event (attach clients
//  only carry raw PTY bytes plus the `exited` event of their own session) and
//  a SESSIONS frame whenever the registry reports a change, so the GUI's
//  background-session list stays live without polling.
//

#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#else
import Musl
#endif
import Foundation

extension DaemonServer {

    // MARK: - Client lifecycle

    func clientDidHandshake(_ client: ClientConnection) {
        touchActivity()
    }

    /// Socket EOF or an explicit close: detach from the session (never
    /// terminate it), drop the client, and count the activity.
    func clientDidDisconnect(_ client: ClientConnection, from session: DaemonSession?) {
        session?.detach(client)
        stateLock.lock()
        clients.removeAll { $0 === client }
        let remaining = clients.count
        lastActivity = Date()
        stateLock.unlock()
        if client.kind == .attach {
            DaemonLog.info("client \(client.identity()) disconnected")
        } else {
            DaemonLog.debug("client \(client.identity()) disconnected (\(remaining) left)")
        }
    }

    // MARK: - Broadcasts

    /// Sends an event to every GUI / CLI control client and, when `sessionID`
    /// is given, to the attach clients of that session (after whatever output
    /// is already queued for them). Relay attach clients (`forwardsSessionEvents`)
    /// also receive `programStatus` and `foregroundChanged` for their session.
    func broadcastEvent(_ event: DaemonEventMessage, toAttachClientsOf sessionID: UUID?) {
        let encoded = DaemonFrameCodec.encode(
            DaemonFrame(type: .event, payload: (try? DaemonMessageCoding.encode(event)) ?? Data())
        )
        let allClients = snapshotClients()
        var guiClientCount = 0
        for client in allClients where client.handshakeCompleted && client.kind != .attach {
            if client.kind == .gui { guiClientCount += 1 }
            client.sendEncoded(encoded)
        }
        // When no GUI client is attached (e.g. user quit Treemux with Cmd+Q
        // while keeping sessions running), deliver macOS desktop notifications
        // directly from Treemux Server.app.
        if guiClientCount == 0, sessionID == nil {
            let title = event.sessionID.flatMap { registry.session(id: $0)?.title }
            notifier.deliverIfNeeded(event: event, sessionTitle: title)
        }
        if let sessionID {
            for client in allClients where client.kind == .attach && client.sessionID == sessionID {
                client.sendEncoded(encoded)
            }
            return
        }
        guard let targetSessionID = event.sessionID,
              event.type == .programStatus || event.type == .foregroundChanged else { return }
        for client in allClients
        where client.kind == .attach && client.forwardsSessionEvents && client.sessionID == targetSessionID {
            client.sendEncoded(encoded)
        }
    }

    /// Sends the current session list to every control client.
    func broadcastSessions() {
        let targets = controlClients()
        guard !targets.isEmpty else { return }
        let encoded = DaemonFrameCodec.encode(
            DaemonFrame(type: .sessions, payload: (try? DaemonMessageCoding.encode(SessionsMessage(sessions: registry.summaries()))) ?? Data())
        )
        for client in targets { client.sendEncoded(encoded) }
    }

    /// Broadcasts an updated server-authoritative layout snapshot to all control
    /// clients other than the mutating `origin` client.
    func broadcastLayout(_ snapshot: ServerLayoutSnapshot, excluding origin: ClientConnection?) {
        let targets = controlClients().filter { $0 !== origin }
        guard !targets.isEmpty else { return }
        guard let payload = try? DaemonMessageCoding.encode(snapshot) else { return }
        let encoded = DaemonFrameCodec.encode(DaemonFrame(type: .layoutState, payload: payload))
        for client in targets { client.sendEncoded(encoded) }
    }

    /// Broadcasts a remote `treemux-helper open` request to every connected GUI
    /// control client so the local Mac opens the URL or file.
    func broadcastOpenRequest(_ request: OpenRequestMessage) {
        let targets = snapshotClients().filter { $0.handshakeCompleted && $0.kind == .gui }
        guard !targets.isEmpty, let payload = try? DaemonMessageCoding.encode(request) else { return }
        let encoded = DaemonFrameCodec.encode(DaemonFrame(type: .openRequest, payload: payload))
        for client in targets { client.sendEncoded(encoded) }
    }

    /// Coalesces `broadcastSessions()` onto a single pending timer: a short
    /// deferral keeps a request's own reply ahead of the unsolicited list, and
    /// a maximum delay bounds how long a busy registry can postpone the refresh.
    func sessionsDidChange() {
        let now = Date()
        stateLock.lock()
        if sessionsDirtySince == nil { sessionsDirtySince = now }
        sessionsLastDirtyAt = now
        guard !sessionsBroadcastScheduled else {
            stateLock.unlock()
            return
        }
        sessionsBroadcastScheduled = true
        stateLock.unlock()
        scheduleSessionsBroadcastFlush(after: Self.sessionsBroadcastDelay)
    }

    private func scheduleSessionsBroadcastFlush(after delay: TimeInterval) {
        DispatchQueue.main.asyncAfter(deadline: .now() + max(0.01, delay)) { [weak self] in
            guard let self else { return }
            let now = Date()
            self.stateLock.lock()
            guard let dirtySince = self.sessionsDirtySince, let lastDirty = self.sessionsLastDirtyAt else {
                self.sessionsBroadcastScheduled = false
                self.stateLock.unlock()
                return
            }
            let sinceLast = now.timeIntervalSince(lastDirty)
            let sinceFirst = now.timeIntervalSince(dirtySince)
            if sinceLast >= Self.sessionsBroadcastDelay - 0.005 || sinceFirst >= Self.sessionsBroadcastMaxDelay {
                self.sessionsDirtySince = nil
                self.sessionsLastDirtyAt = nil
                self.sessionsBroadcastScheduled = false
                self.stateLock.unlock()
                self.broadcastSessions()
            } else {
                let remaining = min(Self.sessionsBroadcastDelay - sinceLast, Self.sessionsBroadcastMaxDelay - sinceFirst)
                self.stateLock.unlock()
                self.scheduleSessionsBroadcastFlush(after: remaining)
            }
        }
    }

    /// Handshaken GUI / CLI clients (attach clients never receive broadcasts).
    private func controlClients() -> [ClientConnection] {
        snapshotClients().filter { $0.handshakeCompleted && $0.kind != .attach }
    }
}
