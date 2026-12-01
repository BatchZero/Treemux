#!/usr/bin/env python3
"""Checks that every user-facing string literal is covered by the string catalog.

The project builds with SWIFT_EMIT_LOC_STRINGS=NO, so Xcode never adds new
keys to Treemux/Localizable.xcstrings on its own. A literal that is passed to a
localizing API (SwiftUI `Text("…")`, `String(localized:)`, `LocalizedStringKey(…)`)
but has no catalog entry silently shows the English key in every language.
This script lists those keys, plus AppKit literals that bypass localization
and `String(localized:)` calls that forgot `bundle: L10n.bundle`.

Usage: python3 scripts/check-i18n.py   (exit 1 when something is missing)
"""
import glob
import json
import os
import re
import sys

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
CATALOG = os.path.join(ROOT, "Treemux", "Localizable.xcstrings")
LIT = r'"((?:[^"\\]|\\.)*)"'
# `\(` … `)` interpolation with at most one level of nested parentheses.
INTERP = re.compile(r"\\\((?:[^()]|\([^()]*\))*\)")
# Lines that are never user-visible.
NOISE = re.compile(r"print\(|logger|Logger|os_log|signpost|debugPrint|assert|fatalError|precondition|NSLog|#expect|XCTAssert|//.*$")
# APIs whose string-literal argument is a localization key.
LOCALIZED_APIS = [
    r"Text\(", r"Button\(", r"Toggle\(", r"Label\(", r"Picker\(", r"TextField\(", r"SecureField\(",
    r"Section\(", r"\.help\(", r"\.navigationTitle\(", r"\.navigationSubtitle\(", r"\.alert\(",
    r"\.confirmationDialog\(", r"Stepper\(", r"DatePicker\(", r"GroupBox\(", r"DisclosureGroup\(",
    r"LabeledContent\(", r"TableColumn\(", r"Menu\(", r"ContentUnavailableView\(", r"NavigationLink\(",
    r"Link\(", r"\.accessibilityLabel\(", r"\.accessibilityHint\(", r"LocalizedStringKey\(",
    r"String\(localized:", r"NSLocalizedString\(", r"LocalizedStringResource\(", r"Checkbox\(",
    r"\.badge\(", r"\.searchable\(",
]
# AppKit entry points that take a plain String: a literal here is never localized.
PLAIN_APIS = [
    r"NSMenu\(title:", r"NSMenuItem\(title:", r"NSButton\((?:title|label):", r"NSAlert\(messageText:",
    r"informativeText:", r"messageText:", r"addButton\(withTitle:", r"\.title\s*=\s*", r"\.prompt\s*=\s*",
    r"\.toolTip\s*=\s*", r"\.stringValue\s*=\s*", r"NSTextField\((?:wrapping)?[lL]abelWithString:",
    r"NSToolbarItem\(label:", r"nameFieldLabel\s*=\s*", r"Text\(verbatim:\s*", r"errorDescription",
]
# Keys that are intentionally not translated (endonyms, example paths, bare numbers).
ALLOW_UNTRANSLATED = {
    "", "English", "中文", "/home/user/project", "/path/to/directory", "README.md", "other.md", "zsh",
    "UTF-8", "Latin-1",
}
# Keys that are a single interpolated value (`Text("\(count)")`): nothing to translate.
BARE_INTERPOLATION = re.compile(r"\\\([^()]*\)")


def unescape(raw):
    return raw.replace('\\"', '"').replace("\\\\", "\\").replace("\\n", "\n")


def key_variants(raw):
    """Catalog key candidates for a literal: interpolations become format specifiers."""
    parts = INTERP.split(raw)
    if len(parts) == 1:
        return [unescape(raw)]
    variants = set()
    for combo in [(a, b) for a in ("%lld", "%lf", "%@") for b in ("%lld", "%lf", "%@")]:
        specifiers = iter(combo)
        variants.add(unescape(parts[0] + "".join(next(specifiers, "%@") + part for part in parts[1:])))
    return sorted(variants)


def line_of(source, index):
    return source.count("\n", 0, index) + 1


def main():
    with open(CATALOG, encoding="utf-8") as handle:
        catalog = json.load(handle)
    keys = catalog["strings"]
    sources = {}
    for path in glob.glob(os.path.join(ROOT, "Treemux", "**", "*.swift"), recursive=True):
        if "/build/" in path:
            continue
        with open(path, encoding="utf-8") as handle:
            sources[os.path.relpath(path, ROOT)] = handle.read()

    problems = []

    # 1. Localized-API literals whose key is absent from the catalog.
    missing_keys = {}
    localized = re.compile("(?:" + "|".join(LOCALIZED_APIS) + r")\s*" + LIT)
    for path, source in sources.items():
        for match in localized.finditer(source):
            number = line_of(source, match.start())
            line = source.split("\n")[number - 1]
            if NOISE.search(line):
                continue
            raw = match.group(1)
            if raw in ALLOW_UNTRANSLATED or BARE_INTERPOLATION.fullmatch(raw):
                continue
            if raw in keys or set(key_variants(raw)) & keys.keys():
                continue
            missing_keys.setdefault(raw, []).append(f"{path}:{number}")
    for raw, locations in sorted(missing_keys.items()):
        problems.append(f"missing catalog entry for key {raw!r}  ({'; '.join(locations)})")

    # 2. Catalog entries without a zh-Hans translation.
    untranslated = [
        key for key, entry in keys.items()
        if entry.get("localizations", {}).get("zh-Hans", {}).get("stringUnit", {}).get("state") != "translated"
    ]
    if untranslated:
        problems.append(f"{len(untranslated)} catalog entries lack a zh-Hans translation: {untranslated[:5]}")

    # 3. AppKit literals that never reach a localization API.
    plain = re.compile("(?:" + "|".join(PLAIN_APIS) + r")\s*" + LIT)
    for path, source in sources.items():
        for match in plain.finditer(source):
            number = line_of(source, match.start())
            line = source.split("\n")[number - 1]
            if NOISE.search(line) or "String(localized:" in line or "LocalizedStringKey(" in line:
                continue
            if match.group(1) in ALLOW_UNTRANSLATED or re.fullmatch(r"%[\d.]*[a-z@]+", match.group(1)):
                continue
            problems.append(f"hardcoded (never localized) {match.group(1)!r}  ({path}:{number})")

    # 4. String(localized:) must pass the AppKit bundle so it follows the UI language.
    unbundle = re.compile(r"String\(localized:(?!\s*" + LIT + r",\s*bundle:\s*L10n\.bundle\s*\))")
    for path, source in sources.items():
        if path.endswith("Support/L10n.swift"):
            continue
        for match in unbundle.finditer(source):
            number = line_of(source, match.start())
            if NOISE.search(source.split("\n")[number - 1]):
                continue
            problems.append(f"String(localized:) without `bundle: L10n.bundle`  ({path}:{number})")

    if problems:
        print("\n".join(problems))
        print(f"\n{len(problems)} i18n problem(s)")
        return 1
    print(f"i18n OK: {len(keys)} catalog keys, every referenced string covered")
    return 0


if __name__ == "__main__":
    sys.exit(main())
