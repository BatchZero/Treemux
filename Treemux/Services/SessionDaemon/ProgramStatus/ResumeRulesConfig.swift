//
//  ResumeRulesConfig.swift
//  Treemux
//
//  User-configurable program-resume rules shared by the GUI app, the
//  `treemux-helper` executable (macOS & Linux), and the test bundle.
//  Stored as JSON at `<stateDirectory>/resume-rules.json` so both the GUI
//  settings pane and standalone/remote daemons read the exact same rules.
//
//  This file must stay free of UI frameworks and of any app-side types.
//

import Foundation

// MARK: - Process detection rules (non-OSC 7577 programs)

/// Opt-in rule for resuming a foreground process that does not emit OSC 7577.
struct ProcessDetectRule: Codable, Equatable, Hashable, Identifiable, Sendable {

    /// How the resumed argv is constructed when this rule matches.
    enum ResumeMode: Codable, Equatable, Hashable, Sendable {
        /// Re-run the sanitized observed command line (`argv`).
        case observedArgv
        /// Run a fixed command template (e.g. `["lazygit"]`, `["btop"]`).
        case customCommand([String])

        private enum CodingKeys: String, CodingKey {
            case type
            case command
        }

        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            let type = try container.decode(String.self, forKey: .type)
            switch type {
            case "observedArgv":
                self = .observedArgv
            case "customCommand":
                let command = try container.decode([String].self, forKey: .command)
                self = .customCommand(command)
            default:
                throw DecodingError.dataCorruptedError(
                    forKey: .type,
                    in: container,
                    debugDescription: "Unknown ProcessDetectRule.ResumeMode type: \(type)"
                )
            }
        }

        func encode(to encoder: Encoder) throws {
            var container = encoder.container(keyedBy: CodingKeys.self)
            switch self {
            case .observedArgv:
                try container.encode("observedArgv", forKey: .type)
            case .customCommand(let command):
                try container.encode("customCommand", forKey: .type)
                try container.encode(command, forKey: .command)
            }
        }
    }

    var id: UUID
    /// Executable basename to match against the observed foreground process (e.g. `lazygit`, `nvim`).
    var program: String
    /// Whether this rule is active.
    var enabled: Bool
    /// How the resumed command is constructed.
    var mode: ResumeMode
    /// Optional prefix of arguments (`argv[1...]`) that must match for the rule to apply.
    var requiredArguments: [String]?
    /// Flags removed from observed argv when `mode == .observedArgv`.
    var dropFlags: [String]
    /// Any occurrence in observed argv disqualifies resumption.
    var refuseFlags: [String]
    /// When set, the effective cwd must lie inside one of these directories.
    var allowedDirectories: [String]?

    init(
        id: UUID = UUID(),
        program: String,
        enabled: Bool = true,
        mode: ResumeMode = .observedArgv,
        requiredArguments: [String]? = nil,
        dropFlags: [String] = [],
        refuseFlags: [String] = [],
        allowedDirectories: [String]? = nil
    ) {
        self.id = id
        self.program = program
        self.enabled = enabled
        self.mode = mode
        self.requiredArguments = requiredArguments
        self.dropFlags = dropFlags
        self.refuseFlags = refuseFlags
        self.allowedDirectories = allowedDirectories
    }

    private enum CodingKeys: String, CodingKey {
        case id, program, enabled, mode, requiredArguments, dropFlags, refuseFlags, allowedDirectories
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        program = try c.decode(String.self, forKey: .program)
        enabled = try c.decodeIfPresent(Bool.self, forKey: .enabled) ?? true
        mode = try c.decodeIfPresent(ResumeMode.self, forKey: .mode) ?? .observedArgv
        requiredArguments = try c.decodeIfPresent([String].self, forKey: .requiredArguments)
        dropFlags = try c.decodeIfPresent([String].self, forKey: .dropFlags) ?? []
        refuseFlags = try c.decodeIfPresent([String].self, forKey: .refuseFlags) ?? []
        allowedDirectories = try c.decodeIfPresent([String].self, forKey: .allowedDirectories)
    }
}

