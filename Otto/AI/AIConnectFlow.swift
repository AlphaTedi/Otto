import AppKit
import SwiftUI

// MARK: - Connect your AI: pick one, sign in, connected
//
// Marcello, 2026-11-29, after reading how Current.app does it: offer ONE AI,
// not two rows one under the other. The same stages in both places the AI
// is offered:
//
//   • the onboarding's AI step (AIStepContent), under its title, with the
//     window's footer button doing the stage's action;
//   • the last step of the "what's new" carousel (AIConnectStage), with the
//     carousel's footer doing it.
//
//   pick       Claude / ChatGPT as a radio list, each with what this Mac has.
//              Only one already on this Mac can be picked: Otto serves people
//              who have Claude Code or Codex, and never pushes installing one
//              (Marcello, 2026-11-29: a line to paste into Terminal is not for
//              Otto's people). With neither, the step says so in one line,
//              with a quiet "Learn more", and Continue goes on.
//   connect    Sign in: the tool's own login, run out of sight (CLILogin) —
//              what the person sees is the browser page. Watched until the
//              tool says signed in, then on by itself. Skipped when the pick
//              is already signed in.
//   connected  Otto's eyes turning into a check (OttoCheckMorph), one line.
//
// Never a lock: "Not now" leaves at every stage.

@MainActor
final class AIConnectFlow: ObservableObject {
    static let shared = AIConnectFlow()

    enum Stage: Int { case pick, connect, connected }

    @Published private(set) var stage: Stage = .pick
    @Published private(set) var picked: AIEngine = .claude
    /// Sign in was pressed: the browser is (or should be) on the sign-in page.
    @Published private(set) var waiting = false
    /// Which way the last stage change went, for the slide.
    private(set) var forward = true

    private var watch: Task<Void, Never>?
    private var connection: AIConnection { .shared }

    /// The two choices. ChatGPT is Codex — the same ChatGPT plan, through
    /// OpenAI's own CLI — until OpenAI approves Otto's browser sign-in.
    var choices: [AIEngine] { [.claude, Self.chatGPT] }
    static var chatGPT: AIEngine { ChatGPTAccount.isOffered ? .chatgpt : .codex }

    // MARK: State per engine

    enum Availability { case signedIn, installed, missing }

    func availability(of engine: AIEngine) -> Availability {
        if engine == .chatgpt { return ChatGPTAccount.shared.isReady ? .signedIn : .installed }
        let status = connection.status(of: engine)
        if status.signedIn { return .signedIn }
        return status.isInstalled ? .installed : .missing
    }

    func canPick(_ engine: AIEngine) -> Bool { availability(of: engine) != .missing }

    /// Neither is on this Mac: nothing to pick.
    var noneAvailable: Bool { !choices.contains(where: canPick) }

    /// The pick list's one line: where this Mac is.
    func hint(for engine: AIEngine) -> String {
        switch availability(of: engine) {
        case .signedIn:
            let account = connection.status(of: engine).account
            return [L10n.t("ai.pick.signedIn"), account].compactMap { $0 }.joined(separator: " \u{00B7} ")
        case .installed: return String(format: L10n.t("ai.pick.installed"), engine.name)
        case .missing: return String(format: L10n.t("ai.pick.missing"), engine.name)
        }
    }

    // MARK: Flow

    /// Back to the pick, the best choice selected: the one in use, else one
    /// signed in, else one installed.
    func reset() {
        stopWatching()
        CLILogin.shared.cancel()
        stage = .pick
        waiting = false
        forward = true
        repick()
        connection.refreshIfStale()
    }

    /// The selection follows what this Mac has: never a choice that can't be made.
    func repick() {
        if let active = connection.activeEngine, choices.contains(active) { picked = active; return }
        if canPick(picked) { return }
        picked = choices.sorted { rank($0) < rank($1) }.first ?? .claude
    }

    private func rank(_ engine: AIEngine) -> Int {
        switch availability(of: engine) {
        case .signedIn: return 0
        case .installed: return 1
        case .missing: return 2
        }
    }

    func select(_ engine: AIEngine) {
        guard stage == .pick, choices.contains(engine), canPick(engine) else { return }
        withAnimation(Motion.appear) { picked = engine }
    }

    /// ↑ ↓ on the pick list.
    func moveSelection(by delta: Int) {
        guard let index = choices.firstIndex(of: picked) else { return }
        select(choices[(index + delta + choices.count) % choices.count])
    }

