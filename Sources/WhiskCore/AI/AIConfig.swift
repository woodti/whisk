import Foundation

/// 解析 .env 文件：支持 export 前缀、引号和注释。
public enum EnvFile {
    public static func parse(_ text: String) -> [String: String] {
        var result: [String: String] = [:]
        for raw in text.split(whereSeparator: \.isNewline) {
            var line = raw.trimmingCharacters(in: .whitespaces)
            guard !line.isEmpty, !line.hasPrefix("#") else { continue }
            if line.hasPrefix("export ") { line = String(line.dropFirst(7)).trimmingCharacters(in: .whitespaces) }
            guard let eq = line.firstIndex(of: "=") else { continue }
            let key = line[..<eq].trimmingCharacters(in: .whitespaces)
            var value = line[line.index(after: eq)...].trimmingCharacters(in: .whitespaces)
            if let q = value.first, q == "\"" || q == "'" {
                value.removeFirst()
                if let end = value.firstIndex(of: q) { value = String(value[..<end]) }
            } else if let hash = value.range(of: " #") {
                value = String(value[..<hash.lowerBound]).trimmingCharacters(in: .whitespaces)
            }
            if !key.isEmpty { result[key] = value }
        }
        return result
    }

    /// 在 .env 文本里设置一个变量：已有就替换那一行，没有就追加。其余内容原样保留。
    public static func upsert(_ text: String, key: String, value: String) -> String {
        let line = "\(key)=\(value)"
        var lines = text.components(separatedBy: "\n")
        if lines.last == "" { lines.removeLast() }
        var found = false
        for i in lines.indices {
            var t = lines[i].trimmingCharacters(in: .whitespaces)
            if t.hasPrefix("export ") { t = String(t.dropFirst(7)).trimmingCharacters(in: .whitespaces) }
            if let eq = t.firstIndex(of: "="), t[..<eq].trimmingCharacters(in: .whitespaces) == key {
                lines[i] = line
                found = true
            }
        }
        if !found { lines.append(line) }
        return lines.joined(separator: "\n") + "\n"
    }

    /// 把变量写进 ~/.env（原子写入，权限 600，只有当前用户可读）
    public static func write(key: String, value: String, home: URL = FileManager.default.homeDirectoryForCurrentUser) throws {
        let url = home.appendingPathComponent(".env")
        let old = (try? String(contentsOf: url, encoding: .utf8)) ?? ""
        try Data(upsert(old, key: key, value: value).utf8).write(to: url, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }

    /// 合并环境：进程环境变量 < ~/.env < ./.env（越靠后优先级越高）
    public static func load(home: URL = FileManager.default.homeDirectoryForCurrentUser,
                            currentDirectory: String = FileManager.default.currentDirectoryPath,
                            processEnvironment: [String: String] = ProcessInfo.processInfo.environment) -> [String: String] {
        var env = processEnvironment
        for path in [home.path + "/.env", currentDirectory + "/.env"] {
            if let text = try? String(contentsOfFile: path, encoding: .utf8) {
                env.merge(parse(text)) { _, new in new }
            }
        }
        return env
    }
}

/// OpenAI 兼容接口的配置。
public struct AIConfig: Sendable, Equatable {
    public var baseURL: String
    public var apiKey: String
    public var model: String
    /// 密钥来自哪个变量（用于界面提示，不含密钥本身）
    public var source: String

    public init(baseURL: String, apiKey: String, model: String, source: String) {
        self.baseURL = baseURL
        self.apiKey = apiKey
        self.model = model
        self.source = source
    }

    public static let deepSeekBaseURL = "https://api.deepseek.com"
    public static let deepSeekDefaultModel = "deepseek-flash"

    /// 读取顺序：WHISK_AI_* → OPENAI_* → DEEPSEEK_*。
    /// 设置里的 baseURL / model 会覆盖 .env。
    public static func resolve(env: [String: String], baseURLOverride: String = "", modelOverride: String = "") -> AIConfig? {
        func v(_ k: String) -> String? {
            guard let s = env[k]?.trimmingCharacters(in: .whitespaces), !s.isEmpty else { return nil }
            return s
        }
        var config: AIConfig?
        if let key = v("WHISK_AI_KEY") {
            config = AIConfig(baseURL: v("WHISK_AI_BASE_URL") ?? v("OPENAI_BASE_URL") ?? deepSeekBaseURL,
                              apiKey: key, model: v("WHISK_AI_MODEL") ?? deepSeekDefaultModel, source: "WHISK_AI_KEY")
        } else if let key = v("OPENAI_API_KEY"), let base = v("OPENAI_BASE_URL") {
            config = AIConfig(baseURL: base, apiKey: key, model: v("OPENAI_MODEL") ?? "gpt-4o-mini", source: "OPENAI_API_KEY")
        } else if let name = ["DEEPSEEK_API", "DEEPSEEK_API_KEY", "DEEPSEEK_KEY"].first(where: { v($0) != nil }) {
            config = AIConfig(baseURL: v("DEEPSEEK_BASE_URL") ?? deepSeekBaseURL, apiKey: v(name)!,
                              model: v("DEEPSEEK_MODEL") ?? deepSeekDefaultModel, source: name)
        } else if let key = v("OPENAI_API_KEY") {
            config = AIConfig(baseURL: "https://api.openai.com/v1", apiKey: key, model: v("OPENAI_MODEL") ?? "gpt-4o-mini", source: "OPENAI_API_KEY")
        }
        let base = baseURLOverride.trimmingCharacters(in: .whitespaces)
        let model = modelOverride.trimmingCharacters(in: .whitespaces)
        if !base.isEmpty { config?.baseURL = base }
        if !model.isEmpty { config?.model = model }
        return config
    }

    public var chatCompletionsURL: URL? {
        var base = baseURL.trimmingCharacters(in: .whitespaces)
        while base.hasSuffix("/") { base.removeLast() }
        if base.hasSuffix("/chat/completions") { return URL(string: base) }
        return URL(string: base + "/chat/completions")
    }
}
