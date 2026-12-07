//
//  TreemuxControls.swift
//  Treemux
//
//  Shared UI primitives enforcing one cohesive visual grammar across every
//  window, sheet, settings pane, banner, segmented switch, keycap, and toast.
//

import Observation
import SwiftUI

// MARK: - Segmented Control

/// Theme-driven segmented control with concentric radii (outer `r8`, inner
/// `r6` slider) and a crisp spring `matchedGeometryEffect` indicator.
struct TreemuxSegmentedControl<Option: Hashable & Identifiable>: View {
    let options: [Option]
    @Binding var selection: Option
    var compact: Bool = false
    let label: (Option) -> LocalizedStringKey

    @Environment(ThemeManager.self) private var theme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Namespace private var sliderNamespace

    private var trackHeight: CGFloat { compact ? 24 : 28 }
    private var outerShape: RoundedRectangle { RoundedRectangle(cornerRadius: Radius.md, style: .continuous) }
    private var innerShape: RoundedRectangle { RoundedRectangle(cornerRadius: Radius.sm, style: .continuous) }

    var body: some View {
        HStack(spacing: Spacing.p2) {
            ForEach(options) { option in
                let isSelected = option == selection
                Button {
                    withAnimation(Motion.adaptive(Motion.indicator, reduceMotion: reduceMotion)) {
                        selection = option
                    }
                } label: {
                    Text(label(option))
                        .font(compact ? DesignFonts.caption.weight(isSelected ? .semibold : .medium)
                                      : DesignFonts.callout.weight(isSelected ? .semibold : .medium))
                        .foregroundStyle(isSelected ? theme.textPrimary : theme.textSecondary)
                        .padding(.horizontal, compact ? Spacing.p8 : Spacing.p12)
                        .frame(maxWidth: .infinity)
                        .frame(height: trackHeight - Spacing.p4)
                        .background {
                            if isSelected {
                                innerShape
                                    .fill(theme.raisedColor)
                                    .overlay(
                                        TopSpecularHighlight(
                                            cornerRadius: Radius.sm,
                                            highlightColor: theme.innerHighlightColor
                                        )
                                    )
                                    .overlay(innerShape.strokeBorder(theme.hairlineColor, lineWidth: 0.75))
                                    .shadow(
                                        color: Shadow.selection.resolvedColor(isDark: theme.isDarkAppearance),
                                        radius: Shadow.selection.radius,
                                        y: Shadow.selection.y
                                    )
                                    .matchedGeometryEffect(id: "segment-slider", in: sliderNamespace)
                            }
                        }
                        .contentShape(innerShape)
                }
                .buttonStyle(.plain)
            }
        }
        .padding(Spacing.p2)
        .frame(height: trackHeight)
        .background(theme.controlColor, in: outerShape)
        .overlay(outerShape.strokeBorder(theme.hairlineColor, lineWidth: 1))
    }
}

// MARK: - Inline Banner

/// Unified inline notification bar used across terminal panes, file tree errors,
/// and sheet validation feedback.
struct TreemuxInlineBanner<Actions: View>: View {
    enum Severity {
        case info
        case warning
        case danger
        case success

        var defaultSymbol: String {
            switch self {
            case .info: return "info.circle.fill"
            case .warning: return "exclamationmark.triangle.fill"
            case .danger: return "xmark.octagon.fill"
            case .success: return "checkmark.circle.fill"
            }
        }
    }

    let severity: Severity
    var symbol: String? = nil
    let message: LocalizedStringKey
    var messageString: String? = nil
    var rounded: Bool = false
    @ViewBuilder let actions: () -> Actions

    @Environment(ThemeManager.self) private var theme

    init(
        severity: Severity,
        symbol: String? = nil,
        message: LocalizedStringKey,
        rounded: Bool = false,
        @ViewBuilder actions: @escaping () -> Actions
    ) {
        self.severity = severity
        self.symbol = symbol
        self.message = message
        self.messageString = nil
        self.rounded = rounded
        self.actions = actions
    }

