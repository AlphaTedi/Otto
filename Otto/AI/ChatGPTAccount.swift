import AppKit
import CryptoKit
import Foundation
import Network
import Security

// MARK: - Continue with ChatGPT: the person's own plan, no install
//
// Marcello, 2026-11-21: most people use ChatGPT in a browser and have no CLI
// and no desktop app. OpenAI's "Sign in with ChatGPT" for open-source, local
// apps (developers.openai.com/siwc/token-sharing-open-source) lets them sign
// in once in the browser; Otto then calls the Responses API with their token
// and the usage counts against their ChatGPT plan.
//
//   • OAuth 2 with PKCE, public client, no secret. The first sign-in
//     registers Otto (client_id=dynamic_agent_client, agent_name_hint) and
//     the callback hands back an issued client id, kept for later sign-ins.
//   • The callback is a loopback listener on 127.0.0.1:1455/auth/callback,
//     started before the browser opens.
//   • Tokens live in the Keychain, never in a log, a URL or the settings
//     file. The access token lasts an hour; the refresh token rotates.
//   • Plan usage needs the `chatgpt.tokens.use.direct` scope; without it the
//     sign-in stays but nothing is sent.
//
// The ID token arrives straight from the token endpoint over TLS, which
// OpenID Connect allows in place of a signature check (Core §3.1.3.7); its
// issuer, audience, expiry and nonce are checked.

@MainActor
final class ChatGPTAccount: ObservableObject {
    static let shared = ChatGPTAccount()

    enum State: Equatable {
        case signedOut
        case signingIn
        /// Signed in, and plan usage granted.
        case ready
        /// Signed in, but plan usage was not granted (or the workspace forbids it).
        case planDisabled
    }

    @Published private(set) var state: State = .signedOut {
        didSet { if state != oldValue { AIConnection.shared.accountChanged() } }
    }
    /// The last thing that went wrong signing in, for the row's caption.
    @Published private(set) var problem: String?

    var isReady: Bool { state == .ready }

    /// "Continue with ChatGPT" in the browser needs OpenAI to approve Otto
    /// as a client (its interest form); until then its authorize page answers
    /// 400, so the ChatGPT choice goes through Codex instead (AIConnectFlow).
    nonisolated static let isOffered = false

    nonisolated private static let authorize = URL(string: "https://auth.openai.com/api/accounts/authorize")!
    nonisolated private static let tokenURL = URL(string: "https://auth.openai.com/api/accounts/oauth/token")!
    nonisolated private static let discovery = URL(string: "https://auth.openai.com/.well-known/openid-configuration")!
    nonisolated private static let issuer = "https://auth.openai.com"
    nonisolated static let resource = "https://api.openai.com/v1"
    nonisolated private static let scope = "openid profile email offline_access resource.invoke chatgpt.tokens.use.direct"
    nonisolated private static let planScope = "chatgpt.tokens.use.direct"
    nonisolated private static let port: UInt16 = 1455
    nonisolated private static let callbackPath = "/auth/callback"
    nonisolated static let manageUsage = URL(string: "https://chatgpt.com/settings/usage")!

    private enum Keys {
        static let hostID = "chatgpt.hostID"
        static let clientID = "chatgpt.clientID"
    }

    private var listener: NWListener?
    private var pending: (verifier: String, state: String, nonce: String, clientID: String?)?
    private var refreshing: Task<Tokens, Error>?

    init() {
        if let tokens = Keychain.load() {
            state = tokens.scope.contains(Self.planScope) ? .ready : .planDisabled
        }
    }

    // MARK: Sign in

