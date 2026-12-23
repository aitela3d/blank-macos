import Foundation

/// A model from OpenRouter's catalogue.
struct ORModel: Codable, Sendable, Identifiable, Equatable {
    let id: String
    let name: String
    let price: ModelPrice
    let contextLength: Int

    /// USD per million tokens, for display.
    var promptPerMillion: Double { price.prompt * 1_000_000 }
    var completionPerMillion: Double { price.completion * 1_000_000 }
}

enum OpenRouterError: Error, LocalizedError, PhrasedError, Equatable, Sendable {
    case noKey
    case invalidKey
    case insufficientCredits
    case rateLimited
    case server(Int, String)
    case badRequest(String)
    case network(String)
    case truncated
    case emptyResponse
    case decoding(String)

    /// Worth retrying after a pause.
    var isTransient: Bool {
        switch self {
        case .rateLimited, .network, .emptyResponse: true
        case let .server(code, _): code >= 500 || code == 408
        default: false
        }
    }

    var phrase: Phrase {
        switch self {
        case .noKey: Phrase("or.error.nokey")
        case .invalidKey: Phrase("or.error.key")
        case .insufficientCredits: Phrase("or.error.credits")
        case .rateLimited: Phrase("or.error.rate")
        case let .server(code, message): Phrase("or.error.server", code, tail: message)
        case let .badRequest(message): Phrase("or.error.request", tail: message)
        case let .network(message): Phrase("or.error.network", tail: message)
        case .truncated: Phrase("or.error.truncated")
        case .emptyResponse: Phrase("or.error.empty")
        case let .decoding(message): Phrase("or.error.decoding", tail: message)
        }
    }

    var errorDescription: String? { phrase.text }
}

struct ChatResult: Sendable, Equatable {
    let content: String
    let promptTokens: Int
    let completionTokens: Int
    /// Actual cost reported by OpenRouter (USD), when available.
    let cost: Double?
    /// The model hit its length limit: the text is cut off (and still paid for).
    var isTruncated = false
}

/// Minimal OpenRouter API client. The URLSession is injectable so tests can use a mock server.
struct OpenRouterClient: Sendable {
    static let defaultBase = URL(string: "https://openrouter.ai/api/v1") ?? URL(fileURLWithPath: "/")

    let baseURL: URL
    let session: URLSession
    /// Delays between retries of transient failures (exponential back-off).
    let retryDelays: [TimeInterval]

    init(baseURL: URL = OpenRouterClient.defaultBase, session: URLSession = .shared, retryDelays: [TimeInterval] = [1, 2, 4, 8, 16]) {
        self.baseURL = baseURL
        self.session = session
        self.retryDelays = retryDelays
    }

    // MARK: - Models

    func fetchModels() async throws -> [ORModel] {
        var request = URLRequest(url: baseURL.appendingPathComponent("models"))
        request.timeoutInterval = 60
        let data = try await send(request)
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let list = root["data"] as? [[String: Any]] else {
            throw OpenRouterError.decoding("models")
        }
        return list.compactMap { item in
            guard let id = item["id"] as? String else { return nil }
            let pricing = item["pricing"] as? [String: Any] ?? [:]
            func price(_ key: String) -> Double {
                if let s = pricing[key] as? String { return Double(s) ?? 0 }
                return (pricing[key] as? NSNumber)?.doubleValue ?? 0
            }
            return ORModel(
                id: id,
                name: item["name"] as? String ?? id,
                price: ModelPrice(prompt: max(0, price("prompt")), completion: max(0, price("completion"))),
                contextLength: (item["context_length"] as? NSNumber)?.intValue ?? 0
            )
        }.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    // MARK: - Key

    /// Returns true when the key is accepted.
    func checkKey(_ key: String) async throws -> Bool {
        var request = URLRequest(url: baseURL.appendingPathComponent("key"))
        request.timeoutInterval = 30
        request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        do {
            _ = try await send(request)
            return true
        } catch OpenRouterError.invalidKey {
            return false
        }
    }

    // MARK: - Chat

    func chat(model: String, system: String, user: String, temperature: Double, key: String) async throws -> ChatResult {
        guard !key.isEmpty else { throw OpenRouterError.noKey }
        var request = URLRequest(url: baseURL.appendingPathComponent("chat/completions"))
        request.httpMethod = "POST"
        request.timeoutInterval = 600
        request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("Blank", forHTTPHeaderField: "X-Title")
        let body: [String: Any] = [
            "model": model,
            "messages": [["role": "system", "content": system], ["role": "user", "content": user]],
            "temperature": temperature,
            "usage": ["include": true],
        ]
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        return try await withRetries { try Self.parseChat(try await sendOnce(request)) }
    }

    static func parseChat(_ data: Data) throws -> ChatResult {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw OpenRouterError.decoding("chat")
        }
        if let error = root["error"] as? [String: Any] {
            throw Self.error(code: (error["code"] as? NSNumber)?.intValue ?? 500, message: error["message"] as? String ?? "")
        }
        let choice = (root["choices"] as? [[String: Any]])?.first
        let isTruncated = (choice?["finish_reason"] as? String) == "length"
        // A reasoning model may spend the whole limit before writing anything.
        let content = (choice?["message"] as? [String: Any])?["content"] as? String ?? ""
        if content.isEmpty, !isTruncated { throw OpenRouterError.emptyResponse }
        let usage = root["usage"] as? [String: Any] ?? [:]
        return ChatResult(
            content: content,
            promptTokens: (usage["prompt_tokens"] as? NSNumber)?.intValue ?? 0,
            completionTokens: (usage["completion_tokens"] as? NSNumber)?.intValue ?? 0,
            cost: (usage["cost"] as? NSNumber)?.doubleValue,
            isTruncated: isTruncated
        )
    }

