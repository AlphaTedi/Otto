import AppKit
import Foundation
import UniformTypeIdentifiers

// MARK: - Private drag type
//
// Reordering used to hand SwiftUI an NSString, which registers as
// `public.plain-text`. The notch's own shelf accepts `.plainText`, so dragging
// a to-do lit the ENTIRE panel with the system's green drop-target ring
// (Marcello, 2026-07-26) — the app was offering to drop the row into itself.
//
// A private type that conforms to nothing public means only our own reorder
// targets can ever match it. Declared in Info.plist under
// UTExportedTypeDeclarations.
extension UTType {
    static let ottoInternalItem = UTType(exportedAs: "otto.internal-item")
}
import SwiftUI

// MARK: - TodoStore — source of truth for collections + to-dos
//
// Persistence reuses the app's established pattern (one JSON file in
// Application Support, debounced writes) — same as ShelfStore/NotesStore.

/// The panel is ONE surface with modes (design PRD §§3-5): browsing is home;
/// creation is the "+" tab; category creation and Quick Find replace the
/// content in place. No floating windows.
///
/// There is no `create` mode any more. Creating a to-do used to replace the
/// whole panel with a card — a title field, two combo boxes and a Create
/// button, detached from the section it was filing into. It is now a draft row
/// pinned above the list you are already looking at (Marcello's spec,
/// 2026-08-16), which needs no mode of its own: see `draftTitle`.
enum TodoPanelMode: Equatable {
    case browsing
    case newCategory
    case find
    /// The Notes space. A SPACE, not a mode of the list: there are many lists
    /// and exactly one Notes, which is why it takes the head of the bar and
    /// never scrolls with them. State lives in NotesStore.
    case notes
    /// Meeting notes and upcoming meeting entry points live in their own
    /// permanent Calendar space beside Notes.
    case calendar
    /// The Insights page. Like Notes it is a SPACE rather than a mode — it
    /// takes a fixed pill at the head of the bar — but unlike Notes it is a
    /// place you visit weekly, which is why its pill is never filled with
    /// accent unless you are standing in it.
    case insights
    /// The Voice page: meeting notes and dictations (VoiceSpace). A SPACE,
    /// reached from the right half of the dock's Notes | Voice button.
    case voice
}

@MainActor
final class TodoStore: ObservableObject {
    static let shared = TodoStore()

    @Published private(set) var collections: [TodoCollection] = []
    @Published private(set) var items: [TodoItem] = []

    /// The collection currently being browsed. `nil` never happens after init.
    @Published var activeCollectionID: UUID?
    /// Persisted across quick-entry invocations (KB-3: category defaults to
    /// the last-used collection).
    @Published var lastUsedCollectionID: UUID?
    /// TD-3: Completed is collapsed by default.
    @Published var completedExpanded = false
    /// Which day rows inside Completed are open. Per SESSION, not persisted —
    /// the handoff is explicit, and it is right: which day you were reading
    /// last Tuesday is not a preference.
    ///
    /// Seeded with today on first use, so the section opens answering "what
    /// did I finish today" rather than making you ask.
    @Published var expandedCompletedDays: Set<Date> = [Calendar.current.startOfDay(for: Date())]
    /// Completed shows seven days and then offers the rest.
    @Published var completedShowsAllDays = false

    /// The row the keyboard is on inside the Insights "left behind" list.
    /// Independent of the browsing list's own focus: they are never on screen
    /// at the same time.
    @Published var insightsFocusedItemID: UUID?

    /// Enter and leave the Insights page.
    ///
    /// Leaving returns to the LISTS rather than to wherever you came from, and
    /// the week resets to the current one: Insights is a destination you visit,
    /// not a place the panel remembers you standing in.
    func enterInsights() {
        insightsFocusedItemID = nil
        InsightsState.shared.reset()
        CompletedArchive.shared.reload()
        setMode(.insights)
    }

    func leaveInsights() {
        insightsFocusedItemID = nil
        setMode(.browsing)
    }

    /// Walk the "left behind" list. From nothing, the key itself is the
    /// selection and enters from the side it was pressed from — the same rule
    /// the Notes stream uses.
    func moveInsightsFocus(_ offset: Int, in ids: [UUID]) {
        guard !ids.isEmpty else { insightsFocusedItemID = nil; return }
        guard let current = insightsFocusedItemID,
              let index = ids.firstIndex(of: current) else {
            insightsFocusedItemID = offset < 0 ? ids.last : ids.first
            return
        }
        insightsFocusedItemID = ids[min(max(index + offset, 0), ids.count - 1)]
    }

    func toggleCompletedDay(_ day: Date) {
        if expandedCompletedDays.contains(day) {
            expandedCompletedDays.remove(day)
        } else {
            expandedCompletedDays.insert(day)
        }
    }
    /// Bumped whenever the completion RECORD on disk changes, so whatever is
    /// showing the archive knows to read it again. A counter and not a direct
    /// call into the reader: the store writes the record, it does not own who
    /// is looking at it.
    @Published private(set) var archiveRevision: UInt = 0

    func noteArchiveChanged() { archiveRevision &+= 1 }
    /// KB-6: keyboard focus within the browsing list.
    @Published var focusedItemID: UUID?
    /// §8.3 completion sequencing: items already marked complete whose row is
    /// still holding its place in the open list. The checkbox fill and
    /// strike-through land instantly; ~0.35s later the item leaves this set
    /// and its row exits together with the panel-height shrink.
    @Published private(set) var settlingItemIDs: Set<UUID> = []
    private var settleTasks: [UUID: Task<Void, Never>] = [:]

    // MARK: - Panel modes (design PRD §§2-5)

    @Published var panelMode: TodoPanelMode = .browsing
    /// The avatar menu. Modal: while it is
    /// up the panel's other keys are inert, and it is handled at the top of the
    /// key router rather than inside a mode.
    @Published var showsAvatarMenu = false
    /// Which row the keyboard is on, -1 for none. Reset every time the menu
    /// opens: a highlight remembered from last time is a highlight on a row you
    /// did not choose.
    @Published var avatarMenuHighlight = -1

    func openAvatarMenu() {
        avatarMenuHighlight = -1
        withAnimation(NotchAnimation.hintFade) { showsAvatarMenu = true }
    }

    /// Closing must NOT change the active space or take the caret away from the
    /// capture field — the menu is a thing you look at, and looking at it is not
    /// a reason to lose what you were typing.
    func closeAvatarMenu() {
        avatarMenuHighlight = -1
        withAnimation(NotchAnimation.hintFade) { showsAvatarMenu = false }
    }

    func moveAvatarMenuHighlight(_ offset: Int, count: Int) {
        guard count > 0 else { return }
        if avatarMenuHighlight < 0 {
            avatarMenuHighlight = offset < 0 ? count - 1 : 0
            return
        }
        avatarMenuHighlight = (avatarMenuHighlight + offset + count) % count
    }
    /// NC-1/NC-2: at most one row shows its note + checklist at a time.
    @Published var expandedItemID: UUID?
    /// One-shot request to put the caret in a row's TITLE — the keyboard
    /// mirror of clicking the row. Set by ⏎ in the key router, consumed by
    /// the row the moment it has begun editing. A flag rather than a direct
    /// call for the same reason `draftWantsFocus` is one: the row view is
    /// the only thing that can focus its own field.
    @Published var titleEditRequestID: UUID?

