//
//  main.swift
//  treemux-helper
//
//  Entry point of the session daemon helper. One binary, several subcommands:
//
//    treemux-helper server [--state-dir <dir>] [--debug] [--idle-minutes N]
//                          [--log-mib M] [--app-version V]
//    treemux-helper server install <ssh-target> [-i <identity>] [-p <port>]
//                          [--binaries-dir <dir>] [--app-version <v>]
//                          install / upgrade Treemux Server on a remote host
//    treemux-helper server uninstall <ssh-target> [...]   remove it
//    treemux-helper attach <sessionID> [...]          (see AttachClient.swift)
//    treemux-helper attach <sessionID> --relay [--spawn <base64>] [...]
//                          remote end of an ssh relay (see RelayClient.swift)
//    treemux-helper list   [...]                      SESSIONS JSON on stdout
//    treemux-helper kill   <sessionID> [...]
//    treemux-helper stop   [--if-idle] [...]        shut the daemon down (only if idle)
//    treemux-helper ping   [...]
//    treemux-helper spawn  [--exec <path>] [--arg <v>]... [--env K=V]...
//                          [--cwd <dir>] [--rows R] [--cols C] [--name <n>]
//    treemux-helper --version | --help
//
//  Exit codes: 0 success; 1 runtime / connection failure; 2 usage error;
//  3 (server) another daemon holds the lock.
//

#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#else
import Musl
#endif
import Foundation

// MARK: - Entry

let helper = HelperCLI()
exit(helper.run(arguments: Array(CommandLine.arguments.dropFirst())))

// MARK: - Implementation

struct UsageError: Error, CustomStringConvertible {
    let description: String
}

/// Parsed command line: option values in order of appearance, flags, positionals.
struct ParsedOptions {
    var values: [String: [String]] = [:]
    var flags: Set<String> = []
    var positionals: [String] = []

    func value(_ name: String) -> String? { values[name]?.last }
    func int(_ name: String) -> Int? { value(name).flatMap { Int($0) } }
    func has(_ flag: String) -> Bool { flags.contains(flag) }
}

final class HelperCLI {
    struct GlobalOptions {
        var appVersion: String
        var debug: Bool
        var stateDirectory: URL
    }

    private struct Usage {
        static let text = """
        treemux-helper - session daemon for Treemux

        usage: treemux-helper <command> [options]

        commands:
          server   [--state-dir <dir>] [--debug] [--idle-minutes N] [--log-mib M] [--app-version V]
                   run the daemon that owns the PTYs (exits by itself when idle)
          server   install <ssh-target> [-i <identity>] [-p <port>] [--binaries-dir <dir>] [--app-version <v>]
          server   uninstall <ssh-target> [...]
                   install / upgrade / remove Treemux Server on a remote Linux host
          attach   <sessionID> [--state-dir <dir>] [--debug] [--socket <path>]
                   byte pump libghostty runs inside its own PTY
          attach   <sessionID> --relay [--spawn <base64>] [--state-dir <dir>] [...]
                   frame pump over stdio: the remote end of an ssh relay
          list     [--state-dir <dir>] [--debug] [--socket <path>]
                   print the daemon's sessions as JSON
          kill     <sessionID> [...]
                   terminate a session (SIGHUP, then SIGKILL after 2 s)
          stop     [--if-idle] [...]
                   shut the daemon down; with --if-idle only when no session is alive
                   and no other client is connected (exit 1 otherwise)
          ping     [...]
                   check that the daemon answers
          spawn    [--exec <path>] [--arg <v>]... [--env K=V]... [--cwd <dir>]
                   [--rows R] [--cols C] [--name <displayName>]
                   [--backend-json <DaemonSpawnBackend JSON>] [--session <id>] [...]
                   create a session and print SPAWNED as JSON (`--backend-json`
                   replaces --exec/--arg/... and is how ssh-relay sessions are
                   expressed; --session picks the id, which must equal the
                   `--session` inside the relay command)
          send     <sessionID> <text> [--newline] [...]
                   type text into a session (\\n, \\t, \\e, \\xNN escapes are decoded)
          events   [--session <id>] [--count N] [--timeout S] [...]
                   print daemon events as JSON lines (program status, exits, ...)
          wait     <sessionID> --state <idle|working|blocked|done|error> [--timeout S] [...]
                   block until the session's program reports that state; exit 1 on timeout
          --version | --help

        options:
          --state-dir <dir>   state directory (default ~/.treemux, ~/.treemux-debug with --debug)
          --debug             use the debug state directory; verbose logging
          --socket <path>     connect to this socket instead of <state-dir>/server/treemux.sock
          --app-version <v>   version reported in handshakes (default $TREEMUX_APP_VERSION or "dev")
        """
    }

