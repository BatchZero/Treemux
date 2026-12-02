//
//  ButtonStyles.swift
//  Treemux
//
//  The button grammar (see docs/plans/2026-12-01-visual-refresh-light-dark-design.md
//  §5.1). Colors are read from the `ThemeManager` in the environment by the
//  body view, so call sites never pass colors: `.buttonStyle(.primary)`.
//
//  Heights follow the macOS control scale (24 / 28 / 36), radii the
//  `Radius` scale (6 for buttons, pill for the hero call-to-action). 24pt
//  buttons do not scale on press — the system NSButton only changes its fill
//  and a 1.2pt displacement is invisible anyway — while the hero button gets
//  a 0.97 press scale that is dropped under Reduce Motion.
//

import SwiftUI

// MARK: - Text buttons

struct TreemuxButtonStyle: ButtonStyle {
    enum Kind {
        case primary       // filled accentSolid, onAccent label
        case secondary     // raised fill, borderStrong stroke, textPrimary label
        case ghost         // transparent, textPrimary label
        case destructive   // transparent, danger label, dangerContainer hover
        case hero          // pill, 36pt, filled accentSolid (empty-state CTA)
    }

    enum Size {
        case regular   // 24pt
        case large     // 28pt (sheet footers)
        case hero      // 36pt pill

        var height: CGFloat {
            switch self {
            case .regular: return 24
            case .large: return 28
            case .hero: return 36
            }
        }

        var horizontalPadding: CGFloat {
            switch self {
            case .regular: return 10
            case .large: return 12
            case .hero: return 20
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
    static var hero: TreemuxButtonStyle { TreemuxButtonStyle(kind: .hero, size: .hero) }

    static func treemux(_ kind: TreemuxButtonStyle.Kind, size: TreemuxButtonStyle.Size = .regular) -> TreemuxButtonStyle {
        TreemuxButtonStyle(kind: kind, size: size)
    }
}

/// The rendered button. Kept separate from the style so it can read the
/// environment (`ButtonStyle` values are rebuilt on every parent update, and
/// `@Environment` on the style itself is resolved inconsistently).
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
    private var radius: CGFloat { isHero ? Radius.pill : Radius.sm }
    private var shape: RoundedRectangle { RoundedRectangle(cornerRadius: radius, style: .continuous) }

    var body: some View {
        configuration.label
            .font(DesignFonts.chrome(size: 13, weight: labelWeight))
            .foregroundStyle(isEnabled ? foreground : disabledForeground)
            .padding(.horizontal, size.horizontalPadding)
            .frame(height: size.height)
            .background {
                shape
                    .fill(isEnabled ? baseFill : disabledFill)
                    .overlay {
                        // Always rendered; only the fill swaps between the hover
                        // and pressed tokens, and only opacity animates.
                        shape
                            .fill(isPressed ? pressedOverlay : hoverOverlay)
                            .opacity(isPressed ? pressedOpacity : (isHovered && isEnabled ? hoverOpacity : 0))
                    }
                    .overlay {
                        if let border {
                            shape.strokeBorder(border, lineWidth: 1)
                        }
                    }
            }
            .clipShape(shape)
            .contentShape(shape)
            .scaleEffect(pressScale)
            .animation(isPressed ? Motion.press : Motion.move, value: isPressed)
            .animation(Motion.hoverAnimation(isHovered), value: isHovered)
            .onHover { isHovered = $0 }
    }

    // MARK: Press scale (hero only, skipped under Reduce Motion)

    private var pressScale: CGFloat {
        guard isHero, isPressed, !reduceMotion else { return 1 }
        return 0.97
    }

    // MARK: Colors

    private var labelWeight: Font.Weight {
        (kind == .primary || kind == .hero) ? .medium : .regular
    }

    private var foreground: Color {
        switch kind {
        case .primary, .hero: return theme.onAccentColor
        case .secondary, .ghost: return theme.textPrimary
        case .destructive: return theme.dangerColor
        }
    }

    private var disabledForeground: Color {
        switch kind {
        case .primary, .hero: return theme.onAccentColor
        case .destructive: return theme.dangerColor.opacity(0.4)
        case .secondary, .ghost: return theme.textMuted
        }
    }

    private var baseFill: Color {
        switch kind {
        case .primary, .hero: return theme.accentSolidColor
        case .secondary: return theme.raisedColor
        case .ghost, .destructive: return .clear
        }
    }

    private var disabledFill: Color {
        switch kind {
        case .primary, .hero: return theme.accentSolidColor.opacity(0.4)
        case .secondary: return .clear
        case .ghost, .destructive: return .clear
        }
    }

    private var border: Color? {
        switch kind {
        case .secondary: return isEnabled ? theme.borderStrongColor : theme.hairlineColor
        case .primary, .hero, .ghost, .destructive: return nil
        }
    }

    private var hoverOverlay: Color {
        switch kind {
        case .primary, .hero:
            // Light: a wash of the (white) label lightens the fill; dark: the
            // (dark) label deepens it. Both read as "pressed in".
            return theme.onAccentColor
        case .secondary, .ghost:
            return theme.hoverColor
        case .destructive:
            return theme.dangerContainerColor
        }
    }

    private var pressedOverlay: Color {
        switch kind {
        case .primary, .hero: return theme.onAccentColor
        case .secondary, .ghost: return theme.pressedColor
        case .destructive: return theme.dangerContainerColor
        }
    }

    private var hoverOpacity: Double {
        switch kind {
        case .primary, .hero: return 0.10
        case .secondary, .ghost, .destructive: return 1
        }
    }

    private var pressedOpacity: Double {
        switch kind {
        case .primary, .hero: return 0.18
        case .secondary, .ghost, .destructive: return 1
        }
    }
}

// MARK: - Icon buttons

/// Transparent square/circle icon button with hover and pressed overlays.
/// Sizes follow the macOS glyph-button scale: S = 20pt circle (pane header),
/// M = 24pt, L = 28pt (tab bar "+").
struct IconButtonStyle: ButtonStyle {
    enum Size {
        case s
        case m
        case l

