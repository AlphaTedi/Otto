import SwiftUI

// MARK: - Copy, then ✓
//
// After DesignBookmark's copy button (Marcello, 2026-11-21): on copy the
// copy glyph shrinks, turns away and fades while a green check pops in on
// `Motion.pop`; when `copied` goes back to false they trade again. A ghost
// square button of the given size; the host decides when `copied` flips.

struct DSCopyButton: View {
    let copied: Bool
    var size: DSButtonStyle.Size = .sm
    let action: () -> Void

    var body: some View {
        Button(action: action) { DSCopyGlyph(copied: copied) }
            .buttonStyle(DSButtonStyle(variant: .ghost, size: size, square: true))
            .accessibilityLabel(L10n.t(copied ? "dictation.copied" : "dictation.copy"))
    }
}

/// The glyph alone, for rows whose click is caught elsewhere.
struct DSCopyGlyph: View {
    let copied: Bool

    var body: some View {
        ZStack {
            DockIcon(.duplicate, size: 15)
                .scaleEffect(copied ? 0.5 : 1)
                .rotationEffect(.degrees(copied ? -40 : 0))
                .opacity(copied ? 0 : 1)
            DockIcon(.check, size: 15)
                .foregroundStyle(DSColor.live)
                .scaleEffect(copied ? 1 : 0.4)
                .opacity(copied ? 1 : 0)
        }
        .animation(Motion.pop, value: copied)
    }
}
