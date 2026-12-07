//
//  ReplayFilterTests.swift
//  TreemuxTests
//

import XCTest
@testable import Treemux

final class ReplayFilterTests: XCTestCase {

    private let esc = "\u{1B}"
    private let bel = "\u{07}"

    private func d(_ text: String) -> Data { Data(text.utf8) }

    /// Tokenizes `bytes` and feeds every token through a fresh filter.
    private func run(_ bytes: Data, isReplay: Bool) -> (decisions: [ReplayDecision], filter: ReplayFilter) {
        var tokenizer = ControlSequenceTokenizer()
        var filter = ReplayFilter(isReplay: isReplay)
        var decisions: [ReplayDecision] = []
        tokenizer.feed(bytes) { token in decisions += filter.process(token) }
        return (decisions, filter)
    }

    private func replay(_ bytes: Data) -> [ReplayDecision] { run(bytes, isReplay: true).decisions }
    private func live(_ bytes: Data) -> [ReplayDecision] { run(bytes, isReplay: false).decisions }

    private func token(_ bytes: Data) -> ControlSequenceToken {
        var tokenizer = ControlSequenceTokenizer()
        let tokens = tokenizer.tokenize(bytes)
        XCTAssertEqual(tokens.count, 1, "expected exactly one token in \(bytes.map { String(format: "%02x", $0) }.joined())")
        return tokens[0]
    }

    private func status(_ state: AgentState, id: String = "", app: String? = nil, kind: AgentBlockedKind? = nil,
                        progress: Double? = nil, title: String? = nil, message: String? = nil) -> ProgramStatusReport {
        ProgramStatusReport(isClear: false, state: state, id: id, kind: kind, progress: progress, app: app, title: title, message: message)
    }

    private let mac64 = String(repeating: "0", count: 64)
    private var resumeOSC: Data { d("\(esc)]7577;pid=123:time=1700000000:argv=cGk=,LS1zZXNzaW9u,eHh4eA==:cwd=L2Zvbw==:mac=\(mac64)\(esc)\\") }

    // MARK: - Basics

    func testTextAndEscapeSequencesAlwaysReplay() {
        XCTAssertEqual(replay(d("hello")), [.replay(d("hello"))])
        XCTAssertEqual(live(d("hello")), [.replay(d("hello"))])
        for bytes in [d("\(esc)(B"), d("\(esc)7"), d("\(esc)="), d("\(esc)\\"), d("\(esc)^pm\(esc)\\"), d("\(esc)Xsos\(esc)\\")] {
            XCTAssertEqual(replay(bytes), [.replay(bytes)])
            XCTAssertEqual(live(bytes), [.replay(bytes)])
        }
    }

    func testFedBytesCountsEveryTokenIncludingDroppedOnes() {
        var filter = ReplayFilter(isReplay: true)
        for bytes in [d("abc"), d("\(esc)[c"), d("\(esc)]52;c;?\(bel)"), d("\(bel)")] {
            _ = filter.process(token(bytes))
        }
        XCTAssertEqual(filter.fedBytes, UInt64(3 + 3 + 9 + 1))
        XCTAssertEqual(filter.lastCheckpointOffset, 0)
        XCTAssertNil(filter.lastCheckpoint)
    }

    func testBELBecomesOfflineEventInReplayAndIsDroppedLive() {
        XCTAssertEqual(replay(d("\(bel)")), [.offlineEvent(.bell, title: nil, body: nil)])
        XCTAssertEqual(live(d("\(bel)")), [.drop])
        // Mixed with text so the BEL is its own token.
        XCTAssertEqual(replay(d("done\(bel)")), [.replay(d("done")), .offlineEvent(.bell, title: nil, body: nil)])
    }

    // MARK: - Queries

    func testQueriesAreDroppedInReplayModeAndForwardedLive() {
        let queries = [
            "\(esc)[c", "\(esc)[>c", "\(esc)[=c", "\(esc)[0c",                 // DA1 / DA2 / DA3
            "\(esc)[5n", "\(esc)[6n", "\(esc)[?6n", "\(esc)[?25n",             // DSR / CPR
            "\(esc)[>q", "\(esc)[>0q",                                      // XTVERSION
            "\(esc)[14t", "\(esc)[16t", "\(esc)[18t", "\(esc)[19t", "\(esc)[21t", "\(esc)[14;2t", "\(esc)[?4t", // size reports
            "\(esc)[?2026$p", "\(esc)[?1;1$p",                              // DECRQM
            "\(esc)[?u",                                                    // kitty keyboard query
        ]
        for query in queries {
            XCTAssertEqual(replay(d(query)), [.drop], query)
            XCTAssertEqual(live(d(query)), [.replay(d(query))], query)
        }
    }