    // MARK: Step focus
    //
    // Steps had NO focus identity outside their own views — just a local
    // `@FocusState` in each row. Two things followed from that.
    //
    // Return in the step draft re-asserted `focused = true` synchronously,
    // but the commit mutates `items`, which redraws the parent row, and that
    // assignment could be lost in the rebuild. Whether it survived came down
    // to timing, which is why it worked here and not on Marcello's other Mac
    // (2026-09-05). Routing focus through the store makes it a request the
    // view answers AFTER the redraw, instead of a value the redraw can eat.
    //
    // And the key router could not address a step at all — it cannot reach
    // into a view's `@FocusState` — so the arrow keys had nothing to move
    // between. Now there is a name for "which step has the caret".

    /// Which field inside an opened to-do holds the caret.
    ///
    /// Was step-only. An opened to-do is a small form — title, note, then the
    /// checklist — and the caret could reach the steps from the keyboard but
    /// not the title or the note, so writing a note still cost a trip to the
    /// trackpad (Marcello, 2026-09-05). One chain covers all of it.
    enum DetailFocus: Equatable {
        case title
        case note
        case step(UUID)
        /// The always-open trailing slot. A case rather than a nil UUID so the
        /// two cannot be confused.
        case stepDraft
    }

    /// The field the caret is in, and the to-do it belongs to.
    @Published var focusedDetail: (item: UUID, target: DetailFocus)? {
        didSet { detailFocusRequest &+= 1 }
    }

    /// Bumped on every assignment, including one that re-selects the same
    /// target. After committing a step the draft has to regain focus while
    /// still pointing at `.stepDraft` — with only the value to observe, that
    /// is not a change and nothing would happen.
    @Published private(set) var detailFocusRequest: UInt = 0

    /// The fields of one to-do, in the order the arrows walk them.
    func detailChain(for itemID: UUID) -> [DetailFocus] {
        guard let item = items.first(where: { $0.id == itemID }) else { return [] }
        return [.title, .note] + item.checklist.map { .step($0.id) } + [.stepDraft]
    }

    /// Move the caret within one to-do. Returns false when the move would
    /// leave the form, so the caller decides what is above or below it.
    @discardableResult
    func moveDetailFocus(_ offset: Int, in itemID: UUID) -> Bool {
        let chain = detailChain(for: itemID)
        guard let target = focusedDetail?.target,
              let current = chain.firstIndex(of: target) else { return false }
        let next = current + offset
        guard next >= 0, next < chain.count else { return false }
        focusedDetail = (itemID, chain[next])
        return true
    }

    func focusDetail(_ target: DetailFocus, in itemID: UUID) {
        focusedDetail = (itemID, target)
    }

    /// Put the caret in the trailing draft slot of a to-do.
    func focusStepDraft(in itemID: UUID) {
        focusedDetail = (itemID, .stepDraft)
    }

    func clearDetailFocus() {
        focusedDetail = nil
    }

    /// Step out of one to-do's form and into the next one's, still typing.
    ///
    /// The chain inside a to-do ends at its draft slot; before this the caret
    /// stopped there, so writing down a list of things meant opening each one
    /// by hand. Down from the last field opens the next to-do and lands in its
    /// title; up from the title does the same backwards. Returns false at
    /// either end of the section, where the caret leaves the form entirely.
    @discardableResult
    func moveDetailToAdjacentItem(_ offset: Int, from itemID: UUID) -> Bool {
        guard let collection = activeCollection else { return false }
        let rows = openItems(in: collection)
        guard let here = rows.firstIndex(where: { $0.id == itemID }) else { return false }
        let next = here + offset
        guard next >= 0, next < rows.count else { return false }

        let target = rows[next].id
        withAnimation(Motion.contentHug) {
            expandedItemID = target
        }
        focusedItemID = target
        // The title is the predictable landing: going down you arrive at the
        // top of the next form, going up at the top of the previous one, so
        // the key always means the same thing.
        focusedDetail = (target, .title)
        return true
    }

    /// ⏎ on a focused row: open it and hand the caret to its title, exactly
    /// as a click does (activateRow). One gesture, two inputs.
    func requestTitleEdit(_ id: UUID) {
        guard let item = items.first(where: { $0.id == id }), !item.isCompleted else { return }
        withAnimation(Motion.contentHug) { expandedItemID = id }
        titleEditRequestID = id
    }

    // MARK: - Inline creation
    //
    // The draft row. It is ALWAYS on screen, at the top of the list — not
    // summoned by a shortcut. Making it appear only on ⌃⇧N left the panel
    // with no visible way to create anything at all: "when I open the notch
    // normally, I don't see, and I don't know how to actually create new
    // to-do items" (Marcello, 2026-08-16). It is the same reasoning that put
    // an always-open trailing row in the step checklist, one level up.
    //
    // ⌃⇧N now puts the CARET in it rather than conjuring it, ⇥ re-aims it at
    // another section, and ⏎ files it there.
    //
    // The row is fixed at the top and ⇥ changes the destination and the list
    // beneath it, never the row itself. That is why the draft lives here
    // rather than in the view — the list below is rebuilt
    // (`.id(collection.id)`) on every section switch, and anything owned by
    // that subtree would lose its text and its caret exactly when the user is
    // mid-sentence.

    /// What is being typed into the draft row.
    @Published var draftTitle = ""

    /// True while the caret is actually in the draft row.
    ///
    /// Distinct from "the row exists", which is now always. Only the caret
    /// pins the panel open; a row merely sitting there must not stop the
    /// notch from ever auto-collapsing again.
    @Published var draftFocused = false
    /// Set to ask the view to take the caret; the field clears it once it has.
    /// A flag rather than a direct call because the field may not exist yet —
    /// ⌃⇧N from another app asks for focus before the panel has even opened.
    @Published var draftWantsFocus = false

    /// Where a committed draft will actually land.
    ///
    /// Today is a live query across every collection, not a bucket, so it can
    /// never be a destination. A draft aimed at it files into the default
    /// section instead — and the row wears THAT section's color, so the
    /// redirection is visible while typing rather than a surprise on ⏎.
    var draftDestination: TodoCollection? {
        if let active = activeCollection, !active.isSystemToday { return active }
        return defaultCreationCollectionID.flatMap { collection(id: $0) }
    }

    /// ⌃⇧N / ⌘N: put the caret in the draft row.
    ///
    /// `fromGlobalShortcut` also jumps to the user's default section, never
    /// whatever was last browsed — someone summoning the notch from another
    /// app has no idea which tab it was left on.
    func focusDraft(fromGlobalShortcut: Bool) {
        if fromGlobalShortcut, let target = defaultCreationCollectionID {
            withAnimation(Motion.contentHug) { activeCollectionID = target }
        }
        // All three inside the transaction, not just the collection swap.
        //
        // Closing an expanded row is a height change; done outside an
        // animation it snapped shut while the panel around it was still
        // settling from the section change.
        withAnimation(Motion.contentHug) {
            panelMode = .browsing
            // The caret is about to belong to the draft; nothing in the list
            // below should still look selected or open underneath it.
            focusedItemID = nil
            expandedItemID = nil
        }
        draftWantsFocus = true
    }

    /// Step out of the draft field, keeping what was typed.
    ///
    /// Deliberately not a discard. Escape backs out ONE level everywhere else
    /// in this panel (close policy rule 3), so here it hands the caret back to
    /// the list and a second Escape closes the notch — two presses to get all
    /// the way out, and a half-written to-do survives both. Clicking dead
    /// space in the panel lands here too.
    ///
    /// It actually resigns first responder rather than only lowering a flag.
    /// `draftFocused` is REPORTED by the text view, not obeyed by it, so
    /// clearing it alone left the caret blinking in a field the app had
    /// already decided was unfocused (Marcello, 2026-08-16).
    func blurDraft() {
        draftWantsFocus = false
        draftFocused = false
        // Find the window actually holding the draft's caret rather than
        // trusting NSApp.keyWindow: the notch is a non-activating panel, so
        // it can host a live caret while some other window (or no window at
        // all) is key — and asking the wrong window to resign left the caret
        // blinking in a field the app had already decided was unfocused.
        let window = NSApp.windows.first {
            ($0.firstResponder as? NSView)?.identifier
                == HighlightingTitleField.fieldIdentifier
        }
        window?.makeFirstResponder(nil)
    }

