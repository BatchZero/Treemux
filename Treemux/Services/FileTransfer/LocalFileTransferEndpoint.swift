import Foundation

actor LocalFileTransferEndpoint: FileTransferEndpoint {
    private let fileManager = FileManager.default

    func metadata(at path: String) async throws -> FileTransferMetadata? {
        var isDirectory: ObjCBool = false
        guard fileManager.fileExists(atPath: path, isDirectory: &isDirectory) else { return nil }
        if isDirectory.boolValue {
            let identity = URL(fileURLWithPath: path)
                .resolvingSymlinksInPath()
                .standardizedFileURL.path
            return FileTransferMetadata(kind: .directory, sizeBytes: 0, canonicalIdentity: identity)
        }
        let resolvedPath = URL(fileURLWithPath: path)
            .resolvingSymlinksInPath()
            .standardizedFileURL.path
        let attributes = try fileManager.attributesOfItem(atPath: resolvedPath)
        let size = (attributes[.size] as? NSNumber)?.int64Value ?? 0
        return FileTransferMetadata(kind: .file, sizeBytes: size, canonicalIdentity: nil)
    }

    func children(at path: String) async throws -> [String] {
        let urls = try fileManager.contentsOfDirectory(
            at: URL(fileURLWithPath: path),
            includingPropertiesForKeys: [.isDirectoryKey],
            options: []
        )
        // Pre-fetch directory flags once before sorting (O(N) instead of O(N log N)).
        let annotated: [(url: URL, isDirectory: Bool)] = try urls.map { url in
            let isDirectory = try url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory == true
            return (url, isDirectory)
        }
        let sorted = annotated.sorted { lhs, rhs in
            if lhs.isDirectory != rhs.isDirectory { return lhs.isDirectory }
            return lhs.url.lastPathComponent.localizedCaseInsensitiveCompare(rhs.url.lastPathComponent) == .orderedAscending
        }
        let parent = URL(fileURLWithPath: path)
        return sorted.map { parent.appendingPathComponent($0.url.lastPathComponent).path }
    }

    func readChunk(at path: String, offset: Int64, length: Int) async throws -> Data {
        let handle = try FileHandle(forReadingFrom: URL(fileURLWithPath: path))
        defer { try? handle.close() }
        try handle.seek(toOffset: UInt64(offset))
        return try handle.read(upToCount: length) ?? Data()
    }

    func openReadSession(at path: String, startingAt offset: Int64) async throws -> any FileTransferReadSession {
        let handle = try FileHandle(forReadingFrom: URL(fileURLWithPath: path))
        do {
            try handle.seek(toOffset: UInt64(offset))
            return LocalTransferReadSession(handle: handle)
        } catch {
            try? handle.close()
            throw error
        }
    }

    func createDirectory(at path: String) async throws {
        try fileManager.createDirectory(atPath: path, withIntermediateDirectories: false)
    }

    func createTemporaryFile(at path: String) async throws {
        try Data().write(to: URL(fileURLWithPath: path), options: .withoutOverwriting)
    }

    func writeChunk(_ data: Data, to path: String, offset: Int64) async throws {
        let handle = try FileHandle(forWritingTo: URL(fileURLWithPath: path))
        defer { try? handle.close() }
        try handle.seek(toOffset: UInt64(offset))
        try handle.write(contentsOf: data)
    }

    func openWriteSession(at path: String, startingAt offset: Int64) async throws -> any FileTransferWriteSession {
        let handle = try FileHandle(forWritingTo: URL(fileURLWithPath: path))
        do {
            try handle.seek(toOffset: UInt64(offset))
            return LocalTransferWriteSession(handle: handle)
        } catch {
            try? handle.close()
            throw error
        }
    }

    func replaceItem(at path: String, withTemporaryItemAt temporaryPath: String) async throws {
        let destinationURL = URL(fileURLWithPath: path)
        let temporaryURL = URL(fileURLWithPath: temporaryPath)
        if fileManager.fileExists(atPath: path) {
            _ = try fileManager.replaceItemAt(destinationURL, withItemAt: temporaryURL)
        } else {
            try fileManager.moveItem(at: temporaryURL, to: destinationURL)
        }
    }

    func removeItem(at path: String) async throws {
        guard fileManager.fileExists(atPath: path) else { return }
        try fileManager.removeItem(atPath: path)
    }
}

private actor LocalTransferReadSession: FileTransferReadSession {
    private var handle: FileHandle?

    init(handle: FileHandle) {
        self.handle = handle
    }

    func readNext(maxLength: Int) async throws -> Data {
        guard let handle else { return Data() }
        return try handle.read(upToCount: maxLength) ?? Data()
    }

    func close() async {
        if let handle {
            self.handle = nil
            try? handle.close()
        }
    }

    deinit {
        try? handle?.close()
    }
}

private actor LocalTransferWriteSession: FileTransferWriteSession {
    private var handle: FileHandle?

    init(handle: FileHandle) {
        self.handle = handle
    }

    func write(_ data: Data) async throws {
        guard let handle else { throw CocoaError(.fileWriteUnknown) }
        try handle.write(contentsOf: data)
    }

    func finish() async throws {
        if let handle {
            self.handle = nil
            try handle.close()
        }
    }

    func abort() async {
        if let handle {
            self.handle = nil
            try? handle.close()
        }
    }

    deinit {
        try? handle?.close()
    }
}
