import Foundation

/// 一条清理规则的目标位置。
public struct RuleTarget: Codable, Sendable, Hashable {
    public enum Mode: String, Codable, Sendable {
        /// 目录下的每一个子项各算一个条目
        case children
        /// 路径本身算一个条目
        case itself
    }

    public var path: String
    public var mode: Mode
    /// 仅 children 模式：按文件名匹配（fnmatch，忽略大小写）
    public var pattern: String?

    public init(_ path: String, _ mode: Mode = .children, pattern: String? = nil) {
        self.path = path
        self.mode = mode
        self.pattern = pattern
    }
}

/// 清理规则。规则是纯数据，可以用 JSON 扩展（见 docs/RULES.md）。
public struct CleanRule: Codable, Sendable, Identifiable, Hashable {
    public var id: String
    public var category: CleanCategory
    public var title: String
    public var detail: String
    public var risk: RiskLevel
    public var targets: [RuleTarget]
    /// 只清理超过这么多天未修改的条目
    public var minAgeDays: Int?
    /// 跳过这些子项名（fnmatch）
    public var excludes: [String]
    /// 这些应用运行时跳过（例如浏览器缓存）
    public var appBundleIDs: [String]
    public var requiresPermanentDelete: Bool

    /// 按 ~/Library/Caches 的子目录逐个列出时，目录名就是应用的 Bundle ID，
    /// 对应应用在运行就跳过。
    var skipsRunningAppCaches: Bool {
        targets.contains { $0.mode == .children && $0.pattern == nil && $0.path == "~/Library/Caches" }
    }

    public init(
        id: String, category: CleanCategory, title: String, detail: String, risk: RiskLevel = .safe,
        targets: [RuleTarget], minAgeDays: Int? = nil, excludes: [String] = [], appBundleIDs: [String] = [],
        requiresPermanentDelete: Bool = false
    ) {
        self.id = id
        self.category = category
        self.title = title
        self.detail = detail
        self.risk = risk
        self.targets = targets
        self.minAgeDays = minAgeDays
        self.excludes = excludes
        self.appBundleIDs = appBundleIDs
        self.requiresPermanentDelete = requiresPermanentDelete
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        category = try c.decode(CleanCategory.self, forKey: .category)
        title = try c.decode(String.self, forKey: .title)
        detail = try c.decodeIfPresent(String.self, forKey: .detail) ?? ""
        risk = try c.decodeIfPresent(RiskLevel.self, forKey: .risk) ?? .caution
        targets = try c.decode([RuleTarget].self, forKey: .targets)
        minAgeDays = try c.decodeIfPresent(Int.self, forKey: .minAgeDays)
        excludes = try c.decodeIfPresent([String].self, forKey: .excludes) ?? []
        appBundleIDs = try c.decodeIfPresent([String].self, forKey: .appBundleIDs) ?? []
        requiresPermanentDelete = try c.decodeIfPresent(Bool.self, forKey: .requiresPermanentDelete) ?? false
    }
}

/// 用户自定义规则文件格式
public struct RuleFile: Codable, Sendable {
    public var schemaVersion: Int
    public var rules: [CleanRule]
    public init(rules: [CleanRule]) {
        self.schemaVersion = 1
        self.rules = rules
    }
}
