import SwiftUI

// MARK: - NotchState

enum NotchState: Equatable {
    case idle
    case hovering
    case expanded
}

// MARK: - NotchShape — Custom shape replicating Alcove's notch

struct NotchShape: Shape {
    var bottomRadius: CGFloat
    var filletRadius: CGFloat

    var animatableData: AnimatablePair<CGFloat, CGFloat> {
        get { AnimatablePair(bottomRadius, filletRadius) }
        set {
            bottomRadius = newValue.first
            filletRadius = newValue.second
        }
    }

    func path(in rect: CGRect) -> Path {
        var path = Path()
        let w = rect.width
        let h = rect.height
        let fr = min(max(filletRadius, 0), w / 4, h / 3)
        let bodyLeft = fr
        let bodyRight = w - fr
        let cr = min(max(bottomRadius, 0), h / 3, (bodyRight - bodyLeft) / 3)

        if fr > 0.5 {
            path.move(to: CGPoint(x: 0, y: 0))
            path.addLine(to: CGPoint(x: w, y: 0))
            path.addQuadCurve(to: CGPoint(x: bodyRight, y: fr), control: CGPoint(x: bodyRight, y: 0))
            path.addLine(to: CGPoint(x: bodyRight, y: h - cr))
            if cr > 0.5 {
                path.addCurve(to: CGPoint(x: bodyRight - cr, y: h),
                              control1: CGPoint(x: bodyRight, y: h - cr * 0.44),
                              control2: CGPoint(x: bodyRight - cr * 0.44, y: h))
            } else {
                path.addLine(to: CGPoint(x: bodyRight, y: h))
            }
            let bottomLeftX = cr > 0.5 ? bodyLeft + cr : bodyLeft
            path.addLine(to: CGPoint(x: bottomLeftX, y: h))
            if cr > 0.5 {
                path.addCurve(to: CGPoint(x: bodyLeft, y: h - cr),
                              control1: CGPoint(x: bodyLeft + cr * 0.44, y: h),
                              control2: CGPoint(x: bodyLeft, y: h - cr * 0.44))
            }
            path.addLine(to: CGPoint(x: bodyLeft, y: fr))
            path.addQuadCurve(to: CGPoint(x: 0, y: 0), control: CGPoint(x: bodyLeft, y: 0))
        } else {
            path.move(to: CGPoint(x: 0, y: 0))
            path.addLine(to: CGPoint(x: w, y: 0))
            path.addLine(to: CGPoint(x: w, y: h - cr))
            if cr > 0.5 {
                path.addCurve(to: CGPoint(x: w - cr, y: h),
                              control1: CGPoint(x: w, y: h - cr * 0.44),
                              control2: CGPoint(x: w - cr * 0.44, y: h))
            }
            path.addLine(to: CGPoint(x: cr, y: h))
            if cr > 0.5 {
                path.addCurve(to: CGPoint(x: 0, y: h - cr),
                              control1: CGPoint(x: cr * 0.44, y: h),
                              control2: CGPoint(x: 0, y: h - cr * 0.44))
            }
            path.closeSubpath()
        }
        return path
    }
}

// MARK: - Squish/Stretch values for KeyframeAnimator

// MARK: - NotchShapeView — Animated notch with Dynamic Island bounciness

struct NotchShapeView: View {
    @Binding var state: NotchState
    let notchSize: CGSize
    let expandedSize: CGSize
    /// VW-1: the expanded panel has ONE fixed width across every tab.
    /// Height is the only dimension that varies (VW-2) — a to-do list with
    /// eight rows is taller than one with two, but never wider.
    var extraExpandedHeight: CGFloat = 0
    let hasPhysicalNotch: Bool
    var contentVisible: Bool = false
    let content: AnyView

