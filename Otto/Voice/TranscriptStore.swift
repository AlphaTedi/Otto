import AppKit
import SwiftUI

// MARK: - Dictations: the clipboard of what you said
//
// Every push-to-talk dictation (PushToTalkDictation) lands here as text — no
// audio is kept — so a transcript that could not be pasted, or was pasted
// somewhere you lost, can be copied again from the Voice page. Dictations are
// quick things: they are deleted after `AppSettings.dictationRetentionDays`
// (10 by default; Marcello, 2026-11-15). Meeting transcripts are NOT here:
// they live in their notes and never expire.
//
// Persistence is NotesStore's: JSON plus a backup, a failed read blocks all
// writes instead of emptying the history, debounced atomic writes, and a
// Markdown mirror (Dictation.md) through MarkdownVault — principle 7.

/// One dictation.
struct Transcript: Identifiable, Equatable, Codable {
    let id: UUID
    var text: String
    let createdAt: Date
    /// The app it was spoken into, when there was one.
    var appBundleID: String?
    var appName: String?

    init(id: UUID = UUID(), text: String, createdAt: Date = Date(), appBundleID: String? = nil, appName: String? = nil) {
        self.id = id
        self.text = text
        self.createdAt = createdAt
        self.appBundleID = appBundleID
        self.appName = appName
    }

    // Hand-rolled: decodeIfPresent for every field, so a later field never
    // costs an old history (CLAUDE.md, markdown mirror rule).
    enum CodingKeys: String, CodingKey { case id, text, createdAt, appBundleID, appName }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = (try? c.decodeIfPresent(UUID.self, forKey: .id)) ?? UUID()
        text = (try? c.decodeIfPresent(String.self, forKey: .text)) ?? ""
        createdAt = (try? c.decodeIfPresent(Date.self, forKey: .createdAt)) ?? Date()
        appBundleID = (try? c.decodeIfPresent(String.self, forKey: .appBundleID)) ?? nil
        appName = (try? c.decodeIfPresent(String.self, forKey: .appName)) ?? nil
    }
}

@MainActor
final class TranscriptStore: ObservableObject {
    static let shared = TranscriptStore()

    /// Newest first.
    @Published private(set) var items: [Transcript] = []
    /// A deletion that can still be undone (5 s), like the notes'.
    @Published private(set) var pendingDelete: Transcript?
    @Published private(set) var saveError: String?

    private var recoveryBlocked = false
    var canExport: Bool { !recoveryBlocked }

    private var saveWork: Task<Void, Never>?
    private var deleteWork: Task<Void, Never>?
    private var expiryTimer: Timer?

    private let storageOverride: URL?
    private var directory: URL {
        storageOverride ?? AppBuild.supportDirectory.appendingPathComponent("Transcripts", isDirectory: true)
    }
    private var indexURL: URL { directory.appendingPathComponent("transcripts.json") }
    private var backupURL: URL { directory.appendingPathComponent("transcripts.backup.json") }

    init(storageDirectory: URL? = nil) {
        storageOverride = storageDirectory
        let fm = FileManager.default
        try? fm.createDirectory(at: directory, withIntermediateDirectories: true)
        if fm.fileExists(atPath: indexURL.path) || fm.fileExists(atPath: backupURL.path) {
            if let data = try? Data(contentsOf: indexURL), let decoded = try? Self.decoder.decode([Transcript].self, from: data) {
                items = decoded
            } else if let data = try? Data(contentsOf: backupURL), let decoded = try? Self.decoder.decode([Transcript].self, from: data) {
                items = decoded
            } else {
                recoveryBlocked = true
                saveError = L10n.t("meeting.recoveryFailed")
            }
        }
        items.sort { $0.createdAt > $1.createdAt }
        expire()
        if storageDirectory == nil {
            expiryTimer = Timer.scheduledTimer(withTimeInterval: 3600, repeats: true) { _ in
                Task { @MainActor in TranscriptStore.shared.expire() }
            }
        }
    }

    private static let encoder: JSONEncoder = {
        let e = JSONEncoder(); e.dateEncodingStrategy = .iso8601; return e
    }()
    private static let decoder: JSONDecoder = {
        let d = JSONDecoder(); d.dateDecodingStrategy = .iso8601; return d
    }()

    private var retentionDays: Int { AppState.shared.settings.dictationRetentionDays }

    // MARK: Changes

