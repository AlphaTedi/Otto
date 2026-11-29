import SwiftUI

// MARK: - Onboarding steps (v3 SPEC §4)
//
// Each step is two pieces: the left column's content (under the title and
// body the flow draws) and the right-hand visual panel. The flow owns layout,
// transitions and the footer; these own only what differs per step. The
// panels' mock product UI lives in OnboardingPreviews.swift.

// MARK: Copy

@MainActor
extension OnboardingStep {
    var title: String {
        switch self {
        case .welcome: return ""
        case .discover: return L10n.t("ob.discover.title")
        case .style: return L10n.t("ob.style.title")
        case .shortcut: return L10n.t("ob.shortcut.title")
        case .permissions: return L10n.t("ob.perm.title")
        case .ai: return AIConnectFlow.shared.title
        case .done: return L10n.t("ob.done.title")
        }
    }

    var body: String {
        switch self {
        case .welcome: return L10n.t("ob.welcome.tagline")
        case .discover: return L10n.t("ob.discover.body")
        case .style: return L10n.t("ob.style.body")
        case .shortcut: return L10n.t("ob.shortcut.body")
        case .permissions: return L10n.t("ob.perm.body")
        case .ai: return AIConnectFlow.shared.body
        case .done: return L10n.t("ob.done.body")
        }
    }

    var primaryTitle: String {
        switch self {
        case .welcome: return L10n.t("ob.start")
        case .discover: return L10n.t("ob.next")
        case .done: return L10n.t("ob.openOtto")
        case .ai where AIConnectFlow.shared.stage != .connected: return AIConnectFlow.shared.primaryTitle
        default: return L10n.t("ob.continue")
        }
    }
}

/// The panel's glows (Direction B §5.2, v3 values from the reference HTML).
@MainActor
func onboardingGlows(_ model: OnboardingModel) -> [OBGlow] {
    let faintViolet = OBGlow(hue: .violet, x: 0.50, y: 1.15, rx: 420, ry: 220, alpha: 0.15)
    switch model.step {
    case .welcome:
        return [OBGlow(hue: .violet, x: 0.50, y: 1.15, rx: 620, ry: 420, alpha: 0.55),
                OBGlow(hue: .pink, x: 0.30, y: 1.20, rx: 420, ry: 300, alpha: 0.22),
                OBGlow(hue: .amber, x: 0.72, y: 1.25, rx: 380, ry: 260, alpha: 0.16)]
    case .discover:
        // Amber on Meetings only (v3 §4.2).
        return [OBGlow(hue: model.discoverItem == .meetings ? .amber : (model.discoverItem == .voice ? .pink : .violet),
                       x: 0.50, y: 0.00, rx: 460, ry: 320, alpha: 0.50),
                faintViolet]
    case .style:
        return [OBGlow(hue: .violet, x: 0.50, y: model.displayMode == .notch ? 0.00 : 0.50,
                       rx: 460, ry: 320, alpha: 0.50)]
    case .shortcut:
        return model.shortcutDetected
            ? [OBGlow(hue: .green, x: 0.50, y: 0.45, rx: 460, ry: 320, alpha: 0.50),
               OBGlow(hue: .teal, x: 0.50, y: 1.15, rx: 420, ry: 220, alpha: 0.25)]
            : [OBGlow(hue: .violet, x: 0.50, y: 0.45, rx: 420, ry: 300, alpha: 0.50),
               OBGlow(hue: .pink, x: 0.50, y: 1.10, rx: 400, ry: 220, alpha: 0.20)]
    case .permissions:
        return [OBGlow(hue: .violet, x: 0.50, y: 0.50, rx: 380, ry: 300, alpha: 0.45),
                OBGlow(hue: .amber, x: 0.50, y: 1.15, rx: 420, ry: 240, alpha: 0.20)]
    case .ai:
        // Green once connected, as the shortcut step's success does.
        return AIConnectFlow.shared.stage == .connected
            ? [OBGlow(hue: .green, x: 0.50, y: 0.45, rx: 460, ry: 320, alpha: 0.50),
               OBGlow(hue: .teal, x: 0.50, y: 1.15, rx: 420, ry: 220, alpha: 0.25)]
            : [OBGlow(hue: .pink, x: 0.50, y: 0.30, rx: 440, ry: 320, alpha: 0.45),
               OBGlow(hue: .violet, x: 0.50, y: 1.15, rx: 420, ry: 240, alpha: 0.25)]
    case .done:
        return [OBGlow(hue: .violet, x: 0.50, y: 0.60, rx: 420, ry: 340, alpha: 0.60),
                OBGlow(hue: .pink, x: 0.35, y: 1.10, rx: 300, ry: 220, alpha: 0.30),
                OBGlow(hue: .amber, x: 0.70, y: 1.15, rx: 300, ry: 220, alpha: 0.22)]
    }
}

