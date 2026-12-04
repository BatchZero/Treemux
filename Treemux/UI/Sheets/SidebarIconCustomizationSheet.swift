//
//  SidebarIconCustomizationSheet.swift
//  Treemux
//

import SwiftUI

// MARK: - SidebarIconEditorCard

/// A reusable card that lets the user pick a symbol, palette, and fill style for a sidebar icon.
///
/// Rows follow one grammar: a 72pt `caption` label column (`textSecondary`)
/// next to the control. Inside Settings the system section box is the card, so
/// this view draws no background of its own; the sheet reuses it directly on
/// the sheet surface.
struct SidebarIconEditorCard: View {
    @Environment(ThemeManager.self) private var theme
    /// Optional heading. The customization sheet omits it because its own
    /// title/subtitle already say what the card is; Settings sections pass one.
    var title: LocalizedStringKey? = nil
    var subtitle: LocalizedStringKey? = nil
    @Binding var icon: SidebarItemIcon
    var randomizer: () -> SidebarItemIcon = SidebarItemIcon.random

    /// Width of the label column shared by every row.
    private static let labelWidth: CGFloat = 72
    /// Live tile preview size.
    private static let previewSize: CGFloat = 26
    /// Palette swatch size; the selection ring sits `Spacing.p2` outside it.
    private static let swatchSize: CGFloat = 24

    @Namespace private var ringNamespace
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private static let ringID = "sidebar-icon-palette-ring"

    /// Reduce Motion keeps the ring in place and crossfades it (spec §6.5).
    private var matchedRingID: String? { reduceMotion ? nil : Self.ringID }
    private var ringAnimation: Animation { reduceMotion ? Motion.reduced : Motion.move }

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.p16) {
            if title != nil || subtitle != nil {
                VStack(alignment: .leading, spacing: Spacing.p4) {
                    if let title {
                        Text(title)
                            .font(DesignFonts.sectionTitle)
                            .foregroundStyle(theme.textPrimary)
                    }
                    if let subtitle {
                        Text(subtitle)
                            .font(DesignFonts.callout)
                            .foregroundStyle(theme.textSecondary)
                    }
                }
            }

            // Symbol: live preview, picker, then Random at the end.
            HStack(spacing: Spacing.p8) {
                settingLabel(Text("Symbol"))
                SidebarItemIconView(
                    icon: icon,
                    size: Self.previewSize,
                    appearance: theme.activeTheme.appearance
                )
                Picker("Symbol", selection: $icon.symbolName) {
                    ForEach(SidebarIconCatalog.symbols, id: \.systemName) { symbol in
                        Label(LocalizedStringKey(symbol.title), systemImage: symbol.systemName).tag(symbol.systemName)
                    }
                }
                .labelsHidden()
                Button("Random") { icon = randomizer() }
                    .buttonStyle(.treemux(.secondary, size: .regular))
                Spacer(minLength: 0)
            }

            // Style
            HStack(spacing: Spacing.p8) {
                settingLabel(Text("Style"))
                TreemuxSegmentedControl(
                    options: SidebarIconFillStyle.allCases,
                    selection: $icon.fillStyle,
                    compact: true
                ) { style in
                    LocalizedStringKey(style.title)
                }
                .frame(width: 180)
                Spacer(minLength: 0)
            }

            // Palette
            HStack(alignment: .top, spacing: Spacing.p8) {
                settingLabel(Text("Palette"))
                    .padding(.top, Spacing.p8)
                LazyVGrid(
                    columns: [GridItem(.adaptive(minimum: Self.swatchSize + Spacing.p4), spacing: Spacing.p8)],
                    spacing: Spacing.p8
                ) {
                    ForEach(SidebarIconPalette.allCases) { palette in
                        paletteSwatch(palette)
                    }
                }
                .animation(ringAnimation, value: icon.palette)
            }
        }
        .padding(Spacing.p12)
    }

    // MARK: - Rows

    /// `caption` / `textSecondary` label in the shared 72pt leading column.
    private func settingLabel(_ label: Text) -> some View {
        label
            .font(DesignFonts.caption)
            .foregroundStyle(theme.textSecondary)
            .frame(width: Self.labelWidth, alignment: .leading)
    }

    // MARK: - Palette swatches

    /// Swatch plus a 2pt accent ring on a 2pt gap: concentric with the
    /// `Radius.sm` swatch (`Spacing.p2` outside it -> `Radius.md`). The ring
    /// exists only on the selected swatch so `matchedGeometryEffect` slides it
    /// between swatches; without a matched id it simply fades in place.
    private func paletteSwatch(_ palette: SidebarIconPalette) -> some View {
        let isSelected = icon.palette == palette
        return Button {
            icon.palette = palette
        } label: {
            PaletteSwatch(palette: palette)
                .frame(width: Self.swatchSize, height: Self.swatchSize)
                .padding(Spacing.p2)
                .background { selectionRing(isSelected: isSelected) }
        }
        .buttonStyle(PressablePlainButtonStyle())
        .focusEffectDisabled()
        .accessibilityLabel(Text(LocalizedStringKey(palette.title)))
        .accessibilityAddTraits(isSelected ? AccessibilityTraits.isSelected : [])
        .help(LocalizedStringKey(palette.title))
    }

    @ViewBuilder
    private func selectionRing(isSelected: Bool) -> some View {
        if isSelected {
            RoundedRectangle(cornerRadius: Radius.md, style: .continuous)
                .strokeBorder(theme.accentColor, lineWidth: 2)
                .matchedGeometryEffect(id: matchedRingID, in: ringNamespace)
        }
    }
}

