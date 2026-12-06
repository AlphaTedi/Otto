#if DEBUG || OTTO_LAB
import AppKit
import SwiftUI
#if canImport(FoundationModels)
import FoundationModels
#endif

// MARK: - Dial kit: every AI-powers screen on demand (EXPERIMENT ONLY)
//
// A small floating panel in the bottom-right corner of the screen that stages
// each new state of the AI branch — listening, proposals, the call offer,
// recording, the summary — without a microphone, a call or a model, so each
// one can be looked at and commented on.
//
// NOT FOR MAIN. Debug and Otto Lab only, and when the branch is merged this
// folder (Otto/DialKit) and its one line in AppDelegate are left out
// (docs/AI_PLAN.md).

@MainActor
final class DialKit {
    static let shared = DialKit()
    private(set) var panel: NSPanel?

    /// Shown and hidden from Otto Lab's toolbar (States).
    var isVisible: Bool { panel?.isVisible == true }

    func toggle() {
        if isVisible { panel?.orderOut(nil) } else { show() }
    }

    /// Opens the states panel (Otto Lab's toolbar: States).
    func show() { present() }

    /// The harness's `otto.dialkit` commands, listened for from launch so the
    /// panel need not be open (Otto Lab's toolbar starts it).
    func listen() {
        listenForDebugCommands()
    }

    private func present() {
        guard panel == nil else { panel?.orderFrontRegardless(); return }
        let size = NSSize(width: 300, height: 560)
        let panel = NSPanel(contentRect: NSRect(origin: .zero, size: size),
                            styleMask: [.titled, .closable, .resizable, .nonactivatingPanel, .fullSizeContentView],
                            backing: .buffered, defer: false)
        panel.title = "Otto · AI dial kit"
        panel.titlebarAppearsTransparent = true
        panel.level = .statusBar
        panel.isFloatingPanel = true
        panel.becomesKeyOnlyIfNeeded = true
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.isMovableByWindowBackground = true
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        panel.contentView = NSHostingView(rootView: DialKitView().environment(\.dsInspectSilenced, true))
        if let screen = NSScreen.main {
            let visible = screen.visibleFrame
            panel.setFrameOrigin(NSPoint(x: visible.maxX - size.width - 20, y: visible.minY + 20))
        }
        panel.orderFrontRegardless()
        self.panel = panel
    }

