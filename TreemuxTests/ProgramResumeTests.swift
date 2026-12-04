//
//  ProgramResumeTests.swift
//  TreemuxTests
//

import CryptoKit
import XCTest
@testable import Treemux

final class ProgramResumeTests: XCTestCase {

    private let token = "abcdefghijklmnopqrstuvwxyz123456"
    private let epoch = 1_700_000_000.0
    private var epochDate: Date { Date(timeIntervalSince1970: epoch) }

    private func hex(_ data: Data) -> String {
        data.map { String(format: "%02x", $0) }.joined()
    }

    private func mac(for body: String, token: String) -> String {
        hex(Data(SHA256.hash(data: Data((body + ":" + token).utf8))))
    }

    /// Builds a signed payload from an unsigned body.
    private func signed(_ body: String, token: String = "abcdefghijklmnopqrstuvwxyz123456") -> Data {
        Data((body + ":mac=" + mac(for: body, token: token)).utf8)
    }

    private let piBody = "pid=123:time=1700000000:argv=cGk=,LS1zZXNzaW9u,eHh4eA==:cwd=L2Zvbw=="

    // MARK: - Parsing

    func testParsePiStyleReport() throws {
        let report = try XCTUnwrap(ProgramResumeParser.parse(payload: signed(piBody)))
        XCTAssertEqual(report.pid, 123)
        XCTAssertEqual(report.time, epochDate)
        XCTAssertEqual(report.argv, ["pi", "--session", "xxxx"])
        XCTAssertEqual(report.cwd, "/foo")
        XCTAssertEqual(report.need, [])
        XCTAssertFalse(report.isClear)
        XCTAssertEqual(report.mac.count, 32)
        XCTAssertEqual(report.signedBody, Data(piBody.utf8))
        XCTAssertEqual(String(decoding: report.signedBody, as: UTF8.self), piBody)
    }

    func testParseWithNeedKeysAndAbsolutePath() throws {
        let body = "pid=45:time=1700000001.5:argv=L3Vzci9sb2NhbC9iaW4vcGk=,LS1zZXNzaW9u,YWJj:need=DISPLAY,SSH_AUTH_SOCK"
        let report = try XCTUnwrap(ProgramResumeParser.parse(payload: signed(body)))
        XCTAssertEqual(report.argv, ["/usr/local/bin/pi", "--session", "abc"])
        XCTAssertEqual(report.need, ["DISPLAY", "SSH_AUTH_SOCK"])
        XCTAssertNil(report.cwd)
        XCTAssertEqual(report.time, Date(timeIntervalSince1970: 1_700_000_001.5))
    }

    func testParseClearVariant() throws {
        let body = "pid=123:time=1700000000:clear=1"
        let report = try XCTUnwrap(ProgramResumeParser.parse(payload: signed(body)))
        XCTAssertTrue(report.isClear)
        XCTAssertEqual(report.pid, 123)
        XCTAssertEqual(report.argv, [])
        XCTAssertNil(report.cwd)
        XCTAssertEqual(report.signedBody, Data(body.utf8))
    }

