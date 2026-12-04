//
//  L10n.swift
//  Treemux
//
//  Localization support for AppKit-side strings (alerts, menus, notices,
//  error descriptions).
//
//  SwiftUI resolves `LocalizedStringKey` through the `\.locale` that
//  `LanguageManager` injects, but `String(localized:)` resolves through
//  `Bundle.main`, whose preferred localization CFBundle caches on first use
//  and never refreshes for the life of the process — not even after
//  `AppleLanguages` is rewritten or removed. A stale per-app override left
//  behind by an explicit language choice therefore kept every AppKit-built
//  string in the development language while the SwiftUI views were already
//  translated. Passing `bundle: L10n.bundle` routes those lookups through
//  the `.lproj` of the active UI language instead.
//

import Foundation

enum L10n {
    private static let lock = NSLock()
    private static var storedBundle: Bundle?

    /// Bundle of the `.lproj` matching the active UI language, or nil to let
    /// `String(localized:)` fall back to `Bundle.main`. Updated by
    /// `LanguageManager`; safe to read from any thread.
    static var bundle: Bundle? {
        get {
            lock.lock()
            defer { lock.unlock() }
            return storedBundle
        }
        set {
            lock.lock()
            defer { lock.unlock() }
            storedBundle = newValue
        }
    }

    /// Resolves a dynamic localization key against the active UI language bundle.
    static func localized(_ key: String) -> String {
        (bundle ?? .main).localizedString(forKey: key, value: key, table: nil)
    }

    /// Points `bundle` at the `.lproj` named `language` inside `main`; nil
    /// (plain `Bundle.main` lookups) when that directory does not exist.
    static func setLanguage(_ language: String, in main: Bundle = .main) {
        if let path = main.path(forResource: language, ofType: "lproj") {
            bundle = Bundle(path: path)
        } else if language == main.developmentLocalization {
            bundle = sourceLanguageTable(language)
        } else {
            bundle = nil
        }
    }

    /// `en` is the source language, so Xcode ships no `en.lproj`: its strings
    /// are the catalog keys themselves. To let an explicit "English" choice
    /// switch AppKit strings at runtime in a process that started in another
    /// language, lookups are pointed at an empty table so every key resolves
    /// to itself (missing keys come back verbatim).
    private static func sourceLanguageTable(_ language: String) -> Bundle? {
        let directory = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Treemux", isDirectory: true)
            .appendingPathComponent("\(language).lproj", isDirectory: true)
        let table = directory.appendingPathComponent("Localizable.strings")
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        if !FileManager.default.fileExists(atPath: table.path) {
            let empty = "<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n<plist version=\"1.0\"><dict/></plist>\n"
            try? Data(empty.utf8).write(to: table, options: .atomic)
        }
        return Bundle(path: directory.path)
    }
}
