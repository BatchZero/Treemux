//
//  SidebarIcon.swift
//  Treemux
//

import AppKit
import SwiftUI

// MARK: - SidebarIconFillStyle

enum SidebarIconFillStyle: String, Codable, Hashable, CaseIterable, Identifiable {
    case solid
    case gradient

    var id: String { rawValue }

    var title: String {
        switch self {
        case .solid:
            return "Solid"
        case .gradient:
            return "Gradient"
        }
    }
}

// MARK: - SidebarIconPalette

enum SidebarIconPalette: String, Codable, Hashable, CaseIterable, Identifiable {
    case blue
    case cyan
    case aqua
    case ice
    case sky
    case teal
    case turquoise
    case mint
    case green
    case forest
    case lime
    case olive
    case gold
    case sand
    case bronze
    case amber
    case orange
    case copper
    case rust
    case coral
    case peach
    case brick
    case crimson
    case ruby
    case berry
    case rose
    case magenta
    case orchid
    case indigo
    case navy
    case steel
    case violet
    case iris
    case lavender
    case plum
    case slate
    case smoke
    case charcoal
    case graphite
    case mocha

    var id: String { rawValue }

    var title: String { rawValue.capitalized }
}

// MARK: - SidebarIconPaletteDescriptor

struct SidebarIconPaletteDescriptor {
    let foreground: Color
    let solidBackground: Color
    let gradientStart: Color
    let gradientEnd: Color
    let border: Color

    /// Derives a refined light-mode tile from the dark-mode color identity:
    /// soft pastel surface tint + high-contrast deep glyph + delicate edge tint.
    func lightAdapted() -> SidebarIconPaletteDescriptor {
        let base = NSColor(gradientEnd).usingColorSpace(.sRGB) ?? NSColor(border).usingColorSpace(.sRGB) ?? .systemBlue
        var h: CGFloat = 0, s: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        base.getHue(&h, saturation: &s, brightness: &b, alpha: &a)

        let neutral = s < 0.14
        let fg = Color(NSColor(
            hue: h,
            saturation: neutral ? s * 0.6 : min(max(s * 0.92, 0.55), 0.85),
            brightness: neutral ? 0.24 : 0.42,
            alpha: 1.0
        ))
        let solidBg = Color(NSColor(
            hue: h,
            saturation: neutral ? s * 0.35 : min(max(s * 0.22, 0.10), 0.22),
            brightness: neutral ? 0.90 : 0.94,
            alpha: 1.0
        ))
        let gradStart = Color(NSColor(
            hue: h,
            saturation: neutral ? s * 0.28 : min(max(s * 0.16, 0.08), 0.18),
            brightness: neutral ? 0.94 : 0.97,
            alpha: 1.0
        ))
        let gradEnd = Color(NSColor(
            hue: h,
            saturation: neutral ? s * 0.42 : min(max(s * 0.30, 0.14), 0.28),
            brightness: neutral ? 0.86 : 0.90,
            alpha: 1.0
        ))
        let stroke = Color(NSColor(
            hue: h,
            saturation: neutral ? s * 0.40 : min(max(s * 0.38, 0.18), 0.36),
            brightness: neutral ? 0.78 : 0.82,
            alpha: 1.0
        ))
        return SidebarIconPaletteDescriptor(
            foreground: fg,
            solidBackground: solidBg,
            gradientStart: gradStart,
            gradientEnd: gradEnd,
            border: stroke
        )
    }
}

// MARK: - SidebarIconPalette + descriptor

extension SidebarIconPalette {
    private typealias RGB = (Double, Double, Double)

    private static func makeDescriptor(
        _ fg: RGB, _ solid: RGB, _ start: RGB, _ end: RGB, _ border: RGB
    ) -> SidebarIconPaletteDescriptor {
        SidebarIconPaletteDescriptor(
            foreground: Color(red: fg.0, green: fg.1, blue: fg.2),
            solidBackground: Color(red: solid.0, green: solid.1, blue: solid.2),
            gradientStart: Color(red: start.0, green: start.1, blue: start.2),
            gradientEnd: Color(red: end.0, green: end.1, blue: end.2),
            border: Color(red: border.0, green: border.1, blue: border.2)
        )
    }

