//
//  ProgramResume.swift
//  Treemux
//
//  Consumer model for the OSC 7577 Program Resume Protocol:
//
//    report:  OSC 7577 ; pid=<n>:time=<epoch>:argv=<b64>,<b64>…[:cwd=<b64>][:need=<keys>]:mac=<sha256hex> ST
//    clear:   OSC 7577 ; pid=<n>:time=<epoch>:clear=1:mac=<sha256hex> ST
//
//  `mac` = SHA-256("<body without :mac=>" + ":" + token). The token is handed
//  to the terminal's first process via the `OSC7577_TOKEN` environment
//  variable and must never be forwarded to ssh / containers / sandboxes.
//
//  This file is shared by the GUI app, the `treemux-helper` executable and the
//  test bundle. It must stay free of UI frameworks and of any other app code.
//

#if canImport(CryptoKit)
import CryptoKit
#else
import Crypto
#endif
import Foundation

/// One parsed OSC 7577 report.
struct ProgramResumeReport: Equatable, Sendable {
    var pid: Int32
    var time: Date
    /// Base64-decoded argument vector; `argv[0]` is the program as reported.
    var argv: [String]
    var cwd: String?
    /// Keys (comma separated in `need=`) the program wants preserved.
    var need: [String]
    var isClear: Bool
    /// Raw 32 bytes decoded from the `mac=` hex string.
    var mac: Data
    /// Exact wire bytes the MAC was computed over (everything before `:mac=`).
    /// The MAC is defined over the literal serialization, so the original bytes
    /// must be kept instead of being reconstructed from the parsed fields.
    var signedBody: Data
}

enum ProgramResumeParser {

    /// Upper bound for the bytes between `7577;` and the terminator.
    static let maxPayloadBytes = 8192
    static let macLength = 32

    /// Parses the payload between `7577;` and the terminator.
    ///
    /// Returns `nil` for malformed input (bad pair syntax, duplicate or unknown
    /// required keys, non-base64 values, a `mac` that is not 64 hex digits, …).
    /// Unknown keys are kept in `signedBody` but otherwise ignored.
    static func parse(payload: Data) -> ProgramResumeReport? {
        guard !payload.isEmpty, payload.count <= maxPayloadBytes,
              let text = String(data: payload, encoding: .utf8) else { return nil }

        var fields: [String: String] = [:]
        var bodyParts: [Substring] = []
        for pair in text.split(separator: ":", omittingEmptySubsequences: false) {
            guard let equals = pair.firstIndex(of: "=") else { return nil }
            let key = pair[pair.startIndex..<equals]
            guard !key.isEmpty, fields[String(key)] == nil else { return nil }
            fields[String(key)] = String(pair[pair.index(after: equals)...])
            if key != "mac" { bodyParts.append(pair) }
        }

        guard let macHex = fields["mac"], macHex.count == macLength * 2,
              let mac = Data(hexString: macHex) else { return nil }
        let signedBody = Data(bodyParts.joined(separator: ":").utf8)

        guard let pidText = fields["pid"], let pid = Int32(pidText), pid > 0 else { return nil }
        guard let timeText = fields["time"], let epoch = Double(timeText), epoch.isFinite else { return nil }
        let time = Date(timeIntervalSince1970: epoch)

        if fields["clear"] != nil {
            guard fields["clear"] == "1", fields["argv"] == nil else { return nil }
            return ProgramResumeReport(pid: pid, time: time, argv: [], cwd: nil, need: [],
                                       isClear: true, mac: mac, signedBody: signedBody)
        }

        guard let argvText = fields["argv"], !argvText.isEmpty else { return nil }
        var argv: [String] = []
        for item in argvText.split(separator: ",", omittingEmptySubsequences: false) {
            guard let bytes = decodeBase64(String(item)), let argument = String(data: bytes, encoding: .utf8) else { return nil }
            argv.append(argument)
        }

        var cwd: String?
        if let rawCWD = fields["cwd"] {
            guard let bytes = decodeBase64(rawCWD), let decoded = String(data: bytes, encoding: .utf8),
                  !decoded.isEmpty, !containsControlCharacters(decoded) else { return nil }
            cwd = decoded
        }

        let need = fields["need"].map { $0.split(separator: ",").map(String.init) } ?? []
        return ProgramResumeReport(pid: pid, time: time, argv: argv, cwd: cwd, need: need,
                                   isClear: false, mac: mac, signedBody: signedBody)
    }

