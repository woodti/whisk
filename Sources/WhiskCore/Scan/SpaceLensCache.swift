import Foundation

/// 空间透镜看过的文件夹。删掉东西以后就地扣减大小，不用重新统计整个目录。
public struct SpaceLensCache: Sendable {
    public private(set) var folders: [(path: String, nodes: [DiskNode])] = []
    public let limit: Int

    public init(limit: Int = 16) {
        self.limit = limit
    }

    public func nodes(at path: String) -> [DiskNode]? {
        folders.first { $0.path == path }?.nodes
    }

    /// 放进缓存；超过上限时丢掉最早看过的
    public mutating func store(_ nodes: [DiskNode], at path: String) {
        folders.removeAll { $0.path == path }
        folders.append((path, nodes))
        if folders.count > limit { folders.removeFirst(folders.count - limit) }
    }

    public mutating func forget(_ path: String) {
        folders.removeAll { $0.path == path }
    }

    public mutating func removeAll() {
        folders.removeAll()
    }

    /// `removed` 里的路径已经删掉：删掉的文件夹不再缓存，其他文件夹里对应的条目去掉、上层文件夹扣掉大小。
    /// `added` 是新出现的路径（比如移进废纸篓后的位置）：上层文件夹加上大小；
    /// 正好列着它的那一层少了一个条目，只能丢掉缓存，下次进去再统计。
    public mutating func apply(removed: [String: Int64], added: [String: Int64] = [:]) {
        guard !removed.isEmpty || !added.isEmpty else { return }
        folders = folders.compactMap { folder in
            if removed.keys.contains(where: { PathTools.isSameOrInside(folder.path, $0) }) { return nil }
            if Self.listsDirectly(folder.path, added) { return nil }
            return (folder.path, Self.adjust(folder.nodes, removed: removed, added: added))
        }
    }

    /// `added` 里有路径就是 `folder` 的直接子项
    public static func listsDirectly(_ folder: String, _ added: [String: Int64]) -> Bool {
        added.keys.contains { ($0 as NSString).deletingLastPathComponent == folder }
    }

    /// 单独一份列表按同样规则调整
    public static func adjust(_ nodes: [DiskNode], removed: [String: Int64], added: [String: Int64] = [:]) -> [DiskNode] {
        guard !removed.isEmpty || !added.isEmpty else { return nodes }
        return nodes.compactMap { node in
            if removed[node.path] != nil { return nil }
            var node = node
            if node.isDirectory {
                node.size = max(0, node.size - total(inside: node.path, removed) + total(inside: node.path, added))
            }
            return node
        }
        .sorted { $0.size > $1.size }
    }

    /// 在 `folder` 里面的路径大小之和；嵌套的只算最外层，免得算两次
    static func total(inside folder: String, _ paths: [String: Int64]) -> Int64 {
        let inside = paths.filter { $0.key != folder && PathTools.isSameOrInside($0.key, folder) }
        return inside.reduce(0) { sum, item in
            inside.keys.contains { $0 != item.key && PathTools.isSameOrInside(item.key, $0) } ? sum : sum + item.value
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
