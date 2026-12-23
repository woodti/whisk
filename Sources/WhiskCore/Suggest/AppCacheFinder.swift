import Foundation

/// 正在运行的应用，由界面或命令行传进来
public struct RunningApp: Sendable, Hashable {
    public var bundleID: String
    /// 显示名、包文件名、可执行文件名，用来认出它在「应用程序支持」里的文件夹
    public var names: [String]
    public var pid: Int32

    public init(bundleID: String, names: [String], pid: Int32 = 0) {
        self.bundleID = bundleID
        self.names = names
        self.pid = pid
    }

    /// 这个文件夹是不是它的数据目录。宁可多认：认错了只是这次不清
    func owns(folder: String) -> Bool {
        let folder = Self.normalize(folder)
        guard !folder.isEmpty else { return false }
        if folder == Self.normalize(bundleID) { return true }
        let last = bundleID.split(separator: ".").last.map(String.init) ?? ""
        return (names + [last]).map(Self.normalize).contains { name in
            folder == name || (name.count >= 4 && !Self.generic.contains(name) && folder.hasPrefix(name))
        }
    }

    private static let generic: Set<String> = ["desktop", "helper", "electron", "client"]

    static func normalize(_ s: String) -> String {
        s.lowercased().filter { $0.isLetter || $0.isNumber }
    }
}

/// 用网页技术做的应用（Notion、飞书、flomo…）把缓存放在「应用程序支持」里，不在 ~/Library/Caches。
/// 只认浏览器内核固定的目录名，而且里面确实是缓存文件；登录状态、本地数据库都不在这些目录里。
struct AppCacheFinder: Sendable {
    var home: URL
    var minSize: Int64 = 1_000_000

    enum Kind: String {
        case page = "网页缓存", script = "脚本缓存", graphics = "图形缓存", offline = "离线资源"
        /// 离线资源里偶尔有还没同步的内容，留给用户决定
        var risk: RiskLevel { self == .offline ? .caution : .safe }
    }

    static let names: [String: Kind] = [
        "Cache": .page, "Cache.noindex": .page, "Code Cache": .script, "CachedData": .script,
        "GPUCache": .graphics, "ShaderCache": .graphics, "GrShaderCache": .graphics, "GraphiteDawnCache": .graphics,
        "DawnCache": .graphics, "DawnGraphiteCache": .graphics, "DawnWebGPUCache": .graphics, "CacheStorage": .offline,
    ]

    var root: String { home.path + "/Library/Application Support" }

    func find(running: [RunningApp]) async -> [CleanItem] {
        let found = await TreeWalker.walk(roots: [root], visitor: Visitor()).flatMap(\.found)
        let sizes = await DiskUsage.allocatedSizes(ofPaths: found.map(\.path))
        return found.compactMap { path, kind -> CleanItem? in
            guard let size = sizes[path], size >= minSize else { return nil }
            let parts = path.dropFirst(root.count + 1).split(separator: "/").map(String.init)
            guard parts.count > 1 else { return nil }
            var item = CleanItem(path: path, size: size, category: .systemCache, risk: kind.risk, source: "app.webcache",
                                 isDirectory: true, note: kind.rawValue)
            item.title = "\(Self.appName(parts)) · \(kind.rawValue)"
            switch owner(of: path, parts: parts, running: running) {
            case .none: break
            case .app(let id): item.blockedBy = id
            case .unknown: return nil
            }
            return item
        }
    }

    static func appName(_ parts: [String]) -> String {
        // Google/Chrome/Default/…：第一层是公司名
        ["Google", "Microsoft", "BraveSoftware"].contains(parts[0]) && parts.count > 2 ? "\(parts[0]) \(parts[1])" : parts[0]
    }

    enum Owner { case none, app(String), unknown }

    func owner(of path: String, parts: [String], running: [RunningApp]) -> Owner {
        let names = [parts[0], parts.count > 2 ? parts[0] + parts[1] : parts[0]]
        if let app = running.first(where: { app in names.contains(where: app.owns(folder:)) }) { return .app(app.bundleID) }
        // 浏览器内核运行时会留一个锁，指向「主机名-进程号」
        var folder = root
        for part in parts.dropLast() {
            folder += "/" + part
            guard let target = try? FileManager.default.destinationOfSymbolicLink(atPath: folder + "/SingletonLock"),
                  let pid = target.split(separator: "-").last.flatMap({ Int32($0) }), pid > 0,
                  kill(pid, 0) == 0 || errno == EPERM else { continue }
            return running.first { $0.pid == pid }.map { .app($0.bundleID) } ?? .unknown
        }
        return .none
    }