    /// The panel closed: the caret is gone with it, but the text is not.
    /// Close policy rule 2 — an outside click always closes, and "the creation
    /// draft survives (KB-11), nothing is lost".
    func releaseDraftFocus() {
        draftWantsFocus = false
        draftFocused = false
    }

    /// ⇥ — the tab cycle, which is also plain section switching.
    ///
    /// One function for both: with the draft row always present, "change the
    /// destination" and "switch tabs" are the same act, and Marcello asked for
    /// ⇥ to switch sections whether or not he is typing. Today IS included
    /// here — it is a tab like any other to read — and `draftDestination`
    /// handles the fact that nothing can be filed into it.
    func cycleCollection(by offset: Int = 1) {
        let row = visibleCollections
        guard row.count > 1 else { return }
        let idx = row.firstIndex { $0.id == activeCollectionID } ?? 0
        let count = row.count
        let next = ((idx + offset) % count + count) % count
        withAnimation(Motion.contentHug) {
            activeCollectionID = row[next].id
        }
        focusedItemID = nil
        expandedItemID = nil
    }

    /// Walk the space bar as ONE ring: Notes, Calendar, then every list in the
    /// order they are drawn.
    ///
    /// Notes is a space and the lists are spaces, and they sit in one row —
    /// so the key that moves between them has to see one row too. Cycling the
    /// lists while treating Notes as a place you can only leave by mouse is
    /// what made the bar look like a row of equals that behaved like two
    /// different things (Marcello, 2026-09-06).
    func cycleSpace(by offset: Int) {
        let row = visibleCollections
        guard !row.isEmpty else { return }
        // Index 0 is Notes — its meeting notes included: Calendar is no longer
        // a space of its own but a view INSIDE Notes (2026-09-25 spec). The
        // lists follow.
        let current: Int = {
            if panelMode == .notes || panelMode == .calendar { return 0 }
            guard let index = row.firstIndex(where: { $0.id == activeCollectionID }) else { return 1 }
            return index + 1
        }()
        let count = row.count + 1
        let next = ((current + offset) % count + count) % count
        if next == 0 {
            if panelMode != .notes { NotesStore.shared.enterSpace() }
        } else {
            if panelMode == .notes || panelMode == .calendar { NotesStore.shared.leaveSpace() }
            withAnimation(Motion.contentHug) { activeCollectionID = row[next - 1].id }
            focusedItemID = nil
            expandedItemID = nil
            readyToType()
        }
    }

    /// ⏎ — file the draft into the destination the row is pointing at. The
    /// caret STAYS in the field, so the next to-do is just more typing.
    ///
    /// It used to let go on ⏎ (Marcello, 2026-08-16), because closing the
    /// notch after one to-do then cost two Escapes — one to leave a field
    /// the user had already finished with. That cost is gone: Esc in an
    /// EMPTY field closes the notch outright, so a burst of to-dos is
    /// type-⏎-type-⏎-Esc and a single one is type-⏎-Esc. Keeping the caret
    /// is now free, and it is what Thomas asked for (2026-09-01).
    @discardableResult
    func commitDraft() -> Bool {
        // NL-4: a recognized date phrase becomes a real due date — and STAYS
        // in the title, written out ("Thu, Oct 22"), where the row draws it
        // as a date chip in the sentence (Marcello, 2026-10-20: it used to
        // leave the title, and the to-do read as if the date were lost).
        let parsed = NLDateParser.parse(draftTitle)
        let title = parsed.map {
            (draftTitle as NSString).replacingCharacters(in: $0.nsRange,
                                                         with: NLDateParser.token(for: $0.date))
        } ?? draftTitle
        guard !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              let target = draftDestination?.id,
              addItem(title: title, collectionID: target,
                      dueDate: parsed?.date) != nil else { return false }
        Analytics.track(.todoCreated(.draft, hasDueDate: parsed?.date != nil))
        // ⏎ kept the row as one to-do: its suggestions are done with.
        if AIProposals.shared.isActive, AIProposals.shared.meetingNoteID == nil { AIProposals.shared.cancel() }
        draftTitle = ""
        // Re-assert rather than assume: the field reports its own focus, and
        // the list re-rendering underneath must not be able to take it.
        draftWantsFocus = true
        return true
    }

    // MARK: - Navigation path (top-navigation spec)
    //
    // The top bar reads WHERE the user is from here: the root space, then any
    // page opened inside it. DERIVED from the state that already exists —
    // panelMode, NotesStore's open note — never stored beside it, so there is
    // no second flag that could leave two navigation bars on screen at once.

    struct PanelStop: Equatable {
        let title: String
    }

    var panelPath: [PanelStop] {
        let notes = NotesStore.shared
        let root: String
        switch panelMode {
        case .notes: root = L10n.t("filter.notes")
        case .calendar: root = L10n.t("filter.calendar")
        case .voice: root = L10n.t("voice.page")
        default: root = activeCollection?.name ?? ""
        }
        var path = [PanelStop(title: root)]
        switch panelMode {
        case .insights: path.append(PanelStop(title: L10n.t("insights.title")))
        case .newCategory: path.append(PanelStop(title: L10n.t("todo.newSection")))
        case .notes, .calendar:
            if let id = notes.openNoteID {
                let title = notes.note(id: id)?.title ?? notes.pendingMeetingNote?.title ?? ""
                path.append(PanelStop(title: title))
            }
        default: break
        }
        return path
    }

    /// Back — exactly one level, through the same verbs Esc already uses.
    func goBack() {
        let notes = NotesStore.shared
        if (panelMode == .notes || panelMode == .calendar), notes.openNoteID != nil {
            notes.closeNote()
            return
        }
        switch panelMode {
        case .insights: leaveInsights()
        case .newCategory: setMode(.browsing)
        case .voice: VoiceSpace.shared.leave()
        default: break
        }
    }

    /// Whether the space bar is drawn.
    ///
    /// It is up in the Notes space as well as in a list — the Notes pill LIVES
    /// in that bar, and it is the only way back to the lists. Hiding it there
    /// would have made the one space you cannot scroll away from into the one
    /// space you cannot leave. The surfaces that replace the whole panel
    /// (creation, Quick Find) still take the bar with them.
    var showsSpaceBar: Bool {
        // Hidden while a note is OPEN. The note is one level below the
        // stream and the bar belongs to the stream level (design handoff,
        // view 4) — and it is not only tidiness: the note's own budget is
        // 556 less the header and the bottom bar, so leaving the bar in as
        // well puts the panel 67pt over its block. That is the exact
        // overflow that has already been fixed twice on this surface.
        //
        // The way out is the chevron, which now answers the pointer, plus
        // Esc and ⌘[ through the key router.
        if (panelMode == .notes || panelMode == .calendar), NotesStore.shared.openNoteID != nil { return false }
        return panelMode == .browsing || panelMode == .notes || panelMode == .calendar
            || panelMode == .insights || panelMode == .voice
    }

