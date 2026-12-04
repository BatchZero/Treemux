//
//  ResumeRulesSettingsSection.swift
//  Treemux
//
//  Settings UI for managing OSC 7577 trust rules and opt-in process-detection
//  resume rules stored in `<stateDirectory>/resume-rules.json`.
//

import AppKit
import SwiftUI

/// Settings card embedded in `SessionSettingsView` for configuring program
/// resumption across daemon and machine restarts.
struct ResumeRulesSettingsSection: View {
    let rulesURL: URL

    @Environment(ThemeManager.self) private var theme
    @State private var config: ResumeRulesConfig = .default
    @State private var saveError: String?
    @State private var editorContext: EditorContext?

    private var store: ResumeRulesStore {
        ResumeRulesStore(fileURL: rulesURL)
    }

    fileprivate struct EditorContext: Identifiable {
        let id = UUID()
        enum Kind {
            case newRule
            case editTrust(ResumeTrustRule, originalProgram: String)
            case editBuiltInOverride(ResumeTrustRule)
            case editDetect(ProcessDetectRule)
        }
        let kind: Kind
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.p12) {
            TreemuxSettingsSection(
                title: "Program Resume",
                footer: "Programs supporting OSC 7577 or matching an opt-in detection rule are automatically restored after a daemon or system restart. Changes take effect immediately without restarting the background service."
            ) {
                TreemuxSettingsRow(
                    title: "Enable built-in AI agent resume rules",
                    subtitle: "Allows Claude, Codex, OpenCode, and pi to resume their conversations via OSC 7577."
                ) {
                    Toggle("", isOn: Binding(
                        get: { config.useBuiltInRules },
                        set: { newValue in
                            config.useBuiltInRules = newValue
                            persistConfig()
                        }
                    ))
                    .labelsHidden()
                    .toggleStyle(.switch)
                    .controlSize(.small)
                }

                if config.useBuiltInRules {
                    ForEach(Array(ProgramResumeTrust.builtIn.enumerated()), id: \.element.program) { index, builtIn in
                        let isLastBuiltIn = index == ProgramResumeTrust.builtIn.count - 1
                        let hasFollowingRows = !customOnlyTrustRules.isEmpty || !config.detectRules.isEmpty
                        builtInRuleRow(builtIn, showsDivider: !isLastBuiltIn || hasFollowingRows)
                    }
                }

                ForEach(Array(customOnlyTrustRules.enumerated()), id: \.element.program) { index, rule in
                    let isLast = index == customOnlyTrustRules.count - 1 && config.detectRules.isEmpty
                    customTrustRuleRow(rule, showsDivider: !isLast)
                }

                ForEach(Array(config.detectRules.enumerated()), id: \.element.id) { index, rule in
                    let isLast = index == config.detectRules.count - 1
                    detectRuleRow(rule, showsDivider: !isLast)
                }

                actionBarRow
            }

            if let saveError {
                TreemuxInlineBanner(severity: .warning, verbatim: saveError, rounded: true)
            }
        }
        .onAppear {
            config = store.load()
        }
        .sheet(item: $editorContext) { context in
            ResumeRuleEditorSheet(context: context) { result in
                applyEditorResult(result)
            }
        }
    }

    // MARK: - Derived lists

    private var builtInPrograms: Set<String> {
        Set(ProgramResumeTrust.builtIn.map(\.program))
    }

    /// Custom OSC 7577 rules that are not overrides of built-in programs.
    private var customOnlyTrustRules: [ResumeTrustRule] {
        config.trustRules.filter { !builtInPrograms.contains($0.program) }
    }

    private func overrideRule(for program: String) -> ResumeTrustRule? {
        config.trustRules.first { $0.program == program }
    }

    // MARK: - Rows

    private func builtInRuleRow(_ builtIn: ResumeTrustRule, showsDivider: Bool) -> some View {
        let isEnabled = !config.disabledPrograms.contains(builtIn.program)
        let customOverride = overrideRule(for: builtIn.program)
        let effective = customOverride ?? builtIn

        return VStack(spacing: 0) {
            HStack(spacing: Spacing.p12) {
                VStack(alignment: .leading, spacing: Spacing.p2) {
                    HStack(spacing: Spacing.p8) {
                        Text(verbatim: effective.program)
                            .font(DesignFonts.dataRowMedium)
                            .foregroundStyle(isEnabled ? theme.textPrimary : theme.textMuted)
                        ruleBadge("Built-in", accent: false)
                        if customOverride != nil {
                            ruleBadge("Customized", accent: true)
                        }
                    }
                    Text(verbatim: trustRuleSummary(effective))
                        .font(DesignFonts.dataCaption)
                        .foregroundStyle(theme.textSecondary)
                        .lineLimit(1)
                }

                Spacer(minLength: Spacing.p8)

                if customOverride != nil {
                    Button("Reset") {
                        config.trustRules.removeAll { $0.program == builtIn.program }
                        persistConfig()
                    }
                    .buttonStyle(.treemux(.ghost, size: .compact))
                }

                Button("Edit") {
                    editorContext = EditorContext(kind: .editBuiltInOverride(effective))
                }
                .buttonStyle(.treemux(.secondary, size: .compact))

                Toggle("", isOn: Binding(
                    get: { isEnabled },
                    set: { enabled in
                        config.disabledPrograms.removeAll { $0 == builtIn.program }
                        if !enabled {
                            config.disabledPrograms.append(builtIn.program)
                        }
                        persistConfig()
                    }
                ))
                .labelsHidden()
                .toggleStyle(.switch)
                .controlSize(.small)
            }
            .padding(.horizontal, Spacing.p16)
            .padding(.vertical, Spacing.p12)

            if showsDivider {
                theme.hairlineColor
                    .frame(height: 1)
                    .padding(.horizontal, Spacing.p16)
            }
        }
    }

    private func customTrustRuleRow(_ rule: ResumeTrustRule, showsDivider: Bool) -> some View {
        VStack(spacing: 0) {
            HStack(spacing: Spacing.p12) {
                VStack(alignment: .leading, spacing: Spacing.p2) {
                    HStack(spacing: Spacing.p8) {
                        Text(verbatim: rule.program)
                            .font(DesignFonts.dataRowMedium)
                            .foregroundStyle(theme.textPrimary)
                        ruleBadge("OSC 7577", accent: true)
                    }
                    Text(verbatim: trustRuleSummary(rule))
                        .font(DesignFonts.dataCaption)
                        .foregroundStyle(theme.textSecondary)
                        .lineLimit(1)
                }

                Spacer(minLength: Spacing.p8)

                Button("Edit") {
                    editorContext = EditorContext(kind: .editTrust(rule, originalProgram: rule.program))
                }
                .buttonStyle(.treemux(.secondary, size: .compact))

                Button("Remove") {
                    config.trustRules.removeAll { $0.program == rule.program }
                    persistConfig()
                }
                .buttonStyle(.treemux(.destructive, size: .compact))
            }
            .padding(.horizontal, Spacing.p16)
            .padding(.vertical, Spacing.p12)

            if showsDivider {
                theme.hairlineColor
                    .frame(height: 1)
                    .padding(.horizontal, Spacing.p16)
            }
        }
    }

    private func detectRuleRow(_ rule: ProcessDetectRule, showsDivider: Bool) -> some View {
        VStack(spacing: 0) {
            HStack(spacing: Spacing.p12) {
                VStack(alignment: .leading, spacing: Spacing.p2) {
                    HStack(spacing: Spacing.p8) {
                        Text(verbatim: rule.program)
                            .font(DesignFonts.dataRowMedium)
                            .foregroundStyle(rule.enabled ? theme.textPrimary : theme.textMuted)
                        ruleBadge("Detect", accent: true)
                    }
                    Text(verbatim: detectRuleSummary(rule))
                        .font(DesignFonts.dataCaption)
                        .foregroundStyle(theme.textSecondary)
                        .lineLimit(1)
                }

                Spacer(minLength: Spacing.p8)

                Button("Edit") {
                    editorContext = EditorContext(kind: .editDetect(rule))
                }
                .buttonStyle(.treemux(.secondary, size: .compact))

                Button("Remove") {
                    config.detectRules.removeAll { $0.id == rule.id }
                    persistConfig()
                }
                .buttonStyle(.treemux(.destructive, size: .compact))

                Toggle("", isOn: Binding(
                    get: { rule.enabled },
                    set: { enabled in
                        if let idx = config.detectRules.firstIndex(where: { $0.id == rule.id }) {
                            config.detectRules[idx].enabled = enabled
                            persistConfig()
                        }
                    }
                ))
                .labelsHidden()
                .toggleStyle(.switch)
                .controlSize(.small)
            }
            .padding(.horizontal, Spacing.p16)
            .padding(.vertical, Spacing.p12)

            if showsDivider {
                theme.hairlineColor
                    .frame(height: 1)
                    .padding(.horizontal, Spacing.p16)
            }
        }
    }

    private var actionBarRow: some View {
        VStack(spacing: 0) {
            theme.hairlineColor
                .frame(height: 1)
                .padding(.horizontal, Spacing.p16)

            HStack(spacing: Spacing.p8) {
                Button("Add Rule…") {
                    editorContext = EditorContext(kind: .newRule)
                }
                .buttonStyle(.treemux(.secondary, size: .compact))

                Menu("Add Preset") {
                    ForEach(ProcessDetectPreset.allCases) { preset in
                        let alreadyAdded = config.detectRules.contains { $0.program == preset.rawValue }
                        Button {
                            addPreset(preset)
                        } label: {
                            Text(verbatim: preset.displayName)
                        }
                        .disabled(alreadyAdded)
                    }
                }
                .menuStyle(.borderlessButton)
                .fixedSize()

                Spacer(minLength: Spacing.p8)

                Button("Open Config File…") {
                    openConfigFile()
                }
                .buttonStyle(.treemux(.ghost, size: .compact))
            }
            .padding(.horizontal, Spacing.p16)
            .padding(.vertical, Spacing.p12)
        }
    }

    private func ruleBadge(_ label: LocalizedStringKey, accent: Bool) -> some View {
        let shape = RoundedRectangle(cornerRadius: Radius.xs, style: .continuous)
        return Text(label)
            .font(DesignFonts.badgeLabel)
            .foregroundStyle(accent ? theme.accentColor : theme.textSecondary)
            .padding(.horizontal, Spacing.p8)
            .padding(.vertical, Spacing.p2)
            .background(accent ? theme.accentContainerColor : theme.controlColor, in: shape)
            .overlay(shape.strokeBorder(theme.hairlineColor, lineWidth: 0.5))
    }

    // MARK: - Formatting

    private func trustRuleSummary(_ rule: ResumeTrustRule) -> String {
        let subcommands = rule.allowedSubcommands.map { $0.isEmpty ? "(bare)" : $0 }.joined(separator: ", ")
        if let dirs = rule.allowedDirectories, !dirs.isEmpty {
            return "\(subcommands) · \(dirs.joined(separator: ", "))"
        }
        return subcommands
    }

    private func detectRuleSummary(_ rule: ProcessDetectRule) -> String {
        let modeText: String
        switch rule.mode {
        case .observedArgv:
            modeText = "argv"
        case .customCommand(let command):
            modeText = command.joined(separator: " ")
        }
        if let dirs = rule.allowedDirectories, !dirs.isEmpty {
            return "\(modeText) · \(dirs.joined(separator: ", "))"
        }
        return modeText
    }

    // MARK: - Mutations

    private func addPreset(_ preset: ProcessDetectPreset) {
        guard !config.detectRules.contains(where: { $0.program == preset.rawValue }) else { return }
        config.detectRules.append(preset.makeRule())
        persistConfig()
    }

    private func applyEditorResult(_ result: ResumeRuleEditorSheet.Result) {
        switch result {
        case .trust(let rule, let originalProgram):
            if let originalProgram, originalProgram != rule.program {
                config.trustRules.removeAll { $0.program == originalProgram }
            }
            config.trustRules.removeAll { $0.program == rule.program }
            config.trustRules.append(rule)
        case .detect(let rule):
            if let idx = config.detectRules.firstIndex(where: { $0.id == rule.id }) {
                config.detectRules[idx] = rule
            } else {
                config.detectRules.append(rule)
            }
        }
        persistConfig()
    }

    private func persistConfig() {
        do {
            try store.save(config)
            saveError = nil
        } catch {
            saveError = error.localizedDescription
        }
    }

    private func openConfigFile() {
        if !FileManager.default.fileExists(atPath: rulesURL.path) {
            persistConfig()
        }
        NSWorkspace.shared.activateFileViewerSelecting([rulesURL])
    }
}