    @Environment(\.accessibilityReduceMotion) var reduceMotion
    @AppStorage("notchCornerRadius") private var userCornerRadius: Double = 10
    /// A permanent element on the user's menu bar is not something to impose,
    /// so it is switchable. Default on — the whole point is that Otto stops
    /// being invisible.
    @AppStorage("showNotchPresence") private var showNotchPresence: Bool = true
    @ObservedObject private var calendar = CalendarStore.shared
    @ObservedObject private var presence = NotchPresence.shared

    // MARK: - Raccordatura radius per state

    private var currentFilletRadius: CGFloat { filletRadius(for: state) }

    private func filletRadius(for state: NotchState) -> CGFloat {
        switch state {
        case .idle:                 return 12
        case .hovering:             return 14
        case .expanded:             return 12
        }
    }

    // MARK: - Presence indicator geometry
    //
    // How far the collapsed silhouette grows is the entire cost of this
    // feature: every point of width covers a point of menu bar, and enlarges
    // the zone that swallows clicks meant for whatever is up there. So it
    // grows for a countdown and not one point otherwise.

    private var presenceState: NotchPresenceState? {
        guard state == .idle || state == .hovering else { return nil }
        // Recording shows whatever the presence setting says: Otto listening
        // must never be invisible.
        if presence.state.isActivity { return presence.state }
        guard showNotchPresence else { return nil }
        // `.resting` draws NOTHING and adds NOTHING. A closed notch with
        // nothing coming up is just the notch — the resting glyph made it
        // permanently wider than the hardware for no information at all
        // (Marcello, 2026-08-18). Presence is now something you notice
        // because it appeared, not something always sitting there.
        guard case .countdown = presence.state else { return nil }
        return presence.state
    }

    /// Extra width the indicator needs, over the bare notch.
    ///
    /// Every point of this covers a point of menu bar and enlarges the
    /// collapsed hit zone, so it is sized off MEASURED content, not guessed:
    /// "in 34′" is 31pt at 11pt monospaced-digit, plus a 6pt dot and a 4pt gap
    /// = 41pt, and 6pt of breathing room each side of it makes a 53pt wing.
    /// Doubling that for the two wings is the whole number.
    ///
    /// Fixed at the widest label rather than tracking the current one: a notch
    /// that resized itself every minute as "in 10′" became "in 9′" would be
    /// far more distracting than a few points of slack.
    private static let presenceWingWidth: CGFloat = 53

    private var presenceExtraWidth: CGFloat {
        guard let presenceState else { return 0 }
        return presenceState.isActivity ? NotchActivityView.extraWidth(for: presenceState) : Self.presenceWingWidth * 2
    }

    /// The band a recording grows below the housing (NotchActivityView). The
    /// countdown never adds height (2026-08-18); a recording does, by
    /// Marcello's own design (2026-11-15).
    private var activityBand: CGFloat {
        guard let presenceState, presenceState.isActivity, NotchActivityView.usesBand(presenceState) else { return 0 }
        return NotchActivityView.bandHeight(for: presenceState)
    }

    private var currentWidth: CGFloat { width(for: state) }

    private func width(for state: NotchState) -> CGFloat {
        switch state {
        case .idle:
            return notchSize.width + presenceExtraWidth + filletRadius(for: state) * 2
        case .hovering:
            return notchSize.width + max(28, presenceExtraWidth) + filletRadius(for: state) * 2
        case .expanded:
            return expandedSize.width
        }
    }

    private var currentHeight: CGFloat { height(for: state) }

    private func height(for state: NotchState) -> CGFloat {
        switch state {
        // The indicator NEVER adds height. It exceeded the hardware notch
        // vertically, which reads as a bar hanging into the desktop rather
        // than as the notch itself (Marcello, 2026-08-18). It widens, and
        // only as far as its content needs.
        case .idle:      return notchSize.height + activityBand
        case .hovering:  return notchSize.height + 6 + activityBand
        case .expanded:  return expandedSize.height + extraExpandedHeight
        }
    }

    private var bottomCornerRadius: CGFloat { bottomRadius(for: state) }

