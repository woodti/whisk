import Foundation
import Testing
@testable import WhiskCore

@Suite struct ScannerTests {
    @Test func diskUsageCountsAllocatedBlocksAndHardLinksOnce() async throws {
        let home = try FakeHome()
        let a = try home.file("d/a.bin", bytes: 100_000)
        try home.file("d/sub/b.bin", bytes: 50_000)
        let one = await DiskUsage.allocatedSize(ofPath: a)
        #expect(one >= 100_000)
        try FileManager.default.linkItem(atPath: a, toPath: home.path + "/d/a-link.bin")
        let total = await DiskUsage.allocatedSize(ofPath: home.path + "/d")
        #expect(total >= 150_000)
        #expect(total < 150_000 + one) // 硬链接不重复统计
    }

    @Test func specificRulesClaimPathsBeforeGenericCaches() async throws {
        let home = try FakeHome()
        try home.file("Library/Caches/Homebrew/x.tar.gz")
        try home.file("Library/Caches/com.example.app/cache.db")
        try home.file("Library/Caches/Google/Chrome/Default/data")
        try home.file("Library/Caches/com.apple.bird/keep")
        try home.file("Library/Logs/Foo/foo.log")
        let report = await JunkScanner().scan(context: ScanContext(home: home.url))
        let paths = Set(report.items.map { PathTools.abbreviate($0.path, home: home.url) })

        #expect(paths.contains("~/Library/Caches/Homebrew"))
        #expect(report.items.first { $0.path.hasSuffix("Homebrew") }?.source == "homebrew.cache")
        #expect(paths.contains("~/Library/Caches/com.example.app"))
        #expect(paths.contains("~/Library/Caches/Google/Chrome"))
        // 包含被认领路径的父目录不应再出现，避免重复统计
        #expect(!paths.contains("~/Library/Caches/Google"))
        // 系统服务缓存在排除名单里
        #expect(!paths.contains("~/Library/Caches/com.apple.bird"))
        #expect(paths.contains("~/Library/Logs/Foo"))
    }

    @Test func runningAppSkipsBrowserRuleWithoutFallingIntoGenericCaches() async throws {
        let home = try FakeHome()
        try home.file("Library/Caches/Google/Chrome/data")
        let ctx = ScanContext(home: home.url, runningBundleIDs: ["com.google.Chrome"])
        let report = await JunkScanner().scan(context: ctx)
        #expect(report.items.isEmpty)
        #expect(report.metadata["skippedRulesAppRunning"] != nil)
    }

    @Test func runningAppWithoutCacheIsNotReportedAsSkipped() async throws {
        let home = try FakeHome()
        try home.file("Library/Caches/com.example.app/data")
        let ctx = ScanContext(home: home.url, runningBundleIDs: ["com.google.Chrome"])
        let report = await JunkScanner().scan(context: ctx)
        #expect(report.metadata["skippedRulesAppRunning"] == nil)
    }

    @Test func leftoversAreLabelledByLocation() async throws {
        let home = try FakeHome()
        try home.file("Library/Caches/com.example.Notes/a")
        try home.file("Library/Containers/com.example.Notes/b")
        let app = InstalledApp(path: "/Applications/Notes Pro.app", name: "Notes Pro", bundleID: "com.example.Notes",
                               version: nil, size: 0, lastUsed: nil, fromAppStore: false)
        let notes = await LeftoverFinder(home: home.url).leftovers(for: app).compactMap(\.note)
        #expect(Set(notes) == ["缓存", "沙盒容器"])
    }

    @Test func ruleManagedCachesAreNotOrphans() async throws {
        let home = try FakeHome()
        try home.file("Library/Caches/org.swift.swiftpm/a")
        try home.file("Library/Caches/com.gonevendor.zzapp/b")
        let orphans = await LeftoverFinder(home: home.url).orphans(installed: []).map { ($0.path as NSString).lastPathComponent }
        #expect(orphans == ["com.gonevendor.zzapp"])
    }

    @Test func patternAgeAndWhitelistAreRespected() async throws {
        let home = try FakeHome()
        let old = Date.now.addingTimeInterval(-10 * 86400)
        try home.file("Downloads/old.dmg", modified: old)
        try home.file("Downloads/new.dmg")
        try home.file("Downloads/notes.txt", modified: old)
        try home.file("Library/Logs/Keep/a.log")
        let ctx = ScanContext(home: home.url, excludedPaths: ["~/Library/Logs/Keep"])
        let report = await JunkScanner().scan(context: ctx)
        let names = Set(report.items.map(\.name))
        #expect(names == ["old.dmg"])
        #expect(report.items.first?.risk == .caution)
        #expect(report.defaultSelection.isEmpty)
    }

    @Test func userRulesOverrideBuiltins() throws {
        let home = try FakeHome()
        let url = home.url.appendingPathComponent("rules.json")
        let json = #"{"schemaVersion":1,"rules":[{"id":"user.logs","category":"logs","title":"x","targets":[{"path":"~/x","mode":"itself"}]}]}"#
        try Data(json.utf8).write(to: url)
        let scanner = JunkScanner.withUserRules(at: url)
        let rule = try #require(scanner.rules.first { $0.id == "user.logs" })
        #expect(rule.title == "x")
        #expect(rule.risk == .caution) // 用户规则未写风险时默认需确认
        #expect(scanner.rules.filter { $0.id == "user.logs" }.count == 1)
    }

    @Test func projectArtifactsNeedMarkerFiles() async throws {
        let home = try FakeHome()
        try home.file("code/web/package.json", bytes: 10)
        try home.file("code/web/node_modules/left-pad/index.js")
        try home.file("code/web/node_modules/a/node_modules/b/index.js")
        try home.file("code/random/node_modules/x.js") // 没有 package.json
        try home.file("code/tool/Package.swift", bytes: 10)
        try home.file("code/tool/.build/debug/tool")
        try home.file("Library/foo/node_modules/x.js")
        let items = await ProjectArtifactFinder(home: home.url).find()
        let rel = Set(items.map { PathTools.abbreviate($0.path, home: home.url) })
        #expect(rel == ["~/code/web/node_modules", "~/code/tool/.build"])
    }

    @Test func largeFilesSkipLibraryAndPackages() async throws {
        let home = try FakeHome()
        try home.file("Movies/big.mov", bytes: 300_000)
        try home.file("Movies/small.mov", bytes: 1_000)
        try home.file("Library/big.cache", bytes: 300_000)
        try home.file("Pictures/Lib.photoslibrary/originals/a.heic", bytes: 300_000)
        let items = await LargeFileFinder(minSize: 200_000, home: home.url).find()
        #expect(items.map(\.name) == ["big.mov"])
    }

    @Test func spaceLensSortsChildrenBySize() async throws {
        let home = try FakeHome()
        try home.file("a/small", bytes: 1_000)
        try home.file("b/big", bytes: 200_000)
        let nodes = await SpaceLens.children(of: home.path)
        #expect(nodes.map(\.name) == ["b", "a"])
    }

    @Test func byteParsing() {
        #expect(ByteFormat.parse("500MB") == 500_000_000)
        #expect(ByteFormat.parse("1.5G") == 1_500_000_000)
        #expect(ByteFormat.parse("200") == 200_000_000)
        #expect(ByteFormat.parse("abc") == nil)
    }
}
