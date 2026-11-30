import AVFoundation
import SwiftUI

// MARK: - Meeting transcript (AI powers, phase 4)
//
// "Record" in a meeting note: Otto transcribes the user's microphone ("Me")
// and, on macOS 14.2+, what the call is playing ("Others") — both on this
// Mac, nothing written to disk but the text. Stop turns the two streams into
// one timed transcript on the note; with the user's AI connected it then
// writes a summary at the top of the note and proposes the action items as
// to-dos linked to it.

@MainActor
final class MeetingRecorder: ObservableObject {
    static let shared = MeetingRecorder()

    @Published private(set) var noteID: UUID?
    /// The note of the last recording: its summary and errors show there.
    @Published private(set) var lastNoteID: UUID?
    @Published private(set) var startedAt: Date?
    @Published private(set) var liveText = ""
    @Published private(set) var error: String?
    /// The summary is being written.
    @Published private(set) var isSummarizing = false
    /// From Stop until the transcript and the summary are written: the
    /// closed notch's "Transcribing" band (NotchActivityView).
    @Published private(set) var isWrappingUp = false
    /// False when only the microphone could be captured.
    @Published private(set) var hearsOthers = false

    var isRecording: Bool { noteID != nil }

    /// A call noticed without being asked (CallDetector): the notch offers
    /// to take notes. ⏎ starts, Esc says no.
    @Published private(set) var offer: CallDetector.Call?

    func offer(_ call: CallDetector.Call) {
        guard !isRecording, offer == nil else { return }
        withAnimation(Motion.contentHug) { offer = call }
        AppState.shared.objectWillChange.send()     // the notch's height follows the offer
        NotchController.shared.presentMeetingAlert()
    }

    func withdrawOffer() {
        guard offer != nil else { return }
        withAnimation(Motion.contentHug) { offer = nil }
        AppState.shared.objectWillChange.send()
    }

    func declineOffer() {
        withdrawOffer()
        NotchController.shared.dismissMeetingAlert()
    }

    /// "Start notetaker": the calendar's meeting when one is on now, else a
    /// meeting note of its own for this call; then record into it.
    func acceptOffer() {
        guard let call = offer else { return }
        withAnimation(Motion.contentHug) { offer = nil }
        AppState.shared.objectWillChange.send()
        recordCall(app: call.appName)
        if let note = lastNoteID { NotesStore.shared.setCallApp(note, bundleID: call.bundleID) }
    }

    /// Records the call happening now into a meeting note, with or without
    /// a calendar event.
    func recordCall(app: String?) {
        let calendar = CalendarStore.shared
        let now = Date()
        let scheduled = calendar.activeAlert
            ?? calendar.meetings.first { !$0.isAllDay && $0.start.addingTimeInterval(-10 * 60) <= now && now <= $0.end }
        let meeting = scheduled ?? Self.adHocMeeting(app: app, now: now)
        if calendar.activeAlert != nil { calendar.openNotes(for: meeting) } else {
            NotesStore.shared.openMeetingContext(meeting)
            NotchController.shared.focusPanel()
        }
        NotchController.shared.cancelCollapse()
        guard let note = NotesStore.shared.ensureMeetingNote() else { return }
        start(note: note.id)
    }

    /// A call with no calendar event behind it, named after the app and time.
    private static func adHocMeeting(app: String?, now: Date) -> DetectedMeeting {
        let time = DateFormatter.localizedString(from: now, dateStyle: .none, timeStyle: .short)
        let title = [L10n.t("meeting.call"), app].compactMap { $0 }.joined(separator: " \u{00B7} ") + " \u{00B7} " + time
        return DetectedMeeting(id: "call-\(UUID().uuidString)", title: title, start: now,
                               end: now.addingTimeInterval(3600), attendees: [], organizer: nil,
                               attendeeEmails: [], location: nil, videoURL: nil, platform: app,
                               isAllDay: false, calendarLabel: app ?? "")
    }

