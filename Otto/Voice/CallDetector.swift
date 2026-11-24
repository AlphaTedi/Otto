import AppKit
import CoreAudio

// MARK: - "Want notes and to-dos?" — noticing a call without the calendar
//
// Every few seconds Otto asks Core Audio which apps are taking microphone
// input (macOS 14.2+: kAudioProcessPropertyIsRunningInput). A call is
//
//   • a known call app or browser holding the microphone, or
//   • any other app holding the microphone AND playing sound at once — the
//     shape of a call in an app the list does not know (WhatsApp was missed,
//     Marcello 2026-11-24: Wispr Flow caught it).
//
// Dictation and recording apps (Wispr Flow, Superwhisper, Otto itself…) are
// never a call. Held for a few seconds, the notch opens with an offer to take
// notes — also when Otto starts during a call already going. One offer per
// call: it comes back only after the mic has been quiet for a while.

@MainActor
final class CallDetector {
    static let shared = CallDetector()

    struct Call: Equatable, Sendable {
        let bundleID: String
        let appName: String
    }

    /// How long the mic must stay on before it counts as a call.
    private let settle: TimeInterval = 4
    /// How long it must stay off before the next call can be offered.
    private let quiet: TimeInterval = 20
    private var timer: Timer?
    private var heldSince: Date?
    private var silentSince: Date?
    private var offeredThisCall = false
    /// The offer this detector made, so a call ending withdraws only its own.
    private var madeOffer: Call?

    /// Apps whose microphone use means a call: bundle-id prefix (compared
    /// without case — Arc's own id is "company.thebrowser.Browser", its
    /// helpers ".browser.helper") and the name the offer shows.
    nonisolated private static let callApps: [(prefix: String, name: String)] = [
        ("us.zoom.xos", "Zoom"), ("com.microsoft.teams", "Teams"), ("com.cisco.webex", "Webex"),
        ("com.webex", "Webex"), ("com.apple.FaceTime", "FaceTime"), ("com.tinyspeck.slackmacgap", "Slack"),
        ("com.hnc.Discord", "Discord"), ("com.skype", "Skype"), ("com.whereby", "Whereby"),
        // Browsers: their helpers hold the mic for Meet, Teams or Zoom on the web.
        ("company.thebrowser.dia", "Dia"), ("company.thebrowser", "Arc"), ("com.google.Chrome", "Chrome"),
        ("com.apple.WebKit.GPU", "Safari"), ("com.apple.Safari", "Safari"), ("com.microsoft.edgemac", "Edge"),
        ("org.mozilla.firefox", "Firefox"), ("com.brave.Browser", "Brave"), ("com.operasoftware", "Opera"),
        ("com.vivaldi.Vivaldi", "Vivaldi"),
        // Messengers with calls.
        ("net.whatsapp.WhatsApp", "WhatsApp"), ("desktop.WhatsApp", "WhatsApp"), ("ru.keepcoder.Telegram", "Telegram"),
        ("com.tdesktop.Telegram", "Telegram"), ("org.whispersystems.signal-desktop", "Signal"),
        ("com.facebook.archon", "Messenger"), ("com.viber.osx", "Viber"), ("jp.naver.line.mac", "LINE"),
        ("com.wire", "Wire"), ("im.riot.app", "Element"), ("com.automattic.beeper", "Beeper"),
        // More meeting apps.
        ("com.amazon.Amazon-Chime", "Chime"), ("com.bluejeansnet", "BlueJeans"), ("com.logmein.GoToMeeting", "GoTo"),
        ("com.ringcentral", "RingCentral"), ("com.dialpad", "Dialpad"), ("com.tuple", "Tuple"), ("co.teamport.around", "Around"),
        ("com.gather", "Gather"), ("com.electron.lark", "Lark"), ("com.tencent.meeting", "Tencent Meeting"),
        ("com.apple.Phone", "Phone"), ("com.apple.TelephonyUtilities", "Phone"),
    ]

    /// Apps that use the microphone without being a call: dictation,
    /// recording, the system's own speech — and Otto.
    nonisolated private static let notCalls: [String] = [
        "com.electron.wispr-flow", "flow.wispr", "com.superduper.superwhisper", "com.goodsnooze.macwhisper",
        "com.apple.voicememos", "com.apple.quicktimeplayerx", "com.apple.speechrecognitioncore",
        "com.apple.corespeech", "com.apple.assistantd", "com.apple.siri", "com.apple.dictation",
        "com.apple.screencaptureui", "com.obsproject", "com.notchsnap.app", "com.raycast",
    ]

    #if DEBUG || OTTO_LAB
    var debugState: String {
        "timer=\(timer != nil) held=\(heldSince.map { String(format: "%.0fs", Date().timeIntervalSince($0)) } ?? "-") "
            + "offered=\(offeredThisCall)"
    }
    #endif

    static var isSupported: Bool {
        if #available(macOS 14.2, *) { return true } else { return false }
    }

    func start() {
        guard Self.isSupported, timer == nil else { return }
        timer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { _ in
            Task { @MainActor in CallDetector.shared.tick() }
        }
    }