    /// A new dictation. With retention 0 ("don't keep") nothing is stored.
    @discardableResult
    func add(_ text: String, appBundleID: String? = nil, appName: String? = nil) -> Transcript? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, retentionDays > 0 else { return nil }
        let item = Transcript(text: trimmed, appBundleID: appBundleID, appName: appName)
        withAnimation(Motion.contentHug) { items.insert(item, at: 0) }
        expire()
        scheduleSave()
        return item
    }

    func copy(_ item: Transcript) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(item.text, forType: .string)
    }

    /// Gone from the list at once; for real after 5 s unless undone.
    func delete(_ id: UUID) {
        guard let item = items.first(where: { $0.id == id }) else { return }
        commitPendingDelete()
        withAnimation(Motion.contentHug) {
            items.removeAll { $0.id == id }
            pendingDelete = item
        }
        deleteWork?.cancel()
        deleteWork = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 5_000_000_000)
            guard !Task.isCancelled else { return }
            self?.commitPendingDelete()
        }
    }

    func undoDelete() {
        guard let item = pendingDelete else { return }
        deleteWork?.cancel()
        withAnimation(Motion.contentHug) {
            items.append(item)
            items.sort { $0.createdAt > $1.createdAt }
            pendingDelete = nil
        }
    }

    private func commitPendingDelete() {
        guard pendingDelete != nil else { return }
        pendingDelete = nil
        scheduleSave()
    }

    /// Drops what is older than the retention window.
    func expire(now: Date = Date()) {
        let days = retentionDays
        let cutoff = now.addingTimeInterval(-Double(max(days, 0)) * 86_400)
        let kept = items.filter { $0.createdAt >= cutoff }
        guard kept.count != items.count else { return }
        withAnimation(Motion.contentHug) { items = kept }
        scheduleSave()
    }

    // MARK: Grouping for the page

    /// "Today", "Yesterday", then the date — newest first.
    var byDay: [(label: String, items: [Transcript])] {
        let calendar = Calendar.current
        var groups: [(Date, [Transcript])] = []
        for item in items {
            let day = calendar.startOfDay(for: item.createdAt)
            if let last = groups.last, last.0 == day {
                groups[groups.count - 1].1.append(item)
            } else {
                groups.append((day, [item]))
            }
        }
        return groups.map { (Self.dayLabel($0.0), $0.1) }
    }

    static func dayLabel(_ day: Date) -> String {
        let calendar = Calendar.current
        if calendar.isDateInToday(day) { return L10n.t("voice.today") }
        if calendar.isDateInYesterday(day) { return L10n.t("voice.yesterday") }
        return dayFormatter.string(from: day)
    }

    /// "Wed 18 Nov" / "mer 18 nov": short, in sentence case (Marcello,
    /// 2026-11-20 — "WEDNESDAY, NOVEMBER 18" shouted).
    private static let dayFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "EEE d MMM"
        return formatter
    }()

    // MARK: Markdown mirror

    /// Dictation.md: one section per day, each dictation with its time and app.
    func markdown() -> String {
        guard !items.isEmpty else { return "" }
        var lines = ["# \(L10n.t("voice.dictations"))", ""]
        for group in byDay {
            lines.append("## \(group.label)")
            lines.append("")
            for item in group.items {
                let time = item.createdAt.formatted(date: .omitted, time: .shortened)
                let app = item.appName.map { " · \($0)" } ?? ""
                lines.append("- **\(time)\(app)** — \(item.text)")
            }
            lines.append("")
        }
        return lines.joined(separator: "\n")
    }

    // MARK: Persistence

    private func scheduleSave() {
        if storageOverride == nil { MarkdownVault.shared.scheduleExport() }
        saveWork?.cancel()
        saveWork = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 400_000_000)
            guard !Task.isCancelled, let self else { return }
            self.write()
        }
    }

    @discardableResult
    func saveNow() -> Bool {
        saveWork?.cancel(); saveWork = nil
        return write()
    }

    @discardableResult
    private func write() -> Bool {
        guard !recoveryBlocked else { return false }
        do {
            // A pending deletion is not written until it is final.
            var stored = items
            if let pending = pendingDelete { stored.append(pending); stored.sort { $0.createdAt > $1.createdAt } }
            let data = try Self.encoder.encode(stored)
            if let previous = try? Data(contentsOf: indexURL),
               (try? Self.decoder.decode([Transcript].self, from: previous)) != nil {
                try previous.write(to: backupURL, options: .atomic)
            }
            try data.write(to: indexURL, options: .atomic)
            saveError = nil
            return true
        } catch {
            saveError = L10n.t("meeting.saveFailed")
            return false
        }
    }

    #if DEBUG || OTTO_LAB
    /// The dial kit: a believable history over three days, or none.
    func stage(samples: Bool) {
        let now = Date()
        let sample: [(String, TimeInterval, String?)] = [
            ("Can you move the design review to Thursday afternoon? Friday doesn't work for Anna.", -600, "Slack"),
            ("Thanks for the notes. I'll send the updated deck by tomorrow morning.", -2_400, "Mail"),
            ("Make the onboarding shorter: three steps, and the AI one only if the CLI is installed.", -5_400, "Claude"),
            ("Buy milk, eggs and the good coffee.", -9_000, nil),
            ("Let's keep the copy dry: Meeting detected, Skip, Start notetaker.", -86_400 - 3_600, "ChatGPT"),
            ("Remind me to call the dentist on Monday.", -86_400 - 7_200, "Notes"),
            ("The pricing page needs a comparison table and one clear call to action.", -2 * 86_400 - 1_800, "Microsoft Word"),
            ("Ok, ship it.", -2 * 86_400 - 5_000, "Messages"),
        ]
        withAnimation(Motion.contentHug) {
            items = samples ? sample.map { Transcript(text: $0.0, createdAt: now.addingTimeInterval($0.1), appName: $0.2) } : []
            pendingDelete = nil
        }
    }
    #endif
}
