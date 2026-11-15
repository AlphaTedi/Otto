import SwiftUI

/// The media of the "New AI features" release banner (DSMediaBanner): Otto's
/// own suggestion rows, tilted like a screen seen from the side, ticking
/// themselves one after another. Live SwiftUI rather than a clip, so it is
/// always in the app's current look and costs no download.
struct AIFeatureMedia: View {
    /// True in the banner's small slot: the panel runs off the edges. False
    /// in a wide slot (the feature carousel): centred, whole.
    var bleeds = true
    @Environment(\.dsPalette) private var palette
    @State private var checked = 0

    private let rows: [(String, Color)] = [
        ("Call the dentist", DSColor.CategoryPalette.blue),
        ("Buy milk and eggs", DSColor.CategoryPalette.green),
        ("Send the slides to Anna", DSColor.CategoryPalette.purple),
        ("Fix the bathroom tap", DSColor.CategoryPalette.coral),
    ]

    var body: some View {
        ZStack(alignment: bleeds ? .topLeading : .center) {
            LinearGradient(colors: [DSColor.recording.opacity(0.18), .clear],
                           startPoint: .topLeading, endPoint: .bottomTrailing)
            // The panel starts inside the frame and runs off its right and
            // bottom edges, like a screen glimpsed past the card's edge.
            VStack(alignment: .leading, spacing: DSSpace.xs) {
                DSSectionLabel(text: "Suggested")
                ForEach(Array(rows.enumerated()), id: \.offset) { index, row in
                    HStack(spacing: DSSpace.s) {
                        DSCheckbox(size: .row, isChecked: index < checked, tint: row.1)
                        Text(row.0)
                            .font(DSType.meta)
                            .foregroundStyle(palette.textPrimary)
                            .lineLimit(1)
                            .fixedSize()
                    }
                    .padding(.horizontal, DSSpace.s)
                    .frame(height: DSSize.controlXS)
                    .dsRowBackground(hover: false, focused: index == checked)
                }
            }
            .padding(DSSpace.l)
            .frame(width: DSSize.controlXL * 5, alignment: .leading)
            .background(DSShape.squircle(DSRadius.row).fill(palette.card))
            .rotation3DEffect(.degrees(14), axis: (x: 0.25, y: 1, z: -0.1), perspective: 0.5)
            .offset(x: bleeds ? DSSpace.xxl : 0, y: bleeds ? DSSpace.xxl : 0)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: bleeds ? .topLeading : .center)
        .allowsHitTesting(false)
        .task {
            // One row a beat, then start over.
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 900_000_000)
                withAnimation(Motion.complete) { checked = checked >= rows.count ? 0 : checked + 1 }
            }
        }
    }
}

/// Feature-tour scene: speaking a to-do — the recorder row, then the words
/// typing themselves into the row, on a loop.
struct TalkToOttoMedia: View {
    @Environment(\.dsPalette) private var palette
    @State private var typed = 0
    private let sentence = "Call the dentist tomorrow and buy milk"

    var body: some View {
        VStack(spacing: DSSpace.l) {
            HStack(spacing: DSSpace.m) {
                OttoIcon("xmark", pointSize: 13)
                    .frame(width: DSSize.controlSM, height: DSSize.controlSM)
                    .notchGlass(in: Circle())
                DSLiveWaveform(bars: 28, tint: palette.textSecondary, height: DSSpace.xxl)
                    .frame(maxWidth: .infinity)
                OttoIcon("stop.fill", pointSize: 11)
                    .foregroundStyle(DSColor.recording)
                    .frame(width: DSSize.controlSM, height: DSSize.controlSM)
                    .notchGlass(in: Circle(), tint: DSColor.recording)
            }
            HStack(spacing: DSSpace.m) {
                DSCheckbox(size: .row, isChecked: false, tint: DSColor.CategoryPalette.green)
                Text(String(sentence.prefix(typed)))
                    .font(DSType.body)
                    .foregroundStyle(palette.textPrimary)
                    .lineLimit(1)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, DSSpace.m)
            .frame(height: DSSize.controlMD)
            .dsRowBackground(hover: false, focused: true)
        }
        .padding(DSSpace.xl)
        .frame(width: DSSize.controlXL * 9)
        .background(DSShape.squircle(DSRadius.row).fill(palette.card))
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(LinearGradient(colors: [DSColor.CategoryPalette.green.opacity(0.18), .clear],
                                   startPoint: .topLeading, endPoint: .bottomTrailing))
        .allowsHitTesting(false)
        .task {
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 60_000_000)
                typed = typed >= sentence.count + 25 ? 0 : typed + 1
            }
        }
    }
}

