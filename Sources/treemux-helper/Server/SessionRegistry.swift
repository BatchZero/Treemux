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
/// the next daemon generation (and the GUI through `LIST`) can say "gone" by id.
struct SessionRecord: Codable, Equatable, Sendable {
    var sessionID: UUID
    var backend: DaemonSpawnBackend
    var binding: DaemonSessionBinding?
    var createdAt: Date
    var title: String?
    var workingDirectory: String?
    var programStatus: ProgramStatusSnapshot?
    var resume: DaemonResumeRecord?
}

final class SessionRegistry {

    /// How long dead sessions stay listed (and replayable) after they exited.
    static let deadRetention: TimeInterval = 3600
    static let persistDebounce: TimeInterval = 1.0
    /// Upper bound on how long a continuously changing registry stays unwritten.
    static let maxDirtyAge: TimeInterval = 10

    private struct Ghost {
        var summary: SessionSummary
        var loadedAt: Date
    }

    struct SessionEntry {
        let id: UUID
        let session: DaemonSession
        let deadSince: Date?
    }

    let stateDirectory: URL
    let registryURL: URL
    private let logMiB: Int
    /// Invoked (without any lock held) whenever the set or state of sessions changed.
    var onSessionsChanged: () -> Void
    /// Daemon-side events for GUI / CLI clients (set by the server).
    var eventSink: ((DaemonEventMessage, UUID?) -> Void)?

    private let lock = NSLock()
    private var sessions: [UUID: DaemonSession] = [:]
    private var deadSince: [UUID: Date] = [:]
    private var ghosts: [UUID: Ghost] = [:]

    /// Guards only `persistGeneration` and `dirtySince` — never held while
    /// snapshotting `DaemonSession` objects or touching disk.
    private let persistLock = NSLock()
    /// Serializes `sessions.json` writes without blocking `markDirty()`.
    private let writeLock = NSLock()
    private var persistGeneration = 0
    private var dirtySince: Date?

    init(stateDirectory: URL, logMiB: Int, onSessionsChanged: @escaping () -> Void) {
        self.stateDirectory = stateDirectory
        self.registryURL = DaemonPaths.registryURL(stateDirectory: stateDirectory)
        self.logMiB = logMiB
        self.onSessionsChanged = onSessionsChanged
        let now = Date()
        let records = Self.loadRecords(from: registryURL)
        for record in records {
            ghosts[record.sessionID] = Ghost(summary: Self.ghostSummary(from: record), loadedAt: now)
        }
        if !records.isEmpty {
            DaemonLog.info("registry: \(records.count) session(s) from the previous daemon generation are gone")
        }
    }

    // MARK: - Sessions

    /// Spawns a session. A caller-chosen id that belongs to an alive session is
    /// returned as-is (retries of a lost reply are idempotent); otherwise the
    /// old entry with that id is replaced.
    func create(backend: DaemonSpawnBackend, binding: DaemonSessionBinding?, rows: UInt16, cols: UInt16, id: UUID? = nil) throws -> DaemonSession {
        if let requested = id, let existing = session(id: requested), existing.isAlive {
            return existing
        }
        if let requested = id {
            lock.lock()
            sessions.removeValue(forKey: requested)
            deadSince.removeValue(forKey: requested)
            ghosts.removeValue(forKey: requested)
            lock.unlock()
        }
        let sessionID = id ?? UUID()
        let session = try DaemonSession(id: sessionID, backend: backend, binding: binding, rows: rows, cols: cols, logMiB: logMiB, stateDirectory: stateDirectory)
        session.start(hooks: makeHooks())
        lock.lock()
        sessions[sessionID] = session
        lock.unlock()
        DaemonLog.info("registry: created session \(sessionID) (pid \(session.pid), \(backend.executable))")
        markDirty()
        onSessionsChanged()
        return session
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

    /// Drops dead sessions and ghosts past the retention window.
    func detachExpiredDeadSessions(now: Date) {
        lock.lock()
        let expiredSessions = deadSince.filter { now.timeIntervalSince($0.value) >= Self.deadRetention }.map { $0.key }
        let expiredGhosts = ghosts.filter { now.timeIntervalSince($0.value.loadedAt) >= Self.deadRetention }.map { $0.key }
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
        DaemonLog.debug("registry: dropped \(expiredSessions.count + expiredGhosts.count) expired session(s)")
        markDirty()
        onSessionsChanged()
    }

    /// SIGHUP + SIGKILL every alive session (shutdown path).
    func terminateAll() {
        for entry in entries() where entry.session.isAlive {
            entry.session.terminate()
        }
    }

    private func entries() -> [SessionEntry] {
        lock.lock()
        defer { lock.unlock() }
        return sessions.map { SessionEntry(id: $0.key, session: $0.value, deadSince: deadSince[$0.key]) }
    }

    // MARK: - Persistence

    /// Schedules a write ~1 s after the latest change (bounded by `maxDirtyAge`).
    private func markDirty() {
        persistLock.lock()
        persistGeneration += 1
        let generation = persistGeneration
        if dirtySince == nil { dirtySince = Date() }
        persistLock.unlock()
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + Self.persistDebounce) { [weak self] in
            guard let self else { return }
            self.persistLock.lock()
            let due = generation == self.persistGeneration
                || self.dirtySince.map { Date().timeIntervalSince($0) >= Self.maxDirtyAge } == true
            self.persistLock.unlock()
            if due { self.persistNow() }
        }
    }

    /// Writes the registry if a change is pending.
    func persistIfDirty() {
        persistLock.lock()
        let dirty = dirtySince != nil
        persistLock.unlock()
        if dirty { persistNow() }
    }

    /// Writes the registry synchronously.
    ///
    /// Lock order: `writeLock` -> `lock` (briefly in `entries()`) ->
    /// `DaemonSession.lock` (briefly in `record`) -> `persistLock` (briefly).
    /// `persistLock` is never held while locking any session, eliminating the
    /// AB-BA cycle with `DaemonSession.lock -> markDirty()`.
    func persistNow() {
        writeLock.lock()
        defer { writeLock.unlock() }

        persistLock.lock()
        let capturedGeneration = persistGeneration
        persistLock.unlock()

        let records = entries().map { $0.session.record }
        writeRecords(records)

        persistLock.lock()
        if persistGeneration == capturedGeneration {
            dirtySince = nil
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
            backend: record.backend,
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
