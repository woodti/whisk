import Foundation

/// 定时清理任务。
public struct ScheduledTask: Codable, Sendable, Identifiable, Hashable {
    public enum Kind: String, Codable, Sendable, CaseIterable {
        /// 智能扫描里「可放心清理」的条目
        case smartScan
        /// 指定文件夹里匹配的文件
        case folder

        public var title: String {
            switch self {
            case .smartScan: "智能扫描（只清理可放心的项目）"
            case .folder: "指定文件夹"
            }
        }
    }

    public enum Frequency: String, Codable, Sendable, CaseIterable {
        case hourly, daily, weekly, monthly

        public var title: String {
            switch self {
            case .hourly: "每小时"
            case .daily: "每天"
            case .weekly: "每周"
            case .monthly: "每月"
            }
        }
    }

    public var id: UUID
    public var name: String
    public var enabled: Bool
    public var kind: Kind
    public var frequency: Frequency
    /// folder 模式：目标文件夹（支持 ~）
    public var folderPath: String
    /// folder 模式：文件名匹配，多个用逗号或空格分隔，如 "*.dmg, *.pkg"；"*" 表示全部
    public var pattern: String
    /// folder 模式：是否包含子文件夹里的文件
    public var recursive: Bool
    /// 只清理超过这么多天未修改的（0 = 不限）
    public var minAgeDays: Int
    public var mode: CleanMode
    /// 运行时刻：每小时只看 minute；每天看 hour:minute；每周再加 weekday（1 = 周日）；每月再加 dayOfMonth（1...28）
    public var hour: Int
    public var minute: Int
    public var weekday: Int
    public var dayOfMonth: Int
    /// 新建时间。从没运行过的任务，从这里开始算第一次运行
    public var createdAt: Date
    public var lastRun: Date?
    public var lastFreedBytes: Int64?
    public var lastMessage: String?
    public var metadata: [String: JSONValue]

    public init(
        id: UUID = UUID(), name: String, enabled: Bool = true, kind: Kind, frequency: Frequency,
        folderPath: String = "", pattern: String = "*", recursive: Bool = false, minAgeDays: Int = 0,
        mode: CleanMode = .trash, hour: Int = 10, minute: Int = 0, weekday: Int = 2, dayOfMonth: Int = 1,
        createdAt: Date = .now
    ) {
        self.id = id
        self.name = name
        self.enabled = enabled
        self.kind = kind
        self.frequency = frequency
        self.folderPath = folderPath
        self.pattern = pattern
        self.recursive = recursive
        self.minAgeDays = minAgeDays
        self.mode = mode
        self.hour = hour
        self.minute = minute
        self.weekday = weekday
        self.dayOfMonth = dayOfMonth
        self.createdAt = createdAt
        self.metadata = [:]
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(UUID.self, forKey: .id)
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? "定时清理"
        enabled = try c.decodeIfPresent(Bool.self, forKey: .enabled) ?? true
        kind = try c.decodeIfPresent(Kind.self, forKey: .kind) ?? .folder
        frequency = try c.decodeIfPresent(Frequency.self, forKey: .frequency) ?? .weekly
        folderPath = try c.decodeIfPresent(String.self, forKey: .folderPath) ?? ""
        pattern = try c.decodeIfPresent(String.self, forKey: .pattern) ?? "*"
        recursive = try c.decodeIfPresent(Bool.self, forKey: .recursive) ?? false
        minAgeDays = try c.decodeIfPresent(Int.self, forKey: .minAgeDays) ?? 0
        mode = try c.decodeIfPresent(CleanMode.self, forKey: .mode) ?? .trash
        hour = try c.decodeIfPresent(Int.self, forKey: .hour) ?? 10
        minute = try c.decodeIfPresent(Int.self, forKey: .minute) ?? 0
        weekday = try c.decodeIfPresent(Int.self, forKey: .weekday) ?? 2
        dayOfMonth = try c.decodeIfPresent(Int.self, forKey: .dayOfMonth) ?? 1
        // 旧数据没有这个字段：运行过的从上次运行算，没运行过的从现在算（读取时会写回），都不会立刻跑
        createdAt = try c.decodeIfPresent(Date.self, forKey: .createdAt)
            ?? (try c.decodeIfPresent(Date.self, forKey: .lastRun)) ?? .now
        lastRun = try c.decodeIfPresent(Date.self, forKey: .lastRun)
        lastFreedBytes = try c.decodeIfPresent(Int64.self, forKey: .lastFreedBytes)
        lastMessage = try c.decodeIfPresent(String.self, forKey: .lastMessage)
        metadata = try c.decodeIfPresent([String: JSONValue].self, forKey: .metadata) ?? [:]
    }

    public var patterns: [String] {
        let parts = pattern.split(whereSeparator: { $0 == "," || $0 == " " || $0 == "，" }).map(String.init)
        return parts.isEmpty ? ["*"] : parts
    }

