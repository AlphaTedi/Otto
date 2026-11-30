import SwiftUI
import AppKit

// MARK: - Floating panels: the default layout, hanging BELOW the notch
//
// Born as an experiment (Marcello's Figma, 2026-08-19), now the default
// `NotchLayout.panels`: stop treating the notch as a container. It goes back to being a small always-there object that carries
// only meeting presence — icon on the left, "in 34'" on the right — and
// clicking it summons two panels that float in the middle of the screen and
// are visibly NOT part of it.
//
// Everything is drawn in the same transparent panel window that already
// exists, with real gaps between the pieces. That is what makes them read as
// separate objects: the desktop shows through the gaps, so there is nothing to
// fake. Three separate NSWindows would have to be moved, ordered and collapsed
// in lockstep for no visual gain.
//
// EVERY number the design cares about is in PanelMetrics, in one place, because
// these are exactly the values that get retuned against the Figma file.

enum PanelMetrics {
    // Straight from the Figma CSS export (node 1098-4805). Not measured off a
    // render this time — every number below is quoted, which is why the panel
    // is 657 and not the 592 two rounds of pixel-reading produced.

    /// THE accent. One cyan for every checkbox and the active tab, replacing
    /// the per-section colours those used to take. Stated as the source of
    /// truth, superseding the purple explored earlier.
    static let accent = Color(hex: "#10EFF2")

    static let blockWidth: CGFloat = 657
    /// 24 (Marcello, 2026-09-25: 40, then 32, still too round). Corner
    /// furniture sits 16 in from both edges, so its own radius is 24 − 16 = 8
    /// and the curves are concentric (`SpaceChrome.cornerInset`).
    static let blockRadius: CGFloat = DSRadius.block
    /// Figma's fixed footer material; the pills sit above its blurred sample.
    static let floatingFooterDepth: CGFloat = 95
    /// The progressive blur's reach: the footer plus 64pt above the pills'
    /// top edge (Marcello, 2026-09-26: 40 sat too close to the pills).
    static let floatingFooterBlurDepth: CGFloat = floatingFooterDepth + 24
    /// 16 top, nothing on the other sides — the children carry their own.
    static let panelTopPadding: CGFloat = 16
    /// Between the creation-bar block and the list block.
    static let sectionGap: CGFloat = 16
    /// From the bottom of the capture field to the top of the section row —
    /// in EVERY space, which is the whole reason it is a named constant.
    ///
    /// It used to be two numbers in two places: 10pt inside InlineDraftRow
    /// plus `sectionGap` where that row is placed. The Notes composer is a
    /// different view in a different file and had neither, so switching from a
    /// list to Notes moved the pills 26pt up the panel and the whole row
    /// jumped (Marcello, 2026-09-07). Two spaces drawing the same furniture
    /// have to measure it with the same ruler.
    ///
    /// 26 originally, which is what the to-do row happened to carry — 10 of its
    /// own plus a 16pt section gap. Inherited rather than chosen, and once both
    /// spaces used it the size of it became obvious: it pushed the sections a
    /// long way from the field they belong to (Marcello, 2026-09-09).
    static let fieldToTabsGap: CGFloat = 14

    // Creation bar
    static let barOuterInset: CGFloat = 16     // the wrapper's 0 16px
    static let barPaddingH: CGFloat = 20
    static let barPaddingV: CGFloat = 12
    /// 16, was 24: the field read as a pill (Marcello, 2026-10-03).
    static let barRadius: CGFloat = DSRadius.bar
    static let barHeight: CGFloat = 59

    // Checkboxes — one size everywhere now, bar and rows alike
    static let checkboxSize: CGFloat = DSSize.box
    static let checkboxStroke: CGFloat = 2
    static let checkboxRadius: CGFloat = DSRadius.keycap

