#if DEBUG || OTTO_LAB
import AppKit
import SwiftUI

// MARK: - A note pinned on the notch, for the agent
//
// Agentation's idea for a native app: click a spot, say what is wrong, copy
// everything as markdown the agent can act on — which component it is (the
// design-system name and tokens from `.dsInspect`), where, on which screen,
// and a snapshot of the notch with the notes' numbers drawn on it.

struct LabAnnotation: Identifiable {
    let id = UUID()
    let number: Int
    /// In the notch window's SwiftUI space (top-left origin).
    let point: CGPoint
    let element: DSInspectEntry?
    var note = ""
    /// "notch container · Work · to-do list".
    let context: String

    @MainActor
    static func currentContext() -> String {
        let store = TodoStore.shared
        let layout = AppState.shared.notchLayout == .container ? "notch container" : "floating panels"
        var screen = "\(store.panelMode)"
        if let note = NotesStore.shared.openNote { screen += " · note “\(note.title)”" }
        let section = store.activeCollection?.name ?? "-"
        return "\(layout) · \(section) · \(screen)"
    }

    // MARK: Snapshot

    /// The notch as it is now, with each note's mark and its component's box,
    /// saved under Application Support/…/Annotations. Nil if it cannot draw.
    @MainActor
    static func snapshot(_ notes: [LabAnnotation], window: NSWindow?) -> URL? {
        guard let view = window?.contentView,
              let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return nil }
        view.cacheDisplay(in: view.bounds, to: rep)
        let height = view.bounds.height
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        for note in notes {
            if let frame = note.element?.frame {
                let box = NSRect(x: frame.minX, y: height - frame.maxY, width: frame.width, height: frame.height)
                NSColor.systemOrange.setStroke()
                let path = NSBezierPath(rect: box)
                path.lineWidth = 1.5
                path.setLineDash([4, 3], count: 2, phase: 0)
                path.stroke()
            }
            let centre = NSPoint(x: note.point.x, y: height - note.point.y)
            let disc = NSRect(x: centre.x - 10, y: centre.y - 10, width: 20, height: 20)
            NSColor.systemOrange.setFill()
            NSBezierPath(ovalIn: disc).fill()
            let label = "\(note.number)" as NSString
            let attributes: [NSAttributedString.Key: Any] = [
                .font: NSFont.systemFont(ofSize: 11, weight: .bold), .foregroundColor: NSColor.black,
            ]
            let size = label.size(withAttributes: attributes)
            label.draw(at: NSPoint(x: centre.x - size.width / 2, y: centre.y - size.height / 2), withAttributes: attributes)
        }
        NSGraphicsContext.restoreGraphicsState()

        let folder = AppBuild.supportDirectory.appendingPathComponent("Annotations", isDirectory: true)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let stamp = DateFormatter()
        stamp.dateFormat = "yyyyMMdd-HHmmss"
        let url = folder.appendingPathComponent("notes-\(stamp.string(from: Date())).png")
        guard let png = rep.representation(using: .png, properties: [:]), (try? png.write(to: url)) != nil else { return nil }
        return url
    }

    // MARK: Markdown

    @MainActor
    static func markdown(_ notes: [LabAnnotation], image: URL?) -> String {
        let info = Bundle.main.infoDictionary
        let version = "\(info?["CFBundleShortVersionString"] ?? "?") (\(info?["CFBundleVersion"] ?? "?"))"
        var lines = ["# Otto UI notes", "",
                     "\(AppBuild.displayName) \(version) · \(DateFormatter.localizedString(from: Date(), dateStyle: .medium, timeStyle: .short))"]
        if let image { lines.append("Snapshot with the numbered marks: `\(image.path)`") }
        lines.append("Coordinates are points in the notch window, from its top-left corner.")
        lines.append("")
        for note in notes.sorted(by: { $0.number < $1.number }) {
            let at = "(\(Int(note.point.x)), \(Int(note.point.y)))"
            var head = "\(note.number). "
            if let element = note.element {
                let f = element.frame
                head += "**\(element.name)**"
                if !element.detail.isEmpty { head += " — \(element.detail)" }
                head += " — \(Int(f.width))×\(Int(f.height)) at (\(Int(f.minX)), \(Int(f.minY))); clicked \(at)"
            } else {
                head += "No named component — clicked \(at)"
            }
            lines.append(head)
            lines.append("   Screen: \(note.context)")
            lines.append("   > " + (note.note.isEmpty ? "(no note)" : note.note.replacingOccurrences(of: "\n", with: "\n   > ")))
            lines.append("")
        }
        return lines.joined(separator: "\n")
    }
}

// MARK: - Break UI: extreme to-dos

/// A section of to-dos built to break the layout: far too long, no spaces,
/// emoji, right-to-left, CJK, twenty steps. Toggled from the toolbar; off
/// deletes the section again.
@MainActor
enum LabStress {
    private static let key = "labStressSection"

    static func set(_ on: Bool) {
        let store = TodoStore.shared
        if let raw = UserDefaults.standard.string(forKey: key), let id = UUID(uuidString: raw) {
            if store.collection(id: id) != nil { store.deleteCollection(id) }
            UserDefaults.standard.removeObject(forKey: key)
        }
        guard on else { return }
        let section = store.addCollection(name: "Break UI · a section name long enough to push the dock around",
                                          colorHex: "#F5C2A6", tint: "coral")
        UserDefaults.standard.set(section.id.uuidString, forKey: key)
        let titles = [
            "This to-do title is deliberately far too long to fit on one line, so we can see whether the row wraps, truncates, or pushes its hints out of the gutter on the right",
            "Supercalifragilisticexpialidociouswithoutanyspacesatallsotheworkwrappinghasnowheretobreak",
            "🚀🔥✨ Emoji-heavy title 🎉🎉🎉 with 👩‍💻 ZWJ sequences and flags 🇮🇹🇳🇱",
            "مهمة باللغة العربية لاختبار الاتجاه من اليمين إلى اليسار",
            "日本語のタスクで幅と改行を確認する、とても長いタイトル",
            "A link https://example.com/a/very/long/path/that/never/ends?with=query&and=more",
            "W",
            "MIXED CAPS AND NUMBERS 1234567890 1234567890 1234567890",
        ]
        for title in titles.reversed() { store.addItem(title: title, collectionID: section.id) }
        if let twenty = store.addItem(title: "A to-do with twenty steps", collectionID: section.id) {
            for step in 1...20 { store.addChecklistItem("Step number \(step) with a little text to wrap", to: twenty.id) }
        }
        store.selectCollection(section.id)
    }
}
#endif