    func testParseRejectsMalformedPayloads() {
        let macHex = String(repeating: "0", count: 64)
        let cases = [
            "",
            "pid=123:time=1700000000:argv=cGk=:mac=\(macHex)extra",   // mac not 64 hex digits
            "pid=123:time=1700000000:argv=cGk=:mac=zz",               // bad hex
            "pid=123:time=1700000000:argv=cGk=",                       // missing mac
            "pid=123:time=1700000000:argv=cGk=:mac=\(macHex):pid=1",  // duplicate key
            "pid=abc:time=1700000000:argv=cGk=:mac=\(macHex)",
            "pid=0:time=1700000000:argv=cGk=:mac=\(macHex)",
            "pid=123:argv=cGk=:mac=\(macHex)",                         // missing time
            "pid=123:time=notanumber:argv=cGk=:mac=\(macHex)",
            "pid=123:time=1700000000:mac=\(macHex)",                   // neither argv nor clear
            "pid=123:time=1700000000:clear=0:mac=\(macHex)",           // clear must be 1
            "pid=123:time=1700000000:clear=1:argv=cGk=:mac=\(macHex)", // clear with argv
            "pid=123:time=1700000000:argv=cGk=:cwd=!!!:mac=\(macHex)", // bad base64 cwd
            "pid=123:time=1700000000:argv=!!!!:mac=\(macHex)",         // bad base64 argv
            "pid=123:time=1700000000:argv=cGk=:cwd=/w==:mac=\(macHex)", // cwd with control char (/w== = 0xFF → invalid UTF-8)
            "pid=123:time=1700000000:argv=cGk=:mac=\(macHex):",        // trailing colon → empty pair
            "pid=123:pid=1:time=1:argv=cGk=:mac=\(macHex)",
            "pid=123:time=1700000000:argv=cGk=,--session:mac=\(macHex)", // second element not base64
            "pid=123:time=1700000000:argv=,LS1zZXNzaW9u:mac=\(macHex)",     // empty argv element
            "pid=123:time=1700000000::argv=cGk=:mac=\(macHex)",
            "pid=123:time=1700000000:argv=cGk=:mac=00",                      // mac too short
        ]
        for text in cases {
            XCTAssertNil(ProgramResumeParser.parse(payload: Data(text.utf8)), "expected nil for \(text.debugDescription)")
        }
        XCTAssertNil(ProgramResumeParser.parse(payload: Data([0xFF, 0xFE])))
    }

    func testParseRejectsOversizedPayload() {
        let body = "pid=1:time=1:argv=" + String(repeating: "YQ==,", count: 2000) + "YQ=="
        XCTAssertGreaterThan(body.count, ProgramResumeParser.maxPayloadBytes)
        XCTAssertNil(ProgramResumeParser.parse(payload: signed(body)))
    }

    // MARK: - MAC

    func testVerifyMAC() throws {
        let report = try XCTUnwrap(ProgramResumeParser.parse(payload: signed(piBody)))
        XCTAssertTrue(ProgramResumeParser.verifyMAC(report, token: token))
        XCTAssertFalse(ProgramResumeParser.verifyMAC(report, token: "other-token"), "wrong token")
        XCTAssertFalse(ProgramResumeParser.verifyMAC(report, token: ""), "empty token")

        // Independent recomputation of the spec formula.
        let expected = SHA256.hash(data: Data((piBody + ":" + token).utf8))
        XCTAssertEqual(report.mac, Data(expected))

        // Tampering with the body (same mac) must fail.
        let tampered = try XCTUnwrap(ProgramResumeParser.parse(payload: Data((piBody.replacingOccurrences(of: "pid=123", with: "pid=124") + ":mac=" + mac(for: piBody, token: token)).utf8)))
        XCTAssertFalse(ProgramResumeParser.verifyMAC(tampered, token: token))

        // Uppercase hex is accepted and compares equal.
        let upper = piBody + ":mac=" + mac(for: piBody, token: token).uppercased()
        let upperReport = try XCTUnwrap(ProgramResumeParser.parse(payload: Data(upper.utf8)))
        XCTAssertTrue(ProgramResumeParser.verifyMAC(upperReport, token: token))
    }

    // MARK: - Time window

    func testTimeWindow() {
        let time = epochDate
        XCTAssertTrue(ProgramResumeParser.isValid(time: time, now: time.addingTimeInterval(59), lastTimeForPID: nil))
        XCTAssertTrue(ProgramResumeParser.isValid(time: time, now: time.addingTimeInterval(-59), lastTimeForPID: nil))
        XCTAssertFalse(ProgramResumeParser.isValid(time: time, now: time.addingTimeInterval(61), lastTimeForPID: nil))
        XCTAssertFalse(ProgramResumeParser.isValid(time: time, now: time.addingTimeInterval(-61), lastTimeForPID: nil))
        XCTAssertTrue(ProgramResumeParser.isValid(time: time, now: time, lastTimeForPID: time.addingTimeInterval(-1)), "newer than last")
        XCTAssertTrue(ProgramResumeParser.isValid(time: time, now: time, lastTimeForPID: time), "equal to last is allowed")
        XCTAssertFalse(ProgramResumeParser.isValid(time: time, now: time, lastTimeForPID: time.addingTimeInterval(1)), "older than last")
    }

