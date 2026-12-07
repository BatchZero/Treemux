//
//  VTColor.swift
//  Treemux
//
//  Cell representation, SGR styling, 256-color/truecolor values, and
//  display-width classification for the headless server VT emulator.
//  Pure Foundation: shared by Treemux, treemux-helper (macOS + Linux musl),
//  and TreemuxTests.
//

import Foundation

/// Terminal color value for foreground, background, underline, or palette entries.
enum VTColor: Equatable, Hashable, Sendable {
    case `default`
    case indexed(UInt8)
    case rgb(UInt8, UInt8, UInt8)

    /// Standard xterm-256 RGB palette lookup for indexed colors (0...255).
    static func standardRGB(for index: UInt8) -> (UInt8, UInt8, UInt8) {
        if index < 16 {
            return ansi16Palette[Int(index)]
        }
        if index < 232 {
            let offset = Int(index) - 16
            let rIdx = offset / 36
            let gIdx = (offset % 36) / 6
            let bIdx = offset % 6
            let levels: [UInt8] = [0x00, 0x5F, 0x87, 0xAF, 0xD7, 0xFF]
            return (levels[rIdx], levels[gIdx], levels[bIdx])
        }
        let gray = UInt8(8 + (Int(index) - 232) * 10)
        return (gray, gray, gray)
    }

    private static let ansi16Palette: [(UInt8, UInt8, UInt8)] = [
        (0x1E, 0x1E, 0x24), // 0 black
        (0xE0, 0x52, 0x52), // 1 red
        (0x4E, 0xB8, 0x72), // 2 green
        (0xE5, 0xB5, 0x4E), // 3 yellow
        (0x4C, 0x8B, 0xF5), // 4 blue
        (0xB4, 0x6E, 0xE6), // 5 magenta
        (0x42, 0xB5, 0xC4), // 6 cyan
        (0xD8, 0xDC, 0xE2), // 7 white
        (0x6C, 0x73, 0x80), // 8 bright black
        (0xF0, 0x71, 0x78), // 9 bright red
        (0x73, 0xD1, 0x8F), // 10 bright green
        (0xF2, 0xCC, 0x70), // 11 bright yellow
        (0x77, 0xA8, 0xFF), // 12 bright blue
        (0xCC, 0x8F, 0xF5), // 13 bright magenta
        (0x6B, 0xD1, 0xDE), // 14 bright cyan
        (0xF5, 0xF7, 0xFA), // 15 bright white
    ]
}

/// Extended SGR underline styles (CSI 4:x m).
enum VTUnderlineStyle: UInt8, Equatable, Hashable, Sendable {
    case none = 0
    case single = 1
    case double = 2
    case curly = 3
    case dotted = 4
    case dashed = 5
}

/// Text attribute flags stored compactly per cell.
struct VTCellFlags: OptionSet, Equatable, Hashable, Sendable {
    let rawValue: UInt16

    static let sgrBold       = VTCellFlags(rawValue: 1 << 0)
    static let dim           = VTCellFlags(rawValue: 1 << 1)
    static let italic        = VTCellFlags(rawValue: 1 << 2)
    static let blink         = VTCellFlags(rawValue: 1 << 3)
    static let inverse       = VTCellFlags(rawValue: 1 << 4)
    static let hidden        = VTCellFlags(rawValue: 1 << 5)
    static let strikethrough = VTCellFlags(rawValue: 1 << 6)
    static let overline      = VTCellFlags(rawValue: 1 << 7)
}

/// Full SGR visual style of a terminal cell.
struct VTCellStyle: Equatable, Hashable, Sendable {
    var foreground: VTColor = .default
    var background: VTColor = .default
    var underlineColor: VTColor = .default
    var underlineStyle: VTUnderlineStyle = .none
    var flags: VTCellFlags = []

    static let `default` = VTCellStyle()

    var isDefault: Bool {
        foreground == .default
            && background == .default
            && underlineColor == .default
            && underlineStyle == .none
            && flags.isEmpty
    }

    /// Emits a minimal SGR escape sequence transitioning from `previous` to `self`.
    func sgrTransition(from previous: VTCellStyle) -> String {
        if self == previous { return "" }
        if isDefault { return "\u{1B}[0m" }

        // If any active flag or style was removed, a full reset + re-apply is
        // shorter and avoids terminal-specific edge cases (e.g. dim vs bold).
        let removedFlags = !previous.flags.subtracting(flags).isEmpty
        let removedUnderline = previous.underlineStyle != .none && underlineStyle == .none
        let removedUnderlineColor = previous.underlineColor != .default && underlineColor == .default

        var params: [String] = []
        let base: VTCellStyle
        if removedFlags || removedUnderline || removedUnderlineColor {
            params.append("0")
            base = .default
        } else {
            base = previous
        }

        if flags.contains(.sgrBold) && !base.flags.contains(.sgrBold) { params.append("1") }
        if flags.contains(.dim) && !base.flags.contains(.dim) { params.append("2") }
        if flags.contains(.italic) && !base.flags.contains(.italic) { params.append("3") }
        if underlineStyle != base.underlineStyle {
            switch underlineStyle {
            case .none: params.append("24")
            case .single: params.append("4")
            case .double: params.append("4:2")
            case .curly: params.append("4:3")
            case .dotted: params.append("4:4")
            case .dashed: params.append("4:5")
            }
        }
        if flags.contains(.blink) && !base.flags.contains(.blink) { params.append("5") }
        if flags.contains(.inverse) && !base.flags.contains(.inverse) { params.append("7") }
        if flags.contains(.hidden) && !base.flags.contains(.hidden) { params.append("8") }
        if flags.contains(.strikethrough) && !base.flags.contains(.strikethrough) { params.append("9") }
        if flags.contains(.overline) && !base.flags.contains(.overline) { params.append("53") }

        if foreground != base.foreground {
            Self.appendColorParams(foreground, isBackground: false, isUnderline: false, into: &params)
        }
        if background != base.background {
            Self.appendColorParams(background, isBackground: true, isUnderline: false, into: &params)
        }
        if underlineColor != base.underlineColor {
            Self.appendColorParams(underlineColor, isBackground: false, isUnderline: true, into: &params)
        }

        guard !params.isEmpty else { return "" }
        return "\u{1B}[\(params.joined(separator: ";"))m"
    }

