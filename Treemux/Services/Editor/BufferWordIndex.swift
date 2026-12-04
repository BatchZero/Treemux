//
//  BufferWordIndex.swift
//  Treemux
//
//  Cheap "Tier 3a" word completion store: tokenises any number of buffer
//  contents into identifiers and exposes a frequency-ranked prefix lookup.
//  Used by the editor's CodeSuggestionDelegate to populate the suggestion
//  popover with words that are already typed somewhere in the workspace.
//

import Foundation

/// Thread-safe identifier index keyed by buffer ID.
///
/// `update(bufferID:contents:)` replaces the word set for a buffer in O(N) on
/// the contents length, maintaining a global frequency map across every
/// indexed buffer, and republishes a ranked prefix index (see
/// `WordRankingIndex`). `suggestions(prefix:)` returns up to `limit` words
/// starting with `prefix` (case-insensitive), ranked by descending frequency
/// then by ascending lexicographic order as a tie-breaker.
///
/// The regex matches the same pattern VSCode uses for its
/// "default word definition" — a leading letter or underscore followed by one
/// or more letters / digits / underscores. Single-character matches and
/// number-only tokens are intentionally excluded.
actor BufferWordIndex {
    private var wordsByBuffer: [UUID: Set<String>] = [:]
    private var freq: [String: Int] = [:]

    /// Synchronously-readable mirror of the latest index, published after
    /// every mutation. Declared `nonisolated` so the main-thread cursor hook
    /// can query it without awaiting the actor; safe because
    /// `WordIndexSnapshotStore` is `Sendable` and does its own internal locking.
    nonisolated let snapshot = WordIndexSnapshotStore()

    /// The actor's own copy of the published index. Building it is O(N log N)
    /// in the vocabulary, done here on the actor's executor — never on the main
    /// thread — and only when the vocabulary actually changed.
    private var index: WordRankingIndex = .empty

    /// Replaces the indexed words for a given buffer.
    ///
    /// Words present in the previous snapshot but absent from `contents` have
    /// their frequency decremented (and removed from the global map when the
    /// count hits zero). Newly seen words are inserted with frequency 1.
    func update(bufferID: UUID, contents: String) {
        let newWords = Self.extractIdentifiers(from: contents)
        let previous = wordsByBuffer[bufferID] ?? []
        // An edit that adds no word and drops none (most edits) leaves every
        // frequency unchanged: skip the rebuild entirely.
        guard previous != newWords else { return }

        // Only the words that left or joined this buffer change frequency.
        for word in previous.subtracting(newWords) {
            let next = (freq[word] ?? 1) - 1
            if next <= 0 {
                freq.removeValue(forKey: word)
            } else {
                freq[word] = next
            }
        }
        // Frequency counts a word once per buffer it appears in, not once per
        // occurrence; that's enough signal for ranking and avoids a second
        // pass over the contents.
        for word in newWords.subtracting(previous) {
            freq[word, default: 0] += 1
        }
        wordsByBuffer[bufferID] = newWords
        reindex()
    }

    /// Single-pass O(N) identifier extractor equivalent to `\b[\p{L}_][\p{L}\p{N}_]+\b`.
    /// Avoids `NSRegularExpression` + O(N^2) UTF-16→UTF-8 `Range(_:in:)` conversion
    /// on non-ASCII documents.
    private static func extractIdentifiers(from contents: String) -> Set<String> {
        var words: Set<String> = []
        guard !contents.isEmpty else { return words }

        let scalars = contents.unicodeScalars
        var index = scalars.startIndex
        let end = scalars.endIndex

        while index < end {
            let scalar = scalars[index]
            if isWordScalar(scalar) {
                let start = index
                let validLead = isIdentifierLead(scalar)
                var count = 1
                scalars.formIndex(after: &index)
                while index < end, isWordScalar(scalars[index]) {
                    count += 1
                    scalars.formIndex(after: &index)
                }
                if validLead && count >= 2 {
                    words.insert(String(contents[start..<index]))
                }
            } else {
                scalars.formIndex(after: &index)
            }
        }
        return words
    }

    @inline(__always)
    private static func isIdentifierLead(_ scalar: Unicode.Scalar) -> Bool {
        let v = scalar.value
        if v < 0x80 {
            return (v >= 0x41 && v <= 0x5A) || (v >= 0x61 && v <= 0x7A) || v == 0x5F
        }
        return scalar.properties.isAlphabetic || CharacterSet.letters.contains(scalar)
    }

    @inline(__always)
    private static func isWordScalar(_ scalar: Unicode.Scalar) -> Bool {
        let v = scalar.value
        if v < 0x80 {
            return (v >= 0x41 && v <= 0x5A)
                || (v >= 0x61 && v <= 0x7A)
                || (v >= 0x30 && v <= 0x39)
                || v == 0x5F
        }
        return scalar.properties.isAlphabetic
            || CharacterSet.letters.contains(scalar)
            || CharacterSet.decimalDigits.contains(scalar)
    }

    /// Drops a buffer from the index. Use when a sub-tab closes so the
    /// frequency map doesn't keep ghost entries for files no longer open.
    func remove(bufferID: UUID) {
        guard let prev = wordsByBuffer.removeValue(forKey: bufferID) else { return }
        for word in prev {
            let next = (freq[word] ?? 1) - 1
            if next <= 0 {
                freq.removeValue(forKey: word)
            } else {
                freq[word] = next
            }
        }
        reindex()
    }

    /// Returns up to `limit` indexed words starting with `prefix`
    /// (case-insensitive), excluding any exact match for `prefix` itself.
    func suggestions(prefix: String, limit: Int = 20) -> [String] {
        index.suggestions(prefix: prefix, limit: limit)
    }

    #if DEBUG
    /// Test seam: identity of the current index, so tests can tell a rebuild
    /// from a reuse without timing anything.
    func indexIdentity() -> ObjectIdentifier {
        ObjectIdentifier(index)
    }
    #endif

    /// Rebuilds the ranked index from `freq` and publishes it.
    private func reindex() {
        let newIndex = WordRankingIndex(freq: freq)
        index = newIndex
        snapshot.replace(newIndex)
    }
}
