import AppKit
import SwiftUI

// MARK: - A meeting note's recording, summary and transcript (AI powers)
//
// Under the meeting's controls: while recording, the timer and the last
// lines heard; afterwards the AI's summary, the action items as proposals
// (⏎ adds them as this meeting's tasks), and the transcript, folded.

/// "Record" / "Stop", at the top right of a meeting note, beside its title
/// (Marcello, 2026-11-26: one clear button, not a row of links). R does the
/// same whenever the caret is not in the text.
struct MeetingRecordButton: View {
    let note: QuickNote
    @ObservedObject private var recorder = MeetingRecorder.shared

    var body: some View {
        if MeetingRecorder.isAvailable {
            let recording = recorder.noteID == note.id
            // Two buttons that look nothing alike (Marcello, 2026-11-26: the
            // same outline with a dot read the same either way): Record is
            // quiet, a red dot on an outline; Stop is red itself, with a stop
            // square — the one thing to find while it runs.
            Button {
                MeetingRecorder.record(note)
            } label: {
                HStack(spacing: DSSpace.s) {
                    if recording {
                        OttoIcon("stop.fill", pointSize: 9)
                    } else {
                        DSRecordingDot(size: DSSpace.m)
                    }
                    Text(L10n.t(recording ? "meeting.stop" : "meeting.record")).lineLimit(1)
                }
            }
            .buttonStyle(DSButtonStyle(variant: recording ? .destructive : .outline, size: .sm))
            .fixedSize()
            .disabled(recorder.isRecording && !recording)
            .ottoTooltip(L10n.t(recording ? "meeting.stopRecording" : "meeting.record"), shortcut: "R")
        }
    }
}

extension MeetingRecorder {
    /// Starts or stops recording into `note`, saving a still-pending meeting
    /// note first so the transcript has somewhere to land.
    static func record(_ note: QuickNote) {
        let recorder = MeetingRecorder.shared
        if recorder.noteID == note.id { recorder.stop(); return }
        guard let saved = NotesStore.shared.ensureMeetingNote() else { return }
        recorder.start(note: saved.id)
    }
}

/// What the notetaker adds to a meeting note, set as part of the document
/// (Marcello, 2026-11-26): while recording, "● 12:39 Recording" and the
/// words so far in grey, not in a card; afterwards the summary with a real
/// hierarchy — "Summary" a heading, "Decisions" and "To-dos" sub-headings,
/// the to-dos themselves (already added, tick them off here) — then the
/// transcript, folded.
struct MeetingAIBlock: View {
    let note: QuickNote
    @ObservedObject private var recorder = MeetingRecorder.shared
    @ObservedObject private var connection = AIConnection.shared
    @ObservedObject private var todos = TodoStore.shared
    @AppStorage("notchLayout") private var notchLayout: NotchLayout = .panels
    @Environment(\.dsPalette) private var palette
    @State private var showsTranscript = false

    private var isLast: Bool { recorder.lastNoteID == note.id }
    private var tasks: [TodoItem] { todos.items.filter { $0.meetingNoteID == note.id } }
    private var usesDock: Bool { DockExperiment.isOn(layout: notchLayout, flag: false) }

