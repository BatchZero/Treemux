//
//  TreemuxGhosttyInputSupport.swift
//  Treemux
//

import AppKit
import Carbon
import GhosttyKit

// MARK: - Text input routing

enum TreemuxGhosttyTextInputRouting {
    /// Returns true when the key event should bypass text input interpretation.
    static func shouldPreferRawKeyEvent(keyCode: UInt16, modifierFlags: NSEvent.ModifierFlags) -> Bool {
        guard keyCode == UInt16(kVK_Return) || keyCode == UInt16(kVK_ANSI_KeypadEnter) else {
            return false
        }
        return modifierFlags.intersection([.option, .command, .control]).isEmpty == false
    }

    /// Returns true when Option is being treated as terminal Alt/Meta (i.e. Ghostty
    /// stripped `.option` from `translationModifiers`), so the event bypasses IME
    /// text interpretation and does not accidentally start CJK composition.
    static func shouldBypassTextInputForAlt(
        originalModifiers: NSEvent.ModifierFlags,
        translationModifiers: NSEvent.ModifierFlags
    ) -> Bool {
        originalModifiers.contains(.option) && !translationModifiers.contains(.option)
    }

    /// Returns true when a raw key event should be marked as composing.
    static func shouldMarkRawKeyEventAsComposing(
        hadMarkedTextBeforeInterpretation: Bool,
        hasMarkedTextAfterInterpretation: Bool
    ) -> Bool {
        hadMarkedTextBeforeInterpretation || hasMarkedTextAfterInterpretation
    }
}

// MARK: - Marked text state

struct TreemuxGhosttyMarkedTextState: Equatable {
    var text: String
    var selectedRange: NSRange

    init(text: String, selectedRange: NSRange) {
        self.text = text
        self.selectedRange = Self.clamp(selectedRange, textLength: (text as NSString).length)
    }

    mutating func setMarkedText(_ replacementText: String, selectedRange: NSRange, replacementRange: NSRange) {
        let nsText = text as NSString
        let resolvedReplacementRange = Self.markedReplacementRange(replacementRange, textLength: nsText.length)
        text = nsText.replacingCharacters(in: resolvedReplacementRange, with: replacementText)

        var adjustedSelection = selectedRange
        if adjustedSelection.location != NSNotFound {
            adjustedSelection.location += resolvedReplacementRange.location
        }
        self.selectedRange = Self.clamp(adjustedSelection, textLength: (text as NSString).length)
    }

    mutating func deleteBackward() {
        let nsText = text as NSString
        let textLength = nsText.length
        let safeSelection = Self.clamp(selectedRange, textLength: textLength)
        let insertionLocation = safeSelection.length > 0 ? NSMaxRange(safeSelection) : safeSelection.location

        guard insertionLocation > 0 else {
            selectedRange = NSRange(location: 0, length: 0)
            return
        }

        let deleteRange = nsText.rangeOfComposedCharacterSequence(at: insertionLocation - 1)
        text = nsText.replacingCharacters(in: deleteRange, with: "")
        selectedRange = NSRange(location: deleteRange.location, length: 0)
    }

    private static func markedReplacementRange(_ replacementRange: NSRange, textLength: Int) -> NSRange {
        guard replacementRange.location != NSNotFound else {
            return NSRange(location: 0, length: textLength)
        }
        return clamp(replacementRange, textLength: textLength)
    }

    static func clamp(_ range: NSRange, textLength: Int) -> NSRange {
        guard textLength > 0 else {
            return NSRange(location: 0, length: 0)
        }

        let location: Int
        if range.location == NSNotFound {
            location = textLength
        } else {
            location = min(max(range.location, 0), textLength)
        }
        let length = min(max(range.length, 0), textLength - location)
        return NSRange(location: location, length: length)
    }
}

// MARK: - Equivalent key resolution

struct TreemuxGhosttyEquivalentKeyResolution: Equatable {
    let equivalent: String?
    let nextLastPerformKeyEvent: TimeInterval?
}

// MARK: - Modifier conversion