    /// `mac` = SHA-256(UTF8(signedBody + ":" + token)); constant-time comparison.
    static func verifyMAC(_ report: ProgramResumeReport, token: String) -> Bool {
        var input = report.signedBody
        input.append(contentsOf: [0x3A]) // ":"
        input.append(contentsOf: token.utf8)
        let digest = SHA256.hash(data: input)
        return constantTimeEquals(Data(digest), report.mac)
    }

    /// `|now - time| ≤ 60 s` and not earlier than the last accepted time for the same pid.
    static func isValid(time: Date, now: Date, lastTimeForPID: Date?) -> Bool {
        guard abs(now.timeIntervalSince(time)) <= 60 else { return false }
        if let lastTimeForPID {
            return time >= lastTimeForPID
        }
        return true
    }

    // MARK: Private helpers

    private static func decodeBase64(_ text: String) -> Data? {
        guard !text.isEmpty else { return nil }
        var padded = text
        let remainder = text.count % 4
        if remainder == 2 {
            padded += "=="
        } else if remainder == 3 {
            padded += "="
        } else if remainder == 1 {
            return nil
        }
        return Data(base64Encoded: padded)
    }

    private static func containsControlCharacters(_ text: String) -> Bool {
        text.unicodeScalars.contains { scalar in
            scalar.value < 0x20 || scalar.value == 0x7F || (0x80...0x9F).contains(scalar.value)
        }
    }

    private static func constantTimeEquals(_ lhs: Data, _ rhs: Data) -> Bool {
        guard lhs.count == rhs.count else { return false }
        var difference: UInt8 = 0
        for (a, b) in zip(lhs, rhs) { difference |= a ^ b }
        return difference == 0
    }
}

private extension Data {
    /// Strict lowercase/uppercase hex parser; `nil` on any non-hex character or odd length.
    init?(hexString: String) {
        let chars = Array(hexString.utf8)
        guard chars.count % 2 == 0 else { return nil }
        var bytes = [UInt8]()
        bytes.reserveCapacity(chars.count / 2)
        var index = 0
        while index < chars.count {
            guard let high = Data.nibble(chars[index]), let low = Data.nibble(chars[index + 1]) else { return nil }
            bytes.append(high << 4 | low)
            index += 2
        }
        self.init(bytes)
    }

    private static func nibble(_ byte: UInt8) -> UInt8? {
        switch byte {
        case UInt8(ascii: "0")...UInt8(ascii: "9"): return byte - UInt8(ascii: "0")
        case UInt8(ascii: "a")...UInt8(ascii: "f"): return byte - UInt8(ascii: "a") + 10
        case UInt8(ascii: "A")...UInt8(ascii: "F"): return byte - UInt8(ascii: "A") + 10
        default: return nil
        }
    }
}

// MARK: - Trust rules

/// Trust modelled on Rex: a whitelist of executable basenames, each with the
/// subcommands it may be resumed with, flags to drop, flags to refuse and
/// optional directory restrictions.
struct ResumeTrustRule: Codable, Equatable, Sendable {
    /// Executable basename (e.g. `claude`).
    var program: String
    /// `argv[1]` must be one of these; `""` allows a bare program (no subcommand, flags only).
    var allowedSubcommands: [String]
    /// Flags removed from the resumed command. `--flag=value` is dropped as a
    /// unit; a bare `--flag` listed in `ProgramResumeTrust.valueTakingFlags`
    /// also drops the value that follows it. Positional arguments are never dropped.
    var dropFlags: [String]
    /// Any occurrence rejects the resume. `--flag` matches the flag with or without
    /// `=value`; an entry containing `=` (e.g. `--permission-mode=bypassPermissions`)
    /// matches only that exact value.
    var refuseFlags: [String]
    /// When set, the effective cwd must lie inside one of these directories
    /// (lexical check, no symlink resolution).
    var allowedDirectories: [String]?
}

