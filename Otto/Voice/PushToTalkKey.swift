import AppKit
import CoreGraphics

// MARK: - The push-to-talk key, held anywhere in macOS
//
// Carbon hot keys (HotkeyManager) see key-downs of combinations only; a
// modifier held on its own and released needs a Core Graphics event tap.
// This one LISTENS (it never swallows a key) to flagsChanged and keyDown:
//
//   • the chosen key goes down → after `holdDelay` without any other key, it
//     counts as push-to-talk (`onPress`); Fn+← or ⌃⇧N never start a recording;
//   • any other key while waiting → not push-to-talk (nothing happens);
//   • any other key while recording → `onOtherKey` (Esc cancels);
//   • the key comes up → `onRelease`;
//   • two quick taps → `onDoubleTap`: recording LOCKED, hands free; the next
//     tap → `onLockedTap` (finish), Esc cancels (Marcello, 2026-11-15).
//
// Needs the Input Monitoring permission (CGPreflightListenEventAccess). Fn is
// the default, as in Wispr Flow; macOS may also bind 🌐 to emoji or
// dictation, which Settings › Dictation explains.

/// Which key push-to-talk listens to: ONE key, held. fn by default; any
/// modifier (left or right, by its own keycode) or an F-key can be recorded
/// in Settings (ShortcutRecorder, Marcello 2026-11-30). Stored as its
/// keycode; the three named choices it used to be ("fn", "rightOption",
/// "rightControl") still decode.
struct DictationKey: Codable, Hashable, Sendable, CustomStringConvertible {
    let keyCode: Int64

    static let fn = DictationKey(keyCode: 63)
    static let rightOption = DictationKey(keyCode: 61)
    static let rightControl = DictationKey(keyCode: 62)

    /// The modifier keys, by keycode, and the flag each sets.
    private static let modifierFlags: [Int64: CGEventFlags] = [
        63: .maskSecondaryFn,
        54: .maskCommand, 55: .maskCommand, 56: .maskShift, 60: .maskShift,
        58: .maskAlternate, 61: .maskAlternate, 59: .maskControl, 62: .maskControl,
    ]

    var isModifier: Bool { Self.modifierFlags[keyCode] != nil }
    var isFn: Bool { keyCode == 63 }
    /// A key that can be held for dictation: a modifier or an F-key — never
    /// a key that types, which would stop typing.
    var isUsable: Bool { isModifier || KeyNames.functionKeys.contains(Int(keyCode)) }

    /// The flag it sets, for a modifier.
    var flag: CGEventFlags { Self.modifierFlags[keyCode] ?? [] }

    /// Which side, for the modifiers that come in pairs.
    private var side: String? {
        switch keyCode {
        case 54, 60, 61, 62: return L10n.t("key.right")
        case 55, 56, 58, 59: return L10n.t("key.left")
        default: return nil
        }
    }

    /// The glyph shown on keycaps and in copy: "fn", "⌥", "F5".
    var glyph: String { KeyNames.name(for: Int(keyCode)) }

    /// The name in a list: "Fn / 🌐", "Right ⌥".
    var title: String {
        if isFn { return "Fn / \u{1F310}" }
        return side.map { "\($0) \(glyph)" } ?? glyph
    }

    var description: String { title }

    init(keyCode: Int64) { self.keyCode = keyCode }

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if let code = try? container.decode(Int64.self) { keyCode = code; return }
        switch try container.decode(String.self) {
        case "rightOption": self = .rightOption
        case "rightControl": self = .rightControl
        default: self = .fn
        }
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(keyCode)
    }
}

@MainActor
final class PushToTalkKey {
    static let shared = PushToTalkKey()

    var onPress: () -> Void = {}
    var onRelease: () -> Void = {}
    /// Another key while recording: its keycode (Esc = 53 cancels).
    var onOtherKey: (Int64) -> Void = { _ in }
    /// Two taps in quick succession.
    var onDoubleTap: () -> Void = {}
    /// The key tapped while a locked recording runs.
    var onLockedTap: () -> Void = {}
    /// Set by PushToTalkDictation while a locked recording runs.
    var isLocked = false
    /// Settings is recording a shortcut (ShortcutRecorder): no dictation,
    /// and no key swallowed — the recorder must see fn too.
    var isPaused = false {
        didSet { if isPaused { reset() } }
    }

