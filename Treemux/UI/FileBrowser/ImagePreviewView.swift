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
/// `control` squares over `raised`, 8pt cells. (`Image.checkered` does not
/// exist in the macOS 15 SwiftUI API, so the pattern is drawn explicitly.)
private struct TransparencyCheckerboard: View {
    @Environment(ThemeManager.self) private var theme
    private let cell: CGFloat = 8

    var body: some View {
        Canvas { context, size in
            context.fill(Path(CGRect(origin: .zero, size: size)), with: .color(theme.raisedColor))
            var path = Path()
            var row = 0
            var y: CGFloat = 0
            while y < size.height {
                var x = row.isMultiple(of: 2) ? 0 : cell
                while x < size.width {
                    path.addRect(CGRect(x: x, y: y, width: cell, height: cell))
                    x += cell * 2
                }
                y += cell
                row += 1
            }
            context.fill(path, with: .color(theme.controlColor))
        }
    }
}
