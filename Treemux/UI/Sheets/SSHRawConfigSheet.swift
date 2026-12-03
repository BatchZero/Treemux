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
        VStack(spacing: 0) {
            // Header: title plus the file path as the subtitle (mono, it is data).
            VStack(alignment: .leading, spacing: Spacing.p4) {
                Text("Edit Raw Config File")
                    .font(DesignFonts.pageTitle)
                    .tracking(DesignFonts.pageTitleTracking)
                Text(path)
                    .font(DesignFonts.dataMeta)
                    .foregroundStyle(theme.textSecondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, Spacing.p24)
            .padding(.top, Spacing.p20)
            .padding(.bottom, Spacing.p12)

            // Editor on a raised, bordered surface instead of a square 1pt border.
            TextEditor(text: $text)
                .font(DesignFonts.dataBody)
                .focusEffectDisabled()
                .padding(Spacing.p8)
                .background(theme.raisedColor, in: editorShape)
                .overlay(
                    editorShape.strokeBorder(theme.borderStrongColor, lineWidth: 1)
                )
                .padding(.horizontal, Spacing.p24)

            if let errorMessage {
                Text(errorMessage)
                    .font(DesignFonts.callout)
                    .foregroundStyle(theme.dangerColor)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, Spacing.p24)
                    .padding(.top, Spacing.p8)
            }

            // Footer
            HStack(spacing: Spacing.p8) {
                Spacer()
                Button("Cancel") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                    .buttonStyle(.treemux(.secondary, size: .large))
                Button("Save") { save() }
                    .keyboardShortcut(.defaultAction)
                    .buttonStyle(.treemux(.primary, size: .large))
            }
            .padding(.horizontal, Spacing.p24)
            .padding(.top, Spacing.p16)
            .padding(.bottom, Spacing.p20)
        }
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
