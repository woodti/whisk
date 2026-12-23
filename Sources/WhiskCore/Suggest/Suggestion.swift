import Darwin
import Foundation

/// 一条清理建议：把扫描结果里同一类的东西合在一起，说清楚为什么能删、删了会怎样。
public struct Suggestion: Codable, Sendable, Identifiable, Equatable {
    public var id: String
    public var title: String
    public var reason: String
    public var symbol: String
    public var paths: [String]
    public var size: Int64
    /// 可以放心清理、默认勾选。同一类里需要确认的另成一条，不混在一起
    public var recommended: Bool
}

/// 退出某个应用之后还能清的缓存
public struct BlockedCache: Codable, Sendable, Identifiable, Equatable {
    public var bundleID: String
    public var size: Int64
    public var paths: [String]
    public var id: String { bundleID }
}

public struct SuggestionList: Codable, Sendable, Equatable {
    /// 能放心清的在前，其余按体积排
    public var suggestions: [Suggestion]
    public var blocked: [BlockedCache]

    public init(suggestions: [Suggestion] = [], blocked: [BlockedCache] = []) {
        self.suggestions = suggestions
        self.blocked = blocked
    }

    public var totalSize: Int64 { suggestions.reduce(0) { $0 + $1.size } }
}

/// 把扫描结果整理成建议。纯计算，不读磁盘。
public enum SuggestionBuilder {
    static let minSize: Int64 = 50_000_000
    static let simulatorIdleDays = 30
    static let projectIdleDays = 7

    private struct Group {
        var id: String, title: String, symbol: String
        var matches: (CleanItem) -> Bool
        var reason: ([CleanItem]) -> String
        /// 需要确认的那部分怎么说，不写就和上面一样
        var askTitle: String?
        var askReason: (([CleanItem]) -> String)?
    }

    public static func build(_ report: ScanReport) -> SuggestionList {
        let now = report.createdAt
        var rest = report.items
        var result: [Suggestion] = []
        for group in groups(now: now, all: report.items) {
            let mine = rest.filter(group.matches)
            guard !mine.isEmpty else { continue }
            rest.removeAll(where: group.matches)
            let safe = mine.filter { $0.risk == .safe && !$0.requiresPermanentDelete }
            let ask = mine.filter { $0.risk != .safe || $0.requiresPermanentDelete }
            for (items, recommended) in [(safe, true), (ask, false)] {
                let size = items.reduce(0) { $0 + $1.size }
                guard size >= minSize else { continue }
                result.append(Suggestion(
                    id: recommended ? group.id : group.id + ".ask", title: recommended ? group.title : group.askTitle ?? group.title,
                    reason: (recommended ? group.reason : group.askReason ?? group.reason)(items), symbol: group.symbol,
                    paths: items.map(\.path), size: size, recommended: recommended))
            }
        }
        result.sort { a, b in a.recommended != b.recommended ? a.recommended : (a.size, b.id) > (b.size, a.id) }
        let blocked = Dictionary(grouping: report.blocked.filter { $0.risk == .safe }, by: { $0.blockedBy ?? "" })
            .map { BlockedCache(bundleID: $0.key, size: $0.value.reduce(0) { $0 + $1.size }, paths: $0.value.map(\.path)) }
            .filter { !$0.bundleID.isEmpty && $0.size >= minSize }
            .sorted { ($0.size, $1.id) > ($1.size, $0.id) }
        return SuggestionList(suggestions: result, blocked: blocked)
    }

