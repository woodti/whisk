import Foundation

public struct ScanProgress: Sendable {
    public var message: String
    public var fraction: Double
    public init(message: String, fraction: Double) {
        self.message = message
        self.fraction = fraction
    }
}

public struct ScanContext: Sendable {
    public var home: URL
    public var now: Date
    /// 用户白名单：位于这些路径内的条目永远不会出现
    public var excludedPaths: [String]
    /// 正在运行的应用，对应规则会被跳过
    public var runningBundleIDs: Set<String>
    public var runningApps: [RunningApp]
    /// 有「完全磁盘访问权限」时才看沙盒应用的容器
    public var fullDiskAccess: Bool

    public init(home: URL = UserHome.url, now: Date = .now,
                excludedPaths: [String] = [], runningBundleIDs: Set<String> = [], runningApps: [RunningApp] = [], fullDiskAccess: Bool = false) {
        self.home = home
        self.now = now
        self.excludedPaths = excludedPaths
        self.runningBundleIDs = runningBundleIDs.union(runningApps.map(\.bundleID))
        self.runningApps = runningApps
        self.fullDiskAccess = fullDiskAccess
    }
}

/// 根据规则扫描可清理的垃圾。
public struct JunkScanner: Sendable {
    public var rules: [CleanRule]

    public init(rules: [CleanRule] = BuiltinRules.all) {
        self.rules = rules
    }

    struct Candidate {
        var path: String
        var rule: CleanRule
        var isDirectory: Bool
        var modified: Date?
        /// 正在运行、占着它的应用
        var blockedBy: String?
    }

    /// 第一步：按规则列出候选条目（只读目录，不算大小）
    func candidates(context: ScanContext, skipped: inout [SkippedPath], skippedRules: inout [String],
                    skippedApps: inout [String]) -> [Candidate] {
        let fm = FileManager.default
        var claimed: [String] = []
        var result: [Candidate] = []
        let excluded = context.excludedPaths.map { PathTools.expand($0, home: context.home) }

        func isExcluded(_ path: String) -> Bool {
            excluded.contains { PathTools.isSameOrInside(path, $0) }
        }
        func isClaimed(_ path: String) -> Bool {
            // 已被前面规则认领，或者包含了被认领的路径（避免重复统计）
            claimed.contains { PathTools.isSameOrInside(path, $0) || PathTools.isSameOrInside($0, path) }
        }

        for rule in rules {
            // 应用在运行：照样列出来，但标成「退出后才能清」，也免得被通用规则顺手清掉
            let blocker = rule.appBundleIDs.first(where: context.runningBundleIDs.contains)
            if blocker != nil, rule.targets.contains(where: { fm.fileExists(atPath: PathTools.expand($0.path, home: context.home)) }) {
                skippedRules.append(rule.id)
            }
            for target in rule.targets {
                let base = PathTools.expand(target.path, home: context.home)
                var paths: [String] = []
                switch target.mode {
                case .itself:
                    if fm.fileExists(atPath: base) { paths = [base] }
                case .children:
                    var isDir: ObjCBool = false
                    guard fm.fileExists(atPath: base, isDirectory: &isDir), isDir.boolValue else { continue }
                    do {
                        let names = try fm.contentsOfDirectory(atPath: base)
                        paths = names
                            .filter { $0 != ".DS_Store" && $0 != ".localized" }
                            .filter { name in target.pattern.map { PathTools.fnmatch($0, name) } ?? true }
                            .filter { name in !rule.excludes.contains { PathTools.fnmatch($0, name) } }
                            .map { base + "/" + $0 }
                    } catch {
                        skipped.append(SkippedPath(path: base, reason: Self.reason(for: error)))
                        continue
                    }
                }
                for path in paths where !isExcluded(path) && !isClaimed(path) {
                    // ~/Library/Caches/<bundle id> 属于正在运行的应用：删了会立刻重建，还可能让它出错
                    var blocker = blocker
                    if rule.skipsRunningAppCaches,
                       context.runningBundleIDs.contains((path as NSString).lastPathComponent) {
                        blocker = (path as NSString).lastPathComponent
                        skippedApps.append((path as NSString).lastPathComponent)
                    }
                    let attrs = try? fm.attributesOfItem(atPath: path)
                    let type = attrs?[.type] as? FileAttributeType
                    if type == .typeSymbolicLink { continue }
                    let modified = attrs?[.modificationDate] as? Date
                    if let days = rule.minAgeDays, let modified,
                       context.now.timeIntervalSince(modified) < Double(days) * 86400 { continue }
                    result.append(Candidate(path: path, rule: rule, isDirectory: type == .typeDirectory, modified: modified,
                                            blockedBy: blocker))
                }
                if target.mode == .itself || target.pattern == nil { claimed.append(base) }
            }
        }
        return result
    }

