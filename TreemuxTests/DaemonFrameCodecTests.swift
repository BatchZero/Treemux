//
//  DaemonFrameCodecTests.swift
//  TreemuxTests
//

import XCTest
@testable import Treemux

final class DaemonFrameCodecTests: XCTestCase {

    private let allTypes: [DaemonFrameType] = [
        .hello, .helloAck, .error,
        .spawn, .spawned,
        .attach, .attaching, .replayEnd,
        .output, .input, .resize, .meta, .event, .detach,
        .list, .sessions, .kill,
        .ping, .pong,
    ]

    /// Wire layout written by hand, independent of the codec under test.
    private func frameBytes(type: UInt8, payload: Data) -> Data {
        let length = UInt32(payload.count)
        var out = Data([UInt8(length >> 24), UInt8(length >> 16), UInt8(length >> 8), UInt8(length), type])
        out.append(payload)
        return out
    }

    private func decodeAll(_ data: Data) throws -> [DaemonFrame] {
        var decoder = DaemonFrameCodec.Decoder()
        return try decoder.feed(data)
    }

    /// Deterministic generator so "random" splits are reproducible.
    private struct LCG: RandomNumberGenerator {
        var state: UInt64
        mutating func next() -> UInt64 {
            state = state &* 6364136223846793005 &+ 1442695040888963407
            return state
        }
    }

    // MARK: - Frame type byte values

    func testFrameTypeRawValuesAreStable() {
        XCTAssertEqual(DaemonFrameType.hello.rawValue, 0x01)
        XCTAssertEqual(DaemonFrameType.helloAck.rawValue, 0x02)
        XCTAssertEqual(DaemonFrameType.error.rawValue, 0x03)
        XCTAssertEqual(DaemonFrameType.spawn.rawValue, 0x10)
        XCTAssertEqual(DaemonFrameType.spawned.rawValue, 0x11)
        XCTAssertEqual(DaemonFrameType.attach.rawValue, 0x20)
        XCTAssertEqual(DaemonFrameType.attaching.rawValue, 0x21)
        XCTAssertEqual(DaemonFrameType.replayEnd.rawValue, 0x22)
        XCTAssertEqual(DaemonFrameType.output.rawValue, 0x30)
        XCTAssertEqual(DaemonFrameType.input.rawValue, 0x31)
        XCTAssertEqual(DaemonFrameType.resize.rawValue, 0x32)
        XCTAssertEqual(DaemonFrameType.meta.rawValue, 0x33)
        XCTAssertEqual(DaemonFrameType.event.rawValue, 0x34)
        XCTAssertEqual(DaemonFrameType.detach.rawValue, 0x35)
        XCTAssertEqual(DaemonFrameType.list.rawValue, 0x40)
        XCTAssertEqual(DaemonFrameType.sessions.rawValue, 0x41)
        XCTAssertEqual(DaemonFrameType.kill.rawValue, 0x42)
        XCTAssertEqual(DaemonFrameType.stop.rawValue, 0x43)
        XCTAssertEqual(DaemonFrameType.ping.rawValue, 0x50)
        XCTAssertEqual(DaemonFrameType.pong.rawValue, 0x51)
        XCTAssertEqual(DaemonProtocol.version, 1)
        XCTAssertEqual(DaemonProtocol.maxPayloadSize, 1 << 20)
    }

    // MARK: - Round trip

    func testRoundTripAllFrameTypes() throws {
        XCTAssertEqual(allTypes.count, 19)
        XCTAssertEqual(Set(allTypes.map(\.rawValue)).count, 19, "frame type bytes must be unique")
        var decoder = DaemonFrameCodec.Decoder()
        for type in allTypes {
            let frame = DaemonFrame(type: type, payload: Data("payload-\(type.rawValue)".utf8))
            let decoded = try decoder.feed(DaemonFrameCodec.encode(frame))
            XCTAssertEqual(decoded, [frame])
        }
    }

    func testEmptyPayloadRoundTrip() throws {
        let frame = DaemonFrame(type: .ping)
        let encoded = DaemonFrameCodec.encode(frame)
        XCTAssertEqual(encoded, Data([0, 0, 0, 0, 0x50]))
        XCTAssertEqual(try decodeAll(encoded), [frame])
    }

