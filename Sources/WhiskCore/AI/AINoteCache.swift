import Foundation

/// AI 对每个路径的解读缓存，避免每次扫描都重新问一遍。
/// 存在 ~/Library/Application Support/Whisk/ai-notes.json，只有路径、建议和理由，不含文件内容。
public struct AINoteCache: Codable, Sendable, Equatable {
    public static let currentSchemaVersion = 1
    /// 解读多久后过期
    public static let ttl: TimeInterval = 30 * 24 * 3600
    /// 最多保留多少条
    public static let capacity = 2000

    public struct Entry: Codable, Sendable, Equatable {
        public var action: AIRecommendation.Action
        public var reason: String
        public var date: Date
    }

    public var schemaVersion: Int = Self.currentSchemaVersion
    public var entries: [String: Entry] = [:]
    public var metadata: [String: JSONValue] = [:]

    public init() {}

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        schemaVersion = try c.decodeIfPresent(Int.self, forKey: .schemaVersion) ?? 1
        entries = try c.decodeIfPresent([String: Entry].self, forKey: .entries) ?? [:]
        metadata = try c.decodeIfPresent([String: JSONValue].self, forKey: .metadata) ?? [:]
    }

    public func lookup(_ path: String, now: Date = .now) -> AIRecommendation? {
        guard let e = entries[path], now.timeIntervalSince(e.date) < Self.ttl else { return nil }
        return AIRecommendation(path: path, action: e.action, reason: e.reason)
    }

    public mutating func store(_ recs: [AIRecommendation], now: Date = .now) {
        for r in recs { entries[r.path] = Entry(action: r.action, reason: r.reason, date: now) }
    }

    /// 删掉过期的，超出容量时丢掉最旧的
    public mutating func prune(now: Date = .now) {
        entries = entries.filter { now.timeIntervalSince($0.value.date) < Self.ttl }
        if entries.count > Self.capacity {
            let keep = entries.sorted { $0.value.date > $1.value.date }.prefix(Self.capacity)
            entries = Dictionary(uniqueKeysWithValues: keep.map { ($0.key, $0.value) })
        }
    }

    public static func load(from url: URL = AppPaths.aiNotesFile()) -> AINoteCache {
        JSONStore.load(AINoteCache.self, from: url) ?? AINoteCache()
    }

    public func save(to url: URL = AppPaths.aiNotesFile()) throws {
        try JSONStore.save(self, to: url)
    }
}
