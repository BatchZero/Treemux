#!/usr/bin/env python3
"""Checks that UI code uses design tokens instead of ad-hoc literals.

The 2026-12 visual refresh (docs/plans/2026-12-01-visual-refresh-light-dark-design.md)
moved typography, corner radii and colors onto tokens: `DesignFonts.*` roles,
`Radius.*`, and the `BuiltInThemes.light` / `.dark` tables read through
`ThemeManager`. A literal that bypasses them is invisible to the appearance
system — the Light/Dark swap cannot reach it, contrast invariants stop holding,
and the two skins drift apart. This script lists those literals.

Phase-A rules (each reported as `file:line`):
  (a) `.font(.system(size:))`              -> use a DesignFonts role
  (b) `cornerRadius: <numeric literal>`    -> use Radius.*
  (c) `.foregroundStyle(.tertiary)`        -> 1.87–2.18:1 on theme surfaces; use
                                              theme.textSecondary / theme.textMuted
  (d) `Color(hex:` outside the theme layer -> use a ThemeManager accessor
  (e) `.padding(<number >= 3>)`            -> use Spacing.pN (1–2pt micro insets exempt)
  (f) `.bold)`                             -> use a DesignFonts weight role

`#Preview { … }` blocks are skipped for every rule (brace depth is tracked from
the `#Preview {` line), plus a small file whitelist for the places that define
or legitimately read raw tokens.

Usage: python3 scripts/check-design-tokens.py   (exit 1 when anything is flagged)
"""
import glob
import os
import re
import sys

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
VENDOR_PREFIX = os.path.join("Treemux", "Vendor") + os.sep
# `#Preview {` or `#Preview("Name") {`.
PREVIEW_START = re.compile(r"^\s*#Preview\b[^\n]*\{")
LIT = r'"((?:[^"\\]|\\.)*)"'  # same string-literal pattern as check-i18n.py
LINE_COMMENT = re.compile(r"//.*$")

# (a) Files that define the type scale by raw size.
FONT_WHITELIST = {
    "Treemux/UI/Theme/DesignFonts.swift",
}
# (d) Files that define the token tables, or legitimately read `BuiltInThemes`
# directly (the appearance preview cards paint each skin's own tokens).
# Files that convert theme token *strings* into Color/NSColor (highlighter
# palettes, CodeEdit theme, Ghostty background) or draw preview-only helpers.
HEX_WHITELIST_FILES = {
    "Treemux/Domain/BuiltInThemes.swift",
    "Treemux/UI/Settings/SettingsSheet.swift",
    "Treemux/Services/Rendering/CodeHighlightTheme.swift",
    "Treemux/Services/Terminal/Ghostty/TreemuxGhosttyRuntime.swift",
    "Treemux/UI/FileBrowser/TextEditorView.swift",
    "Treemux/UI/FileBrowser/RenderedMarkdownView.swift",
    "Treemux/UI/Components/TabAccentIndicator.swift",
}
HEX_WHITELIST_DIRS = ("Treemux/UI/Theme/",)

RULES = [
    {
        "id": "font",
        "pattern": re.compile(r"\.font\(\s*\.system\(\s*size:"),
        "message": "hardcoded .font(.system(size:)) - use a DesignFonts role",
        "allowed": lambda rel: rel in FONT_WHITELIST,
    },
    {
        "id": "cornerRadius",
        "pattern": re.compile(r"\bcornerRadius:\s*(?:[2-9]|\d{2,})(?:\.\d+)?\b"),
        "message": "hardcoded cornerRadius: <number> - use Radius.* (sub-2pt micro radii are exempt)",
        "allowed": lambda rel: False,
    },
    {
        "id": "tertiary",
        "pattern": re.compile(r"\.foregroundStyle\(\s*\.tertiary\s*\)"),
        "message": ".foregroundStyle(.tertiary) is 1.87-2.18:1 on theme surfaces - use theme.textSecondary / textMuted",
        "allowed": lambda rel: False,
    },
    {
        "id": "hex",
        "pattern": re.compile(r"\bColor\(\s*hex:"),
        "message": "Color(hex: outside the theme layer - use a ThemeManager accessor",
        "allowed": lambda rel: rel in HEX_WHITELIST_FILES or rel.startswith(HEX_WHITELIST_DIRS),
    },
    {
        "id": "padding",
        "pattern": re.compile(r"\.padding\(\s*(?:[3-9]|\d{2,})(?:\.\d+)?\s*\)"),
        "message": "hardcoded .padding(<number>) - use Spacing.pN (1-2pt micro insets are exempt)",
        "allowed": lambda rel: False,
    },
    {
        "id": "bold",
        "pattern": re.compile(r"\.font\([^()]*\.bold\s*\)|\.fontWeight\(\s*\.bold\s*\)|\.bold\s*\)"),
        "message": ".bold - weights are regular / medium / semibold only; use a DesignFonts role",
        "allowed": lambda rel: rel in FONT_WHITELIST,
    },
]


def strip_literals(line):
    """Drop string literals and `//` comments so braces inside them do not affect depth."""
    return LINE_COMMENT.sub("", re.sub(LIT, '""', line))


def preview_lines(lines):
    """Line numbers (1-based) that sit inside a `#Preview { … }` block."""
    inside = set()
    depth = 0
    in_preview = False
    for number, line in enumerate(lines, start=1):
        if not in_preview:
            if not PREVIEW_START.match(line):
                continue
            in_preview = True
        inside.add(number)
        code = strip_literals(line)
        depth += code.count("{") - code.count("}")
        if depth <= 0:
            in_preview = False
            depth = 0
    return inside


def main():
    hits = {rule["id"]: [] for rule in RULES}
    scanned = 0
    for path in sorted(glob.glob(os.path.join(ROOT, "Treemux", "**", "*.swift"), recursive=True)):
        rel = os.path.relpath(path, ROOT)
        if "/build/" in path or rel.startswith(VENDOR_PREFIX):
            continue
        scanned += 1
        with open(path, encoding="utf-8") as handle:
            lines = handle.read().split("\n")
        skip = preview_lines(lines)
        for rule in RULES:
            if rule["allowed"](rel):
                continue
            for number, line in enumerate(lines, start=1):
                if number in skip:
                    continue
                match = rule["pattern"].search(strip_literals(line))
                if match:
                    hits[rule["id"]].append((rel, number, match.group(0)))

    total = sum(len(found) for found in hits.values())
    if total:
        for rule in RULES:
            for rel, number, snippet in sorted(hits[rule["id"]]):
                print(f"{rule['id']}: {rule['message']}  [{snippet}]  ({rel}:{number})")
        breakdown = ", ".join(f"{rule['id']}={len(hits[rule['id']])}" for rule in RULES)
        print(f"\ndesign-tokens: {total} issues ({breakdown})")
        return 1
    print(f"design-tokens: 0 issues ({scanned} Swift files scanned; every font/radius/color is on a token)")
    return 0


if __name__ == "__main__":
    sys.exit(main())