    func testNonQuerySequencesReplayInBothModes() {
        let keep = [
            "\(esc)[31m", "\(esc)[38;2;1;2;3m", "\(esc)[0m",               // SGR
            "\(esc)[5 q", "\(esc)[0 q", "\(esc)[1;2 q",                    // cursor style (space intermediate)
            "\(esc)[>1u", "\(esc)[<u", "\(esc)[=1;2u", "\(esc)[>4m",       // kitty keyboard push/pop/set, modifyOtherKeys
            "\(esc)[8;24;80t", "\(esc)[22;0t", "\(esc)[23t",               // window resize / title stack
            "\(esc)[2;3H", "\(esc)[0J", "\(esc)[3J", "\(esc)[K",           // cursor / erase
            "\(esc)[?2004h", "\(esc)[?25l",                               // modes
        ]
        for sequence in keep {
            XCTAssertEqual(replay(d(sequence)), [.replay(d(sequence))], sequence)
            XCTAssertEqual(live(d(sequence)), [.replay(d(sequence))], sequence)
        }
    }

    // MARK: - Checkpoints

    func testAlternateScreenCheckpoints() {
        var filter = ReplayFilter(isReplay: true)
        let enter = d("\(esc)[?1049h")
        XCTAssertEqual(filter.process(token(enter)), [.replay(enter)])
        XCTAssertEqual(filter.lastCheckpoint, .alternateScreenEnter)
        XCTAssertEqual(filter.lastCheckpointOffset, 8)

        let leave = d("\(esc)[?1049l")
        XCTAssertEqual(filter.process(token(leave)), [.replay(leave)])
        XCTAssertEqual(filter.lastCheckpoint, .alternateScreenExit)
        XCTAssertEqual(filter.lastCheckpointOffset, 16)
        XCTAssertFalse(filter.inAlternateScreen)

        // Legacy alt-screen 47 / 1047 and combined parameter lists count too.
        for sequence in ["\(esc)[?47h", "\(esc)[?1047h", "\(esc)[?1;1049h", "\(esc)[?2004;1049h"] {
            _ = filter.process(token(d(sequence)))
            XCTAssertEqual(filter.lastCheckpoint, .alternateScreenEnter, sequence)
        }
        for sequence in ["\(esc)[?47l", "\(esc)[?1047l"] {
            _ = filter.process(token(d(sequence)))
            XCTAssertEqual(filter.lastCheckpoint, .alternateScreenExit, sequence)
        }

        // Unrelated modes do not move the checkpoint.
        let offset = filter.lastCheckpointOffset
        for sequence in ["\(esc)[?2004h", "\(esc)[?1048h", "\(esc)[?25l", "\(esc)[?1000h", "\(esc)[?7h"] {
            _ = filter.process(token(d(sequence)))
            XCTAssertEqual(filter.lastCheckpointOffset, offset, sequence)
        }
        // Checkpoints are recorded in live mode as well.
        var liveFilter = ReplayFilter(isReplay: false)
        _ = liveFilter.process(token(leave))
        XCTAssertEqual(liveFilter.lastCheckpoint, .alternateScreenExit)
    }

    func testClearScreenCheckpoints() {
        for sequence in ["\(esc)[2J", "\(esc)[H", "\(esc)[1;1H", "\(esc)[0;0H", "\(esc)[;H", "\(esc)[f", "\(esc)[1;1f", "\(esc)[0;0f"] {
            var filter = ReplayFilter(isReplay: true)
            let bytes = d(sequence)
            XCTAssertEqual(filter.process(token(bytes)), [.replay(bytes)], sequence)
            XCTAssertEqual(filter.lastCheckpoint, .clearScreen, sequence)
            XCTAssertEqual(filter.lastCheckpointOffset, UInt64(bytes.count), sequence)
        }
        for sequence in ["\(esc)[5;10H", "\(esc)[2;3H", "\(esc)[2;1H", "\(esc)[;5H", "\(esc)[0J", "\(esc)[3J", "\(esc)[J", "\(esc)[?2J", "\(esc)[1J"] {
            var filter = ReplayFilter(isReplay: true)
            _ = filter.process(token(d(sequence)))
            XCTAssertNil(filter.lastCheckpoint, "\(sequence) is not a full redraw point")
        }
    }

