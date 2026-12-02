//
//  BinaryInfoView.swift
//  Treemux

import SwiftUI

/// Inline info state shown in the viewer pane for a file detected as binary.
struct BinaryInfoView: View {
    let path: String
    let metadata: FileMetadata
    @Environment(ThemeManager.self) private var theme
    var body: some View {
        VStack(spacing: Spacing.p16) {
            VStack(spacing: Spacing.p12) {
                Image(systemName: "doc.zipper")
                    .font(DesignFonts.emptyGlyph)
                    .foregroundStyle(theme.textMuted)
                Text(LocalizedStringKey("Binary file"))
                    .font(DesignFonts.emptyTitle)
                    .foregroundStyle(theme.textPrimary)
            }

            VStack(alignment: .leading, spacing: Spacing.p8) {
                infoRow(Text(LocalizedStringKey("Path:"))) {
                    Text(path).lineLimit(1).truncationMode(.middle)
                }
                infoRow(Text(LocalizedStringKey("Size:"))) {
                    Text("\(metadata.sizeBytes) bytes")
                }
                if let m = metadata.modifiedAt {
                    infoRow(Text(LocalizedStringKey("Modified:"))) {
                        Text(m.formatted())
                    }
                }
            }

            Button(LocalizedStringKey("Reveal in Finder")) {
                let url = URL(fileURLWithPath: path)
                NSWorkspace.shared.activateFileViewerSelecting([url])
            }
            .buttonStyle(.secondary)
        }
        .padding(Spacing.p32)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    /// `callout` secondary label over a monospaced value row.
    private func infoRow<Value: View>(_ label: Text, @ViewBuilder value: () -> Value) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: Spacing.p8) {
            label
                .font(DesignFonts.callout)
                .foregroundStyle(theme.textSecondary)
            value()
                .font(DesignFonts.dataRow)
                .foregroundStyle(theme.textPrimary)
        }
    }
}