    /// The stage's headline and line, the same in both hosts.
    var title: String {
        switch stage {
        case .pick: return L10n.t(noneAvailable ? "ai.connect.title" : "ai.pick.title")
        case .connect: return String(format: L10n.t("ai.signIn.title"), picked.displayName)
        case .connected: return String(format: L10n.t("ai.done.title"), picked.displayName)
        }
    }

    var body: String {
        switch stage {
        case .pick: return L10n.t(noneAvailable ? "ai.pick.none" : "ai.pick.body")
        case .connect: return String(format: L10n.t("ai.signIn.body"), picked.displayName)
        case .connected: return String(format: L10n.t("ai.done.body"), picked.plan)
        }
    }

    /// The host's main button title for the stage.
    var primaryTitle: String {
        switch stage {
        case .pick: return L10n.t("ob.continue")
        case .connect: return L10n.t(waiting ? "ai.signIn.again" : "ai.signIn")
        case .connected: return L10n.t("tour.start")
        }
    }

    /// The host's main button. Returns true when the flow is over: the host
    /// moves on (connected and pressed again, or nothing to connect).
    @discardableResult
    func primary() -> Bool {
        switch stage {
        case .pick:
            if noneAvailable { return true }
            go(to: availability(of: picked) == .signedIn ? .connected : .connect, forward: true)
        case .connect:
            signIn()
        case .connected:
            return true
        }
        return false
    }

    /// The host's Back. Returns false at the pick: the host goes back itself.
    func back() -> Bool {
        switch stage {
        case .pick: return false
        case .connect, .connected:
            CLILogin.shared.cancel()
            waiting = false
            go(to: .pick, forward: false)
            return true
        }
    }

    private func go(to next: Stage, forward: Bool) {
        self.forward = forward
        withAnimation(Motion.contentHug) { stage = next }
        if next == .connected { use(picked) }
        if next == .connect { startWatching() } else { stopWatching() }
    }

    /// Choosing it is the yes: AI powers on, this engine in use.
    private func use(_ engine: AIEngine) {
        UserDefaults.standard.set(true, forKey: AIExperiment.key)
        connection.choose(engine)
    }

    // MARK: Actions

    /// Where to get it, for the quiet "Learn more" on a row this Mac lacks.
    func openDocs(_ engine: AIEngine) { NSWorkspace.shared.open(engine.installURL) }

    /// The tool's own login, out of sight (CLILogin): the browser opens.
    func signIn() {
        waiting = true
        #if DEBUG || OTTO_LAB
        if connection.labStatuses != nil {
            // The dial kit: "signs in" a few seconds later.
            let engine = picked
            Task { [weak self] in
                try? await Task.sleep(nanoseconds: 3_000_000_000)
                self?.connection.labSignIn(engine)
            }
            return
        }
        #endif
        if picked == .chatgpt { ChatGPTAccount.shared.signIn(); return }
        guard let path = connection.status(of: picked).path ?? EngineLocator.locate(picked) else { return }
        CLILogin.shared.start(picked, path: path)
    }

    #if DEBUG || OTTO_LAB
    /// The dial kit's stages, on its pretend Mac.
    func labStage(_ stage: Stage, picked: AIEngine) {
        reset()
        self.picked = picked
        self.stage = stage
        if stage == .connect { startWatching() }
    }
    #endif

    // MARK: Watching

    /// While the connect stage is up: signed in? Every second. Signed in moves
    /// on by itself, and the sign-in run is closed.
    private func startWatching() {
        stopWatching()
        watch = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 1_000_000_000)
                guard let self, !Task.isCancelled, self.stage == .connect else { return }
                await self.connection.refresh(self.picked)
                if self.availability(of: self.picked) == .signedIn {
                    self.waiting = false
                    CLILogin.shared.cancel()
                    self.go(to: .connected, forward: true)
                    return
                }
            }
        }
    }

    private func stopWatching() {
        watch?.cancel()
        watch = nil
    }

    // MARK: Keys (both hosts)

    /// ↑ ↓ and 1 / 2 on the pick. ⏎, ← and Esc stay the host's.
    func handleKey(keyCode: UInt16) -> Bool {
        guard stage == .pick else { return false }
        switch keyCode {
        case 126: moveSelection(by: -1)          // ↑
        case 125: moveSelection(by: 1)           // ↓
        case 18: select(choices[0])              // 1
        case 19: select(choices[1])              // 2
        default: return false
        }
        return true
    }
}