    private static let valueOptions: Set<String> = [
        "state-dir", "app-version", "socket", "idle-minutes", "log-mib",
        "exec", "arg", "env", "cwd", "rows", "cols", "name", "backend-json",
        "session", "replaces", "count", "timeout", "state", "spawn", "binaries-dir",
    ]
    private static let flagOptions: Set<String> = ["debug", "help", "version", "newline", "relay", "if-idle"]

    private let environment: [String: String]
    private let stdout = FileHandle.standardOutput
    private let stderrHandle = FileHandle.standardError

    init(environment: [String: String] = ProcessInfo.processInfo.environment) {
        self.environment = environment
    }

    // MARK: - Dispatch

    func run(arguments: [String]) -> Int32 {
        let parsed: ParsedOptions
        do {
            parsed = try Self.parse(arguments)
        } catch let error as UsageError {
            stderr("treemux-helper: \(error.description)")
            return 2
        } catch {
            stderr("treemux-helper: \(error.localizedDescription)")
            return 2
        }

        if parsed.has("help") {
            print(Usage.text)
            return 0
        }
        let global = globalOptions(parsed)
        if parsed.has("version") {
            print("treemux-helper \(global.appVersion) (protocol \(DaemonProtocol.version))")
            return 0
        }
        guard let command = parsed.positionals.first else {
            print(Usage.text)
            return 2
        }
        let rest = Array(parsed.positionals.dropFirst())

        switch command {
        case "server":
            return runServer(parsed, global: global)
        case "attach":
            guard let sessionID = rest.first else {
                stderr("treemux-helper: attach needs a session ID")
                return 2
            }
            return runAttach(sessionID: sessionID, parsed: parsed, global: global)
        case "list":
            return runList(parsed, global: global)
        case "kill":
            guard let sessionID = rest.first, let id = UUID(uuidString: sessionID) else {
                stderr("treemux-helper: kill needs a session ID")
                return 2
            }
            return runKill(id, parsed: parsed, global: global)
        case "stop":
            return runStop(parsed, global: global)
        case "ping":
            return runPing(parsed, global: global)
        case "spawn":
            return runSpawn(parsed, global: global)
        case "send":
            guard rest.count >= 2, let id = UUID(uuidString: rest[0]) else {
                stderr("treemux-helper: send needs a session ID and text")
                return 2
            }
            return runSend(id, text: rest[1], parsed: parsed, global: global)
        case "events":
            return runEvents(parsed, global: global)
        case "wait":
            guard let sessionID = rest.first, let id = UUID(uuidString: sessionID) else {
                stderr("treemux-helper: wait needs a session ID")
                return 2
            }
            return runWait(id, parsed: parsed, global: global)
        default:
            stderr("treemux-helper: unknown command \(command)")
            print(Usage.text)
            return 2
        }
    }

    // MARK: - Options

    private static func parse(_ arguments: [String]) throws -> ParsedOptions {
        var result = ParsedOptions()
        var index = 0
        while index < arguments.count {
            let token = arguments[index]
            if token.hasPrefix("--"), token.count > 2 {
                let name = String(token.dropFirst(2))
                if valueOptions.contains(name) {
                    index += 1
                    guard index < arguments.count else { throw UsageError(description: "\(token) needs a value") }
                    result.values[name, default: []].append(arguments[index])
                } else if flagOptions.contains(name) {
                    result.flags.insert(name)
                } else {
                    throw UsageError(description: "unknown option \(token)")
                }
            } else {
                result.positionals.append(token)
            }
            index += 1
        }
        return result
    }

    private func globalOptions(_ parsed: ParsedOptions) -> GlobalOptions {
        let debug = parsed.has("debug")
        let directory: URL
        if let path = parsed.value("state-dir"), !path.isEmpty {
            directory = URL(fileURLWithPath: path, isDirectory: true)
        } else {
            directory = DaemonPaths.defaultStateDirectory(debug: debug)
        }
        let version = parsed.value("app-version")
            ?? environment["TREEMUX_APP_VERSION"].flatMap { $0.isEmpty ? nil : $0 }
            ?? "dev"
        return GlobalOptions(appVersion: version, debug: debug, stateDirectory: directory)
    }

    private func socketPath(_ parsed: ParsedOptions, global: GlobalOptions) -> String {
        parsed.value("socket") ?? DaemonPaths.socketURL(stateDirectory: global.stateDirectory).path
    }