    init(
        severity: Severity,
        symbol: String? = nil,
        verbatim message: String,
        rounded: Bool = false,
        @ViewBuilder actions: @escaping () -> Actions
    ) {
        self.severity = severity
        self.symbol = symbol
        self.message = LocalizedStringKey("")
        self.messageString = message
        self.rounded = rounded
        self.actions = actions
    }

    private var tintColor: Color {
        switch severity {
        case .info: return theme.accentColor
        case .warning: return theme.warningColor
        case .danger: return theme.dangerColor
        case .success: return theme.successColor
        }
    }

    private var containerColor: Color {
        switch severity {
        case .info: return theme.accentContainerColor
        case .warning: return theme.warningContainerColor
        case .danger: return theme.dangerContainerColor
        case .success: return theme.successContainerColor
        }
    }

    var body: some View {
        HStack(spacing: Spacing.p8) {
            Image(systemName: symbol ?? severity.defaultSymbol)
                .font(DesignFonts.glyph(12.5))
                .foregroundStyle(tintColor)

            if let messageString {
                Text(messageString)
                    .font(DesignFonts.callout)
                    .foregroundStyle(theme.textPrimary)
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                Text(message)
                    .font(DesignFonts.callout)
                    .foregroundStyle(theme.textPrimary)
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Spacer(minLength: Spacing.p8)

            actions()
        }
        .padding(.horizontal, Spacing.p12)
        .padding(.vertical, Spacing.p8)
        .background {
            if rounded {
                RoundedRectangle(cornerRadius: Radius.md, style: .continuous)
                    .fill(containerColor)
                    .overlay(
                        RoundedRectangle(cornerRadius: Radius.md, style: .continuous)
                            .strokeBorder(tintColor.opacity(0.24), lineWidth: 1)
                    )
            } else {
                containerColor
                    .overlay(alignment: .bottom) {
                        theme.hairlineColor.frame(height: 1)
                    }
            }
        }
    }
}

extension TreemuxInlineBanner where Actions == EmptyView {
    init(severity: Severity, symbol: String? = nil, message: LocalizedStringKey, rounded: Bool = false) {
        self.init(severity: severity, symbol: symbol, message: message, rounded: rounded) { EmptyView() }
    }

    init(severity: Severity, symbol: String? = nil, verbatim message: String, rounded: Bool = false) {
        self.init(severity: severity, symbol: symbol, verbatim: message, rounded: rounded) { EmptyView() }
    }
}

// MARK: - Sheet Container

/// Unified modal sheet chrome: consistent window surface, refined header,
/// padded body, and separated footer bar.
struct TreemuxSheetContainer<Content: View, Footer: View>: View {
    let title: LocalizedStringKey
    var subtitle: LocalizedStringKey? = nil
    @ViewBuilder let content: () -> Content
    @ViewBuilder let footer: () -> Footer

    @Environment(ThemeManager.self) private var theme

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: Spacing.p4) {
                Text(title)
                    .font(DesignFonts.pageTitle)
                    .tracking(DesignFonts.pageTitleTracking)
                    .foregroundStyle(theme.textPrimary)
                if let subtitle {
                    Text(subtitle)
                        .font(DesignFonts.callout)
                        .foregroundStyle(theme.textSecondary)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, Spacing.p20)
            .padding(.top, Spacing.p20)
            .padding(.bottom, Spacing.p12)

            content()
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .padding(.horizontal, Spacing.p20)
                .padding(.bottom, Spacing.p16)

            theme.hairlineColor.frame(height: 1)

            HStack(spacing: Spacing.p8) {
                footer()
            }
            .padding(.horizontal, Spacing.p20)
            .padding(.vertical, Spacing.p12)
            .background(theme.paneBackground)
        }
        .background(theme.windowBackground)
    }
}

