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

    public init(home: URL = UserHome.url, now: Date = .now,
                excludedPaths: [String] = [], runningBundleIDs: Set<String> = []) {
        self.home = home
        self.now = now
        self.excludedPaths = excludedPaths
        self.runningBundleIDs = runningBundleIDs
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
            if !rule.appBundleIDs.isEmpty, !context.runningBundleIDs.isDisjoint(with: rule.appBundleIDs) {
                // 应用在运行：仍然认领路径，免得被通用规则顺手清掉
                let bases = rule.targets.map { PathTools.expand($0.path, home: context.home) }
                claimed.append(contentsOf: bases)
                // 只有确实有缓存可清时才提示「已跳过」，否则只是噪音
                if bases.contains(where: { fm.fileExists(atPath: $0) }) { skippedRules.append(rule.id) }
                continue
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
                    if rule.skipsRunningAppCaches,
                       context.runningBundleIDs.contains((path as NSString).lastPathComponent) {
                        skippedApps.append((path as NSString).lastPathComponent)
                        continue
                    }
                    let attrs = try? fm.attributesOfItem(atPath: path)
                    let type = attrs?[.type] as? FileAttributeType
                    if type == .typeSymbolicLink { continue }
                    let modified = attrs?[.modificationDate] as? Date
                    if let days = rule.minAgeDays, let modified,
                       context.now.timeIntervalSince(modified) < Double(days) * 86400 { continue }
                    result.append(Candidate(path: path, rule: rule, isDirectory: type == .typeDirectory, modified: modified))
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

        var items: [CleanItem] = []
        let total = list.count
        let concurrency = DiskUsage.defaultConcurrency
        await withTaskGroup(of: CleanItem?.self) { group in
            var iterator = list.makeIterator()
            func add(_ c: Candidate) {
                group.addTask {
                    let size = DiskUsage.allocatedSize(atPath: c.path)
                    guard size > 0 else { return nil }
                    return CleanItem(
                        path: c.path, size: size, category: c.rule.category, risk: c.rule.risk, source: c.rule.id,
                        isDirectory: c.isDirectory, modified: c.modified,
                        requiresPermanentDelete: c.rule.requiresPermanentDelete, note: c.rule.title)
                }
            }
            for _ in 0..<concurrency { if let c = iterator.next() { add(c) } }
            var done = 0
            // 进度最多每 50 毫秒报一次，界面看着连续，又不用反复重绘
            var lastReport = ContinuousClock.now
            while let item = await group.next() {
                done += 1
                if let item { items.append(item) }
                let now = ContinuousClock.now
                if now - lastReport >= .milliseconds(50) || done == total {
                    lastReport = now
                    progress?(ScanProgress(message: item.map { PathTools.abbreviate($0.path, home: context.home) } ?? "正在统计…",
                                           fraction: Double(done) / Double(max(total, 1))))
                }
                if Task.isCancelled { group.cancelAll(); break }
                if let c = iterator.next() { add(c) }
            }
        }
        items.sort { $0.size > $1.size }
        var meta: [String: JSONValue] = [:]
        if !skippedRules.isEmpty { meta["skippedRulesAppRunning"] = .array(skippedRules.map { .string($0) }) }
        if !skippedApps.isEmpty { meta["skippedCachesAppRunning"] = .array(skippedApps.sorted().map { .string($0) }) }
        return ScanReport(items: items, skipped: skipped, createdAt: context.now, metadata: meta)
    }

    static func reason(for error: Error) -> String {
        let ns = error as NSError
        if ns.code == NSFileReadNoPermissionError || (ns.userInfo[NSUnderlyingErrorKey] as? NSError)?.code == Int(EPERM) {
            return "没有权限，需要在系统设置中授予「完全磁盘访问权限」"
        }
        return ns.localizedDescription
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
