//
//  ProgramStatusParserTests.swift
//  TreemuxTests
//

import XCTest
@testable import Treemux

final class ProgramStatusParserTests: XCTestCase {

    private func parse(_ text: String) -> ProgramStatusReport? {
        ProgramStatusParser.parse(payload: Data(text.utf8))
    }

    private func b64(_ text: String) -> String {
        Data(text.utf8).base64EncodedString()
    }

    private func report(_ state: AgentState, id: String = "", app: String? = nil) -> ProgramStatusReport {
        ProgramStatusReport(isClear: false, state: state, id: id, app: app)
    }

    private let t0 = Date(timeIntervalSince1970: 1_700_000_000)
    private let t1 = Date(timeIntervalSince1970: 1_700_000_060)
    private let t2 = Date(timeIntervalSince1970: 1_700_000_120)

    // MARK: - Parser: states, kinds, progress

    func testParseAllStates() {
        for state in [AgentState.idle, .working, .done, .blocked, .error] {
            XCTAssertEqual(parse("state=\(state.rawValue)"), report(state))
        }
        // Claude Code style
        XCTAssertEqual(parse("state=working:app=claude-code:msg=\(b64("Compiling"))"),
                       ProgramStatusReport(isClear: false, state: .working, id: "", kind: nil, progress: nil,
                                           app: "claude-code", title: nil, message: "Compiling"))
        // Codex style with a dialog id
        XCTAssertEqual(parse("state=blocked:app=codex:kind=question:id=dialog-1"),
                       ProgramStatusReport(isClear: false, state: .blocked, id: "dialog-1", kind: .question,
                                           progress: nil, app: "codex", title: nil, message: nil))
    }

    func testKindsOnlyApplyToBlocked() {
        for kind in [AgentBlockedKind.permission, .question, .auth] {
            XCTAssertEqual(parse("state=blocked:kind=\(kind.rawValue)")?.kind, kind)
        }
        let working = parse("state=working:kind=permission")
        XCTAssertEqual(working?.state, .working)
        XCTAssertNil(working?.kind, "kind on a non-blocked state is ignored, not rejected")
        XCTAssertNil(parse("state=blocked:kind=bogus"), "unknown kind rejects the report")
    }

    func testProgressRange() {
        XCTAssertEqual(parse("state=working:progress=50")?.progress, 50)
        XCTAssertEqual(parse("state=working:progress=12.5")?.progress, 12.5)
        XCTAssertEqual(parse("state=working:progress=0")?.progress, 0)
        XCTAssertEqual(parse("state=working:progress=100")?.progress, 100)
        XCTAssertNil(parse("state=working")?.progress, "absent = unknown")
        for bad in ["101", "-1", "nan", "inf", "abc", "1e400"] {
            XCTAssertNil(parse("state=working:progress=\(bad)"), "progress=\(bad) must reject the report")
        }
    }

    // MARK: - Parser: text fields

    func testBase64TitleAndMessageWithChineseAndEmoji() {
        let title = "你好，世界"
        let message = "正在编译 treemux… ( café ☕ )"
        let parsed = parse("state=working:app=claude-code:title=\(b64(title)):msg=\(b64(message))")
        XCTAssertEqual(parsed?.title, title)
        XCTAssertEqual(parsed?.message, message)
        XCTAssertEqual(parsed?.app, "claude-code")
    }

    func testBase64WithoutPaddingIsAccepted() {
        XCTAssertEqual(parse("state=done:title=YWI=")?.title, "ab")
        XCTAssertEqual(parse("state=done:title=YWI")?.title, "ab")
        XCTAssertNil(parse("state=done:title=Y"), "invalid base64 length")
        XCTAssertNil(parse("state=done:title=!!!!"), "invalid base64 alphabet")
        XCTAssertNil(parse("state=done:title=ab.cd"), "invalid base64 alphabet")
    }

    func testControlCharactersInTextRejectTheReport() {
        for text in ["line1\nline2", "tab\there", "cr\r", "del\u{7F}", "c1\u{85}", "ls\u{2028}"] {
            XCTAssertNil(parse("state=working:msg=\(b64(text))"), "control character in \(text.debugDescription)")
            XCTAssertNil(parse("state=working:title=\(b64(text))"))
        }
        XCTAssertNotNil(parse("state=working:msg=\(b64("multi word ✓ text"))"))
    }

    // MARK: - Parser: id