func ghosttyMods(_ flags: NSEvent.ModifierFlags) -> ghostty_input_mods_e {
    var mods: UInt32 = GHOSTTY_MODS_NONE.rawValue

    if flags.contains(.shift) { mods |= GHOSTTY_MODS_SHIFT.rawValue }
    if flags.contains(.control) { mods |= GHOSTTY_MODS_CTRL.rawValue }
    if flags.contains(.option) { mods |= GHOSTTY_MODS_ALT.rawValue }
    if flags.contains(.command) { mods |= GHOSTTY_MODS_SUPER.rawValue }
    if flags.contains(.capsLock) { mods |= GHOSTTY_MODS_CAPS.rawValue }

    let rawFlags = flags.rawValue
    if rawFlags & UInt(NX_DEVICERSHIFTKEYMASK) != 0 { mods |= GHOSTTY_MODS_SHIFT_RIGHT.rawValue }
    if rawFlags & UInt(NX_DEVICERCTLKEYMASK) != 0 { mods |= GHOSTTY_MODS_CTRL_RIGHT.rawValue }
    if rawFlags & UInt(NX_DEVICERALTKEYMASK) != 0 { mods |= GHOSTTY_MODS_ALT_RIGHT.rawValue }
    if rawFlags & UInt(NX_DEVICERCMDKEYMASK) != 0 { mods |= GHOSTTY_MODS_SUPER_RIGHT.rawValue }

    return ghostty_input_mods_e(mods)
}

func appKitMods(_ mods: ghostty_input_mods_e, fallback: NSEvent.ModifierFlags = []) -> NSEvent.ModifierFlags {
    var raw = fallback.rawValue
    raw &= ~(NSEvent.ModifierFlags.shift.rawValue | UInt(NX_DEVICELSHIFTKEYMASK) | UInt(NX_DEVICERSHIFTKEYMASK))
    raw &= ~(NSEvent.ModifierFlags.control.rawValue | UInt(NX_DEVICELCTLKEYMASK) | UInt(NX_DEVICERCTLKEYMASK))
    raw &= ~(NSEvent.ModifierFlags.option.rawValue | UInt(NX_DEVICELALTKEYMASK) | UInt(NX_DEVICERALTKEYMASK))
    raw &= ~(NSEvent.ModifierFlags.command.rawValue | UInt(NX_DEVICELCMDKEYMASK) | UInt(NX_DEVICERCMDKEYMASK))

    var flags = NSEvent.ModifierFlags(rawValue: raw)

    if mods.rawValue & GHOSTTY_MODS_SHIFT.rawValue != 0 {
        flags.insert(.shift)
        if mods.rawValue & GHOSTTY_MODS_SHIFT_RIGHT.rawValue != 0 {
            flags.formUnion(NSEvent.ModifierFlags(rawValue: UInt(NX_DEVICERSHIFTKEYMASK)))
        }
    }
    if mods.rawValue & GHOSTTY_MODS_CTRL.rawValue != 0 {
        flags.insert(.control)
        if mods.rawValue & GHOSTTY_MODS_CTRL_RIGHT.rawValue != 0 {
            flags.formUnion(NSEvent.ModifierFlags(rawValue: UInt(NX_DEVICERCTLKEYMASK)))
        }
    }
    if mods.rawValue & GHOSTTY_MODS_ALT.rawValue != 0 {
        flags.insert(.option)
        if mods.rawValue & GHOSTTY_MODS_ALT_RIGHT.rawValue != 0 {
            flags.formUnion(NSEvent.ModifierFlags(rawValue: UInt(NX_DEVICERALTKEYMASK)))
        }
    }
    if mods.rawValue & GHOSTTY_MODS_SUPER.rawValue != 0 {
        flags.insert(.command)
        if mods.rawValue & GHOSTTY_MODS_SUPER_RIGHT.rawValue != 0 {
            flags.formUnion(NSEvent.ModifierFlags(rawValue: UInt(NX_DEVICERCMDKEYMASK)))
        }
    }

    return flags
}

// MARK: - Key event text helpers

func textForGhosttyKeyEvent(_ event: NSEvent) -> String? {
    guard let characters = event.characters, !characters.isEmpty else { return nil }

    if characters.count == 1, let scalar = characters.unicodeScalars.first {
        if isGhosttyControlCharacterScalar(scalar) {
            if event.modifierFlags.contains(.control) {
                return event.characters(byApplyingModifiers: event.modifierFlags.subtracting(.control))
            }
        }

        if scalar.value >= 0xF700 && scalar.value <= 0xF8FF {
            return nil
        }
    }

    return characters
}

