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
/// media card — the pick list, the install line or the sign-in, the check.
/// Its headline, line and footer button come from the flow too.
struct AIConnectStage: View {
    @ObservedObject private var flow = AIConnectFlow.shared
    @ObservedObject private var connection = AIConnection.shared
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
            if flow.stage != .connected {
                PrimaryActionButton(title: L10n.t("tour.notNow"), variant: .ghost, size: .xs) {
                    FeatureTour.shared.close()
                }
                .ottoTooltip(L10n.t("tour.notNow"), shortcut: "esc")
                .fixedSize()
                .padding(.bottom, DSSpace.xl)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .animation(Motion.appear, value: connection.engines)
        .onAppear { connection.refreshIfStale() }
    }

    @ViewBuilder
    private var content: some View {
        switch flow.stage {
        case .pick: pick
        case .connect: connect
        case .connected: connected
        }
    }

    private var slide: AnyTransition {
        if Motion.isReduced { return .opacity }
        let distance = DSSpace.xxl
        return .asymmetric(insertion: .opacity.combined(with: .offset(x: flow.forward ? distance : -distance)),
                           removal: .opacity.combined(with: .offset(x: flow.forward ? -distance : distance)))
    }

    // MARK: Pick

    private var pick: some View {
        VStack(spacing: DSSpace.m) {
            ForEach(Array(flow.choices.enumerated()), id: \.element) { index, engine in
                DSRadioCard(title: engine.displayName, hint: flow.hint(for: engine),
                            isSelected: flow.picked == engine, shortcut: "\(index + 1)") {
                    flow.select(engine)
                } trailing: {
                    if flow.availability(of: engine) == .signedIn {
                        DockIcon(.check, size: 13).foregroundStyle(DSColor.live)
                    }
                }
            }
        }
        .frame(maxWidth: DSSize.controlXL * 9, maxHeight: .infinity)
    }

    // MARK: Connect

    @ViewBuilder
    private var connect: some View {
        if flow.availability(of: flow.picked) == .missing { install } else { signIn }
    }

    private var install: some View {
        VStack(alignment: .leading, spacing: DSSpace.xl) {
            HStack(spacing: DSSpace.m) {
                Text(flow.picked.installCommand)
                    .font(DSType.code)
                    .foregroundStyle(palette.textPrimary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .textSelection(.enabled)
                Spacer(minLength: DSSpace.m)
                DSCopyButton(copied: flow.copied, size: .xs) { flow.copyInstall() }
                    .ottoTooltip(L10n.t("ai.install.copy"), shortcut: "C")
            }
            .padding(.leading, DSSpace.xl)
            .padding(.trailing, DSSpace.xs)
            .padding(.vertical, DSSpace.xs)
            .background(DSShape.squircle(DSRadius.row).fill(palette.fieldWell))
            HStack(spacing: DSSpace.xs) {
                PrimaryActionButton(title: L10n.t("ai.install.terminal"), variant: .outline, size: .xs) {
                    flow.openTerminal()
                }
                .ottoTooltip(L10n.t("ai.install.terminal"), shortcut: "T")
                .fixedSize()
                PrimaryActionButton(title: L10n.t("ai.install.docs"), variant: .ghost, size: .xs) {
                    flow.openDocs()
                }
                .fixedSize()
                Spacer(minLength: 0)
            }
            waitingLine(String(format: L10n.t("ai.install.waiting"), flow.picked.name))
        }
        // The whole install line, untruncated.
        .frame(maxWidth: DSSize.controlXL * 10, maxHeight: .infinity)
    }

    private var signIn: some View {
        VStack(alignment: .leading, spacing: DSSpace.xl) {
            HStack(spacing: DSSpace.l) {
                VStack(alignment: .leading, spacing: DSSpace.xxs) {
                    Text(flow.picked.name)
                        .font(DSType.label)
                        .foregroundStyle(palette.textPrimary)
                    Text(versioned(L10n.t("ai.signIn.ready")))
                        .font(DSType.caption)
                        .foregroundStyle(palette.textTertiary)
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, DSSpace.xl)
            .padding(.vertical, DSSpace.l)
            .background(DSShape.squircle(DSRadius.row).fill(palette.rowFocus))
            if flow.waiting {
                waitingLine(L10n.t("ai.signIn.waiting"))
                    .transition(.opacity)
            }
        }
        .frame(maxWidth: DSSize.controlXL * 9, maxHeight: .infinity)
        .animation(Motion.appear, value: flow.waiting)
    }

    private func versioned(_ text: String) -> String {
        guard let version = connection.status(of: flow.picked).version else { return text }
        return "v\(version) \u{00B7} " + text
    }

    private func waitingLine(_ text: String) -> some View {
        HStack(spacing: DSSpace.m) {
            ProgressView().controlSize(.mini)
            Text(text)
                .font(DSType.caption)
                .foregroundStyle(palette.textTertiary)
        }
    }

    // MARK: Connected

    private var connected: some View {
        VStack(spacing: DSSpace.l) {
            ZStack {
                Circle().fill(DSColor.live.opacity(0.16)) // ds-allow: success halo
                DockIcon(.check, size: 20).foregroundStyle(DSColor.live)
            }
            .frame(width: DSSize.controlXL, height: DSSize.controlXL)
            VStack(spacing: DSSpace.xxs) {
                Text(flow.picked.displayName)
                    .font(DSType.label)
                    .foregroundStyle(palette.textPrimary)
                Text(account)
                    .font(DSType.caption)
                    .foregroundStyle(palette.textTertiary)
            }
            Text(L10n.t("ai.done.change"))
                .font(DSType.caption)
                .foregroundStyle(palette.textTertiary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    /// "Claude Code · Pro", what the tool says about the plan.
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