    func testIDPaths() {
        XCTAssertEqual(parse("state=working:id=teammate")?.id, "teammate")
        XCTAssertEqual(parse("state=working:id=a/b")?.id, "a/b")
        XCTAssertEqual(parse("state=working:id=a.b+c-d_e")?.id, "a.b+c-d_e")
        XCTAssertEqual(parse("state=working:id=1/2/3/4/5/6/7/8")?.id, "1/2/3/4/5/6/7/8", "8 levels allowed")
        XCTAssertNil(parse("state=working:id=1/2/3/4/5/6/7/8/9"), "9 levels rejected")
        XCTAssertNil(parse("state=working:id=a//b"))
        XCTAssertNil(parse("state=working:id=a/"))
        XCTAssertNil(parse("state=working:id=/a"))
        XCTAssertNil(parse("state=working:id=a b"))
        XCTAssertNil(parse("state=working:id=a;b"))
        XCTAssertNil(parse("state=working:id=a:b"))
        XCTAssertNil(parse("state=working:id=é"))
        XCTAssertNil(parse("state=working:id=\(String(repeating: "x", count: 33))"), "segment > 32")
        XCTAssertEqual(parse("state=working:id=\(String(repeating: "x", count: 32))")?.id.count, 32)
        let tooLongPath = (0..<4).map { _ in String(repeating: "y", count: 32) }.joined(separator: "/") // 131 > 128
        XCTAssertNil(parse("state=working:id=\(tooLongPath)"))
        let longestPath = (0..<3).map { _ in String(repeating: "y", count: 32) }.joined(separator: "/") // 98
        XCTAssertEqual(parse("state=working:id=\(longestPath)")?.id, longestPath)
        XCTAssertEqual(parse("state=working:id=")?.id, "", "explicit empty id addresses the root")
    }

    // MARK: - Parser: clear and probe

    func testClear() {
        XCTAssertEqual(parse("state=clear"), ProgramStatusReport(isClear: true, state: nil, id: ""))
        XCTAssertEqual(parse("state=clear:id=a/b"), ProgramStatusReport(isClear: true, state: nil, id: "a/b"))
        XCTAssertTrue(report(.idle, id: "x").isRoot == false)
    }

    func testProbeDetection() {
        XCTAssertTrue(ProgramStatusParser.isProbe(Data("?".utf8)))
        XCTAssertFalse(ProgramStatusParser.isProbe(Data("?:states=idle,working,done,blocked,error".utf8)), "the reply is not a probe")
        XCTAssertFalse(ProgramStatusParser.isProbe(Data()))
        XCTAssertFalse(ProgramStatusParser.isProbe(Data("state=working".utf8)))
        XCTAssertFalse(ProgramStatusParser.isProbe(Data(" ? ".utf8)))
    }

    func testProbeReplyBytes() {
        let reply = ProgramStatusParser.probeReply
        XCTAssertTrue(reply.starts(with: Data("\u{1B}]7501;?".utf8)))
        XCTAssertTrue(reply.suffix(2).elementsEqual([0x1B, 0x5C]), "terminated by ESC \\")
        XCTAssertTrue(reply.contains(Data("states=idle,working,done,blocked,error".utf8)))
        XCTAssertTrue(reply.contains(Data("kinds=permission,question,auth".utf8)))
        // The reply is not itself a probe; it is a 7501 OSC that does not parse as a report,
        // so the filter drops it in replay mode and forwards it live.
        var tokenizer = ControlSequenceTokenizer()
        let tokens = tokenizer.tokenize(reply)
        XCTAssertEqual(tokens.count, 1)
        XCTAssertEqual(tokens.first?.kind, .osc)
        var replay = ReplayFilter(isReplay: true)
        XCTAssertEqual(replay.process(tokens[0]), [.drop])
        var live = ReplayFilter(isReplay: false)
        XCTAssertEqual(live.process(tokens[0]), [.replay(reply)])
    }

    // MARK: - Parser: limits and malformed input

    func testSizeLimits() {
        XCTAssertNil(parse(""), "empty payload")
        XCTAssertNil(parse("state=working:msg=" + String(repeating: "A", count: 4200)), "total > 4096 bytes")
        XCTAssertNotNil(parse("state=working:msg=\(b64(String(repeating: "a", count: 2048)))"), "msg = 2048 bytes is allowed")
        XCTAssertNil(parse("state=working:msg=\(b64(String(repeating: "a", count: 2049)))"), "msg > 2048 bytes")
        XCTAssertNotNil(parse("state=done:title=\(b64(String(repeating: "t", count: 192)))"))
        XCTAssertNil(parse("state=done:title=\(b64(String(repeating: "t", count: 193)))"))
        XCTAssertNotNil(parse("state=done:app=\(String(repeating: "a", count: 32))"))
        XCTAssertNil(parse("state=done:app=\(String(repeating: "a", count: 33))"))
        XCTAssertNil(parse("state=done:app=claude code"))
        XCTAssertNil(parse("state=done:app="))
        XCTAssertNil(parse("state=done:app=/usr/bin/pi"))
    }

