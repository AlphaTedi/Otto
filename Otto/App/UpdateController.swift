import SwiftUI
import Sparkle
import os

// MARK: - UpdateController — in-app updates (Sparkle)
//
// Otto is distributed from a website and GitHub, not the App Store, so
// nothing updates it for us. Without this, fixing a bug means asking every user
// to go find a new DMG and drag it over the old app — which in practice means
// most of them never update.
//
// How it works: the app checks a small `appcast.xml` feed for a newer version,
// and if there is one it offers to download and install it in place, then
// relaunches. The DMG is only ever the FIRST install.
//
// The part that matters for safety: every update is signed with an EdDSA key
// that exists only in Marcello's keychain, and the app carries the matching
// public key (SUPublicEDKey in Info.plist). Sparkle refuses anything that does
// not verify. So even if the GitHub account or the website were compromised, an
// attacker could not push code onto users' machines — they would need the
// private key, which never leaves his Mac and is never in the repository.

@MainActor
final class UpdateController: ObservableObject {
    static let shared = UpdateController()

    /// Whether a check is currently allowed — false while one is in flight, so
    /// the menu item and button can disable rather than queue duplicates.
    @Published private(set) var canCheck = true

    /// What the notch's update banner shows (UpdateAlertCard).
    enum Phase: Equatable {
        case idle
        /// A newer version is waiting: "Otto 1.5 is ready".
        case available(version: String)
        /// Downloading; nil progress while the size is not known.
        case downloading(progress: Double?)
        case installing
    }
    @Published var phase: Phase = .idle

    /// A release worth advertising: the notch shows the media banner
    /// (DSMediaBanner) instead of the plain one. Set per release; nil for an
    /// ordinary update.
    struct Featured: Equatable {
        let title: String
        let subtitle: String
        /// A short looping clip; nil plays the built-in AI scene.
        var video: URL? = nil
    }

    /// The feed says which release is featured: `<otto:featuredTitle>` and
    /// `<otto:featuredSubtitle>` (and optionally `<otto:featuredVideo>`) in its
    /// appcast item, written by Scripts/release.sh from release-notes/<tag>.md.
    /// Read by the INSTALLED copy — so a release can only be featured to
    /// copies new enough to read this (1.77.1 on).
    nonisolated static func featured(in item: SUAppcastItem) -> Featured? {
        let properties = item.propertiesDictionary
        guard let title = properties["otto:featuredTitle"] as? String, !title.isEmpty else { return nil }
        let subtitle = properties["otto:featuredSubtitle"] as? String ?? ""
        let video = (properties["otto:featuredVideo"] as? String).flatMap(URL.init(string:))
        return Featured(title: title, subtitle: subtitle, video: video)
    }
    @Published var featured: Featured?
    /// "Not now" on the banner: hidden until the next version.
    @Published private(set) var dismissedVersion: String?

    /// The banner shows unless the person said "not now" to this version.
    var showsBanner: Bool {
        if case .available(let version) = phase { return version != dismissedVersion }
        return phase != .idle
    }

    private let controller: SPUStandardUpdaterController
    private let bridge = UpdateBridge()
    /// Sparkle's "install the downloaded update now" — set once a release has
    /// downloaded in the background. The banner's Update calls it, so the
    /// install never goes through Sparkle's own window.
    fileprivate var installNow: (() -> Void)?
    /// The build being installed (CFBundleVersion), for the relaunch watch.
    fileprivate var pendingBuild: String?
    private var observation: NSKeyValueObservation?

