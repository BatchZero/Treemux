//
//  ImagePreviewView.swift
//  Treemux

import SwiftUI

struct ImagePreviewView: View {
    @Environment(ThemeManager.self) private var theme
    let path: String
    let image: NSImage

    /// Pixel dimensions of the backing bitmap (not the DPI-scaled `size`).
    private var pixelDimensions: (width: Int, height: Int)? {
        guard let rep = image.representations.first, rep.pixelsWide > 0 else { return nil }
        return (rep.pixelsWide, rep.pixelsHigh)
    }

    var body: some View {
        Image(nsImage: image)
            .resizable()
            .scaledToFit()
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .padding(Spacing.p16)
            .background(TransparencyCheckerboard())
            .background(theme.paneBackground)
            .overlay(alignment: .bottom) {
                // Size HUD: only the pixel dimensions are known here (the view
                // has no zoom state), so no zoom percentage is shown.
                if let pixelDimensions {
                    let dimensions = "\(pixelDimensions.width) × \(pixelDimensions.height)"
                    Text(dimensions)
                        .font(DesignFonts.dataMeta)
                        .foregroundStyle(theme.textSecondary)
                        .padding(.horizontal, Spacing.p8)
                        .padding(.vertical, Spacing.p4)
                        // Opaque surface: a `control` wash would be unreadable
                        // over arbitrary image content.
                        .background(
                            theme.raisedColor,
                            in: Capsule(style: .continuous)
                        )
                        .padding(.bottom, Spacing.p16)
                }
            }
    }
}

/// Two-tone transparency checker behind images with an alpha channel:
/// `control` squares over `raised`, 8pt cells. Uses a cached 16×16 tiled
/// bitmap instead of building thousands of vector rectangles on every resize.
private struct TransparencyCheckerboard: View {
    @Environment(ThemeManager.self) private var theme

    private static let cell: CGFloat = 8
    @MainActor private static var tileCache: [String: NSImage] = [:]

    var body: some View {
        Image(nsImage: tileImage(for: theme))
            .resizable(resizingMode: .tile)
    }

    private func tileImage(for theme: ThemeManager) -> NSImage {
        let key = theme.activeTheme.id
        if let cached = Self.tileCache[key] {
            return cached
        }
        let side = Self.cell * 2
        let raised = NSColor(theme.raisedColor)
        let control = NSColor(theme.controlColor)
        let image = NSImage(size: NSSize(width: side, height: side), flipped: true) { rect in
            raised.setFill()
            rect.fill()
            control.setFill()
            NSRect(x: 0, y: 0, width: Self.cell, height: Self.cell).fill()
            NSRect(x: Self.cell, y: Self.cell, width: Self.cell, height: Self.cell).fill()
            return true
        }
        Self.tileCache[key] = image
        return image
    }
}
