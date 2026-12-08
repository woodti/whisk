import Foundation

/// AI 给出的一条建议。
public struct AIRecommendation: Codable, Sendable, Hashable {
    public enum Action: String, Codable, Sendable {
        case clean, keep, review
    }
    public var path: String
    public var action: Action
    public var reason: String
}

public struct AIAdvice: Codable, Sendable {
    public var summary: String
    public var recommendations: [AIRecommendation]
}

/// 选择补丁：AI 的建议以补丁形式作用在勾选状态上，可以整体撤销。
public struct SelectionPatch: Sendable, Equatable {
    public var select: Set<String>
    public var deselect: Set<String>

    public func apply(to selection: Set<String>) -> Set<String> {
        selection.subtracting(deselect).union(select)
    }
}

/// AI 清理顾问。只发送路径（个人目录替换为 ~）、大小和日期，从不发送文件内容。
public struct CleanAdvisor: Sendable {
    public var client: ChatClient
    public var home: URL

    public init(client: ChatClient, home: URL = FileManager.default.homeDirectoryForCurrentUser) {
        self.client = client
        self.home = home
    }

    static let systemPrompt = """
    你是 macOS 存储清理专家，熟悉 macOS 目录结构、常见应用、开发工具链和它们的缓存。
    用户在用一款叫「净空」的 Mac 清理工具。回答使用简体中文，简洁、具体、可操作。
    判断原则：宁可保守。包含用户文档、聊天记录、照片、密钥、数据库、虚拟机、未同步数据的，一律不建议删除。
    """

    /// 解释一个路径是什么、能不能删
    public func explainMessages(path: String, size: Int64?, isDirectory: Bool, modified: Date?, children: [String] = []) -> [ChatMessage] {
        var lines = ["路径：\(PathTools.abbreviate(path, home: home))", "类型：\(isDirectory ? "文件夹" : "文件")"]
        if let size { lines.append("大小：\(ByteFormat.string(size))") }
        if let modified { lines.append("最后修改：\(modified.formatted(date: .numeric, time: .omitted))") }
        if !children.isEmpty { lines.append("部分内容：\(children.prefix(20).joined(separator: "、"))") }
        let ask = """
        \(lines.joined(separator: "\n"))

        请用下面的格式回答（Markdown，总共不超过 200 字）：
        **这是什么**：属于哪个应用或系统组件、做什么用。
        **能删吗**：可以删 / 谨慎 / 不要删，并说明理由。
        **删了会怎样**：会不会自动重建、会丢什么。
        **更好的做法**：如有官方清理命令或设置，给出来。
        """
        return [.system(Self.systemPrompt), .user(ask)]
    }

    public func explain(path: String, size: Int64?, isDirectory: Bool, modified: Date?) -> AsyncThrowingStream<String, Error> {
        let children = isDirectory ? ((try? FileManager.default.contentsOfDirectory(atPath: path)) ?? []).sorted() : []
        return client.stream(explainMessages(path: path, size: size, isDirectory: isDirectory, modified: modified, children: children))
    }

    /// 让 AI 审一遍扫描结果，返回结构化建议
    public func adviseMessages(items: [CleanItem], limit: Int = 60) -> [ChatMessage] {
        let rows = items.sorted { $0.size > $1.size }.prefix(limit).map { item in
            "\(PathTools.abbreviate(item.path, home: home))\t\(ByteFormat.string(item.size))\t\(item.category.title)\t\(item.risk.rawValue)"
        }
        let ask = """
        下面是扫描出的可清理条目（路径、大小、分类、规则风险等级）：
        \(rows.joined(separator: "\n"))

        请逐条判断，输出 JSON：
        {"summary": "一两句话总结，告诉用户最值得清理的是什么", "recommendations": [{"path": "原样复制路径", "action": "clean|keep|review", "reason": "不超过 30 字"}]}
        clean = 建议清理；keep = 建议保留；review = 需要用户自己确认。只输出 JSON。
        """
        return [.system(Self.systemPrompt), .user(ask)]
    }

    public func advise(items: [CleanItem]) async throws -> AIAdvice {
        let text = try await client.complete(adviseMessages(items: items), json: true)
        return try Self.parseAdvice(text, home: home)
    }

    static func parseAdvice(_ text: String, home: URL) throws -> AIAdvice {
        var body = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if body.hasPrefix("```") {
            body = body.components(separatedBy: "\n").dropFirst().joined(separator: "\n")
            if let r = body.range(of: "```", options: .backwards) { body = String(body[..<r.lowerBound]) }
        }
        guard let data = body.data(using: .utf8), var advice = try? JSONDecoder().decode(AIAdvice.self, from: data) else {
            throw AIError.badResponse(text)
        }
        for i in advice.recommendations.indices {
            advice.recommendations[i].path = PathTools.expand(advice.recommendations[i].path, home: home)
        }
        return advice
    }

    /// 把建议变成选择补丁；只作用于扫描结果里真实存在的条目
    public static func patch(from advice: AIAdvice, items: [CleanItem]) -> SelectionPatch {
        let known = Set(items.map(\.path))
        var select = Set<String>(), deselect = Set<String>()
        for r in advice.recommendations where known.contains(r.path) {
            switch r.action {
            case .clean: select.insert(r.path)
            case .keep, .review: deselect.insert(r.path)
            }
        }
        return SelectionPatch(select: select, deselect: deselect)
    }
}
