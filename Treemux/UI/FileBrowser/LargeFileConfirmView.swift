//
//  LargeFileConfirmView.swift
//  Treemux

import SwiftUI

/// Inline confirm state shown in the viewer pane before a large file is loaded.
struct LargeFileConfirmView: View {
    let path: String
    let sizeBytes: Int64
    let onConfirm: () -> Void
    let onCancel: () -> Void
    @Environment(ThemeManager.self) private var theme

    private var sizeMB: String {
        String(format: "%.1f", Double(sizeBytes) / (1024 * 1024))
    }

    var body: some View {
        VStack(spacing: Spacing.p16) {
            VStack(spacing: Spacing.p12) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(DesignFonts.emptyGlyph)
                    .foregroundStyle(theme.warningColor)
                Text(LocalizedStringKey("Large File"))
                    .font(DesignFonts.pageTitle)
                    .tracking(DesignFonts.pageTitleTracking)
                Text("\(URL(fileURLWithPath: path).lastPathComponent) — \(sizeMB) MB")
                    .font(DesignFonts.callout)
                    .foregroundStyle(theme.textSecondary)
            }

            HStack(spacing: Spacing.p8) {
                Button(LocalizedStringKey("Cancel"), action: onCancel)
                    .keyboardShortcut(.cancelAction)
                    .buttonStyle(.secondary)
                Button(LocalizedStringKey("Open Anyway"), action: onConfirm)
                    .keyboardShortcut(.defaultAction)
                    .buttonStyle(.primary)
            }
        }
        .padding(Spacing.p32)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