    /// Cached dark-mode descriptors across all 40 fixed palettes.
    private static let darkDescriptorTable: [SidebarIconPalette: SidebarIconPaletteDescriptor] = [
        .blue:      makeDescriptor((0.55, 0.76, 1.00), (0.09, 0.18, 0.31), (0.14, 0.30, 0.58), (0.11, 0.55, 0.80), (0.30, 0.48, 0.72)),
        .cyan:      makeDescriptor((0.78, 0.98, 1.00), (0.06, 0.21, 0.28), (0.06, 0.37, 0.50), (0.10, 0.67, 0.78), (0.24, 0.58, 0.67)),
        .aqua:      makeDescriptor((0.84, 1.00, 0.98), (0.05, 0.22, 0.24), (0.05, 0.40, 0.41), (0.12, 0.73, 0.67), (0.24, 0.63, 0.58)),
        .ice:       makeDescriptor((0.91, 0.98, 1.00), (0.12, 0.18, 0.24), (0.19, 0.30, 0.42), (0.37, 0.57, 0.72), (0.41, 0.57, 0.69)),
        .sky:       makeDescriptor((0.86, 0.95, 1.00), (0.10, 0.19, 0.29), (0.16, 0.31, 0.56), (0.28, 0.56, 0.87), (0.35, 0.52, 0.75)),
        .teal:      makeDescriptor((0.73, 0.96, 0.95), (0.07, 0.24, 0.24), (0.07, 0.39, 0.42), (0.11, 0.63, 0.61), (0.26, 0.58, 0.55)),
        .turquoise: makeDescriptor((0.77, 0.98, 0.96), (0.06, 0.22, 0.20), (0.08, 0.40, 0.35), (0.13, 0.71, 0.58), (0.24, 0.62, 0.52)),
        .mint:      makeDescriptor((0.83, 0.99, 0.91), (0.08, 0.25, 0.18), (0.11, 0.42, 0.28), (0.17, 0.66, 0.44), (0.30, 0.58, 0.41)),
        .green:     makeDescriptor((0.89, 0.98, 0.84), (0.16, 0.24, 0.09), (0.24, 0.42, 0.10), (0.43, 0.66, 0.18), (0.46, 0.62, 0.24)),
        .forest:    makeDescriptor((0.88, 0.98, 0.85), (0.10, 0.20, 0.09), (0.15, 0.33, 0.10), (0.24, 0.52, 0.17), (0.31, 0.48, 0.22)),
        .lime:      makeDescriptor((0.94, 1.00, 0.80), (0.20, 0.24, 0.08), (0.32, 0.43, 0.10), (0.56, 0.73, 0.17), (0.52, 0.64, 0.22)),
        .olive:     makeDescriptor((0.92, 0.96, 0.78), (0.22, 0.23, 0.10), (0.34, 0.37, 0.12), (0.50, 0.57, 0.20), (0.49, 0.54, 0.23)),
        .gold:      makeDescriptor((1.00, 0.95, 0.76), (0.31, 0.24, 0.09), (0.55, 0.37, 0.07), (0.85, 0.63, 0.15), (0.68, 0.50, 0.20)),
        .sand:      makeDescriptor((1.00, 0.95, 0.86), (0.27, 0.22, 0.14), (0.45, 0.33, 0.18), (0.69, 0.54, 0.31), (0.60, 0.49, 0.31)),
        .bronze:    makeDescriptor((1.00, 0.91, 0.79), (0.28, 0.17, 0.10), (0.47, 0.24, 0.12), (0.72, 0.41, 0.21), (0.61, 0.36, 0.20)),
        .amber:     makeDescriptor((1.00, 0.93, 0.76), (0.34, 0.20, 0.06), (0.62, 0.34, 0.05), (0.91, 0.56, 0.10), (0.76, 0.46, 0.16)),
        .orange:    makeDescriptor((1.00, 0.90, 0.78), (0.34, 0.17, 0.08), (0.62, 0.25, 0.07), (0.87, 0.46, 0.12), (0.72, 0.38, 0.17)),
        .copper:    makeDescriptor((1.00, 0.88, 0.79), (0.33, 0.15, 0.09), (0.59, 0.23, 0.11), (0.80, 0.37, 0.19), (0.69, 0.31, 0.18)),
        .rust:      makeDescriptor((0.99, 0.87, 0.81), (0.29, 0.12, 0.09), (0.47, 0.18, 0.12), (0.65, 0.25, 0.17), (0.56, 0.23, 0.17)),
        .coral:     makeDescriptor((1.00, 0.86, 0.83), (0.33, 0.12, 0.12), (0.60, 0.18, 0.19), (0.84, 0.33, 0.29), (0.69, 0.29, 0.28)),
        .peach:     makeDescriptor((1.00, 0.91, 0.84), (0.31, 0.15, 0.12), (0.55, 0.22, 0.17), (0.86, 0.45, 0.31), (0.71, 0.37, 0.28)),
        .brick:     makeDescriptor((0.99, 0.87, 0.80), (0.30, 0.11, 0.08), (0.50, 0.16, 0.10), (0.73, 0.26, 0.16), (0.61, 0.24, 0.17)),
        .crimson:   makeDescriptor((1.00, 0.85, 0.88), (0.29, 0.08, 0.12), (0.48, 0.10, 0.18), (0.74, 0.16, 0.31), (0.62, 0.18, 0.29)),
        .ruby:      makeDescriptor((1.00, 0.84, 0.87), (0.30, 0.07, 0.10), (0.53, 0.10, 0.16), (0.80, 0.17, 0.25), (0.67, 0.19, 0.25)),
        .berry:     makeDescriptor((0.99, 0.86, 0.93), (0.28, 0.09, 0.20), (0.46, 0.12, 0.31), (0.67, 0.19, 0.47), (0.57, 0.21, 0.42)),
        .rose:      makeDescriptor((1.00, 0.86, 0.92), (0.29, 0.11, 0.18), (0.50, 0.16, 0.30), (0.77, 0.26, 0.45), (0.62, 0.26, 0.40)),
        .magenta:   makeDescriptor((0.97, 0.86, 1.00), (0.22, 0.10, 0.27), (0.40, 0.15, 0.53), (0.63, 0.20, 0.75), (0.52, 0.25, 0.68)),
        .orchid:    makeDescriptor((0.98, 0.88, 1.00), (0.23, 0.11, 0.31), (0.39, 0.17, 0.52), (0.62, 0.27, 0.77), (0.54, 0.29, 0.67)),
        .indigo:    makeDescriptor((0.88, 0.89, 1.00), (0.14, 0.12, 0.31), (0.23, 0.18, 0.57), (0.38, 0.29, 0.81), (0.40, 0.31, 0.73)),
        .navy:      makeDescriptor((0.85, 0.89, 1.00), (0.08, 0.11, 0.24), (0.12, 0.17, 0.45), (0.20, 0.28, 0.68), (0.24, 0.31, 0.58)),
        .steel:     makeDescriptor((0.88, 0.93, 0.98), (0.12, 0.16, 0.21), (0.18, 0.24, 0.33), (0.30, 0.39, 0.51), (0.36, 0.44, 0.57)),
        .violet:    makeDescriptor((0.95, 0.89, 1.00), (0.21, 0.11, 0.33), (0.36, 0.17, 0.59), (0.56, 0.25, 0.84), (0.50, 0.26, 0.72)),
        .iris:      makeDescriptor((0.92, 0.90, 1.00), (0.19, 0.13, 0.34), (0.30, 0.20, 0.59), (0.47, 0.31, 0.86), (0.46, 0.33, 0.73)),
        .lavender:  makeDescriptor((0.97, 0.92, 1.00), (0.25, 0.18, 0.35), (0.41, 0.28, 0.58), (0.63, 0.48, 0.82), (0.57, 0.45, 0.72)),
        .plum:      makeDescriptor((0.97, 0.88, 0.98), (0.25, 0.10, 0.25), (0.41, 0.14, 0.44), (0.61, 0.22, 0.60), (0.54, 0.24, 0.53)),
        .slate:     makeDescriptor((0.88, 0.91, 0.96), (0.14, 0.17, 0.23), (0.22, 0.26, 0.36), (0.31, 0.37, 0.47), (0.36, 0.42, 0.54)),
        .smoke:     makeDescriptor((0.92, 0.94, 0.97), (0.18, 0.19, 0.22), (0.27, 0.29, 0.33), (0.41, 0.43, 0.49), (0.45, 0.47, 0.53)),
        .charcoal:  makeDescriptor((0.93, 0.93, 0.95), (0.08, 0.09, 0.11), (0.12, 0.14, 0.17), (0.20, 0.22, 0.26), (0.27, 0.29, 0.34)),
        .graphite:  makeDescriptor((0.92, 0.93, 0.95), (0.10, 0.11, 0.14), (0.16, 0.18, 0.22), (0.28, 0.30, 0.35), (0.34, 0.36, 0.41)),
        .mocha:     makeDescriptor((0.96, 0.91, 0.87), (0.19, 0.13, 0.11), (0.31, 0.20, 0.16), (0.46, 0.31, 0.24), (0.47, 0.33, 0.28)),
    ]