    var body: some View {
        let recording = recorder.noteID == note.id
        let hasContent = recording || note.digest != nil || note.transcript != nil
            || (recorder.isSummarizing && isLast) || (recorder.error != nil && isLast) || !tasks.isEmpty
        if hasContent {
            // A section's gap between blocks, so each reads as its own part
            // of the note (2026-11-26: they sat on one another).
            VStack(alignment: .leading, spacing: DSSpace.section) {
                if recording { recordingLines }
                if recorder.isSummarizing, isLast {
                    HStack(spacing: DSSpace.m) {
                        ProgressView().controlSize(.small)
                        Text(String(format: L10n.t("meeting.summarizing"),
                                    (connection.activeEngine ?? connection.chosen)?.name ?? "AI"))
                    }
                    .font(DSType.meta)
                    .foregroundStyle(palette.textSecondary)
                }
                if let error = recorder.error, isLast {
                    Text(error).font(DSType.meta).foregroundStyle(palette.textSecondary)
                }
                if note.digest != nil { summary } else if !tasks.isEmpty { taskList(heading: DSType.noteHeading) }
                // Transcribed, but no AI to sum it up: say what it would add.
                if note.transcript != nil, note.digest == nil, !recording {
                    AIInvite(id: "meeting", text: L10n.t("ai.invite.meeting"))
                }
                if let transcript = note.transcript, !recording { transcriptView(transcript) }
            }
            .padding(.leading, usesDock ? NotchContainerMetrics.contentInFrame
                                        : (notchLayout == .container ? 22 : SpaceChrome.textColumn)) // ds-allow: MeetingContextControls' column
            .padding(.trailing, usesDock ? NotchContainerMetrics.contentInFrame : 22) // ds-allow: MeetingContextControls' column
            .padding(.top, DSSpace.xxl)
            .padding(.bottom, DSSpace.xxl)
        }
    }

