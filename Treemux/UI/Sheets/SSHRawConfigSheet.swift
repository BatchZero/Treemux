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

    var body: some View {
        VStack(spacing: Spacing.p12) {
            Text("Edit Raw Config File")
                .font(DesignFonts.dialogTitle)
                .tracking(DesignFonts.dialogTitleTracking)
            Text(path).font(DesignFonts.chromeCaption).foregroundStyle(theme.textSecondary)

            TextEditor(text: $text)
                .font(.system(.body, design: .monospaced))   // intentional monospaced: data layer
                .frame(minWidth: 520, minHeight: 360)
                .border(theme.borderStrongColor)

            if let errorMessage {
                Text(errorMessage).font(DesignFonts.chromeCaption).foregroundStyle(theme.dangerColor)
            }

            HStack {
                Spacer()
                Button("Cancel") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                    .buttonStyle(.secondary)
                Button("Save") { save() }
                    .keyboardShortcut(.defaultAction)
                    .buttonStyle(.primary)
            }
        }
        .padding(Spacing.p24)
        .frame(width: 600, height: 480)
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
