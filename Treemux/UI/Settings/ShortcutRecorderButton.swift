//
//  ShortcutRecorderButton.swift
//  Treemux
//

import AppKit
import SwiftUI

// MARK: - SwiftUI Control

/// System bordered button that records keyboard shortcuts. The SwiftUI layer
/// adds what the plain `NSButton` cannot: a focus-ring stroke while recording
/// and a muted "Disabled" title when the action is switched off.
struct ShortcutRecorderButton: View {
    @Binding var shortcut: StoredShortcut?
    /// Title shown while no shortcut is bound ("Not Set"). The caller passes
    /// "Disabled" together with `isDisabled` when the action is switched off,
    /// because a disabled binding is also `nil`.
    let emptyTitle: String
    /// The action is disabled: the empty title is drawn in the muted text token.
    var isDisabled = false

    @Environment(ThemeManager.self) private var theme
    @State private var isRecording = false

    var body: some View {
        ShortcutRecorderRepresentable(
            shortcut: $shortcut,
            emptyTitle: emptyTitle,
            isDisabled: isDisabled,
            disabledTextColor: NSColor(theme.textMuted),
            onRecordingChange: { isRecording = $0 }
        )
        .overlay {
            // 1.5pt ring while recording. The rounded bezel is 24pt tall with
            // a ~5pt corner radius; `Radius.sm` stroked inside the frame keeps
            // the ring concentric with the bezel.
            if isRecording {
                RoundedRectangle(cornerRadius: Radius.sm, style: .continuous)
                    .strokeBorder(theme.focusRingColor, lineWidth: 1.5)
            }
        }
    }
}

// MARK: - SwiftUI Wrapper

/// NSViewRepresentable that wraps a button for recording keyboard shortcuts.
private struct ShortcutRecorderRepresentable: NSViewRepresentable {
    @Binding var shortcut: StoredShortcut?
    let emptyTitle: String
    let isDisabled: Bool
    let disabledTextColor: NSColor
    let onRecordingChange: (Bool) -> Void

    func makeNSView(context: Context) -> ShortcutRecorderNSButton {
        let button = ShortcutRecorderNSButton()
        button.shortcut = shortcut
        button.emptyTitle = emptyTitle
        button.isDisabled = isDisabled
        button.disabledTextColor = disabledTextColor
        button.onShortcutRecorded = { newShortcut in
            shortcut = newShortcut
        }
        button.onRecordingChange = onRecordingChange
        return button
    }

    func updateNSView(_ nsView: ShortcutRecorderNSButton, context: Context) {
        nsView.shortcut = shortcut
        nsView.emptyTitle = emptyTitle
        nsView.isDisabled = isDisabled
        nsView.disabledTextColor = disabledTextColor
        nsView.onRecordingChange = onRecordingChange
        nsView.updateTitle()
    }
}

// MARK: - AppKit Button

/// NSButton subclass that captures keyboard shortcuts when clicked.
/// Click to start recording, press any modifier+key combo to save,
/// press Escape to cancel.
final class ShortcutRecorderNSButton: NSButton {
    var shortcut: StoredShortcut?
    var emptyTitle = String(localized: "Not Set", bundle: L10n.bundle)
    /// The action is disabled; the empty title then reads "Disabled" (passed
    /// by the caller) and is drawn in `disabledTextColor`.
    var isDisabled = false
    var disabledTextColor: NSColor = .secondaryLabelColor
    var onShortcutRecorded: ((StoredShortcut) -> Void)?
    /// Reports recording start / stop so the SwiftUI layer can draw its ring.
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
        bezelStyle = .rounded
        setButtonType(.momentaryPushIn)
        target = self
        action = #selector(buttonClicked)
        updateTitle()
    }

    func updateTitle() {
        let text: String
        if isRecording {
            text = String(localized: "Press shortcut…", bundle: L10n.bundle)
        } else if let shortcut {
            text = shortcut.displayString
        } else {
            text = emptyTitle
        }
        // Monospaced 11 medium mirrors `DesignFonts.dataMeta`, the data layer
        // that shortcut glyphs use everywhere else; the control text color
        // keeps the system look except for the muted "Disabled" state.
        let isDisabledState = isDisabled && shortcut == nil && !isRecording
        attributedTitle = NSAttributedString(string: text, attributes: [
            .font: NSFont.monospacedSystemFont(ofSize: 11, weight: .medium),
            .foregroundColor: isDisabledState ? disabledTextColor : NSColor.controlTextColor,
        ])
    }

    @objc private func buttonClicked() {
        isRecording ? stopRecording() : startRecording()
    }

    private func startRecording() {
        isRecording = true
        updateTitle()

        eventMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self else { return event }

            // Escape cancels recording
            if event.keyCode == 53 {
                self.stopRecording()
                return nil
            }

            if let newShortcut = StoredShortcut.from(event: event) {
                self.shortcut = newShortcut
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
        updateTitle()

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
