import Combine
import SwiftUI

// MARK: - Talk to Otto (AI powers, phase 2)
//
// The mic in the first row, or ⇧⌘V: Otto listens and writes what it hears
// straight into the row, where the person expected to type — one line that
// scrolls to keep the latest words in view (Marcello, 2026-11-09: no box).
// ⏎ (or the mic again) ends it: the mic turns into a spinner while the final
// words land, and, with the user's AI connected, while they are sorted into
// proposals (AIProposals). Without AI they simply stay in the row. Esc puts
// the row back as it was. Speech is always transcribed on this Mac.

@MainActor
final class VoiceDictation: ObservableObject {
    static let shared = VoiceDictation()

    @Published private(set) var isListening = false
    /// Between ⏎ and the recognizer's final words.
    @Published private(set) var isFinishing = false
    @Published private(set) var error: String?
    let transcriber = VoiceTranscriber()
    private var started = Date()
    /// What the row held before listening; the words heard follow it.
    private var prefix = ""
    private var feed: AnyCancellable?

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
        prefix = TodoStore.shared.draftTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        TodoStore.shared.draftWantsFocus = true
        // Word by word into the row.
        feed = transcriber.$transcript.dropFirst().sink { [weak self] heard in
            guard let self, self.isListening else { return }
            TodoStore.shared.draftTitle = self.compose(heard)
        }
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
            let heard = await transcriber.finish().trimmingCharacters(in: .whitespacesAndNewlines)
            feed = nil
            // The final words replace the provisional ones in the row.
            let row = compose(heard)
            TodoStore.shared.draftTitle = row
            withAnimation(Motion.contentHug) {
                isListening = false
                isFinishing = false
            }
            hand(row, heard: heard)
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

    private func compose(_ heard: String) -> String {
        heard.isEmpty ? prefix : (prefix.isEmpty ? heard : prefix + " " + heard)
    }

    /// The words are in the row; with AI on they go on to be sorted.
    private func hand(_ row: String, heard: String) {
        TodoStore.shared.draftWantsFocus = true
        guard !heard.isEmpty else { return }
        AIProposals.shared.start(text: row)     // no AI: they simply stay in the row
    }

    /// Esc: nothing heard is kept.
    func cancel() {
        if isListening {
            transcriber.stop()
            feed = nil
            TodoStore.shared.draftTitle = prefix    // the row as it was
        }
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
    func stage(listening: Bool, transcript: String = "", error: String? = nil, finishing: Bool = false) {
        transcriber.stage(transcript: transcript, level: listening ? 0.55 : 0)
        if listening || finishing { TodoStore.shared.draftTitle = transcript }
        withAnimation(Motion.contentHug) {
            isListening = listening || finishing
            isFinishing = finishing
            self.error = error
        }
    }
    #endif
}

/// The mic at the first row's right: a mic, a red stop square while
/// listening, and a spinner while the final words land and are sorted.
struct VoiceMicButton: View {
    @ObservedObject private var dictation = VoiceDictation.shared
    @ObservedObject private var proposals = AIProposals.shared

    private var isBusy: Bool { dictation.isFinishing || proposals.phase == .working }

    var body: some View {
        Button { dictation.toggle() } label: {
            if isBusy {
                ProgressView().controlSize(.small)
            } else {
                OttoIcon(dictation.isListening ? "stop.fill" : "mic", pointSize: 13)
            }
        }
        .buttonStyle(DSIconButtonStyle(shape: .squircle, size: DSSize.iconSmall,
                                       isActive: dictation.isListening && !isBusy, activeTint: DSColor.recording))
        .disabled(isBusy)
        .animation(Motion.appear, value: isBusy)
        .ottoTooltip(L10n.t("voice.mic"), shortcut: "\u{21E7}\u{2318}V")
        .accessibilityLabel(L10n.t("voice.mic"))
    }
}

/// Under the first row, only when listening could not start: why.
struct VoiceListeningCard: View {
    @ObservedObject private var dictation = VoiceDictation.shared
    @Environment(\.dsPalette) private var palette

    var body: some View {
        if let error = dictation.error, !dictation.isListening {
            HStack(spacing: DSSpace.m) {
                Text(error)
                Spacer(minLength: DSSpace.m)
                KeyBadge(text: "esc", style: .hint)
            }
            .font(DSType.meta)
            .foregroundStyle(palette.textSecondary)
            .padding(.horizontal, DSSpace.xl)
            .padding(.vertical, DSSpace.l)
            .dsRowBackground(hover: false, focused: false, expanded: true)
            .transition(DSTransition.rise())
        }
    }
}

/// The row's placeholder while listening and nothing is heard yet:
/// "Listening… · Italiano" — the language ⇥ switches.
@MainActor
func listeningPlaceholder() -> String? {
    let dictation = VoiceDictation.shared
    guard dictation.isListening else { return nil }
    return L10n.t("voice.listening") + " \u{00B7} " + languageName(dictation.transcriber.locale) + "  \u{21E5}"
}

/// "Italiano", "English" — each language in its own words.
func languageName(_ locale: Locale) -> String {
    let code = locale.language.languageCode?.identifier ?? locale.identifier
    return (locale.localizedString(forLanguageCode: code) ?? code).capitalized(with: locale)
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
