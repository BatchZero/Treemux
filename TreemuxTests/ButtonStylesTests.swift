//
//  ButtonStylesTests.swift
//  TreemuxTests
//
//  The button grammar's kind/size matrix. Colors are read from the
//  ThemeManager by the rendered body, so the style values only carry
//  kind + size (see ButtonStyles.swift).
//

import SwiftUI
import XCTest
@testable import Treemux

final class ButtonStylesTests: XCTestCase {

    // MARK: - TreemuxButtonStyle

    func testDefaultStyleIsSecondaryRegular() {
        let style = TreemuxButtonStyle()
        XCTAssertEqual(style.kind, .secondary)
        XCTAssertEqual(style.size, .regular)
    }

    func testStaticStylesMapToTheirKind() {
        XCTAssertEqual(TreemuxButtonStyle.primary.kind, .primary)
        XCTAssertEqual(TreemuxButtonStyle.secondary.kind, .secondary)
        XCTAssertEqual(TreemuxButtonStyle.ghost.kind, .ghost)
        XCTAssertEqual(TreemuxButtonStyle.destructive.kind, .destructive)
        XCTAssertEqual(TreemuxButtonStyle.hero.kind, .hero)
    }

    func testStaticStylesUseTheRegularSizeExceptTheHero() {
        XCTAssertEqual(TreemuxButtonStyle.primary.size, .regular)
        XCTAssertEqual(TreemuxButtonStyle.secondary.size, .regular)
        XCTAssertEqual(TreemuxButtonStyle.ghost.size, .regular)
        XCTAssertEqual(TreemuxButtonStyle.destructive.size, .regular)
        XCTAssertEqual(TreemuxButtonStyle.hero.size, .hero)
    }

    func testPrimaryAndHeroMatrix() {
        let primary = TreemuxButtonStyle.primary
        XCTAssertEqual(primary.kind, .primary)
        XCTAssertEqual(primary.size, .regular)

        let hero = TreemuxButtonStyle.hero
        XCTAssertEqual(hero.kind, .hero)
        XCTAssertEqual(hero.size, .hero)
    }

    func testTreemuxFactoryPassesKindAndSize() {
        let large = TreemuxButtonStyle.treemux(.primary, size: .large)
        XCTAssertEqual(large.kind, .primary)
        XCTAssertEqual(large.size, .large)

        let secondary = TreemuxButtonStyle.treemux(.secondary)
        XCTAssertEqual(secondary.kind, .secondary)
        XCTAssertEqual(secondary.size, .regular)
    }

    func testSizesFollowTheMacOSControlScale() {
        XCTAssertEqual(TreemuxButtonStyle.Size.compact.height, 22)
        XCTAssertEqual(TreemuxButtonStyle.Size.regular.height, 26)
        XCTAssertEqual(TreemuxButtonStyle.Size.large.height, 30)
        XCTAssertEqual(TreemuxButtonStyle.Size.hero.height, 36)
    }

    func testSizesHaveMatchingHorizontalPadding() {
        XCTAssertEqual(TreemuxButtonStyle.Size.compact.horizontalPadding, Spacing.p8)
        XCTAssertEqual(TreemuxButtonStyle.Size.regular.horizontalPadding, Spacing.p12)
        XCTAssertEqual(TreemuxButtonStyle.Size.large.horizontalPadding, Spacing.p16)
        XCTAssertEqual(TreemuxButtonStyle.Size.hero.horizontalPadding, Spacing.p20)
    }

    func testStaticStylesResolveThroughLeadingDotSyntax() {
        // The factories live in `extension ButtonStyle where Self == …`.
        let primary: TreemuxButtonStyle = .primary
        XCTAssertEqual(primary.kind, .primary)
        let hero: TreemuxButtonStyle = .hero
        XCTAssertEqual(hero.kind, .hero)
        let large: IconButtonStyle = .iconLarge
        XCTAssertEqual(large.size, .l)
    }

    // MARK: - IconButtonStyle

    func testIconSizesFollowTheGlyphButtonScale() {
        XCTAssertEqual(IconButtonStyle.Size.s.side, 22)
        XCTAssertEqual(IconButtonStyle.Size.m.side, 26)
        XCTAssertEqual(IconButtonStyle.Size.l.side, 28)
    }

    func testIconSizesScaleTheGlyph() {
        XCTAssertEqual(IconButtonStyle.Size.s.glyphSize, 11.5)
        XCTAssertEqual(IconButtonStyle.Size.m.glyphSize, 13)
        XCTAssertEqual(IconButtonStyle.Size.l.glyphSize, 14)
    }

    func testIconButtonsShareUnifiedSquircleRadii() {
        XCTAssertEqual(IconButtonStyle.Size.s.radius, Radius.xs)
        XCTAssertEqual(IconButtonStyle.Size.m.radius, Radius.sm)
        XCTAssertEqual(IconButtonStyle.Size.l.radius, Radius.sm)
    }

    func testDefaultIconStyleIsMedium() {
        XCTAssertEqual(IconButtonStyle().size, .m)
    }

    func testStaticIconStylesMapToTheirSize() {
        XCTAssertEqual(IconButtonStyle.iconSmall.size, .s)
        XCTAssertEqual(IconButtonStyle.iconMedium.size, .m)
        XCTAssertEqual(IconButtonStyle.iconLarge.size, .l)
    }
}
