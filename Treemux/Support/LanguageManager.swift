//
//  LanguageManager.swift
//  Treemux
//

import Combine
import CoreFoundation
import Foundation
import Observation
import SwiftUI

/// Manages application language override and publishes a Locale
/// for SwiftUI environment injection.
///
/// Two consumers have to agree on the active language:
/// - SwiftUI views read `locale` from the environment (``WindowContext``).
/// - AppKit code calls `String(localized:bundle: L10n.bundle)`; the bundle is
///   repointed here on every change because `Bundle.main` caches its preferred
///   localization for the whole process and cannot be switched at runtime.
@MainActor
@Observable
final class LanguageManager {

    /// The active locale derived from the language setting.
    /// Bind this to `.environment(\.locale)` on the root view.
    private(set) var locale: Locale {
        didSet { localeSubject.send(locale) }
    }

    /// The raw setting: "system" or a language code such as "zh-Hans".
    private(set) var languageCode: String

    @ObservationIgnored private let localeSubject = PassthroughSubject<Locale, Never>()
    @ObservationIgnored private let systemLanguages: () -> [String]
    /// Bridge for WindowContext's root-view rebuild. Delivers the new locale
    /// as payload; never replays — subscriber needs no `.dropFirst()`.
    var localePublisher: AnyPublisher<Locale, Never> { localeSubject.eraseToAnyPublisher() }

    /// Language codes pushed by `apply` so every window's manager follows a
    /// change made from any other window. Each window owns its own manager.
    private static let changes = PassthroughSubject<String, Never>()
    @ObservationIgnored private var changesCancellable: AnyCancellable?

    init(
        languageCode: String,
        systemLanguages: @escaping () -> [String] = LanguageManager.systemPreferredLanguages
    ) {
        self.systemLanguages = systemLanguages
        self.languageCode = languageCode
        Self.persistOverride(languageCode)
        self.locale = Self.resolveLocale(languageCode, systemLanguages: systemLanguages())
        L10n.setLanguage(Self.lprojName(for: languageCode, systemLanguages: systemLanguages()))
        changesCancellable = Self.changes.sink { [weak self] code in
            self?.adopt(code)
        }
    }

    /// Apply a new language setting at runtime.
    /// Updates the published locale (immediate SwiftUI effect)
    /// and persists the override for next launch.
    func apply(languageCode: String) {
        Self.persistOverride(languageCode)
        adopt(languageCode)
        Self.changes.send(languageCode)
    }

    // MARK: - Language resolution

    /// The `.lproj` of `main` that serves `code`: an explicit code maps to its
    /// own directory when the bundle has one, "system" follows the user's
    /// language preferences, and a language the bundle lacks falls back to its
    /// development localization.
    nonisolated static func lprojName(for code: String, systemLanguages: [String], main: Bundle = .main) -> String {
        let preferences = code == "system" ? systemLanguages : [code]
        return Bundle.preferredLocalizations(from: main.localizations, forPreferences: preferences).first
            ?? main.developmentLocalization
            ?? "en"
    }

    // MARK: - Private

    /// Switches this instance (and the shared AppKit bundle) to `code`.
    private func adopt(_ code: String) {
        guard code != languageCode else { return }
        languageCode = code
        locale = Self.resolveLocale(code, systemLanguages: systemLanguages())
        L10n.setLanguage(Self.lprojName(for: code, systemLanguages: systemLanguages()))
    }

    /// Side-effect-free locale lookup for callers (such as the menu bar) that
    /// render while no `WindowContext` is open.
    static func effectiveLocale(for code: String) -> Locale {
        resolveLocale(code, systemLanguages: systemPreferredLanguages())
    }

    private static func resolveLocale(_ code: String, systemLanguages: [String]) -> Locale {
        guard code == "system" else {
            return Locale(identifier: code)
        }
        guard let identifier = systemLanguages.first else {
            return Locale.autoupdatingCurrent
        }
        return Locale(identifier: identifier)
    }

    private static func systemPreferredLanguages() -> [String] {
        let value = CFPreferencesCopyValue(
            "AppleLanguages" as CFString,
            kCFPreferencesAnyApplication,
            kCFPreferencesCurrentUser,
            kCFPreferencesAnyHost
        )
        return value as? [String] ?? Locale.preferredLanguages
    }

    private static func persistOverride(_ code: String) {
        guard code != "system" else {
            UserDefaults.standard.removeObject(forKey: "AppleLanguages")
            return
        }
        UserDefaults.standard.set([code], forKey: "AppleLanguages")
    }
}
