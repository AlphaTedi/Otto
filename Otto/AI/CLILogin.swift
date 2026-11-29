import AppKit
import Foundation

// MARK: - The tool's own sign-in, without Terminal on screen
//
// Marcello, 2026-11-29: Otto's people are not all technical — a Terminal
// window popping up mid-onboarding reads as something gone wrong. So the
// vendor's own login runs here, out of sight, and what the person sees is
// only the browser page it opens (as Current.app does for its cloud agents):
//
//   claude auth login   inside a pseudo-terminal (`script`: Claude Code
//                       wants one), which opens the browser itself. If the
//                       browser didn't open, the address it prints is a page
//                       that shows a code to paste back — `submit(code:)`
//                       types it at its "Paste code here if prompted >".
//   codex login         plain pipes; it opens the browser itself and waits
//                       on its own localhost callback.
//
// Otto never sees a credential: the tool writes its own sign-in where it
// always does; AIConnectFlow watches `auth status` until it says signed in.

@MainActor
final class CLILogin: ObservableObject {
    static let shared = CLILogin()

    /// The sign-in page the tool printed, for "Didn't open? Open it".
    @Published private(set) var url: URL?
    /// The tool asks for the code its sign-in page shows (Claude Code).
    @Published private(set) var asksForCode = false
    @Published private(set) var isRunning = false

    private var process: Process?
    private var input: FileHandle?
    private var output = ""
    private var timeout: Task<Void, Never>?

    func start(_ engine: AIEngine, path: String) {
        cancel()
        let process = Process()
        let quoted = "'" + path.replacingOccurrences(of: "'", with: "'\\''") + "'"
        switch engine {
        case .claude:
            // macOS's `script` gives it a terminal; `cat` keeps a real stdin
            // open behind it (script quits on a bare pipe), for the code.
            process.executableURL = URL(fileURLWithPath: "/bin/sh")
            process.arguments = ["-c", "cat | /usr/bin/script -q /dev/null /bin/sh -c "
                                 + "\"stty cols 4000 rows 50; exec \(quoted) auth login\""]
        case .codex:
            process.executableURL = URL(fileURLWithPath: path)
            process.arguments = ["login"]
        case .chatgpt:
            return
        }
        var environment = ProcessInfo.processInfo.environment
        environment["TERM"] = environment["TERM"] ?? "xterm-256color"
        environment["LANG"] = environment["LANG"] ?? "en_US.UTF-8"
        process.environment = environment
        let stdin = Pipe(), stdout = Pipe()
        process.standardInput = stdin
        process.standardOutput = stdout
        process.standardError = stdout
        stdout.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let chunk = String(decoding: handle.availableData, as: UTF8.self)
            guard !chunk.isEmpty else { return }
            Task { @MainActor in self?.read(chunk) }
        }
        process.terminationHandler = { [weak self] _ in
            Task { @MainActor in self?.finished() }
        }
        do { try process.run() } catch { return }
        self.process = process
        input = stdin.fileHandleForWriting
        output = ""
        url = nil
        asksForCode = false
        isRunning = true
        // A sign-in left open for ten minutes is abandoned.
        timeout = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 600_000_000_000)
            guard !Task.isCancelled else { return }
            self?.cancel()
        }
    }

    /// The code the sign-in page showed, typed at the tool's prompt.
    func submit(code: String) {
        let clean = code.filter { !$0.isWhitespace }
        guard !clean.isEmpty, clean.count < 500, let input else { return }
        input.write(Data((clean + "\r").utf8))
        asksForCode = false
    }

    func openPage() {
        if let url { NSWorkspace.shared.open(url) }
    }

    func cancel() {
        timeout?.cancel()
        if let process, process.isRunning { process.terminate() }
        process = nil
        input = nil
        isRunning = false
        asksForCode = false
    }

    private func finished() {
        timeout?.cancel()
        process = nil
        input = nil
        isRunning = false
        asksForCode = false
    }

    private func read(_ chunk: String) {
        output += chunk
        if output.count > 20_000 { output = String(output.suffix(10_000)) }
        if let found = Self.signInURL(in: output), found != url { url = found }
        // Claude Code's manual path: its page shows a code to paste here.
        asksForCode = Self.plain(output).contains("Paste code")
    }

    /// The latest sign-in address: the terminal hyperlink first (the shown
    /// text can wrap), then plain text.
    private static func signInURL(in raw: String) -> URL? {
        let address = #"https://(claude\.com|claude\.ai|auth\.openai\.com)/[^\s\x07\x1b"']+"#
        let links = raw.matches(of: /\x1b\]8;[^;]*;([^\x07\x1b]+)/).map { String($0.1) }
        let text = plain(raw)
        let shown = (try? Regex(address)).map { regex in text.matches(of: regex).map { String(text[$0.range]) } } ?? []
        return (links + shown).last { $0.range(of: address, options: .regularExpression) != nil }
            .flatMap(URL.init(string:))
    }

    private static func plain(_ raw: String) -> String {
        raw.replacingOccurrences(of: #"\x1b\[[0-9;?]*[A-Za-z]|\x1b\][^\x07]*\x07"#, with: "", options: .regularExpression)
    }
}