    func testHomeFollowedByEraseToEndIsACheckpointAtTheHome() {
        var filter = ReplayFilter(isReplay: true)
        let home = d("\(esc)[H")
        let erase = d("\(esc)[0J")
        _ = filter.process(token(home))
        XCTAssertEqual(filter.lastCheckpoint, .clearScreen)
        XCTAssertEqual(filter.lastCheckpointOffset, 3)
        _ = filter.process(token(erase))
        XCTAssertEqual(filter.lastCheckpointOffset, 3, "the erase itself is not a checkpoint")
        XCTAssertEqual(replay(home + erase), [.replay(home), .replay(erase)])
    }

    func testPromptStartCheckpointFromOSC133A() {
        let bytes = d("\(esc)]133;A\(esc)\\")
        var filter = ReplayFilter(isReplay: true)
        XCTAssertEqual(filter.process(token(bytes)), [.replay(bytes)])
        XCTAssertEqual(filter.lastCheckpoint, .promptStart)
        XCTAssertEqual(filter.lastCheckpointOffset, 9)

        let claudeStyle = d("\(esc)]133;A;redraw=0\(bel)")
        XCTAssertEqual(filter.process(token(claudeStyle)), [.replay(claudeStyle)])
        XCTAssertEqual(filter.lastCheckpointOffset, UInt64(9 + claudeStyle.count))

        // Other markers replay without moving the checkpoint.
        let offset = filter.lastCheckpointOffset
        for sequence in ["\(esc)]133;B\(esc)\\", "\(esc)]133;C\(esc)\\", "\(esc)]133;D;127\(esc)\\", "\(esc)]133;D\(esc)\\", "\(esc)]633;A\(bel)"] {
            XCTAssertEqual(filter.process(token(d(sequence))), [.replay(d(sequence))], sequence)
            XCTAssertEqual(filter.lastCheckpointOffset, offset, sequence)
        }
        XCTAssertEqual(live(bytes), [.replay(bytes)])
        XCTAssertEqual(ReplayFilter.commandExitCode(in: d("133;D;127")), 127)
        XCTAssertEqual(ReplayFilter.commandExitCode(in: d("133;D")), nil)
        XCTAssertEqual(ReplayFilter.commandExitCode(in: d("133;A")), nil)
    }

    // MARK: - OSC 7501 / 7577

    func testProbeYieldsProbeDecisionInBothModes() {
        let bytes = d("\(esc)]7501;?\(esc)\\")
        XCTAssertEqual(replay(bytes), [.probe])
        XCTAssertEqual(live(bytes), [.probe])
        let viaBEL = d("\(esc)]7501;?\(bel)")
        XCTAssertEqual(replay(viaBEL), [.probe])
    }

    func testProgramStatusReportIsParsedInBothModes() {
        let bytes = d("\(esc)]7501;state=working:app=pi\(esc)\\")
        let report = status(.working, app: "pi")
        XCTAssertEqual(replay(bytes), [.programStatus(report)], "replay mode parses but does not replay")
        XCTAssertEqual(live(bytes), [.replay(bytes), .programStatus(report)], "live mode forwards and parses")

        let blocked = d("\(esc)]7501;state=blocked:kind=permission:id=teammate:progress=40\(bel)")
        XCTAssertEqual(replay(blocked), [.programStatus(status(.blocked, id: "teammate", kind: .permission, progress: 40))])
        let clear = d("\(esc)]7501;state=clear:id=teammate\(esc)\\")
        XCTAssertEqual(replay(clear), [.programStatus(ProgramStatusReport(isClear: true, state: nil, id: "teammate"))])
    }

    func testMalformed7501IsDroppedOnlyInReplayMode() {
        let bytes = d("\(esc)]7501;state=bogus\(esc)\\")
        XCTAssertEqual(replay(bytes), [.drop])
        XCTAssertEqual(live(bytes), [.replay(bytes)])
        let noPayload = d("\(esc)]7501\(esc)\\")
        XCTAssertEqual(replay(noPayload), [.drop])
    }

