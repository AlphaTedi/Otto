#if DEBUG || OTTO_LAB
import AppKit
import SwiftUI

// MARK: - Otto Lab's review toolbar (EXPERIMENT ONLY — never merged to main)
//
// A Figma-style bar at the bottom of the screen with the tools Marcello asked
// for to review the notch precisely (2026-11-12):
//
//   Inspect   ⌃⌥I  hover a component: what it is, its size, position, tokens
//   Measure   ⌃⌥M  click one component, hover another: the distances between
//   Rulers    ⌃⌥R  rulers along the notch and a crosshair with coordinates
//   Annotate  ⌃⌥A  click a spot, write a note; Copy puts them all, with a
//                  marked-up snapshot, on the clipboard for the agent
//   Break UI  ⌃⌥B  every string stretched · ⌃⌥D extreme to-dos
//   States    ⌃⌥S  the dial kit: every AI screen on demand
//   Tweaks    ⌃⌥T  live knobs on the design-system tokens, with versions
//
// It reads the components through `.dsInspect` (DesignSystem/LabHooks) and
// draws on a click-through overlay above the notch (LabOverlay). Leave the
// whole folder out of main (docs/AI_PLAN.md).

@MainActor
final class LabTools: ObservableObject {
    static let shared = LabTools()

    enum Tool: String, CaseIterable { case inspect, measure, annotate }

    @Published var tool: Tool?
    @Published var rulers = false
    @Published var stretchedText = false
    @Published var stressData = false
    /// Under the pointer, and the one clicked (Inspect pins, Measure anchors).
    @Published var hover: DSInspectEntry?
    @Published var pinned: DSInspectEntry?
    /// In the notch window's SwiftUI space (top-left origin).
    @Published var pointer: CGPoint?
    @Published var annotations: [LabAnnotation] = []
    /// The note being written in the toolbar.
    @Published var editing: UUID?
    @Published var showsTweaks = false
    @Published var notice: String?

    fileprivate var toolbar: LabPanel?
    fileprivate var overlay: NSPanel?
    private var tweaks: LabPanel?
    private var monitors: [Any] = []
    private var follow: Timer?

    var isActive: Bool { tool != nil || rulers }

    // MARK: Start

    func start() {
        DSInspectRegistry.isOn = true
        DialKit.shared.listen()
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { self.presentToolbar() }
        monitors.append(NSEvent.addLocalMonitorForEvents(matching: [.mouseMoved, .leftMouseDown, .leftMouseDragged]) { event in
            nonisolated(unsafe) let event = event
            let consumed = MainActor.assumeIsolated { LabTools.shared.handleMouse(event) }
            return consumed ? nil : event
        } as Any)
        monitors.append(NSEvent.addLocalMonitorForEvents(matching: [.keyDown]) { event in
            nonisolated(unsafe) let event = event
            let consumed = MainActor.assumeIsolated { LabTools.shared.handleKey(event) }
            return consumed ? nil : event
        } as Any)
        NotificationCenter.default.addObserver(forName: NSApplication.didBecomeActiveNotification,
                                               object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { LabTools.shared.toolbar?.orderFrontRegardless() }
        }
    }

    private func presentToolbar() {
        guard toolbar == nil else { toolbar?.orderFrontRegardless(); return }
        let panel = LabPanel(rootView: LabToolbarView())
        toolbar = panel
        placeToolbar()
        panel.orderFrontRegardless()
    }

    /// Bottom centre of the main screen, growing upward as it shows more.
    func placeToolbar() {
        guard let panel = toolbar, let screen = NSScreen.main else { return }
        let size = panel.contentView?.fittingSize ?? NSSize(width: 600, height: 60)
        let visible = screen.visibleFrame
        panel.setFrame(NSRect(x: visible.midX - size.width / 2, y: visible.minY + 16,
                              width: size.width, height: size.height), display: true)
    }

    // MARK: Tools

    func toggle(_ next: Tool) {
        tool = tool == next ? nil : next
        if tool != .measure && tool != .inspect { pinned = nil }
        hover = nil
        engage()
    }

    func toggleRulers() {
        rulers.toggle()
        engage()
    }

    func toggleStretchedText() {
        stretchedText.toggle()
        BreakUI.pseudo = stretchedText
        LabRefresh.shared.bump()
        AppState.shared.objectWillChange.send()
    }

    func toggleStressData() {
        stressData.toggle()
        LabStress.set(stressData)
    }

    func toggleTweaks() {
        showsTweaks.toggle()
        if showsTweaks {
            let panel = tweaks ?? LabPanel(rootView: LabTweaksView(), titled: "Tweaks")
            tweaks = panel
            if let screen = NSScreen.main {
                let visible = screen.visibleFrame
                panel.setFrame(NSRect(x: visible.maxX - 340, y: visible.minY + 96, width: 320, height: 620), display: true)
            }
            panel.orderFrontRegardless()
        } else {
            tweaks?.orderOut(nil)
        }
    }

