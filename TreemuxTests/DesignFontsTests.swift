//
//  DesignFontsTests.swift
//  TreemuxTests
//
//  Typography roles: chrome (SF Pro) and the monospaced data layer. Font
//  equality is value-based but weight-sensitive (`.regular` != unspecified),
//  so every expectation spells the weight out exactly as the role does.
//

import SwiftUI
import XCTest
@testable import Treemux

final class DesignFontsTests: XCTestCase {

    // MARK: - Chrome roles (SF Pro)

    func testChromeRolesMatchTheirSpec() {
        XCTAssertEqual(DesignFonts.pageTitle, .system(size: 17, weight: .semibold))
        XCTAssertEqual(DesignFonts.emptyTitle, .system(size: 15, weight: .semibold))
        XCTAssertEqual(DesignFonts.searchField, .system(size: 15, weight: .regular))
        XCTAssertEqual(DesignFonts.sectionTitle, .system(size: 13, weight: .semibold))
        XCTAssertEqual(DesignFonts.body, .system(size: 13, weight: .regular))
        XCTAssertEqual(DesignFonts.callout, .system(size: 12, weight: .regular))
        XCTAssertEqual(DesignFonts.caption, .system(size: 11, weight: .regular))
        XCTAssertEqual(DesignFonts.chromeStrong, .system(size: 11, weight: .semibold))
        XCTAssertEqual(DesignFonts.footnote, .system(size: 10, weight: .regular))
        XCTAssertEqual(DesignFonts.badgeLabel, .system(size: 10, weight: .medium))
        XCTAssertEqual(DesignFonts.emptyGlyph, .system(size: 40, weight: .regular))
    }

    func testTrackingTokens() {
        XCTAssertEqual(DesignFonts.pageTitleTracking, -0.1)
    }

    func testLegacyAliasesEqualTheNewRoles() {
        XCTAssertEqual(DesignFonts.dialogTitle, DesignFonts.pageTitle)
        XCTAssertEqual(DesignFonts.dialogTitleTracking, DesignFonts.pageTitleTracking)
        XCTAssertEqual(DesignFonts.chromeBody, DesignFonts.body)
        XCTAssertEqual(DesignFonts.chromeCaption, DesignFonts.caption)
    }

    func testChromeRolesAreSansNotMonospaced() {
        XCTAssertNotEqual(DesignFonts.body, .system(size: 13, weight: .regular, design: .monospaced))
        XCTAssertNotEqual(DesignFonts.badgeLabel, .system(size: 10, weight: .medium, design: .monospaced))
    }

    func testChromeRolesAreDistinctBySizeOrWeight() {
        XCTAssertNotEqual(DesignFonts.caption, DesignFonts.chromeStrong)
        XCTAssertNotEqual(DesignFonts.body, DesignFonts.callout)
        XCTAssertNotEqual(DesignFonts.pageTitle, DesignFonts.emptyTitle)
    }

    // MARK: - Data layer roles (mono)

    func testDataLayerRolesMatchTheirSpec() {
        XCTAssertEqual(DesignFonts.dataTitle, .system(size: 13, weight: .medium, design: .monospaced))
        XCTAssertEqual(DesignFonts.dataRow, .system(size: 12, weight: .regular, design: .monospaced))
        XCTAssertEqual(DesignFonts.dataRowMedium, .system(size: 12, weight: .medium, design: .monospaced))
        XCTAssertEqual(DesignFonts.dataRowSelected, .system(size: 12, weight: .semibold, design: .monospaced))
        XCTAssertEqual(DesignFonts.dataMeta, .system(size: 11, weight: .medium, design: .monospaced))
        XCTAssertEqual(DesignFonts.dataCaption, .system(size: 11, weight: .regular, design: .monospaced))
        XCTAssertEqual(DesignFonts.dataMicro, .system(size: 10, weight: .semibold, design: .monospaced))
        XCTAssertEqual(DesignFonts.dataBody, .system(size: 13, weight: .regular, design: .monospaced))
    }

    func testTreeDensityMapsOntoDataRoles() {
        XCTAssertEqual(DesignFonts.dataLayer(density: .compact), DesignFonts.dataRow)
        XCTAssertEqual(DesignFonts.dataLayer(density: .comfortable), DesignFonts.dataBody)
        XCTAssertEqual(DesignFonts.dataLayer(density: .spacious), .system(size: 15, weight: .regular, design: .monospaced))
    }

    func testDataLayerRolesAreMonospaced() {
        XCTAssertNotEqual(DesignFonts.dataTitle, .system(size: 13, weight: .medium))
        XCTAssertNotEqual(DesignFonts.dataRow, DesignFonts.body)
        XCTAssertNotEqual(DesignFonts.dataRowSelected, DesignFonts.dataRow,
                          "the selected row is semibold, not regular")
    }

    // MARK: - Helpers

    func testGlyphHelperBuildsSFSymbols() {
        XCTAssertEqual(DesignFonts.glyph(13, weight: .medium), .system(size: 13, weight: .medium))
        // Default glyph weight is medium.
        XCTAssertEqual(DesignFonts.glyph(12), .system(size: 12, weight: .medium))
    }
}
