//
//  SSHServerEditSheet.swift
//  Treemux
//

import AppKit
import SwiftUI

/// Shared add/edit form for an SSH server. Presented identically from both the
/// Settings → SSH list and the Open Project → Remote dialog.
struct SSHServerEditSheet: View {
    @Environment(ThemeManager.self) private var theme
    enum Mode: Equatable {
        case add
        case edit(ManagedSSHEntry)
    }

    let mode: Mode
    /// Aliases already present, for uniqueness validation.
    let existingAliases: [String]
    let service: SSHConfigService
    /// Called after a successful save with the resulting connection target.
    let onSaved: (SSHTarget) -> Void

    @Environment(\.dismiss) private var dismiss

    @State private var draft: SSHServerDraft
    @State private var portText: String
    @State private var testResult: TestResult?
    @State private var isTesting = false
    @State private var saveError: String?

    /// Outcome of "Test Connection", colored by severity (success / warning /
    /// danger) so the result is readable at a glance, not as gray text.
    private enum TestResult {
        case testing, connected, authRequired, unreachable

        var text: LocalizedStringKey {
            switch self {
            case .testing: return LocalizedStringKey("Testing…")
            case .connected: return LocalizedStringKey("Connected")
            case .authRequired: return LocalizedStringKey("Authentication required")
            case .unreachable: return LocalizedStringKey("Unreachable")
            }
        }

        @MainActor
        func color(_ theme: ThemeManager) -> Color {
            switch self {
            case .testing: return theme.textSecondary
            case .connected: return theme.successColor
            case .authRequired: return theme.warningColor
            case .unreachable: return theme.dangerColor
            }
        }
    }

    init(mode: Mode,
         existingAliases: [String],
         service: SSHConfigService,
         onSaved: @escaping (SSHTarget) -> Void) {
        self.mode = mode
        self.existingAliases = existingAliases
        self.service = service
        self.onSaved = onSaved
        switch mode {
        case .add:
            _draft = State(initialValue: SSHServerDraft(alias: "", hostName: ""))
            _portText = State(initialValue: "22")
        case .edit(let entry):
            _draft = State(initialValue: entry.draft)
            _portText = State(initialValue: String(entry.draft.port))
        }
    }

    private var originalAlias: String? {
        if case .edit(let e) = mode { return e.draft.alias }
        return nil
    }

    private var isValid: Bool {
        let alias = draft.alias.trimmingCharacters(in: .whitespaces)
        let host = draft.hostName.trimmingCharacters(in: .whitespaces)
        guard !alias.isEmpty, !host.isEmpty,
              // alias and hostName must be single tokens (no internal whitespace
              // or newlines) so they form a valid single Host/HostName directive
              // and cannot inject extra config lines.
              alias.rangeOfCharacter(from: .whitespacesAndNewlines) == nil,
              // reject wildcard/pattern aliases — those become read-only entries.
              alias.rangeOfCharacter(from: CharacterSet(charactersIn: "*?")) == nil,
              host.rangeOfCharacter(from: .whitespacesAndNewlines) == nil,
              let port = Int(portText), (1...65535).contains(port) else { return false }
        let collision = existingAliases.contains { $0 == alias && $0 != originalAlias }
        return !collision
    }

