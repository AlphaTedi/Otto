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
    @ObservedObject private var dock = DockState.shared
    @Environment(\.dsPalette) private var palette
    @State private var hovered: UUID?

    var body: some View {
        VStack(alignment: .leading, spacing: DSSpace.xl) {
            DSSegmented(options: [L10n.t("voice.meetings"), L10n.t("voice.dictations")],
                        selection: space.tab.rawValue) { space.select(tab: VoiceSpace.Tab(rawValue: $0) ?? .dictations) }
                .padding(.horizontal, NotchContainerMetrics.highlightInFrame)
                // On the line where the other spaces have their first row.
                .frame(height: NotchContainerMetrics.rowMinHeight)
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
            MeetingSourceIcon(context: note.meetingContext)
                .frame(width: NotchContainerMetrics.box, height: NotchContainerMetrics.box)
                .padding(.top, DSSpace.xxs)
            VStack(alignment: .leading, spacing: DSSpace.xxs) {
                Text(note.title.isEmpty ? L10n.t("meeting.notes") : note.title)
                    .font(DSType.rowTitle(.container))
                    .foregroundStyle(palette.textPrimary)
                    .lineLimit(1)
                Text(summary.map(String.init)?.replacingOccurrences(of: "- ", with: "")
                     ?? (note.transcript == nil ? L10n.t("voice.noRecording") : L10n.t("meeting.transcript")))
                    .font(DSType.body)
                    .foregroundStyle(palette.textSecondary)
                    .lineLimit(1)
            }
            Spacer(minLength: DSSpace.m)
            HStack(spacing: DSSpace.s) {
                if note.digest != nil {
                    OttoIcon("sparkles", pointSize: 12).foregroundStyle(palette.textTertiary)
                }
                Text(Self.stamp(start))
                    .font(DSType.stamp)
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
                // One list, newest first: the stamp says when (Marcello,
                // 2026-11-21 — no day groups).
                VStack(alignment: .leading, spacing: DSSpace.xs) {
                    ForEach(Array(transcripts.items.enumerated()), id: \.element.id) { index, item in
                        dictationRow(item, index: index)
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

    /// Glyph, text and app; on the right the time, which gives way to Copy
    /// on hover or focus. A click anywhere copies, and Copy turns into a
    /// green ✓ (DSCopyGlyph). Delete is a swipe left, as on notes, or ⌫
    /// (Marcello, 2026-11-21).
    private func dictationRow(_ item: Transcript, index: Int) -> some View {
        let focused = space.selection == index
        let hover = hovered == item.id
        let copied = space.copiedID == item.id
        let showsCopy = hover || focused || copied
        let swipe = dock.swipedNoteID == item.id ? dock.swipeOffset : 0
        let content = HStack(alignment: .top, spacing: NotchContainerMetrics.rowGap) {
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
                Text(Self.stamp(item.createdAt))
                    .font(DSType.stamp)
                    .monospacedDigit()
                    .foregroundStyle(palette.textTertiary)
                    .padding(.top, DSSpace.xxs)
                    .opacity(showsCopy ? 0 : 1)
                DSCopyGlyph(copied: copied)
                    .foregroundStyle(palette.textSecondary)
                    .frame(width: DSSize.controlSM, height: DSSize.controlSM)
                    .padding(.top, -DSSpace.xs)
                    .opacity(showsCopy ? 1 : 0)
            }
            .frame(minWidth: DSSize.controlSM, alignment: .trailing)
        }
        .padding(.horizontal, NotchContainerMetrics.rowPadding)
        .padding(.vertical, DSSpace.m)
        .dsRowBackground(hover: hover, focused: focused)
        .animation(Motion.hoverFade, value: showsCopy)

        return ZStack(alignment: .trailing) {
            if swipe < 0 {
                NoteSwipeDelete(offset: swipe) { dock.swipeDelete(item.id) }
            }
            content
                .overlay(RowClickCatcher(
                    onClick: {
                        if dock.swipedNoteID != nil { dock.closeSwipe(); return }
                        space.copy(item)
                    },
                    onHover: { hovered = $0 ? item.id : (hovered == item.id ? nil : hovered) },
                    onSwipe: { delta, ended in dock.swipeNote(item.id, by: delta, ended: ended) }
                ))
                .offset(x: swipe)
        }
        .ottoTooltip(L10n.t("dictation.copy"), shortcut: "\u{23CE}")
        .contextMenu {
            Button(L10n.t("dictation.copy")) { space.copy(item) }
            Button(L10n.t("voice.delete")) { transcripts.delete(item.id) }
        }
    }

    // MARK: Pieces

    /// The time within the last 24 hours, otherwise the day: "23:08",
    /// "24 Nov".
    static func stamp(_ date: Date) -> String {
        if Date().timeIntervalSince(date) < 24 * 60 * 60 {
            return date.formatted(date: .omitted, time: .shortened)
        }
        return dayFormatter.string(from: date)
    }

    private static let dayFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "d MMM"
        return formatter
    }()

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

/// Where a meeting happened (Marcello, 2026-11-21): the brand mark for
/// Meet / Zoom / Teams, the calling app's own icon for a call the notetaker
/// heard (Arc, WhatsApp, FaceTime…), the note glyph when nothing is known.
struct MeetingSourceIcon: View {
    let context: MeetingNoteContext?
    @Environment(\.dsPalette) private var palette

    private static let brands = ["meet", "zoom", "teams"]

    var body: some View {
        if let platform = context?.platform,
           Self.brands.contains(where: { platform.lowercased().contains($0) }) {
            MeetingPlatformIcon(platform: platform)
        } else if let icon = Self.appIcon(context) {
            Image(nsImage: icon).resizable().interpolation(.high)
        } else {
            DockIcon(.note, size: NotchContainerMetrics.box)
                .foregroundStyle(palette.textTertiary)
        }
    }

    private static var cache: [String: NSImage?] = [:]

    /// By bundle id; failing that by the app's name — a call note made
    /// before the id was stored keeps the app's name as its label.
    static func appIcon(_ context: MeetingNoteContext?) -> NSImage? {
        guard let context else { return nil }
        let key = context.callAppBundleID ?? context.platform ?? context.calendarLabel
        guard !key.isEmpty else { return nil }
        if let hit = cache[key] { return hit }
        var url: URL?
        if let id = context.callAppBundleID {
            url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: id)
        }
        if url == nil {
            let name = context.platform ?? context.calendarLabel
            url = ["/Applications", "/System/Applications", "/Applications/Utilities",
                   NSHomeDirectory() + "/Applications"]
                .map { URL(fileURLWithPath: $0).appendingPathComponent(name + ".app") }
                .first { FileManager.default.fileExists(atPath: $0.path) }
        }
        let icon = url.map { NSWorkspace.shared.icon(forFile: $0.path) }
        cache[key] = icon
        return icon
    }
}
