import Foundation
import Testing
@testable import WhiskCore

/// 为速度和内存改写过的代码，结果必须和朴素写法一致
@Suite struct PerformanceTests {
    @Test func splitAndWholeSizesAgreeWithHardLinks() async throws {
        let home = try FakeHome()
        try home.file("big/a/one.bin", bytes: 200_000)
        try home.file("big/b/two.bin", bytes: 300_000)
        try home.file("big/top.bin", bytes: 50_000)
        // 同一个文件的硬链接分在两个子文件夹里，拆开统计后也只能算一次
        try FileManager.default.linkItem(atPath: home.path + "/big/a/one.bin", toPath: home.path + "/big/b/link.bin")
        let single = try home.file("single.bin", bytes: 70_000)
        let paths = [home.path + "/big", single, home.path + "/missing"]

        let whole = await DiskUsage.allocatedSizes(ofPaths: paths)
        let split = await DiskUsage.allocatedSizes(ofPaths: paths, splitLarge: true)
        #expect(whole == split)
        #expect(whole[home.path + "/big"] == DiskUsage.allocatedSize(atPath: home.path + "/big"))
        #expect(whole[home.path + "/big"]! < 700_000)
        #expect(whole[single]! >= 70_000)
    }

    @Test func walkReportsNamesAndFiltersFiles() throws {
        let home = try FakeHome()
        try home.file("文件夹/小.txt", bytes: 10)
        try home.file("文件夹/大 文件.bin", bytes: 500_000)
        var seen: [String: String] = [:]
        DiskUsage.walk(roots: [home.path], includeFile: { $0.st_size > 1000 }) { e, _ in
            seen[e.name] = e.path
            return .next
        }
        #expect(seen["大 文件.bin"] == home.path + "/文件夹/大 文件.bin")
        #expect(seen["文件夹"] == home.path + "/文件夹")
        #expect(seen[home.url.lastPathComponent] == home.path)
        #expect(seen["小.txt"] == nil)
    }

    @Test func historyMarksPurgedOnlyByNewerRecords() throws {
        let home = try FakeHome()
        let store = HistoryStore(url: home.url.appendingPathComponent("h.json"))
        func record(_ original: String, _ trashed: String?) -> CleanRecord {
            CleanRecord(mode: trashed == nil ? .permanent : .trash, origin: "t",
                        entries: [CleanEntry(originalPath: original, trashedPath: trashed, size: 1, category: .logs)], failures: [])
        }
        // 从新到旧：/t/b 先被永久删除，之后又有新文件放到 /t/b
        let records = [record("/x/b2", "/t/b"), record("/t/b", nil), record("/x/b", "/t/b"), record("/x/a", "/t/a")]
        try JSONStore.save(HistoryFile(records: records), to: store.url)
        let loaded = store.load()
        #expect(loaded[0].entries[0].purged != true)
        #expect(loaded[2].entries[0].purged == true)
        #expect(loaded[3].entries[0].purged != true)
        #expect(loaded[3].canRestore { $0 == "/t/a" })
        #expect(!loaded[2].canRestore { _ in true })
    }

    @Test func cancelledScanStopsEarly() async throws {
        let home = try FakeHome()
        for i in 0..<50 { try home.file("d\(i)/f.bin") }
        let paths = (0..<50).map { home.path + "/d\($0)" }
        let task = Task { () -> Int in
            while !Task.isCancelled { await Task.yield() }
            return await DiskUsage.allocatedSizes(ofPaths: paths).values.filter { $0 > 0 }.count
        }
        task.cancel()
        #expect(await task.value == 0)
    }
}
