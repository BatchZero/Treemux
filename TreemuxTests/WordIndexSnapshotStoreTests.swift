//
//  WordIndexSnapshotStoreTests.swift
//  TreemuxTests

import XCTest
@testable import Treemux

final class WordIndexSnapshotStoreTests: XCTestCase {
    func test_suggestions_rankByFrequencyThenAlpha() {
        let store = WordIndexSnapshotStore()
        store.replace(["alpha": 3, "alacrity": 1, "able": 1])
        XCTAssertEqual(store.suggestions(prefix: "al", limit: 10), ["alpha", "alacrity"])
    }

    func test_suggestions_excludesExactPrefixMatch() {
        let store = WordIndexSnapshotStore()
        store.replace(["count": 2, "counter": 1])
        XCTAssertEqual(store.suggestions(prefix: "count", limit: 10), ["counter"])
    }

    func test_suggestions_caseInsensitivePrefix() {
        let store = WordIndexSnapshotStore()
        store.replace(["Buffer": 1])
        XCTAssertEqual(store.suggestions(prefix: "buf", limit: 10), ["Buffer"])
    }

    func test_emptyPrefix_returnsNothing() {
        let store = WordIndexSnapshotStore()
        store.replace(["alpha": 1])
        XCTAssertEqual(store.suggestions(prefix: "", limit: 10), [])
    }

    func test_replace_overwritesPreviousSnapshot() {
        let store = WordIndexSnapshotStore()
        store.replace(["alpha": 1])
        store.replace(["beta": 1])
        XCTAssertEqual(store.suggestions(prefix: "al", limit: 10), [])
        XCTAssertEqual(store.suggestions(prefix: "be", limit: 10), ["beta"])
    }
}

/// Ranking the prefix index replaced: lowercased and sorted the whole
/// vocabulary on every query. Kept as the oracle for `WordRankingIndex`.
private func fullScanRanking(_ freq: [String: Int], prefix: String, limit: Int) -> [String] {
    guard !prefix.isEmpty else { return [] }
    let lower = prefix.lowercased()
    return freq.keys
        .filter { $0.lowercased().hasPrefix(lower) && $0 != prefix }
        .sorted { lhs, rhs in
            let lf = freq[lhs] ?? 0
            let rf = freq[rhs] ?? 0
            if lf != rf { return lf > rf }
            return lhs < rhs
        }
        .prefix(limit)
        .map { $0 }
}

/// Deterministic vocabulary: a mix of ASCII stems with numeric suffixes and
/// case variants, plus a few non-ASCII identifiers.
private func makeVocabulary(count: Int, seed: UInt64) -> [String: Int] {
    var state = seed &* 6364136223846793005 &+ 1442695040888963407
    func next() -> UInt64 {
        state = state &* 6364136223846793005 &+ 1442695040888963407
        return state
    }
    let stems = ["get", "set", "is", "has", "run", "update", "node", "view", "config",
                 "data", "file", "user", "item", "state", "count", "name", "path",
                 "index", "value", "list", "Max", "Über", "café", "état", "日本"]
    var freq: [String: Int] = [:]
    freq.reserveCapacity(count)
    while freq.count < count {
        let stem = stems[Int(next() % UInt64(stems.count))]
        let number = Int((next() >> 33) % 5000)
        let suffix = number % 3 == 0 ? "ID" : number % 3 == 1 ? "Name" : "Path"
        let word = stem + String(number) + suffix
        freq[word, default: 0] += 1 + Int((next() >> 20) % 4)
    }
    // Case variants of one word, so an exact-case prefix can still match.
    freq["getConfig"] = 7
    freq["getconfig"] = 2
    freq["GETCONFIG"] = 1
    return freq
}

final class WordRankingIndexTests: XCTestCase {
    func test_matchesFullScanRanking() {
        let freq = makeVocabulary(count: 2_000, seed: 42)
        let index = WordRankingIndex(freq: freq)
        let prefixes = ["", "g", "ge", "get", "getConfig", "getcon", "GETCONF", "up", "zz",
                        "Ü", "über", "ca", "é", "日", "node1", "view", "v"]
        for prefix in prefixes {
            for limit in [0, 1, 7, 20, 100_000] {
                XCTAssertEqual(
                    index.suggestions(prefix: prefix, limit: limit),
                    fullScanRanking(freq, prefix: prefix, limit: limit),
                    "prefix \(prefix.debugDescription), limit \(limit)")
            }
        }
        XCTAssertFalse(index.suggestions(prefix: "getcon", limit: 20).isEmpty)
        XCTAssertEqual(WordRankingIndex.empty.suggestions(prefix: "a"), [])
    }

    /// The point of the index: a query examines only the entries inside its
    /// prefix range, so its cost follows the number of matches rather than
    /// the size of the vocabulary.
    func test_queryLooksOnlyAtThePrefixRange() {
        let freq = makeVocabulary(count: 50_000, seed: 7)
        let index = WordRankingIndex(freq: freq)
        for prefix in ["zz", "ge", "get", "g", "node1", "über"] {
            let expected = freq.keys.filter { $0.lowercased().hasPrefix(prefix.lowercased()) }.count
            var visited = -1
            _ = index.suggestions(prefix: prefix, limit: 20, visitedEntries: &visited)
            XCTAssertEqual(visited, expected, "prefix \(prefix.debugDescription)")
        }
        var visited = -1
        XCTAssertEqual(index.suggestions(prefix: "zzz", limit: 20, visitedEntries: &visited), [])
        XCTAssertEqual(visited, 0, "a miss must not touch any entry")
    }

    /// Reports the per-query cost of both implementations. Timings are logged,
    /// not asserted; the test above pins the algorithmic guarantee.
    func test_benchmarkAgainstFullScan() {
        let freq = makeVocabulary(count: 50_000, seed: 42)
        let index = WordRankingIndex(freq: freq)
        for prefix in ["ge", "get", "upd", "zz"] {
            let reps = 20
            var scanTime = 0.0
            var indexTime = 0.0
            for _ in 0..<reps {
                var start = DispatchTime.now().uptimeNanoseconds
                _ = fullScanRanking(freq, prefix: prefix, limit: 20)
                scanTime += Double(DispatchTime.now().uptimeNanoseconds - start)
                start = DispatchTime.now().uptimeNanoseconds
                _ = index.suggestions(prefix: prefix, limit: 20)
                indexTime += Double(DispatchTime.now().uptimeNanoseconds - start)
            }
            scanTime /= Double(reps) * 1e6
            indexTime /= Double(reps) * 1e6
            print(String(format: "PERF completion N=50000 prefix=%@ fullScan=%.3f ms indexed=%.4f ms speedup=%.0fx",
                         prefix, scanTime, indexTime, scanTime / max(indexTime, 0.000001)))
        }
    }
}
