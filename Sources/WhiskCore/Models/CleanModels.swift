import Foundation

/// 风险等级：决定默认是否勾选。
public enum RiskLevel: String, Codable, Sendable, CaseIterable {
    /// 删除后会自动重建，默认勾选
    case safe
    /// 可能含有用户数据或重建成本高，默认不勾选
    case caution

    public var title: String {
        switch self {
        case .safe: "可放心清理"
        case .caution: "建议确认"
        }
    }
}

public enum CleanCategory: String, Codable, Sendable, CaseIterable, Identifiable {
    case systemCache
    case logs
    case developer
    case browser
    case iosData
    case mail
    case installers
    case trash
    case appBundle
    case appLeftover
    case largeFile
    case projectArtifact
    case simulator
    /// 规则不认识、由 AI 找出来的
    case other

    public var id: String { rawValue }

    /// 出现在「智能扫描」里的分类
    public static let junkCategories: [CleanCategory] = [
        .systemCache, .logs, .developer, .browser, .iosData, .mail, .installers, .trash,
    ]

    /// 智能扫描结果里的全部分类
    public static let scanCategories: [CleanCategory] = junkCategories + [.simulator, .projectArtifact, .appLeftover, .largeFile, .other]

    public var title: String {
        switch self {
        case .systemCache: "应用缓存"
        case .logs: "日志与诊断报告"
        case .developer: "开发者垃圾"
        case .browser: "浏览器缓存"
        case .iosData: "iPhone 备份与固件"
        case .mail: "邮件附件"
        case .installers: "安装包"
        case .trash: "废纸篓"
        case .appBundle: "应用程序"
        case .appLeftover: "应用残留"
        case .largeFile: "大文件"
        case .projectArtifact: "项目依赖与构建产物"
        case .simulator: "iOS 模拟器"
        case .other: "其他"
        }
    }

    public var symbol: String {
        switch self {
        case .systemCache: "internaldrive"
        case .logs: "doc.text.magnifyingglass"
        case .developer: "hammer"
        case .browser: "safari"
        case .iosData: "iphone"
        case .mail: "paperclip"
        case .installers: "shippingbox"
        case .trash: "trash"
        case .appBundle: "app"
        case .appLeftover: "puzzlepiece.extension"
        case .largeFile: "doc.richtext"
        case .projectArtifact: "folder.badge.gearshape"
        case .simulator: "iphone"
        case .other: "questionmark.folder"
        }
    }

    public var summary: String {
        switch self {
        case .systemCache: "应用运行时生成的临时数据，删除后会按需重新生成。"
        case .logs: "应用日志和崩溃报告，一般只在排查问题时有用。"
        case .developer: "Xcode、模拟器和各种包管理器的缓存，可重新下载或重新构建。"
        case .browser: "网页缓存，不包含书签、密码和浏览记录。"
        case .iosData: "旧的 iPhone 备份和系统固件，删除前请确认不再需要。"
        case .mail: "邮件 App 下载过的附件副本，原邮件仍在服务器上。"
        case .installers: "下载文件夹里的 DMG、PKG 安装包，装完通常就没用了。"
        case .trash: "废纸篓里的文件，清空后无法恢复。"
        case .appBundle: "应用本体。"
        case .appLeftover: "已删除应用留下的配置、缓存和容器。"
        case .largeFile: "体积较大的文件。"
        case .projectArtifact: "node_modules、.build、target 等可重新生成的目录。"
        case .simulator: "模拟器设备的数据和系统镜像，清理后不能撤销。"
        case .other: "AI 判断可以清理的文件夹，请确认后再删。"
        }
    }
}

/// 一个可清理的条目（文件或文件夹）。
public struct CleanItem: Codable, Sendable, Identifiable, Hashable {
    public var path: String
    public var size: Int64
    public var category: CleanCategory
    public var risk: RiskLevel
    /// 产生这个条目的规则 ID 或模块名
    public var source: String
    public var isDirectory: Bool
    public var modified: Date?
    /// 废纸篓里的东西只能彻底删除
    public var requiresPermanentDelete: Bool
    /// 补充说明，例如「属于 Xcode」「90 天未修改」
    public var note: String?
    /// 比文件名更好懂的名字，例如「iPhone 17（iOS 27.0）」
    public var title: String?
    /// 正在使用它的应用的 Bundle ID，退出后才能清
    public var blockedBy: String?
    /// 模拟器的编号，交给 simctl 用
    public var reference: String?

    public var id: String { path }
    public var url: URL { URL(fileURLWithPath: path) }
    public var name: String { (path as NSString).lastPathComponent }

    public init(
        path: String, size: Int64, category: CleanCategory, risk: RiskLevel, source: String,
        isDirectory: Bool, modified: Date? = nil, requiresPermanentDelete: Bool = false, note: String? = nil
    ) {
        self.path = path
        self.size = size
        self.category = category
        self.risk = risk
        self.source = source
        self.isDirectory = isDirectory
        self.modified = modified
        self.requiresPermanentDelete = requiresPermanentDelete
        self.note = note
    }
}

/// 扫描时跳过的路径（通常是没有权限）。
public struct SkippedPath: Codable, Sendable, Hashable {
    public var path: String
    public var reason: String
    public init(path: String, reason: String) {
        self.path = path
        self.reason = reason
    }
}

/// 一次扫描的完整结果，可导出为 JSON。
public struct ScanReport: Codable, Sendable {
    public static let currentSchemaVersion = 1

    public var schemaVersion: Int
    public var createdAt: Date
    public var items: [CleanItem]
    /// 应用正在运行、暂时不能清的缓存
    public var blocked: [CleanItem] = []
    public var skipped: [SkippedPath]
    public var metadata: [String: JSONValue]

    public init(items: [CleanItem], skipped: [SkippedPath] = [], createdAt: Date = .now, metadata: [String: JSONValue] = [:]) {
        self.schemaVersion = Self.currentSchemaVersion
        self.createdAt = createdAt
        self.items = items
        self.skipped = skipped
        self.metadata = metadata
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        schemaVersion = try c.decodeIfPresent(Int.self, forKey: .schemaVersion) ?? 1
        createdAt = try c.decodeIfPresent(Date.self, forKey: .createdAt) ?? .now
        items = try c.decodeIfPresent([CleanItem].self, forKey: .items) ?? []
        blocked = try c.decodeIfPresent([CleanItem].self, forKey: .blocked) ?? []
        skipped = try c.decodeIfPresent([SkippedPath].self, forKey: .skipped) ?? []
        metadata = try c.decodeIfPresent([String: JSONValue].self, forKey: .metadata) ?? [:]
    }

    public var totalSize: Int64 { items.reduce(0) { $0 + $1.size } }

    public func items(in category: CleanCategory) -> [CleanItem] {
        items.filter { $0.category == category }
    }

    public func size(of category: CleanCategory) -> Int64 {
        items(in: category).reduce(0) { $0 + $1.size }
    }

    /// 默认勾选：safe 级别的全部条目
    public var defaultSelection: Set<String> {
        Set(items.filter { $0.risk == .safe }.map(\.path))
    }
}