    private static func groups(now: Date, all: [CleanItem]) -> [Group] {
        func idle(_ item: CleanItem) -> Int { item.modified.map { Int(now.timeIntervalSince($0) / 86400) } ?? .max }
        let activeProjects = all.filter { $0.category == .projectArtifact && idle($0) < projectIdleDays }.count
        return [
            Group(id: "ai", title: "AI 另外找到的", symbol: "wand.and.sparkles",
                  matches: { $0.source == "ai.found" },
                  reason: { _ in "规则认不出、AI 判断可以清理的文件夹，展开看理由再决定" }),
            Group(id: "updates", title: "装完的更新包", symbol: "arrow.down.app",
                  matches: { $0.source == "app.update" },
                  reason: { "\(names($0) { $0.title?.components(separatedBy: " · ").first ?? $0.name })的更新已经装好，安装文件还留着" }),
            Group(id: "simulator.devices", title: "闲置的 iOS 模拟器", symbol: "iphone.slash",
                  matches: { $0.source == SimulatorFinder.deviceSource && idle($0) >= simulatorIdleDays },
                  reason: { "\($0.count) 台超过 \(simulatorIdleDays) 天没开过。清空后设备还在，像刚建好时一样" }),
            Group(id: "simulator.runtimes", title: "旧版本的模拟器系统", symbol: "square.stack.3d.down.right",
                  matches: { $0.source == SimulatorFinder.runtimeSource && idle($0) >= simulatorIdleDays },
                  reason: { "\(names($0) { ($0.title ?? "").replacingOccurrences(of: " 模拟器系统", with: "") })，最近一个月没用过，需要时能重新下载" }),
            Group(id: "projects", title: "放着没动的项目", symbol: "folder.badge.gearshape",
                  matches: { $0.category == .projectArtifact && idle($0) >= projectIdleDays },
                  reason: { items in
                      "\(items.count) 份依赖和构建产物，\(projectIdleDays) 天以上没动过，再用时能重新生成"
                          + (activeProjects > 0 ? "。最近在做的 \(activeProjects) 份没有算进来" : "")
                  }),
            Group(id: "archives", title: "Xcode 归档", symbol: "archivebox",
                  matches: { $0.source == "xcode.archives" },
                  reason: { _ in "以前打包的版本。已经上架的先留着，分析崩溃时要用；其余可以删" }),
            Group(id: "devcache", title: "开发工具的缓存", symbol: "hammer",
                  matches: { $0.category == .developer },
                  reason: { "主要是 \(names($0) { $0.note ?? $0.name })，需要时会重新下载或生成" },
                  askTitle: "开发工具下载的大件",
                  askReason: { "主要是 \(names($0) { $0.note ?? $0.name })，删了能重新下载，但要花些时间" }),
            Group(id: "caches", title: "浏览器和应用的缓存", symbol: "internaldrive",
                  matches: { [.browser, .systemCache, .logs].contains($0.category) },
                  reason: { "主要是 \(names($0) { cacheOwner($0) })，不影响登录状态和数据" },
                  askTitle: "应用存下的离线资源",
                  askReason: { "主要是 \(names($0) { cacheOwner($0) })，多半会重新下载。有内容还没同步的话先别删" }),
            Group(id: "downloads", title: "下载里用完的安装包", symbol: "shippingbox",
                  matches: { $0.category == .installers },
                  reason: { "\($0.count) 个，对应的应用已经装好，或者有一份一样的" },
                  askTitle: "下载里的安装包和压缩包",
                  askReason: { "\($0.count) 个，装过、解压过就可以删" }),
            Group(id: "leftovers", title: "已删除应用的残留", symbol: "puzzlepiece.extension",
                  matches: { $0.category == .appLeftover },
                  reason: { _ in "找不到对应的应用了，确认以后不再装回来就可以删" }),
            Group(id: "large", title: "很久没动的大文件", symbol: "doc.richtext",
                  matches: { $0.category == .largeFile },
                  reason: { "\($0.count) 个，超过半年没改过。不确定的可以先挪到移动硬盘" }),
            Group(id: "firmware", title: "iPhone 和 iPad 固件", symbol: "arrow.down.circle",
                  matches: { $0.source == "ios.updates" },
                  reason: { _ in "更新设备时下载的系统文件，更新完就没用了" }),
            Group(id: "ios", title: "iPhone 备份", symbol: "iphone",
                  matches: { $0.category == .iosData },
                  reason: { _ in "旧备份删掉后找不回来，先确认有更新的备份" }),
            Group(id: "trash", title: "废纸篓", symbol: "trash",
                  matches: { $0.category == .trash },
                  reason: { _ in "移进废纸篓的文件还占着空间，清空后才真正腾出来" }),
        ]
    }

    static func cacheOwner(_ item: CleanItem) -> String {
        if let title = item.title { return title.components(separatedBy: " · ").first ?? title }
        return item.category == .browser ? (item.note ?? item.name) : item.name
    }

    /// 按体积取前三个不重复的名字
    static func names(_ items: [CleanItem], _ name: (CleanItem) -> String) -> String {
        var sizes: [String: Int64] = [:]
        for item in items { sizes[name(item), default: 0] += item.size }
        let sorted = sizes.sorted { ($0.value, $1.key) > ($1.value, $0.key) }.map(\.key)
        return sorted.prefix(3).joined(separator: "、") + (sorted.count > 3 ? "等" : "")
    }
}

/// 内存不够时系统放在磁盘上的交换文件。删不了，重启后系统自己会清掉。
public enum SwapUsage {
    public static func current() -> Int64 {
        var usage = xsw_usage()
        var size = MemoryLayout<xsw_usage>.size
        guard sysctlbyname("vm.swapusage", &usage, &size, nil, 0) == 0 else { return 0 }
        return Int64(usage.xsu_total)
    }
}
