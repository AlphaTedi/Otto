import SwiftUI

// MARK: - Notch presence indicator
//
// Otto used to give no passive sign that it was running. Unless you hovered
// the notch deliberately there was nothing to see, so you had to already know
// the app existed and remember to check it (Marcello's spec, 2026-08-17).
//
// This is the always-on answer to two questions: is Otto alive, and is
// something coming up. It lives in the COLLAPSED silhouette, in the wings
// either side of the camera housing — the same place the capture notification
// puts its content, because on a notch Mac the middle is not ours to draw in.
//
// ── On the shape ────────────────────────────────────────────────────────────
//
// The spec proposed building the flare as two overlapping rectangles of the
// same fill: a thin bezel strip on top, and a wider rounded rect whose top
// corner radius exceeds the strip's height, so the seam disappears and the
// wide shape reads as growing out of the bezel.
//
// That is not needed here, because `NotchShape` already draws exactly that
// silhouette as ONE path: its `filletRadius` is a concave quarter-curve at
// each top corner, which is precisely the "flare out of the bezel" the two-rect
// trick approximates — and being one path it has no seam to hide, animates as
// a single shape, and already masks the content. So the indicator is content
// inside the existing shape, not a new shape beside it.
//
// The one thing deliberately NOT built: a full-width black strip across the
// top of the screen. On a MacBook the black bezel the shape flares out of is
// the physical notch, which is already there; painting our own strip would
// cover the menu bar edge-to-edge on every Mac to simulate something this one
// has in hardware. See the note in the release for how to turn that on if it
// really is wanted.

// MARK: - Platform

/// Where an upcoming meeting happens. Drives the left glyph.
///
/// Meet, Zoom and Teams show the same marks as the meeting card
/// (MeetingPlatformIcon); other links get a tinted camera glyph.
enum MeetingPlatform: Equatable {
    case meet
    case zoom
    case teams
    case otherVideo
    case inPerson

    /// From the platform label CalendarStore already parses, falling back to
    /// the join URL's host when the label is missing.
    static func detect(platform: String?, url: URL?) -> MeetingPlatform {
        let haystack = ((platform ?? "") + " " + (url?.host ?? "")).lowercased()
        if haystack.contains("meet") || haystack.contains("google") { return .meet }
        if haystack.contains("zoom") { return .zoom }
        if haystack.contains("teams") || haystack.contains("microsoft") { return .teams }
        if url != nil { return .otherVideo }
        return .inPerson
    }

    /// The name MeetingPlatformIcon draws a mark for; nil for the rest.
    var brandName: String? {
        switch self {
        case .meet:  return "Google Meet"
        case .zoom:  return "Zoom"
        case .teams: return "Microsoft Teams"
        case .otherVideo, .inPerson: return nil
        }
    }

    var symbol: String {
        switch self {
        case .meet, .zoom, .teams, .otherVideo: return "video.fill"
        case .inPerson:                         return "person.2.fill"
        }
    }

    var tint: Color {
        switch self {
        case .meet:        return Color(hex: "#3BA55C")
        case .zoom:        return Color(hex: "#4A8CFF")
        case .teams:       return Color(hex: "#6264A7")
        // The indicator lives on the black silhouette, so these two take the
        // on-notch pair rather than the panel's semantic ladder.
        case .otherVideo:  return DSColor.onNotchSurface
        case .inPerson:    return DSColor.onNotchSurfaceMuted
        }
    }
}

// MARK: - What the indicator is showing

enum NotchPresenceState: Equatable {
    /// Nothing due. Otto is simply running.
    case resting
    /// Something with a start time close enough to be worth surfacing.
    case countdown(Countdown)
    /// A meeting is being recorded (MeetingRecorder): a red dot and the
    /// running time, over anything else — you must always see that Otto is
    /// listening.
    case recording(since: Date)
    /// The recording has stopped and the transcript and summary are being
    /// written: "Transcribing", with Otto's eyes moving.
    case wrappingUp
    /// Push-to-talk is recording (PushToTalkDictation): the dot and the real
    /// input levels.
    case dictating
    /// Push-to-talk locked by a double tap: a band under the housing with ✕,
    /// the levels and ✓.
    case dictatingLocked
    /// A short word in the band: nothing heard, the mic is busy…
    case notice(String)
    /// Push-to-talk heard nothing: Otto's eyes peek out under the housing.
    case nothingHeard

