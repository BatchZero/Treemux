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
                .hairline(.top)
                .hairline(.bottom)
            directoryContent
            bottomBar
                .hairline(.top)
        }
        .frame(width: 480, height: 420)
        .task {
            await viewModel.connect()
        }
        .onDisappear {
            Task { await viewModel.disconnect() }
        }
    }

    // MARK: - Title Bar

    private var titleBar: some View {
        HStack {
            Text("Select Remote Directory")
                .font(DesignFonts.dialogTitle)
                .tracking(DesignFonts.dialogTitleTracking)
            Spacer()
        }
        .padding(.horizontal, Spacing.p24)
        .padding(.vertical, Spacing.p12)
    }

    // MARK: - Path Bar

    private var pathBar: some View {
        HStack(spacing: Spacing.p8) {
            Image(systemName: "folder")
                .foregroundStyle(theme.textSecondary)
            TextField("/path/to/directory", text: $viewModel.pathBarText)
                .textFieldStyle(.roundedBorder)
                .onSubmit {
                    Task { await viewModel.navigateTo(path: viewModel.pathBarText) }
                }
        }
        .padding(.horizontal, Spacing.p24)
        .padding(.vertical, Spacing.p12)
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

    private var passwordPromptView: some View {
        VStack(spacing: Spacing.p12) {
            Image(systemName: "lock.shield")
                .font(DesignFonts.glyph(24, weight: .regular))
                .foregroundStyle(theme.textSecondary)
            Text("Password Required")
                .font(DesignFonts.sectionTitle)
            Text("Key-based authentication failed. Enter password to connect.")
                .font(DesignFonts.caption)
                .foregroundStyle(theme.textSecondary)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 40)

            SecureField("Password", text: $viewModel.password)
                .textFieldStyle(.roundedBorder)
                .frame(width: 240)
                .onSubmit {
                    Task { await viewModel.connectWithPassword() }
                }

            Button("Connect") {
                Task { await viewModel.connectWithPassword() }
            }
            .keyboardShortcut(.defaultAction)
            .disabled(viewModel.password.isEmpty)
            .buttonStyle(.primary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func errorView(_ error: String) -> some View {
        VStack(spacing: Spacing.p12) {
            Image(systemName: "exclamationmark.triangle")
                .font(DesignFonts.glyph(24, weight: .regular))
                .foregroundStyle(theme.textSecondary)
            Text(error)
                .font(DesignFonts.callout)
                .foregroundStyle(theme.textSecondary)
                .multilineTextAlignment(.center)
                .padding(.horizontal, Spacing.p20)
            Button("Retry") {
                Task { await viewModel.connect() }
            }
            .buttonStyle(.secondary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var emptyView: some View {
        Text("No directories found")
            .font(DesignFonts.callout)
            .foregroundStyle(theme.textSecondary)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var directoryTree: some View {
        List(viewModel.rootNodes) { node in
            DirectoryNodeRow(
                node: node,
                selectedPath: $viewModel.selectedPath,
                accentColor: theme.accentColor,
                selectedColor: theme.selectedColor,
                dangerColor: theme.dangerColor,
                secondaryTextColor: theme.textSecondary,
                expandAction: { n in
                    Task { await viewModel.expandNode(n) }
                }
            )
        }
        .listStyle(.sidebar)
    }

    // MARK: - Bottom Bar

    private var bottomBar: some View {
        HStack(spacing: Spacing.p8) {
            if let selected = viewModel.selectedPath {
                Image(systemName: "folder.fill")
                    .font(DesignFonts.chromeCaption)
                    .foregroundStyle(theme.textSecondary)
                Text(selected)
                    .font(DesignFonts.chromeStrong)
                    .foregroundStyle(theme.textSecondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            } else {
                Text("No directory selected")
                    .font(DesignFonts.chromeStrong)
                    .foregroundStyle(theme.textSecondary)
            }

            Spacer()

            Button("Cancel") {
                dismiss()
            }
            .keyboardShortcut(.cancelAction)
            .buttonStyle(.secondary)

            Button("Open") {
                if let path = viewModel.selectedPath {
                    onSelect(path)
                    dismiss()
                }
            }
            .keyboardShortcut(.defaultAction)
            .disabled(viewModel.selectedPath == nil)
            .buttonStyle(.primary)
        }
        .padding(.horizontal, Spacing.p24)
        .padding(.vertical, Spacing.p12)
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
    /// Themed danger tint for per-node error markers, injected like
    /// `accentColor`.
    let dangerColor: Color
    /// Themed secondary text, injected like `accentColor`.
    let secondaryTextColor: Color
    let expandAction: (DirectoryNode) -> Void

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
                HStack(spacing: 6) {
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
                    dangerColor: dangerColor,
                    secondaryTextColor: secondaryTextColor,
                    expandAction: expandAction
                )
            }
        }
    }

    private var nodeLabel: some View {
        HStack(spacing: 6) {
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
        .padding(.vertical, Spacing.p2)
        .padding(.horizontal, Spacing.p4)
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
        .background(
            RoundedRectangle(cornerRadius: Radius.xs, style: .continuous)
                .fill(isSelected ? selectedColor : Color.clear)
        )
        .onTapGesture {
            selectedPath = node.path
        }
    }
}
