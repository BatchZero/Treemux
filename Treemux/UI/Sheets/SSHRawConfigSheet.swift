//
//  SSHRawConfigSheet.swift
//  Treemux
//

import SwiftUI

/// Advanced raw-text editor for the primary SSH config file. Saves atomically
/// via the shared writer (same fidelity / permission guarantees).
struct SSHRawConfigSheet: View {
    @Environment(ThemeManager.self) private var theme
    let path: String                 // expanded absolute path
    @Environment(\.dismiss) private var dismiss

    @State private var text: String = ""
    @State private var errorMessage: String?

    private var editorShape: RoundedRectangle {
        RoundedRectangle(cornerRadius: Radius.md, style: .continuous)
    }

    var body: some View {
        TreemuxSheetContainer(title: "Edit Raw Config File") {
            VStack(alignment: .leading, spacing: Spacing.p12) {
                Text(path)
                    .font(DesignFonts.dataMeta)
                    .foregroundStyle(theme.textSecondary)
                    .lineLimit(1)
                    .truncationMode(.middle)

                TextEditor(text: $text)
                    .font(DesignFonts.dataBody)
                    .scrollContentBackground(.hidden)
                    .focusEffectDisabled()
                    .padding(Spacing.p8)
                    .background(theme.raisedColor, in: editorShape)
                    .overlay(
                        editorShape.strokeBorder(theme.borderStrongColor, lineWidth: 1)
                    )

                if let errorMessage {
                    TreemuxInlineBanner(severity: .danger, verbatim: errorMessage, rounded: true)
                }
            }
        } footer: {
            Spacer()
            Button("Cancel") { dismiss() }
                .keyboardShortcut(.cancelAction)
                .buttonStyle(.treemux(.secondary, size: .large))
            Button("Save") { save() }
                .keyboardShortcut(.defaultAction)
                .buttonStyle(.treemux(.primary, size: .large))
        }
        .frame(width: 620, height: 490)
        .task { load() }
    }

    private func load() {
        text = (try? String(contentsOfFile: path, encoding: .utf8)) ?? ""
    }

    private func save() {
        do {
            try SSHConfigRawWriter.write(text, to: path)
            dismiss()
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}