    /// How long the key must be held alone before it counts.
    private let holdDelay: TimeInterval = 0.25
    /// The most time between the first tap's release and the second press.
    private let doubleTapWindow: TimeInterval = 0.35
    private var lastTap: Date?
    /// The press was a tap's job (lock, finish): its release means nothing.
    private var swallowRelease = false

    private var tap: CFMachPort?
    private var source: CFRunLoopSource?
    private(set) var key: DictationKey = .fn
    private var isDown = false
    private var isActive = false
    private var pending: DispatchWorkItem?

    var isRunning: Bool { tap != nil }
    /// The tap can swallow events (an active HID tap, with Accessibility):
    /// the Fn key's own presses never reach macOS, so its dictation, emoji
    /// and input-source switch stay quiet while Otto owns the key.
    private(set) var isIntercepting = false
    /// The key event macOS sends for 🌐 itself, after Fn's flag change.
    private static let globeKeyCode: Int64 = 179
    /// Fn presses seen, for `ptt-status`.
    private(set) var fnEvents = 0
    private var fnWasDown = false

    /// Allowed to hear the key: Accessibility (an active tap, the way Otto
    /// asks for it now — 2026-12-06) or Input Monitoring (a listen-only tap,
    /// how earlier versions asked). Either is enough.
    static var hasPermission: Bool { TextTarget.hasPermission || CGPreflightListenEventAccess() }

    /// Asks for Input Monitoring (macOS shows its own prompt once, then the
    /// person grants it in System Settings).
    @discardableResult
    static func requestPermission() -> Bool { CGRequestListenEventAccess() }

