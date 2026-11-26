import SwiftUI

// MARK: - Proposed to-dos (AI powers, phase 2)
//
// ⌥⏎ in the first row hands what was typed — or, soon, said — to the user's
// engine, which splits it into to-dos with a section and a day. They appear
// as PROPOSALS under the row; nothing is created until ⏎. Space leaves one
// out, ←/→ moves it to another section, Esc throws them away and gives the
// text back to the row.

@MainActor
final class AIProposals: ObservableObject {
    static let shared = AIProposals()

    enum Phase: Equatable { case idle, working, ready, failed(String) }

    @Published private(set) var phase: Phase = .idle
    @Published private(set) var items: [ProposedTodo] = []
    @Published private(set) var excluded: Set<UUID> = []
    @Published var focus = 0
    /// The keyboard is in the suggestions (↓ from the row), not in the row.
    @Published var inList = false
    private(set) var engine: AIEngine?
    /// Set when the proposals are a meeting's action items: they are created
    /// as that note's tasks, linked to the phrase they came from.
    @Published private(set) var meetingNoteID: UUID?
    private var work: Task<Void, Never>?

    var isActive: Bool { phase != .idle }
    var includedCount: Int { items.filter { !excluded.contains($0.id) }.count }

    /// False when there is nothing to sort or nothing to sort with: the
    /// caller files the text as one to-do instead. Apple's on-device model
    /// first when the Mac has it (a second or two), the user's engine
    /// otherwise or when it fails.
    @discardableResult
    func start(text: String) -> Bool {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let engine = AIConnection.shared.activeEngine
        let onDevice = AIExperiment.isOn && OnDeviceTodos.isAvailable
        guard !text.isEmpty, onDevice || engine != nil else { return false }
        let store = TodoStore.shared
        let sections = store.visibleCollections.filter { !$0.isSystemToday }
            .map { AITasks.Section(id: $0.id, name: $0.name) }
        self.engine = engine
        meetingNoteID = nil
        items = []
        excluded = []
        focus = 0
        inList = false
        withAnimation(Motion.contentHug) { phase = .working }
        work?.cancel()
        work = Task { [weak self] in
            var todos: [ProposedTodo]?
            var failure: Error?
            if onDevice {
                do { todos = try await OnDeviceTodos.extract(from: text, sections: sections) } catch { failure = error }
            }
            if todos == nil, let engine {
                do { todos = try await AITasks.extractTodos(from: text, sections: sections, engine: engine) } catch { failure = error }
            }
            guard let self, !Task.isCancelled else { return }
            withAnimation(Motion.contentHug) {
                if let todos {
                    self.items = todos
                    self.phase = todos.isEmpty ? .failed(L10n.t("ai.nothingFound")) : .ready
                } else {
                    if (failure as? AIRunner.Failure) == .notSignedIn, let engine { AIConnection.shared.markSignedOut(engine) }
                    self.phase = .failed(Self.message(for: failure ?? AIRunner.Failure.badOutput, engine: engine ?? .claude))
                }
            }
        }
        return true
    }

    /// A meeting's action items, ready to confirm.
    func propose(_ todos: [ProposedTodo], meetingNote id: UUID) {
        guard !todos.isEmpty else { return }
        work?.cancel()
        meetingNoteID = id
        excluded = []
        focus = 0
        withAnimation(Motion.contentHug) {
            items = todos
            phase = .ready
        }
    }

    /// A meeting's action items become its to-dos straight away, shown in the
    /// summary — no proposals to confirm (Marcello, 2026-11-26). Each one can
    /// be ticked off or deleted like any to-do.
    func adopt(_ todos: [ProposedTodo], meetingNote id: UUID) {
        let store = TodoStore.shared
        let fallback = store.pickerSections().first?.id ?? store.firstUserCollection?.id
        // Filing them in the background must not move the person's own space.
        let active = store.activeCollectionID
        defer { store.activeCollectionID = active }
        for item in todos.reversed() {
            guard let target = item.collectionID ?? fallback else { continue }
            // The day is the to-do's own date, not words in its title.
            guard let created = store.addMeetingItem(title: item.title, collectionID: target, dueDate: item.dueDate,
                                                     noteID: id, phrase: item.quote) else { continue }
            for step in item.steps { store.addChecklistItem(step, to: created.id) }
        }
    }

