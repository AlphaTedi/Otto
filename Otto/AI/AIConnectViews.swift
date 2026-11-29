import SwiftUI

// MARK: - "Connect your AI", in every place it is offered
//
// Marcello, 2026-11-21: the local features (dictation anywhere, meeting
// recording and transcripts) work for everyone; Claude or ChatGPT, on the
// plan the person already pays for, adds the intelligence — sorting into
// sections and dates, meeting summaries and their to-dos, Ask. The same
// rows are offered three times:
//
//   • onboarding, its own step after the permissions (AIStepContent);
//   • the last step of the "what's new" carousel, for people who update
//     (AIConnectStage in DSFeatureCarousel);
//
// Both walk AIConnectFlow (2026-11-29): pick one, connect it, done.
//   • where a feature would have used it, a quiet invite that can be
//     closed (AIInvite) — never a lock.
//
// One state machine per engine: not on this Mac → Install; installed and
// signed out → Connect (its own login, in Terminal); signed in → Use, or
// Connected when it is the one in use.

extension AIConnection {
    enum Step: Equatable { case install, connect, use, connected }

    /// What the connect surfaces offer: ChatGPT always (a browser sign-in,
    /// nothing to install); Claude only where Claude Code is already on
    /// this Mac — Anthropic allows no "sign in with Claude" in other apps.
    /// Codex is offered only when it is already signed in.
    var offered: [AIEngine] {
        [chatGPTEngine] + (status(of: .claude).isInstalled ? [.claude] : [])
    }

    /// The one "ChatGPT" row: the browser sign-in, or Codex when it is
    /// already signed in on this Mac and the sign-in is not — the same
    /// plan either way, so never two rows (Marcello, 2026-11-24).
    var chatGPTEngine: AIEngine {
        !ChatGPTAccount.shared.isReady && status(of: .codex).signedIn ? .codex : .chatgpt
    }

    func step(for engine: AIEngine) -> Step {
        if engine == .chatgpt {
            guard ChatGPTAccount.shared.isReady else { return .connect }
            return chosen == engine ? .connected : .use
        }
        let status = status(of: engine)
        if !status.isInstalled { return .install }
        if !status.signedIn { return .connect }
        return chosen == engine ? .connected : .use
    }

    /// The row's button. Using an engine also turns AI powers on: choosing
    /// one is the yes.
    func act(on engine: AIEngine) {
        switch step(for: engine) {
        case .install: NSWorkspace.shared.open(engine.installURL)
        case .connect:
            UserDefaults.standard.set(true, forKey: AIExperiment.key)
            if engine == .chatgpt { ChatGPTAccount.shared.signIn() } else { signIn(engine) }
        case .use:
            UserDefaults.standard.set(true, forKey: AIExperiment.key)
            choose(engine)
        case .connected: break
        }
    }

    static func title(of step: Step, engine: AIEngine) -> String {
        if engine == .chatgpt, step == .connect { return L10n.t("chatgpt.continue") }
        switch step {
        case .install: return L10n.t("ai.action.install")
        case .connect: return L10n.t("ai.action.connect")
        case .use: return L10n.t("ai.action.use")
        case .connected: return L10n.t("ai.action.connected")
        }
    }

    func caption(for engine: AIEngine) -> String {
        if engine == .chatgpt {
            let account = ChatGPTAccount.shared
            if let problem = account.problem { return problem }
            switch account.state {
            case .signedOut: return L10n.t("chatgpt.caption.signedOut")
            case .signingIn: return L10n.t("chatgpt.caption.signingIn")
            case .ready: return L10n.t("chatgpt.caption.ready")
            case .planDisabled: return L10n.t("chatgpt.err.plan")
            }
        }
        switch step(for: engine) {
        case .install: return String(format: L10n.t("ai.status.notInstalled"), engine.name)
        case .connect: return String(format: L10n.t("ai.status.signedOut"), engine.plan)
        case .use, .connected: return String(format: L10n.t("ai.status.ready"), engine.plan)
        }
    }

    /// Settings › AI, from an invite.
    static func openSettings() {
        AppState.shared.pendingSettingsSection = .ai
        SettingsWindowController.show()
    }
}

