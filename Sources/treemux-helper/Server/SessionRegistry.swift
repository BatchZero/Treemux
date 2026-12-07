//
//  SessionRegistry.swift
//  treemux-helper
//
//  Owns every session of this daemon generation: the live `DaemonSession`
//  objects (alive, or dead but still replayable for an hour) and the "ghost"
//  summaries loaded from `sessions.json` (sessions that died with the previous
//  daemon). The registry file is rewritten atomically ~1 s after a change and
//  synchronously on idle exit / SIGTERM.
//

#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#else
import Musl
#endif
import Foundation

/// Persisted form of a session. Alive or not, every known session has one so
/// the next daemon generation (and the GUI through `LIST`) can say "gone" by id
/// and recover agent / detected resume commands across restarts.
struct SessionRecord: Codable, Equatable, Sendable {
    var sessionID: UUID
    var backend: DaemonSpawnBackend
    var binding: DaemonSessionBinding?
    var createdAt: Date
    var title: String?
    var workingDirectory: String?
    var programStatus: ProgramStatusSnapshot?
    var resume: DaemonResumeRecord?
    /// Timestamp when this session first died / became a ghost. Preserved across
    /// daemon restarts so resume ghosts expire accurately instead of resetting
    /// their retention window on every reboot. Absent in legacy records.
    var deadAt: Date?

    init(
        sessionID: UUID,
        backend: DaemonSpawnBackend,
        binding: DaemonSessionBinding?,
        createdAt: Date,
        title: String?,
        workingDirectory: String?,
        programStatus: ProgramStatusSnapshot?,
        resume: DaemonResumeRecord?,
        deadAt: Date? = nil
    ) {
        self.sessionID = sessionID
        self.backend = backend
        self.binding = binding
        self.createdAt = createdAt
        self.title = title
        self.workingDirectory = workingDirectory
        self.programStatus = programStatus
        self.resume = resume
        self.deadAt = deadAt
    }
}

final class SessionRegistry {

    /// How long plain dead sessions (and ghosts without a resume record) stay listed.
    static let deadRetention: TimeInterval = 3600
    /// How long ghosts carrying a verified resume record stay persisted across restarts
    /// until consumed by a restored pane or explicitly discarded (7 days).
    static let ghostResumeRetention: TimeInterval = 7 * 24 * 3600
    static let persistDebounce: TimeInterval = 1.0
    /// Upper bound on how long a continuously changing registry stays unwritten.
    static let maxDirtyAge: TimeInterval = 10

    private struct Ghost {
        var record: SessionRecord
        var summary: SessionSummary
        var deadAt: Date
    }

    struct SessionEntry {
        let id: UUID
        let session: DaemonSession
        let deadSince: Date?
    }

    let stateDirectory: URL
    let registryURL: URL
    let rulesStore: ResumeRulesStore
    let snapshotStore: VTSnapshotStore
    let restoreSnapshots: Bool
    private let logMiB: Int
    /// Invoked (without any lock held) whenever the set or state of sessions changed.
    var onSessionsChanged: () -> Void
    /// Supplies the server's latest `SSH_AUTH_SOCK` for outgoing SSH relays.
    var sshAuthSockProvider: () -> String?
    /// Daemon-side events for GUI / CLI clients (set by the server).
    var eventSink: ((DaemonEventMessage, UUID?) -> Void)?

    private let lock = NSLock()
    private var sessions: [UUID: DaemonSession] = [:]
    private var deadSince: [UUID: Date] = [:]
    private var ghosts: [UUID: Ghost] = [:]

    /// Guards only persist scheduling state — never held while
    /// snapshotting `DaemonSession` objects or touching disk.
    private let persistLock = NSLock()
    /// Serializes `sessions.json` writes without blocking `markDirty()`.
    private let writeLock = NSLock()
    private var persistGeneration = 0
    private var persistScheduled = false
    private var dirtySince: Date?
    private var lastDirtyAt: Date?

    init(
        stateDirectory: URL,
        logMiB: Int,
        restoreSnapshots: Bool = true,
        onSessionsChanged: @escaping () -> Void,
        sshAuthSockProvider: @escaping () -> String? = { ProcessInfo.processInfo.environment["SSH_AUTH_SOCK"] }
    ) {
        self.stateDirectory = stateDirectory
        self.registryURL = DaemonPaths.registryURL(stateDirectory: stateDirectory)
        self.rulesStore = ResumeRulesStore(stateDirectory: stateDirectory)
        self.snapshotStore = VTSnapshotStore(stateDirectory: stateDirectory)
        self.restoreSnapshots = restoreSnapshots
        self.logMiB = logMiB
        self.onSessionsChanged = onSessionsChanged
        self.sshAuthSockProvider = sshAuthSockProvider
        let now = Date()
        let records = Self.loadRecords(from: registryURL)
        var loadedCount = 0
        var expiredCount = 0
        for var record in records {
            let deadTimestamp = record.deadAt ?? now
            record.deadAt = deadTimestamp
            let retention = Self.retentionWindow(for: record)
            if now.timeIntervalSince(deadTimestamp) >= retention {
                expiredCount += 1
                continue
            }
            ghosts[record.sessionID] = Ghost(
                record: record,
                summary: Self.ghostSummary(from: record),
                deadAt: deadTimestamp
            )
            loadedCount += 1
        }
        if loadedCount > 0 || expiredCount > 0 {
            DaemonLog.info("registry: loaded \(loadedCount) ghost session(s) from the previous daemon generation (\(expiredCount) expired)")
        }
    }

