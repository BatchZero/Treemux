//
//  VTSnapshotStore.swift
//  Treemux
//
//  Disk screen-snapshot store (`snapshot.db` in SQLite WAL mode on Apple
//  platforms, atomic JSON index fallback on static Linux musl, plus per-session
//  compact binary `.snap` payloads).
//
//  Enables `--restore` across daemon restarts and OS reboots without losing
//  terminal scrollback, visible screens, or VT modes.
//

import Foundation
#if canImport(SQLite3)
import SQLite3
#endif
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#else
import Musl
#endif

struct VTSnapshotIndexEntry: Codable, Equatable, Sendable {
    var sessionID: UUID
    var updatedAt: Date
    var rows: Int
    var cols: Int
    var inAlternateScreen: Bool
    var title: String?
    var workingDirectory: String?
    var snapFile: String
    var byteSize: Int
}

final class VTSnapshotStore: @unchecked Sendable {
    private let stateDirectory: URL
    private let directory: URL
    private let dbURL: URL
    private let fallbackIndexURL: URL
    private let lock = NSLock()
    #if canImport(SQLite3)
    private var db: OpaquePointer?
    #endif
    private var fallbackEntries: [UUID: VTSnapshotIndexEntry] = [:]

    init(stateDirectory: URL) {
        self.stateDirectory = stateDirectory
        self.directory = DaemonPaths.snapshotsDirectory(stateDirectory: stateDirectory)
        self.dbURL = DaemonPaths.snapshotDBURL(stateDirectory: stateDirectory)
        self.fallbackIndexURL = directory.appendingPathComponent(DaemonPaths.snapshotIndexFallbackFileName)
        ensureDirectory()
        openIndex()
    }

    deinit {
        #if canImport(SQLite3)
        lock.lock()
        if let db {
            sqlite3_close_v2(db)
            self.db = nil
        }
        lock.unlock()
        #endif
    }

    // MARK: - Public API

    /// Atomically writes `<sessionID>.snap` and updates the index database.
    @discardableResult
    func saveSnapshot(sessionID: UUID, emulator: VTEmulator) -> Bool {
        let payload = emulator.encodeSnapshot()
        let entry = VTSnapshotIndexEntry(
            sessionID: sessionID,
            updatedAt: Date(),
            rows: emulator.rows,
            cols: emulator.cols,
            inAlternateScreen: emulator.inAlternateScreen,
            title: emulator.title,
            workingDirectory: emulator.workingDirectory,
            snapFile: "\(sessionID.uuidString.lowercased()).snap",
            byteSize: payload.count
        )
        return saveEncodedSnapshot(entry: entry, payload: payload)
    }

    /// Writes pre-encoded snapshot bytes (allows encoding outside the store lock).
    @discardableResult
    func saveEncodedSnapshot(entry: VTSnapshotIndexEntry, payload: Data) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        ensureDirectory()

        let fileURL = directory.appendingPathComponent(entry.snapFile)
        let tmpURL = directory.appendingPathComponent(".\(entry.snapFile).tmp.\(getpid())")
        do {
            try payload.write(to: tmpURL, options: [])
            _ = chmod(tmpURL.path, 0o600)
            if rename(tmpURL.path, fileURL.path) != 0 {
                try? FileManager.default.removeItem(at: tmpURL)
                return false
            }
        } catch {
            try? FileManager.default.removeItem(at: tmpURL)
            return false
        }

