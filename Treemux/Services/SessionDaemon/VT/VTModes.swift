//
//  VTModes.swift
//  Treemux
//
//  Terminal mode flags, cursor shapes, mouse tracking/encoding, Kitty keyboard
//  protocol stacks, saved cursor state, and dynamic palette overrides tracked
//  by the headless server VT emulator.
//

import Foundation

/// DECSCUSR cursor shape (`CSI Ps SP q`).
enum VTCursorShape: UInt8, Equatable, Hashable, Sendable {
    case `default` = 0
    case blinkingBlock = 1
    case steadyBlock = 2
    case blinkingUnderline = 3
    case steadyUnderline = 4
    case blinkingBar = 5
    case steadyBar = 6
}

/// Active mouse reporting mode.
enum VTMouseTrackingMode: UInt8, Equatable, Hashable, Sendable {
    case none = 0
    case x10 = 1         // ?9
    case normal = 2      // ?1000
    case buttonEvent = 3 // ?1002
    case anyEvent = 4    // ?1003
}

/// Mouse coordinate encoding format.
enum VTMouseEncoding: UInt8, Equatable, Hashable, Sendable {
    case x10 = 0
    case utf8 = 1      // ?1005
    case sgr = 2       // ?1006
    case urxvt = 3     // ?1015
    case sgrPixels = 4 // ?1016
}

/// Complete terminal mode state tracked across primary and alternate screens.
struct VTModes: Equatable, Sendable {
    // Standard ANSI modes (CSI Pm h / l)
    var insertMode: Bool = false       // 4 (IRM)
    var linefeedNewline: Bool = false  // 20 (LNM)

    // DEC private modes (CSI ? Pm h / l)
    var applicationCursorKeys: Bool = false // ?1 (DECCKM)
    var originMode: Bool = false            // ?6 (DECOM)
    var autoWrap: Bool = true               // ?7 (DECAWM)
    var cursorVisible: Bool = true          // ?25 (DECTCEM)
    var reverseVideo: Bool = false          // ?5 (DECSCNM)
    var altScroll: Bool = true              // ?1007
    var inAlternateScreen: Bool = false     // ?47 / ?1047 / ?1049
    var focusReporting: Bool = false        // ?1004
    var bracketedPaste: Bool = false        // ?2004
    var synchronizedOutput: Bool = false    // ?2026
    var graphemeClustering: Bool = false    // ?2027
    var colorSchemeReporting: Bool = false  // ?2031
    var inBandResize: Bool = false          // ?2048

    // Mouse
    var mouseTracking: VTMouseTrackingMode = .none
    var mouseEncoding: VTMouseEncoding = .x10

    // Keypad & cursor shape
    var applicationKeypad: Bool = false // ESC = / ESC >
    var cursorShape: VTCursorShape = .default

    // Kitty keyboard protocol stacks (separate per screen buffer, max depth 16)
    var primaryKittyKeyboardStack: [UInt32] = []
    var alternateKittyKeyboardStack: [UInt32] = []

    var activeKittyKeyboardStack: [UInt32] {
        get { inAlternateScreen ? alternateKittyKeyboardStack : primaryKittyKeyboardStack }
        set {
            if inAlternateScreen {
                alternateKittyKeyboardStack = newValue
            } else {
                primaryKittyKeyboardStack = newValue
            }
        }
    }

    var currentKittyKeyboardFlags: UInt32 {
        activeKittyKeyboardStack.last ?? 0
    }