    /// Where a proposal with no section of its own goes.
    var fallbackCollectionID: UUID? {
        let store = TodoStore.shared
        if meetingNoteID != nil { return store.pickerSections().first?.id ?? store.firstUserCollection?.id }
        return store.draftDestination?.id ?? store.activeCollectionID
    }

    /// Esc: the proposals go, the text stays in the row to edit or file.
    func cancel() {
        work?.cancel()
        withAnimation(Motion.contentHug) {
            phase = .idle
            items = []
        }
        if meetingNoteID == nil { TodoStore.shared.draftWantsFocus = true }
        meetingNoteID = nil
        inList = false
    }

    /// ⏎: every proposal not left out becomes a to-do.
    func confirm() {
        guard phase == .ready else { return }
        let store = TodoStore.shared
        let fallback = fallbackCollectionID
        // Reversed: each new to-do lands at the TOP of its list, so the first
        // proposal is added last and stays first.
        for item in items.reversed() where !excluded.contains(item.id) {
            guard let target = item.collectionID ?? fallback else { continue }
            let title = item.dueDate.map { item.title + " " + NLDateParser.token(for: $0) } ?? item.title
            let created: TodoItem?
            if let note = meetingNoteID {
                created = store.addMeetingItem(title: title, collectionID: target, dueDate: item.dueDate,
                                               noteID: note, phrase: item.quote)
            } else {
                created = store.addItem(title: title, collectionID: target, dueDate: item.dueDate)
            }
            guard let created else { continue }
            for step in item.steps { store.addChecklistItem(step, to: created.id) }
        }
        if meetingNoteID == nil { store.draftTitle = "" }
        meetingNoteID = nil
        inList = false
        withAnimation(Motion.contentHug) {
            phase = .idle
            items = []
        }
        if store.panelMode == .browsing { store.draftWantsFocus = true }
    }

    func toggleFocused() {
        guard items.indices.contains(focus) else { return }
        let id = items[focus].id
        if excluded.contains(id) { excluded.remove(id) } else { excluded.insert(id) }
    }

    func moveFocus(_ delta: Int) {
        guard !items.isEmpty else { return }
        focus = min(max(0, focus + delta), items.count - 1)
    }

    /// ←/→ walk the focused proposal through the sections.
    func cycleSection(by delta: Int) {
        guard items.indices.contains(focus) else { return }
        let sections = TodoStore.shared.visibleCollections.filter { !$0.isSystemToday }
        guard !sections.isEmpty else { return }
        let current = sections.firstIndex { $0.id == items[focus].collectionID } ?? -1
        let next = ((current + delta) % sections.count + sections.count) % sections.count
        items[focus].collectionID = sections[next].id
    }

    /// Asked first by the key router while proposals are up.
    ///
    /// Under the first row (Marcello, 2026-11-09) the row stays the person's:
    /// typing edits it and ⏎ files it as one to-do. ⌘⏎ adds the suggestions
    /// instead; ↓ steps into them (Space leaves one out, ←/→ moves it to
    /// another section, ↑ from the first goes back to the row). A meeting's
    /// proposals have no row: the keys are always theirs.
    func handleKey(keyCode: UInt16, cmd: Bool, option: Bool) -> Bool {
        let isReturn = keyCode == 36 || keyCode == 76
        if meetingNoteID != nil || inList {
            switch keyCode {
            case 53:
                if meetingNoteID != nil { cancel() } else { leaveList() }
            case 36, 76: if phase == .ready { confirm() } else if case .failed = phase { cancel() }
            case 125: moveFocus(1)
            case 126:
                if meetingNoteID == nil, focus == 0 { leaveList() } else { moveFocus(-1) }
            case 49: toggleFocused()
            case 123: cycleSection(by: -1)
            case 124: cycleSection(by: 1)
            default: return true
            }
            return true
        }
        switch phase {
        case .ready:
            if isReturn, cmd { confirm(); return true }
            if keyCode == 125 {                                  // ↓ into the suggestions
                inList = true
                focus = 0
                NSApp.keyWindow?.makeFirstResponder(nil)
                TodoStore.shared.blurDraft()
                return true
            }
            if keyCode == 53 { cancel(); return true }
            return false
        case .working, .failed:
            if keyCode == 53 { cancel(); return true }
            return false
        case .idle:
            return false
        }
    }

