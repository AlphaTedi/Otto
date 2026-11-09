import AVFoundation
import Foundation
import Speech

// MARK: - VoiceTranscriber — on-device speech to text
//
// Brought back from the shelved voice capture (git aab586f^, 2026-07) for AI
// powers (docs/AI_PLAN.md), unchanged but for the locale.
//
// Streams microphone audio through SFSpeechRecognizer with
// `requiresOnDeviceRecognition = true`, publishing a live transcript and a
// live input level for the waveform.
//
// PRIVACY IS A HARD CONSTRAINT, NOT A PREFERENCE: if on-device recognition
// isn't supported for the chosen locale, this refuses to start rather than
// letting Speech fall back to Apple's servers. "Nothing leaves your Mac" is
// a claim the UI makes out loud (PRD §2), so the code must make it
// unconditionally true.
//
// Engine note: the PRD names `SpeechAnalyzer` (macOS 26+). This type is the
// seam for that — swapping the transcription backend means reimplementing
// `start`/`stop` here and nothing else. SFSpeechRecognizer is used today
// because it is on-device capable on this hardware (verified:
// supportsOnDeviceRecognition == true) and works on every OS the app
// supports, including macOS 26.

@MainActor
final class VoiceTranscriber: ObservableObject {

    enum StartFailure: Error, LocalizedError {
        case notAuthorized
        case onDeviceUnavailable
        case recognizerUnavailable
        case audioEngineFailed(String)

        var errorDescription: String? {
            switch self {
            case .notAuthorized:        return L10n.t("voice.err.permission")
            case .onDeviceUnavailable:  return L10n.t("voice.err.onDevice")
            case .recognizerUnavailable: return L10n.t("voice.err.recognizer")
            case .audioEngineFailed(let detail): return detail
            }
        }
    }

    /// Live, provisional text — replaced wholesale on every partial result.
    @Published private(set) var transcript = ""
    /// Normalized 0…1 input level driving the waveform bars.
    @Published private(set) var level: CGFloat = 0
    /// The language this session listens in.
    @Published private(set) var locale = Locale(identifier: "en-US")
    /// Waiting for the recognizer's final result after the audio ended.
    private var finalWaiter: CheckedContinuation<Void, Never>?

    private let engine = AVAudioEngine()
    private var recognizer: SFSpeechRecognizer?
    private var request: SFSpeechAudioBufferRecognitionRequest?
    private var task: SFSpeechRecognitionTask?

    /// UserDefaults: the spoken language's identifier ("it-IT"), or absent
    /// for automatic.
    nonisolated static let languageKey = "voiceLanguage"

    /// What the language switch offers: the person's preferred languages and
    /// Italian and English, each only if this Mac transcribes it on device.
    nonisolated static func languageChoices() -> [Locale] {
        let supported = SFSpeechRecognizer.supportedLocales()
        var identifiers: [String] = []
        for language in Locale.preferredLanguages + ["it-IT", "en-US"] {
            let code = Locale(identifier: language).language.languageCode?.identifier ?? language
            let region = Locale(identifier: language).region?.identifier
            let match = supported.first { $0.language.languageCode?.identifier == code && $0.region?.identifier == region }
                ?? supported.first { $0.language.languageCode?.identifier == code && ($0.region?.identifier == "US" || $0.region?.identifier == code.uppercased()) }
                ?? supported.first { $0.language.languageCode?.identifier == code }
            guard let match, SFSpeechRecognizer(locale: match)?.supportsOnDeviceRecognition == true else { continue }
            let id = match.identifier.replacingOccurrences(of: "_", with: "-")
            if !identifiers.contains(id) { identifiers.append(id) }
        }
        return identifiers.map { Locale(identifier: $0) }
    }