    func testMalformedReports() {
        for text in ["state", "=working", "state=working:", "state=working::app=pi", "state=working:state=idle",
                     "app=pi", "state=paused", "STATE=working", "state=Working", ":", "::"] {
            XCTAssertNil(parse(text), "expected nil for \(text.debugDescription)")
        }
    }

    func testInvalidUTF8IsRejected() {
        XCTAssertNil(ProgramStatusParser.parse(payload: Data([0x73, 0x74, 0x61, 0x74, 0x65, 0x3D, 0x77, 0x6F, 0x72, 0x6B, 0x69, 0x6E, 0x67, 0xFF])))
        XCTAssertNotNil(ProgramStatusParser.parse(payload: Data("state=working".utf8)))
    }

    func testUnknownKeysAreIgnored() {
        let parsed = parse("state=done:future=1:another=x")
        XCTAssertEqual(parsed?.state, .done)
    }

    // MARK: - Tracker

    func testTrackerApplyAndSnapshot() {
        var tracker = ProgramStatusTracker()
        XCTAssertNil(tracker.snapshot())
        XCTAssertTrue(tracker.mapsProgressReports)
        XCTAssertEqual(tracker.recordCount, 0)

        tracker.apply(parse("state=working:app=pi:msg=\(b64("thinking"))")!, at: t0)
        XCTAssertEqual(tracker.root?.state, .working)
        XCTAssertEqual(tracker.root?.app, "pi")
        XCTAssertEqual(tracker.root?.message, "thinking")
        XCTAssertEqual(tracker.root?.since, t0)
        XCTAssertTrue(tracker.children.isEmpty)
        XCTAssertFalse(tracker.mapsProgressReports)
        XCTAssertEqual(tracker.snapshot()?.records, [tracker.root!])

        tracker.apply(parse("state=blocked:id=teammate:kind=permission")!, at: t1)
        XCTAssertEqual(tracker.children["teammate"]?.state, .blocked)
        XCTAssertEqual(tracker.children["teammate"]?.kind, .permission)
        XCTAssertEqual(tracker.children["teammate"]?.since, t1)
        XCTAssertEqual(tracker.recordCount, 2)
        tracker.apply(parse("state=done:id=alpha")!, at: t1)
        let snapshot = tracker.snapshot()
        XCTAssertEqual(snapshot?.records.map(\.id), ["", "alpha", "teammate"], "root first, children sorted by id")
        XCTAssertEqual(snapshot?.records.map(\.state), [.working, .done, .blocked])
    }

    func testTrackerReplacesWholesaleButKeepsSinceWhileStateIsUnchanged() {
        var tracker = ProgramStatusTracker()
        tracker.apply(parse("state=working:msg=\(b64("a"))")!, at: t0)
        tracker.apply(parse("state=working:msg=\(b64("b"))")!, at: t1)
        XCTAssertEqual(tracker.root?.message, "b")
        XCTAssertEqual(tracker.root?.since, t0, "same state keeps `since`")
        tracker.apply(parse("state=done")!, at: t2)
        XCTAssertEqual(tracker.root?.state, .done)
        XCTAssertNil(tracker.root?.message, "replaced wholesale")
        XCTAssertEqual(tracker.root?.since, t2)
    }

    func testTrackerPromptStartDropsWorkingBlockedIdleButKeepsDoneAndError() {
        var tracker = ProgramStatusTracker()
        tracker.apply(report(.working), at: t0)
        tracker.apply(report(.blocked, id: "a"), at: t0)
        tracker.apply(report(.done, id: "b"), at: t0)
        tracker.apply(report(.error, id: "c"), at: t0)
        tracker.apply(report(.idle, id: "d"), at: t0)
        tracker.promptStarted(at: t1)
        XCTAssertNil(tracker.root)
        XCTAssertEqual(Set(tracker.children.keys), ["b", "c"])
        XCTAssertEqual(tracker.children["b"]?.since, t0, "surviving records are untouched")
        XCTAssertEqual(tracker.children["c"]?.state, .error)
    }