    private func leaveList() {
        inList = false
        TodoStore.shared.draftWantsFocus = true
    }

    private static func message(for error: Error, engine: AIEngine) -> String {
        switch error as? AIRunner.Failure {
        case .notSignedIn: return String(format: L10n.t("ai.signInAgain"), engine.name)
        case .notInstalled: return String(format: L10n.t("ai.notInstalled"), engine.name)
        case .timedOut: return String(format: L10n.t("ai.timedOut"), engine.name)
        case .usageLimit: return L10n.t("chatgpt.err.limit")
        case .planDisabled: return L10n.t("chatgpt.err.plan")
        default: return String(format: L10n.t("ai.failed"), engine.name)
        }
    }

    #if DEBUG || OTTO_LAB
    /// The dial kit's staged states (Otto/DialKit).
    func stage(_ phase: Phase, items: [ProposedTodo] = [], excluded: Int? = nil,
               meetingNote: UUID? = nil, engine: AIEngine? = .claude) {
        work?.cancel()
        self.engine = engine
        meetingNoteID = meetingNote
        focus = 0
        self.excluded = excluded.flatMap { items.indices.contains($0) ? [items[$0].id] : nil } ?? []
        withAnimation(Motion.contentHug) {
            self.items = items
            self.phase = phase
        }
    }
    #endif
}

/// The suggestions. Under the first row they share its box (`boxed`): the
/// rows on the row's own column, then "⏎ keep as one" and "Add N to-dos ⌘⏎"
/// — the two ways out (Marcello, 2026-11-09). In a meeting note they stand
/// on the opened card's slab with a header.
struct AIProposalsCard: View {
    /// The meeting note this card stands in, or nil under the first row.
    var meetingNote: UUID? = nil
    /// Inside the first row's box: no slab and no header of its own.
    var boxed = false
    /// The rows' leading inset, so checkboxes line up with the row's box.
    var rowInset: CGFloat = DSSpace.s
    @ObservedObject private var proposals = AIProposals.shared
    @ObservedObject private var store = TodoStore.shared
    @Environment(\.dsPalette) private var palette
    @Environment(\.ottoSurface) private var surface

    var body: some View {
        if proposals.isActive, proposals.meetingNoteID == meetingNote {
            if boxed {
                boxedBody
            } else {
                VStack(alignment: .leading, spacing: DSSpace.xxs) {
                    header
                    if proposals.phase == .ready { rows }
                }
                .padding(DSSpace.m)
                .dsRowBackground(hover: false, focused: false, expanded: true)
                .transition(DSTransition.rise())
            }
        }
    }

    /// Every line in the box is as tall as the first row, so they read as
    /// one list (Marcello, 2026-11-15: 38 against 32 looked staggered).
    private var lineHeight: CGFloat { NotchContainerMetrics.rowMinHeight }

    /// A ✕ on the line's right sits on the mic's axis above it: the mic is
    /// centred on the checkbox column's mirror, `rowInset + box/2` in.
    private var closeTrailing: CGFloat { rowInset + NotchContainerMetrics.box / 2 - DSSize.controlXS / 2 }

    @ViewBuilder
    private var boxedBody: some View {
        VStack(alignment: .leading, spacing: 0) {
            switch proposals.phase {
            case .working:
                // The wheel in the checkbox column, the words in the titles'.
                HStack(spacing: NotchContainerMetrics.rowGap) {
                    ProgressView().controlSize(.small)
                        .frame(width: NotchContainerMetrics.box, height: NotchContainerMetrics.box)
                    Text(L10n.t("ai.findingTodos"))
                }
                .font(DSType.meta)
                .foregroundStyle(palette.textTertiary)
                .padding(.leading, rowInset)
                .frame(minHeight: lineHeight)
            case .failed(let message):
                HStack(spacing: DSSpace.m) {
                    Text(message)
                    Spacer(minLength: DSSpace.m)
                    AIBannerCloseButton { proposals.cancel() }
                }
                .font(DSType.meta)
                .foregroundStyle(palette.textSecondary)
                .padding(.leading, rowInset)
                // As far from the right edge as from the bottom one.
                .padding(.trailing, closeTrailing)
                .frame(minHeight: lineHeight)
            case .ready:
                rows
                footer
            case .idle:
                EmptyView()
            }
        }
        .padding(.bottom, proposals.phase == .ready ? DSSpace.m : 0)
        .transition(DSTransition.fade)
    }

