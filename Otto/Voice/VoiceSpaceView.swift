import SwiftUI

/// The Voice page (VoiceSpace): Meetings | Dictations.
///
/// On the dock's grid: the segmented control at the top-left, on the rows'
/// column; rows with `.dsRowBackground` like the notes stream; the time in a
/// fixed column on the left, as in Wispr Flow's history, Otto's type on the
/// right of it. The bar floats over the list's foot (footZone).
struct VoiceSpaceView: View {
    @ObservedObject private var space = VoiceSpace.shared
    @ObservedObject private var transcripts = TranscriptStore.shared
    @ObservedObject private var notes = NotesStore.shared
    @Environment(\.dsPalette) private var palette
    @State private var hovered: UUID?

    var body: some View {
        VStack(alignment: .leading, spacing: DSSpace.l) {
            DSSegmented(options: [L10n.t("voice.meetings"), L10n.t("voice.dictations")],
                        selection: space.tab.rawValue) { space.select(tab: VoiceSpace.Tab(rawValue: $0) ?? .dictations) }
                .padding(.horizontal, NotchContainerMetrics.highlightInFrame)
                .padding(.top, DSSpace.xl)
            ZStack(alignment: .top) {
                switch space.tab {
                case .meetings: meetings.transition(.sectionSwap)
                case .dictations: dictations.transition(.sectionSwap)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        }
        .overlay(alignment: .bottom) { undo }
    }

    // MARK: Meetings

    @ViewBuilder
    private var meetings: some View {
        let list = space.meetingNotes
        if list.isEmpty {
            empty(L10n.t("voice.meetingsEmpty"))
        } else {
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(Array(list.enumerated()), id: \.element.id) { index, note in
                        meetingRow(note, index: index)
                    }
                }
                .padding(.horizontal, NotchContainerMetrics.highlightInFrame)
                .padding(.bottom, NotchContainerMetrics.footZone)
            }
            .scrollIndicators(.never)
        }
    }

    private func meetingRow(_ note: QuickNote, index: Int) -> some View {
        let start = note.meetingContext?.start ?? note.createdAt
        let focused = space.selection == index
        let summary = (note.digest ?? "").split(separator: "\n").first { !$0.hasPrefix("#") && !$0.isEmpty }
        // Same shape as a dictation row: glyph, title and summary, the
        // date on the right.
        return HStack(alignment: .top, spacing: NotchContainerMetrics.rowGap) {
            DockIcon(.note, size: NotchContainerMetrics.box)
                .foregroundStyle(palette.textTertiary)
                .padding(.top, DSSpace.xxs)
            VStack(alignment: .leading, spacing: DSSpace.xxs) {
                Text(note.title.isEmpty ? L10n.t("meeting.notes") : note.title)
                    .font(DSType.rowTitle(.container))
                    .foregroundStyle(palette.textPrimary)
                    .lineLimit(1)
                Text(summary.map(String.init)?.replacingOccurrences(of: "- ", with: "")
                     ?? (note.transcript == nil ? L10n.t("voice.noRecording") : L10n.t("meeting.transcript")))
                    .font(DSType.meta)
                    .foregroundStyle(palette.textSecondary)
                    .lineLimit(1)
            }
            Spacer(minLength: DSSpace.m)
            HStack(spacing: DSSpace.s) {
                if note.digest != nil {
                    OttoIcon("sparkles", pointSize: 12).foregroundStyle(palette.textTertiary)
                }
                Text(Self.shortDay(start))
                    .font(DSType.meta)
                    .foregroundStyle(palette.textTertiary)
                    .lineLimit(1)
                    .fixedSize()
            }
            .padding(.top, DSSpace.xxs)
        }
        .padding(.horizontal, NotchContainerMetrics.rowPadding)
        .padding(.vertical, DSSpace.m)
        .dsRowBackground(hover: hovered == note.id, focused: focused)
        .contentShape(Rectangle())
        .onHover { hovered = $0 ? note.id : (hovered == note.id ? nil : hovered) }
        .onTapGesture { space.openMeeting(note) }
        .ottoTooltip(L10n.t("meeting.openNotes"), shortcut: "\u{23CE}")
    }

    // MARK: Dictations

    @ViewBuilder
    private var dictations: some View {
        if transcripts.items.isEmpty {
            empty(String(format: L10n.t("voice.dictationsEmpty"),
                          AppState.shared.settings.dictationKey.glyph,
                          AppState.shared.settings.dictationRetentionDays))
        } else {
            ScrollView {
                VStack(alignment: .leading, spacing: DSSpace.xs) {
                    let flat = transcripts.items
                    ForEach(transcripts.byDay, id: \.label) { group in
                        // Sentence case, not the caps of DSSectionLabel.
                        Text(group.label)
                            .font(DSType.meta)
                            .foregroundStyle(palette.textTertiary)
                            .padding(.horizontal, NotchContainerMetrics.rowPadding)
                            .padding(.top, DSSpace.m)
                        ForEach(group.items) { item in
                            dictationRow(item, index: flat.firstIndex(of: item) ?? 0)
                        }
                    }
                    Text(String(format: L10n.t("voice.retention"), AppState.shared.settings.dictationRetentionDays))
                        .font(DSType.caption)
                        .foregroundStyle(palette.textTertiary)
                        .padding(.horizontal, NotchContainerMetrics.rowPadding)
                        .padding(.top, DSSpace.l)
                }
                .padding(.horizontal, NotchContainerMetrics.highlightInFrame)
                .padding(.bottom, NotchContainerMetrics.footZone)
            }
            .scrollIndicators(.never)
        }
    }