    // List
    /// The container's ONE side line (2026-10-03): the field, the section
    /// bar's ends, every row's slab and the notes stream all start and end
    /// at the field's edge. Was 24, 8pt inside the field's 16.
    static let listInset: CGFloat = barOuterInset
    /// Tightened from the export's 6. The rows were reading far too far
    /// apart against the previous build, and the gap plus the label's own box
    /// were compounding.
    /// 6, per the export — rows are 37 tall on a 43pt pitch. At 2 the rows
    /// were 37 tall but nearly touching, which is the other half of why the
    /// spacing "looked off".
    static let listRowGap: CGFloat = 6
    static let rowPaddingH: CGFloat = 12
    /// Between a row's checkbox and its text. 6 read as the two touching;
    /// the checkbox is 18pt and needs air to be its own object.
    static let rowInnerGap: CGFloat = 12
    /// 4, not the export's 8. Two 8s stack into 16pt of air inside every
    /// single-line row, which is where most of the distance was coming from.
    static let rowTextInset: CGFloat = 4
    /// The list fades out before it reaches the tabs underneath.
    /// The trailing affordances on a row: ⏎ in its own box, a hairline, then
    /// the grip, hard against the right edge.
    static let rowActionGap: CGFloat = 6
    /// A row is 37 tall with an 18pt checkbox, so the checkbox gets 9.5 above
    /// and below against 12 either side — near enough to read as even. Letting
    /// the height fall out of the text instead is what left the checkbox
    /// touching top and bottom while it had 12pt of air left and right.
    static let rowMinHeight: CGFloat = 37
    /// THE row radius — rest, hover, focus, selection and the expanded card
    /// alike. 12 read as too round on an opened card (2026-09-25 spec); 8 is
    /// the corner-furniture radius (window 24 − inset 16), so every small
    /// surface in the panel shares one curve.
    /// 14 since 2026-10-03: the opened to-do took 14 from Marcello's mock and
    /// hover/focus kept 8, so one row changed shape as it opened. 14 is also
    /// the concentric value — window 24 − the list's 10 inset.
    static let rowRadius: CGFloat = DSRadius.row
    /// ⏎ badge: 23x18, 1pt border, radius 6.
    static let enterBadgeWidth: CGFloat = 23
    static let enterBadgeHeight: CGFloat = 18
    static let enterBadgeRadius: CGFloat = 6
    /// Grip: 3pt dots, 2pt apart, in a 16pt box.
    static let gripDot: CGFloat = 3
    static let gripGap: CGFloat = 2
    static let gripBox: CGFloat = 16
    /// The trailing gutter, RESERVED on every row whether anything is drawn in
    /// it or not: badge 23 + 6 + rule 1 + 6 + grip 16. Held open permanently
    /// so the title's width never changes — see the comment at its use.
    static let rowActionsWidth: CGFloat = 52  // ⌘⏎ badge + gap + grip; no separator since 2026-10-02

    // Section tabs, now at the BOTTOM
    static let tabsInset: CGFloat = barOuterInset
    static let tabsDividerPaddingV: CGFloat = 12
    static let tabsTopPadding: CGFloat = 8
    // 24 → 16: with the block hugging, the foot read as a slab of empty
    // glass under the tabs (Thomas, 2026-09-01).
    static let tabsBottomPadding: CGFloat = 16
    static let tabsGap: CGFloat = 14
    static let tabPaddingH: CGFloat = 12
    static let tabPaddingV: CGFloat = 8
    /// Active is a full pill, inactive is barely rounded. The asymmetry is
    /// deliberate — it is what makes the active one read as selected rather
    /// than merely tinted.
    static let tabActiveRadius: CGFloat = 48
    static let avatarSize: CGFloat = 24

    /// The to-do panel STOPS. 556 is the drawn height.
    static let todoBlockMaxHeight: CGFloat = 556
    /// The collapsed Completed row: chevron, label, count.
    static let completedHeaderHeight: CGFloat = 24
    /// How far the pinned Completed section may grow before it scrolls on its
    /// own. Enough for a handful of rows — the archive is a record, not a
    /// second list to work in.
    static let completedExpandedMaxHeight: CGFloat = 160

    /// From the bottom of the notch to the first panel.
    static let notchGap: CGFloat = 72
    /// Between the two panels.
    static let blockGap: CGFloat = 24
    /// 24, matching `listInset` — the to-do panel's own side spacing.
    ///
    /// At 16 the meeting card's contents sat 8pt closer to the edge than the
    /// list did directly below it, and against a 32pt corner that reads as the
    /// two blocks being built to different rules (Marcello, 2026-08-23).
    static let blockPadding: CGFloat = 24
    static let meetingRadius: CGFloat = DSRadius.card


