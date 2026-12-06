import AppKit
import SwiftUI

// MARK: - Dictation anywhere: hold the key, speak, release
//
// Like Wispr Flow and Handy (Marcello, 2026-11-15). The notch stays closed;
// its activity band shows the recording, then "Transcribing". On release the
// words are transcribed on the Mac (VoiceTranscriber → SpeechFile, its own
// instance — the first row's dictation is untouched) and:
//
//   • the cursor was in a text field → pasted there (TextTarget);
//   • it was not, or Accessibility is off → the band offers "Copy" for a few
//     seconds (click or ⌘C… Esc dismisses).
//
// Either way the text joins the history (TranscriptStore, 10 days). Esc while
// recording cancels. It never starts while a meeting or the first row's
// dictation already holds the microphone.

@MainActor
final class PushToTalkDictation: ObservableObject {
    static let shared = PushToTalkDictation()

    enum Phase: Equatable {
        case idle
        case recording(since: Date)
        case transcribing
        /// Nowhere to paste: the text waits for Copy.
        case ready(String)
        /// A short word in the band (mic busy, a failure, "pasted").
        case notice(String)
        /// Nothing was heard: the eyes peek out of the notch.
        case nothingHeard
    }

    @Published private(set) var phase: Phase = .idle
    /// Double-tapped: recording hands-free until a tap, ✓ or ✕ / Esc.
    @Published private(set) var isLocked = false
    /// Its own recorder: levels for the band's waveform.
    let transcriber = VoiceTranscriber()

    private var target: TextTarget?
    /// The recording being delivered was a locked (double-tap) one.
    private var wasLocked = false
    /// The recorder starting up: a quick release waits for it.
    private var starting: Task<Bool, Never>?
    private var dismissWork: DispatchWorkItem?

    var isRecording: Bool { if case .recording = phase { return true }; return false }

    /// Turns the key on or off from the settings and the permission.
    func configure() {
        let settings = AppState.shared.settings
        let key = PushToTalkKey.shared
        guard AIExperiment.isOn, settings.dictationEnabled else { key.stop(); retryUntilListening(); return }
        key.onPress = { PushToTalkDictation.shared.begin() }
        key.onRelease = { PushToTalkDictation.shared.end() }
        // Esc cancels from any app — but not while the notch is open: there
        // Esc belongs to the notch (closing a meeting alert must not throw a
        // dictation away, Marcello 2026-11-29).
        key.onOtherKey = { code in
            if code == 53, NotchController.shared.state != .expanded { PushToTalkDictation.shared.cancel() }
        }
        key.onDoubleTap = { PushToTalkDictation.shared.beginLocked() }
        key.onLockedTap = { PushToTalkDictation.shared.end() }
        // Cheap to call often (Settings polls it): a running tap is only
        // touched when the key itself changed.
        if !key.isRunning { key.start(key: settings.dictationKey) }
        else if key.key != settings.dictationKey { key.change(to: settings.dictationKey) }
        retryUntilListening()
    }

    /// Otto lives in the notch, so it is rarely the active app when the
    /// person comes back from granting Input Monitoring in System Settings:
    /// `applicationDidBecomeActive` never fired and Fn stayed dead until a
    /// relaunch (another Mac, 2026-11-30). While the key should listen and
    /// does not, look again every few seconds.
    private var retry: Timer?
    private func retryUntilListening() {
        let wanted = AIExperiment.isOn && AppState.shared.settings.dictationEnabled
        guard wanted, !PushToTalkKey.shared.isRunning else {
            retry?.invalidate(); retry = nil; return
        }
        guard retry == nil else { return }
        retry = Timer.scheduledTimer(withTimeInterval: 3, repeats: true) { _ in
            MainActor.assumeIsolated { PushToTalkDictation.shared.configure() }
        }
    }

    // MARK: Flow

