import Foundation
#if canImport(FoundationModels)
import FoundationModels
#endif

/// 任何能对话的模型：云端 / 本机 OpenAI 兼容接口，或苹果本机模型。
public protocol ChatBackend: Sendable {
    /// 界面上显示的名字，例如「DeepSeek · deepseek-flash」
    var displayName: String { get }
    /// 是否会把数据发到本机以外
    var isRemote: Bool { get }
    /// 一次审阅多少条比较合适（本机小模型上下文短）
    var preferredBatchSize: Int { get }
    func complete(_ messages: [ChatMessage], json: Bool) async throws -> String
    func stream(_ messages: [ChatMessage]) -> AsyncThrowingStream<String, Error>
}

/// AI 来源。存进设置里，用字符串原始值，以后加新来源不影响旧数据。
public enum AIProvider: String, Codable, Sendable, CaseIterable {
    /// 有云端密钥用云端，否则苹果本机模型可用就用它
    case auto
    /// DeepSeek 或其他 OpenAI 兼容的云端接口，密钥在 .env
    case cloud
    /// Ollama、LM Studio 等本机 OpenAI 兼容接口，不需要密钥
    case local
    /// 苹果 Foundation Models（Apple 智能）
    case apple

    public var title: String {
        switch self {
        case .auto: "自动"
        case .cloud: "云端（DeepSeek 等）"
        case .local: "本机模型（Ollama、LM Studio）"
        case .apple: "Apple 智能（本机）"
        }
    }

    public static let defaultLocalBaseURL = "http://localhost:11434/v1"

    /// 按设置挑选可用的模型。没有可用的就返回 nil。
    public static func resolve(settings: AppSettings, env: [String: String], appleAvailable: Bool) -> (any ChatBackend)? {
        guard settings.aiEnabled else { return nil }
        let cloud = { AIConfig.resolve(env: env, baseURLOverride: settings.aiBaseURL, modelOverride: settings.aiModel).map { ChatClient(config: $0) } }
        switch settings.aiProvider {
        case .auto:
            if let c = cloud() { return c }
            return appleAvailable ? AppleChatClient() : nil
        case .cloud:
            return cloud()
        case .local:
            let model = settings.aiLocalModel.trimmingCharacters(in: .whitespaces)
            guard !model.isEmpty else { return nil }
            let base = settings.aiLocalBaseURL.trimmingCharacters(in: .whitespaces)
            return ChatClient(config: AIConfig(baseURL: base.isEmpty ? defaultLocalBaseURL : base, apiKey: "", model: model, source: "本机模型"))
        case .apple:
            return appleAvailable ? AppleChatClient() : nil
        }
    }
}

extension ChatClient: ChatBackend {
    public var displayName: String {
        let host = URL(string: config.baseURL)?.host() ?? config.baseURL
        let vendor = host.contains("deepseek") ? "DeepSeek" : (isRemote ? host : "本机")
        return "\(vendor) · \(config.model)"
    }

    public var isRemote: Bool {
        guard let host = URL(string: config.baseURL)?.host()?.lowercased() else { return true }
        return !(host == "localhost" || host == "127.0.0.1" || host == "::1" || host.hasSuffix(".local"))
    }

    public var preferredBatchSize: Int { isRemote ? 60 : 20 }
}

/// 苹果 Foundation Models。只在 Apple 智能可用的设备上启用。
public struct AppleChatClient: ChatBackend {
    public init() {}

    public var displayName: String { "Apple 智能（本机）" }
    public var isRemote: Bool { false }
    public var preferredBatchSize: Int { 15 }

    /// 不可用时给出原因，用于设置页提示
    public static var availability: (available: Bool, reason: String?) {
        #if canImport(FoundationModels)
        switch SystemLanguageModel.default.availability {
        case .available: return (true, nil)
        case .unavailable(.deviceNotEligible): return (false, "这台 Mac 不支持 Apple 智能（国行设备目前也不可用）")
        case .unavailable(.appleIntelligenceNotEnabled): return (false, "请先在系统设置里打开 Apple 智能")
        case .unavailable(.modelNotReady): return (false, "Apple 智能模型还在下载")
        case .unavailable: return (false, "Apple 智能暂不可用")
        }
        #else
        return (false, "当前系统不支持 Apple 智能")
        #endif
    }

    static func split(_ messages: [ChatMessage]) -> (instructions: String, prompt: String) {
        let instructions = messages.filter { $0.role == "system" }.map(\.content).joined(separator: "\n\n")
        let prompt = messages.filter { $0.role != "system" }.map(\.content).joined(separator: "\n\n")
        return (instructions, prompt)
    }

    public func complete(_ messages: [ChatMessage], json: Bool) async throws -> String {
        #if canImport(FoundationModels)
        let (instructions, prompt) = Self.split(messages)
        let session = LanguageModelSession(instructions: instructions)
        return try await session.respond(to: prompt).content
        #else
        throw AIError.notConfigured
        #endif
    }

    public func stream(_ messages: [ChatMessage]) -> AsyncThrowingStream<String, Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                #if canImport(FoundationModels)
                do {
                    let (instructions, prompt) = Self.split(messages)
                    let session = LanguageModelSession(instructions: instructions)
                    // 苹果返回的是累计快照，这里换算成增量
                    var sent = ""
                    for try await snapshot in session.streamResponse(to: prompt) {
                        let full = snapshot.content
                        if full.hasPrefix(sent) {
                            continuation.yield(String(full.dropFirst(sent.count)))
                        } else {
                            continuation.yield(full)
                        }
                        sent = full
                    }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
                #else
                continuation.finish(throwing: AIError.notConfigured)
                #endif
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }
}