    private func bottomRadius(for state: NotchState) -> CGFloat {
        // Scale with height so taller presets (Wide / Extra Large) keep a
        // visibly rounded silhouette instead of looking like a flat slab.
        // Cap at 28pt so tiny notches don't get over-rounded.
        let base = CGFloat(userCornerRadius)
        let h = expandedSize.height
        let scaled = max(base, min(28, h * 0.13))
        switch state {
        case .idle:                 return base
        case .hovering:             return base + 2
        case .expanded:             return scaled + 4
        }
    }

    // MARK: - Shadow

    private var shadowColor: Color {
        switch state {
        case .idle:                 return .clear
        case .hovering:             return .black.opacity(0.35)
        case .expanded:             return .clear
        }
    }

    private var shadowRadius: CGFloat {
        switch state {
        case .idle:                 return 0
        case .hovering:             return 20
        case .expanded:             return 0
        }
    }

    // MARK: - Spring animation selection

    private var shapeAnimation: Animation {
        if reduceMotion { return .easeInOut(duration: 0.15) }
        switch state {
        case .expanded:             return NotchAnimation.expand
        case .hovering:             return NotchAnimation.hover
        case .idle:                 return NotchAnimation.collapse
        }
    }

    // MARK: - Squish state (Dynamic Island style)
    @State private var squishScaleX: CGFloat = 1.0
    @State private var squishScaleY: CGFloat = 1.0
    // Sequencing task for the multi-phase squish. Cancelled and replaced on
    // every state change so a rapid hover-in/hover-out can never leave a
    // stale phase firing on an already-collapsed notch.
    @State private var squishTask: Task<Void, Never>? = nil
    /// The content stays in the tree through the collapse, so the shrinking
    /// silhouette CLIPS it on the way out. Removed at once, it used to fade
    /// at full size, unclipped, while the black closed under it — text and
    /// rows hanging in mid-air for a beat after the notch had gone
    /// (Marcello, 2026-10-18, frame by frame).
    @State private var contentMounted = false
    /// The clip's own state. A view inserted mid-animation is born at its
    /// FINAL geometry, so a mask reading `state` started full-size and clipped
    /// nothing on the way in. This one is set to where the black is now,
    /// then animated to where it is going — on the black's own spring.
    @State private var maskState: NotchState = .idle
    @State private var unmountTask: Task<Void, Never>? = nil

    // MARK: - Body

