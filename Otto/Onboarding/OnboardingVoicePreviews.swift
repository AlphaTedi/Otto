import SwiftUI

// MARK: - Onboarding: Voice and AI pictures (Marcello, 2026-11-24)
//
// Two looping scenes for the right-hand panel, in the onboarding's own
// drawing (dark cards, white type), each a few beats on a timer:
//
//   • VoicePreview (Discover › Voice): the notch at rest; it grows its wings
//     and records — red dot, moving bars; Otto's eyes spin while it writes
//     up; the meeting's notes come down under it.
//   • TalkToTodosPreview (Connect your AI): a spoken line types itself into
//     a bubble, then falls apart into to-dos, each with its section and day.
//
// Under Reduce Motion both hold their last, fullest frame.

struct VoicePreview: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// 0 rest · 1 recording · 2 writing up · 3 notes shown
    @State private var beat = 0

    private static let housing: CGFloat = 150
    private static let wing: CGFloat = 34
    private static let height: CGFloat = 30
    private let red = Color(obHex: 0xFF453A)

    var body: some View {
        VStack(spacing: 18) {
            notch
            if beat == 3 { notes.transition(.opacity.combined(with: .offset(y: -12))) }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .foregroundStyle(Color(obHex: 0xF2F1F5))
        .task { await loop() }
        .accessibilityHidden(true)
    }

    private var notch: some View {
        let wings = beat == 1 || beat == 2
        let shape = UnevenRoundedRect(topLeading: 0, bottomLeading: 12, bottomTrailing: 12, topTrailing: 0)
        return HStack(spacing: 0) {
            ZStack {
                if beat == 1 {
                    Circle().fill(red).frame(width: 8, height: 8).transition(.scale.combined(with: .opacity))
                } else if beat == 2 {
                    OttoEyesLogo(color: .white, mode: .spinning).frame(height: 10).transition(.opacity)
                }
            }
            .frame(width: wings ? Self.wing : 0)
            Color.clear.frame(width: Self.housing)
            ZStack {
                if beat == 1 {
                    DSLiveWaveform(bars: 4, tint: Color.white.opacity(0.75), height: 12)
                        .fixedSize()
                        .transition(.opacity)
                }
            }
            .frame(width: wings ? Self.wing : 0)
        }
        .frame(height: Self.height)
        .background(shape.fill(.black))
        .shadow(color: .black.opacity(0.5), radius: 12, y: 8)
        .clipped()
    }

    private var notes: some View {
        let shape = RoundedRectangle(cornerRadius: 20, style: .continuous)
        return VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                OttoEyesLogo(color: .white, isAnimating: false).frame(height: 10)
                Text(L10n.t("ob.pv.voice.notes")).obFont(15, 600)
            }
            ForEach(["ob.pv.voice.line1", "ob.pv.voice.line2"], id: \.self) { key in
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Circle().fill(Color.white.opacity(0.4)).frame(width: 4, height: 4)
                    Text(L10n.t(key)).obFont(12.5).foregroundStyle(Color.white.opacity(0.75))
                }
            }
            HStack(spacing: 6) {
                Circle().fill(Color(obHex: 0x34C77B)).frame(width: 6, height: 6)
                Text(L10n.t("ob.pv.voice.todos")).obFont(11.5, 600).foregroundStyle(Color.white.opacity(0.6))
            }
            .padding(.top, 2)
        }
        .padding(18)
        .frame(width: 300, alignment: .leading)
        .background(shape.fill(Color(.sRGB, red: 8 / 255, green: 8 / 255, blue: 10 / 255, opacity: 0.94)))
        .overlay(shape.strokeBorder(Color.white.opacity(0.08), lineWidth: 1))
        .shadow(color: .black.opacity(0.55), radius: 25, y: 24)
    }

    private func loop() async {
        if reduceMotion { beat = 3; return }
        let beats: [(Int, Double)] = [(0, 1.0), (1, 2.6), (2, 1.6), (3, 3.2)]
        while !Task.isCancelled {
            for (next, seconds) in beats {
                withAnimation(.spring(response: 0.5, dampingFraction: 0.78)) { beat = next }
                try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
                if Task.isCancelled { return }
            }
        }
    }
}

