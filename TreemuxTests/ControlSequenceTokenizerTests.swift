//
//  ControlSequenceTokenizerTests.swift
//  TreemuxTests
//

import XCTest
@testable import Treemux

final class ControlSequenceTokenizerTests: XCTestCase {

    private let esc = "\u{1B}"
    private let bel = "\u{07}"

    private func data(_ text: String) -> Data { Data(text.utf8) }

    private func kinds(_ tokens: [ControlSequenceToken]) -> [ControlSequenceKind] {
        tokens.map(\.kind)
    }

    /// Concatenating every token's raw bytes must reproduce the input exactly.
    private func assertRoundTrip(_ input: Data, file: StaticString = #filePath, line: UInt = #line) {
        var tokenizer = ControlSequenceTokenizer()
        var output = Data()
        tokenizer.feed(input) { output.append($0.raw) }
        tokenizer.flush { output.append($0.raw) }
        XCTAssertEqual(output, input, file: file, line: line)
    }

    // MARK: - Text and CSI

    func testTextThenCSISplitAcrossFeeds() {
        var tokenizer = ControlSequenceTokenizer()
        var tokens: [ControlSequenceToken] = []
        tokenizer.feed(data("ab")) { tokens.append($0) }
        XCTAssertEqual(tokens, [ControlSequenceToken(kind: .text, raw: data("ab"))])
        XCTAssertEqual(tokenizer.state, .idle)

        tokens.removeAll()
        tokenizer.feed(data("\(esc)[3")) { tokens.append($0) }
        XCTAssertTrue(tokens.isEmpty, "incomplete sequence stays buffered")
        XCTAssertEqual(tokenizer.state, .csi)

        tokenizer.feed(data("1m")) { tokens.append($0) }
        XCTAssertEqual(tokens, [ControlSequenceToken(kind: .csi, raw: data("\(esc)[31m"))])
        XCTAssertEqual(tokenizer.state, .idle)
    }

    func testTextRunIsEmittedBeforeTheSequenceThatInterruptsIt() {
        var tokenizer = ControlSequenceTokenizer()
        let tokens = tokenizer.tokenize(data("hello\(esc)[2Jworld\(esc)H!"))
        // `ESC H` is a two-byte escape sequence (not CSI), hence `.escape`.
        XCTAssertEqual(kinds(tokens), [.text, .csi, .text, .escape, .text])
        XCTAssertEqual(tokens[1].raw, data("\(esc)[2J"))
        XCTAssertEqual(tokens[2].raw, data("world"))
        XCTAssertEqual(tokens[3].raw, data("\(esc)H"))
        XCTAssertEqual(tokens[4].raw, data("!"))
        assertRoundTrip(data("hello\(esc)[2Jworld\(esc)H!"))
    }

    func testCSIFinalByteRangeAndIntermediates() {
        var tokenizer = ControlSequenceTokenizer()
        let tokens = tokenizer.tokenize(data("\(esc)[?1049h\(esc)[38;2;1;2;3m\(esc)[5 q\(esc)[?2026$p\(esc)[>q\(esc)[?u"))
        XCTAssertEqual(kinds(tokens), Array(repeating: .csi, count: 6))
        XCTAssertEqual(tokens.map(\.raw), [data("\(esc)[?1049h"), data("\(esc)[38;2;1;2;3m"),
                                           data("\(esc)[5 q"), data("\(esc)[?2026$p"), data("\(esc)[>q"), data("\(esc)[?u")])
        XCTAssertTrue(tokens.allSatisfy { $0.terminator == nil })
    }

    // MARK: - OSC

    func testOSCTerminatedByBEL() {
        var tokenizer = ControlSequenceTokenizer()
        let tokens = tokenizer.tokenize(data("x\(esc)]0;my title\(bel)y"))
        XCTAssertEqual(kinds(tokens), [.text, .osc, .text])
        XCTAssertEqual(tokens[1], ControlSequenceToken(kind: .osc, raw: data("\(esc)]0;my title\(bel)"), terminator: 0x07))
        XCTAssertEqual(tokenizer.state, .idle)
    }

