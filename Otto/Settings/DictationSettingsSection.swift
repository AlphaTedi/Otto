import SwiftUI

/// Settings › AI › Dictation: dictate anywhere with a held key
/// (PushToTalkDictation) — on/off, the key, the two permissions it needs,
/// and how long dictations are kept.
struct DictationSettingsSection: View {
    @ObservedObject private var app = AppState.shared
    @State private var listens = PushToTalkKey.hasPermission
    @State private var pastes = TextTarget.hasPermission
    @State private var globeTaken = GlobeKeyConflict.isPresent

    var body: some View {
        Section {
            SettingRow(title: L10n.t("dictation.enable"), subtitle: L10n.t("dictation.enableHint")) {
                RowSwitch(label: L10n.t("dictation.enable"), isOn: Binding(
                    get: { app.settings.dictationEnabled },
                    set: { value in app.updateSettings { $0.dictationEnabled = value } }))
            }
            SettingRow(title: L10n.t("dictation.key"),
                       subtitle: app.settings.dictationKey == .fn && globeTaken ? L10n.t("dictation.fnHint") : nil) {
                Picker(L10n.t("dictation.key"), selection: Binding(
                    get: { app.settings.dictationKey },
                    set: { value in app.updateSettings { $0.dictationKey = value } })) {
                    ForEach(DictationKey.allCases) { key in Text(key.title).tag(key) }
                }
                .labelsHidden()
                .fixedSize()
            }
            if app.settings.dictationKey == .fn && globeTaken {
                HStack {
                    Spacer()
                    Button(L10n.t("dictation.globeFix")) {
                        GlobeKeyConflict.release()
                        globeTaken = GlobeKeyConflict.isPresent
                    }
                    Button(L10n.t("dictation.keyboardSettings")) {
                        open("x-apple.systempreferences:com.apple.Keyboard-Settings.extension")
                    }
                }
            }
            permissionRow(title: L10n.t("dictation.inputMonitoring"), hint: L10n.t("dictation.inputMonitoringHint"),
                          granted: listens) {
                PushToTalkKey.requestPermission()
                open("x-apple.systempreferences:com.apple.preference.security?Privacy_ListenEvent")
            }
            if !listens {
                // macOS applies Input Monitoring only to a freshly opened app.
                HStack {
                    Spacer()
                    Button(String(format: L10n.t("dictation.reopen"), AppBuild.displayName)) { Self.relaunch() }
                }
            }
            permissionRow(title: L10n.t("dictation.accessibility"), hint: L10n.t("dictation.accessibilityHint"),
                          granted: pastes) {
                TextTarget.requestPermission()
            }
            SettingRow(title: L10n.t("dictation.keep"), subtitle: L10n.t("voice.retention")
                .replacingOccurrences(of: "%d", with: "\(app.settings.dictationRetentionDays)")) {
                Picker(L10n.t("dictation.keep"), selection: Binding(
                    get: { app.settings.dictationRetentionDays },
                    set: { value in app.updateSettings { $0.dictationRetentionDays = value }; TranscriptStore.shared.expire() })) {
                    ForEach([1, 3, 10, 30], id: \.self) { days in
                        Text(String(format: L10n.t("dictation.keepDays"), days)).tag(days)
                    }
                }
                .labelsHidden()
                .fixedSize()
            }
        } header: {
            Text(L10n.t("dictation.section"))
        } footer: {
            Text(String(format: L10n.t("dictation.permissionsFooter"), AppBuild.displayName))
        }
        // Live: System Settings is another app, so watch for the switch.
        .onReceive(Timer.publish(every: 1, on: .main, in: .common).autoconnect()) { _ in
            listens = PushToTalkKey.hasPermission
            pastes = TextTarget.hasPermission
            globeTaken = GlobeKeyConflict.isPresent
            PushToTalkDictation.shared.configure()
        }
    }

    @ViewBuilder
    private func permissionRow(title: String, hint: String, granted: Bool, grant: @escaping () -> Void) -> some View {
        SettingRow(title: title, subtitle: hint) {
            if granted {
                StatusLabel(text: L10n.t("dictation.granted"), icon: "checkmark.circle.fill")
                    .foregroundStyle(.secondary)
            } else {
                Button(L10n.t("dictation.grant")) { grant() }
            }
        }
    }

    /// Quits and reopens this app (this copy only), so a new Input
    /// Monitoring grant takes effect.
    static func relaunch() {
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.createsNewApplicationInstance = true
        NSWorkspace.shared.openApplication(at: Bundle.main.bundleURL, configuration: configuration) { _, _ in
            DispatchQueue.main.async { NSApp.terminate(nil) }
        }
    }

    private func open(_ url: String) {
        if let url = URL(string: url) { NSWorkspace.shared.open(url) }
    }
}
