import SwiftUI

// MARK: - Segmented control: two or three views of one page
//
// The Voice page's "Meetings | Dictations". A capsule track with the
// current segment lifted on a sliding capsule — the same sliding highlight
// the dock gives the active space (`matchedGeometryEffect`, `Motion.swap`).
// Height `controlSM` (28), labels `label`, 12 inside each segment.
// Keys belong to the host: ← → or ⌘1/⌘2 (VoiceSpace).

struct DSSegmented: View {
    let options: [String]
    let selection: Int
    let onSelect: (Int) -> Void
    @Environment(\.dsPalette) private var palette
    @Namespace private var slide

    var body: some View {
        HStack(spacing: 0) {
            ForEach(options.indices, id: \.self) { index in
                let on = index == selection
                Button { onSelect(index) } label: {
                    Text(options[index])
                        .font(DSType.label)
                        .foregroundStyle(on ? palette.textPrimary : palette.textSecondary)
                        .padding(.horizontal, DSSpace.xl)
                        .frame(height: DSSize.controlSM - DSSpace.xs)
                        .background {
                            if on {
                                Capsule().fill(palette.rowFocus)
                                    .matchedGeometryEffect(id: "segment", in: slide)
                            }
                        }
                        .contentShape(Capsule())
                }
                .buttonStyle(DSPressStyle())
                .ottoTooltip(options[index], shortcut: "\u{2318}\(index + 1)")
                .accessibilityAddTraits(on ? .isSelected : [])
            }
        }
        .padding(DSSpace.xxs)
        .background(Capsule().fill(palette.card))
        .animation(Motion.swap, value: selection)
        .dsInspect("Segmented", "\(options.count) · height \(Int(DSSize.controlSM))")
    }
}
