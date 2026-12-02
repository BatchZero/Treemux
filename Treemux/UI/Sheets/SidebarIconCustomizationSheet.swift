//
//  SidebarIconCustomizationSheet.swift
//  Treemux
//

import SwiftUI

// MARK: - SidebarIconEditorCard

/// A reusable card that lets the user pick a symbol, palette, and fill style for a sidebar icon.
struct SidebarIconEditorCard: View {
    @Environment(ThemeManager.self) private var theme
    let title: LocalizedStringKey
    let subtitle: LocalizedStringKey?
    @Binding var icon: SidebarItemIcon
    var randomizer: () -> SidebarItemIcon = SidebarItemIcon.random

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.p12) {
            // Row 1: Icon preview + title + Random button
            HStack(alignment: .center, spacing: Spacing.p12) {
                SidebarItemIconView(icon: icon, size: 26)
                VStack(alignment: .leading, spacing: Spacing.p4) {
                    Text(title)
                        .font(DesignFonts.sectionTitle)
                    if let subtitle {
                        Text(subtitle)
                            .font(DesignFonts.caption)
                            .foregroundStyle(theme.textSecondary)
                    }
                }
                Spacer()
                Button("Random") { icon = randomizer() }
                    .buttonStyle(.secondary)
            }

            // Row 2: Symbol picker dropdown
            Picker("Symbol", selection: $icon.symbolName) {
                ForEach(SidebarIconCatalog.symbols, id: \.systemName) { symbol in
                    Label(LocalizedStringKey(symbol.title), systemImage: symbol.systemName).tag(symbol.systemName)
                }
            }

            // Row 3: Fill style segmented control
            Picker("Style", selection: $icon.fillStyle) {
                ForEach(SidebarIconFillStyle.allCases) { style in
                    Text(LocalizedStringKey(style.title)).tag(style)
                }
            }
            .pickerStyle(.segmented)

            // Row 4: Palette grid
            VStack(alignment: .leading, spacing: Spacing.p8) {
                Text("Palette")
                    .font(DesignFonts.chromeStrong)
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 34), spacing: Spacing.p8)], spacing: Spacing.p8) {
                    ForEach(SidebarIconPalette.allCases) { palette in
                        Button {
                            icon.palette = palette
                        } label: {
                            RoundedRectangle(cornerRadius: Radius.md, style: .continuous)
                                .fill(
                                    LinearGradient(
                                        colors: [palette.descriptor.gradientStart, palette.descriptor.gradientEnd],
                                        startPoint: .topLeading,
                                        endPoint: .bottomTrailing
                                    )
                                )
                                .overlay(
                                    RoundedRectangle(cornerRadius: Radius.md, style: .continuous)
                                        .stroke(
                                            icon.palette == palette ? theme.accentColor : palette.descriptor.border,
                                            lineWidth: icon.palette == palette ? 2 : 1
                                        )
                                )
                                .frame(width: 34, height: 24)
                        }
                        .buttonStyle(.plain)
                        .help(LocalizedStringKey(palette.title))
                    }
                }
            }
        }
        .padding(Spacing.p12)
        .background(theme.controlColor, in: RoundedRectangle(cornerRadius: Radius.lg, style: .continuous))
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
        VStack(alignment: .leading, spacing: Spacing.p16) {
            Text("Customize Sidebar Icon")
                .font(DesignFonts.dialogTitle)
                .tracking(DesignFonts.dialogTitleTracking)

            Text(title)
                .font(DesignFonts.chromeCaption)
                .foregroundStyle(theme.textSecondary)

            SidebarIconEditorCard(
                title: "Icon",
                subtitle: "Choose a symbol, palette, and fill treatment",
                icon: $icon,
                randomizer: randomizer
            )

            HStack {
                Spacer()
                Button("Reset") {
                    store.resetSidebarIcon(for: request.target)
                    dismiss()
                }
                .buttonStyle(.secondary)
                Button("Cancel") {
                    dismiss()
                }
                .buttonStyle(.secondary)
                Button("Save") {
                    store.updateSidebarIcon(icon, for: request.target)
                    dismiss()
                }
                .buttonStyle(.primary)
            }
        }
        .padding(Spacing.p24)
        .frame(width: 480)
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
