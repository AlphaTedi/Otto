import AppKit
import SwiftUI

/// Which engines this Mac has, which one Otto uses, and whether AI powers are
/// on. `isPowered` is the one switch between the two experiences.
@MainActor
final class AIConnection: ObservableObject {
    static let shared = AIConnection()

    @Published private(set) var engines: [EngineStatus] = AIEngine.allCases.map { EngineStatus(engine: $0) }
    @Published private(set) var isChecking = false
    private var lastCheck = Date.distantPast
    private var signInWatch: Task<Void, Never>?

    var chosen: AIEngine? { AppState.shared.settings.aiEngine }

    func choose(_ engine: AIEngine?) {
        AppState.shared.updateSettings { $0.aiEngine = engine }
        objectWillChange.send()
    }

    func status(of engine: AIEngine) -> EngineStatus {
        #if DEBUG || OTTO_LAB
        if let staged = labStatuses?[engine] { return staged }
        #endif
        return engines.first { $0.engine == engine } ?? EngineStatus(engine: engine)
    }

    /// One engine checked again (the connect flow's watch while you install
    /// or sign in): the file check first, the CLI only once it is there.
    func refresh(_ engine: AIEngine) async {
        #if DEBUG || OTTO_LAB
        if labStatuses != nil { return }
        #endif
        let found = await EngineLocator.status(of: engine)
        if let index = engines.firstIndex(where: { $0.engine == engine }), engines[index] != found {
            engines[index] = found
        }
    }

    #if DEBUG || OTTO_LAB
    /// The dial kit's pretend Mac: what each engine looks like, without
    /// touching the real CLIs. Nil is the real Mac.
    @Published var labStatuses: [AIEngine: EngineStatus]?

    func labStage(_ statuses: [AIEngine: EngineStatus]?) {
        labStatuses = statuses
        objectWillChange.send()
    }

    /// The staged engine signs in (the dial kit's "Sign in" finishing).
    func labSignIn(_ engine: AIEngine) {
        guard var staged = labStatuses?[engine] else { return }
        staged.signedIn = true
        staged.account = engine == .claude ? "Pro" : "ChatGPT"
        labStatuses?[engine] = staged
    }
    #endif

    /// The engine to use right now: the chosen one, signed in.
    var activeEngine: AIEngine? {
        guard AIExperiment.isOn, let chosen, status(of: chosen).signedIn else { return nil }
        return chosen
    }

    var isPowered: Bool { activeEngine != nil }

    func refresh() {
        guard !isChecking else { return }
        isChecking = true
        Task {
            var found: [EngineStatus] = []
            for engine in AIEngine.allCases { found.append(await EngineLocator.status(of: engine)) }
            engines = found
            isChecking = false
            lastCheck = Date()
            // The first engine that is ready, when none was chosen yet.
            if chosen == nil, let ready = found.first(where: \.signedIn) { choose(ready.engine) }
        }
    }

    /// ChatGPT's sign-in changed: its row follows at once, no CLI to ask.
    func accountChanged() {
        if let index = engines.firstIndex(where: { $0.engine == .chatgpt }) {
            engines[index].path = "account"
            engines[index].signedIn = ChatGPTAccount.shared.isReady
        }
        objectWillChange.send()
    }

    /// "Continue with ChatGPT" went through: that is the choice.
    func accountReady() {
        UserDefaults.standard.set(true, forKey: AIExperiment.key)
        accountChanged()
        choose(.chatgpt)
    }

    func refreshIfStale() {
        if Date().timeIntervalSince(lastCheck) > 60 { refresh() }
    }

    /// A run found the sign-in gone, whatever the status said before.
    func markSignedOut(_ engine: AIEngine) {
        guard let index = engines.firstIndex(where: { $0.engine == engine }) else { return }
        engines[index].signedIn = false
    }

    /// The tool's own login, in Terminal (as Current.app does): Otto never
    /// handles the credentials. Watches for the result for two minutes.
    func signIn(_ engine: AIEngine) {
        guard let path = status(of: engine).path ?? EngineLocator.locate(engine) else {
            NSWorkspace.shared.open(engine.installURL)
            return
        }
        let script = FileManager.default.temporaryDirectory.appendingPathComponent("otto-sign-in-\(engine.rawValue).command")
        let quoted = ([path] + engine.loginArguments).map { "'" + $0.replacingOccurrences(of: "'", with: "'\\''") + "'" }
        let body = """
        #!/bin/zsh
        clear
        echo "Otto: signing in to \(engine.name) with your \(engine.plan)."
        echo "Otto never sees your credentials. Close this window when you are done."
        echo
        \(quoted.joined(separator: " "))
        """
        do {
            try body.write(to: script, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: script.path)
        } catch { return }
        NSWorkspace.shared.open(script)

        signInWatch?.cancel()
        signInWatch = Task { [weak self] in
            for _ in 0..<40 {
                try? await Task.sleep(nanoseconds: 3_000_000_000)
                guard !Task.isCancelled else { return }
                let status = await EngineLocator.status(of: engine)
                guard let self else { return }
                if let index = self.engines.firstIndex(where: { $0.engine == engine }) { self.engines[index] = status }
                if status.signedIn {
                    if self.chosen == nil { self.choose(engine) }
                    return
                }
            }
        }
    }
}