struct TalkToTodosPreview: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// How much of the spoken line is shown, 0…1.
    @State private var typed: Double = 0
    /// How many to-dos have come out of it.
    @State private var shown = 0

    private static let todos: [(key: String, color: UInt32, chip: String)] = [
        ("ob.pv.ai.todo1", 0x6FA8FF, "ob.pv.ai.chip1"),
        ("ob.pv.ai.todo2", 0x34C77B, "ob.pv.ai.chip2"),
        ("ob.pv.ai.todo3", 0xC69BFF, "ob.pv.ai.chip3"),
    ]

    var body: some View {
        let line = L10n.t("ob.pv.ai.said")
        VStack(spacing: 22) {
            bubble(String(line.prefix(Int(Double(line.count) * typed))))
            VStack(spacing: 8) {
                ForEach(Array(Self.todos.prefix(shown).enumerated()), id: \.offset) { _, todo in
                    row(L10n.t(todo.key), color: Color(obHex: todo.color), chip: L10n.t(todo.chip))
                        .transition(.opacity.combined(with: .offset(y: -10)).combined(with: .scale(scale: 0.96)))
                }
            }
            .frame(width: 320, height: 132, alignment: .top)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .foregroundStyle(Color(obHex: 0xF2F1F5))
        .task { await loop(length: line.count) }
        .accessibilityHidden(true)
    }

    private func bubble(_ text: String) -> some View {
        let shape = RoundedRectangle(cornerRadius: 18, style: .continuous)
        return VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Circle().fill(Color(obHex: 0xFF453A)).frame(width: 7, height: 7)
                DSLiveWaveform(bars: 14, tint: Color.white.opacity(0.6), height: 12)
                    .frame(width: 90)
                    .opacity(typed < 1 ? 1 : 0.3)
            }
            Text(text.isEmpty ? " " : text + (typed < 1 ? "\u{2026}" : ""))
                .obFont(13.5, 500)
                .foregroundStyle(Color.white.opacity(0.9))
                .frame(maxWidth: .infinity, alignment: .leading)
                .fixedSize(horizontal: false, vertical: true)
                .frame(height: 40, alignment: .topLeading)
        }
        .padding(16)
        .frame(width: 320)
        .background(shape.fill(Color.white.opacity(0.07)))
        .overlay(shape.strokeBorder(Color.white.opacity(0.08), lineWidth: 1))
    }

    private func row(_ title: String, color: Color, chip: String) -> some View {
        HStack(spacing: 10) {
            RoundedRectangle(cornerRadius: 5, style: .continuous)
                .strokeBorder(color, lineWidth: 1.6)
                .frame(width: 16, height: 16)
            Text(title).obFont(13, 500)
            Spacer(minLength: 8)
            Text(chip).obFont(11, 600)
                .foregroundStyle(color)
                .padding(.horizontal, 8)
                .frame(height: 20)
                .background(Capsule().fill(color.opacity(0.16)))
        }
        .padding(.horizontal, 12)
        .frame(height: 38)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color.white.opacity(0.05)))
    }

    private func loop(length: Int) async {
        if reduceMotion { typed = 1; shown = Self.todos.count; return }
        while !Task.isCancelled {
            withAnimation(.easeOut(duration: 0.25)) { shown = 0 }
            typed = 0
            try? await Task.sleep(nanoseconds: 500_000_000)
            // The words arrive as they are spoken.
            for step in 1...max(1, length) {
                typed = Double(step) / Double(length)
                try? await Task.sleep(nanoseconds: 32_000_000)
                if Task.isCancelled { return }
            }
            try? await Task.sleep(nanoseconds: 450_000_000)
            for count in 1...Self.todos.count {
                withAnimation(.spring(response: 0.45, dampingFraction: 0.72)) { shown = count }
                try? await Task.sleep(nanoseconds: 280_000_000)
            }
            try? await Task.sleep(nanoseconds: 3_000_000_000)
        }
    }
}
