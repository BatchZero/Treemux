//
//  BatchUnsavedChangesSheet.swift
//  Treemux
//
//  Presented by WorkspaceTabContainerView when the user closes a file-browser
//  outer tab that has 2+ sub-tabs with unsaved edits. Lists the dirty files
//  by their root-relative path and offers Save All / Don't Save / Cancel.
//

import SwiftUI

struct BatchUnsavedChangesSheet: View {
    @Environment(ThemeManager.self) private var theme
    let dirtyRelativePaths: [String]
    let onSaveAll: () -> Void
    let onDiscardAll: () -> Void
    let onCancel: () -> Void

    private var listShape: RoundedRectangle {
        RoundedRectangle(cornerRadius: Radius.md, style: .continuous)
    }

    var body: some View {
        TreemuxSheetContainer(title: "Unsaved Changes") {
            VStack(alignment: .leading, spacing: Spacing.p12) {
                Text(String.localizedStringWithFormat(
                    String(localized: "%lld files have unsaved changes:", bundle: L10n.bundle),
                    dirtyRelativePaths.count))
                    .font(DesignFonts.callout)
                    .foregroundStyle(theme.textSecondary)

                ScrollView {
                    VStack(alignment: .leading, spacing: Spacing.p4) {
                        ForEach(dirtyRelativePaths, id: \.self) { path in
                            HStack(spacing: Spacing.p8) {
                                Image(systemName: "doc")
                                    .font(DesignFonts.glyph(12))
                                    .foregroundStyle(theme.textMuted)
                                Text(path)
                                    .font(DesignFonts.dataRow)
                                    .foregroundStyle(theme.textPrimary)
                                    .lineLimit(1)
                                    .truncationMode(.middle)
                            }
                            .frame(height: 24)
                        }
                    }
                    .padding(Spacing.p12)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .background(theme.raisedColor, in: listShape)
                .overlay(listShape.strokeBorder(theme.hairlineColor, lineWidth: 1))
                .frame(minHeight: 80, maxHeight: 240)
            }
        } footer: {
            Button(LocalizedStringKey("Cancel")) { onCancel() }
                .keyboardShortcut(.cancelAction)
                .buttonStyle(.treemux(.secondary, size: .large))
            Spacer()
            Button(LocalizedStringKey("Don't Save")) { onDiscardAll() }
                .buttonStyle(.treemux(.destructive, size: .large))
            Button(LocalizedStringKey("Save All")) { onSaveAll() }
                .keyboardShortcut(.defaultAction)
                .buttonStyle(.treemux(.primary, size: .large))
        }
        .frame(width: 440)
    }
}