    /// Recording or wrapping up: the closed notch grows a band below the
    /// camera housing to show it (NotchActivityView), whatever the presence
    /// setting says — Otto listening must never be invisible.
    var isActivity: Bool {
        switch self {
        case .recording, .wrappingUp, .dictating, .dictatingLocked, .notice, .nothingHeard: return true
        default: return false
        }
    }

    struct Countdown: Equatable {
        /// nil for a plain to-do — nothing hosts it.
        let platform: MeetingPlatform?
        let minutes: Int
    }
}

extension NotchPresenceState.Countdown {
    /// "in 34′" — a prime mark for minutes, no unit word, no leading zero.
    /// Under a minute it reads "now" rather than counting a zero down.
    var label: String {
        minutes <= 0 ? L10n.t("presence.now") : "\(L10n.t("presence.in")) \(minutes)\u{2032}"
    }

    /// PURELY time-based, and deliberately not category-tinted.
    ///
    /// This dot is the only accent in an element that carries no label, so a
    /// second meaning has nothing to disambiguate it against. "How soon" is
    /// the question the indicator exists to answer, so it is the one the
    /// colour answers: it warms as the clock runs down.
    var dotColor: Color {
        switch minutes {
        case ..<2:  return Color(hex: "#E07A5F")      // now-ish
        case ..<6:  return DSColor.CategoryPalette.coral
        case ..<16: return DSColor.CategoryPalette.amber
        default:    return DSColor.CategoryPalette.blue
        }
    }
}

// MARK: - Model

/// Decides what the collapsed notch should be showing, and re-publishes on a
/// clock so "in 34′" is never stale.
@MainActor
final class NotchPresence: ObservableObject {
    static let shared = NotchPresence()

    @Published private(set) var state: NotchPresenceState = .resting

    /// How far ahead a plain to-do's due time starts counting down. Meetings
    /// use CalendarStore's own ambient window, which the user can already set.
    private let todoHorizonMinutes = 60

    private var ticker: Timer?

    #if DEBUG
    /// Forces a state so the headless harness can drive the indicator without
    /// a real meeting 34 minutes away. Never compiled into Release.
    var debugOverride: NotchPresenceState? {
        didSet { recompute() }
    }
    #endif

    // No deinit tearing the timer down: this is a `shared` singleton that
    // lives for the process, and a nonisolated deinit cannot touch actor state
    // anyway. The timer holds `self` weakly, so there is no cycle to break.
    private init() {
        recompute()
        // 15s, not 60s: a minute-granularity label ticking on a minute-long
        // timer drifts by up to a minute against the wall clock, and "in 3′"
        // sitting there while it is really 2 is the one thing a countdown
        // cannot do.
        ticker = Timer.scheduledTimer(withTimeInterval: 15, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.recompute() }
        }
    }

    /// Both sources, nearest first.
    ///
    /// Meetings and to-dos both qualify — the spec asked whether this was
    /// calendar-only, and there is no reason a to-do with a real due time is
    /// less worth surfacing than an event. Calendar data is already flowing
    /// (CalendarStore), so nothing new has to be asked of the user for it.
    func recompute() {
        #if DEBUG
        if let forced = debugOverride {
            if forced != state { withAnimation(NotchAnimation.contentHug) { state = forced } }
            return
        }
        #endif
        if let since = MeetingRecorder.shared.startedAt {
            let next = NotchPresenceState.recording(since: since)
            if next != state { withAnimation(NotchAnimation.contentHug) { state = next } }
            return
        }
        if MeetingRecorder.shared.isWrappingUp {
            if state != .wrappingUp { withAnimation(NotchAnimation.contentHug) { state = .wrappingUp } }
            return
        }
        // Push-to-talk, after a meeting (which always wins the band).
        let dictation: NotchPresenceState?
        switch PushToTalkDictation.shared.phase {
        case .recording: dictation = PushToTalkDictation.shared.isLocked ? .dictatingLocked : .dictating
        case .transcribing: dictation = .wrappingUp
        case .notice(let text): dictation = .notice(text)
        case .nothingHeard: dictation = .nothingHeard
        case .idle, .ready: dictation = nil
        }
        if let dictation {
            if state != dictation { withAnimation(NotchAnimation.contentHug) { state = dictation } }
            return
        }
        let calendar = CalendarStore.shared
        var best: NotchPresenceState.Countdown?

        if let meeting = calendar.ambientMeeting {
            best = .init(
                platform: .detect(platform: meeting.platform, url: meeting.videoURL),
                minutes: max(0, meeting.minutesUntilStart)
            )
        }

        let now = Date()
        let horizon = TimeInterval(todoHorizonMinutes * 60)
        let dueSoon = TodoStore.shared.items
            .filter { !$0.isCompleted }
            .compactMap { item -> Int? in
                guard let due = item.dueDate else { return nil }
                let delta = due.timeIntervalSince(now)
                guard delta >= -60, delta <= horizon else { return nil }
                return Int((delta / 60).rounded(.down))
            }
            .min()

        if let minutes = dueSoon, minutes < (best?.minutes ?? .max) {
            // No platform: nothing hosts a to-do, so the left slot carries the
            // to-do's own mark rather than a borrowed meeting glyph.
            best = .init(platform: nil, minutes: max(0, minutes))
        }

        let next: NotchPresenceState = best.map { .countdown($0) } ?? .resting
        guard next != state else { return }
        withAnimation(NotchAnimation.contentHug) { state = next }
    }

}

