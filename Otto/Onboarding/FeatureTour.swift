import SwiftUI

// MARK: - FeatureTour: the "what's new" carousel in the notch
//
// A release with something to show opens the notch onto a few steps
// (DSFeatureCarousel) instead of the list. It is shown once per tour id, can
// always be skipped, and its last button takes you into the feature.
// Keyboard: ← → step, ⏎ next, Esc skips (TodoBrowsingKeyHandler).

@MainActor
final class FeatureTour: ObservableObject {
    static let shared = FeatureTour()

    struct Tour {
        let id: String
        let steps: () -> [DSFeatureStep]
        /// What "Get started" does once the carousel has closed.
        let finish: @MainActor () -> Void
    }

    @Published private(set) var current: Tour?
    @Published private(set) var index = 0
    private(set) var steps: [DSFeatureStep] = []

    var isPresented: Bool { current != nil }

    private static let seenKey = "featureToursSeen"

    func hasSeen(_ tour: Tour) -> Bool {
        (UserDefaults.standard.stringArray(forKey: Self.seenKey) ?? []).contains(tour.id)
    }

    /// Shows the tour unless it has already been seen. The call site is the
    /// release that ships it (e.g. on the first notch open after updating).
    func presentIfUnseen(_ tour: Tour) {
        guard !hasSeen(tour) else { return }
        present(tour)
    }

    /// The release's tour is due: someone who used Otto before this release
    /// (their onboarding is done) and has not seen it. New users see its
    /// content in the onboarding, which marks it seen (OnboardingModel.finish).
    var releaseTourDue: Bool {
        AIExperiment.isAvailable && !isPresented
            && UserDefaults.standard.bool(forKey: OnboardingModel.Keys.completed)
            && !hasSeen(.aiPowers)
    }

    /// Opening the notch on purpose after the update: it opens on the tour
    /// instead of the list (NotchController.triggerExpand). Never on hover or
    /// on a meeting alert — the tour waits for a deliberate open.
    func takeOverOpenIfDue() {
        guard releaseTourDue else { return }
        steps = Tour.aiPowers.steps()
        index = 0
        current = .aiPowers
    }

    /// Marks a tour seen without showing it.
    func markSeen(_ tour: Tour) {
        var seen = UserDefaults.standard.stringArray(forKey: Self.seenKey) ?? []
        if !seen.contains(tour.id) { seen.append(tour.id) }
        UserDefaults.standard.set(seen, forKey: Self.seenKey)
    }

    func present(_ tour: Tour) {
        steps = tour.steps()
        withAnimation(Motion.contentHug) {
            index = 0
            current = tour
        }
        NotchController.shared.triggerExpand()
    }

    func next() {
        guard let tour = current else { return }
        if index >= steps.count - 1 {
            close()
            tour.finish()
        } else {
            withAnimation(Motion.contentHug) { index += 1 }
        }
    }

    func back() {
        guard index > 0 else { return }
        withAnimation(Motion.contentHug) { index -= 1 }
    }

    /// Skip, Esc or the end: the tour counts as seen either way.
    func close() {
        guard let tour = current else { return }
        markSeen(tour)
        withAnimation(Motion.contentHug) { current = nil }
    }

    /// The connect step with nothing connected: "Not now", quiet — Connect
    /// is the way on (Marcello, 2026-11-29: "Get started" as the main button
    /// made the step look skippable, and people would skip it).
    var finishIsQuiet: Bool { current?.id == Tour.aiPowers.id && AIConnection.shared.activeEngine == nil }
    var finishTitle: String { L10n.t(finishIsQuiet ? "tour.notNow" : "tour.start") }

    /// The last step is "Connect your AI" in the tours that end with it.
    private var onConnectStep: Bool { current?.id == Tour.aiPowers.id && index == steps.count - 1 }

    func handleKey(keyCode: UInt16) -> Bool {
        switch keyCode {
        case 18, 19 where onConnectStep:                                   // 1, 2
            let offered = AIConnection.shared.offered
            let index = keyCode == 18 ? 0 : 1
            if offered.indices.contains(index) { AIConnection.shared.act(on: offered[index]) }
        case 123: back()                 // ←
        case 124, 36, 76: next()         // →, ⏎
        case 53: close()                 // Esc
        default: return false
        }
        return true
    }
}

@MainActor
extension FeatureTour.Tour {
    /// The AI powers release: talk, sort, meetings.
    static let aiPowers = FeatureTour.Tour(
        id: "ai-powers-3",
        steps: {
            [
                DSFeatureStep(title: L10n.t("tour.ai.talk.title"), body: L10n.t("tour.ai.talk.body")) {
                    TalkToOttoMedia()
                },
                DSFeatureStep(title: L10n.t("tour.ai.sort.title"), body: L10n.t("tour.ai.sort.body")) {
                    AIFeatureMedia(bleeds: false)
                },
                DSFeatureStep(title: L10n.t("tour.ai.meet.title"), body: L10n.t("tour.ai.meet.body")) {
                    MeetingNotesMedia()
                },
                DSFeatureStep(title: L10n.t("tour.ai.anywhere.title"), body: L10n.t("tour.ai.anywhere.body")) {
                    DictateAnywhereMedia()
                },
                // Last: the plan that powers the rest (Marcello, 2026-11-21).
                // Skip or Get started both leave it for Settings › AI.
                DSFeatureStep(title: L10n.t("ai.connect.title"), body: L10n.t("ai.connect.body")) {
                    AIConnectRows()
                },
            ]
        },
        finish: {
            // Into the feature: the caret in the first row, the mic beside it.
            TodoStore.shared.setMode(.browsing)
            TodoStore.shared.draftWantsFocus = true
        }
    )
}