    // MARK: - server

    private func runServer(_ parsed: ParsedOptions, global: GlobalOptions) -> Int32 {
        let rest = parsed.positionals.dropFirst()
        if let sub = rest.first, sub == "install" || sub == "uninstall" {
            var options = ServerInstaller.Options(
                target: "", port: nil, identityFile: nil,
                binariesDirectory: parsed.value("binaries-dir"),
                appVersion: parsed.value("app-version") ?? global.appVersion,
                uninstall: sub == "uninstall"
            )
            var tokens = Array(rest.dropFirst())
            while let token = tokens.first {
                tokens.removeFirst()
                switch token {
                case "-i", "-p":
                    guard let value = tokens.first else {
                        stderr("treemux-helper server \(sub): \(token) needs a value")
                        return 2
                    }
                    tokens.removeFirst()
                    if token == "-i" { options.identityFile = value } else { options.port = Int(value) }
                default:
                    if options.target.isEmpty { options.target = token } else {
                        stderr("treemux-helper server \(sub): unexpected argument \(token)")
                        return 2
                    }
                }
            }
            guard !options.target.isEmpty else {
                stderr("treemux-helper server \(sub): needs an ssh target")
                return 2
            }
            return ServerInstaller.run(options)
        }
        DaemonLog.isDebug = global.debug
        var configuration = DaemonConfiguration(stateDirectory: global.stateDirectory)
        configuration.appVersion = global.appVersion
        configuration.idleMinutes = parsed.int("idle-minutes") ?? 10
        configuration.logMiB = max(1, parsed.int("log-mib") ?? 16)
        if environment["TREEMUX_SERVER"] == nil {
            DaemonLog.debug("started by hand (TREEMUX_SERVER not set); stderr is the log")
        }
        let server = DaemonServer(configuration: configuration)
        return server.run()
    }

    // MARK: - attach

    private func runAttach(sessionID: String, parsed: ParsedOptions, global: GlobalOptions) -> Int32 {
        var arguments = [sessionID]
        if parsed.has("relay") { arguments.append("--relay") }
        if let spawn = parsed.value("spawn") { arguments += ["--spawn", spawn] }
        if global.debug { arguments.append("--debug") }
        if let path = parsed.value("state-dir"), !path.isEmpty {
            arguments += ["--state-dir", path]
        }
        if let socket = parsed.value("socket") {
            arguments += ["--socket", socket]
        }
        if parsed.has("relay") {
            return RelayClient.run(arguments: arguments)
        }
        if environment["TREEMUX_APP_VERSION"] == nil {
            setenv("TREEMUX_APP_VERSION", global.appVersion, 0)
        }
        return AttachClient.run(arguments: arguments)
    }

    // MARK: - list / kill / ping / spawn

    private func connect(_ parsed: ParsedOptions, global: GlobalOptions) throws -> CLIClient {
        let client = CLIClient(options: CLIClient.Options(
            socketPath: socketPath(parsed, global: global),
            client: "cli",
            clientVersion: global.appVersion
        ))
        do {
            _ = try client.connect()
        } catch let error as CLIClient.ClientError {
            throw error
        } catch {
            throw CLIClient.ClientError.closed
        }
        return client
    }

    private func runList(_ parsed: ParsedOptions, global: GlobalOptions) -> Int32 {
        do {
            let client = try connect(parsed, global: global)
            defer { client.close() }
            let frame = try client.request(DaemonFrame(type: .list, payload: (try? DaemonMessageCoding.encode(ListMessage())) ?? Data()), expecting: [.sessions])
            let sessions = try DaemonMessageCoding.decode(SessionsMessage.self, from: frame.payload)
            CLIOutput.printJSON(sessions)
            return 0
        } catch {
            stderr("treemux-helper list: \(describe(error))")
            return 1
        }
    }

    private func runKill(_ id: UUID, parsed: ParsedOptions, global: GlobalOptions) -> Int32 {
        do {
            let client = try connect(parsed, global: global)
            defer { client.close() }
            _ = try client.request(DaemonFrame(type: .kill, payload: (try? DaemonMessageCoding.encode(KillMessage(sessionID: id))) ?? Data()), expecting: [.pong])
            return 0
        } catch {
            stderr("treemux-helper kill: \(describe(error))")
            return 1
        }
    }

