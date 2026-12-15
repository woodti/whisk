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
    public static func allocatedSize(atPath path: String) -> Int64 {
        tally(path).total
    }

    /// 一棵子树的统计结果。有多个硬链接的文件单独记，合并几棵子树时才能去重。
    private struct Tally: Sendable {
        var plain: Int64 = 0
        var linked: [HardLink: Int64] = [:]
        var total: Int64 { linked.values.reduce(plain, +) }

        mutating func merge(_ other: Tally) {
            plain += other.plain
            linked.merge(other.linked) { a, _ in a }
        }
    }

    /// 只累加 stat，不为每个文件创建路径字符串，几十万个文件也不涨内存
    private static func tally(_ path: String) -> Tally {
        var t = Tally()
        traverse(roots: [path]) { _, st, _ in
            if Task.isCancelled { return .stop }
            let size = Int64(st.st_blocks) * 512
            if st.st_nlink > 1, (st.st_mode & S_IFMT) != S_IFDIR {
                t.linked[HardLink(dev: st.st_dev, ino: st.st_ino)] = size
            } else {
                t.plain += size
            }
            return .next
        }
        return t
    }

    /// 留一个核给界面和其他任务，扫描时应用仍然跟手
    public static var defaultConcurrency: Int { max(2, ProcessInfo.processInfo.activeProcessorCount - 1) }

    /// 并发统计多个路径的大小。
    /// `splitLarge` 会把文件夹再拆开一层并行统计，适合「资源库」这种一个顶其他所有的情况。
    public static func allocatedSizes(ofPaths paths: [String], concurrency: Int = defaultConcurrency,
                                      splitLarge: Bool = false) async -> [String: Int64] {
        var plain: [String: Int64] = [:]
        var linked: [String: [HardLink: Int64]] = [:]
        // (归属哪个路径, 实际统计哪个子树)
        var units: [(owner: String, path: String)] = []
        for p in paths {
            guard splitLarge, let (own, children) = splitOnce(p) else { units.append((p, p)); continue }
            plain[p] = own
            units += children.map { (p, $0) }
        }
        await withTaskGroup(of: (String, Tally).self) { group in
            var iterator = units.makeIterator()
            func addNext() {
                guard let u = iterator.next() else { return }
                group.addTask { (u.owner, tally(u.path)) }
            }
            for _ in 0..<max(1, concurrency) { addNext() }
            while let (owner, t) = await group.next() {
                plain[owner, default: 0] += t.plain
                if !t.linked.isEmpty { linked[owner, default: [:]].merge(t.linked) { a, _ in a } }
                if Task.isCancelled { group.cancelAll(); break }
                addNext()
            }
        }
        for (p, links) in linked { plain[p, default: 0] += links.values.reduce(0, +) }
        return plain
    }

    /// 目录自身的大小和同一卷上的直接子项；不是目录或读不了就返回 nil
    private static func splitOnce(_ path: String) -> (own: Int64, children: [String])? {
        var st = stat()
        guard lstat(path, &st) == 0, (st.st_mode & S_IFMT) == S_IFDIR,
              let names = try? FileManager.default.contentsOfDirectory(atPath: path) else { return nil }
        let base = path == "/" ? "/" : path + "/"
        let children = names.map { base + $0 }.filter {
            var c = stat()
            return lstat($0, &c) == 0 && c.st_dev == st.st_dev
        }
        return (Int64(st.st_blocks) * 512, children)
    }

    /// 前序遍历。目录在进入前回调一次（可返回 .skip 剪枝），文件回调一次。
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
        let url = UserHome.url
        guard let v = try? url.resourceValues(forKeys: [.volumeTotalCapacityKey, .volumeAvailableCapacityForImportantUsageKey]),
              let total = v.volumeTotalCapacity
        else { return nil }
        return VolumeInfo(total: Int64(total), available: v.volumeAvailableCapacityForImportantUsage ?? 0)
    }
}
