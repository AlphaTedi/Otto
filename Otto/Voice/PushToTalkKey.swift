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

/// Which key push-to-talk listens to.
enum DictationKey: String, Codable, CaseIterable, Identifiable, Sendable {
    case fn, rightOption, rightControl

    var id: String { rawValue }

    var title: String {
        switch self {
        case .fn: return "Fn / \u{1F310}"
        case .rightOption: return L10n.t("dictation.key.rightOption")
        case .rightControl: return L10n.t("dictation.key.rightControl")
        }
    }

    /// The glyph shown on keycaps and in copy.
    var glyph: String {
        switch self {
        case .fn: return "fn"
        case .rightOption: return "\u{2325}"
        case .rightControl: return "\u{2303}"
        }
    }

    /// The device-specific keycode of the modifier, for the right-hand keys.
    var keyCode: Int64? {
        switch self {
        case .fn: return nil
        case .rightOption: return 61
        case .rightControl: return 62
        }
    }

    var flag: CGEventFlags {
        switch self {
        case .fn: return .maskSecondaryFn
        case .rightOption: return .maskAlternate
        case .rightControl: return .maskControl
        }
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

    /// Input Monitoring, without asking.
    static var hasPermission: Bool { CGPreflightListenEventAccess() }

    /// Asks for Input Monitoring (macOS shows its own prompt once, then the
    /// person grants it in System Settings).
    @discardableResult
    static func requestPermission() -> Bool { CGRequestListenEventAccess() }

    /// Starts listening for `key`, if the permission is there. Idempotent.
    func start(key: DictationKey) {
        self.key = key
        guard tap == nil else { return }
        guard Self.hasPermission else {
            VoiceTranscriber.log.info("push-to-talk: no Input Monitoring yet")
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
        VoiceTranscriber.log.info("push-to-talk: listening for \(key.rawValue, privacy: .public), intercepting \(active != nil, privacy: .public)")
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
        let swallow = MainActor.assumeIsolated { () -> Bool in
            let key = PushToTalkKey.shared
            key.handle(type: type, keyCode: keyCode, flags: flags)
            return key.shouldSwallow(type: type, keyCode: keyCode, flags: flags)
        }
        return swallow ? nil : Unmanaged.passUnretained(event)
    }

    /// The Fn key's own press and release (its flag flipping), when Otto
    /// owns Fn and can intercept. Fn+← and the like are untouched: those are
    /// key events carrying the flag, not flag changes.
    private func shouldSwallow(type: CGEventType, keyCode: Int64, flags: CGEventFlags) -> Bool {
        // The 🌐 key event macOS adds on release: what starts its dictation,
        // emoji or input switch.
        if type == .keyDown || type == .keyUp {
            return keyCode == Self.globeKeyCode && isIntercepting && key == .fn
        }
        guard type == .flagsChanged else { return false }
        let fnDown = flags.contains(.maskSecondaryFn)
        defer { fnWasDown = fnDown }
        guard fnDown != fnWasDown else { return false }
        fnEvents += 1
        return isIntercepting && key == .fn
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
        let code: Int64 = key.keyCode ?? 63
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

    private func handle(type: CGEventType, keyCode: Int64, flags: CGEventFlags) {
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
            // Fn has no keycode of its own worth trusting; the right-hand
            // modifiers do, so the left ones never trigger.
            if let code = key.keyCode, keyCode != code, !isDown { return }
            let down = flags.contains(key.flag)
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
            } else if down, isDown, !isActive {
                // Another modifier joined the held key: a chord.
                let others: CGEventFlags = [.maskShift, .maskCommand, .maskAlternate, .maskControl, .maskSecondaryFn]
                if !flags.intersection(others.subtracting(key.flag)).isEmpty { pending?.cancel(); pending = nil }
            }
        default:
            break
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
