import Foundation

public enum CleanMode: String, Codable, Sendable, CaseIterable {
    /// 移到废纸篓（默认，可撤销）
    case trash
    /// 直接删除
    case permanent

    public var title: String {
        switch self {
        case .trash: "移到废纸篓（可撤销）"
        case .permanent: "直接删除"
        }
    }
}

public struct CleanEntry: Codable, Sendable, Hashable {
    public var originalPath: String
    /// 移到废纸篓后的位置；直接删除时为 nil
    public var trashedPath: String?
    public var size: Int64
    public var category: CleanCategory
    public var restored: Bool
    /// 废纸篓里的这份后来被永久删除，或者同名位置被新文件占用，不能再撤销
    public var purged: Bool?

    public init(originalPath: String, trashedPath: String?, size: Int64, category: CleanCategory,
                restored: Bool = false, purged: Bool? = nil) {
        self.originalPath = originalPath
        self.trashedPath = trashedPath
        self.size = size
        self.category = category
        self.restored = restored
        self.purged = purged
    }

    /// 还在废纸篓、可以放回原处
    public var isUndoable: Bool { trashedPath != nil && !restored && purged != true }
}

public struct CleanFailure: Codable, Sendable, Hashable {
    public var path: String
    public var reason: String
}

/// 一次清理的记录，存进历史，用于撤销。
public struct CleanRecord: Codable, Sendable, Identifiable {
    public static let currentSchemaVersion = 1

    public var schemaVersion: Int
    public var id: UUID
    public var date: Date
    public var mode: CleanMode
    /// 来源：smart-scan / uninstall / large-files / cli / ai…
    public var origin: String
    public var entries: [CleanEntry]
    public var failures: [CleanFailure]
    public var metadata: [String: JSONValue]

    public init(id: UUID = UUID(), date: Date = .now, mode: CleanMode, origin: String, entries: [CleanEntry], failures: [CleanFailure], metadata: [String: JSONValue] = [:]) {
        self.schemaVersion = Self.currentSchemaVersion
        self.id = id
        self.date = date
        self.mode = mode
        self.origin = origin
        self.entries = entries
        self.failures = failures
        self.metadata = metadata
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        schemaVersion = try c.decodeIfPresent(Int.self, forKey: .schemaVersion) ?? 1
        id = try c.decode(UUID.self, forKey: .id)
        date = try c.decode(Date.self, forKey: .date)
        mode = try c.decodeIfPresent(CleanMode.self, forKey: .mode) ?? .trash
        origin = try c.decodeIfPresent(String.self, forKey: .origin) ?? "unknown"
        entries = try c.decodeIfPresent([CleanEntry].self, forKey: .entries) ?? []
        failures = try c.decodeIfPresent([CleanFailure].self, forKey: .failures) ?? []
        metadata = try c.decodeIfPresent([String: JSONValue].self, forKey: .metadata) ?? [:]
    }

    public var freedBytes: Int64 { entries.reduce(0) { $0 + $1.size } }
    /// 移进了废纸篓、还占着空间的部分
    public var trashedBytes: Int64 { entries.filter(\.isUndoable).reduce(0) { $0 + $1.size } }
    public var canUndo: Bool { entries.contains(where: \.isUndoable) }

    /// 至少有一项还能放回原处。找到一个就停，不用逐个查盘。
    public func canRestore(exists: (String) -> Bool = { FileManager.default.fileExists(atPath: $0) }) -> Bool {
        entries.contains { e in e.isUndoable && e.trashedPath.map(exists) == true }
    }

    /// 还能放回原处的条目数：废纸篓清空后，记录里的文件就找不到了
    public func undoableCount(exists: (String) -> Bool = { FileManager.default.fileExists(atPath: $0) }) -> Int {
        entries.filter { e in e.isUndoable && e.trashedPath.map(exists) == true }.count
    }
}

public struct Cleaner: Sendable {
    public typealias Trasher = @Sendable (URL) throws -> URL?

    public var policy: SafetyPolicy
    public var trasher: Trasher
    /// 清理模拟器：清空设备，或删除系统镜像
    var simulator: @Sendable (CleanItem) throws -> Void = SimulatorControl.remove

    public static let fileManagerTrasher: Trasher = { url in
        // 演示目录（WHISK_HOME）里的东西放进演示目录自己的 .Trash，不混进真实的废纸篓
        if let demo = UserHome.override {
            let trash = demo.appendingPathComponent(".Trash", isDirectory: true)
            try FileManager.default.createDirectory(at: trash, withIntermediateDirectories: true)
            var dest = trash.appendingPathComponent(url.lastPathComponent)
            var n = 2
            while FileManager.default.fileExists(atPath: dest.path) {
                dest = trash.appendingPathComponent("\(url.deletingPathExtension().lastPathComponent) \(n)")
                    .appendingPathExtension(url.pathExtension)
                n += 1
            }
            try FileManager.default.moveItem(at: url, to: dest)
            return dest
        }
        var result: NSURL?
        try FileManager.default.trashItem(at: url, resultingItemURL: &result)
        return result as URL?
    }

