#if DEBUG || OTTO_LAB
import SwiftUI

// MARK: - The toolbar: Figma's bottom bar, for Otto
//
// Tool buttons in groups — look (Inspect, Measure, Rulers), say (Annotate,
// Copy), stress (long text, extreme data), switch (States, Tweaks) — and,
// above them, one card that says what the current tool is showing: the
// inspected component, the note being written, the notes so far.

struct LabToolbarView: View {
    @ObservedObject private var tools = LabTools.shared
    @Environment(\.dsPalette) private var palette

    var body: some View {
        VStack(alignment: .center, spacing: DSSpace.m) {
            if let card = cardKind { cardView(card) }
            bar
        }
        .padding(DSSpace.m)
        .fixedSize()
    }

    // MARK: Bar

    private var bar: some View {
        HStack(spacing: DSSpace.xs) {
            tool(.inspect, icon: "cursorarrow.rays", label: "Inspect", key: "⌃⌥I")
            tool(.measure, icon: "arrow.left.and.right", label: "Measure distances", key: "⌃⌥M")
            toggle(tools.rulers, icon: "ruler", label: "Rulers", key: "⌃⌥R") { tools.toggleRulers() }
            divider
            tool(.annotate, icon: "text.bubble", label: "Annotate", key: "⌃⌥A")
            Button { tools.copyAnnotations() } label: {
                HStack(spacing: DSSpace.xs) {
                    OttoIcon("doc.on.doc", pointSize: 13)
                    if !tools.annotations.isEmpty {
                        Text("\(tools.annotations.count)").font(DSType.caption).monospacedDigit()
                    }
                }
            }
            .buttonStyle(DSButtonStyle(variant: .ghost, size: .md, square: tools.annotations.isEmpty))
            .ottoTooltip("Copy notes for Claude", shortcut: "⌃⌥C")
            divider
            toggle(tools.stretchedText, icon: "textformat.size", label: "Break UI: stretch every string", key: "⌃⌥B") {
                tools.toggleStretchedText()
            }
            toggle(tools.stressData, icon: "exclamationmark.triangle", label: "Break UI: extreme to-dos", key: "⌃⌥D") {
                tools.toggleStressData()
            }
            divider
            toggle(DialKit.shared.isVisible, icon: "square.stack", label: "States (dial kit)", key: "⌃⌥S") {
                DialKit.shared.toggle()
                tools.objectWillChange.send()
            }
            toggle(tools.showsTweaks, icon: "slider.horizontal.3", label: "Tweaks", key: "⌃⌥T") { tools.toggleTweaks() }
        }
        .padding(DSSpace.s)
        .background(DSShape.squircle(DSRadius.bar).fill(palette.card))
        .overlay(DSShape.squircle(DSRadius.bar).strokeBorder(palette.cardBorder, lineWidth: DSSize.hairline))
    }

    private var divider: some View {
        Rectangle().fill(palette.hairline).frame(width: DSSize.hairline, height: DSSize.controlSM)
            .padding(.horizontal, DSSpace.xs)
    }

    private func tool(_ which: LabTools.Tool, icon: String, label: String, key: String) -> some View {
        toggle(tools.tool == which, icon: icon, label: label, key: key) { tools.toggle(which) }
    }

    private func toggle(_ on: Bool, icon: String, label: String, key: String, action: @escaping () -> Void) -> some View {
        Button(action: action) { OttoIcon(icon, pointSize: 14) }
            .buttonStyle(DSButtonStyle(variant: on ? .primary : .ghost, size: .md, square: true))
            .ottoTooltip(label, shortcut: key)
            .accessibilityLabel(label)
    }

    // MARK: Card

    private enum Card { case notice, editing, inspect, measure, notes, rulers }

    private var cardKind: Card? {
        if tools.notice != nil { return .notice }
        if tools.editing != nil { return .editing }
        switch tools.tool {
        case .inspect: return .inspect
        case .measure: return .measure
        case .annotate: return .notes
        case nil: return tools.rulers ? .rulers : nil
        }
    }

    @ViewBuilder
    private func cardView(_ card: Card) -> some View {
        VStack(alignment: .leading, spacing: DSSpace.s) {
            switch card {
            case .notice:
                Text(tools.notice ?? "").font(DSType.body).foregroundStyle(palette.textPrimary)
            case .editing:
                NoteEditor()
            case .inspect:
                if let entry = tools.pinned ?? tools.hover {
                    entryView(entry, pinned: tools.pinned != nil)
                } else {
                    hint("Hover a component in the notch. Click to pin it.")
                }
            case .measure:
                if let a = tools.pinned {
                    entryView(a, pinned: true)
                    hint("Now hover another component: the red numbers are the distances, in points.")
                } else {
                    hint("Click a component, then hover another to measure between them.")
                }
            case .notes:
                notesList
            case .rulers:
                if let p = tools.pointer {
                    Text("\(Int(p.x)), \(Int(p.y))").font(DSType.body).monospacedDigit().foregroundStyle(palette.textPrimary)
                } else {
                    hint("Move over the notch: rulers and crosshair in points from its top-left.")
                }
            }
        }
        .padding(DSSpace.xl)
        .frame(width: 420, alignment: .leading)
        .background(DSShape.squircle(DSRadius.bar).fill(palette.card))
        .overlay(DSShape.squircle(DSRadius.bar).strokeBorder(palette.cardBorder, lineWidth: DSSize.hairline))
    }

