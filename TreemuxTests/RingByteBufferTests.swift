//
//  RingByteBufferTests.swift
//  TreemuxTests
//

import XCTest
@testable import Treemux

final class RingByteBufferTests: XCTestCase {

    private func d(_ text: String) -> Data { Data(text.utf8) }

    // MARK: - Basics

    func testEmptyRingOffsets() {
        let ring = RingByteBuffer(capacity: 10)
        XCTAssertTrue(ring.isEmpty)
        XCTAssertEqual(ring.count, 0)
        XCTAssertEqual(ring.oldestOffset, 0)
        XCTAssertEqual(ring.newestOffset, 0)
        XCTAssertEqual(ring.slice(from: 0), Data())
        XCTAssertEqual(RingByteBuffer.defaultCapacity, 16 << 20)
    }

    func testAppendBelowCapacityKeepsEverything() {
        var ring = RingByteBuffer(capacity: 10)
        ring.append(d("abc"))
        ring.append(d("de"))
        XCTAssertEqual(ring.count, 5)
        XCTAssertEqual(ring.oldestOffset, 0)
        XCTAssertEqual(ring.newestOffset, 5)
        XCTAssertEqual(ring.slice(from: 0), d("abcde"))
        XCTAssertEqual(ring.slice(from: 2), d("cde"))
        XCTAssertEqual(ring.slice(from: 1, length: 2), d("bc"))
        XCTAssertEqual(ring.slice(from: 1, length: 100), d("bcde"))
    }

    func testAppendEmptyDataIsIgnored() {
        var ring = RingByteBuffer(capacity: 10)
        ring.append(d("a"))
        ring.append(Data())
        XCTAssertEqual(ring.count, 1)
        XCTAssertEqual(ring.newestOffset, 1)
    }

    // MARK: - Truncation

    func testAppendPastCapacityDropsOldest() {
        var ring = RingByteBuffer(capacity: 10)
        ring.append(d("abcdefghij"))
        ring.append(d("klmno"))
        XCTAssertEqual(ring.count, 10)
        XCTAssertEqual(ring.oldestOffset, 5)
        XCTAssertEqual(ring.newestOffset, 15)
        XCTAssertEqual(ring.slice(from: 5), d("fghijklmno"))
        XCTAssertEqual(ring.slice(from: 0), d("fghijklmno"), "clamped to the oldest retained byte")
        XCTAssertEqual(ring.slice(from: 10), d("klmno"))
        XCTAssertEqual(ring.slice(from: 15), Data())
        XCTAssertEqual(ring.slice(from: 100), Data())
    }

    func testTruncationAcrossChunkBoundaries() {
        var ring = RingByteBuffer(capacity: 6)
        ring.append(d("ab"))
        ring.append(d("cd"))
        ring.append(d("ef"))
        XCTAssertEqual(ring.slice(from: 0), d("abcdef"))
        ring.append(d("gh"))
        XCTAssertEqual(ring.count, 6)
        XCTAssertEqual(ring.oldestOffset, 2)
        XCTAssertEqual(ring.slice(from: 0), d("cdefgh"))
        ring.append(d("ijkl"))
        XCTAssertEqual(ring.count, 6)
        XCTAssertEqual(ring.oldestOffset, 6, "g,h survive inside their chunk; whole earlier chunks were dropped")
        XCTAssertEqual(ring.newestOffset, 12)
        XCTAssertEqual(ring.slice(from: 0), d("ghijkl"))
        XCTAssertEqual(ring.slice(from: 6), d("ghijkl"))
        XCTAssertEqual(ring.slice(from: 8), d("ijkl"))
        XCTAssertEqual(ring.slice(from: 10, length: 1), d("k"))
    }

    func testSingleAppendLargerThanCapacityKeepsOnlyTheTail() {
        var ring = RingByteBuffer(capacity: 4)
        ring.append(d("0123456789"))
        XCTAssertEqual(ring.count, 4)
        XCTAssertEqual(ring.oldestOffset, 6)
        XCTAssertEqual(ring.newestOffset, 10)
        XCTAssertEqual(ring.slice(from: 0), d("6789"))
        ring.append(d("abc"))
        XCTAssertEqual(ring.slice(from: 0), d("9abc"))
        XCTAssertEqual(ring.oldestOffset, 9)
    }

    func testManySmallAppendsStayMonotonic() {
        var ring = RingByteBuffer(capacity: 100)
        var stream = ""
        for index in 0..<1000 {
            let byte = String(format: "%03d,", index % 1000)
            stream += byte
            ring.append(d(byte))
            XCTAssertEqual(ring.newestOffset, UInt64(stream.count))
            XCTAssertLessThanOrEqual(ring.count, 100)
            if stream.count > 100 {
                XCTAssertEqual(ring.slice(from: 0), d(String(stream.suffix(100))))
            }
        }
        XCTAssertEqual(ring.count, 100)
        XCTAssertEqual(ring.oldestOffset, UInt64(stream.count - 100))
        XCTAssertEqual(ring.slice(from: ring.oldestOffset), d(String(stream.suffix(100))))
    }