    /// "● 12:39 Recording", and under it what has been heard so far, grey
    /// because it is not final.
    private var recordingLines: some View {
        VStack(alignment: .leading, spacing: DSSpace.m) {
            HStack(spacing: DSSpace.m) {
                DSRecordingDot(breathes: true)
                if let started = recorder.startedAt {
                    Text(started, style: .timer).monospacedDigit().foregroundStyle(palette.textPrimary)
                }
                Text(L10n.t("meeting.recording"))
                Spacer(minLength: DSSpace.m)
                // Short, on the right; the reason in its tooltip.
                if !recorder.hearsOthers {
                    HStack(spacing: DSSpace.xs) {
                        OttoIcon("mic", pointSize: 10)
                        Text(L10n.t("meeting.micOnly.short")).lineLimit(1)
                    }
                    .font(DSType.stamp)
                    .foregroundStyle(palette.textTertiary)
                    .ottoTooltip(L10n.t("meeting.micOnly"))
                }
            }
            .font(DSType.noteSubheading)
            .foregroundStyle(palette.textSecondary)
            if !recorder.liveText.isEmpty {
                Text(recorder.liveText)
                    .font(DSType.noteText)
                    .foregroundStyle(palette.textTertiary)
                    .lineSpacing(DSSpace.xxs)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var summary: some View {
        VStack(alignment: .leading, spacing: DSSpace.l) {
            HStack(spacing: DSSpace.s) {
                OttoIcon("sparkles", pointSize: 13)
                    .foregroundStyle(palette.textSecondary)
                Text(L10n.t("meeting.summary"))
                    .font(DSType.noteHeading)
                    .foregroundStyle(palette.textPrimary)
            }
            if let digest = note.digest {
                ForEach(Array(DigestBlock.parse(digest).enumerated()), id: \.offset) { _, block in
                    blockView(block)
                }
            }
            if !tasks.isEmpty { taskList(heading: DSType.noteSubheading).padding(.top, DSSpace.m) }
        }
        .textSelection(.enabled)
    }

    /// The meeting's to-dos: a sub-heading inside the summary, a heading of
    /// their own when there is no summary.
    private func taskList(heading: Font) -> some View {
        VStack(alignment: .leading, spacing: DSSpace.l) {
            Text(L10n.t("meeting.todos"))
                .font(heading)
                .foregroundStyle(palette.textPrimary)
            ForEach(tasks) { task in taskRow(task) }
        }
    }

    @ViewBuilder private func blockView(_ block: DigestBlock) -> some View {
        switch block {
        case .heading(let text):
            Text(text)
                .font(DSType.noteSubheading)
                .foregroundStyle(palette.textPrimary)
                .padding(.top, DSSpace.m)
        case .bullet(let text):
            HStack(alignment: .firstTextBaseline, spacing: DSSpace.m) {
                Circle().fill(palette.textTertiary).frame(width: DSSpace.xs, height: DSSpace.xs)
                    .alignmentGuide(.firstTextBaseline) { d in d.height + DSSpace.xs }
                inline(text)
            }
        case .paragraph(let text):
            inline(text)
        }
    }

    private func inline(_ text: String) -> some View {
        Text((try? AttributedString(markdown: text, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)))
             ?? AttributedString(text))
            .font(DSType.noteText)
            .foregroundStyle(palette.textPrimary)
            .lineSpacing(DSSpace.xxs)
            .fixedSize(horizontal: false, vertical: true)
    }

    private func taskRow(_ task: TodoItem) -> some View {
        let tint = todos.collection(id: task.collectionID)?.spaceTint.base.color ?? palette.textSecondary
        // The list's own checkbox, at the list's size (2026-11-26).
        return HStack(alignment: .center, spacing: DSSpace.l) {
            Button { todos.toggleComplete(task.id) } label: {
                DSCheckbox(size: .row, isChecked: task.isCompleted, tint: tint)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(L10n.t("todo.sc.toggleComplete"))
            Text(task.title)
                .font(DSType.noteText)
                .foregroundStyle(task.isCompleted ? palette.textTertiary : palette.textPrimary)
                .strikethrough(task.isCompleted)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: DSSpace.m)
            if let due = task.dueDate {
                Text(due, format: .dateTime.weekday(.abbreviated).day().month(.abbreviated))
                    .font(DSType.stamp)
                    .foregroundStyle(palette.textTertiary)
                    .lineLimit(1)
            }
        }
    }

    private func transcriptView(_ transcript: String) -> some View {
        VStack(alignment: .leading, spacing: DSSpace.m) {
            Button {
                withAnimation(Motion.contentHug) { showsTranscript.toggle() }
            } label: {
                HStack(spacing: DSSpace.s) {
                    OttoIcon(showsTranscript ? "chevron.down" : "chevron.right", pointSize: 11)
                        .foregroundStyle(palette.textSecondary)
                    Text(L10n.t("meeting.transcript"))
                        .font(DSType.noteHeading)
                        .foregroundStyle(palette.textPrimary)
                }
            }
            .buttonStyle(.plain)
            if showsTranscript {
                ScrollView {
                    Text(transcript)
                        .font(DSType.step)
                        .foregroundStyle(palette.textSecondary)
                        .lineSpacing(DSSpace.xxs)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(maxHeight: 180) // ds-allow: a folded transcript's cap, the list still scrolls
            }
        }
    }
}

/// The dock's panel has a fixed height: the summary hugs its content up to a
/// budget, then scrolls, so it never runs under the bar or pushes the note's
/// own text out of view (2026-11-26).
struct MeetingAIScroll: View {
    let note: QuickNote
    @State private var natural: CGFloat = 0

    /// Leaves the note's text a few lines under it in the dock's panel.
    private static let budget: CGFloat = 260 // ds-allow: the dock panel's room for the summary

    var body: some View {
        ScrollView(showsIndicators: false) {
            MeetingAIBlock(note: note)
                .background(GeometryReader { proxy in
                    Color.clear.preference(key: MeetingAIHeight.self, value: proxy.size.height)
                })
        }
        .frame(height: min(natural, Self.budget))
        .onPreferenceChange(MeetingAIHeight.self) { natural = $0 }
        .mask(
            VStack(spacing: 0) {
                Color.black
                LinearGradient(colors: [.black, .black.opacity(natural > Self.budget ? 0 : 1)], // ds-allow: a mask, alpha only
                               startPoint: .top, endPoint: .bottom)
                    .frame(height: DSSpace.xxl)
            }
        )
    }
}

private struct MeetingAIHeight: PreferenceKey {
    static let defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = max(value, nextValue()) }
}

/// The digest's markdown, as blocks: a line that is all bold ("**Decisions**")
/// or a "#" heading is a sub-heading, "- " a bullet, the rest paragraphs.
enum DigestBlock: Equatable {
    case heading(String), bullet(String), paragraph(String)

    static func parse(_ text: String) -> [DigestBlock] {
        var blocks: [DigestBlock] = []
        var paragraph: [String] = []
        func flush() {
            if !paragraph.isEmpty { blocks.append(.paragraph(paragraph.joined(separator: " "))) }
            paragraph = []
        }
        for raw in text.components(separatedBy: .newlines) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.isEmpty { flush(); continue }
            if line.hasPrefix("#") {
                flush(); blocks.append(.heading(line.drop { $0 == "#" }.trimmingCharacters(in: .whitespaces)))
            } else if line.hasPrefix("**"), line.hasSuffix("**"), line.count > 4,
                      !line.dropFirst(2).dropLast(2).contains("**") {
                flush(); blocks.append(.heading(String(line.dropFirst(2).dropLast(2))))
            } else if line.hasPrefix("- ") || line.hasPrefix("* ") || line.hasPrefix("• ") {
                flush(); blocks.append(.bullet(String(line.dropFirst(2))))
            } else {
                paragraph.append(line)
            }
        }
        flush()
        return blocks
    }
}

/// The offer when a call starts, in the notch (container) or where the
/// meeting card stands (panels): the meeting card's type, its Join-style
/// action pair. ⏎ starts the notetaker, Esc says no.
struct NotetakerOfferCard: View {
    let call: CallDetector.Call
    @ObservedObject private var recorder = MeetingRecorder.shared
    @Environment(\.dsPalette) private var palette