    func testTrackerProcessExitDropsWorkingBlockedIdle() {
        var tracker = ProgramStatusTracker()
        tracker.apply(report(.working), at: t0)
        tracker.apply(report(.blocked, id: "a"), at: t0)
        tracker.apply(report(.done, id: "b"), at: t0)
        tracker.apply(report(.idle, id: "d"), at: t0)
        tracker.processExited(at: t1)
        XCTAssertNil(tracker.root)
        XCTAssertEqual(Set(tracker.children.keys), ["b"])
    }

    func testTrackerClearRemovesRecordAndDescendants() {
        var tracker = ProgramStatusTracker()
        tracker.apply(report(.working), at: t0)
        tracker.apply(report(.done, id: "a"), at: t0)
        tracker.apply(report(.done, id: "a/b"), at: t0)
        tracker.apply(report(.done, id: "a/b/c"), at: t0)
        tracker.apply(report(.done, id: "ab"), at: t0) // same prefix, different segment
        tracker.apply(report(.done, id: "x/a"), at: t0) // "a" is not an ancestor
        tracker.apply(ProgramStatusReport(isClear: true, state: nil, id: "a"), at: t1)
        XCTAssertEqual(Set(tracker.children.keys), ["ab", "x/a"], "a, a/b and a/b/c removed; siblings untouched")
        XCTAssertNotNil(tracker.root)
        tracker.apply(ProgramStatusReport(isClear: true, state: nil), at: t1)
        XCTAssertNil(tracker.root)
        XCTAssertTrue(tracker.children.isEmpty)
        XCTAssertNil(tracker.snapshot())
    }

    func testTrackerRecordCap() {
        var tracker = ProgramStatusTracker()
        for index in 0..<300 {
            tracker.apply(report(.done, id: "r\(index)"), at: t0)
        }
        XCTAssertEqual(tracker.recordCount, ProgramStatusTracker.maxRecords)
        // No root record in this test, so all 256 slots are children.
        XCTAssertNotNil(tracker.children["r255"], "r0...r255 = 256 records")
        XCTAssertNil(tracker.children["r256"], "records beyond the cap are ignored")
        tracker.apply(report(.error, id: "r255"), at: t1)
        XCTAssertEqual(tracker.children["r255"]?.state, .error, "existing records can still be updated at the cap")

        var noRoot = ProgramStatusTracker()
        for index in 0..<300 {
            noRoot.apply(report(.done, id: "r\(index)"), at: t0)
        }
        XCTAssertEqual(noRoot.recordCount, ProgramStatusTracker.maxRecords)
        XCTAssertNotNil(noRoot.children["r255"])
        XCTAssertNil(noRoot.children["r256"])
    }

    func testTrackerMapsProgressReportsOnlyUntilFirst7501() {
        var tracker = ProgramStatusTracker()
        tracker.progressReport(state: 40, at: t0)
        XCTAssertEqual(tracker.root?.state, .working)
        XCTAssertEqual(tracker.root?.progress, 40)
        XCTAssertEqual(tracker.root?.since, t0)
        XCTAssertTrue(tracker.mapsProgressReports)
        tracker.progressReport(state: nil, at: t1)
        XCTAssertNil(tracker.root?.progress)
        XCTAssertEqual(tracker.root?.since, t0, "updates keep `since`")
        tracker.progressCleared(at: t1)
        XCTAssertNil(tracker.root)
        tracker.progressReport(state: 120, at: t1)
        XCTAssertEqual(tracker.root?.progress, 100, "clamped to 100")
        tracker.progressReport(state: -5, at: t1)
        XCTAssertEqual(tracker.root?.progress, 0, "clamped to 0")
        tracker.progressReport(state: .nan, at: t1)
        XCTAssertNil(tracker.root?.progress, "non-finite = indeterminate")

        tracker.apply(report(.idle), at: t2)
        XCTAssertFalse(tracker.mapsProgressReports)
        tracker.apply(ProgramStatusReport(isClear: true, state: nil), at: t2)
        XCTAssertNil(tracker.root)
        tracker.progressReport(state: 50, at: t2)
        XCTAssertNil(tracker.root, "progress is ignored once a 7501 report was seen")
        tracker.progressCleared(at: t2)

        var fresh = ProgramStatusTracker()
        fresh.apply(ProgramStatusReport(isClear: true, state: nil), at: t0)
        XCTAssertFalse(fresh.mapsProgressReports, "a clear report also stops the mapping")
    }