    /// Starts listening for `key`, if the permission is there. Idempotent.
    func start(key: DictationKey) {
        self.key = key
        guard tap == nil else { return }
        guard Self.hasPermission else {
            VoiceTranscriber.log.info("push-to-talk: neither Accessibility nor Input Monitoring yet")
            return
        }
        var mask = CGEventMask((1 << CGEventType.flagsChanged.rawValue) | (1 << CGEventType.keyDown.rawValue)
                              | (1 << CGEventType.keyUp.rawValue))
        #if DEBUG || OTTO_LAB
        // Otto Lab: also the "system defined" events (media keys, the
        // dictation key, some keyboards' own Fn), traced only — to find
        // what a second Fn key sends (Marcello, 2026-11-30).
        mask |= CGEventMask(1 << 14)
        #endif
        // macOS keeps 🌐 for itself too (double press = Apple's dictation)
        // and writing its preferences does not reach the running system
        // (2026-11-15). So the first choice is to catch Fn before macOS
        // does: an active tap at the HID level, which needs Accessibility.
        // Without it, listen only — Otto still works, alongside macOS.
        let active = TextTarget.hasPermission
            ? CGEvent.tapCreate(tap: .cghidEventTap, place: .headInsertEventTap, options: .defaultTap,
                                eventsOfInterest: mask, callback: Self.callback, userInfo: nil)
            : nil
        let created = active ?? CGEvent.tapCreate(tap: .cgSessionEventTap, place: .headInsertEventTap,
                                                  options: .listenOnly, eventsOfInterest: mask,
                                                  callback: Self.callback, userInfo: nil)
        guard let tap = created else {
            // Input Monitoring reads as granted but macOS refuses the tap: a
            // stale grant (an older build of Otto) — remove Otto from the
            // list and add it again.
            VoiceTranscriber.log.error("push-to-talk: event tap refused despite Input Monitoring")
            return
        }
        VoiceTranscriber.log.info("push-to-talk: listening for \(key.title, privacy: .public), intercepting \(active != nil, privacy: .public)")
        isIntercepting = active != nil
        self.tap = tap
        source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0)
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: tap, enable: true)
    }

    func stop() {
        if let source { CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes) }
        if let tap { CGEvent.tapEnable(tap: tap, enable: false) }
        tap = nil
        source = nil
        isIntercepting = false
        reset()
    }

    /// A new key from Settings.
    func change(to key: DictationKey) {
        self.key = key
        reset()
    }

    private func reset() {
        pending?.cancel()
        pending = nil
        if isActive { isActive = false; onRelease() }
        isDown = false
        lastTap = nil
        swallowRelease = false
    }

    // The tap's C callback: runs on the main run loop, so hop straight in.
    private static let callback: CGEventTapCallBack = { _, type, event, _ in
        let keyCode = event.getIntegerValueField(.keyboardEventKeycode)
        let flags = event.flags
        #if DEBUG || OTTO_LAB
        if type.rawValue == 14, let ns = NSEvent(cgEvent: event) {
            // A special key: its subtype and the key it carries (data1's top half).
            let line = "SYSTEM subtype=\(ns.subtype.rawValue) data1=\(String(ns.data1, radix: 16)) "
                + "key=\((ns.data1 & 0xFFFF0000) >> 16) state=\((ns.data1 & 0xFF00) >> 8)"
            MainActor.assumeIsolated { PushToTalkKey.shared.note(line) }
            return Unmanaged.passUnretained(event)
        }
        #endif
        let isRepeat = event.getIntegerValueField(.keyboardEventAutorepeat) != 0
        let swallow = MainActor.assumeIsolated { () -> Bool in
            let key = PushToTalkKey.shared
            key.handle(type: type, keyCode: keyCode, flags: flags, isRepeat: isRepeat)
            return key.shouldSwallow(type: type, keyCode: keyCode, flags: flags)
        }
        return swallow ? nil : Unmanaged.passUnretained(event)
    }

    /// The Fn key's own press and release (its flag flipping), when Otto
    /// owns Fn and can intercept. Fn+← and the like are untouched: those are
    /// key events carrying the flag, not flag changes.
    private func shouldSwallow(type: CGEventType, keyCode: Int64, flags: CGEventFlags) -> Bool {
        if isPaused { return false }
        if type == .keyDown || type == .keyUp {
            // An F-key held for dictation: it must not also do its own thing.
            if !key.isModifier, keyCode == key.keyCode { return isIntercepting }
            // The 🌐 key event macOS adds on release: what starts its
            // dictation, emoji or input switch.
            return keyCode == Self.globeKeyCode && isIntercepting && key.isFn
        }
        guard type == .flagsChanged else { return false }
        let fnDown = flags.contains(.maskSecondaryFn)
        defer { fnWasDown = fnDown }
        guard fnDown != fnWasDown else { return false }
        fnEvents += 1
        return isIntercepting && key.isFn
    }

    #if DEBUG || OTTO_LAB
    /// The last events and decisions, for `ptt-status` (/tmp/otto-ptt-log.txt).
    var trace: [String] = []
    func note(_ line: String) {
        let t = String(format: "%.3f", Date().timeIntervalSince1970.truncatingRemainder(dividingBy: 1000))
        trace.append("\(t) \(line)")
        if trace.count > 600 { trace.removeFirst(trace.count - 600) }
    }
    /// Feeds a double tap of the current key through the same logic.
    func simulateDoubleTap() {
        let flag = key.flag
        let code: Int64 = key.keyCode
        let steps: [(TimeInterval, Bool)] = [(0, true), (0.09, false), (0.25, true), (0.34, false)]
        for (at, down) in steps {
            DispatchQueue.main.asyncAfter(deadline: .now() + at) {
                self.handle(type: .flagsChanged, keyCode: code, flags: down ? flag : [])
            }
        }
    }
    #else
    func note(_ line: String) {}
    #endif

    private func handle(type: CGEventType, keyCode: Int64, flags: CGEventFlags, isRepeat: Bool = false) {
        // Settings is recording a shortcut: every key is the recorder's.
        if isPaused { return }
        // An F-key held for dictation: its own key-down and key-up are the
        // press and release; a repeat while held means nothing.
        if !key.isModifier, keyCode == key.keyCode, type == .keyDown || type == .keyUp {
            if type == .keyDown, isRepeat { return }
            let chord: CGEventFlags = [.maskCommand, .maskControl, .maskAlternate, .maskShift]
            if type == .keyDown, !isDown, !flags.intersection(chord).isEmpty { return }
            keyChanged(down: type == .keyDown)
            return
        }
        note("type=\(type.rawValue) code=\(keyCode) fn=\(flags.contains(.maskSecondaryFn)) "
             + "flags=\(String(flags.rawValue, radix: 16)) down=\(isDown) active=\(isActive) locked=\(isLocked) "
             + "pending=\(pending != nil) lastTap=\(lastTap.map { String(format: "%.3f", Date().timeIntervalSince($0)) } ?? "-")")
        switch type {
        case .tapDisabledByTimeout, .tapDisabledByUserInput:
            // macOS turns a slow tap off; turn it back on.
            if let tap { CGEvent.tapEnable(tap: tap, enable: true) }
        case .keyDown where keyCode == Self.globeKeyCode, .keyUp:
            // The 🌐 key's own key event, sent right after Fn goes up — not
            // another key, so it must not break the double tap (the trace of
            // 2026-11-15: it cleared every first tap).
            break
        case .keyDown:
            lastTap = nil
            if isActive || isLocked { onOtherKey(keyCode) }
            else if isDown { pending?.cancel(); pending = nil }   // a chord, not push-to-talk
        case .flagsChanged:
            guard key.isModifier else { return }
            // Fn has no keycode of its own worth trusting; the other
            // modifiers do, so the other side's key never triggers.
            if !key.isFn, keyCode != key.keyCode, !isDown { return }
            let down = flags.contains(key.flag)
            if down, isDown, !isActive {
                // Another modifier joined the held key: a chord.
                let others: CGEventFlags = [.maskShift, .maskCommand, .maskAlternate, .maskControl, .maskSecondaryFn]
                if !flags.intersection(others.subtracting(key.flag)).isEmpty { pending?.cancel(); pending = nil }
                return
            }
            keyChanged(down: down)
        default:
            break
        }
    }

    /// The held key went down or up — a modifier's flag or an F-key.
    private func keyChanged(down: Bool) {
        if down, !isDown {
            isDown = true
            if isLocked {
                swallowRelease = true
                onLockedTap()
                return
            }
            if let last = lastTap, Date().timeIntervalSince(last) < doubleTapWindow {
                lastTap = nil
                swallowRelease = true
                onDoubleTap()
                return
            }
            let work = DispatchWorkItem { [weak self] in
                guard let self, self.isDown, !self.isActive else { return }
                self.isActive = true
                self.onPress()
            }
            pending = work
            DispatchQueue.main.asyncAfter(deadline: .now() + holdDelay, execute: work)
        } else if !down, isDown {
            isDown = false
            if swallowRelease { swallowRelease = false; return }
            // Released before the hold counted, with no chord: a tap.
            let wasTap = !isActive && pending != nil
            pending?.cancel()
            pending = nil
            if isActive { isActive = false; onRelease() }
            else if wasTap { lastTap = Date() }
        }
    }
}

