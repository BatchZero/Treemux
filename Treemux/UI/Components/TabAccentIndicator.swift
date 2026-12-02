//
//  TabAccentIndicator.swift
//  Treemux
//
//  Selection marker for the main workspace tab bar: a single 2pt accent
//  capsule drawn once for the whole bar (not one per tab) and positioned
//  under the selected tab by `WorkspaceTabBarView`, which measures tab frames
//  in the bar's coordinate space. One layer means switching tabs animates the
//  marker's position instead of crossfading two per-tab underlines; with
//  Reduce Motion the bar re-identifies the view so it crossfades in place.
//  Color is supplied by the caller (`theme.accentColor`).
//

import SwiftUI

struct TabAccentIndicator: View {
    let color: Color
    /// Width of the capsule (the selected tab's width minus its side insets).
    var width: CGFloat

    /// Marker thickness (design spec §4.1: 2pt accent underline).
    static let height: CGFloat = 2

    var body: some View {
        Capsule(style: .continuous)
            .fill(color)
            .frame(width: max(0, width), height: Self.height)
    }
}

#Preview {
    HStack(spacing: Spacing.p2) {
        previewTab("README.md", active: false)
        previewTab("zsh", active: true)
    }
    .padding(Spacing.p24)
    .overlay(alignment: .topLeading) {
        // Stand-in for the bar's measured selected-tab frame.
        TabAccentIndicator(color: Color(hex: "#0667d8"), width: 120 - Spacing.p16)
            .offset(x: Spacing.p24 + 120 + Spacing.p2 + Spacing.p8, y: Spacing.p24 + 28 - TabAccentIndicator.height)
    }
    .background(Color(hex: "#f6f7f9"))
}

private func previewTab(_ title: String, active: Bool) -> some View {
    Text(title)
        .font(active ? DesignFonts.dataRowSelected : DesignFonts.dataRow)
        .foregroundStyle(Color(hex: active ? "#1f2328" : "#666a6f"))
        .padding(.horizontal, Spacing.p8)
        .frame(width: 120, height: 28)
}