// MARK: - Rule Editor Sheet

private struct ResumeRuleEditorSheet: View {
    enum RuleType: String, CaseIterable, Identifiable {
        case osc7577
        case detect

        var id: String { rawValue }
    }

    enum DetectModeOption: String, CaseIterable, Identifiable {
        case observedArgv
        case customCommand

        var id: String { rawValue }
    }

    enum Result {
        case trust(ResumeTrustRule, originalProgram: String?)
        case detect(ProcessDetectRule)
    }

    let isEditing: Bool
    let lockRuleType: Bool
    let originalProgram: String?
    let editingDetectID: UUID?
    let onSave: (Result) -> Void

    @Environment(\.dismiss) private var dismiss
    @Environment(ThemeManager.self) private var theme

    @State private var ruleType: RuleType
    @State private var program: String
    @State private var allowedSubcommandsText: String
    @State private var detectMode: DetectModeOption
    @State private var customCommandText: String
    @State private var requiredArgsText: String
    @State private var dropFlagsText: String
    @State private var refuseFlagsText: String
    @State private var allowedDirsText: String
    @State private var detectEnabled: Bool
    @State private var validationError: LocalizedStringKey?

    init(
        context: ResumeRulesSettingsSection.EditorContext,
        onSave: @escaping (Result) -> Void
    ) {
        self.onSave = onSave
        switch context.kind {
        case .newRule:
            self.isEditing = false
            self.lockRuleType = false
            self.originalProgram = nil
            self.editingDetectID = nil
            _ruleType = State(initialValue: .detect)
            _program = State(initialValue: "")
            _allowedSubcommandsText = State(initialValue: "--resume")
            _detectMode = State(initialValue: .customCommand)
            _customCommandText = State(initialValue: "")
            _requiredArgsText = State(initialValue: "")
            _dropFlagsText = State(initialValue: "")
            _refuseFlagsText = State(initialValue: "")
            _allowedDirsText = State(initialValue: "")
            _detectEnabled = State(initialValue: true)

        case .editTrust(let rule, let originalProgram):
            self.isEditing = true
            self.lockRuleType = true
            self.originalProgram = originalProgram
            self.editingDetectID = nil
            _ruleType = State(initialValue: .osc7577)
            _program = State(initialValue: rule.program)
            _allowedSubcommandsText = State(initialValue: rule.allowedSubcommands.joined(separator: ", "))
            _detectMode = State(initialValue: .observedArgv)
            _customCommandText = State(initialValue: "")
            _requiredArgsText = State(initialValue: "")
            _dropFlagsText = State(initialValue: rule.dropFlags.joined(separator: ", "))
            _refuseFlagsText = State(initialValue: rule.refuseFlags.joined(separator: ", "))
            _allowedDirsText = State(initialValue: (rule.allowedDirectories ?? []).joined(separator: ", "))
            _detectEnabled = State(initialValue: true)

        case .editBuiltInOverride(let rule):
            self.isEditing = true
            self.lockRuleType = true
            self.originalProgram = rule.program
            self.editingDetectID = nil
            _ruleType = State(initialValue: .osc7577)
            _program = State(initialValue: rule.program)
            _allowedSubcommandsText = State(initialValue: rule.allowedSubcommands.joined(separator: ", "))
            _detectMode = State(initialValue: .observedArgv)
            _customCommandText = State(initialValue: "")
            _requiredArgsText = State(initialValue: "")
            _dropFlagsText = State(initialValue: rule.dropFlags.joined(separator: ", "))
            _refuseFlagsText = State(initialValue: rule.refuseFlags.joined(separator: ", "))
            _allowedDirsText = State(initialValue: (rule.allowedDirectories ?? []).joined(separator: ", "))
            _detectEnabled = State(initialValue: true)

        case .editDetect(let rule):
            self.isEditing = true
            self.lockRuleType = true
            self.originalProgram = nil
            self.editingDetectID = rule.id
            _ruleType = State(initialValue: .detect)
            _program = State(initialValue: rule.program)
            _allowedSubcommandsText = State(initialValue: "")
            switch rule.mode {
            case .observedArgv:
                _detectMode = State(initialValue: .observedArgv)
                _customCommandText = State(initialValue: "")
            case .customCommand(let cmd):
                _detectMode = State(initialValue: .customCommand)
                _customCommandText = State(initialValue: cmd.joined(separator: " "))
            }
            _requiredArgsText = State(initialValue: (rule.requiredArguments ?? []).joined(separator: " "))
            _dropFlagsText = State(initialValue: rule.dropFlags.joined(separator: ", "))
            _refuseFlagsText = State(initialValue: rule.refuseFlags.joined(separator: ", "))
            _allowedDirsText = State(initialValue: (rule.allowedDirectories ?? []).joined(separator: ", "))
            _detectEnabled = State(initialValue: rule.enabled)
        }
    }

