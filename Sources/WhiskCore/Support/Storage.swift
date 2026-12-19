import Foundation

/// 轻扫清理眼里的「个人目录」。平时就是当前用户的个人目录；
/// 设置环境变量 `WHISK_HOME` 可以换成别的目录，用来演示、截图或手动测试，不碰真实数据。
public enum UserHome {
    public static var override: URL? {
        guard let p = ProcessInfo.processInfo.environment["WHISK_HOME"], !p.isEmpty else { return nil }
        return URL(fileURLWithPath: (p as NSString).expandingTildeInPath, isDirectory: true).standardizedFileURL
    }
    public static var url: URL { override ?? FileManager.default.homeDirectoryForCurrentUser }
}

/// 应用数据目录：~/Library/Application Support/Whisk
public enum AppPaths {
    public static func supportDirectory(home: URL = UserHome.url) -> URL {
        home.appendingPathComponent("Library/Application Support/Whisk", isDirectory: true)
    }
    public static func historyFile(home: URL = UserHome.url) -> URL {
        supportDirectory(home: home).appendingPathComponent("history.json")
    }
    public static func settingsFile(home: URL = UserHome.url) -> URL {
        supportDirectory(home: home).appendingPathComponent("settings.json")
    }
    public static func aiNotesFile(home: URL = UserHome.url) -> URL {
        supportDirectory(home: home).appendingPathComponent("ai-notes.json")
    }
    public static func trashReminderFile(home: URL = UserHome.url) -> URL {
        supportDirectory(home: home).appendingPathComponent("trash-reminder.json")
    }
    public static func userRulesFile(home: URL = UserHome.url) -> URL {
        supportDirectory(home: home).appendingPathComponent("rules.json")
    }
}

public enum JSONStore {
    public static var encoder: JSONEncoder {
        let e = JSONEncoder()
        e.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        e.dateEncodingStrategy = .iso8601
        return e
    }
    public static var decoder: JSONDecoder {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .iso8601
        return d
    }

    public static func load<T: Decodable>(_ type: T.Type, from url: URL) -> T? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        return try? decoder.decode(type, from: data)
    }

    /// 原子写入
    public static func save<T: Encodable>(_ value: T, to url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try encoder.encode(value).write(to: url, options: .atomic)
    }
}

/// 清理历史，最多保留 200 条。
public struct HistoryFile: Codable, Sendable {
    public var schemaVersion: Int = 1
    public var records: [CleanRecord] = []
    public init(records: [CleanRecord] = []) { self.records = records }
}

public struct HistoryStore: Sendable {
    public var url: URL
    public init(url: URL = AppPaths.historyFile()) { self.url = url }

    /// 读-改-写要串行：界面、定时任务可能同时写历史
    private static let lock = NSLock()

    public func load() -> [CleanRecord] {
        var records = JSONStore.load(HistoryFile.self, from: url)?.records ?? []
        // 记录按时间倒序；旧版本没有 purged 字段，读的时候按后来的清理补上。
        // 从新到旧走一遍，边走边累积「后来动过的路径」，记录再多也是线性的。
        var touched = Set<String>()
        for i in records.indices {
            records[i].markPurged(touched: touched)
            touched.formUnion(records[i].touchedPaths)
        }
        return records
    }

    public func append(_ record: CleanRecord) throws {
        guard !record.entries.isEmpty || !record.failures.isEmpty else { return }
        try Self.lock.withLock {
            var records = load()
            for i in records.indices { records[i].markPurged(by: record) }
            records.insert(record, at: 0)
            try JSONStore.save(HistoryFile(records: Array(records.prefix(200))), to: url)
        }
    }

    public func replace(_ record: CleanRecord) throws {
        try Self.lock.withLock {
            var records = load()
            if let i = records.firstIndex(where: { $0.id == record.id }) { records[i] = record }
            try JSONStore.save(HistoryFile(records: records), to: url)
        }
    }
}

public struct AppSettings: Codable, Sendable, Equatable {
    public static let currentSchemaVersion = 1

    public var schemaVersion: Int = Self.currentSchemaVersion
    public var cleanMode: CleanMode = .trash
    /// 白名单（支持 ~）
    public var excludedPaths: [String] = []
    public var largeFileThresholdMB: Int = 500
    /// 覆盖 .env 里的 AI 设置（密钥只从 .env 读取，不存这里）
    public var aiBaseURL: String = ""
    public var aiModel: String = ""
    public var aiEnabled: Bool = true
    /// AI 来源：自动 / 云端 / 本机模型 / Apple 智能
    public var aiProvider: AIProvider = .auto
    /// 本机 OpenAI 兼容接口（Ollama 默认 http://localhost:11434/v1）
    public var aiLocalBaseURL: String = ""
    public var aiLocalModel: String = ""
    /// 扫描完成后自动让 AI 解读每一项
    public var aiAutoReview: Bool = true
    public var showMenuBarExtra: Bool = true
    /// 废纸篓超过设定大小时提醒清空
    public var trashReminderEnabled: Bool = true
    public var trashReminderThresholdMB: Int = 1000
    public var metadata: [String: JSONValue] = [:]

    public init() {}

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = AppSettings()
        schemaVersion = try c.decodeIfPresent(Int.self, forKey: .schemaVersion) ?? 1
        cleanMode = try c.decodeIfPresent(CleanMode.self, forKey: .cleanMode) ?? d.cleanMode
        excludedPaths = try c.decodeIfPresent([String].self, forKey: .excludedPaths) ?? d.excludedPaths
        largeFileThresholdMB = try c.decodeIfPresent(Int.self, forKey: .largeFileThresholdMB) ?? d.largeFileThresholdMB
        aiBaseURL = try c.decodeIfPresent(String.self, forKey: .aiBaseURL) ?? ""
        aiModel = try c.decodeIfPresent(String.self, forKey: .aiModel) ?? ""
        aiEnabled = try c.decodeIfPresent(Bool.self, forKey: .aiEnabled) ?? true
        aiProvider = (try? c.decodeIfPresent(AIProvider.self, forKey: .aiProvider)) ?? .auto
        aiLocalBaseURL = try c.decodeIfPresent(String.self, forKey: .aiLocalBaseURL) ?? ""
        aiLocalModel = try c.decodeIfPresent(String.self, forKey: .aiLocalModel) ?? ""
        aiAutoReview = try c.decodeIfPresent(Bool.self, forKey: .aiAutoReview) ?? true
        showMenuBarExtra = try c.decodeIfPresent(Bool.self, forKey: .showMenuBarExtra) ?? true
        trashReminderEnabled = try c.decodeIfPresent(Bool.self, forKey: .trashReminderEnabled) ?? d.trashReminderEnabled
        trashReminderThresholdMB = try c.decodeIfPresent(Int.self, forKey: .trashReminderThresholdMB) ?? d.trashReminderThresholdMB
        metadata = try c.decodeIfPresent([String: JSONValue].self, forKey: .metadata) ?? [:]
    }

    public static func load(from url: URL = AppPaths.settingsFile()) -> AppSettings {
        JSONStore.load(AppSettings.self, from: url) ?? AppSettings()
    }

    public func save(to url: URL = AppPaths.settingsFile()) throws {
        try JSONStore.save(self, to: url)
    }
}