    func testHeaderIsBigEndianLengthThenType() {
        let encoded = DaemonFrameCodec.encode(DaemonFrame(type: .output, payload: Data([0x01, 0x02, 0x03])))
        XCTAssertEqual(encoded, Data([0, 0, 0, 3, 0x30, 0x01, 0x02, 0x03]))
        XCTAssertEqual(DaemonFrameCodec.headerSize, 5)
        // Decoding a hand-built frame agrees with the encoder's layout.
        XCTAssertEqual(try decodeAll(frameBytes(type: 0x30, payload: Data([1, 2, 3]))), [DaemonFrame(type: .output, payload: Data([1, 2, 3]))])
    }

    func testLargeLengthUsesHighBytes() throws {
        let payload = Data(repeating: 0x41, count: 0x01_00_00) // 65 536 → length bytes 00 01 00 00
        let encoded = DaemonFrameCodec.encode(DaemonFrame(type: .output, payload: payload))
        XCTAssertEqual(encoded.prefix(5), Data([0, 1, 0, 0, 0x30]))
        XCTAssertEqual(try decodeAll(encoded).first?.payload.count, 0x01_00_00)
    }

    func testMaxSizedPayloadIsAccepted() throws {
        let payload = Data(repeating: 0x7F, count: DaemonProtocol.maxPayloadSize)
        let frames = try decodeAll(DaemonFrameCodec.encode(DaemonFrame(type: .input, payload: payload)))
        XCTAssertEqual(frames, [DaemonFrame(type: .input, payload: payload)])
    }

    // MARK: - Chunked feed

    func testOneByteAtATime() throws {
        let frames = [
            DaemonFrame(type: .ping),
            DaemonFrame(type: .output, payload: Data(repeating: 0x41, count: 300)),
            DaemonFrame(type: .pong),
            DaemonFrame(type: .event, payload: Data("{}".utf8)),
        ]
        let stream = frames.map(DaemonFrameCodec.encode).reduce(Data(), +)
        var decoder = DaemonFrameCodec.Decoder()
        var decoded: [DaemonFrame] = []
        for byte in stream {
            decoded += try decoder.feed(Data([byte]))
        }
        XCTAssertEqual(decoded, frames)
        XCTAssertTrue(decoder.buffer.isEmpty)
    }

    func testRandomSplits() throws {
        var rng = LCG(state: 42)
        let frames = (0..<25).map { index in
            DaemonFrame(type: .output, payload: Data(repeating: UInt8(index), count: Int(rng.next(upperBound: UInt(200)))))
        }
        let stream = frames.map(DaemonFrameCodec.encode).reduce(Data(), +)
        var decoder = DaemonFrameCodec.Decoder()
        var decoded: [DaemonFrame] = []
        var cursor = 0
        while cursor < stream.count {
            let size = Int(rng.next(upperBound: UInt(64))) + 1
            let end = min(cursor + size, stream.count)
            decoded += try decoder.feed(stream[cursor..<end])
            cursor = end
        }
        XCTAssertEqual(decoded, frames)
    }

    func testMultipleFramesInOneChunk() throws {
        let frames = [DaemonFrame(type: .ping), DaemonFrame(type: .pong), DaemonFrame(type: .detach)]
        let stream = frames.map(DaemonFrameCodec.encode).reduce(Data(), +)
        XCTAssertEqual(try decodeAll(stream), frames)
    }

    func testPartialHeaderAndPartialPayloadAreBuffered() throws {
        let encoded = DaemonFrameCodec.encode(DaemonFrame(type: .output, payload: Data([1, 2, 3, 4, 5])))
        var decoder = DaemonFrameCodec.Decoder()
        XCTAssertTrue(try decoder.feed(encoded.prefix(4)).isEmpty)
        XCTAssertEqual(decoder.buffer.count, 4)
        XCTAssertTrue(try decoder.feed(encoded[4..<7]).isEmpty)
        XCTAssertEqual(decoder.buffer.count, 7)
        XCTAssertEqual(try decoder.feed(encoded[7...]), [DaemonFrame(type: .output, payload: Data([1, 2, 3, 4, 5]))])
        XCTAssertTrue(decoder.buffer.isEmpty)
    }

