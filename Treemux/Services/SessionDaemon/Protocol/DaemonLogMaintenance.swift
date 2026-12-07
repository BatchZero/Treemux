//
//  DaemonLogMaintenance.swift
//  Treemux
//
//  Log rotation and stale relay-log cleanup shared between the GUI app,
//  `treemux-helper`, and unit tests. Must stay free of UI frameworks.
//

import Foundation

enum DaemonLogMaintenance {
    static let defaultServerLogMaxBytes: UInt64 = 16 * 1024 * 1024
    static let defaultAttachLogMaxBytes: UInt64 = 8 * 1024 * 1024
    static let defaultRelayLogMaxBytes: UInt64 = 4 * 1024 * 1024
    static let staleRelayLogAge: TimeInterval = 3600

    static let relayLogPrefix = "relay-"
    static let relayLogSuffix = ".log"
    static let rotatedRelayLogSuffix = ".log.1"

    /// Rotates `url` to `<url>.1` (replacing any older backup) when its size is
    /// at least `maxBytes`. Returns true when a rotation took place.
    @discardableResult
    static func rotateIfExceeding(
        url: URL,
        maxBytes: UInt64,
        fileManager: FileManager = .default
    ) -> Bool {
        guard maxBytes > 0,
              let attrs = try? fileManager.attributesOfItem(atPath: url.path),
              let size = attrs[.size] as? NSNumber,
              size.uint64Value >= maxBytes else {
            return false
        }
        let backupURL = url.appendingPathExtension("1")
        _ = try? fileManager.removeItem(at: backupURL)
        do {
            try fileManager.moveItem(at: url, to: backupURL)
            return true
        } catch {
            return false
        }
    }

    /// Extracts the session UUID from a `relay-<UUID>.log` or `relay-<UUID>.log.1` filename.
    static func relayLogSessionID(from fileName: String) -> UUID? {
        guard fileName.hasPrefix(relayLogPrefix) else { return nil }
        let suffix: String
        if fileName.hasSuffix(rotatedRelayLogSuffix) {
            suffix = rotatedRelayLogSuffix
        } else if fileName.hasSuffix(relayLogSuffix) {
            suffix = relayLogSuffix
        } else {
            return nil
        }
        let start = fileName.index(fileName.startIndex, offsetBy: relayLogPrefix.count)
        let end = fileName.index(fileName.endIndex, offsetBy: -suffix.count)
        guard start < end else { return nil }
        return UUID(uuidString: String(fileName[start..<end]))
    }

    /// Removes `relay-<UUID>.log` files in `serverDirectory` that do not belong
    /// to any session in `activeSessionIDs` and are older than `maxAge`.
    @discardableResult
    static func pruneStaleRelayLogs(
        in serverDirectory: URL,
        activeSessionIDs: Set<UUID>,
        now: Date = Date(),
        maxAge: TimeInterval = staleRelayLogAge,
        fileManager: FileManager = .default
    ) -> Int {
        guard let entries = try? fileManager.contentsOfDirectory(atPath: serverDirectory.path) else {
            return 0
        }
        var removed = 0
        for name in entries {
            guard let sessionID = relayLogSessionID(from: name),
                  !activeSessionIDs.contains(sessionID) else {
                continue
            }
            let fileURL = serverDirectory.appendingPathComponent(name)
            if maxAge > 0,
               let attrs = try? fileManager.attributesOfItem(atPath: fileURL.path),
               let mtime = attrs[.modificationDate] as? Date,
               now.timeIntervalSince(mtime) < maxAge {
                continue
            }
            if (try? fileManager.removeItem(at: fileURL)) != nil {
                removed += 1
            }
        }
        return removed
    }

    /// Deletes the relay log (and its rotated `.1` backup, if any) for a single session.
    static func removeRelayLog(
        for sessionID: UUID,
        in serverDirectory: URL,
        fileManager: FileManager = .default
    ) {
        let logURL = serverDirectory.appendingPathComponent("\(relayLogPrefix)\(sessionID.uuidString)\(relayLogSuffix)")
        try? fileManager.removeItem(at: logURL)
        try? fileManager.removeItem(at: logURL.appendingPathExtension("1"))
    }
}
