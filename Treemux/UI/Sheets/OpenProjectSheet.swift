//
//  OpenProjectSheet.swift
//  Treemux
//

import SwiftUI

/// Two-mode dialog for opening a project: local folder or remote SSH server.
struct OpenProjectSheet: View {
    @Environment(WorkspaceStore.self) private var store
    @Environment(ThemeManager.self) private var theme
    @Environment(LanguageManager.self) private var languageManager
    @Environment(\.dismiss) private var dismiss

    enum ProjectMode: String, CaseIterable {
        case local
        case remote
    }

    @State private var mode: ProjectMode = .local

    // Local mode state
    @State private var localPath: URL?

    // Remote mode state
    @State private var sshTargets: [SSHTarget] = []
    @State private var selectedTargetIndex: Int = 0
    @State private var remotePath: String = ""
    @State private var isLoadingTargets = false
    @State private var showRemoteBrowser = false
    @State private var managedEntries: [ManagedSSHEntry] = []
    @State private var serverEditMode: SSHServerEditSheet.Mode?

    var body: some View {
        VStack(spacing: 0) {
            // Header
            VStack(alignment: .leading, spacing: Spacing.p4) {
                Text("Open Project")
                    .font(DesignFonts.pageTitle)
                    .tracking(DesignFonts.pageTitleTracking)
                Text("Open a directory as a project.")
                    .font(DesignFonts.callout)
                    .foregroundStyle(theme.textSecondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, Spacing.p24)
            .padding(.top, Spacing.p20)
            .padding(.bottom, Spacing.p12)

            // Content: one leading-aligned column on the header's left edge
            // (the 24pt inset); fields fill the column so nothing floats in
            // the middle of the sheet.
            VStack(alignment: .leading, spacing: Spacing.p16) {
                Picker("", selection: $mode) {
                    Text("Local Project").tag(ProjectMode.local)
                    Text("Remote Server").tag(ProjectMode.remote)
                }
                .pickerStyle(.segmented)
                .fixedSize()

                if mode == .local {
                    localModeView
                } else {
                    remoteModeView
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, Spacing.p24)

            // Footer
            HStack(spacing: Spacing.p8) {
                Spacer()
                Button("Cancel") {
                    dismiss()
                }
                .keyboardShortcut(.cancelAction)
                .buttonStyle(.treemux(.secondary, size: .large))

                Button("Open") {
                    openProject()
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
                .disabled(!canOpen)
                .buttonStyle(.treemux(.primary, size: .large))
            }
            .padding(.horizontal, Spacing.p24)
            .padding(.top, Spacing.p16)
            .padding(.bottom, Spacing.p20)
        }
        .frame(width: 420)
        .task {
            await loadSSHTargets()
        }
    }

    // MARK: - Local Mode

    private var localModeView: some View {
        VStack(alignment: .leading, spacing: Spacing.p4) {
            Text("Choose a local folder")
                .font(DesignFonts.caption)
                .foregroundStyle(theme.textSecondary)

            HStack(spacing: Spacing.p8) {
                // Read-only path on the same field surface as the remote path,
                // filling the column up to the button.
                Text(localPath?.path ?? String(localized: "No folder selected", bundle: L10n.bundle))
                    .font(DesignFonts.dataRow)
                    .foregroundStyle(localPath == nil ? theme.textSecondary : theme.textPrimary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .treemuxField()
                Button("Choose…") {
                    chooseLocalFolder()
                }
                .buttonStyle(.ghost)
            }
        }
    }

    // MARK: - Remote Mode

    private var remoteModeView: some View {
        VStack(alignment: .leading, spacing: Spacing.p12) {
            // Server section: the management buttons sit on the label row so
            // New/Edit stay next to the picker (or its empty state) they
            // operate on.
            VStack(alignment: .leading, spacing: Spacing.p4) {
                HStack(spacing: Spacing.p4) {
                    Text("Server")
                        .font(DesignFonts.caption)
                        .foregroundStyle(theme.textSecondary)
                    Spacer()
                    // 20pt circle icon buttons (spec §5.1 iconOnly S): the style
                    // supplies the 12pt glyph, `textSecondary` tint and hover.
                    Button {
                        serverEditMode = .add
                    } label: {
                        Image(systemName: "plus")
                    }
                    .buttonStyle(.iconSmall)
                    .help(LocalizedStringKey("New Server"))

                    Button {
                        if let entry = selectedManagedEntry() {
                            serverEditMode = .edit(entry)
                        }
                    } label: {
                        Image(systemName: "pencil")
                    }
                    .buttonStyle(.iconSmall)
                    .help(LocalizedStringKey("Edit Server"))
                    .disabled(selectedManagedEntry()?.isEditable != true)
                }

                if isLoadingTargets {
                    ProgressView()
                        .controlSize(.small)
                        .frame(maxWidth: .infinity, alignment: .leading)
                } else if sshTargets.isEmpty {
                    emptyHostsView
                } else {
                    Picker("", selection: $selectedTargetIndex) {
                        ForEach(sshTargets.indices, id: \.self) { index in
                            let target = sshTargets[index]
                            Text(targetLabel(target))
                                .tag(index)
                        }
                    }
                    .labelsHidden()
                    .frame(maxWidth: .infinity)
                }
            }

            // Remote path section.
            VStack(alignment: .leading, spacing: Spacing.p4) {
                Text("Remote Path")
                    .font(DesignFonts.caption)
                    .foregroundStyle(theme.textSecondary)

                HStack(spacing: Spacing.p8) {
                    TextField("/home/user/project", text: $remotePath)
                        .treemuxField()
                    Button("Choose…") {
                        showRemoteBrowser = true
                    }
                    .buttonStyle(.ghost)
                    .disabled(sshTargets.isEmpty)
                }
            }
            .disabled(sshTargets.isEmpty)
        }
        .sheet(isPresented: $showRemoteBrowser) {
            if selectedTargetIndex < sshTargets.count {
                RemoteDirectoryBrowser(
                    sshTarget: sshTargets[selectedTargetIndex]
                ) { selectedPath in
                    remotePath = selectedPath
                }
                .environment(\.locale, languageManager.locale)
            }
        }
        .sheet(item: $serverEditMode) { editMode in
            SSHServerEditSheet(
                mode: editMode,
                existingAliases: managedEntries.map { $0.draft.alias },
                service: SSHConfigService(configPaths: store.settings.ssh.configPaths)
            ) { savedTarget in
                Task { await loadSSHTargets(selecting: savedTarget.displayName) }
            }
        }
    }

    /// No managed/configured hosts: the "+" on the label row above is the way
    /// out, so the description points at it.
    private var emptyHostsView: some View {
        TreemuxEmptyState(
            title: "No SSH hosts found in ~/.ssh/config",
            systemImage: "server.rack",
            description: LocalizedStringKey("Add a server with +")
        )
    }

    // MARK: - Actions

    private var canOpen: Bool {
        switch mode {
        case .local:
            return localPath != nil
        case .remote:
            return !sshTargets.isEmpty && !remotePath.trimmingCharacters(in: .whitespaces).isEmpty
        }
    }

    private func chooseLocalFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        if panel.runModal() == .OK {
            localPath = panel.url
        }
    }

    private func openProject() {
        switch mode {
        case .local:
            if let path = localPath {
                store.addWorkspaceFromPath(path)
            }
        case .remote:
            guard selectedTargetIndex < sshTargets.count else { return }
            let target = sshTargets[selectedTargetIndex]
            let trimmedPath = remotePath.trimmingCharacters(in: .whitespaces)
            let updatedTarget = SSHTarget(
                host: target.host,
                port: target.port,
                user: target.user,
                identityFile: target.identityFile,
                displayName: target.displayName,
                remotePath: trimmedPath.isEmpty ? nil : trimmedPath
            )
            // Use remote path's last component as name (like local workspaces),
            // fall back to SSH host display name when no path is specified.
            let workspaceName: String
            if let remotePath = updatedTarget.remotePath,
               !remotePath.isEmpty {
                workspaceName = (remotePath as NSString).lastPathComponent
            } else {
                workspaceName = target.displayName
            }
            store.addRemoteWorkspace(target: updatedTarget, name: workspaceName)
        }
    }

    private func loadSSHTargets(selecting alias: String? = nil) async {
        isLoadingTargets = true
        let service = SSHConfigService(configPaths: store.settings.ssh.configPaths)
        sshTargets = await service.loadSSHConfig()
        managedEntries = await service.loadManagedEntries()
        if let alias, let idx = sshTargets.firstIndex(where: { $0.displayName == alias }) {
            selectedTargetIndex = idx
        } else if selectedTargetIndex >= sshTargets.count {
            selectedTargetIndex = 0
        }
        isLoadingTargets = false
    }

    /// The managed entry corresponding to the currently selected picker target.
    private func selectedManagedEntry() -> ManagedSSHEntry? {
        guard selectedTargetIndex < sshTargets.count else { return nil }
        let alias = sshTargets[selectedTargetIndex].displayName
        return managedEntries.first { $0.draft.alias == alias }
    }

    private func targetLabel(_ target: SSHTarget) -> String {
        if let user = target.user {
            return "\(target.displayName) (\(user)@\(target.host))"
        }
        return "\(target.displayName) (\(target.host))"
    }
}