    func testZeroCapacityIgnoresEverything() {
        var ring = RingByteBuffer(capacity: 0)
        ring.append(d("abc"))
        XCTAssertTrue(ring.isEmpty)
        XCTAssertEqual(ring.newestOffset, 0)
        XCTAssertEqual(ring.slice(from: 0), Data())
        var negative = RingByteBuffer(capacity: -5)
        negative.append(d("abc"))
        XCTAssertTrue(negative.isEmpty)
    }

    // MARK: - Slicing

    func testSliceLengthClamping() {
        var ring = RingByteBuffer(capacity: 100)
        ring.append(d("abcdefgh"))
        XCTAssertEqual(ring.slice(from: 2, length: 3), d("cde"))
        XCTAssertEqual(ring.slice(from: 2, length: 0), Data())
        XCTAssertEqual(ring.slice(from: 2, length: -1), Data())
        XCTAssertEqual(ring.slice(from: 6, length: 10), d("gh"))
        XCTAssertEqual(ring.slice(from: 8, length: 10), Data())
        XCTAssertEqual(ring.slice(from: 7, length: 1), d("h"))
    }

    func testSliceFromTruncatedRegionStartsAtOldest() {
        var ring = RingByteBuffer(capacity: 5)
        ring.append(d("0123456789"))
        // Retained "56789" (offsets 5...10). Asking from 2 yields from 5.
        XCTAssertEqual(ring.slice(from: 2, length: 2), d("56"))
        XCTAssertEqual(ring.slice(from: 4), d("56789"))
        XCTAssertEqual(ring.slice(from: 5), d("56789"))
    }

    // MARK: - removeAll

    func testRemoveAllKeepsOffsetsMonotonic() {
        var ring = RingByteBuffer(capacity: 10)
        ring.append(d("abcdef"))
        XCTAssertEqual(ring.newestOffset, 6)
        ring.removeAll()
        XCTAssertTrue(ring.isEmpty)
        XCTAssertEqual(ring.count, 0)
        XCTAssertEqual(ring.oldestOffset, 6, "oldest moves forward to newest")
        XCTAssertEqual(ring.newestOffset, 6)
        XCTAssertEqual(ring.slice(from: 0), Data())
        ring.append(d("xy"))
        XCTAssertEqual(ring.oldestOffset, 6)
        XCTAssertEqual(ring.newestOffset, 8)
        XCTAssertEqual(ring.slice(from: 0), d("xy"))
        XCTAssertEqual(ring.slice(from: 7), d("y"))
        ring.removeAll()
        XCTAssertTrue(ring.isEmpty)
    }

    // MARK: - Randomized consistency against a reference model

    func testRandomizedOperationsMatchReferenceModel() {
        struct LCG: RandomNumberGenerator {
            var state: UInt64
            mutating func next() -> UInt64 {
                state = state &* 6364136223846793005 &+ 1442695040888963407
                return state
            }
        }
        var rng = LCG(state: 7)
        let capacity = 64
        var ring = RingByteBuffer(capacity: capacity)
        var model: [UInt8] = []      // retained bytes
        var base: UInt64 = 0         // absolute offset of model[0]
        var total: UInt64 = 0

        for _ in 0..<2000 {
            let length = Int(rng.next(upperBound: UInt(40)))
            let chunk = (0..<length).map { _ in UInt8(truncatingIfNeeded: rng.next(upperBound: UInt(256))) }
            ring.append(Data(chunk))
            model.append(contentsOf: chunk)
            total += UInt64(length)
            if model.count > capacity {
                base += UInt64(model.count - capacity)
                model.removeFirst(model.count - capacity)
            }
            XCTAssertEqual(ring.count, model.count)
            XCTAssertEqual(ring.oldestOffset, base)
            XCTAssertEqual(ring.newestOffset, total)

            let from = base == total ? base : base + rng.next(upperBound: UInt64(Int(total - base) + 1))
            let sliceLength: Int? = rng.next(upperBound: UInt64(2)) == 0 ? Int(rng.next(upperBound: UInt(80))) : nil
            let expected: [UInt8]
            if from >= total {
                expected = []
            } else {
                let start = Int(from - base)
                let end = sliceLength.map { min(model.count, start + $0) } ?? model.count
                expected = Array(model[start..<max(start, end)])
            }
            XCTAssertEqual([UInt8](ring.slice(from: from, length: sliceLength)), expected)
        }
    }
}