    func begin() {
        guard phase == .idle || isTransient else { return }
        if MeetingRecorder.shared.isRecording || VoiceDictation.shared.isListening {
            show(.notice(L10n.t("dictation.micBusy")), for: 2)
            return
        }
        dismissWork?.cancel()
        target = TextTarget.current()
        set(.recording(since: Date()))
        starting = Task {
            do {
                try await transcriber.start()
                return true
            } catch {
                show(.notice(L10n.t("voice.err.permission")), for: 3)
                return false
            }
        }
    }

    /// Two taps: the same recording, with no key to hold — the band under the
    /// notch shows ✕ and ✓.
    func beginLocked() {
        begin()
        if isRecording { setLocked(true) }
    }

    func end() {
        guard case .recording = phase else { return }
        wasLocked = isLocked
        setLocked(false)
        set(.transcribing)
        Task {
            guard await starting?.value ?? false else { set(.idle); return }
            let heard = await transcriber.finish().trimmingCharacters(in: .whitespacesAndNewlines)
            // Tidied at once; through the user's AI only when it needs a
            // model (a correction said aloud, dictated punctuation), and
            // never for long (DictationPolish).
            let (text, problem) = await DictationPolish.polish(heard)
            deliver(text)
            if case .signInAgain(let engine) = problem { notifySignIn(engine) }
        }
    }

    /// ✕ or Esc: nothing is pasted. A recording that ran a while is still
    /// kept in Dictations — a cancel by mistake must not lose what was said.
    func cancel() {
        guard case .recording(let since) = phase else { return }
        setLocked(false)
        let worthKeeping = Date().timeIntervalSince(since) > 3
        let app = (target?.bundleID, target?.appName)
        Task {
            guard await starting?.value ?? false else { return }
            if worthKeeping {
                let text = await transcriber.finish().trimmingCharacters(in: .whitespacesAndNewlines)
                if !text.isEmpty { TranscriptStore.shared.add(text, appBundleID: app.0, appName: app.1) }
            } else {
                _ = transcriber.stop()
            }
        }
        set(.idle)
    }

    /// A real recording is running (not one the dial kit staged).
    var isLive: Bool { isRecording && starting != nil }

    /// The words, wherever they belong. Also the harness's entry point.
    func deliver(_ text: String) {
        guard !text.isEmpty else {
            show(.nothingHeard, for: 2.5)
            return
        }
        // Asked again now: an Electron app builds its tree only after the
        // first question (TextTarget.exposeTree), at the key press.
        if let before = target, !before.isEditable,
           NSWorkspace.shared.frontmostApplication?.processIdentifier == before.pid {
            target = TextTarget.current()
        }
        TranscriptStore.shared.add(text, appBundleID: target?.bundleID, appName: target?.appName)
        PushToTalkKey.shared.note("deliver app=\(target?.bundleID ?? "-") role=\(target?.role ?? "-") "
            + "editable=\(target?.isEditable ?? false) unknown=\(target?.isUnknown ?? false) "
            + "front=\(NSWorkspace.shared.frontmostApplication?.bundleIdentifier ?? "-")")
        // Otto came to the front meanwhile (the notch opened for a meeting,
        // a click): ⌘V would land in Otto, not where the words belong — the
        // Copy card instead, never a paste into the wrong place.
        let stillInFront = NSWorkspace.shared.frontmostApplication?.processIdentifier == target?.pid
        if let target, target.takesPaste, TextTarget.hasPermission, stillInFront {
            // A long, hands-free dictation: also left on the clipboard, and
            // said so — a paste that found no field must not look like a
            // dictation that vanished (Marcello, 2026-11-24).
            TextTarget.paste(text, keep: wasLocked)
            if wasLocked { show(.notice(L10n.t("dictation.pastedCopied")), for: 2.5) } else { set(.idle) }
        } else {
            show(.ready(text), for: 6)
        }
    }