        upsertIndexEntryLocked(entry)
        return true
    }

    /// Loads a previously persisted `.snap` file into a fresh `VTEmulator`.
    func loadSnapshot(sessionID: UUID) -> VTEmulator? {
        lock.lock()
        let fileURL = DaemonPaths.snapshotFileURL(stateDirectory: stateDirectory, sessionID: sessionID)
        let data = try? Data(contentsOf: fileURL)
        lock.unlock()
        guard let data else { return nil }
        return try? VTEmulator(snapshotData: data)
    }

    /// Returns all indexed snapshot metadata entries.
    func listEntries() -> [VTSnapshotIndexEntry] {
        lock.lock()
        defer { lock.unlock() }
        return listEntriesLocked()
    }

    /// Removes the `.snap` payload and index row for `sessionID`.
    func removeSnapshot(sessionID: UUID) {
        lock.lock()
        defer { lock.unlock() }
        let fileURL = DaemonPaths.snapshotFileURL(stateDirectory: stateDirectory, sessionID: sessionID)
        try? FileManager.default.removeItem(at: fileURL)
        deleteIndexEntryLocked(sessionID: sessionID)
    }

    /// Removes any snapshots whose session ID is not in `validIDs`.
    func pruneSnapshots(keeping validIDs: Set<UUID>) {
        lock.lock()
        defer { lock.unlock() }
        for entry in listEntriesLocked() where !validIDs.contains(entry.sessionID) {
            let fileURL = directory.appendingPathComponent(entry.snapFile)
            try? FileManager.default.removeItem(at: fileURL)
            deleteIndexEntryLocked(sessionID: entry.sessionID)
        }
        // Also sweep stray `.snap` files on disk not referenced by `validIDs`.
        if let files = try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil) {
            for url in files where url.pathExtension == "snap" {
                let stem = url.deletingPathExtension().lastPathComponent
                if let id = UUID(uuidString: stem), !validIDs.contains(id) {
                    try? FileManager.default.removeItem(at: url)
                }
            }
        }
    }

    // MARK: - Directory & Index Backend

    private func ensureDirectory() {
        _ = DaemonPaths.ensureServerDirectory(stateDirectory: stateDirectory)
        try? FileManager.default.createDirectory(
            at: directory,
            withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700]
        )
        _ = chmod(directory.path, 0o700)
    }

    private func openIndex() {
        lock.lock()
        defer { lock.unlock() }
        #if canImport(SQLite3)
        var handle: OpaquePointer?
        let flags = SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_FULLMUTEX
        if sqlite3_open_v2(dbURL.path, &handle, flags, nil) == SQLITE_OK, let handle {
            _ = chmod(dbURL.path, 0o600)
            sqlite3_busy_timeout(handle, 3000)
            let schema = """
            PRAGMA journal_mode=WAL;
            PRAGMA synchronous=NORMAL;
            CREATE TABLE IF NOT EXISTS snapshots (
                session_id TEXT PRIMARY KEY,
                updated_at REAL NOT NULL,
                rows INTEGER NOT NULL,
                cols INTEGER NOT NULL,
                in_alt_screen INTEGER NOT NULL,
                title TEXT,
                cwd TEXT,
                snap_file TEXT NOT NULL,
                byte_size INTEGER NOT NULL
            );
            """
            if sqlite3_exec(handle, schema, nil, nil, nil) == SQLITE_OK {
                self.db = handle
                return
            }
            sqlite3_close_v2(handle)
        }
        #endif
        loadFallbackIndexLocked()
    }

    private func upsertIndexEntryLocked(_ entry: VTSnapshotIndexEntry) {
        #if canImport(SQLite3)
        if let db {
            let sql = """
            INSERT INTO snapshots (session_id, updated_at, rows, cols, in_alt_screen, title, cwd, snap_file, byte_size)
            VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)
            ON CONFLICT(session_id) DO UPDATE SET
                updated_at=excluded.updated_at,
                rows=excluded.rows,
                cols=excluded.cols,
                in_alt_screen=excluded.in_alt_screen,
                title=excluded.title,
                cwd=excluded.cwd,
                snap_file=excluded.snap_file,
                byte_size=excluded.byte_size;
            """
            var stmt: OpaquePointer?
            if sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt {
                defer { sqlite3_finalize(stmt) }
                let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
                sqlite3_bind_text(stmt, 1, entry.sessionID.uuidString.lowercased(), -1, transient)
                sqlite3_bind_double(stmt, 2, entry.updatedAt.timeIntervalSince1970)
                sqlite3_bind_int(stmt, 3, Int32(entry.rows))
                sqlite3_bind_int(stmt, 4, Int32(entry.cols))
                sqlite3_bind_int(stmt, 5, entry.inAlternateScreen ? 1 : 0)
                if let title = entry.title {
                    sqlite3_bind_text(stmt, 6, title, -1, transient)
                } else {
                    sqlite3_bind_null(stmt, 6)
                }
                if let cwd = entry.workingDirectory {
                    sqlite3_bind_text(stmt, 7, cwd, -1, transient)
                } else {
                    sqlite3_bind_null(stmt, 7)
                }
                sqlite3_bind_text(stmt, 8, entry.snapFile, -1, transient)
                sqlite3_bind_int64(stmt, 9, Int64(entry.byteSize))
                _ = sqlite3_step(stmt)
                return
            }
        }
        #endif
        fallbackEntries[entry.sessionID] = entry
        saveFallbackIndexLocked()
    }

    private func deleteIndexEntryLocked(sessionID: UUID) {
        #if canImport(SQLite3)
        if let db {
            let sql = "DELETE FROM snapshots WHERE session_id = ?;"
            var stmt: OpaquePointer?
            if sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt {
                defer { sqlite3_finalize(stmt) }
                let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
                sqlite3_bind_text(stmt, 1, sessionID.uuidString.lowercased(), -1, transient)
                _ = sqlite3_step(stmt)
                return
            }
        }
        #endif
        fallbackEntries.removeValue(forKey: sessionID)
        saveFallbackIndexLocked()
    }

    private func listEntriesLocked() -> [VTSnapshotIndexEntry] {
        #if canImport(SQLite3)
        if let db {
            let sql = "SELECT session_id, updated_at, rows, cols, in_alt_screen, title, cwd, snap_file, byte_size FROM snapshots;"
            var stmt: OpaquePointer?
            var result: [VTSnapshotIndexEntry] = []
            if sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt {
                defer { sqlite3_finalize(stmt) }
                while sqlite3_step(stmt) == SQLITE_ROW {
                    guard let idPtr = sqlite3_column_text(stmt, 0),
                          let id = UUID(uuidString: String(cString: idPtr)),
                          let filePtr = sqlite3_column_text(stmt, 7) else { continue }
                    let updatedAt = Date(timeIntervalSince1970: sqlite3_column_double(stmt, 1))
                    let rows = Int(sqlite3_column_int(stmt, 2))
                    let cols = Int(sqlite3_column_int(stmt, 3))
                    let alt = sqlite3_column_int(stmt, 4) != 0
                    let title = sqlite3_column_text(stmt, 5).map { String(cString: $0) }
                    let cwd = sqlite3_column_text(stmt, 6).map { String(cString: $0) }
                    let snapFile = String(cString: filePtr)
                    let byteSize = Int(sqlite3_column_int64(stmt, 8))
                    result.append(VTSnapshotIndexEntry(
                        sessionID: id,
                        updatedAt: updatedAt,
                        rows: rows,
                        cols: cols,
                        inAlternateScreen: alt,
                        title: title,
                        workingDirectory: cwd,
                        snapFile: snapFile,
                        byteSize: byteSize
                    ))
                }
                return result
            }
        }
        #endif
        return Array(fallbackEntries.values)
    }

    private func loadFallbackIndexLocked() {
        guard let data = try? Data(contentsOf: fallbackIndexURL),
              let list = try? DaemonMessageCoding.decode([VTSnapshotIndexEntry].self, from: data) else {
            return
        }
        fallbackEntries = Dictionary(uniqueKeysWithValues: list.map { ($0.sessionID, $0) })
    }

    private func saveFallbackIndexLocked() {
        guard let data = try? DaemonMessageCoding.encode(Array(fallbackEntries.values)) else { return }
        let tmp = directory.appendingPathComponent(".\(DaemonPaths.snapshotIndexFallbackFileName).tmp.\(getpid())")
        do {
            try data.write(to: tmp, options: [])
            _ = chmod(tmp.path, 0o600)
            _ = rename(tmp.path, fallbackIndexURL.path)
        } catch {
            try? FileManager.default.removeItem(at: tmp)
        }
    }
}