    func testProgramResumeParsedLiveAndDroppedInReplay() {
        let report = ProgramResumeReport(
            pid: 123, time: Date(timeIntervalSince1970: 1_700_000_000), argv: ["pi", "--session", "xxxx"],
            cwd: "/foo", need: [], isClear: false, mac: Data(repeating: 0, count: 32),
            signedBody: d("pid=123:time=1700000000:argv=cGk=,LS1zZXNzaW9u,eHh4eA==:cwd=L2Zvbw==")
        )
        XCTAssertEqual(live(resumeOSC), [.replay(resumeOSC), .programResume(report)])
        XCTAssertEqual(replay(resumeOSC), [.drop])
        // A malformed 7577 is forwarded live (harmless) and dropped in replay.
        let malformed = d("\(esc)]7577;garbage\(esc)\\")
        XCTAssertEqual(live(malformed), [.replay(malformed)])
        XCTAssertEqual(replay(malformed), [.drop])
    }

    // MARK: - Notifications

    func testOSC9BecomesOfflineEventInReplayAndIsDroppedLive() {
        let bytes = d("\(esc)]9;Build finished\(bel)")
        XCTAssertEqual(replay(bytes), [.offlineEvent(.notify, title: nil, body: "Build finished")])
        XCTAssertEqual(live(bytes), [.drop])
        XCTAssertEqual(replay(d("\(esc)]9;\(bel)")), [.offlineEvent(.notify, title: nil, body: "")])
    }

    func testOSC777NotifyCommandBecomesOfflineEvent() {
        let bytes = d("\(esc)]777;notify;Build done;treemux compiled\(esc)\\")
        XCTAssertEqual(replay(bytes), [.offlineEvent(.notify, title: "Build done", body: "treemux compiled")])
        XCTAssertEqual(live(bytes), [.drop])
        let titleOnly = d("\(esc)]777;notify;Just a title\(bel)")
        XCTAssertEqual(replay(titleOnly), [.offlineEvent(.notify, title: "Just a title", body: nil)])
        // Only the `notify` command is an event; other commands pass through untouched.
        for other in ["\(esc)]777;other;x\(bel)", "\(esc)]777;notify\(bel)"] {
            XCTAssertEqual(replay(d(other)), [.replay(d(other))], other)
            XCTAssertEqual(live(d(other)), [.replay(d(other))], other)
        }
    }

    func testOSC99KittyNotificationBecomesOfflineEvent() {
        let bytes = d("\(esc)]99;i=1:2-D 5;Hello\(bel)")
        XCTAssertEqual(replay(bytes), [.offlineEvent(.notify, title: nil, body: "Hello")])
        XCTAssertEqual(live(bytes), [.drop])
        let emptyMetadata = d("\(esc)]99;;Hello again\(esc)\\")
        XCTAssertEqual(replay(emptyMetadata), [.offlineEvent(.notify, title: nil, body: "Hello again")])
        let close = d("\(esc)]99;c\(bel)")
        XCTAssertEqual(replay(close), [.replay(close)], "close-notification is not an event")
        XCTAssertEqual(live(close), [.replay(close)])
    }

    func testOSC9ProgressIsNotANotification() {
        for sequence in ["\(esc)]9;4;1;25\(bel)", "\(esc)]9;4;3\(esc)\\", "\(esc)]9;4;0\(bel)", "\(esc)]9;4;2;80\(bel)"] {
            XCTAssertEqual(replay(d(sequence)), [.drop], sequence)
            XCTAssertEqual(live(d(sequence)), [.replay(d(sequence))], sequence)
        }
        // `9;4` with no state field is a plain notification whose text happens to be "4".
        XCTAssertEqual(replay(d("\(esc)]9;4\(bel)")), [.offlineEvent(.notify, title: nil, body: "4")])
    }

    // MARK: - Side effects

    func testOSC52AndOSC50AreDroppedInReplayMode() {
        for sequence in ["\(esc)]52;c;?\(bel)", "\(esc)]52;s;?\(esc)\\", "\(esc)]52;c;aGVsbG8=\(bel)", "\(esc)]52; UserSelection \(bel)",
                         "\(esc)]50;Menlo\(bel)", "\(esc)]50;Default=Menlo\(esc)\\"] {
            XCTAssertEqual(replay(d(sequence)), [.drop], sequence)
            XCTAssertEqual(live(d(sequence)), [.replay(d(sequence))], sequence)
        }
    }

