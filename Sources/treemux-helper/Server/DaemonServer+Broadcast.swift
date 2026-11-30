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
    /// is already queued for them).
    func broadcastEvent(_ event: DaemonEventMessage, toAttachClientsOf sessionID: UUID?) {
        let frame = DaemonFrame(type: .event, payload: (try? DaemonMessageCoding.encode(event)) ?? Data())
        for client in controlClients() { client.send(frame) }
        guard let sessionID else { return }
        for client in snapshotClients() where client.kind == .attach && client.sessionID == sessionID {
            client.send(frame)
        }
    }

    /// Sends the current session list to every control client.
    func broadcastSessions() {
        let frame = DaemonFrame(type: .sessions, payload: (try? DaemonMessageCoding.encode(SessionsMessage(sessions: registry.summaries()))) ?? Data())
        for client in controlClients() { client.send(frame) }
    }

    /// Coalesces `broadcastSessions()`: a short deferral keeps a request's own
    /// reply ahead of the unsolicited list, and a maximum delay bounds how long
    /// a busy registry can postpone the refresh.
    func sessionsDidChange() {
        stateLock.lock()
        sessionsGeneration += 1
        let generation = sessionsGeneration
        if sessionsDirtySince == nil { sessionsDirtySince = Date() }
        stateLock.unlock()
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.sessionsBroadcastDelay) { [weak self] in
            guard let self else { return }
            self.stateLock.lock()
            let due = generation == self.sessionsGeneration
                || self.sessionsDirtySince.map { Date().timeIntervalSince($0) >= Self.sessionsBroadcastMaxDelay } == true
            if due { self.sessionsDirtySince = nil }
            self.stateLock.unlock()
            if due { self.broadcastSessions() }
        }
    }

    /// Handshaken GUI / CLI clients (attach clients never receive broadcasts).
    private func controlClients() -> [ClientConnection] {
        snapshotClients().filter { $0.handshakeCompleted && $0.kind != .attach }
    }
}
