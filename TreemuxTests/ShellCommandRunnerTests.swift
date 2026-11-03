import XCTest
@testable import Treemux

final class ShellCommandRunnerTests: XCTestCase {

    func testRunEchoCommand() async throws {
        let result = try await ShellCommandRunner.run("/bin/echo", arguments: ["hello"])
        XCTAssertEqual(result.output.trimmingCharacters(in: .whitespacesAndNewlines), "hello")
        XCTAssertEqual(result.exitCode, 0)
    }

    func testRunFailingCommand() async throws {
        let result = try await ShellCommandRunner.run("/usr/bin/false")
        XCTAssertNotEqual(result.exitCode, 0)
    }

    func testRunWithWorkingDirectory() async throws {
        let result = try await ShellCommandRunner.run("/bin/pwd", workingDirectory: URL(fileURLWithPath: "/tmp"))
        XCTAssertTrue(result.output.contains("/tmp") || result.output.contains("/private/tmp"))
    }

    func testShellCommand() async throws {
        let result = try await ShellCommandRunner.shell("echo 'test123'")
        XCTAssertEqual(result.output.trimmingCharacters(in: .whitespacesAndNewlines), "test123")
        XCTAssertEqual(result.exitCode, 0)
    }

    /// Regression: output was read only after exit, so a child writing more
    /// than one pipe buffer (64 KB) blocked forever and the call never
    /// returned. A 235 KB remote `git status` froze the remote sidebar
    /// refresh this way.
    func testOutputLargerThanPipeBufferIsReturnedInFull() async throws {
        let result = try await ShellCommandRunner.run(
            "/bin/sh",
            arguments: ["-c", "seq 1 200000"],
            timeout: 20
        )
        XCTAssertEqual(result.exitCode, 0)
        let lines = result.output.split(separator: "\n")
        XCTAssertEqual(lines.count, 200_000)
        XCTAssertEqual(lines.first, "1")
        XCTAssertEqual(lines.last, "200000")
    }

    func testLargeOutputOnBothStreamsIsReturnedInFull() async throws {
        let result = try await ShellCommandRunner.run(
            "/bin/sh",
            arguments: ["-c", "(yes a | head -c 300000) & (yes b | head -c 300000 1>&2); wait"],
            timeout: 20
        )
        XCTAssertEqual(result.exitCode, 0)
        XCTAssertEqual(result.output.utf8.count, 300_000)
        XCTAssertEqual(result.errorOutput.utf8.count, 300_000)
        XCTAssertTrue(result.output.allSatisfy { $0 == "a" || $0 == "\n" })
        XCTAssertTrue(result.errorOutput.allSatisfy { $0 == "b" || $0 == "\n" })
    }

    func testNonZeroExitKeepsBothStreams() async throws {
        let result = try await ShellCommandRunner.shell("echo out; echo err 1>&2; exit 7")
        XCTAssertEqual(result.exitCode, 7)
        XCTAssertEqual(result.output, "out\n")
        XCTAssertEqual(result.errorOutput, "err\n")
    }

    func testTimeoutTerminatesTheChildAndThrows() async throws {
        let start = Date()
        do {
            _ = try await ShellCommandRunner.run("/bin/sleep", arguments: ["30"], timeout: 0.3)
            XCTFail("expected a timeout")
        } catch let error as ShellCommandError {
            XCTAssertEqual(error, .timedOut(0.3))
        }
        XCTAssertLessThan(Date().timeIntervalSince(start), 10)
    }

    func testTimeoutDoesNotAffectACommandThatFinishesInTime() async throws {
        let result = try await ShellCommandRunner.run("/bin/echo", arguments: ["hi"], timeout: 10)
        XCTAssertEqual(result.output, "hi\n")
        XCTAssertEqual(result.exitCode, 0)
    }

    func testLaunchFailureThrows() async {
        do {
            _ = try await ShellCommandRunner.run("/nonexistent/treemux-binary", timeout: 5)
            XCTFail("expected a launch error")
        } catch {
            XCTAssertFalse(error is ShellCommandError)
        }
    }

    func testConcurrentRunsKeepTheirOwnOutput() async throws {
        let allMatch = try await withThrowingTaskGroup(of: Bool.self) { group in
            for index in 0..<50 {
                group.addTask {
                    let result = try await ShellCommandRunner.shell("printf 'out-\(index)'; printf 'err-\(index)' 1>&2")
                    return result.output == "out-\(index)" && result.errorOutput == "err-\(index)"
                }
            }
            var matches: [Bool] = []
            for try await match in group { matches.append(match) }
            return matches.count == 50 && matches.allSatisfy { $0 }
        }
        XCTAssertTrue(allMatch)
    }
}
