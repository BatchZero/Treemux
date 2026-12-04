//
//  Color+Hex.swift
//  Treemux
//

import SwiftUI

extension Color {
    /// Initialize a Color from a hex string (e.g. "#FF0000" or "#FF000080" with alpha).
    init(hex: String) {
        // Fast zero-allocation UTF-8 scan avoiding Foundation CharacterSet,
        // String replacements, and Objective-C NSScanner overhead.
        var rgba: UInt64 = 0
        var totalCleaned = 0
        var scanningHex = true

        for byte in hex.utf8 {
            // Skip ASCII whitespace and '#' characters (matches trimming + replacing "#").
            if byte == 0x23 || byte == 0x20 || byte == 0x09 || byte == 0x0A || byte == 0x0D {
                continue
            }
            totalCleaned += 1
            if scanningHex {
                let nibble: UInt64
                switch byte {
                case 0x30...0x39: nibble = UInt64(byte - 0x30)
                case 0x41...0x46: nibble = UInt64(byte - 0x41 + 10)
                case 0x61...0x66: nibble = UInt64(byte - 0x61 + 10)
                default:
                    scanningHex = false
                    continue
                }
                rgba = (rgba << 4) | nibble
            }
        }

        let r, g, b, a: Double
        switch totalCleaned {
        case 3:
            r = Double((rgba >> 8) & 0xF) / 15.0
            g = Double((rgba >> 4) & 0xF) / 15.0
            b = Double(rgba & 0xF) / 15.0
            a = 1.0
        case 6:
            r = Double((rgba >> 16) & 0xFF) / 255.0
            g = Double((rgba >> 8) & 0xFF) / 255.0
            b = Double(rgba & 0xFF) / 255.0
            a = 1.0
        case 8:
            r = Double((rgba >> 24) & 0xFF) / 255.0
            g = Double((rgba >> 16) & 0xFF) / 255.0
            b = Double((rgba >> 8) & 0xFF) / 255.0
            a = Double(rgba & 0xFF) / 255.0
        default:
            r = 0; g = 0; b = 0; a = 1.0
        }

        self.init(.sRGB, red: r, green: g, blue: b, opacity: a)
    }
}