    /// The language the person speaks: the first of their preferred
    /// languages this Mac can recognise ON DEVICE, else en-US. Not the app's
    /// language — Otto may be in English while its user dictates in Italian.
    nonisolated static func preferredLocale() -> Locale {
        // The person's choice (Settings › AI, or ⇥ while listening) wins.
        if let chosen = UserDefaults.standard.string(forKey: languageKey),
           SFSpeechRecognizer(locale: Locale(identifier: chosen))?.supportsOnDeviceRecognition == true {
            return Locale(identifier: chosen)
        }
        let supported = SFSpeechRecognizer.supportedLocales()
        for language in Locale.preferredLanguages {
            let code = Locale(identifier: language).language.languageCode?.identifier ?? language
            if let exact = supported.first(where: { $0.identifier.replacingOccurrences(of: "_", with: "-") == language }) {
                if SFSpeechRecognizer(locale: exact)?.supportsOnDeviceRecognition == true { return exact }
            }
            if let match = supported.first(where: { $0.language.languageCode?.identifier == code }),
               SFSpeechRecognizer(locale: match)?.supportsOnDeviceRecognition == true {
                return match
            }
        }
        return Locale(identifier: "en-US")
    }

    /// True when this Mac can transcribe entirely on-device — the only mode
    /// this app will use.
    static var isOnDeviceAvailable: Bool {
        guard let rec = SFSpeechRecognizer(locale: preferredLocale()) else { return false }
        return rec.supportsOnDeviceRecognition
    }

    static func requestAuthorization() async -> SFSpeechRecognizerAuthorizationStatus {
        if SFSpeechRecognizer.authorizationStatus() == .authorized { return .authorized }
        return await withCheckedContinuation { continuation in
            SFSpeechRecognizer.requestAuthorization { continuation.resume(returning: $0) }
        }
    }

