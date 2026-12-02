//
//  TreemuxEmptyState.swift
//  Treemux
//

import SwiftUI

/// Shared empty-state layout: oversized muted glyph, title, optional
/// description and an optional hero call-to-action. Used by the main window's
/// "no project" detail, the detached windows and the empty tab state so every
/// blank surface reads the same instead of falling back to the system
/// `ContentUnavailableView` gray.
///
/// `Footer` is an optional view below the action (the empty tab state uses it
/// for its keyboard hint); callers that need none use the
/// `Footer == EmptyView` initializer.
struct TreemuxEmptyState<Footer: View>: View {
    /// Hero call-to-action: localized button title plus its handler.
    typealias Action = (title: LocalizedStringKey, handler: () -> Void)

    let title: LocalizedStringKey
    let systemImage: String
    let description: LocalizedStringKey?
    let action: Action?
    let footer: Footer

    @Environment(ThemeManager.self) private var theme

    init(
        title: LocalizedStringKey,
        systemImage: String,
        description: LocalizedStringKey? = nil,
        action: Action? = nil,
        @ViewBuilder footer: () -> Footer
    ) {
        self.title = title
        self.systemImage = systemImage
        self.description = description
        self.action = action
        self.footer = footer()
    }

    var body: some View {
        VStack(spacing: Spacing.p16) {
            Image(systemName: systemImage)
                .font(DesignFonts.emptyGlyph)
                .foregroundStyle(theme.textMuted)

            Text(title)
                .font(DesignFonts.emptyTitle)
                .foregroundStyle(theme.textPrimary)

            if let description {
                Text(description)
                    .font(DesignFonts.body)
                    .foregroundStyle(theme.textSecondary)
                    .multilineTextAlignment(.center)
            }

            if let action {
                Button(action.title, action: action.handler)
                    .buttonStyle(.hero)
            }

            footer
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(Spacing.p32)
    }
}

extension TreemuxEmptyState where Footer == EmptyView {
    init(
        title: LocalizedStringKey,
        systemImage: String,
        description: LocalizedStringKey? = nil,
        action: Action? = nil
    ) {
        self.init(
            title: title,
            systemImage: systemImage,
            description: description,
            action: action
        ) {
            EmptyView()
        }
    }
}