/// Feature-tour scene: a meeting — the closed notch listening, then the
/// action items it found ticking themselves.
struct MeetingNotesMedia: View {
    @Environment(\.dsPalette) private var palette
    @State private var checked = 0
    private let items = ["Giulia finishes the pricing page", "Send the investor slides"]

    var body: some View {
        VStack(spacing: DSSpace.l) {
            HStack(spacing: DSSpace.l) {
                DSRecordingDot()
                DSLiveWaveform(bars: 20, tint: DSColor.onNotchSurface.opacity(0.6), height: DSSpace.xxl)
                    .frame(maxWidth: .infinity)
            }
            .padding(.horizontal, DSSpace.xl)
            .frame(width: DSSize.controlXL * 6, height: NotchActivityView.bandHeight)
            .background(DSShape.squircle(DSRadius.row).fill(Color.black))
            VStack(alignment: .leading, spacing: DSSpace.xs) {
                DSSectionLabel(text: "Action items")
                ForEach(Array(items.enumerated()), id: \.offset) { index, item in
                    HStack(spacing: DSSpace.m) {
                        DSCheckbox(size: .row, isChecked: index < checked, tint: DSColor.CategoryPalette.blue)
                        Text(item)
                            .font(DSType.body)
                            .foregroundStyle(palette.textPrimary)
                            .lineLimit(1)
                    }
                    .frame(height: DSSize.controlSM)
                }
            }
            .padding(DSSpace.xl)
            .frame(width: DSSize.controlXL * 8, alignment: .leading)
            .background(DSShape.squircle(DSRadius.row).fill(palette.card))
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(LinearGradient(colors: [DSColor.recording.opacity(0.16), .clear],
                                   startPoint: .topLeading, endPoint: .bottomTrailing))
        .allowsHitTesting(false)
        .task {
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 1_100_000_000)
                withAnimation(Motion.complete) { checked = checked >= items.count ? 0 : checked + 1 }
            }
        }
    }
}

/// Feature-tour scene: dictating anywhere — a key held, the closed notch
/// listening, the words landing in another app's text field.
struct DictateAnywhereMedia: View {
    @Environment(\.dsPalette) private var palette
    @State private var typed = 0
    private let sentence = "Thanks, I'll send the deck by tomorrow morning."

    private var held: Bool { typed < 20 }

    var body: some View {
        VStack(spacing: DSSpace.xl) {
            HStack(spacing: DSSpace.l) {
                DSRecordingDot()
                DSLiveWaveform(bars: 16, tint: DSColor.onNotchSurface.opacity(held ? 0.6 : 0.2), height: DSSpace.xxl)
                    .frame(maxWidth: .infinity)
            }
            .padding(.horizontal, DSSpace.xl)
            .frame(width: DSSize.controlXL * 5, height: NotchActivityView.bandHeight)
            .background(DSShape.squircle(DSRadius.row).fill(Color.black))
            .opacity(held ? 1 : 0.4)
            HStack(spacing: DSSpace.m) {
                Text(String(sentence.prefix(max(0, typed - 20))))
                    .font(DSType.body)
                    .foregroundStyle(palette.textPrimary)
                    .lineLimit(1)
                Rectangle().fill(palette.textPrimary).frame(width: DSSize.hairline * 2, height: DSSpace.xxl)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, DSSpace.l)
            .frame(width: DSSize.controlXL * 9, height: DSSize.controlLG)
            .background(DSShape.squircle(DSRadius.control).fill(palette.card))
            Keycap(text: "fn", tone: .onDark, size: DSType.cardTitleSize)
                .scaleEffect(held ? 0.94 : 1)
                .opacity(held ? 1 : 0.6)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(LinearGradient(colors: [DSDock.voice.opacity(0.18), .clear], // ds-allow: the Voice button's own coral, the scene is about it
                                   startPoint: .topLeading, endPoint: .bottomTrailing))
        .allowsHitTesting(false)
        .task {
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 70_000_000)
                withAnimation(Motion.press) { typed = typed >= sentence.count + 45 ? 0 : typed + 1 }
            }
        }
    }
}