    // MARK: - Trust

    private func resumeReport(_ argv: [String], cwd: String? = nil, pid: Int32 = 123) -> ProgramResumeReport {
        var body = "pid=\(pid):time=1700000000:argv=" + argv.map { Data($0.utf8).base64EncodedString() }.joined(separator: ",")
        if let cwd { body += ":cwd=" + Data(cwd.utf8).base64EncodedString() }
        let payload = signed(body)
        return ProgramResumeParser.parse(payload: payload)!
    }

    func testClaudeResumeAcceptedAndDropFlagsRemoved() throws {
        let uuid = "6ba7b810-9dad-11d1-80b4-00c04fd430c8"
        let decision = ProgramResumeTrust.evaluate(resumeReport(["claude", "--resume", uuid, "--verbose", "--model", "opus"]), processCWD: "/Users/demo")
        guard case let .accepted(argv, cwd) = decision else { return XCTFail("expected accepted, got \(decision)") }
        XCTAssertEqual(argv, ["claude", "--resume", uuid, "--model", "opus"], "--verbose dropped, --model opus kept")
        XCTAssertEqual(cwd, "/Users/demo", "no reported cwd falls back to the process cwd")
    }

    func testValueTakingDropFlagAlsoDropsItsValue() throws {
        let rule = ResumeTrustRule(program: "pi", allowedSubcommands: ["--session"], dropFlags: ["--api-key"], refuseFlags: [], allowedDirectories: nil)
        let decision = ProgramResumeTrust.evaluate(resumeReport(["pi", "--session", "abc", "--api-key", "sk-123", "--print-logs"]), rules: [rule], processCWD: "/tmp")
        guard case let .accepted(argv, _) = decision else { return XCTFail("expected accepted, got \(decision)") }
        XCTAssertEqual(argv, ["pi", "--session", "abc", "--print-logs"], "flag and its value dropped; unknown flags kept")
        let inline = ProgramResumeTrust.evaluate(resumeReport(["pi", "--session", "abc", "--api-key=sk-123"]), rules: [rule], processCWD: "/tmp")
        guard case let .accepted(argv2, _) = inline else { return XCTFail("expected accepted, got \(inline)") }
        XCTAssertEqual(argv2, ["pi", "--session", "abc"])
    }

    func testRefusedFlags() {
        for argv in [["claude", "--dangerously-skip-permissions", "--resume", "x"],
                     ["claude", "--resume", "x", "--dangerously-skip-permissions"],
                     ["claude", "--resume", "x", "--permission-mode=bypassPermissions"],
                     ["claude", "--print", "--resume", "x"],
                     ["codex", "resume", "x", "--yolo"],
                     ["codex", "resume", "x", "--dangerously-bypass-approvals-and-sandbox"],
                     ["codex", "resume", "x", "--full-auto"],
                     ["codex", "resume", "x", "--ask-for-approval=never"],
                     ["pi", "--session", "x", "--mode=rpc"]] {
            guard case let .rejected(reason) = ProgramResumeTrust.evaluate(resumeReport(argv), processCWD: "/tmp") else {
                return XCTFail("expected rejection for \(argv)")
            }
            XCTAssertTrue(reason.hasPrefix("refused flag"), "\(argv) → \(reason)")
        }
        // A positional after `--` is not a flag even if it spells a refused flag.
        guard case let .accepted(argv, _) = ProgramResumeTrust.evaluate(resumeReport(["claude", "--resume", "x", "--", "--dangerously-skip-permissions"]), processCWD: "/tmp") else {
            return XCTFail("expected accepted")
        }
        XCTAssertEqual(argv, ["claude", "--resume", "x", "--", "--dangerously-skip-permissions"])
    }

