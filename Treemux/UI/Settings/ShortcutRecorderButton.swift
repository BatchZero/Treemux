//
//  ShortcutRecorderButton.swift
//  Treemux
//

import AppKit
import SwiftUI

// MARK: - SwiftUI Control

/// Theme-styled shortcut recorder slot backed by a borderless AppKit key-capture
/// button so it shares Treemux's exact surface ladder, continuous corners, and
/// accent focus ring with zero system bezel mismatch.
struct ShortcutRecorderButton: View {
    let shortcut: StoredShortcut?
    let emptyTitle: String
    var isDisabled = false
    let onRecord: (StoredShortcut) -> Void

    @Environment(ThemeManager.self) private var theme
    @State private var isRecording = false
    @State private var isHovered = false

    private var shape: RoundedRectangle {
        RoundedRectangle(cornerRadius: Radius.sm, style: .continuous)
    }

    private var fillColor: Color {
        if isRecording { return theme.accentContainerColor }
        return isHovered ? theme.hoverColor : theme.controlColor
    }

    private var strokeColor: Color {
        if isRecording { return theme.focusRingColor }
        return isHovered ? theme.borderStrongColor : theme.hairlineColor
    }

    private var displayTitle: String {
        if isRecording {
            return String(localized: "Press shortcut…", bundle: L10n.bundle)
        } else if let shortcut {
            return shortcut.displayString
        } else {
            return emptyTitle
        }
    }

    private var textColor: Color {
        if isRecording { return theme.onAccentContainerColor }
        if isDisabled && shortcut == nil { return theme.textMuted }
        return shortcut == nil ? theme.textSecondary : theme.textPrimary
    }

    var body: some View {
        ZStack {
            Text(displayTitle)
                .font(DesignFonts.shortcutKey)
                .tracking(shortcut == nil || isRecording ? 0 : 0.4)
                .foregroundStyle(textColor)
                .lineLimit(1)
                .padding(.horizontal, Spacing.p8)

            ShortcutRecorderRepresentable(
                shortcut: shortcut,
                emptyTitle: emptyTitle,
                isDisabled: isDisabled,
                onRecord: onRecord,
                onRecordingChange: { isRecording = $0 }
            )
        }
        .frame(height: 26)
        .background(fillColor, in: shape)
        .overlay(
            TopSpecularHighlight(
                cornerRadius: Radius.sm,
                highlightColor: theme.innerHighlightColor.opacity(0.5)
            )
        )
        .overlay(shape.strokeBorder(strokeColor, lineWidth: isRecording ? 1.5 : 1))
        .contentShape(shape)
        .onHover { isHovered = $0 }
        .animation(Motion.hover, value: isRecording)
        .animation(Motion.hoverAnimation(isHovered), value: isHovered)
    }
}

// MARK: - SwiftUI Wrapper

private struct ShortcutRecorderRepresentable: NSViewRepresentable {
    let shortcut: StoredShortcut?
    let emptyTitle: String
    let isDisabled: Bool
    let onRecord: (StoredShortcut) -> Void
    let onRecordingChange: (Bool) -> Void

    func makeNSView(context: Context) -> ShortcutRecorderNSButton {
        let button = ShortcutRecorderNSButton()
        button.shortcut = shortcut
        button.emptyTitle = emptyTitle
        button.isDisabled = isDisabled
        button.onShortcutRecorded = onRecord
        button.onRecordingChange = onRecordingChange
        return button
    }

    func updateNSView(_ nsView: ShortcutRecorderNSButton, context: Context) {
        nsView.shortcut = shortcut
        nsView.emptyTitle = emptyTitle
        nsView.isDisabled = isDisabled
        nsView.onShortcutRecorded = onRecord
        nsView.onRecordingChange = onRecordingChange
    }
}

// MARK: - AppKit Button

/// Borderless NSButton subclass that captures modifier+key combos when clicked.
final class ShortcutRecorderNSButton: NSButton {
    var shortcut: StoredShortcut?
    var emptyTitle = String(localized: "Not Set", bundle: L10n.bundle)
    var isDisabled = false
    var onShortcutRecorded: ((StoredShortcut) -> Void)?
    var onRecordingChange: ((Bool) -> Void)?

    private var isRecording = false {
        didSet {
            if isRecording != oldValue { onRecordingChange?(isRecording) }
        }
    }
    private var eventMonitor: Any?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        setup()
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        setup()
    }

    private func setup() {
        isBordered = false
        title = ""
        bezelStyle = .regularSquare
        setButtonType(.momentaryChange)
        target = self
        action = #selector(buttonClicked)
    }

    @objc private func buttonClicked() {
        isRecording ? stopRecording() : startRecording()
    }

    private func startRecording() {
        isRecording = true

        eventMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self else { return event }

            // Escape cancels recording
            if event.keyCode == 53 {
                self.stopRecording()
                return nil
            }

            if let newShortcut = StoredShortcut.from(event: event) {
                self.onShortcutRecorded?(newShortcut)
                self.stopRecording()
                return nil
            }

            return nil
        }

        NotificationCenter.default.addObserver(
            self,
            selector: #selector(windowResigned),
            name: NSWindow.didResignKeyNotification,
            object: window
        )
    }

    private func stopRecording() {
        isRecording = false

        if let eventMonitor {
            NSEvent.removeMonitor(eventMonitor)
            self.eventMonitor = nil
        }

        NotificationCenter.default.removeObserver(
            self,
            name: NSWindow.didResignKeyNotification,
            object: window
        )
    }

    @objc private func windowResigned() {
        stopRecording()
    }

    deinit {
        if let eventMonitor {
            NSEvent.removeMonitor(eventMonitor)
        }
    }
}