    private func hint(_ text: String) -> some View {
        Text(text).font(DSType.meta).foregroundStyle(palette.textSecondary).fixedSize(horizontal: false, vertical: true)
    }

    private func entryView(_ entry: DSInspectEntry, pinned: Bool) -> some View {
        let f = entry.frame
        return VStack(alignment: .leading, spacing: DSSpace.xs) {
            HStack(spacing: DSSpace.s) {
                Text(entry.name).font(DSType.label).foregroundStyle(palette.textPrimary)
                if pinned { DSSectionLabel(text: "pinned") }
            }
            if !entry.detail.isEmpty {
                Text(entry.detail).font(DSType.meta).foregroundStyle(palette.textSecondary)
            }
            Text("W \(fmt(f.width))  H \(fmt(f.height))   X \(fmt(f.minX))  Y \(fmt(f.minY))")
                .font(DSType.meta).monospacedDigit().foregroundStyle(palette.textTertiary)
        }
    }

    private func fmt(_ value: CGFloat) -> String {
        value.truncatingRemainder(dividingBy: 1) < 0.05 ? String(format: "%.0f", value) : String(format: "%.1f", value)
    }

    private var notesList: some View {
        VStack(alignment: .leading, spacing: DSSpace.s) {
            if tools.annotations.isEmpty {
                hint("Click anywhere in the notch to pin a note there.")
            } else {
                ForEach(tools.annotations) { note in
                    HStack(alignment: .firstTextBaseline, spacing: DSSpace.m) {
                        Text("\(note.number)").font(DSType.label).foregroundStyle(palette.textSecondary)
                        VStack(alignment: .leading, spacing: DSSpace.xxs) {
                            Text(note.note.isEmpty ? "(no note)" : note.note)
                                .font(DSType.body).foregroundStyle(palette.textPrimary)
                                .fixedSize(horizontal: false, vertical: true)
                            Text(note.element?.name ?? "No named component")
                                .font(DSType.caption).foregroundStyle(palette.textTertiary)
                        }
                        Spacer(minLength: DSSpace.m)
                        Button { tools.remove(note.id) } label: { OttoIcon("xmark", pointSize: 11) }
                            .buttonStyle(DSButtonStyle(variant: .ghost, size: .xs, square: true))
                            .ottoTooltip("Delete note")
                    }
                }
                HStack(spacing: DSSpace.m) {
                    Spacer()
                    Button("Clear") { tools.clearAnnotations() }
                        .buttonStyle(DSButtonStyle(variant: .ghost, size: .sm))
                    Button("Copy for Claude") { tools.copyAnnotations() }
                        .buttonStyle(DSButtonStyle(variant: .primary, size: .sm))
                }
            }
        }
    }
}

/// The note being written: ⏎ keeps it, Esc throws it away.
private struct NoteEditor: View {
    @ObservedObject private var tools = LabTools.shared
    @FocusState private var focused: Bool
    @Environment(\.dsPalette) private var palette

    var body: some View {
        if let id = tools.editing, let index = tools.annotations.firstIndex(where: { $0.id == id }) {
            let note = tools.annotations[index]
            VStack(alignment: .leading, spacing: DSSpace.s) {
                Text("Note \(note.number) · \(note.element?.name ?? "this spot")")
                    .font(DSType.label).foregroundStyle(palette.textPrimary)
                TextField("What is off here?", text: $tools.annotations[index].note, axis: .vertical)
                    .textFieldStyle(.plain)
                    .font(DSType.body)
                    .lineLimit(1...4)
                    .focused($focused)
                    .onSubmit { tools.finishEditing(keep: true) }
                    .onExitCommand { tools.finishEditing(keep: false) }
                    .padding(DSSpace.m)
                    .dsFieldWell()
                HStack(spacing: DSSpace.s) {
                    KeyBadge(text: "⏎", style: .hint)
                    Text("keep").font(DSType.caption).foregroundStyle(palette.textTertiary)
                    KeyBadge(text: "esc", style: .hint)
                    Text("discard").font(DSType.caption).foregroundStyle(palette.textTertiary)
                }
            }
            .onAppear { DispatchQueue.main.async { focused = true } }
        }
    }
}
#endif