// MARK: - View

extension NotchPresenceState {
    /// One line for the debug harness — what a person would see.
    var debugDescription: String {
        switch self {
        case .resting: return "resting"
        case .recording(let since):
            return "recording(since=\(since))"
        case .wrappingUp: return "wrappingUp"
        case .dictating: return "dictating"
        case .dictatingLocked: return "dictatingLocked"
        case .notice(let text): return "notice(\(text))"
        case .nothingHeard: return "nothingHeard"
        case .countdown(let c):
            return "countdown(platform=\(c.platform.map(String.init(describing:)) ?? "todo") "
                 + "label='\(c.label)' minutes=\(c.minutes))"
        }
    }
}

/// The content drawn inside the collapsed silhouette.
///
/// Laid out as two wings with a fixed gap between them, because on a notch Mac
/// the middle is the camera housing. `notchWingWidth` is the same environment
/// value the capture notification uses for exactly this reason.
struct NotchPresenceView: View {
    let state: NotchPresenceState
    /// The camera housing's width. Nothing may be drawn across it.
    let notchWidth: CGFloat
    /// The strip between the housing's edge and the silhouette's outer edge.
    let wingWidth: CGFloat

    var body: some View {
        // Each side's content is CENTRED in its wing, so it sits exactly
        // between the edge of the physical notch and the edge of ours.
        //
        // Centring only works because the wing is barely wider than the
        // content: at 53pt against 41pt of countdown there is 6pt either side,
        // so "centred in the wing" and "almost touching both edges" are the
        // same placement. In the first version the wings were 74pt and the
        // glyph floated in the middle of all that space, which is why edge
        // anchoring looked like the fix — the real problem was the width.
        HStack(spacing: 0) {
            // The glyph sits toward the OUTER edge, the same distance from it
            // as the countdown on the other side: centred in the wing it read
            // as pushed in from the left (Marcello, 2026-10-03).
            leading
                .padding(.leading, Self.glyphInset)
                .frame(width: wingWidth, alignment: .leading)
            Color.clear.frame(width: notchWidth)
            trailing
                .frame(width: wingWidth)
        }
        // Vertically centred in the notch's own height. Nothing hangs below
        // it any more, so there is no protrusion to align against.
        .frame(maxHeight: .infinity, alignment: .center)
        .allowsHitTesting(false)
    }

    /// From the silhouette's outer edge to the meeting glyph.
    static let glyphInset: CGFloat = 10

