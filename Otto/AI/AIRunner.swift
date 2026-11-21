import Foundation

/// One request to the user's engine: instructions and text in, JSON matching
/// `schema` out. Never tools, never a repository: each run happens in an empty
/// folder with every tool, skill and MCP server switched off, and nothing is
/// kept afterwards.
enum AIRunner {
    enum Failure: Error, Equatable {
        case notInstalled
        /// The tool says its sign-in is gone or expired.
        case notSignedIn
        case timedOut
        case failed(String)
        case badOutput
        /// ChatGPT plan: the usage limit for now.
        case usageLimit
        /// ChatGPT plan: signed in, but plan usage not granted or not allowed.
        case planDisabled
    }

    nonisolated static func json(_ engine: AIEngine, instructions: String, input: String,
                                 schema: [String: Any], timeout: TimeInterval = 60) async throws -> Data {
        if engine == .chatgpt {
            // As JSON: the dictionary is not Sendable across the hop.
            let schemaJSON = try JSONSerialization.data(withJSONObject: schema)
            return try await ChatGPTRunner.json(instructions: instructions, input: input,
                                                schemaJSON: schemaJSON, timeout: timeout)
        }
        guard let path = EngineLocator.locate(engine) else { throw Failure.notInstalled }
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("otto-ai-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let schemaData = try JSONSerialization.data(withJSONObject: schema)

        switch engine {
        case .chatgpt:
            throw Failure.notInstalled
        case .claude:
            let result = await ProcessRunner.run(path, [
                "-p", "--output-format", "json", "--model", "haiku",
                "--tools", "", "--strict-mcp-config", "--disable-slash-commands",
                "--no-session-persistence",
                "--append-system-prompt", instructions,
                "--json-schema", String(decoding: schemaData, as: UTF8.self),
            ], stdin: input, directory: folder, timeout: timeout)
            if result.timedOut { throw Failure.timedOut }
            guard let envelope = try? JSONSerialization.jsonObject(with: Data(result.stdout.utf8)) as? [String: Any] else {
                throw Self.failure(result.stderr.isEmpty ? result.stdout : result.stderr)
            }
            if envelope["is_error"] as? Bool == true {
                throw Self.failure(envelope["result"] as? String ?? "")
            }
            if let structured = envelope["structured_output"], JSONSerialization.isValidJSONObject(structured) {
                return try JSONSerialization.data(withJSONObject: structured)
            }
            // Older versions: the answer as text.
            guard let text = envelope["result"] as? String, let data = firstJSONObject(in: text) else {
                throw Failure.badOutput
            }
            return data

        case .codex:
            let schemaURL = folder.appendingPathComponent("schema.json")
            let outURL = folder.appendingPathComponent("answer.json")
            try schemaData.write(to: schemaURL)
            let result = await ProcessRunner.run(path, [
                "exec", "--ephemeral", "--skip-git-repo-check", "--ignore-user-config", "--ignore-rules",
                "-s", "read-only", "-c", "model_reasoning_effort=\"low\"",
                "--output-schema", schemaURL.path, "-o", outURL.path, "-",
            ], stdin: instructions + "\n\n" + input, directory: folder, timeout: timeout)
            if result.timedOut { throw Failure.timedOut }
            guard result.status == 0 else { throw Self.failure(result.stderr) }
            guard let text = try? String(contentsOf: outURL, encoding: .utf8),
                  let data = firstJSONObject(in: text) else { throw Failure.badOutput }
            return data
        }
    }

    private static func failure(_ message: String) -> Failure {
        let lower = message.lowercased()
        if ["authenticate", "not logged in", "login", "401", "unauthorized", "expired"].contains(where: lower.contains) {
            return .notSignedIn
        }
        return .failed(String(message.trimmingCharacters(in: .whitespacesAndNewlines).prefix(300)))
    }

    /// The first complete `{…}` in `text`: Codex can write its answer twice
    /// into the same file, and a model may wrap JSON in prose.
    nonisolated static func firstJSONObject(in text: String) -> Data? {
        var depth = 0, inString = false, escaped = false
        var start: String.Index?
        for index in text.indices {
            let character = text[index]
            if inString {
                if escaped { escaped = false } else if character == "\\" { escaped = true } else if character == "\"" { inString = false }
                continue
            }
            switch character {
            case "\"": inString = true
            case "{":
                if depth == 0 { start = index }
                depth += 1
            case "}":
                guard depth > 0 else { continue }
                depth -= 1
                if depth == 0, let start {
                    let data = Data(text[start...index].utf8)
                    if (try? JSONSerialization.jsonObject(with: data)) != nil { return data }
                }
            default: break
            }
        }
        return nil
    }
}
