import AppKit
import SwiftUI

// MARK: - Record a shortcut, the way Raycast does
//
// Marcello, 2026-11-30: every global shortcut — and the dictation key — has a
// default, and can be recorded anew. The field shows the keys; a click (or
// Space/⏎ with it focused) starts recording: "Press a shortcut…", the
// modifiers light up as they are held, and the first full combination is
// taken. Esc cancels; ✕ clears it (for dictation: back to fn).
//
//   • A combination needs ⌘, ⌃ or ⌥ (⇧ alone would steal a letter), unless
//     it is an F-key; one already used by another of Otto's shortcuts, or
//     held by another app, is refused with the reason, and recording goes on.
//   • The dictation key is ONE key held: a modifier pressed and released on
//     its own (fn, right ⌥, left ⌘…) or an F-key.
//
// While recording, Otto's own hot keys and push-to-talk are paused, so the
// keys reach the recorder instead of opening the notch or dictating.

struct ShortcutRecorder: View {
    enum Kind: Equatable {
        case action(ShortcutAction)
        case dictation
    }

    let kind: Kind
    @ObservedObject private var app = AppState.shared
    @State private var recording = false
    @State private var live: [String] = []
    @State private var problem: String?
    @State private var monitor: Any?
    // Dictation: the modifiers held now, the first of them, and whether
    // another joined it (a chord, not one key).
    @State private var held: Set<Int64> = []
    @State private var candidate: Int64?
    @State private var chord = false

    init(_ kind: Kind) { self.kind = kind }

    var body: some View {
        VStack(alignment: .trailing, spacing: 4) {
            HStack(spacing: 6) {
                Button { recording ? stop() : start() } label: { field }
                    .buttonStyle(.plain)
                    .help(recording ? "Press the keys, or Esc to cancel" : "Click to record a new shortcut")
                if showsClear {
                    Button { clear() } label: {
                        Image(systemName: "xmark.circle.fill").foregroundStyle(.tertiary)
                    }
                    .buttonStyle(.plain)
                    .help(kind == .dictation ? "Back to fn" : "Remove this shortcut")
                }
            }
            // Another keyboard's Fn (and some of its keys) never reach the
            // Mac at all — the keyboard keeps them (Marcello, 2026-12-03).
            if recording, kind == .dictation, live.isEmpty, problem == nil {
                Text("Nothing happens? That keyboard keeps the key to itself \u{2014} try another.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .multilineTextAlignment(.trailing)
            }
            if let note = problem ?? refusedNote {
                Text(note)
                    .font(.caption)
                    .foregroundStyle(problem != nil ? .red : .orange)
                    .fixedSize(horizontal: false, vertical: true)
                    .multilineTextAlignment(.trailing)
            }
        }
        .onDisappear { stop() }
    }

    // MARK: Field

    private var field: some View {
        HStack(spacing: 4) {
            if recording {
                if live.isEmpty {
                    Text(kind == .dictation ? "Press the key\u{2026}" : "Press a shortcut\u{2026}")
                        .foregroundStyle(.secondary)
                } else {
                    caps(live)
                }
            } else if let current = currentCaps {
                caps(current)
            } else {
                Text("Record Shortcut").foregroundStyle(.secondary)
            }
        }
        .font(.callout)
        .padding(.horizontal, 8)
        .frame(minWidth: 120, minHeight: 26)
        .background(.quaternary.opacity(recording ? 0.4 : 1), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 7, style: .continuous)
            .strokeBorder(recording ? Color.accentColor : .clear, lineWidth: 1.5))
        .contentShape(Rectangle())
        .animation(.easeOut(duration: 0.12), value: recording)
    }

    private func caps(_ keys: [String]) -> some View {
        HStack(spacing: 3) {
            ForEach(Array(keys.enumerated()), id: \.offset) { _, key in
                Text(key)
                    .frame(minWidth: 14)
                    .padding(.horizontal, 5)
                    .padding(.vertical, 2)
                    .background(.background.opacity(0.6), in: RoundedRectangle(cornerRadius: 5, style: .continuous))
            }
        }
    }