    private init() {
        // startingUpdater: true wires the scheduled background check. The
        // interval and opt-in live in Info.plist (SUScheduledCheckInterval,
        // SUEnableAutomaticChecks) so they can change without code.
        // `startingUpdater` is what schedules the background check. Off in the
        // lab: its feed is the production appcast, so a check there would offer
        // the shipped Otto as an update to the experiment. See AppBuild.
        controller = SPUStandardUpdaterController(
            startingUpdater: AppBuild.updatesEnabled,
            updaterDelegate: bridge,
            userDriverDelegate: bridge
        )
        // Releases download quietly in the background; the notch's banner
        // offers them once they are ready to install (installUpdate). Without
        // this, Update could only hand over to Sparkle's window.
        if AppBuild.updatesEnabled {
            controller.updater.automaticallyDownloadsUpdates = true
        }
        observation = controller.updater.observe(\.canCheckForUpdates, options: [.initial, .new]) {
            [weak self] updater, _ in
            Task { @MainActor in self?.canCheck = updater.canCheckForUpdates }
        }
    }

    /// The explicit "Check for Updates…" path. Shows Sparkle's own UI, including
    /// "you're up to date" — an explicit check that silently does nothing reads
    /// as broken.
    func checkForUpdates() {
        guard AppBuild.updatesEnabled else { return }
        controller.checkForUpdates(nil)
    }

    /// Opening the notch looks for a new release, quietly, when the last
    /// look is over 10 minutes old. Sparkle's own schedule is hourly at
    /// best (its minimum), so a release published after the last check
    /// stayed invisible for up to an hour, and Settings › About was the only
    /// way to see it (Marcello, 2026-12-03, 1.78.0). The quiet check
    /// downloads in the background and the banner offers it when ready.
    func checkIfStale() {
        guard AppBuild.updatesEnabled, controller.updater.automaticallyChecksForUpdates,
              controller.updater.canCheckForUpdates, installNow == nil, phase == .idle else { return }
        if let last = controller.updater.lastUpdateCheckDate, Date().timeIntervalSince(last) < 600 { return }
        Logger(subsystem: "com.notchsnap.app", category: "updates").notice("notch opened: checking for a new release")
        controller.updater.checkForUpdatesInBackground()
    }

    /// Every phase change goes through here, on the banner's spring: the
    /// card reshapes and its rows cross-fade instead of jumping
    /// (Marcello, 2026-11-15).
    func move(to next: Phase) {
        guard next != phase else { return }
        Logger(subsystem: "com.notchsnap.app", category: "updates")
            .notice("banner: \(String(describing: next), privacy: .public)")
        withAnimation(Motion.contentHug) { phase = next }
    }

    /// The banner's Update: Sparkle downloads and installs, and the banner
    /// follows its phases (UpdateBridge) until Otto relaunches.
    func installUpdate() {
        guard AppBuild.updatesEnabled else {
            #if DEBUG || OTTO_LAB
            simulateInstall()
            #endif
            return
        }
        // Downloaded already: install and relaunch, no window.
        if let installNow {
            move(to: .installing)
            installNow()
            relaunchIfStillHere()
            return
        }
        move(to: .downloading(progress: nil))
        controller.checkForUpdates(nil)
    }