    /// Queries a DEC private mode for `DECRQM` (`CSI ? Pm $ p`).
    /// Returns 1 (set), 2 (reset), or 0 (not recognized).
    func decPrivateModeStatus(_ mode: Int) -> Int {
        switch mode {
        case 1: return applicationCursorKeys ? 1 : 2
        case 5: return reverseVideo ? 1 : 2
        case 6: return originMode ? 1 : 2
        case 7: return autoWrap ? 1 : 2
        case 9: return mouseTracking == .x10 ? 1 : 2
        case 25: return cursorVisible ? 1 : 2
        case 47, 1047, 1049: return inAlternateScreen ? 1 : 2
        case 1000: return mouseTracking == .normal ? 1 : 2
        case 1002: return mouseTracking == .buttonEvent ? 1 : 2
        case 1003: return mouseTracking == .anyEvent ? 1 : 2
        case 1004: return focusReporting ? 1 : 2
        case 1005: return mouseEncoding == .utf8 ? 1 : 2
        case 1006: return mouseEncoding == .sgr ? 1 : 2
        case 1007: return altScroll ? 1 : 2
        case 1015: return mouseEncoding == .urxvt ? 1 : 2
        case 1016: return mouseEncoding == .sgrPixels ? 1 : 2
        case 2004: return bracketedPaste ? 1 : 2
        case 2026: return synchronizedOutput ? 1 : 2
        case 2027: return graphemeClustering ? 1 : 2
        case 2031: return colorSchemeReporting ? 1 : 2
        case 2048: return inBandResize ? 1 : 2
        default: return 0
        }
    }

    /// Queries an ANSI mode for `DECRQM` (`CSI Pm $ p`).
    func ansiModeStatus(_ mode: Int) -> Int {
        switch mode {
        case 4: return insertMode ? 1 : 2
        case 20: return linefeedNewline ? 1 : 2
        default: return 0
        }
    }

    /// Emits escape sequences that restore all non-default terminal modes on
    /// a freshly reset client surface.
    func serializeRestoreSequences() -> String {
        var out = ""
        if insertMode { out += "\u{1B}[4h" }
        if linefeedNewline { out += "\u{1B}[20h" }
        if applicationCursorKeys { out += "\u{1B}[?1h" }
        if reverseVideo { out += "\u{1B}[?5h" }
        if originMode { out += "\u{1B}[?6h" }
        if !autoWrap { out += "\u{1B}[?7l" }
        if !altScroll { out += "\u{1B}[?1007l" }

        switch mouseTracking {
        case .none: break
        case .x10: out += "\u{1B}[?9h"
        case .normal: out += "\u{1B}[?1000h"
        case .buttonEvent: out += "\u{1B}[?1002h"
        case .anyEvent: out += "\u{1B}[?1003h"
        }

        switch mouseEncoding {
        case .x10: break
        case .utf8: out += "\u{1B}[?1005h"
        case .sgr: out += "\u{1B}[?1006h"
        case .urxvt: out += "\u{1B}[?1015h"
        case .sgrPixels: out += "\u{1B}[?1016h"
        }

        if focusReporting { out += "\u{1B}[?1004h" }
        if bracketedPaste { out += "\u{1B}[?2004h" }
        if graphemeClustering { out += "\u{1B}[?2027h" }
        if colorSchemeReporting { out += "\u{1B}[?2031h" }
        if inBandResize { out += "\u{1B}[?2048h" }
        if applicationKeypad { out += "\u{1B}=" }

        if cursorShape != .default {
            out += "\u{1B}[\(cursorShape.rawValue) q"
        }

        let kittyStack = activeKittyKeyboardStack
        for flags in kittyStack {
            out += "\u{1B}[>\(flags)u"
        }

        if !cursorVisible {
            out += "\u{1B}[?25l"
        }
        return out
    }
}

/// Cursor snapshot saved by `DECSC` (`ESC 7`) / `CSI s`.
struct VTSavedCursor: Equatable, Sendable {
    var row: Int = 0
    var col: Int = 0
    var style: VTCellStyle = .default
    var originMode: Bool = false
    var autoWrap: Bool = true
    var pendingWrap: Bool = false
}

/// Dynamic palette overrides set via OSC 4 / 10 / 11 / 12.
struct VTPaletteOverrides: Equatable, Sendable {
    var foreground: (UInt8, UInt8, UInt8)?
    var background: (UInt8, UInt8, UInt8)?
    var cursor: (UInt8, UInt8, UInt8)?
    var indexed: [UInt8: (UInt8, UInt8, UInt8)] = [:]