    /// How long the alert waits before snoozing itself.
    /// 25 was long enough that an alert nobody wanted sat there being
    /// ignored (Marcello, 2026-09-06). Long enough to read a meeting title
    /// and decide, not long enough to become furniture.
    static let autoSnoozeSeconds: Double = 15

    // The drop shadow, and the room it needs.
    //
    // 44 was not enough and the halo was still being sliced. A SwiftUI shadow
    // RADIUS is a blur sigma, not an extent — the visible falloff reaches
    // roughly three times it, so a 24pt shadow was still painting 70pt out
    // and meeting a hard window edge, which reads as a cropped black band
    // rather than as a shadow at all.
    //
    // So the shadow is softer AND the margin is computed from it rather than
    // typed beside it. The two cannot drift apart, and if the shadow is ever
    // retuned the window follows on its own.
    static let shadowRadius: CGFloat = 18
    static let shadowOffsetY: CGFloat = 8
    static let shadowMargin: CGFloat = shadowRadius * 3 + shadowOffsetY   // 62
}

private extension View {
    /// The shared surface both panels sit on.
    func panelBlock(radius: CGFloat = PanelMetrics.blockRadius) -> some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        return self
            .frame(width: PanelMetrics.blockWidth, alignment: .leading)
            // The glass background was rounded, but its content could still
            // composite past that silhouette. Clip the complete panel too.
            .clipShape(shape)
            // Glass, not a black fill. A black panel on a dark desktop has no
            // edge to find; what separates glass from what is behind it is the
            // blur and the lit rim, which work at any background brightness.
            .liquidGlass(in: shape)
            // The shadow stays and matters MORE on glass: a translucent panel
            // needs the ground shadow to sit above the desktop rather than
            // dissolve into it.
            //
            // Cast by the block's SHAPE, and kept outside it. `.shadow` on the
            // block itself shadowed everything drawn in it: on translucent
            // glass that was a grey halo round the logo and the text, and a
            // dark band above the pills' blur — invisible in dark mode, plain
            // in light (Marcello, 2026-11-02).
            .background(
                shape.fill(Color.black)
                    .shadow(color: DSColor.shadowStrong,
                            radius: PanelMetrics.shadowRadius, y: PanelMetrics.shadowOffsetY)
                    .mask(
                        Rectangle()
                            .padding(-PanelMetrics.shadowMargin)
                            .overlay(shape.blendMode(.destinationOut))
                            .compositingGroup()
                    )
                    .allowsHitTesting(false)
            )
    }
}

/// The stack's tap target, present only when tapping it would do something.


// MARK: - Auto-snoozing Snooze

/// Snooze that snoozes itself if you ignore it.
///
/// The alert opens the panel on its own, so it also has to be able to close
/// itself — an interruption that waits forever for a click is just a modal
/// with extra steps. The button fills over `PanelMetrics.autoSnoozeSeconds` and
/// fires at the end, so the countdown IS the button rather than a separate
/// progress bar competing with it.
///
/// Hovering pauses it. Someone whose pointer is on the button is deciding, and
/// deciding must not be punished by having the thing decide for them.
struct AutoSnoozeButton: View {
    /// Whether this card's Snooze shows a running countdown. False on a card
    /// the user opened deliberately — nothing there has interrupted them, so
    /// nothing there should time out.
    var countsDown: Bool = true
    let action: () -> Void

    @ObservedObject private var calendar = CalendarStore.shared
    /// The fill, 0...1 — PRESENTATION only. It is written once per resume and
    /// animated to 1, so reading it back tells you nothing about how much time
    /// is left: `withAnimation` sets the value immediately and interpolates
    /// only the drawing. The old code did read it back, which is why one pass
    /// of the pointer over this button filled the capsule instantly and
    /// stopped the clock for good.
    @State private var progress: CGFloat = 0