    /// Sparkle's immediate install asks Otto to quit, then installs and
    /// opens the new version. Sometimes the quit never came: the banner sat
    /// on "Installing — Otto will restart" until Otto was quit by hand
    /// (log of 2026-12-04, 00:06 → 00:32; Marcello and a colleague,
    /// 2026-12-06). Sparkle's own window would offer to retry; Otto hides
    /// that window, so the retry is here.
    ///
    /// Still running 8 s after Update: a second ask, then Otto quits by
    /// itself — Sparkle always installs on quit — and a small helper opens
    /// Otto again once the new version is on disk (or after 2 minutes,
    /// whatever is there), so it always comes back.
    private func relaunchIfStillHere() {
        let log = Logger(subsystem: "com.notchsnap.app", category: "updates")
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 4_000_000_000)
            log.notice("still running 4 s after Update: asking Sparkle again")
            installNow?()   // Sparkle 2.3+: the handler may be called again
            try? await Task.sleep(nanoseconds: 4_000_000_000)
            log.notice("still running 8 s after Update: quitting so the update installs")
            Self.spawnRelauncher(app: Bundle.main.bundleURL, build: pendingBuild)
            NSApp.terminate(nil)
            // A quit that is itself refused must not strand the update.
            try? await Task.sleep(nanoseconds: 3_000_000_000)
            log.notice("terminate refused: exiting")
            exit(0)
        }
    }

    /// Waits for this Otto to be gone and the new build to be in place, then
    /// opens Otto. Outlives Otto (launchd adopts it); `open` never starts a
    /// second copy if Sparkle has already relaunched it.
    static func spawnRelauncher(app: URL, build: String?) {
        let script = """
        pid="$1"; app="$2"; want="$3"
        while kill -0 "$pid" 2>/dev/null; do sleep 0.2; done
        i=0
        while [ "$i" -lt 600 ]; do
          have=$(/usr/libexec/PlistBuddy -c "Print :CFBundleVersion" "$app/Contents/Info.plist" 2>/dev/null)
          [ -n "$want" ] && [ "$have" = "$want" ] && break
          [ -z "$want" ] && [ "$i" -ge 25 ] && break
          sleep 0.2; i=$((i+1))
        done
        sleep 0.6
        /usr/bin/open "$app"
        """
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = ["-c", script, "otto-relaunch", String(ProcessInfo.processInfo.processIdentifier),
                             app.path, build ?? ""]
        try? process.run()
    }

    /// The banner's Dismiss: this version is not offered again in the notch;
    /// Settings › About still has it.
    func dismissBanner() {
        if case .available(let version) = phase {
            withAnimation(Motion.contentHug) { dismissedVersion = version }
        }
    }

    #if DEBUG || OTTO_LAB
    /// Otto Lab has no feed: Update plays the phases, so the banner can be
    /// tried end to end.
    private func simulateInstall() {
        Task { @MainActor in
            for step in 0...10 {
                move(to: .downloading(progress: Double(step) / 10))
                try? await Task.sleep(nanoseconds: 250_000_000)
            }
            move(to: .installing)
            try? await Task.sleep(nanoseconds: 2_500_000_000)
            move(to: .idle)
        }
    }

    /// Otto Lab's dial kit: the banner in each phase, without Sparkle.
    func stage(_ phase: Phase, featured: Featured? = nil) {
        withAnimation(Motion.contentHug) {
            dismissedVersion = nil
            self.featured = featured
        }
        move(to: phase)
    }
    #endif

    /// Mirrors Sparkle's own preference, so the Settings toggle and whatever
    /// Sparkle's UI does stay in agreement.
    var automaticallyChecks: Bool {
        get { controller.updater.automaticallyChecksForUpdates }
        set {
            controller.updater.automaticallyChecksForUpdates = newValue
            objectWillChange.send()
        }
    }

    /// Human-readable last-check time for the Settings row, so "automatic
    /// updates" is verifiable rather than a claim.
    var lastCheckDescription: String {
        guard let date = controller.updater.lastUpdateCheckDate else {
            return L10n.t("update.neverChecked")
        }
        let formatter = RelativeDateTimeFormatter()
        formatter.unitsStyle = .full
        return formatter.localizedString(for: date, relativeTo: Date())
    }

    /// The running version, for display. Reads the bundle rather than a
    /// constant so it can never disagree with what Sparkle compares against.
    static var currentVersion: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "?"
    }
}

/// Sparkle's delegates, which must be NSObjects: they tell the banner what
/// Sparkle found and where it is with it.
@MainActor
private final class UpdateBridge: NSObject, SPUUpdaterDelegate, @MainActor SPUStandardUserDriverDelegate {
    private func set(_ phase: UpdateController.Phase) {
        Task { @MainActor in UpdateController.shared.move(to: phase) }
    }