    /// 用来匹配运行时刻的日期分量
    public var matchComponents: DateComponents {
        var c = DateComponents()
        c.minute = minute
        switch frequency {
        case .hourly: break
        case .daily: c.hour = hour
        case .weekly: c.hour = hour; c.weekday = weekday
        case .monthly: c.hour = hour; c.day = dayOfMonth
        }
        return c
    }

    /// 下一次运行时间：上次运行（或新建）之后的第一个预定时刻。
    /// 错过的（例如电脑在睡眠）会在醒来后尽快补一次，不会连补多次。
    public func nextRun(calendar: Calendar = .current) -> Date {
        let start = max(lastRun ?? createdAt, createdAt)
        return calendar.nextDate(after: start, matching: matchComponents, matchingPolicy: .nextTime) ?? start
    }

    /// 从现在算起的下一个预定时刻（用于展示，已过期未补跑的显示为「待补跑」）
    public func upcomingRun(after now: Date = .now, calendar: Calendar = .current) -> Date {
        calendar.nextDate(after: now, matching: matchComponents, matchingPolicy: .nextTime) ?? now
    }

    public func isDue(at now: Date = .now, calendar: Calendar = .current) -> Bool {
        enabled && nextRun(calendar: calendar) <= now
    }

    /// 「每天 10:00」「每周一 10:00」「每月 1 日 10:00」「每小时第 15 分」
    public var whenText: String {
        let time = String(format: "%d:%02d", hour, minute)
        switch frequency {
        case .hourly: return minute == 0 ? "每小时整点" : "每小时第 \(minute) 分"
        case .daily: return "每天 \(time)"
        case .weekly: return "每\(Self.weekdayName(weekday)) \(time)"
        case .monthly: return "每月 \(dayOfMonth) 日 \(time)"
        }
    }

    public static func weekdayName(_ w: Int) -> String {
        ["周日", "周一", "周二", "周三", "周四", "周五", "周六"][max(0, min(6, w - 1))]
    }

    /// 一句话描述，如「每周 · ~/Downloads 里 30 天前的 *.dmg」
    public var summary: String {
        switch kind {
        case .smartScan:
            return "\(whenText) · 智能扫描可放心清理的项目"
        case .folder:
            var s = "\(whenText) · \(folderPath)\(recursive ? " 及子文件夹" : "")里"
            if minAgeDays > 0 { s += " \(minAgeDays) 天前的" }
            s += pattern == "*" ? "全部内容" : " \(pattern)"
            return s
        }
    }

    /// 新建任务时提供的模板
    public static let templates: [ScheduledTask] = [
        ScheduledTask(name: "每周智能清理", kind: .smartScan, frequency: .weekly),
        ScheduledTask(name: "清理下载里的旧安装包", kind: .folder, frequency: .weekly,
                      folderPath: "~/Downloads", pattern: "*.dmg, *.pkg, *.zip, *.xip", minAgeDays: 14),
        ScheduledTask(name: "清理桌面旧截图", kind: .folder, frequency: .daily,
                      folderPath: "~/Desktop", pattern: "截屏*.png, Screenshot*.png, 截屏*.mov", minAgeDays: 7),
        ScheduledTask(name: "清理旧日志", kind: .folder, frequency: .monthly,
                      folderPath: "~/Library/Logs", pattern: "*", minAgeDays: 30),
        ScheduledTask(name: "清理 Xcode DerivedData", kind: .folder, frequency: .weekly,
                      folderPath: "~/Library/Developer/Xcode/DerivedData", pattern: "*", minAgeDays: 7),
    ]
}

public struct ScheduleFile: Codable, Sendable {
    public var schemaVersion: Int = 1
    public var tasks: [ScheduledTask] = []
    public init(tasks: [ScheduledTask] = []) { self.tasks = tasks }
}

public struct ScheduleStore: Sendable {
    public var url: URL
    public init(url: URL = AppPaths.supportDirectory().appendingPathComponent("schedules.json")) { self.url = url }

    public func load() -> [ScheduledTask] {
        guard let data = try? Data(contentsOf: url),
              let file = try? JSONStore.decoder.decode(ScheduleFile.self, from: data) else { return [] }
        // 旧文件缺 createdAt：补上并写回，免得每次读取都从「现在」重新算
        if String(decoding: data, as: UTF8.self).contains("\"createdAt\"") == false, !file.tasks.isEmpty {
            try? save(file.tasks)
        }
        return file.tasks
    }

    public func save(_ tasks: [ScheduledTask]) throws {
        try JSONStore.save(ScheduleFile(tasks: tasks), to: url)
    }

    /// 只更新运行结果，不覆盖用户在别处改过的其他字段
    public func updateResult(of task: ScheduledTask) throws {
        var tasks = load()
        guard let i = tasks.firstIndex(where: { $0.id == task.id }) else { return }
        tasks[i].lastRun = task.lastRun
        tasks[i].lastFreedBytes = task.lastFreedBytes
        tasks[i].lastMessage = task.lastMessage
        try save(tasks)
    }
}

