//
//  RemoteDirectoryBrowser.swift
//  Treemux
//

import SwiftUI

/// Sheet that displays a tree-style remote directory browser via SFTP.
struct RemoteDirectoryBrowser: View {
    @Environment(ThemeManager.self) private var theme
    @Environment(\.dismiss) private var dismiss
    @State private var viewModel: RemoteDirectoryBrowserViewModel

    /// Callback to pass selected path back to the caller.
    let onSelect: (String) -> Void

    init(sshTarget: SSHTarget, onSelect: @escaping (String) -> Void) {
        _viewModel = State(
            initialValue: RemoteDirectoryBrowserViewModel(sshTarget: sshTarget)
        )
        self.onSelect = onSelect
    }

    var body: some View {
        TreemuxSheetContainer(title: "Select Remote Directory") {
            VStack(spacing: Spacing.p12) {
                pathBar
                directoryContent
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(
                        theme.raisedColor,
                        in: RoundedRectangle(cornerRadius: Radius.md, style: .continuous)
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: Radius.md, style: .continuous)
                            .strokeBorder(theme.hairlineColor, lineWidth: 1)
                    )
                    .clipShape(RoundedRectangle(cornerRadius: Radius.md, style: .continuous))
            }
        } footer: {
            Spacer()
            Button("Cancel") {
                dismiss()
            }
            .keyboardShortcut(.cancelAction)
            .buttonStyle(.treemux(.secondary, size: .large))

            footerPrimary
        }
        .frame(width: 500, height: 440)
        .task {
            await viewModel.connect()
        }
        .onDisappear {
            Task { await viewModel.disconnect() }
        }
    }

    // MARK: - Path Bar

    /// Disabled until a session is open: typing a path while the connection
    /// is still being established (or waiting for a password) would raise a
    /// connection error that hides the password prompt.
    private var pathBar: some View {
        HStack(spacing: Spacing.p8) {
            Image(systemName: "folder")
                .font(DesignFonts.glyph(13, weight: .regular))
                .foregroundStyle(theme.textSecondary)
            TextField("/path/to/directory", text: $viewModel.pathBarText)
                .font(DesignFonts.dataRow)
                .treemuxField()
                .onSubmit {
                    Task { await viewModel.navigateTo(path: viewModel.pathBarText) }
                }
        }
        .disabled(!viewModel.isConnected)
    }

    // MARK: - Directory Content

    @ViewBuilder
    private var directoryContent: some View {
        if viewModel.isConnecting {
            connectingView
        } else if viewModel.needsPassword {
            passwordPromptView
        } else if let error = viewModel.connectionError {
            errorView(error)
        } else if viewModel.rootNodes.isEmpty {
            emptyView
        } else {
            directoryTree
        }
    }

    private var connectingView: some View {
        VStack(spacing: Spacing.p8) {
            ProgressView()
                .controlSize(.small)
            Text("Connecting…")
                .font(DesignFonts.callout)
                .foregroundStyle(theme.textSecondary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    /// The password is submitted from the footer's "Connect" button (or
    /// Return in the field), so there is a single primary action per state.
    private var passwordPromptView: some View {
        VStack(spacing: Spacing.p12) {
            Image(systemName: "lock.shield")
                .font(DesignFonts.glyph(24, weight: .regular))
                .foregroundStyle(theme.textSecondary)
            Text("Password Required")
                .font(DesignFonts.sectionTitle)
            Text("Key-based authentication failed. Enter password to connect.")
                .font(DesignFonts.callout)
                .foregroundStyle(theme.textSecondary)
                .multilineTextAlignment(.center)
                .padding(.horizontal, Spacing.p48)

            SecureField("Password", text: $viewModel.password)
                .treemuxField()
                .frame(width: 240)
                .onSubmit {
                    Task { await viewModel.connectWithPassword() }
                }

            // A rejected password leaves an error behind while the prompt
            // stays up; surface it instead of silently re-prompting.
            if let error = viewModel.connectionError {
                Text(error)
                    .font(DesignFonts.callout)
                    .foregroundStyle(theme.dangerColor)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, Spacing.p20)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    /// Retry lives in the footer; the inline copy only explains the failure.
    private func errorView(_ error: String) -> some View {
        VStack(spacing: Spacing.p12) {
            Image(systemName: "exclamationmark.triangle")
                .font(DesignFonts.glyph(24, weight: .regular))
                .foregroundStyle(theme.warningColor)
            Text(error)
                .font(DesignFonts.callout)
                .foregroundStyle(theme.dangerColor)
                .multilineTextAlignment(.center)
                .padding(.horizontal, Spacing.p20)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var emptyView: some View {
        TreemuxEmptyState(title: "No directories found", systemImage: "tray")
    }

    private var directoryTree: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: Spacing.p2) {
                ForEach(viewModel.rootNodes) { node in
                    DirectoryNodeRow(
                        node: node,
                        depth: 0,
                        selectedPath: $viewModel.selectedPath,
                        accentColor: theme.accentColor,
                        selectedColor: theme.selectedColor,
                        hoverColor: theme.hoverColor,
                        dangerColor: theme.dangerColor,
                        primaryTextColor: theme.textPrimary,
                        secondaryTextColor: theme.textSecondary,
                        mutedTextColor: theme.textMuted,
                        hairlineColor: theme.hairlineColor,
                        expandAction: { n in
                            Task { await viewModel.expandNode(n) }
                        }
                    )
                }
            }
            .padding(Spacing.p8)
        }
        .background(theme.raisedColor)
    }

    // MARK: - Footer Primary Action

    private enum FooterPrimaryAction {
        case connect, retry, open
    }

    /// Mirrors the content area's state precedence (password before error) so
    /// the default button always acts on what the user is looking at.
    private var footerPrimaryAction: FooterPrimaryAction {
        if viewModel.needsPassword { return .connect }
        if viewModel.connectionError != nil { return .retry }
        return .open
    }

    @ViewBuilder
    private var footerPrimary: some View {
        switch footerPrimaryAction {
        case .connect:
            Button("Connect") {
                Task { await viewModel.connectWithPassword() }
            }
            .keyboardShortcut(.defaultAction)
            .disabled(viewModel.password.isEmpty || viewModel.isConnecting)
            .buttonStyle(.treemux(.primary, size: .large))
        case .retry:
            Button("Retry") {
                Task { await viewModel.connect() }
            }
            .keyboardShortcut(.defaultAction)
            .disabled(viewModel.isConnecting)
            .buttonStyle(.treemux(.primary, size: .large))
        case .open:
            Button("Open") {
                if let path = viewModel.selectedPath {
                    onSelect(path)
                    dismiss()
                }
            }
            .keyboardShortcut(.defaultAction)
            .disabled(viewModel.selectedPath == nil || viewModel.isConnecting)
            .buttonStyle(.treemux(.primary, size: .large))
        }
    }
}

// MARK: - Directory Node Row

/// Recursive row for a single directory node in the tree. Draws its own
/// animated disclosure chevron and unified hover/selection highlight instead of
/// relying on system `DisclosureGroup` margins.
struct DirectoryNodeRow: View {
    let node: DirectoryNode
    var depth: Int = 0
    @Binding var selectedPath: String?
    let accentColor: Color
    let selectedColor: Color
    let hoverColor: Color
    let dangerColor: Color
    var primaryTextColor: Color = .primary
    let secondaryTextColor: Color
    var mutedTextColor: Color = .secondary
    var hairlineColor: Color = .clear
    let expandAction: (DirectoryNode) -> Void

    @State private var isHovered = false

    private var isSelected: Bool {
        selectedPath == node.path
    }

    private func toggleExpand() {
        let next = !node.isExpanded
        withAnimation(Motion.snappy) {
            node.isExpanded = next
        }
        if next && node.children == nil {
            expandAction(node)
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.p2) {
            nodeLabel

            if node.isExpanded {
                if node.isLoading {
                    HStack(spacing: Spacing.p8) {
                        ProgressView()
                            .controlSize(.mini)
                        Text("Loading…")
                            .font(DesignFonts.caption)
                            .foregroundStyle(secondaryTextColor)
                    }
                    .padding(.leading, CGFloat(depth + 1) * Spacing.p16 + Spacing.p24)
                    .padding(.vertical, Spacing.p4)
                } else if let children = node.children {
                    childContent(children)
                }
            }
        }
    }

    @ViewBuilder
    private func childContent(_ children: [DirectoryNode]) -> some View {
        if children.isEmpty {
            Text("Empty directory")
                .font(DesignFonts.caption)
                .foregroundStyle(secondaryTextColor)
                .padding(.leading, CGFloat(depth + 1) * Spacing.p16 + Spacing.p24)
                .padding(.vertical, Spacing.p4)
        } else {
            ForEach(children) { child in
                DirectoryNodeRow(
                    node: child,
                    depth: depth + 1,
                    selectedPath: $selectedPath,
                    accentColor: accentColor,
                    selectedColor: selectedColor,
                    hoverColor: hoverColor,
                    dangerColor: dangerColor,
                    primaryTextColor: primaryTextColor,
                    secondaryTextColor: secondaryTextColor,
                    mutedTextColor: mutedTextColor,
                    hairlineColor: hairlineColor,
                    expandAction: expandAction
                )
            }
        }
    }

    private var nodeLabel: some View {
        let face = RoundedRectangle(cornerRadius: Radius.sm, style: .continuous)
        return HStack(spacing: Spacing.p4) {
            if depth > 0 {
                HStack(spacing: 0) {
                    ForEach(0..<depth, id: \.self) { _ in
                        HStack(spacing: 0) {
                            Spacer().frame(width: Spacing.p8)
                            Rectangle()
                                .fill(hairlineColor)
                                .frame(width: 1, height: 18)
                            Spacer().frame(width: Spacing.p8)
                        }
                    }
                }
            }

            Button(action: toggleExpand) {
                Image(systemName: "chevron.right")
                    .font(DesignFonts.glyph(10, weight: .semibold))
                    .foregroundStyle(mutedTextColor)
                    .rotationEffect(.degrees(node.isExpanded ? 90 : 0))
                    .animation(Motion.snappy, value: node.isExpanded)
                    .frame(width: 18, height: 18)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            Image(systemName: "folder.fill")
                .foregroundStyle(accentColor)
                .font(DesignFonts.glyph(13, weight: .regular))
                .padding(.trailing, Spacing.p4)

            Text(node.name)
                .font(isSelected ? DesignFonts.body.weight(.medium) : DesignFonts.body)
                .foregroundStyle(primaryTextColor)
                .lineLimit(1)
                .truncationMode(.tail)

            Spacer(minLength: Spacing.p8)

            if let error = node.error {
                Image(systemName: "exclamationmark.circle.fill")
                    .foregroundStyle(dangerColor)
                    .font(DesignFonts.glyph(11, weight: .regular))
                    .help(error)
            }
        }
        .padding(.vertical, Spacing.p4)
        .padding(.horizontal, Spacing.p8)
        .frame(maxWidth: .infinity, minHeight: 28, alignment: .leading)
        .contentShape(face)
        .background(
            ZStack {
                face
                    .fill(hoverColor)
                    .opacity(isHovered && !isSelected ? 1 : 0)
                    .animation(Motion.hoverAnimation(isHovered), value: isHovered)
                face
                    .fill(selectedColor)
                    .opacity(isSelected ? 1 : 0)
                    .animation(Motion.hover, value: isSelected)
            }
        )
        .onHover { isHovered = $0 }
        .onTapGesture(count: 2) {
            selectedPath = node.path
            toggleExpand()
        }
        .onTapGesture(count: 1) {
            selectedPath = node.path
        }
    }
}
