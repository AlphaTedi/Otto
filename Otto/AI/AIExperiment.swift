import Foundation

// MARK: - AI powers — Otto on the user's own AI plan (experiment, 2026-11-08)
//
// Otto pays for no tokens. Like Current.app, it runs the AI command-line tool
// the user already has and has signed in with their own plan — Claude Code or
// Codex — and only ever hands it text. Speech is transcribed on the Mac.
// Otto never reads, stores or passes a credential: signing in happens in the
// tool's own login, in Terminal. Plan: docs/AI_PLAN.md.
//
// Behind a Debug / Otto Lab switch while it is built.

enum AIExperiment {
    static let key = "aiPowers"

    nonisolated static var isAvailable: Bool {
        #if DEBUG
        return true
        #else
        return AppBuild.isLab
        #endif
    }

    nonisolated static var isOn: Bool { isAvailable && UserDefaults.standard.bool(forKey: key) }
}
