import Foundation

/// 废纸篓里现在能清空的东西。白名单和受保护的不算在内，显示多大就删多大。
public struct TrashSnapshot: Sendable, Equatable {
    public var items: [CleanItem]
    public var size: Int64 { items.reduce(0) { $0 + $1.size } }

    public init(items: [CleanItem] = []) {
        self.items = items
    }
}

/// 个人目录的废纸篓（~/.Trash），读取需要「完全磁盘访问权限」
public enum TrashBin {
    public static func url(home: URL = UserHome.url) -> URL {
        home.appendingPathComponent(".Trash", isDirectory: true)
    }

    /// 放进或拿出东西时才会变，用来判断要不要重新统计
    public static func modified(home: URL = UserHome.url) -> Date? {
        (try? FileManager.default.attributesOfItem(atPath: url(home: home).path))?[.modificationDate] as? Date
    }

    /// 没有权限读取时返回 nil
    public static func snapshot(policy: SafetyPolicy = SafetyPolicy()) async -> TrashSnapshot? {
        let dir = url(home: policy.home).path
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: dir) else { return nil }
        let paths = names.filter { $0 != ".DS_Store" }.map { dir + "/" + $0 }
            .filter { (try? policy.check($0)) != nil }
        let sizes = await DiskUsage.allocatedSizes(ofPaths: paths, splitLarge: true)
        return TrashSnapshot(items: paths.map { path in
            let type = (try? FileManager.default.attributesOfItem(atPath: path))?[.type] as? FileAttributeType
            return CleanItem(path: path, size: sizes[path] ?? 0, category: .trash, risk: .caution, source: "trash",
                             isDirectory: type == .typeDirectory)
        })
    }
}

/// 什么时候提醒清空废纸篓。点过「暂不清理」就安静一阵，不反复弹。
public struct TrashReminder: Codable, Sendable, Equatable {
    public static let quietPeriod: TimeInterval = 7 * 24 * 3600

    public var schemaVersion = 1
    /// 上次点「暂不清理」时废纸篓有多大
    public var dismissedSize: Int64?
    public var dismissedAt: Date?
    public var metadata: [String: JSONValue] = [:]

    public init() {}

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        schemaVersion = try c.decodeIfPresent(Int.self, forKey: .schemaVersion) ?? 1
        dismissedSize = try c.decodeIfPresent(Int64.self, forKey: .dismissedSize)
        dismissedAt = try c.decodeIfPresent(Date.self, forKey: .dismissedAt)
        metadata = try c.decodeIfPresent([String: JSONValue].self, forKey: .metadata) ?? [:]
    }

    /// 没推迟过，到了阈值就提醒；推迟过的，要又多出一个阈值那么多，或者过了 7 天
    public func shouldRemind(size: Int64, threshold: Int64, now: Date = .now) -> Bool {
        guard size >= threshold else { return false }
        guard let dismissedSize, let dismissedAt else { return true }
        return size >= dismissedSize + threshold || now.timeIntervalSince(dismissedAt) >= Self.quietPeriod
    }

    public mutating func dismiss(size: Int64, now: Date = .now) {
        dismissedSize = size
        dismissedAt = now
    }

    /// 废纸篓清过、回到阈值以下，下次重新算起
    public mutating func reset() {
        dismissedSize = nil
        dismissedAt = nil
    }

    public static func load(from url: URL = AppPaths.trashReminderFile()) -> TrashReminder {
        JSONStore.load(TrashReminder.self, from: url) ?? TrashReminder()
    }

    public func save(to url: URL = AppPaths.trashReminderFile()) throws {
        try JSONStore.save(self, to: url)
    }
}