    private static func retentionWindow(for record: SessionRecord) -> TimeInterval {
        record.resume != nil ? ghostResumeRetention : deadRetention
    }

    // MARK: - Sessions

    /// Spawns a session. A caller-chosen id that belongs to an alive session is
    /// returned as-is (retries of a lost reply are idempotent); otherwise the
    /// old entry with that id is replaced. Any consumed ghost (`replacesSessionID`
    /// or matching `binding`) is discarded immediately.
    func create(
        backend: DaemonSpawnBackend,
        binding: DaemonSessionBinding?,
        rows: UInt16,
        cols: UInt16,
        id: UUID? = nil,
        replacesSessionID: UUID? = nil
    ) throws -> DaemonSession {
        if let requested = id, let existing = session(id: requested), existing.isAlive {
            return existing
        }
        lock.lock()
        if let requested = id {
            sessions.removeValue(forKey: requested)
            deadSince.removeValue(forKey: requested)
            ghosts.removeValue(forKey: requested)
        }
        if let replaced = replacesSessionID {
            ghosts.removeValue(forKey: replaced)
        }
        if let binding {
            let supersededByBinding = ghosts.filter { $0.value.record.binding == binding }.map(\.key)
            for staleID in supersededByBinding {
                ghosts.removeValue(forKey: staleID)
            }
        }
        lock.unlock()

        let sessionID = id ?? UUID()
        var restoredSnapshot: VTEmulator?
        if restoreSnapshots, !backend.isRelay {
            if let replaced = replacesSessionID, let snap = snapshotStore.loadSnapshot(sessionID: replaced) {
                restoredSnapshot = snap
            } else if let requested = id, let snap = snapshotStore.loadSnapshot(sessionID: requested) {
                restoredSnapshot = snap
            }
        }
        let session = try DaemonSession(
            id: sessionID,
            backend: backend,
            binding: binding,
            rows: rows,
            cols: cols,
            logMiB: logMiB,
            stateDirectory: stateDirectory,
            rulesStore: rulesStore,
            restoredSnapshot: restoredSnapshot,
            sshAuthSockProvider: sshAuthSockProvider
        )
        if let replaced = replacesSessionID, replaced != sessionID {
            snapshotStore.removeSnapshot(sessionID: replaced)
        }
        session.start(hooks: makeHooks())
        lock.lock()
        sessions[sessionID] = session
        lock.unlock()
        DaemonLog.info("registry: created session \(sessionID) (pid \(session.pid), \(backend.executable))")
        markDirty()
        onSessionsChanged()
        return session
    }

    /// Removes a persisted ghost session by ID (e.g. when a user closes an
    /// unopened tab or explicitly discards a dead session). Returns true if a
    /// ghost was removed.
    @discardableResult
    func discardGhost(id: UUID) -> Bool {
        lock.lock()
        let removed = ghosts.removeValue(forKey: id) != nil
        lock.unlock()
        snapshotStore.removeSnapshot(sessionID: id)
        if removed {
            DaemonLog.debug("registry: discarded ghost session \(id)")
            markDirty()
            onSessionsChanged()
        }
        return removed
    }

    /// Loads a persisted disk screen snapshot for a ghost session (from a prior
    /// daemon generation) when `--restore` is enabled.
    func ghostSnapshot(id: UUID) -> (emulator: VTEmulator, meta: DaemonSessionMeta)? {
        guard restoreSnapshots else { return nil }
        lock.lock()
        let ghost = ghosts[id]
        lock.unlock()
        guard let emulator = snapshotStore.loadSnapshot(sessionID: id) else { return nil }
        let meta = DaemonSessionMeta(
            title: ghost?.record.title ?? emulator.title,
            workingDirectory: ghost?.record.workingDirectory ?? emulator.workingDirectory,
            programStatus: ghost?.record.programStatus,
            foregroundName: nil
        )
        return (emulator, meta)
    }

    /// Persists dirty VT screen snapshots for all sessions to `snapshot.db` + `.snap`.
    func persistSnapshots(force: Bool) {
        for entry in entries() {
            entry.session.persistSnapshotIfDirty(to: snapshotStore, force: force)
        }
    }

