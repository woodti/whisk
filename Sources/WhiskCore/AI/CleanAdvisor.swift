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
    public var client: any ChatBackend
    public var home: URL

    public init(client: any ChatBackend, home: URL = FileManager.default.homeDirectoryForCurrentUser) {
        self.client = client
        self.home = home
    }

    static let systemPrompt = """
    你是 macOS 存储清理专家，熟悉 macOS 目录结构、常见应用、开发工具链和它们的缓存。
    用户在用一款叫「轻扫」的 Mac 清理工具。回答使用简体中文，简洁、具体、可操作。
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

    /// 扫描后的自动解读：按体积取前 maxItems 项，已解读过的直接用缓存，其余分批交给 AI。
    /// 返回所有条目的建议；cache 会被更新，由调用方保存。
    public func review(items: [CleanItem], cache: inout AINoteCache, maxItems: Int = 120, now: Date = .now) async throws -> AIAdvice {
        // 废纸篓里的东西本来就是用户扔掉的，AI 说不出更多，不浪费调用
        let considered = Array(items.filter { !$0.requiresPermanentDelete }.sorted { $0.size > $1.size }.prefix(maxItems))
        var recs: [AIRecommendation] = []
        var missing: [CleanItem] = []
        for item in considered {
            if let hit = cache.lookup(item.path, now: now) { recs.append(hit) } else { missing.append(item) }
        }
        let batchSize = max(1, client.preferredBatchSize)
        let batches = stride(from: 0, to: missing.count, by: batchSize).map { Array(missing[$0..<min($0 + batchSize, missing.count)]) }
        var summaries: [String] = []
        // 云端并发三批，本机模型一批一批来
        let parallel = client.isRemote ? 3 : 1
        for group in stride(from: 0, to: batches.count, by: parallel).map({ Array(batches[$0..<min($0 + parallel, batches.count)]) }) {
            let results = try await withThrowingTaskGroup(of: AIAdvice.self) { g in
                for batch in group { g.addTask { try await self.advise(items: batch) } }
                var out: [AIAdvice] = []
                for try await r in g { out.append(r) }
                return out
            }
            for r in results {
                summaries.append(r.summary)
                let known = Set(missing.map(\.path))
                let fresh = r.recommendations.filter { known.contains($0.path) }
                recs += fresh
                cache.store(fresh, now: now)
            }
        }
        cache.prune(now: now)
        // 只调用了一次、且没有用缓存时，AI 自己的总结最贴切；否则按结果本地汇总
        let summary = (summaries.count == 1 && missing.count == considered.count)
            ? summaries[0]
            : Self.localSummary(recs, items: considered)
        return AIAdvice(summary: summary, recommendations: recs)
    }

    /// 多批结果的本地汇总。「可清理」只算能自动勾选的（规则判为安全的），和底部的已选体积对得上。
    static func localSummary(_ recs: [AIRecommendation], items: [CleanItem]) -> String {
        let byPath = Dictionary(items.map { ($0.path, $0) }, uniquingKeysWith: { a, _ in a })
        let clean = recs.compactMap { r in r.action == .clean ? byPath[r.path] : nil }
        let safe = clean.filter { $0.risk == .safe }.sorted { $0.size > $1.size }
        let caution = clean.filter { $0.risk != .safe }
        let keep = recs.filter { $0.action != .clean }
        var s = "AI 看过 \(recs.count) 项，\(safe.count) 项可以放心清理，共 \(ByteFormat.string(safe.reduce(0) { $0 + $1.size }))"
        if !safe.isEmpty { s += "，最大的是 " + safe.prefix(3).map(\.name).joined(separator: "、") }
        s += "。"
        if !caution.isEmpty { s += "\(caution.count) 项也能删，但规则标了「需确认」，要你自己勾选。" }
        if !keep.isEmpty { s += "\(keep.count) 项建议保留或自己确认，已取消勾选。" }
        return s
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

    /// 把建议变成选择补丁；只作用于扫描结果里真实存在的条目。
    /// 安全底线：AI 只能让清理更保守。规则标成「需确认」的条目（比如废纸篓），AI 说能删也不会自动勾上。
    public static func patch(from advice: AIAdvice, items: [CleanItem]) -> SelectionPatch {
        let byPath = Dictionary(items.map { ($0.path, $0) }, uniquingKeysWith: { a, _ in a })
        var select = Set<String>(), deselect = Set<String>()
        for r in advice.recommendations {
            guard let item = byPath[r.path] else { continue }
            switch r.action {
            case .clean where item.risk == .safe && !item.requiresPermanentDelete: select.insert(r.path)
            case .clean: break
            case .keep, .review: deselect.insert(r.path)
            }
        }
        return SelectionPatch(select: select, deselect: deselect)
    }
}