    func testSubcommandRules() {
        for (argv, reason) in [(["claude"], "missing subcommand"),
                               (["claude", "chat"], "disallowed subcommand chat"),
                               (["claude", "-r", "x"], "disallowed subcommand -r"),
                               (["codex"], "missing subcommand"),
                               (["codex", "exec", "x"], "disallowed subcommand exec"),
                               (["opencode"], "missing subcommand"),
                               (["pi", "--mode", "rpc", "--session", "x"], "disallowed subcommand --mode")] {
            guard case let .rejected(actual) = ProgramResumeTrust.evaluate(resumeReport(argv), processCWD: "/tmp") else {
                return XCTFail("expected rejection for \(argv)")
            }
            XCTAssertEqual(actual, reason)
        }
        for argv in [["codex", "resume", "thread-1"], ["/opt/homebrew/bin/codex", "resume", "thread-1", "--no-alt-screen"],
                     ["opencode", "--session", "ses_1"], ["pi", "--session", "uuid"]] {
            guard case .accepted = ProgramResumeTrust.evaluate(resumeReport(argv), processCWD: "/tmp") else {
                return XCTFail("expected acceptance for \(argv)")
            }
        }
        // Rules may allow a bare program via "" (flags only, no positional subcommand).
        let bare = ResumeTrustRule(program: "zsh", allowedSubcommands: [""], dropFlags: [], refuseFlags: [], allowedDirectories: nil)
        XCTAssertEqual(ProgramResumeTrust.evaluate(resumeReport(["zsh", "-l"]), rules: [bare], processCWD: "/tmp"), .accepted(argv: ["zsh", "-l"], cwd: "/tmp"))
        XCTAssertEqual(ProgramResumeTrust.evaluate(resumeReport(["zsh"]), rules: [bare], processCWD: "/tmp"), .accepted(argv: ["zsh"], cwd: "/tmp"))
        XCTAssertEqual(ProgramResumeTrust.evaluate(resumeReport(["zsh", "script.sh"]), rules: [bare], processCWD: "/tmp"), .rejected(reason: "disallowed subcommand script.sh"))
    }

    func testUnknownProgramAndPathFormsRejected() {
        let cases: [([String], String)] = [
            (["npx", "anything"], "unknown program npx"),
            (["node", "/x/cli.js", "--resume", "1"], "unknown program node"),
            (["./pi", "--session", "x"], "relative executable path"),
            (["pi/", "--session", "x"], "relative executable path"),
            (["/", "--session", "x"], "invalid executable path"),
            (["PI", "--session", "x"], "unknown program PI"),
        ]
        for (argv, expected) in cases {
            XCTAssertEqual(ProgramResumeTrust.evaluate(resumeReport(argv), processCWD: "/tmp"), .rejected(reason: expected), "\(argv)")
        }
        XCTAssertEqual(
            ProgramResumeTrust.evaluate(ProgramResumeReport(pid: 1, time: epochDate, argv: [], cwd: nil, need: [], isClear: true, mac: Data(), signedBody: Data()), processCWD: "/tmp"),
            .rejected(reason: "clear report"), "clear reports are never resumed")
    }