    /// Default dark terminal colors returned when queried offline and no override exists.
    static let defaultForeground: (UInt8, UInt8, UInt8) = (0xE6, 0xEA, 0xF0)
    static let defaultBackground: (UInt8, UInt8, UInt8) = (0x14, 0x17, 0x1D)
    static let defaultCursor: (UInt8, UInt8, UInt8) = (0xE6, 0xEA, 0xF0)

    static func == (lhs: VTPaletteOverrides, rhs: VTPaletteOverrides) -> Bool {
        tuplesEqual(lhs.foreground, rhs.foreground)
            && tuplesEqual(lhs.background, rhs.background)
            && tuplesEqual(lhs.cursor, rhs.cursor)
            && lhs.indexed.count == rhs.indexed.count
            && lhs.indexed.allSatisfy { key, value in
                guard let other = rhs.indexed[key] else { return false }
                return value == other
            }
    }

    private static func tuplesEqual(
        _ a: (UInt8, UInt8, UInt8)?,
        _ b: (UInt8, UInt8, UInt8)?
    ) -> Bool {
        switch (a, b) {
        case (nil, nil): return true
        case let (x?, y?): return x == y
        default: return false
        }
    }

    /// Formats a 16-bit-per-channel xterm RGB response (`rgb:rrrr/gggg/bbbb`).
    static func formatXtermRGB(_ rgb: (UInt8, UInt8, UInt8)) -> String {
        func expand(_ c: UInt8) -> String {
            let hex = String(format: "%02x", c)
            return hex + hex
        }
        return "rgb:\(expand(rgb.0))/\(expand(rgb.1))/\(expand(rgb.2))"
    }

    /// Parses xterm color specs (`rgb:rr/gg/bb`, `rgb:rrrr/gggg/bbbb`, `#rrggbb`).
    static func parseXtermColor(_ spec: String) -> (UInt8, UInt8, UInt8)? {
        let trimmed = spec.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.hasPrefix("rgb:") {
            let parts = trimmed.dropFirst(4).split(separator: "/")
            guard parts.count == 3,
                  let r = parseHexChannel(parts[0]),
                  let g = parseHexChannel(parts[1]),
                  let b = parseHexChannel(parts[2]) else {
                return nil
            }
            return (r, g, b)
        }
        if trimmed.hasPrefix("#") {
            let hex = trimmed.dropFirst()
            if hex.count == 6, let val = UInt32(hex, radix: 16) {
                return (
                    UInt8((val >> 16) & 0xFF),
                    UInt8((val >> 8) & 0xFF),
                    UInt8(val & 0xFF)
                )
            }
        }
        return nil
    }

    private static func parseHexChannel(_ part: Substring) -> UInt8? {
        guard !part.isEmpty, part.count <= 4, let value = UInt32(part, radix: 16) else { return nil }
        switch part.count {
        case 1: return UInt8(value * 0x11)
        case 2: return UInt8(value)
        case 3: return UInt8(value >> 4)
        case 4: return UInt8(value >> 8)
        default: return nil
        }
    }

    func serializeRestoreSequences() -> String {
        var out = ""
        if let fg = foreground {
            out += "\u{1B}]10;\(Self.formatXtermRGB(fg))\u{1B}\\"
        }
        if let bg = background {
            out += "\u{1B}]11;\(Self.formatXtermRGB(bg))\u{1B}\\"
        }
        if let cur = cursor {
            out += "\u{1B}]12;\(Self.formatXtermRGB(cur))\u{1B}\\"
        }
        for key in indexed.keys.sorted() {
            if let rgb = indexed[key] {
                out += "\u{1B}]4;\(key);\(Self.formatXtermRGB(rgb))\u{1B}\\"
            }
        }
        return out
    }
}