// MARK: 1 · Welcome (§7.1)

struct WelcomeStepView: View {
    @ObservedObject var model: OnboardingModel
    let primary: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var shown = [false, false, false]

    var body: some View {
        withPalette { p in
            ZStack {
                OBGlowBackground(glows: onboardingGlows(model))
                VStack(spacing: 22) {
                    // The animated wordmark: its eyes look around (OttoEyesLogo).
                    // Same width as the static mark it replaces, so the column
                    // keeps its measure.
                    OttoEyesLogo(color: p.logo)
                        .frame(width: 190)
                        .scaleEffect(shown[0] || reduceMotion ? 1 : 0.96)
                        .opacity(shown[0] ? 1 : 0)
                    OBText(text: OnboardingStep.welcome.body, size: 17, lineHeight: 24.65,
                           alignment: .center, color: p.textPrimary.opacity(0.62))
                        .frame(width: 380)
                        .opacity(shown[1] ? 1 : 0)
                    OttoButton(title: OnboardingStep.welcome.primaryTitle,
                               shortcutDescription: "Return", action: primary)
                        .padding(.top, 6)
                        .opacity(shown[2] ? 1 : 0)
                }
            }
            .onAppear {
                // Logo, then the tagline 80 ms later, then the button.
                for index in 0..<3 {
                    withAnimation(.easeOut(duration: 0.5).delay(Double(index) * 0.08)) {
                        shown[index] = true
                    }
                }
            }
        }
    }
}

// MARK: 2 · Discover (v3 §4.2)

struct DiscoverStepContent: View {
    @ObservedObject var model: OnboardingModel

    var body: some View {
        OBDiscoverStepper(current: model.discoverItem) { model.show($0) }
    }
}

struct DiscoverPanel: View {
    @ObservedObject var model: OnboardingModel

    var body: some View {
        ZStack(alignment: .top) {
            Group {
                switch model.discoverItem {
                case .tasks: NotchTasksPreview()
                case .notes: NotePreview()
                case .meetings: MeetingPreview()
                case .voice: VoicePreview().padding(.top, 0)
                }
            }
            .id(model.discoverItem)
            .transition(.opacity.animation(.easeInOut(duration: 0.25)))
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)

            VStack {
                Spacer()
                OBPageDots(count: DiscoverItem.shown.count, current: model.discoverItem.rawValue)
                    .padding(.bottom, 26)
            }
        }
        .frame(width: OBMetric.panelSize.width, height: OBMetric.panelSize.height)
    }
}

// MARK: 3 · Style (v3 §4.3)

struct StyleStepContent: View {
    @ObservedObject var model: OnboardingModel

    var body: some View {
        withPalette { p in
            VStack(alignment: .leading, spacing: 8) {
                OBRadioCard(title: L10n.t("ob.style.notch"), caption: L10n.t("ob.style.notch.caption"),
                            isSelected: model.displayMode == .notch, keyNumber: 1) { model.select(.notch) }
                OBRadioCard(title: L10n.t("ob.style.floating"), caption: L10n.t("ob.style.floating.caption"),
                            isSelected: model.displayMode == .floating, keyNumber: 2) { model.select(.floating) }
                Text(L10n.t("ob.style.footnote"))
                    .obFont(11.5)
                    .foregroundStyle(p.ink(0.4))
                    .padding(.top, 4)
            }
        }
    }
}

struct StylePanel: View {
    @ObservedObject var model: OnboardingModel

    var body: some View {
        ZStack {
            // Cross-fade and re-play the newcomer's entrance (v3 §4.3).
            Group {
                if model.displayMode == .notch { NotchStylePreview() } else { FloatingStylePreview() }
            }
            .id(model.displayMode)
            .transition(.opacity.animation(.easeInOut(duration: 0.2)))
        }
        .frame(width: OBMetric.panelSize.width, height: OBMetric.panelSize.height)
        .accessibilityHidden(true)
    }
}

// MARK: 4 · Shortcut (v3 §4.4)