    private struct Visitor: TreeVisitor {
        var found: [(path: String, kind: Kind)] = []

        mutating func visit(_ entry: TreeEntry, in directory: TreeDirectory) -> Bool {
            guard entry.isDirectory, directory.depth < 7 else { return false }
            let name = entry.name
            if let kind = AppCacheFinder.names[name] {
                let path = directory.path(of: entry)
                if AppCacheFinder.isBrowserCache(path, kind: kind) {
                    found.append((path, kind))
                    return false
                }
            }
            return !["node_modules", "extensions", ".git", "MobileSync"].contains(name)
        }
    }

    /// 光看名字不够：别的应用也可能有叫 Cache 的文件夹，放的却不是缓存
    static func isBrowserCache(_ path: String, kind: Kind) -> Bool {
        let parent = ((path as NSString).deletingLastPathComponent as NSString)
        if kind == .offline {
            return parent.lastPathComponent == "Service Worker"
                || (parent.deletingLastPathComponent as NSString).lastPathComponent == "WebStorage"
        }
        guard let children = try? FileManager.default.contentsOfDirectory(atPath: path) else { return false }
        let set = Set(children)
        if set.contains("Cache_Data") || set.isSuperset(of: ["index", "data_0"]) { return true }
        if kind == .script {
            return set.contains("js") || set.contains("wasm")
                || children.contains { $0.count == 40 && $0.allSatisfy(\.isHexDigit) }
        }
        return false
    }
}

/// 沙盒应用自己容器里的缓存。读别的应用的容器会弹系统授权框，所以只在有「完全磁盘访问权限」时用。
struct ContainerCacheFinder: Sendable {
    var home: URL
    var minSize: Int64 = 1_000_000

    func find(running: [RunningApp]) async -> [CleanItem] {
        let root = home.path + "/Library/Containers"
        let ids = ((try? FileManager.default.contentsOfDirectory(atPath: root)) ?? []).filter { !$0.hasPrefix("com.apple.") && !$0.hasPrefix(".") }
        let paths = ids.map { root + "/\($0)/Data/Library/Caches" }
        let sizes = await DiskUsage.allocatedSizes(ofPaths: paths)
        return zip(ids, paths).compactMap { id, path in
            guard let size = sizes[path], size >= minSize else { return nil }
            var item = CleanItem(path: path, size: size, category: .systemCache, risk: .safe, source: "app.container",
                                 isDirectory: true, note: "沙盒应用的缓存")
            item.title = "\(id) · 缓存"
            item.blockedBy = running.first { id == $0.bundleID || id.hasPrefix($0.bundleID + ".") }?.bundleID
            return item
        }
    }
}

/// 应用自己下载的更新包，更新装完后有时会一直留着。
/// 只有包里的版本和已安装的完全一样，才能肯定它没用了。
struct StaleUpdateFinder: Sendable {
    var home: URL

    func find(installed: [InstalledApp], running: [RunningApp]) async -> [CleanItem] {
        let fm = FileManager.default
        let support = home.path + "/Library/Application Support"
        var found: [(path: String, app: InstalledApp)] = []
        for owner in (try? fm.contentsOfDirectory(atPath: support)) ?? [] {
            for folder in ["update", "updates", "Updates"] {
                let base = "\(support)/\(owner)/\(folder)"
                guard let real = try? fm.contentsOfDirectory(atPath: "\(support)/\(owner)"), real.contains(folder) else { continue }
                let children = (try? fm.contentsOfDirectory(atPath: base)) ?? []
                for child in children {
                    let dir = base + "/" + child
                    guard let bundle = (try? fm.contentsOfDirectory(atPath: dir))?.first(where: { $0.hasSuffix(".app") }),
                          let payload = AppInventory.read(path: dir + "/" + bundle), let version = payload.version,
                          let app = installed.first(where: { $0.bundleID == payload.bundleID && $0.version == version })
                    else { continue }
                    found.append((dir, app))
                    // 飞书：解压前的下载内容放在旁边
                    if children.contains("update_downloading"), child != "update_downloading" {
                        found.append((base + "/update_downloading", app))
                    }
                }
            }
        }
        let sizes = await DiskUsage.allocatedSizes(ofPaths: found.map(\.path))
        return found.compactMap { path, app in
            guard let size = sizes[path], size > 0 else { return nil }
            var item = CleanItem(path: path, size: size, category: .installers, risk: .safe, source: "app.update",
                                 isDirectory: true, note: "\(app.version ?? "这个版本")已经装好了")
            item.title = "\(app.name) · 更新包"
            item.blockedBy = running.first { $0.bundleID == app.bundleID }?.bundleID
            return item
        }
    }
}
