import Foundation

/// Raw binary result of running a subprocess.
struct RawCommandResult: Sendable {
    let output: Data
    let errorOutput: Data
    let exitCode: Int32
}

/// Result of running a shell command, containing stdout, stderr, and exit code.
struct CommandResult: Sendable {
    let output: String
    let errorOutput: String
    let exitCode: Int32
}

/// Errors thrown by `ShellCommandRunner` itself. A non-zero exit status is
/// not an error; it is reported through `CommandResult.exitCode`.
enum ShellCommandError: Error, LocalizedError, Equatable {
    /// The child was still running when the timeout expired and was terminated.
    case timedOut(TimeInterval)

    var errorDescription: String? {
        switch self {
        case .timedOut(let seconds):
            return String(localized: "Command timed out after \(Int(seconds)) seconds", bundle: L10n.bundle)
        }
    }
}

/// A utility for running shell commands as subprocesses.
enum ShellCommandRunner {

    /// Run an executable at the given path with optional arguments, working directory,
    /// environment, stdin payload, and timeout, returning raw stdout/stderr bytes.
    ///
    /// stdout and stderr are drained while the child runs, and the result is
    /// returned once the child has exited and both streams reached EOF.
    static func runRaw(
        _ command: String,
        arguments: [String] = [],
        workingDirectory: URL? = nil,
        environment: [String: String]? = nil,
        stdin: Data? = nil,
        timeout: TimeInterval? = nil
    ) async throws -> RawCommandResult {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: command)
        process.arguments = arguments

        if let workingDirectory {
            process.currentDirectoryURL = workingDirectory
        }

        if let environment {
            var env = ProcessInfo.processInfo.environment
            env.merge(environment) { _, new in new }
            process.environment = env
        }

        return try await runRaw(process, stdin: stdin, timeout: timeout)
    }

    /// Run a pre-configured `Process` instance, draining stdout/stderr incrementally
    /// and optionally writing `stdin` off the cooperative thread pool.
    static func runRaw(
        _ process: Process,
        stdin: Data? = nil,
        timeout: TimeInterval? = nil
    ) async throws -> RawCommandResult {
        let stdoutPipe = Pipe()
        let stderrPipe = Pipe()
        process.standardOutput = stdoutPipe
        process.standardError = stderrPipe

        let stdinPipe: Pipe?
        if stdin != nil {
            let pipe = Pipe()
            process.standardInput = pipe
            stdinPipe = pipe
        } else {
            stdinPipe = nil
        }

        return try await withCheckedThrowingContinuation { continuation in
            ProcessRun(
                process: process,
                stdout: stdoutPipe.fileHandleForReading,
                stderr: stderrPipe.fileHandleForReading,
                stdinPipe: stdinPipe,
                stdinData: stdin,
                continuation: continuation
            ).start(timeout: timeout)
        }
    }

    /// Run an executable at the given path with optional arguments, working directory, and environment.
    ///
    /// stdout and stderr are drained while the child runs, and the result is
    /// returned once the child has exited and both streams reached EOF. A
    /// pipe buffers only 64 KB, so reading after exit (the previous approach)
    /// deadlocked as soon as a child wrote more than that: the child blocked
    /// on write and never exited. `git status --porcelain` on a large remote
    /// repository hit this and froze every later remote sidebar refresh.
    ///
    /// - Parameter timeout: When set, a child still running after this many
    ///   seconds is terminated and `ShellCommandError.timedOut` is thrown.
    static func run(
        _ command: String,
        arguments: [String] = [],
        workingDirectory: URL? = nil,
        environment: [String: String]? = nil,
        stdin: Data? = nil,
        timeout: TimeInterval? = nil
    ) async throws -> CommandResult {
        let raw = try await runRaw(
            command,
            arguments: arguments,
            workingDirectory: workingDirectory,
            environment: environment,
            stdin: stdin,
            timeout: timeout
        )
        return CommandResult(
            output: String(data: raw.output, encoding: .utf8) ?? "",
            errorOutput: String(data: raw.errorOutput, encoding: .utf8) ?? "",
            exitCode: raw.exitCode
        )
    }

    /// Run a shell command string via /bin/sh -c.
    static func shell(
        _ command: String,
        workingDirectory: URL? = nil
    ) async throws -> CommandResult {
        try await run("/bin/sh", arguments: ["-c", command], workingDirectory: workingDirectory)
    }
}