    var body: some View {
        VStack(spacing: 0) {
            // Header
            Text(mode == .add ? LocalizedStringKey("New Server") : LocalizedStringKey("Edit Server"))
                .font(DesignFonts.pageTitle)
                .tracking(DesignFonts.pageTitleTracking)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, Spacing.p24)
                .padding(.top, Spacing.p20)
                .padding(.bottom, Spacing.p12)

            // Content
            VStack(alignment: .leading, spacing: Spacing.p12) {
                // Left-aligned persistent labels paired with their fields in an
                // aligned grid. Placeholders are demoted to in-field hints so the
                // user always knows which field is which.
                Grid(alignment: .leading, horizontalSpacing: Spacing.p12, verticalSpacing: Spacing.p12) {
                    GridRow {
                        fieldLabel(Text("Alias (Host)"))
                        TextField("e.g. my-server", text: $draft.alias)
                            .treemuxField()
                    }
                    GridRow {
                        fieldLabel(Text("Host (HostName)"))
                        TextField("example.com or 10.0.0.1", text: $draft.hostName)
                            .treemuxField()
                    }
                    GridRow {
                        fieldLabel(Text("User"))
                        HStack(spacing: Spacing.p8) {
                            TextField("Optional", text: $draft.user)
                                .treemuxField()
                            Text("Port")
                                .foregroundStyle(theme.textSecondary)
                            TextField("22", text: $portText)
                                .treemuxField()
                                .multilineTextAlignment(.center)
                                .frame(width: 56)
                        }
                    }
                    GridRow {
                        fieldLabel(Text("Identity File"))
                        HStack(spacing: Spacing.p8) {
                            TextField("Optional", text: $draft.identityFile)
                                .treemuxField()
                            Button("Choose…") { chooseIdentityFile() }
                                .buttonStyle(.ghost)
                        }
                    }
                }

                if let testResult {
                    Text(testResult.text)
                        .font(DesignFonts.callout)
                        .foregroundStyle(testResult.color(theme))
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                if let saveError {
                    Text(saveError)
                        .font(DesignFonts.callout)
                        .foregroundStyle(theme.dangerColor)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            .padding(.horizontal, Spacing.p24)

            // Footer
            HStack(spacing: Spacing.p8) {
                Button("Test Connection") { Task { await testConnection() } }
                    .disabled(isTesting || draft.hostName.isEmpty)
                    .buttonStyle(.treemux(.secondary, size: .large))
                Spacer()
                Button("Cancel") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                    .buttonStyle(.treemux(.secondary, size: .large))
                Button("Save") { save() }
                    .keyboardShortcut(.defaultAction)
                    .disabled(!isValid)
                    .buttonStyle(.treemux(.primary, size: .large))
            }
            .padding(.horizontal, Spacing.p24)
            .padding(.top, Spacing.p16)
            .padding(.bottom, Spacing.p20)
        }
        .frame(width: 420)
    }

    /// Right-aligned, secondary label for the grid's first column.
    private func fieldLabel(_ label: Text) -> some View {
        label
            .gridColumnAlignment(.trailing)
            .foregroundStyle(theme.textSecondary)
    }

    private func chooseIdentityFile() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.directoryURL = URL(fileURLWithPath: ("~/.ssh" as NSString).expandingTildeInPath)
        if panel.runModal() == .OK, let url = panel.url {
            draft.identityFile = url.path
        }
    }

    private func target(from d: SSHServerDraft) -> SSHTarget {
        // displayName is non-optional in SSHTarget; use alias as the display name.
        SSHTarget(
            host: d.hostName,
            port: Int(portText) ?? 22,
            user: d.user.isEmpty ? nil : d.user,
            identityFile: d.identityFile.isEmpty ? nil : d.identityFile,
            displayName: d.alias,
            remotePath: nil
        )
    }

    private func testConnection() async {
        isTesting = true
        testResult = .testing
        let status = await service.testConnection(target(from: draft))
        switch status {
        case .connected: testResult = .connected
        case .authRequired: testResult = .authRequired
        case .unreachable: testResult = .unreachable
        }
        isTesting = false
    }

    private func save() {
        var toSave = draft
        toSave.alias = draft.alias.trimmingCharacters(in: .whitespaces)
        toSave.hostName = draft.hostName.trimmingCharacters(in: .whitespaces)
        toSave.port = Int(portText) ?? 22
        Task {
            do {
                switch mode {
                case .add:
                    try await service.add(toSave)
                case .edit(let entry):
                    try await service.update(toSave,
                                             originalAlias: entry.draft.alias,
                                             atSourcePath: entry.sourcePath)
                }
                onSaved(target(from: toSave))
                dismiss()
            } catch {
                saveError = error.localizedDescription
            }
        }
    }
}

extension SSHServerEditSheet.Mode: Identifiable {
    var id: String {
        switch self {
        case .add: return "add"
        case .edit(let entry): return "edit:\(entry.id)"
        }
    }
}