    func testTrackerOSC9ProgressMapping() {
        var tracker = ProgramStatusTracker()
        XCTAssertEqual(ReplayFilter.osc9Progress(in: Data("4;1;25".utf8)), OSC9Progress(state: 1, percent: 25))
        XCTAssertEqual(ReplayFilter.osc9Progress(in: Data("4;3".utf8)), OSC9Progress(state: 3, percent: nil))
        tracker.apply(ReplayFilter.osc9Progress(in: Data("4;1;25".utf8))!, at: t0)
        XCTAssertEqual(tracker.root?.state, .working)
        XCTAssertEqual(tracker.root?.progress, 25)
        tracker.apply(ReplayFilter.osc9Progress(in: Data("4;2;80".utf8))!, at: t1)
        XCTAssertEqual(tracker.root?.state, .error)
        XCTAssertEqual(tracker.root?.progress, 80)
        tracker.apply(ReplayFilter.osc9Progress(in: Data("4;4;80".utf8))!, at: t1)
        XCTAssertEqual(tracker.root?.state, .error, "pause preserves the existing progress state")
        tracker.apply(ReplayFilter.osc9Progress(in: Data("4;3".utf8))!, at: t1)
        XCTAssertEqual(tracker.root?.state, .working)
        XCTAssertNil(tracker.root?.progress)
        tracker.apply(ReplayFilter.osc9Progress(in: Data("4;0".utf8))!, at: t1)
        XCTAssertNil(tracker.root)
    }

    func testTrackerReplaceSyncsAuthoritativeRemoteSnapshot() {
        var tracker = ProgramStatusTracker()
        let working = ProgramStatusSnapshot(records: [
            ProgramStatusRecord(state: .working, id: "", app: "antigravity", since: t0),
        ])
        XCTAssertTrue(tracker.replace(with: working))
        XCTAssertEqual(tracker.snapshot(), working)
        XCTAssertFalse(tracker.mapsProgressReports, "remote 7501 app locks out OSC 9;4 fallback")
        XCTAssertFalse(tracker.replace(with: working), "identical snapshot is a no-op")

        let blocked = ProgramStatusSnapshot(records: [
            ProgramStatusRecord(state: .blocked, id: "", kind: .permission, app: "antigravity", since: t1),
        ])
        XCTAssertTrue(tracker.replace(with: blocked))
        XCTAssertEqual(tracker.root?.state, .blocked)
        XCTAssertEqual(tracker.root?.kind, .permission)

        XCTAssertTrue(tracker.replace(with: nil))
        XCTAssertNil(tracker.snapshot())
        XCTAssertFalse(tracker.replace(with: nil))
    }

    func testEffectiveAppInheritsFromNearestAncestor() {
        let snapshot = ProgramStatusSnapshot(records: [
            ProgramStatusRecord(state: .working, id: "", app: "claude-code", since: t0),
            ProgramStatusRecord(state: .done, id: "a", app: nil, since: t0),
            ProgramStatusRecord(state: .done, id: "a/b", app: nil, since: t0),
            ProgramStatusRecord(state: .done, id: "x", app: "pi", since: t0),
            ProgramStatusRecord(state: .done, id: "x/y", app: nil, since: t0),
        ])
        XCTAssertEqual(snapshot.effectiveApp(for: snapshot.records[1]), "claude-code")
        XCTAssertEqual(snapshot.effectiveApp(for: snapshot.records[2]), "claude-code")
        XCTAssertEqual(snapshot.effectiveApp(for: snapshot.records[4]), "pi")
        XCTAssertEqual(snapshot.effectiveApp(for: snapshot.records[0]), "claude-code")
        let orphan = ProgramStatusSnapshot(records: [ProgramStatusRecord(state: .done, id: "a/b", app: nil, since: t0)])
        XCTAssertNil(orphan.effectiveApp(for: orphan.records[0]))
    }

    func testRecordsAreCodable() throws {
        let snapshot = ProgramStatusSnapshot(records: [
            ProgramStatusRecord(state: .blocked, id: "", kind: .auth, progress: 1.5, app: "codex", title: "t", message: "m", since: t0),
        ])
        let data = try DaemonMessageCoding.encode(snapshot)
        XCTAssertEqual(try DaemonMessageCoding.decode(ProgramStatusSnapshot.self, from: data), snapshot)
    }
}