/// No content under the body any more; the one exception is the way past a
/// shortcut this Mac cannot deliver.
struct ShortcutStepContent: View {
    @ObservedObject var model: OnboardingModel

    var body: some View {
        withPalette { p in
            if !model.shortcutDetected && !HotkeyManager.shared.quickEntryRegistered {
                Button { model.skipShortcut() } label: {
                    Text(L10n.t("ob.shortcut.fallback"))
                        .obFont(12, 500)
                        .foregroundStyle(p.ink(0.55))
                        .underline()
                }
                .buttonStyle(.plain)
                .accessibilityLabel(L10n.t("ob.shortcut.fallback") + ", \u{2318}\u{2192}")
            }
        }
    }
}

struct ShortcutPanel: View {
    @ObservedObject var model: OnboardingModel

    private var symbols: [String] { HotkeyManager.quickEntryDisplay.map(String.init) }

    var body: some View {
        withPalette { p in content(p) }
    }

    private func content(_ p: OBPalette) -> some View {
        VStack(spacing: 26) {
            HStack(spacing: 10) {
                ForEach(Array(symbols.enumerated()), id: \.offset) { index, symbol in
                    OBKeycap(symbol: symbol,
                             success: model.shortcutDetected,
                             held: (index == 0 && model.controlHeld) || (index == 1 && model.shiftHeld),
                             popping: model.heldKey == index)
                }
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(L10n.t("ob.shortcut.keysLabel"))

            ZStack {
                if model.shortcutDetected {
                    HStack(spacing: 8) {
                        OBIconView(icon: .check, size: 15, color: p.dark ? Color(obHex: 0x7FE3A8) : p.success,
                                   lineWidth: 2.4)
                        Text(L10n.t("ob.shortcut.gotIt")).obFont(13.5, 600)
                            .foregroundStyle(p.dark ? Color(obHex: 0x9BF0BF) : p.success)
                    }
                    .transition(.opacity)
                } else {
                    Text(L10n.t("ob.shortcut.press"))
                        .obFont(13.5)
                        .tracking(0.135)
                        .foregroundStyle(p.ink(0.5))
                        .transition(.opacity)
                }
            }
            .animation(.easeInOut(duration: 0.3), value: model.shortcutDetected)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

// MARK: 5 · Permissions (§7.5)

struct PermissionsStepContent: View {
    @ObservedObject var model: OnboardingModel
    @ObservedObject var permissions: PermissionsModel

    var body: some View {
        withPalette { p in
            VStack(alignment: .leading, spacing: 8) {
                VStack(spacing: 0) {
                    calendarRow(p)
                    // Dictate anywhere (AI powers only): the held key and the
                    // paste need Input Monitoring and Accessibility.
                    if AIExperiment.isOn {
                        // Asked here, not mid-sentence the first time
                        // someone talks (Marcello, 2026-11-30).
                        MicrophonePermissionRow()
                        DictationPermissionRow()
                    }
                    loginRow(p)
                }
                // No calendar count and no usage note (Marcello,
                // 2026-11-24): the step is the three rows and nothing else.
            }
            .animation(.easeInOut(duration: 0.3), value: permissions.calendar)
        }
    }

    private func calendarRow(_ p: OBPalette) -> some View {
        OBPermissionRow(icon: .calendar, tint: p.amber,
                        title: L10n.t("ob.perm.calendar"),
                        caption: L10n.t("ob.perm.calendar.caption")) {
            switch permissions.calendar {
            case .granted:
                OBGrantedPill().transition(.opacity)
            case .denied:
                OBOpenSettingsPill { permissions.openSettings() }.transition(.opacity)
            case .notDetermined:
                // G grants the first row still waiting for a grant (v3 §4.5).
                OttoButton(title: L10n.t("ob.perm.grant"), key: .text("G"), size: .small,
                           isLoading: permissions.calendarBusy, shortcutDescription: "G") {
                    permissions.grantCalendar()
                }
                .transition(.opacity)
            }
        }
    }

    private func loginRow(_ p: OBPalette) -> some View {
        // The last row: no line under it.
        OBPermissionRow(icon: .power, tint: p.pink,
                        title: L10n.t("ob.perm.login"),
                        caption: L10n.t("ob.perm.login.caption"), showsDivider: false) {
            OBSwitch(isOn: permissions.loginEnabled) {
                permissions.setLogin(!permissions.loginEnabled)
            }
            .accessibilityLabel(L10n.t("ob.perm.login") + ", L")
            .accessibilityValue(permissions.loginEnabled ? "on" : "off")
        }
    }
}

struct PermissionsPanel: View {
    @ObservedObject var permissions: PermissionsModel
    /// Read again when Otto comes back from macOS's prompt or Settings.
    @State private var micGranted = VoicePermission.isGranted

    @ObservedObject var model: OnboardingModel

    /// A point on a ring centred in the panel; 0° is 3 o'clock, clockwise.
    static func onRing(radius: CGFloat, degrees: Double) -> CGPoint {
        let a = degrees * .pi / 180
        return CGPoint(x: OBMetric.panelSize.width / 2 + radius * cos(a),
                       y: OBMetric.panelSize.height / 2 + radius * sin(a))
    }

    var body: some View {
        withPalette { p in
            ZStack {
                Circle().strokeBorder(p.ink(0.07), lineWidth: 1).frame(width: 302, height: 302)
                Circle().strokeBorder(p.ink(0.09), lineWidth: 1).frame(width: 222, height: 222)
                // The app's own icon, so the step can never show a logo the
                // app no longer has (Marcello, 2026-11-03: it still drew the
                // old hand-drawn mark on a violet tile).
                Image(nsImage: NSImage(named: NSImage.applicationIconName) ?? NSImage())
                    .resizable()
                    .interpolation(.high)
                    .frame(width: 104, height: 104)
                    .shadow(color: Color(obHex: 0x2F4FD8, alpha: 0.45), radius: 25, y: 20)
                // ON the rings, centred on their strokes (they were placed
                // by the design's pixel offsets and floated off them).
                // One chip per row, spread round the outer ring.
                PermissionChip(icon: .calendar, tint: p.amber, granted: permissions.calendar == .granted)
                    .position(Self.onRing(radius: 150, degrees: AIExperiment.isOn ? -135 : -90))
                PermissionChip(icon: .power, tint: p.pink, granted: permissions.loginEnabled)
                    .position(Self.onRing(radius: 150, degrees: AIExperiment.isOn ? 135 : 155))
                // The microphone and dictate anywhere, where their rows are shown.
                if AIExperiment.isOn {
                    PermissionChip(icon: .mic, tint: p.amber, granted: micGranted)
                        .position(Self.onRing(radius: 150, degrees: -45))
                    PermissionChip(icon: .bolt, tint: p.violet,
                                   granted: PushToTalkKey.hasPermission && TextTarget.hasPermission)
                        .position(Self.onRing(radius: 150, degrees: 45))
                }
            }
            .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
                micGranted = VoicePermission.isGranted
            }
            .onReceive(Timer.publish(every: 1, on: .main, in: .common).autoconnect()) { _ in
                micGranted = VoicePermission.isGranted
            }
            .frame(width: OBMetric.panelSize.width, height: OBMetric.panelSize.height)
            .accessibilityHidden(true)
        }
    }
}

private struct PermissionChip: View {
    let icon: OBIcon
    let tint: Color
    let granted: Bool
    @State private var pulse = false

    var body: some View {
        withPalette { p in
            let shape = RoundedRectangle(cornerRadius: 11, style: .continuous)
            OBIconView(icon: icon, size: 16, color: tint)
                .frame(width: 40, height: 40)
                .background(shape.fill(p.dark ? Color(obHex: 0x15131C) : .white))
                .overlay(shape.strokeBorder(granted ? p.success : p.ink(0.1),
                                            lineWidth: granted ? 1.5 : 1))
                .scaleEffect(pulse ? 1.12 : 1)
                .onChange(of: granted) { isGranted in
                    guard isGranted else { return }
                    withAnimation(.spring(response: 0.25, dampingFraction: 0.5)) { pulse = true }
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) {
                        withAnimation(.spring(response: 0.4, dampingFraction: 0.7)) { pulse = false }
                    }
                }
        }
    }
}

// MARK: 6 · Done (v3 §4.6)

struct DoneStepContent: View {
    var body: some View {
        withPalette { p in
            VStack(spacing: 8) {
                row(L10n.t("ob.done.add"), HotkeyManager.quickEntryDisplay, p)
                row(L10n.t("ob.done.search"), "type", p)
            }
        }
    }

    private func row(_ text: String, _ key: String, _ p: OBPalette) -> some View {
        VStack(spacing: 0) {
            HStack {
                Text(text).obFont(12.5).foregroundStyle(p.ink(0.75))
                Spacer()
                KeyCap(text: key)
            }
            .padding(.vertical, 7)
            Rectangle().fill(p.divider).frame(height: 1)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(text), \(key)")
    }
}

struct DonePanel: View {
    var body: some View {
        withPalette { p in
            ZStack {
                OBConfetti()
                OttoEyesLogo(color: p.logo)
                    .frame(width: 170)
            }
            .frame(width: OBMetric.panelSize.width, height: OBMetric.panelSize.height)
        }
    }
}

/// Onboarding's row for the microphone (and speech recognition with it):
/// talking to Otto, dictation, meeting notes. M grants it.
struct MicrophonePermissionRow: View {
    @State private var granted = VoicePermission.isGranted

    var body: some View {
        withPalette { p in
            OBPermissionRow(icon: .mic, tint: p.amber,
                            title: L10n.t("ob.perm.mic"),
                            caption: L10n.t("ob.perm.mic.caption")) {
                if granted {
                    OBGrantedPill().transition(.opacity)
                } else {
                    OttoButton(title: L10n.t(VoicePermission.isDenied ? "ob.perm.openSettings" : "ob.perm.grant"),
                               key: .text("M"), size: .small, shortcutDescription: "M") {
                        Self.grant { granted = $0 }
                    }
                    .transition(.opacity)
                }
            }
        }
        .animation(.easeInOut(duration: 0.3), value: granted)
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            granted = VoicePermission.isGranted
        }
    }

    /// Also the M key (OnboardingWindowController).
    static func grant(_ done: @escaping @MainActor (Bool) -> Void = { _ in }) {
        Task { @MainActor in done(await VoicePermission.request()) }
    }
}

/// Onboarding's row for dictation anywhere: one Grant for the two
/// permissions it needs (PushToTalkKey, TextTarget).
private struct DictationPermissionRow: View {
    @State private var granted = PushToTalkKey.hasPermission && TextTarget.hasPermission

    var body: some View {
        withPalette { p in
            OBPermissionRow(icon: .bolt, tint: p.amber,
                            title: L10n.t("dictation.enable"),
                            caption: VoicePermission.holdKeyCaption) {
                if granted {
                    OBGrantedPill().transition(.opacity)
                } else {
                    OttoButton(title: L10n.t("ob.perm.grant"), key: .text("D"), size: .small,
                               shortcutDescription: "D") {
                        if !PushToTalkKey.hasPermission { PushToTalkKey.requestPermission() }
                        if !TextTarget.hasPermission { TextTarget.requestPermission() }
                    }
                    .transition(.opacity)
                }
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            granted = PushToTalkKey.hasPermission && TextTarget.hasPermission
            PushToTalkDictation.shared.configure()
        }
    }
}

// MARK: 6 · Connect your AI (2026-11-21; one to pick, 2026-11-29)

/// AIConnectFlow under the step's title: pick Claude or ChatGPT (as the style
/// step picks a layout) among those on this Mac, sign in in the browser, and
/// Otto turning into a check. The footer's button is the stage's action
/// (OnboardingWindowController); "Not now" moves on at every stage.
struct AIStepContent: View {
    @ObservedObject var model: OnboardingModel
    @ObservedObject private var flow = AIConnectFlow.shared
    @ObservedObject private var connection = AIConnection.shared
    @ObservedObject private var login = CLILogin.shared
    @State private var code = ""
    @State private var manual = false

    var body: some View {
        withPalette { p in
            VStack(alignment: .leading, spacing: 10) {
                Group {
                    switch flow.stage {
                    case .pick: pick(p)
                    case .connect: signIn(p)
                    case .connected: connected(p)
                    }
                }
                .transition(.opacity)
                if flow.stage != .connected, !flow.noneAvailable {
                    link(L10n.t("tour.notNow"), p) { model.advance() }
                        .padding(.top, 4)
                }
            }
            .animation(.easeInOut(duration: 0.25), value: flow.stage)
            .animation(.easeInOut(duration: 0.25), value: flow.waiting)
            .animation(.easeInOut(duration: 0.25), value: manual)
            .animation(.easeInOut(duration: 0.25), value: connection.engines)
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            connection.refresh()
        }
        .onChange(of: connection.engines) { _ in flow.repick() }
    }

    private func pick(_ p: OBPalette) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(Array(flow.choices.enumerated()), id: \.element) { index, engine in
                if flow.canPick(engine) {
                    OBRadioCard(title: engine.displayName, caption: flow.hint(for: engine),
                                isSelected: flow.picked == engine, keyNumber: index + 1) {
                        flow.select(engine)
                    }
                } else {
                    unavailable(engine, p)
                }
            }
        }
    }

    /// Not on this Mac: shown, never offered to install — one line and a
    /// quiet "Learn more" (Marcello, 2026-11-29).
    private func unavailable(_ engine: AIEngine, _ p: OBPalette) -> some View {
        HStack(spacing: 10) {
            Circle().strokeBorder(p.ink(0.18), lineWidth: 1.5).frame(width: 16, height: 16)
            VStack(alignment: .leading, spacing: 3) {
                Text(engine.displayName).obFont(13.5, 600).foregroundStyle(p.ink(0.45))
                Text(flow.hint(for: engine)).obFont(12).foregroundStyle(p.ink(0.4)).lineLimit(1)
            }
            Spacer(minLength: 8)
            link(L10n.t("ai.learnMore"), p) { flow.openDocs(engine) }
        }
        .padding(.vertical, 10)
        .padding(.horizontal, 12)
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(p.ink(0.07), lineWidth: 1))
    }

