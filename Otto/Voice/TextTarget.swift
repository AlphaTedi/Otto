import AppKit
import ApplicationServices

// MARK: - Where a dictation goes: the focused text field of another app
//
// Read through Accessibility when push-to-talk starts — so the paste still
// lands there if focus wanders while you speak — and written by the oldest,
// most compatible route there is: the transcript on the clipboard, ⌘V posted
// to the system, the previous clipboard put back a moment later. That works
// in Word, Notes, Slack, ChatGPT and Claude in a browser, Electron apps…
// where setting AXValue directly does not.
//
// Both reading the focused element and posting ⌘V need the Accessibility
// permission. Without it Otto never pastes blind: the transcript waits in the
// notch for a click on Copy.

struct TextTarget {
    let appName: String?
    let bundleID: String?
    let pid: pid_t?
    /// The focused element looked like somewhere text can be typed.
    let isEditable: Bool
    /// Accessibility could not say (no focused element, or only the window —
    /// web views and Electron apps that keep their tree to themselves).
    /// Pasted anyway, like Wispr Flow: ⌘V where nothing takes text does
    /// nothing, and a missed paste into a real field was the worse failure
    /// (Marcello, 2026-11-16). Only a known non-text focus (a Finder list…)
    /// gets the Copy card.
    var isUnknown = false
    /// The focused element's role, for the trace.
    var role: String?

    /// Somewhere ⌘V should go.
    var takesPaste: Bool { isEditable || isUnknown }

    /// Accessibility, without asking.
    static var hasPermission: Bool { AXIsProcessTrusted() }

    /// Asks for Accessibility (macOS opens its own prompt).
    static func requestPermission() {
        let options = ["AXTrustedCheckOptionPrompt": true] as CFDictionary  // kAXTrustedCheckOptionPrompt
        _ = AXIsProcessTrustedWithOptions(options)
    }

    /// The frontmost app and whether its focused element takes text.
    @MainActor
    static func current() -> TextTarget {
        let app = NSWorkspace.shared.frontmostApplication
        let mine = app?.bundleIdentifier == Bundle.main.bundleIdentifier
        guard hasPermission, !mine else {
            return TextTarget(appName: app?.localizedName, bundleID: app?.bundleIdentifier,
                              pid: app?.processIdentifier, isEditable: false)
        }
        if let pid = app?.processIdentifier { exposeTree(pid) }
        let system = AXUIElementCreateSystemWide()
        var focused: CFTypeRef?
        var editable = false
        var unknown = true
        var role: String?
        if AXUIElementCopyAttributeValue(system, kAXFocusedUIElementAttribute as CFString, &focused) == .success,
           let element = focused, CFGetTypeID(element) == AXUIElementGetTypeID() {
            let el = element as! AXUIElement // swiftlint:disable:this force_cast
            role = string(el, kAXRoleAttribute)
            editable = isTextInput(el)
            unknown = !editable && Self.opaqueRoles.contains(role ?? "")
        }
        // The desktop and Finder windows never take a dictation.
        if app?.bundleIdentifier == "com.apple.finder", !editable { unknown = false }
        return TextTarget(appName: app?.localizedName, bundleID: app?.bundleIdentifier,
                          pid: app?.processIdentifier, isEditable: editable, isUnknown: unknown, role: role)
    }

    /// Roles that say nothing about where the caret is.
    private static let opaqueRoles: Set<String> = ["", "AXWindow", "AXApplication", "AXWebArea", "AXGroup", "AXUnknown"]

    /// Electron apps (Claude, Slack, VS Code…) hide their accessibility tree
    /// until an assistive app asks for it, so all macOS reports is "a
    /// window" and the field looked like nowhere to paste (2026-11-15).
    /// AXManualAccessibility is the switch Electron documents for this; it
    /// is what screen readers and Wispr Flow set. Harmless elsewhere.
    static func exposeTree(_ pid: pid_t) {
        let element = AXUIElementCreateApplication(pid)
        AXUIElementSetAttributeValue(element, "AXManualAccessibility" as CFString, kCFBooleanTrue)
    }