    /// Microphone access is a SEPARATE grant from speech recognition. Without
    /// it the input node reports an unusable format and CoreAudio fails with
    /// -10877 — so this must be requested before touching the engine.
    static func requestMicrophoneAccess() async -> Bool {
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized: return true
        case .notDetermined:
            return await withCheckedContinuation { continuation in
                AVCaptureDevice.requestAccess(for: .audio) { continuation.resume(returning: $0) }
            }
        default: return false
        }
    }

    // MARK: Lifecycle

    func start() async throws {
        stop()   // idempotent: never stack two sessions

        guard await Self.requestMicrophoneAccess() else {
            throw StartFailure.notAuthorized
        }
        guard await Self.requestAuthorization() == .authorized else {
            throw StartFailure.notAuthorized
        }

        locale = Self.preferredLocale()
        guard let recognizer = SFSpeechRecognizer(locale: locale),
              recognizer.isAvailable else {
            throw StartFailure.recognizerUnavailable
        }
        guard recognizer.supportsOnDeviceRecognition else {
            // Refuse rather than transcribe in the cloud.
            throw StartFailure.onDeviceUnavailable
        }
        self.recognizer = recognizer

        let request = SFSpeechAudioBufferRecognitionRequest()
        request.shouldReportPartialResults = true
        request.requiresOnDeviceRecognition = true      // the whole point
        self.request = request

        transcript = ""
        level = 0

        let input = engine.inputNode
        let format = input.outputFormat(forBus: 0)
        // A zero sample rate OR zero channels means there's no usable input
        // device — installing a tap with that format is what produces the
        // CoreAudio -10877 failure.
        guard format.sampleRate > 0, format.channelCount > 0 else {
            throw StartFailure.audioEngineFailed(L10n.t("voice.err.noInput"))
        }

        input.removeTap(onBus: 0)
        // NOTE: this closure runs on a real-time audio thread — everything it
        // touches must be nonisolated and allocation-light. Main-actor work
        // is hopped explicitly via Task.
        input.installTap(onBus: 0, bufferSize: 1024, format: format,
                         block: Self.tapBlock(request: request, owner: self))

        engine.prepare()
        do {
            try engine.start()
        } catch {
            input.removeTap(onBus: 0)
            throw StartFailure.audioEngineFailed(error.localizedDescription)
        }

        task = recognizer.recognitionTask(with: request, resultHandler: Self.resultHandler(owner: self))
    }

    // Both callbacks are BUILT in nonisolated functions, and that is the fix
    // for the crash on the first audio buffer (Otto Lab, 2026-11-08): a
    // closure written inside a @MainActor method is itself main-actor
    // isolated, Swift 6 checks that on every call, and the tap runs on
    // CoreAudio's own queue — dispatch_assert_queue, SIGTRAP. Out here the
    // closures carry no isolation and hop to the main actor explicitly.
    nonisolated private static func tapBlock(request: SFSpeechAudioBufferRecognitionRequest,
                                             owner: VoiceTranscriber) -> AVAudioNodeTapBlock {
        weak let owner = owner
        nonisolated(unsafe) let request = request    // appended to from the tap only
        let block: @Sendable (AVAudioPCMBuffer, AVAudioTime) -> Void = { buffer, _ in
            request.append(buffer)
            let peak = normalizedLevel(of: buffer)
            Task { @MainActor in owner?.updateLevel(peak) }
        }
        return block
    }

    nonisolated private static func resultHandler(owner: VoiceTranscriber)
        -> @Sendable (SFSpeechRecognitionResult?, Error?) -> Void {
        weak let owner = owner
        return { result, error in
            guard let result else {
                if error != nil { Task { @MainActor in owner?.endOfResults() } }
                return
            }
            let text = result.bestTranscription.formattedString
            let isFinal = result.isFinal
            Task { @MainActor in
                owner?.transcript = text
                if isFinal { owner?.endOfResults() }
            }
        }
    }

    /// Ends capture and returns the final transcript.
    @discardableResult
    /// ⏎: ends the audio and waits (up to 2 s) for the recognizer's FINAL
    /// result. Taking the partial one at once lost the last words.
    func finish() async -> String {
        guard request != nil else { return transcript }
        if engine.isRunning { engine.stop() }
        engine.inputNode.removeTap(onBus: 0)
        request?.endAudio()
        level = 0
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            finalWaiter = continuation
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self] in self?.endOfResults() }
        }
        return stop()
    }

    fileprivate func endOfResults() {
        finalWaiter?.resume()
        finalWaiter = nil
    }

    func stop() -> String {
        if engine.isRunning {
            engine.stop()
        }
        engine.inputNode.removeTap(onBus: 0)
        request?.endAudio()
        task?.finish()
        task = nil
        request = nil
        recognizer = nil
        level = 0
        endOfResults()
        return transcript
    }

    // MARK: Level metering

    private func updateLevel(_ peak: CGFloat) {
        // Light smoothing so bars glide instead of strobing frame to frame.
        level = level * 0.6 + peak * 0.4
    }

    /// `nonisolated` is load-bearing: the audio tap calls this from a
    /// real-time CoreAudio thread. Without it the method inherits this
    /// class's @MainActor isolation and libdispatch traps with
    /// "BUG IN CLIENT OF LIBDISPATCH: Block was expected to execute on
    /// queue [main]" — an instant crash the moment the mic starts.
    nonisolated private static func normalizedLevel(of buffer: AVAudioPCMBuffer) -> CGFloat {
        guard let channel = buffer.floatChannelData?[0] else { return 0 }
        let count = Int(buffer.frameLength)
        guard count > 0 else { return 0 }
        var sum: Float = 0
        for i in 0..<count {
            let sample = channel[i]
            sum += sample * sample
        }
        let rms = sqrt(sum / Float(count))
        // Speech RMS sits well below 1.0 — scale into a usable 0…1 range.
        return CGFloat(min(1, max(0, rms * 12)))
    }

    #if DEBUG || OTTO_LAB
    /// The dial kit's staged states (Otto/DialKit): text and level as if heard.
    func stage(transcript: String, level: CGFloat) {
        self.transcript = transcript
        self.level = level
    }
    #endif
}
