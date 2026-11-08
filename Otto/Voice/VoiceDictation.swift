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
        withAnimation(NotchAnimation.contentHug) { isListening = true }
        started = Date()
        NotchController.shared.focusPanel()
        Task {
            do {
                try await transcriber.start()
            } catch {
                transcriber.stop()
                withAnimation(NotchAnimation.contentHug) {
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
            withAnimation(NotchAnimation.contentHug) {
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
                withAnimation(NotchAnimation.contentHug) {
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
        withAnimation(NotchAnimation.contentHug) {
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
}

/// The mic in the first row's trailing slot, while the row is empty.
struct VoiceMicButton: View {
    @ObservedObject private var dictation = VoiceDictation.shared
    @State private var hover = false

    var body: some View {
        Button { dictation.toggle() } label: {
            OttoIcon(dictation.isListening ? "stop.fill" : "mic", pointSize: 13)
                .foregroundStyle(dictation.isListening ? Color.red : Color.secondary.opacity(hover ? 1 : 0.8))
                .frame(width: 30, height: 26)
                .background(RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(Color.primary.opacity(hover ? 0.10 : 0.05)))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hover = $0 }
        .help(L10n.t("voice.mic") + "  \u{21E7}\u{2318}V")
        .accessibilityLabel(L10n.t("voice.mic"))
    }
}

/// Under the first row: what Otto is hearing, live.
struct VoiceListeningCard: View {
    @ObservedObject private var dictation = VoiceDictation.shared
    @ObservedObject private var transcriber = VoiceDictation.shared.transcriber

    var body: some View {
        if dictation.isActive {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 8) {
                    if dictation.isListening {
                        LevelBars(level: transcriber.level)
                        Text(L10n.t("voice.listening"))
                        Text(languageName(transcriber.locale))
                            .padding(.horizontal, 6)
                            .padding(.vertical, 1)
                            .background(Capsule().fill(Color.primary.opacity(0.08)))
                            .help(L10n.t("voice.switchLanguage"))
                    } else if let error = dictation.error {
                        Text(error)
                    }
                    Spacer(minLength: 8)
                    Text(dictation.isListening ? L10n.t("voice.keys") : "esc").foregroundStyle(.tertiary)
                }
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(.secondary)
                if dictation.isListening {
                    Text(transcriber.transcript.isEmpty ? L10n.t("voice.speakNow") : transcriber.transcript)
                        .font(.system(size: 14))
                        .foregroundStyle(transcriber.transcript.isEmpty ? .tertiary : .primary)
                        .lineLimit(4)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Color.primary.opacity(0.06)))
            .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(Color.primary.opacity(0.08), lineWidth: 1))
            .transition(.opacity.combined(with: .offset(y: -4)))
        }
    }
}

/// "Italiano", "English" — each language in its own words.
func languageName(_ locale: Locale) -> String {
    let code = locale.language.languageCode?.identifier ?? locale.identifier
    return (locale.localizedString(forLanguageCode: code) ?? code).capitalized(with: locale)
}

private struct LevelBars: View {
    let level: CGFloat
    var body: some View {
        HStack(spacing: 2) {
            ForEach(0..<4, id: \.self) { index in
                let weight: CGFloat = [0.6, 1, 0.8, 0.5][index]
                Capsule().fill(Color.red.opacity(0.85))
                    .frame(width: 3, height: 4 + 10 * min(1, level * weight * 1.4))
            }
        }
        .frame(height: 14)
        .animation(.easeOut(duration: 0.08), value: level)
    }
}

/// Everything AI hangs under the first row: listening, then proposals.
struct AIDraftExtras: View {
    var body: some View {
        VStack(spacing: 6) {
            VoiceListeningCard()
            AIProposalsCard()
        }
    }
}
