import AVFoundation
import Foundation
import NaturalLanguage
import os
import Speech

// MARK: - VoiceTranscriber — on-device speech to text, in whichever language
//
// Brought back from the shelved voice capture (git aab586f^, 2026-07) for AI
// powers (docs/AI_PLAN.md), then rebuilt (2026-11-09) around two lessons:
//
// 1. Nobody should have to pick a language (Marcello). Speech framework has no
//    language detection, so the same microphone feeds one on-device
//    recognizer per language the person uses (their preferred languages,
//    plus Italian and English), and the transcript shown is the candidate
//    that reads most like its own language (NLLanguageRecognizer) — weighted
//    by how much it heard. Italian heard by the English recognizer comes out
//    as short, broken English; the Italian one as fluent Italian.
// 2. A recognition error must never be silent. The first version dropped
//    every error, so a recognizer that failed simply produced nothing and the
//    row stayed empty with no reason given. Failures are now published, and
//    the pipeline logs to `com.notchsnap.app / voice` (buffers, results,
//    errors) for Console.
//
// PRIVACY IS A HARD CONSTRAINT: only on-device recognition, never Apple's
// servers. A language this Mac cannot transcribe on device is not offered.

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

    nonisolated static let log = Logger(subsystem: "com.notchsnap.app", category: "voice")

    /// Live, provisional text of the best candidate.
    @Published private(set) var transcript = ""
    /// Normalized 0…1 input level.
    @Published private(set) var level: CGFloat = 0
    /// The language the transcript is in (the winning candidate's).
    @Published private(set) var locale = Locale(identifier: "en-US")
    /// Every candidate failed: why, in words. Nil while all is well.
    @Published private(set) var failure: String?

    private struct Candidate {
        let locale: Locale
        let recognizer: SFSpeechRecognizer
        let request: SFSpeechAudioBufferRecognitionRequest
        var task: SFSpeechRecognitionTask?
        var text = ""
        var isFinal = false
        var error: String?
    }

    private let engine = AVAudioEngine()
    private var candidates: [Candidate] = []
    private var finalWaiter: CheckedContinuation<Void, Never>?
    private var bufferCounter: BufferCounter?

    /// The languages listened for: the person's preferred languages, then
    /// Italian and English — each only where this Mac recognizes it on device.
    nonisolated static func candidateLocales() -> [Locale] {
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
        return identifiers.prefix(3).map { Locale(identifier: $0) }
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

    /// The first candidate language — what a meeting recording listens in.
    nonisolated static func preferredLocale() -> Locale {
        candidateLocales().first ?? Locale(identifier: "en-US")
    }

    // MARK: Lifecycle

    func start() async throws {
        stop()   // idempotent: never stack two sessions

        guard await Self.requestMicrophoneAccess() else { throw StartFailure.notAuthorized }
        guard await Self.requestAuthorization() == .authorized else { throw StartFailure.notAuthorized }

        candidates = Self.candidateLocales().compactMap { locale in
            guard let recognizer = SFSpeechRecognizer(locale: locale), recognizer.isAvailable,
                  recognizer.supportsOnDeviceRecognition else { return nil }
            let request = SFSpeechAudioBufferRecognitionRequest()
            request.shouldReportPartialResults = true
            request.requiresOnDeviceRecognition = true      // the whole point
            request.addsPunctuation = true
            return Candidate(locale: locale, recognizer: recognizer, request: request)
        }
        guard !candidates.isEmpty else { throw StartFailure.onDeviceUnavailable }
        Self.log.info("start: listening in \(self.candidates.map(\.locale.identifier).joined(separator: ","), privacy: .public)")

        transcript = ""
        failure = nil
        level = 0
        locale = candidates[0].locale

        let input = engine.inputNode
        let format = input.outputFormat(forBus: 0)
        // A zero sample rate OR zero channels means there's no usable input
        // device — installing a tap with that format is what produces the
        // CoreAudio -10877 failure.
        guard format.sampleRate > 0, format.channelCount > 0 else {
            throw StartFailure.audioEngineFailed(L10n.t("voice.err.noInput"))
        }
        Self.log.info("start: input \(format.sampleRate, privacy: .public) Hz, \(format.channelCount, privacy: .public) ch")

        let counter = BufferCounter()
        bufferCounter = counter
        input.removeTap(onBus: 0)
        input.installTap(onBus: 0, bufferSize: 1024, format: format,
                         block: Self.tapBlock(requests: candidates.map(\.request), counter: counter, owner: self))
        engine.prepare()
        do {
            try engine.start()
        } catch {
            input.removeTap(onBus: 0)
            Self.log.error("start: engine failed \(error.localizedDescription, privacy: .public)")
            throw StartFailure.audioEngineFailed(error.localizedDescription)
        }

        for index in candidates.indices {
            candidates[index].task = candidates[index].recognizer.recognitionTask(
                with: candidates[index].request, resultHandler: Self.resultHandler(index: index, owner: self))
        }
    }

    /// ⏎: ends the audio and waits (up to 2 s) for every candidate's FINAL
    /// result. Taking the partial one at once lost the last words.
    func finish() async -> String {
        guard !candidates.isEmpty else { return transcript }
        if engine.isRunning { engine.stop() }
        engine.inputNode.removeTap(onBus: 0)
        candidates.forEach { $0.request.endAudio() }
        level = 0
        Self.log.info("finish: \(self.bufferCounter?.value ?? 0, privacy: .public) buffers heard")
        if !candidates.allSatisfy({ $0.isFinal || $0.error != nil }) {
            await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                finalWaiter = continuation
                DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self] in self?.endOfResults() }
            }
        }
        chooseBest()
        Self.log.info("finish: \(self.transcript.count, privacy: .public) characters in \(self.locale.identifier, privacy: .public)")
        return stop()
    }

    @discardableResult
    func stop() -> String {
        if engine.isRunning { engine.stop() }
        engine.inputNode.removeTap(onBus: 0)
        for candidate in candidates {
            candidate.request.endAudio()
            candidate.task?.cancel()
        }
        candidates = []
        level = 0
        endOfResults()
        return transcript
    }

    // MARK: Results

    fileprivate func receive(index: Int, text: String?, isFinal: Bool, error: String?) {
        guard candidates.indices.contains(index) else { return }
        if let text { candidates[index].text = text }
        if isFinal { candidates[index].isFinal = true }
        if let error {
            candidates[index].error = error
            Self.log.error("\(self.candidates[index].locale.identifier, privacy: .public): \(error, privacy: .public)")
        }
        chooseBest()
        // Every candidate failed and nothing was heard: say so.
        if candidates.allSatisfy({ $0.error != nil }), transcript.isEmpty {
            failure = candidates.first?.error
        }
        if candidates.allSatisfy({ $0.isFinal || $0.error != nil }) { endOfResults() }
    }

    /// The candidate that reads most like its own language, weighted by how
    /// many words it heard.
    private func chooseBest() {
        var best: (score: Double, index: Int)?
        for (index, candidate) in candidates.enumerated() where !candidate.text.isEmpty {
            let words = Double(candidate.text.split(whereSeparator: \.isWhitespace).count)
            let recognizer = NLLanguageRecognizer()
            recognizer.processString(candidate.text)
            let code = candidate.locale.language.languageCode?.identifier ?? ""
            let fit = recognizer.languageHypotheses(withMaximum: 5)[NLLanguage(rawValue: code)] ?? 0
            let score = (0.15 + fit) * Foundation.log(1 + words)
            if score > (best?.score ?? -1) { best = (score, index) }
        }
        guard let best else { return }
        transcript = candidates[best.index].text
        locale = candidates[best.index].locale
    }

    private func endOfResults() {
        finalWaiter?.resume()
        finalWaiter = nil
    }

    // MARK: Level metering

    private func updateLevel(_ peak: CGFloat) {
        // Light smoothing so the level glides instead of strobing.
        level = level * 0.6 + peak * 0.4
    }

    // Both callbacks are BUILT in nonisolated functions: a closure written
    // inside a @MainActor method is main-actor isolated, Swift 6 checks that on
    // every call, and the tap runs on CoreAudio's own queue — the crash of
    // 2026-11-08. Out here they carry no isolation and hop to the main actor.
    nonisolated private static func tapBlock(requests: [SFSpeechAudioBufferRecognitionRequest],
                                             counter: BufferCounter,
                                             owner: VoiceTranscriber) -> AVAudioNodeTapBlock {
        weak let owner = owner
        nonisolated(unsafe) let requests = requests    // appended to from the tap only
        let block: @Sendable (AVAudioPCMBuffer, AVAudioTime) -> Void = { buffer, _ in
            for request in requests { request.append(buffer) }
            if counter.increment() == 1 { log.info("tap: first buffer") }
            let peak = normalizedLevel(of: buffer)
            Task { @MainActor in owner?.updateLevel(peak) }
        }
        return block
    }

    nonisolated private static func resultHandler(index: Int, owner: VoiceTranscriber)
        -> @Sendable (SFSpeechRecognitionResult?, Error?) -> Void {
        weak let owner = owner
        return { result, error in
            let text = result?.bestTranscription.formattedString
            let isFinal = result?.isFinal ?? false
            // A cancelled task (stop) or no speech at all is not a failure to show.
            let message = error.flatMap { error -> String? in
                let ns = error as NSError
                if ns.domain == "kLSRErrorDomain" && ns.code == 301 { return nil }   // cancelled
                if ns.code == 216 || ns.code == 1110 { return nil }                  // stopped / no speech
                return ns.localizedDescription + " (\(ns.domain) \(ns.code))"
            }
            Task { @MainActor in owner?.receive(index: index, text: text, isFinal: isFinal || error != nil, error: message) }
        }
    }

    /// `nonisolated` is load-bearing: the audio tap calls this from a
    /// real-time CoreAudio thread.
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
    /// `voice-file <path>`: the same candidates and choice, fed from an audio
    /// file instead of the microphone, so the pipeline can be checked
    /// headlessly. Only when speech recognition is already allowed — it never
    /// asks.
    func transcribeFile(_ url: URL) async -> String {
        guard SFSpeechRecognizer.authorizationStatus() == .authorized else { return "speech not authorized" }
        stop()
        candidates = Self.candidateLocales().compactMap { locale in
            guard let recognizer = SFSpeechRecognizer(locale: locale), recognizer.supportsOnDeviceRecognition else { return nil }
            let request = SFSpeechAudioBufferRecognitionRequest()
            request.shouldReportPartialResults = true
            request.requiresOnDeviceRecognition = true
            request.addsPunctuation = true
            return Candidate(locale: locale, recognizer: recognizer, request: request)
        }
        transcript = ""
        failure = nil
        for index in candidates.indices {
            candidates[index].task = candidates[index].recognizer.recognitionTask(
                with: candidates[index].request, resultHandler: Self.resultHandler(index: index, owner: self))
        }
        guard let file = try? AVAudioFile(forReading: url) else { return "unreadable file" }
        let format = file.processingFormat
        while let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 4096),
              (try? file.read(into: buffer)) != nil, buffer.frameLength > 0 {
            candidates.forEach { $0.request.append(buffer) }
        }
        candidates.forEach { $0.request.endAudio() }
        if !candidates.allSatisfy({ $0.isFinal || $0.error != nil }) {
            await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                finalWaiter = continuation
                DispatchQueue.main.asyncAfter(deadline: .now() + 8) { [weak self] in self?.endOfResults() }
            }
        }
        chooseBest()
        let report = candidates.map { "\($0.locale.identifier)=\"\($0.text)\"\($0.error.map { " ERR \($0)" } ?? "")" }
            .joined(separator: " | ")
        let chosen = "chosen \(locale.identifier): \(transcript)"
        stop()
        return chosen + " || " + report
    }
    #endif

    #if DEBUG || OTTO_LAB
    /// The dial kit's staged states (Otto/DialKit): text and level as if heard.
    func stage(transcript: String, level: CGFloat) {
        self.transcript = transcript
        self.level = level
    }
    #endif
}

/// Counts buffers from the audio thread, for the log.
final class BufferCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0
    var value: Int { lock.lock(); defer { lock.unlock() }; return count }
    func increment() -> Int { lock.lock(); defer { lock.unlock() }; count += 1; return count }
}