// MARK: - Top-level config

/// Persisted user configuration at `<stateDirectory>/resume-rules.json`.
struct ResumeRulesConfig: Codable, Equatable, Sendable {
    static let currentVersion = 1

    var version: Int
    /// Whether the 4 built-in OSC 7577 trust rules (`claude`, `codex`, `opencode`, `pi`) are active.
    var useBuiltInRules: Bool
    /// Program basenames of built-in rules explicitly disabled by the user.
    var disabledPrograms: [String]
    /// User-defined OSC 7577 trust rules. A rule whose `program` matches a built-in
    /// rule overrides that built-in rule.
    var trustRules: [ResumeTrustRule]
    /// Opt-in process-detection rules for programs without OSC 7577 support.
    var detectRules: [ProcessDetectRule]

    init(
        version: Int = ResumeRulesConfig.currentVersion,
        useBuiltInRules: Bool = true,
        disabledPrograms: [String] = [],
        trustRules: [ResumeTrustRule] = [],
        detectRules: [ProcessDetectRule] = []
    ) {
        self.version = version
        self.useBuiltInRules = useBuiltInRules
        self.disabledPrograms = disabledPrograms
        self.trustRules = trustRules
        self.detectRules = detectRules
    }

    static let `default` = ResumeRulesConfig()

    private enum CodingKeys: String, CodingKey {
        case version, useBuiltInRules, disabledPrograms, trustRules, detectRules
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        version = try c.decodeIfPresent(Int.self, forKey: .version) ?? Self.currentVersion
        useBuiltInRules = try c.decodeIfPresent(Bool.self, forKey: .useBuiltInRules) ?? true
        disabledPrograms = try c.decodeIfPresent([String].self, forKey: .disabledPrograms) ?? []
        trustRules = try c.decodeIfPresent([ResumeTrustRule].self, forKey: .trustRules) ?? []
        detectRules = try c.decodeIfPresent([ProcessDetectRule].self, forKey: .detectRules) ?? []
    }

    /// Merges built-in and custom OSC 7577 trust rules:
    /// 1. Built-in rules are included only when `useBuiltInRules` is true and
    ///    the program is not listed in `disabledPrograms`.
    /// 2. Any custom rule with the same `program` overrides the built-in entry
    ///    (unless that program is also disabled? Custom rules explicitly added by
    ///    the user always remain active unless removed).
    func effectiveTrustRules() -> [ResumeTrustRule] {
        let disabled = Set(disabledPrograms)
        let customByProgram = Dictionary(trustRules.map { ($0.program, $0) }, uniquingKeysWith: { _, latest in latest })
        var merged: [ResumeTrustRule] = []
        var seen: Set<String> = []

        if useBuiltInRules {
            for builtIn in ProgramResumeTrust.builtIn {
                if disabled.contains(builtIn.program) {
                    continue
                }
                if let override = customByProgram[builtIn.program] {
                    merged.append(override)
                } else {
                    merged.append(builtIn)
                }
                seen.insert(builtIn.program)
            }
        }

        for custom in trustRules where !seen.contains(custom.program) {
            merged.append(custom)
            seen.insert(custom.program)
        }
        return merged
    }

    /// Active process-detection rules.
    func effectiveDetectRules() -> [ProcessDetectRule] {
        detectRules.filter(\.enabled)
    }
}

// MARK: - Presets

