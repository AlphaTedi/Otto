import AppKit
import Carbon.HIToolbox

// MARK: - Shortcuts people can record
//
// Marcello, 2026-11-30, after Raycast: every global shortcut has a default,
// and each can be recorded anew in Settings › Shortcuts (ShortcutRecorder).
// Two kinds:
//
//   • KeyCombo — a combination for a Carbon hot key (HotkeyManager): ⌃⇧N;
//   • DictationKey — ONE key held for push-to-talk (PushToTalkKey): fn, a
//     right-hand modifier, any modifier, or an F-key.
//
// Stored in AppSettings (`shortcuts`, `dictationKey`); only what differs
// from the defaults is written.

/// The names keys are shown with, on keycaps and in copy.
enum KeyNames {
    private static let special: [Int: String] = [
        kVK_Return: "\u{21A9}", kVK_Tab: "\u{21E5}", kVK_Space: "Space", kVK_Delete: "\u{232B}",
        kVK_Escape: "Esc", kVK_ForwardDelete: "\u{2326}", kVK_Home: "\u{2196}", kVK_End: "\u{2198}",
        kVK_PageUp: "\u{21DE}", kVK_PageDown: "\u{21DF}", kVK_LeftArrow: "\u{2190}",
        kVK_RightArrow: "\u{2192}", kVK_UpArrow: "\u{2191}", kVK_DownArrow: "\u{2193}",
        kVK_F1: "F1", kVK_F2: "F2", kVK_F3: "F3", kVK_F4: "F4", kVK_F5: "F5", kVK_F6: "F6",
        kVK_F7: "F7", kVK_F8: "F8", kVK_F9: "F9", kVK_F10: "F10", kVK_F11: "F11", kVK_F12: "F12",
        kVK_F13: "F13", kVK_F14: "F14", kVK_F15: "F15", kVK_F16: "F16", kVK_F17: "F17",
        kVK_F18: "F18", kVK_F19: "F19", kVK_F20: "F20",
        kVK_Function: "fn", kVK_Command: "\u{2318}", kVK_RightCommand: "\u{2318}",
        kVK_Shift: "\u{21E7}", kVK_RightShift: "\u{21E7}", kVK_Option: "\u{2325}",
        kVK_RightOption: "\u{2325}", kVK_Control: "\u{2303}", kVK_RightControl: "\u{2303}",
        kVK_CapsLock: "\u{21EA}", kVK_Help: "Help", 0xB3: "\u{1F310}",
    ]

    static let functionKeys: Set<Int> = [kVK_F1, kVK_F2, kVK_F3, kVK_F4, kVK_F5, kVK_F6, kVK_F7, kVK_F8,
                                          kVK_F9, kVK_F10, kVK_F11, kVK_F12, kVK_F13, kVK_F14, kVK_F15,
                                          kVK_F16, kVK_F17, kVK_F18, kVK_F19, kVK_F20]

    /// The key's name: a symbol for the special keys, else the character it
    /// types on the current layout (so an Italian keyboard shows its own).
    static func name(for keyCode: Int) -> String {
        if let name = special[keyCode] { return name }
        return character(for: keyCode)?.uppercased() ?? "#\(keyCode)"
    }

    private static func character(for keyCode: Int) -> String? {
        guard let source = TISCopyCurrentKeyboardLayoutInputSource()?.takeRetainedValue(),
              let pointer = TISGetInputSourceProperty(source, kTISPropertyUnicodeKeyLayoutData) else { return nil }
        let data = Unmanaged<CFData>.fromOpaque(pointer).takeUnretainedValue() as Data
        return data.withUnsafeBytes { raw -> String? in
            guard let layout = raw.baseAddress?.assumingMemoryBound(to: UCKeyboardLayout.self) else { return nil }
            var dead: UInt32 = 0
            var chars = [UniChar](repeating: 0, count: 4)
            var length = 0
            let status = UCKeyTranslate(layout, UInt16(keyCode), UInt16(kUCKeyActionDisplay), 0,
                                        UInt32(LMGetKbdType()), OptionBits(kUCKeyTranslateNoDeadKeysBit),
                                        &dead, chars.count, &length, &chars)
            guard status == noErr, length > 0 else { return nil }
            let text = String(utf16CodeUnits: chars, count: length).trimmingCharacters(in: .whitespacesAndNewlines)
            return text.isEmpty ? nil : text
        }
    }
}

