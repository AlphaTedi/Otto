import SwiftUI

/// The media of the "New AI features" release banner (DSMediaBanner): Otto's
/// own suggestion rows, tilted like a screen seen from the side, ticking
/// themselves one after another. Live SwiftUI rather than a clip, so it is
/// always in the app's current look and costs no download.
struct AIFeatureMedia: View {
    @Environment(\.dsPalette) private var palette
    @State private var checked = 0

    private let rows: [(String, Color)] = [
        ("Call the dentist", DSColor.CategoryPalette.blue),
        ("Buy milk and eggs", DSColor.CategoryPalette.green),
        ("Send the slides to Anna", DSColor.CategoryPalette.purple),
        ("Fix the bathroom tap", DSColor.CategoryPalette.coral),
    ]

    var body: some View {
        ZStack(alignment: .topLeading) {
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
            .offset(x: DSSpace.xxl, y: DSSpace.xxl)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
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
