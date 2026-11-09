import AVFoundation
import Foundation
import NaturalLanguage
import Speech

// MARK: - A recording, transcribed whole, in whichever language it is in
//
// macOS 26: SpeechAnalyzer + SpeechTranscriber, one per candidate language,
// in parallel over the same file (0.2–0.5 s for a sentence on an M5,
// 2026-11-09). Older macOS: SFSpeechRecognizer on the file, on device.
// Whichever way, the text kept is the one that reads most like its own
// language: Italian run through the English model comes out as broken words
// ("Alora, do mani daivo quiamare…") that NLLanguageRecognizer does not call
// English, and the other way round.

enum SpeechFile {
    struct Heard: Sendable {
        let text: String
        let locale: Locale
    }

    enum Failure: Error, LocalizedError {
        case nothingHeard
        case unavailable(String)

        var errorDescription: String? {
            switch self {
            case .nothingHeard: return L10n.t("voice.err.nothingHeard")
            case .unavailable(let detail): return detail
            }
        }
    }

    /// Starts fetching the speech models the languages need, once per Mac.
    nonisolated static func prepare(_ locales: [Locale]) {
        guard #available(macOS 26.0, *) else { return }
        Task.detached(priority: .utility) {
            for locale in locales { await installModel(for: locale) }
        }
    }

    nonisolated static func transcribe(_ url: URL, locales: [Locale]) async -> Result<Heard, Failure> {
        var heard: [Heard] = []
        if #available(macOS 26.0, *) {
            heard = await withTaskGroup(of: Heard?.self) { group in
                for locale in locales { group.addTask { await analyze(url, locale: locale) } }
                var all: [Heard] = []
                for await result in group { if let result { all.append(result) } }
                return all
            }
        }
        if heard.isEmpty {
            heard = await withTaskGroup(of: Heard?.self) { group in
                for locale in locales { group.addTask { await recognize(url, locale: locale) } }
                var all: [Heard] = []
                for await result in group { if let result { all.append(result) } }
                return all
            }
        }
        guard let best = best(of: heard) else { return .failure(.nothingHeard) }
        return .success(best)
    }

    /// The candidate that reads most like its own language, weighted by how
    /// many words it heard.
    nonisolated static func best(of candidates: [Heard]) -> Heard? {
        candidates.filter { !$0.text.isEmpty }.max { score($0) < score($1) }
    }

    nonisolated private static func score(_ heard: Heard) -> Double {
        let words = Double(heard.text.split(whereSeparator: \.isWhitespace).count)
        let recognizer = NLLanguageRecognizer()
        recognizer.processString(heard.text)
        let code = heard.locale.language.languageCode?.identifier ?? ""
        let fit = recognizer.languageHypotheses(withMaximum: 5)[NLLanguage(rawValue: code)] ?? 0
        return (0.1 + fit) * Foundation.log(1 + words)
    }

    // MARK: macOS 26

    /// The same language's model: this region's, else the language's home
    /// region (it-IT, en-US…), else any.
    nonisolated static func closest(to locale: Locale, in supported: [Locale]) -> Locale? {
        let code = locale.language.languageCode?.identifier
        let same = supported.filter { $0.language.languageCode?.identifier == code }
        let region = locale.region?.identifier
        let home = code == "en" ? "US" : code?.uppercased()
        return same.first { $0.region?.identifier == region }
            ?? same.first { $0.region?.identifier == home }
            ?? same.first
    }

    @available(macOS 26.0, *)
    nonisolated private static func installModel(for locale: Locale) async {
        guard let locale = closest(to: locale, in: await SpeechTranscriber.supportedLocales) else { return }
        let transcriber = SpeechTranscriber(locale: locale, preset: .transcription)
        guard let request = try? await AssetInventory.assetInstallationRequest(supporting: [transcriber]) else { return }
        do {
            try await request.downloadAndInstall()
            VoiceTranscriber.log.info("model installed for \(locale.identifier, privacy: .public)")
        } catch {
            VoiceTranscriber.log.error("model install \(locale.identifier, privacy: .public): \(error.localizedDescription, privacy: .public)")
        }
    }

    @available(macOS 26.0, *)
    nonisolated private static func analyze(_ url: URL, locale: Locale) async -> Heard? {
        // The person's region may have no model ("it-NL" on Marcello's Mac):
        // the same language's closest one stands in (it-IT).
        let supported = await SpeechTranscriber.supportedLocales
        guard let locale = closest(to: locale, in: supported) else { return nil }
        let installed = await SpeechTranscriber.installedLocales
        if !installed.contains(where: { $0.identifier(.bcp47) == locale.identifier(.bcp47) }) {
            await installModel(for: locale)
        }
        do {
            let transcriber = SpeechTranscriber(locale: locale, preset: .transcription)
            let analyzer = SpeechAnalyzer(modules: [transcriber])
            let file = try AVAudioFile(forReading: url)
            async let collected: String = {
                var text = ""
                for try await result in transcriber.results { text += String(result.text.characters) }
                return text
            }()
            if let last = try await analyzer.analyzeSequence(from: file) {
                try await analyzer.finalizeAndFinish(through: last)
            } else {
                await analyzer.cancelAndFinishNow()
            }
            let text = try await collected.trimmingCharacters(in: .whitespacesAndNewlines)
            return Heard(text: text, locale: locale)
        } catch {
            VoiceTranscriber.log.error("analyze \(locale.identifier, privacy: .public): \(error.localizedDescription, privacy: .public)")
            return nil
        }
    }

    // MARK: Before macOS 26

    nonisolated private static func recognize(_ url: URL, locale: Locale) async -> Heard? {
        guard SFSpeechRecognizer.authorizationStatus() == .authorized,
              let locale = closest(to: locale, in: Array(SFSpeechRecognizer.supportedLocales())),
              let recognizer = SFSpeechRecognizer(locale: locale), recognizer.supportsOnDeviceRecognition else { return nil }
        let request = SFSpeechURLRecognitionRequest(url: url)
        request.requiresOnDeviceRecognition = true
        request.addsPunctuation = true
        request.shouldReportPartialResults = false
        return await withCheckedContinuation { (continuation: CheckedContinuation<Heard?, Never>) in
            let once = ResumeOnce()
            recognizer.recognitionTask(with: request) { result, error in
                if let result, result.isFinal {
                    once.run { continuation.resume(returning: Heard(text: result.bestTranscription.formattedString, locale: locale)) }
                } else if error != nil {
                    once.run { continuation.resume(returning: nil) }
                }
            }
        }
    }
}

/// A continuation resumed at most once, from any thread.
private final class ResumeOnce: @unchecked Sendable {
    private let lock = NSLock()
    private var done = false
    func run(_ body: () -> Void) {
        lock.lock()
        let first = !done
        done = true
        lock.unlock()
        if first { body() }
    }
}