    // MARK: - Transport with retries

    private func send(_ request: URLRequest) async throws -> Data {
        try await withRetries { try await sendOnce(request) }
    }

    private func withRetries<Value: Sendable>(_ operation: () async throws -> Value) async throws -> Value {
        var attempt = 0
        while true {
            try Task.checkCancellation()
            do {
                return try await operation()
            } catch let error as OpenRouterError where error.isTransient && attempt < retryDelays.count {
                let delay = retryDelays[attempt]
                attempt += 1
                try await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
            }
        }
    }

    private func sendOnce(_ request: URLRequest) async throws -> Data {
        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.data(for: request)
        } catch is CancellationError {
            throw CancellationError()
        } catch let urlError as URLError where urlError.code == .cancelled {
            throw CancellationError()
        } catch {
            throw OpenRouterError.network(error.localizedDescription)
        }
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(status) else {
            var message = ""
            if let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
               let error = root["error"] as? [String: Any] {
                message = error["message"] as? String ?? ""
            }
            throw Self.error(code: status, message: message)
        }
        return data
    }

    static func error(code: Int, message: String) -> OpenRouterError {
        switch code {
        case 401: .invalidKey
        case 402: .insufficientCredits
        case 429: .rateLimited
        // 403: the key is fine, but its limit is used up or the provider refused the text.
        case 400, 403, 404, 413, 422: .badRequest(message)
        default: .server(code, message)
        }
    }
}

/// API key storage: macOS Keychain, or memory only ("don't remember").
enum KeychainStore {
    /// Tests run inside Blank.app: they get their own Keychain entry and never touch the real key.
    static var service: String {
        let underTests = ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil
            || NSClassFromString("XCTestCase") != nil
        return underTests ? "local.blank.openrouter.tests" : "local.blank.openrouter"
    }
    static let account = "api-key"

    static func read() -> String? {
        let query: [CFString: Any] = [
            kSecClass: kSecClassGenericPassword, kSecAttrService: service, kSecAttrAccount: account,
            kSecReturnData: true, kSecMatchLimit: kSecMatchLimitOne,
        ]
        var result: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess, let data = result as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    @discardableResult
    static func save(_ key: String) -> Bool {
        delete()
        let attributes: [CFString: Any] = [
            kSecClass: kSecClassGenericPassword, kSecAttrService: service, kSecAttrAccount: account,
            kSecValueData: Data(key.utf8), kSecAttrAccessible: kSecAttrAccessibleWhenUnlocked,
            kSecAttrLabel: "Blank — OpenRouter API key",
        ]
        return SecItemAdd(attributes as CFDictionary, nil) == errSecSuccess
    }

    @discardableResult
    static func delete() -> Bool {
        let query: [CFString: Any] = [kSecClass: kSecClassGenericPassword, kSecAttrService: service, kSecAttrAccount: account]
        let status = SecItemDelete(query as CFDictionary)
        return status == errSecSuccess || status == errSecItemNotFound
    }
}
