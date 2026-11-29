import Foundation

// MARK: - AI powers — Otto on the user's own AI plan (experiment, 2026-11-08)
//
// Otto pays for no tokens. Like Current.app, it runs the AI command-line tool
// the user already has and has signed in with their own plan — Claude Code or
// Codex — and only ever hands it text. Speech is transcribed on the Mac.
// Otto never reads, stores or passes a credential: signing in happens in the
// tool's own login, in Terminal. Plan: docs/AI_PLAN.md.
//
// Shipping; Settings › AI can turn it off.

enum AIExperiment {
    static let key = "aiPowers"

    /// Shipping in the AI release (2026-11-29): every build has it.
    nonisolated static var isAvailable: Bool { true }

    /// On unless the person turned it off in Settings › AI. The local parts —
    /// dictation, talking to Otto, meeting transcripts — work with no AI
    /// connected; connecting one adds sorting and summaries. Unset (every
    /// existing and new user) reads as on: it used to default off and only a
    /// connect turned it on, so dictation never started for anyone who had
    /// not connected an AI.
    nonisolated static var isOn: Bool {
        isAvailable && (UserDefaults.standard.object(forKey: key) as? Bool ?? true)
    }
}
