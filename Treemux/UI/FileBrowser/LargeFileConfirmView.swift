//
//  LargeFileConfirmView.swift
//  Treemux

import SwiftUI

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
        VStack(spacing: 12) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(DesignFonts.glyph(28, weight: .regular))
                .foregroundStyle(theme.warningColor)
            Text(LocalizedStringKey("Large File"))
                .font(.headline)
            Text("\(URL(fileURLWithPath: path).lastPathComponent) — \(sizeMB) MB")
                .foregroundStyle(theme.textSecondary)
            HStack {
                Button(LocalizedStringKey("Cancel"), action: onCancel)
                Button(LocalizedStringKey("Open Anyway"), action: onConfirm)
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(Spacing.p24)
    }
}