    // MARK: - Errors

    func testOversizedPayloadIsRejectedFromHeaderAlone() {
        var decoder = DaemonFrameCodec.Decoder()
        // length = 0x00100001 = 1 MiB + 1, no payload needed: the header alone must trigger the error.
        let header = Data([0x00, 0x10, 0x00, 0x01, 0x30])
        XCTAssertThrowsError(try decoder.feed(header)) { error in
            XCTAssertEqual(error as? DaemonFrameError, .oversized(DaemonProtocol.maxPayloadSize + 1))
        }
        XCTAssertEqual(decoder.buffer, header, "nothing is consumed on error; the stream is corrupt until reset")
    }

    func testUnknownTypeIsRejected() {
        var decoder = DaemonFrameCodec.Decoder()
        XCTAssertThrowsError(try decoder.feed(Data([0, 0, 0, 0, 0x7F]))) { error in
            XCTAssertEqual(error as? DaemonFrameError, .unknownType(0x7F))
        }
        // Nothing is consumed on error, so the corrupt stream must be reset.
        decoder.reset()
        XCTAssertThrowsError(try decoder.feed(Data([0, 0, 0, 0, 0x00]))) { error in
            XCTAssertEqual(error as? DaemonFrameError, .unknownType(0x00))
        }
    }

    func testTruncatedStreamIsDetectedByFinish() throws {
        var decoder = DaemonFrameCodec.Decoder()
        XCTAssertTrue(try decoder.feed(Data([0, 0, 0, 10, 0x30, 1, 2])).isEmpty)
        XCTAssertThrowsError(try decoder.finish()) { error in
            XCTAssertEqual(error as? DaemonFrameError, .truncated)
        }
        XCTAssertTrue(decoder.buffer.isEmpty, "finish drops the partial frame")

        var complete = DaemonFrameCodec.Decoder()
        _ = try complete.feed(DaemonFrameCodec.encode(DaemonFrame(type: .ping)))
        XCTAssertNoThrow(try complete.finish())
    }

    func testResetDiscardsPartialFrameAndRecovers() throws {
        var decoder = DaemonFrameCodec.Decoder()
        XCTAssertTrue(try decoder.feed(Data([0, 0, 0, 100, 0x30])).isEmpty)
        decoder.reset()
        XCTAssertTrue(decoder.buffer.isEmpty)
        let ping = DaemonFrameCodec.encode(DaemonFrame(type: .ping))
        XCTAssertEqual(try decoder.feed(ping), [DaemonFrame(type: .ping)])
    }

    func testErrorIsStickyUntilReset() throws {
        var decoder = DaemonFrameCodec.Decoder()
        let bad = Data([0, 0, 0, 0, 0x7F])
        XCTAssertThrowsError(try decoder.feed(bad))
        XCTAssertThrowsError(try decoder.feed(Data())) { error in
            XCTAssertEqual(error as? DaemonFrameError, .unknownType(0x7F))
        }
        decoder.reset()
        XCTAssertNoThrow(try decoder.feed(Data()))
    }

    func testSkipOutputPayloadsForwardsControlFramesOnly() throws {
        let frames = [
            DaemonFrame(type: .attaching, payload: Data("meta".utf8)),
            DaemonFrame(type: .output, payload: Data(repeating: 0x58, count: 65_536)),
            DaemonFrame(type: .event, payload: Data("{\"type\":\"exited\"}".utf8)),
            DaemonFrame(type: .output, payload: Data(repeating: 0x59, count: 1024)),
            DaemonFrame(type: .pong),
        ]
        let stream = frames.map(DaemonFrameCodec.encode).reduce(Data(), +)
        var decoder = DaemonFrameCodec.Decoder()
        var observed: [DaemonFrame] = []
        try stream.withUnsafeBytes { raw in
            try decoder.feed(raw, skipOutputPayloads: true) { observed.append($0) }
        }
        XCTAssertEqual(observed, [frames[0], frames[2], frames[4]])
        XCTAssertTrue(decoder.buffer.isEmpty)
    }
}
