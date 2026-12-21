import Darwin
import Foundation

/// 目录体积统计：不跟随符号链接、不跨卷、硬链接只算一次，
/// 统计的是实际占用的磁盘块（和访达「磁盘上」一致）。
public enum DiskUsage {
    public struct Entry: Sendable {
        public var path: String
        public var name: String
        public var size: Int64
        public var isDirectory: Bool
        public var modified: Date
        public var parentPath: String { (path as NSString).deletingLastPathComponent }
    }

    public enum Visit {
        case next
        /// 不进入这个目录
        case skip
        /// 停止遍历
        case stop
    }

    /// 单个路径（文件或目录）的占用空间
    public static func allocatedSize(ofPath path: String) async -> Int64 {
        await allocatedSizes(ofPaths: [path])[path] ?? 0
    }

    /// 并行统计多个路径的大小，每个路径内部也会拆开并行。读不到的算 0。
    public static func allocatedSizes(ofPaths paths: [String]) async -> [String: Int64] {
        let unique = Array(Set(paths))
        let sizes = SizeVisitor.total(await TreeWalker.walk(roots: unique, visitor: SizeVisitor(rootCount: unique.count)))
        return Dictionary(uniqueKeysWithValues: zip(unique, sizes))
    }

    /// 基于 fts(3) 的单线程前序遍历。目录在进入前回调一次（可返回 .skip 剪枝），文件回调一次。
    /// `includeFile` 先按 stat 筛掉不关心的文件，省掉为它们创建路径的开销。
    /// 读取失败（无权限等）的目录会通过 onError 报告。
    public static func walk(
        roots: [String],
        includeFile: (stat) -> Bool = { _ in true },
        onError: ((String, Int32) -> Void)? = nil,
        visit: (Entry, stat) -> Visit
    ) {
        traverse(roots: roots, onError: onError) { ent, st, isDir in
            guard isDir || includeFile(st) else { return .next }
            let entry = Entry(
                path: String(cString: ent.pointee.fts_path),
                name: name(of: ent),
                size: Int64(st.st_blocks) * 512,
                isDirectory: isDir,
                modified: Date(timeIntervalSince1970: TimeInterval(st.st_mtimespec.tv_sec))
            )
            return visit(entry, st)
        }
    }

    /// 根节点的 fts_name 是传入的完整路径，其余是文件名
    private static func name(of ent: UnsafeMutablePointer<FTSENT>) -> String {
        if ent.pointee.fts_level == 0 { return (String(cString: ent.pointee.fts_path) as NSString).lastPathComponent }
        // fts_name 是变长数组，Swift 只导入了第一个元素；它就在 fts_path 的末尾，从那里取
        return String(cString: ent.pointee.fts_path + Int(ent.pointee.fts_pathlen) - Int(ent.pointee.fts_namelen))
    }

    private static func traverse(
        roots: [String],
        onError: ((String, Int32) -> Void)? = nil,
        visit: (UnsafeMutablePointer<FTSENT>, stat, Bool) -> Visit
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
            let isDir = info == FTS_D
            switch visit(ent, st, isDir) {
            case .next: break
            case .skip: if isDir { fts_set(fts, ent, FTS_SKIP) }
            case .stop: return
            }
        }
    }
}

public struct VolumeInfo: Sendable, Equatable {
    public var total: Int64
    public var available: Int64
    public var used: Int64 { total - available }

    public static func forHome() -> VolumeInfo? {
        let url = UserHome.url
        guard let v = try? url.resourceValues(forKeys: [.volumeTotalCapacityKey, .volumeAvailableCapacityForImportantUsageKey]),
              let total = v.volumeTotalCapacity
        else { return nil }
        return VolumeInfo(total: Int64(total), available: v.volumeAvailableCapacityForImportantUsage ?? 0)
    }
}
