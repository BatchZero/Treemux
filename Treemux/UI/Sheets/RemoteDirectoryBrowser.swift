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
        VStack(spacing: 0) {
            titleBar
            pathBar
                .hairline(.bottom)
            directoryContent
            bottomBar
                .hairline(.top)
        }
        .frame(width: 480, height: 420)
        // Theme surface behind the plain list (`scrollContentBackground` is
        // hidden) and the chrome, so the two never show a system band.
        .background(theme.raisedColor)
        .task {
            await viewModel.connect()
        }
        .onDisappear {
            Task { await viewModel.disconnect() }
        }
    }

    // MARK: - Title Bar

    private var titleBar: some View {
        Text("Select Remote Directory")
            .font(DesignFonts.pageTitle)
            .tracking(DesignFonts.pageTitleTracking)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, Spacing.p24)
            .padding(.top, Spacing.p20)
            .padding(.bottom, Spacing.p12)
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
        .padding(.horizontal, Spacing.p24)
        .padding(.bottom, Spacing.p12)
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
        List(viewModel.rootNodes) { node in
            DirectoryNodeRow(
                node: node,
                selectedPath: $viewModel.selectedPath,
                accentColor: theme.accentColor,
                selectedColor: theme.selectedColor,
                hoverColor: theme.hoverColor,
                dangerColor: theme.dangerColor,
                secondaryTextColor: theme.textSecondary,
                expandAction: { n in
                    Task { await viewModel.expandNode(n) }
                }
            )
            .listRowInsets(EdgeInsets(
                top: Spacing.p2, leading: Spacing.p12, bottom: Spacing.p2, trailing: Spacing.p12
            ))
            .listRowSeparator(.hidden)
            .listRowBackground(Color.clear)
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .background(theme.raisedColor)
    }

    // MARK: - Bottom Bar

    private var bottomBar: some View {
        HStack(spacing: Spacing.p8) {
            Spacer()
            Button("Cancel") {
                dismiss()
            }
            .keyboardShortcut(.cancelAction)
            .buttonStyle(.treemux(.secondary, size: .large))

            footerPrimary
        }
        .padding(.horizontal, Spacing.p24)
        .padding(.top, Spacing.p16)
        .padding(.bottom, Spacing.p20)
    }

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

/// Recursive row for a single directory node in the tree.
struct DirectoryNodeRow: View {
    let node: DirectoryNode
    @Binding var selectedPath: String?
    /// Folder tint, passed in from the parent that owns `ThemeManager` so this
    /// struct avoids an environment dependency while still using theme
    /// tokens. Required (no default): a default here would have to be a
    /// system color, which the theme cannot reach.
    let accentColor: Color
    /// Themed neutral `selected` fill for the row, injected like `accentColor`.
    /// Selection is never blue — accent is reserved for interactive signals.
    let selectedColor: Color
    /// Themed hover fill, injected like `accentColor`.
    let hoverColor: Color
    /// Themed danger tint for per-node error markers, injected like
    /// `accentColor`.
    let dangerColor: Color
    /// Themed secondary text, injected like `accentColor`.
    let secondaryTextColor: Color
    let expandAction: (DirectoryNode) -> Void

    @State private var isHovered = false

    private var isSelected: Bool {
        selectedPath == node.path
    }

    var body: some View {
        DisclosureGroup(
            isExpanded: Binding(
                get: { node.isExpanded },
                set: { newValue in
                    node.isExpanded = newValue
                    if newValue && node.children == nil {
                        expandAction(node)
                    }
                }
            )
        ) {
            if node.isLoading {
                HStack(spacing: Spacing.p8) {
                    ProgressView()
                        .controlSize(.mini)
                    Text("Loading…")
                        .font(DesignFonts.caption)
                        .foregroundStyle(secondaryTextColor)
                }
                .padding(.leading, Spacing.p4)
            } else if let children = node.children {
                childContent(children)
            }
        } label: {
            nodeLabel
        }
    }

    @ViewBuilder
    private func childContent(_ children: [DirectoryNode]) -> some View {
        if children.isEmpty {
            Text("Empty directory")
                .font(DesignFonts.caption)
                .foregroundStyle(secondaryTextColor)
                .padding(.leading, Spacing.p4)
        } else {
            ForEach(children) { child in
                DirectoryNodeRow(
                    node: child,
                    selectedPath: $selectedPath,
                    accentColor: accentColor,
                    selectedColor: selectedColor,
                    hoverColor: hoverColor,
                    dangerColor: dangerColor,
                    secondaryTextColor: secondaryTextColor,
                    expandAction: expandAction
                )
            }
        }
    }

    /// 24pt row: hover and selection faces are always rendered (`Radius.md`,
    /// continuous) and only their opacity animates.
    private var nodeLabel: some View {
        let face = RoundedRectangle(cornerRadius: Radius.md, style: .continuous)
        return HStack(spacing: Spacing.p8) {
            // Folder tint follows the theme accent (same role as
            // `ThemeManager.fileIconTint(.folder)`), via the injected color.
            Image(systemName: "folder.fill")
                .foregroundStyle(accentColor)
                .font(DesignFonts.glyph(13, weight: .regular))
            Text(node.name)
                .lineLimit(1)
                .font(DesignFonts.body)

            if let error = node.error {
                Image(systemName: "exclamationmark.circle.fill")
                    .foregroundStyle(dangerColor)
                    .font(DesignFonts.glyph(11, weight: .regular))
                    .help(error)
            }
        }
        .padding(.vertical, Spacing.p4)
        .padding(.horizontal, Spacing.p8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
        .background(
            face
                .fill(selectedColor)
                .opacity(isSelected ? 1 : 0)
        )
        .background(
            face
                .fill(hoverColor)
                .opacity(isHovered && !isSelected ? 1 : 0)
        )
        .animation(Motion.hover, value: isSelected)
        .animation(Motion.hoverAnimation(isHovered), value: isHovered)
        .onHover { isHovered = $0 }
        .onTapGesture {
            selectedPath = node.path
        }
    }
}