    func testOSCTerminatedByST() {
        var tokenizer = ControlSequenceTokenizer()
        let tokens = tokenizer.tokenize(data("\(esc)]7501;state=working\(esc)\\"))
        XCTAssertEqual(tokens, [ControlSequenceToken(kind: .osc, raw: data("\(esc)]7501;state=working\(esc)\\"), terminator: 0x1B)])
        XCTAssertEqual(tokenizer.state, .idle)
    }

    func testOSCSplitInsideStringAndInsideTerminator() {
        var tokenizer = ControlSequenceTokenizer()
        var tokens: [ControlSequenceToken] = []
        tokenizer.feed(data("\(esc)]133;A")) { tokens.append($0) }
        XCTAssertTrue(tokens.isEmpty)
        XCTAssertEqual(tokenizer.state, .osc)
        tokenizer.feed(data("\(esc)")) { tokens.append($0) }
        XCTAssertTrue(tokens.isEmpty)
        XCTAssertEqual(tokenizer.state, .oscEsc, "ESC inside a string may start ST")
        tokenizer.feed(data("\\")) { tokens.append($0) }
        XCTAssertEqual(tokens, [ControlSequenceToken(kind: .osc, raw: data("\(esc)]133;A\(esc)\\"), terminator: 0x1B)])
    }

    func testOSCAbortedByESCAndAnotherSequence() {
        var tokenizer = ControlSequenceTokenizer()
        let tokens = tokenizer.tokenize(data("\(esc)]0;unfinished\(esc)[31m"))
        XCTAssertEqual(kinds(tokens), [.osc, .csi])
        XCTAssertEqual(tokens[0].raw, data("\(esc)]0;unfinished"))
        XCTAssertNil(tokens[0].terminator, "aborted string has no terminator")
        XCTAssertEqual(tokens[1].raw, data("\(esc)[31m"))
        XCTAssertEqual(tokenizer.state, .idle)
    }

    func testBELInsideDCSIsContentNotTerminator() {
        var tokenizer = ControlSequenceTokenizer()
        let tokens = tokenizer.tokenize(data("\(esc)Pabc\(bel)def\(esc)\\"))
        XCTAssertEqual(tokens, [ControlSequenceToken(kind: .dcs, raw: data("\(esc)Pabc\(bel)def\(esc)\\"), terminator: 0x1B)])
    }

    // MARK: - DCS / APC / PM / SOS

    func testDCSWithST() {
        var tokenizer = ControlSequenceTokenizer()
        let tokens = tokenizer.tokenize(data("\(esc)P+q544e\(esc)\\after"))
        XCTAssertEqual(kinds(tokens), [.dcs, .text])
        XCTAssertEqual(tokens[0], ControlSequenceToken(kind: .dcs, raw: data("\(esc)P+q544e\(esc)\\"), terminator: 0x1B))
        XCTAssertEqual(tokens[1].raw, data("after"))
    }

    func testAPCKittyGraphicsWithST() {
        var tokenizer = ControlSequenceTokenizer()
        let tokens = tokenizer.tokenize(data("\(esc)_Ga=T,f=100;AAAA\(esc)\\"))
        XCTAssertEqual(tokens, [ControlSequenceToken(kind: .apc, raw: data("\(esc)_Ga=T,f=100;AAAA\(esc)\\"), terminator: 0x1B)])
    }

    func testPMAndSOSWithST() {
        var tokenizer = ControlSequenceTokenizer()
        let tokens = tokenizer.tokenize(data("\(esc)^pm\(esc)\\\(esc)Xsos\(esc)\\"))
        XCTAssertEqual(kinds(tokens), [.pm, .sos])
        XCTAssertEqual(tokens.map(\.terminator), [0x1B, 0x1B])
    }

    // MARK: - Two-byte escapes

    func testSimpleEscapeSequences() {
        var tokenizer = ControlSequenceTokenizer()
        let tokens = tokenizer.tokenize(data("\(esc)(B\(esc)=\(esc)7\(esc)\\\(esc)M"))
        XCTAssertEqual(kinds(tokens), Array(repeating: .escape, count: 5))
        XCTAssertEqual(tokens.map(\.raw), [data("\(esc)(B"), data("\(esc)="), data("\(esc)7"), data("\(esc)\\"), data("\(esc)M")])
        XCTAssertTrue(tokens.allSatisfy { $0.terminator == nil })
    }