/// Safe, curated opt-in presets exposed in Settings UI.
enum ProcessDetectPreset: String, CaseIterable, Identifiable, Sendable {
    case lazygit
    case btop
    case htop
    case nvim
    case ssh

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .lazygit: return "lazygit"
        case .btop: return "btop"
        case .htop: return "htop"
        case .nvim: return "nvim"
        case .ssh: return "ssh"
        }
    }

    func makeRule() -> ProcessDetectRule {
        switch self {
        case .lazygit:
            return ProcessDetectRule(
                program: "lazygit",
                mode: .customCommand(["lazygit"])
            )
        case .btop:
            return ProcessDetectRule(
                program: "btop",
                mode: .customCommand(["btop"])
            )
        case .htop:
            return ProcessDetectRule(
                program: "htop",
                mode: .customCommand(["htop"])
            )
        case .nvim:
            return ProcessDetectRule(
                program: "nvim",
                mode: .observedArgv,
                dropFlags: [],
                refuseFlags: ["-c", "--cmd", "-u", "-S", "--headless", "--embed", "--listen"]
            )
        case .ssh:
            return ProcessDetectRule(
                program: "ssh",
                mode: .observedArgv,
                dropFlags: [],
                refuseFlags: ["-o", "-F", "-i", "-D", "-L", "-R", "-W", "-N", "-f"]
            )
        }
    }
}

// MARK: - Process detect evaluator

enum ProcessDetectEvaluator {
    /// Programs that are never allowed to be auto-resumed via process detection
    /// (privilege wrappers, destructive commands, shells).
    static let forbiddenPrograms: Set<String> = [
        "sudo", "su", "doas", "pkexec", "passwd", "login",
        "rm", "rmdir", "dd", "mkfs", "fdisk", "shutdown", "reboot", "halt",
        "sh", "bash", "zsh", "fish", "dash", "csh", "tcsh", "ksh",
    ]

    /// Evaluates an observed foreground process (`observedArgv` + `processCWD`)
    /// against `rules`. Returns `.accepted(argv, cwd)` when a rule matches and
    /// passes every safety check.
    static func evaluate(
        observedArgv: [String],
        processCWD: String,
        rules: [ProcessDetectRule]
    ) -> ProgramResumeTrust.Decision {
        guard !observedArgv.isEmpty else { return .rejected(reason: "empty argv") }
        guard observedArgv.count <= ProgramResumeTrust.maxArguments else {
            return .rejected(reason: "too many arguments")
        }
        if observedArgv.contains(where: { ProgramResumeTrust.containsControlCharacters($0) || $0.contains("\0") }) {
            return .rejected(reason: "control characters in argv")
        }
        if ProgramResumeTrust.containsControlCharacters(processCWD) || processCWD.contains("\0") {
            return .rejected(reason: "control characters in cwd")
        }

        let programPath = observedArgv[0]
        let program = ProgramResumeTrust.basename(programPath)
        guard !program.isEmpty else { return .rejected(reason: "invalid executable path") }
        guard !forbiddenPrograms.contains(program) else {
            return .rejected(reason: "forbidden program \(program)")
        }

        guard let rule = rules.first(where: { $0.enabled && $0.program == program }) else {
            return .rejected(reason: "no detect rule for \(program)")
        }

        // Reject relative paths like `./foo` when resuming observed argv.
        if case .observedArgv = rule.mode {
            guard programPath.hasPrefix("/") || !programPath.contains("/") else {
                return .rejected(reason: "relative executable path")
            }
        }

        // Check required arguments prefix (if configured).
        if let required = rule.requiredArguments, !required.isEmpty {
            let observedArgs = Array(observedArgv.dropFirst())
            guard observedArgs.count >= required.count,
                  Array(observedArgs.prefix(required.count)) == required else {
                return .rejected(reason: "required arguments mismatch")
            }
        }

        // Check refused flags on the observed invocation.
        for argument in ProgramResumeTrust.flagArguments(observedArgv.dropFirst()) {
            if let refused = rule.refuseFlags.first(where: { ProgramResumeTrust.matchesFlag(argument, entry: $0) }) {
                return .rejected(reason: "refused flag \(refused)")
            }
        }

        // Directory whitelist check.
        if let allowed = rule.allowedDirectories, !allowed.isEmpty {
            guard allowed.contains(where: { ProgramResumeTrust.isDirectory(processCWD, inside: $0) }) else {
                return .rejected(reason: "directory not allowed")
            }
        }

        switch rule.mode {
        case .customCommand(let command):
            guard !command.isEmpty else { return .rejected(reason: "empty custom command") }
            guard command.count <= ProgramResumeTrust.maxArguments else {
                return .rejected(reason: "too many arguments")
            }
            if command.contains(where: { ProgramResumeTrust.containsControlCharacters($0) || $0.contains("\0") }) {
                return .rejected(reason: "control characters in custom command")
            }
            let targetProgram = ProgramResumeTrust.basename(command[0])
            guard !targetProgram.isEmpty, !forbiddenPrograms.contains(targetProgram) else {
                return .rejected(reason: "forbidden custom command \(targetProgram)")
            }
            guard command[0].hasPrefix("/") || !command[0].contains("/") else {
                return .rejected(reason: "relative custom command path")
            }
            return .accepted(argv: command, cwd: processCWD)

        case .observedArgv:
            var sanitized = [observedArgv[0]]
            var skipNext = false
            var index = 1
            while index < observedArgv.count {
                let argument = observedArgv[index]
                if skipNext {
                    skipNext = false
                    index += 1
                    continue
                }
                if argument == "--" {
                    sanitized.append(contentsOf: observedArgv[index...])
                    break
                }
                if let flag = ProgramResumeTrust.flagName(argument), rule.dropFlags.contains(flag) {
                    if argument == flag, ProgramResumeTrust.valueTakingFlags.contains(flag), index + 1 < observedArgv.count {
                        skipNext = true
                    }
                    index += 1
                    continue
                }
                sanitized.append(argument)
                index += 1
            }
            return .accepted(argv: sanitized, cwd: processCWD)
        }
    }
}

