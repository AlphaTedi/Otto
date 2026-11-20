import AppKit
import SwiftUI

// MARK: - A meeting note's recording, summary and transcript (AI powers)
//
// Under the meeting's controls: while recording, the timer and the last
// lines heard; afterwards the AI's summary, the action items as proposals
// (⏎ adds them as this meeting's tasks), and the transcript, folded.

/// "Record" / "Stop", beside Previous and Link, in their type. R does the
/// same from the controls (⌃⇥ to reach them).
struct MeetingRecordButton: View {
    let note: QuickNote
    @ObservedObject private var recorder = MeetingRecorder.shared

    var body: some View {
        if MeetingRecorder.isAvailable {
            let recording = recorder.noteID == note.id
            let label = L10n.t(recording ? "meeting.stopRecording" : "meeting.record")
            Button {
                MeetingRecorder.record(note)
            } label: {
                HStack(spacing: DSSpace.xs) {
                    DSRecordingDot(size: DSSpace.s, breathes: recording)
                    Text(label)
                }
            }
            .disabled(recorder.isRecording && !recording)
            .ottoTooltip(label, shortcut: "R")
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

struct MeetingAIBlock: View {
    let note: QuickNote
    @ObservedObject private var recorder = MeetingRecorder.shared
    @ObservedObject private var connection = AIConnection.shared
    @ObservedObject private var proposals = AIProposals.shared
    @AppStorage("notchLayout") private var notchLayout: NotchLayout = .panels
    @Environment(\.dsPalette) private var palette
    @State private var showsTranscript = false

    private var isLast: Bool { recorder.lastNoteID == note.id }

    var body: some View {
        let recording = recorder.noteID == note.id
        let hasContent = recording || note.digest != nil || note.transcript != nil
            || (recorder.isSummarizing && isLast) || proposals.meetingNoteID == note.id
            || (recorder.error != nil && isLast)
        if hasContent {
            VStack(alignment: .leading, spacing: DSSpace.l) {
                if recording { recordingCard }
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
                if let digest = note.digest { digestView(digest) }
                AIProposalsCard(meetingNote: note.id)
                // Transcribed, but no AI to sum it up: say what it would add.
                if note.transcript != nil, note.digest == nil, !recording {
                    AIInvite(id: "meeting", text: L10n.t("ai.invite.meeting"))
                }
                if let transcript = note.transcript, !recording { transcriptView(transcript) }
            }
            // The meeting controls' own column, so the block lines up under them.
            .padding(.leading, notchLayout == .container ? 22 : SpaceChrome.textColumn) // ds-allow: MeetingContextControls' column
            .padding(.trailing, 22) // ds-allow: MeetingContextControls' column
            .padding(.top, DSSpace.m)
        }
    }

    private var recordingCard: some View {
        VStack(alignment: .leading, spacing: DSSpace.s) {
            HStack(spacing: DSSpace.m) {
                DSRecordingDot(breathes: true)
                if let started = recorder.startedAt {
                    Text(started, style: .timer).monospacedDigit().foregroundStyle(palette.textPrimary)
                }
                Text(L10n.t("meeting.recording"))
                Spacer(minLength: DSSpace.m)
                if !recorder.hearsOthers {
                    Text(L10n.t("meeting.micOnly")).foregroundStyle(palette.textTertiary).lineLimit(1)
                }
                KeyBadge(text: "R", style: .hint)
            }
            .font(DSType.meta)
            .foregroundStyle(palette.textSecondary)
            if !recorder.liveText.isEmpty {
                Text(recorder.liveText)
                    .font(DSType.step)
                    .foregroundStyle(palette.textSecondary)
                    .lineLimit(3)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .padding(DSSpace.l)
        .dsRowBackground(hover: false, focused: false, expanded: true)
    }

    private func digestView(_ digest: String) -> some View {
        VStack(alignment: .leading, spacing: DSSpace.xs) {
            HStack(spacing: DSSpace.xs) {
                OttoIcon("sparkles", pointSize: 11)
                DSSectionLabel(text: L10n.t("meeting.summary"), style: .quiet)
            }
            .foregroundStyle(palette.textSecondary)
            Text((try? AttributedString(markdown: digest, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)))
                 ?? AttributedString(digest))
                .font(DSType.body)
                .foregroundStyle(palette.textPrimary)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func transcriptView(_ transcript: String) -> some View {
        VStack(alignment: .leading, spacing: DSSpace.s) {
            Button {
                withAnimation(Motion.contentHug) { showsTranscript.toggle() }
            } label: {
                HStack(spacing: DSSpace.xs) {
                    OttoIcon(showsTranscript ? "chevron.down" : "chevron.right", pointSize: 10)
                    DSSectionLabel(text: L10n.t("meeting.transcript"), style: .quiet)
                }
                .foregroundStyle(palette.textSecondary)
            }
            .buttonStyle(.plain)
            if showsTranscript {
                ScrollView {
                    Text(transcript)
                        .font(DSType.step)
                        .foregroundStyle(palette.textSecondary)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(maxHeight: 180) // ds-allow: a folded transcript's cap, the list still scrolls
            }
        }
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
