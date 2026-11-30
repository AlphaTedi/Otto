import AppKit
import AVFoundation
import Speech
import SwiftUI

// MARK: - The microphone, asked up front
//
// Marcello, 2026-11-30: the microphone was only asked the first time
// someone talked — mid-sentence, with macOS's prompt over the notch. Now it
// is asked where the other permissions are: the onboarding's permissions
// step (MicrophonePermissionRow) and, for people who update, the what's-new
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

/// The what's-new carousel's permissions step, for people who update: the
/// microphone, and the two grants dictation anywhere needs (the held key and
/// the paste) — what the onboarding's permissions step asks new users.
/// M and D allow them (FeatureTour); the footer's Next goes on either way.
struct VoicePermissionsStage: View {
    @State private var microphone = VoicePermission.isGranted
    @State private var dictation = PushToTalkKey.hasPermission && TextTarget.hasPermission
    @Environment(\.dsPalette) private var palette

    var body: some View {
        VStack(spacing: DSSpace.m) {
            row(icon: "mic", title: L10n.t("ob.perm.mic"), caption: L10n.t("ob.perm.mic.caption"),
                granted: microphone, shortcut: "M") { Self.allowMicrophone() }
            row(icon: "keyboard", title: L10n.t("dictation.enable"), caption: VoicePermission.holdKeyCaption,
                granted: dictation, shortcut: "D") { Self.allowDictation() }
        }
        .frame(maxWidth: DSSize.controlXL * 9)
        .padding(DSSpace.xxl)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(LinearGradient(colors: [DSColor.CategoryPalette.purple.opacity(0.2), .clear], // ds-allow: the scenes' wash strength
                                   startPoint: .topLeading, endPoint: .bottomTrailing))
        .animation(Motion.appear, value: microphone)
        .animation(Motion.appear, value: dictation)
        // The grants land outside Otto (macOS's prompt, System Settings):
        // read again on the way back, and once a second meanwhile.
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in refresh() }
        .onReceive(Timer.publish(every: 1, on: .main, in: .common).autoconnect()) { _ in refresh() }
    }

    private func refresh() {
        microphone = VoicePermission.isGranted
        let both = PushToTalkKey.hasPermission && TextTarget.hasPermission
        // Just granted: the key starts listening now, not at next launch.
        if both, !dictation { PushToTalkDictation.shared.configure() }
        dictation = both
    }

    static func allowMicrophone() { Task { await VoicePermission.request() } }

    static func allowDictation() {
        if !PushToTalkKey.hasPermission { PushToTalkKey.requestPermission() }
        if !TextTarget.hasPermission { TextTarget.requestPermission() }
    }

    private func row(icon: String, title: String, caption: String, granted: Bool, shortcut: String,
                     allow: @escaping () -> Void) -> some View {
        HStack(spacing: DSSpace.l) {
            OttoIcon(icon, pointSize: 13)
                .foregroundStyle(palette.textSecondary)
                .frame(width: DSSpace.xxl)
            VStack(alignment: .leading, spacing: DSSpace.xxs) {
                Text(title)
                    .font(DSType.label)
                    .foregroundStyle(palette.textPrimary)
                Text(caption)
                    .font(DSType.caption)
                    .foregroundStyle(palette.textTertiary)
                    .lineLimit(1)
            }
            Spacer(minLength: DSSpace.m)
            if granted {
                HStack(spacing: DSSpace.xs) {
                    DockIcon(.check, size: 13).foregroundStyle(DSColor.live)
                    Text(L10n.t("tour.allowed")).font(DSType.meta).foregroundStyle(palette.textSecondary)
                }
                .transition(.opacity)
            } else {
                PrimaryActionButton(title: L10n.t("tour.allow"), variant: .primary, size: .sm, action: allow)
                    .ottoTooltip(L10n.t("tour.allow"), shortcut: shortcut)
                    .fixedSize()
                    .transition(.opacity)
            }
        }
        .padding(.horizontal, DSSpace.xl)
        .padding(.vertical, DSSpace.l)
        .background(DSShape.squircle(DSRadius.row).fill(palette.rowFocus))
    }
}