    func testEscapeWithMultipleIntermediates() {
        var tokenizer = ControlSequenceTokenizer()
        let tokens = tokenizer.tokenize(data("\(esc)#8\(esc)%G\(esc) B"))
        XCTAssertEqual(kinds(tokens), Array(repeating: .escape, count: 3))
        XCTAssertEqual(tokens[0].raw, data("\(esc)#8"))
        XCTAssertEqual(tokens[1].raw, data("\(esc)%G"))
        XCTAssertEqual(tokens[2].raw, data("\(esc) B"))
    }

    func testDoubleESCKeepsFirstESCAsText() {
        var tokenizer = ControlSequenceTokenizer()
        let tokens = tokenizer.tokenize(data("\(esc)\(esc)[31m"))
        XCTAssertEqual(kinds(tokens), [.text, .csi])
        XCTAssertEqual(tokens[0].raw, data("\(esc)"))
        XCTAssertEqual(tokens[1].raw, data("\(esc)[31m"))
    }

    func testESCInsideCSIRestartsSequence() {
        var tokenizer = ControlSequenceTokenizer()
        let tokens = tokenizer.tokenize(data("\(esc)[3\(esc)[31m"))
        XCTAssertEqual(kinds(tokens), [.text, .csi])
        XCTAssertEqual(tokens[0].raw, data("\(esc)[3"), "aborted CSI bytes are preserved as text")
        XCTAssertEqual(tokens[1].raw, data("\(esc)[31m"))
    }

    // MARK: - BEL and C0 controls

    func testBELInsideTextRunIsEmittedSeparately() {
        var tokenizer = ControlSequenceTokenizer()
        let tokens = tokenizer.tokenize(data("abc\(bel)def\(bel)"))
        XCTAssertEqual(kinds(tokens), [.text, .control, .text, .control])
        XCTAssertEqual(tokens[0].raw, data("abc"))
        XCTAssertEqual(tokens[1], ControlSequenceToken(kind: .control, raw: Data([0x07])))
        XCTAssertEqual(tokens[2].raw, data("def"))
        XCTAssertEqual(tokens[3], ControlSequenceToken(kind: .control, raw: Data([0x07])))
    }

    func testOtherC0ControlsStayInsideTextRuns() {
        var tokenizer = ControlSequenceTokenizer()
        let input = data("a\tb\nc\r d\u{08}e")
        XCTAssertEqual(tokenizer.tokenize(input), [ControlSequenceToken(kind: .text, raw: input)])
    }

    // MARK: - Flush

    func testFlushEmitsPendingSequenceAsText() {
        var tokenizer = ControlSequenceTokenizer()
        XCTAssertTrue(tokenizer.tokenize(data("\(esc)[3")).isEmpty)
        XCTAssertEqual(tokenizer.state, .csi)
        var flushed: [ControlSequenceToken] = []
        tokenizer.flush { flushed.append($0) }
        XCTAssertEqual(flushed, [ControlSequenceToken(kind: .text, raw: data("\(esc)[3"))])
        XCTAssertEqual(tokenizer.state, .idle)

        _ = tokenizer.tokenize(data("\(esc)]abc"))
        XCTAssertEqual(tokenizer.state, .osc)
        flushed.removeAll()
        tokenizer.flush { flushed.append($0) }
        XCTAssertEqual(flushed, [ControlSequenceToken(kind: .text, raw: data("\(esc)]abc"))])

        // Flushing an idle tokenizer emits nothing.
        flushed.removeAll()
        tokenizer.flush { flushed.append($0) }
        XCTAssertTrue(flushed.isEmpty)
    }

    // MARK: - UTF-8 and C1 bytes

    func testUTF8TextIsPreservedByteWise() {
        let input = data("héllo 世界 ☕ \(esc)[31m ✓")
        var tokenizer = ControlSequenceTokenizer()
        let tokens = tokenizer.tokenize(input)
        XCTAssertEqual(kinds(tokens), [.text, .csi, .text])
        XCTAssertEqual(tokens[0].raw, data("héllo 世界 ☕ "))
        XCTAssertEqual(tokens[2].raw, data(" ✓"))
        assertRoundTrip(input)
    }