    /// Tools on: the overlay over the notch, the notch kept open, mouse moves
    /// reported. All off: back to normal.
    fileprivate func engage() {
        LabPin.isOn = isActive
        if isActive {
            if overlay == nil { overlay = LabOverlayPanel.make() }
            notchWindow?.acceptsMouseMovedEvents = true
            follow?.invalidate()
            follow = Timer.scheduledTimer(withTimeInterval: 1 / 30, repeats: true) { _ in
                MainActor.assumeIsolated { LabTools.shared.followNotch() }
            }
            followNotch()
            overlay?.orderFrontRegardless()
            NotchController.shared.triggerExpand()
        } else {
            follow?.invalidate()
            follow = nil
            overlay?.orderOut(nil)
            pointer = nil
            hover = nil
        }
        placeToolbarSoon()
    }

    func placeToolbarSoon() {
        DispatchQueue.main.async { self.placeToolbar() }
    }

    /// The overlay sits exactly on the notch window, one level above it.
    private func followNotch() {
        guard let window = notchWindow, let overlay else { return }
        if overlay.frame != window.frame { overlay.setFrame(window.frame, display: true) }
        let level = NSWindow.Level(rawValue: window.level.rawValue + 1)
        if overlay.level != level { overlay.level = level }
        if !overlay.isVisible && (isActive || !annotations.isEmpty) { overlay.orderFrontRegardless() }
    }

    /// The notch the tools work on: the controller's own panel (the other
    /// displays' stubs are not it).
    var notchWindow: NSWindow? {
        NotchController.shared.panelForDebug
    }

    // MARK: Mouse

    /// True: the event was a tool's and must not reach the notch.
    private func handleMouse(_ event: NSEvent) -> Bool {
        guard isActive, let window = notchWindow, event.window === window,
              let height = window.contentView?.bounds.height else { return false }
        let point = CGPoint(x: event.locationInWindow.x, y: height - event.locationInWindow.y)
        pointer = point
        hover = Self.entry(at: point)
        guard event.type == .leftMouseDown, let tool else { return false }
        switch tool {
        case .inspect:
            pinned = hover
        case .measure:
            pinned = hover
        case .annotate:
            annotate(at: point, element: hover)
        }
        return true
    }

    /// The smallest named component under the point.
    static func entry(at point: CGPoint) -> DSInspectEntry? {
        DSInspectRegistry.entries.values
            .filter { $0.frame.width > 0 && $0.frame.height > 0 && $0.frame.contains(point) }
            .min { $0.frame.width * $0.frame.height < $1.frame.width * $1.frame.height }
    }

    // MARK: Keys

    /// ⌃⌥ + a letter, from anywhere in Otto.
    private func handleKey(_ event: NSEvent) -> Bool {
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        guard flags.contains(.control), flags.contains(.option), !flags.contains(.command),
              let key = event.charactersIgnoringModifiers?.lowercased() else { return false }
        switch key {
        case "i": toggle(.inspect)
        case "m": toggle(.measure)
        case "a": toggle(.annotate)
        case "r": toggleRulers()
        case "b": toggleStretchedText()
        case "d": toggleStressData()
        case "s": DialKit.shared.toggle()
        case "t": toggleTweaks()
        case "c": copyAnnotations()
        default: return false
        }
        return true
    }

    // MARK: Annotations

    fileprivate func annotate(at point: CGPoint, element: DSInspectEntry?) {
        let note = LabAnnotation(number: (annotations.map(\.number).max() ?? 0) + 1, point: point, element: element,
                                 context: LabAnnotation.currentContext())
        annotations.append(note)
        editing = note.id
        placeToolbarSoon()
        // The note is typed in the toolbar: it takes the keyboard.
        NSApp.activate(ignoringOtherApps: true)
        toolbar?.makeKeyAndOrderFront(nil)
    }

    func finishEditing(keep: Bool) {
        if let id = editing, !keep || annotations.first(where: { $0.id == id })?.note.isEmpty == true {
            annotations.removeAll { $0.id == id }
        }
        editing = nil
        placeToolbarSoon()
    }

    func remove(_ id: UUID) {
        annotations.removeAll { $0.id == id }
        placeToolbarSoon()
    }

    func copyAnnotations() {
        guard !annotations.isEmpty else { flash("No notes yet — Annotate (⌃⌥A), then click the notch."); return }
        let image = LabAnnotation.snapshot(annotations, window: notchWindow)
        let text = LabAnnotation.markdown(annotations, image: image)
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        flash("Copied \(annotations.count) notes — paste them to Claude.")
    }

    func clearAnnotations() {
        annotations = []
        editing = nil
        placeToolbarSoon()
    }

    func flash(_ text: String) {
        notice = text
        placeToolbarSoon()
        DispatchQueue.main.asyncAfter(deadline: .now() + 3) {
            if self.notice == text { self.notice = nil; self.placeToolbarSoon() }
        }
    }
}

