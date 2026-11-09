import Foundation
import CoreAudio

// MARK: - "Want notes and to-dos?" — noticing a call without the calendar
//
// Every few seconds Otto asks Core Audio which apps are taking microphone
// input (macOS 14.2+: kAudioProcessPropertyIsRunningInput). When a meeting
// app or a browser (Meet, Teams on the web…) has held it for a few seconds,
// the notch opens with an offer to take notes. An allowlist, not "anything
// using the mic": dictation apps (Wispr Flow, Otto's own) use it too, in short
// bursts, and must never look like a call. One offer per call: it comes back
// only after the mic has been quiet for a while.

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
    ]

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

    /// The first call app taking mic input right now, if any.
    nonisolated static func activeCall() -> Call? {
        guard #available(macOS 14.2, *) else { return nil }
        for process in processObjects() where isRunningInput(process) {
            guard let bundle = bundleID(of: process)?.lowercased(),
                  let app = callApps.first(where: { bundle.hasPrefix($0.prefix.lowercased()) }) else { continue }
            return Call(bundleID: bundle, appName: app.name)
        }
        return nil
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
    nonisolated private static func isRunningInput(_ process: AudioObjectID) -> Bool {
        var address = AudioObjectPropertyAddress(mSelector: kAudioProcessPropertyIsRunningInput,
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
