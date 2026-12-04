//
//  DesignFonts.swift
//  Treemux
//
//  Typography roles: a monospaced data layer (file names, tab titles, tree
//  rows, paths) reusing the terminal's feel; chrome (menus, settings, dialogs)
//  on SF Pro. Sizes never go below 10pt (HIG) and weights only use regular /
//  medium / semibold so the two layers stay distinguishable by design, not by
//  boldness.
//
//  Call sites use the named roles (`DesignFonts.body`, `DesignFonts.dataRow`).
//  The raw-size builders are deprecated so the compiler points at every place
//  that still typesets by number; add a role there instead of a new literal.
//

import AppKit
import CoreText
import SwiftUI

enum DesignFonts {
    // MARK: - Raw builders (internal)

    /// SF Pro at a fixed point size.
    private static func sf(_ size: CGFloat, weight: Font.Weight = .regular) -> Font {
        .system(size: size, weight: weight)
    }

    /// Monospaced at a fixed point size.
    private static func mono(_ size: CGFloat, weight: Font.Weight = .regular) -> Font {
        .system(size: size, weight: weight, design: .monospaced)
    }

    /// SF Symbols glyph at a fixed point size (icons are sized, not typeset).
    static func glyph(_ size: CGFloat, weight: Font.Weight = .medium) -> Font {
        sf(size, weight: weight)
    }

    /// System font for chrome at a raw size. Deprecated: use a role.
    @available(*, deprecated, message: "Use a DesignFonts role (body / callout / caption / footnote / searchField) instead of a raw size.")
    static func chrome(size: CGFloat, weight: Font.Weight = .regular) -> Font {
        sf(size, weight: weight)
    }

    /// Monospaced font at a raw size. Deprecated: use a data role.
    @available(*, deprecated, message: "Use a DesignFonts data role (dataTitle / dataRow / dataMeta / dataMicro) instead of a raw size.")
    static func dataLayer(size: CGFloat, weight: Font.Weight = .regular) -> Font {
        mono(size, weight: weight)
    }

    /// File-tree row font for a `TreeDensity`. Density is the one place where
    /// the data-layer size is user-set, so it maps onto roles instead of a
    /// raw number: compact 12, comfortable 13, spacious 15 (mono regular).
    static func dataLayer(density: TreeDensity) -> Font {
        switch density {
        case .compact: return dataRow
        case .comfortable: return dataBody
        case .spacious: return mono(15)
        }
    }
}

extension DesignFonts {
    // MARK: - Chrome semantic roles (SF Pro)
    //
    // DESIGN.md's 56/40px marketing display sizes don't apply to IDE chrome.
    // Titles keep the SF Pro tight-tracking signature; body/caption land at
    // macOS-standard 13/12/11 so dialogs read as native, not oversized.

    /// Sheet / settings page title (17pt is the macOS window-title size).
    /// Apply `.tracking(pageTitleTracking)` on the title Text.
    static let pageTitle: Font = sf(17, weight: .semibold)
    static let pageTitleTracking: CGFloat = -0.1
    /// Legacy alias for `pageTitle`; new code uses `pageTitle`.
    static let dialogTitle: Font = pageTitle
    static let dialogTitleTracking: CGFloat = pageTitleTracking

    /// Empty-state heading (HIG Title 3).
    static let emptyTitle: Font = sf(15, weight: .semibold)
    /// Search / palette input.
    static let searchField: Font = sf(15, weight: .regular)

    /// Section / group heading inside dialogs and the sidebar.
    static let sectionTitle: Font = sf(13, weight: .semibold)
    /// Default chrome body copy and button labels.
    static let body: Font = sf(13, weight: .regular)
    /// Legacy alias for `body`.
    static let chromeBody: Font = body

    /// Secondary copy: subtitles, settings footers, sheet explanations.
    static let callout: Font = sf(12, weight: .regular)

    /// Small chrome labels: sidebar section headers (semibold), badges,
    /// shortcut hints.
    static let caption: Font = sf(11, weight: .regular)
    /// Legacy alias for `caption`.
    static let chromeCaption: Font = caption
    /// Emphasized small chrome label.
    static let chromeStrong: Font = sf(11, weight: .semibold)

    /// Tertiary explanation text; never for interactive labels.
    static let footnote: Font = sf(10, weight: .regular)

    /// Oversized glyph for empty states.
    static let emptyGlyph: Font = sf(40, weight: .regular)

    /// Text inside a `badge-label` pill ("current", tool names).
    static let badgeLabel: Font = sf(10, weight: .medium)

    // MARK: - Data layer semantic roles (mono)

    /// Pane header title.
    static let dataTitle: Font = mono(13, weight: .medium)
    /// Tab titles, file names (regular); `dataRowSelected` for the active row.
    static let dataRow: Font = mono(12, weight: .regular)
    /// Hovered / resting tab title.
    static let dataRowMedium: Font = mono(12, weight: .medium)
    static let dataRowSelected: Font = mono(12, weight: .semibold)
    /// Branch names, paths, badges, shortcut glyphs.
    static let dataMeta: Font = mono(11, weight: .medium)
    /// Monospaced hint / caption text (empty-state tips, kbd-style hints).
    static let dataCaption: Font = mono(11, weight: .regular)
    /// Comfortable-density tree rows: 13pt mono, regular.
    static let dataBody: Font = mono(13, weight: .regular)
    /// Micro labels such as pane counts.
    static let dataMicro: Font = mono(10, weight: .semibold)

    // MARK: - Shortcut keycap roles (SF Pro + high legibility + slashed zero)

    /// Builds an SF Pro font tuned for keyboard shortcut pills: proportional
    /// width keeps uppercase `O` wide and circular, `ss06` adds high-legibility
    /// disambiguation (`I`/`l`/`1`), and `cv08` slashes digit `0` so `⌘O` and
    /// `⌘0` are unmistakable at small sizes.
    static func shortcutNSFont(size: CGFloat, weight: NSFont.Weight) -> NSFont {
        let base = NSFont.systemFont(ofSize: size, weight: weight)
        let descriptor = base.fontDescriptor.addingAttributes([
            .featureSettings: [
                [
                    NSFontDescriptor.FeatureKey.typeIdentifier: kStylisticAlternativesType,
                    NSFontDescriptor.FeatureKey.selectorIdentifier: kStylisticAltSixOnSelector,
                ],
                [
                    kCTFontOpenTypeFeatureTag as NSFontDescriptor.FeatureKey: "cv08",
                    kCTFontOpenTypeFeatureValue as NSFontDescriptor.FeatureKey: 1,
                ],
            ],
        ])
        return NSFont(descriptor: descriptor, size: size) ?? base
    }

    /// Keycap badge and shortcut recorder text (11pt SF Pro medium, slashed zero).
    static let shortcutKey: Font = Font(shortcutNSFont(size: 11, weight: .medium))
    /// Compact command-palette keycap text (10pt SF Pro semibold, slashed zero).
    static let shortcutKeyMicro: Font = Font(shortcutNSFont(size: 10, weight: .semibold))
}