    /// The AI's sign-in ran out: said once, after the words went in, so
    /// the cleanup does not fail in silence every time.
    private func notifySignIn(_ engine: AIEngine) {
        guard !signInNoticeShown else { return }
        signInNoticeShown = true
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 1_500_000_000)
            guard phase == .idle else { return }
            show(.notice(String(format: L10n.t("ai.signInAgain"), engine.name)), for: 4)
        }
    }
    private var signInNoticeShown = false

    /// "Copy" in the band.
    func copyReady() {
        guard case .ready(let text) = phase else { return }
        TextTarget.copy(text)
        show(.notice(L10n.t("dictation.copied")), for: 1.2)
    }

    func dismiss() {
        dismissWork?.cancel()
        set(.idle)
    }

    // MARK: Phase

    private var isTransient: Bool {
        switch phase {
        case .ready, .notice, .nothingHeard: return true
        default: return false
        }
    }

    private func show(_ phase: Phase, for seconds: TimeInterval) {
        set(phase)
        dismissWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self, self.phase == phase else { return }
            self.set(.idle)
        }
        dismissWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds, execute: work)
    }

    private func setLocked(_ locked: Bool) {
        guard locked != isLocked else { return }
        withAnimation(Motion.contentHug) { isLocked = locked }
        PushToTalkKey.shared.isLocked = locked
        NotchPresence.shared.recompute()
    }

    private func set(_ next: Phase) {
        let wasReady = isReady
        withAnimation(Motion.contentHug) { phase = next }
        NotchPresence.shared.recompute()
        // "Copy" lives in the OPEN notch — the closed one lets every click
        // through to the app under it — as a compact card, like the
        // notetaker offer.
        if isReady, !wasReady { NotchController.shared.triggerExpand() }
        if wasReady, !isReady { NotchController.shared.forceCollapse() }
    }

    /// The transcript waiting for Copy, if any.
    var readyText: String? { if case .ready(let text) = phase { return text }; return nil }
    var isReady: Bool { readyText != nil }

    /// ⏎ copies, Esc dismisses, while the card is up.
    func handleReadyKey(keyCode: UInt16) -> Bool {
        guard isReady else { return false }
        switch keyCode {
        case 36, 76: copyReady()
        case 53: dismiss()
        default: return false
        }
        return true
    }

    #if DEBUG || OTTO_LAB
    /// The dial kit's staged phases, without a microphone.
    func stage(_ phase: Phase, locked: Bool = false) {
        dismissWork?.cancel()
        starting = nil
        set(phase)
        setLocked(locked)
    }

    /// The harness: as if the key were released with `text` heard, into the
    /// app in front right now.
    func simulate(_ text: String) {
        target = TextTarget.current()
        deliver(text)
    }
    #endif
}

/// The open notch's card when a dictation had nowhere to go: the words, and
/// Copy. Compact, like the notetaker offer (NotchContainerMetrics.offer*).
struct DictationReadyCard: View {
    let text: String
    @ObservedObject private var dictation = PushToTalkDictation.shared
    @Environment(\.dsPalette) private var palette

    var body: some View {
        HStack(spacing: DSSpace.l) {
            VStack(alignment: .leading, spacing: DSSpace.xxs) {
                Text(L10n.t("dictation.ready"))
                    .font(DSType.label)
                    .foregroundStyle(palette.textPrimary)
                Text(text)
                    .font(DSType.meta)
                    .foregroundStyle(palette.textSecondary)
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
            Spacer(minLength: DSSpace.m)
            PrimaryActionButton(title: L10n.t("dictation.dismiss"), variant: .ghost, size: .xs) {
                dictation.dismiss()
            }
            .ottoTooltip(L10n.t("dictation.dismiss"), shortcut: "esc")
            // The copy glyph says what it does; ⏎ lives in the tooltip
            // (Marcello, 2026-11-16).
            Button { dictation.copyReady() } label: {
                HStack(spacing: DSSpace.xs) {
                    DockIcon(.duplicate, size: 13)
                    Text(L10n.t("dictation.copy")).lineLimit(1)
                }
            }
            .buttonStyle(DSButtonStyle(variant: .primary, size: .xs))
            .ottoTooltip(L10n.t("dictation.copy"), shortcut: "\u{23CE}")
            .fixedSize()
        }
        .dsInspect("Dictation ready", "offer card")
    }
}
