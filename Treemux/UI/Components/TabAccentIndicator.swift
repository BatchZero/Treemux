//
//  TabAccentIndicator.swift
//  Treemux
//
//  Selection marker for the main workspace tabs: a 2pt accent capsule hugging
//  the bottom edge of the selected tab (design spec §5.2). The layer is always
//  rendered and only its opacity animates, so switching tabs fades the old
//  underline out and the new one in without any layout change. Color is
//  supplied by the caller (theme.accentColor); inactive tabs keep a fully
//  transparent layer.
//

import SwiftUI

struct TabAccentIndicator: ViewModifier {
    let color: Color
    let isActive: Bool

    func body(content: Content) -> some View {
        content.overlay(alignment: .bottom) {
            Capsule(style: .continuous)
                .fill(color)
                .frame(height: 2)
                .padding(.horizontal, Spacing.p8)
                .padding(.bottom, Spacing.p4)
                .opacity(isActive ? 1 : 0)
                .animation(Motion.move, value: isActive)
        }
    }
}

extension View {
    /// Applies the accent underline when `active` is true. The underline spans
    /// the tab width minus 16pt and sits 4pt above the bottom edge.
    func tabAccentIndicator(_ color: Color, active: Bool) -> some View {
        modifier(TabAccentIndicator(color: color, isActive: active))
    }
}

#Preview {
    HStack(spacing: Spacing.p2) {
        previewTab("README.md", active: true)
        previewTab("zsh", active: false)
    }
    .padding(Spacing.p24)
    .background(Color(hex: "#f6f7f9"))
}

private func previewTab(_ title: String, active: Bool) -> some View {
    Text(title)
        .font(active ? DesignFonts.dataRowSelected : DesignFonts.dataRow)
        .foregroundStyle(Color(hex: active ? "#1f2328" : "#666a6f"))
        .padding(.horizontal, Spacing.p8)
        .frame(width: 120, height: 28)
        .tabAccentIndicator(Color(hex: "#0667d8"), active: active)
}