    var body: some View {
        ZStack(alignment: .top) {
            // The notch shape with squish/stretch overlay
            NotchShape(
                bottomRadius: bottomCornerRadius,
                filletRadius: currentFilletRadius
            )
            .fill(Color.black)
            .frame(width: currentWidth, height: currentHeight)
            .shadow(color: shadowColor, radius: shadowRadius, x: 0, y: 4)
            .scaleEffect(x: squishScaleX, y: squishScaleY, anchor: .top)
            .animation(shapeAnimation, value: state)
            // Hugging height (§8.3): the silhouette grows/shrinks on the SAME
            // spring as row enter/exit, so container and content move as one.
            // …or none while a hand pulls it, and the throw's own spring
            // after (NotchStretch).
            .animation(NotchStretch.heightAnimation(reduceMotion: reduceMotion), value: extraExpandedHeight)
            .onChange(of: state) { newState in
                if !reduceMotion {
                    runSquishAnimation(for: newState)
                }
                updateContentMount(for: newState)
            }
            .onAppear {
                contentMounted = state == .expanded
                maskState = state
            }
            // The presence indicator (spec 2026-08-17). It replaces CA-2's
            // lone amber dot, which said only "a meeting exists" — this says
            // which kind, and how long you have.
            //
            // Each side's content is centred in its own wing — the strip
            // between the camera housing's edge and the silhouette's outer
            // edge — so it sits exactly between the two, which is only tight
            // because the wing is barely wider than the content.
            .overlay(alignment: .top) {
                if let presenceState, presenceState.isActivity, !NotchActivityView.usesBand(presenceState) {
                    NotchActivityView(state: presenceState, notchWidth: notchSize.width)
                        .frame(width: currentWidth - currentFilletRadius * 2, height: notchSize.height)
                } else if let presenceState, presenceState.isActivity {
                    VStack(spacing: 0) {
                        Color.clear.frame(height: currentHeight - NotchActivityView.bandHeight(for: presenceState))
                        NotchActivityView(state: presenceState, cornerRadius: bottomCornerRadius)
                    }
                    .frame(width: currentWidth - currentFilletRadius * 2, height: currentHeight)
                } else if let presenceState {
                    // The shape's INNER rect: full silhouette height, and the
                    // width between its two straight sides (the fillet eats a
                    // radius off each). Anchoring inside this is what makes
                    // "inset from the edge of the notch" mean the real edge.
                    NotchPresenceView(
                        state: presenceState,
                        notchWidth: notchSize.width,
                        wingWidth: Self.presenceWingWidth
                    )
                    .frame(width: currentWidth - currentFilletRadius * 2,
                           height: notchSize.height)
                }
            }
            .animation(NotchAnimation.contentHug, value: activityBand)
            .animation(NotchAnimation.contentHug, value: presenceExtraWidth)
            .animation(NotchAnimation.hintFade, value: presence.state)

            // Expanded content — staggered fade-in.
            // The content is hard-clipped to the same NotchShape used for the
            // black silhouette so thumbnails / tiles can never paint outside
            // the rounded body (otherwise on taller presets the bottom rows
            // would visibly stick out past the rounded corners and look like
            // they had been "cut").
            // The clip is ALWAYS here; only what it clips comes and goes.
            // It used to be a modifier of the mounted content, so it was
            // born with that content on the opening frame — the heaviest one
            // — and could only start growing a run-loop later (async), behind
            // the black: the rows' edge trailed the silhouette, one part of
            // the notch arriving before the other (Marcello, 2026-12-03).
            // Always present, it moves in the same transaction as the black.
            ZStack(alignment: .top) {
            if contentMounted {
                content
                    // TOP alignment (FB4): if the content is ever taller than
                    // this window, the overflow must fall off the BOTTOM, never
                    // bleed up into the notch strip / tab row and get clipped by
                    // the screen top. The to-do view caps + scrolls its own body,
                    // so this is a belt-and-suspenders guard.
                    .frame(width: expandedSize.width - 32,
                           height: expandedSize.height + extraExpandedHeight - notchSize.height - 8,
                           alignment: .top)
                    .padding(.top, notchSize.height + 4)
                    // The block-level treatment is now deliberately light —
                    // opacity plus a whisper of blur. The visible motion comes
                    // from the CHILDREN, each on its own staggered spring via
                    // `.notchEntry(index:)`. Scaling the whole slab was what
                    // made a tall card look pasted-in rather than assembled.
                    .opacity(contentVisible ? 1.0 : 0.0)
                    .blur(radius: contentVisible ? 0 : 2)
                    // In on the content's spring; OUT at once (contentOut), so
                    // nothing is still fading after the black has gone.
                    .animation(
                        reduceMotion ? .easeInOut(duration: 0.1)
                            : (contentVisible ? NotchAnimation.contentIn : NotchAnimation.contentOut),
                        value: contentVisible
                    )
                    // Children read this to time their own entry against the
                    // silhouette's expansion.
                    .environment(\.notchContentAppeared, contentVisible)
            }
            }
                    // The content is laid out at its EXPANDED size the whole
                    // time — it never reflows while the notch grows or
                    // shrinks — and only the clip moves.
                    .frame(width: expandedSize.width, height: expandedSize.height + extraExpandedHeight,
                           alignment: .top)
                    // THE clip is the silhouette itself: the same shape, the
                    // same size, the same squish and the same spring, so the
                    // content can never show outside the black. It had its
                    // own (the root's contentHug) and no squish, and the rows
                    // led the black on the way in and outlived it on the way
                    // out (Marcello, 2026-10-18).
                    .mask(alignment: .top) {
                        NotchShape(
                            bottomRadius: bottomRadius(for: maskState),
                            filletRadius: filletRadius(for: maskState)
                        )
                        .frame(width: width(for: maskState), height: height(for: maskState))
                        .scaleEffect(x: squishScaleX, y: squishScaleY, anchor: .top)
                        // Content window + clip mask track the hugging
                        // silhouette on the same spring (§8.4).
                        .animation(NotchStretch.heightAnimation(reduceMotion: reduceMotion),
                                   value: extraExpandedHeight)
                    }

        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        // EVERYTHING here is drawn on `Color.black` — the silhouette is
        // pretending to be a hole in the hardware, so it cannot lighten in
        // Light mode and neither can what sits on it.
        //
        // Without this the presence line ("in 34′") took `labelColor` and
        // turned near-black on Light: black text on the black notch. The
        // panels that hang BELOW the notch are siblings of this view, not
        // children, so they keep following the system as they should.
        .darkGroundSurface()
    }

    /// Mount at once on expand; on collapse, unmount only once the
    /// silhouette has closed over the content.
    private func updateContentMount(for newState: NotchState) {
        unmountTask?.cancel()
        let spring = reduceMotion ? Animation.easeInOut(duration: 0.15)
            : (newState == .expanded ? NotchAnimation.expand
               : newState == .hovering ? NotchAnimation.hover : NotchAnimation.collapse)
        if newState == .expanded {
            NotchContentFade.openedAt = Date()
            // The clip is already where the black is (it follows every
            // state), so it grows with the black from this same frame.
            contentMounted = true
            withAnimation(spring) { maskState = .expanded }
            return
        }
        withAnimation(spring) { maskState = newState }
        guard contentMounted else { return }
        unmountTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 420_000_000)
            guard !Task.isCancelled, state != .expanded else { return }
            contentMounted = false
        }
    }

    // MARK: - Squish Animation (multi-phase spring sequence)
    //
    // Every phase runs inside ONE cancellable Task. When the state changes
    // mid-sequence the old task is cancelled, so late phases can never fire
    // on a notch that has already moved on — springs then blend from the
    // current (mid-flight) scale with preserved velocity.

    private func runSquishAnimation(for newState: NotchState) {
        squishTask?.cancel()
        squishTask = Task { @MainActor in
            switch newState {
            case .expanded:
                // Phase 1: anticipation squish (80ms)
                withAnimation(.spring(duration: 0.08, bounce: 0.0)) {
                    squishScaleX = 0.96
                    squishScaleY = 1.04
                }
                // Phase 2: overshoot
                try? await Task.sleep(nanoseconds: 80_000_000)
                guard !Task.isCancelled else { return }
                withAnimation(.spring(duration: 0.25, bounce: 0.3)) {
                    squishScaleX = 1.02
                    squishScaleY = 0.99
                }
                // Phase 3: settle
                try? await Task.sleep(nanoseconds: 180_000_000)
                guard !Task.isCancelled else { return }
                withAnimation(.spring(duration: 0.4, bounce: 0.1)) {
                    squishScaleX = 1.0
                    squishScaleY = 1.0
                }

            case .idle:
                // Phase 1: micro expand
                withAnimation(.spring(duration: 0.12, bounce: 0.2)) {
                    squishScaleX = 1.02
                    squishScaleY = 0.98
                }
                // Phase 2: settle
                try? await Task.sleep(nanoseconds: 120_000_000)
                guard !Task.isCancelled else { return }
                withAnimation(.spring(duration: 0.28, bounce: 0.0)) {
                    squishScaleX = 1.0
                    squishScaleY = 1.0
                }

            case .hovering:
                // Micro breath
                withAnimation(.spring(duration: 0.22, bounce: 0.3)) {
                    squishScaleX = 1.0
                    squishScaleY = 1.0
                }

            }
        }
    }
}