    /// While any non-browsing surface is up, the notch must not auto-collapse
    /// under the user mid-typing. Checked by NotchController.triggerCollapse.
    /// A caret in the draft row counts; the row merely existing does not.
    var isPanelPinnedOpen: Bool {
        panelMode != .browsing || draftFocused
            // The B3 dock's space menu or new-space card is up.
            || DockState.shared.isBusy
            // AI proposals waiting for ⏎ or Esc.
            || AIProposals.shared.isActive
            || VoiceDictation.shared.isActive
            || MeetingRecorder.shared.isRecording
            || MeetingRecorder.shared.offer != nil
            // A release's feature carousel (FeatureTour).
            || FeatureTour.shared.isPresented
            // A dictation waiting for Copy.
            || PushToTalkDictation.shared.isReady
            // An Otto Lab review tool is in use on the notch.
            || LabPin.isOn
    }

    /// QF: Quick Find state — query, cross-category matches, ↑↓ selection.
    @Published var findQuery = ""
    @Published var findSelection = 0

    /// Where ⌃⇧N starts: simply the FIRST real section in the tab row.
    ///
    /// It used to be an explicitly chosen default (FB8), stored per-category
    /// and set from a tab's context menu, which took precedence over tab
    /// order. Two mechanisms for one outcome, and the invisible one won —
    /// so a user who dragged Work to the front and then pressed ⌃⇧N still
    /// landed in Personal, with nothing on screen explaining why (Marcello,
    /// 2026-08-16). Order is the visible mechanism, so order is the only one:
    /// drag the section you use most to the front and the shortcut follows it.
    ///
    /// Today is skipped because it is a live query, not a bucket.
    var defaultCreationCollectionID: UUID? {
        firstUserCollection?.id
    }

    func setMode(_ mode: TodoPanelMode) {
        guard panelMode != mode else { return }
        withAnimation(Motion.contentHug) {
            panelMode = mode
            if mode == .find { findQuery = ""; findSelection = 0 }
            // A surface that replaces the list replaces the draft row sitting
            // above it too — there is nothing left for the caret to be in.
            if mode != .browsing { draftFocused = false; draftWantsFocus = false }
        }
    }

    /// The notch is closing: keep the space the user was in, end only what
    /// is transient.
    ///
    /// The lists, Notes (with its open note), Calendar and Insights are
    /// PLACES, and the notch reopens in them. Find, New section and voice are
    /// passing states — a half-typed search is not somewhere to come back to.
    func settleForClose() {
        switch panelMode {
        case .browsing, .notes, .calendar, .insights, .voice: break
        case .find, .newCategory: setMode(.browsing)
        }
    }

    /// The caret, into whichever field the current space shows.
    func requestCaretForCurrentSpace() {
        let notes = NotesStore.shared
        switch panelMode {
        case .browsing: draftWantsFocus = true
        case .notes: notes.openNoteID != nil ? notes.focusBody() : notes.focusComposer()
        case .calendar:
            if notes.openNoteID != nil { notes.focusBody() } else { notes.meetingSearchFocus = true }
        case .find, .newCategory, .insights, .voice: break
        }
    }

    /// QF-1: cross-category title search.
    var findMatches: [TodoItem] {
        let q = findQuery.trimmingCharacters(in: .whitespaces)
        guard !q.isEmpty else { return [] }
        return items
            .filter { !$0.isCompleted && $0.title.localizedCaseInsensitiveContains(q) }
            .sorted { $0.title.localizedCaseInsensitiveCompare($1.title) == .orderedAscending }
    }

    /// QF-3: jump straight to the match and its category.
    func jumpToFindSelection() {
        let matches = findMatches
        guard !matches.isEmpty else { setMode(.browsing); return }
        let item = matches[min(findSelection, matches.count - 1)]
        withAnimation(Motion.contentHug) {
            panelMode = .browsing
            activeCollectionID = item.collectionID
            focusedItemID = item.id
        }
    }

    // MARK: - Notes & checklist (NC-1..4)

    /// End whatever is being typed in the panel, committing it.
    ///
    /// Two different edits can be live: a row's title, and the draft row at
    /// the top. Clicking dead space means "stop typing" for both — singling
    /// out one of them is the bug this exists to prevent.
    ///
    /// Closing the row is what actually releases the caret: the editor only
    /// exists while a row is expanded, so collapsing removes the focused
    /// field, and TodoItemRow's `onChange(of: isExpanded)` saves the draft on
    /// the way out. One path, so clicking off a field can never diverge from
    /// what Return and clicking-the-row-shut already do.
    func endEditing() {
        blurDraft()
        // Selection goes too, not just the open row.
        //
        // Clicking a to-do rings it blue and there was no way to un-ring it:
        // arrows moved the selection along, but nothing put it back to nobody
        // selected (Marcello, 2026-08-19). A selection you cannot clear is a
        // mode the user has been put into and cannot leave.
        focusedItemID = nil
        guard expandedItemID != nil else { return }
        withAnimation(Motion.contentHug) { expandedItemID = nil }
    }

    /// Rename an existing to-do.
    ///
    /// Until now a title was write-once: you could add a note or a step to a
    /// row but never fix the words themselves, so a typo meant deleting the
    /// item and retyping it — "kind of a blocker" for a developer using this
    /// daily (Marcello's tester, 2026-08-10).
    ///
    /// An empty or whitespace-only title is REFUSED rather than saved: a row
    /// with no text is unidentifiable and unrecoverable from the list, so the
    /// edit is simply discarded and the old title stands.
    func rename(_ id: UUID, to title: String) {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              let idx = items.firstIndex(where: { $0.id == id }),
              items[idx].title != trimmed else { return }
        items[idx].title = trimmed
        scheduleSave()
    }

    /// Wrapped, unlike before: a note growing past a line changes the row's
    /// height, and an unanimated height change inside a panel that is itself
    /// animating is the one place where the two visibly disagree.
    func setNote(_ note: String, for id: UUID) {
        guard let idx = items.firstIndex(where: { $0.id == id }) else { return }
        withAnimation(Motion.contentHug) { items[idx].note = note }
        scheduleSave()
    }

    func addChecklistItem(_ title: String, to id: UUID) {
        let trimmed = title.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty,
              let idx = items.firstIndex(where: { $0.id == id }) else { return }
        withAnimation(Motion.contentHug) {
            items[idx].checklist.append(ChecklistItem(id: UUID(), title: trimmed, isDone: false))
        }
        scheduleSave()
    }

    /// Rename a step.
    ///
    /// Steps were write-once: you could tick one or delete it, but the words
    /// themselves were fixed, so a typo meant deleting the step and retyping
    /// it — the same dead end the to-do TITLE had before `rename` (a user of
    /// Marcello's, 2026-08-18).
    ///
    /// Empty is REFUSED rather than saved, exactly as `rename` refuses it: a
    /// step with no text is unidentifiable and cannot be recovered from the
    /// list, so the edit is discarded and the old title stands. Deleting is
    /// what the × is for.
    func renameChecklistItem(_ stepID: UUID, in id: UUID, to title: String) {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              let idx = items.firstIndex(where: { $0.id == id }),
              let step = items[idx].checklist.firstIndex(where: { $0.id == stepID }),
              items[idx].checklist[step].title != trimmed else { return }
        items[idx].checklist[step].title = trimmed
        scheduleSave()
    }

    func toggleChecklistItem(_ stepID: UUID, in id: UUID) {
        guard let idx = items.firstIndex(where: { $0.id == id }),
              let step = items[idx].checklist.firstIndex(where: { $0.id == stepID }) else { return }
        withAnimation(Motion.hintFade) {
            items[idx].checklist[step].isDone.toggle()
        }
        scheduleSave()
    }

    func deleteChecklistItem(_ stepID: UUID, in id: UUID) {
        guard let idx = items.firstIndex(where: { $0.id == id }) else { return }
        withAnimation(Motion.contentHug) {
            items[idx].checklist.removeAll { $0.id == stepID }
        }
        scheduleSave()
    }

    // MARK: - Tab indicators (PR-1..3, revised 2026-07-23)