    /// Cached light-adapted descriptors across the fixed palette cases so light-mode
    /// icon renders avoid per-frame CoreGraphics color-space conversions and NSColor allocations.
    private static let lightDescriptorTable: [SidebarIconPalette: SidebarIconPaletteDescriptor] = {
        var table: [SidebarIconPalette: SidebarIconPaletteDescriptor] = [:]
        table.reserveCapacity(allCases.count)
        for palette in allCases {
            table[palette] = palette.descriptor.lightAdapted()
        }
        return table
    }()

    /// Returns an appearance-adapted palette descriptor. Dark mode uses deep
    /// tinted tiles with bright glyphs; light mode derives airy pastel-tinted
    /// tiles with crisp deeper glyphs so icons harmonize with light sidebars.
    func descriptor(for appearance: ThemeAppearance) -> SidebarIconPaletteDescriptor {
        guard appearance == .light else { return descriptor }
        return Self.lightDescriptorTable[self] ?? descriptor.lightAdapted()
    }

    var descriptor: SidebarIconPaletteDescriptor {
        Self.darkDescriptorTable[self]!
    }
}

// MARK: - SidebarItemIcon

struct SidebarItemIcon: Codable, Hashable {
    var symbolName: String
    var palette: SidebarIconPalette
    var fillStyle: SidebarIconFillStyle

    init(
        symbolName: String,
        palette: SidebarIconPalette,
        fillStyle: SidebarIconFillStyle = .gradient
    ) {
        self.symbolName = symbolName.nilIfEmpty ?? "square.grid.2x2.fill"
        self.palette = palette
        self.fillStyle = fillStyle
    }
}

// MARK: - SidebarItemIcon + Defaults

extension SidebarItemIcon {
    static let localTerminalDefault = SidebarItemIcon(
        symbolName: "terminal.fill",
        palette: .teal,
        fillStyle: .solid
    )
}
