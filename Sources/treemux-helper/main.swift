//
//  main.swift
//  treemux-helper
//
//  Entry point of the session daemon helper. One binary, several subcommands:
//
//    treemux-helper server [--state-dir <dir>] [--debug] [--idle-minutes N]
//                          [--log-mib M] [--app-version V]
//    treemux-helper attach <sessionID> [...]          (see AttachClient.swift)
//    treemux-helper list   [...]                      SESSIONS JSON on stdout
//    treemux-helper kill   <sessionID> [...]
//    treemux-helper ping   [...]
//    treemux-helper spawn  [--exec <path>] [--arg <v>]... [--env K=V]...
//                          [--cwd <dir>] [--rows R] [--cols C] [--name <n>]
//    treemux-helper --version | --help
//
//  Exit codes: 0 success; 1 runtime / connection failure; 2 usage error;
//  3 (server) another daemon holds the lock.
//

import Darwin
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
          attach   <sessionID> [--state-dir <dir>] [--debug] [--socket <path>]
                   byte pump libghostty runs inside its own PTY
          list     [--state-dir <dir>] [--debug] [--socket <path>]
                   print the daemon's sessions as JSON
          kill     <sessionID> [...]
                   terminate a session (SIGHUP, then SIGKILL after 2 s)
          ping     [...]
                   check that the daemon answers
          spawn    [--exec <path>] [--arg <v>]... [--env K=V]... [--cwd <dir>]
                   [--rows R] [--cols C] [--name <displayName>] [...]
                   create a session and print SPAWNED as JSON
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
        "exec", "arg", "env", "cwd", "rows", "cols", "name",
    ]
    private static let flagOptions: Set<String> = ["debug", "help", "version"]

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
        case "ping":
            return runPing(parsed, global: global)
        case "spawn":
            return runSpawn(parsed, global: global)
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
        if global.debug { arguments.append("--debug") }
        if let path = parsed.value("state-dir"), !path.isEmpty {
            arguments += ["--state-dir", path]
        }
        if let socket = parsed.value("socket") {
            arguments += ["--socket", socket]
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

    private func runSpawn(_ parsed: ParsedOptions, global: GlobalOptions) -> Int32 {
        do {
            let backend = try spawnBackend(parsed)
            let client = try connect(parsed, global: global)
            defer { client.close() }
            let message = SpawnMessage(
                sessionID: nil,
                backend: backend,
                binding: nil,
                rows: UInt16(clamping: max(1, parsed.int("rows") ?? 24)),
                cols: UInt16(clamping: max(1, parsed.int("cols") ?? 80))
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
    private func spawnBackend(_ parsed: ParsedOptions) throws -> DaemonSpawnBackend {
        let executable: String
        var arguments: [String] = []
        if let exec = parsed.value("exec") {
            executable = exec
            arguments = parsed.values["arg"] ?? []
        } else {
            executable = environment["SHELL"].flatMap { $0.isEmpty ? nil : $0 } ?? "/bin/zsh"
            arguments = ["-l"]
        }
        var environment = self.environment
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