    func testControlCharactersAndArgumentCountRejected() {
        for bad in ["a\u{0}b", "a\nb", "a\tb", "a\u{7F}b"] {
            guard case let .rejected(reason) = ProgramResumeTrust.evaluate(resumeReport(["pi", "--session", bad]), processCWD: "/tmp") else {
                return XCTFail("expected rejection for \(bad.debugDescription)")
            }
            XCTAssertEqual(reason, "control characters in argv")
        }
        let many = ["pi", "--session"] + (0..<63).map { "arg\($0)" } // 65 args
        guard case let .rejected(reason) = ProgramResumeTrust.evaluate(resumeReport(many), processCWD: "/tmp") else {
            return XCTFail("expected rejection")
        }
        XCTAssertEqual(reason, "too many arguments")
        let exactly = ["pi", "--session"] + (0..<62).map { "arg\($0)" } // 64 args
        guard case .accepted = ProgramResumeTrust.evaluate(resumeReport(exactly), processCWD: "/tmp") else {
            return XCTFail("64 arguments are allowed")
        }
        let empty = ProgramResumeReport(pid: 1, time: epochDate, argv: [], cwd: nil, need: [], isClear: false, mac: Data(), signedBody: Data())
        XCTAssertEqual(ProgramResumeTrust.evaluate(empty, processCWD: "/tmp"), .rejected(reason: "empty argv"))
    }

    func testDirectoryRestrictions() {
        let rule = ResumeTrustRule(program: "claude", allowedSubcommands: ["--resume"], dropFlags: [], refuseFlags: [], allowedDirectories: ["/Users/demo/projects"])
        let inside = resumeReport(["claude", "--resume", "x"], cwd: "/Users/demo/projects/treemux/src")
        guard case let .accepted(argv, cwd) = ProgramResumeTrust.evaluate(inside, rules: [rule], processCWD: "/tmp") else {
            return XCTFail("expected acceptance")
        }
        XCTAssertEqual(argv, ["claude", "--resume", "x"])
        XCTAssertEqual(cwd, "/Users/demo/projects/treemux/src", "reported cwd wins")
        let escaping = resumeReport(["claude", "--resume", "x"], cwd: "/Users/demo/projects/../.ssh")
        XCTAssertEqual(ProgramResumeTrust.evaluate(escaping, rules: [rule], processCWD: "/tmp"), .rejected(reason: "directory not allowed"))
        let outside = resumeReport(["claude", "--resume", "x"], cwd: "/etc")
        XCTAssertEqual(ProgramResumeTrust.evaluate(outside, rules: [rule], processCWD: "/tmp"), .rejected(reason: "directory not allowed"))
        let lookalike = resumeReport(["claude", "--resume", "x"], cwd: "/Users/demo/projects-evil")
        XCTAssertEqual(ProgramResumeTrust.evaluate(lookalike, rules: [rule], processCWD: "/tmp"), .rejected(reason: "directory not allowed"), "prefix must end on a path component")
        // No reported cwd: the process cwd is checked.
        XCTAssertEqual(ProgramResumeTrust.evaluate(resumeReport(["claude", "--resume", "x"]), rules: [rule], processCWD: "/tmp"), .rejected(reason: "directory not allowed"))
        guard case let .accepted(_, cwd) = ProgramResumeTrust.evaluate(resumeReport(["claude", "--resume", "x"]), rules: [rule], processCWD: "/Users/demo/projects/x") else {
            return XCTFail("expected acceptance")
        }
        XCTAssertEqual(cwd, "/Users/demo/projects/x")
        XCTAssertTrue(ProgramResumeTrust.isDirectory("/a/b/c", inside: "/a/b"))
        XCTAssertTrue(ProgramResumeTrust.isDirectory("/a/b", inside: "/a/b/"))
        XCTAssertTrue(ProgramResumeTrust.isDirectory("/a/./b/../b/c", inside: "/a/b"))
        XCTAssertFalse(ProgramResumeTrust.isDirectory("/a/bc", inside: "/a/b"))
        XCTAssertFalse(ProgramResumeTrust.isDirectory("/a", inside: "/a/b"))
    }