/// 执行定时任务。应用打开时由应用调用，关闭时由后台登录项（whisk schedule run）调用。
public struct ScheduleRunner: Sendable {
    public var home: URL
    public var settings: AppSettings
    public var cleaner: Cleaner

    public init(home: URL = FileManager.default.homeDirectoryForCurrentUser, settings: AppSettings = .load(), cleaner: Cleaner? = nil) {
        self.home = home
        self.settings = settings
        self.cleaner = cleaner ?? Cleaner(policy: SafetyPolicy(home: home, excludedPaths: settings.excludedPaths))
    }

    /// 预览：现在运行会清理哪些条目
    public func matches(for task: ScheduledTask, now: Date = .now, runningBundleIDs: Set<String> = []) async -> [CleanItem] {
        switch task.kind {
        case .smartScan:
            let ctx = ScanContext(home: home, now: now, excludedPaths: settings.excludedPaths, runningBundleIDs: runningBundleIDs)
            let report = await JunkScanner.withUserRules(at: AppPaths.userRulesFile(home: home)).scan(context: ctx)
            // 定时任务从不碰需要确认的条目，也不清空废纸篓
            return report.items.filter { $0.risk == .safe && !$0.requiresPermanentDelete }
        case .folder:
            return folderMatches(task, now: now)
        }
    }

    func folderMatches(_ task: ScheduledTask, now: Date) -> [CleanItem] {
        let base = PathTools.expand(task.folderPath.trimmingCharacters(in: .whitespaces), home: home)
        guard !base.isEmpty else { return [] }
        let policy = SafetyPolicy(home: home, excludedPaths: settings.excludedPaths)
        let patterns = task.patterns
        let cutoff = now.addingTimeInterval(-Double(task.minAgeDays) * 86400)
        var result: [CleanItem] = []

        func consider(path: String, name: String, isDirectory: Bool, modified: Date?) {
            guard name != ".DS_Store", name != ".localized" else { return }
            guard patterns.contains(where: { PathTools.fnmatch($0, name) }) else { return }
            if task.minAgeDays > 0, let modified, modified > cutoff { return }
            guard (try? policy.check(path)) != nil else { return }
            result.append(CleanItem(path: path, size: 0, category: .largeFile, risk: .safe, source: "schedule",
                                    isDirectory: isDirectory, modified: modified, note: task.name))
        }

        if task.recursive {
            // 递归模式只删文件，不删文件夹，避免误删整个目录树
            DiskUsage.walk(roots: [base]) { e, _ in
                if Task.isCancelled { return .stop }
                if e.isDirectory { return e.name.hasPrefix(".") && e.path != base ? .skip : .next }
                consider(path: e.path, name: e.name, isDirectory: false, modified: e.modified)
                return .next
            }
        } else {
            let fm = FileManager.default
            for name in (try? fm.contentsOfDirectory(atPath: base)) ?? [] {
                let p = base + "/" + name
                guard let attrs = try? fm.attributesOfItem(atPath: p), attrs[.type] as? FileAttributeType != .typeSymbolicLink else { continue }
                consider(path: p, name: name, isDirectory: attrs[.type] as? FileAttributeType == .typeDirectory,
                         modified: attrs[.modificationDate] as? Date)
            }
        }
        return result
    }

    /// 运行一个任务，返回清理记录（不会写历史，由调用方决定）
    public func run(_ task: ScheduledTask, now: Date = .now, runningBundleIDs: Set<String> = []) async -> (task: ScheduledTask, record: CleanRecord) {
        var items = await matches(for: task, now: now, runningBundleIDs: runningBundleIDs)
        if task.kind == .folder {
            let sizes = await DiskUsage.allocatedSizes(ofPaths: items.map(\.path))
            for i in items.indices { items[i].size = sizes[items[i].path] ?? 0 }
        }
        var record = cleaner.clean(items, mode: task.mode, origin: "schedule")
        record.metadata["taskName"] = .string(task.name)
        record.metadata["taskID"] = .string(task.id.uuidString)
        var updated = task
        updated.lastRun = now
        updated.lastFreedBytes = record.freedBytes
        updated.lastMessage = record.failures.isEmpty
            ? "清理 \(record.entries.count) 项，释放 \(ByteFormat.string(record.freedBytes))"
            : "清理 \(record.entries.count) 项，\(record.failures.count) 项失败"
        return (updated, record)
    }

    /// 运行所有到期的任务，写入历史和任务结果
    public func runDue(store: ScheduleStore = ScheduleStore(), history: HistoryStore = HistoryStore(),
                       now: Date = .now, runningBundleIDs: Set<String> = []) async -> [(ScheduledTask, CleanRecord)] {
        var done: [(ScheduledTask, CleanRecord)] = []
        for task in store.load() where task.isDue(at: now) {
            let (updated, record) = await run(task, now: now, runningBundleIDs: runningBundleIDs)
            try? history.append(record)
            try? store.updateResult(of: updated)
            done.append((updated, record))
        }
        return done
    }
}
