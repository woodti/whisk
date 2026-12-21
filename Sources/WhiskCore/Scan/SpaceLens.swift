import Darwin
import Foundation

/// 空间透镜：逐层查看目录占用。
public struct DiskNode: Sendable, Identifiable, Hashable {
    public var path: String
    public var name: String
    public var size: Int64
    public var isDirectory: Bool
    public var id: String { path }
}

public enum SpaceLens {
    public struct Result: Sendable {
        /// 要看的这一层
        public var nodes: [DiskNode]
        /// 下面几层顺带得到的列表，点进去不用再统计
        public var nested: [String: [DiskNode]]
    }

    public static func children(of path: String) async -> [DiskNode] {
        await scan(path).nodes
    }

    /// 统计 `path` 里每一项的大小。整棵树反正都要读一遍，顺便把下面 `levels` 层的列表也留下来。
    /// `onUpdate` 大约每 0.2 秒给一次目前为止的结果，来自后台线程，先列出名字再逐渐补上大小。
    public static func scan(_ path: String, levels: Int = 2, onUpdate: (@Sendable ([DiskNode]) -> Void)? = nil) async -> Result {
        let fm = FileManager.default
        guard let names = try? fm.contentsOfDirectory(atPath: path) else { return Result(nodes: [], nested: [:]) }
        let base = path == "/" ? "" : path
        var nodes: [DiskNode] = []
        for name in names {
            let p = base + "/" + name
            var st = stat()
            guard lstat(p, &st) == 0, (st.st_mode & S_IFMT) != S_IFLNK else { continue }
            nodes.append(DiskNode(path: p, name: name, size: 0, isDirectory: (st.st_mode & S_IFMT) == S_IFDIR))
        }
        // 每一项各作为一个起点：它可能在别的卷上，也要统计
        let roots = nodes.map(\.path)
        let live = onUpdate.map { LiveTotals(nodes: nodes, onUpdate: $0) }
        onUpdate?(nodes)
        let parts = await TreeWalker.walk(roots: roots, visitor: LensVisitor(roots: roots, levels: levels, live: live))
        guard !Task.isCancelled else { return Result(nodes: [], nested: [:]) }
        let (sizes, lists) = LensVisitor.merge(parts)
        for i in nodes.indices { nodes[i].size = sizes[nodes[i].path] ?? 0 }
        return Result(nodes: nodes.sorted { $0.size > $1.size }, nested: lists)
    }
}

/// 统计过程中各线程随时加上来的大小，用来先给界面看个大概
private final class LiveTotals: @unchecked Sendable {
    private let lock = NSLock()
    private var nodes: [DiskNode]
    private var lastUpdate = ContinuousClock.now
    private let onUpdate: @Sendable ([DiskNode]) -> Void

    init(nodes: [DiskNode], onUpdate: @escaping @Sendable ([DiskNode]) -> Void) {
        self.nodes = nodes
        self.onUpdate = onUpdate
    }

    func add(_ size: Int64, root: Int) {
        lock.withLock {
            nodes[root].size += size
            let now = ContinuousClock.now
            guard now - lastUpdate >= .milliseconds(200) else { return }
            lastUpdate = now
            onUpdate(nodes.sorted { $0.size > $1.size })
        }
    }
}

/// 一次遍历同时得到每个起点、以及它下面 `levels` 层里每个文件夹的大小和内容
private struct LensVisitor: TreeVisitor {
    private struct Link: Hashable {
        var device: dev_t
        var inode: UInt64
    }

    private struct Shared {
        var size: Int64
        var anchors: Set<String>
    }

    /// 平铺着太多文件的文件夹不留列表，省内存；点进去再读也很快
    private static let maxListLength = 5000

    let roots: [String]
    let anchorDepth: Int
    private let live: LiveTotals?
    /// 直接归在每个文件夹名下的大小，不含单独统计的下层文件夹
    private var sizes: [String: Int64] = [:]
    private var depths: [String: Int] = [:]
    private var lists: [String: [DiskNode]] = [:]
    /// 有多个硬链接的文件：每个文件夹里只算一次，等合并时再加
    private var links: [Link: Shared] = [:]
    // 同一个文件夹里的先攒着，不用每个文件都查一次字典
    private var root = 0
    private var anchor = ""
    private var anchorSize: Int64 = 0
    private var list: [DiskNode]?
    private var listPath = ""

    init(roots: [String], levels: Int, live: LiveTotals?) {
        self.roots = roots
        self.live = live
        anchorDepth = levels
    }

    mutating func opened(_ directory: TreeDirectory, size: Int64) {
        flush()
        root = directory.root
        anchor = directory.anchor
        anchorSize = size
        depths[anchor] = min(directory.depth, anchorDepth)
        list = directory.depth < anchorDepth ? [] : nil
        listPath = directory.path
    }

    mutating func visit(_ entry: TreeEntry, in directory: TreeDirectory) -> Bool {
        if list != nil, !entry.isSymbolicLink {
            let name = entry.name
            list!.append(DiskNode(path: directory.path + "/" + name, name: name, size: entry.size, isDirectory: entry.isDirectory))
            if list!.count > Self.maxListLength { list = nil }
        }
        if entry.isDirectory { return true }
        if entry.linkCount > 1 {
            links[Link(device: entry.device, inode: entry.inode), default: Shared(size: entry.size, anchors: [])].anchors.insert(anchor)
        } else {
            anchorSize += entry.size
        }
        return false
    }

    mutating func file(root: Int, stat: stat) {
        sizes[roots[root]] = Int64(stat.st_blocks) * 512
        live?.add(Int64(stat.st_blocks) * 512, root: root)
    }

    private mutating func flush() {
        guard !anchor.isEmpty else { return }
        sizes[anchor, default: 0] += anchorSize
        live?.add(anchorSize, root: root)
        if let list { lists[listPath] = list }
        anchor = ""
        anchorSize = 0
        list = nil
    }

    static func merge(_ parts: [LensVisitor]) -> (sizes: [String: Int64], lists: [String: [DiskNode]]) {
        var sizes: [String: Int64] = [:]
        var depths: [String: Int] = [:]
        var lists: [String: [DiskNode]] = [:]
        var links: [Link: Shared] = [:]
        for var part in parts {
            part.flush()
            sizes.merge(part.sizes, uniquingKeysWith: +)
            depths.merge(part.depths) { a, _ in a }
            lists.merge(part.lists) { a, _ in a }
            links.merge(part.links) { Shared(size: $0.size, anchors: $0.anchors.union($1.anchors)) }
        }
        // 从最深一层开始，把大小加到上一层
        for (path, depth) in depths.sorted(by: { $0.value > $1.value }) where depth > 0 {
            sizes[(path as NSString).deletingLastPathComponent, default: 0] += sizes[path] ?? 0
        }
        for shared in links.values {
            var owners = Set<String>()
            for anchor in shared.anchors {
                var path = anchor
                for _ in 0...(depths[anchor] ?? 0) {
                    owners.insert(path)
                    path = (path as NSString).deletingLastPathComponent
                }
            }
            for owner in owners { sizes[owner, default: 0] += shared.size }
        }
        var result: [String: [DiskNode]] = [:]
        for (path, var nodes) in lists {
            // 里面有没进去的文件夹（挂载着别的卷），大小不对，留着点进去时再统计
            guard nodes.allSatisfy({ !$0.isDirectory || depths[$0.path] != nil }) else { continue }
            for i in nodes.indices where nodes[i].isDirectory { nodes[i].size = sizes[nodes[i].path] ?? 0 }
            result[path] = nodes.sorted { $0.size > $1.size }
        }
        return (sizes, result)
    }
}