    /// The text on the row's left edge; on the right the time, which
    /// gives way to Copy and Delete on hover or focus (Marcello, 2026-11-20).
    private func dictationRow(_ item: Transcript, index: Int) -> some View {
        let focused = space.selection == index
        let hover = hovered == item.id
        let copied = space.copiedID == item.id
        let showsActions = (hover || focused) && !copied
        // The notes stream's row: the glyph in the checkbox column, the text,
        // the time on the right (Marcello, 2026-11-20).
        return HStack(alignment: .top, spacing: NotchContainerMetrics.rowGap) {
            DockIcon(.voice, size: NotchContainerMetrics.box)
                .foregroundStyle(palette.textTertiary)
                .padding(.top, DSSpace.xxs)
            VStack(alignment: .leading, spacing: DSSpace.xxs) {
                Text(item.text)
                    .font(DSType.body)
                    .foregroundStyle(palette.textPrimary)
                    .lineLimit(3)
                    .fixedSize(horizontal: false, vertical: true)
                if let app = item.appName {
                    Text(app).font(DSType.caption).foregroundStyle(palette.textTertiary)
                }
            }
            Spacer(minLength: DSSpace.m)
            ZStack(alignment: .topTrailing) {
                Text(copied ? L10n.t("dictation.copied")
                            : item.createdAt.formatted(date: .omitted, time: .shortened))
                    .font(DSType.meta)
                    .monospacedDigit()
                    .foregroundStyle(copied ? palette.textSecondary : palette.textTertiary)
                    .padding(.top, DSSpace.xxs)
                    .opacity(showsActions ? 0 : 1)
                HStack(spacing: DSSpace.xxs) {
                    Button { space.copy(item) } label: { DockIcon(.duplicate, size: 15) }
                        .buttonStyle(DSButtonStyle(variant: .ghost, size: .sm, square: true))
                        .ottoTooltip(L10n.t("dictation.copy"), shortcut: "\u{23CE}")
                    Button { transcripts.delete(item.id) } label: { DockIcon(.delete, size: 15) }
                        .buttonStyle(DSButtonStyle(variant: .ghost, size: .sm, square: true))
                        .ottoTooltip(L10n.t("voice.delete"), shortcut: "\u{232B}")
                }
                .padding(.top, -DSSpace.xs)
                .opacity(showsActions ? 1 : 0)
                .allowsHitTesting(showsActions)
            }
            .frame(minWidth: DSSize.controlSM * 2 + DSSpace.xxs, alignment: .trailing)
        }
        .padding(.horizontal, NotchContainerMetrics.rowPadding)
        .padding(.vertical, DSSpace.m)
        .dsRowBackground(hover: hover, focused: focused)
        .contentShape(Rectangle())
        .onHover { hovered = $0 ? item.id : (hovered == item.id ? nil : hovered) }
        .onTapGesture { space.copy(item) }
        .animation(Motion.hoverFade, value: showsActions)
        .animation(Motion.appear, value: copied)
        .contextMenu {
            Button(L10n.t("dictation.copy")) { space.copy(item) }
            Button(L10n.t("voice.delete")) { transcripts.delete(item.id) }
        }
    }

    // MARK: Pieces

    /// "Today", "Yesterday", or "16 Nov" — short enough for the time column.
    private static func shortDay(_ date: Date) -> String {
        let calendar = Calendar.current
        if calendar.isDateInToday(date) { return date.formatted(date: .omitted, time: .shortened) }
        if calendar.isDateInYesterday(date) { return L10n.t("voice.yesterday") }
        return date.formatted(.dateTime.day().month(.abbreviated))
    }

    private func empty(_ text: String) -> some View {
        Text(text)
            .font(DSType.body)
            .foregroundStyle(palette.textSecondary)
            .multilineTextAlignment(.center)
            .frame(maxWidth: DSSize.controlXL * 8)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .padding(.bottom, NotchContainerMetrics.footZone)
    }

    @ViewBuilder
    private var undo: some View {
        if transcripts.pendingDelete != nil {
            HStack(spacing: DSSpace.l) {
                Text(L10n.t("voice.deleted"))
                    .font(DSType.meta)
                    .foregroundStyle(palette.textSecondary)
                PrimaryActionButton(title: L10n.t("notes.undo"), shortcutHint: "\u{2318}Z", variant: .ghost, size: .xs) {
                    transcripts.undoDelete()
                }
            }
            .padding(.leading, DSSpace.xl)
            .padding(.trailing, DSSpace.xs)
            .padding(.vertical, DSSpace.xs)
            .background(Capsule().fill(palette.card))
            .padding(.bottom, NotchContainerMetrics.footZone - DSSpace.xl)
            .transition(DSTransition.rise())
        }
    }
}