    func stop() {
        timer?.invalidate()
        timer = nil
    }

    private func tick() {
        guard AIExperiment.isOn, !MeetingRecorder.shared.isRecording else {
            heldSince = nil
            return
        }
        // Core Audio answers over IPC: never on the main thread.
        DispatchQueue.global(qos: .utility).async {
            let call = Self.activeCall()
            Task { @MainActor in CallDetector.shared.observe(call) }
        }
    }

    private func observe(_ call: Call?) {
        guard AIExperiment.isOn, !MeetingRecorder.shared.isRecording else { return }
        let now = Date()
        if let call {
            silentSince = nil
            if heldSince == nil { heldSince = now }
            if !offeredThisCall, let since = heldSince, now.timeIntervalSince(since) >= settle {
                offeredThisCall = true
                madeOffer = call
                MeetingRecorder.shared.offer(call)
            }
        } else {
            heldSince = nil
            if silentSince == nil { silentSince = now }
            if let since = silentSince, now.timeIntervalSince(since) >= quiet { offeredThisCall = false }
            // The call ended before anyone answered the offer.
            if let made = madeOffer, MeetingRecorder.shared.offer == made { MeetingRecorder.shared.declineOffer() }
            madeOffer = nil
        }
    }

    /// The first call taking mic input right now, if any: a known call app
    /// first; otherwise any app with the mic and the speaker both running.
    nonisolated static func activeCall() -> Call? {
        guard #available(macOS 14.2, *) else { return nil }
        var fallback: Call?
        for process in processObjects() where isRunning(process, kAudioProcessPropertyIsRunningInput) {
            guard let bundle = bundleID(of: process)?.lowercased(),
                  !notCalls.contains(where: { bundle.hasPrefix($0) }) else { continue }
            if let app = callApps.first(where: { bundle.hasPrefix($0.prefix.lowercased()) }) {
                return Call(bundleID: bundle, appName: app.name)
            }
            if fallback == nil, isRunning(process, kAudioProcessPropertyIsRunningOutput) {
                fallback = Call(bundleID: bundle, appName: appName(pid: pid(of: process), bundle: bundle))
            }
        }
        return fallback
    }

    /// The app's own name; a helper process answers for its app.
    nonisolated private static func appName(pid: pid_t?, bundle: String) -> String {
        let running = NSWorkspace.shared.runningApplications
        if let app = running.first(where: { app in
            guard let id = app.bundleIdentifier?.lowercased(), app.activationPolicy == .regular else { return false }
            return bundle.hasPrefix(id)
        }), let name = app.localizedName { return name }
        if let pid, let name = NSRunningApplication(processIdentifier: pid)?.localizedName {
            return name.replacingOccurrences(of: #" Helper.*$"#, with: "", options: .regularExpression)
        }
        return bundle.split(separator: ".").last.map { String($0).capitalized } ?? bundle
    }

    @available(macOS 14.2, *)
    nonisolated private static func processObjects() -> [AudioObjectID] {
        var address = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyProcessObjectList,
                                                 mScope: kAudioObjectPropertyScopeGlobal,
                                                 mElement: kAudioObjectPropertyElementMain)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size) == noErr,
              size > 0 else { return [] }
        var ids = [AudioObjectID](repeating: 0, count: Int(size) / MemoryLayout<AudioObjectID>.size)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &ids) == noErr
        else { return [] }
        return ids
    }

    @available(macOS 14.2, *)
    nonisolated private static func pid(of process: AudioObjectID) -> pid_t? {
        var address = AudioObjectPropertyAddress(mSelector: kAudioProcessPropertyPID,
                                                 mScope: kAudioObjectPropertyScopeGlobal,
                                                 mElement: kAudioObjectPropertyElementMain)
        var pid: pid_t = 0
        var size = UInt32(MemoryLayout<pid_t>.size)
        return AudioObjectGetPropertyData(process, &address, 0, nil, &size, &pid) == noErr ? pid : nil
    }

    @available(macOS 14.2, *)
    nonisolated private static func isRunning(_ process: AudioObjectID, _ selector: AudioObjectPropertySelector) -> Bool {
        var address = AudioObjectPropertyAddress(mSelector: selector,
                                                 mScope: kAudioObjectPropertyScopeGlobal,
                                                 mElement: kAudioObjectPropertyElementMain)
        var running: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        return AudioObjectGetPropertyData(process, &address, 0, nil, &size, &running) == noErr && running != 0
    }

    @available(macOS 14.2, *)
    nonisolated private static func bundleID(of process: AudioObjectID) -> String? {
        var address = AudioObjectPropertyAddress(mSelector: kAudioProcessPropertyBundleID,
                                                 mScope: kAudioObjectPropertyScopeGlobal,
                                                 mElement: kAudioObjectPropertyElementMain)
        var value: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        guard AudioObjectGetPropertyData(process, &address, 0, nil, &size, &value) == noErr,
              let string = value?.takeRetainedValue() as String?, !string.isEmpty else { return nil }
        return string
    }
}