    public func scan(context: ScanContext = ScanContext(), progress: (@Sendable (ScanProgress) -> Void)? = nil) async -> ScanReport {
        var skipped: [SkippedPath] = []
        var skippedRules: [String] = []
        var skippedApps: [String] = []
        progress?(ScanProgress(message: "正在查找…", fraction: 0))
        let list = candidates(context: context, skipped: &skipped, skippedRules: &skippedRules, skippedApps: &skippedApps)

        let reporter = progress.map { ScanProgressReporter(paths: list.map(\.path), home: context.home, report: $0) }
        let sizes = SizeVisitor.total(await TreeWalker.walk(
            roots: list.map(\.path), visitor: SizeVisitor(rootCount: list.count), onRootDone: { reporter?.finished($0) }))
        let found = zip(list, sizes).compactMap { c, size -> CleanItem? in
            guard size > 0 else { return nil }
            var item = CleanItem(
                path: c.path, size: size, category: c.rule.category, risk: c.rule.risk, source: c.rule.id,
                isDirectory: c.isDirectory, modified: c.modified,
                requiresPermanentDelete: c.rule.requiresPermanentDelete, note: c.rule.title)
            item.blockedBy = c.blockedBy
            return item
        }.sorted { $0.size > $1.size }
        var meta: [String: JSONValue] = [:]
        if !skippedRules.isEmpty { meta["skippedRulesAppRunning"] = .array(skippedRules.map { .string($0) }) }
        if !skippedApps.isEmpty { meta["skippedCachesAppRunning"] = .array(skippedApps.sorted().map { .string($0) }) }
        var report = ScanReport(items: found.filter { $0.blockedBy == nil }, skipped: skipped, createdAt: context.now, metadata: meta)
        report.blocked = found.filter { $0.blockedBy != nil }
        return report
    }

    static func reason(for error: Error) -> String {
        let ns = error as NSError
        if ns.code == NSFileReadNoPermissionError || (ns.userInfo[NSUnderlyingErrorKey] as? NSError)?.code == Int(EPERM) {
            return "没有权限，需要在系统设置中授予「完全磁盘访问权限」"
        }
        return ns.localizedDescription
    }
}

/// 把「某一项统计完了」换算成进度。最多每 50 毫秒报一次，界面看着连续，又不用反复重绘
private final class ScanProgressReporter: @unchecked Sendable {
    private let lock = NSLock()
    private let paths: [String]
    private let home: URL
    private let report: @Sendable (ScanProgress) -> Void
    private var done = 0
    private var lastReport = ContinuousClock.now

    init(paths: [String], home: URL, report: @escaping @Sendable (ScanProgress) -> Void) {
        self.paths = paths
        self.home = home
        self.report = report
    }

    func finished(_ index: Int) {
        lock.withLock {
            done += 1
            let now = ContinuousClock.now
            guard now - lastReport >= .milliseconds(50) || done == paths.count else { return }
            lastReport = now
            report(ScanProgress(message: PathTools.abbreviate(paths[index], home: home), fraction: Double(done) / Double(paths.count)))
        }
    }
}

extension JunkScanner {
    /// 加载内置规则 + 用户规则文件（若存在）
    public static func withUserRules(at url: URL) -> JunkScanner {
        guard let data = try? Data(contentsOf: url),
              let file = try? JSONDecoder().decode(RuleFile.self, from: data)
        else { return JunkScanner() }
        // 用户规则优先，同 ID 覆盖内置规则
        let ids = Set(file.rules.map(\.id))
        return JunkScanner(rules: file.rules + BuiltinRules.all.filter { !ids.contains($0.id) })
    }
}
