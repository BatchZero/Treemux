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

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.p12) {
            Text(String.localizedStringWithFormat(
                String(localized: "%lld files have unsaved changes:", bundle: L10n.bundle),
                dirtyRelativePaths.count))
                .font(DesignFonts.dialogTitle)
                .tracking(DesignFonts.dialogTitleTracking)
            ScrollView {
                VStack(alignment: .leading, spacing: Spacing.p4) {
                    ForEach(dirtyRelativePaths, id: \.self) { p in
                        Text(p).font(DesignFonts.dataRow)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(minHeight: 80, maxHeight: 200)
            HStack {
                // Esc (and SheetDismisser before an update relaunch) must run
                // onCancel; SwiftUI's default Esc dismissal would leave the
                // tab-close queue marked as in progress.
                Button(LocalizedStringKey("Cancel")) { onCancel() }
                    .keyboardShortcut(.cancelAction)
                    .buttonStyle(.secondary)
                Spacer()
                Button(LocalizedStringKey("Don't Save")) { onDiscardAll() }
                    .buttonStyle(.secondary)
                Button(LocalizedStringKey("Save All")) { onSaveAll() }
                    .keyboardShortcut(.defaultAction)
                    .buttonStyle(.primary)
            }
        }
        .padding(Spacing.p24)
        .frame(width: 420)
    }
}