    /// The browser, OpenAI's sign-in, and back. Called by "Continue with ChatGPT".
    func signIn() {
        guard state != .signingIn else { return }
        problem = nil
        let verifier = Self.randomURLSafe(32)
        let challenge = Data(SHA256.hash(data: Data(verifier.utf8))).base64URL
        let stateValue = Self.randomURLSafe(16)
        let nonce = Self.randomURLSafe(16)
        let issued = UserDefaults.standard.string(forKey: Keys.clientID)
        pending = (verifier, stateValue, nonce, issued)

        do { try startListener() } catch {
            problem = L10n.t("chatgpt.err.port")
            return
        }
        var items = [
            URLQueryItem(name: "response_type", value: "code"),
            URLQueryItem(name: "client_id", value: issued ?? "dynamic_agent_client"),
            URLQueryItem(name: "redirect_uri", value: Self.redirectURI),
            URLQueryItem(name: "scope", value: Self.scope),
            URLQueryItem(name: "state", value: stateValue),
            URLQueryItem(name: "nonce", value: nonce),
            URLQueryItem(name: "code_challenge", value: challenge),
            URLQueryItem(name: "code_challenge_method", value: "S256"),
            URLQueryItem(name: "resource", value: Self.resource),
            URLQueryItem(name: "ext_agent_host_id", value: Self.hostID),
        ]
        if issued == nil {
            items.append(URLQueryItem(name: "agent_name_hint", value: "Otto"))
        } else if let idToken = Keychain.load()?.idToken {
            items.append(URLQueryItem(name: "id_token_hint", value: idToken))
        }
        var components = URLComponents(url: Self.authorize, resolvingAgainstBaseURL: false)!
        components.queryItems = items
        let url = components.url!
        state = .signingIn
        // Asked first, without following redirects: while OpenAI has not
        // enrolled Otto the endpoint answers 400 invalid_authorize_request
        // (2026-11-21), and a raw JSON error in the browser helps nobody.
        Task { @MainActor in
            if await Self.isRejected(url) {
                self.finishSignIn(L10n.t("chatgpt.err.unavailable"))
            } else {
                NSWorkspace.shared.open(url)
            }
        }
        // Nobody came back in five minutes: give the button back.
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 300_000_000_000)
            if self.state == .signingIn { self.finishSignIn(nil) }
        }
    }

    /// The authorize endpoint refusing the request outright (a 4xx with an
    /// OAuth error body), rather than showing its sign-in page.
    nonisolated private static func isRejected(_ url: URL) async -> Bool {
        final class NoRedirect: NSObject, URLSessionTaskDelegate {
            func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                            newRequest request: URLRequest) async -> URLRequest? { nil }
        }
        guard let (data, response) = try? await URLSession.shared.data(from: url, delegate: NoRedirect()),
              let status = (response as? HTTPURLResponse)?.statusCode else { return false }
        return status >= 400 && status < 500 && String(decoding: data, as: UTF8.self).contains("invalid_authorize_request")
    }

    nonisolated private static var redirectURI: String { "http://127.0.0.1:\(port)\(callbackPath)" }

    /// A stable, opaque id for this Mac's install — not a credential.
    private static var hostID: String {
        if let id = UserDefaults.standard.string(forKey: Keys.hostID) { return id }
        let id = "urn:uuid:" + UUID().uuidString.lowercased()
        UserDefaults.standard.set(id, forKey: Keys.hostID)
        return id
    }

    private func startListener() throws {
        listener?.cancel()
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: NWEndpoint.Port(rawValue: Self.port)!)
        let listener = try NWListener(using: parameters)
        listener.newConnectionHandler = { connection in
            connection.start(queue: .main)
            connection.receive(minimumIncompleteLength: 1, maximumLength: 16_384) { data, _, _, _ in
                let request = data.flatMap { String(data: $0, encoding: .utf8) } ?? ""
                let firstLine = request.split(separator: "\r\n").first.map(String.init) ?? ""
                let target = firstLine.split(separator: " ").dropFirst().first.map(String.init) ?? ""
                let page = Self.page(ok: target.contains("code="))
                connection.send(content: Data(page.utf8), completion: .contentProcessed { _ in connection.cancel() })
                Task { @MainActor in ChatGPTAccount.shared.handleCallback(target) }
            }
        }
        listener.start(queue: .main)
        self.listener = listener
    }

    private static func page(ok: Bool) -> String {
        let body = ok ? L10n.t("chatgpt.page.ok") : L10n.t("chatgpt.page.failed")
        let html = "<!doctype html><meta charset=utf-8><title>Otto</title>"
            + "<body style=\"font:15px -apple-system;margin:80px auto;max-width:420px;text-align:center\">"
            + "<h2>Otto</h2><p>\(body)</p></body>"
        return "HTTP/1.1 200 OK\r\nContent-Type: text/html; charset=utf-8\r\nContent-Length: \(html.utf8.count)\r\nConnection: close\r\n\r\n" + html
    }

    private func handleCallback(_ target: String) {
        guard target.hasPrefix(Self.callbackPath),
              let query = URLComponents(string: "http://127.0.0.1" + target)?.queryItems,
              let pending else { return }
        func value(_ name: String) -> String? { query.first { $0.name == name }?.value }
        guard value("state") == pending.state else { return finishSignIn(L10n.t("chatgpt.err.generic")) }
        if value("error") != nil { return finishSignIn(L10n.t("chatgpt.err.denied")) }
        guard let code = value("code") else { return finishSignIn(L10n.t("chatgpt.err.generic")) }
        // First registration: the callback carries Otto's issued client id.
        guard let clientID = value("client_id").flatMap({ $0.hasPrefix("dynamic") ? nil : $0 }) ?? pending.clientID else {
            return finishSignIn(L10n.t("chatgpt.err.generic"))
        }
        Task {
            do {
                let tokens = try await Self.exchange(code: code, verifier: pending.verifier,
                                                     clientID: clientID, nonce: pending.nonce)
                UserDefaults.standard.set(clientID, forKey: Keys.clientID)
                Keychain.save(tokens)
                state = tokens.scope.contains(Self.planScope) ? .ready : .planDisabled
                finishSignIn(nil)
                if state == .ready { AIConnection.shared.accountReady() }
            } catch {
                finishSignIn(L10n.t("chatgpt.err.generic"))
            }
        }
    }

    private func finishSignIn(_ problem: String?) {
        listener?.cancel()
        listener = nil
        pending = nil
        self.problem = problem
        if state == .signingIn {
            state = Keychain.load().map { $0.scope.contains(Self.planScope) ? .ready : .planDisabled } ?? .signedOut
        }
        NSApp.activate(ignoringOtherApps: true)
    }

    /// Forgets the account on this Mac and revokes the refresh token.
    func signOut() {
        let tokens = Keychain.load()
        Keychain.clear()
        state = .signedOut
        guard let tokens, let clientID = UserDefaults.standard.string(forKey: Keys.clientID) else { return }
        Task.detached {
            guard let endpoint = await Self.revocationEndpoint() else { return }
            var request = URLRequest(url: endpoint)
            request.httpMethod = "POST"
            request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
            request.httpBody = Self.form(["token": tokens.refreshToken, "token_type_hint": "refresh_token",
                                          "client_id": clientID])
            _ = try? await URLSession.shared.data(for: request)
        }
    }

    // MARK: Tokens

    struct Tokens: Codable, Sendable {
        var accessToken: String
        var refreshToken: String
        var idToken: String?
        var expiry: Date
        var scope: String
    }

    nonisolated private static func exchange(code: String, verifier: String, clientID: String,
                                             nonce: String) async throws -> Tokens {
        let object = try await postToken(["grant_type": "authorization_code", "client_id": clientID,
                                          "code": code, "code_verifier": verifier,
                                          "redirect_uri": redirectURI, "resource": resource])
        let tokens = try tokens(from: object, previous: nil)
        guard let idToken = tokens.idToken, validIDToken(idToken, clientID: clientID, nonce: nonce) else {
            throw AIRunner.Failure.notSignedIn
        }
        return tokens
    }

    nonisolated private static func postToken(_ fields: [String: String]) async throws -> [String: Any] {
        var request = URLRequest(url: tokenURL)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.httpBody = form(fields)
        let (data, response) = try await URLSession.shared.data(for: request)
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw AIRunner.Failure.failed("token endpoint")
        }
        if (response as? HTTPURLResponse)?.statusCode != 200 {
            // invalid_grant, refresh_token_expired, …: the sign-in is gone.
            throw AIRunner.Failure.notSignedIn
        }
        return object
    }

    nonisolated private static func tokens(from object: [String: Any], previous: Tokens?) throws -> Tokens {
        guard let access = object["access_token"] as? String else { throw AIRunner.Failure.notSignedIn }
        let lifetime = (object["expires_in"] as? NSNumber)?.doubleValue ?? 3600
        return Tokens(accessToken: access,
                      refreshToken: object["refresh_token"] as? String ?? previous?.refreshToken ?? "",
                      idToken: object["id_token"] as? String ?? previous?.idToken,
                      expiry: Date().addingTimeInterval(lifetime),
                      scope: object["scope"] as? String ?? previous?.scope ?? "")
    }

    nonisolated private static func validIDToken(_ token: String, clientID: String, nonce: String) -> Bool {
        let parts = token.split(separator: ".")
        guard parts.count == 3, let payload = Data(base64URL: String(parts[1])),
              let claims = try? JSONSerialization.jsonObject(with: payload) as? [String: Any] else { return false }
        let audience = claims["aud"] as? String ?? (claims["aud"] as? [String])?.first
        let expiry = (claims["exp"] as? NSNumber)?.doubleValue ?? 0
        return claims["iss"] as? String == issuer && audience == clientID
            && claims["nonce"] as? String == nonce && expiry > Date().timeIntervalSince1970
    }

    /// A valid access token, refreshed when it is about to expire. One
    /// refresh at a time: the refresh token rotates.
    func accessToken() async throws -> String {
        guard var tokens = Keychain.load() else { throw AIRunner.Failure.notSignedIn }
        guard state == .ready || tokens.scope.contains(Self.planScope) else { throw AIRunner.Failure.planDisabled }
        if tokens.expiry.timeIntervalSinceNow > 120 { return tokens.accessToken }
        if let refreshing { return try await refreshing.value.accessToken }
        guard let clientID = UserDefaults.standard.string(forKey: Keys.clientID) else { throw AIRunner.Failure.notSignedIn }
        let previous = tokens
        let task = Task<Tokens, Error> {
            let object = try await Self.postToken(["grant_type": "refresh_token", "client_id": clientID,
                                                   "refresh_token": previous.refreshToken,
                                                   "resource": Self.resource])
            return try Self.tokens(from: object, previous: previous)
        }
        refreshing = task
        defer { refreshing = nil }
        do {
            tokens = try await task.value
            Keychain.save(tokens)
            return tokens.accessToken
        } catch AIRunner.Failure.notSignedIn {
            Keychain.clear()
            state = .signedOut
            throw AIRunner.Failure.notSignedIn
        }
    }

    nonisolated private static func revocationEndpoint() async -> URL? {
        guard let (data, _) = try? await URLSession.shared.data(from: discovery),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let string = object["revocation_endpoint"] as? String else { return nil }
        return URL(string: string)
    }

    nonisolated private static func form(_ fields: [String: String]) -> Data {
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~")
        return Data(fields.map { key, value in
            "\(key)=\(value.addingPercentEncoding(withAllowedCharacters: allowed) ?? value)"
        }.joined(separator: "&").utf8)
    }

    nonisolated private static func randomURLSafe(_ bytes: Int) -> String {
        var data = Data(count: bytes)
        _ = data.withUnsafeMutableBytes { SecRandomCopyBytes(kSecRandomDefault, bytes, $0.baseAddress!) }
        return data.base64URL
    }

    // MARK: Keychain

    /// One generic-password item holding the token set as JSON.
    private enum Keychain {
        static let service = (Bundle.main.bundleIdentifier ?? "com.notchsnap.app") + ".chatgpt"

        static var query: [String: Any] {
            [kSecClass as String: kSecClassGenericPassword,
             kSecAttrService as String: service,
             kSecAttrAccount as String: "tokens"]
        }

        static func load() -> Tokens? {
            var query = query
            query[kSecReturnData as String] = true
            query[kSecMatchLimit as String] = kSecMatchLimitOne
            var result: CFTypeRef?
            guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess,
                  let data = result as? Data else { return nil }
            return try? JSONDecoder().decode(Tokens.self, from: data)
        }

        static func save(_ tokens: Tokens) {
            guard let data = try? JSONEncoder().encode(tokens) else { return }
            let attributes: [String: Any] = [kSecValueData as String: data,
                                             kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly]
            if SecItemUpdate(query as CFDictionary, attributes as CFDictionary) == errSecItemNotFound {
                SecItemAdd(query.merging(attributes) { $1 } as CFDictionary, nil)
            }
        }

        static func clear() { SecItemDelete(query as CFDictionary) }
    }
}