        var side: CGFloat {
            switch self {
            case .s: return 20
            case .m: return 24
            case .l: return 28
            }
        }

        var glyphSize: CGFloat {
            switch self {
            case .s: return 12
            case .m: return 13
            case .l: return 14
            }
        }

        var isCircle: Bool { self == .s }
    }

    var size: Size = .m

    func makeBody(configuration: Configuration) -> some View {
        IconButtonBody(configuration: configuration, size: size)
    }
}

extension ButtonStyle where Self == IconButtonStyle {
    static var iconSmall: IconButtonStyle { IconButtonStyle(size: .s) }
    static var iconMedium: IconButtonStyle { IconButtonStyle(size: .m) }
    static var iconLarge: IconButtonStyle { IconButtonStyle(size: .l) }
}

private struct IconButtonBody: View {
    let configuration: ButtonStyleConfiguration
    let size: IconButtonStyle.Size

    @Environment(ThemeManager.self) private var theme
    @Environment(\.isEnabled) private var isEnabled
    @State private var isHovered = false

    private var isPressed: Bool { configuration.isPressed && isEnabled }
    private var shape: AnyShape {
        size.isCircle ? AnyShape(Circle()) : AnyShape(RoundedRectangle(cornerRadius: Radius.sm, style: .continuous))
    }

    var body: some View {
        configuration.label
            .font(DesignFonts.glyph(size.glyphSize))
            .foregroundStyle(isEnabled ? (isPressed ? theme.accentColor : theme.textSecondary) : theme.textMuted)
            .frame(width: size.side, height: size.side)
            .background {
                shape
                    .fill(isPressed ? theme.pressedColor : theme.hoverColor)
                    .opacity(isPressed ? 1 : (isHovered && isEnabled ? 1 : 0))
            }
            .contentShape(shape)
            .animation(Motion.hoverAnimation(isHovered), value: isHovered)
            .animation(Motion.hover, value: isPressed)
            .onHover { isHovered = $0 }
    }
}
