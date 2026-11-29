import SwiftUI

// MARK: - Otto's eyes become a check
//
// The "connected" moment (Marcello, 2026-11-29: a plain checkmark read as
// generated). Otto looks around for a beat, then the logo draws in on its
// own centre while a ring swells out of it — the two cross-fade through a
// blur, so it reads as one shape changing, not a swap — and the check
// draws itself inside the ring:
//
//   0      the logo, eyes moving (OttoEyesLogo, curious)
//   0.55   logo → scale 0.4, blur, fade; ring 0.4 → 1 (Motion.morph)
//   0.85   the check strokes in, 0 → 1 (Motion.draw)
//
// `size` is the ring's diameter; the logo spans 1.6 × it. Reduce Motion
// shows the check at once. Plays on appear; `id` it to replay.

struct OttoCheckMorph: View {
    var size: CGFloat = DSSize.controlXL
    /// The logo's colour (the host's primary text).
    var color: Color
    var tint: Color = DSColor.live

    @State private var morphed = false
    @State private var drawn = false

    var body: some View {
        ZStack {
            OttoEyesLogo(color: color, isAnimating: !morphed)
                .frame(width: size * 1.6)
                .scaleEffect(morphed ? 0.4 : 1)
                .blur(radius: morphed ? DSSpace.s : 0)
                .opacity(morphed ? 0 : 1)
            ZStack {
                Circle().fill(tint.opacity(0.16)) // ds-allow: success halo
                CheckShape()
                    .trim(from: 0, to: drawn ? 1 : 0)
                    .stroke(tint, style: StrokeStyle(lineWidth: size / 16, lineCap: .round, lineJoin: .round))
            }
            .frame(width: size, height: size)
            .scaleEffect(morphed ? 1 : 0.4)
            .blur(radius: morphed ? 0 : DSSpace.s)
            .opacity(morphed ? 1 : 0)
        }
        .frame(width: size * 1.6, height: size)
        .task {
            if Motion.isReduced { morphed = true; drawn = true; return }
            try? await Task.sleep(nanoseconds: 550_000_000)
            withAnimation(Motion.morph) { morphed = true }
            try? await Task.sleep(nanoseconds: 300_000_000)
            withAnimation(Motion.draw) { drawn = true }
        }
        .accessibilityElement()
        .accessibilityLabel(L10n.t("ai.action.connected"))
    }
}

/// The check, in a unit square: short arm down-right, long arm up-right.
private struct CheckShape: Shape {
    func path(in rect: CGRect) -> Path {
        var path = Path()
        path.move(to: CGPoint(x: rect.minX + rect.width * 0.3, y: rect.minY + rect.height * 0.52))
        path.addLine(to: CGPoint(x: rect.minX + rect.width * 0.44, y: rect.minY + rect.height * 0.66))
        path.addLine(to: CGPoint(x: rect.minX + rect.width * 0.71, y: rect.minY + rect.height * 0.37))
        return path
    }
}
