import Foundation

/// The AI tools Otto can borrow. Each is the vendor's own, unmodified CLI.
enum AIEngine: String, Codable, CaseIterable, Identifiable, Sendable {
    /// ChatGPT, signed in in the browser (ChatGPTAccount): no CLI, no app.
    case chatgpt
    case claude, codex

    var id: String { rawValue }

    /// An account Otto signs in to itself, not a tool on this Mac.
    var isAccount: Bool { self == .chatgpt }

    var name: String {
        switch self {
        case .chatgpt: return "ChatGPT"
        case .claude: return "Claude Code"
        case .codex:  return "Codex"
        }
    }

    /// What people call it: the product their plan is for.
    var displayName: String {
        switch self {
        case .chatgpt, .codex: return "ChatGPT"
        case .claude: return "Claude"
        }
    }

    /// Who makes it, for "a free app from …".
    var vendor: String {
        switch self {
        case .claude: return "Anthropic"
        case .chatgpt, .codex: return "OpenAI"
        }
    }

    /// Whose plan pays: what the user recognises.
    var plan: String {
        switch self {
        case .claude: return "Claude subscription"
        case .chatgpt, .codex: return "ChatGPT plan"
        }
    }

    var installURL: URL {
        switch self {
        case .chatgpt: return URL(string: "https://chatgpt.com")!
        case .claude: return URL(string: "https://claude.com/product/claude-code")!
        case .codex:  return URL(string: "https://developers.openai.com/codex/cli")!
        }
    }

    /// The vendor's own install line, shown to copy into Terminal as
    /// Current.app does — Otto never installs anything itself. Codex comes
    /// from Homebrew where there is one, otherwise from npm.
    var installCommand: String {
        switch self {
        case .chatgpt: return ""
        case .claude: return "curl -fsSL https://claude.ai/install.sh | bash"
        case .codex:
            let fm = FileManager.default
            let brew = ["/opt/homebrew/bin/brew", "/usr/local/bin/brew"].contains { fm.isExecutableFile(atPath: $0) }
            let npm = ["/opt/homebrew/bin/npm", "/usr/local/bin/npm"].contains { fm.isExecutableFile(atPath: $0) }
            return !brew && npm ? "npm install -g @openai/codex" : "brew install --cask codex"
        }
    }

    /// The tool's own sign-in, run in Terminal: Otto never sees the result.
    var loginArguments: [String] {
        switch self {
        case .chatgpt: return []
        case .claude: return ["auth", "login"]
        case .codex:  return ["login"]
        }
    }

    fileprivate var binaryName: String { rawValue }

    /// Beyond PATH, which an app started from Finder does not get from the
    /// shell. Codex also ships inside the ChatGPT app, off any PATH.
    fileprivate var extraLocations: [String] {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let common = ["\(home)/.local/bin", "/opt/homebrew/bin", "/usr/local/bin", "\(home)/.npm-global/bin"]
            .map { "\($0)/\(binaryName)" }
        switch self {
        case .chatgpt: return []
        case .claude: return common + ["\(home)/.claude/local/claude"]
        case .codex:  return common + ["/Applications/ChatGPT.app/Contents/Resources/codex-cli/bin/codex",
                                       "/Applications/Codex.app/Contents/Resources/codex-cli/bin/codex"]
        }
    }
}

/// What Otto knows about one engine on this Mac. Never a credential: only
/// whether the tool says it is signed in, and with which plan.
struct EngineStatus: Equatable, Identifiable, Sendable {
    let engine: AIEngine
    var path: String?
    var version: String?
    var signedIn = false
    /// "Pro", "ChatGPT" — what the tool reports, for the row's subtitle.
    var account: String?

    var id: AIEngine { engine }
    var isInstalled: Bool { path != nil }
}

enum EngineLocator {
    nonisolated static func locate(_ engine: AIEngine) -> String? {
        guard !engine.isAccount else { return nil }
        let fm = FileManager.default
        let path = ProcessInfo.processInfo.environment["PATH"] ?? ""
        let fromPath = path.split(separator: ":").map { "\($0)/\(engine.binaryName)" }
        return (fromPath + engine.extraLocations).first { fm.isExecutableFile(atPath: $0) }
    }

    /// Installed? Signed in? The same read-only checks Current.app uses:
    /// `claude auth status --json` (only its non-secret fields) and the exit
    /// code of `codex login status`.
    nonisolated static func status(of engine: AIEngine) async -> EngineStatus {
        var status = EngineStatus(engine: engine)
        if engine.isAccount {
            // Always "there": signing in is all it takes.
            status.path = "account"
            status.signedIn = await MainActor.run { ChatGPTAccount.shared.isReady }
            return status
        }
        guard let path = locate(engine) else { return status }
        status.path = path
        let version = await ProcessRunner.run(path, ["--version"], timeout: 10)
        status.version = version.stdout.split(separator: "\n").first.map {
            $0.split(separator: " ").first { $0.first?.isNumber == true }.map(String.init) ?? String($0)
        }
        switch engine {
        case .chatgpt: break
        case .claude:
            let result = await ProcessRunner.run(path, ["auth", "status", "--json"], timeout: 10)
            if let object = try? JSONSerialization.jsonObject(with: Data(result.stdout.utf8)) as? [String: Any] {
                status.signedIn = object["loggedIn"] as? Bool ?? false
                status.account = (object["subscriptionType"] as? String)?.capitalized
            }
        case .codex:
            let result = await ProcessRunner.run(path, ["login", "status"], timeout: 10)
            status.signedIn = result.status == 0
            let text = result.stdout + result.stderr
            status.account = text.contains("ChatGPT") ? "ChatGPT" : (text.contains("API key") ? "API key" : nil)
        }
        return status
    }
}