    func updater(_ updater: SPUUpdater, didFindValidUpdate item: SUAppcastItem) {
        Task { @MainActor in
            // With automatic downloads the offer waits for the download
            // (willInstallUpdateOnQuit), so Update can install at once.
            guard !updater.automaticallyDownloadsUpdates else { return }
            // A check the banner started is already past "available".
            if case .idle = UpdateController.shared.phase {
                UpdateController.shared.featured = UpdateController.featured(in: item)
                UpdateController.shared.move(to: .available(version: item.displayVersionString))
            }
        }
    }
    func updaterDidNotFindUpdate(_ updater: SPUUpdater) { set(.idle) }

    /// Downloaded in the background and ready: the banner offers it, and its
    /// Update runs Sparkle's immediate install. Left alone, it installs when
    /// Otto quits. True = Otto announces it, not Sparkle.
    func updater(_ updater: SPUUpdater, willInstallUpdateOnQuit item: SUAppcastItem,
                 immediateInstallationBlock immediateInstallHandler: @escaping () -> Void) -> Bool {
        let version = item.displayVersionString
        let featured = UpdateController.featured(in: item)
        Logger(subsystem: "com.notchsnap.app", category: "updates")
            .notice("update \(version, privacy: .public) downloaded, offered in the notch")
        Task { @MainActor in
            let updates = UpdateController.shared
            updates.installNow = immediateInstallHandler
            updates.pendingBuild = item.versionString
            updates.featured = featured
            switch updates.phase {
            case .idle, .available: updates.move(to: .available(version: version))
            default: break
            }
        }
        return true
    }
    // Download phases only follow an Update the person pressed. The quiet
    // background download (automaticallyDownloadsUpdates) used to move the
    // banner to "Installing — Otto will restart" on its own, and the offer
    // with the AI animation and Update never came (1.77.2 → 1.77.3,
    // Marcello 2026-11-30): willInstallUpdateOnQuit only offers from idle.
    private func follow(_ phase: UpdateController.Phase) {
        Task { @MainActor in
            switch UpdateController.shared.phase {
            case .downloading, .installing: UpdateController.shared.move(to: phase)
            default: break
            }
        }
    }
    func updater(_ updater: SPUUpdater, willDownloadUpdate item: SUAppcastItem, with request: NSMutableURLRequest) {
        follow(.downloading(progress: nil))
    }
    func updater(_ updater: SPUUpdater, didDownloadUpdate item: SUAppcastItem) { follow(.installing) }
    func updater(_ updater: SPUUpdater, willInstallUpdate item: SUAppcastItem) { set(.installing) }
    // Every step of an install in the log: the next "it got stuck" has an
    // answer instead of a gap (2026-12-06).
    func updater(_ updater: SPUUpdater, shouldPostponeRelaunchForUpdate item: SUAppcastItem,
                 untilInvokingBlock installHandler: @escaping () -> Void) -> Bool {
        Logger(subsystem: "com.notchsnap.app", category: "updates").notice("Sparkle: ready to relaunch")
        return false
    }
    func updaterWillRelaunchApplication(_ updater: SPUUpdater) {
        Logger(subsystem: "com.notchsnap.app", category: "updates").notice("Sparkle: relaunching")
    }
    func updater(_ updater: SPUUpdater, didAbortWithError error: Error) {
        Logger(subsystem: "com.notchsnap.app", category: "updates")
            .error("Sparkle aborted: \(error.localizedDescription, privacy: .public)")
        Task { @MainActor in
            // Back to the offer, so Update can be pressed again.
            switch UpdateController.shared.phase {
            case .downloading, .installing: UpdateController.shared.move(to: .idle)
            default: break
            }
        }
    }

    // Scheduled checks are announced by the notch's banner, not by a window
    // popping up over whatever the person is doing (gentle reminders).
    var supportsGentleScheduledUpdateReminders: Bool { true }
    func standardUserDriverShouldHandleShowingScheduledUpdate(_ update: SUAppcastItem,
                                                              andInImmediateFocus immediateFocus: Bool) -> Bool {
        false
    }
}