    func testColorQueriesAreDroppedButColorSettingsReplay() {
        for sequence in ["\(esc)]10;?\(bel)", "\(esc)]11;?\(esc)\\", "\(esc)]12;?\(bel)", "\(esc)]4;1;?\(bel)",
                         "\(esc)]4;1;rgb:00/00/00;2;?\(bel)", "\(esc)]110;?\(bel)", "\(esc)]119;?\(bel)", "\(esc)]21;?\(bel)"] {
            XCTAssertEqual(replay(d(sequence)), [.drop], sequence)
            XCTAssertEqual(live(d(sequence)), [.replay(d(sequence))], sequence)
        }
        for sequence in ["\(esc)]10;rgb:ff/ff/ff\(bel)", "\(esc)]4;1;#ff0000\(bel)", "\(esc)]4;1;rgb:1/1/1;2;rgb:2/2/2\(bel)",
                         "\(esc)]104\(bel)", "\(esc)]110\(bel)", "\(esc)]12;#123456\(bel)", "\(esc)]21;block\(bel)"] {
            XCTAssertEqual(replay(d(sequence)), [.replay(d(sequence))], sequence)
            XCTAssertEqual(live(d(sequence)), [.replay(d(sequence))], sequence)
        }
    }

    func testDCSQueriesAreDroppedButPassthroughAndImagesReplay() {
        for sequence in ["\(esc)P+q544e\(esc)\\", "\(esc)P+ q 544e\(esc)\\", "\(esc)P$qm\(esc)\\", "\(esc)P$q\"p\(esc)\\",
                         "\(esc)P@a=q\(esc)\\", "\(esc)P@i=31,a=q\(esc)\\", "\(esc)P@t=i\(esc)\\", "\(esc)P@t=T\(esc)\\", "\(esc)P@a=I\(esc)\\"] {
            XCTAssertEqual(replay(d(sequence)), [.drop], sequence)
            XCTAssertEqual(live(d(sequence)), [.replay(d(sequence))], sequence)
        }
        for sequence in ["\(esc)P@a=T,f=100;AAAA\(esc)\\", "\(esc)P@i=31,a=p\(esc)\\", "\(esc)Ptmux;hidden\(esc)\\", "\(esc)P1+r544e=787465726d\(esc)\\"] {
            XCTAssertEqual(replay(d(sequence)), [.replay(d(sequence))], sequence)
            XCTAssertEqual(live(d(sequence)), [.replay(d(sequence))], sequence)
        }
    }

    func testKittyGraphicsAPCQueriesAreDroppedButImagesAndITerm2ImagesReplay() {
        for sequence in ["\(esc)_Ga=q\(esc)\\", "\(esc)_Gt=i\(esc)\\", "\(esc)_Ga=I\(esc)\\", "\(esc)_Gt=T\(esc)\\"] {
            XCTAssertEqual(replay(d(sequence)), [.drop], sequence)
            XCTAssertEqual(live(d(sequence)), [.replay(d(sequence))], sequence)
        }
        let image = d("\(esc)_Ga=T,f=100,a=100,t=24,c=20;AAAA\(esc)\\")
        XCTAssertEqual(replay(image), [.replay(image)])
        let put = d("\(esc)_Ga=p,i=31\(esc)\\")
        XCTAssertEqual(replay(put), [.replay(put)])
        let iterm = d("\(esc)]1337;File=inline=1;width=10:AAAA\(bel)")
        XCTAssertEqual(replay(iterm), [.replay(iterm)])
        let iTermOther = d("\(esc)]1337;CurrentDir=/tmp\(bel)")
        XCTAssertEqual(replay(iTermOther), [.replay(iTermOther)])
    }

    func testTitlesAndDirectoryReplayInBothModes() {
        for sequence in ["\(esc)]0;my title\(bel)", "\(esc)]2;my title\(esc)\\", "\(esc)]1;icon\(bel)", "\(esc)]7;file://host/Users/me\(bel)",
                         "\(esc)]8;;https://example.com\(esc)\\", "\(esc)]133;C\(esc)\\", "\(esc)]633;P;C:\\\(bel)"] {
            XCTAssertEqual(replay(d(sequence)), [.replay(d(sequence))], sequence)
            XCTAssertEqual(live(d(sequence)), [.replay(d(sequence))], sequence)
        }
    }

    // MARK: - Checkpoint offsets over a stream

