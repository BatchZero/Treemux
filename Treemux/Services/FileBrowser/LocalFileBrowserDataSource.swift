//
//  LocalFileBrowserDataSource.swift
//  Treemux

import Darwin
import Foundation
import os

final class LocalFileBrowserDataSource: FileBrowserDataSource {
    let supportsWrite = true
    private let queue = DispatchQueue(label: "treemux.localfs", qos: .userInitiated)

    // Dedicated queue for `searchNames`. A no-match recursive search over a
    // wide tree can visit tens of thousands of entries; running it on the
    // shared `queue` above would block every other file op (listDirectory,
    // readFile, writeFile, createFile) queued behind it for the duration of
    // the walk. Search only reads the FS, so isolating it here is safe and
    // keeps interactive file ops responsive while a search is in flight.
    private let searchQueue = DispatchQueue(label: "treemux.localfs.search", qos: .userInitiated)

    func listDirectory(_ path: String) async throws -> [FileNode] {
        try await runOnQueue {
            let parentURL = URL(fileURLWithPath: path)
            let fm = FileManager.default
            let keys: [URLResourceKey] = [.isDirectoryKey, .isSymbolicLinkKey, .fileSizeKey, .contentModificationDateKey]
            // `contentsOfDirectory` prefetches all 4 keys via `getattrlistbulk`
            // onto each `rawURL`. Read the prefetched values directly from
            // `rawURL` while deriving the stable path from `parentURL` so we
            // avoid an extra `lstat()` syscall per entry.
            let contents = try fm.contentsOfDirectory(at: parentURL, includingPropertiesForKeys: keys, options: [])
            return Self.buildNodesFromPrefetched(contents, parent: parentURL)
        }
    }

    func canonicalDirectoryIdentity(_ path: String) async throws -> String {
        try await runOnQueue {
            let resolved = URL(fileURLWithPath: path)
                .resolvingSymlinksInPath()
                .standardizedFileURL
            let values = try resolved.resourceValues(forKeys: [.isDirectoryKey])
            guard values.isDirectory == true else {
                throw FileBrowserError.notReadable(path)
            }
            return resolved.path
        }
    }

