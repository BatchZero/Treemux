//
//  ButtonStyles.swift
//  Treemux
//
//  Unified button grammar engineered with continuous squircle geometry,
//  subtle 1px top-lit specular highlights, tactile press scale (Motion.press),
//  and theme-token-driven overlays.
//

import SwiftUI

// MARK: - Text buttons

struct TreemuxButtonStyle: ButtonStyle {
    enum Kind {
        case primary               // filled accentSolid, pure white onAccent label
        case secondary             // raised fill, borderStrong stroke, top bevel, textPrimary label
        case ghost                 // transparent, textPrimary label
        case destructive           // subtle danger label, dangerContainer hover
        case destructiveProminent  // filled danger solid, pure white label (modal confirmations)
        case hero                  // 36pt refined squircle CTA (empty states)
    }

    enum Size {
        case compact   // 22pt (inline banners, compact bars)
        case regular   // 26pt (toolbars, form rows)
        case large     // 30pt (sheet footers, prominent form actions)
        case hero      // 36pt (empty-state primary CTA)

        var height: CGFloat {
            switch self {
            case .compact: return 22
            case .regular: return 26
            case .large: return 30
            case .hero: return 36
            }
        }

        var horizontalPadding: CGFloat {
            switch self {
            case .compact: return Spacing.p8
            case .regular: return Spacing.p12
            case .large: return Spacing.p16
            case .hero: return Spacing.p20
            }
        }

        var radius: CGFloat {
            switch self {
            case .compact: return Radius.xs
            case .regular, .large: return Radius.sm
            case .hero: return Radius.md
            }
        }

        var font: Font {
            switch self {
            case .compact: return DesignFonts.callout
            case .regular, .large, .hero: return DesignFonts.body
            }
        }
    }

    var kind: Kind = .secondary
    var size: Size = .regular

    func makeBody(configuration: Configuration) -> some View {
        TreemuxButtonBody(configuration: configuration, kind: kind, size: size)
    }
}

extension ButtonStyle where Self == TreemuxButtonStyle {
    static var primary: TreemuxButtonStyle { TreemuxButtonStyle(kind: .primary) }
    static var secondary: TreemuxButtonStyle { TreemuxButtonStyle(kind: .secondary) }
    static var ghost: TreemuxButtonStyle { TreemuxButtonStyle(kind: .ghost) }
    static var destructive: TreemuxButtonStyle { TreemuxButtonStyle(kind: .destructive) }
    static var destructiveProminent: TreemuxButtonStyle { TreemuxButtonStyle(kind: .destructiveProminent) }
    static var hero: TreemuxButtonStyle { TreemuxButtonStyle(kind: .hero, size: .hero) }

    static func treemux(
        _ kind: TreemuxButtonStyle.Kind,
        size: TreemuxButtonStyle.Size = .regular
    ) -> TreemuxButtonStyle {
        TreemuxButtonStyle(kind: kind, size: size)
    }
}

private struct TreemuxButtonBody: View {
    let configuration: ButtonStyleConfiguration
    let kind: TreemuxButtonStyle.Kind
    let size: TreemuxButtonStyle.Size

    @Environment(ThemeManager.self) private var theme
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isHovered = false

    private var isPressed: Bool { configuration.isPressed && isEnabled }
    private var isHero: Bool { kind == .hero }
    private var isFilled: Bool { kind == .primary || kind == .hero || kind == .destructiveProminent }
    private var isDark: Bool { theme.isDarkAppearance }
    private var radius: CGFloat { isHero ? Radius.md : size.radius }
    private var shape: RoundedRectangle { RoundedRectangle(cornerRadius: radius, style: .continuous) }

    var body: some View {
        configuration.label
            .font(size.font.weight(labelWeight))
            .foregroundStyle(isEnabled ? foreground : disabledForeground)
            .padding(.horizontal, horizontalPadding)
            .frame(height: size.height)
            .background {
                shape
                    .fill(isEnabled ? baseFill : disabledFill)
                    .overlay {
                        shape
                            .fill(hoverOverlay)
                            .opacity(isHovered && isEnabled ? hoverOpacity : 0)
                    }
                    .overlay {
                        shape
                            .fill(pressedOverlay)
                            .opacity(isPressed ? pressedOpacity : 0)
                    }
                    .overlay {
                        if showsSpecularBevel && isEnabled {
                            TopSpecularHighlight(
                                cornerRadius: radius,
                                highlightColor: isFilled
                                    ? theme.onAccentColor.opacity(0.22)
                                    : theme.innerHighlightColor
                            )
                        }
                    }
                    .overlay {
                        if let border {
                            shape.strokeBorder(border, lineWidth: 1)
                        }
                    }
            }
            .shadow(
                color: showsControlShadow ? Shadow.control.resolvedColor(isDark: isDark) : .clear,
                radius: Shadow.control.radius,
                y: Shadow.control.y
            )
            .clipShape(shape)
            .contentShape(shape)
            .scaleEffect(pressScale)
            .animation(Motion.press, value: isPressed)
            .animation(Motion.hoverAnimation(isHovered), value: isHovered)
            .onHover { isHovered = $0 }
    }

    private var showsSpecularBevel: Bool {
        kind == .primary || kind == .secondary || kind == .hero || kind == .destructiveProminent
    }

    private var showsControlShadow: Bool {
        isEnabled && !isDark && (kind == .secondary || kind == .primary || kind == .hero)
    }

    private var pressScale: CGFloat {
        guard isPressed, !reduceMotion else { return 1 }
        return isHero ? 0.97 : 0.98
    }

