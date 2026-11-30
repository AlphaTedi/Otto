import AppKit
import SwiftUI

// MARK: - TodoBrowsingKeyHandler — mode-aware keyboard routing
//
// A local key monitor rather than SwiftUI .keyboardShortcut: the notch is a
// non-activating panel whose rows aren't in the responder chain, and ⌘⇥ /
// bare arrow keys never reach SwiftUI shortcut handlers reliably. Installed
// while the to-do panel is on screen; routing depends on TodoPanelMode:
//
//   browsing     arrows/space/return operate on rows; → ← expand/collapse
//                details; a printable character seeds Quick Find (QF-2:
//                "type anywhere, no shortcut needed"); ? opens the overlay.
//                ⇥ switches section whether or not the draft row has the
//                caret; when it does, ⏎ files the draft and Esc steps out of
//                it keeping the text.
//   find         all typing is routed manually into the query (the field
//                is deliberately not a focused NSTextField — see
//                QuickFindView); ↑↓ move the selection, ⏎ jumps, Esc backs out.
//   newCategory  Esc backs out; typing flows to the name field.

struct TodoBrowsingKeyHandler: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView {
        context.coordinator.install()
        return NSView()
    }

    func updateNSView(_ nsView: NSView, context: Context) {}

    static func dismantleNSView(_ nsView: NSView, coordinator: Coordinator) {
        coordinator.remove()
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    final class Coordinator {
        private var monitor: Any?

        func install() {
            guard monitor == nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
                // Only the notch's own keys. A local monitor hears every key
                // the APP receives, so with Settings or the Move picker key
                // this router was still answering — the picker's first Esc
                // was consumed here (resigning its field) and the second one
                // fell through to the notch-close monitor, collapsing the
                // notch while the picker stayed up. Keys addressed to another
                // window are that window's business.
                if let window = event.window, !(window is NotchPanel) {
                    return event
                }
                // NSEvent isn't Sendable — snapshot fields before hopping
                // onto the actor.
                let cmd = event.modifierFlags.contains(.command)
                let shift = event.modifierFlags.contains(.shift)
                let option = event.modifierFlags.contains(.option)
                let control = event.modifierFlags.contains(.control)
                let chars = event.charactersIgnoringModifiers ?? ""
                let keyCode = event.keyCode
                let consumed = MainActor.assumeIsolated {
                    Self.handle(cmd: cmd, shift: shift, option: option, control: control,
                                chars: chars, keyCode: keyCode)
                }
                return consumed ? nil : event
            }
        }

        /// Returns true if the event was consumed.
        @MainActor
        private static func handle(cmd: Bool, shift: Bool, option: Bool, control: Bool,
                                   chars: String, keyCode: UInt16) -> Bool {
            let store = TodoStore.shared
            let lower = chars.lowercased()

            // AI proposals are modal while up (AIProposals): ⏎ adds, Esc
            // drops, ↑↓ Space ←→ edit.
            // "Want notes and to-dos?": ⏎ starts the notetaker, Esc says no.
            if MeetingRecorder.shared.offer != nil,
               MeetingRecorder.shared.handleOfferKey(keyCode: keyCode) { return true }
            // A dictation waiting for Copy: ⏎ copies, Esc dismisses.
            if PushToTalkDictation.shared.handleReadyKey(keyCode: keyCode) { return true }
            // The feature carousel: ← → ⏎ Esc, and nothing reaches the
            // list hidden behind it.
            if FeatureTour.shared.isPresented {
                _ = FeatureTour.shared.handleKey(keyCode: keyCode)
                return !cmd
            }
            if VoiceDictation.shared.isActive {
                if cmd, shift, keyCode == 9 { VoiceDictation.shared.finish(); return true }
                if VoiceDictation.shared.handleKey(keyCode: keyCode) { return true }
            }
            // ⇧⌘V — talk to Otto, from anywhere in a list.
            if cmd, shift, !option, !control, keyCode == 9, VoiceDictation.isAvailable,
               store.panelMode == .browsing {
                VoiceDictation.shared.toggle()
                return true
            }
            if AIProposals.shared.isActive {
                if AIProposals.shared.handleKey(keyCode: keyCode, cmd: cmd, option: option) { return true }
            }

            // A meeting alert owns ⌘↩ and S while it is up — the two keys its
            // card advertises. Neither was wired to the card itself: ⌘↩ fell
            // to whatever the list did with it (complete a focused to-do), and
            // S did nothing at all (Marcello, 2026-10-03). Plain S only when
            // no text field is taking the letter.
            let calendar = CalendarStore.shared
            if let alert = calendar.activeAlert {
                if cmd, !shift, !option, !control, keyCode == 36, alert.videoURL != nil {
                    calendar.join()
                    return true
                }
                let fieldTakesLetter = isEditingText() && !(draftHasCaret() && store.draftTitle.isEmpty)
                if keyCode == 1, !cmd, !shift, !option, !control, !fieldTakesLetter {
                    calendar.snooze(alert)
                    return true
                }
            }

            let notes = NotesStore.shared
            if notes.meetingPicker {
                let rows = CalendarStore.shared.upcomingToday
                if keyCode == 53 { notes.cancelMeetingPicker(); return true }
                if keyCode == 125 || keyCode == 126 {
                    notes.meetingSelection = min(max(0, notes.meetingSelection + (keyCode == 125 ? 1 : -1)), max(0, rows.count - 1)); return true
                }
                if keyCode == 36, rows.indices.contains(notes.meetingSelection) { CalendarStore.shared.openNotes(for: rows[notes.meetingSelection]); return true }
                return true
            }
            if store.panelMode == .notes || store.panelMode == .calendar {
                // The Notes · Meetings dropdown is modal while open.
                if notes.kindMenuOpen {
                    switch keyCode {
                    case 53: notes.closeKindMenu(); return true
                    case 125, 126:
                        let down = keyCode == 125
                        notes.kindMenuSelection = notes.kindMenuSelection < 0 ? (down ? 0 : 1) : (down ? 1 : 0)
                        return true
                    case 36, 76:
                        if notes.kindMenuSelection >= 0 {
                            notes.chooseKind(meetings: notes.kindMenuSelection == 1)
                        }
                        return true
                    case 48 where !cmd && !option && !control:
                        // ⇥ closes it and still changes space.
                        notes.closeKindMenu()
                        store.cycleSpace(by: shift ? -1 : 1); return true
                    default: break
                    }
                }
                // ⌘1 Notes, ⌘2 Meetings — on the stream, menu open or not.
                if cmd, !option, !control, !shift, notes.openNoteID == nil, chars == "1" || chars == "2" {
                    // The B3 dock has no Meetings: ⌘2 does nothing there.
                    if DockExperiment.isOn, chars == "2" { return true }
                    notes.chooseKind(meetings: chars == "2"); return true
                }
                if let _ = NoteEditorController.shared.pickerTarget, keyCode == 53 {
                    NoteEditorController.shared.pickerTarget = nil; return true
                }
                if notes.meetingHistory || notes.meetingLinkPicker {
                    if keyCode == 53 { notes.meetingHistory = false; notes.meetingLinkPicker = false; notes.focusBody(); return true }
                    if keyCode == 125 || keyCode == 126 {
                        notes.meetingSelection = min(max(0, notes.meetingSelection + (keyCode == 125 ? 1 : -1)), max(0, notes.meetingHistoryRows.count - 1)); return true
                    }
                    if keyCode == 36, notes.meetingHistoryRows.indices.contains(notes.meetingSelection) {
                        let row = notes.meetingHistoryRows[notes.meetingSelection]
                        if notes.meetingLinkPicker, let group = row.meetingContext?.conversationID { notes.linkMeeting(to: group) }
                        else { notes.openSession(row.id) }
                        return true
                    }
                    return !(NSApp.keyWindow?.firstResponder is NSTextView)
                }
                if notes.openNote?.meetingContext != nil {
                    if control, !cmd, !option, keyCode == 48 {
                        notes.meetingFocus = (notes.meetingFocus + (shift ? 3 : 1)) % 4
                        return true
                    }
                    if keyCode == 53 {
                        if NSApp.keyWindow?.firstResponder is NSTextView || notes.meetingFocus == 1 || notes.meetingFocus == 2 {
                            NotificationCenter.default.post(name: .meetingTaskCommand, object: "cancel")
                            NSApp.keyWindow?.makeFirstResponder(nil); notes.meetingFocus = 3; return true
                        }
                    }
                    if notes.meetingFocus == 1, keyCode == 48, !cmd, !control {
                        NotificationCenter.default.post(name: .meetingTaskCommand, object: "destination"); return true
                    }
                    if notes.meetingFocus == 2, !(NSApp.keyWindow?.firstResponder is NSTextView) {
                        if keyCode == 125 || keyCode == 126 { notes.meetingTaskSelection = max(0, notes.meetingTaskSelection + (keyCode == 125 ? 1 : -1)); return true }
                        if keyCode == 49 || keyCode == 36 {
                            NotificationCenter.default.post(name: .meetingTaskCommand, object: keyCode == 49 ? "complete" : "edit"); return true
                        }
                    }
                    if notes.meetingFocus == 3, !(NSApp.keyWindow?.firstResponder is NSTextView) {
                        if lower == "h" { notes.meetingHistory = true; notes.meetingSelection = 0; return true }
                        if lower == "l" { notes.meetingLinkPicker = true; notes.meetingLinkQuery = ""; notes.meetingSelection = 0; return true }
                        if lower == "a" { NotificationCenter.default.post(name: .meetingTaskCommand, object: "previous"); return true }
                        if lower == "c" { NotificationCenter.default.post(name: .meetingTaskCommand, object: "completed"); return true }
                        if lower == "u" { notes.undoMeetingLink(); return true }
                    }
                    // R records from anywhere in the note but its text: the
                    // button beside the title says so (2026-11-26).
                    if lower == "r", !cmd, !control, !option, MeetingRecorder.isAvailable,
                       !(NSApp.keyWindow?.firstResponder is NSTextView), let open = notes.openNote {
                        MeetingRecorder.record(open); return true
                    }
                    // A task draft/title is its own editor, not the note body.
                    if let responder = NSApp.keyWindow?.firstResponder as? NSTextView,
                       responder !== NoteEditorController.shared.textView { return false }
                } else if store.panelMode == .calendar, notes.openNoteID == nil, cmd, lower == "f" {
                    notes.meetingSearchFocus = true; return true
                } else if store.panelMode == .calendar, notes.openNoteID == nil,
                          NSApp.keyWindow?.firstResponder is NSTextView {
                    if keyCode == 53 { notes.meetingSearchFocus = false; NSApp.keyWindow?.makeFirstResponder(nil); return true }
                    // Tab always walks the space bar. Empty-search left/right
                    // do too; once a query exists they belong to its caret.
                    let navigatesSpace = keyCode == 48
                        || ((keyCode == 123 || keyCode == 124) && notes.meetingQuery.isEmpty)
                    if !navigatesSpace && keyCode != 125 && keyCode != 126 && keyCode != 36 { return false }
                }
            }

            // The avatar menu is modal in the same sense: while it is up the
            // panel underneath it is inert, and it owns ↑↓↩ and Esc.
            if store.showsAvatarMenu {
                let rows = AvatarMenu.rows(store: store)
                if keyCode == 53 { store.closeAvatarMenu(); return true }
                if keyCode == 126 || keyCode == 125, !cmd, !option, !control {
                    store.moveAvatarMenuHighlight(keyCode == 125 ? 1 : -1, count: rows.count)
                    return true
                }
                if keyCode == 36 {
                    let index = store.avatarMenuHighlight
                    guard index >= 0, index < rows.count else {
                        store.closeAvatarMenu()
                        return true
                    }
                    AvatarMenu.perform(rows[index].id)
                    return true
                }
                // ⌘I and ⌘, still work while it is open — they are the same
                // verbs the rows are, and a menu that blocks its own shortcuts
                // is a menu that argues with itself.
                if cmd, !shift, !option, lower == "i" {
                    AvatarMenu.perform(.insights); return true
                }
                if cmd, !shift, !option, chars == "," {
                    AvatarMenu.perform(.preferences); return true
                }
                return true
            }

            // The B3 dock's space menu and new-space card are modal too, and
            // their text fields (rename, the space's name) take the letters.
            if DockExperiment.isOn || NewSpaceCardExperiment.isOn || SectionDotsExperiment.isOn {
                switch DockState.shared.handleKey(keyCode: keyCode, shift: shift, option: option, cmd: cmd) {
                case .consumed: return true
                case .toField: return false
                case .notMine: break
                }
            }

            // ⌘, and ⌘Q, from anywhere in the panel.
            //
            // Otto is an accessory app: no menu bar, so neither of these is
            // routed by AppKit and both did nothing at all. The avatar menu
            // prints them beside their rows, and a shortcut printed next to a
            // row it does not drive is worse than no shortcut.
            if cmd, !shift, !option, !control {
                if chars == "," { SettingsWindowController.show(); return true }
                if lower == "q" { NSApp.terminate(nil); return true }
            }

            switch store.panelMode {
            case .find:
                return handleFind(store, cmd: cmd, option: option, control: control,
                                  chars: chars, keyCode: keyCode)
            case .newCategory:
                if keyCode == 53 { store.setMode(.browsing); return true }
                return false
            case .notes:
                return handleNotes(cmd: cmd, shift: shift, option: option,
                                   control: control, chars: chars, keyCode: keyCode, lower: lower)
            case .calendar:
                return handleNotes(cmd: cmd, shift: shift, option: option,
                                   control: control, chars: chars, keyCode: keyCode, lower: lower)
            case .insights:
                return handleInsights(cmd: cmd, shift: shift, option: option,
                                      control: control, keyCode: keyCode, lower: lower)
            case .voice:
                return VoiceSpace.shared.handleKey(keyCode: keyCode, cmd: cmd)
            case .browsing:
                return handleBrowsing(store, cmd: cmd, shift: shift, option: option,
                                      control: control, chars: chars, keyCode: keyCode, lower: lower)
            }
        }

        // MARK: Insights
        //
        // A read-mostly page, so the keyboard has little to do — and every one
        // of those little things has to work, because there is no draft row
        // here to fall back on. ←/→ walk the weeks, ↑/↓ walk the one list that
        // has rows, Space ticks the row you are on, Esc goes back.

        @MainActor
        private static func handleInsights(cmd: Bool, shift: Bool, option: Bool,
                                           control: Bool, keyCode: UInt16, lower: String) -> Bool {
            let store = TodoStore.shared
            let state = InsightsState.shared

            if keyCode == 53, !cmd, !option, !control {      // Esc — back to the lists
                store.leaveInsights()
                return true
            }
            // ⌘I toggles: the key that brought you here takes you back, which
            // is what every other toggle in this panel does.
            if cmd, !shift, !option, lower == "i" {
                store.leaveInsights()
                return true
            }
            // ⇥ switches space at the ROOT level only (top-navigation spec).
            // Insights is a page one level in: Esc / Back leave it, ⇥ does
            // nothing rather than jumping two levels at once.
            if keyCode == 48, !cmd, !option, !control {
                return true
            }
            // The dock's page has no week stepper (Marcello, 2026-10-18): it
            // is always this week, so ←/→ have nothing to walk.
            if keyCode == 123 || keyCode == 124, DockExperiment.isOn { return true }
            if keyCode == 123 || keyCode == 124, !cmd, !option, !control {
                state.step(keyCode == 124 ? 1 : -1)
                return true
            }
            let behind = CompletionStats.leftBehind(store: store)
            if keyCode == 126 || keyCode == 125, !cmd, !option, !control {
                store.moveInsightsFocus(keyCode == 125 ? 1 : -1, in: behind.map(\.id))
                return true
            }
            // Space and ⏎ both tick it. Space is what completes a to-do in the
            // list; ⏎ is the confirm key everywhere else, and the row's only
            // action is the same either way.
            if keyCode == 49 || keyCode == 36, !cmd, !shift, !option, !control {
                guard let focused = store.insightsFocusedItemID else { return false }
                store.moveInsightsFocus(1, in: behind.map(\.id))
                withAnimation(NotchAnimation.contentHug) { store.toggleComplete(focused) }
                return true
            }
            return false
        }

        // MARK: Notes space
        //
        // The composer holds the caret almost all the time here, so this
        // branch is deliberately narrow: it claims the modified keys and the
        // navigation keys and lets every printable character through to the
        // field. Anything cleverer would be a key router competing with a text
        // field for the alphabet, which is how you lose someone's typing.

        @MainActor
        private static func handleNotes(cmd: Bool, shift: Bool, option: Bool,
                                        control: Bool, chars: String,
                                        keyCode: UInt16, lower: String) -> Bool {
            let notes = NotesStore.shared

            // Esc backs out ONE level, the same rule as everywhere else:
            // search → note → stream → the list you came from.
            if keyCode == 53, !cmd, !option, !control {
                if notes.openNoteID != nil { notes.closeNote(); return true }
                notes.leaveSpace()
                return true
            }

            if cmd, !shift, !option {
                switch lower {
                case "i":
                    // Only from the STREAM. Inside an open note ⌘I is italic
                    // and stays italic — that branch runs before this one.
                    TodoStore.shared.enterInsights()
                    return true
                case "n":
                    // A new empty composer. Nothing is discarded: whatever was
                    // there is either already an entry or was already empty.
                    notes.commitDraft()
                    notes.focusComposer()
                    return true
                case "z":
                    if notes.pendingDelete != nil { notes.undoDelete(); return true }
                    return false
                case "[":
                    if notes.openNoteID != nil { notes.closeNote(); return true }
                    return false
                default:
                    break
                }
                // ⌘⌫ — the row goes now, the file goes in five seconds.
                if keyCode == 51 {
                    let target = notes.openNoteID ?? notes.selectedNoteID
                    if let target { notes.delete(target); return true }
                    return false
                }
            }

            // Code in an open note: ⌘⇧C inline, ⌘⌥⇧C block (keyCode 8 = C,
            // because ⌥ changes the character).
            if cmd, shift, keyCode == 8, notes.openNoteID != nil {
                if option { NoteEditorController.shared.toggleCodeBlock() }
                else { NoteEditorController.shared.toggleInlineCode() }
                return true
            }
            if cmd, shift, !option {
                switch lower {
                case "r":
                    // Only ever on a title the model proposed. A hand-typed one
                    // is final and the store refuses.
                    if let target = notes.openNoteID ?? notes.selectedNoteID {
                        notes.requestTitle(for: target)
                        return true
                    }
                    return false
                case "s":
                    if notes.openNoteID != nil { notes.exportOpenNote(); return true }
                    return false
                default:
                    return false
                }
            }

            // AN OPEN NOTE IS A TEXT EDITOR, AND NOTHING ELSE.
            //
            // This block comes FIRST and it ends in `return false`, so every
            // key it does not itself claim reaches the NSTextView untouched.
            // That order is the fix, not a tidy-up. Underneath it sit the
            // stream's own bindings — ←/→ cycle space, ↑↓ walk the rows, ⏎
            // opens the selected one — and all three used to fire while the
            // caret was inside a note, because their guard was "is the
            // composer empty", and inside a note the composer is always empty.
            // So ⏎ re-opened the note you were already in instead of breaking
            // the line, and ←/→ threw you out into another section in the
            // middle of a word (Marcello, 2026-09-06). A note in front of you
            // is not a state in which section-switching keys mean anything.
            if notes.openNoteID != nil {
                let editor = NoteEditorController.shared

                // THE PICKER OWNS THE KEYS WHILE IT IS UP.
                //
                // For people who never touch the mouse: ⌥↩ with the caret in an
                // underlined phrase offers it, 1-3 file it, Esc cancels. This
                // sits above the formatting block deliberately — while a picker
                // is open the number row means "which list", not "which block
                // format", and the two cannot both have it.
                if let target = editor.pickerTarget {
                    if keyCode == 53 { editor.pickerTarget = nil; return true }
                    let sections = TodoStore.shared.pickerSections()
                    if keyCode == 125 || keyCode == 126 {
                        editor.pickerExpanded = true
                        editor.pickerIndex = min(max(0, editor.pickerIndex + (keyCode == 125 ? 1 : -1)), max(0, sections.count - 1))
                        return true
                    }
                    if keyCode == 36, sections.indices.contains(editor.pickerIndex), let noteID = notes.openNoteID {
                        notes.createTodo(from: target.phrase, in: sections[editor.pickerIndex].id, note: noteID)
                        return true
                    }
                    if !cmd, !option, !control, let digit = Int(chars),
                       digit >= 1, digit <= 3 {
                        let sections = TodoStore.shared.pickerSections()
                        guard digit <= sections.count else { return true }
                        notes.createTodo(from: target.phrase,
                                         in: sections[digit - 1].id,
                                         note: notes.openNoteID ?? UUID())
                        return true
                    }
                    return true
                }
                if option, !cmd, !control, keyCode == 36, NoteActions.enabled {
                    if let hit = editor.actionAtCaret() {
                        if let noteID = notes.openNoteID,
                           let linked = TodoStore.shared.todo(forNote: noteID, phrase: hit.phrase) {
                            TodoStore.shared.toggleComplete(linked.id)
                            return true
                        }
                        editor.pickerTarget = hit
                        return true
                    }
                    return false
                }

                if cmd, option, !shift {
                    switch chars {
                    case "1", "\u{00A1}": editor.setBlock(.h1);   return true
                    case "2", "\u{2122}": editor.setBlock(.h2);   return true
                    case "0", "\u{00BA}": editor.setBlock(.body); return true
                    default: break
                    }
                }
                if cmd, shift, !option {
                    switch keyCode {
                    case 28: editor.toggleBlock(.bullet);        return true   // ⌘⇧8
                    case 26: editor.toggleBlock(.numbered);      return true   // ⌘⇧7
                    case 25: editor.toggleBlock(.checklistOpen); return true   // ⌘⇧9
                    default: break
                    }
                }
                if cmd, !shift, !option {
                    switch lower {
                    case "b": editor.toggleBold();      return true
                    case "i": editor.toggleItalic();    return true
                    case "u": editor.toggleUnderline(); return true
                    // ⌘K — a link on the selection, every editor's key.
                    case "k": editor.beginLink();       return true
                    // ⌘' — Apple Notes' block quote. By character, so it
                    // follows the apostrophe wherever the layout puts it.
                    case "'": editor.toggleQuote();     return true
                    default: break
                    }
                }
                // ⇥ / ⇧⇥ nest and un-nest the list row, the way they do in
                // Notes and in every outliner. Claimed here rather than left
                // to the text view because a bare Tab in an NSTextView inserts
                // a tab character, and a tab character is not a sub-level.
                //
                // Outside a list it is not ours: it falls through and the text
                // view does whatever it normally does with it.
                if keyCode == 48, !cmd, !option, !control {
                    if editor.shiftIndent(by: shift ? -1 : 1) { return true }
                    return false
                }
                return false
            }

            // ⇥ and ←/→ leave the space, whether or not the composer holds
            // the caret.
            //
            // The composer is focused essentially all the time here — that is
            // the point of the surface — so a rule of "only when not editing"
            // would have meant "never", which is exactly what ⇥ did: it went
            // to the field and inserted a tab (Marcello, 2026-09-06). These
            // three keys are navigation between spaces and the field has no
            // use for any of them.
            // ⌥⇥ — Notes ⇄ Meetings, the switch inside the Notes space.
            if keyCode == 48, option, !cmd, !control {
                // No Meetings in the B3 dock: ⌥⇥ has nowhere to go.
                if !DockExperiment.isOn {
                    notes.chooseKind(meetings: TodoStore.shared.panelMode != .calendar)
                }
                return true
            }
            if keyCode == 48, !cmd, !option, !control {          // ⇥
                TodoStore.shared.cycleSpace(by: shift ? -1 : 1)
                return true
            }
            let isCalendarStream = TodoStore.shared.panelMode == .calendar
            let navigationInputEmpty = isCalendarStream ? notes.meetingQuery.isEmpty : notes.draft.isEmpty
            if keyCode == 123 || keyCode == 124, !cmd, !option, !control,
               navigationInputEmpty {
                TodoStore.shared.cycleSpace(by: keyCode == 124 ? 1 : -1)
                return true
            }

            // ↑↓ walk the stream and ⏎ opens the selection — but only while
            // the composer is EMPTY.
            //
            // "Only when not editing" fails here for the same reason: the
            // caret lives in the composer, so the guard was permanently true
            // and the arrows did nothing at all. Emptiness is the honest test
            // instead — with a draft in the field those keys belong to the
            // text being written, and with nothing in it they belong to the
            // stream, which is the state you are in the moment after ⌘S.
            let composerEmpty = isCalendarStream
                ? notes.meetingQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                : notes.draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty

            // ⏎ closes the entry — the confirm key, the same one that files a
            // to-do and commits a step. Notes was the only surface in the app
            // asking for a modifier to do what Return does everywhere else.
            // ⇧⏎ falls through to the field and puts in a line break.
            if keyCode == 36, !cmd, !shift, !option, !control,
               !isCalendarStream, notes.openNoteID == nil, !composerEmpty {
                // The B3 dock writes a title first and opens the note.
                if DockExperiment.isOn {
                    notes.commitTitleDraft()
                } else {
                    notes.commitDraft()
                    notes.focusComposer()
                }
                return true
            }

            guard composerEmpty || !isEditingText() else { return false }
            switch keyCode {
            case 126: notes.moveSelection(-1); return true
            case 125: notes.moveSelection(1);  return true
            case 36:
                if let selected = notes.selectedNoteID { notes.open(selected); return true }
                return false
            default:
                return false
            }
        }

        // MARK: The inline draft row
        //
        // Scoped by FIRST RESPONDER, not by a store flag. A draft can be open
        // while the caret sits somewhere else entirely — a note field, a step
        // field, the row you clicked into below — and ⏎/⇥/Esc mean different
        // things in each. Asking who actually has the caret is the only way
        // those three keys can't be stolen out from under another field.

        /// The window this panel lives in, asked directly.
        ///
        /// Everything here used to go through `NSApp.keyWindow`, which is only
        /// our panel while it actually holds focus. On a hover-open it did
        /// not, so `isEditingText()` came back false and the first printable
        /// character seeded Quick Find instead of reaching the field the user
        /// was looking at (Marcello, 2026-08-22). Asking the panel itself is
        /// true regardless of who holds focus.
        @MainActor
        private static var notchWindow: NSWindow? {
            NSApp.keyWindow ?? NSApp.windows.first { $0 is NotchPanel }
        }

        @MainActor
        private static var notchResponder: NSResponder? {
            notchWindow?.firstResponder
        }

        @MainActor
        private static func draftHasCaret() -> Bool {
            guard let responder = notchResponder as? NSView else { return false }
            return responder.identifier == HighlightingTitleField.fieldIdentifier
        }

        @MainActor
        private static func handleDraft(_ store: TodoStore, keyCode: UInt16) -> Bool {
            guard draftHasCaret() else { return false }
            switch keyCode {
            case 36:                            // ⏎ — file it, caret stays put
                store.commitDraft()
                return true
            case 125:                           // ↓ — walk from the field into the list
                // The draft is row zero of the list, not a separate mode:
                // ↓ hands the caret back and lands focus on the first to-do,
                // so Space/⏎/→ mean what they always mean there, and ↑ from
                // that first row returns to the field (see handleBrowsing).
                // One key, one direction, the whole panel drivable from the
                // place every open lands you (Thomas, 2026-09-01).
                guard let collection = store.activeCollection,
                      !store.openItems(in: collection).isEmpty else { return true }
                notchWindow?.makeFirstResponder(nil)
                store.blurDraft()
                store.moveFocus(1)              // nil → first row
                return true
            case 126:                           // ↑ — nothing above the field
                return true
            case 53:                            // Esc — step out, keep the text
                // U5 §4.2, floating panels: Esc CLEARS what is typed and
                // keeps the caret; the next Esc, on an empty field, closes.
                // The notch container keeps its own field's behaviour.
                // The B3 dock's first row behaves the same (spec §5.1).
                if AppState.shared.notchLayout == .panels || DockExperiment.isOn,
                   !store.draftTitle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    store.draftTitle = ""
                    return true
                }
                notchWindow?.makeFirstResponder(nil)
                store.blurDraft()
                // Nothing typed → nothing to keep, so one Esc closes the
                // notch outright. The two-step exit (leave the field, then
                // close) exists to protect a half-written to-do; with an
                // empty field it was only a second keypress for nothing
                // (Thomas, 2026-09-01). Every explicit open now lands the
                // caret here, so this IS the common close.
                if store.draftTitle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    NotchController.shared.forceCollapse()
                }
                return true
            default:
                // ⇥ is NOT handled here: it means the same thing in the field
                // and out of it, so it is handled once, below.
                return false                    // typing flows to the field
            }
        }

        /// True when the caret is in any text control — the draft row, a
        /// note, a step. Typing must reach it untouched.
        @MainActor
        private static func isEditingText() -> Bool {
            switch notchResponder {
            case let text as NSTextView:
                guard text.isEditable else { return false }
                // A field editor stands in for the NSTextField it edits.
                if text.isFieldEditor, let field = text.delegate as? NSView { return isOnScreen(field) }
                return isOnScreen(text)
            case let field as NSTextField:
                return field.isEditable && isOnScreen(field)
            default:
                return false
            }
        }

        /// A text control that still holds first responder after its space
        /// went away — the Notes body mid-transition, a SwiftUI field torn
        /// down while focused — is not one the user is typing in. Counting it
        /// held ←/→ (and ⇥) on the caret of a field nobody could see, and how
        /// long it lingered was a matter of timing, so it hit some Macs more
        /// than others (Marcello, 2026-09-29).
        @MainActor
        private static func isOnScreen(_ view: NSView) -> Bool {
            view.window != nil && !view.isHiddenOrHasHiddenAncestor && !view.visibleRect.isEmpty
        }

        // MARK: Find mode (manual query editing)

        @MainActor
        private static func handleFind(_ store: TodoStore, cmd: Bool, option: Bool,
                                       control: Bool, chars: String, keyCode: UInt16) -> Bool {
            switch keyCode {
            case 53:                            // Esc
                store.setMode(.browsing)
                return true
            case 36:                            // Return — jump to match
                store.jumpToFindSelection()
                return true
            case 126:                           // ↑
                store.findSelection = max(0, store.findSelection - 1)
                return true
            case 125:                           // ↓
                store.findSelection = min(max(0, store.findMatches.count - 1),
                                          store.findSelection + 1)
                return true
            case 51:                            // ⌫
                if store.findQuery.isEmpty {
                    store.setMode(.browsing)
                } else {
                    store.findQuery.removeLast()
                    store.findSelection = 0
                }
                return true
            default:
                // Printable only: exclude control characters AND the
                // 0xF700-0xF8FF private-use range macOS uses for function/
                // arrow keys — those would otherwise append garbage glyphs.
                guard !cmd && !option && !control,
                      let scalar = chars.unicodeScalars.first,
                      chars.count == 1,
                      !CharacterSet.controlCharacters.contains(scalar),
                      !(0xF700...0xF8FF).contains(scalar.value) else { return false }
                store.findQuery.append(chars)
                store.findSelection = 0
                return true
            }
        }

        // MARK: Browsing mode

        @MainActor
        private static func handleBrowsing(_ store: TodoStore, cmd: Bool, shift: Bool,
                                           option: Bool, control: Bool, chars: String,
                                           keyCode: UInt16, lower: String) -> Bool {
            // ⇥ switches sections, full stop — while typing a draft (where it
            // re-aims the destination) and while just reading a list (where it
            // is plain tab switching). Those are the same act now that the
            // draft row is always on screen, so they are one key with one
            // meaning (Marcello, 2026-08-16). ⇧⇥ goes back.
            //
            // It has to be caught here: left alone, AppKit spends Tab on
            // focus-ring traversal and it never reaches us at all. The one
            // exception is a note or step field, where the caret is inside a
            // to-do rather than in the panel, and stealing ⇥ would be reaching
            // over the user's shoulder.
            // ⇥ on a date being typed finishes the word ("fri" → "friday",
            // DateCompletion) instead of switching space — only then.
            if keyCode == 48, !cmd, !option, !control, !shift, draftHasCaret(),
               let field = notchResponder as? HighlightingTitleField.FocusReportingTextView,
               field.acceptDateCompletion() {
                return true
            }
            if keyCode == 48, !cmd, !option, !control,
               draftHasCaret() || !isEditingText() {
                // The whole bar, Notes included: ⇥ walks past the last list
                // into Notes and round again, because they are one row on
                // screen and one row is what the key should feel like.
                store.cycleSpace(by: shift ? -1 : 1)
                return true
            }

            // ←/→ walk the space bar, INCLUDING while the caret sits in the
            // creation field — which is where it is the moment the notch
            // opens, and therefore the only state that matters for this key
            // (Marcello, 2026-09-06: "doesn't matter se l'input field è
            // selezionato oppure no").
            //
            // The one thing that stops them is text already typed. With
            // characters in the field ←/→ have to be the caret, or a to-do
            // cannot be corrected while it is being written — you would be
            // able to reach every section and not the letter you mistyped.
            // Empty field, no text to move through: the arrows belong to the
            // bar. That is the same test the Notes composer uses for ↑↓, and
            // it covers his case exactly, since the field is empty every time
            // the panel opens.
            //
            // "Empty" means nothing visible: a stray space left in the draft
            // (Esc keeps the text, so it survives every reopen) used to hold
            // the arrows on the caret on that Mac for good, with nothing on
            // screen to explain it (Marcello, 2026-09-29).
            if keyCode == 123 || keyCode == 124, !cmd, !option, !control, !shift,
               store.draftTitle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
               draftHasCaret() || !isEditingText() {
                store.cycleSpace(by: keyCode == 124 ? 1 : -1)
                return true
            }

            // The draft row owns ⏎ / Esc whenever it holds the caret.
            // ⌘⏎ joins the next meeting even with the caret in the draft —
            // which is where it is every time the notch opens. The draft took
            // it as a plain ⏎, so ⌘⏎ to join never worked from an opened
            // panel (Marcello, 2026-09-30). With nothing to join it still
            // files the draft.
            if cmd, !shift, keyCode == 36, draftHasCaret(), CalendarStore.shared.joinNextMeeting() {
                return true
            }
            // S snoozes the meeting card: the key printed on its Snooze, which
            // was never wired to anything (Marcello, 2026-11-26). A live alert
            // takes it from an empty draft too, since the caret sits there
            // every time the notch opens; otherwise S is a letter wherever
            // there is text to type it into.
            if lower == "s", !cmd, !option, !control, !shift {
                let calendar = CalendarStore.shared
                let emptyDraft = draftHasCaret()
                    && store.draftTitle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                if let alert = calendar.activeAlert, emptyDraft || !isEditingText() {
                    calendar.snooze(alert)
                    return true
                }
                if !isEditingText(), let meeting = calendar.cardMeeting,
                   store.panelPath.count == 1 || AppState.shared.notchLayout == .container {
                    calendar.snooze(meeting)
                    return true
                }
            }
            // ⌥⏎ — let the user's AI split the draft into sorted to-dos.
            if option, !cmd, !control, keyCode == 36, draftHasCaret(),
               AIProposals.shared.start(text: store.draftTitle) {
                return true
            }
            if handleDraft(store, keyCode: keyCode) { return true }

            // While a text control has focus (note field, add-step), don't
            // steal keys; Esc hands focus back to the list.
            if isEditingText() {
                // ↑/↓ walk the checklist while a step field has the caret.
                //
                // This has to sit INSIDE the editing branch and before it
                // returns: a step field is an NSTextField, so `isEditingText`
                // is true and every arrow used to fall straight through to the
                // field editor — where moveUp:/moveDown: on a single line just
                // park the caret at either end. Nothing moved, which is why
                // there was no way to walk a checklist from the keyboard
                // (Marcello, 2026-09-05).
                //
                // Past the last step is the draft slot; above the first, the
                // caret leaves the block and the row's title takes it back.
                if let focus = store.focusedDetail, keyCode == 126 || keyCode == 125,
                   !cmd, !option, !control {
                    let down = keyCode == 125
                    if !store.moveDetailFocus(down ? 1 : -1, in: focus.item) {
                        // Off the end of this to-do's form: carry on into the
                        // neighbouring one rather than stopping. Writing a list
                        // is one continuous act, and having to open each to-do
                        // by hand to keep typing breaks it.
                        if !store.moveDetailToAdjacentItem(down ? 1 : -1, from: focus.item) {
                            // Genuinely the end of the section: hand the caret
                            // back to the list, which the same two keys walk.
                            store.clearDetailFocus()
                            notchWindow?.makeFirstResponder(nil)
                            store.focusedItemID = focus.item
                        }
                    }
                    return true
                }
                // ⌘⏎ ticks off whatever the caret is in.
                if cmd, keyCode == 36, let focus = store.focusedDetail {
                    switch focus.target {
                    case .step(let stepID):
                        store.toggleChecklistItem(stepID, in: focus.item)
                    default:
                        store.toggleComplete(focus.item)
                    }
                    return true
                }
                if cmd, lower == "n" {
                    NotchController.shared.openCreate()
                    return true
                }
                if keyCode == 53 {
                    store.clearDetailFocus()
                    // Escape means DISCARD in a row's title or step editor —
                    // their .onExitCommand says so — but this monitor consumes
                    // the key before AppKit can deliver it (letting it through
                    // would hand it to the notch-close monitor instead, which
                    // closes the whole panel mid-edit). So the discard is
                    // announced explicitly, synchronously, BEFORE the blur:
                    // the editors listen and drop their draft, and the
                    // commit-on-blur that follows finds nothing to commit.
                    NotificationCenter.default.post(name: .todoEditorEscape, object: nil)
                    notchWindow?.makeFirstResponder(nil)
                    return true
                }
                return false
            }

            // KB-3: ⌘N drops a draft row on top of the section being browsed.
            if cmd, !shift, lower == "n" {
                NotchController.shared.openCreate()
                return true
            }

            // ⇧⌘N makes a SECTION. It had no key at all: the only way to create
            // one was clicking a "+" with no label, which made the one
            // structural act in the bar both the least findable and the only
            // mouse-only one (Marcello, 2026-09-20). One level up from ⌘N, and
            // deliberately adjacent to it — same verb, different scale.
            if cmd, shift, lower == "n" {
                store.beginNewSection()
                return true
            }

            // ⌘↩ joins the next meeting that has a link. Plain Return is
            // already "complete the focused to-do", so the meeting action
            // takes the modifier — the card advertises ⌘↩ on its Join button.
            // Falls through when there is nothing to join.
            // ⌘⏎ completes the focused to-do.
            //
            // ⏎ used to complete; it now opens the row and hands over the
            // caret, which is the right default — but it left completing with
            // only Space, and Space is unreachable the moment any field has
            // focus. ⌘⏎ is the modifier form of "finish this one" and works
            // from the list and from inside the form alike (Marcello,
            // 2026-09-05).
            //
            // Before the meeting-join, deliberately: a selected to-do is what
            // the panel is about, and joining still answers ⌘⏎ whenever
            // nothing is selected.
            if cmd, !shift, keyCode == 36, let focused = store.focusedItemID {
                store.toggleComplete(focused)
                return true
            }
            // No ⌘⇧I image picker any more (2026-10-12): it did not work.
            // Images come in by paste and by drop.
            if cmd, !shift, keyCode == 36, CalendarStore.shared.joinNextMeeting() {
                return true
            }

            // KB-5: ⇧⌘M moves the focused to-do.
            if cmd, shift, lower == "m" {
                TodoMovePicker.shared.showForFocusedItem()
                return true
            }

            // ⌘I opens Insights. Free everywhere except inside an open note,
            // where it has always been italic and stays italic — the handoff
            // asks for "anywhere in the panel", and anywhere minus the one
            // place the key already means something is the honest reading.
            if cmd, !shift, !option, lower == "i" {
                store.enterInsights()
                return true
            }

            // ⇧⌘A opens and closes every day inside Completed at once.
            //
            // The section is a review surface reached by ⇧⌘C; without this the
            // days behind it could only be opened with the mouse, one at a
            // time. Deliberately not an arrow key: ↑↓ belong to the list, and a
            // second consumer of them is how the list's own navigation breaks.
            if cmd, shift, lower == "a" {
                withAnimation(NotchAnimation.contentHug) {
                    let scoped = store.activeCollection?.isSystemToday == true
                        ? nil : store.activeCollection?.name
                    let days = CompletionStats.days(section: scoped, store: store,
                                                    archive: CompletedArchive.shared)
                    store.expandedCompletedDays = store.expandedCompletedDays.isEmpty
                        ? Set(days.map(\.day)) : []
                }
                return true
            }

            // ⇧⌘C opens and closes Completed — now that the section holds a
            // history rather than a day's leftovers, it is somewhere you go to
            // look something up, and looking something up had no key at all:
            // the header chevron was the only way in.
            if cmd, shift, lower == "c" {
                withAnimation(NotchAnimation.contentHug) { store.completedExpanded.toggle() }
                if store.completedExpanded { CompletedArchive.shared.reload() }
                return true
            }

            // KB-4: ⌘1…⌘9 direct-jump.
            if cmd, let digit = Int(lower), (1...9).contains(digit) {
                store.selectCollection(atIndex: digit - 1)
                return true
            }

            // TD-5 (keyboard): ⌥↑/⌥↓ reorder.
            if option, keyCode == 126 || keyCode == 125,
               let focused = store.focusedItemID {
                store.moveItem(focused, by: keyCode == 126 ? -1 : 1)
                return true
            }

            switch keyCode {
            case 126:                           // ↑
                // From the first row, ↑ goes back UP into the draft field —
                // the field is row zero (see handleDraft's ↓).
                if let focused = store.focusedItemID,
                   store.visibleFocusIndex(of: focused) == 0 {
                    store.focusDraft(fromGlobalShortcut: false)
                    return true
                }
                store.moveFocus(-1); return true
            case 125:                           // ↓
                store.moveFocus(1); return true
            case 124:                           // → expand details (NC-1)
                // With a row focused these still open and close its details:
                // that is the nearer meaning when the keyboard is ON something.
                // With nothing focused there is nothing to expand, and the
                // arrow walks the space bar (handled above for the common
                // case, here for a list with no caret anywhere).
                guard let focused = store.focusedItemID else {
                    store.cycleSpace(by: 1)
                    return true
                }
                withAnimation(NotchAnimation.contentHug) {
                    store.expandedItemID = focused
                }
                return true
            case 123:                           // ← collapse details
                // Nothing open to collapse: ← walks the bar, focused row or
                // not. It used to do nothing at all on a focused row — a dead
                // key exactly where you are after ↓ into a list.
                guard store.expandedItemID != nil else {
                    store.cycleSpace(by: -1)
                    return true
                }
                withAnimation(NotchAnimation.contentHug) {
                    store.expandedItemID = nil
                }
                return true
            case 49:                            // Space — complete
                guard let focused = store.focusedItemID else { return false }
                store.toggleComplete(focused)
                return true
            case 36:                            // ⏎ — open the row and edit it
                // The keyboard mirror of clicking a row (activateRow): the
                // details open and the caret lands in the title. Finder's ⏎
                // renames for the same reason — Return on a selected thing
                // means "work on this one", and completing stays on Space,
                // one key with one meaning each. Before this, editing a
                // to-do was the only daily act that REQUIRED the mouse
                // (a user of Marcello's, then Thomas, 2026-09-01).
                guard let focused = store.focusedItemID else { return false }
                store.requestTitleEdit(focused)
                return true
            default:
                // QF-2 is GONE: a printable character used to drop you into
                // Quick Find, seeded with that character. It is the reason
                // search kept opening out of nowhere — a stray key over the
                // panel and you were in a search surface you never asked for,
                // which is a mode entered by accident (Marcello, 2026-09-06:
                // "ogni tanto mi ritrovo a fare search dal nulla").
                //
                // Nothing routes into `.find` any more. QuickFindView and the
                // mode are still compiled and still correct; restoring search
                // is putting a door back, not rebuilding a room. When it comes
                // back it should be a deliberate keystroke, not the alphabet.
                return false
            }
        }

        func remove() {
            if let monitor { NSEvent.removeMonitor(monitor) }
            monitor = nil
        }

        deinit { remove() }
    }
}
