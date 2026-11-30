import XCTest
@testable import Treemux

final class GitDiffServiceTests: XCTestCase {
    func test_parseDiff_detectsAddedHunk() {
        let raw = """
        diff --git a/foo.swift b/foo.swift
        index 1234..5678 100644
        --- a/foo.swift
        +++ b/foo.swift
        @@ -10,3 +10,5 @@ class Foo {
             let a = 1
        +    let b = 2
        +    let c = 3
             let d = 4
        """
        let hunks = LocalGitDiffService.parseDiff(raw)
        XCTAssertEqual(hunks.count, 1)
        XCTAssertEqual(hunks[0].kind, .modified)
        XCTAssertTrue(hunks[0].newLineRange.contains(11))
    }

    func test_parseDiff_handlesMultipleHunks() {
        let raw = """
        @@ -1,2 +1,3 @@
        +new line
         existing
         existing
        @@ -50,3 +51,2 @@
         a
         b
        -removed
        """
        let hunks = LocalGitDiffService.parseDiff(raw)
        XCTAssertEqual(hunks.count, 2)
    }

    func test_parseStatus_classifiesPorcelainCodes() {
        let raw = """
         M Sources/Foo.swift
        ?? Sources/Bar.swift
        A  Sources/Baz.swift
        D  Sources/Old.swift
        """
        let status = LocalGitDiffService.parseStatus(raw)
        XCTAssertEqual(status["Sources/Foo.swift"], .modified)
        XCTAssertEqual(status["Sources/Bar.swift"], .untracked)
        XCTAssertEqual(status["Sources/Baz.swift"], .added)
        XCTAssertEqual(status["Sources/Old.swift"], .deleted)
    }

    func test_parseStatus_handlesRenames() {
        let raw = """
        R  Sources/Old.swift -> Sources/New.swift
        """
        let status = LocalGitDiffService.parseStatus(raw)
        XCTAssertEqual(status["Sources/New.swift"], .renamed(from: "Sources/Old.swift"))
    }

    func test_parseStatus_emptyInput() {
        XCTAssertEqual(LocalGitDiffService.parseStatus(""), [:])
    }

    // MARK: - Process handling

    /// `git status --porcelain` for a tree with more than one pipe buffer of
    /// output (64 KB) must complete. Reading only after `waitUntilExit()`
    /// deadlocked here: git blocked on the full pipe and never exited, which
    /// froze the file tree's status badges for good on a large dirty tree.
    func test_fileStatusCompletesWhenOutputExceedsThePipeBuffer() async throws {
        let fileManager = FileManager.default
        let repository = fileManager.temporaryDirectory
            .appendingPathComponent("treemux-status-\(UUID().uuidString)", isDirectory: true)
        try fileManager.createDirectory(at: repository, withIntermediateDirectories: true)
        defer { try? fileManager.removeItem(at: repository) }

        _ = try await ShellCommandRunner.shell(
            "/usr/bin/git init -q",
            workingDirectory: repository)
        // 2,500 untracked files of ~41 output bytes each: about 100 KB.
        let fileCount = 2_500
        for index in 0..<fileCount {
            let name = String(format: "a-rather-long-untracked-file-name-%06d.txt", index)
            XCTAssertTrue(fileManager.createFile(
                atPath: repository.appendingPathComponent(name).path,
                contents: Data("x".utf8)))
        }

        let status = try await withHardTimeout(seconds: 30) {
            try await LocalGitDiffService().fileStatus(in: repository.path)
        }
        XCTAssertEqual(status.count, fileCount)
        XCTAssertEqual(status["a-rather-long-untracked-file-name-000000.txt"], .untracked)
    }
}

private struct TestTimeoutError: Error {}

/// Fails instead of hanging when `body` never returns. Unlike a task-group
/// race, this does not wait for a `body` that is stuck in an uncancellable
/// call, so a regression of the pipe draining still fails the test on time.
private func withHardTimeout<T: Sendable>(
    seconds: TimeInterval,
    _ body: @escaping @Sendable () async throws -> T
) async throws -> T {
    let once = ResumeOnce<T>()
    return try await withCheckedThrowingContinuation { continuation in
        once.install(continuation)
        Task {
            do {
                once.resume(.success(try await body()))
            } catch {
                once.resume(.failure(error))
            }
        }
        Task {
            try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
            once.resume(.failure(TestTimeoutError()))
        }
    }
}

/// Resumes a continuation exactly once, whichever racing task gets there first.
private final class ResumeOnce<T>: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<T, Error>?

    func install(_ continuation: CheckedContinuation<T, Error>) {
        lock.lock()
        self.continuation = continuation
        lock.unlock()
    }

    func resume(_ result: Result<T, Error>) {
        lock.lock()
        let continuation = self.continuation
        self.continuation = nil
        lock.unlock()
        continuation?.resume(with: result)
    }
}
