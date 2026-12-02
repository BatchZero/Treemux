//
//  FieldStyles.swift
//  Treemux
//
//  Text-field chrome for sheets. The system rounded-border field is an
//  AppKit bezel (~22pt, system colors), so it neither sits on the 24pt
//  control scale next to token buttons nor follows the theme. `treemuxField()`
//  puts a plain field on a raised surface with a `borderStrong` stroke that
//  turns accent on focus; the system focus ring is suppressed so the two do
//  not stack.
//

import SwiftUI

/// Plain text field on a 24pt raised, bordered surface (`Radius.sm`).
struct TreemuxFieldBackground: ViewModifier {
    @Environment(ThemeManager.self) private var theme
    @Environment(\.isEnabled) private var isEnabled
    @FocusState private var isFocused: Bool

    private var shape: RoundedRectangle {
        RoundedRectangle(cornerRadius: Radius.sm, style: .continuous)
    }

    /// `borderStrong` at rest, accent while focused, hairline when disabled.
    private var strokeColor: Color {
        guard isEnabled else { return theme.hairlineColor }
        return isFocused ? theme.accentColor : theme.borderStrongColor
    }

    func body(content: Content) -> some View {
        content
            .textFieldStyle(.plain)
            .font(DesignFonts.body)
            .foregroundStyle(isEnabled ? theme.textPrimary : theme.textMuted)
            .focused($isFocused)
            .focusEffectDisabled()
            .padding(.horizontal, Spacing.p8)
            .frame(height: 24)
            .background(theme.raisedColor, in: shape)
            .overlay(shape.strokeBorder(strokeColor, lineWidth: 1))
            .animation(Motion.hover, value: isFocused)
    }
}

extension View {
    /// Applies the Treemux field surface: 24pt tall, `raisedColor` fill,
    /// `borderStrongColor` stroke that becomes `accentColor` while focused.
    func treemuxField() -> some View {
        modifier(TreemuxFieldBackground())
    }
}