    private var rows: some View {
        ForEach(Array(proposals.items.enumerated()), id: \.element.id) { index, item in
            row(item, index: index)
        }
    }

    /// The two ways out of the box.
    private var footer: some View {
        VStack(spacing: DSSpace.l) {
            // The choice stands apart from the suggestions (2026-11-13).
            // Edge to edge of the box.
            Rectangle().fill(DSColor.divider).frame(height: DSSize.hairline)
            footerButtons
        }
        .padding(.top, DSSpace.m)
    }

    private var footerButtons: some View {
        HStack(spacing: DSSpace.xl) {
            // Discard the split: the suggestions go, the row stays as it is
            // (Marcello, 2026-11-12). ⏎ in the row still files it as one.
            Button(L10n.t("ai.dismiss")) { proposals.cancel() }
            .buttonStyle(DSButtonStyle(variant: .ghost, size: .xs))
            .ottoTooltip(L10n.t("ai.dismiss"), shortcut: "esc")
            Spacer(minLength: DSSpace.m)
            PrimaryActionButton(title: String(format: L10n.t("ai.addSuggestions"), proposals.includedCount),
                                shortcutHint: "\u{2318}\u{23CE}", size: .xs) {
                proposals.confirm()
            }
            .disabled(proposals.includedCount == 0)
        }
        // Mirror images: Discard's hover chip as far from the left edge as
        // Add from the right.
        .padding(.horizontal, DSSpace.m)
    }

    @ViewBuilder
    private var header: some View {
        HStack(spacing: DSSpace.m) {
            switch proposals.phase {
            case .working:
                ProgressView().controlSize(.small)
                Text(String(format: L10n.t("ai.sorting"), proposals.engine?.name ?? "AI"))
            case .failed(let message):
                Text(message)
            default:
                OttoIcon("sparkles", pointSize: 12)
                Text(String(format: L10n.t("ai.proposals"), proposals.includedCount))
            }
            Spacer(minLength: DSSpace.m)
            if proposals.phase == .ready { KeyBadge(text: "\u{23CE}", style: .hint) }
            KeyBadge(text: "esc", style: .hint)
        }
        .font(DSType.meta)
        .foregroundStyle(palette.textSecondary)
        .padding(.horizontal, DSSpace.s)
        .frame(minHeight: DSSize.control)
    }

    private func row(_ item: ProposedTodo, index: Int) -> some View {
        let included = !proposals.excluded.contains(item.id)
        let section = (item.collectionID ?? proposals.fallbackCollectionID).flatMap(store.collection(id:))
        let tint = section?.color ?? palette.glyph
        let focused = proposals.focus == index && (proposals.inList || proposals.meetingNoteID != nil)
        return HStack(spacing: DSSpace.xl) {
            DSCheckbox(size: .row, isChecked: included, tint: tint)
            Text(item.title)
                .font(DSType.rowTitle(surface))
                .foregroundStyle(included ? palette.textPrimary : palette.textDone)
                .lineLimit(1)
            if !item.steps.isEmpty {
                Text("+\(item.steps.count)").font(DSType.meta).foregroundStyle(palette.textTertiary)
            }
            Spacer(minLength: DSSpace.m)
            if let due = item.dueDate {
                Text(NLDateParser.token(for: due)).font(DSType.meta).foregroundStyle(palette.textSecondary)
            }
            if let section {
                HStack(spacing: DSSpace.s) {
                    Circle().fill(section.color).frame(width: DSSpace.s, height: DSSpace.s)
                    Text(section.name).font(DSType.meta)
                }
                .foregroundStyle(palette.textSecondary)
            }
        }
        .padding(.leading, boxed ? rowInset : DSSpace.s)
        .padding(.trailing, boxed ? DSSpace.m : DSSpace.s)
        .frame(minHeight: boxed ? lineHeight : DSSize.control + DSSpace.xs)
        .dsRowBackground(hover: false, focused: focused)
        .contentShape(Rectangle())
        .onTapGesture {
            proposals.focus = index
            proposals.toggleFocused()
        }
        .ottoTooltip(L10n.t("ai.proposalRowTip"), shortcut: "Space")
    }
}