/// The carousel's last step (FeatureTour): the stage of AIConnectFlow in the
/// media card — the pick list, the sign-in, Otto turning into a check. Its
/// headline, line and footer button come from the flow too.
struct AIConnectStage: View {
    @ObservedObject private var flow = AIConnectFlow.shared
    @ObservedObject private var connection = AIConnection.shared
    @ObservedObject private var login = CLILogin.shared
    @Environment(\.dsPalette) private var palette

    var body: some View {
        ZStack {
            content
                .id(flow.stage)
                .transition(slide)
        }
        .padding(DSSpace.xxl)
        // Never a lock: a quiet way out under the stage (Esc does the same).
        .overlay(alignment: .bottom) {
            if flow.stage != .connected, !flow.noneAvailable {
                PrimaryActionButton(title: L10n.t("tour.notNow"), variant: .ghost, size: .xs) {
                    FeatureTour.shared.close()
                }
                .ottoTooltip(L10n.t("tour.notNow"), shortcut: "esc")
                .fixedSize()
                .padding(.bottom, DSSpace.xl)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        // The same wash as the carousel's other scenes; it turns green when
        // connected, as the onboarding's shortcut step does on success
        // (Marcello, 2026-11-29: the flat grey read as sad).
        .background {
            ZStack {
                wash(DSColor.CategoryPalette.purple)
                wash(DSColor.live).opacity(flow.stage == .connected ? 1 : 0)
            }
            .animation(Motion.morph, value: flow.stage)
        }
        .animation(Motion.appear, value: connection.engines)
        .onAppear { connection.refreshIfStale() }
        // Installed something meanwhile? The pick follows what is there.
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            connection.refresh()
        }
        .onChange(of: connection.engines) { _ in flow.repick() }
    }

    private func wash(_ color: Color) -> some View {
        LinearGradient(colors: [color.opacity(0.2), .clear], // ds-allow: the scenes' wash strength
                       startPoint: .topLeading, endPoint: .bottomTrailing)
    }

    @ViewBuilder
    private var content: some View {
        switch flow.stage {
        case .pick: pick
        case .connect: signIn
        case .connected: connected
        }
    }

    /// The page slides in the way you went, after the old one has gone:
    /// the old fades out fast and alone, so the two never show on top of
    /// each other (Marcello, 2026-11-29: a frame of both, overlapping).
    private var slide: AnyTransition {
        let out = AnyTransition.opacity.animation(Motion.fade)
        if Motion.isReduced { return .asymmetric(insertion: .opacity.animation(Motion.fade.delay(Motion.handoff)), removal: out) }
        let distance = DSSpace.xxl
        return .asymmetric(
            insertion: .opacity.combined(with: .offset(x: flow.forward ? distance : -distance))
                .animation(Motion.contentHug.delay(Motion.handoff)),
            removal: out)
    }

    // MARK: Pick

    private var pick: some View {
        VStack(spacing: DSSpace.m) {
            ForEach(Array(flow.choices.enumerated()), id: \.element) { index, engine in
                let available = flow.canPick(engine)
                DSRadioCard(title: engine.displayName, hint: flow.hint(for: engine),
                            isSelected: available && flow.picked == engine, isEnabled: available,
                            shortcut: "\(index + 1)") {
                    flow.select(engine)
                } trailing: {
                    if flow.availability(of: engine) == .signedIn {
                        DockIcon(.check, size: 13).foregroundStyle(DSColor.live)
                    } else if !available {
                        // Low profile: where to get it, never an install line.
                        PrimaryActionButton(title: L10n.t("ai.learnMore"), variant: .ghost, size: .xs) {
                            flow.openDocs(engine)
                        }
                        .fixedSize()
                    }
                }
            }
        }
        .frame(maxWidth: DSSize.controlXL * 9, maxHeight: .infinity)
    }

    // MARK: Sign in

    @State private var code = ""
    @State private var manual = false

    private var signIn: some View {
        VStack(alignment: .leading, spacing: DSSpace.xl) {
            HStack(spacing: DSSpace.l) {
                VStack(alignment: .leading, spacing: DSSpace.xxs) {
                    Text(flow.picked.name)
                        .font(DSType.label)
                        .foregroundStyle(palette.textPrimary)
                    Text(flow.hint(for: flow.picked))
                        .font(DSType.caption)
                        .foregroundStyle(palette.textTertiary)
                        .lineLimit(1)
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, DSSpace.xl)
            .padding(.vertical, DSSpace.l)
            .background(DSShape.squircle(DSRadius.row).fill(palette.rowFocus))
            if flow.waiting {
                HStack(spacing: DSSpace.m) {
                    ProgressView().controlSize(.mini)
                    Text(L10n.t("ai.signIn.waiting"))
                        .font(DSType.caption)
                        .foregroundStyle(palette.textTertiary)
                        .lineLimit(1)
                    Spacer(minLength: DSSpace.m)
                    if login.url != nil, !manual {
                        // The browser didn't come up: its page by hand, and
                        // the code that page shows, pasted back here.
                        PrimaryActionButton(title: L10n.t("ai.signIn.openPage"), variant: .ghost, size: .xs) {
                            manual = true
                            login.openPage()
                        }
                        .fixedSize()
                    }
                }
                .transition(.opacity)
                if manual, login.asksForCode {
                    TextField(L10n.t("ai.signIn.code"), text: $code)
                        .textFieldStyle(.plain)
                        .font(DSType.code)
                        .foregroundStyle(palette.textPrimary)
                        .padding(.horizontal, DSSpace.xl)
                        .padding(.vertical, DSSpace.m)
                        .background(DSShape.squircle(DSRadius.row).fill(palette.fieldWell))
                        .onSubmit { login.submit(code: code); code = "" }
                        .transition(.opacity)
                }
            }
        }
        .frame(maxWidth: DSSize.controlXL * 9, maxHeight: .infinity)
        .animation(Motion.appear, value: flow.waiting)
        .animation(Motion.appear, value: manual)
    }

    // MARK: Connected

    private var connected: some View {
        VStack(spacing: DSSpace.l) {
            OttoCheckMorph(color: palette.textPrimary)
            Text(account)
                .font(DSType.caption)
                .foregroundStyle(palette.textTertiary)
                .lineLimit(1)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    /// "Claude Code · Pro": what the tool says about the plan.
    private var account: String {
        let status = connection.status(of: flow.picked)
        return [flow.picked == .chatgpt ? nil : flow.picked.name, status.account].compactMap { $0 }
            .joined(separator: " \u{00B7} ")
    }
}

/// Where a feature would have used AI and none is connected: one line, a
/// Connect that opens Settings › AI, and ✕ to never see this one again.
struct AIInvite: View {
    /// Which invite, so closing one does not close the others.
    let id: String
    let text: String
    @ObservedObject private var connection = AIConnection.shared
    @AppStorage("aiInvitesClosed") private var closed = ""
    @Environment(\.dsPalette) private var palette

    var body: some View {
        if !connection.isPowered, !closed.split(separator: ",").contains(Substring(id)) {
            HStack(spacing: DSSpace.m) {
                OttoIcon("sparkles", pointSize: 12).foregroundStyle(palette.textTertiary)
                Text(text)
                    .font(DSType.meta)
                    .foregroundStyle(palette.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: DSSpace.m)
                PrimaryActionButton(title: L10n.t("ai.action.connect"), variant: .ghost, size: .xs) {
                    AIConnection.openSettings()
                }
                .fixedSize()
                Button { closed = closed.isEmpty ? id : closed + "," + id } label: {
                    OttoIcon("xmark", pointSize: 10)
                }
                .buttonStyle(DSButtonStyle(variant: .ghost, size: .xs, square: true))
                .ottoTooltip(L10n.t("voice.close"))
            }
            .padding(.leading, DSSpace.l)
            .padding(.trailing, DSSpace.xs)
            .padding(.vertical, DSSpace.xs)
            .background(DSShape.squircle(DSRadius.row).fill(palette.card))
            .transition(.opacity)
        }
    }
}
