import AppKit
import AVFoundation
import Speech
import SwiftUI

// MARK: - The microphone, asked up front
//
// Marcello, 2026-11-30: the microphone was only asked the first time
// someone talked — mid-sentence, with macOS's prompt over the notch. Now it
// is asked where the other permissions are: the onboarding's permissions
// step (VoiceGrantRow) and, for people who update, the what's-new
// carousel (VoicePermissionsStage). One Allow asks for both grants voice
// needs: the microphone, then speech recognition (the meeting transcript).
//
// Once denied, macOS never shows its prompt again: Allow then opens the
// Microphone list in System Settings instead.

@MainActor
enum VoicePermission {
    static var status: AVAuthorizationStatus { AVCaptureDevice.authorizationStatus(for: .audio) }
    static var isGranted: Bool { status == .authorized }
    /// Refused before: only System Settings can change it now.
    static var isDenied: Bool { status == .denied || status == .restricted }

    /// The microphone, then speech recognition. True when the microphone is
    /// allowed (speech recognition only adds the meeting fallback).
    @discardableResult
    static func request() async -> Bool {
        if isDenied {
            openSettings()
            return false
        }
        let microphone = await VoiceTranscriber.requestMicrophoneAccess()
        if microphone { _ = await VoiceTranscriber.requestAuthorization() }
        return microphone
    }

    /// "Hold fn and speak": the key people press, named where dictation is
    /// offered (Marcello, 2026-11-30 — "hold a key" never said which).
    static var holdKeyCaption: String {
        String(format: L10n.t("ob.perm.dictate.caption"), AppState.shared.settings.dictationKey.glyph)
    }

    static func openSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone") {
            NSWorkspace.shared.open(url)
        }
    }
}

// MARK: - The three grants voice needs, asked one at a time
//
// Marcello, 2026-12-06: a colleague updated, reached the permissions step and
// pressed the big button — which went ON, past them — and dictation never
// worked. Two of the grants were behind one small "Allow" that set off two
// macOS prompts at once, and the rows only looked again when Otto came back
// to the front. Now, in the onboarding and in the what's-new tour alike:
//
//   • one row per grant, saying what it does and where macOS keeps it;
//   • the footer's big button IS the next grant ("Allow Microphone", then
//     "Allow Accessibility"…) and only says Continue once all are on;
//     "Later" is a quiet link;
//   • asked once already (macOS shows its own prompt only once), the next
//     press opens that grant's page in System Settings, and the row says
//     what to switch on there;
//   • the rows look again every second while they are on screen.

enum VoiceGrant: String, CaseIterable, Identifiable, Sendable {
    case microphone, accessibility, inputMonitoring

    var id: String { rawValue }

    #if DEBUG || OTTO_LAB
    /// Otto Lab's pretend Mac: grants on or off, asked or not.
    @MainActor static var labGranted: [VoiceGrant: Bool]?
    @MainActor static var labAsked: Set<VoiceGrant>?
    #endif

    @MainActor var isGranted: Bool {
        #if DEBUG || OTTO_LAB
        if let lab = Self.labGranted { return lab[self] ?? false }
        #endif
        switch self {
        case .microphone: return VoicePermission.isGranted
        case .accessibility: return TextTarget.hasPermission
        case .inputMonitoring: return PushToTalkKey.hasPermission
        }
    }

    /// The ones still off, in the order they are asked.
    @MainActor static var missing: [VoiceGrant] { allCases.filter { !$0.isGranted } }

    var title: String { L10n.t("grant.\(rawValue)") }

    /// What it is for — and, once asked, where to switch it on.
    @MainActor var caption: String {
        if wasAsked, !isGranted, self != .microphone {
            return String(format: L10n.t("grant.turnOn"), settingsName)
        }
        switch self {
        case .microphone: return L10n.t("grant.microphone.caption")
        case .accessibility: return L10n.t("grant.accessibility.caption")
        case .inputMonitoring:
            return String(format: L10n.t("grant.inputMonitoring.caption"), AppState.shared.settings.dictationKey.glyph)
        }
    }

    /// The name macOS gives it in Privacy & Security.
    var settingsName: String { L10n.t("grant.\(rawValue).settings") }

    /// The footer's button for it: Allow, or Open Settings once asked.
    @MainActor var actionTitle: String {
        if wasAsked, self != .microphone || VoicePermission.isDenied { return L10n.t("ob.perm.openSettings") }
        return String(format: L10n.t("grant.allow"), L10n.t("grant.\(rawValue).short"))
    }

    /// The key that allows it, on its row and in the footer.
    var key: String {
        switch self {
        case .microphone: return "M"
        case .accessibility: return "A"
        case .inputMonitoring: return "I"
        }
    }

    var keyCode: UInt16 {
        switch self {
        case .microphone: return 46
        case .accessibility: return 0
        case .inputMonitoring: return 34
        }
    }

    var icon: String {
        switch self {
        case .microphone: return "mic"
        case .accessibility: return "cursorarrow.rays"
        case .inputMonitoring: return "keyboard"
        }
    }