    func testOffsetsAreBytePositionsOfTokenEnds() {
        var filter = ReplayFilter(isReplay: true)
        var tokenizer = ControlSequenceTokenizer()
        let stream = d("abc\(esc)[?1049hde\(esc)[H\(esc)]133;A\(esc)\\f")
        tokenizer.feed(stream) { token in _ = filter.process(token) }
        // "abc"=3, "ESC[?1049h"=8 → 11; "de"=2, "ESC[H"=3 → 16; "ESC]133;A ESC\"=9 → 25; "f"=1 → 26
        XCTAssertEqual(filter.lastCheckpoint, .promptStart)
        XCTAssertEqual(filter.lastCheckpointOffset, 25)
        XCTAssertEqual(filter.fedBytes, UInt64(stream.count))
        XCTAssertEqual(filter.fedBytes, 26)

        // Text after the last checkpoint does not move it; a later clear screen does.
        let tail = d("xyz\(esc)[2J")
        tokenizer.feed(tail) { token in _ = filter.process(token) }
        XCTAssertEqual(filter.lastCheckpoint, .clearScreen)
        XCTAssertEqual(filter.lastCheckpointOffset, 26 + 3 + 4)
        XCTAssertEqual(filter.fedBytes, 33)
    }

    // MARK: - Helpers

    func testOSCNumberAndPayload() {
        XCTAssertEqual(ReplayFilter.oscNumber(d("7501;state=working")), 7501)
        XCTAssertEqual(ReplayFilter.oscNumber(d("0;title")), 0)
        XCTAssertEqual(ReplayFilter.oscNumber(d("1337;File=x")), 1337)
        XCTAssertEqual(ReplayFilter.oscNumber(d("133")), 133)
        XCTAssertNil(ReplayFilter.oscNumber(d("")))
        XCTAssertNil(ReplayFilter.oscNumber(d("abc;1")))
        XCTAssertNil(ReplayFilter.oscNumber(d("12x")))
        XCTAssertNil(ReplayFilter.oscNumber(d("12345678")), "code too long")
        XCTAssertNil(ReplayFilter.oscNumber(d(";x")))

        XCTAssertEqual(ReplayFilter.oscPayload(after: 7501, in: d("7501;state=working")), d("state=working"))
        XCTAssertEqual(ReplayFilter.oscPayload(after: 7501, in: d("7501;?")), d("?"))
        XCTAssertEqual(ReplayFilter.oscPayload(after: 7501, in: d("7501")), Data())
        XCTAssertNil(ReplayFilter.oscPayload(after: 7577, in: d("7501;x")))
        XCTAssertEqual(ReplayFilter.oscPayload(after: 9, in: d("9;4;1;25")), d("4;1;25"))
    }

    func testOSCBodyAndStringBody() {
        let osc = token(d("\(esc)]7501;x\(esc)\\"))
        XCTAssertEqual(ReplayFilter.oscBody(osc), d("7501;x"))
        XCTAssertNil(ReplayFilter.stringBody(osc))
        let oscBEL = token(d("\(esc)]0;t\(bel)"))
        XCTAssertEqual(ReplayFilter.oscBody(oscBEL), d("0;t"))
        let aborted = ControlSequenceToken(kind: .osc, raw: d("\(esc)]0;abc"), terminator: nil)
        XCTAssertEqual(ReplayFilter.oscBody(aborted), d("0;abc"))
        let dcs = token(d("\(esc)P+q544e\(esc)\\"))
        XCTAssertEqual(ReplayFilter.stringBody(dcs), d("+q544e"))
        XCTAssertNil(ReplayFilter.oscBody(dcs))
        XCTAssertEqual(ReplayFilter.stringBody(ControlSequenceToken(kind: .apc, raw: d("\(esc)_Ga=q\(esc)\\"), terminator: 0x1B)), d("Ga=q"))
        XCTAssertNil(ReplayFilter.stringBody(ControlSequenceToken(kind: .csi, raw: d("\(esc)[m"))))
    }

