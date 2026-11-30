import Foundation
import AppKit
import Carbon.HIToolbox

// MARK: - HotkeyManager — Global shortcuts via Carbon RegisterEventHotKey
//
// Carbon Hot Keys work ALWAYS:
// ✅ No Accessibility permission needed
// ✅ Works when app is active OR background
// ✅ Works with accessory apps (no dock icon)
// ✅ Survives app activation/deactivation
//
// Shortcuts are intentionally limited to Otto's to-do and notes flows. The
// former screenshot-capture bindings were retired with the product pivot.

@MainActor
class HotkeyManager {
    static let shared = HotkeyManager()

    /// The global new-to-do shortcut as it is shown to people. One source for
    /// every place that prints it — the onboarding once showed ⌥⌘N, which was
    /// never the binding. Follows what was recorded in Settings › Shortcuts.
    static var quickEntryDisplay: String { ShortcutAction.newTodo.combo?.display ?? "" }

    /// False when another app already owns ⌃⇧N and the registration failed —
    /// the onboarding then offers a way past its shortcut step (v3 §4.4).
    private(set) var quickEntryRegistered = false

    /// Shortcuts macOS refused (another app owns the combination), for
    /// Settings to say so beside them.
    private(set) var refused: Set<ShortcutAction> = []

    private var hotKeyRefs: [EventHotKeyRef?] = []
    private var eventHandler: EventHandlerRef?

    // Signature for our hot keys (ASCII "OTTO")
    private let signature: FourCharCode = {
        let chars: [UInt8] = [0x4F, 0x54, 0x54, 0x4F] // "OTTO"
        return FourCharCode(chars[0]) << 24 | FourCharCode(chars[1]) << 16 | FourCharCode(chars[2]) << 8 | FourCharCode(chars[3])
    }()

    // Hot key IDs
    private static func id(for action: ShortcutAction) -> HotKeyID {
        switch action {
        case .newTodo: return .openNotes
        case .toggleNewTodo: return .quickEntry
        case .openTodos: return .openTodos
        case .openNotes: return .openNotesSpace
        case .openVoice: return .openVoice
        }
    }

    private enum HotKeyID: UInt32 {
        case openNotes = 6        // ⌃⇧N — expand notch on the Notes tab
        case quickEntry = 8       // ⌥Space — global to-do quick entry (KB-1)
        case openTodos = 9        // ⌃⇧T — expand notch on the To-do tab
        case openNotesSpace = 10  // ⌃⇧E — expand notch on the Notes space
        case joinMeeting = 11     // ⌘↩ — only while a meeting alert is up
        case openVoice = 12       // ⌃⇧D — expand notch on the Voice page
    }

    private var joinHotKeyRef: EventHotKeyRef?
    /// The last registration's result, for diagnostics (noErr = 0).
    private(set) var joinHotKeyStatus: OSStatus = 0
    var joinHotKeyActive: Bool { joinHotKeyRef != nil }

    /// ⌘↩ joins the alerting meeting from any app. Registered only for the
    /// alert's lifetime, so ⌘↩ belongs to every other app the rest of the time.
    func setJoinHotKey(_ active: Bool) {
        if active, joinHotKeyRef == nil, eventHandler != nil {
            let id = EventHotKeyID(signature: signature, id: HotKeyID.joinMeeting.rawValue)
            var ref: EventHotKeyRef?
            let status = RegisterEventHotKey(UInt32(kVK_Return), UInt32(cmdKey), id,
                                             GetApplicationEventTarget(), 0, &ref)
            if status == noErr { joinHotKeyRef = ref }
            joinHotKeyStatus = status
        } else if !active, let ref = joinHotKeyRef {
            UnregisterEventHotKey(ref)
            joinHotKeyRef = nil
        }
    }

