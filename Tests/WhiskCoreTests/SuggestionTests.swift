import Foundation
import Testing
@testable import WhiskCore

@Suite struct SuggestionTests {
    let now = Date.now
    func daysAgo(_ n: Double) -> Date { now.addingTimeInterval(-n * 86400) }

    private func scanner(_ apps: [InstalledApp] = []) -> SmartScanner {
        SmartScanner(junk: JunkScanner(), simulatorControl: nil, installed: apps)
    }
    private func app(_ name: String, _ id: String, version: String? = nil) -> InstalledApp {
        InstalledApp(path: "/Applications/\(name).app", name: name, bundleID: id, version: version, size: 0, lastUsed: nil, fromAppStore: false)
    }
    private func rel(_ items: [CleanItem], _ home: FakeHome) -> Set<String> {
        Set(items.map { PathTools.abbreviate($0.path, home: home.url) })
    }

    @Test func findsBrowserCachesInsideApplicationSupport() async throws {
        let home = try FakeHome()
        let base = "Library/Application Support/"
        try home.file(base + "Notes/Cache/Cache_Data/f_1", bytes: 2_000_000)
        try home.file(base + "Notes/Partitions/main/Code Cache/js/a", bytes: 2_000_000)
        try home.file(base + "Notes/Service Worker/CacheStorage/x/y", bytes: 2_000_000)
        try home.file(base + "Notes/IndexedDB/data", bytes: 2_000_000)
        // 名字一样，里面不是浏览器缓存
        try home.file(base + "Painter/Cache/未保存的画.psd", bytes: 2_000_000)
        let items = await AppCacheFinder(home: home.url).find(running: [])
        #expect(rel(items, home) == [
            "~/\(base)Notes/Cache", "~/\(base)Notes/Partitions/main/Code Cache", "~/\(base)Notes/Service Worker/CacheStorage",
        ])
        #expect(items.first { $0.path.hasSuffix("CacheStorage") }?.risk == .caution)
        #expect(items.first { $0.path.hasSuffix("/Cache") }?.risk == .safe)
    }

    @Test func cachesOfRunningAppsAreOnlyOffered() async throws {
        let home = try FakeHome()
        let base = "Library/Application Support/"
        try home.file(base + "LarkShell/Cache/Cache_Data/a", bytes: 2_000_000)
        try home.file(base + "Locked/Cache/Cache_Data/a", bytes: 2_000_000)
        try FileManager.default.createSymbolicLink(atPath: home.path + "/" + base + "Locked/SingletonLock",
                                                   withDestinationPath: "some-mac.local-\(getpid())")
        try home.file("Library/Caches/com.example.busy/a", bytes: 2_000_000)
        let running = [RunningApp(bundleID: "com.electron.lark", names: ["飞书", "Lark"]), RunningApp(bundleID: "com.example.busy", names: ["Busy"])]
        let report = await scanner().scan(context: ScanContext(home: home.url, runningApps: running))
        // 锁还在、又认不出是谁的，干脆不列
        #expect(report.items.isEmpty)
        #expect(Set(report.blocked.compactMap(\.blockedBy)) == ["com.electron.lark", "com.example.busy"])
    }

    @Test func updatePackageIsStaleOnlyWhenThatVersionIsInstalled() async throws {
        let home = try FakeHome()
        let payload = "Library/Application Support/LarkShell/update/update.noindex/Lark.app/Contents/Info.plist"
        try home.file(payload)
        let plist: [String: Any] = ["CFBundleIdentifier": "com.electron.lark", "CFBundleShortVersionString": "7.1"]
        try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0).write(to: URL(fileURLWithPath: home.path + "/" + payload))
        let finder = StaleUpdateFinder(home: home.url)
        #expect(await finder.find(installed: [app("Lark", "com.electron.lark", version: "7.0")], running: []).isEmpty)
        let items = await finder.find(installed: [app("Lark", "com.electron.lark", version: "7.1")], running: [])
        #expect(items.map(\.name) == ["update.noindex"])
    }

    @Test func downloadsKnowsDuplicatesAndInstalledApps() async throws {
        let home = try FakeHome()
        let old = daysAgo(10)
        try home.file("Downloads/报告.pdf", modified: old)
        try home.file("Downloads/报告 (1).pdf", modified: old)
        try home.file("Downloads/图 (1).png", bytes: 500, modified: old)
        try home.file("Downloads/图.png", bytes: 400, modified: old)
        try home.file("Downloads/Painter-3.2-arm64.dmg", modified: old)
        try home.file("Downloads/Unknown-1.0.dmg", modified: old)
        let report = await scanner([app("Painter", "com.example.painter")]).scan(context: ScanContext(home: home.url, now: now))
        #expect(rel(report.items, home) == ["~/Downloads/报告 (1).pdf", "~/Downloads/Painter-3.2-arm64.dmg", "~/Downloads/Unknown-1.0.dmg"])
        #expect(Set(report.items.filter { $0.risk == .safe }.map(\.name)) == ["报告 (1).pdf", "Painter-3.2-arm64.dmg"])
    }

    private func device(_ home: FakeHome, _ udid: String, state: Int = 1, used: Date) throws {
        let dir = "Library/Developer/CoreSimulator/Devices/\(udid)"
        try home.file(dir + "/data/a", bytes: 300_000)
        let plist: [String: Any] = ["name": "iPhone 17", "runtime": "com.apple.CoreSimulator.SimRuntime.iOS-27-0", "state": state, "UDID": udid]
        let path = home.path + "/" + dir + "/device.plist"
        try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0).write(to: URL(fileURLWithPath: path))
        try FileManager.default.setAttributes([.modificationDate: used], ofItemAtPath: path)
    }

    @Test func simulatorsAreNeverSelectedAndGoThroughSimctl() async throws {
        let home = try FakeHome()
        let idle = UUID().uuidString, booted = UUID().uuidString
        try device(home, idle, used: daysAgo(40))
        try device(home, booted, state: 3, used: daysAgo(40))
        let items = await SimulatorFinder(home: home.url, now: now, control: nil, minSize: 1).find()
        let item = try #require(items.first)
        #expect(items.count == 1 && item.reference == idle && item.requiresPermanentDelete)
        #expect(item.title == "iPhone 17（iOS 27.0）")
        #expect(ScanReport(items: items).defaultSelection.isEmpty)

        nonisolated(unsafe) var erased: [String?] = []
        var cleaner = Cleaner(policy: SafetyPolicy(home: home.url))
        cleaner.simulator = { erased.append($0.reference) }
        let record = cleaner.clean(items, mode: .trash, origin: "t")
        #expect(erased == [idle])
        #expect(!record.canUndo && record.entries.count == 1)
        #expect(home.exists("Library/Developer/CoreSimulator/Devices/\(idle)/data/a"))

        cleaner.policy.excludedPaths = ["~/Library/Developer"]
        #expect(cleaner.clean(items, mode: .trash, origin: "t").failures.count == 1)
        #expect(erased.count == 1)
    }

    @Test func runtimesShareOneFileAndNewestIsKept() {
        func runtime(_ v: String, _ path: String, used: Date? = nil) -> SimulatorFinder.Runtime {
            .init(identifier: UUID().uuidString, runtimeIdentifier: "com.apple.CoreSimulator.SimRuntime.iOS-" + v.replacingOccurrences(of: ".", with: "-"),
                  version: v, path: path, sizeBytes: 8, deletable: true, lastUsedAt: used)
        }
        let list = [runtime("26.5", "/a"), runtime("26.5", "/a", used: daysAgo(50)), runtime("26.10", "/b"), runtime("9.3", "/c")]
        let items = SimulatorFinder.runtimeItems(list, devices: [], now: now).sorted { $0.path < $1.path }
        #expect(items.map(\.path) == ["/a", "/c"])
        #expect(items[0].size == 8 && items[0].reference?.split(separator: ",").count == 2)
        #expect(items[0].title == "iOS 26.5 模拟器系统")
    }

    @Test func recentCommitMeansTheProjectIsActive() async throws {
        let home = try FakeHome()
        for (name, commit) in [("active", 1.0), ("idle", 60.0)] {
            try home.file("code/\(name)/package.json", bytes: 10, modified: daysAgo(90))
            try home.file("code/\(name)/node_modules/a/index.js")
            try home.file("code/\(name)/.git/index", bytes: 10, modified: daysAgo(commit))
            for dir in ["node_modules", ""] {
                try FileManager.default.setAttributes([.modificationDate: daysAgo(90)], ofItemAtPath: home.path + "/code/\(name)/\(dir)")
            }
        }
        let items = await ProjectArtifactFinder(home: home.url).find(now: now)
        #expect(items.first { $0.path.contains("active") }?.risk == .caution)
        #expect(items.first { $0.path.contains("idle") }?.risk == .safe)
    }

    @Test func suggestionsPutSafeOnesFirstAndSkipActiveProjects() {
        func item(_ path: String, _ size: Int64, _ category: CleanCategory, _ risk: RiskLevel, days: Double = 0) -> CleanItem {
            CleanItem(path: path, size: size * 1_000_000, category: category, risk: risk, source: "t", isDirectory: true, modified: daysAgo(days))
        }
        var report = ScanReport(items: [
            item("/c", 100, .systemCache, .safe), item("/big", 9000, .largeFile, .caution, days: 300),
            item("/new", 5000, .projectArtifact, .caution, days: 1), item("/old", 700, .projectArtifact, .safe, days: 40),
            item("/offline", 80, .systemCache, .caution), item("/tiny", 3, .appLeftover, .caution),
        ], createdAt: now)
        var blocked = item("/chrome", 400, .browser, .safe)
        blocked.blockedBy = "com.google.Chrome"
        report.blocked = [blocked]
        let list = SuggestionBuilder.build(report)
        #expect(list.suggestions.map(\.id) == ["projects", "caches", "large.ask", "caches.ask"])
        #expect(list.suggestions[0].paths == ["/old"])
        #expect(list.suggestions[1].paths == ["/c"] && list.suggestions[1].recommended)
        #expect(list.suggestions[0].reason.contains("最近在做的 1 份没有算进来"))
        #expect(list.blocked == [BlockedCache(bundleID: "com.google.Chrome", size: 400_000_000, paths: ["/chrome"])])
    }

    @Test func batchesNeverRepeatAPath() async throws {
        let home = try FakeHome()
        // 同时符合「应用缓存」和「已删除应用的残留」
        try home.file("Library/Caches/com.gonevendor.zzapp/a", bytes: 100_000)
        try home.file("Library/Application Support/com.gonevendor.zzapp/a", bytes: 100_000)
        nonisolated(unsafe) var paths: [String] = []
        let report = await scanner().scan(context: ScanContext(home: home.url), onFound: { paths += $0.items.map(\.path) })
        #expect(paths.count == 2 && Set(paths).count == 2)
        #expect(Set(report.items.map(\.path)) == Set(paths))
    }

    @Test func unknownFoldersLeaveOutPersonalData() async throws {
        let home = try FakeHome()
        for p in ["Library/Application Support/Tool/engine", "Library/Application Support/Tool/conversations", ".tool/runtimes", ".claude/projects", ".ssh/keys",
                  ".tool/bin", ".agent/data/Conversations", "Library/Application Support/Busy/engine"] {
            try home.file(p + "/a", bytes: 300_000)
        }
        try home.file("Documents/稿子/a", bytes: 300_000)
        let items = await UnknownFolderFinder(home: home.url, minSize: 200_000).find(excluding: ScanReport(items: []), running: [RunningApp(bundleID: "com.example.busy", names: ["Busy"])])
        #expect(rel(items, home) == ["~/Library/Application Support/Tool/engine", "~/.tool/runtimes"])
        #expect(items.allSatisfy { $0.risk == .caution })
    }

    @Test func oldReportsStillDecode() throws {
        let json = #"{"items":[{"path":"/a","size":1,"category":"logs","risk":"safe","source":"x","isDirectory":false,"requiresPermanentDelete":false}]}"#
        let report = try JSONStore.decoder.decode(ScanReport.self, from: Data(json.utf8))
        #expect(report.blocked.isEmpty && report.items[0].title == nil)
    }
}
