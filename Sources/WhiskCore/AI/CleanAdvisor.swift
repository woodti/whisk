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
    /// 还有多少项没有读到（出错、超时或被停止），nil 表示都读完了
    public var unfinished: Int?
    /// 没读完的原因；用户自己停止时为 nil
    public var problem: String?

    public init(summary: String, recommendations: [AIRecommendation]) {
        self.summary = summary
        self.recommendations = recommendations
    }
}

/// 解读进度：目前读到的结果，和已读 / 总数
public struct AIReviewProgress: Sendable {
    public var recommendations: [AIRecommendation]
    public var done: Int
    public var total: Int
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
    /// 每一批最多等多久，nil 按云端 / 本机取默认值
    var deadline: Duration?

    public init(client: any ChatBackend, home: URL = UserHome.url, deadline: Duration? = nil) {
        self.client = client
        self.home = home
        self.deadline = deadline
    }

    static let systemPrompt = """
    你是 macOS 存储清理专家，熟悉 macOS 目录结构、常见应用、开发工具链和它们的缓存。
    用户在用一款叫「轻扫清理」的 Mac 清理工具。回答使用简体中文，简洁、具体、可操作。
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
    /// 每完成一批就通过 onProgress 给出目前的结果。某一批出错或超时不影响其他批；
    /// 中途取消时返回已经读完的部分。只有一条结果都没有时才抛错。
    /// cache 会被更新（出错和取消时也会），由调用方保存，下次只问剩下的。
    public func review(items: [CleanItem], cache: inout AINoteCache, maxItems: Int = 120, now: Date = .now,
                       onProgress: @Sendable (AIReviewProgress) async -> Void = { _ in }) async throws -> AIAdvice {
        // 废纸篓里的东西本来就是用户扔掉的，AI 说不出更多，不浪费调用
        let considered = Array(items.filter { !$0.requiresPermanentDelete }.sorted { $0.size > $1.size }.prefix(maxItems))
        var recs: [AIRecommendation] = []
        var missing: [CleanItem] = []
        for item in considered {
            if let hit = cache.lookup(item.path, now: now) { recs.append(hit) } else { missing.append(item) }
        }
        let batchSize = max(1, client.preferredBatchSize)
        let batches = stride(from: 0, to: missing.count, by: batchSize).map { Array(missing[$0..<min($0 + batchSize, missing.count)]) }
        // 云端同时问几批，本机模型一批一批来
        let parallel = client.isRemote ? 4 : 1
        let known = Set(missing.map(\.path))
        let cached = considered.count - missing.count
        // 已读数从读完的批次算出来，不另设计数变量：正式编译时单独的计数变量会被优化成一直不变
        var finished: [Int] = []
        var summaries: [String] = []
        var errors: [Error] = []
        if !recs.isEmpty, !missing.isEmpty { await onProgress(AIReviewProgress(recommendations: recs, done: cached, total: considered.count)) }

        await withTaskGroup(of: (Int, Result<AIAdvice, Error>).self) { group in
            var waiting = batches[...]
            for batch in waiting.prefix(parallel) {
                group.addTask { await self.adviseResult(items: batch) }
            }
            waiting = waiting.dropFirst(parallel)
            while let (count, result) = await group.next() {
                switch result {
                case .success(let r):
                    summaries.append(r.summary)
                    let fresh = r.recommendations.filter { known.contains($0.path) }
                    recs += fresh
                    cache.store(fresh, now: now)
                    finished.append(count)
                    await onProgress(AIReviewProgress(recommendations: recs, done: cached + finished.reduce(0, +), total: considered.count))
                case .failure(let error):
                    errors.append(error)
                }
                // 密钥不对、没有余额时后面的也不会成功；连续出错也不再继续耗着
                if !Task.isCancelled, errors.count < 2, !errors.contains(where: Self.isFatal), let batch = waiting.popFirst() {
                    group.addTask { await self.adviseResult(items: batch) }
                }
            }
        }
        cache.prune(now: now)
        if recs.isEmpty {
            try Task.checkCancellation()
            if let error = errors.first { throw error }
        }
        // 只调用了一次、且没有用缓存时，AI 自己的总结最贴切；否则按结果本地汇总
        let summary = (summaries.count == 1 && batches.count == 1 && missing.count == considered.count)
            ? summaries[0]
            : Self.localSummary(recs, items: considered)
        var advice = AIAdvice(summary: summary, recommendations: recs)
        let unfinished = missing.count - finished.reduce(0, +)
        if unfinished > 0 {
            advice.unfinished = unfinished
            if !Task.isCancelled { advice.problem = errors.first?.localizedDescription }
        }
        return advice
    }

    static func isFatal(_ error: Error) -> Bool {
        if case .http(let code, _)? = error as? AIError { [401, 402, 403].contains(code) } else { false }
    }

    private func adviseResult(items: [CleanItem]) async -> (Int, Result<AIAdvice, Error>) {
        do { return (items.count, .success(try await adviseWithDeadline(items: items))) } catch { return (items.count, .failure(error)) }
    }

    /// 服务繁忙时接口会一直发空行保持连接，网络层的超时不会触发，所以自己限时。
    func adviseWithDeadline(items: [CleanItem]) async throws -> AIAdvice {
        let limit = deadline ?? (client.isRemote ? .seconds(60) : .seconds(180))
        return try await withThrowingTaskGroup(of: AIAdvice.self) { group in
            group.addTask { try await self.advise(items: items) }
            group.addTask {
                try await Task.sleep(for: limit)
                throw AIError.timedOut
            }
            defer { group.cancelAll() }
            return try await group.next()!
        }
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