    @ViewBuilder
    private var leading: some View {
        switch state {
        case .resting:
            EmptyView()
        case .recording, .wrappingUp, .dictating, .dictatingLocked, .notice, .nothingHeard:
            // Drawn in the band below instead (NotchActivityView).
            EmptyView()
        case .countdown(let countdown):
            if let platform = countdown.platform, let brand = platform.brandName {
                // The platform's own mark, the one the meeting card wears
                // (Marcello, 2026-09-30: "dovrebbe essere di Google Meet").
                MeetingPlatformIcon(platform: brand)
                    .frame(width: 13, height: 13)
            } else if let platform = countdown.platform {
                OttoIcon(platform.symbol, pointSize: 11)
                    .foregroundStyle(platform.tint)
            } else {
                // A to-do: its own checkbox, at the size the app draws it.
                RoundedRectangle(cornerRadius: DSRadius.checklistCheckboxCorner,
                                 style: .continuous)
                    .strokeBorder(DSColor.onNotchSurface.opacity(0.8), lineWidth: 1.4)
                    .frame(width: 11, height: 11)
            }
        }
    }

    @ViewBuilder
    private var trailing: some View {
        switch state {
        case .resting:
            // Never rendered — NotchShapeView refuses to show the indicator at
            // all while resting, so the closed notch matches the hardware.
            EmptyView()
        case .recording, .wrappingUp, .dictating, .dictatingLocked, .notice, .nothingHeard:
            EmptyView()
        case .countdown(let countdown):
            // On the TEXT's baseline, not centred on its box: the box includes
            // the descender, which left the dot sitting low beside "now".
            // Its centre lands ~3.5pt above the baseline, mid x-height.
            HStack(alignment: .firstTextBaseline, spacing: 4) {
                Circle()
                    .fill(countdown.dotColor)
                    .frame(width: 6, height: 6)
                    .shadow(color: countdown.dotColor.opacity(0.55), radius: 3)
                    .alignmentGuide(.firstTextBaseline) { d in d.height + 0.5 }
                Text(countdown.label)
                    // Monospaced digits so the label does not reflow — and so
                    // the width the wing is sized against is a constant.
                    .font(.system(size: 11, weight: .medium).monospacedDigit())
                    // On the black silhouette, not on a panel — see
                    // DSColor.onNotchSurface.
                    .foregroundStyle(DSColor.onNotchSurface)
                    .fixedSize()
            }
            .transition(.opacity)
        }
    }
}

/// What the closed notch shows while Otto listens (Marcello, 2026-11-15):
///
///   • recording, dictating, transcribing → two slim WINGS either side of
///     the camera housing, no added height: the red dot on the left; on the
///     right a few small bars (the real voice for push-to-talk), or Otto's
///     eyes while the words are written up;
///   • a short notice ("Nothing heard") → a band under the housing, the
///     notch's own width — words need the room.
struct NotchActivityView: View {
    let state: NotchPresenceState
    /// The camera housing's width, which the wings flank.
    var notchWidth: CGFloat = 0
    /// The silhouette's bottom corner radius, for controls concentric with it.
    var cornerRadius: CGFloat = DSRadius.control

    /// The band's height under the housing (notices, the locked dictation).
    static let bandHeight: CGFloat = DSSize.controlLG

    /// "Nothing heard" is taller: the eyes' lower half, then the words.
    static func bandHeight(for state: NotchPresenceState) -> CGFloat {
        state == .nothingHeard ? NothingHeardEyes.height : bandHeight
    }
    /// Each wing beside the housing: just the dot or the bars, close to the
    /// housing, with a few points to the outer edge (Marcello, 2026-11-15 —
    /// 36 left a gap, 24 touched the edge).
    static let wingWidth: CGFloat = DSSize.controlSM

    /// Notices and a locked dictation take the band; the rest, the wings.
    static func usesBand(_ state: NotchPresenceState) -> Bool {
        switch state {
        case .notice, .dictatingLocked, .nothingHeard: return true
        default: return false
        }
    }

    /// How much wider than the housing the silhouette grows.
    static func extraWidth(for state: NotchPresenceState) -> CGFloat {
        usesBand(state) ? bandOutset * 2 : wingWidth(for: state) * 2
    }

    /// Every wing state is the same width: the spinner takes the dot's own
    /// place, at the dot's scale (Marcello, 2026-11-26 — a wider wing and a
    /// bigger spinner still reached under the camera housing).
    static func wingWidth(for state: NotchPresenceState) -> CGFloat { wingWidth }

