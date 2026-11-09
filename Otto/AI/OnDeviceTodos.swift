import Foundation
#if canImport(FoundationModels)
import FoundationModels
#endif

// MARK: - Suggested to-dos from Apple's on-device model (fast path)
//
// The user's CLI takes 6–10 s for a sentence (it carries a coding agent's
// whole prompt); Apple's on-device model answers in a second or two, costs
// nothing and never leaves the Mac. So suggestions try it first wherever the
// Mac has it (macOS 26, Apple Intelligence on), and fall back to the user's
// engine otherwise (AIProposals). Same output as AITasks.extractTodos.

enum OnDeviceTodos {
    static var isAvailable: Bool {
        #if canImport(FoundationModels)
        if #available(macOS 26.0, *), case .available = SystemLanguageModel.default.availability { return true }
        #endif
        return false
    }

    /// Loads the model while the person is still talking, so the
    /// suggestions after Stop skip its warm-up (3.7 s cold, 1.3 s warm).
    nonisolated static func prewarm() {
        #if canImport(FoundationModels)
        if #available(macOS 26.0, *), isAvailableNonisolated { LanguageModelSession().prewarm() }
        #endif
    }

    nonisolated private static var isAvailableNonisolated: Bool {
        #if canImport(FoundationModels)
        if #available(macOS 26.0, *), case .available = SystemLanguageModel.default.availability { return true }
        #endif
        return false
    }

    nonisolated static func extract(from text: String, sections: [AITasks.Section],
                                    now: Date = Date()) async throws -> [ProposedTodo] {
        #if canImport(FoundationModels)
        if #available(macOS 26.0, *) { return try await generate(text, sections: sections, now: now) }
        #endif
        throw AIRunner.Failure.notInstalled
    }

    #if canImport(FoundationModels)
    @available(macOS 26.0, *)
    @Generable
    struct Answer {
        @Guide(description: "One entry per separate thing to do")
        var todos: [Item]

        @Generable
        struct Item {
            @Guide(description: "Short imperative to-do in the language the person spoke, without the day words")
            var title: String
            @Guide(description: "Exactly one of the given section names, or an empty string if none fits")
            var section: String
            @Guide(description: "The day as YYYY-MM-DD from the calendar given, or an empty string if no day was said")
            var due: String
        }
    }

    @available(macOS 26.0, *)
    nonisolated private static func generate(_ text: String, sections: [AITasks.Section], now: Date) async throws -> [ProposedTodo] {
        let day = DateFormatter()
        day.locale = Locale(identifier: "en_US_POSIX")
        day.dateFormat = "yyyy-MM-dd"
        let weekday = DateFormatter()
        weekday.locale = Locale(identifier: "en_US_POSIX")
        weekday.dateFormat = "EEEE"
        let calendar = (0..<14).compactMap { Calendar.current.date(byAdding: .day, value: $0, to: now) }
            .map { "\(weekday.string(from: $0)) \(day.string(from: $0))" }
            .joined(separator: ", ")
        let session = LanguageModelSession(instructions: """
            You turn what a person said into to-dos for their to-do app.
            One to-do per separate action; ignore greetings and thinking aloud.
            Sections: \(sections.map(\.name).joined(separator: ", ")).
            Calendar, first entry is today: \(calendar).
            """)
        let response = try await session.respond(to: text, generating: Answer.self)
        let byName = Dictionary(sections.map { ($0.name.lowercased(), $0.id) }, uniquingKeysWith: { a, _ in a })
        return response.content.todos.compactMap { item in
            var title = item.title.trimmingCharacters(in: .whitespacesAndNewlines)
            guard let first = title.first else { return nil }
            title = first.uppercased() + title.dropFirst()
            return ProposedTodo(title: title, collectionID: byName[item.section.lowercased()],
                                dueDate: item.due.isEmpty ? nil : day.date(from: item.due), steps: [])
        }
    }
    #endif
}