// MARK: - Hot-reloading file store

/// Thread-safe loader/saver for `<stateDirectory>/resume-rules.json` with
/// modification-time caching so edits take effect without restarting the daemon.
final class ResumeRulesStore: @unchecked Sendable {
    let fileURL: URL

    private let lock = NSLock()
    private var cachedConfig: ResumeRulesConfig?
    private var cachedMTime: Date?
    private var cachedSize: UInt64?

    init(fileURL: URL) {
        self.fileURL = fileURL
    }

    convenience init(stateDirectory: URL) {
        self.init(fileURL: DaemonPaths.resumeRulesURL(stateDirectory: stateDirectory))
    }

    /// Loads the current configuration, reloading from disk only when the
    /// file's modification time or size changed. Missing or unreadable files
    /// fall back to `.default`.
    func load() -> ResumeRulesConfig {
        let attributes = try? FileManager.default.attributesOfItem(atPath: fileURL.path)
        let mtime = attributes?[.modificationDate] as? Date
        let size = (attributes?[.size] as? NSNumber)?.uint64Value

        lock.lock()
        defer { lock.unlock() }

        if mtime == nil && size == nil {
            cachedConfig = .default
            cachedMTime = nil
            cachedSize = nil
            return .default
        }
        if let cached = cachedConfig, cachedMTime == mtime, cachedSize == size {
            return cached
        }

        let loaded: ResumeRulesConfig
        if let data = try? Data(contentsOf: fileURL),
           let decoded = try? JSONDecoder().decode(ResumeRulesConfig.self, from: data) {
            loaded = decoded
        } else {
            loaded = .default
        }
        cachedConfig = loaded
        cachedMTime = mtime
        cachedSize = size
        return loaded
    }

    /// Writes `config` atomically as pretty-printed JSON with owner-only
    /// permissions (0600) and updates the in-memory cache.
    func save(_ config: ResumeRulesConfig) throws {
        let directory = fileURL.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(config)
        let temporaryURL = fileURL.appendingPathExtension("tmp")
        try data.write(to: temporaryURL, options: [])
        _ = chmod(temporaryURL.path, 0o600)
        if rename(temporaryURL.path, fileURL.path) != 0 {
            let err = errno
            try? FileManager.default.removeItem(at: temporaryURL)
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(err))
        }
        let attributes = try? FileManager.default.attributesOfItem(atPath: fileURL.path)
        lock.lock()
        cachedConfig = config
        cachedMTime = attributes?[.modificationDate] as? Date
        cachedSize = (attributes?[.size] as? NSNumber)?.uint64Value
        lock.unlock()
    }
}