    /// `stop [--if-idle]`: the daemon answers PONG and exits, or refuses an
    /// idle stop with `in_use` (exit 1) and keeps running.
    private func runStop(_ parsed: ParsedOptions, global: GlobalOptions) -> Int32 {
        do {
            let client = try connect(parsed, global: global)
            defer { client.close() }
            let message = StopMessage(ifIdle: parsed.has("if-idle"))
            _ = try client.request(DaemonFrame(type: .stop, payload: (try? DaemonMessageCoding.encode(message)) ?? Data()), expecting: [.pong])
            return 0
        } catch {
            stderr("treemux-helper stop: \(describe(error))")
            return 1
        }
    }

    private func runPing(_ parsed: ParsedOptions, global: GlobalOptions) -> Int32 {
        do {
            let client = try connect(parsed, global: global)
            defer { client.close() }
            _ = try client.request(DaemonFrame(type: .ping, payload: (try? DaemonMessageCoding.encode(PingMessage())) ?? Data()), expecting: [.pong])
            print("pong \(client.ack?.serverVersion ?? "?")")
            return 0
        } catch {
            stderr("treemux-helper ping: \(describe(error))")
            return 1
        }
    }

    private func runSend(_ id: UUID, text: String, parsed: ParsedOptions, global: GlobalOptions) -> Int32 {
        do {
            let client = try connect(parsed, global: global)
            defer { client.close() }
            var payload = Self.decodeEscapes(text)
            if parsed.has("newline") { payload += Data([0x0A]) }
            try client.send(DaemonFrame(type: .input, payload: payload))
            return 0
        } catch {
            stderr("treemux-helper send: \(describe(error))")
            return 1
        }
    }

    /// Decodes the usual shell-style escapes so agents can type Enter / ESC.
    static func decodeEscapes(_ text: String) -> Data {
        var output = Data()
        let bytes = Array(text.utf8)
        var index = 0
        while index < bytes.count {
            let byte = bytes[index]
            guard byte == 0x5C, index + 1 < bytes.count else {
                output.append(byte)
                index += 1
                continue
            }
            let next = bytes[index + 1]
            switch next {
            case 0x6E: output.append(0x0A); index += 2            // \n
            case 0x72: output.append(0x0D); index += 2            // \r
            case 0x74: output.append(0x09); index += 2            // \t
            case 0x65: output.append(0x1B); index += 2            // \e
            case 0x5C: output.append(0x5C); index += 2            // \\
            case 0x78:                                           // \xNN
                if index + 3 < bytes.count,
                   let value = UInt8(String(decoding: bytes[(index + 2)...(index + 3)], as: UTF8.self), radix: 16) {
                    output.append(value)
                    index += 4
                } else {
                    output.append(byte)
                    index += 1
                }
            default:
                output.append(byte)
                index += 1
            }
        }
        return output
    }

    private func runEvents(_ parsed: ParsedOptions, global: GlobalOptions) -> Int32 {
        let filter = parsed.value("session").flatMap(UUID.init(uuidString:))
        let limit = parsed.value("count").flatMap(Int.init) ?? Int.max
        let window = parsed.value("timeout").flatMap(Double.init) ?? 3600
        do {
            let client = try connect(parsed, global: global)
            defer { client.close() }
            var printed = 0
            let deadline = Date().addingTimeInterval(window)
            while printed < limit, Date() < deadline {
                let frame: DaemonFrame
                do {
                    frame = try client.receiveNext(within: min(1, max(0.05, deadline.timeIntervalSinceNow)))
                } catch CLIClient.ClientError.timeout {
                    continue
                }
                guard frame.type == .event,
                      let event = try? DaemonMessageCoding.decode(DaemonEventMessage.self, from: frame.payload) else { continue }
                if let filter, event.sessionID != filter { continue }
                CLIOutput.printJSONLine(event)
                printed += 1
            }
            return 0
        } catch CLIClient.ClientError.timeout {
            return 0
        } catch {
            stderr("treemux-helper events: \(describe(error))")
            return 1
        }
    }

