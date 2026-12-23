import Foundation
@testable import Blank

/// In-process fake of the OpenRouter API (URLProtocol), so text tests never touch the network.
final class MockOpenRouter: URLProtocol, @unchecked Sendable {
    enum Behavior: Sendable {
        /// Upper-cases the text to rewrite, keeping placeholders.
        case uppercase
        /// Returns the text unchanged.
        case echo
        /// Drops one placeholder in the answer.
        case dropPlaceholder
        /// HTTP error with this status.
        case http(Int)
        /// Network failure.
        case offline
        /// Returns the text with this suffix added to the end.
        case append(String)
        /// The model stopped at its length limit.
        case truncated
        /// HTTP 200 with an error of the provider inside, as OpenRouter does.
        case errorInBody(Int)
    }

    struct Call: Sendable {
        let path: String
        let model: String?
        let user: String?
        let system: String?
    }

    struct State: Sendable {
        /// Behaviors used in order for chat calls; the last one repeats.
        var chatBehaviors: [Behavior] = [.uppercase]
        var keyValid = true
        var delay: TimeInterval = 0
        var calls: [Call] = []
        var chatCount = 0
        var cost: Double = 0.001
    }

    private static let lock = NSLock()
    nonisolated(unsafe) private static var state = State()

    static func reset(_ configure: (inout State) -> Void = { _ in }) {
        lock.withLock {
            state = State()
            configure(&state)
        }
    }

    static var calls: [Call] { lock.withLock { state.calls } }
    static var chatCalls: [Call] { calls.filter { $0.path.hasSuffix("chat/completions") } }

    static func session() -> URLSession {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [MockOpenRouter.self]
        return URLSession(configuration: configuration)
    }

    static func client() -> OpenRouterClient {
        OpenRouterClient(baseURL: URL(string: "https://mock.openrouter.test/api/v1") ?? OpenRouterClient.defaultBase,
                         session: session(), retryDelays: [0.01, 0.02, 0.04])
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        let request = self.request
        let body = Self.body(of: request)
        let path = request.url?.path ?? ""
        let json = body.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
        let messages = json?["messages"] as? [[String: Any]]
        let user = messages?.first { ($0["role"] as? String) == "user" }?["content"] as? String
        let system = messages?.first { ($0["role"] as? String) == "system" }?["content"] as? String

        let (behavior, delay, keyValid, cost): (Behavior, TimeInterval, Bool, Double) = Self.lock.withLock {
            Self.state.calls.append(Call(path: path, model: json?["model"] as? String, user: user, system: system))
            var behavior = Behavior.echo
            if path.hasSuffix("chat/completions") {
                let index = min(Self.state.chatCount, Self.state.chatBehaviors.count - 1)
                behavior = Self.state.chatBehaviors[max(0, index)]
                Self.state.chatCount += 1
            }
            return (behavior, Self.state.delay, Self.state.keyValid, Self.state.cost)
        }

        let respond: @Sendable () -> Void = { [weak self] in
            guard let self else { return }
            if path.hasSuffix("models") {
                self.send(200, Self.modelsJSON)
            } else if path.hasSuffix("key") {
                self.send(keyValid ? 200 : 401, keyValid ? #"{"data":{"label":"test"}}"# : #"{"error":{"message":"bad key","code":401}}"#)
            } else {
                switch behavior {
                case .offline:
                    self.client?.urlProtocol(self, didFailWithError: URLError(.notConnectedToInternet))
                case let .http(code):
                    self.send(code, #"{"error":{"message":"mock error","code":\#(code)}}"#)
                case let .errorInBody(code):
                    self.send(200, #"{"error":{"message":"mock error","code":\#(code)}}"#)
                default:
                    let text = Self.textToRewrite(user ?? "")
                    var answer: String
                    switch behavior {
                    case .uppercase: answer = text.uppercased()
                    case .dropPlaceholder: answer = text.replacingOccurrences(of: #"⟦P\d+⟧"#, with: "", options: .regularExpression)
                    case let .append(suffix): answer = text + suffix
                    default: answer = text
                    }
                    answer = answer.replacingOccurrences(of: "⟦П", with: "⟦P") // uppercase of Latin P stays P
                    var finish = "stop"
                    if case .truncated = behavior { finish = "length" }
                    let content = (try? JSONSerialization.data(withJSONObject: [
                        "choices": [["message": ["role": "assistant", "content": answer], "finish_reason": finish]],
                        "usage": ["prompt_tokens": 100, "completion_tokens": 100, "cost": cost],
                    ])) ?? Data()
                    self.send(200, String(decoding: content, as: UTF8.self))
                }
            }
        }
        if delay > 0 {
            DispatchQueue.global().asyncAfter(deadline: .now() + delay, execute: respond)
        } else {
            respond()
        }
    }

    private func send(_ status: Int, _ body: String) {
        guard let url = request.url,
              let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: "HTTP/1.1", headerFields: ["Content-Type": "application/json"]) else { return }
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(body.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }

    private static func body(of request: URLRequest) -> Data? {
        if let body = request.httpBody { return body }
        guard let stream = request.httpBodyStream else { return nil }
        stream.open()
        defer { stream.close() }
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 65_536)
        while stream.hasBytesAvailable {
            let read = stream.read(&buffer, maxLength: buffer.count)
            if read <= 0 { break }
            data.append(buffer, count: read)
        }
        return data
    }

    static func textToRewrite(_ user: String) -> String {
        guard let range = user.range(of: "Text to rewrite:\n\n") else { return user }
        return String(user[range.upperBound...])
    }

    static let modelsJSON = """
    {"data":[{"id":"test/model-a","name":"Test Model A","context_length":128000,"pricing":{"prompt":"0.000001","completion":"0.000002"}},
             {"id":"test/model-b","name":"Test Model B","context_length":64000,"pricing":{"prompt":"0.000003","completion":"0.000004"}}]}
    """
}