/// One palette gradient, sized by its caller (24pt in the palette grid). The
/// pressed face is always rendered and only its opacity animates, like the
/// token buttons.
private struct PaletteSwatch: View {
    @Environment(ThemeManager.self) private var theme
    @Environment(\.isPressed) private var isPressed
    let palette: SidebarIconPalette

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: Radius.sm, style: .continuous)
        let desc = palette.descriptor(for: theme.activeTheme.appearance)
        let gradient = LinearGradient(
            colors: [desc.gradientStart, desc.gradientEnd],
            startPoint: .topLeading,
            endPoint: .bottomTrailing
        )
        return shape.fill(gradient)
            .overlay(shape.strokeBorder(desc.border, lineWidth: 1))
            .overlay {
                // Pressed layer: always rendered, opacity only.
                shape
                    .fill(theme.pressedColor)
                    .opacity(isPressed ? 1 : 0)
            }
            .animation(Motion.press, value: isPressed)
    }
}

// MARK: - Pressable plain button

private struct PressedKey: EnvironmentKey {
    static let defaultValue = false
}

private extension EnvironmentValues {
    /// Set by `PressablePlainButtonStyle` so a label can draw its own pressed face.
    var isPressed: Bool {
        get { self[PressedKey.self] }
        set { self[PressedKey.self] = newValue }
    }
}

/// `.plain` button that forwards `configuration.isPressed` into the label's
/// environment, for labels that draw a custom pressed overlay themselves.
private struct PressablePlainButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .environment(\.isPressed, configuration.isPressed)
    }
}

// MARK: - SidebarIconCustomizationSheet

/// A sheet that allows customizing the sidebar icon for a workspace, worktree, or app default.
struct SidebarIconCustomizationSheet: View {
    let request: SidebarIconCustomizationRequest
    @Environment(WorkspaceStore.self) private var store
    @Environment(ThemeManager.self) private var theme
    @Environment(\.dismiss) private var dismiss
    @State private var icon = SidebarItemIcon(symbolName: "arrow.triangle.branch", palette: .blue)

    private var title: String {
        store.sidebarIconRequestTitle(request)
    }

    var body: some View {
        TreemuxSheetContainer(title: "Customize Sidebar Icon") {
            VStack(alignment: .leading, spacing: Spacing.p12) {
                Text(title)
                    .font(DesignFonts.callout)
                    .foregroundStyle(theme.textSecondary)

                SidebarIconEditorCard(icon: $icon, randomizer: randomizer)
                    .background(
                        theme.raisedColor,
                        in: RoundedRectangle(cornerRadius: Radius.lg, style: .continuous)
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: Radius.lg, style: .continuous)
                            .strokeBorder(theme.hairlineColor, lineWidth: 1)
                    )
            }
        } footer: {
            Button("Reset") {
                store.resetSidebarIcon(for: request.target)
                dismiss()
            }
            .buttonStyle(.treemux(.ghost, size: .large))
            Spacer()
            Button("Cancel") {
                dismiss()
            }
            .keyboardShortcut(.cancelAction)
            .buttonStyle(.treemux(.secondary, size: .large))
            Button("Save") {
                store.updateSidebarIcon(icon, for: request.target)
                dismiss()
            }
            .keyboardShortcut(.defaultAction)
            .buttonStyle(.treemux(.primary, size: .large))
        }
        .frame(width: 496)
        .task {
            icon = store.sidebarIconSelection(for: request.target)
        }
    }

    private var randomizer: () -> SidebarItemIcon {
        switch request.target {
        case .workspace(let workspaceID):
            if store.workspaces.first(where: { $0.id == workspaceID })?.kind == .repository {
                return SidebarItemIcon.randomRepository
            }
            return SidebarItemIcon.random
        case .worktree:
            return SidebarItemIcon.randomRepository
        case .appDefaultLocalTerminal:
            return SidebarItemIcon.random
        }
    }
}
