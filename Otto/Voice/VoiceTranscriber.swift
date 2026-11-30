import AVFoundation
import Foundation
import NaturalLanguage
import os
import Speech

// MARK: - VoiceTranscriber — record, then transcribe, on this Mac
//
// Rebuilt a third time (2026-11-09), after the live version understood
// Italian badly and stalled after Stop (Marcello):
//
// 1. While the person speaks nothing is transcribed. The microphone is
//    recorded to a temporary file and only its level is published, for the
//    waveform the row shows. Live recognition of two languages at once was
//    what made the text poor.
// 2. On Stop the whole recording is transcribed at once — macOS 26's
//    SpeechAnalyzer (SpeechFile), measured at 0.2–0.5 s for a sentence and
//    far more accurate than live SFSpeechRecognizer — in every language the
//    person uses, in parallel; the text kept is the one that reads most like
//    its own language. Older macOS falls back to SFSpeechRecognizer on the
//    file. No language to pick.
// 3. A failure is said, never swallowed, and logged to
//    `com.notchsnap.app / voice`.
//
// PRIVACY: on-device only. The recording is deleted as soon as it is read.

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

    /// The final text of the last recording.
    @Published private(set) var transcript = ""
    /// Normalized 0…1 input level, now.
    @Published private(set) var level: CGFloat = 0
    /// The recent levels, oldest first — the waveform.
    @Published private(set) var levels: [CGFloat] = []
    /// The language the transcript turned out to be in.
    @Published private(set) var locale = Locale(identifier: "en-US")
    /// Transcribing failed: why, in words.
    @Published private(set) var failure: String?

    /// How many bars the waveform keeps.
    static let levelHistory = 64

    // A fresh engine for every recording. A reused one keeps the input
    // format it first saw; when the microphone changes in between (AirPods
    // drop to their call format as a meeting starts), installTap with that
    // stale format raises an Objective-C exception Swift cannot catch, and
    // the app went down (1.77.2, the second meeting recording).
    private var engine = AVAudioEngine()
    private var recording: URL?
    private var writer: RecordingWriter?

    /// The languages listened for: the person's preferred languages, then
    /// Italian and English.
    nonisolated static func candidateLocales() -> [Locale] {
        var seen: [String] = []
        for language in Locale.preferredLanguages + ["it-IT", "en-US"] {
            let locale = Locale(identifier: language)
            guard let code = locale.language.languageCode?.identifier,
                  !seen.contains(where: { $0.hasPrefix(code + "-") }) else { continue }
            let region = locale.region?.identifier ?? (code == "en" ? "US" : code.uppercased())
            seen.append("\(code)-\(region)")
        }
        return seen.prefix(3).map { Locale(identifier: $0) }
    }

    /// The first candidate language — what a live meeting recording uses.
    nonisolated static func preferredLocale() -> Locale {
        candidateLocales().first ?? Locale(identifier: "en-US")
    }

    static func requestAuthorization() async -> SFSpeechRecognizerAuthorizationStatus {
        if SFSpeechRecognizer.authorizationStatus() == .authorized { return .authorized }
        return await withCheckedContinuation { continuation in
            askSpeech { continuation.resume(returning: $0) }
        }
    }

    // TCC answers these prompts on a background queue. A closure written
    // inside this @MainActor class is main-actor isolated, and Swift 6 traps
    // when it runs off the main thread (the 1.77.2 crash on starting a
    // meeting recording). These helpers take an explicitly @Sendable,
    // nonisolated callback instead.
    nonisolated private static func askSpeech(
        _ done: @escaping @Sendable (SFSpeechRecognizerAuthorizationStatus) -> Void
    ) {
        SFSpeechRecognizer.requestAuthorization(done)
    }

    nonisolated private static func askMicrophone(_ done: @escaping @Sendable (Bool) -> Void) {
        AVCaptureDevice.requestAccess(for: .audio, completionHandler: done)
    }

    /// Microphone access is a SEPARATE grant from speech recognition. Without
    /// it the input node reports an unusable format and CoreAudio fails with
    /// -10877 — so this must be requested before touching the engine.
    static func requestMicrophoneAccess() async -> Bool {
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized: return true
        case .notDetermined:
            return await withCheckedContinuation { continuation in
                askMicrophone { continuation.resume(returning: $0) }
            }
        default: return false
        }
    }

    // MARK: Lifecycle

    func start() async throws {
        stop()   // idempotent: never stack two sessions
        guard await Self.requestMicrophoneAccess() else { throw StartFailure.notAuthorized }
        // The speech models for each language, fetched while the person talks
        // (once per Mac; macOS keeps them).
        SpeechFile.prepare(Self.candidateLocales())

        transcript = ""
        failure = nil
        level = 0
        levels = []

        engine = AVAudioEngine()
        let input = engine.inputNode
        let format = input.outputFormat(forBus: 0)
        // A zero sample rate OR zero channels means there's no usable input
        // device — installing a tap with that format is what produces the
        // CoreAudio -10877 failure.
        guard format.sampleRate > 0, format.channelCount > 0 else {
            throw StartFailure.audioEngineFailed(L10n.t("voice.err.noInput"))
        }
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("otto-voice-\(UUID().uuidString).caf")
        let writer: RecordingWriter
        do {
            writer = try RecordingWriter(url: url, format: format)
        } catch {
            throw StartFailure.audioEngineFailed(error.localizedDescription)
        }
        recording = url
        self.writer = writer

        input.removeTap(onBus: 0)
        input.installTap(onBus: 0, bufferSize: 1024, format: format, block: Self.tapBlock(writer: writer, owner: self))
        engine.prepare()
        do {
            try engine.start()
        } catch {
            input.removeTap(onBus: 0)
            Self.log.error("start: engine failed \(error.localizedDescription, privacy: .public)")
            throw StartFailure.audioEngineFailed(error.localizedDescription)
        }
        Self.log.info("start: recording \(format.sampleRate, privacy: .public) Hz, \(format.channelCount, privacy: .public) ch")
    }

    /// Stop: close the recording and transcribe it whole.
    func finish() async -> String {
        guard let url = recording else { return transcript }
        endRecording()
        let started = Date()
        let result = await SpeechFile.transcribe(url, locales: Self.candidateLocales())
        try? FileManager.default.removeItem(at: url)
        recording = nil
        switch result {
        case .success(let heard):
            transcript = heard.text
            locale = heard.locale
            Self.log.info("finish: \(heard.text.count, privacy: .public) characters in \(heard.locale.identifier, privacy: .public), \(Date().timeIntervalSince(started), privacy: .public) s")
        case .failure(let error):
            failure = error.localizedDescription
            Self.log.error("finish: \(error.localizedDescription, privacy: .public)")
        }
        return transcript
    }

    /// Esc: stop and throw the recording away.
    @discardableResult
    func stop() -> String {
        endRecording()
        if let url = recording { try? FileManager.default.removeItem(at: url) }
        recording = nil
        return transcript
    }

    private func endRecording() {
        if engine.isRunning { engine.stop() }
        engine.inputNode.removeTap(onBus: 0)
        writer?.close()
        writer = nil
        level = 0
    }

    // MARK: Level metering

    private func receive(peak: CGFloat) {
        // Light smoothing so the level glides instead of strobing.
        level = level * 0.5 + peak * 0.5
        levels.append(level)
        if levels.count > Self.levelHistory { levels.removeFirst(levels.count - Self.levelHistory) }
    }

    // Built in a nonisolated function: a closure written inside a @MainActor
    // method is main-actor isolated, Swift 6 checks that on every call, and the
    // tap runs on CoreAudio's own queue — the crash of 2026-11-08.
    nonisolated private static func tapBlock(writer: RecordingWriter, owner: VoiceTranscriber) -> AVAudioNodeTapBlock {
        weak let owner = owner
        let block: @Sendable (AVAudioPCMBuffer, AVAudioTime) -> Void = { buffer, _ in
            writer.write(buffer)
            let peak = normalizedLevel(of: buffer)
            Task { @MainActor in owner?.receive(peak: peak) }
        }
        return block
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
        // In decibels, as the ear hears it: a quiet room (≈ −50 dB) is 0,
        // a raised voice (≈ −10 dB) the top. A linear RMS left normal speech
        // a few points tall (Marcello, 2026-11-15).
        let db = 20 * log10(max(rms, 1e-6))
        return CGFloat(min(1, max(0, (db + 50) / 40)))
    }

    #if DEBUG || OTTO_LAB
    /// The dial kit's staged states (Otto/DialKit): a waveform and text as if heard.
    func stage(transcript: String, level: CGFloat) {
        self.transcript = transcript
        self.level = level
        levels = level > 0 ? (0..<Self.levelHistory).map { CGFloat(abs(sin(Double($0) * 0.45))) * level + 0.05 } : []
    }

    /// `voice-file <path>`: the Stop path on an audio file instead of the
    /// microphone, to check transcription and the language choice headlessly.
    func transcribeFile(_ url: URL) async -> String {
        let started = Date()
        switch await SpeechFile.transcribe(url, locales: Self.candidateLocales()) {
        case .success(let heard):
            return String(format: "%.2fs ", Date().timeIntervalSince(started)) + "\(heard.locale.identifier): \(heard.text)"
        case .failure(let error):
            return "failed: \(error.localizedDescription)"
        }
    }
    #endif
}

/// Writes the microphone to a file from the audio thread.
final class RecordingWriter: @unchecked Sendable {
    private let lock = NSLock()
    private var file: AVAudioFile?

    init(url: URL, format: AVAudioFormat) throws {
        file = try AVAudioFile(forWriting: url, settings: format.settings,
                               commonFormat: format.commonFormat, interleaved: format.isInterleaved)
    }

    func write(_ buffer: AVAudioPCMBuffer) {
        lock.lock(); defer { lock.unlock() }
        try? file?.write(from: buffer)
    }

    func close() {
        lock.lock(); defer { lock.unlock() }
        file = nil      // AVAudioFile closes on release
    }
}