    private func signIn(_ p: OBPalette) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text(flow.picked.name).obFont(13, 600).foregroundStyle(p.textPrimary)
                Text(flow.hint(for: flow.picked)).obFont(11.5).foregroundStyle(p.textTertiary).lineLimit(1)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(p.ink(0.05)))
            if flow.waiting {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.mini)
                    Text(L10n.t("ai.signIn.waiting")).obFont(11.5).foregroundStyle(p.textTertiary).lineLimit(1)
                    Spacer(minLength: 0)
                    if login.url != nil, !manual {
                        link(L10n.t("ai.signIn.openPage"), p) { manual = true; login.openPage() }
                    }
                }
                if manual, login.asksForCode {
                    TextField(L10n.t("ai.signIn.code"), text: $code)
                        .textFieldStyle(.plain)
                        .font(.system(size: 11.5, design: .monospaced))
                        .padding(.horizontal, 12)
                        .padding(.vertical, 9)
                        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(p.ink(0.05)))
                        .onSubmit { login.submit(code: code); code = "" }
                }
            }
        }
    }

    /// The pick, settled: the chosen card as the style step draws a chosen
    /// one, no ring, the check on its right (Marcello, 2026-11-29 — the big
    /// check read as strange in this column).
    private func connected(_ p: OBPalette) -> some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 3) {
                Text(flow.picked.displayName).obFont(13.5, 600).foregroundStyle(p.textPrimary)
                Text(account).obFont(12).foregroundStyle(p.ink(0.5)).lineLimit(1)
            }
            Spacer(minLength: 8)
            ConnectedCheck(color: p.dark ? Color(obHex: 0x7FE3A8) : p.success)
        }
        .padding(.vertical, 10)
        .padding(.horizontal, 12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(p.ink(0.78), lineWidth: 1))
    }

    private var account: String {
        [flow.picked == .chatgpt ? nil : flow.picked.name, connection.status(of: flow.picked).account]
            .compactMap { $0 }.joined(separator: " \u{00B7} ")
    }

    private func link(_ title: String, _ p: OBPalette, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title).obFont(12, 500).foregroundStyle(p.ink(0.6))
        }
        .buttonStyle(.plain)
        .onHover { inside in if inside { NSCursor.pointingHand.push() } else { NSCursor.pop() } }
    }
}

/// The connected card's check: pops in a beat after the card lands.
private struct ConnectedCheck: View {
    let color: Color
    @State private var shown = false

    var body: some View {
        OBIconView(icon: .check, size: 14, color: color)
            .scaleEffect(shown ? 1 : 0.4)
            .opacity(shown ? 1 : 0)
            .task {
                try? await Task.sleep(nanoseconds: 250_000_000)
                withAnimation(Motion.pop) { shown = true }
            }
    }
}

/// The step's picture: what AI adds — a spoken line sorted into sections.
struct AIPanel: View {
    var body: some View {
        // Talking, turned into to-dos — what AI adds (2026-11-24).
        TalkToTodosPreview()
            .frame(width: OBMetric.panelSize.width, height: OBMetric.panelSize.height)
    }
}
