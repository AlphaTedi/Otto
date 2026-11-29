import AppKit
import SwiftUI

// MARK: - Connect your AI: pick one, connect it, done
//
// Marcello, 2026-11-29, after reading how Current.app does it: offer ONE AI,
// not two rows one under the other. Current's "Pick your coding agent" is a
// choice of one; signing in is that tool's own login in Terminal; installing
// is the vendor's own line to copy (Current installs nothing itself). The
// same three stages in both places the AI is offered:
//
//   • the onboarding's AI step (AIStepContent), under its title, with the
//     window's footer button doing the stage's action;
//   • the last step of the "what's new" carousel (AIConnectStage), with the
//     carousel's footer doing it.
//
//   pick       Claude / ChatGPT as a radio list, each with what this Mac has
//              ("Signed in", "Installed", "Not installed"). Continue.
//   connect    for the picked one: Not installed → its install line to copy
//              (⏎ copies), watched until it appears; signed out → Sign in,
//              which opens the tool's own login in Terminal, watched until it
//              says signed in. Skipped when the pick is already signed in.
//   connected  a check and what is connected; the host's last button.
//
// Never a lock: "Not now" leaves at every stage, and the local features
// work without any of it.

@MainActor
final class AIConnectFlow: ObservableObject {
    static let shared = AIConnectFlow()

    enum Stage: Int { case pick, connect, connected }

    @Published private(set) var stage: Stage = .pick
    @Published private(set) var picked: AIEngine = .claude
    /// Sign in was pressed: Terminal is open on the tool's login.
    @Published private(set) var waiting = false
    /// The install line was just copied (the ✓ in its box, the button's title).
    @Published private(set) var copied = false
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

    /// The pick list's second line: what the plan is, and where this Mac is.
    func hint(for engine: AIEngine) -> String {
        let plan = String(format: L10n.t("ai.pick.plan"), engine.plan)
        switch availability(of: engine) {
        case .signedIn: return plan + " \u{00B7} " + L10n.t("ai.pick.signedIn")
        case .installed: return plan
        case .missing: return plan + " \u{00B7} " + String(format: L10n.t("ai.pick.missing"), engine.name)
        }
    }

    // MARK: Flow

    /// Back to the pick, the best choice selected: the one in use, else one
    /// signed in, else one installed, else Claude.
    func reset() {
        stopWatching()
        stage = .pick
        waiting = false
        copied = false
        forward = true
        let ranked = choices.sorted { rank($0) < rank($1) }
        picked = connection.activeEngine.flatMap { choices.contains($0) ? $0 : nil } ?? ranked.first ?? .claude
        connection.refreshIfStale()
    }

    private func rank(_ engine: AIEngine) -> Int {
        switch availability(of: engine) {
        case .signedIn: return 0
        case .installed: return 1
        case .missing: return 2
        }
    }

    func select(_ engine: AIEngine) {
        guard stage == .pick, choices.contains(engine) else { return }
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
        case .pick: return L10n.t("ai.pick.title")
        case .connect:
            return availability(of: picked) == .missing
                ? String(format: L10n.t("ai.install.title"), picked.name)
                : String(format: L10n.t("ai.signIn.title"), picked.displayName)
        case .connected: return String(format: L10n.t("ai.done.title"), picked.displayName)
        }
    }

    var body: String {
        switch stage {
        case .pick: return L10n.t("ai.pick.body")
        case .connect:
            return availability(of: picked) == .missing
                ? String(format: L10n.t("ai.install.body"), picked.displayName, picked.name, picked.vendor)
                : String(format: L10n.t("ai.signIn.body"), picked.name)
        case .connected: return String(format: L10n.t("ai.done.body"), picked.plan)
        }
    }

    /// The host's main button title for the stage.
    var primaryTitle: String {
        switch stage {
        case .pick: return L10n.t("ob.continue")
        case .connect:
            switch availability(of: picked) {
            case .missing: return L10n.t(copied ? "ai.install.copied" : "ai.install.copy")
            case .installed: return L10n.t(waiting ? "ai.signIn.again" : "ai.signIn")
            case .signedIn: return L10n.t("ob.continue")
            }
        case .connected: return L10n.t("tour.start")
        }
    }

    /// The host's main button. Returns true when the flow is over (connected,
    /// and pressed again): the host moves on.
    @discardableResult
    func primary() -> Bool {
        switch stage {
        case .pick:
            go(to: availability(of: picked) == .signedIn ? .connected : .connect, forward: true)
        case .connect:
            switch availability(of: picked) {
            case .missing: copyInstall()
            case .installed: signIn()
            case .signedIn: go(to: .connected, forward: true)
            }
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
            stopWatching()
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

    func copyInstall() {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(picked.installCommand, forType: .string)
        copied = true
        Task { [weak self] in
            try? await Task.sleep(nanoseconds: 2_000_000_000)
            self?.copied = false
        }
    }

    /// Terminal, for a person who has never opened it.
    func openTerminal() {
        NSWorkspace.shared.open(URL(fileURLWithPath: "/System/Applications/Utilities/Terminal.app"))
    }

    func openDocs() { NSWorkspace.shared.open(picked.installURL) }

    /// The tool's own login, in Terminal (AIConnection.signIn).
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
        if picked == .chatgpt { ChatGPTAccount.shared.signIn() } else { connection.signIn(picked) }
    }

    #if DEBUG || OTTO_LAB
    /// The dial kit's stages, on its pretend Mac.
    func labStage(_ stage: Stage, picked: AIEngine, waiting: Bool = false) {
        reset()
        self.picked = picked
        self.stage = stage
        self.waiting = waiting
        if stage == .connect { startWatching() }
    }
    #endif

    // MARK: Watching

    /// While the connect stage is up: installed? signed in? Every 2 s — the
    /// file check is free, the CLI is asked only once the tool is there.
    /// Signed in moves on by itself.
    private func startWatching() {
        stopWatching()
        watch = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 2_000_000_000)
                guard let self, !Task.isCancelled, self.stage == .connect else { return }
                await self.connection.refresh(self.picked)
                if self.availability(of: self.picked) == .signedIn {
                    self.waiting = false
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

    /// ↑ ↓ and 1 / 2 on the pick; C copies the install line, T opens
    /// Terminal. ⏎, ← and Esc stay the host's.
    func handleKey(keyCode: UInt16) -> Bool {
        switch (stage, keyCode) {
        case (.pick, 126): moveSelection(by: -1)                          // ↑
        case (.pick, 125): moveSelection(by: 1)                           // ↓
        case (.pick, 18): select(choices[0])                              // 1
        case (.pick, 19): select(choices[1])                              // 2
        case (.connect, 8) where availability(of: picked) == .missing:   // C
            copyInstall()
        case (.connect, 17) where availability(of: picked) == .missing:  // T
            openTerminal()
        default: return false
        }
        return true
    }
}