    var body: some View {
        // A Button, not `.onTapGesture`.
        //
        // This is why Snooze "did not take the click the first or second time"
        // while Join, right beside it, always worked: Join is a Button and
        // this was a bare tap gesture sitting under an ancestor that claimed
        // the whole card as its own tap target. Two peer tap gestures over one
        // point resolve unpredictably; a Button's press gesture takes
        // precedence over an ancestor's (Marcello, 2026-09-06).
        Button(action: action) {
            HStack(spacing: DSSpace.xs) {
                Text(L10n.t("cal.snoozeShort"))
                Keycap(text: "S", tone: .onDark, size: 9)
            }
        }
        // Join's sibling, so the same button: outline, xs. The fill is the
        // clock: it grows from the leading edge INSIDE the button, clipped by
        // its shape — one object, not a button with a progress bar bolted on
        // (Marcello, 2026-10-03).
        .buttonStyle(DSButtonStyle(variant: .outline, size: .xs, progress: progress))
        .onHover { hovering in
            guard countsDown else { return }
            // Pause, do not reset. Restarting the clock every time the pointer
            // crossed the button would make it effectively never fire.
            if hovering { calendar.pauseAutoSnooze() } else { calendar.resumeAutoSnooze() }
        }
        // The store owns the deadline; this only draws it. Mirror whatever it
        // is doing now, and again whenever it starts or stops.
        .onAppear { syncFill() }
        .onChange(of: calendar.autoSnoozeRunning) { _ in syncFill() }
        .panelTooltip(L10n.t("cal.snoozeAutoHint"))
    }

    /// Drive the fill to match the store's clock: animate to full over
    /// whatever is left while it runs, freeze where it got to while it does
    /// not.
    private func syncFill() {
        guard countsDown else { return }
        let elapsed = 1 - CGFloat(calendar.autoSnoozeRemaining / PanelMetrics.autoSnoozeSeconds)
        if calendar.autoSnoozeRunning {
            withAnimation(.linear(duration: 0)) { progress = elapsed }
            withAnimation(.linear(duration: calendar.autoSnoozeRemaining)) { progress = 1 }
        } else {
            withAnimation(.linear(duration: 0)) { progress = elapsed }
        }
    }
}

// MARK: - Meeting block

/// The nearest meeting, with the rest of the day stacked behind it.
///
/// Collapsed, later meetings are two narrower slivers peeking out from under
/// the top card — the iOS notification-stack idea. It says "there is more"
/// using the cards themselves rather than a count, and clicking anywhere on
/// the stack opens the full list.
struct PanelMeetingBlock: View {
    @ObservedObject private var calendar = CalendarStore.shared
    @ObservedObject private var recorder = MeetingRecorder.shared

    var body: some View {
        // ONE snapshot per evaluation, and this is a crash fix, not tidying.
        //
        // `upcomingToday` re-filters `meetings` against a FRESH `Date()` on
        // every single access, and this body read it four times: once for
        // isEmpty, once to subscript [0], twice for the peek count. A meeting
        // whose end passed between the isEmpty check and the subscript left
        // the array empty and `[0]` trapped — the app died on opening the
        // notch, at exactly the moment a meeting was ending (Marcello,
        // 2026-08-22, with a 12:00-13:00 event).
        //
        // Invisible on a Mac with no meetings, which is every test run here:
        // an empty list always takes the isEmpty branch and never reaches the
        // subscript at all.
        if let call = recorder.offer {
            // A call Otto noticed comes before the calendar's card.
            NotetakerOfferCard(call: call)
                .padding(PanelMetrics.blockPadding)
                .panelBlock(radius: PanelMetrics.meetingRadius)
                .transition(.opacity)
        } else {
            // A snoozed meeting leaves the card (CalendarStore.cardMeeting).
            let list = calendar.cardMeeting.map { [$0] } ?? []
            content(for: list)
        }
    }

    @ViewBuilder
    private func content(for meetings: [DetectedMeeting]) -> some View {
        // `.first` rather than `[0]`, so even a snapshot that is somehow empty
        // renders nothing instead of trapping.
        if let next = meetings.first {
            body(for: meetings, next: next)
        }
    }