    func handleOfferKey(keyCode: UInt16) -> Bool {
        switch keyCode {
        case 36, 76: acceptOffer()
        case 53: declineOffer()
        default: return false
        }
        return true
    }

    // A fresh engine for every recording. A reused one keeps the input
    // format it first saw; when the microphone changes in between (AirPods
    // drop to their call format as a meeting starts), installTap with that
    // stale format raises an Objective-C exception Swift cannot catch, and
    // the app went down (1.77.2, the second meeting recording).
    private var engine = AVAudioEngine()
    private var mine: TranscriptStream?
    private var theirs: TranscriptStream?
    private var tap: AnyObject?

    static var isAvailable: Bool { AIExperiment.isOn }

    func toggle(note id: UUID) {
        if noteID == id { stop() } else { start(note: id) }
    }

    func start(note id: UUID) {
        guard !isRecording else { return }
        error = nil
        lastNoteID = id
        Task {
            guard await VoiceTranscriber.requestMicrophoneAccess(),
                  await VoiceTranscriber.requestAuthorization() == .authorized else {
                error = L10n.t("voice.err.permission"); return
            }
            let origin = Date()
            let locale = VoiceTranscriber.preferredLocale()
            guard let mine = TranscriptStream(locale: locale, origin: origin) else {
                error = L10n.t("voice.err.onDevice"); return
            }
            mine.onChange = Self.changeHandler()
            mine.start()
            self.mine = mine

            engine = AVAudioEngine()
            let input = engine.inputNode
            let format = input.outputFormat(forBus: 0)
            guard format.sampleRate > 0, format.channelCount > 0 else {
                mine.stop(); error = L10n.t("voice.err.noInput"); return
            }
            input.removeTap(onBus: 0)
            input.installTap(onBus: 0, bufferSize: 2048, format: format, block: Self.tapBlock(mine))
            do { try engine.start() } catch {
                input.removeTap(onBus: 0); mine.stop()
                self.error = error.localizedDescription; return
            }

            hearsOthers = false
            if #available(macOS 14.2, *), let theirs = TranscriptStream(locale: locale, origin: origin) {
                theirs.onChange = Self.changeHandler()
                // Off the main thread: the first time, creating the tap is
                // where macOS asks for "System Audio Recording", and the
                // call blocks until it is answered — on the main thread the
                // notch froze under the dialog (2026-11-08).
                let systemTap = await Self.openTap(feeding: theirs)
                if let systemTap {
                    theirs.start()
                    self.theirs = theirs
                    self.tap = systemTap
                    hearsOthers = true
                }
            }
            withAnimation(Motion.contentHug) {
                startedAt = origin
                noteID = id
            }
            NotchPresence.shared.recompute()
        }
    }

    func stop() {
        guard let id = noteID else { return }
        engine.stop()
        engine.inputNode.removeTap(onBus: 0)
        if #available(macOS 14.2, *) { (tap as? SystemAudioTap)?.stop() }
        tap = nil
        mine?.stop()
        theirs?.stop()
        let started = startedAt ?? Date()
        withAnimation(Motion.contentHug) {
            noteID = nil
            startedAt = nil
            isWrappingUp = true
        }
        NotchPresence.shared.recompute()
        // The last words of each stream arrive a beat after the audio ends.
        Task {
            defer {
                isWrappingUp = false
                NotchPresence.shared.recompute()
            }
            try? await Task.sleep(nanoseconds: 1_500_000_000)
            let transcript = Self.merge(mine: mine?.snapshot ?? [], theirs: theirs?.snapshot ?? [],
                                        hearsOthers: theirs != nil)
            mine = nil
            theirs = nil
            liveText = ""
            guard !transcript.isEmpty else { return }
            NotesStore.shared.appendTranscript(transcript, to: id, startedAt: started)
            await summarize(note: id, transcript: transcript)
        }
    }

    private func summarize(note id: UUID, transcript: String) async {
        guard let engine = AIConnection.shared.activeEngine,
              let note = NotesStore.shared.notes.first(where: { $0.id == id }) else { return }
        isSummarizing = true
        defer { isSummarizing = false }
        do {
            let digest = try await AITasks.summarizeMeeting(transcript: transcript, notes: note.content,
                                                            title: note.meetingContext?.title ?? note.title,
                                                            engine: engine)
            NotesStore.shared.prependDigest(digest, to: id)
            AIProposals.shared.adopt(digest.actions, meetingNote: id)
        } catch {
            if case AIRunner.Failure.notSignedIn = error { AIConnection.shared.markSignedOut(engine) }
            self.error = String(format: L10n.t("ai.failed"), engine.name)
        }
    }

    /// The last few lines, live, for the recording card.
    private func refreshLive() {
        let merged = Self.merge(mine: mine?.snapshot ?? [], theirs: theirs?.snapshot ?? [], hearsOthers: theirs != nil)
        liveText = merged.split(separator: "\n").suffix(3).joined(separator: "\n")
    }

    /// "[03:12] Me: …" lines, both voices in time order.
    nonisolated static func merge(mine: [TranscriptStream.Segment], theirs: [TranscriptStream.Segment],
                                  hearsOthers: Bool) -> String {
        let me = hearsOthers ? L10n.t("meeting.me") : nil
        let others = L10n.t("meeting.others")
        let lines = mine.map { ($0.start, me, $0.text) } + theirs.map { ($0.start, Optional(others), $0.text) }
        return lines.sorted { $0.0 < $1.0 }.map { start, who, text in
            let stamp = String(format: "[%02d:%02d]", Int(start) / 60, Int(start) % 60)
            return [stamp, who.map { $0 + ":" }, text].compactMap { $0 }.joined(separator: " ")
        }.joined(separator: "\n")
    }

    // Built outside the main actor: Core Audio calls them on its own queues
    // (the dictation crash of 2026-11-08).
    nonisolated private static func tapBlock(_ stream: TranscriptStream) -> AVAudioNodeTapBlock {
        let block: @Sendable (AVAudioPCMBuffer, AVAudioTime) -> Void = { buffer, _ in stream.append(buffer) }
        return block
    }

    @available(macOS 14.2, *)
    nonisolated private static func openTap(feeding stream: TranscriptStream) async -> SystemAudioTap? {
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                let tap = SystemAudioTap()
                do {
                    try tap.start(onBuffer: bufferSink(stream))
                    continuation.resume(returning: tap)
                } catch {
                    tap.stop()
                    continuation.resume(returning: nil)
                }
            }
        }
    }

    nonisolated private static func bufferSink(_ stream: TranscriptStream) -> @Sendable (AVAudioPCMBuffer) -> Void {
        { buffer in stream.append(buffer) }
    }

    nonisolated private static func changeHandler() -> @Sendable () -> Void {
        { Task { @MainActor in MeetingRecorder.shared.refreshLive() } }
    }

    #if DEBUG || OTTO_LAB
    /// The dial kit's staged states (Otto/DialKit): the UI of a recording
    /// without a microphone, a call or a model.
    func stage(recording note: UUID?, live: String = "", hearsOthers: Bool = true,
               summarizing: Bool = false, wrappingUp: Bool = false, error: String? = nil) {
        withAnimation(Motion.contentHug) {
            isWrappingUp = wrappingUp
            noteID = note
            startedAt = note == nil ? nil : Date().addingTimeInterval(-754)
            liveText = live
            self.hearsOthers = hearsOthers
            isSummarizing = summarizing
            self.error = error
            if let note { lastNoteID = note }
        }
        NotchPresence.shared.recompute()
    }

    func stageLastNote(_ note: UUID?) { lastNoteID = note }
    #endif
}
