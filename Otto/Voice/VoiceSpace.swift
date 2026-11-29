import SwiftUI

// MARK: - Voice: everything you said, in one page
//
// The right half of the dock's split button (Notes | Voice). Two tabs:
// Meetings — the notes the notetaker wrote, which had no way in from the dock
// — and Dictations — the push-to-talk history (TranscriptStore), each one
// copyable again for 10 days. Keyboard: ← → or ⌘1/⌘2 switch tabs, ↑↓ move,
// ⏎ copies a dictation or opens a meeting, ⌫ deletes, ⌘Z undoes, Esc leaves.

@MainActor
final class VoiceSpace: ObservableObject {
    static let shared = VoiceSpace()

    enum Tab: Int, CaseIterable { case meetings, dictations }

    @Published var tab: Tab = .dictations
    /// The highlighted row; nil until an arrow asks (like the notes stream).
    @Published var selection: Int?
    /// The row just copied, for a beat of "Copied".
    @Published private(set) var copiedID: UUID?

    var meetingNotes: [QuickNote] { NotesStore.shared.meetingNotes }
    var dictations: [Transcript] { TranscriptStore.shared.items }

    private var rowCount: Int { tab == .meetings ? meetingNotes.count : dictations.count }

    func open(tab: Tab? = nil) {
        if let tab { self.tab = tab }
        selection = nil
        NotesStore.shared.leaveVoiceNote()
        TodoStore.shared.setMode(.voice)
        NotchController.shared.triggerExpand()
    }

    func leave() {
        selection = nil
        TodoStore.shared.setMode(.browsing)
    }

    func select(tab: Tab) {
        guard tab != self.tab else { return }
        withAnimation(Motion.swap) {
            self.tab = tab
            selection = nil
        }
    }

    func copy(_ item: Transcript) {
        TranscriptStore.shared.copy(item)
        withAnimation(Motion.appear) { copiedID = item.id }
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 1_800_000_000)
            if copiedID == item.id { withAnimation(Motion.appear) { copiedID = nil } }
        }
    }

    func openMeeting(_ note: QuickNote) {
        NotesStore.shared.openFromVoice(note.id)
    }

    /// ⏎ on the highlighted row.
    private func activate() {
        guard let index = selection else { return }
        switch tab {
        case .meetings:
            if meetingNotes.indices.contains(index) { openMeeting(meetingNotes[index]) }
        case .dictations:
            if dictations.indices.contains(index) { copy(dictations[index]) }
        }
    }

    func handleKey(keyCode: UInt16, cmd: Bool) -> Bool {
        // Esc closes a row swiped open before it leaves the page.
        if keyCode == 53, DockState.shared.swipedNoteID != nil {
            DockState.shared.closeSwipe()
            return true
        }
        switch keyCode {
        case 18 where cmd: select(tab: .meetings)                  // ⌘1
        case 19 where cmd: select(tab: .dictations)                // ⌘2
        case 6 where cmd: TranscriptStore.shared.undoDelete()      // ⌘Z
        case 123 where !cmd: select(tab: .meetings)                // ←
        case 124 where !cmd: select(tab: .dictations)              // →
        case 125:                                                  // ↓
            guard rowCount > 0 else { return true }
            selection = min((selection ?? -1) + 1, rowCount - 1)
        case 126:                                                  // ↑
            guard rowCount > 0 else { return true }
            selection = max((selection ?? rowCount) - 1, 0)
        case 36, 76: activate()                                    // ⏎
        case 51, 117:                                              // ⌫
            guard tab == .dictations, let index = selection, dictations.indices.contains(index) else { return true }
            TranscriptStore.shared.delete(dictations[index].id)
            selection = dictations.isEmpty ? nil : min(index, dictations.count - 1)
        case 53: leave()                                           // Esc
        default: return false
        }
        return true
    }

    #if DEBUG || OTTO_LAB
    func stage(tab: Tab, selection: Int? = nil) {
        self.tab = tab
        self.selection = selection
    }
    #endif
}
