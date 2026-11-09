import SwiftUI

// MARK: - Talk to Otto (AI powers, phase 2)
//
// The mic in the first row, or ⇧⌘V: Otto listens and shows what it hears
// under the row. ⏎ (or the mic again) ends it: with the user's AI connected
// the words go to it and come back as proposals (AIProposals); without, they
// land in the row as text, to edit and file. Esc throws them away. Speech is
// always transcribed on this Mac.

@MainActor
final class VoiceDictation: ObservableObject {
    static let shared = VoiceDictation()

    @Published private(set) var isListening = false
    /// Between ⏎ and the recognizer's final words.
    @Published private(set) var isFinishing = false
    @Published private(set) var error: String?
    let transcriber = VoiceTranscriber()
    private var started = Date()

    /// The mic only shows while the experiment is on.
    static var isAvailable: Bool { AIExperiment.isOn }

    var isActive: Bool { isListening || isFinishing || error != nil }

    func toggle() {
        if isListening { finish() } else { start() }
    }

    func start() {
        guard !isListening else { return }
        AIProposals.shared.cancel()
        error = nil
        withAnimation(Motion.contentHug) { isListening = true }
        started = Date()
        NotchController.shared.focusPanel()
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

    /// ⏎: stop, wait for the final words, and hand them on.
    func finish() {
        guard isListening, !isFinishing else { return }
        isFinishing = true
        Task {
            let text = await transcriber.finish().trimmingCharacters(in: .whitespacesAndNewlines)
            withAnimation(Motion.contentHug) {
                isListening = false
                isFinishing = false
            }
            hand(text)
        }
    }

    /// ⇥ while listening: the next language, starting over in it.
    func switchLanguage() {
        let choices = VoiceTranscriber.languageChoices()
        guard choices.count > 1 else { return }
        let current = transcriber.locale.identifier.replacingOccurrences(of: "_", with: "-")
        let index = choices.firstIndex { $0.identifier == current } ?? -1
        UserDefaults.standard.set(choices[(index + 1) % choices.count].identifier, forKey: VoiceTranscriber.languageKey)
        transcriber.stop()
        Task {
            do { try await transcriber.start() } catch {
                withAnimation(Motion.contentHug) {
                    isListening = false
                    self.error = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
                }
            }
        }
    }

    private func hand(_ text: String) {
        guard !text.isEmpty else { return }
        let store = TodoStore.shared
        let draft = store.draftTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        let combined = draft.isEmpty ? text : draft + " " + text
        if !AIProposals.shared.start(text: combined) {
            // No AI: dictation, into the row.
            store.draftTitle = combined
            store.draftWantsFocus = true
        }
    }

    /// Esc: nothing heard is kept.
    func cancel() {
        if isListening { transcriber.stop() }
        withAnimation(Motion.contentHug) {
            isListening = false
            isFinishing = false
            error = nil
        }
        TodoStore.shared.draftWantsFocus = true
    }

    func handleKey(keyCode: UInt16) -> Bool {
        switch keyCode {
        case 53: cancel()
        case 36, 76: if isListening { finish() } else if !isFinishing { cancel() }
        case 48: if isListening, !isFinishing { switchLanguage() }
        default: return isListening        // the words are spoken, not typed
        }
        return true
    }

    #if DEBUG || OTTO_LAB
    /// The dial kit's staged states (Otto/DialKit).
    func stage(listening: Bool, transcript: String = "", error: String? = nil) {
        transcriber.stage(transcript: transcript, level: listening ? 0.55 : 0)
        withAnimation(Motion.contentHug) {
            isListening = listening
            isFinishing = false
            self.error = error
        }
    }
    #endif
}

/// The mic in the first row's trailing slot, while the row is empty.
struct VoiceMicButton: View {
    @ObservedObject private var dictation = VoiceDictation.shared

    var body: some View {
        Button { dictation.toggle() } label: {
            OttoIcon(dictation.isListening ? "stop.fill" : "mic", pointSize: 13)
        }
        .buttonStyle(DSIconButtonStyle(shape: .squircle, size: DSSize.iconSmall,
                                       isActive: dictation.isListening, activeTint: DSColor.recording))
        .ottoTooltip(L10n.t("voice.mic"), shortcut: "\u{21E7}\u{2318}V")
        .accessibilityLabel(L10n.t("voice.mic"))
    }
}

/// Under the first row: what Otto is hearing, live — on the opened card's slab.
struct VoiceListeningCard: View {
    @ObservedObject private var dictation = VoiceDictation.shared
    @ObservedObject private var transcriber = VoiceDictation.shared.transcriber
    @Environment(\.dsPalette) private var palette

    var body: some View {
        if dictation.isActive {
            VStack(alignment: .leading, spacing: DSSpace.s) {
                HStack(spacing: DSSpace.m) {
                    if dictation.isListening {
                        LevelBars(level: transcriber.level)
                        Text(L10n.t("voice.listening"))
                        Text(languageName(transcriber.locale))
                            .padding(.horizontal, DSSpace.s)
                            .padding(.vertical, DSSpace.xxs)
                            .background(DSShape.action.fill(palette.controlHover))
                            .ottoTooltip(L10n.t("voice.switchLanguage"), shortcut: "\u{21E5}")
                    } else if let error = dictation.error {
                        Text(error)
                    }
                    Spacer(minLength: DSSpace.m)
                    if dictation.isListening {
                        KeyBadge(text: "\u{21E5}", style: .hint)
                        KeyBadge(text: "\u{23CE}", style: .hint)
                    }
                    KeyBadge(text: "esc", style: .hint)
                }
                .font(DSType.meta)
                .foregroundStyle(palette.textSecondary)
                if dictation.isListening {
                    Text(transcriber.transcript.isEmpty ? L10n.t("voice.speakNow") : transcriber.transcript)
                        .font(DSType.body)
                        .foregroundStyle(transcriber.transcript.isEmpty ? palette.placeholder : palette.textPrimary)
                        .lineLimit(4)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            .padding(.horizontal, DSSpace.xl)
            .padding(.vertical, DSSpace.l)
            .dsRowBackground(hover: false, focused: false, expanded: true)
            .transition(DSTransition.rise())
        }
    }
}

/// "Italiano", "English" — each language in its own words.
func languageName(_ locale: Locale) -> String {
    let code = locale.language.languageCode?.identifier ?? locale.identifier
    return (locale.localizedString(forLanguageCode: code) ?? code).capitalized(with: locale)
}

/// The input level: four bars in the recording red.
private struct LevelBars: View {
    let level: CGFloat
    private static let weights: [CGFloat] = [0.6, 1, 0.8, 0.5]

    var body: some View {
        HStack(spacing: DSSpace.xxs) {
            ForEach(0..<4, id: \.self) { index in
                Capsule().fill(DSColor.recording)
                    .frame(width: 3, height: DSSpace.xs + DSSpace.l * min(1, level * Self.weights[index] * 1.4)) // ds-allow: a meter bar's own width
            }
        }
        .frame(height: DSSpace.xl)
        .animation(Motion.press, value: level)
    }
}

/// Everything AI hangs under the first row: listening, then proposals.
struct AIDraftExtras: View {
    var body: some View {
        VStack(spacing: DSSpace.s) {
            VoiceListeningCard()
            AIProposalsCard()
        }
    }
}