enum ProgramResumeTrust {

    /// Long flags that take a value; consulted only when a dropped flag is
    /// followed by another argument.
    static let valueTakingFlags: Set<String> = [
        "--model", "--debug-file", "--add-dir", "--output-format", "--input-format", "--max-turns",
        "--max-budget-usd", "--session-id", "--permission-mode", "--settings", "--agents",
        "--config", "--profile", "--cd", "--image", "--sandbox", "--ask-for-approval", "--log-level",
        "--port", "--hostname", "--mode", "--provider", "--thinking", "--tools",
        "--append-system-prompt", "--extensions", "--api-key", "--name",
    ]

    static let maxArguments = 64

    static let builtIn: [ResumeTrustRule] = [
        ResumeTrustRule(
            program: "claude",
            allowedSubcommands: ["--resume"],
            dropFlags: ["--verbose", "--debug", "--continue", "--output-format", "--input-format",
                        "--max-turns", "--session-id"],
            refuseFlags: ["--dangerously-skip-permissions", "--allow-dangerously-skip-permissions",
                          "--permission-mode=bypassPermissions", "--print"],
            allowedDirectories: nil
        ),
        ResumeTrustRule(
            program: "codex",
            allowedSubcommands: ["resume"],
            dropFlags: ["--color", "--no-alt-screen"],
            refuseFlags: ["--dangerously-bypass-approvals-and-sandbox", "--yolo", "--full-auto",
                          "--ask-for-approval=never"],
            allowedDirectories: nil
        ),
        ResumeTrustRule(
            program: "opencode",
            allowedSubcommands: ["--session"],
            dropFlags: ["--print-logs", "--log-level", "--port", "--hostname"],
            refuseFlags: [],
            allowedDirectories: nil
        ),
        ResumeTrustRule(
            program: "pi",
            allowedSubcommands: ["--session"],
            dropFlags: ["--no-session", "--continue", "--api-key"],
            refuseFlags: ["--mode=rpc", "--print"],
            allowedDirectories: nil
        ),
    ]

    enum Decision: Equatable {
        /// Sanitized argv to run and the working directory to run it in
        /// (the reported cwd, or `processCWD` when none was reported).
        case accepted(argv: [String], cwd: String?)
        case rejected(reason: String)
    }