    /// `otto.dialkit` notifications, for the headless harness: a state's raw
    /// value stages it, "snap <path>" writes the panel to a PNG.
    private func listenForDebugCommands() {
        DistributedNotificationCenter.default().addObserver(forName: Notification.Name("otto.dialkit"),
                                                            object: nil, queue: .main) { note in
            let command = note.object as? String ?? ""
            MainActor.assumeIsolated {
                if command.hasPrefix("snap "), let view = DialKit.shared.panel?.contentView {
                    let path = String(command.dropFirst(5))
                    if let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) {
                        view.cacheDisplay(in: view.bounds, to: rep)
                        try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))
                    }
                } else if command.hasPrefix("snap-window "), let view = NSApp.windows.first(where: {
                    $0.isVisible && $0.windowController is OnboardingWindowController
                })?.contentView {
                    // The onboarding window, for the AI connect states.
                    let path = String(command.dropFirst("snap-window ".count))
                    if let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) {
                        view.cacheDisplay(in: view.bounds, to: rep)
                        try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))
                    }
                } else if command.hasPrefix("voice-file ") {
                    // The transcriber fed from a file; the result lands in
                    // /tmp/otto-dialkit.txt.
                    let url = URL(fileURLWithPath: String(command.dropFirst("voice-file ".count)))
                    Task { @MainActor in
                        let result = await VoiceDictation.shared.transcriber.transcribeFile(url)
                        let line = "voice-file \(url.lastPathComponent): \(result)\n"
                        if let handle = FileHandle(forWritingAtPath: "/tmp/otto-dialkit.txt") {
                            handle.seekToEndOfFile(); handle.write(Data(line.utf8)); try? handle.close()
                        } else {
                            try? line.write(toFile: "/tmp/otto-dialkit.txt", atomically: true, encoding: .utf8)
                        }
                    }
                } else if command.hasPrefix("lab ") {
                    LabTools.shared.debug(command)
                } else if command == "ptt-status" {
                    let line = "listen=\(PushToTalkKey.hasPermission) ax=\(TextTarget.hasPermission) "
                        + "tap=\(PushToTalkKey.shared.isRunning) key=\(AppState.shared.settings.dictationKey) "
                        + "enabled=\(AppState.shared.settings.dictationEnabled) ai=\(AIExperiment.isOn) "
                        + "phase=\(PushToTalkDictation.shared.phase) "
                        + "globePress=\(GlobeKeyConflict.globePress) globeTwice=\(GlobeKeyConflict.dictationDoubleTap) "
                        + "intercepting=\(PushToTalkKey.shared.isIntercepting) fnEvents=\(PushToTalkKey.shared.fnEvents) "
                        + TextTarget.probe() + "\n"
                    try? line.write(toFile: "/tmp/otto-ptt.txt", atomically: true, encoding: .utf8)
                    try? PushToTalkKey.shared.trace.joined(separator: "\n")
                        .write(toFile: "/tmp/otto-ptt-log.txt", atomically: true, encoding: .utf8)
                } else if command.hasPrefix("grants ") {
                    // A pretend Mac for the permission screens:
                    // "grants none|asked|mic|done|real".
                    switch command.dropFirst("grants ".count) {
                    case "none": VoiceGrant.labGranted = [:]; VoiceGrant.labAsked = []
                    case "asked": VoiceGrant.labGranted = [.microphone: true]; VoiceGrant.labAsked = [.microphone, .accessibility]
                    case "mic": VoiceGrant.labGranted = [.microphone: true]; VoiceGrant.labAsked = [.microphone]
                    case "done": VoiceGrant.labGranted = [.microphone: true, .accessibility: true]; VoiceGrant.labAsked = Set(VoiceGrant.allCases)
                    default: VoiceGrant.labGranted = nil; VoiceGrant.labAsked = nil
                    }
                    FeatureTour.shared.objectWillChange.send()
                } else if command.hasPrefix("snap-guide ") {
                    // The Accessibility guide's card, rendered off screen:
                    // "snap-guide <png> [done]".
                    let parts = command.split(separator: " ")
                    let view = NSHostingView(rootView: AccessibilityGuideCard(granted: parts.count > 2) {}
                        .environment(\.colorScheme, .dark))
                    view.frame = NSRect(origin: .zero, size: view.fittingSize)
                    view.appearance = NSAppearance(named: .darkAqua)
                    if let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) {
                        view.cacheDisplay(in: view.bounds, to: rep)
                        try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: String(parts[1])))
                    }
                } else if command == "close-ob" {
                    NSApp.windows.first { $0.windowController is OnboardingWindowController }?.close()
                } else if command == "show-ob-perms" {
                    OnboardingWindowController.labShow(at: .permissions)
                } else if command == "show-tour-perms" {
                    FeatureTour.shared.labShowPermissions()
                } else if command == "relaunch-test" {
                    // The update fallback's quit-and-reopen, on Otto Lab itself.
                    let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String
                    UpdateController.spawnRelauncher(app: Bundle.main.bundleURL, build: build)
                    NSApp.terminate(nil)
                } else if command.hasPrefix("ondevice ") {
                    // Apple's on-device model on a dictation, plain text, timed.
                    let text = String(command.dropFirst("ondevice ".count))
                    Task.detached {
                        var line = "unavailable"
                        #if canImport(FoundationModels)
                        if #available(macOS 26.0, *) {
                            let start = Date()
                            let session = LanguageModelSession(instructions: DictationPolish.instructions)
                            do {
                                let r = try await session.respond(to: "Dictation:\n<<<\n\(text)\n>>>")
                                line = String(format: "%.2fs: ", Date().timeIntervalSince(start)) + r.content
                            } catch { line = "error: \(error)" }
                        }
                        #endif
                        let out = line.replacingOccurrences(of: "\n", with: " ⏎ ") + "\n"
                        if let h = FileHandle(forWritingAtPath: "/tmp/otto-ondevice.txt") { h.seekToEndOfFile(); h.write(Data(out.utf8)); try? h.close() }
                        else { try? out.write(toFile: "/tmp/otto-ondevice.txt", atomically: true, encoding: .utf8) }
                    }
                } else if command.hasPrefix("polish-bench") {
                    // Claude Code variants for the dictation cleanup, timed;
                    // /tmp/otto-polish-bench.txt.
                    Task.detached {
                        guard let path = EngineLocator.locate(.claude) else { return }
                        let text = "allora ehm devo devo chiamare il dentista domani anzi no venerdì e poi cioè mandare le slide a Marco virgola e controllare il pull request su git hub"
                        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("otto-bench", isDirectory: true)
                        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                        let common = ["-p", "--model", "haiku", "--tools", "", "--strict-mcp-config",
                                      "--disable-slash-commands", "--no-session-persistence"]
                        let schema = "{\"type\":\"object\",\"additionalProperties\":false,\"required\":[\"text\"],\"properties\":{\"text\":{\"type\":\"string\"}}}"
                        let sys = DictationPolish.instructions
                        let variants: [(String, [String])] = [
                            ("A now: append+schema", common + ["--output-format", "json", "--append-system-prompt", sys, "--json-schema", schema]),
                            ("B system, no schema", common + ["--output-format", "json", "--system-prompt", sys]),
                            ("C B + no settings", common + ["--output-format", "json", "--system-prompt", sys, "--setting-sources", ""]),
                            ("D C + text out", common + ["--output-format", "text", "--system-prompt", sys, "--setting-sources", ""]),
                        ]
                        var lines: [String] = []
                        for round in 1...2 {
                            for (label, args) in variants {
                                let start = Date()
                                let r = await ProcessRunner.run(path, args, stdin: "Dictation:\n<<<\n\(text)\n>>>", directory: folder, timeout: 40)
                                let took = String(format: "%.2f", Date().timeIntervalSince(start))
                                let out: String = {
                                    guard let d = r.stdout.data(using: .utf8),
                                          let j = try? JSONSerialization.jsonObject(with: d) as? [String: Any] else { return String(r.stdout.prefix(160)) + " ERR " + String(r.stderr.prefix(200)) }
                                    return "api=\(j["duration_api_ms"] ?? "-") result=\(String(describing: j["result"] ?? j["structured_output"] ?? "-").prefix(140))"
                                }().replacingOccurrences(of: "\n", with: " ")
                                lines.append("r\(round) \(label): \(took)s status=\(r.status) | \(out)")
                            }
                        }
                        try? lines.joined(separator: "\n").write(toFile: "/tmp/otto-polish-bench.txt", atomically: true, encoding: .utf8)
                    }
                } else if command.hasPrefix("polish ") {
                    // The dictation cleanup on a sentence; result and time in
                    // /tmp/otto-polish.txt.
                    let text = String(command.dropFirst("polish ".count))
                    Task { @MainActor in
                        let start = Date()
                        let out = await DictationPolish.polish(text)
                        let line = "\(String(format: "%.2f", Date().timeIntervalSince(start)))s model=\(DictationPolish.needsModel(text)): \(out.text)\n"
                        if let handle = FileHandle(forWritingAtPath: "/tmp/otto-polish.txt") {
                            handle.seekToEndOfFile(); handle.write(Data(line.utf8)); try? handle.close()
                        } else { try? line.write(toFile: "/tmp/otto-polish.txt", atomically: true, encoding: .utf8) }
                    }
                } else if command.hasPrefix("open-perf") {
                    if #available(macOS 14.0, *) {
                        OpenPerfProbe.shared.run(String(command.dropFirst("open-perf".count)).trimmingCharacters(in: .whitespaces))
                    }
                } else if command == "call-status" {
                    let call = CallDetector.activeCall()
                    let line = "ai=\(AIExperiment.isOn) recording=\(MeetingRecorder.shared.isRecording) "
                        + "active=\(call.map { "\($0.appName) \($0.bundleID)" } ?? "-") "
                        + "offer=\(MeetingRecorder.shared.offer?.appName ?? "-") " + CallDetector.shared.debugState + "\n"
                    try? line.write(toFile: "/tmp/otto-call.txt", atomically: true, encoding: .utf8)
                } else if command.hasPrefix("stretch ") {
                    // The open notch pulled down (1) or back (0), as ⌥⌘↓ / ⌥⌘↑.
                    NotchStretch.shared.set(stretched: command.hasSuffix("1"))
                } else if command == "transcript" {
                    NotificationCenter.default.post(name: MeetingAIBlock.labOpenTranscript, object: nil)
                } else if command == "ptt-end" {
                    PushToTalkDictation.shared.end()
                } else if command == "ptt-doubletap" {
                    PushToTalkKey.shared.simulateDoubleTap()
                } else if command.hasPrefix("ptt-text ") {
                    // As if the key were released having heard this text.
                    PushToTalkDictation.shared.simulate(String(command.dropFirst("ptt-text ".count)))
                } else if command == "tour-next" {
                    FeatureTour.shared.next()
                } else if command == "reset" {
                    DialStager.reset(collapse: true)
                } else if let state = DialState(rawValue: command) {
                    DialStager.stage(state)
                }
            }
        }
    }
}