/// A key combination for a global hot key. Modifiers are Carbon's mask
/// (cmdKey, shiftKey, optionKey, controlKey).
struct KeyCombo: Codable, Hashable, Sendable {
    var keyCode: UInt32
    var modifiers: UInt32

    static func carbon(_ flags: NSEvent.ModifierFlags) -> UInt32 {
        var mask: UInt32 = 0
        if flags.contains(.command) { mask |= UInt32(cmdKey) }
        if flags.contains(.shift) { mask |= UInt32(shiftKey) }
        if flags.contains(.option) { mask |= UInt32(optionKey) }
        if flags.contains(.control) { mask |= UInt32(controlKey) }
        return mask
    }

    /// ⌃⌥⇧⌘, the order macOS menus use.
    static func modifierSymbols(_ modifiers: UInt32) -> [String] {
        var caps: [String] = []
        if modifiers & UInt32(controlKey) != 0 { caps.append("\u{2303}") }
        if modifiers & UInt32(optionKey) != 0 { caps.append("\u{2325}") }
        if modifiers & UInt32(shiftKey) != 0 { caps.append("\u{21E7}") }
        if modifiers & UInt32(cmdKey) != 0 { caps.append("\u{2318}") }
        return caps
    }

    /// One keycap each: ["⌃", "⇧", "N"].
    var caps: [String] { Self.modifierSymbols(modifiers) + [KeyNames.name(for: Int(keyCode))] }
    var display: String { caps.joined() }

    /// A global shortcut needs ⌘, ⌃ or ⌥ — ⇧ alone would take a letter
    /// from every text field — unless it is an F-key.
    var isUsableGlobally: Bool {
        KeyNames.functionKeys.contains(Int(keyCode))
            || modifiers & UInt32(cmdKey | controlKey | optionKey) != 0
    }
}

/// Otto's global shortcuts, each with its default.
enum ShortcutAction: String, CaseIterable, Identifiable, Sendable {
    case newTodo, toggleNewTodo, openTodos, openNotes, openVoice

    var id: String { rawValue }

    var title: String {
        switch self {
        case .newTodo: return "New to-do"
        case .toggleNewTodo: return "Show or hide the new to-do field"
        case .openTodos: return "Open To-dos"
        case .openNotes: return "Open Notes"
        case .openVoice: return "Open Voice"
        }
    }

    var defaultCombo: KeyCombo {
        let ctrlShift = UInt32(controlKey | shiftKey)
        switch self {
        case .newTodo: return KeyCombo(keyCode: UInt32(kVK_ANSI_N), modifiers: ctrlShift)
        // ⌥⌘N, not ⌥Space: launchers (Raycast, Alfred) claim ⌥Space.
        case .toggleNewTodo: return KeyCombo(keyCode: UInt32(kVK_ANSI_N), modifiers: UInt32(optionKey | cmdKey))
        case .openTodos: return KeyCombo(keyCode: UInt32(kVK_ANSI_T), modifiers: ctrlShift)
        case .openNotes: return KeyCombo(keyCode: UInt32(kVK_ANSI_E), modifiers: ctrlShift)
        case .openVoice: return KeyCombo(keyCode: UInt32(kVK_ANSI_D), modifiers: ctrlShift)
        }
    }

    /// What it is set to now: the recorded combo, nil when cleared.
    @MainActor
    var combo: KeyCombo? {
        if let stored = AppState.shared.settings.shortcuts[rawValue] { return stored }
        return defaultCombo
    }
}
