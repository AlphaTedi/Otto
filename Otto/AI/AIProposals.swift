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
    private(set) var engine: AIEngine?
    /// Set when the proposals are a meeting's action items: they are created
    /// as that note's tasks, linked to the phrase they came from.
    @Published private(set) var meetingNoteID: UUID?
    private var work: Task<Void, Never>?

    var isActive: Bool { phase != .idle }
    var includedCount: Int { items.filter { !excluded.contains($0.id) }.count }

    /// False when there is nothing to sort or no engine: the caller files
    /// the text as one to-do instead.
    @discardableResult
    func start(text: String) -> Bool {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, let engine = AIConnection.shared.activeEngine else { return false }
        let store = TodoStore.shared
        let sections = store.visibleCollections.filter { !$0.isSystemToday }
            .map { AITasks.Section(id: $0.id, name: $0.name) }
        self.engine = engine
        items = []
        excluded = []
        focus = 0
        withAnimation(Motion.contentHug) { phase = .working }
        work?.cancel()
        work = Task { [weak self] in
            do {
                let todos = try await AITasks.extractTodos(from: text, sections: sections, engine: engine)
                guard let self, !Task.isCancelled else { return }
                withAnimation(Motion.contentHug) {
                    self.items = todos
                    self.phase = todos.isEmpty ? .failed(L10n.t("ai.nothingFound")) : .ready
                }
            } catch {
                guard let self, !Task.isCancelled else { return }
                if case AIRunner.Failure.notSignedIn = error { AIConnection.shared.markSignedOut(engine) }
                withAnimation(Motion.contentHug) { self.phase = .failed(Self.message(for: error, engine: engine)) }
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
    func handleKey(keyCode: UInt16, cmd: Bool, option: Bool) -> Bool {
        switch keyCode {
        case 53: cancel()                                       // Esc
        case 36, 76: if phase == .ready { confirm() } else if case .failed = phase { cancel() }
        case 125: moveFocus(1)                                  // ↓
        case 126: moveFocus(-1)                                 // ↑
        case 49: toggleFocused()                                // Space
        case 123: cycleSection(by: -1)                          // ←
        case 124: cycleSection(by: 1)                           // →
        default: return phase == .working                      // typing waits for the answer
        }
        return true
    }

    private static func message(for error: Error, engine: AIEngine) -> String {
        switch error as? AIRunner.Failure {
        case .notSignedIn: return String(format: L10n.t("ai.signInAgain"), engine.name)
        case .notInstalled: return String(format: L10n.t("ai.notInstalled"), engine.name)
        case .timedOut: return String(format: L10n.t("ai.timedOut"), engine.name)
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

/// The proposals, under the first row (or in a meeting note): a header that
/// says who is sorting, then one row per to-do with its day and section.
/// The opened to-do card's slab, the to-do rows' checkbox and type.
struct AIProposalsCard: View {
    /// The meeting note this card stands in, or nil under the first row.
    var meetingNote: UUID? = nil
    @ObservedObject private var proposals = AIProposals.shared
    @ObservedObject private var store = TodoStore.shared
    @Environment(\.dsPalette) private var palette
    @Environment(\.ottoSurface) private var surface

    var body: some View {
        // While sorting, the mic spins instead (VoiceMicButton): no card yet.
        if proposals.isActive, proposals.phase != .working, proposals.meetingNoteID == meetingNote {
            VStack(alignment: .leading, spacing: DSSpace.xxs) {
                header
                if proposals.phase == .ready {
                    ForEach(Array(proposals.items.enumerated()), id: \.element.id) { index, item in
                        row(item, index: index)
                    }
                }
            }
            .padding(DSSpace.m)
            .dsRowBackground(hover: false, focused: false, expanded: true)
            .transition(DSTransition.rise())
        }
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
        return HStack(spacing: DSSpace.xl) {
            DSCheckbox(size: .row, isChecked: included, tint: tint)
            Text(item.title)
                .font(DSType.rowTitle(surface))
                .strikethrough(!included)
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
        .padding(.horizontal, DSSpace.s)
        .frame(minHeight: DSSize.control + DSSpace.xs)
        .dsRowBackground(hover: false, focused: proposals.focus == index)
        .contentShape(Rectangle())
        .onTapGesture {
            proposals.focus = index
            proposals.toggleFocused()
        }
        .ottoTooltip(L10n.t("ai.proposalRowTip"), shortcut: "Space")
    }
}