    func fileMetadata(_ path: String) async throws -> FileMetadata {
        try await runOnQueue {
            let url = URL(fileURLWithPath: path)
            let values = try url.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey, .fileSizeKey, .contentModificationDateKey])
            return FileMetadata(
                path: path,
                sizeBytes: Int64(values.fileSize ?? 0),
                modifiedAt: values.contentModificationDate,
                isDirectory: values.isDirectory ?? false,
                isSymbolicLink: values.isSymbolicLink ?? false
            )
        }
    }

    func readFile(_ path: String, maxBytes: Int) async throws -> Data {
        try await runOnQueue {
            let url = URL(fileURLWithPath: path)
            let attrs = try FileManager.default.attributesOfItem(atPath: path)
            let size: Int64
            if let n = attrs[.size] as? NSNumber {
                size = n.int64Value
            } else if let i = attrs[.size] as? Int64 {
                size = i
            } else if let i = attrs[.size] as? Int {
                size = Int64(i)
            } else {
                size = 0
            }
            if size > Int64(maxBytes) {
                throw FileBrowserError.fileTooLarge(path: path, sizeBytes: size, limit: Int64(maxBytes))
            }
            return try Data(contentsOf: url)
        }
    }

    func readPrefix(_ path: String, maxBytes: Int) async throws -> Data {
        try await runOnQueue {
            let handle = try FileHandle(forReadingFrom: URL(fileURLWithPath: path))
            defer { try? handle.close() }
            // FileHandle.read returns up to the requested count; never throws
            // on EOF, so empty / short files just yield short Data.
            return handle.readData(ofLength: maxBytes)
        }
    }

    func writeFile(_ path: String, data: Data) async throws {
        try await runOnQueue {
            let url = URL(fileURLWithPath: path)
            try data.write(to: url, options: .atomic)
        }
    }

    func createDirectory(_ path: String) async throws {
        try await runOnQueue {
            if FileManager.default.fileExists(atPath: path) {
                throw FileBrowserError.notWritable(path)
            }
            try FileManager.default.createDirectory(
                atPath: path, withIntermediateDirectories: false)
        }
    }

    func createFile(_ path: String) async throws {
        try await runOnQueue {
            if FileManager.default.fileExists(atPath: path) {
                throw FileBrowserError.notWritable(path)
            }
            guard FileManager.default.createFile(atPath: path, contents: nil) else {
                throw FileBrowserError.notWritable(path)
            }
        }
    }

    func downloadForQuickLook(_ path: String, progress: @escaping (Double) -> Void) async throws -> URL {
        // Local: just return the path itself.
        URL(fileURLWithPath: path)
    }

    // Mirrors the remote search depth bound (`searchMaxDepth = 12`) so a
    // no-match query over a large/deep tree (e.g. node_modules, .build)
    // cannot walk the entire hierarchy before returning — that would stall
    // other file operations queued behind this on the shared serial queue.
    private static let searchMaxDepth = 12

    // Hard ceiling on the number of entries examined during a single
    // `searchNames` walk, independent of the depth bound. The depth bound
    // caps how deep the walk goes but not its fan-out — a wide, shallow,
    // non-hidden tree (e.g. a top-level `node_modules`) can still contain
    // 100k+ entries within 12 levels. Without this cap a no-match query over
    // such a tree would visit every entry before returning. Silent when hit
    // (no error surfaced) — a partial, capped result set is preferable to a
    // stalled search; worth logging if this ever needs diagnosis.
    private static let searchMaxVisited = 50_000

    func searchNames(root: String, query: String, maxResults: Int, includeHidden: Bool) async throws -> [FileNode] {
        let cancelled = OSAllocatedUnfairLock(initialState: false)
        return try await withTaskCancellationHandler {
            try await runOnSearchQueue {
                let fm = FileManager.default
                let rootURL = URL(fileURLWithPath: root)
                guard let enumerator = fm.enumerator(
                    at: rootURL,
                    includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey],
                    options: []) else { return [] }

                var results: [FileNode] = []
                var visited = 0
                for case let url as URL in enumerator {
                    if visited & 63 == 0, cancelled.withLock({ $0 }) {
                        throw CancellationError()
                    }
                    visited += 1
                    if visited >= Self.searchMaxVisited { break }

                    // `level` is 1 for direct children of rootURL. Once we're at
                    // or beyond the depth bound, stop descending further (but
                    // still consider the current entry itself for a match).
                    if enumerator.level >= Self.searchMaxDepth {
                        enumerator.skipDescendants()
                    }

                    let name = url.lastPathComponent

                    // Prune hidden directories during the walk itself, and only
                    // read `isDirectoryKey` when we actually encounter a hidden entry.
                    if !includeHidden && name.hasPrefix(".") {
                        let isDir = (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) ?? false
                        if isDir { enumerator.skipDescendants() }
                        continue
                    }

                    guard name.range(of: query, options: [.caseInsensitive]) != nil else { continue }

                    // Classify symlinks the same way `makeNode` does.
                    guard let node = try? Self.makeNode(from: url) else { continue }
                    results.append(node)
                    if results.count >= maxResults { break }
                }
                return results
            }
        } onCancel: {
            cancelled.withLock { $0 = true }
        }
    }

    // MARK: - helpers

    /// Builds `FileNode`s from raw directory entries, skipping any entry whose
    /// node cannot be built. A single un-stattable entry — e.g. the
    /// TCC-protected `~/.Trash`, whose `resourceValues` throws a permission
    /// error — must not abort the whole listing. `make` is injectable for tests.
    static func buildNodes(
        from rawURLs: [URL],
        parent: URL,
        make: (URL) throws -> FileNode
    ) -> [FileNode] {
        rawURLs.compactMap { rawURL -> FileNode? in
            // Re-derive each child's path via the parent so symlinks in the
            // hierarchy (e.g. /var → /private/var) are not transparently
            // resolved, keeping paths stable for callers.
            let stableURL = parent.appendingPathComponent(rawURL.lastPathComponent)
            return try? make(stableURL)
        }
        .sorted(by: naturalOrder)
    }

    private static func buildNodesFromPrefetched(
        _ rawURLs: [URL],
        parent: URL
    ) -> [FileNode] {
        rawURLs.compactMap { rawURL -> FileNode? in
            let name = rawURL.lastPathComponent
            let stableURL = parent.appendingPathComponent(name)
            return try? makeNode(from: rawURL, stableURL: stableURL, name: name)
        }
        .sorted(by: naturalOrder)
    }

    private static func makeNode(from url: URL) throws -> FileNode {
        try makeNode(from: url, stableURL: url, name: url.lastPathComponent)
    }

    private static func makeNode(from resourceURL: URL, stableURL: URL, name: String) throws -> FileNode {
        let values = try resourceURL.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey, .fileSizeKey, .contentModificationDateKey])
        let kind: FileNode.Kind
        var symlinkTargetResolution: SymlinkTargetResolution = .unresolved(reason: nil)
        if values.isSymbolicLink == true {
            let target = (try? FileManager.default.destinationOfSymbolicLink(atPath: stableURL.path))
            kind = .symlink(target: target)
            symlinkTargetResolution = resolveSymlinkTarget(linkURL: stableURL, rawTarget: target)
        } else if values.isDirectory == true {
            kind = .directory
        } else {
            kind = .file
        }
        return FileNode(
            id: stableURL.path,
            name: name,
            path: stableURL.path,
            kind: kind,
            sizeBytes: values.fileSize.map(Int64.init),
            modifiedAt: values.contentModificationDate,
            symlinkTargetResolution: symlinkTargetResolution
        )
    }

    private static func resolveSymlinkTarget(
        linkURL: URL,
        rawTarget: String?
    ) -> SymlinkTargetResolution {
        guard let rawTarget else {
            return .unresolved(reason: nil)
        }

        let targetURL: URL
        if rawTarget.hasPrefix("/") {
            targetURL = URL(fileURLWithPath: rawTarget)
        } else {
            targetURL = linkURL.deletingLastPathComponent().appendingPathComponent(rawTarget)
        }
        let canonicalURL = targetURL.standardizedFileURL.resolvingSymlinksInPath()

        do {
            let values = try canonicalURL.resourceValues(forKeys: [.isDirectoryKey, .isRegularFileKey])
            let accessMode = values.isDirectory == true ? (R_OK | X_OK) : R_OK
            let isAccessible = Darwin.access(canonicalURL.path, accessMode) == 0
            return classifyResolvedSymlinkTarget(
                canonicalIdentity: canonicalURL.standardizedFileURL.path,
                isDirectory: values.isDirectory == true,
                isRegularFile: values.isRegularFile == true,
                isAccessible: isAccessible
            )
        } catch let error as NSError {
            if error.domain == NSCocoaErrorDomain {
                switch error.code {
                case NSFileNoSuchFileError, NSFileReadNoSuchFileError:
                    return .broken
                case NSFileReadNoPermissionError:
                    return .inaccessible
                default:
                    break
                }
            }
            return .unresolved(reason: error.localizedDescription)
        }
    }

    static func classifyResolvedSymlinkTarget(
        canonicalIdentity: String,
        isDirectory: Bool,
        isRegularFile: Bool,
        isAccessible: Bool
    ) -> SymlinkTargetResolution {
        guard isAccessible else { return .inaccessible }
        if isDirectory { return .directory(canonicalIdentity: canonicalIdentity) }
        if isRegularFile { return .file }
        return .unresolved(reason: nil)
    }

    /// Natural ordering: directories first, then case-insensitive alpha.
    private static func naturalOrder(_ a: FileNode, _ b: FileNode) -> Bool {
        if a.isDirectory != b.isDirectory { return a.isDirectory }
        return a.name.localizedCaseInsensitiveCompare(b.name) == .orderedAscending
    }

    private func runOnQueue<T>(_ body: @escaping () throws -> T) async throws -> T {
        try await withCheckedThrowingContinuation { cont in
            queue.async {
                do { cont.resume(returning: try body()) }
                catch { cont.resume(throwing: error) }
            }
        }
    }

    /// Like `runOnQueue`, but dispatches onto `searchQueue` instead of the
    /// shared `queue` so a long-running search walk never blocks interactive
    /// file operations (see `searchQueue`'s doc comment).
    private func runOnSearchQueue<T>(_ body: @escaping () throws -> T) async throws -> T {
        try await withCheckedThrowingContinuation { cont in
            searchQueue.async {
                do { cont.resume(returning: try body()) }
                catch { cont.resume(throwing: error) }
            }
        }
    }
}