    /// How far the band reaches past the housing on each side: at exactly
    /// its width the hardware's own rounded corners showed as a step above
    /// a narrower band (Marcello, 2026-11-16).
    static let bandOutset: CGFloat = DSSpace.s

    var body: some View {
        Group {
            if state == .dictatingLocked {
                LockedDictationBar(outerRadius: cornerRadius)
                    .frame(height: Self.bandHeight)
            } else if state == .nothingHeard {
                NothingHeardEyes()
                    .frame(height: NothingHeardEyes.height)
            } else if case .notice(let text) = state {
                Text(text)
                    .font(DSType.label)
                    .foregroundStyle(DSColor.onNotchSurface)
                    .lineLimit(1)
                    .frame(maxWidth: .infinity)
                    .padding(.horizontal, DSSpace.l)
                    .frame(height: Self.bandHeight)
            } else {
                HStack(spacing: 0) {
                    leading.frame(width: Self.wingWidth(for: state))
                    Color.clear.frame(width: notchWidth)
                    trailing.frame(width: Self.wingWidth(for: state))
                }
                .frame(maxHeight: .infinity)
            }
        }
        .environment(\.colorScheme, .dark)
        .transition(.opacity)
        .allowsHitTesting(false)
    }

    @ViewBuilder private var leading: some View {
        if state == .wrappingUp {
            PupilSpinner()
                .accessibilityLabel(L10n.t("presence.transcribing"))
        } else {
            DSRecordingDot()
        }
    }

    @ViewBuilder private var trailing: some View {
        switch state {
        case .wrappingUp:
            // Not EmptyView: a frame on it takes no room, the row lost this
            // wing and the spinner slid 14 pt in, under the housing.
            Color.clear
        case .dictating:
            DictationLevels()
        default:
            DSLiveWaveform(bars: 4, tint: DSColor.onNotchSurface.opacity(0.6), height: DSSpace.l)
                .fixedSize()
        }
    }
}

/// Nothing was heard (Marcello, 2026-11-24): the words stay, and above them
/// Otto peeks out of the notch — the empty state's peeking logo upside down.
/// The logo is large and its top half stays hidden under the housing; the
/// lower halves of the eyes show, the pupils looking around. It slides down
/// on arrival; the band closing takes it back up.
struct NothingHeardEyes: View {
    @State private var out = false

    /// One eye; their lower halves show below the housing.
    private static let eye: CGFloat = DSSpace.xxl + DSSpace.xs
    private static var peek: CGFloat { eye / 2 }
    /// The band: the peek, air, the words, air below (2026-11-24: the words
    /// sat on the notch's edge and the eyes on the words).
    static var height: CGFloat { peek + DSSpace.l + DSSpace.xl + DSSpace.l + DSSpace.xl }

    var body: some View {
        VStack(spacing: DSSpace.l) {
            OttoPeekingEyes(size: Self.eye)
                // The upper half above the band, under the housing; sliding
                // down from fully hidden.
                .frame(height: Self.peek, alignment: .bottom)
                .offset(y: out ? 0 : -Self.eye)
            Text(L10n.t("voice.err.nothingHeard.short"))
                .font(DSType.label)
                .foregroundStyle(DSColor.onNotchSurface)
                .lineLimit(1)
        }
        .padding(.bottom, DSSpace.l + DSSpace.xs)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
        .onAppear { withAnimation(Motion.snap) { out = true } }
    }
}

/// Just Otto's two eyes — the logo's "o"s, white with dark pupils — looking
/// down and around. Under Reduce Motion they hold, looking down.
private struct OttoPeekingEyes: View {
    let size: CGFloat