    func testUTF8SplitAcrossFeedsIsPreserved() {
        let input = data("世")
        var tokenizer = ControlSequenceTokenizer()
        var tokens: [ControlSequenceToken] = []
        tokenizer.feed(input.prefix(1)) { tokens.append($0) }
        tokenizer.feed(input.suffix(2)) { tokens.append($0) }
        XCTAssertEqual(tokens.count, 2)
        XCTAssertEqual(tokens[0].raw, input.prefix(1))
        XCTAssertEqual(tokens[1].raw, input.suffix(2))
    }

    func testRawC1BytesAreNeverTreatedAsIntroducers() {
        // U+00DB "Û" encodes as C3 9B: the 0x9B continuation byte must not start a CSI,
        // and a raw 0x9C (C1 ST) must not terminate anything.
        var tokenizer = ControlSequenceTokenizer()
        let input = Data([0xC3, 0x9B, 0x41, 0x9C, 0x42, 0x9B, 0x43])
        XCTAssertEqual(tokenizer.tokenize(input), [ControlSequenceToken(kind: .text, raw: input)])
        XCTAssertEqual(tokenizer.state, .idle)
        // Even inside a string, 0x9C is plain content.
        let osc = Data([0x1B, 0x5D, 0x9C, 0x39, 0x07])
        XCTAssertEqual(tokenizer.tokenize(osc), [ControlSequenceToken(kind: .osc, raw: osc, terminator: 0x07)])
    }

    // MARK: - Bounds

    func testPendingSequenceIsFlushedAsTextAt64KiB() {
        let max = ControlSequenceTokenizer.maxPendingBytes
        XCTAssertEqual(max, 64 * 1024)
        var tokenizer = ControlSequenceTokenizer()
        XCTAssertTrue(tokenizer.tokenize(data("\(esc)[")).isEmpty)
        var tokens: [ControlSequenceToken] = []
        tokenizer.feed(Data(repeating: 0x30, count: 70_000)) { tokens.append($0) }
        XCTAssertEqual(kinds(tokens), [.text, .text])
        XCTAssertEqual(tokens[0].raw.count, max + 1, "ESC [ + parameter bytes up to the cap are flushed as one text token")
        XCTAssertEqual(tokens[0].raw.prefix(2), data("\(esc)["))
        XCTAssertEqual(tokens[1].raw.count, 70_000 - (max - 1))
        XCTAssertEqual(tokenizer.state, .idle)
        assertRoundTrip(data("\(esc)[") + Data(repeating: 0x30, count: 70_000))
    }

    func testTextRunsAreSplitAt64KiB() {
        XCTAssertEqual(ControlSequenceTokenizer.maxTextRunBytes, 64 * 1024)
        var tokenizer = ControlSequenceTokenizer()
        let tokens = tokenizer.tokenize(Data(repeating: 0x61, count: 100_000))
        XCTAssertEqual(tokens.count, 2)
        XCTAssertEqual(tokens[0].raw.count, 64 * 1024)
        XCTAssertEqual(tokens[1].raw.count, 100_000 - 64 * 1024)
    }

    func testEmptyFeedDoesNothing() {
        var tokenizer = ControlSequenceTokenizer()
        var count = 0
        tokenizer.feed(Data()) { _ in count += 1 }
        XCTAssertEqual(count, 0)
        XCTAssertEqual(tokenizer.state, .idle)
    }

    // MARK: - Mixed stream round trip

    func testMixedStreamRoundTripsAndClassifies() {
        var tokenizer = ControlSequenceTokenizer()
        let input = data("$ \(esc)[?2004h\(esc)]0;zsh\(bel)ls\(esc)[?1049h\(esc)]7501;state=working\(esc)\\\(esc)_G…\(esc)\\\(esc)[H\(esc)[2J\(bel)")
        var tokens: [ControlSequenceToken] = []
        tokenizer.feed(input.prefix(20)) { tokens.append($0) }
        tokenizer.feed(input.dropFirst(20)) { tokens.append($0) }
        XCTAssertEqual(kinds(tokens), [.text, .csi, .osc, .text, .csi, .osc, .apc, .csi, .csi, .control])
        var output = Data()
        tokens.forEach { output.append($0.raw) }
        tokenizer.flush { output.append($0.raw) }
        XCTAssertEqual(output, input)
    }
}
