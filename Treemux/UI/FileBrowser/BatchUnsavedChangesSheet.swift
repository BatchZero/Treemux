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
        VStack(alignment: .leading, spacing: 0) {
            // Header
            VStack(alignment: .leading, spacing: Spacing.p4) {
                Text("Unsaved Changes")
                    .font(DesignFonts.pageTitle)
                    .tracking(DesignFonts.pageTitleTracking)
                Text(String.localizedStringWithFormat(
                    String(localized: "%lld files have unsaved changes:", bundle: L10n.bundle),
                    dirtyRelativePaths.count))
                    .font(DesignFonts.callout)
                    .foregroundStyle(theme.textSecondary)
            }
            .padding(.horizontal, Spacing.p24)
            .padding(.top, Spacing.p20)
            .padding(.bottom, Spacing.p12)

            // File list: one 24pt mono row per path, middle-truncated so the
            // file name survives long prefixes.
            ScrollView {
                VStack(alignment: .leading, spacing: Spacing.p4) {
                    ForEach(dirtyRelativePaths, id: \.self) { path in
                        HStack(spacing: Spacing.p8) {
                            Image(systemName: "doc")
                                .font(DesignFonts.glyph(12))
                                .foregroundStyle(theme.textMuted)
                            Text(path)
                                .font(DesignFonts.dataRow)
                                .lineLimit(1)
                                .truncationMode(.middle)
                        }
                        .frame(height: 24)
                    }
                }
                .padding(Spacing.p12)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .background(theme.controlColor, in: listShape)
            .frame(minHeight: 80, maxHeight: 240)
            .padding(.horizontal, Spacing.p24)

            // Footer
            HStack(spacing: Spacing.p8) {
                // Esc (and SheetDismisser before an update relaunch) must run
                // onCancel; SwiftUI's default Esc dismissal would leave the
                // tab-close queue marked as in progress.
                Button(LocalizedStringKey("Cancel")) { onCancel() }
                    .keyboardShortcut(.cancelAction)
                    .buttonStyle(.treemux(.secondary, size: .large))
                Spacer()
                Button(LocalizedStringKey("Don't Save")) { onDiscardAll() }
                    .buttonStyle(.treemux(.secondary, size: .large))
                Button(LocalizedStringKey("Save All")) { onSaveAll() }
                    .keyboardShortcut(.defaultAction)
                    .buttonStyle(.treemux(.primary, size: .large))
            }
            .padding(.horizontal, Spacing.p24)
            .padding(.top, Spacing.p16)
            .padding(.bottom, Spacing.p20)
        }
        .frame(width: 420)
    }
}
