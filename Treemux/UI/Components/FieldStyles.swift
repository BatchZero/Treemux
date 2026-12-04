//
//  FieldStyles.swift
//  Treemux
//
//  Unified theme-driven text field surface with continuous corners,
//  subtle bevel depth, and smooth accent focus ring.
//

import SwiftUI

/// Plain text field on a theme-consistent raised bordered surface (`Radius.sm`).
struct TreemuxFieldBackground: ViewModifier {
    var height: CGFloat = 28

    @Environment(ThemeManager.self) private var theme
    @Environment(\.isEnabled) private var isEnabled
    @FocusState private var isFocused: Bool

    private var shape: RoundedRectangle {
        RoundedRectangle(cornerRadius: Radius.sm, style: .continuous)
    }

    private var strokeColor: Color {
        guard isEnabled else { return theme.hairlineColor }
        return isFocused ? theme.focusRingColor : theme.borderStrongColor
    }

    func body(content: Content) -> some View {
        content
            .textFieldStyle(.plain)
            .font(DesignFonts.body)
            .foregroundStyle(isEnabled ? theme.textPrimary : theme.textMuted)
            .focused($isFocused)
            .focusEffectDisabled()
            .padding(.horizontal, Spacing.p8)
            .frame(height: height)
            .background(theme.raisedColor, in: shape)
            .overlay(
                TopSpecularHighlight(
                    cornerRadius: Radius.sm,
                    highlightColor: theme.innerHighlightColor.opacity(0.6)
                )
            )
            .overlay(
                shape.strokeBorder(strokeColor, lineWidth: isFocused ? 1.5 : 1)
            )
            .animation(Motion.hover, value: isFocused)
    }
}

extension View {
    /// Applies the unified Treemux field chrome (default 28pt height).
    func treemuxField(height: CGFloat = 28) -> some View {
        modifier(TreemuxFieldBackground(height: height))
    }
}