    /// ONE CARD: the meeting that is next, and nothing else.
    ///
    /// It used to open into a stack of every meeting today, the way a
    /// notification group opens. That stack is taller than the space above the
    /// panel, so it drew straight over the to-do window and the two became
    /// unreadable together (Marcello, 2026-09-21, screenshot). The rest of the
    /// day is not lost — it is in the Calendar space, which is where a list of
    /// meetings belongs and where it has room to be a list.
    ///
    /// So there is no expanded state to overlap with, no deck under the card
    /// promising one, and no tap gesture offering to open it. A card that
    /// cannot expand should not look like it can.
    @ViewBuilder
    private func body(for meetings: [DetectedMeeting], next: DetectedMeeting) -> some View {
        PanelMeetingCard(meeting: next, isNext: true)
            .padding(PanelMetrics.blockPadding)
            .panelBlock(radius: PanelMetrics.meetingRadius)
                .transition(.opacity)
    }

}

// MARK: - One meeting card

struct PanelMeetingCard: View {
    let meeting: DetectedMeeting
    var isNext: Bool = true

    @ObservedObject private var calendar = CalendarStore.shared

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            MeetingPlatformIcon(platform: meeting.platform,
                                hasVideo: meeting.videoURL != nil)
                .frame(width: 22, height: 22)
                .opacity(isNext ? 1 : 0.55)

            VStack(alignment: .leading, spacing: 0) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(meeting.timeRangeLabel)
                        .font(.system(size: 11))
                        .monospacedDigit()
                        .foregroundStyle(isNext ? DSColor.CategoryPalette.amber
                                                : DSColor.textFaint)
                    Spacer(minLength: 8)
                    Text(countdown)
                        .font(.system(size: 11))
                        .monospacedDigit()
                        .foregroundStyle(DSColor.textSecondary)
                        .lineLimit(1)
                        .layoutPriority(1)
                }

                Text(meeting.title.isEmpty ? L10n.t("cal.untitled") : meeting.title)
                    .font(.system(size: DSFont.cardTitleSize, weight: .medium))
                    .foregroundStyle(isNext ? DSColor.textPrimaryBright : DSColor.textSecondary)
                    .lineLimit(1)
                    .padding(.top, 3)

                HStack(alignment: .center, spacing: 8) {
                    // No Notes button for now (Marcello, 2026-10-19): Join
                    // and Snooze are the card's verbs.
                    if meeting.videoURL != nil {
                        PrimaryActionButton(title: L10n.t("cal.join"),
                                            shortcutHint: isNext ? "\u{2318}\u{21A9}" : "",
                                            size: .xs) { join() }
                    }
                    // ALWAYS. A meeting with no video link had a Join button
                    // and nothing else, so its card sat visibly empty on the
                    // left and there was no way to dismiss it at all — a plain
                    // "Lunch" placeholder could not be told to go away
                    // (Marcello, 2026-08-22).
                    //
                    // The countdown fill is a different matter: it only runs
                    // on the meeting that actually interrupted, or every card
                    // on screen would quietly snooze itself after 25 seconds.
                    AutoSnoozeButton(
                        countsDown: calendar.activeAlert?.id == meeting.id
                    ) { calendar.snooze(meeting) }
                    Spacer(minLength: 8)
                    AvatarStack(
                        names: meeting.avatarNames,
                        emails: meeting.avatarEmails,
                        diameter: 24,
                        maxVisible: 3,
                        isMuted: !isNext,
                        // The ring separates overlapping discs, so it has to be
                        // whatever is actually behind them — glass, not black.
                        ringColor: Color.dynamicOverlay(light: 0.10, dark: 0.10)
                    )
                }
                .padding(.top, 10)
            }
        }
    }

    private var countdown: String {
        let m = meeting.minutesUntilStart
        if m <= 0 { return L10n.t("presence.now") }
        if m < 60 { return "\(L10n.t("presence.in")) \(m) min" }
        return "\(L10n.t("presence.in")) \(m / 60)h \(m % 60)m"
    }

    private func join() {
        guard let url = meeting.videoURL else { return }
        NSWorkspace.shared.open(url)
        NotchController.shared.attentionLeft()
    }
}

// MARK: - The whole detached column