    private static func appendColorParams(
        _ color: VTColor,
        isBackground: Bool,
        isUnderline: Bool,
        into params: inout [String]
    ) {
        if isUnderline {
            switch color {
            case .default:
                params.append("59")
            case .indexed(let idx):
                params.append("58;5;\(idx)")
            case .rgb(let r, let g, let b):
                params.append("58;2;\(r);\(g);\(b)")
            }
            return
        }
        switch color {
        case .default:
            params.append(isBackground ? "49" : "39")
        case .indexed(let idx):
            if idx < 8 {
                params.append("\(Int(idx) + (isBackground ? 40 : 30))")
            } else if idx < 16 {
                params.append("\(Int(idx - 8) + (isBackground ? 100 : 90))")
            } else {
                params.append("\(isBackground ? 48 : 38);5;\(idx)")
            }
        case .rgb(let r, let g, let b):
            params.append("\(isBackground ? 48 : 38);2;\(r);\(g);\(b)")
        }
    }
}

/// One cell in the terminal grid.
///
/// Wide characters occupy two adjacent columns: the leading cell has `width == 2`
/// and the trailing continuation cell has `width == 0` with `text == ""`.
struct VTCell: Equatable, Sendable {
    var text: String
    var width: UInt8
    var style: VTCellStyle
    /// 0 means no hyperlink; non-zero indexes into `VTEmulator.hyperlinks`.
    var hyperlinkID: UInt32

    static let empty = VTCell(text: " ", width: 1, style: .default, hyperlinkID: 0)

    static func blank(style: VTCellStyle = .default) -> VTCell {
        VTCell(text: " ", width: 1, style: style, hyperlinkID: 0)
    }

    static func wideContinuation(style: VTCellStyle, hyperlinkID: UInt32 = 0) -> VTCell {
        VTCell(text: "", width: 0, style: style, hyperlinkID: hyperlinkID)
    }

    var isBlankDefault: Bool {
        text == " " && width == 1 && style.isDefault && hyperlinkID == 0
    }
}

/// Fast Unicode display-width classifier for terminal columns (wcwidth-compatible).
enum VTCharWidth {
    /// Returns 0 for combining/format marks, 2 for East Asian Wide/Fullwidth
    /// and standard Emoji presentation scalars, and 1 otherwise.
    static func width(of scalar: UnicodeScalar) -> UInt8 {
        let v = scalar.value
        if v < 0x20 || (v >= 0x7F && v < 0xA0) { return 0 }
        if v < 0x7F { return 1 }

        // Soft hyphen & zero-width joiners / variation selectors / format chars
        if v == 0x00AD || v == 0x200B || v == 0x200C || v == 0x200D
            || v == 0x2060 || v == 0xFEFF
            || (v >= 0xFE00 && v <= 0xFE0F)
            || (v >= 0xE0100 && v <= 0xE01EF) {
            return 0
        }

        // Combining Diacritical Marks & common zero-width combining ranges
        if (v >= 0x0300 && v <= 0x036F)
            || (v >= 0x1AB0 && v <= 0x1AFF)
            || (v >= 0x1DC0 && v <= 0x1DFF)
            || (v >= 0x20D0 && v <= 0x20FF)
            || (v >= 0xFE20 && v <= 0xFE2F) {
            return 0
        }

        // General category check for non-spacing / enclosing marks
        let cat = scalar.properties.generalCategory
        if cat == .nonspacingMark || cat == .enclosingMark || cat == .format {
            return 0
        }

        // East Asian Wide / Fullwidth & Emoji presentation ranges
        if (v >= 0x1100 && v <= 0x115F) // Hangul Jamo init
            || v == 0x2329 || v == 0x232A
            || (v >= 0x2E80 && v <= 0x303E) // CJK Radicals, Kangxi, Symbols
            || (v >= 0x3040 && v <= 0xA4CF) // Hiragana, Katakana, Bopomofo, CJK Unified
            || (v >= 0xA960 && v <= 0xA97C)
            || (v >= 0xAC00 && v <= 0xD7A3) // Hangul Syllables
            || (v >= 0xF900 && v <= 0xFAFF) // CJK Compatibility Ideographs
            || (v >= 0xFE10 && v <= 0xFE19)
            || (v >= 0xFE30 && v <= 0xFE6F)
            || (v >= 0xFF00 && v <= 0xFF60) // Fullwidth Forms
            || (v >= 0xFFE0 && v <= 0xFFE6)
            || (v >= 0x1F300 && v <= 0x1FAFF) // Emoji & Pictographs
            || (v >= 0x20000 && v <= 0x3FFFD) // CJK Extensions B–I
        {
            return 2
        }

        if scalar.properties.isEmojiPresentation {
            return 2
        }

        return 1
    }
}
