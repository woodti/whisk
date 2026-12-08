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

    public init(originalPath: String, trashedPath: String?, size: Int64, category: CleanCategory, restored: Bool = false) {
        self.originalPath = originalPath
        self.trashedPath = trashedPath
        self.size = size
        self.category = category
        self.restored = restored
    }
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
    public var canUndo: Bool { entries.contains { $0.trashedPath != nil && !$0.restored } }
}

public struct Cleaner: Sendable {
    public typealias Trasher = @Sendable (URL) throws -> URL?

    public var policy: SafetyPolicy
    public var trasher: Trasher

    public static let fileManagerTrasher: Trasher = { url in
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