// MARK: - Settings Card Primitives

/// Replaces system `Form(.grouped)` in the Settings window so every tab shares
/// Treemux's exact surface ladder, hairlines, and specular top bevels.
struct TreemuxSettingsSection<Content: View>: View {
    var title: LocalizedStringKey? = nil
    var footer: LocalizedStringKey? = nil
    @ViewBuilder let content: () -> Content

    @Environment(ThemeManager.self) private var theme

    private var cardShape: RoundedRectangle {
        RoundedRectangle(cornerRadius: Radius.lg, style: .continuous)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.p8) {
            if let title {
                Text(title)
                    .font(DesignFonts.chromeStrong)
                    .foregroundStyle(theme.textSecondary)
                    .padding(.horizontal, Spacing.p4)
            }

            VStack(spacing: 0) {
                content()
            }
            .background(theme.raisedColor, in: cardShape)
            .overlay(
                TopSpecularHighlight(
                    cornerRadius: Radius.lg,
                    highlightColor: theme.innerHighlightColor
                )
            )
            .overlay(cardShape.strokeBorder(theme.hairlineColor, lineWidth: 1))
            .shadow(
                color: theme.isDarkAppearance ? .clear : Shadow.selection.color,
                radius: Shadow.selection.radius,
                y: Shadow.selection.y
            )

            if let footer {
                Text(footer)
                    .font(DesignFonts.caption)
                    .foregroundStyle(theme.textSecondary)
                    .padding(.horizontal, Spacing.p4)
            }
        }
    }
}

/// One labeled row inside a `TreemuxSettingsSection`.
struct TreemuxSettingsRow<Control: View>: View {
    let title: LocalizedStringKey
    var subtitle: LocalizedStringKey? = nil
    var showsDivider: Bool = true
    @ViewBuilder let control: () -> Control

    @Environment(ThemeManager.self) private var theme

    var body: some View {
        VStack(spacing: 0) {
            HStack(alignment: .center, spacing: Spacing.p16) {
                VStack(alignment: .leading, spacing: Spacing.p2) {
                    Text(title)
                        .font(DesignFonts.body)
                        .foregroundStyle(theme.textPrimary)
                    if let subtitle {
                        Text(subtitle)
                            .font(DesignFonts.caption)
                            .foregroundStyle(theme.textSecondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)

                control()
                    .fixedSize(horizontal: true, vertical: false)
            }
            .padding(.horizontal, Spacing.p16)
            .padding(.vertical, Spacing.p12)

            if showsDivider {
                theme.hairlineColor
                    .frame(height: 1)
                    .padding(.leading, Spacing.p16)
            }
        }
    }
}

/// Compact switch toggle matching Treemux settings rows.
struct TreemuxCompactSwitch: View {
    @Binding var isOn: Bool

    var body: some View {
        Toggle("", isOn: $isOn)
            .labelsHidden()
            .toggleStyle(.switch)
            .controlSize(.small)
    }
}

/// Convenience `TreemuxSettingsRow` hosting a compact switch toggle.
struct TreemuxSettingsToggleRow: View {
    let title: LocalizedStringKey
    var subtitle: LocalizedStringKey? = nil
    var showsDivider: Bool = true
    @Binding var isOn: Bool
    var disabled: Bool = false

    var body: some View {
        TreemuxSettingsRow(title: title, subtitle: subtitle, showsDivider: showsDivider) {
            TreemuxCompactSwitch(isOn: $isOn)
                .disabled(disabled)
        }
    }
}

// MARK: - Keycap Badge

/// Compact keycap pill (`⌘K`, `ESC`, `↵`) with continuous `Radius.xs` corners.
struct TreemuxKeyCap: View {
    let label: String
    @Environment(ThemeManager.self) private var theme

    private var shape: RoundedRectangle {
        RoundedRectangle(cornerRadius: Radius.xs, style: .continuous)
    }

    var body: some View {
        Text(label)
            .font(DesignFonts.shortcutKey)
            .tracking(0.4)
            .foregroundStyle(theme.textSecondary)
            .padding(.horizontal, Spacing.p4)
            .frame(minWidth: 18, minHeight: 18)
            .background(theme.controlColor, in: shape)
            .overlay(shape.strokeBorder(theme.hairlineColor, lineWidth: 1))
    }
}

// MARK: - Global Toast Center & Overlay

struct TreemuxToastItem: Identifiable, Equatable {
    enum Tone: Equatable {
        case info
        case success
        case warning
        case danger

        var symbol: String {
            switch self {
            case .info: return "info.circle.fill"
            case .success: return "checkmark.circle.fill"
            case .warning: return "exclamationmark.triangle.fill"
            case .danger: return "xmark.octagon.fill"
            }
        }
    }

    let id = UUID()
    let message: String
    let tone: Tone
}

/// Lightweight per-app non-blocking toast queue for quick confirmations
/// (copied path, saved settings, connection test results).
@MainActor
@Observable
final class TreemuxToastCenter {
    static let shared = TreemuxToastCenter()

    private(set) var currentToast: TreemuxToastItem?
    @ObservationIgnored private var dismissTask: Task<Void, Never>?

    func show(_ message: String, tone: TreemuxToastItem.Tone = .success, duration: TimeInterval = 2.2) {
        dismissTask?.cancel()
        let item = TreemuxToastItem(message: message, tone: tone)
        currentToast = item
        dismissTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(duration * 1_000_000_000))
            guard !Task.isCancelled else { return }
            if self?.currentToast?.id == item.id {
                self?.currentToast = nil
            }
        }
    }