/// Drives one child process to completion. Three callbacks race on
/// Foundation's queues (stdout EOF, stderr EOF, process exit), plus the
/// optional timeout and a launch failure; the continuation is resumed exactly
/// once. The run keeps itself alive through the handlers it installs and
/// drops the process, its output and the timeout as soon as it resolves.
private final class ProcessRun: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<RawCommandResult, Error>?
    private var process: Process?
    private let stdoutHandle: FileHandle
    private let stderrHandle: FileHandle
    private let stdinPipe: Pipe?
    private let stdinData: Data?
    private var output = Data()
    private var errorOutput = Data()
    private var openStreams = 2
    private var exitCode: Int32?
    private var timeoutItem: DispatchWorkItem?

    init(
        process: Process,
        stdout: FileHandle,
        stderr: FileHandle,
        stdinPipe: Pipe?,
        stdinData: Data?,
        continuation: CheckedContinuation<RawCommandResult, Error>
    ) {
        self.process = process
        self.stdoutHandle = stdout
        self.stderrHandle = stderr
        self.stdinPipe = stdinPipe
        self.stdinData = stdinData
        self.continuation = continuation
    }

    func start(timeout: TimeInterval?) {
        guard let process else { return }

        // Each pipe is read only by its own handler, so the chunks of one
        // stream are appended in order. An empty read means EOF.
        stdoutHandle.readabilityHandler = { [self] handle in
            let chunk = handle.availableData
            if chunk.isEmpty {
                handle.readabilityHandler = nil
                streamClosed()
            } else {
                append(chunk, toErrorOutput: false)
            }
        }
        stderrHandle.readabilityHandler = { [self] handle in
            let chunk = handle.availableData
            if chunk.isEmpty {
                handle.readabilityHandler = nil
                streamClosed()
            } else {
                append(chunk, toErrorOutput: true)
            }
        }
        process.terminationHandler = { [self] proc in
            processExited(proc.terminationStatus)
        }

        do {
            try process.run()
        } catch {
            fail(error, terminatingProcess: false)
            return
        }

        if let stdinData, let stdinPipe {
            let writeHandle = stdinPipe.fileHandleForWriting
            _ = fcntl(writeHandle.fileDescriptor, F_SETNOSIGPIPE, 1)
            DispatchQueue.global(qos: .userInitiated).async {
                try? writeHandle.write(contentsOf: stdinData)
                try? writeHandle.close()
            }
        }

        // Armed only after launch: a timeout firing before `run()` would
        // resolve the call and then leave the child running unsupervised.
        if let timeout {
            let item = DispatchWorkItem { [weak self] in
                self?.fail(ShellCommandError.timedOut(timeout), terminatingProcess: true)
            }
            lock.lock()
            let unresolved = continuation != nil
            if unresolved { timeoutItem = item }
            lock.unlock()
            if unresolved {
                DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + timeout, execute: item)
            }
        }
    }

    private func append(_ chunk: Data, toErrorOutput: Bool) {
        lock.lock()
        if toErrorOutput {
            errorOutput.append(chunk)
        } else {
            output.append(chunk)
        }
        lock.unlock()
    }

    private func streamClosed() {
        lock.lock()
        openStreams -= 1
        resolveIfFinishedLocked()
    }

    private func processExited(_ status: Int32) {
        lock.lock()
        exitCode = status
        resolveIfFinishedLocked()
    }

    /// Called with `lock` held; always releases it.
    private func resolveIfFinishedLocked() {
        guard openStreams == 0, let exitCode, let continuation = takeContinuationLocked() else {
            lock.unlock()
            return
        }
        let stdout = output
        let stderr = errorOutput
        output = Data()
        errorOutput = Data()
        lock.unlock()
        continuation.resume(returning: RawCommandResult(
            output: stdout,
            errorOutput: stderr,
            exitCode: exitCode
        ))
    }

    private func fail(_ error: Error, terminatingProcess: Bool) {
        lock.lock()
        let process = self.process
        guard let continuation = takeContinuationLocked() else {
            lock.unlock()
            return
        }
        output = Data()
        errorOutput = Data()
        lock.unlock()
        stdoutHandle.readabilityHandler = nil
        stderrHandle.readabilityHandler = nil
        if terminatingProcess, let process, process.isRunning {
            process.terminate()
        }
        continuation.resume(throwing: error)
    }

    /// Hands out the continuation once and releases what the run retained.
    /// Must be called with `lock` held.
    private func takeContinuationLocked() -> CheckedContinuation<RawCommandResult, Error>? {
        guard let continuation else { return nil }
        self.continuation = nil
        process = nil
        timeoutItem?.cancel()
        timeoutItem = nil
        return continuation
    }
}