    /// Decides whether a (MAC- and time-verified) report may be resumed.
    static func evaluate(_ report: ProgramResumeReport,
                         rules: [ResumeTrustRule] = builtIn,
                         processCWD: String) -> Decision {
        guard !report.isClear else { return .rejected(reason: "clear report") }
        let argv = report.argv
        guard !argv.isEmpty else { return .rejected(reason: "empty argv") }
        guard argv.count <= maxArguments else { return .rejected(reason: "too many arguments") }
        if argv.contains(where: { containsControlCharacters($0) || $0.contains("\0") }) {
            return .rejected(reason: "control characters in argv")
        }

        let programPath = argv[0]
        let program = basename(programPath)
        guard programPath.hasPrefix("/") || !programPath.contains("/") else {
            return .rejected(reason: "relative executable path")
        }
        guard !program.isEmpty else { return .rejected(reason: "invalid executable path") }
        guard let rule = rules.first(where: { $0.program == program }) else {
            return .rejected(reason: "unknown program \(program)")
        }

        // `--` ends flag parsing; everything after it is positional.
        for argument in flagArguments(argv.dropFirst()) {
            if let refused = rule.refuseFlags.first(where: { matchesFlag(argument, entry: $0) }) {
                return .rejected(reason: "refused flag \(refused)")
            }
        }

        // The first element after the program must be an allowed subcommand. `""` means
        // "no subcommand": a leading flag is then accepted, a positional is not.
        let allowsBareProgram = rule.allowedSubcommands.contains("")
        let subcommand = argv.count > 1 ? argv[1] : nil
        if let subcommand {
            let isFlag = subcommand.hasPrefix("-")
            if !(isFlag && allowsBareProgram), !rule.allowedSubcommands.contains(subcommand) {
                return .rejected(reason: "disallowed subcommand \(subcommand)")
            }
        } else if !allowsBareProgram {
            return .rejected(reason: "missing subcommand")
        }

        let cwd = report.cwd ?? processCWD
        if let allowed = rule.allowedDirectories,
           !allowed.contains(where: { isDirectory(cwd, inside: $0) }) {
            return .rejected(reason: "directory not allowed")
        }

        var sanitized = [argv[0]]
        var skipNext = false
        var index = 1
        while index < argv.count {
            let argument = argv[index]
            if skipNext {
                skipNext = false
                index += 1
                continue
            }
            if argument == "--" {
                sanitized.append(contentsOf: argv[index...])
                break
            }
            if let flag = flagName(argument), rule.dropFlags.contains(flag) {
                if argument == flag, valueTakingFlags.contains(flag), index + 1 < argv.count {
                    skipNext = true
                }
                index += 1
                continue
            }
            sanitized.append(argument)
            index += 1
        }
        return .accepted(argv: sanitized, cwd: cwd)
    }

    /// 32 random alphanumeric characters from the system CSPRNG (per-terminal token).
    static func token(length: Int = 32) -> String {
        let alphabet = Array("ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789")
        var generator = SystemRandomNumberGenerator()
        var chars: [Character] = []
        chars.reserveCapacity(max(1, length))
        for _ in 0..<max(1, length) {
            let offset: UInt = generator.next(upperBound: UInt(alphabet.count))
            chars.append(alphabet[Int(offset)])
        }
        return String(chars)
    }

    // MARK: Private helpers

    private static func containsControlCharacters(_ text: String) -> Bool {
        text.unicodeScalars.contains { scalar in
            scalar.value < 0x20 || scalar.value == 0x7F || (0x80...0x9F).contains(scalar.value)
        }
    }

    private static func basename(_ path: String) -> String {
        path.split(separator: "/").last.map(String.init) ?? ""
    }

    /// Arguments up to `--` that look like flags.
    private static func flagArguments<S: Sequence>(_ arguments: S) -> [String] where S.Element == String {
        var result: [String] = []
        for argument in arguments {
            if argument == "--" { break }
            if flagName(argument) != nil { result.append(argument) }
        }
        return result
    }

    /// `--flag=value` → `--flag`; `-abc` → `-abc`; `--` / positional → `nil`.
    private static func flagName(_ argument: String) -> String? {
        guard argument.hasPrefix("-"), argument.count >= 2, argument != "--" else { return nil }
        if let equals = argument.firstIndex(of: "=") {
            return String(argument[..<equals])
        }
        return argument
    }

    private static func matchesFlag(_ argument: String, entry: String) -> Bool {
        if entry.contains("=") { return argument == entry }
        return argument == entry || argument.hasPrefix(entry + "=")
    }

    /// Lexical containment test on normalized paths (`.` / `..` resolved, no
    /// tilde or symlink expansion).
    static func isDirectory(_ path: String, inside directory: String) -> Bool {
        let pathComponents = normalizedComponents(path)
        let directoryComponents = normalizedComponents(directory)
        guard !directoryComponents.isEmpty else { return path.hasPrefix("/") }
        return Array(pathComponents.prefix(directoryComponents.count)) == directoryComponents
    }

    private static func normalizedComponents(_ path: String) -> [String] {
        var components: [String] = []
        for component in path.split(separator: "/", omittingEmptySubsequences: true) {
            switch component {
            case ".": continue
            case "..": if !components.isEmpty && components.last != ".." { components.removeLast() } else { components.append(String(component)) }
            default: components.append(String(component))
            }
        }
        return components
    }
}