    func start() {
        guard eventHandler == nil else { return }

        // Install Carbon event handler for hot key events
        var eventType = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))

        let handler: EventHandlerUPP = { _, event, _ -> OSStatus in
            var hotKeyID = EventHotKeyID()
            let err = GetEventParameter(event, EventParamName(kEventParamDirectObject),
                                        EventParamType(typeEventHotKeyID), nil,
                                        MemoryLayout<EventHotKeyID>.size, nil, &hotKeyID)
            guard err == noErr else { return OSStatus(eventNotHandledErr) }

            Task { @MainActor in
                HotkeyManager.shared.handleHotKey(id: hotKeyID.id)
            }
            return noErr
        }

        InstallEventHandler(GetApplicationEventTarget(), handler, 1, &eventType, nil, &eventHandler)

        // Each from Settings › Shortcuts, or its default (ShortcutAction):
        // ⌃⇧N new to-do, ⌥⌘N the new to-do field, ⌃⇧T To-dos, ⌃⇧E Notes
        // (E, not N: ⌃⇧N is the one onboarding teaches), ⌃⇧D Voice.
        registerAll()
        print("[HotkeyManager] Carbon hot keys registered. No Accessibility permission needed.")
    }

    private func registerAll() {
        quickEntryRegistered = false
        refused = []
        for action in ShortcutAction.allCases {
            guard let combo = action.combo else { continue }
            if !registerHotKey(id: Self.id(for: action), keyCode: combo.keyCode, modifiers: combo.modifiers) {
                refused.insert(action)
            }
        }
    }

    private func unregisterAll() {
        for ref in hotKeyRefs { if let ref { UnregisterEventHotKey(ref) } }
        hotKeyRefs.removeAll()
    }

    /// A shortcut was recorded: the new set, at once.
    func reload() {
        guard eventHandler != nil, !isSuspended else { return }
        unregisterAll()
        registerAll()
    }

    /// Settings is recording a shortcut: none of Otto's fire meanwhile, so
    /// pressing ⌃⇧N records it instead of opening the notch.
    private(set) var isSuspended = false
    func suspend() {
        guard !isSuspended else { return }
        isSuspended = true
        unregisterAll()
    }
    func resume() {
        guard isSuspended else { return }
        isSuspended = false
        reload()
    }

    /// Would macOS give us this combination? Registered for a moment under a
    /// spare id and released; false when another app holds it.
    func isFree(_ combo: KeyCombo) -> Bool {
        let probe = EventHotKeyID(signature: signature, id: 99)
        var ref: EventHotKeyRef?
        let status = RegisterEventHotKey(combo.keyCode, combo.modifiers, probe, GetApplicationEventTarget(), 0, &ref)
        if let ref { UnregisterEventHotKey(ref) }
        return status == noErr
    }

    func stop() {
        unregisterAll()
        setJoinHotKey(false)

        if let handler = eventHandler {
            RemoveEventHandler(handler)
            eventHandler = nil
        }
    }

    // MARK: - Register a single hot key

    @discardableResult
    private func registerHotKey(id: HotKeyID, keyCode: UInt32, modifiers: UInt32) -> Bool {
        let hotKeyID = EventHotKeyID(signature: signature, id: id.rawValue)
        var ref: EventHotKeyRef?
        let status = RegisterEventHotKey(keyCode, modifiers, hotKeyID, GetApplicationEventTarget(), 0, &ref)
        if status == noErr {
            hotKeyRefs.append(ref)
            if id == .openNotes { quickEntryRegistered = true }
            return true
        }
        print("[HotkeyManager] Failed to register hotkey \(id): \(status)")
        return false
    }

    // MARK: - Handle hot key press

    private func handleHotKey(id: UInt32) {
        guard let hotKey = HotKeyID(rawValue: id) else { return }

        switch hotKey {
        case .openNotes:
            print("[HotkeyManager] ⌃⇧N → new to-do (creation)")
            Task { @MainActor in
                // The onboarding's shortcut step is practising this very key:
                // there it lights the keycaps, and opening the notch on top of
                // the lesson would bury it.
                if !OnboardingWindowController.capturesQuickEntry {
                    NotchController.shared.openCreateFresh()
                }
                NotificationCenter.default.post(name: .quickEntryFired, object: nil)
            }

        case .openNotesSpace:
            print("[HotkeyManager] \u{2303}\u{21E7}E \u{2192} Notes space")
            Task { @MainActor in
                NotchController.shared.triggerExpand(trigger: .hotkey)
                NotesStore.shared.enterSpace()
                // The space opens ready to write, and typing needs real
                // keyboard focus — the panel is a non-activating window in an
                // accessory app, so being "key within Otto" is not enough.
                NotchController.shared.makeKeyForTyping()
            }

        case .openVoice:
            Task { @MainActor in
                NotchController.shared.triggerExpand(trigger: .hotkey)
                VoiceSpace.shared.open()
                NotchController.shared.makeKeyForTyping()
            }

        case .quickEntry:
            print("[HotkeyManager] ⌥⌘N → notch creation tab")
            Task { @MainActor in
                // Design PRD §3: one creation surface — the panel's "+" tab.
                NotchController.shared.toggleCreate()
                NotificationCenter.default.post(name: .quickEntryFired, object: nil)
            }

        case .joinMeeting:
            CalendarStore.shared.join()

        case .openTodos:
            print("[HotkeyManager] ⌃⇧T → Notch on To-dos")
            Task { @MainActor in
                NotchController.shared.triggerExpand(trigger: .hotkey)
                // Opening IS the intent to interact: the caret lands in the
                // draft row so typing works immediately, and — since a
                // nonactivating panel never takes focus on its own — this is
                // also what lets Esc and every other shortcut reach the
                // panel at all (keyboard-first, Thomas 2026-09-01).
                NotchController.shared.makeKeyForTyping()
            }
        }
    }
}