    /// How many to-dos are still open in a category — the number shown on its
    /// tab. nil when the category holds nothing at all (no indicator); 0 means
    /// "everything here is done" and renders as a checkmark.
    func remainingCount(for collection: TodoCollection) -> Int? {
        let open = openItems(in: collection).filter { !$0.isCompleted }.count
        let done = completedItems(in: collection).count
            + openItems(in: collection).filter(\.isCompleted).count
        guard open + done > 0 else { return nil }
        return open
    }

    /// Completed fraction — no longer drives the tab chip (the ring proved
    /// unreadable at 14pt), kept for any larger progress affordance.
    func progress(for collection: TodoCollection) -> Double? {
        let open = openItems(in: collection).filter { !$0.isCompleted }.count
        let done = completedItems(in: collection).count + openItems(in: collection).filter(\.isCompleted).count
        let total = open + done
        guard total > 0 else { return nil }
        return Double(done) / Double(total)
    }

    private var saveWork: Task<Void, Never>?

    // MARK: - Storage

    private static var directory: URL {
        return AppBuild.supportDirectory.appendingPathComponent("Todo", isDirectory: true)
    }
    private var fileURL: URL { Self.directory.appendingPathComponent("todos.json") }

    private struct Payload: Codable {
        var collections: [TodoCollection]
        var items: [TodoItem]
        var lastUsedCollectionID: UUID?
        // `defaultCollectionID` (FB8) was removed 2026-08-16 — tab order is now
        // the only thing that decides where ⌃⇧N files. Old files still carry
        // the key; Codable ignores keys the struct no longer declares, so they
        // keep loading and the value is simply dropped on the next save.
    }

    private init() {
        try? FileManager.default.createDirectory(at: Self.directory, withIntermediateDirectories: true)
        load()
        if collections.isEmpty {
            if DemoMode.isOn {
                (collections, items) = DemoData.todos()
                scheduleSave()
            } else {
                seedStarterCollections()
            }
        }
        activeCollectionID = firstUserCollection?.id ?? collections.first?.id
        lastUsedCollectionID = lastUsedCollectionID ?? firstUserCollection?.id
        // Old completions leave the live store for the Markdown archive on
        // every launch; while the app stays running, the collapse path calls
        // this once a day. Deferred a turn so the singleton finishes
        // initializing before the vault (which reads other singletons) runs.
        Task { @MainActor [weak self] in self?.archiveOldCompletedIfNeeded(force: true) }
    }

    /// TD-1: a starter set, fully renameable/deletable.
    private func seedStarterCollections() {
        // Seed colors come from the design reference palette (DT §0).
        collections = [
            TodoCollection(id: UUID(), name: "Today", colorHex: "#E8C15A",
                           sortOrder: 0, shortcutKey: "1", isSystemToday: true),
            TodoCollection(id: UUID(), name: "Work", colorHex: "#7FB8E0",
                           sortOrder: 1, shortcutKey: "2"),
            TodoCollection(id: UUID(), name: "Personal", colorHex: "#C99EE0",
                           sortOrder: 2, shortcutKey: "3"),
        ]
        assignMissingTints()
        scheduleSave()
    }

    // MARK: - Derived

    var firstUserCollection: TodoCollection? {
        collections.first { !$0.isSystemToday }
    }

    /// The sections a user actually sees. Today is not one of them.
    ///
    /// Today was a smart view aggregating meetings and anything due today.
    /// Meetings have their own panel now, and what was left was a section you
    /// could not file into, could not reorder meaningfully, and which sat
    /// first in a row whose first entry decides where ⌃⇧N lands. It is hidden
    /// rather than deleted — the collection still exists in the file, so
    /// nothing a user made goes anywhere, and turning it back on is one line.
    var visibleCollections: [TodoCollection] {
        collections.filter { !$0.isSystemToday }
    }

    var activeCollection: TodoCollection? {
        // Falls back to a VISIBLE section: resolving to Today would light no
        // tab and list nothing, which reads as the panel being broken.
        collections.first { $0.id == activeCollectionID }
            ?? firstUserCollection ?? collections.first
    }

    func collection(id: UUID) -> TodoCollection? {
        collections.first { $0.id == id }
    }

    /// TD-8: Today is a live smart aggregation — anything due today (or
    /// overdue), pulled from every collection.
    /// Every other collection is a plain membership query.
    func openItems(in collection: TodoCollection) -> [TodoItem] {
        // A settling item is technically completed but its row hasn't exited
        // yet — it keeps its slot so the strike-through is visible in place.
        let stillVisible: (TodoItem) -> Bool = { [settlingItemIDs] in
            !$0.isCompleted || settlingItemIDs.contains($0.id)
        }
        let base: [TodoItem]
        if collection.isSystemToday {
            let endOfToday = Calendar.current.startOfDay(for: Date()).addingTimeInterval(86400)
            base = items.filter { item in
                guard stillVisible(item) else { return false }
                if let due = item.dueDate, due < endOfToday { return true }
                return false
            }
        } else {
            base = items.filter { stillVisible($0) && $0.collectionID == collection.id }
        }
        return base.sorted { $0.sortOrder < $1.sortOrder }
    }

    /// TD-3: Completed is scoped to the CATEGORY being browsed, most recent
    /// first. Today — being a smart cross-collection view — shows what was
    /// completed today, anywhere.
    func completedItems(in collection: TodoCollection) -> [TodoItem] {
        let base = items.filter { $0.isCompleted && !settlingItemIDs.contains($0.id) }
        let scoped: [TodoItem]
        if collection.isSystemToday {
            let startOfToday = Calendar.current.startOfDay(for: Date())
            scoped = base.filter { ($0.completedAt ?? .distantPast) >= startOfToday }
        } else {
            scoped = base.filter { $0.collectionID == collection.id }
        }
        return scoped.sorted { ($0.completedAt ?? .distantPast) > ($1.completedAt ?? .distantPast) }
    }

    // MARK: - Collections

    @discardableResult
    func addCollection(name: String, colorHex: String, tint: String? = nil) -> TodoCollection {
        let next = (collections.map(\.sortOrder).max() ?? -1) + 1
        let shortcut = next < 9 ? String(next + 1) : nil
        let taken = Set(collections.compactMap(\.tint))
        let collection = TodoCollection(
            id: UUID(), name: name, colorHex: colorHex,
            sortOrder: next, shortcutKey: shortcut,
            tint: tint ?? SpaceTint.assign(name: name, isToday: false, taken: taken).key
        )
        withAnimation(Motion.contentHug) { collections.append(collection) }
        scheduleSave()
        return collection
    }

    func deleteCollection(_ id: UUID) {
        guard let victim = collection(id: id), !victim.isSystemToday else { return }
        withAnimation(Motion.contentHug) {
            collections.removeAll { $0.id == id }
            items.removeAll { $0.collectionID == id }
        }
        if activeCollectionID == id { activeCollectionID = collections.first?.id }
        if lastUsedCollectionID == id { lastUsedCollectionID = firstUserCollection?.id }
        scheduleSave()
    }

