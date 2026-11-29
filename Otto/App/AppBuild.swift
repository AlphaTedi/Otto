import AppKit

// MARK: - AppBuild — which build this is, and everything that must differ
//
// The lab build exists so a radical UI change can be lived with for days
// without risking the shipped app or the real to-do list (Marcello,
// 2026-08-19). It is the SAME source tree and the SAME Xcode target, built by
// `Scripts/lab.sh`, which flips the OTTO_LAB compilation condition and renames
// the product.
//
// Deliberately not a duplicated target. A second target is a second thing to
// keep in sync — new files get added to one and not the other, build settings
// drift, and the experiment stops being a fair test of the real app. One
// target with one switch cannot drift.
//
// Everything the two builds must NOT share is listed here, in one place, so
// that adding a new store means adding one line rather than remembering four.

enum AppBuild {
    #if OTTO_LAB
    static let isLab = true
    #else
    static let isLab = false
    #endif

    /// Human-readable, for anywhere the build has to identify itself.
    static var displayName: String { isLab ? "Otto Lab" : "Otto" }

    /// ~/Library/Application Support/Otto — the folder holding every store's
    /// data (to-dos, notes, the Markdown vault, telemetry and feedback queues).
    ///
    /// Separate for the lab, and that is the entire point: an experiment that
    /// can eat your real to-dos is not one you can run on a working Tuesday.
    /// `Scripts/lab.sh --seed` copies production data across once, so the lab
    /// has realistic content to be judged against without sharing a file with
    /// the app you actually depend on.
    ///
    /// The first read moves the folder over from its pre-Otto name, before any
    /// store has opened a file in it (see `adoptLegacySupportFolder`).
    nonisolated static let supportDirectory: URL = {
        let fm = FileManager.default
        let base = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        // Demo mode: a folder of its own, never the real data (DemoMode).
        if DemoMode.isOn { return base.appendingPathComponent("Otto Demo", isDirectory: true) }
        let current = base.appendingPathComponent(isLab ? "Otto Lab" : "Otto", isDirectory: true)
        let legacy = base.appendingPathComponent(legacySupportRoot, isDirectory: true)
        // Already moved: the old name is the link left behind (below).
        if (try? fm.destinationOfSymbolicLink(atPath: legacy.path)) != nil { return current }
        guard fm.fileExists(atPath: legacy.path) else { return current }
        // Another copy still running (an older build, or the installed app
        // beside a Debug build) has its files open in the old folder. Moving
        // it out from under that copy would split the data in two, so this
        // run moves nothing and reads whichever folder actually holds the
        // data; a launch that runs alone does the move.
        if otherInstanceIsRunning {
            guard fm.fileExists(atPath: current.path) else { return legacy }
            return byteSize(of: current) >= byteSize(of: legacy) ? current : legacy
        }
        // The move failed outright (permissions, a locked file): the data
        // stays where it is and is read from there — never an empty folder.
        guard adoptLegacySupportFolder(legacy, into: current) else { return legacy }
        // Leave the old name pointing at the new folder. A build from before
        // the rename — the installed release beside a Debug build, or a
        // downgrade — still opens the old path; without this it found
        // nothing, started empty and looked like every to-do and note was
        // gone (2026-10-04).
        if !fm.fileExists(atPath: legacy.path) {
            try? fm.createSymbolicLink(at: legacy, withDestinationURL: current)
        }
        return current
    }()

    private nonisolated static var otherInstanceIsRunning: Bool {
        guard let id = Bundle.main.bundleIdentifier else { return false }
        let me = ProcessInfo.processInfo.processIdentifier
        return NSRunningApplication.runningApplications(withBundleIdentifier: id)
            .contains { $0.processIdentifier != me && !$0.isTerminated }
    }

    /// The folder's name before the app was called Otto. Read once, to move
    /// an upgraded install's data across; nothing is ever written there.
    private nonisolated static var legacySupportRoot: String { isLab ? "NotchSnapLab" : "NotchSnap" }

