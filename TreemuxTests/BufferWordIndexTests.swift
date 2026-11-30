//
//  BufferWordIndexTests.swift
//  TreemuxTests
//

import XCTest
@testable import Treemux

final class BufferWordIndexTests: XCTestCase {
    func test_extractsIdentifiers_excludingShortAndNumbers() async {
        let idx = BufferWordIndex()
        let id = UUID()
        await idx.update(bufferID: id, contents: "let foo = 42; var bar = 'hello'; a")
        let s = await idx.suggestions(prefix: "fo", limit: 10)
        XCTAssertTrue(s.contains("foo"))
        XCTAssertFalse(s.contains("a"), "single-char identifiers excluded by regex")
        XCTAssertFalse(s.contains("42"), "numbers excluded")
    }

    func test_multipleBuffers_unionAndRanking() async {
        let idx = BufferWordIndex()
        let a = UUID()
        let b = UUID()
        await idx.update(bufferID: a, contents: "fooBar fooBaz fooBar")
        await idx.update(bufferID: b, contents: "fooQux")
        let s = await idx.suggestions(prefix: "foo", limit: 10)
        XCTAssertEqual(Set(s), ["fooBar", "fooBaz", "fooQux"])
    }

    func test_removeBuffer_dropsItsWords() async {
        let idx = BufferWordIndex()
        let id = UUID()
        await idx.update(bufferID: id, contents: "alpha beta gamma")
        let firstSuggestions = await idx.suggestions(prefix: "a", limit: 10)
        XCTAssertEqual(Set(firstSuggestions), ["alpha"])
        await idx.remove(bufferID: id)
        let afterRemoval = await idx.suggestions(prefix: "a", limit: 10)
        XCTAssertEqual(afterRemoval, [])
    }

    func test_suggestions_excludeExactPrefix() async {
        // Typing the full word shouldn't suggest the same word back.
        let idx = BufferWordIndex()
        let id = UUID()
        await idx.update(bufferID: id, contents: "private privateSet privateValue")
        let s = await idx.suggestions(prefix: "private", limit: 10)
        XCTAssertFalse(s.contains("private"))
        XCTAssertTrue(s.contains("privateSet"))
    }

    func test_suggestionRanking_byFrequency() async {
        let idx = BufferWordIndex()
        let a = UUID()
        let b = UUID()
        await idx.update(bufferID: a, contents: "common common rare")
        await idx.update(bufferID: b, contents: "common")
        let s = await idx.suggestions(prefix: "c", limit: 10)
        XCTAssertEqual(s.first, "common")
    }

    func test_snapshotMatchesActorAfterUpdate() async {
        let index = BufferWordIndex()
        let id = UUID()
        await index.update(bufferID: id, contents: "counter counting countdown")
        let viaActor = await index.suggestions(prefix: "count", limit: 10)
        let viaSnapshot = index.snapshot.suggestions(prefix: "count", limit: 10)
        XCTAssertEqual(viaSnapshot, viaActor)
        XCTAssertFalse(viaSnapshot.isEmpty)
    }

    func test_snapshotClearsAfterRemove() async {
        let index = BufferWordIndex()
        let id = UUID()
        await index.update(bufferID: id, contents: "counter counting")
        await index.remove(bufferID: id)
        XCTAssertEqual(index.snapshot.suggestions(prefix: "count", limit: 10), [])
    }
}

/// The ranked index is rebuilt only when the vocabulary changes.
final class BufferWordIndexReindexTests: XCTestCase {
    func test_unchangedVocabularyKeepsThePublishedIndex() async {
        let index = BufferWordIndex()
        let id = UUID()
        await index.update(bufferID: id, contents: "alpha beta")
        let first = await index.indexIdentity()

        // Re-indexing text with the same words in different counts (the
        // debounce firing after an edit that added no identifier) must not
        // rebuild or republish.
        await index.update(bufferID: id, contents: "beta alpha alpha beta")
        let afterNoop = await index.indexIdentity()
        XCTAssertEqual(afterNoop, first)
        XCTAssertEqual(index.snapshot.suggestions(prefix: "al"), ["alpha"])

        await index.update(bufferID: id, contents: "alpha delta")
        let afterChange = await index.indexIdentity()
        XCTAssertNotEqual(afterChange, first)
        XCTAssertEqual(index.snapshot.suggestions(prefix: "de"), ["delta"])
        XCTAssertEqual(index.snapshot.suggestions(prefix: "be"), [])

        await index.remove(bufferID: id)
        let afterRemove = await index.indexIdentity()
        XCTAssertNotEqual(afterRemove, afterChange)
        XCTAssertEqual(index.snapshot.suggestions(prefix: "al"), [])
    }
}