    var body: some View {
        TreemuxSheetContainer(
            title: isEditing ? "Edit Resume Rule" : "Add Resume Rule",
            subtitle: "Configure how Treemux safely restores a program after a daemon or system restart."
        ) {
            ScrollView {
                VStack(alignment: .leading, spacing: Spacing.p12) {
                    if !lockRuleType {
                        TreemuxSegmentedControl(options: RuleType.allCases, selection: $ruleType) { option in
                            switch option {
                            case .osc7577: return "OSC 7577 Trust"
                            case .detect: return "Process Detect"
                            }
                        }
                    }

                    labeledField("Program name", hint: "Executable basename, e.g. lazygit or claude") {
                        TextField("e.g. lazygit", text: $program)
                            .treemuxField()
                            .disabled(originalProgram != nil && ProgramResumeTrust.builtIn.contains { $0.program == originalProgram })
                    }

                    if ruleType == .osc7577 {
                        labeledField("Allowed subcommands", hint: "Comma-separated (leave empty to allow bare program without subcommand)") {
                            TextField("e.g. --resume", text: $allowedSubcommandsText)
                                .treemuxField()
                        }
                    } else {
                        VStack(alignment: .leading, spacing: Spacing.p8) {
                            Text("Resume strategy")
                                .font(DesignFonts.chromeStrong)
                                .foregroundStyle(theme.textSecondary)
                            TreemuxSegmentedControl(options: DetectModeOption.allCases, selection: $detectMode, compact: true) { option in
                                switch option {
                                case .customCommand: return "Fixed command"
                                case .observedArgv: return "Observed command"
                                }
                            }
                        }

                        if detectMode == .customCommand {
                            labeledField("Command to run", hint: "Space-separated command executed in the original working directory") {
                                TextField("e.g. lazygit", text: $customCommandText)
                                    .treemuxField()
                            }
                        } else {
                            labeledField("Required leading arguments (optional)", hint: "Space-separated arguments that must match the observed invocation") {
                                TextField("", text: $requiredArgsText)
                                    .treemuxField()
                            }
                        }
                    }

                    labeledField("Drop flags (optional)", hint: "Comma-separated flags stripped before resuming, e.g. --verbose, --debug") {
                        TextField("", text: $dropFlagsText)
                            .treemuxField()
                    }

                    labeledField("Refuse flags (optional)", hint: "Comma-separated flags that block resumption, e.g. -c, --cmd") {
                        TextField("", text: $refuseFlagsText)
                            .treemuxField()
                    }

                    labeledField("Allowed directories (optional)", hint: "Comma-separated absolute directory paths; leave empty to allow any directory") {
                        TextField("", text: $allowedDirsText)
                            .treemuxField()
                    }

                    if let validationError {
                        TreemuxInlineBanner(severity: .warning, message: validationError, rounded: true)
                    }
                }
                .padding(.vertical, Spacing.p4)
            }
        } footer: {
            Spacer()
            Button("Cancel") {
                dismiss()
            }
            .buttonStyle(.treemux(.secondary, size: .large))
            .keyboardShortcut(.cancelAction)

            Button("Save") {
                validateAndSave()
            }
            .buttonStyle(.treemux(.primary, size: .large))
            .keyboardShortcut(.defaultAction)
        }
        .frame(width: 480, height: 500)
    }

