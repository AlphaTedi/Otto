import SwiftUI

// MARK: - Radio card: one choice of a few, as a card
//
// The onboarding's style step (OBRadioCard) on the design system's grid, for
// choices inside the notch: "Pick your AI" in the what's-new carousel
// (Marcello, 2026-11-29, after Current.app's "Pick your coding agent").
//
//   • a 16 ring on the left — 1.5 stroke, 5 when chosen (a filled dot);
//   • title `label`, hint `caption` tertiary on ONE line, 2 between them;
//   • padding 12 × 10, radius `row`; the chosen card gets `rowFocus` and a
//     `textTertiary` hairline, the others a light `stepLine`;
//   • unavailable (`isEnabled` false): title and ring at tertiary, not
//     clickable — the trailing slot stays live (a quiet "Learn more").
//
// The host owns selection and keys (↑ ↓, 1 / 2); a click selects.

struct DSRadioCard<Trailing: View>: View {
    let title: String
    let hint: String
    let isSelected: Bool
    var isEnabled = true
    var shortcut: String? = nil
    let action: () -> Void
    @ViewBuilder var trailing: Trailing
    @Environment(\.dsPalette) private var palette

    var body: some View {
        let shape = DSShape.squircle(DSRadius.row)
        HStack(spacing: DSSpace.m) {
            Button(action: action) {
                HStack(spacing: DSSpace.l) {
                    Circle()
                        .strokeBorder(isSelected ? palette.textPrimary : palette.textTertiary,
                                      lineWidth: isSelected ? 5 : 1.5) // ds-allow: radio ring weights
                        .frame(width: DSSpace.xxl, height: DSSpace.xxl)
                    VStack(alignment: .leading, spacing: DSSpace.xxs) {
                        Text(title)
                            .font(DSType.label)
                            .foregroundStyle(isEnabled ? palette.textPrimary : palette.textTertiary)
                        Text(hint)
                            .font(DSType.caption)
                            .foregroundStyle(palette.textTertiary)
                            .lineLimit(1)
                    }
                    Spacer(minLength: 0)
                }
                .contentShape(Rectangle())
            }
            // No press scale: a card this wide would lurch; the ring answers.
            .buttonStyle(.plain)
            .disabled(!isEnabled)
            trailing
        }
        .padding(.horizontal, DSSpace.xl)
        .padding(.vertical, DSSpace.l)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(shape.fill(isSelected ? palette.rowFocus : .clear))
        // Unchosen: a light line (the ring's family), never the dark divider
        // — it read as a hole on the scenes' gradient (Marcello, 2026-11-29).
        .overlay(shape.strokeBorder(isSelected ? palette.textTertiary : palette.stepLine,
                                    lineWidth: DSSize.hairline))
        .ottoTooltip(title, shortcut: isEnabled ? shortcut : nil)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .animation(Motion.appear, value: isSelected)
    }
}

extension DSRadioCard where Trailing == EmptyView {
    init(title: String, hint: String, isSelected: Bool, isEnabled: Bool = true, shortcut: String? = nil,
         action: @escaping () -> Void) {
        self.init(title: title, hint: hint, isSelected: isSelected, isEnabled: isEnabled, shortcut: shortcut,
                  action: action) { EmptyView() }
    }
}