    var body: some View {
        TimelineView(.animation(paused: Motion.isReduced)) { context in
            let t = Motion.isReduced ? 0 : context.date.timeIntervalSinceReferenceDate
            Canvas { gc, canvas in
                let r = size / 2
                let pupil = r * 57.48 / 158.88
                // Down, wandering side to side; the same look in both eyes.
                let dx = (sin(t * 1.1) * 0.45 + sin(t * 2.9) * 0.07) * (r - pupil)
                let dy = (0.42 + sin(t * 0.8) * 0.12) * (r - pupil)
                for cx in [r, canvas.width - r] {
                    gc.fill(Path(ellipseIn: CGRect(x: cx - r, y: 0, width: size, height: size)),
                            with: .color(DSColor.onNotchSurface))
                    gc.fill(Path(ellipseIn: CGRect(x: cx + dx - pupil, y: r + dy - pupil,
                                                   width: pupil * 2, height: pupil * 2)),
                            with: .color(DSColor.notchSurface))
                }
            }
        }
        .frame(width: size * 2 + DSSpace.m, height: size)
        .accessibilityHidden(true)
    }
}

/// Transcribing (Marcello, 2026-11-24): Otto's logo for a beat; the letters
/// go and only the two pupils stay; they slide together onto a ring and
/// become an arc spinner (loading-ui's "arc"), turning until it is done.
private struct PupilSpinner: View {
    /// 0 the logo · 1 just the pupils · 2 the arc
    @State private var stage = 0
    @State private var turn = false

    /// The recording dot's footprint, a little more for the ring to read.
    private static let size: CGFloat = DSSpace.xl
    private static let line: CGFloat = 1.5
    /// The logo at this height is as wide as the wing allows around the dot's
    /// place; it leaves exactly the two pupils' spacing.
    private static let logoHeight: CGFloat = DSSpace.m
    private static var pupilGap: CGFloat { logoHeight * 971 / 473 * (837.043 - 183.8) / 971 }
    private static var pupil: CGFloat { logoHeight * 2 * 57.48 / 473 }

    var body: some View {
        ZStack {
            OttoEyesLogo(color: DSColor.onNotchSurface, isAnimating: false)
                .frame(height: Self.logoHeight)
                .opacity(stage == 0 ? 1 : 0)
            // The pupils, white now the letters are gone; together onto the ring.
            ForEach([-1.0, 1.0], id: \.self) { side in
                Circle()
                    .fill(DSColor.onNotchSurface)
                    .frame(width: Self.pupil, height: Self.pupil)
                    .offset(x: stage == 2 ? side * Self.size / 2 : side * Self.pupilGap / 2,
                            y: Self.logoHeight * (253.884 - 236.5) / 473)
                    .opacity(stage == 1 ? 1 : 0)
            }
            Circle()
                .stroke(DSColor.onNotchSurface.opacity(0.18), lineWidth: Self.line)
                .opacity(stage == 2 ? 1 : 0)
            Circle()
                .trim(from: 0, to: stage == 2 ? 0.3 : 0.02)
                .stroke(DSColor.onNotchSurface, style: StrokeStyle(lineWidth: Self.line, lineCap: .round))
                .rotationEffect(.degrees(turn ? 360 : 0))
                .opacity(stage == 2 ? 1 : 0)
        }
        .frame(width: Self.size, height: Self.size)
        .task {
            guard !Motion.isReduced else { stage = 2; return }
            try? await Task.sleep(nanoseconds: 450_000_000)
            withAnimation(Motion.appear) { stage = 1 }
            try? await Task.sleep(nanoseconds: 350_000_000)
            withAnimation(Motion.snap) { stage = 2 }
            if let spin = Motion.spin { withAnimation(spin) { turn = true } }
        }
    }
}

/// A locked dictation's band (Marcello, 2026-11-15): ✕ on the left, the
/// live levels in the middle, ✓ in white on the right. Drawn only — the
/// clicks are read by NotchController against each half, because the closed
/// notch never activates and a SwiftUI button there would need two clicks.
/// The locked dictation with the notch open: the band, come off the notch,
/// as a pill under it — the same ✕, levels and ✓, here real buttons (the
/// open notch takes clicks). Fn still ends it, Esc on Fn's tap cancels.
struct LockedDictationPill: View {
    let width: CGFloat

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: NotchActivityView.bandHeight / 2, style: .continuous)
        LockedDictationBar(outerRadius: NotchActivityView.bandHeight / 2,
                           onCancel: { PushToTalkDictation.shared.cancel() },
                           onEnd: { PushToTalkDictation.shared.end() })
            .frame(width: width, height: NotchActivityView.bandHeight)
            .background(shape.fill(DSColor.notchSurface))
            .overlay(shape.strokeBorder(DSColor.onNotchSurface.opacity(0.08), lineWidth: DSSize.hairline))
            .shadow(color: DSColor.shadowStrong, radius: DSSpace.xl, y: DSSpace.m)
    }
}