    func testBuiltInRulesCoverDocumentedProgramsAndAreCodable() throws {
        let programs = ProgramResumeTrust.builtIn.map(\.program)
        XCTAssertEqual(programs, ["claude", "codex", "opencode", "pi"])
        for rule in ProgramResumeTrust.builtIn {
            let data = try DaemonMessageCoding.encode(rule)
            XCTAssertEqual(try DaemonMessageCoding.decode(ResumeTrustRule.self, from: data), rule)
        }
        XCTAssertTrue(ProgramResumeTrust.builtIn.first { $0.program == "codex" }!.refuseFlags.contains("--dangerously-bypass-approvals-and-sandbox"))
        XCTAssertTrue(ProgramResumeTrust.builtIn.first { $0.program == "claude" }!.refuseFlags.contains("--dangerously-skip-permissions"))
        // `codex resume <id>` accepted with built-in drop flags removed.
        guard case let .accepted(argv, _) = ProgramResumeTrust.evaluate(resumeReport(["codex", "resume", "id-1", "--color", "always"]), processCWD: "/tmp") else {
            return XCTFail("expected acceptance")
        }
        XCTAssertEqual(argv, ["codex", "resume", "id-1", "always"], "--color dropped, its positional kept")
    }

    func testToken() {
        let allowed = Set("ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789")
        for _ in 0..<20 {
            let token = ProgramResumeTrust.token()
            XCTAssertEqual(token.count, 32)
            XCTAssertTrue(token.allSatisfy { allowed.contains($0) })
        }
        XCTAssertEqual(ProgramResumeTrust.token(length: 22).count, 22)
        XCTAssertEqual(Set((0..<50).map { _ in ProgramResumeTrust.token() }).count, 50, "tokens are random")
    }

    // MARK: - ResumeRulesConfig & ProcessDetectEvaluator

    func testResumeRulesConfigMergeOverrideAndDisable() throws {
        var config = ResumeRulesConfig.default
        XCTAssertEqual(config.effectiveTrustRules().map(\.program), ["claude", "codex", "opencode", "pi"])

        // Disable one built-in rule and override another + add a custom program.
        config.disabledPrograms = ["codex"]
        let claudeOverride = ResumeTrustRule(
            program: "claude",
            allowedSubcommands: ["--resume"],
            dropFlags: ["--verbose"],
            refuseFlags: ["--print"],
            allowedDirectories: ["/Users/demo/code"]
        )
        let customAgent = ResumeTrustRule(
            program: "aider",
            allowedSubcommands: ["--restore-chat-history"],
            dropFlags: [],
            refuseFlags: ["--yes-always"],
            allowedDirectories: nil
        )
        config.trustRules = [claudeOverride, customAgent]

        let effective = config.effectiveTrustRules()
        XCTAssertEqual(effective.map(\.program), ["claude", "opencode", "pi", "aider"])
        XCTAssertEqual(effective.first { $0.program == "claude" }?.allowedDirectories, ["/Users/demo/code"])

        // Turning off built-ins keeps only user-defined custom rules.
        config.useBuiltInRules = false
        XCTAssertEqual(config.effectiveTrustRules().map(\.program), ["claude", "aider"])

        // Round-trip coding.
        let encoded = try JSONEncoder().encode(config)
        let decoded = try JSONDecoder().decode(ResumeRulesConfig.self, from: encoded)
        XCTAssertEqual(decoded, config)
    }