    func testOSC133MarkerAndProgressHelpers() {
        XCTAssertEqual(ReplayFilter.osc133Marker(in: d("133;A;redraw=0"))?.command, "A")
        XCTAssertEqual(ReplayFilter.osc133Marker(in: d("133;A;redraw=0"))?.params, ["redraw=0"])
        XCTAssertEqual(ReplayFilter.osc133Marker(in: d("133;D;127"))?.params, ["127"])
        XCTAssertEqual(ReplayFilter.osc133Marker(in: d("133;B"))?.params, [])
        XCTAssertNil(ReplayFilter.osc133Marker(in: d("133")))
        XCTAssertNil(ReplayFilter.osc133Marker(in: d("133;A extra")))
        XCTAssertNil(ReplayFilter.osc133Marker(in: d("9;x")))

        XCTAssertEqual(ReplayFilter.osc9Progress(in: d("4;1;25")), OSC9Progress(state: 1, percent: 25))
        XCTAssertEqual(ReplayFilter.osc9Progress(in: d("4;0")), OSC9Progress(state: 0, percent: nil))
        XCTAssertEqual(ReplayFilter.osc9Progress(in: d("4;3;12.5")), OSC9Progress(state: 3, percent: 12.5))
        XCTAssertNil(ReplayFilter.osc9Progress(in: d("Build finished")))
        XCTAssertNil(ReplayFilter.osc9Progress(in: d("4;x")))
        XCTAssertNil(ReplayFilter.osc9Progress(in: d("4")))
    }

    func testNotificationAndColorQueryHelpers() {
        XCTAssertEqual(ReplayFilter.osc777Notification(in: d("777;notify;t;b"))?.0, "t")
        XCTAssertEqual(ReplayFilter.osc777Notification(in: d("777;notify;t;b;c"))?.1, "b;c")
        let noTitle = ReplayFilter.osc777Notification(in: d("777;notify;;body"))
        XCTAssertNil(noTitle?.0, "empty title → nil")
        XCTAssertEqual(noTitle?.1, "body")
        let titleOnly = ReplayFilter.osc777Notification(in: d("777;notify;t"))
        XCTAssertEqual(titleOnly?.0, "t")
        XCTAssertNil(titleOnly?.1)
        XCTAssertNil(ReplayFilter.osc777Notification(in: d("777;notify")))
        XCTAssertNil(ReplayFilter.osc777Notification(in: d("777;other;t")))
        XCTAssertEqual(ReplayFilter.osc99Notification(in: d("99;i=1:2;Hello")), "Hello")
        XCTAssertNil(ReplayFilter.osc99Notification(in: d("99;c")))

        XCTAssertTrue(ReplayFilter.isColorQuery(d("1;?")))
        XCTAssertTrue(ReplayFilter.isColorQuery(d("?")))
        XCTAssertTrue(ReplayFilter.isColorQuery(d("1;rgb:1/1/1;2;?")))
        XCTAssertFalse(ReplayFilter.isColorQuery(d("rgb:00/00/00")))
        XCTAssertFalse(ReplayFilter.isColorQuery(d("1;#ff0000")))
        XCTAssertFalse(ReplayFilter.isColorQuery(d("")))

        XCTAssertTrue(ReplayFilter.isKittyGraphicsQuery(d("Ga=q")))
        XCTAssertTrue(ReplayFilter.isKittyGraphicsQuery(d("@a=q")))
        XCTAssertTrue(ReplayFilter.isKittyGraphicsQuery(d("@a=T,f=100,a=q;AAAA")), "a=q anywhere in the control data")
        XCTAssertTrue(ReplayFilter.isKittyGraphicsQuery(d("Gt=i")))
        XCTAssertTrue(ReplayFilter.isKittyGraphicsQuery(d("Gt=T")))
        XCTAssertTrue(ReplayFilter.isKittyGraphicsQuery(d("Ga=I")))
        XCTAssertFalse(ReplayFilter.isKittyGraphicsQuery(d("Ga=p")))
        XCTAssertFalse(ReplayFilter.isKittyGraphicsQuery(d("@a=T,f=100;AAAA")), "payload is not control data")
        XCTAssertFalse(ReplayFilter.isKittyGraphicsQuery(d("Xa=q")))
        XCTAssertFalse(ReplayFilter.isKittyGraphicsQuery(d("")))

        XCTAssertTrue(ReplayFilter.isDCSQuery(d("+q544e")))
        XCTAssertTrue(ReplayFilter.isDCSQuery(d("+ q 544e")))
        XCTAssertTrue(ReplayFilter.isDCSQuery(d("$qm")))
        XCTAssertTrue(ReplayFilter.isDCSQuery(d("@a=q")))
        XCTAssertFalse(ReplayFilter.isDCSQuery(d("tmux;hidden")))
        XCTAssertFalse(ReplayFilter.isDCSQuery(d("")))
    }

