//
//  AdaptiveFontSizeCalculatorTests.swift
//  TreemuxTests
//

import XCTest
@testable import Treemux

final class AdaptiveFontSizeCalculatorTests: XCTestCase {

    // MARK: - Pure formula

    func testReferencePPI_offsetZero_returnsBase() {
        XCTAssertEqual(AdaptiveFontSizeCalculator.fontSize(forPPI: 109, offset: 0), 11)
    }

    func testReferencePPI_positiveOffset_addsToBase() {
        XCTAssertEqual(AdaptiveFontSizeCalculator.fontSize(forPPI: 109, offset: 3), 14)
    }

    func testReferencePPI_negativeOffset_subtractsFromBase() {
        XCTAssertEqual(AdaptiveFontSizeCalculator.fontSize(forPPI: 109, offset: -2), 9)
    }

    func testHighPPI_scalesUp() {
        // MBP 14" effective PPI ~121 → 11 × 121 / 109 = 12.21 → 12
        XCTAssertEqual(AdaptiveFontSizeCalculator.fontSize(forPPI: 121, offset: 0), 12)
    }

    func testLowPPI_scalesDown() {
        // 24" 1080p ~92 PPI → 11 × 92 / 109 = 9.28 → 9
        XCTAssertEqual(AdaptiveFontSizeCalculator.fontSize(forPPI: 92, offset: 0), 9)
    }

    func testVeryHighPPI_scalesUpFurther() {
        // 4K 27" "More Space" ~163 PPI → 11 × 163 / 109 = 16.45 → 16
        XCTAssertEqual(AdaptiveFontSizeCalculator.fontSize(forPPI: 163, offset: 0), 16)
    }

    // MARK: - Offset clamp

    func testOffsetAbove_clampsToUpperBound() {
        let result = AdaptiveFontSizeCalculator.fontSize(forPPI: 109, offset: 99)
        // (11 + 39) × 1 = 50
        XCTAssertEqual(result, 50)
    }

    func testOffsetBelow_clampsToLowerBound() {
        let result = AdaptiveFontSizeCalculator.fontSize(forPPI: 109, offset: -99)
        // (11 - 10) × 1 = 1
        XCTAssertEqual(result, 1)
    }

    func testClampOffset_within_returnsValue() {
        XCTAssertEqual(AdaptiveFontSizeCalculator.clampOffset(5), 5)
    }

    func testClampOffset_above_returnsUpper() {
        XCTAssertEqual(AdaptiveFontSizeCalculator.clampOffset(100), 39)
    }

    func testClampOffset_below_returnsLower() {
        XCTAssertEqual(AdaptiveFontSizeCalculator.clampOffset(-100), -10)
    }

    func testClampOffset_atUpperBound_returnsUpper() {
        XCTAssertEqual(AdaptiveFontSizeCalculator.clampOffset(39), 39)
    }

    func testClampOffset_justAboveUpperBound_returnsUpper() {
        XCTAssertEqual(AdaptiveFontSizeCalculator.clampOffset(40), 39)
    }

    func testUpperBoundOffset_producesHistoricalMaximum() {
        // (11 + 39) × 109 / 109 = 50, below the 72pt ceiling
        XCTAssertEqual(AdaptiveFontSizeCalculator.fontSize(forPPI: 109, offset: 39), 50)
    }

    func testLowerBoundOffset_landsExactlyOnFloor() {
        // (11 - 10) × 109 / 109 = 1 — the lowest offset must reach the floor
        // exactly at reference PPI, otherwise the slider has dead steps at the bottom.
        XCTAssertEqual(AdaptiveFontSizeCalculator.fontSize(forPPI: 109, offset: -10), 1)
    }

    // MARK: - Final clamp [1, 72]

    func testExtremeUpward_clampsTo72() {
        // (11 + 12) × 600 / 109 = 126.6 → 127 → clamp 72
        let result = AdaptiveFontSizeCalculator.fontSize(forPPI: 600, offset: 12)
        XCTAssertEqual(result, 72)
    }

    func testExtremeDownward_clampsToFloor() {
        // (11 - 10) × 30 / 109 = 0.28 → 0 → clamp 1
        let result = AdaptiveFontSizeCalculator.fontSize(forPPI: 30, offset: -10)
        XCTAssertEqual(result, 1)
    }

    // MARK: - Constants

    func testBase_is11() {
        XCTAssertEqual(AdaptiveFontSizeCalculator.base, 11)
    }

    func testReferencePPI_is109() {
        XCTAssertEqual(AdaptiveFontSizeCalculator.referencePPI, 109)
    }

    func testOffsetRange_isMinus10To39() {
        XCTAssertEqual(AdaptiveFontSizeCalculator.offsetRange, -10 ... 39)
    }

    func testPointRange_is1To72() {
        XCTAssertEqual(AdaptiveFontSizeCalculator.pointRange, 1 ... 72)
    }

    func testLowerOffsetBound_matchesFloorAtReferencePPI() {
        // Invariant: base + offsetRange.lowerBound == pointRange.lowerBound.
        // The floor (1pt) mirrors Ghostty's own `set_font_size` minimum, so the
        // point size shown in Settings never disagrees with what is rendered.
        XCTAssertEqual(
            AdaptiveFontSizeCalculator.base + AdaptiveFontSizeCalculator.offsetRange.lowerBound,
            AdaptiveFontSizeCalculator.pointRange.lowerBound
        )
    }

    // MARK: - NSScreen helpers (nil paths)

    func testEffectivePPI_nilScreen_returnsNil() {
        XCTAssertNil(AdaptiveFontSizeCalculator.effectivePPI(for: nil))
    }

    func testFontSizeForScreen_nilScreen_usesReferencePPI() {
        // (11 + 0) × 109 / 109 = 11
        XCTAssertEqual(AdaptiveFontSizeCalculator.fontSize(for: nil, offset: 0), 11)
        // (11 + 3) × 109 / 109 = 14
        XCTAssertEqual(AdaptiveFontSizeCalculator.fontSize(for: nil, offset: 3), 14)
    }
}
