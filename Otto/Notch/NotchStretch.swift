import AppKit
import SwiftUI

// MARK: - Pull the notch down: the grabber under the bar
//
// Marcello, 2026-11-30: 470 is too short to read a long note or a meeting's
// transcript. The open notch (the dock) can now be pulled down, the way an
// iOS sheet is: pointing at its foot, under the bar, shows a grabber; drag it
// and the notch follows the hand 1:1, then settles on one of two heights —
// its own 470, or all the way down to just above the Dock.
//
//   • tracking: no animation at all, the foot IS the pointer; past either end
//     it resists (rubber band) instead of stopping dead;
//   • release: a spring seeded with the hand's speed, a little bounce; it
//     goes to whichever end is nearer where the throw would land, so a short
//     flick is enough;
//   • keys: ⌥⌘↓ pulls it down, ⌥⌘↑ puts it back — no bounce, nothing threw it;
//   • it is a reading posture, not a setting: closing the notch puts it back.

@MainActor
final class NotchStretch: ObservableObject {
    static let shared = NotchStretch()

    /// Height added under the dock's 470. Between 0 and `range`, a little
    /// past either while the hand pulls beyond.
    @Published private(set) var extra: CGFloat = 0
    @Published private(set) var isDragging = false
    /// The spring of the last release, so every view the height moves (the
    /// silhouette, its clip, the content, the bar) settles on the same one.
    private(set) var settle: Animation?

    private var start: CGFloat = 0
    private var lastSample: (t: TimeInterval, y: CGFloat)?
    private var velocity: CGFloat = 0
    private var settleReset: Task<Void, Never>?

    /// How far it can go: down to just above the Dock (the height the notch
    /// window is sized for, AppState.maxExtraHeight) — less the meeting card
    /// hanging under it, which must stay on screen too.
    var range: CGFloat {
        max(0, AppState.maxPanelTotal - NotchContainerMetrics.panelHeight
               - NotchController.shared.hangingCardHeight)
    }

    /// The card came (or grew) while pulled down: up to the new floor.
    func fitRange() {
        guard !isDragging, extra > range + 1 else { return }
        settle(to: range, with: Motion.stretchKey)
    }

    var isStretched: Bool { extra > range / 2 }

    /// What the height-driven `.animation` modifiers use: none while the hand
    /// holds it, the release spring after, else the usual hug.
    static func heightAnimation(reduceMotion: Bool) -> Animation? {
        let stretch = shared
        if stretch.isDragging { return nil }
        if let settle = stretch.settle { return settle }
        return reduceMotion ? .easeInOut(duration: 0.15) : NotchAnimation.contentHug // ds-allow: the silhouette's existing hug, moved here
    }

    // MARK: Drag

    func dragChanged(_ translation: CGFloat, at time: TimeInterval = ProcessInfo.processInfo.systemUptime) {
        if !isDragging {
            isDragging = true
            start = extra
            lastSample = nil
            velocity = 0
            settleReset?.cancel()
            settle = nil
            NotchController.shared.cancelCollapse()
        }
        if let last = lastSample, time > last.t {
            // Smoothed, so one jittery sample does not decide the throw.
            let instant = (translation - last.y) / CGFloat(time - last.t)
            velocity = velocity * 0.4 + instant * 0.6
        }
        lastSample = (time, translation)
        var transaction = Transaction(animation: nil)
        transaction.disablesAnimations = true
        withTransaction(transaction) { extra = rubberBand(start + translation) }
    }

    func dragEnded() {
        guard isDragging else { return }
        // A stale sample (the hand stopped, then let go) is no throw.
        if let last = lastSample, ProcessInfo.processInfo.systemUptime - last.t > 0.08 { velocity = 0 }
        let projected = extra + velocity * 0.2
        let target: CGFloat = projected > range / 2 ? range : 0
        isDragging = false
        let distance = target - extra
        let relative = abs(distance) > 1 ? Double(velocity / distance) : 0
        settle(to: target, with: Motion.stretchRelease(velocity: max(-20, min(20, relative))))
    }

    // MARK: Keys and closing

    /// ⌥⌘↓ / ⌥⌘↑. Returns false when there is nothing to do.
    @discardableResult
    func set(stretched: Bool) -> Bool {
        let target = stretched ? range : 0
        guard abs(extra - target) > 1 else { return false }
        settle(to: target, with: Motion.stretchKey)
        return true
    }

    /// The notch closed: back to 470 for next time, at once.
    func reset() {
        settleReset?.cancel()
        settle = nil
        isDragging = false
        var transaction = Transaction(animation: nil)
        transaction.disablesAnimations = true
        withTransaction(transaction) { extra = 0 }
    }

    private func settle(to target: CGFloat, with animation: Animation) {
        settle = animation
        withAnimation(animation) { extra = target }
        settleReset?.cancel()
        settleReset = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 1_000_000_000)
            guard !Task.isCancelled else { return }
            self?.settle = nil
        }
    }

    /// Past either end it gives a little, less the further it goes, and never
    /// more than `limit`.
    private func rubberBand(_ raw: CGFloat) -> CGFloat {
        let limit: CGFloat = 36
        func resist(_ over: CGFloat) -> CGFloat { limit * (1 - 1 / (over / limit * 0.55 + 1)) }
        if raw < 0 { return -resist(-raw) }
        if raw > range { return range + resist(raw - range) }
        return raw
    }
}

/// The strip under the dock's bar: pointing at it shows the grabber, and a
/// drag on it pulls the notch. Drawn in the silhouette's own frame, at its
/// foot (DockBarLayer).
struct NotchStretchHandle: View {
    @ObservedObject private var stretch = NotchStretch.shared
    @Environment(\.dsPalette) private var palette
    @State private var hover = false

    var body: some View {
        let active = hover || stretch.isDragging
        Capsule()
            .fill(stretch.isDragging ? palette.textSecondary : palette.textTertiary)
            .frame(width: stretch.isDragging ? DSSpace.xxl * 3 : DSSpace.xxl * 2.25, // ds-allow: an iOS grabber, 36 wide, 48 held
                   height: DSSpace.xs + 1) // ds-allow: an iOS grabber's 5
            .opacity(active ? 1 : 0)
            .scaleEffect(active ? 1 : 0.6)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .contentShape(Rectangle())
            .onHover { inside in
                hover = inside
                if inside { NSCursor.resizeUpDown.push() } else { NSCursor.pop() }
            }
            .gesture(
                DragGesture(minimumDistance: 1, coordinateSpace: .global)
                    .onChanged { stretch.dragChanged($0.translation.height) }
                    .onEnded { _ in stretch.dragEnded() }
            )
            .animation(Motion.hoverFade, value: active)
            .animation(Motion.hoverFade, value: stretch.isDragging)
            .ottoTooltip(L10n.t(stretch.isStretched ? "notch.stretch.restore" : "notch.stretch.expand"),
                         shortcut: stretch.isStretched ? "\u{2325}\u{2318}\u{2191}" : "\u{2325}\u{2318}\u{2193}")
            .accessibilityLabel(L10n.t(stretch.isStretched ? "notch.stretch.restore" : "notch.stretch.expand"))
            .accessibilityAddTraits(.isButton)
            .accessibilityAction { stretch.set(stretched: !stretch.isStretched) }
            .onDisappear { if hover { NSCursor.pop(); hover = false } }
    }
}
