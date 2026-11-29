import AVFoundation
import Speech

// MARK: - One voice, transcribed for as long as a meeting lasts
//
// On-device SFSpeechRecognizer, fed buffers from any thread. A recognition
// task is not meant to run for an hour, so the stream rolls over to a fresh
// one every `segmentLength` seconds; each finished segment keeps the time it
// started, so the two voices of a call can be interleaved afterwards.

final class TranscriptStream: @unchecked Sendable {
    struct Segment: Sendable {
        var start: TimeInterval
        var text: String
    }

    private let lock = NSLock()
    private let recognizer: SFSpeechRecognizer
    private let origin: Date
    private var request: SFSpeechAudioBufferRecognitionRequest?
    private var task: SFSpeechRecognitionTask?
    private var segments: [Segment] = []
    private var current = -1
    private var rollTimer: DispatchSourceTimer?
    private let segmentLength: TimeInterval = 50
    /// Called (off the main thread) whenever the text changes.
    var onChange: (@Sendable () -> Void)?

    init?(locale: Locale, origin: Date) {
        guard let recognizer = SFSpeechRecognizer(locale: locale), recognizer.supportsOnDeviceRecognition else { return nil }
        self.recognizer = recognizer
        self.origin = origin
    }

    func start() {
        roll()
        let timer = DispatchSource.makeTimerSource(queue: .global())
        timer.schedule(deadline: .now() + segmentLength, repeating: segmentLength)
        timer.setEventHandler { [weak self] in self?.roll() }
        timer.resume()
        rollTimer = timer
    }

    /// From the audio thread.
    func append(_ buffer: AVAudioPCMBuffer) {
        lock.lock()
        let request = self.request
        lock.unlock()
        request?.append(buffer)
    }

    /// Ends the current segment and opens the next.
    private func roll() {
        let fresh = SFSpeechAudioBufferRecognitionRequest()
        fresh.shouldReportPartialResults = true
        fresh.requiresOnDeviceRecognition = true
        fresh.addsPunctuation = true

        lock.lock()
        let old = request
        segments.append(Segment(start: Date().timeIntervalSince(origin), text: ""))
        let index = segments.count - 1
        current = index
        request = fresh
        lock.unlock()
        old?.endAudio()

        task = recognizer.recognitionTask(with: fresh) { [weak self] result, _ in
            guard let self, let result else { return }
            self.lock.lock()
            if self.segments.indices.contains(index) {
                self.segments[index].text = result.bestTranscription.formattedString
            }
            self.lock.unlock()
            self.onChange?()
        }
    }

    /// Stops listening; the last segment's final words may follow for a beat.
    func stop() {
        rollTimer?.cancel()
        rollTimer = nil
        lock.lock()
        let old = request
        request = nil
        lock.unlock()
        old?.endAudio()
    }

    var snapshot: [Segment] {
        lock.lock(); defer { lock.unlock() }
        return segments.filter { !$0.text.isEmpty }
    }
}
