//
//  TreemuxTabLayoutTests.swift
//  TreemuxTests
//

import XCTest
@testable import Treemux

final class TreemuxTabLayoutTests: XCTestCase {
    private func approx(_ values: [CGFloat]) -> [CGFloat] {
        values.map { ($0 * 100).rounded() / 100 }
    }

    // Plenty of room: tabs keep their (already clamped) ideal widths; the
    // layout never grows a tab past its content to fill the bar.
    func testRoomyBar_keepsIdealWidths() {
        let w = TabBarLayout.resolveWidths(ideals: [180, 140], available: 1000, spacing: 2)
        XCTAssertEqual(w, [180, 140])
    }

    // Overflow: every tab shrinks by the same proportion.
    func testOverflow_shrinksProportionally() {
        let w = TabBarLayout.resolveWidths(ideals: [200, 200, 200], available: 300, spacing: 0)
        XCTAssertEqual(w, [100, 100, 100])
    }

    // A tab that would drop under the floor is pinned there and the rest of
    // the budget is re-divided among the others (water-fill), so the bar only
    // scrolls once every tab really is at its minimum.
    func testWaterFill_pinsSmallTabsAtTheFloor() {
        let w = TabBarLayout.resolveWidths(ideals: [220, 220, 100], available: 300, spacing: 0)
        XCTAssertEqual(approx(w), [102, 102, 96])
    }

    // Every tab at the floor: widths exceed `available` and the bar scrolls.
    func testAllAtFloor_overflowsAndScrolls() {
        let w = TabBarLayout.resolveWidths(ideals: [220, 220, 220], available: 250, spacing: 0)
        XCTAssertEqual(w, [96, 96, 96])
        XCTAssertGreaterThan(w.reduce(0, +), 250)
    }

    // Gaps are fixed costs taken out before the shrink decision.
    func testGapsAreSubtractedBeforeShrinking() {
        let fits = TabBarLayout.resolveWidths(ideals: [150, 150], available: 310, spacing: 10)
        XCTAssertEqual(fits, [150, 150])

        let shrunk = TabBarLayout.resolveWidths(ideals: [150, 150], available: 300, spacing: 10)
        XCTAssertEqual(shrunk, [145, 145])
    }

    // Unmeasured viewport (first pass), an empty bar, or chrome wider than
    // the viewport (negative budget) all leave the ideal widths in place —
    // the bar simply scrolls.
    func testUnmeasuredOrEmpty_passthrough() {
        XCTAssertEqual(TabBarLayout.resolveWidths(ideals: [120, 130], available: 0, spacing: 2), [120, 130])
        XCTAssertEqual(TabBarLayout.resolveWidths(ideals: [], available: 500, spacing: 2), [])
        XCTAssertEqual(TabBarLayout.resolveWidths(ideals: [200, 200], available: -40, spacing: 0), [200, 200])
    }

    // Uniform model: an equal share of the bar, clamped to the range.
    func testUniformWidthIsAnEqualShareClamped() {
        XCTAssertEqual(TabBarLayout.uniformWidth(count: 3, available: 600), 200)
        XCTAssertEqual(TabBarLayout.uniformWidth(count: 2, available: 1000), 240, "capped at max")
        XCTAssertEqual(TabBarLayout.uniformWidth(count: 20, available: 600), 96, "floored at min")
        XCTAssertEqual(TabBarLayout.uniformWidth(count: 0, available: 600), 240)
        XCTAssertEqual(TabBarLayout.uniformWidth(count: 3, available: 0), 240, "unmeasured viewport")
    }

    func testConstants() {
        XCTAssertEqual(TabBarLayout.minTabWidth, 96)
        XCTAssertEqual(TabBarLayout.maxTabWidth, 240)
    }
}