    private var horizontalPadding: CGFloat {
        if kind == .ghost && !isHero {
            return size == .compact ? Spacing.p8 : Spacing.p8
        }
        return size.horizontalPadding
    }

    private var labelWeight: Font.Weight {
        isFilled ? .medium : (kind == .secondary ? .medium : .regular)
    }

    private var foreground: Color {
        switch kind {
        case .primary, .hero, .destructiveProminent: return theme.onAccentColor
        case .secondary, .ghost: return theme.textPrimary
        case .destructive: return theme.dangerColor
        }
    }

    private var disabledForeground: Color {
        switch kind {
        case .primary, .hero, .destructiveProminent: return theme.textMuted
        case .destructive: return theme.dangerColor.opacity(0.4)
        case .secondary, .ghost: return theme.textMuted
        }
    }

    private var baseFill: Color {
        switch kind {
        case .primary, .hero: return theme.accentSolidColor
        case .destructiveProminent: return theme.dangerColor
        case .secondary: return theme.raisedColor
        case .ghost, .destructive: return .clear
        }
    }

    private var disabledFill: Color {
        switch kind {
        case .primary, .hero, .destructiveProminent: return theme.controlColor
        case .secondary, .ghost, .destructive: return .clear
        }
    }

    private var border: Color? {
        switch kind {
        case .secondary:
            return isEnabled ? theme.borderStrongColor : theme.hairlineColor
        case .primary, .hero:
            return isEnabled ? theme.accentColor.opacity(isDark ? 0.35 : 0.18) : nil
        case .destructiveProminent:
            return isEnabled ? theme.dangerColor.opacity(0.3) : nil
        case .ghost, .destructive:
            return nil
        }
    }

    private var hoverOverlay: Color {
        switch kind {
        case .primary, .hero, .destructiveProminent:
            return theme.onAccentColor
        case .secondary, .ghost:
            return theme.hoverColor
        case .destructive:
            return theme.dangerContainerColor
        }
    }

    private var pressedOverlay: Color {
        switch kind {
        case .primary, .hero, .destructiveProminent:
            return isDark ? theme.windowBackground : theme.textPrimary
        case .secondary, .ghost, .destructive:
            return theme.pressedColor
        }
    }

    private var hoverOpacity: Double {
        switch kind {
        case .primary, .hero, .destructiveProminent: return isDark ? 0.12 : 0.10
        case .secondary, .ghost, .destructive: return 1
        }
    }

    private var pressedOpacity: Double {
        switch kind {
        case .primary, .hero, .destructiveProminent: return isDark ? 0.18 : 0.14
        case .secondary, .ghost, .destructive: return 1
        }
    }
}

// MARK: - Icon buttons

/// Unified continuous squircle icon button across all sizes (no circle/square split).
/// S = 22pt (r4, pane headers / inline rows), M = 26pt (r6, toolbars / panels),
/// L = 28pt (r6, tab bar "+"). Supports an optional `isActive` toggled state.
struct IconButtonStyle: ButtonStyle {
    enum Size {
        case s
        case m
        case l

        var side: CGFloat {
            switch self {
            case .s: return 22
            case .m: return 26
            case .l: return 28
            }
        }

        var glyphSize: CGFloat {
            switch self {
            case .s: return 11.5
            case .m: return 13
            case .l: return 14
            }
        }

        var radius: CGFloat {
            switch self {
            case .s: return Radius.xs
            case .m, .l: return Radius.sm
            }
        }
    }

    var size: Size = .m
    var isActive: Bool = false

    func makeBody(configuration: Configuration) -> some View {
        IconButtonBody(configuration: configuration, size: size, isActive: isActive)
    }
}

extension ButtonStyle where Self == IconButtonStyle {
    static var iconSmall: IconButtonStyle { IconButtonStyle(size: .s) }
    static var iconMedium: IconButtonStyle { IconButtonStyle(size: .m) }
    static var iconLarge: IconButtonStyle { IconButtonStyle(size: .l) }

    static func icon(_ size: IconButtonStyle.Size, isActive: Bool = false) -> IconButtonStyle {
        IconButtonStyle(size: size, isActive: isActive)
    }
}

private struct IconButtonBody: View {
    let configuration: ButtonStyleConfiguration
    let size: IconButtonStyle.Size
    let isActive: Bool

    @Environment(ThemeManager.self) private var theme
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isHovered = false

    private var isPressed: Bool { configuration.isPressed && isEnabled }
    private var shape: RoundedRectangle {
        RoundedRectangle(cornerRadius: size.radius, style: .continuous)
    }

    private var glyphColor: Color {
        guard isEnabled else { return theme.textMuted.opacity(0.45) }
        if isPressed || isActive { return theme.accentColor }
        return isHovered ? theme.textPrimary : theme.textSecondary
    }

    private var backgroundFill: Color {
        if isPressed { return theme.pressedColor }
        if isActive { return theme.selectedColor }
        return theme.hoverColor
    }

    private var backgroundOpacity: Double {
        if isPressed || isActive { return 1 }
        return (isHovered && isEnabled) ? 1 : 0
    }

    var body: some View {
        configuration.label
            .font(DesignFonts.glyph(size.glyphSize))
            .foregroundStyle(glyphColor)
            .frame(width: size.side, height: size.side)
            .background {
                shape
                    .fill(backgroundFill)
                    .opacity(backgroundOpacity)
            }
            .contentShape(shape)
            .scaleEffect(isPressed && !reduceMotion ? 0.95 : 1)
            .animation(Motion.hoverAnimation(isHovered), value: isHovered)
            .animation(Motion.press, value: isPressed)
            .onHover { isHovered = $0 }
    }
}