/// The states, in the order a person meets them.
enum DialState: String, CaseIterable, Identifiable {
    case micRest, listening, finishing, listeningError, dictationNoAI, sorting, proposals, sortFailed
    case offer, recordingNote, recordingClosed, recordingMicOnly, transcribingClosed, summarizing, finished, summaryFailed
    case settings
    case pttRecording, pttLocked, pttLockedOpen, pttTranscribing, pttReady, pttNotice, pttSettings
    case voiceDictations, voiceMeetings, voiceEmpty
    case meetingAmbient, meetingAmbientNoLink, meetingCard, meetingAlert, meetingAlertZoom,
         meetingAlertTeams, meetingAlertNoLink, meetingNow, meetingClear
    case aiTourPickNone, aiTourPickSome, aiTourSignIn, aiTourWaiting, aiTourConnected,
         aiOnboardingPick, aiOnboardingNone, aiOnboardingSignIn, aiOnboardingConnected
    case featureTour, updateAvailable, updateFeatured, updateDownloading, updateProgress, updateInstalling

    var id: String { rawValue }

    var group: String {
        switch self {
        case .micRest, .listening, .finishing, .listeningError, .dictationNoAI, .sorting, .proposals, .sortFailed:
            return "Talk to Otto"
        case .offer, .recordingNote, .recordingClosed, .recordingMicOnly, .transcribingClosed, .summarizing, .finished, .summaryFailed:
            return "Meeting notetaker"
        case .meetingAmbient, .meetingAmbientNoLink, .meetingCard, .meetingAlert, .meetingAlertZoom,
             .meetingAlertTeams, .meetingAlertNoLink, .meetingNow, .meetingClear:
            return "Meetings"
        case .settings:
            return "Connection"
        case .aiTourPickNone, .aiTourPickSome, .aiTourSignIn, .aiTourWaiting, .aiTourConnected,
             .aiOnboardingPick, .aiOnboardingNone, .aiOnboardingSignIn, .aiOnboardingConnected:
            return "AI connect"
        case .pttRecording, .pttLocked, .pttLockedOpen, .pttTranscribing, .pttReady, .pttNotice, .pttSettings,
             .voiceDictations, .voiceMeetings, .voiceEmpty:
            return "Dictation"
        case .featureTour, .updateAvailable, .updateFeatured, .updateDownloading, .updateProgress, .updateInstalling:
            return "Updates"
        }
    }