    /// Refreshes detected foreground resume records across every alive session
    /// right before persisting on daemon shutdown.
    func refreshDetectedResumeBeforeShutdown() {
        for entry in entries() where entry.session.isAlive {
            entry.session.refreshDetectedResumeNow()
        }
    }

    private func makeHooks() -> DaemonSession.Hooks {
        let sink = eventSink
        return DaemonSession.Hooks(
            broadcastEvent: { event, sessionID in sink?(event, sessionID) },
            onExit: { [weak self] session in self?.sessionDidExit(session) },
            onMetaChanged: { [weak self] session in self?.sessionMetaChanged(session) }
        )
    }

    private func sessionDidExit(_ session: DaemonSession) {
        session.persistSnapshotIfDirty(to: snapshotStore, force: true)
        lock.lock()
        deadSince[session.id] = Date()
        lock.unlock()
        markDirty()
        onSessionsChanged()
    }

    private func sessionMetaChanged(_ session: DaemonSession) {
        markDirty()
        onSessionsChanged()
    }

    func session(id: UUID) -> DaemonSession? {
        lock.lock()
        defer { lock.unlock() }
        return sessions[id]
    }

    var aliveCount: Int {
        entries().filter { $0.session.isAlive }.count
    }

    func aliveRelaySessions() -> [DaemonSession] {
        entries().compactMap { entry in
            entry.session.isAlive && entry.session.backend.isRelay ? entry.session : nil
        }
    }

    /// All session IDs currently tracked by this daemon (alive or recently dead).
    func knownSessionIDs() -> Set<UUID> {
        lock.lock()
        defer { lock.unlock() }
        return Set(sessions.keys)
    }

    /// Whether every alive session is already terminating (see
    /// `DaemonSession.isTerminating`); true when nothing is alive.
    var allAliveAreTerminating: Bool {
        entries().filter { $0.session.isAlive }.allSatisfy { $0.session.isTerminating }
    }

    /// Live sessions plus recently dead ones, newest activity first.
    func summaries() -> [SessionSummary] {
        let list = entries()
        var result: [SessionSummary] = list.map { $0.session.summary }
        lock.lock()
        result.append(contentsOf: ghosts.values.map { $0.summary })
        lock.unlock()
        return result.sorted { $0.lastActivityAt > $1.lastActivityAt }
    }

    /// Drops dead sessions and ghosts past their respective retention windows.
    func detachExpiredDeadSessions(now: Date) {
        lock.lock()
        let expiredSessions = deadSince.filter { now.timeIntervalSince($0.value) >= Self.deadRetention }.map { $0.key }
        let expiredGhosts = ghosts.filter { (_, ghost) in
            now.timeIntervalSince(ghost.deadAt) >= Self.retentionWindow(for: ghost.record)
        }.map { $0.key }
        guard !expiredSessions.isEmpty || !expiredGhosts.isEmpty else {
            lock.unlock()
            return
        }
        for id in expiredSessions {
            sessions.removeValue(forKey: id)
            deadSince.removeValue(forKey: id)
        }
        for id in expiredGhosts {
            ghosts.removeValue(forKey: id)
        }
        lock.unlock()
        let serverDir = DaemonPaths.serverDirectory(stateDirectory: stateDirectory)
        for id in expiredSessions {
            DaemonLogMaintenance.removeRelayLog(for: id, in: serverDir)
            snapshotStore.removeSnapshot(sessionID: id)
        }
        for id in expiredGhosts {
            snapshotStore.removeSnapshot(sessionID: id)
        }
        DaemonLog.debug("registry: dropped \(expiredSessions.count + expiredGhosts.count) expired session(s)")
        markDirty()
        onSessionsChanged()
    }

    /// SIGHUP + SIGKILL every alive local session on shutdown; relay sessions
    /// are detached only so remote sessions survive a local daemon stop / reboot.
    func terminateAll() {
        for entry in entries() where entry.session.isAlive {
            if entry.session.backend.isRelay {
                entry.session.detachRelayForShutdown()
            } else {
                entry.session.terminate()
            }
        }
    }

    private func entries() -> [SessionEntry] {
        lock.lock()
        defer { lock.unlock() }
        return sessions.map { SessionEntry(id: $0.key, session: $0.value, deadSince: deadSince[$0.key]) }
    }

    // MARK: - Persistence

    /// Coalesces persistence onto a single pending timer (~1 s after the
    /// latest change, bounded by `maxDirtyAge`).
    private func markDirty() {
        let now = Date()
        persistLock.lock()
        persistGeneration += 1
        if dirtySince == nil { dirtySince = now }
        lastDirtyAt = now
        guard !persistScheduled else {
            persistLock.unlock()
            return
        }
        persistScheduled = true
        persistLock.unlock()
        schedulePersistFlush(after: Self.persistDebounce)
    }

