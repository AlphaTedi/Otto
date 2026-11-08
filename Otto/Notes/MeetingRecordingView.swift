import SwiftUI

// MARK: - A meeting note's recording, summary and transcript (AI powers)
//
// Under the meeting's controls: while recording, the timer and the last
// lines heard; afterwards the AI's summary, the action items as proposals
// (⏎ adds them as this meeting's tasks), and the transcript, folded.

/// "Record" / "Stop", beside Previous and Link. R does the same from the
/// controls (⌃⇥ to reach them).
struct MeetingRecordButton: View {
    let note: QuickNote
    @ObservedObject private var recorder = MeetingRecorder.shared

    var body: some View {
        if MeetingRecorder.isAvailable {
            let recording = recorder.noteID == note.id
            Button {
                MeetingRecorder.record(note)
            } label: {
                HStack(spacing: 4) {
                    Circle().fill(Color.red).frame(width: 6, height: 6)
                        .opacity(recording ? 1 : 0.7)
                    Text(L10n.t(recording ? "meeting.stopRecording" : "meeting.record"))
                }
            }
            .disabled(recorder.isRecording && !recording)
            .help(L10n.t(recording ? "meeting.stopRecording" : "meeting.record") + "  R")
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
    @AppStorage("notchLayout") private var notchLayout: NotchLayout = .panels
    @State private var showsTranscript = false

    var body: some View {
        let recording = recorder.noteID == note.id
        let hasContent = recording || note.digest != nil || note.transcript != nil
            || (recorder.isSummarizing && recorder.lastNoteID == note.id)
            || AIProposals.shared.meetingNoteID == note.id || (recorder.error != nil && recorder.lastNoteID == note.id)
        if hasContent {
            VStack(alignment: .leading, spacing: 10) {
                if recording { recordingCard }
                if recorder.isSummarizing, recorder.lastNoteID == note.id {
                    HStack(spacing: 8) {
                        ProgressView().controlSize(.small)
                        Text(String(format: L10n.t("meeting.summarizing"), connection.activeEngine?.name ?? ""))
                    }
                    .font(.system(size: 12, weight: .medium)).foregroundStyle(.secondary)
                }
                if let error = recorder.error, recorder.lastNoteID == note.id {
                    Text(error).font(.system(size: 12)).foregroundStyle(.secondary)
                }
                if let digest = note.digest { digestView(digest) }
                AIProposalsCard(meetingNote: note.id)
                if let transcript = note.transcript, !recording { transcriptView(transcript) }
            }
            .padding(.leading, notchLayout == .container ? 22 : SpaceChrome.textColumn)
            .padding(.trailing, 22)
            .padding(.top, 8)
        }
    }

    private var recordingCard: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Circle().fill(Color.red).frame(width: 8, height: 8)
                if let started = recorder.startedAt {
                    Text(started, style: .timer).monospacedDigit()
                }
                Text(L10n.t("meeting.recording"))
                Spacer(minLength: 8)
                if !recorder.hearsOthers {
                    Text(L10n.t("meeting.micOnly")).foregroundStyle(.tertiary).lineLimit(1)
                }
            }
            .font(.system(size: 12, weight: .medium))
            .foregroundStyle(.secondary)
            if !recorder.liveText.isEmpty {
                Text(recorder.liveText)
                    .font(.system(size: 12.5))
                    .foregroundStyle(.secondary)
                    .lineLimit(3)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .padding(10)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color.red.opacity(0.08)))
    }

    private func digestView(_ digest: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Label { Text(L10n.t("meeting.summary")) } icon: { OttoIcon("sparkles", pointSize: 11) }
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(.secondary)
            Text((try? AttributedString(markdown: digest, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)))
                 ?? AttributedString(digest))
                .font(.system(size: 13.5))
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func transcriptView(_ transcript: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Button {
                withAnimation(NotchAnimation.contentHug) { showsTranscript.toggle() }
            } label: {
                HStack(spacing: 4) {
                    OttoIcon(showsTranscript ? "chevron.down" : "chevron.right", pointSize: 10)
                    Text(L10n.t("meeting.transcript"))
                }
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
            if showsTranscript {
                ScrollView {
                    Text(transcript)
                        .font(.system(size: 12.5))
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(maxHeight: 180)
            }
        }
    }
}

/// The offer when a call starts: where the meeting card stands, in both
/// layouts. ⏎ starts the notetaker, Esc says no.
struct NotetakerOfferCard: View {
    let call: CallDetector.Call
    @ObservedObject private var recorder = MeetingRecorder.shared

    var body: some View {
        HStack(spacing: 12) {
            OttoIcon("video.fill", pointSize: 14)
                .foregroundStyle(Color(hex: "#F5C451"))
            VStack(alignment: .leading, spacing: 2) {
                Text(L10n.t("meeting.offerTitle"))
                    .font(.system(size: 14, weight: .semibold))
                HStack(spacing: 5) {
                    Circle().fill(Color.green).frame(width: 6, height: 6)
                    Text(String(format: L10n.t("meeting.offerDetected"), call.appName))
                }
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
            }
            Spacer(minLength: 12)
            Button(L10n.t("meeting.notNow")) { recorder.declineOffer() }
                .buttonStyle(.plain)
                .font(.system(size: 12.5, weight: .medium))
                .foregroundStyle(.secondary)
                .help("esc")
            Button { recorder.acceptOffer() } label: {
                HStack(spacing: 6) {
                    Circle().fill(Color.red).frame(width: 7, height: 7)
                    Text(L10n.t("meeting.startNotetaker"))
                    Text("\u{23CE}").foregroundStyle(.secondary)
                }
                .font(.system(size: 12.5, weight: .semibold))
                .foregroundStyle(Color.black)
                .padding(.horizontal, 12)
                .frame(height: 30)
                .background(Capsule().fill(Color.white))
            }
            .buttonStyle(.plain)
        }
        .foregroundStyle(.white)
        .environment(\.colorScheme, .dark)
    }
}
