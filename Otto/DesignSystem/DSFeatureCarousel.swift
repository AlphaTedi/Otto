import SwiftUI

// MARK: - Feature carousel: a release told in a few steps
//
// For the releases that need more than a banner (Marcello, 2026-11-15,
// option A): the notch opens onto a short sequence of steps, each a moving
// picture over a headline and a line, with dots and Back / Next below. The
// last step's button takes you into the feature.
//
// The pattern is Atlassian's benefits modal and spotlight tour (Skip and Next
// on the first step, Back from the second, always closable, shown once,
// three or four steps at most) with Apple's rule that it stays short and
// optional. Sizes on Otto's grid:
//
//   • media: a card the width of the content, filling the height the host
//     leaves (or `mediaHeight`), radius `menu` (20) — the same slot as DSMediaBanner, so
//     the same clips and scenes play in both;
//   • 16 under the media to the title (`cardTitle`), 4 to the body (`body`,
//     two lines reserved so the buttons never move between steps);
//   • text, dots and buttons indented 12 (`inset`) from the media card's
//     edges, all on the same two lines left and right, and 12 from the
//     foot under the buttons (2026-11-15);
//   • controls on one row: dots on the left (6, the current one a 16
//     capsule), Skip/Back ghost and Next primary `sm` (28) on the right —
//     the design system's buttons, unchanged.
//
// Keys belong to the host (FeatureTour): ← → step, ⏎ next, Esc closes.

struct DSFeatureStep: Identifiable {
    /// Stable across rebuilds: a host that rebuilds its steps (a step whose
    /// words follow a state) keeps the page from sliding on every change.
    let id: String
    let title: String
    let body: String
    let media: AnyView

    init<Media: View>(id: String = UUID().uuidString, title: String, body: String,
                      @ViewBuilder media: () -> Media) {
        self.id = id
        self.title = title
        self.body = body
        self.media = AnyView(media())
    }
}

struct DSFeatureCarousel: View {
    let steps: [DSFeatureStep]
    let index: Int
    /// Nil: the media takes whatever height the host leaves (the notch's
    /// fixed panel); a number for a host that hugs its content.
    var mediaHeight: CGFloat? = nil
    var skipTitle = "Skip"
    var backTitle = "Back"
    var nextTitle = "Next"
    var finishTitle = "Get started"
    /// The last step's own action is in its picture (Connect): the footer's
    /// finish steps back to an outline so it does not read as the way on.
    var finishIsQuiet = false
    let onBack: () -> Void
    let onNext: () -> Void
    let onSkip: () -> Void
    @Environment(\.dsPalette) private var palette
    /// Which way the last step change went, for the slide.
    @State private var forward = true
    @State private var shown = 0

    /// Text, dots and buttons sit this far in from the media card's edges
    /// and from the foot: indented under the picture, not flush with it
    /// (Marcello, 2026-11-15).
    static let inset: CGFloat = DSSpace.xl

    private var step: DSFeatureStep { steps[min(max(index, 0), steps.count - 1)] }
    private var isLast: Bool { index >= steps.count - 1 }

    var body: some View {
        if steps.isEmpty { EmptyView() } else { carousel }
    }

    private var carousel: some View {
        inspectedBody
            .dsInspect("Feature carousel", "step \(index + 1)/\(steps.count) · radius \(Int(DSRadius.menu))")
    }

    private var inspectedBody: some View {
        VStack(alignment: .leading, spacing: 0) {
            ZStack {
                step.media
                    .id(step.id)
                    .transition(slide)
            }
            .frame(maxWidth: .infinity)
            .frame(height: mediaHeight)
            .frame(maxHeight: mediaHeight == nil ? .infinity : nil)
            .background(palette.card)
            .clipShape(DSShape.squircle(DSRadius.menu))

            ZStack(alignment: .topLeading) {
                VStack(alignment: .leading, spacing: DSSpace.xs) {
                    Text(step.title)
                        .font(DSType.cardTitle)
                        .foregroundStyle(palette.textPrimary)
                        .lineLimit(1)
                    Text(step.body)
                        .font(DSType.body)
                        .foregroundStyle(palette.textSecondary)
                        .lineLimit(2, reservesSpace: true)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .id(step.id + step.title) // a step whose words change slides them too
                .transition(slide)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.top, DSSpace.xxl)
            .padding(.horizontal, Self.inset)

            HStack(spacing: DSSpace.m) {
                dots
                Spacer(minLength: DSSpace.m)
                PrimaryActionButton(title: index == 0 ? skipTitle : backTitle, variant: .ghost, size: .sm) {
                    index == 0 ? onSkip() : onBack()
                }
                .ottoTooltip(index == 0 ? skipTitle : backTitle, shortcut: index == 0 ? "esc" : "\u{2190}")
                PrimaryActionButton(title: isLast ? finishTitle : nextTitle, shortcutHint: "\u{23CE}",
                                    variant: isLast && finishIsQuiet ? .outline : .primary, size: .sm,
                                    action: onNext)
            }
            .padding(.top, DSSpace.xxl)
            // The same inset under the row as at its sides.
            .padding([.horizontal, .bottom], Self.inset)
        }
        .onChange(of: index) { new in
            forward = new >= shown
            shown = new
        }
        .onAppear { shown = index }
    }

    /// The page slides in the way you went, after the old one has gone:
    /// the old fades out fast and alone, so the two never show on top of
    /// each other (Marcello, 2026-11-29: a frame of both, overlapping).
    private var slide: AnyTransition {
        let out = AnyTransition.opacity.animation(Motion.fade)
        if Motion.isReduced { return .asymmetric(insertion: .opacity.animation(Motion.fade.delay(Motion.handoff)), removal: out) }
        let distance = DSSpace.xxl
        return .asymmetric(
            insertion: .opacity.combined(with: .offset(x: forward ? distance : -distance))
                .animation(Motion.contentHug.delay(Motion.handoff)),
            removal: out)
    }

    private var dots: some View {
        HStack(spacing: DSSpace.xs) {
            ForEach(steps.indices, id: \.self) { i in
                Capsule()
                    .fill(i == index ? palette.textPrimary : palette.textTertiary)
                    .frame(width: i == index ? DSSpace.xxl : DSSpace.s, height: DSSpace.s)
            }
        }
        .accessibilityElement()
        .accessibilityLabel("Step \(index + 1) of \(steps.count)")
    }
}
