import Darwin
import Foundation

/// 基于 fts(3) 的目录体积统计：不跟随符号链接、不跨卷、硬链接只算一次，
/// 统计的是实际占用的磁盘块（和访达「磁盘上」一致），比 FileManager 枚举快得多。
public enum DiskUsage {
    public struct Entry: Sendable {
        public var path: String
        public var name: String
        public var size: Int64
        public var isDirectory: Bool
        public var modified: Date
        public var parentPath: String
    }

    public enum Visit {
        case next
        /// 不进入这个目录
        case skip
        /// 停止遍历
        case stop
    }

    /// 单个路径（文件或目录）的占用空间
    public static func allocatedSize(atPath path: String) -> Int64 {
        var total: Int64 = 0
        var seen = Set<HardLink>()
        walk(roots: [path]) { entry, stat in
            if Task.isCancelled { return .stop }
            if stat.st_nlink > 1, (stat.st_mode & S_IFMT) != S_IFDIR {
                guard seen.insert(HardLink(dev: stat.st_dev, ino: stat.st_ino)).inserted else { return .next }
            }
            total += Int64(stat.st_blocks) * 512
            return .next
        }
        return total
    }

    /// 并发统计多个路径的大小
    public static func allocatedSizes(ofPaths paths: [String], concurrency: Int = ProcessInfo.processInfo.activeProcessorCount) async -> [String: Int64] {
        await withTaskGroup(of: (String, Int64).self) { group in
            var result: [String: Int64] = [:]
            var iterator = paths.makeIterator()
            for _ in 0..<max(1, concurrency) {
                guard let p = iterator.next() else { break }
                group.addTask { (p, allocatedSize(atPath: p)) }
            }
            while let (p, s) = await group.next() {
                result[p] = s
                if let n = iterator.next() { group.addTask { (n, allocatedSize(atPath: n)) } }
            }
            return result
        }
    }

    /// 前序遍历。目录在进入前回调一次（可返回 .skip 剪枝），文件回调一次。
    /// 读取失败（无权限等）的目录会通过 onError 报告。
    public static func walk(
        roots: [String],
        onError: ((String, Int32) -> Void)? = nil,
        visit: (Entry, stat) -> Visit
    ) {
        let cRoots = roots.map { strdup($0) }
        defer { cRoots.forEach { free($0) } }
        var argv: [UnsafeMutablePointer<CChar>?] = cRoots + [nil]
        guard let fts = fts_open(&argv, FTS_PHYSICAL | FTS_NOCHDIR | FTS_XDEV, nil) else { return }
        defer { fts_close(fts) }

        while let ent = fts_read(fts) {
            let info = Int32(ent.pointee.fts_info)
            switch info {
            case FTS_DP:
                continue
            case FTS_DNR, FTS_ERR, FTS_NS:
                onError?(String(cString: ent.pointee.fts_path), ent.pointee.fts_errno)
                continue
            default:
                break
            }
            guard let st = ent.pointee.fts_statp?.pointee else { continue }
            let path = String(cString: ent.pointee.fts_path)
            let isDir = info == FTS_D
            let entry = Entry(
                path: path,
                name: (path as NSString).lastPathComponent,
                size: Int64(st.st_blocks) * 512,
                isDirectory: isDir,
                modified: Date(timeIntervalSince1970: TimeInterval(st.st_mtimespec.tv_sec)),
                parentPath: (path as NSString).deletingLastPathComponent
            )
            switch visit(entry, st) {
            case .next: break
            case .skip: if isDir { fts_set(fts, ent, FTS_SKIP) }
            case .stop: return
            }
        }
    }

    private struct HardLink: Hashable {
        var dev: dev_t
        var ino: ino_t
    }
}

public struct VolumeInfo: Sendable, Equatable {
    public var total: Int64
    public var available: Int64
    public var used: Int64 { total - available }

    public static func forHome() -> VolumeInfo? {
        let url = FileManager.default.homeDirectoryForCurrentUser
        guard let v = try? url.resourceValues(forKeys: [.volumeTotalCapacityKey, .volumeAvailableCapacityForImportantUsageKey]),
              let total = v.volumeTotalCapacity
        else { return nil }
        return VolumeInfo(total: Int64(total), available: v.volumeAvailableCapacityForImportantUsage ?? 0)
    }
}