struct FloatingPanelsView: View {
    @ObservedObject private var tour = FeatureTour.shared
    /// The connect step's footer follows the connection ("Not now" → "Get started").
    @ObservedObject private var aiConnection = AIConnection.shared
    @ObservedObject private var aiFlow = AIConnectFlow.shared
    @ObservedObject private var meetingRecorder = MeetingRecorder.shared
    @ObservedObject private var controller = NotchController.shared
    @ObservedObject private var store = TodoStore.shared
    @ObservedObject private var calendar = CalendarStore.shared
    @ObservedObject private var notes = NotesStore.shared
    @ObservedObject private var updates = UpdateController.shared
    @EnvironmentObject private var appState: AppState
    @State private var meetingHeight: CGFloat = 0
    @State private var updateHeight: CGFloat = 0

    /// A new version, above the to-do panel. It lived only in the notch
    /// container, so on the floating panels (the default) nobody ever saw an
    /// update (Marcello, 2026-11-30, on 1.77.2).
    private var showsUpdate: Bool {
        updates.showsBanner && !tour.isPresented && store.panelPath.count == 1
    }

    /// Inside a page (a note, Insights, a new section) the meeting card does
    /// not stay up above it as a second live panel — the page is the one
    /// surface (top-navigation spec, "Meeting e notes").
    private var showsMeetingCard: Bool {
        MeetingRecorder.shared.offer != nil
            || (store.panelPath.count == 1 && calendar.cardMeeting != nil)
    }

    /// The to-do panel is centred in the screen's usable area rather than
    /// hanging just under the notch (top-navigation spec, "Materiale e
    /// layout"). The meeting card, when there is one, sits above it without
    /// moving it. Never closer to the notch than the old 72.
    private var topGap: CGFloat {
        guard let screen = controller.notchScreen else { return PanelMetrics.notchGap }
        let visible = screen.visibleFrame
        let menuBar = screen.frame.maxY - visible.maxY
        let centred = menuBar + (visible.height - PanelMetrics.todoBlockMaxHeight) / 2
        let meeting = showsMeetingCard && meetingHeight > 0 ? meetingHeight + PanelMetrics.blockGap : 0
        let update = showsUpdate && updateHeight > 0 ? updateHeight + PanelMetrics.blockGap : 0
        return max(PanelMetrics.notchGap, centred - meeting - update)
    }

