//
//  DesignSystemTests.swift
//  TreemuxTests
//
//  Fixed layout tokens (Spacing, Radius) and the Motion curves. Values follow
//  docs/plans/2026-12-01-visual-refresh-light-dark-design.md §4–§6.
//

import SwiftUI
import XCTest
@testable import Treemux

final class DesignSystemTests: XCTestCase {

    // MARK: - Spacing

    func testSpacingScaleIsAFourPointGrid() {
        XCTAssertEqual(Spacing.p2, 2)
        XCTAssertEqual(Spacing.p4, 4)
        XCTAssertEqual(Spacing.p8, 8)
        XCTAssertEqual(Spacing.p12, 12)
        XCTAssertEqual(Spacing.p16, 16)
        XCTAssertEqual(Spacing.p20, 20)
        XCTAssertEqual(Spacing.p24, 24)
        XCTAssertEqual(Spacing.p32, 32)
        XCTAssertEqual(Spacing.p48, 48)
        XCTAssertEqual(Spacing.p64, 64)
    }

    func testLegacySpacingAliasesMatchTheNamedScale() {
        XCTAssertEqual(Spacing.xxs, Spacing.p4)
        XCTAssertEqual(Spacing.xs, Spacing.p8)
        XCTAssertEqual(Spacing.sm, Spacing.p12)
        XCTAssertEqual(Spacing.lg, Spacing.p24)
        XCTAssertEqual(Spacing.xl, Spacing.p32)
        XCTAssertEqual(Spacing.xxl, Spacing.p48)
    }

    // MARK: - Radius

    func testRadiusScaleMatchesMacOSControlRadii() {
        XCTAssertEqual(Radius.xs, 4)
        XCTAssertEqual(Radius.sm, 6)
        XCTAssertEqual(Radius.md, 8)
        XCTAssertEqual(Radius.lg, 12)
        XCTAssertEqual(Radius.xl, 16)
        XCTAssertEqual(Radius.pill, 9999)
    }

    // MARK: - Motion

    func testMotionTokensAreTheSpecifiedCurves() {
        XCTAssertEqual(Motion.hover, .easeOut(duration: 0.12))
        XCTAssertEqual(Motion.hoverOut, .easeOut(duration: 0.08))
        XCTAssertEqual(Motion.emphasized, .easeInOut(duration: 0.24))
        XCTAssertEqual(Motion.exit, .easeIn(duration: 0.16))
        XCTAssertEqual(Motion.press, .easeOut(duration: 0.10))
        XCTAssertEqual(Motion.reduced, .easeInOut(duration: 0.12))
        XCTAssertEqual(Motion.move, .spring(duration: 0.25, bounce: 0.2))
        XCTAssertEqual(Motion.reorder, .spring(duration: 0.25, bounce: 0.3))
    }

    func testMotionTokensAreDistinctWhereTheyShouldBe() {
        XCTAssertNotEqual(Motion.hover, Motion.hoverOut, "fade-out is faster than fade-in")
        XCTAssertNotEqual(Motion.move, Motion.reorder)
        XCTAssertNotEqual(Motion.emphasized, Motion.exit)
    }

    func testHoverAnimationPicksTheFade() {
        XCTAssertEqual(Motion.hoverAnimation(true), .easeOut(duration: 0.12))
        XCTAssertEqual(Motion.hoverAnimation(false), .easeOut(duration: 0.08))
        XCTAssertEqual(Motion.hoverAnimation(true), Motion.hover)
        XCTAssertEqual(Motion.hoverAnimation(false), Motion.hoverOut)
    }

    // MARK: - Shadow

    func testShadowTokensHaveColorRadiusAndOffset() {
        XCTAssertEqual(Shadow.selection.radius, 2)
        XCTAssertEqual(Shadow.selection.y, 1)
        XCTAssertEqual(Shadow.popover.radius, 12)
        XCTAssertEqual(Shadow.popover.y, 4)
        XCTAssertNotEqual(Shadow.selection.color, Shadow.popover.color)
    }
}