    /// Rename a space (the B3 dock's space menu). The Markdown mirror follows:
    /// the section's file is rewritten under the new name and the old one,
    /// being in the vault's manifest, is removed (MarkdownVault.exportNow).
    func renameCollection(_ id: UUID, to name: String) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let index = collections.firstIndex(where: { $0.id == id }),
              !collections[index].isSystemToday, collections[index].name != trimmed else { return }
        collections[index].name = trimmed
        scheduleSave()
    }

    /// Recolour a space: its stored tint is what every view reads.
    func setCollectionTint(_ id: UUID, _ tint: SpaceTint) {
        guard let index = collections.firstIndex(where: { $0.id == id }),
              collections[index].tint != tint.key else { return }
        withAnimation(.easeInOut(duration: 0.3)) { collections[index].tint = tint.key }
        scheduleSave()
    }

    /// The first palette colour no space wears yet — what a new space starts
    /// with (final flow 4.7).
    var nextUnusedTint: SpaceTint {
        let taken = Set(collections.compactMap(\.tint))
        return SpaceTint.palette.first { !taken.contains($0.key) } ?? SpaceTint.palette[0]
    }

    /// Tab order is the user's to own — "if my use case is mostly Work,
    /// Personal first is annoying" (Marcello, 2026-07-15). ⌘1…⌘9 and the
    /// default landing tab follow the new order automatically.
    func moveCollection(_ id: UUID, by offset: Int) {
        guard let from = collections.firstIndex(where: { $0.id == id }) else { return }
        let to = from + offset
        guard to >= 0, to < collections.count else { return }
        withAnimation(Motion.contentHug) {
            collections.swapAt(from, to)
            for (i, _) in collections.enumerated() {
                collections[i].sortOrder = i
            }
        }
        scheduleSave()
    }

    /// Drag-to-reorder for the tab row: drop `id` into `targetID`'s slot.
    /// Any tab can move, including Today — the "+" chips aren't collections
    /// so they're never part of this (Marcello, 2026-07-23).
    func moveCollection(_ id: UUID, before targetID: UUID) {
        guard id != targetID,
              let from = collections.firstIndex(where: { $0.id == id }),
              let to = collections.firstIndex(where: { $0.id == targetID }) else { return }
        withAnimation(Motion.contentHug) {
            let moved = collections.remove(at: from)
            collections.insert(moved, at: to)
            for (i, _) in collections.enumerated() {
                collections[i].sortOrder = i
            }
        }
        scheduleSave()
    }

    /// Drop past the last tab. `moveCollection(_:before:)` can only ever land a
    /// section in FRONT of another one, so without this the trailing slot is
    /// unreachable by drag — the same gap the to-do list has `moveToEnd` for.
    func moveCollectionToEnd(_ id: UUID) {
        guard let from = collections.firstIndex(where: { $0.id == id }),
              from != collections.count - 1 else { return }
        withAnimation(Motion.contentHug) {
            let moved = collections.remove(at: from)
            collections.append(moved)
            for (i, _) in collections.enumerated() {
                collections[i].sortOrder = i
            }
        }
        scheduleSave()
    }

    /// KB-8: ⌘1…⌘9 select by tab order.
    func selectCollection(atIndex index: Int) {
        let ordered = visibleCollections.sorted { $0.sortOrder < $1.sortOrder }
        guard index >= 0, index < ordered.count else { return }
        withAnimation(Motion.contentHug) {
            activeCollectionID = ordered[index].id
            panelMode = .browsing
        }
        focusedItemID = nil
        expandedItemID = nil
    }

    /// Every route into a different section funnels through here, so the tap
    /// is stated once rather than at each of ⇥, ⌘1…9 and the tab chips.
    func selectCollection(_ id: UUID) {
        // Only when it actually changes. Re-selecting the tab you are already
        // on is not a navigation, and tapping for it would fire on every stray
        // click at the foot of the panel.
        let changed = activeCollectionID != id
        withAnimation(Motion.contentHug) {
            activeCollectionID = id
            panelMode = .browsing
        }
        focusedItemID = nil
        expandedItemID = nil
        if changed { HapticManager.shared.sectionChanged() }
        readyToType()
    }

    /// Put the caret in this section's draft row, the way entering Notes or
    /// Calendar puts it in theirs.
    ///
    /// Those two spaces focus their own field on appear, which is why they
    /// were always ready to type and a to-do section never was. One call, from
    /// the two places a section becomes the active one.
    ///
    /// Only while the panel is OPEN: asking for the caret in a panel nobody
    /// can see is a request that gets thrown away when it later becomes key,
    /// and worse, it would arm the field for a hover-open that must not take
    /// focus from the app the user is actually typing in.
    private func readyToType() {
        guard AppState.shared.isNotchExpanded, panelMode == .browsing else { return }
        draftWantsFocus = true
    }

    // MARK: - Items

    /// Create a to-do out of a phrase underlined in a note, and remember where
    /// it came from.
    ///
    /// It goes through `addItem` rather than building an item of its own: one
    /// creation path means a to-do born in a note lands at the top of its list,
    /// files into a real collection, ticks the haptic and saves, exactly like
    /// one typed into the capture field. A second path is how two kinds of
    /// to-do come to behave differently.
    @discardableResult
    func addItem(fromNote noteID: UUID, phrase: String, title: String,
                 collectionID: UUID, dueDate: Date?) -> TodoItem? {
        if let existing = todo(forNote: noteID, phrase: phrase) { return existing }
        if NotesStore.shared.note(id: noteID)?.meetingContext != nil {
            return addMeetingItem(title: title, collectionID: collectionID, dueDate: dueDate, noteID: noteID, phrase: phrase)
        }
        guard let created = addItem(title: title, collectionID: collectionID,
                                    dueDate: dueDate,
                                    meetingNoteID: NotesStore.shared.note(id: noteID)?.meetingContext == nil ? nil : noteID) else { return nil }
        guard let index = items.firstIndex(where: { $0.id == created.id }) else { return created }
        items[index].sourceNoteID = noteID
        items[index].sourcePhrase = phrase
        scheduleSave()
        return items[index]
    }

    /// A meeting task is acknowledged only after its JSON record is durable.
    /// Failure leaves the draft available and rolls back the uncommitted row.
    func addMeetingItem(title: String, collectionID: UUID, dueDate: Date?, noteID: UUID,
                        phrase: String? = nil) -> TodoItem? {
        let oldCollection = activeCollectionID
        let oldLast = lastUsedCollectionID
        guard let created = addItem(title: title, collectionID: collectionID,
                                    dueDate: dueDate, meetingNoteID: noteID),
              let index = items.firstIndex(where: { $0.id == created.id }) else { return nil }
        if let phrase { items[index].sourceNoteID = noteID; items[index].sourcePhrase = phrase }
        saveWork?.cancel(); saveWork = nil
        guard writePayload() else {
            items.removeAll { $0.id == created.id }
            activeCollectionID = oldCollection; lastUsedCollectionID = oldLast
            return nil
        }
        return items[index]
    }

    func unlinkEditedNotePhrases(noteID: UUID, text: String) {
        var changed = false
        for index in items.indices where items[index].sourceNoteID == noteID {
            if let phrase = items[index].sourcePhrase, !text.contains(phrase) {
                items[index].sourceNoteID = nil
                items[index].sourcePhrase = nil
                changed = true
            }
        }
        if changed { scheduleSave() }
    }

    /// The sections a note's action picker offers, in order — last-used first,
    /// because the list you filed into last is overwhelmingly the one you mean
    /// now. Shared with the 1-3 keys so the numbers match what is drawn.
    func pickerSections() -> [TodoCollection] {
        let all = collections.filter { !$0.isSystemToday }
        guard let last = lastUsedCollectionID,
              let index = all.firstIndex(where: { $0.id == last }) else { return all }
        var ordered = all
        ordered.insert(ordered.remove(at: index), at: 0)
        return ordered
    }

    /// The to-do a note's underlined phrase produced, if it still exists.
    /// Matched on the PHRASE rather than a character range: ranges do not
    /// survive editing the lines above them.
    /// Repoints a note-made to-do at its phrase as it really stands in the
    /// note (NoteRepair). The title follows only if it was never edited — a
    /// title the user wrote is theirs.
    func relinkNotePhrase(itemID: UUID, to phrase: String) {
        guard let index = items.firstIndex(where: { $0.id == itemID }),
              let old = items[index].sourcePhrase, old != phrase else { return }
        if items[index].title == ActionItemDetector.title(forPhrase: old) {
            items[index].title = ActionItemDetector.title(forPhrase: phrase)
        }
        items[index].sourcePhrase = phrase
        scheduleSave()
    }

    func todo(forNote noteID: UUID, phrase: String) -> TodoItem? {
        items.first { $0.sourceNoteID == noteID && $0.sourcePhrase == phrase }
    }

    @discardableResult
    func addItem(title: String, collectionID: UUID,
                 dueDate: Date? = nil, meetingNoteID: UUID? = nil) -> TodoItem? {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        // Today is a smart view, never a home — file into the last real
        // collection instead so the item is never stranded (KB-5 fallback).
        var target = collectionID
        if collection(id: target)?.isSystemToday ?? true {
            target = firstUserCollection?.id ?? collectionID
        }

        // TOP of the list, not the bottom. A new to-do appended below a long
        // list lands off-screen, which reads as nothing having happened at all
        // (Marcello, 2026-08-16). Ordering is the user's to change by dragging
        // — but the thing they just made has to be the thing they can see.
        let next = (items.filter { $0.collectionID == target }.map(\.sortOrder).min() ?? 0) - 1
        var item = TodoItem(
            id: UUID(), title: trimmed, collectionID: target,
            isCompleted: false, completedAt: nil,
            dueDate: dueDate, sortOrder: next, createdAt: Date()
        )
        item.meetingNoteID = meetingNoteID
        withAnimation(Motion.contentHug) { items.append(item) }
        lastUsedCollectionID = target
        // Step 5 of the capture flow: the created to-do's collection becomes
        // the active tab, so it's visibly filed where the user put it.
        activeCollectionID = target
        HapticManager.shared.todoCreated()
        scheduleSave()
        // Onboarding's practice step waits for this: the shortcut opening the
        // notch is only half the lesson, and someone who stops there has not
        // yet made anything. See OnboardingPracticeView.
        NotificationCenter.default.post(name: .todoCreated, object: nil)
        // The notch deliberately stays open — see close policy rule 8, which
        // was withdrawn. The new row is at the top of the list behind the
        // draft; closing over it hid the only confirmation that anything
        // happened.
        return item
    }

    /// TD-4/TD-5: completing files into Completed; un-completing restores it
    /// to its original collection (collectionID was never cleared).
    ///
    /// §8.3 sequence on completion: the checkbox fill/strike-through land as
    /// near-instant feedback while the row HOLDS its slot ("settling"); the
    /// row exit and the panel shrink then fire together on contentHug.
    /// Re-toggling mid-settle cancels cleanly — springs preserve velocity, so
    /// an interrupted exit reverses instead of snapping.
    // MARK: - Image attachments

    func removeAttachment(_ path: String, from id: UUID) {
        guard let index = items.firstIndex(where: { $0.id == id }) else { return }
        items[index].attachments.removeAll { $0 == path }
        scheduleSave()
    }

    func toggleComplete(_ id: UUID) {
        guard let idx = items.firstIndex(where: { $0.id == id }) else { return }
        if items[idx].isCompleted {
            settleTasks[id]?.cancel()
            settleTasks[id] = nil
            let wasCompletedAt = items[idx].completedAt
            withAnimation(Motion.contentHug) {
                settlingItemIDs.remove(id)
                items[idx].isCompleted = false
                items[idx].completedAt = nil
            }
            // The archive follows the checkbox: un-ticking takes the entry
            // written at tick-off back out again.
            if let wasCompletedAt {
                MarkdownVault.shared.removeCompletion(items[idx], completedAt: wasCompletedAt, from: self)
                noteArchiveChanged()
            }
            // Putting one back is not the same event as finishing it.
            HapticManager.shared.todoUncompleted()
            refreshLinkedNote(for: id)
            scheduleSave()
            return
        } else {
            withAnimation(Motion.complete) {
                items[idx].isCompleted = true
                items[idx].completedAt = Date()
                settlingItemIDs.insert(id)
            }
            // Ticking off IS the record: the entry lands in
            // Archive/<today>.md now, not a day later when the row leaves
            // the panel (Thomas, 2026-09-01).
            MarkdownVault.shared.recordCompletion(items[idx], from: self)
            noteArchiveChanged()
            Analytics.track(.todoCompleted(age: Bucket.age(since: items[idx].createdAt)))
            settleTasks[id] = Task { @MainActor [weak self] in
                try? await Task.sleep(nanoseconds: 350_000_000)
                guard !Task.isCancelled, let self else { return }
                withAnimation(Motion.contentHug) {
                    _ = self.settlingItemIDs.remove(id)
                }
                self.settleTasks[id] = nil
            }
        }
        HapticManager.shared.todoCompleted()
        refreshLinkedNote(for: id)
        scheduleSave()
    }

    /// A to-do that came from a note carries its underline's state. Completing
    /// it in a list has to show in the note, which is what makes this a live
    /// record rather than a one-time source — a link that only runs one way is
    /// a link the user stops trusting the moment they see it disagree.
    private func refreshLinkedNote(for id: UUID) {
        guard let item = items.first(where: { $0.id == id }),
              let noteID = item.sourceNoteID,
              NotesStore.shared.openNoteID == noteID else { return }
        NoteEditorController.shared.refreshDetections(noteID: noteID)
    }

    /// KB-9: reassign an existing to-do to another collection.
    func move(_ id: UUID, toCollection collectionID: UUID) {
        guard let idx = items.firstIndex(where: { $0.id == id }),
              let target = collection(id: collectionID), !target.isSystemToday else { return }
        withAnimation(Motion.swap) {
            items[idx].collectionID = collectionID
        }
        scheduleSave()
    }

    func delete(_ id: UUID) {
        let sourceNote = items.first(where: { $0.id == id })?.sourceNoteID
        withAnimation(Motion.contentHug) {
            items.removeAll { $0.id == id }
        }
        HapticManager.shared.itemDeleted()
        if let sourceNote, NotesStore.shared.openNoteID == sourceNote {
            NoteEditorController.shared.refreshDetections(noteID: sourceNote)
        }
        scheduleSave()
    }

    /// TD-5: mouse drag-to-reorder — live re-slotting as the drag passes
    /// over a sibling row. Same sortOrder rewrite as the keyboard path.
    ///
    /// Works in EVERY tab including Today (Marcello, 2026-07-23). Today is a
    /// cross-collection smart view, so a full 0..n reindex there would also
    /// shuffle those items inside their own categories — instead we SWAP the
    /// two items' sortOrder values, which moves them in the Today view while
    /// leaving every other list untouched.
    /// Drop past the last row. `reorder(_:before:)` can only ever land an item
    /// in front of another one, so without this the bottom slot is unreachable.
    /// Sweep: drop every completed item in a category. The pile is history,
    /// not data — it accumulates forever otherwise, and Marcello had 19 sitting
    /// in Work (2026-08-04). Only ever removes items already marked done.
    func clearCompleted(in collectionID: UUID) {
        let before = items.count
        items.removeAll { $0.collectionID == collectionID && $0.isCompleted }
        guard items.count != before else { return }
        scheduleSave()
    }

    func moveToEnd(_ id: UUID) {
        guard let collection = activeCollection,
              let sourceIdx = items.firstIndex(where: { $0.id == id }) else { return }
        let ordered = openItems(in: collection)
        guard ordered.last?.id != id else { return }   // already last

        if collection.isSystemToday {
            // Today is a smart aggregation ordered by sortOrder, so "last"
            // just means one past the current maximum.
            let maxOrder = ordered.map(\.sortOrder).max() ?? 0
            withAnimation(Motion.contentHug) {
                items[sourceIdx].sortOrder = maxOrder + 1
            }
        } else {
            var reordered = ordered.filter { $0.id != id }
            if let moved = ordered.first(where: { $0.id == id }) { reordered.append(moved) }
            withAnimation(Motion.contentHug) {
                for (i, item) in reordered.enumerated() {
                    if let idx = items.firstIndex(where: { $0.id == item.id }) {
                        items[idx].sortOrder = i
                    }
                }
            }
        }
        scheduleSave()
    }

    func reorder(_ id: UUID, before targetID: UUID) {
        guard id != targetID, let collection = activeCollection else { return }
        let ordered = openItems(in: collection)
        guard let from = ordered.firstIndex(where: { $0.id == id }),
              let to = ordered.firstIndex(where: { $0.id == targetID }),
              let sourceIdx = items.firstIndex(where: { $0.id == id }),
              let targetIdx = items.firstIndex(where: { $0.id == targetID }) else { return }

        if collection.isSystemToday {
            withAnimation(Motion.contentHug) {
                let sourceOrder = items[sourceIdx].sortOrder
                items[sourceIdx].sortOrder = items[targetIdx].sortOrder
                items[targetIdx].sortOrder = sourceOrder
            }
        } else {
            var reordered = ordered
            let moved = reordered.remove(at: from)
            reordered.insert(moved, at: to)
            withAnimation(Motion.contentHug) {
                for (i, item) in reordered.enumerated() {
                    if let idx = items.firstIndex(where: { $0.id == item.id }) {
                        items[idx].sortOrder = i
                    }
                }
            }
        }
        scheduleSave()
    }

    /// TD-11: keyboard-accessible reorder (⌥↑/⌥↓). Routes through `reorder`
    /// so the keyboard and drag paths can never diverge — and so it works in
    /// Today too.
    func moveItem(_ id: UUID, by offset: Int) {
        guard let collection = activeCollection else { return }
        let ordered = openItems(in: collection)
        guard let from = ordered.firstIndex(where: { $0.id == id }) else { return }
        let to = from + offset
        guard to >= 0, to < ordered.count else { return }
        reorder(id, before: ordered[to].id)
    }

    // MARK: - Keyboard focus (KB-6)

    func moveFocus(_ offset: Int) {
        guard let collection = activeCollection else { return }
        let rows = openItems(in: collection)
        guard !rows.isEmpty else { focusedItemID = nil; return }
        guard let current = focusedItemID,
              let idx = rows.firstIndex(where: { $0.id == current }) else {
            focusedItemID = rows.first?.id
            return
        }
        let next = max(0, min(rows.count - 1, idx + offset))
        focusedItemID = rows[next].id
    }

    /// Where a row sits in the section currently on screen.
    ///
    /// The list uses it to tell which way the focus is travelling, so it can
    /// scroll the row to the near edge rather than always the same one.
    func visibleFocusIndex(of id: UUID) -> Int? {
        guard let collection = activeCollection else { return nil }
        return openItems(in: collection).firstIndex { $0.id == id }
    }

    // MARK: - Persistence

    private var backupURL: URL { Self.directory.appendingPathComponent("todos.backup.json") }

    private func load() {
        // Reinstall safety: the app is NOT sandboxed, so this file lives in
        //   ~/Library/Application Support/Otto/Todo/todos.json
        // which survives deleting and reinstalling the .app — data is only
        // lost if that folder is manually removed. We additionally keep a
        // .backup copy and fall back to it if the main file is missing or
        // corrupt (e.g. a write interrupted by a crash or force-quit).
        if let payload = decodePayload(at: fileURL) {
            apply(payload)
            return
        }
        if let payload = decodePayload(at: backupURL) {
            print("[TodoStore] primary store unreadable — restored from backup")
            apply(payload)
            // Re-materialize the primary from the recovered data.
            scheduleSave()
        }
    }

    private func decodePayload(at url: URL) -> Payload? {
        guard let data = try? Data(contentsOf: url), !data.isEmpty else { return nil }
        return try? JSONDecoder().decode(Payload.self, from: data)
    }

    private func apply(_ payload: Payload) {
        collections = payload.collections.sorted { $0.sortOrder < $1.sortOrder }
        items = payload.items
        lastUsedCollectionID = payload.lastUsedCollectionID
        assignMissingTints()
    }

    /// Lists from before U5 have no tint: give each one, once, and save it,
    /// so a list keeps its colour however it is renamed or moved later.
    private func assignMissingTints() {
        var taken = Set(collections.compactMap(\.tint))
        var changed = false
        for index in collections.indices where collections[index].tint == nil {
            let tint = SpaceTint.assign(name: collections[index].name,
                                        isToday: collections[index].isSystemToday, taken: taken)
            collections[index].tint = tint.key
            taken.insert(tint.key)
            changed = true
        }
        if changed { scheduleSave() }
    }

    private func scheduleSave() {
        // The Markdown mirror follows every save, on its own debounce.
        MarkdownVault.shared.scheduleExport()
        saveWork?.cancel()
        saveWork = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 500_000_000)
            guard !Task.isCancelled, let self else { return }
            self.writePayload()
        }
    }

    /// Quit-time flush. The debounced save leaves a 500 ms window in which a
    /// quit silently dropped the last edit — the debounce exists to batch
    /// keystrokes, not to make the final one optional.
    func saveNow() {
        saveWork?.cancel()
        saveWork = nil
        writePayload()
        MarkdownVault.shared.exportNow()
    }

    @discardableResult
    private func writePayload() -> Bool {
        let payload = Payload(
            collections: collections,
            items: items,
            lastUsedCollectionID: lastUsedCollectionID
        )
        guard let data = try? JSONEncoder().encode(payload) else { return false }
        // Promote the last-known-good primary to the backup BEFORE
        // overwriting it, then write the new primary atomically so a
        // crash mid-write can never leave a truncated file.
        do {
            if let existing = try? Data(contentsOf: fileURL),
               (try? JSONDecoder().decode(Payload.self, from: existing)) != nil {
                try existing.write(to: backupURL, options: .atomic)
            }
            try data.write(to: fileURL, options: .atomic)
            return true
        } catch { return false }
    }

    // MARK: - Archiving (completed → Markdown history)

    /// When completed items were last swept to the archive, so the collapse
    /// path can call this freely without re-scanning on every close.
    private var lastArchiveSweep: Date?

    /// Completed to-dos older than a day leave the live store for
    /// `Archive/<completion day>.md` in the storage folder (Thomas,
    /// 2026-09-01). They were history pretending to be data: the Completed
    /// pile grew forever (19 sitting in Work by August), todos.json grew
    /// with it, and "what did I finish last Tuesday" had no answer at all.
    /// Now the panel's Completed section holds only the fresh day, and every
    /// older completion is a dated, greppable Markdown line.
    ///
    /// An item is only removed once its archive line is durably written —
    /// `MarkdownVault.archive` reports which ids landed — so a failed write
    /// keeps the item in the store and the sweep retries later.
    func archiveOldCompletedIfNeeded(force: Bool = false) {
        if !force, let last = lastArchiveSweep,
           Calendar.current.isDateInToday(last) { return }
        lastArchiveSweep = Date()

        let cutoff = Date().addingTimeInterval(-86400)
        let old = items.filter {
            $0.isCompleted && ($0.completedAt ?? .distantFuture) < cutoff
        }
        guard !old.isEmpty else { return }
        let archived = MarkdownVault.shared.archive(old, from: self)
        guard !archived.isEmpty else { return }
        items.removeAll { archived.contains($0.id) }
        noteArchiveChanged()
        scheduleSave()
    }
}