    private func schedulePersistFlush(after delay: TimeInterval) {
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + max(0.05, delay)) { [weak self] in
            guard let self else { return }
            let now = Date()
            self.persistLock.lock()
            guard let dirtySince = self.dirtySince, let lastDirty = self.lastDirtyAt else {
                self.persistScheduled = false
                self.persistLock.unlock()
                return
            }
            let sinceLast = now.timeIntervalSince(lastDirty)
            let sinceFirst = now.timeIntervalSince(dirtySince)
            if sinceLast >= Self.persistDebounce - 0.01 || sinceFirst >= Self.maxDirtyAge {
                self.persistScheduled = false
                self.persistLock.unlock()
                self.persistNow()
            } else {
                let remaining = min(Self.persistDebounce - sinceLast, Self.maxDirtyAge - sinceFirst)
                self.persistLock.unlock()
                self.schedulePersistFlush(after: remaining)
            }
        }
    }

    /// Writes the registry if a change is pending.
    func persistIfDirty() {
        persistLock.lock()
        let dirty = dirtySince != nil
        persistLock.unlock()
        if dirty { persistNow() }
    }

    /// Writes the registry synchronously. Retains unexpired ghosts that still
    /// carry a verified resume record so opening one tab (or an idle daemon
    /// exit / consecutive restart) never wipes resume metadata for unopened tabs.
    ///
    /// Lock order: `writeLock` -> `lock` (briefly in `entries()` and ghost scan) ->
    /// `DaemonSession.lock` (briefly in `record`) -> `persistLock` (briefly).
    /// `persistLock` is never held while locking any session, eliminating the
    /// AB-BA cycle with `DaemonSession.lock -> markDirty()`.
    func persistNow() {
        writeLock.lock()
        defer { writeLock.unlock() }

        persistLock.lock()
        let capturedGeneration = persistGeneration
        persistLock.unlock()

        let now = Date()
        let currentEntries = entries()
        var records: [SessionRecord] = currentEntries.map { entry in
            var record = entry.session.record
            if let died = entry.deadSince {
                record.deadAt = died
            }
            return record
        }
        let currentIDs = Set(currentEntries.map(\.id))
        let snapshotIDs = Set(snapshotStore.listEntries().map(\.sessionID))
        lock.lock()
        let retainedGhosts = ghosts.values.filter { ghost in
            let sid = ghost.record.sessionID
            guard !currentIDs.contains(sid),
                  now.timeIntervalSince(ghost.deadAt) < Self.retentionWindow(for: ghost.record) else {
                return false
            }
            return ghost.record.resume != nil || (restoreSnapshots && snapshotIDs.contains(sid))
        }.map(\.record)
        lock.unlock()
        records.append(contentsOf: retainedGhosts)
        writeRecords(records)

        persistLock.lock()
        if persistGeneration == capturedGeneration {
            dirtySince = nil
            lastDirtyAt = nil
        }
        persistLock.unlock()
    }

    private func writeRecords(_ records: [SessionRecord]) {
        do {
            let data = try JSONEncoder().encode(records)
            let temporaryURL = registryURL.appendingPathExtension("tmp")
            guard FileManager.default.createFile(atPath: temporaryURL.path, contents: data, attributes: [.posixPermissions: 0o600]) else {
                DaemonLog.error("registry: cannot write \(temporaryURL.path)")
                return
            }
            if rename(temporaryURL.path, registryURL.path) != 0 {
                DaemonLog.error("registry: rename failed: \(String(cString: strerror(errno)))")
                try? FileManager.default.removeItem(at: temporaryURL)
            }
        } catch {
            DaemonLog.error("registry: encoding failed: \(error.localizedDescription)")
        }
    }

    private static func loadRecords(from url: URL) -> [SessionRecord] {
        guard let data = try? Data(contentsOf: url) else { return [] }
        do {
            return try JSONDecoder().decode([SessionRecord].self, from: data)
        } catch {
            DaemonLog.error("registry: \(url.path) is unreadable (\(error.localizedDescription)); starting empty")
            return []
        }
    }

    /// A record from a previous generation: the process is gone, so the session
    /// is reported as dead without an exit code.
    private static func ghostSummary(from record: SessionRecord) -> SessionSummary {
        SessionSummary(
            sessionID: record.sessionID,
            alive: false,
            exitCode: nil,
            title: record.title,
            workingDirectory: record.workingDirectory,
            backend: record.backend.summaryCopy,
            binding: record.binding,
            attachedClients: 0,
            createdAt: record.createdAt,
            lastActivityAt: record.createdAt,
            pendingEventCount: 0,
            programStatus: record.programStatus,
            resume: record.resume
        )
    }
}