    var title: String {
        switch self {
        case .micRest: return "First row with the mic"
        case .listening: return "Recording: ✕, waveform, ■"
        case .finishing: return "Stopped: transcribing…"
        case .listeningError: return "Listening failed (permission)"
        case .dictationNoAI: return "No AI: words land in the row"
        case .sorting: return "Text in the row, finding to-dos…"
        case .proposals: return "Row + suggestions in one box"
        case .sortFailed: return "Sorting failed (sign in again)"
        case .offer: return "Call detected: the offer"
        case .recordingNote: return "Recording, in the meeting note"
        case .recordingClosed: return "Recording, notch closed"
        case .recordingMicOnly: return "Recording, microphone only"
        case .transcribingClosed: return "Transcribing, notch closed"
        case .summarizing: return "Writing the summary…"
        case .finished: return "Finished: summary with its to-dos, transcript"
        case .summaryFailed: return "Summary failed"
        case .settings: return "Settings › AI"
        case .updateAvailable: return "Update available: Dismiss / Update"
        case .pttRecording: return "Hold to talk: recording (notch closed)"
        case .pttLocked: return "Double-tap: locked recording, ✕ and ✓"
        case .pttLockedOpen: return "Locked recording, notch opened: the pill"
        case .meetingAmbient: return "Closed: Meet in 12′ (countdown)"
        case .meetingAmbientNoLink: return "Closed: meeting in 12′, no link"
        case .meetingCard: return "Open: the meeting card drops out"
        case .meetingAlert: return "Alert opens by itself (Meet, in 1′)"
        case .meetingAlertZoom: return "Alert: Zoom"
        case .meetingAlertTeams: return "Alert: Teams"
        case .meetingAlertNoLink: return "Alert: no link (room)"
        case .meetingNow: return "Alert: started 20 s ago"
        case .meetingClear: return "No meetings (clear the fakes)"
        case .pttTranscribing: return "Released: transcribing"
        case .pttReady: return "Nowhere to paste: Copy card"
        case .pttNotice: return "Notice in the band (nothing heard)"
        case .pttSettings: return "Settings › AI › Dictation"
        case .voiceDictations: return "Voice page: Dictations"
        case .voiceMeetings: return "Voice page: Meetings"
        case .voiceEmpty: return "Voice page: no dictations yet"
        case .featureTour: return "Feature carousel (what's new)"
        case .aiTourPickNone: return "What's new › Neither on this Mac"
        case .aiTourPickSome: return "What's new › Pick (Claude installed, ChatGPT signed in)"
        case .aiTourSignIn: return "What's new › Sign in to Claude"
        case .aiTourWaiting: return "What's new › Signing in… (connects in 3 s)"
        case .aiTourConnected: return "What's new › Claude is connected (morph)"
        case .aiOnboardingPick: return "Onboarding › Pick (only Claude installed)"
        case .aiOnboardingNone: return "Onboarding › Neither on this Mac"
        case .aiOnboardingSignIn: return "Onboarding › Sign in (connects in 3 s)"
        case .aiOnboardingConnected: return "Onboarding › Connected"
        case .updateFeatured: return "Featured release: media banner"
        case .updateDownloading: return "Downloading (size unknown)"
        case .updateProgress: return "Downloading, 60 %"
        case .updateInstalling: return "Installing, Otto will restart"
        }
    }
}