extension LabTools {
    /// For the harness (`otto.dialkit` "lab …" commands): drive the tools
    /// without a mouse, and photograph the notch with the overlay on it.
    func debug(_ command: String) {
        let parts = command.split(separator: " ").map(String.init)
        guard parts.count >= 2 else { return }
        switch parts[1] {
        case "tool":
            if parts.count > 2, let next = Tool(rawValue: parts[2]) { tool = nil; toggle(next) }
            else { tool = nil; engage() }
        case "rulers": toggleRulers()
        case "point", "click":
            guard parts.count >= 4, let x = Double(parts[2]), let y = Double(parts[3]) else { return }
            let point = CGPoint(x: x, y: y)
            pointer = point
            hover = Self.entry(at: point)
            if parts[1] == "click", let tool {
                switch tool {
                case .inspect, .measure: pinned = hover
                case .annotate:
                    annotate(at: point, element: hover)
                    if let id = editing, let i = annotations.firstIndex(where: { $0.id == id }) {
                        annotations[i].note = parts.dropFirst(4).joined(separator: " ")
                    }
                    finishEditing(keep: true)
                }
            }
        case "snap":
            guard parts.count >= 3 else { return }
            snap(to: parts[2])
        case "bar":
            guard parts.count >= 3, let view = toolbar?.contentView,
                  let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return }
            view.cacheDisplay(in: view.bounds, to: rep)
            try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: parts[2]))
        case "copy":
            copyAnnotations()
        case "glass-opaque":
            // cacheDisplay cannot draw system glass: opaque for snaps.
            GlassDebug.forceOpaque = parts.count >= 3 && parts[2] == "on"
            GlassRefresh.shared.bump()
        case "tweak":
            guard parts.count >= 4, let value = Double(parts[3]),
                  let tweak = LabTweakCatalog.all.first(where: { $0.key == parts[2] }) else { return }
            LabTweakStore.shared.set(tweak, CGFloat(value))
        case "untweak":
            LabTweakStore.shared.reset()
        case "stretch":
            toggleStretchedText()
        case "entries":
            let lines = DSInspectRegistry.entries.values
                .filter { $0.frame.width > 0 && ($0.name.contains("Button") || $0.name.contains("button") || $0.name.contains("Checkbox")) }
                .sorted { $0.frame.minY < $1.frame.minY }
                .map { "\($0.name) [\($0.detail)] midX=\(String(format: "%.1f", $0.frame.midX)) midY=\(String(format: "%.1f", $0.frame.midY)) \(Int($0.frame.width))x\(Int($0.frame.height))" }
            try? lines.joined(separator: "\n").write(toFile: "/tmp/otto-lab-entries.txt", atomically: true, encoding: .utf8)
        case "info":
            let n = notchWindow, o = overlay
            let line = "notch frame=\(n?.frame ?? .zero) view=\(n?.contentView?.bounds ?? .zero) state=\(NotchController.shared.state) | overlay frame=\(o?.frame ?? .zero) view=\(o?.contentView?.bounds ?? .zero) visible=\(o?.isVisible ?? false) | entries=\(DSInspectRegistry.entries.count)\n"
            try? line.write(toFile: "/tmp/otto-lab-info.txt", atomically: true, encoding: .utf8)
        default: break
        }
    }

    /// The notch and the overlay drawn on it, as one PNG.
    private func snap(to path: String) {
        guard let notch = notchWindow?.contentView,
              let rep = notch.bitmapImageRepForCachingDisplay(in: notch.bounds) else { return }
        notch.cacheDisplay(in: notch.bounds, to: rep)
        if let top = overlay?.contentView, let layer = top.bitmapImageRepForCachingDisplay(in: top.bounds) {
            top.cacheDisplay(in: top.bounds, to: layer)
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
            layer.draw(in: NSRect(origin: .zero, size: rep.size), from: .zero, operation: .sourceOver,
                       fraction: 1, respectFlipped: false, hints: nil)
            NSGraphicsContext.restoreGraphicsState()
        }
        try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))
    }
}

/// A floating, non-activating panel that can still take typing (the notes
/// field, the tweak values).
final class LabPanel: NSPanel {
    init<Content: View>(rootView: Content, titled: String? = nil) {
        super.init(contentRect: NSRect(x: 0, y: 0, width: 600, height: 60),
                   styleMask: titled == nil ? [.borderless, .nonactivatingPanel]
                                            : [.titled, .closable, .resizable, .nonactivatingPanel, .fullSizeContentView],
                   backing: .buffered, defer: false)
        title = titled ?? ""
        titlebarAppearsTransparent = true
        isFloatingPanel = true
        level = .statusBar
        becomesKeyOnlyIfNeeded = true
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        isMovableByWindowBackground = true
        backgroundColor = .clear
        isOpaque = titled != nil
        hasShadow = true
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        contentView = NSHostingView(rootView: rootView
            .ottoSurface(.container)
            .darkGroundSurface()
            .environment(\.dsInspectSilenced, true))
    }

    override var canBecomeKey: Bool { true }
}
#endif