    var body: some View {
        VStack(spacing: PanelMetrics.blockGap) {
            if showsMeetingCard {
                PanelMeetingBlock()
                    .background(interactiveFrame)
                    .background(GeometryReader { proxy in
                        Color.clear.preference(key: MeetingCardHeightKey.self, value: proxy.size.height)
                    })
                    .onPreferenceChange(MeetingCardHeightKey.self) { meetingHeight = $0 }
                    .transition(.opacity)
            }

            if showsUpdate {
                UpdateAlertCard()
                    .frame(width: PanelMetrics.blockWidth)
                    .background(interactiveFrame)
                    .background(GeometryReader { proxy in
                        Color.clear.preference(key: UpdateCardHeightKey.self, value: proxy.size.height)
                    })
                    .onPreferenceChange(UpdateCardHeightKey.self) { updateHeight = $0 }
                    .transition(.opacity)
            }

            // No padding here: TodoTabView carries its own, to the same
            // number. Applying both is what made the panel's insets read as
            // roughly twice the design.
            // NO height frame at all: the block is its content's height.
            //
            // It was pinned at 556 for a while so the tab bar never moved
            // between sections — but that left a three-item list floating in
            // mostly empty glass, and hugging is the product's own second
            // principle. Restored by explicit call (Thomas, 2026-09-01).
            //
            // Not even `.frame(maxHeight: 556)`: in SwiftUI a max frame is
            // "grow to this if the parent offers it", exactly as
            // `maxWidth: .infinity` claims the width — so with the column
            // proposing the whole window the block still drew 556 with the
            // list top-aligned inside it (Thomas's screenshot, 2026-09-01).
            // The ceiling lives where it can be enforced without stretching:
            // the scroll region's own budget (TodoBrowsingView.maxRegion),
            // which is derived from todoBlockMaxHeight.
            // While an alert is live the card is ALONE.
            //
            // The notch opened itself for the meeting; putting the whole to-do
            // panel under it makes the user find the one thing that summoned
            // it. It also removes the duplicate: the panel used to draw its
            // own copy of the alert card inside itself, so the same meeting
            // appeared twice, once above the other (Marcello, 2026-08-23).
            if tour.isPresented {
                // The release's "what's new" in the floating panels too: it
                // lived only in the notch, so people on panels never saw it.
                DSFeatureCarousel(steps: tour.steps, index: tour.index,
                                  skipTitle: L10n.t("tour.skip"), backTitle: L10n.t("tour.back"),
                                  nextTitle: L10n.t("tour.next"), finishTitle: tour.finishTitle,
                                  onBack: { tour.back() }, onNext: { tour.next() }, onSkip: { tour.close() })
                    .padding(PanelMetrics.blockPadding)
                    .frame(height: PanelMetrics.todoBlockMaxHeight, alignment: .top)
                    .panelBlock()
                    .background(interactiveFrame)
                    // Its keys (← → ⏎ Esc): the list's router is not mounted.
                    .background(TodoBrowsingKeyHandler())
                    .transition(.opacity)
            } else if calendar.activeAlert == nil, !calendar.alertLeaving {
                TodoTabView()
                    // FIXED, in the floating panels only.
                    //
                    // This reverses a deliberate change (Thomas, 2026-09-01,
                    // "Hug the block itself"), and the reasoning behind that
                    // one still holds where it applies: inside the notch the
                    // silhouette IS the window, so a half-empty block is
                    // half-empty glass and hugging is right.
                    //
                    // A floating panel is a different object. It is a card on
                    // the desktop, and a card that changes size every time you
                    // look at a different section moves the tabs, the foot and
                    // its own shadow with it — which is what Marcello asked to
                    // stop (2026-09-05). Hugging stays in the container, where
                    // it belongs.
                    //
                    // A definite height, not `maxHeight`: a max frame is "grow
                    // to this if offered", which is exactly what drew the block
                    // at 556 with the list stranded at the top of it.
                    .frame(height: PanelMetrics.todoBlockMaxHeight, alignment: .top)
                    .panelBlock()
                    .background(interactiveFrame)
                    .transition(.opacity)
            }
        }
        .animation(NotchAnimation.contentHug, value: calendar.activeAlert?.id)
        // The two panels are neighbours, so they sample as one.
        //
        // Without this each block opens its own sampling region and the two
        // can resolve differently over the same desktop — the meeting card
        // reading a shade apart from the to-do panel directly beneath it. The
        // spacing matches the gap between them so the container knows how near
        // "near" is.
        .glassGroup(spacing: PanelMetrics.blockGap)
        .padding(.top, topGap)
        .animation(NotchAnimation.contentHug, value: showsMeetingCard)
        .animation(NotchAnimation.contentHug, value: showsUpdate)
        .padding(.bottom, PanelMetrics.shadowMargin)
        .padding(.horizontal, PanelMetrics.shadowMargin)
        .frame(maxWidth: .infinity, alignment: .center)
        // The window has to be tall enough to hold the column, and the hover
        // zone has to match it or the notch collapses out from under the
        // panels the moment the pointer leaves the notch itself.
        .background(
            GeometryReader { proxy in
                Color.clear.preference(key: PanelColumnHeightKey.self,
                                       value: proxy.size.height)
            }
        )
        .onPreferenceChange(PanelColumnHeightKey.self) { height in
            appState.panelColumnHeight = height
        }
        .onPreferenceChange(PanelInteractiveFramesKey.self) { frames in
            controller.setPanelContentFrames(frames)
        }
        .onDisappear {
            controller.setPanelContentFrames([])
        }
    }

    private var interactiveFrame: some View {
        GeometryReader { proxy in
            Color.clear.preference(key: PanelInteractiveFramesKey.self,
                                   value: [proxy.frame(in: .named("notchPanelContent"))])
        }
    }
}

private struct PanelInteractiveFramesKey: PreferenceKey {
    static let defaultValue: [CGRect] = []
    static func reduce(value: inout [CGRect], nextValue: () -> [CGRect]) {
        value.append(contentsOf: nextValue())
    }
}

private struct UpdateCardHeightKey: PreferenceKey {
    static let defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = max(value, nextValue()) }
}

private struct MeetingCardHeightKey: PreferenceKey {
    static let defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = max(value, nextValue()) }
}

struct PanelColumnHeightKey: PreferenceKey {
    static let defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = max(value, nextValue())
    }
}
