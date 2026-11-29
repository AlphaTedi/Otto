import Foundation

/// A to-do the engine proposes. Nothing is created until the user confirms.
struct ProposedTodo: Equatable, Identifiable, Sendable {
    let id = UUID()
    var title: String
    var collectionID: UUID?
    var dueDate: Date?
    var steps: [String]
    /// For meeting actions: the phrase of the transcript it came from.
    var quote: String? = nil

    static func == (a: Self, b: Self) -> Bool {
        a.title == b.title && a.collectionID == b.collectionID && a.dueDate == b.dueDate && a.steps == b.steps
    }
}

/// The jobs Otto gives an engine, as plain calls. Each sends only the text it
/// needs and returns typed values; the callers own every fallback.
enum AITasks {
    struct Section: Sendable {
        let id: UUID
        let name: String
    }

    /// Spoken or typed rambling → separate to-dos, each in the section it
    /// belongs to and with its day.
    nonisolated static func extractTodos(from text: String, sections: [Section], now: Date = Date(),
                                         engine: AIEngine) async throws -> [ProposedTodo] {
        let day = DateFormatter()
        day.locale = Locale(identifier: "en_US_POSIX")
        day.dateFormat = "yyyy-MM-dd"
        let weekday = DateFormatter()
        weekday.locale = Locale(identifier: "en_US_POSIX")
        weekday.dateFormat = "EEEE"

        // The next two weeks spelled out: models miscount weekdays ("Friday"
        // came back as Saturday) when left to do the arithmetic.
        let calendar = (0..<14).compactMap { Calendar.current.date(byAdding: .day, value: $0, to: now) }
            .map { "\(weekday.string(from: $0)) \(day.string(from: $0))" }
            .joined(separator: ", ")
        let instructions = """
        You turn what a person said into to-dos for their to-do app. Today is \
        \(weekday.string(from: now)) \(day.string(from: now)).
        - One to-do per separate action. Short imperative title, in the language the person used, \
        without the date words ("tomorrow", "on Friday") and without filler.
        - "section": the best match among these names, or null if none fits: \
        \(sections.map(\.name).joined(separator: ", ")).
        - "due": the day as YYYY-MM-DD when the person said one, else null. Take it from this calendar, \
        where the first entry is today: \(calendar).
        - "steps": sub-steps only when the person listed parts of one task, else [].
        - Ignore greetings, thinking aloud and anything that is not something to do.
        Answer only with the JSON.
        """
        let schema: [String: Any] = [
            "type": "object", "additionalProperties": false, "required": ["todos"],
            "properties": ["todos": [
                "type": "array",
                "items": [
                    "type": "object", "additionalProperties": false,
                    "required": ["title", "section", "due", "steps"],
                    "properties": [
                        "title": ["type": "string"],
                        "section": ["type": ["string", "null"]],
                        "due": ["type": ["string", "null"]],
                        "steps": ["type": "array", "items": ["type": "string"]],
                    ],
                ],
            ]],
        ]

        struct Answer: Decodable {
            struct Item: Decodable { let title: String; let section: String?; let due: String?; let steps: [String]? }
            let todos: [Item]
        }
        let data = try await AIRunner.json(engine, instructions: instructions, input: text, schema: schema)
        guard let answer = try? JSONDecoder().decode(Answer.self, from: data) else { throw AIRunner.Failure.badOutput }
        let byName = Dictionary(sections.map { ($0.name.lowercased(), $0.id) }, uniquingKeysWith: { a, _ in a })
        return answer.todos.compactMap { item in
            let title = item.title.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !title.isEmpty else { return nil }
            return ProposedTodo(title: title,
                                collectionID: item.section.flatMap { byName[$0.lowercased()] },
                                dueDate: item.due.flatMap(day.date(from:)),
                                steps: (item.steps ?? []).filter { !$0.isEmpty })
        }
    }

    /// A finished meeting: what was said → summary, decisions and action
    /// items (each with the phrase it came from, for the link back).
    nonisolated static func summarizeMeeting(transcript: String, notes: String, title: String,
                                             now: Date = Date(), engine: AIEngine) async throws -> MeetingDigest {
        let day = DateFormatter()
        day.locale = Locale(identifier: "en_US_POSIX")
        day.dateFormat = "yyyy-MM-dd"
        let weekday = DateFormatter()
        weekday.locale = Locale(identifier: "en_US_POSIX")
        weekday.dateFormat = "EEEE"
        let calendar = (0..<14).compactMap { Calendar.current.date(byAdding: .day, value: $0, to: now) }
            .map { "\(weekday.string(from: $0)) \(day.string(from: $0))" }
            .joined(separator: ", ")
        let instructions = """
        You write the notes of a meeting from its transcript, for the person who recorded it ("Me"). \
        Write in the language the meeting was held in. The transcript comes from speech recognition: \
        fix obvious mis-hearings silently, never invent facts.
        - "summary": 2–4 short sentences on what the meeting was about and where it landed.
        - "decisions": what was decided, one short line each ([] if none).
        - "actions": things someone committed to do. "title" is a short imperative to-do IN THE MEETING'S \
        LANGUAGE (an Italian meeting gives Italian to-dos); "owner" is who \
        does it ("Me" when it is the person recording, a name otherwise, null if unclear); "due" is \
        YYYY-MM-DD only when a day was said, taken from this calendar whose first entry is today: \
        \(calendar); "quote" is the short phrase of the transcript it comes from.
        Answer only with the JSON.
        """
        let schema: [String: Any] = [
            "type": "object", "additionalProperties": false, "required": ["summary", "decisions", "actions"],
            "properties": [
                "summary": ["type": "string"],
                "decisions": ["type": "array", "items": ["type": "string"]],
                "actions": ["type": "array", "items": [
                    "type": "object", "additionalProperties": false,
                    "required": ["title", "owner", "due", "quote"],
                    "properties": [
                        "title": ["type": "string"],
                        "owner": ["type": ["string", "null"]],
                        "due": ["type": ["string", "null"]],
                        "quote": ["type": "string"],
                    ],
                ]],
            ],
        ]
        struct Answer: Decodable {
            struct Action: Decodable { let title: String; let owner: String?; let due: String?; let quote: String }
            let summary: String
            let decisions: [String]
            let actions: [Action]
        }
        var input = "Meeting: \(title)\n\nTranscript:\n\(transcript)"
        if !notes.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            input += "\n\nThe person's own notes:\n\(notes)"
        }
        let data = try await AIRunner.json(engine, instructions: instructions, input: input, schema: schema, timeout: 120)
        guard let answer = try? JSONDecoder().decode(Answer.self, from: data) else { throw AIRunner.Failure.badOutput }
        return MeetingDigest(
            summary: answer.summary.trimmingCharacters(in: .whitespacesAndNewlines),
            decisions: answer.decisions.filter { !$0.isEmpty },
            actions: answer.actions.compactMap { action in
                let title = action.title.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !title.isEmpty else { return nil }
                // Someone else's task is still worth tracking — as theirs.
                let owner = action.owner.flatMap { $0 == "Me" ? nil : $0 }
                return ProposedTodo(title: owner.map { "\(title) (\($0))" } ?? title, collectionID: nil,
                                    dueDate: action.due.flatMap(day.date(from:)), steps: [], quote: action.quote)
            })
    }
}

struct MeetingDigest: Sendable {
    var summary: String
    var decisions: [String]
    var actions: [ProposedTodo]
}
