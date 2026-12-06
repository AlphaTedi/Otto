import AppKit
import SwiftUI

// MARK: - Accessibility, with a hand to hold
//
// Marcello, 2026-12-06: "Open Settings" and then nothing — a person lands
// in System Settings with no idea what to do there. Accessibility is not a
// prompt you answer like the microphone's: Otto has to be in a list, and
// switched on. Wispr Flow (installed on this Mac, studied the same day)
// opens System Settings and floats a small card beside it with its icon to
// drag into the list. So does Otto:
//
//   • Allow opens Privacy & Security › Accessibility;
//   • a card floats under that window: Otto's icon to drag into the list,
//     and one line — "then make sure Otto is switched on";
//   • the moment macOS says yes, the card says so, goes, and brings Otto
//     back where the person was (the onboarding, or the notch's tour).
//
// It is the one grant voice needs besides the microphone: with
// Accessibility Otto both pastes and hears the dictation key (an active
// event tap), so Input Monitoring is no longer asked (2026-12-06).

@MainActor
final class AccessibilityGuide {
    static let shared = AccessibilityGuide()

    private var panel: NSPanel?
    private var watch: Task<Void, Never>?

    /// Opens System Settings at Accessibility and floats the card beside it.
    func show() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
            NSWorkspace.shared.open(url)
        }
        guard !TextTarget.hasPermission else { return }
        present()
        startWatching()
    }

    func hide() {
        watch?.cancel()
        watch = nil
        panel?.orderOut(nil)
        panel = nil
    }

    private func present() {
        let panel = self.panel ?? makePanel()
        self.panel = panel
        panel.contentView = NSHostingView(rootView: AccessibilityGuideCard(granted: false) { [weak self] in self?.hide() })
        place(panel)
        panel.orderFrontRegardless()
        // System Settings takes a moment to open: place the card again under
        // its window once it is there.
        Task { @MainActor [weak self] in
            for _ in 0..<12 {
                try? await Task.sleep(nanoseconds: 250_000_000)
                guard let self, let panel = self.panel else { return }
                if self.place(panel) { return }
            }
        }
    }

    private func makePanel() -> NSPanel {
        let panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 340, height: 150),
                            styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.level = .floating
        panel.isMovableByWindowBackground = true
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        return panel
    }

    /// Under System Settings' window, centred on it; at the bottom of the
    /// screen until that window is found. True once it found the window.
    @discardableResult
    private func place(_ panel: NSPanel) -> Bool {
        let size = panel.contentView?.fittingSize ?? NSSize(width: 340, height: 150)
        let screen = NSScreen.main ?? NSScreen.screens.first
        guard let visible = screen?.visibleFrame else { return false }
        var origin = NSPoint(x: visible.midX - size.width / 2, y: visible.minY + 24)
        let found = Self.settingsWindowFrame()
        if let frame = found {
            // CGWindow bounds are top-left based; flip to AppKit's.
            let primaryHeight = NSScreen.screens.first?.frame.height ?? visible.maxY
            let bottom = primaryHeight - frame.maxY
            origin = NSPoint(x: frame.midX - size.width / 2, y: max(visible.minY + 12, bottom - size.height - 12))
        }
        panel.setFrame(NSRect(origin: origin, size: size), display: true)
        return found != nil
    }

    /// System Settings' window, from the window list (its bounds need no
    /// permission).
    private static func settingsWindowFrame() -> CGRect? {
        guard let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
                as? [[String: Any]] else { return nil }
        for info in list {
            guard (info[kCGWindowOwnerName as String] as? String) == "System Settings",
                  (info[kCGWindowLayer as String] as? Int) == 0,
                  let bounds = info[kCGWindowBounds as String] as? [String: CGFloat],
                  let width = bounds["Width"], width > 300 else { continue }
            return CGRect(x: bounds["X"] ?? 0, y: bounds["Y"] ?? 0, width: width, height: bounds["Height"] ?? 0)
        }
        return nil
    }

    /// Twice a second: switched on? Then the card says so, goes, and Otto
    /// comes back to where the person left it.
    private func startWatching() {
        watch?.cancel()
        watch = Task { @MainActor [weak self] in
            for _ in 0..<1200 {   // ten minutes, then the card goes by itself
                try? await Task.sleep(nanoseconds: 500_000_000)
                guard let self, !Task.isCancelled else { return }
                if TextTarget.hasPermission {
                    self.panel?.contentView = NSHostingView(rootView: AccessibilityGuideCard(granted: true) {})
                    PushToTalkDictation.shared.configure()
                    try? await Task.sleep(nanoseconds: 1_200_000_000)
                    self.hide()
                    Self.returnToOtto()
                    return
                }
            }
            self?.hide()
        }
    }

    /// Back where the grant was asked: the onboarding window, or the tour in
    /// the notch (which closed when System Settings came forward).
    private static func returnToOtto() {
        if OnboardingWindowController.isShowing {
            NSApp.activate(ignoringOtherApps: true)
            NSApp.windows.first { $0.windowController is OnboardingWindowController }?.makeKeyAndOrderFront(nil)
        } else if FeatureTour.shared.isPresented {
            NotchController.shared.triggerExpand(trigger: .click)
            NotchController.shared.focusPanel()
        }
    }
}

/// The floating card: Otto's icon to drag into the list, one line on what
/// to do, Hide. Once granted: a check and "Otto can paste anywhere".
struct AccessibilityGuideCard: View {
    let granted: Bool
    let onHide: () -> Void
    @Environment(\.dsPalette) private var palette

    var body: some View {
        HStack(spacing: DSSpace.xl) {
            if granted {
                DockIcon(.check, size: 22).foregroundStyle(DSColor.live)
                    .frame(width: DSSize.iconLarge * 1.5, height: DSSize.iconLarge * 1.5)
            } else {
                Image(nsImage: NSImage(named: NSImage.applicationIconName) ?? NSImage())
                    .resizable()
                    .interpolation(.high)
                    .frame(width: DSSize.iconLarge * 1.5, height: DSSize.iconLarge * 1.5)
                    // The app itself, as a file: System Settings' list takes
                    // it like an app dropped from the Finder.
                    .onDrag { NSItemProvider(contentsOf: Bundle.main.bundleURL) ?? NSItemProvider() }
                    .ottoTooltip(L10n.t("guide.ax.drag"))
            }
            VStack(alignment: .leading, spacing: DSSpace.xs) {
                Text(L10n.t(granted ? "guide.ax.done" : "guide.ax.title"))
                    .font(DSType.label)
                    .foregroundStyle(palette.textPrimary)
                if !granted {
                    Text(L10n.t("guide.ax.hint"))
                        .font(DSType.caption)
                        .foregroundStyle(palette.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 0)
            if !granted {
                PrimaryActionButton(title: L10n.t("guide.ax.hide"), variant: .ghost, size: .sm, action: onHide)
                    .fixedSize()
            }
        }
        .padding(DSSpace.xl)
        .frame(width: 340, alignment: .leading) // ds-allow: the floating card's one width
        .ottoMenuSurface()
        .padding(DSSpace.l)
        .animation(Motion.appear, value: granted)
    }
}
