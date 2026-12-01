//
//  LocalizationTests.swift
//  TreemuxTests
//
//  AppKit-side strings (`String(localized:bundle: L10n.bundle)`) must follow
//  the in-app language even though `Bundle.main` caches its preferred
//  localization for the whole process and ignores later `AppleLanguages` edits.
//

import XCTest
@testable import Treemux

@MainActor
final class LocalizationTests: XCTestCase {
    private var savedAppleLanguages: Any?

    override func setUp() async throws {
        savedAppleLanguages = UserDefaults.standard
            .persistentDomain(forName: Bundle.main.bundleIdentifier!)?["AppleLanguages"]
    }

    override func tearDown() async throws {
        if let savedAppleLanguages {
            UserDefaults.standard.set(savedAppleLanguages, forKey: "AppleLanguages")
        } else {
            UserDefaults.standard.removeObject(forKey: "AppleLanguages")
        }
        L10n.setLanguage("en")
    }

    // MARK: Language → lproj resolution

    func testExplicitLanguageSelectsItsOwnLproj() {
        XCTAssertEqual(LanguageManager.lprojName(for: "zh-Hans", systemLanguages: ["en-US"]), "zh-Hans")
        XCTAssertEqual(LanguageManager.lprojName(for: "en", systemLanguages: ["zh-Hans-US"]), "en")
    }

    func testSystemLanguageFollowsTheUsersPreferences() {
        XCTAssertEqual(
            LanguageManager.lprojName(for: "system", systemLanguages: ["zh-Hans-US", "en-US"]),
            "zh-Hans"
        )
        XCTAssertEqual(
            LanguageManager.lprojName(for: "system", systemLanguages: ["en-GB", "zh-Hans-CN"]),
            "en"
        )
    }

    func testUnsupportedLanguageFallsBackToDevelopmentLocalization() {
        XCTAssertEqual(LanguageManager.lprojName(for: "fr", systemLanguages: ["zh-Hans-US"]), "en")
        XCTAssertEqual(LanguageManager.lprojName(for: "system", systemLanguages: ["fr-FR", "ja-JP"]), "en")
    }

    // MARK: AppKit lookups follow the manager

    func testManagerPointsAppKitLookupsAtItsLanguage() throws {
        let manager = LanguageManager(languageCode: "zh-Hans", systemLanguages: { ["en-US"] })
        XCTAssertEqual(
            try XCTUnwrap(L10n.bundle).bundlePath,
            Bundle.main.path(forResource: "zh-Hans", ofType: "lproj")
        )
        XCTAssertEqual(String(localized: "Use tmux", bundle: L10n.bundle), "使用 tmux")

        manager.apply(languageCode: "en")
        XCTAssertEqual(String(localized: "Use tmux", bundle: L10n.bundle), "Use tmux",
                       "no en.lproj ships; the synthesized empty table must return the key itself")
        XCTAssertEqual(manager.locale.identifier, "en")
    }

    func testSourceLanguageSwitchWorksInAProcessThatStartedTranslated() throws {
        // Simulate a process whose CFBundle cache says zh-Hans (as on a Chinese
        // system): switching to English must still yield English AppKit strings.
        _ = LanguageManager(languageCode: "zh-Hans", systemLanguages: { ["zh-Hans-US"] })
        XCTAssertEqual(String(localized: "Use tmux", bundle: L10n.bundle), "使用 tmux")

        L10n.setLanguage("en", in: Bundle.main)

        XCTAssertEqual(String(localized: "Use tmux", bundle: L10n.bundle), "Use tmux")
        XCTAssertEqual(
            String.localizedStringWithFormat(String(localized: "Keep sessions on “%@” alive with tmux?", bundle: L10n.bundle), "h"),
            "Keep sessions on “h” alive with tmux?"
        )
    }

    func testApplyOnOneManagerSwitchesEveryManager() {
        let first = LanguageManager(languageCode: "en", systemLanguages: { ["en-US"] })
        let second = LanguageManager(languageCode: "en", systemLanguages: { ["en-US"] })

        first.apply(languageCode: "zh-Hans")

        XCTAssertEqual(second.languageCode, "zh-Hans")
        XCTAssertEqual(second.locale.identifier, "zh-Hans")
        XCTAssertEqual(String(localized: "Use tmux", bundle: L10n.bundle), "使用 tmux")
    }

    func testApplyWithSameLanguageRepairsOverrideWithoutRepublishingLocale() {
        let manager = LanguageManager(languageCode: "system", systemLanguages: { ["zh-Hans-US", "en-US"] })
        UserDefaults.standard.set(["en"], forKey: "AppleLanguages")
        var received: [Locale] = []
        let subscription = manager.localePublisher.sink { received.append($0) }
        defer { subscription.cancel() }

        manager.apply(languageCode: "system")

        XCTAssertEqual(received, [], "nothing changed visually; no rebuild needed")
        XCTAssertNil(
            UserDefaults.standard.persistentDomain(forName: Bundle.main.bundleIdentifier!)?["AppleLanguages"],
            "the stale per-app override is removed again"
        )
    }

    /// The bug report: an earlier explicit "en" choice left `AppleLanguages` in
    /// the app domain and CFBundle had already locked "en" in for the process.
    /// SwiftUI followed the system language, every AppKit alert stayed English.
    func testStaleAppOverrideDoesNotLeakIntoAppKitStrings() {
        UserDefaults.standard.set(["en"], forKey: "AppleLanguages")
        _ = Bundle.main.preferredLocalizations // locks CFBundle's cache, as AppKit init does

        let manager = LanguageManager(languageCode: "system", systemLanguages: { ["zh-Hans-US", "en-US"] })

        XCTAssertEqual(manager.locale.identifier, "zh-Hans-US")
        XCTAssertEqual(String(localized: "Use tmux", bundle: L10n.bundle), "使用 tmux")
        XCTAssertNil(
            UserDefaults.standard.persistentDomain(forName: Bundle.main.bundleIdentifier!)?["AppleLanguages"]
        )
    }

    func testMissingLprojFallsBackToMainBundle() {
        L10n.setLanguage("xx-YY", in: Bundle.main)
        XCTAssertNil(L10n.bundle)
        XCTAssertEqual(String(localized: "Use tmux", bundle: L10n.bundle), String(localized: "Use tmux"))
    }
}