    public init(policy: SafetyPolicy = SafetyPolicy(), trasher: @escaping Trasher = Cleaner.fileManagerTrasher) {
        self.policy = policy
        self.trasher = trasher
    }

    public func clean(_ items: [CleanItem], mode: CleanMode, origin: String) -> CleanRecord {
        var entries: [CleanEntry] = []
        var failures: [CleanFailure] = []
        let fm = FileManager.default
        // 先删深层路径，避免父目录先被移走导致子路径失效
        for item in items.sorted(by: { $0.path.count > $1.path.count }) {
            do {
                if item.category == .simulator {
                    // 系统镜像不在个人目录里，由 simctl 按编号删除；设备照常检查白名单和路径
                    if item.source != SimulatorFinder.runtimeSource { try policy.check(item.path) }
                    try simulator(item)
                    entries.append(CleanEntry(originalPath: item.path, trashedPath: nil, size: item.size, category: item.category))
                    continue
                }
                try policy.check(item.path)
                if mode == .permanent || item.requiresPermanentDelete {
                    try fm.removeItem(atPath: item.path)
                    entries.append(CleanEntry(originalPath: item.path, trashedPath: nil, size: item.size, category: item.category))
                } else {
                    let trashed = try trasher(item.url)
                    entries.append(CleanEntry(originalPath: item.path, trashedPath: trashed?.path, size: item.size, category: item.category))
                }
            } catch let v as SafetyPolicy.Violation {
                failures.append(CleanFailure(path: item.path, reason: v.description))
            } catch {
                failures.append(CleanFailure(path: item.path, reason: (error as NSError).localizedDescription))
            }
        }
        return CleanRecord(mode: mode, origin: origin, entries: entries, failures: failures)
    }

    /// 把一条记录里移到废纸篓的文件放回原处
    public static func undo(_ record: CleanRecord) -> (record: CleanRecord, failures: [CleanFailure]) {
        var record = record
        var failures: [CleanFailure] = []
        let fm = FileManager.default
        for i in record.entries.indices {
            let e = record.entries[i]
            guard !e.restored, let trashed = e.trashedPath else { continue }
            if e.purged == true {
                failures.append(CleanFailure(path: e.originalPath, reason: "废纸篓里的这份已被永久删除"))
                continue
            }
            do {
                guard fm.fileExists(atPath: trashed) else {
                    failures.append(CleanFailure(path: e.originalPath, reason: "废纸篓里已找不到（可能已清空）"))
                    continue
                }
                guard !fm.fileExists(atPath: e.originalPath) else {
                    failures.append(CleanFailure(path: e.originalPath, reason: "原位置已有同名文件（可能已重新生成）"))
                    continue
                }
                try fm.createDirectory(atPath: (e.originalPath as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
                try fm.moveItem(atPath: trashed, toPath: e.originalPath)
                record.entries[i].restored = true
            } catch {
                failures.append(CleanFailure(path: e.originalPath, reason: (error as NSError).localizedDescription))
            }
        }
        return (record, failures)
    }
}

extension CleanRecord {
    /// 新的一次清理会让旧记录里的一些条目失效：
    /// 从废纸篓永久删除了它们，或者同名位置放进了别的文件。
    public mutating func markPurged(by newer: CleanRecord) {
        markPurged(touched: newer.touchedPaths)
    }

    /// 这次清理动过的路径：原位置和废纸篓里的位置
    var touchedPaths: Set<String> {
        var paths = Set<String>(minimumCapacity: entries.count * 2)
        for e in entries {
            paths.insert(e.originalPath)
            if let t = e.trashedPath { paths.insert(t) }
        }
        return paths
    }

    mutating func markPurged(touched: Set<String>) {
        guard !touched.isEmpty else { return }
        for i in entries.indices where entries[i].isUndoable {
            if let t = entries[i].trashedPath, touched.contains(t) { entries[i].purged = true }
        }
    }

    /// 累计释放的空间：不算已撤销的，也不重复算「先移到废纸篓、后来又从废纸篓删掉」的同一份文件
    public static func totalFreed(_ records: [CleanRecord]) -> Int64 {
        let trashedByUs = Set(records.flatMap { $0.entries.compactMap(\.trashedPath) })
        return records.reduce(0) { sum, r in
            sum + r.entries.reduce(0) { s, e in
                if e.restored { return s }
                if e.trashedPath == nil, trashedByUs.contains(e.originalPath) { return s }
                return s + e.size
            }
        }
    }
}
