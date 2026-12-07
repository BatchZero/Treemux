//
//  RelayLink.swift
//  treemux-helper
//
//  The local end of an ssh relay (handoff §5 W1 M2): a child process —
//  normally `ssh <host> treemux-helper attach --relay …` — whose stdin and
//  stdout carry the daemon frame protocol. `DaemonSession` treats it as its
//  "PTY": frames read from stdout become session output / events, INPUT /
//  RESIZE / KILL frames are written to stdin. The remote end is
//  `RelayClient.swift`.
//
//  stderr (ssh diagnostics) is appended to `<state>/server/relay-<id>.log`.
//  Foundation's `Process` is used for the pipes; the read end is polled by
//  the session's reader thread, so nothing here blocks the PTY reader.
//

import Foundation

final class RelayLink {
    struct Spec {
        /// Full argv of the relay process (the ssh command with its remote command).
        var command: [String]
        /// nil inherits the daemon's environment.
        var environment: [String: String]?
        var logURL: URL
    }

    enum SpawnError: Error, CustomStringConvertible {
        case emptyCommand
        case runFailed(String)

        var description: String {
            switch self {
            case .emptyCommand: return "relay command is empty"
            case .runFailed(let message): return "relay process failed to start: \(message)"
            }
        }
    }

    let pid: pid_t
    /// stdout of the relay process: frames from the remote server.
    let readFD: Int32
    private let process: Process
    private let stdinHandle: FileHandle
    private let logHandle: FileHandle
    private let writeLock = NSLock()
    private var closed = false

    init(spec: Spec) throws {
        guard let executable = spec.command.first else { throw SpawnError.emptyCommand }
        _ = DaemonLogMaintenance.rotateIfExceeding(
            url: spec.logURL,
            maxBytes: DaemonLogMaintenance.defaultRelayLogMaxBytes
        )
        FileManager.default.createFile(atPath: spec.logURL.path, contents: nil, attributes: [.posixPermissions: 0o600])
        let logFD = open(spec.logURL.path, O_WRONLY | O_APPEND | O_CLOEXEC)
        guard logFD >= 0 else { throw SpawnError.runFailed("cannot open \(spec.logURL.path)") }
        let logHandle = FileHandle(fileDescriptor: logFD, closeOnDealloc: true)

        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = Array(spec.command.dropFirst())
        if let environment = spec.environment { process.environment = environment }
        let input = Pipe()
        let output = Pipe()
        process.standardInput = input
        process.standardOutput = output
        process.standardError = logHandle
        do {
            try process.run()
        } catch {
            try? logHandle.close()
            throw SpawnError.runFailed(error.localizedDescription)
        }
        self.process = process
        self.stdinHandle = input.fileHandleForWriting
        self.logHandle = logHandle
        self.pid = process.processIdentifier
        self.readFD = output.fileHandleForReading.fileDescriptor
    }

    /// Queues one frame for the remote side. Returns false when the link is gone.
    @discardableResult
    func send(_ frame: DaemonFrame) -> Bool {
        send(DaemonFrameCodec.encode(frame))
    }

    @discardableResult
    func send(_ data: Data) -> Bool {
        guard !data.isEmpty else { return true }
        writeLock.lock()
        defer { writeLock.unlock() }
        guard !closed else { return false }
        do {
            try stdinHandle.write(contentsOf: data)
            return true
        } catch {
            return false
        }
    }

    /// Closes our stdin: the remote relay client sees EOF and detaches
    /// (the remote session keeps running).
    func closeStdin() {
        writeLock.lock()
        defer { writeLock.unlock() }
        guard !closed else { return }
        closed = true
        try? stdinHandle.close()
    }

    /// SIGTERM the relay process (ssh), then SIGKILL after `grace` seconds.
    func terminate(grace: TimeInterval) {
        process.terminate()
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + grace) { [pid] in
            kill(pid, SIGKILL)
        }
    }

    /// The child's exit status once it has exited (nil while running).
    var terminationStatus: Int32? {
        process.isRunning ? nil : process.terminationStatus
    }
}
