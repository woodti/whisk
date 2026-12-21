import Foundation

/// 空间透镜看过的文件夹。删掉东西以后就地扣减大小，不用重新统计整个目录。
public struct SpaceLensCache: Sendable {
    /// 一次统计的结果：打开的那一层，加上下面几层顺带得到的列表
    private struct Tree {
        var path: String
        var folders: [String: [DiskNode]]
    }

    private var trees: [Tree] = []
    public let limit: Int

    public init(limit: Int = 16) {
        self.limit = limit
    }

    /// 几次统计都包含这个文件夹时，用最近的
    public func nodes(at path: String) -> [DiskNode]? {
        for tree in trees.reversed() {
            if let nodes = tree.folders[path] { return nodes }
        }
        return nil
    }

    /// 放进缓存；超过上限时丢掉最早统计的
    public mutating func store(_ nodes: [DiskNode], nested: [String: [DiskNode]] = [:], at path: String) {
        trees.removeAll { $0.path == path }
        trees.append(Tree(path: path, folders: nested.merging([path: nodes]) { _, new in new }))
        if trees.count > limit { trees.removeFirst(trees.count - limit) }
    }

    /// 忘掉这个文件夹和它下面的，下次重新统计
    public mutating func forget(_ path: String) {
        for i in trees.indices {
            trees[i].folders = trees[i].folders.filter { !PathTools.isSameOrInside($0.key, path) }
        }
        trees.removeAll { $0.folders.isEmpty }
    }

    public mutating func removeAll() {
        trees.removeAll()
    }

    /// `removed` 里的路径已经删掉：删掉的文件夹不再缓存，其他文件夹里对应的条目去掉、上层文件夹扣掉大小。
    /// `added` 是新出现的路径（比如移进废纸篓后的位置）：上层文件夹加上大小；
    /// 正好列着它的那一层少了一个条目，只能丢掉缓存，下次进去再统计。
    public mutating func apply(removed: [String: Int64], added: [String: Int64] = [:]) {
        guard !removed.isEmpty || !added.isEmpty else { return }
        let changes = Changes(removed: removed, added: added)
        let incomplete = Set(added.keys.map { ($0 as NSString).deletingLastPathComponent })
        for i in trees.indices {
            var folders = trees[i].folders
            for (path, nodes) in folders {
                if incomplete.contains(path) || changes.isRemoved(path) {
                    folders[path] = nil
                } else if changes.touches(path) {
                    folders[path] = changes.adjust(nodes)
                }
            }
            trees[i].folders = folders
        }
        trees.removeAll { $0.folders.isEmpty }
    }

    /// `added` 里有路径就是 `folder` 的直接子项
    public static func listsDirectly(_ folder: String, _ added: [String: Int64]) -> Bool {
        added.keys.contains { ($0 as NSString).deletingLastPathComponent == folder }
    }

    /// 单独一份列表按同样规则调整
    public static func adjust(_ nodes: [DiskNode], removed: [String: Int64], added: [String: Int64] = [:]) -> [DiskNode] {
        guard !removed.isEmpty || !added.isEmpty else { return nodes }
        return Changes(removed: removed, added: added).adjust(nodes)
    }

    /// 先算好每个上层文件夹该加减多少，再去改列表。缓存里有几千个文件夹、一次删几百项也很快。
    private struct Changes {
        let removed: [String: Int64]
        private var deltas: [String: Int64] = [:]

        init(removed: [String: Int64], added: [String: Int64]) {
            self.removed = removed
            count(removed, sign: -1)
            count(added, sign: 1)
        }

        /// 从每个路径往上走，沿途加上它的大小。碰到同样在列表里的上层就停：再往上由那个上层来算，免得算两次
        private mutating func count(_ paths: [String: Int64], sign: Int64) {
            for (path, size) in paths {
                var parent = (path as NSString).deletingLastPathComponent
                while parent.count > 1 {
                    deltas[parent, default: 0] += sign * size
                    if paths[parent] != nil { break }
                    parent = (parent as NSString).deletingLastPathComponent
                }
            }
        }

        func touches(_ folder: String) -> Bool { deltas[folder] != nil }

        /// 它自己或某个上层被删了
        func isRemoved(_ path: String) -> Bool {
            var path = path
            while path.count > 1 {
                if removed[path] != nil { return true }
                path = (path as NSString).deletingLastPathComponent
            }
            return false
        }

        func adjust(_ nodes: [DiskNode]) -> [DiskNode] {
            nodes.compactMap { node in
                if removed[node.path] != nil { return nil }
                guard node.isDirectory, let delta = deltas[node.path] else { return node }
                var node = node
                node.size = max(0, node.size + delta)
                return node
            }
            .sorted { $0.size > $1.size }
        }
    }
}

extension PathTools {
    /// 去掉已经被别的路径包含的路径：同时勾了文件夹和它里面的东西时只删外层
    public static func outermost(_ paths: [String]) -> [String] {
        let sorted = paths.sorted()
        var result: [String] = []
        for p in sorted where !result.contains(where: { isSameOrInside(p, $0) }) {
            result.append(p)
        }
        return result
    }
}