    /// Text fields, text areas, search and combo boxes; and anything whose
    /// value can be set or that says it is editable — web and Electron fields
    /// are often a bare AXGroup or AXWebArea with AXEditable / an editable
    /// ancestor.
    private static func isTextInput(_ element: AXUIElement) -> Bool {
        let roles: Set<String> = ["AXTextField", "AXTextArea", "AXComboBox", "AXSearchField"]
        var node: AXUIElement? = element
        for _ in 0..<4 {
            guard let current = node else { break }
            if let role = string(current, kAXRoleAttribute), roles.contains(role) { return true }
            if bool(current, "AXEditable") == true { return true }
            var settable: DarwinBoolean = false
            if AXUIElementIsAttributeSettable(current, kAXSelectedTextRangeAttribute as CFString, &settable) == .success,
               settable.boolValue { return true }
            var parent: CFTypeRef?
            guard AXUIElementCopyAttributeValue(current, kAXParentAttribute as CFString, &parent) == .success,
                  let next = parent, CFGetTypeID(next) == AXUIElementGetTypeID() else { break }
            node = (next as! AXUIElement) // swiftlint:disable:this force_cast
        }
        return false
    }

    #if DEBUG || OTTO_LAB
    /// What Accessibility reports for the focused element, for `ptt-status`.
    @MainActor
    static func probe() -> String {
        let app = NSWorkspace.shared.frontmostApplication
        var out = "front=\(app?.bundleIdentifier ?? "-")"
        if let pid = app?.processIdentifier {
            exposeTree(pid)
            let appElement = AXUIElementCreateApplication(pid)
            var focused: CFTypeRef?
            let err = AXUIElementCopyAttributeValue(appElement, kAXFocusedUIElementAttribute as CFString, &focused)
            out += " appFocusedErr=\(err.rawValue)"
        }
        let system = AXUIElementCreateSystemWide()
        var focused: CFTypeRef?
        let err = AXUIElementCopyAttributeValue(system, kAXFocusedUIElementAttribute as CFString, &focused)
        out += " sysFocusedErr=\(err.rawValue)"
        if err == .success, let element = focused, CFGetTypeID(element) == AXUIElementGetTypeID() {
            let el = element as! AXUIElement // swiftlint:disable:this force_cast
            out += " role=\(string(el, kAXRoleAttribute) ?? "-") editable=\(isTextInput(el))"
        }
        return out
    }
    #endif

    private static func string(_ element: AXUIElement, _ attribute: String) -> String? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute as CFString, &value) == .success else { return nil }
        return value as? String
    }

    private static func bool(_ element: AXUIElement, _ attribute: String) -> Bool? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute as CFString, &value) == .success else { return nil }
        return (value as? NSNumber)?.boolValue
    }

    // MARK: Paste

    /// The text into the focused field of the frontmost app: clipboard, ⌘V,
    /// then the person's own clipboard back, every type it held.
    /// `keep`: leave the text on the clipboard afterwards instead of putting
    /// the person's own back — for long dictations, so a paste that landed
    /// nowhere is one ⌘V away.
    @MainActor
    static func paste(_ text: String, keep: Bool = false) {
        let board = NSPasteboard.general
        let saved: [NSPasteboardItem] = (board.pasteboardItems ?? []).map { item in
            let copy = NSPasteboardItem()
            for type in item.types {
                if let data = item.data(forType: type) { copy.setData(data, forType: type) }
            }
            return copy
        }
        board.clearContents()
        board.setString(text, forType: .string)
        let changeAfterOurs = board.changeCount

        let source = CGEventSource(stateID: .combinedSessionState)
        let down = CGEvent(keyboardEventSource: source, virtualKey: 9, keyDown: true)   // V
        let up = CGEvent(keyboardEventSource: source, virtualKey: 9, keyDown: false)
        down?.flags = .maskCommand
        up?.flags = .maskCommand
        down?.post(tap: .cghidEventTap)
        up?.post(tap: .cghidEventTap)

        // Long enough for the app to read the clipboard; not restored if the
        // person copied something else in between.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) {
            guard !keep, board.changeCount == changeAfterOurs else { return }
            board.clearContents()
            if !saved.isEmpty { board.writeObjects(saved) }
        }
    }

    @MainActor
    static func copy(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }
}