    /// Short and dry, like Wispr Flow's: where the call is, "Meeting
    /// detected", Skip or Start (Marcello, 2026-11-13).
    var body: some View {
        HStack(spacing: DSSpace.l) {
            CallAppIcon(call: call)
            VStack(alignment: .leading, spacing: DSSpace.xxs) {
                Text(L10n.t("meeting.offerTitle"))
                    .font(DSType.label)
                    .foregroundStyle(palette.textPrimary)
                HStack(spacing: DSSpace.s) {
                    Circle().fill(DSColor.live).frame(width: DSSpace.s, height: DSSpace.s)
                    Text(String(format: L10n.t("meeting.offerDetected"), call.appName))
                        .font(DSType.meta)
                        .foregroundStyle(palette.textSecondary)
                }
            }
            .lineLimit(1)
            Spacer(minLength: DSSpace.m)
            // Just "Skip": Esc still does it, the tooltip says so.
            PrimaryActionButton(title: L10n.t("meeting.notNow"), variant: .ghost, size: .xs) {
                recorder.declineOffer()
            }
            .ottoTooltip(L10n.t("meeting.notNow"), shortcut: "esc")
            PrimaryActionButton(title: L10n.t("meeting.startNotetaker"), shortcutHint: "\u{23CE}",
                                size: .xs) { recorder.acceptOffer() }
                .fixedSize()
        }
    }
}

/// The icon of the app the call is in — Zoom, FaceTime, the browser that
/// holds Meet — or a camera when it cannot be found.
struct CallAppIcon: View {
    let call: CallDetector.Call
    @Environment(\.dsPalette) private var palette

    var body: some View {
        Group {
            if let icon = Self.icon(for: call) {
                Image(nsImage: icon).resizable().interpolation(.high)
            } else {
                OttoIcon("video.fill", pointSize: 14)
                    .foregroundStyle(palette.textPrimary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(DSShape.squircle(DSRadius.button).fill(palette.hairline))
            }
        }
        // 40: it is the card's one picture (2026-11-15).
        .frame(width: DSSize.controlXL, height: DSSize.controlXL)
        .accessibilityLabel(call.appName)
    }

    /// The running app the call's process belongs to: the call may come from
    /// a helper ("…browser.helper", WebKit's GPU process), so the app whose
    /// id starts it, or failing that the one with the call's name.
    static func icon(for call: CallDetector.Call) -> NSImage? {
        let apps = NSWorkspace.shared.runningApplications.filter { $0.activationPolicy == .regular }
        let app = apps.first { app in
            guard let id = app.bundleIdentifier?.lowercased() else { return false }
            return call.bundleID.hasPrefix(id)
        } ?? apps.first { $0.localizedName == call.appName }
        if let icon = app?.icon { return icon }
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: call.bundleID) else { return nil }
        return NSWorkspace.shared.icon(forFile: url.path)
    }
}
