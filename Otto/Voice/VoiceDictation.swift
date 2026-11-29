import SwiftUI

// MARK: - Talk to Otto (AI powers, phase 2)
//
// The mic at the first row's right, or ⇧⌘V. While the person speaks the row
// becomes a recorder (Marcello, 2026-11-09, after the chat composers): ✕ on
// the left discards, the waveform shows the voice is heard, ■ on the right
// stops. Nothing is transcribed live. Stop transcribes the whole recording on
// this Mac (VoiceTranscriber, SpeechFile) — well under a second — and puts the
// text in the row at once, ready for ⏎. With AI on, suggested to-dos follow
// under it in the same box (AIProposals), without holding the row up.

@MainActor
final class VoiceDictation: ObservableObject {
    static let shared = VoiceDictation()

    @Published private(set) var isListening = false
    /// Between Stop and the text landing in the row.
    @Published private(set) var isFinishing = false
    @Published private(set) var error: String?
    let transcriber = VoiceTranscriber()
    /// What the row held before listening; the words heard follow it.
    private var prefix = ""

    /// The mic only shows while the experiment is on.
    static var isAvailable: Bool { AIExperiment.isOn }

    /// The row is a recorder (waveform, ✕, ■) rather than a field.
    var isRecording: Bool { isListening || isFinishing }
    var isActive: Bool { isRecording || error != nil }

    func toggle() {
        if isListening { finish() } else { start() }
    }

    func start() {
        guard !isListening else { return }
        AIProposals.shared.cancel()
        error = nil
        prefix = TodoStore.shared.draftTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        withAnimation(Motion.contentHug) { isListening = true }
        NotchController.shared.focusPanel()
        if AIExperiment.isOn { OnDeviceTodos.prewarm() }
        Task {
            do {
                try await transcriber.start()
            } catch {
                transcriber.stop()
                withAnimation(Motion.contentHug) {
                    isListening = false
                    self.error = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
                }
            }
        }
    }

    /// ■ or ⏎: stop, transcribe, put the words in the row.
    func finish() {
        guard isListening, !isFinishing else { return }
        withAnimation(Motion.appear) { isFinishing = true }
        Task {
            let heard = await transcriber.finish().trimmingCharacters(in: .whitespacesAndNewlines)
            let row = heard.isEmpty ? prefix : (prefix.isEmpty ? heard : prefix + " " + heard)
            TodoStore.shared.draftTitle = row
            TodoStore.shared.draftWantsFocus = true
            withAnimation(Motion.contentHug) {
                isListening = false
                isFinishing = false
                if heard.isEmpty { error = transcriber.failure ?? L10n.t("voice.err.nothingHeard") }
            }
            // With AI on, suggestions follow in the background; the row is
            // already the person's to edit or file with ⏎.
            if !heard.isEmpty { AIProposals.shared.start(text: row) }
        }
    }

    /// ✕ or Esc: nothing heard is kept.
    func cancel() {
        if isListening { transcriber.stop() }
        withAnimation(Motion.contentHug) {
            isListening = false
            isFinishing = false
            error = nil
        }
        TodoStore.shared.draftTitle = prefix
        TodoStore.shared.draftWantsFocus = true
    }

    func handleKey(keyCode: UInt16) -> Bool {
        switch keyCode {
        case 53: cancel()
        case 36, 76: if isListening { finish() } else if !isFinishing { cancel() }
        default: return isRecording        // the words are spoken, not typed
        }
        return true
    }

    #if DEBUG || OTTO_LAB
    /// The dial kit's staged states (Otto/DialKit).
    func stage(listening: Bool, transcript: String = "", error: String? = nil, finishing: Bool = false) {
        transcriber.stage(transcript: transcript, level: listening ? 0.55 : 0)
        if !listening && !finishing && !transcript.isEmpty { TodoStore.shared.draftTitle = transcript }
        withAnimation(Motion.contentHug) {
            isListening = listening || finishing
            isFinishing = finishing
            self.error = error
        }
    }
    #endif
}

/// ✕ at the row's left while recording: discard.
struct VoiceCancelButton: View {
    var body: some View {
        Button { VoiceDictation.shared.cancel() } label: {
            OttoIcon("xmark", pointSize: 15)
        }
        // Round, a size under the mic: drawn with an outline it read larger
        // (Marcello, 2026-11-12). The md frame keeps the row's geometry, so
        // its centre stays on the Notes button's axis.
        // Liquid Glass, like the dock's round buttons (2026-11-13).
        .buttonStyle(DSButtonStyle(variant: .glass, size: .sm, circle: true))
        .frame(width: DSSize.controlMD, height: DSSize.controlMD)
        .ottoTooltip(L10n.t("voice.cancel"), shortcut: "esc")
        .accessibilityLabel(L10n.t("voice.cancel"))
    }
}

/// The row's middle while recording: the waveform, then a moment of
/// "Transcribing…" after Stop.
struct VoiceRecorderStrip: View {
    @ObservedObject private var dictation = VoiceDictation.shared
    @ObservedObject private var transcriber = VoiceDictation.shared.transcriber
    @Environment(\.dsPalette) private var palette

    var body: some View {
        ZStack(alignment: .leading) {
            if dictation.isFinishing {
                // The spinner is on the stop button now (VoiceMicButton).
                Text(L10n.t("voice.transcribing"))
                .font(DSType.body)
                .foregroundStyle(palette.textSecondary)
                .transition(DSTransition.fade)
            } else {
                DSWaveform(levels: transcriber.levels)
                    .transition(DSTransition.fade)
            }
        }
        .frame(height: DSSpace.section)
        .frame(maxWidth: .infinity, alignment: .leading)
        .animation(Motion.appear, value: dictation.isFinishing)
    }
}

