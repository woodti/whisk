import Foundation

/// 智能扫描：规则能认出的垃圾，加上应用自己藏起来的缓存、旧更新包、模拟器、放着没动的项目、
/// 已删除应用的残留和很久没动的大文件，合成一份结果。
public struct SmartScanner: Sendable {
    public var junk: JunkScanner
    var simulatorControl: SimulatorControl?
    /// nil 表示现查
    var installed: [InstalledApp]?

    static let largeFileSize: Int64 = 500_000_000
    static let largeFileIdleDays = 180

    public init(junk: JunkScanner = JunkScanner()) {
        self.init(junk: junk, simulatorControl: .system, installed: nil)
    }

    init(junk: JunkScanner, simulatorControl: SimulatorControl?, installed: [InstalledApp]?) {
        self.junk = junk
        self.simulatorControl = simulatorControl
        self.installed = installed
    }

    /// `onFound` 每查完一类就给一批新找到的东西，第一批是规则能认出的，一两秒就有；
    /// 后面几批要读几十万个文件，边查边给，不让用户等。各批之间不重复。
    @discardableResult
    public func scan(context: ScanContext = ScanContext(), progress: (@Sendable (ScanProgress) -> Void)? = nil,
                     onFound: (@Sendable (ScanReport) -> Void)? = nil) async -> ScanReport {
        let home = context.home
        let excluded = context.excludedPaths.map { PathTools.expand($0, home: home) }
        var report = await junk.scan(context: context, progress: progress)
        let apps = installed ?? AppInventory(home: home).list()
        // ~/Library/Caches 里的文件夹名是 Bundle ID，换成应用名才看得懂
        let names = Dictionary(apps.map { ($0.bundleID, $0.name) }, uniquingKeysWith: { a, _ in a })
        for i in report.items.indices where report.items[i].source == "user.caches" {
            if let name = names[report.items[i].name] { report.items[i].title = "\(name) · 缓存" }
        }
        for i in report.items.indices where report.items[i].source == "downloads.installers" {
            if let app = DownloadsFinder.installedApp(for: report.items[i].name, in: apps) {
                report.items[i].note = "\(app.name) 已经装好了"
                report.items[i].risk = .safe
            }
        }
        onFound?(report)
        var known = PathIndex((report.items + report.blocked).map(\.path))

        let stages: [(String, () async -> [CleanItem])] = [
            ("正在查看下载文件夹…", { await DownloadsFinder(home: home, now: context.now).find() }),
            ("正在查找已删除应用的残留…", { await LeftoverFinder(home: home).orphans(installed: apps).filter { $0.size > 0 } }),
            ("正在查看模拟器…", { await SimulatorFinder(home: home, now: context.now, control: simulatorControl).find() }),
            ("正在查找项目里的依赖和构建产物…", { await ProjectArtifactFinder(home: home).find(now: context.now) }),
            ("正在查找应用里的缓存…", {
                await StaleUpdateFinder(home: home).find(installed: apps, running: context.runningApps)
                    + AppCacheFinder(home: home).find(running: context.runningApps)
                    + (context.fullDiskAccess ? ContainerCacheFinder(home: home).find(running: context.runningApps) : [])
            }),
            ("正在查找很久没动过的大文件…", {
                let cutoff = context.now.addingTimeInterval(-Double(Self.largeFileIdleDays) * 86400)
                return await LargeFileFinder(minSize: Self.largeFileSize, home: home).find().filter { ($0.modified ?? .now) < cutoff }
            }),
        ]
        for (i, stage) in stages.enumerated() {
            if Task.isCancelled { break }
            progress?(ScanProgress(message: stage.0, fraction: Double(i) / Double(stages.count)))
            // 同一个位置只算一次：先找到的优先，白名单里的不要
            let items = await stage.1().filter { item in
                !excluded.contains { PathTools.isSameOrInside(item.path, $0) } && known.insert(item.path)
            }
            if Task.isCancelled || items.isEmpty { continue }
            var batch = ScanReport(items: items.filter { $0.blockedBy == nil }, createdAt: context.now)
            batch.blocked = items.filter { $0.blockedBy != nil }
            onFound?(batch)
            report.append(batch)
        }
        return report
    }
}