    private var currentCaps: [String]? {
        switch kind {
        case .action(let action): return action.combo?.caps
        case .dictation: return [app.settings.dictationKey.title]
        }
    }

    private var showsClear: Bool {
        guard !recording else { return false }
        switch kind {
        case .action(let action): return action.combo != nil
        case .dictation: return app.settings.dictationKey != .fn
        }
    }

    private var refusedNote: String? {
        guard !recording, case .action(let action) = kind,
              HotkeyManager.shared.refused.contains(action) else { return nil }
        return "Another app uses this shortcut. Record a different one."
    }

    // MARK: Recording

    private func start() {
        problem = nil
        live = []
        held = []
        candidate = nil
        chord = false
        recording = true
        HotkeyManager.shared.suspend()
        PushToTalkKey.shared.isPaused = true
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .flagsChanged]) { event in
            handle(event)
            return nil
        }
    }

    private func stop() {
        guard recording else { return }
        recording = false
        live = []
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        PushToTalkKey.shared.isPaused = false
        HotkeyManager.shared.resume()
    }

    private func clear() {
        problem = nil
        switch kind {
        case .action(let action):
            app.updateSettings { $0.shortcuts[action.rawValue] = .some(nil) }
        case .dictation:
            app.updateSettings { $0.dictationKey = .fn }
        }
    }

    private func handle(_ event: NSEvent) {
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        if event.type == .keyDown, event.keyCode == 53, flags.intersection([.command, .control, .option, .shift]).isEmpty {
            stop()
            return
        }
        switch kind {
        case .action(let action): record(event, flags: flags, for: action)
        case .dictation: recordKey(event)
        }
    }

    private func record(_ event: NSEvent, flags: NSEvent.ModifierFlags, for action: ShortcutAction) {
        let modifiers = KeyCombo.carbon(flags)
        guard event.type == .keyDown else {
            live = KeyCombo.modifierSymbols(modifiers)
            return
        }
        let combo = KeyCombo(keyCode: UInt32(event.keyCode), modifiers: modifiers)
        live = combo.caps
        guard combo.isUsableGlobally else {
            problem = "Add \u{2318}, \u{2303} or \u{2325} \u{2014} or use an F-key."
            return
        }
        if let other = ShortcutAction.allCases.first(where: { $0 != action && $0.combo == combo }) {
            problem = "Already used for \u{201C}\(other.title)\u{201D}."
            return
        }
        if combo != action.combo, !HotkeyManager.shared.isFree(combo) {
            problem = "Another app or macOS uses \(combo.display)."
            return
        }
        problem = nil
        stop()
        app.updateSettings {
            if combo == action.defaultCombo { $0.shortcuts[action.rawValue] = nil }
            else { $0.shortcuts[action.rawValue] = .some(combo) }
        }
    }

    /// One key, held: a modifier pressed and released alone, or an F-key.
    private func recordKey(_ event: NSEvent) {
        let code = Int64(event.keyCode)
        if event.type == .flagsChanged {
            let key = DictationKey(keyCode: code)
            guard key.isModifier, let flags = event.cgEvent?.flags else { return }
            if flags.contains(key.flag) {
                if held.isEmpty { candidate = code; chord = false } else { chord = true }
                held.insert(code)
            } else {
                held.remove(code)
                if held.isEmpty {
                    if let first = candidate, !chord { commit(DictationKey(keyCode: first)); return }
                    if chord { problem = "One key on its own \u{2014} not a combination." }
                    candidate = nil
                    chord = false
                }
            }
            live = held.sorted().map { DictationKey(keyCode: $0).title }
            return
        }
        // A key that types: while a modifier is held it is a chord.
        if !held.isEmpty { chord = true; return }
        let key = DictationKey(keyCode: code)
        guard key.isUsable else {
            live = [key.glyph]
            problem = "Choose a key that doesn\u{2019}t type: fn, \u{2325}, \u{2303}, \u{2318}, \u{21E7} or an F-key."
            return
        }
        commit(key)
    }

    private func commit(_ key: DictationKey) {
        problem = nil
        stop()
        app.updateSettings { $0.dictationKey = key }
    }
}
