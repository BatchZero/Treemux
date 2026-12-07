import Citadel
import Foundation

final class FileBrowserTransferEndpoint: @unchecked Sendable, FileTransferEndpoint {
    private let dataSource: any FileBrowserDataSource

    init(dataSource: any FileBrowserDataSource) {
        self.dataSource = dataSource
    }

    func metadata(at path: String) async throws -> FileTransferMetadata? {
        try await perform { try await dataSource.transferMetadata(path) }
    }

    func children(at path: String) async throws -> [String] {
        try await perform { try await dataSource.transferChildren(path) }
    }

    func readChunk(at path: String, offset: Int64, length: Int) async throws -> Data {
        try await perform { try await dataSource.readTransferChunk(path, offset: offset, length: length) }
    }

    func createDirectory(at path: String) async throws {
        try await perform { try await dataSource.createDirectory(path) }
    }

    func createTemporaryFile(at path: String) async throws {
        try await perform { try await dataSource.createTransferTemporaryFile(path) }
    }

    func writeChunk(_ data: Data, to path: String, offset: Int64) async throws {
        try await perform { try await dataSource.writeTransferChunk(data, to: path, offset: offset) }
    }

    func replaceItem(at path: String, withTemporaryItemAt temporaryPath: String) async throws {
        try await perform {
            try await dataSource.replaceTransferItem(at: path, withTemporaryItemAt: temporaryPath)
        }
    }

    func removeItem(at path: String) async throws {
        try await perform { try await dataSource.removeTransferItem(path) }
    }

    func openReadSession(at path: String, startingAt offset: Int64) async throws -> any FileTransferReadSession {
        if let session = try await perform({
            try await dataSource.openTransferReadSession(path, startingAt: offset)
        }) {
            return ErrorMappingReadSession(inner: session, mapError: Self.mapRetryableError)
        }
        return ChunkedTransferReadSession(endpoint: self, path: path, offset: offset)
    }

    func openWriteSession(at path: String, startingAt offset: Int64) async throws -> any FileTransferWriteSession {
        if let session = try await perform({
            try await dataSource.openTransferWriteSession(path, startingAt: offset)
        }) {
            return ErrorMappingWriteSession(inner: session, mapError: Self.mapRetryableError)
        }
        return ChunkedTransferWriteSession(endpoint: self, path: path, offset: offset)
    }

    private func perform<T>(_ operation: () async throws -> T) async throws -> T {
        do {
            return try await operation()
        } catch {
            throw Self.mapRetryableError(error)
        }
    }

    private static func mapRetryableError(_ error: Error) -> Error {
        if let sftpError = error as? SFTPServiceError {
            switch sftpError {
            case .notConnected, .authenticationFailed, .connectionLost, .commandTimedOut:
                return FileTransferEndpointError.retryable(sftpError.localizedDescription)
            default:
                return sftpError
            }
        }
        if case SFTPError.connectionClosed = error {
            return FileTransferEndpointError.retryable("SFTP connection closed")
        }
        if case SFTPError.errorStatus(let status) = error,
           status.errorCode == .noConnection || status.errorCode == .connectionLost {
            return FileTransferEndpointError.retryable(status.message)
        }
        if error is AuthenticationFailed {
            return FileTransferEndpointError.retryable("SSH authentication failed")
        }
        return error
    }
}

private final class ErrorMappingReadSession: FileTransferReadSession, @unchecked Sendable {
    private let inner: any FileTransferReadSession
    private let mapError: @Sendable (Error) -> Error

    init(inner: any FileTransferReadSession, mapError: @escaping @Sendable (Error) -> Error) {
        self.inner = inner
        self.mapError = mapError
    }

    func readNext(maxLength: Int) async throws -> Data {
        do {
            return try await inner.readNext(maxLength: maxLength)
        } catch {
            throw mapError(error)
        }
    }

    func close() async {
        await inner.close()
    }
}

private final class ErrorMappingWriteSession: FileTransferWriteSession, @unchecked Sendable {
    private let inner: any FileTransferWriteSession
    private let mapError: @Sendable (Error) -> Error

    init(inner: any FileTransferWriteSession, mapError: @escaping @Sendable (Error) -> Error) {
        self.inner = inner
        self.mapError = mapError
    }

    var supportsIncrementalResume: Bool { inner.supportsIncrementalResume }

    func write(_ data: Data) async throws {
        do {
            try await inner.write(data)
        } catch {
            throw mapError(error)
        }
    }

    func finish() async throws {
        do {
            try await inner.finish()
        } catch {
            throw mapError(error)
        }
    }

    func abort() async {
        await inner.abort()
    }
}
