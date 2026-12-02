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

import SwiftUI

enum DesignFonts {
    /// Monospaced font for the data layer.
    static func dataLayer(size: CGFloat, weight: Font.Weight = .regular) -> Font {
        .system(size: size, weight: weight, design: .monospaced)
    }

    /// SF Symbols glyph at a fixed point size (icons are sized, not typeset).
    static func glyph(_ size: CGFloat, weight: Font.Weight = .medium) -> Font {
        .system(size: size, weight: weight)
    }

    /// System font for chrome.
    static func chrome(size: CGFloat, weight: Font.Weight = .regular) -> Font {
        .system(size: size, weight: weight)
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
    static let pageTitle: Font = chrome(size: 17, weight: .semibold)
    static let pageTitleTracking: CGFloat = -0.1
    /// Legacy alias for `pageTitle`; new code uses `pageTitle`.
    static let dialogTitle: Font = pageTitle
    static let dialogTitleTracking: CGFloat = pageTitleTracking

    /// Empty-state heading (HIG Title 3).
    static let emptyTitle: Font = chrome(size: 15, weight: .semibold)
    /// Search / palette input.
    static let searchField: Font = chrome(size: 15, weight: .regular)

    /// Section / group heading inside dialogs and the sidebar.
    static let sectionTitle: Font = chrome(size: 13, weight: .semibold)
    /// Default chrome body copy and button labels.
    static let body: Font = chrome(size: 13, weight: .regular)
    /// Legacy alias for `body`.
    static let chromeBody: Font = body

    /// Secondary copy: subtitles, settings footers, sheet explanations.
    static let callout: Font = chrome(size: 12, weight: .regular)

    /// Small chrome labels: sidebar section headers (semibold), badges,
    /// shortcut hints.
    static let caption: Font = chrome(size: 11, weight: .regular)
    /// Legacy alias for `caption`.
    static let chromeCaption: Font = caption
    /// Emphasized small chrome label.
    static let chromeStrong: Font = chrome(size: 11, weight: .semibold)

    /// Tertiary explanation text; never for interactive labels.
    static let footnote: Font = chrome(size: 10, weight: .regular)
    /// Small uppercase group label ("Files" / "Shell"). Apply
    /// `.tracking(eyebrowTracking)` + `.textCase(.uppercase)`.
    static let eyebrow: Font = chrome(size: 10, weight: .semibold)
    static let eyebrowTracking: CGFloat = 0.4

    /// Oversized glyph for empty states.
    static let emptyGlyph: Font = chrome(size: 40, weight: .regular)

    // MARK: - Data layer semantic roles (mono)

    /// Pane header title.
    static let dataTitle: Font = dataLayer(size: 13, weight: .medium)
    /// Tab titles, file names (regular); `dataRowSelected` for the active row.
    static let dataRow: Font = dataLayer(size: 12, weight: .regular)
    static let dataRowSelected: Font = dataLayer(size: 12, weight: .semibold)
    /// Branch names, paths, badges, shortcut glyphs.
    static let dataMeta: Font = dataLayer(size: 11, weight: .medium)
    /// Micro labels such as pane counts.
    static let dataMicro: Font = dataLayer(size: 10, weight: .semibold)
}