/// macOS's own uses of 🌐, which fire alongside Otto's and win the screen:
/// "Press 🌐 key to" (input source, emoji, Apple's dictation) and Apple
/// Dictation's "Press 🌐 twice" shortcut — the green mic that appeared on a
/// double tap (Marcello, 2026-11-15). Read, never written: they are the
/// person's settings, and Settings › Dictation shows how to turn them off,
/// as Wispr Flow asks too.
enum GlobeKeyConflict {
    /// "Press 🌐 key to" is anything but Do Nothing.
    static var globePress: Bool {
        (UserDefaults(suiteName: "com.apple.HIToolbox")?.object(forKey: "AppleFnUsageType") as? Int ?? 0) != 0
    }

    /// Apple Dictation's shortcut is "Press 🌐 twice" (symbolic hot key 164,
    /// the secondary-Fn modifier).
    static var dictationDoubleTap: Bool {
        guard let keys = UserDefaults(suiteName: "com.apple.symbolichotkeys")?
                .dictionary(forKey: "AppleSymbolicHotKeys"),
              let entry = keys["164"] as? [String: Any],
              (entry["enabled"] as? Int ?? (entry["enabled"] as? Bool == true ? 1 : 0)) != 0,
              let value = entry["value"] as? [String: Any],
              let parameters = value["parameters"] as? [Int], let first = parameters.first
        else { return false }
        return first == Int(CGEventFlags.maskSecondaryFn.rawValue)
    }

    static var isPresent: Bool { globePress || dictationDoubleTap }
}
