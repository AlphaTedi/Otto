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
    /// Built on each read: the connect step's words follow AIConnectFlow.
    /// From the last tour shown, so the carousel still has its pages while
    /// it animates out after close.
    var steps: [DSFeatureStep] { (current ?? lastShown)?.steps() ?? [] }
    private var lastShown: Tour?
    /// The permissions step is in this showing: decided when the tour opens
    /// (dropping it once granted would shift the pages under the person).
    private(set) var asksPermissions = false
    static var permissionsMissing: Bool {
        AIExperiment.isOn
            && !(VoicePermission.isGranted && PushToTalkKey.hasPermission && TextTarget.hasPermission)
    }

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
        AIConnectFlow.shared.reset()
        asksPermissions = Self.permissionsMissing
        index = 0
        current = .aiPowers
        lastShown = .aiPowers
    }

    /// Right after an update (Sparkle relaunches Otto into the new version):
    /// the notch opens on the tour by itself, a beat after launch, instead of
    /// waiting for the first deliberate open (Marcello, 2026-11-29: "as soon
    /// as you update, the steps of the new features come up"). Shown once —
    /// closing it marks it seen.
    func presentAfterUpdateIfDue() {
        guard releaseTourDue, !OnboardingWindowController.isShowing else { return }
        present(.aiPowers)
    }

    /// Marks a tour seen without showing it.
    func markSeen(_ tour: Tour) {
        var seen = UserDefaults.standard.stringArray(forKey: Self.seenKey) ?? []
        if !seen.contains(tour.id) { seen.append(tour.id) }
        UserDefaults.standard.set(seen, forKey: Self.seenKey)
    }

    func present(_ tour: Tour) {
        AIConnectFlow.shared.reset()
        asksPermissions = Self.permissionsMissing
        lastShown = tour
        withAnimation(Motion.contentHug) {
            index = 0
            current = tour
        }
        NotchController.shared.triggerExpand()
    }

    #if DEBUG || OTTO_LAB
    /// The dial kit: the AI powers tour open on its connect step.
    func labShowConnect() {
        AIConnectFlow.shared.reset()
        asksPermissions = Self.permissionsMissing
        current = .aiPowers
        lastShown = .aiPowers
        index = steps.count - 1
        NotchController.shared.triggerExpand()
    }
    #endif

    #if DEBUG || OTTO_LAB
    /// The dial kit: the tour open on its permissions step.
    func labShowPermissions() {
        present(.aiPowers)
        asksPermissions = true
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 400_000_000)
            index = steps.firstIndex { $0.id == "ai-permissions" } ?? 0
        }
    }
    #endif

    #if DEBUG
    /// DebugDriver: the AI tour open on one page.
    func debugShow(page: Int, permissions: Bool = false) {
        present(.aiPowers)
        if permissions { asksPermissions = true }
        index = min(max(0, page), steps.count - 1)
    }
    #endif

    func next() {
        guard let tour = current else { return }
        // The permissions step's button allows the next grant; it moves on
        // only once all are on — "Later" is the way past (Marcello,
        // 2026-12-06: Next skipped them, and dictation never worked).
        if onPermissionsStep, let grant = VoiceGrant.missing.first {
            grant.request()
            return
        }
        // The connect step's button is the flow's: Continue, Copy, Sign in…
        // and only once connected does it finish the tour.
        if onConnectStep, !AIConnectFlow.shared.primary() { return }
        if index >= steps.count - 1 {
            close()
            tour.finish()
        } else {
            withAnimation(Motion.contentHug) { index += 1 }
        }
    }

    func back() {
        if onConnectStep, AIConnectFlow.shared.back() { return }
        guard index > 0 else { return }
        withAnimation(Motion.contentHug) { index -= 1 }
    }

    /// "Later" on the permissions step: on, without them.
    func skipPermissions() {
        guard onPermissionsStep, index < steps.count - 1 else { return }
        withAnimation(Motion.contentHug) { index += 1 }
    }

    /// The footer's Next: on the permissions step, the next grant.
    var nextTitle: String {
        if onPermissionsStep, let grant = VoiceGrant.missing.first { return grant.actionTitle }
        return L10n.t("tour.next")
    }

    /// Skip, Esc or the end: the tour counts as seen either way.
    func close() {
        guard let tour = current else { return }
        markSeen(tour)
        withAnimation(Motion.contentHug) { current = nil }
    }

    /// The footer's last button: the flow's on the connect step ("Continue",
    /// "Copy command", "Sign in", then "Get started"), never a "Get started"
    /// that skips connecting (Marcello, 2026-11-29).
    var finishTitle: String {
        onConnectStep ? AIConnectFlow.shared.primaryTitle : L10n.t("tour.start")
    }

    private var onPermissionsStep: Bool { steps.indices.contains(index) && steps[index].id == "ai-permissions" }

    /// The last step is "Connect your AI" in the tours that end with it.
    private var onConnectStep: Bool { current?.id == Tour.aiPowers.id && index == steps.count - 1 }

    func handleKey(keyCode: UInt16) -> Bool {
        switch keyCode {
        case _ where onConnectStep && AIConnectFlow.shared.handleKey(keyCode: keyCode):
            break                        // ↑ ↓ 1 2 on the pick, C / T on the install
        case _ where onPermissionsStep && VoiceGrant.allCases.contains(where: { $0.keyCode == keyCode }):
            VoiceGrant.allCases.first { $0.keyCode == keyCode }?.request()   // M, A, I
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
                DSFeatureStep(id: "ai-talk", title: L10n.t("tour.ai.talk.title"), body: L10n.t("tour.ai.talk.body")) {
                    TalkToOttoMedia()
                },
                DSFeatureStep(id: "ai-sort", title: L10n.t("tour.ai.sort.title"), body: L10n.t("tour.ai.sort.body")) {
                    AIFeatureMedia(bleeds: false)
                },
                DSFeatureStep(id: "ai-meet", title: L10n.t("tour.ai.meet.title"), body: L10n.t("tour.ai.meet.body")) {
                    MeetingNotesMedia()
                },
                DSFeatureStep(id: "ai-anywhere", title: L10n.t("tour.ai.anywhere.title"), body: L10n.t("tour.ai.anywhere.body")) {
                    DictateAnywhereMedia()
                },
                // Before connecting: the microphone and dictation's grants,
                // for people who update (the onboarding asks new ones).
            ] + (FeatureTour.shared.asksPermissions ? [
                DSFeatureStep(id: "ai-permissions", title: L10n.t("tour.ai.hear.title"),
                              body: String(format: L10n.t("tour.ai.hear.body"),
                                           AppState.shared.settings.dictationKey.glyph)) {
                    VoicePermissionsStage()
                },
            ] : []) + [
                // Last: the plan that powers the rest (Marcello, 2026-11-21) —
                // pick one, connect it, done (AIConnectFlow, 2026-11-29). Esc
                // leaves it for Settings › AI.
                DSFeatureStep(id: "ai-connect", title: AIConnectFlow.shared.title,
                              body: AIConnectFlow.shared.body) {
                    AIConnectStage()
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