extension ScanReport {
    public mutating func append(_ batch: ScanReport) {
        items = (items + batch.items).sorted { $0.size > $1.size }
        blocked += batch.blocked
    }
}

/// 一组互不包含的路径
struct PathIndex {
    private var paths = Set<String>()
    private var ancestors = Set<String>()

    init(_ paths: [String] = []) {
        for p in paths { insert(p) }
    }

    func overlaps(_ path: String) -> Bool {
        if ancestors.contains(path) { return true }
        var p = path
        while p.count > 1 {
            if paths.contains(p) { return true }
            p = (p as NSString).deletingLastPathComponent
        }
        return false
    }

    /// 已经有它、它的上层或它里面的东西时返回 false
    @discardableResult
    mutating func insert(_ path: String) -> Bool {
        guard !overlaps(path) else { return false }
        paths.insert(path)
        var p = (path as NSString).deletingLastPathComponent
        while p.count > 1, ancestors.insert(p).inserted { p = (p as NSString).deletingLastPathComponent }
        return true
    }
}

/// 规则认不出、又很占地方的文件夹，交给 AI 判断是什么。
/// 只看应用数据和隐藏的工具目录，不看文稿、下载这些用户自己的文件夹。
public struct UnknownFolderFinder: Sendable {
    public var home: URL
    public var minSize: Int64

    public init(home: URL = UserHome.url, minSize: Int64 = 200_000_000) {
        self.home = home
        self.minSize = minSize
    }

    /// 名字里有这些字样的，多半是聊天记录、数据库、登录状态，连问都不问
    static let personal = [
        "conversation", "session", "project", "history", "backup", "database", "storage", "indexeddb", "message",
        "mobilesync", "keychain", "wallet", "profile", "vault", "account", "users", "document", "workspace", "brain", "memor",
    ]
    /// 程序本体和装好的扩展，删了应用就用不了
    static let programs: Set<String> = ["bin", "extensions", "plugins", "packages", "lib", "versions"]
    static let skippedHidden: Set<String> = [".Trash", ".ssh", ".gnupg", ".config", ".claude", ".git"]

    public func find(excluding report: ScanReport, excludedPaths: [String] = [], running: [RunningApp] = []) async -> [CleanItem] {
        let policy = SafetyPolicy(home: home, excludedPaths: excludedPaths)
        let known = PathIndex((report.items + report.blocked).map(\.path))
        let names = (try? FileManager.default.contentsOfDirectory(atPath: home.path)) ?? []
        let hidden = names.filter { $0.hasPrefix(".") && !Self.skippedHidden.contains($0) }.map { home.path + "/" + $0 }
        var found: [CleanItem] = []
        let caches = AppCacheFinder(home: home)
        let result = await SpaceLens.scan(caches.root, levels: 1)
        for owner in result.nodes where !owner.name.hasPrefix("com.apple.") {
            // 应用正开着就不碰它的数据目录
            guard case .none = caches.owner(of: owner.path + "/_", parts: [owner.name, "_"], running: running) else { continue }
            found += (result.nested[owner.path] ?? []).compactMap(item)
        }
        for root in hidden { found += await SpaceLens.children(of: root).compactMap(item) }
        return found.filter { item in
            guard !known.overlaps(item.path), !Self.programs.contains(item.name.lowercased()), (try? policy.check(item.path)) != nil else { return false }
            // 光看它自己的名字不够，里面放着对话、数据库的也不问
            let inside = (try? FileManager.default.contentsOfDirectory(atPath: item.path)) ?? []
            return ([PathTools.abbreviate(item.path, home: home)] + inside).allSatisfy { name in
                let name = name.lowercased()
                return !Self.personal.contains(where: name.contains)
            }
        }.sorted { $0.size > $1.size }
    }

    private func item(_ node: DiskNode) -> CleanItem? {
        guard node.isDirectory, node.size >= minSize else { return nil }
        var item = CleanItem(path: node.path, size: node.size, category: .other, risk: .caution, source: "ai.found", isDirectory: true)
        item.title = PathTools.abbreviate(node.path, home: home).split(separator: "/").suffix(2).joined(separator: "/")
        return item
    }
}