    /// macOS shows its own prompt for these once; after that only System
    /// Settings can switch them on.
    @MainActor var wasAsked: Bool {
        #if DEBUG || OTTO_LAB
        if let lab = Self.labAsked { return lab.contains(self) }
        #endif
        return UserDefaults.standard.bool(forKey: "grantAsked.\(rawValue)")
    }

    @MainActor func request() {
        let asked = wasAsked
        UserDefaults.standard.set(true, forKey: "grantAsked.\(rawValue)")
        switch self {
        case .microphone:
            Task { await VoicePermission.request() }
        case .accessibility:
            if asked { openSettings() } else { TextTarget.requestPermission() }
        case .inputMonitoring:
            if asked { openSettings() } else { PushToTalkKey.requestPermission() }
        }
    }

    @MainActor func openSettings() {
        let anchor: String
        switch self {
        case .microphone: anchor = "Privacy_Microphone"
        case .accessibility: anchor = "Privacy_Accessibility"
        case .inputMonitoring: anchor = "Privacy_ListenEvent"
        }
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?\(anchor)") {
            NSWorkspace.shared.open(url)
        }
    }
}

/// The what's-new carousel's permissions step, for people who update: the
/// three grants voice needs (VoiceGrant), what the onboarding asks new users.
/// The footer's button allows the next one (FeatureTour); "Later" goes on.
struct VoicePermissionsStage: View {
    @State private var granted: [VoiceGrant: Bool] = Self.read()
    @Environment(\.dsPalette) private var palette

    var body: some View {
        VStack(spacing: DSSpace.m) {
            ForEach(VoiceGrant.allCases) { grant in row(grant) }
            Button { FeatureTour.shared.skipPermissions() } label: {
                Text(L10n.t("grant.later"))
                    .font(DSType.meta)
                    .foregroundStyle(palette.textTertiary)
            }
            .buttonStyle(.plain)
            .padding(.top, DSSpace.xs)
            .ottoTooltip(L10n.t("grant.later"))
        }
        .frame(maxWidth: DSSize.controlXL * 9)
        .padding(DSSpace.xxl)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(LinearGradient(colors: [DSColor.CategoryPalette.purple.opacity(0.2), .clear], // ds-allow: the scenes' wash strength
                                   startPoint: .topLeading, endPoint: .bottomTrailing))
        .animation(Motion.appear, value: granted)
        // The grants land outside Otto (macOS's prompt, System Settings):
        // read again on the way back, and once a second meanwhile.
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in refresh() }
        .onReceive(Timer.publish(every: 1, on: .main, in: .common).autoconnect()) { _ in refresh() }
    }

    private static func read() -> [VoiceGrant: Bool] {
        Dictionary(uniqueKeysWithValues: VoiceGrant.allCases.map { ($0, $0.isGranted) })
    }

    private func refresh() {
        let now = Self.read()
        guard now != granted else { return }
        // Just granted: the key starts listening now, not at next launch.
        if now[.inputMonitoring] == true, granted[.inputMonitoring] != true { PushToTalkDictation.shared.configure() }
        granted = now
        // The footer's button follows ("Allow Accessibility" → "Continue").
        FeatureTour.shared.objectWillChange.send()
    }

    private func row(_ grant: VoiceGrant) -> some View {
        let isOn = granted[grant] ?? false
        let isNext = VoiceGrant.missing.first == grant
        return HStack(spacing: DSSpace.l) {
            OttoIcon(grant.icon, pointSize: 13)
                .foregroundStyle(isNext ? palette.textPrimary : palette.textSecondary)
                .frame(width: DSSpace.xxl)
            VStack(alignment: .leading, spacing: DSSpace.xxs) {
                Text(grant.title)
                    .font(DSType.label)
                    .foregroundStyle(palette.textPrimary)
                Text(grant.caption)
                    .font(DSType.caption)
                    .foregroundStyle(palette.textTertiary)
                    .lineLimit(1)
            }
            Spacer(minLength: DSSpace.m)
            if isOn {
                HStack(spacing: DSSpace.xs) {
                    DockIcon(.check, size: 13).foregroundStyle(DSColor.live)
                    Text(L10n.t("tour.allowed")).font(DSType.meta).foregroundStyle(palette.textSecondary)
                }
                .transition(.opacity)
            } else {
                PrimaryActionButton(title: grant.wasAsked && grant != .microphone ? L10n.t("ob.perm.openSettings") : L10n.t("tour.allow"),
                                    variant: isNext ? .primary : .outline, size: .sm) { grant.request() }
                    .ottoTooltip(grant.actionTitle, shortcut: grant.key)
                    .fixedSize()
                    .transition(.opacity)
            }
        }
        .padding(.horizontal, DSSpace.xl)
        .padding(.vertical, DSSpace.l)
        .background(DSShape.squircle(DSRadius.row).fill(palette.rowFocus))
    }
}