    private func runWait(_ id: UUID, parsed: ParsedOptions, global: GlobalOptions) -> Int32 {
        guard let stateName = parsed.value("state"), let expected = AgentState(rawValue: stateName) else {
            stderr("treemux-helper wait: --state must be one of idle|working|blocked|done|error")
            return 2
        }
        let window = parsed.value("timeout").flatMap(Double.init) ?? 3600
        do {
            let client = try connect(parsed, global: global)
            defer { client.close() }
            // Fast path: the current snapshot already satisfies the wait.
            let frame = try client.request(DaemonFrame(type: .list, payload: (try? DaemonMessageCoding.encode(ListMessage())) ?? Data()), expecting: [.sessions])
            if let sessions = try? DaemonMessageCoding.decode(SessionsMessage.self, from: frame.payload),
               let summary = sessions.sessions.first(where: { $0.sessionID == id }),
               let root = summary.programStatus?.records.first, root.state == expected {
                CLIOutput.printJSON(summary)
                return 0
            }
            let deadline = Date().addingTimeInterval(window)
            while Date() < deadline {
                let frame: DaemonFrame
                do {
                    frame = try client.receiveNext(within: min(1, max(0.05, deadline.timeIntervalSinceNow)))
                } catch CLIClient.ClientError.timeout {
                    continue
                }
                guard frame.type == .event,
                      let event = try? DaemonMessageCoding.decode(DaemonEventMessage.self, from: frame.payload),
                      event.sessionID == id else { continue }
                if event.type == .exited {
                    stderr("treemux-helper wait: session exited (code \(event.exitCode.map(String.init) ?? "?"))")
                    return 1
                }
                if event.type == .programStatus, event.state == expected.rawValue {
                    CLIOutput.printJSONLine(event)
                    return 0
                }
            }
            stderr("treemux-helper wait: timed out after \(Int(window)) s waiting for \(expected.rawValue)")
            return 1
        } catch {
            stderr("treemux-helper wait: \(describe(error))")
            return 1
        }
    }

    private func runSpawn(_ parsed: ParsedOptions, global: GlobalOptions) -> Int32 {
        do {
            let backend = try Self.spawnBackend(parsed, environment: environment)
            let client = try connect(parsed, global: global)
            defer { client.close() }
            let message = SpawnMessage(
                sessionID: parsed.value("session").flatMap(UUID.init(uuidString:)),
                backend: backend,
                binding: nil,
                rows: UInt16(clamping: max(1, parsed.int("rows") ?? 24)),
                cols: UInt16(clamping: max(1, parsed.int("cols") ?? 80)),
                replacesSessionID: parsed.value("replaces").flatMap(UUID.init(uuidString:))
            )
            let frame = try client.request(DaemonFrame(type: .spawn, payload: try DaemonMessageCoding.encode(message)), expecting: [.spawned])
            let spawned = try DaemonMessageCoding.decode(SpawnedMessage.self, from: frame.payload)
            CLIOutput.printJSON(spawned)
            return 0
        } catch {
            stderr("treemux-helper spawn: \(describe(error))")
            return 1
        }
    }

    /// `--exec` defaults to the user's login shell; the environment is the
    /// caller's (the daemon drops TMUX / STY / ZELLIJ*) plus `--env` overrides.
    /// `--backend-json` replaces all of that with a complete backend record
    /// (relay transports are easier to express as JSON than as flags).
    static func spawnBackend(_ parsed: ParsedOptions, environment: [String: String]) throws -> DaemonSpawnBackend {
        if let json = parsed.value("backend-json") {
            guard let backend = try? JSONDecoder().decode(DaemonSpawnBackend.self, from: Data(json.utf8)) else {
                throw UsageError(description: "--backend-json must be a DaemonSpawnBackend JSON object")
            }
            return backend
        }
        let executable: String
        var arguments: [String] = []
        if let exec = parsed.value("exec") {
            executable = exec
            arguments = parsed.values["arg"] ?? []
        } else {
            executable = environment["SHELL"].flatMap { $0.isEmpty ? nil : $0 } ?? "/bin/zsh"
            arguments = ["-l"]
        }
        var environment = environment
        for entry in parsed.values["env"] ?? [] {
            guard let equals = entry.firstIndex(of: "="), equals != entry.startIndex else {
                throw UsageError(description: "--env expects KEY=VALUE, got \(entry)")
            }
            environment[String(entry[..<equals])] = String(entry[entry.index(after: equals)...])
        }
        let name = parsed.value("name").flatMap { $0.isEmpty ? nil : $0 }
            ?? executable.split(separator: "/").last.map(String.init)
            ?? executable
        return DaemonSpawnBackend(
            executable: executable,
            arguments: arguments,
            environment: environment,
            workingDirectory: parsed.value("cwd") ?? FileManager.default.currentDirectoryPath,
            displayName: name
        )
    }

    // MARK: - Output

    private func describe(_ error: Error) -> String {
        if let clientError = error as? CLIClient.ClientError { return clientError.description }
        if let usage = error as? UsageError { return usage.description }
        return error.localizedDescription
    }

    private func print(_ text: String) {
        stdout.write(Data((text + "\n").utf8))
    }

    private func stderr(_ text: String) {
        stderrHandle.write(Data((text + "\n").utf8))
    }
}