    func testTitleAndDirectoryHelpers() {
        XCTAssertEqual(ReplayFilter.oscTitle(in: d("0;my title")), "my title")
        XCTAssertEqual(ReplayFilter.oscTitle(in: d("2;my title")), "my title")
        XCTAssertNil(ReplayFilter.oscTitle(in: d("1;icon")))
        XCTAssertNil(ReplayFilter.oscTitle(in: d("7;/x")))

        XCTAssertEqual(ReplayFilter.oscDirectory(in: d("7;file://macbook.local/Users/me/My%20Project")), "/Users/me/My Project")
        XCTAssertEqual(ReplayFilter.oscDirectory(in: d("7;file:///abs/path")), "/abs/path")
        XCTAssertEqual(ReplayFilter.oscDirectory(in: d("7;file://host")), nil)
        XCTAssertEqual(ReplayFilter.oscDirectory(in: d("7;file://host/")), "/")
        XCTAssertNil(ReplayFilter.oscDirectory(in: d("7;http://host/path")))
        XCTAssertNil(ReplayFilter.oscDirectory(in: d("7;/plain/path")))
        XCTAssertEqual(ReplayFilter.oscDirectory(in: d("7;file://host/a%zzb")), "/a%zzb", "invalid escapes are kept verbatim")
        XCTAssertEqual(ReplayFilter.parseFileDirectory(fromPayload: d("file://macbook.local/Users/me/My%20Project")), "/Users/me/My Project")
        XCTAssertEqual(ReplayFilter.parseFileDirectory(fromPayload: d("file:///tmp")), "/tmp")
        XCTAssertNil(ReplayFilter.parseFileDirectory(fromPayload: d("7;file:///tmp")))
    }

    func testParseCSIAndClassification() {
        let alt = ReplayFilter.parseCSI(d("\(esc)[?1049h"))!
        XCTAssertEqual(alt, ParsedCSI(marker: 0x3F, parameters: Array(d("1049")), intermediates: [], final: 0x68))
        XCTAssertEqual(alt.numbers, [1049])
        XCTAssertEqual(ReplayFilter.checkpoint(for: alt), .alternateScreenEnter)

        let sgr = ReplayFilter.parseCSI(d("\(esc)[38;2;1;2;3m"))!
        XCTAssertEqual(sgr.numbers, [38, 2, 1, 2, 3])
        XCTAssertEqual(sgr.firstNumber, 38)
        XCTAssertFalse(ReplayFilter.isQuery(sgr))
        XCTAssertNil(ReplayFilter.checkpoint(for: sgr))

        let cursorStyle = ReplayFilter.parseCSI(d("\(esc)[5 q"))!
        XCTAssertEqual(cursorStyle.intermediates, [0x20])
        XCTAssertEqual(cursorStyle.final, 0x71)
        XCTAssertFalse(ReplayFilter.isQuery(cursorStyle), "`CSI 5 SP q` is a cursor style, not XTVERSION")
        XCTAssertTrue(ReplayFilter.isQuery(ReplayFilter.parseCSI(d("\(esc)[>q"))!))

        let decrqm = ReplayFilter.parseCSI(d("\(esc)[?2026$p"))!
        XCTAssertEqual(decrqm.intermediates, [0x24])
        XCTAssertTrue(ReplayFilter.isQuery(decrqm))

        XCTAssertEqual(ReplayFilter.parseCSI(d("\(esc)[H"))?.numbers, [])
        XCTAssertEqual(ReplayFilter.parseCSI(d("\(esc)[;5H"))?.numbers, [nil, 5])
        XCTAssertEqual(ReplayFilter.parseCSI(d("\(esc)[2J"))?.parameters, [0x32])
        XCTAssertEqual(ReplayFilter.parseCSI(d("\(esc)[>c"))?.marker, 0x3E)
        XCTAssertEqual(ReplayFilter.parseCSI(d("\(esc)[=c"))?.marker, 0x3D)
        XCTAssertNil(ReplayFilter.parseCSI(d("abc")))
        XCTAssertNil(ReplayFilter.parseCSI(d("\(esc)[")))
        XCTAssertNil(ReplayFilter.parseCSI(d("\(esc)]0;x")))
    }
}
