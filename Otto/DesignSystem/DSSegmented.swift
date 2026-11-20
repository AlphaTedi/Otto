import SwiftUI

// MARK: - Segmented control: two or three views of one page
//
// The Voice page's "Meetings | Dictations". A capsule track with the
// current segment lifted on a sliding capsule — the same sliding highlight
// the dock gives the active space (`matchedGeometryEffect`, `Motion.swap`).
// A 32-pt thumb in a 40-pt track (proportioned like iOS's, 2026-11-21),
// labels `label`, 16 inside each segment.
// Keys belong to the host: ← → or ⌘1/⌘2 (VoiceSpace).

struct DSSegmented: View {
    let options: [String]
    let selection: Int
    let onSelect: (Int) -> Void
    @Environment(\.dsPalette) private var palette
    @Namespace private var slide
    /// The thumb stretches while it travels and settles back on `Motion.snap`,
    /// like iOS 26's segmented control (Marcello, 2026-11-20).
    @State private var stretched = false

    var body: some View {
        HStack(spacing: 0) {
            ForEach(options.indices, id: \.self) { index in
                let on = index == selection
                Button { onSelect(index) } label: {
                    Text(options[index])
                        .font(DSType.label)
                        .foregroundStyle(on ? palette.textPrimary : palette.textSecondary)
                        .padding(.horizontal, DSSpace.xxl)
                        .frame(height: DSSize.controlMD)
                        .background {
                            if on {
                                thumb.matchedGeometryEffect(id: "segment", in: slide)
                            }
                        }
                        .contentShape(Capsule())
                }
                .buttonStyle(DSPressStyle())
                .ottoTooltip(options[index], shortcut: "\u{2318}\(index + 1)")
                .accessibilityAddTraits(on ? .isSelected : [])
            }
        }
        .padding(DSSpace.xs)
        // The track is the notch's Liquid Glass, like the dock's bar.
        .background(Color.clear.notchGlass(in: Capsule()))
        .animation(Motion.snap, value: selection)
        .onChange(of: selection) { _ in
            guard !Motion.isReduced else { return }
            withAnimation(Motion.press) { stretched = true }
            Task { @MainActor in
                try? await Task.sleep(nanoseconds: 140_000_000)
                withAnimation(Motion.snap) { stretched = false }
            }
        }
        .dsInspect("Segmented", "\(options.count) · height \(Int(DSSize.controlMD + DSSpace.xs * 2))")
    }

    /// A lighter pane on the glass, with the top edge catching the light.
    private var thumb: some View {
        Capsule()
            .fill(palette.rowFocus)
            .overlay(Capsule().strokeBorder(
                LinearGradient(colors: [DSColor.onNotchSurface.opacity(0.22), .clear],
                               startPoint: .top, endPoint: .bottom),
                lineWidth: 1))
            .scaleEffect(x: stretched ? 1.12 : 1, y: stretched ? 0.9 : 1)
    }
}