    func testProcessDetectObservedArgvAndCustomCommand() {
        let nvimRule = ProcessDetectPreset.nvim.makeRule()
        let lazygitRule = ProcessDetectPreset.lazygit.makeRule()

        // Observed argv accepted.
        let okNvim = ProcessDetectEvaluator.evaluate(
            observedArgv: ["/opt/homebrew/bin/nvim", "README.md"],
            processCWD: "/Users/demo/repo",
            rules: [nvimRule]
        )
        XCTAssertEqual(okNvim, .accepted(argv: ["/opt/homebrew/bin/nvim", "README.md"], cwd: "/Users/demo/repo"))

        // Refused flag blocks resumption.
        let badNvim = ProcessDetectEvaluator.evaluate(
            observedArgv: ["nvim", "-c", "q!", "README.md"],
            processCWD: "/Users/demo/repo",
            rules: [nvimRule]
        )
        XCTAssertEqual(badNvim, .rejected(reason: "refused flag -c"))

        // Custom command template ignores noisy observed flags and runs clean template.
        let okLazygit = ProcessDetectEvaluator.evaluate(
            observedArgv: ["/opt/homebrew/bin/lazygit", "--debug"],
            processCWD: "/Users/demo/repo",
            rules: [lazygitRule]
        )
        XCTAssertEqual(okLazygit, .accepted(argv: ["lazygit"], cwd: "/Users/demo/repo"))

        // Drop flags (including value-taking flags) are stripped on observedArgv.
        let customObserved = ProcessDetectRule(
            program: "mytool",
            mode: .observedArgv,
            requiredArguments: ["watch"],
            dropFlags: ["--log-level", "--verbose"],
            refuseFlags: ["--force"],
            allowedDirectories: ["/Users/demo/repo"]
        )
        let okTool = ProcessDetectEvaluator.evaluate(
            observedArgv: ["mytool", "watch", "--log-level", "debug", "--verbose", "target"],
            processCWD: "/Users/demo/repo/sub",
            rules: [customObserved]
        )
        XCTAssertEqual(okTool, .accepted(argv: ["mytool", "watch", "target"], cwd: "/Users/demo/repo/sub"))

        // Required arguments mismatch.
        let mismatch = ProcessDetectEvaluator.evaluate(
            observedArgv: ["mytool", "run"],
            processCWD: "/Users/demo/repo",
            rules: [customObserved]
        )
        XCTAssertEqual(mismatch, .rejected(reason: "required arguments mismatch"))

        // Directory restriction mismatch.
        let outsideDir = ProcessDetectEvaluator.evaluate(
            observedArgv: ["mytool", "watch"],
            processCWD: "/tmp",
            rules: [customObserved]
        )
        XCTAssertEqual(outsideDir, .rejected(reason: "directory not allowed"))
    }

    func testProcessDetectRejectsForbiddenProgramsAndRelativePaths() {
        for forbidden in ["sudo", "su", "rm", "zsh", "bash"] {
            let rule = ProcessDetectRule(program: forbidden, mode: .observedArgv)
            let decision = ProcessDetectEvaluator.evaluate(
                observedArgv: [forbidden, "arg"],
                processCWD: "/tmp",
                rules: [rule]
            )
            XCTAssertEqual(decision, .rejected(reason: "forbidden program \(forbidden)"))
        }

        let relativeRule = ProcessDetectRule(program: "mytool", mode: .observedArgv)
        XCTAssertEqual(
            ProcessDetectEvaluator.evaluate(observedArgv: ["./mytool"], processCWD: "/tmp", rules: [relativeRule]),
            .rejected(reason: "relative executable path")
        )
    }

    func testResumeRulesStoreHotReload() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("treemux-rules-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let store = ResumeRulesStore(stateDirectory: dir)
        XCTAssertEqual(store.load(), .default)

        var updated = ResumeRulesConfig.default
        updated.disabledPrograms = ["pi"]
        updated.detectRules = [ProcessDetectPreset.btop.makeRule()]
        try store.save(updated)

        // Fresh store sees saved data.
        let reader = ResumeRulesStore(stateDirectory: dir)
        XCTAssertEqual(reader.load(), updated)

        // External write triggers mtime/size reload on existing store instance.
        var external = updated
        external.detectRules.append(ProcessDetectPreset.lazygit.makeRule())
        try ResumeRulesStore(stateDirectory: dir).save(external)
        XCTAssertEqual(reader.load(), external)
    }
}

private extension ProgramResumeTrust.Decision {
    var accepted: (argv: [String], cwd: String?)? {
        if case let .accepted(argv, cwd) = self { return (argv, cwd) }
        return nil
    }
}