    private func labeledField<Field: View>(
        _ title: LocalizedStringKey,
        hint: LocalizedStringKey,
        @ViewBuilder field: () -> Field
    ) -> some View {
        VStack(alignment: .leading, spacing: Spacing.p4) {
            Text(title)
                .font(DesignFonts.chromeStrong)
                .foregroundStyle(theme.textSecondary)
            field()
            Text(hint)
                .font(DesignFonts.caption)
                .foregroundStyle(theme.textMuted)
        }
    }

    private func parseCommaList(_ raw: String) -> [String] {
        raw.split(separator: ",")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
    }

    private func parseSpaceList(_ raw: String) -> [String] {
        raw.split(whereSeparator: { $0.isWhitespace })
            .map(String.init)
            .filter { !$0.isEmpty }
    }

    private func validateAndSave() {
        let trimmedProgram = program.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedProgram.isEmpty, !trimmedProgram.contains("/"), !ProgramResumeTrust.containsControlCharacters(trimmedProgram) else {
            validationError = "Enter a valid executable basename without path separators."
            return
        }

        let dropFlags = parseCommaList(dropFlagsText)
        let refuseFlags = parseCommaList(refuseFlagsText)
        let dirs = parseCommaList(allowedDirsText)
        let allowedDirs: [String]? = dirs.isEmpty ? nil : dirs

        if let invalidDir = dirs.first(where: { !$0.hasPrefix("/") }) {
            _ = invalidDir
            validationError = "Allowed directories must be absolute paths starting with /."
            return
        }

        switch ruleType {
        case .osc7577:
            let parsedSubcommands = parseCommaList(allowedSubcommandsText)
            let subcommands = parsedSubcommands.isEmpty ? [""] : parsedSubcommands
            let rule = ResumeTrustRule(
                program: trimmedProgram,
                allowedSubcommands: subcommands,
                dropFlags: dropFlags,
                refuseFlags: refuseFlags,
                allowedDirectories: allowedDirs
            )
            onSave(.trust(rule, originalProgram: originalProgram))
            dismiss()

        case .detect:
            if ProcessDetectEvaluator.forbiddenPrograms.contains(trimmedProgram) {
                validationError = "Shells and privileged or destructive commands cannot be added as detect rules."
                return
            }
            let mode: ProcessDetectRule.ResumeMode
            switch detectMode {
            case .observedArgv:
                mode = .observedArgv
            case .customCommand:
                let parts = parseSpaceList(customCommandText)
                let command = parts.isEmpty ? [trimmedProgram] : parts
                let targetBase = ProgramResumeTrust.basename(command[0])
                if ProcessDetectEvaluator.forbiddenPrograms.contains(targetBase) {
                    validationError = "Shells and privileged or destructive commands cannot be added as detect rules."
                    return
                }
                if command[0].contains("/"), !command[0].hasPrefix("/") {
                    validationError = "Custom command executable must be a basename or an absolute path."
                    return
                }
                mode = .customCommand(command)
            }
            let req = parseSpaceList(requiredArgsText)
            let rule = ProcessDetectRule(
                id: editingDetectID ?? UUID(),
                program: trimmedProgram,
                enabled: detectEnabled,
                mode: mode,
                requiredArguments: req.isEmpty ? nil : req,
                dropFlags: dropFlags,
                refuseFlags: refuseFlags,
                allowedDirectories: allowedDirs
            )
            onSave(.detect(rule))
            dismiss()
        }
    }
}