/// The mic at the first row's right: a mic, then ■ while recording.
struct VoiceMicButton: View {
    @ObservedObject private var dictation = VoiceDictation.shared

    var body: some View {
        Button { dictation.toggle() } label: {
            if dictation.isFinishing {
                // Stop pressed: the button itself waits for the words, no
                // longer red (Marcello, 2026-11-12).
                ProgressView().controlSize(.small)
            } else {
                OttoIcon(dictation.isRecording ? "stop.fill" : "mic", pointSize: 15)
            }
        }
        // Ghost at rest, like the ↵ beside it: one quiet pair.
        // Recording turns it destructive — the red tint is "stop".
        // Stop is a size under the mic (its red fill read larger); the md
        // frame keeps the centre on the Settings button's axis.
        // Transcribing keeps the stop's container, in a neutral fill: the
        // wheel sits inside a button, not loose in the row (2026-11-13).
        // While recording it is glass — red-cast for stop, clear while the
        // words come back (2026-11-13).
        // Round while recording, like the ✕ across the row (2026-11-15).
        .buttonStyle(DSButtonStyle(variant: dictation.isListening ? .glass : .ghost,
                                   size: dictation.isRecording ? .sm : .md, square: true,
                                   circle: dictation.isListening,
                                   glassTint: dictation.isListening && !dictation.isFinishing ? DSColor.recording : nil))
        .frame(width: DSSize.controlMD, height: DSSize.controlMD)
        // Not `.disabled`: that dimmed the wheel to nearly nothing.
        .allowsHitTesting(!dictation.isFinishing)
        .ottoTooltip(L10n.t(dictation.isRecording ? "voice.stop" : "voice.mic"),
                     shortcut: dictation.isRecording ? "\u{23CE}" : "\u{21E7}\u{2318}V")
        .accessibilityLabel(L10n.t(dictation.isFinishing ? "voice.transcribing"
                                   : (dictation.isRecording ? "voice.stop" : "voice.mic")))
    }
}

/// Under the first row, only when listening could not start: why.
struct VoiceListeningCard: View {
    @ObservedObject private var dictation = VoiceDictation.shared
    @Environment(\.dsPalette) private var palette

    var body: some View {
        if let error = dictation.error, !dictation.isRecording {
            // The ✕ in the top-right corner, as far from the top as from the
            // right, on the mic's axis above it (2026-11-15).
            let inset = NotchContainerMetrics.rowPadding + NotchContainerMetrics.box / 2 - DSSize.controlXS / 2
            HStack(alignment: .top, spacing: DSSpace.m) {
                Text(error)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.vertical, DSSpace.l)
                Spacer(minLength: DSSpace.m)
                AIBannerCloseButton { dictation.cancel() }
                    .padding(.top, inset)
            }
            .font(DSType.meta)
            .foregroundStyle(palette.textSecondary)
            .padding(.leading, DSSpace.xl)
            .padding(.trailing, inset)
            // Liquid Glass, like everything that floats in the notch.
            .background(Color.clear.notchGlass(in: DSShape.squircle(DSRadius.row)))
            // As far from the row above as from the to-do below.
            .padding(.vertical, DSSpace.m)
            .transition(DSTransition.rise())
        }
    }
}

/// The ✕ that closes an AI banner (a failed dictation, a failed sort); Esc
/// does the same.
struct AIBannerCloseButton: View {
    let action: () -> Void

    var body: some View {
        Button(action: action) { OttoIcon("xmark", pointSize: 11) }
            .buttonStyle(DSButtonStyle(variant: .ghost, size: .xs, square: true))
            .ottoTooltip(L10n.t("voice.close"), shortcut: "esc")
            .accessibilityLabel(L10n.t("voice.close"))
    }
}

/// "Italiano", "English" — each language in its own words.
func languageName(_ locale: Locale) -> String {
    let code = locale.language.languageCode?.identifier ?? locale.identifier
    return (locale.localizedString(forLanguageCode: code) ?? code).capitalized(with: locale)
}

/// Everything AI hangs under the first row: a dictation error, then the
/// suggestions — inside the row's box when `boxed`.
struct AIDraftExtras: View {
    var boxed = false
    var rowInset: CGFloat = DSSpace.s

    var body: some View {
        VStack(spacing: DSSpace.s) {
            VoiceListeningCard()
            AIProposalsCard(boxed: boxed, rowInset: rowInset)
        }
    }
}

/// The first row's box (container): while suggestions are up, the row and
/// they stand on one opened-card slab, like a composer with its replies.
struct AIDraftBox: ViewModifier {
    let inset: CGFloat
    @ObservedObject private var proposals = AIProposals.shared
    @Environment(\.dsPalette) private var palette

    private var boxed: Bool { proposals.isActive && proposals.meetingNoteID == nil }

    func body(content: Content) -> some View {
        content
            .background {
                if boxed {
                    // Liquid Glass, the dock's material (2026-11-13).
                    Color.clear
                        .notchGlass(in: DSShape.squircle(DSRadius.row))
                        .padding(.horizontal, inset)
                        .transition(DSTransition.fade)
                }
            }
            .animation(Motion.contentHug, value: boxed)
    }
}
