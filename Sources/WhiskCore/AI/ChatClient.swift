import Foundation

public struct ChatMessage: Codable, Sendable, Hashable {
    public var role: String
    public var content: String
    public init(role: String, content: String) {
        self.role = role
        self.content = content
    }
    public static func system(_ s: String) -> ChatMessage { .init(role: "system", content: s) }
    public static func user(_ s: String) -> ChatMessage { .init(role: "user", content: s) }
}

public enum AIError: LocalizedError, Sendable {
    case notConfigured
    case badURL
    case http(Int, String)
    case badResponse(String)
    case timedOut

    /// 密钥被接口拒绝，重新输入密钥就能解决
    public var isUnauthorized: Bool {
        if case .http(401, _) = self { true } else { false }
    }

    public var errorDescription: String? {
        switch self {
        case .notConfigured: "还没有可用的 AI。请在设置的「AI」里粘贴 DeepSeek 密钥，或选择本机模型。"
        case .badURL: "AI 接口地址不正确"
        case .http(401, _): "密钥不对或已经失效，请重新输入。"
        case .http(402, _): "账户余额不足，充值后再试。"
        case .http(let code, let body): "AI 接口返回 \(code)：\(body.prefix(200))"
        case .timedOut: "AI 太久没有回应，可能服务繁忙或模型较慢。"
        case .badResponse(let s): "无法解析 AI 返回：\(s.prefix(200))"
        }
    }
}

/// OpenAI 兼容的 Chat Completions 客户端，支持流式输出。
public struct ChatClient: Sendable {
    public var config: AIConfig
    public var session: URLSession

    public init(config: AIConfig, session: URLSession = .shared) {
        self.config = config
        self.session = session
    }

    struct Body: Encodable {
        var model: String
        var messages: [ChatMessage]
        var stream: Bool
        var temperature: Double
        var response_format: [String: String]?
    }

    func request(_ messages: [ChatMessage], stream: Bool, json: Bool) throws -> URLRequest {
        guard let url = config.chatCompletionsURL else { throw AIError.badURL }
        var req = URLRequest(url: url, timeoutInterval: 120)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        // 本机模型（Ollama、LM Studio）不需要密钥
        if !config.apiKey.isEmpty { req.setValue("Bearer \(config.apiKey)", forHTTPHeaderField: "Authorization") }
        req.httpBody = try JSONEncoder().encode(Body(
            model: config.model, messages: messages, stream: stream, temperature: 0.3,
            response_format: json ? ["type": "json_object"] : nil))
        return req
    }

    public func complete(_ messages: [ChatMessage], json: Bool = false) async throws -> String {
        let (data, response) = try await session.data(for: request(messages, stream: false, json: json))
        let code = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard code == 200 else { throw AIError.http(code, String(decoding: data, as: UTF8.self)) }
        struct R: Decodable {
            struct C: Decodable { struct M: Decodable { var content: String? }; var message: M }
            var choices: [C]
        }
        guard let text = (try? JSONDecoder().decode(R.self, from: data))?.choices.first?.message.content else {
            throw AIError.badResponse(String(decoding: data, as: UTF8.self))
        }
        return text
    }

    /// 列出接口上的模型（GET /models），用于本机模型的下拉选择
    public func listModels() async throws -> [String] {
        guard let chat = config.chatCompletionsURL else { throw AIError.badURL }
        let url = chat.deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("models")
        var req = URLRequest(url: url, timeoutInterval: 10)
        if !config.apiKey.isEmpty { req.setValue("Bearer \(config.apiKey)", forHTTPHeaderField: "Authorization") }
        let (data, response) = try await session.data(for: req)
        let code = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard code == 200 else { throw AIError.http(code, String(decoding: data, as: UTF8.self)) }
        return try Self.parseModels(data)
    }

    static func parseModels(_ data: Data) throws -> [String] {
        struct R: Decodable { struct M: Decodable { var id: String }; var data: [M] }
        guard let r = try? JSONDecoder().decode(R.self, from: data) else {
            throw AIError.badResponse(String(decoding: data, as: UTF8.self))
        }
        return r.data.map(\.id).sorted()
    }

    /// 逐段返回增量文本
    public func stream(_ messages: [ChatMessage]) -> AsyncThrowingStream<String, Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    let (bytes, response) = try await session.bytes(for: request(messages, stream: true, json: false))
                    let code = (response as? HTTPURLResponse)?.statusCode ?? 0
                    guard code == 200 else {
                        var body = ""
                        for try await line in bytes.lines { body += line; if body.count > 500 { break } }
                        throw AIError.http(code, body)
                    }
                    for try await line in bytes.lines {
                        if let delta = Self.parseSSELine(line) { continuation.yield(delta) }
                        if line == "data: [DONE]" { break }
                    }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    static func parseSSELine(_ line: String) -> String? {
        guard line.hasPrefix("data:") else { return nil }
        let payload = line.dropFirst(5).trimmingCharacters(in: .whitespaces)
        guard payload != "[DONE]", let data = payload.data(using: .utf8) else { return nil }
        struct Chunk: Decodable {
            struct C: Decodable { struct D: Decodable { var content: String? }; var delta: D }
            var choices: [C]
        }
        guard let chunk = try? JSONDecoder().decode(Chunk.self, from: data),
              let text = chunk.choices.first?.delta.content, !text.isEmpty else { return nil }
        return text
    }
}