    /// Moves the pre-Otto data folder to its new name. Returns false only when
    /// nothing could be moved, so the caller keeps reading the old folder.
    ///
    /// The normal upgrade is one rename: the new folder does not exist yet.
    /// When it does (a build that ran beside an older one), each item moves
    /// across on its own, and an item present in BOTH folders keeps the copy
    /// that holds more data — a store a stray launch just created is empty,
    /// the user's real one is not. The other copy is never deleted: it goes
    /// to `Set aside <date>/` inside the new folder.
    private nonisolated static func adoptLegacySupportFolder(_ legacy: URL, into current: URL) -> Bool {
        let fm = FileManager.default
        guard fm.fileExists(atPath: current.path) else {
            return (try? fm.moveItem(at: legacy, to: current)) != nil
        }
        let stamp = ISO8601DateFormatter().string(from: Date()).replacingOccurrences(of: ":", with: "-")
        let setAside = current.appendingPathComponent("Set aside \(stamp)", isDirectory: true)
        let items = (try? fm.contentsOfDirectory(atPath: legacy.path)) ?? []
        for name in items {
            let old = legacy.appendingPathComponent(name)
            let new = current.appendingPathComponent(name)
            if fm.fileExists(atPath: new.path) {
                try? fm.createDirectory(at: setAside, withIntermediateDirectories: true)
                if byteSize(of: old) > byteSize(of: new) {
                    guard (try? fm.moveItem(at: new, to: setAside.appendingPathComponent(name))) != nil else { continue }
                    try? fm.moveItem(at: old, to: new)
                } else {
                    try? fm.moveItem(at: old, to: setAside.appendingPathComponent("\(legacySupportRoot) \(name)"))
                }
            } else {
                try? fm.moveItem(at: old, to: new)
            }
        }
        if (try? fm.contentsOfDirectory(atPath: legacy.path))?.isEmpty == true {
            try? fm.removeItem(at: legacy)
        }
        return true
    }

    /// Total bytes of the files under `url` (or of the file itself).
    private nonisolated static func byteSize(of url: URL) -> Int {
        let fm = FileManager.default
        var isDir: ObjCBool = false
        guard fm.fileExists(atPath: url.path, isDirectory: &isDir) else { return 0 }
        guard isDir.boolValue else {
            return (try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0
        }
        var total = 0
        let files = fm.enumerator(at: url, includingPropertiesForKeys: [.fileSizeKey])
        while let file = files?.nextObject() as? URL {
            total += (try? file.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0
        }
        return total
    }

    /// A stored path that pointed inside the pre-Otto folder, rewritten to the
    /// same place in `supportDirectory`. Settings kept the vault folder as an
    /// absolute URL, which the move would otherwise leave pointing at nothing.
    nonisolated static func relocatedFromLegacySupport(_ url: URL) -> URL {
        let legacy = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent(legacySupportRoot, isDirectory: true).standardizedFileURL.path
        let path = url.standardizedFileURL.path
        guard path == legacy || path.hasPrefix(legacy + "/") else { return url }
        return URL(fileURLWithPath: supportDirectory.standardizedFileURL.path + path.dropFirst(legacy.count),
                   isDirectory: url.hasDirectoryPath)
    }

    /// Previous default folder name for the Markdown storage folder under
    /// ~/Documents, retained to recognize that implicit default on upgrade.
    static var vaultFolderName: String { isLab ? "Otto Lab" : "Otto" }

    /// Sparkle is OFF in the lab, and this is the single most important line
    /// in the file.
    ///
    /// The feed URL in Info.plist points at the production appcast. A lab build
    /// that checked it would be offered the shipped Otto as an "update", and
    /// installing it would silently replace the experiment with the thing the
    /// experiment exists to avoid touching — while keeping the lab's bundle id,
    /// so the two would then be indistinguishable.
    ///
    /// Off in Debug too: an Xcode build shares the installed app's defaults,
    /// so its checks moved the real app's "last checked" clock, and with
    /// automatic downloads it would install a release over the DerivedData
    /// build. Debug and the lab play the banner without Sparkle instead.
    static var updatesEnabled: Bool {
        #if DEBUG
        return false
        #else
        return !isLab
        #endif
    }

    /// Usage data never leaves a lab build: its numbers would be one person
    /// testing experiments, mixed in with everyone's real use.
    static var analyticsEnabled: Bool { !isLab }
}
