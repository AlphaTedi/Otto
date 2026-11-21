import SwiftUI

/// Settings › AI: which of the user's own AI tools Otto borrows, and whether
/// AI powers are on at all (Otto/AI, docs/AI_PLAN.md).
struct AISettingsView: View {
    @ObservedObject private var connection = AIConnection.shared
    @ObservedObject private var account = ChatGPTAccount.shared
    @AppStorage(AIExperiment.key) private var aiPowers = false
    @State private var trial: String?
    @State private var trying = false

    var body: some View {
        SettingsPage(section: .ai) {
            Section {
                SettingRow(title: "AI powers (experiment)",
                           subtitle: "Sort spoken to-dos into sections and dates, summarise meetings.") {
                    RowSwitch(label: "AI powers", isOn: $aiPowers)
                }
            } footer: {
                Text("Otto uses the AI you already pay for, through its own app on this Mac. Only the text a feature needs is sent to it — never your files. Speech is always transcribed on this Mac.")
            }

            Section {
                ForEach(connection.engines) { status in
                    engineRow(status)
                }
                HStack {
                    Spacer()
                    if connection.isChecking { ProgressView().controlSize(.small) }
                    Button("Check Again") { connection.refresh() }
                        .disabled(connection.isChecking)
                }
            } header: {
                Text("Your AI")
            } footer: {
                Text("Signing in happens in the tool's own login, in Terminal. Otto never sees or stores your credentials.")
            }

            if aiPowers {
                DictationSettingsSection()
            }

            if aiPowers {
                Section {
                    HStack {
                        Button(trying ? "Trying\u{2026}" : "Try It") { tryIt() }
                            .disabled(trying || connection.activeEngine == nil)
                        Spacer()
                    }
                    if let trial {
                        Text(trial)
                            .font(.callout.monospaced())
                            .foregroundStyle(.secondary)
                            .textSelection(.enabled)
                    }
                } header: {
                    Text("Test")
                } footer: {
                    Text("Sends one made-up sentence and shows the to-dos that come back.")
                }
            }
        }
        .onAppear { connection.refresh() }
    }

    @ViewBuilder
    private func engineRow(_ status: EngineStatus) -> some View {
        if status.engine == .chatgpt { chatGPTRow } else { toolRow(status) }
    }

    /// ChatGPT signed in in the browser: OpenAI's own copy for plan usage.
    private var chatGPTRow: some View {
        SettingRow(title: "ChatGPT", subtitle: connection.caption(for: .chatgpt)) {
            switch account.state {
            case .signedOut, .planDisabled:
                Button(L10n.t("chatgpt.continue")) { connection.act(on: .chatgpt) }
            case .signingIn:
                ProgressView().controlSize(.small)
            case .ready:
                HStack {
                    Link(L10n.t("chatgpt.manageUsage"), destination: ChatGPTAccount.manageUsage)
                    if connection.chosen == .chatgpt {
                        StatusLabel(text: "In use", icon: "checkmark.circle.fill").foregroundStyle(.secondary)
                    } else {
                        Button("Use") { connection.choose(.chatgpt) }
                    }
                    Button(L10n.t("chatgpt.signOut")) { account.signOut() }
                }
            }
        }
    }

    @ViewBuilder
    private func toolRow(_ status: EngineStatus) -> some View {
        let engine = status.engine
        SettingRow(title: engine.name, subtitle: subtitle(status)) {
            if !status.isInstalled {
                Button("Get \(engine.name)\u{2026}") { NSWorkspace.shared.open(engine.installURL) }
            } else if !status.signedIn {
                Button("Sign In\u{2026}") { connection.signIn(engine) }
            } else if connection.chosen == engine {
                StatusLabel(text: "In use", icon: "checkmark.circle.fill")
                    .foregroundStyle(.secondary)
            } else {
                Button("Use") { connection.choose(engine) }
            }
        }
    }

    private func subtitle(_ status: EngineStatus) -> String {
        guard status.isInstalled else { return "Not installed" }
        let version = status.version.map { " \($0)" } ?? ""
        guard status.signedIn else { return "Installed\(version) · not signed in" }
        let account = status.account.map { " · \($0)" } ?? ""
        return "Signed in with your \(status.engine.plan)\(account)"
    }

    private func tryIt() {
        guard let engine = connection.activeEngine else { return }
        trying = true
        trial = nil
        let sections = TodoStore.shared.visibleCollections.map { AITasks.Section(id: $0.id, name: $0.name) }
        let names = Dictionary(sections.map { ($0.id, $0.name) }, uniquingKeysWith: { a, _ in a })
        let started = Date()
        Task {
            do {
                let todos = try await AITasks.extractTodos(
                    from: "Tomorrow I need to call the dentist, then buy milk and eggs, and on Friday send the slides to Anna.",
                    sections: sections, engine: engine)
                let lines = todos.map { todo in
                    let due = todo.dueDate.map { " · " + NLDateParser.token(for: $0) } ?? ""
                    let section = todo.collectionID.flatMap { names[$0] }.map { " → \($0)" } ?? ""
                    return "• \(todo.title)\(due)\(section)"
                }
                trial = lines.joined(separator: "\n") + String(format: "\n(%.1f s, %@)", Date().timeIntervalSince(started), engine.name)
            } catch AIRunner.Failure.notSignedIn {
                connection.markSignedOut(engine)
                trial = "\(engine.name) needs you to sign in again."
            } catch {
                trial = "Failed: \(error)"
            }
            trying = false
        }
    }
}