struct LockedDictationBar: View {
    /// The notch's bottom corner radius.
    let outerRadius: CGFloat
    /// Set when the keys are real buttons (the pill); the closed notch's
    /// clicks are read by NotchController instead.
    var onCancel: (() -> Void)? = nil
    var onEnd: (() -> Void)? = nil
    @ObservedObject private var transcriber = PushToTalkDictation.shared.transcriber

    /// A keycap-sized key, as on "Add 3 to-dos ⌘ ↩" (Marcello, 2026-11-16).
    private static let side: CGFloat = DSSize.controlXS - DSSpace.xs
    /// Equal on the bottom and the sides, so each button's corner is
    /// concentric with the notch's: radius = outer − inset (Marcello,
    /// 2026-11-15 — round and edge-tight read wrong).
    private static var inset: CGFloat { (NotchActivityView.bandHeight - side) / 2 }
    private var radius: CGFloat { max(DSRadius.keycap, outerRadius - Self.inset) }

    var body: some View {
        HStack(spacing: DSSpace.l) {
            pressable(key("xmark", fill: DSColor.onNotchSurface.opacity(0.22), glyph: DSColor.onNotchSurface),
                      action: onCancel, tip: L10n.t("voice.close"))
            DSWaveform(levels: transcriber.levels, tint: DSColor.onNotchSurface)
                .frame(maxWidth: .infinity)
                .frame(height: DSSpace.xxl)
            pressable(key("checkmark", fill: DSColor.onNotchSurface, glyph: DSColor.notchSurface),
                      action: onEnd, tip: L10n.t("dictation.finish"))
        }
        .padding(.horizontal, Self.inset)
    }

    @ViewBuilder
    private func pressable(_ view: some View, action: (() -> Void)?, tip: String) -> some View {
        if let action {
            Button(action: action) { view }
                .buttonStyle(DSPressStyle())
                .ottoTooltip(tip)
        } else {
            view.accessibilityLabel(tip)
        }
    }

    private func key(_ symbol: String, fill: Color, glyph: Color) -> some View {
        OttoIcon(symbol, pointSize: 9)
            .foregroundStyle(glyph)
            .frame(width: Self.side, height: Self.side)
            .background(RoundedRectangle(cornerRadius: radius, style: .continuous).fill(fill))
    }
}

/// Push-to-talk's few bars: the recorder's last few levels, flat until you
/// speak — never a pulse, which looked like voice before any. Shaped so a
/// normal voice already fills most of the height (Marcello, 2026-11-15):
/// a small gate keeps room noise flat, a square root lifts the quiet end.
private struct DictationLevels: View {
    @ObservedObject private var transcriber = PushToTalkDictation.shared.transcriber

    /// Middle bars reach highest, like a small equaliser.
    private static let weights: [CGFloat] = [0.7, 1, 0.85, 0.6]
    private static let barWidth: CGFloat = 2.5
    private static let gate: CGFloat = 0.08

    var body: some View {
        let recent = Array(transcriber.levels.suffix(Self.weights.count))
        let padded = Array(repeating: CGFloat(0), count: Self.weights.count - recent.count) + recent
        HStack(spacing: DSSpace.xxs) {
            ForEach(Self.weights.indices, id: \.self) { i in
                Capsule()
                    .fill(DSColor.onNotchSurface.opacity(0.6))
                    .frame(width: Self.barWidth,
                           height: Self.barWidth + (DSSpace.l - Self.barWidth) * Self.shape(padded[i]) * Self.weights[i])
            }
        }
        .frame(height: DSSpace.l)
        .animation(Motion.press, value: transcriber.levels.count)
    }

    private static func shape(_ level: CGFloat) -> CGFloat {
        let open = max(0, level - gate) / (1 - gate)
        return min(1, open.squareRoot() * 1.5)
    }
}