// MARK: - Requests on the plan

@MainActor
enum ChatGPTRunner {
    private static let responses = URL(string: "https://api.openai.com/v1/responses")!
    private static let models = URL(string: "https://api.openai.com/v1/models")!

    /// The model: the account's own list, the smallest one that fits — these
    /// jobs are short (a sentence to sort, a meeting to sum up).
    private static var chosenModel: String?

    static func json(instructions: String, input: String, schemaJSON: Data,
                     timeout: TimeInterval) async throws -> Data {
        let schema = try JSONSerialization.jsonObject(with: schemaJSON)
        let token = try await ChatGPTAccount.shared.accessToken()
        let model = try await model(token: token)
        let body: [String: Any] = [
            "model": model,
            "store": false,
            "stream": true,
            "instructions": instructions,
            "input": [["role": "user", "content": [["type": "input_text", "text": input]]]],
            "text": ["format": ["type": "json_schema", "name": "otto", "schema": schema, "strict": false]],
        ]
        var request = URLRequest(url: responses, timeoutInterval: timeout)
        request.httpMethod = "POST"
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("text/event-stream", forHTTPHeaderField: "Accept")
        request.httpBody = try JSONSerialization.data(withJSONObject: body)

        let (bytes, response) = try await URLSession.shared.bytes(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        if status == 401 { throw AIRunner.Failure.notSignedIn }
        if status != 200 {
            var text = ""
            for try await line in bytes.lines { text += line }
            throw failure(fromBody: text)
        }
        var output = ""
        for try await line in bytes.lines {
            guard line.hasPrefix("data:") else { continue }
            let payload = line.dropFirst(5).trimmingCharacters(in: .whitespaces)
            guard let event = try? JSONSerialization.jsonObject(with: Data(payload.utf8)) as? [String: Any],
                  let type = event["type"] as? String else { continue }
            switch type {
            case "response.output_text.delta":
                output += event["delta"] as? String ?? ""
            case "response.completed":
                guard let data = AIRunner.firstJSONObject(in: output) else { throw AIRunner.Failure.badOutput }
                return data
            case "response.failed", "error":
                let error = (event["response"] as? [String: Any])?["error"] as? [String: Any]
                    ?? event["error"] as? [String: Any] ?? event
                throw failure(code: error["code"] as? String)
            default: continue
            }
        }
        throw AIRunner.Failure.badOutput
    }

    private static func model(token: String) async throws -> String {
        if let chosenModel { return chosenModel }
        var request = URLRequest(url: models)
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        let (data, _) = try await URLSession.shared.data(for: request)
        let list = ((try? JSONSerialization.jsonObject(with: data) as? [String: Any])?["data"] as? [[String: Any]]) ?? []
        let slugs = list.filter { ($0["visibility"] as? String ?? "list") == "list" }
            .compactMap { $0["slug"] as? String ?? $0["id"] as? String }
        guard let pick = slugs.first(where: { $0.contains("mini") }) ?? slugs.first else {
            throw AIRunner.Failure.failed("no model")
        }
        chosenModel = pick
        return pick
    }

    private static func failure(fromBody text: String) -> AIRunner.Failure {
        let object = (try? JSONSerialization.jsonObject(with: Data(text.utf8))) as? [String: Any]
        let code = (object?["error"] as? [String: Any])?["code"] as? String
        return failure(code: code)
    }

    private static func failure(code: String?) -> AIRunner.Failure {
        switch code {
        case "subscription_sharing_usage_limit_exceeded": return .usageLimit
        case "subscription_sharing_invalid_user": return .notSignedIn
        case "subscription_sharing_user_not_eligible": return .planDisabled
        default: return .failed(code ?? "ChatGPT")
        }
    }
}

private extension Data {
    var base64URL: String {
        base64EncodedString().replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
    }

    init?(base64URL string: String) {
        var base64 = string.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        while base64.count % 4 != 0 { base64 += "=" }
        self.init(base64Encoded: base64)
    }
}