func shouldSendGhosttyText(_ text: String) -> Bool {
    guard !text.isEmpty else { return false }
    if text.count == 1, let scalar = text.unicodeScalars.first {
        return !isGhosttyControlCharacterScalar(scalar)
    }
    return true
}

func isGhosttyControlCharacterScalar(_ scalar: UnicodeScalar) -> Bool {
    scalar.value < 0x20 || scalar.value == 0x7F
}

// MARK: - Menu binding check

func ghosttyShouldAttemptMenu(
    flags: ghostty_binding_flags_e,
    hasActiveKeySequence: Bool,
    hasActiveKeyTable: Bool
) -> Bool {
    if hasActiveKeySequence || hasActiveKeyTable {
        return false
    }

    let rawFlags = flags.rawValue
    let isAll = (rawFlags & GHOSTTY_BINDING_FLAGS_ALL.rawValue) != 0
    let isPerformable = (rawFlags & GHOSTTY_BINDING_FLAGS_PERFORMABLE.rawValue) != 0
    let isConsumed = (rawFlags & GHOSTTY_BINDING_FLAGS_CONSUMED.rawValue) != 0
    return !isAll && !isPerformable && isConsumed
}

// MARK: - Equivalent key resolution

func resolveGhosttyEquivalentKey(
    charactersIgnoringModifiers: String?,
    characters: String?,
    modifierFlags: NSEvent.ModifierFlags,
    eventTimestamp: TimeInterval,
    lastPerformKeyEvent: TimeInterval?
) -> TreemuxGhosttyEquivalentKeyResolution {
    switch charactersIgnoringModifiers {
    case "\r":
        guard modifierFlags.contains(.control) else {
            return TreemuxGhosttyEquivalentKeyResolution(equivalent: nil, nextLastPerformKeyEvent: lastPerformKeyEvent)
        }
        return TreemuxGhosttyEquivalentKeyResolution(equivalent: "\r", nextLastPerformKeyEvent: nil)

    case "/":
        guard modifierFlags.contains(.control),
              modifierFlags.isDisjoint(with: [.shift, .command, .option]) else {
            return TreemuxGhosttyEquivalentKeyResolution(equivalent: nil, nextLastPerformKeyEvent: lastPerformKeyEvent)
        }
        return TreemuxGhosttyEquivalentKeyResolution(equivalent: "_", nextLastPerformKeyEvent: nil)

    default:
        guard eventTimestamp != 0 else {
            return TreemuxGhosttyEquivalentKeyResolution(equivalent: nil, nextLastPerformKeyEvent: lastPerformKeyEvent)
        }

        guard modifierFlags.contains(.command) || modifierFlags.contains(.control) else {
            return TreemuxGhosttyEquivalentKeyResolution(equivalent: nil, nextLastPerformKeyEvent: nil)
        }

        if let lastPerformKeyEvent, lastPerformKeyEvent == eventTimestamp {
            return TreemuxGhosttyEquivalentKeyResolution(
                equivalent: characters ?? "",
                nextLastPerformKeyEvent: nil
            )
        }

        return TreemuxGhosttyEquivalentKeyResolution(equivalent: nil, nextLastPerformKeyEvent: eventTimestamp)
    }
}

// MARK: - NSEvent key event extensions

extension NSEvent {
    func ghosttyKeyEvent(
        _ action: ghostty_input_action_e,
        translationMods: NSEvent.ModifierFlags? = nil,
        composing: Bool = false
    ) -> ghostty_input_key_s {
        var event = ghostty_input_key_s()
        event.action = action
        event.keycode = UInt32(keyCode)
        event.text = nil
        event.composing = composing
        event.mods = ghosttyMods(modifierFlags)
        event.consumed_mods = ghosttyMods((translationMods ?? modifierFlags).subtracting([.control, .command]))
        event.unshifted_codepoint = 0

        if type == .keyDown || type == .keyUp,
           let chars = characters(byApplyingModifiers: []),
           let codepoint = chars.unicodeScalars.first {
            event.unshifted_codepoint = codepoint.value
        }

        return event
    }
}