private struct DialKitView: View {
    @State private var current: DialState?
    @Environment(\.dsPalette) private var palette

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: DSSpace.xxl) {
                ForEach(["Talk to Otto", "Meetings", "Meeting notetaker", "Dictation", "Connection", "AI connect", "Updates"], id: \.self) { group in
                    VStack(alignment: .leading, spacing: DSSpace.xxs) {
                        DSSectionLabel(text: group)
                            .padding(.horizontal, DSSpace.m)
                            .padding(.bottom, DSSpace.xs)
                        ForEach(DialState.allCases.filter { $0.group == group }) { state in
                            row(state)
                        }
                    }
                }
                PrimaryActionButton(title: "Reset everything", variant: .outline, size: .xs) {
                    current = nil
                    DialStager.reset(collapse: true)
                }
                Text("Staged with sample data. Real actions (⏎ on proposals, Stop) run for real.")
                    .font(DSType.caption)
                    .foregroundStyle(palette.textTertiary)
                    .padding(.horizontal, DSSpace.m)
            }
            .padding(DSSpace.xl)
        }
        .ottoSurface(.container)
        .darkGroundSurface()
        // The notch's own ground, so the panel reads like the notch it drives.
        .background(Color.black)
        .frame(minWidth: 280, minHeight: 300)
    }

    private func row(_ state: DialState) -> some View {
        let isOn = current == state
        return Button {
            current = state
            DialStager.stage(state)
        } label: {
            HStack(spacing: DSSpace.m) {
                Circle().fill(isOn ? DSColor.recording : palette.hairline)
                    .frame(width: DSSpace.s, height: DSSpace.s)
                Text(state.title)
                    .font(DSType.body)
                    .foregroundStyle(isOn ? palette.textPrimary : palette.textSecondary)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, DSSpace.m)
            .frame(minHeight: DSSize.control)
            .dsRowBackground(hover: false, focused: isOn)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

/// Puts the app into each state with sample data.
@MainActor
enum DialStager {
    static func stage(_ state: DialState) {
        UserDefaults.standard.set(true, forKey: AIExperiment.key)
        reset(collapse: false)
        let notch = NotchController.shared
        // Clearing the last state can let the notch's auto-close slip in
        // after the new one opened it: ask again a beat later.
        if ![.recordingClosed, .transcribingClosed, .settings, .pttRecording, .pttLocked, .pttTranscribing,
             .meetingAmbient, .meetingAmbientNoLink, .meetingCard, .meetingAlert, .meetingAlertZoom,
             .meetingAlertTeams, .meetingAlertNoLink, .meetingNow, .meetingClear,
             .pttNotice, .pttSettings,
             .aiOnboardingPick, .aiOnboardingNone, .aiOnboardingSignIn, .aiOnboardingConnected].contains(state) {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { NotchController.shared.triggerExpand() }
        }
        switch state {
        case .micRest:
            toBrowsing()
            notch.triggerExpand()
        case .listening:
            toBrowsing()
            notch.triggerExpand()
            VoiceDictation.shared.stage(listening: true)
        case .finishing:
            toBrowsing()
            notch.triggerExpand()
            VoiceDictation.shared.stage(listening: false, finishing: true)
        case .listeningError:
            toBrowsing()
            notch.triggerExpand()
            VoiceDictation.shared.stage(listening: false, error: L10n.t("voice.err.permission"))
        case .dictationNoAI:
            toBrowsing()
            notch.triggerExpand()
            TodoStore.shared.draftTitle = "domani chiamare il dentista e comprare latte e uova"
            TodoStore.shared.draftWantsFocus = true
        case .sorting:
            toBrowsing()
            notch.triggerExpand()
            AIProposals.shared.stage(.working)
            // After the row has settled from the previous state.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) {
                TodoStore.shared.draftTitle = "Allora, domani devo chiamare il dentista, poi comprare latte e uova, e venerdì mandare le slide ad Anna"
            }
        case .proposals:
            toBrowsing()
            notch.triggerExpand()
            AIProposals.shared.stage(.ready, items: sampleTodos(), excluded: 2)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) {
                TodoStore.shared.draftTitle = "Allora, domani devo chiamare il dentista, poi comprare latte e uova, e venerdì mandare le slide ad Anna"
            }
        case .sortFailed:
            toBrowsing()
            notch.triggerExpand()
            AIProposals.shared.stage(.failed(String(format: L10n.t("ai.signInAgain"), "Claude Code")))
        case .offer:
            toBrowsing()
            MeetingRecorder.shared.offer(CallDetector.Call(bundleID: "company.thebrowser.browser", appName: "Arc"))
        case .recordingNote, .recordingMicOnly:
            guard let note = openDemoMeeting(fresh: true) else { return }
            MeetingRecorder.shared.stage(recording: note, live: sampleLive, hearsOthers: state == .recordingNote)
        case .recordingClosed:
            guard let note = openDemoMeeting(fresh: true) else { return }
            MeetingRecorder.shared.stage(recording: note, live: sampleLive)
            notch.forceCollapse()
        case .transcribingClosed:
            MeetingRecorder.shared.stage(recording: nil, wrappingUp: true)
            notch.forceCollapse()
        case .summarizing:
            guard let note = openDemoMeeting(fresh: true) else { return }
            MeetingRecorder.shared.stageLastNote(note)
            MeetingRecorder.shared.stage(recording: nil, summarizing: true)
            MeetingRecorder.shared.stageLastNote(note)
        case .finished:
            guard let note = openDemoMeeting() else { return }
            if NotesStore.shared.note(id: note)?.transcript == nil {
                NotesStore.shared.appendTranscript(sampleTranscript, to: note, startedAt: Date().addingTimeInterval(-1800))
            }
            NotesStore.shared.prependDigest(sampleDigest, to: note)
            // The to-dos go straight into the note's summary (2026-11-26);
            // the demo's earlier ones go first, so staging again files them once.
            for item in TodoStore.shared.items where item.meetingNoteID == note { TodoStore.shared.delete(item.id) }
            AIProposals.shared.adopt(sampleDigest.actions, meetingNote: note)
        case .summaryFailed:
            guard let note = openDemoMeeting(fresh: true) else { return }
            MeetingRecorder.shared.stage(recording: nil, error: String(format: L10n.t("ai.failed"), "Claude Code"))
            MeetingRecorder.shared.stageLastNote(note)
        case .settings:
            AppState.shared.pendingSettingsSection = .ai
            SettingsWindowController.show()
        case .pttRecording, .pttTranscribing, .pttNotice:
            toBrowsing()
            notch.forceCollapse()
            PushToTalkDictation.shared.stage(state == .pttRecording ? .recording(since: Date())
                : state == .pttTranscribing ? .transcribing : .nothingHeard)
        case .pttLocked:
            toBrowsing()
            notch.forceCollapse()
            PushToTalkDictation.shared.stage(.recording(since: Date()), locked: true)
        // Meetings: fakes from the Meeting Lab (CalendarStore.labSchedule),
        // in memory only, through the real path — the countdown, the card,
        // the alert opening by itself. Run one again to replay it.
        case .meetingAmbient, .meetingAmbientNoLink:
            toBrowsing()
            notch.forceCollapse()
            CalendarStore.shared.labSchedule(title: "Design sync", inSeconds: 12 * 60,
                                             link: state == .meetingAmbient ? .meet : .none, replacing: true)
            // The countdown is recomputed on its own clock; ask now, once the
            // fake meeting is in, not a minute from now with a stale "now".
            for delay in [0.5, 2.5] {
                DispatchQueue.main.asyncAfter(deadline: .now() + delay) { NotchPresence.shared.recompute() }
            }
        case .meetingCard:
            toBrowsing()
            notch.forceCollapse()
            CalendarStore.shared.labSchedule(title: "Design sync", inSeconds: 12 * 60, replacing: true)
            // Closed first, so the card is seen coming out of the notch.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { NotchController.shared.triggerExpand() }
        case .meetingAlert, .meetingAlertZoom, .meetingAlertTeams, .meetingAlertNoLink, .meetingNow:
            toBrowsing()
            notch.forceCollapse()
            let link: CalendarStore.LabLink = state == .meetingAlertZoom ? .zoom
                : state == .meetingAlertTeams ? .teams : state == .meetingAlertNoLink ? .none : .meet
            CalendarStore.shared.labSchedule(title: state == .meetingNow ? "Weekly standup" : "Design sync",
                                             inSeconds: state == .meetingNow ? -20 : 60,
                                             link: link, replacing: true)
        case .meetingClear:
            toBrowsing()
            notch.forceCollapse()
        case .pttLockedOpen:
            toBrowsing()
            PushToTalkDictation.shared.stage(.recording(since: Date()), locked: true)
            notch.triggerExpand()
        case .pttReady:
            toBrowsing()
            PushToTalkDictation.shared.stage(.ready("Can you move the design review to Thursday afternoon? Friday doesn't work for Anna."))
        case .pttSettings:
            AppState.shared.pendingSettingsSection = .ai
            SettingsWindowController.show()
        case .voiceDictations, .voiceEmpty:
            TranscriptStore.shared.stage(samples: state == .voiceDictations)
            VoiceSpace.shared.open(tab: .dictations)
            VoiceSpace.shared.stage(tab: .dictations, selection: state == .voiceDictations ? 1 : nil)
        case .voiceMeetings:
            _ = openDemoMeeting()
            NotesStore.shared.closeNote()
            VoiceSpace.shared.open(tab: .meetings)
        case .featureTour:
            toBrowsing()
            FeatureTour.shared.present(.aiPowers)
        case .aiTourPickNone, .aiTourPickSome, .aiTourSignIn, .aiTourWaiting, .aiTourConnected:
            toBrowsing()
            let flow = AIConnectFlow.shared
            switch state {
            case .aiTourPickNone: pretendMac(claude: .missing, codex: .missing)
            case .aiTourPickSome: pretendMac(claude: .installed, codex: .signedIn)
            case .aiTourConnected: pretendMac(claude: .signedIn, codex: .missing)
            default: pretendMac(claude: .installed, codex: .missing)
            }
            FeatureTour.shared.labShowConnect()
            switch state {
            case .aiTourSignIn: flow.labStage(.connect, picked: .claude)
            case .aiTourWaiting:
                flow.labStage(.connect, picked: .claude)
                flow.signIn()
            case .aiTourConnected: flow.labStage(.connected, picked: .claude)
            default: break
            }
        case .aiOnboardingPick, .aiOnboardingNone, .aiOnboardingSignIn, .aiOnboardingConnected:
            let flow = AIConnectFlow.shared
            switch state {
            case .aiOnboardingPick: pretendMac(claude: .installed, codex: .missing)
            case .aiOnboardingNone: pretendMac(claude: .missing, codex: .missing)
            case .aiOnboardingConnected: pretendMac(claude: .missing, codex: .signedIn)
            default: pretendMac(claude: .missing, codex: .installed)
            }
            OnboardingWindowController.labShow(at: .ai)
            switch state {
            case .aiOnboardingSignIn:
                flow.labStage(.connect, picked: .codex)
                flow.signIn()
            case .aiOnboardingConnected: flow.labStage(.connected, picked: .codex)
            default: break
            }
        case .updateAvailable, .updateFeatured, .updateDownloading, .updateProgress, .updateInstalling:
            toBrowsing()
            notch.triggerExpand()
            let phase: UpdateController.Phase = switch state {
            case .updateDownloading: .downloading(progress: nil)
            case .updateProgress: .downloading(progress: 0.6)
            case .updateInstalling: .installing
            default: .available(version: "1.6")
            }
            UpdateController.shared.stage(phase, featured: state == .updateFeatured
                ? .init(title: "New AI features with Otto", subtitle: "Record meetings, take notes and more")
                : nil)
        }
    }

    static func reset(collapse: Bool) {
        VoiceDictation.shared.stage(listening: false)
        TodoStore.shared.draftTitle = ""
        AIProposals.shared.stage(.idle, engine: nil)
        MeetingRecorder.shared.stage(recording: nil)
        MeetingRecorder.shared.stageLastNote(nil)
        MeetingRecorder.shared.withdrawOffer()
        UpdateController.shared.stage(.idle)
        if FeatureTour.shared.isPresented { FeatureTour.shared.close() }
        // Never a real dictation in progress: staging over it lost the words
        // (Marcello, 2026-11-29).
        if !PushToTalkDictation.shared.isLive { PushToTalkDictation.shared.stage(.idle) }
        if CalendarStore.shared.labHasMeetings { CalendarStore.shared.labClear() }
        AIConnection.shared.labStage(nil)
        if collapse { NotchController.shared.forceCollapse() }
    }

    /// The AI connect states' pretend Mac: each engine missing, installed
    /// (signed out) or signed in — the real CLIs are not asked.
    private static func pretendMac(claude: AIConnectFlow.Availability, codex: AIConnectFlow.Availability) {
        func status(_ engine: AIEngine, _ availability: AIConnectFlow.Availability) -> EngineStatus {
            var status = EngineStatus(engine: engine)
            guard availability != .missing else { return status }
            status.path = "/pretend/\(engine.rawValue)"
            status.version = engine == .claude ? "2.1.4" : "0.63.0"
            status.signedIn = availability == .signedIn
            status.account = availability == .signedIn ? (engine == .claude ? "Pro" : "ChatGPT") : nil
            return status
        }
        AIConnection.shared.labStage([.claude: status(.claude, claude), .codex: status(.codex, codex)])
    }

    private static func toBrowsing() {
        if NotesStore.shared.openNoteID != nil { NotesStore.shared.closeNote() }
        TodoStore.shared.setMode(.browsing)
    }

    /// One meeting note kept for the dial kit, opened in the notch.
    /// `fresh`: the note as it is before a recording — no summary, no transcript.
    private static func openDemoMeeting(fresh: Bool = false) -> UUID? {
        let now = Date()
        let title = "Dial kit · Lancio v2"
        let meeting = DetectedMeeting(id: "dialkit-demo", title: title, start: now.addingTimeInterval(-1800),
                                      end: now.addingTimeInterval(1800), attendees: ["Giulia", "Marco"],
                                      organizer: nil, attendeeEmails: [], location: nil, videoURL: nil,
                                      platform: "Google Meet", isAllDay: false, calendarLabel: "Dial kit")
        if let existing = NotesStore.shared.notes.first(where: { $0.meetingContext?.title == title }) {
            NotesStore.shared.open(existing.id)
            TodoStore.shared.setMode(.calendar)
        } else {
            NotesStore.shared.openMeetingContext(meeting)
        }
        NotchController.shared.triggerExpand()
        let id = NotesStore.shared.ensureMeetingNote()?.id
        if fresh, let id { NotesStore.shared.clearMeetingAI(id) }
        return id
    }

    private static func sampleTodos() -> [ProposedTodo] {
        let store = TodoStore.shared
        let sections = store.visibleCollections.filter { !$0.isSystemToday }
        func section(_ index: Int) -> UUID? { sections.isEmpty ? nil : sections[index % sections.count].id }
        let day = { (offset: Int) in Calendar.current.date(byAdding: .day, value: offset, to: Calendar.current.startOfDay(for: Date())) }
        return [
            ProposedTodo(title: "Chiamare il dentista", collectionID: section(1), dueDate: day(1), steps: []),
            ProposedTodo(title: "Comprare latte e uova", collectionID: section(0), dueDate: nil, steps: []),
            ProposedTodo(title: "Mandare le slide ad Anna", collectionID: section(2), dueDate: day(4),
                         steps: ["Rivedere i numeri", "Esportare in PDF"]),
            ProposedTodo(title: "Sistemare il rubinetto del bagno", collectionID: section(3), dueDate: nil, steps: []),
        ]
    }

    private static let sampleLive = "[00:41] Altri: La pagina dei prezzi la finisce Giulia entro mercoledì.\n[00:52] Io: Ok, io preparo le slide per gli investitori."

    private static let sampleTranscript = """
    [00:05] Io: Allora, ripartiamo dal lancio della versione due. Siamo pronti per giovedì?
    [00:12] Altri: Quasi, manca la pagina dei prezzi. Giulia la finisce entro mercoledì.
    [00:25] Io: Ok, io preparo le slide per gli investitori e le mando a Marco venerdì.
    [00:40] Altri: Decidiamo di rimandare la versione mobile a gennaio, non ce la facciamo.
    [00:55] Io: D'accordo. Ricordami anche di prenotare la sala per la demo.
    """

    private static var sampleDigest: MeetingDigest {
        let day = { (offset: Int) in Calendar.current.date(byAdding: .day, value: offset, to: Calendar.current.startOfDay(for: Date())) }
        return MeetingDigest(
            summary: "Il lancio della v2 resta fissato per giovedì: manca solo la pagina dei prezzi, che Giulia chiude entro mercoledì. La versione mobile slitta a gennaio.",
            decisions: ["Rimandare la versione mobile a gennaio"],
            actions: [
                ProposedTodo(title: "Completare la pagina dei prezzi (Giulia)", collectionID: nil, dueDate: day(2), steps: [],
                             quote: "Giulia la finisce entro mercoledì"),
                ProposedTodo(title: "Preparare le slide per gli investitori e mandarle a Marco", collectionID: nil,
                             dueDate: day(4), steps: [], quote: "io preparo le slide per gli investitori"),
                ProposedTodo(title: "Prenotare la sala per la demo", collectionID: nil, dueDate: nil, steps: [],
                             quote: "prenotare la sala per la demo"),
            ])
    }
}
#endif
