//
//  WordIndexSnapshotStore.swift
//  Treemux
//
//  Synchronously-readable mirror of `BufferWordIndex`'s vocabulary. The
//  cursor-move completion hook is a synchronous upstream protocol method, so it
//  cannot `await` the actor. Instead the actor publishes an immutable, already
//  ranked index here after every mutation, and the main thread queries it under
//  a short-held lock — no `DispatchSemaphore`, no main-thread blocking.
//

import Foundation

/// Immutable prefix index over the completion vocabulary.
///
/// One array of entries sorted by their lowercased key lets a prefix query
/// binary-search straight to the matching range. The previous implementation
/// lowercased and ranked every word on each query — on the main thread, once
/// per typed character and once per cursor move — which cost O(vocabulary) per
/// keystroke. This costs O(log vocabulary + matches).
///
/// Ranking is unchanged: descending frequency, then ascending lexicographic
/// order; an exact match for the prefix is dropped; matching is case-insensitive.
final class WordRankingIndex: Sendable {

    private struct Entry {
        let key: String    // lowercased word
        let word: String
        let frequency: Int
    }

    /// Empty index, shared so that a store without vocabulary allocates nothing.
    static let empty = WordRankingIndex(freq: [:])

    /// Sorted by `key`.
    private let entries: [Entry]

    init(freq: [String: Int]) {
        var entries: [Entry] = []
        entries.reserveCapacity(freq.count)
        for (word, frequency) in freq {
            entries.append(Entry(key: word.lowercased(), word: word, frequency: frequency))
        }
        entries.sort { $0.key < $1.key }
        self.entries = entries
    }

    /// Up to `limit` words starting with `prefix` (case-insensitive), best first.
    func suggestions(prefix: String, limit: Int = 20) -> [String] {
        var visited = 0
        return suggestions(prefix: prefix, limit: limit, visitedEntries: &visited)
    }

    /// `visitedEntries` receives the number of entries the query had to look
    /// at: only those inside the prefix range, never the rest of the vocabulary.
    func suggestions(prefix: String, limit: Int, visitedEntries: inout Int) -> [String] {
        visitedEntries = 0
        guard !prefix.isEmpty, limit > 0, !entries.isEmpty else { return [] }
        let key = prefix.lowercased()

        // First entry whose key is >= the prefix. Keys with this prefix form a
        // contiguous run from there: in the sort order every string that starts
        // with the prefix is smaller than any string that diverges inside it.
        var low = 0
        var high = entries.count
        while low < high {
            let middle = low + (high - low) / 2
            if entries[middle].key < key {
                low = middle + 1
            } else {
                high = middle
            }
        }

        // Keep the best `limit` candidates seen in a heap whose root is the
        // weakest of them, so each further match costs O(log limit) at worst
        // instead of sorting every match.
        var best: [Entry] = []
        best.reserveCapacity(limit)
        var index = low
        while index < entries.count, entries[index].key.hasPrefix(key) {
            let entry = entries[index]
            if entry.word != prefix {
                if best.count < limit {
                    best.append(entry)
                    if best.count == limit {
                        Self.heapifyWeakestFirst(&best)
                    }
                } else if Self.ranksAbove(entry, best[0]) {
                    best[0] = entry
                    Self.siftWeakestToRoot(&best, from: 0)
                }
            }
            index += 1
        }
        visitedEntries = index - low

        return best.sorted(by: Self.ranksAbove).map(\.word)
    }

    /// `true` when `lhs` ranks above `rhs`: higher frequency first, then
    /// ascending lexicographic order.
    private static func ranksAbove(_ lhs: Entry, _ rhs: Entry) -> Bool {
        if lhs.frequency != rhs.frequency {
            return lhs.frequency > rhs.frequency
        }
        return lhs.word < rhs.word
    }

    // MARK: Heap ordered so that the root is the lowest-ranked candidate.

    private static func heapifyWeakestFirst(_ heap: inout [Entry]) {
        guard heap.count > 1 else { return }
        for parent in stride(from: heap.count / 2 - 1, through: 0, by: -1) {
            siftWeakestToRoot(&heap, from: parent)
        }
    }

    private static func siftWeakestToRoot(_ heap: inout [Entry], from start: Int) {
        var parent = start
        let count = heap.count
        while true {
            let left = 2 * parent + 1
            let right = left + 1
            var weakest = parent
            if left < count, ranksAbove(heap[parent], heap[left]) {
                weakest = left
            }
            if right < count, ranksAbove(heap[weakest], heap[right]) {
                weakest = right
            }
            if weakest == parent { return }
            heap.swapAt(parent, weakest)
            parent = weakest
        }
    }
}

/// Thread-safe holder for the latest ranked index. The lock is only held to
/// swap or grab the reference; queries run on the immutable index without it.
final class WordIndexSnapshotStore: @unchecked Sendable {
    private let lock = NSLock()
    private var index: WordRankingIndex = .empty

    /// Builds an index from a frequency map and publishes it.
    func replace(_ freq: [String: Int]) {
        replace(WordRankingIndex(freq: freq))
    }

    /// Publishes an index the caller built off the main thread.
    func replace(_ newIndex: WordRankingIndex) {
        lock.lock()
        index = newIndex
        lock.unlock()
    }

    /// Synchronously returns up to `limit` ranked suggestions for `prefix`.
    func suggestions(prefix: String, limit: Int = 20) -> [String] {
        lock.lock()
        let index = self.index
        lock.unlock()
        return index.suggestions(prefix: prefix, limit: limit)
    }
}
