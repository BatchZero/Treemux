import Foundation

enum FileTransferDirection: Sendable {
    case upload
    case download
}

enum FileTransferItemKind: Sendable, Equatable {
    case file
    case directory
}

struct FileTransferMetadata: Sendable, Equatable {
    let kind: FileTransferItemKind
    let sizeBytes: Int64
    let canonicalIdentity: String?
}

/// Streaming read handle kept open for the duration of one file transfer
/// (avoiding per-chunk file open/close or per-chunk SSH subprocess spawns).
protocol FileTransferReadSession: Sendable {
    func readNext(maxLength: Int) async throws -> Data
    func close() async
}

/// Streaming write handle kept open for the duration of one file transfer.
protocol FileTransferWriteSession: Sendable {
    /// Whether every `write(_:)` call commits synchronously at the tracked
    /// offset (true for local `FileHandle`, Citadel `SFTPFile`, and chunked
    /// endpoints; false for asynchronously buffered SSH stdin pipes, which
    /// rewind to offset 0 on mid-stream retry).
    var supportsIncrementalResume: Bool { get }
    func write(_ data: Data) async throws
    func finish() async throws
    func abort() async
}

extension FileTransferWriteSession {
    var supportsIncrementalResume: Bool { true }
}

protocol FileTransferEndpoint: Sendable {
    func metadata(at path: String) async throws -> FileTransferMetadata?
    func children(at path: String) async throws -> [String]
    func readChunk(at path: String, offset: Int64, length: Int) async throws -> Data
    func createDirectory(at path: String) async throws
    func createTemporaryFile(at path: String) async throws
    func writeChunk(_ data: Data, to path: String, offset: Int64) async throws
    func replaceItem(at path: String, withTemporaryItemAt temporaryPath: String) async throws
    func removeItem(at path: String) async throws

    func openReadSession(at path: String, startingAt offset: Int64) async throws -> any FileTransferReadSession
    func openWriteSession(at path: String, startingAt offset: Int64) async throws -> any FileTransferWriteSession
}

extension FileTransferEndpoint {
    func openReadSession(at path: String, startingAt offset: Int64) async throws -> any FileTransferReadSession {
        ChunkedTransferReadSession(endpoint: self, path: path, offset: offset)
    }

    func openWriteSession(at path: String, startingAt offset: Int64) async throws -> any FileTransferWriteSession {
        ChunkedTransferWriteSession(endpoint: self, path: path, offset: offset)
    }
}

actor ChunkedTransferReadSession: FileTransferReadSession {
    private let endpoint: any FileTransferEndpoint
    private let path: String
    private var offset: Int64

    init(endpoint: any FileTransferEndpoint, path: String, offset: Int64) {
        self.endpoint = endpoint
        self.path = path
        self.offset = offset
    }

    func readNext(maxLength: Int) async throws -> Data {
        let data = try await endpoint.readChunk(at: path, offset: offset, length: maxLength)
        offset += Int64(data.count)
        return data
    }

    func close() async {}
}

actor ChunkedTransferWriteSession: FileTransferWriteSession {
    private let endpoint: any FileTransferEndpoint
    private let path: String
    private var offset: Int64

    init(endpoint: any FileTransferEndpoint, path: String, offset: Int64) {
        self.endpoint = endpoint
        self.path = path
        self.offset = offset
    }

    func write(_ data: Data) async throws {
        try await endpoint.writeChunk(data, to: path, offset: offset)
        offset += Int64(data.count)
    }

    func finish() async throws {}
    func abort() async {}
}

enum FileTransferEndpointError: LocalizedError, Sendable, Equatable {
    case retryable(String)

    var errorDescription: String? {
        switch self {
        case .retryable(let message): message
        }
    }
}

struct FileTransferRetryableError: Identifiable, Sendable, Equatable {
    let id = UUID()
    let message: String
}

enum FileTransferConflictDecision: Sendable {
    case overwrite
    case skip
    case cancelAll
}

struct FileTransferConflict: Identifiable, Sendable, Equatable {
    let id = UUID()
    let sourcePath: String
    let destinationPath: String
    let sourceKind: FileTransferItemKind
    let destinationKind: FileTransferItemKind
}

enum FileTransferFailureKind: Sendable, Equatable {
    case cycle
    case cleanup
    case operation
}

struct FileTransferFailure: Sendable, Equatable {
    let sourcePath: String
    let destinationPath: String
    let kind: FileTransferFailureKind
    let message: String
}

struct FileTransferSummary: Sendable, Equatable {
    var discoveredItems = 0
    var completedItems = 0
    var skippedItems = 0
    var failedItems = 0
    var cancelledItems = 0
    var totalBytes: Int64 = 0
    var completedBytes: Int64 = 0
    var cancelled = false
    var failures: [FileTransferFailure] = []
}

enum FileTransferState: Sendable, Equatable {
    case idle
    case running
    case waitingForConflict
    case paused
    case cancelling
    case completed
    case failed
}

enum FileTransferPresentation {
    static func canAcceptUploadDrop(
        isRemote: Bool,
        isTransferActive: Bool,
        hasPendingUpload: Bool
    ) -> Bool {
        isRemote && !isTransferActive && !hasPendingUpload
    }

    static func dropDestination(for node: FileNode?, rootPath: String) -> String? {
        guard let node else { return rootPath }
        return node.isExpandableDirectory ? node.path : nil
    }

    static func canDownload(_ node: FileNode, isRemote: Bool) -> Bool {
        isRemote && (node.isExpandableDirectory || !node.isSymlink
            || node.symlinkTargetResolution == .file)
    }
}