    func dismiss() {
        dismissTask?.cancel()
        currentToast = nil
    }
}

/// Floating toast overlay anchored at the bottom-right of the main window.
struct TreemuxToastOverlay: View {
    @Environment(ThemeManager.self) private var theme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private var toastCenter = TreemuxToastCenter.shared

    private var shape: RoundedRectangle {
        RoundedRectangle(cornerRadius: Radius.md, style: .continuous)
    }

    private func iconColor(for tone: TreemuxToastItem.Tone) -> Color {
        switch tone {
        case .info: return theme.accentColor
        case .success: return theme.successColor
        case .warning: return theme.warningColor
        case .danger: return theme.dangerColor
        }
    }

    var body: some View {
        ZStack(alignment: .bottomTrailing) {
            if let toast = toastCenter.currentToast {
                HStack(spacing: Spacing.p8) {
                    Image(systemName: toast.tone.symbol)
                        .font(DesignFonts.glyph(13))
                        .foregroundStyle(iconColor(for: toast.tone))
                    Text(toast.message)
                        .font(DesignFonts.callout.weight(.medium))
                        .foregroundStyle(theme.textPrimary)
                        .lineLimit(1)
                }
                .padding(.horizontal, Spacing.p12)
                .frame(height: 34)
                .background(theme.elevatedColor, in: shape)
                .overlay(
                    TopSpecularHighlight(
                        cornerRadius: Radius.md,
                        highlightColor: theme.innerHighlightColor
                    )
                )
                .overlay(shape.strokeBorder(theme.borderStrongColor, lineWidth: 1))
                .shadow(
                    color: Shadow.popover.resolvedColor(isDark: theme.isDarkAppearance),
                    radius: Shadow.popover.radius,
                    y: Shadow.popover.y
                )
                .transition(
                    reduceMotion
                        ? .opacity
                        : .asymmetric(
                            insertion: .opacity.combined(with: .move(edge: .bottom)),
                            removal: .opacity
                        )
                )
                .padding(Spacing.p16)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
        .allowsHitTesting(false)
        .animation(Motion.adaptive(Motion.smooth, reduceMotion: reduceMotion), value: toastCenter.currentToast?.id)
    }
}
