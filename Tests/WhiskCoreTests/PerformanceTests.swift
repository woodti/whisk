import Foundation
import Testing
@testable import WhiskCore

/// 为速度和内存改写过的代码，结果必须和朴素写法一致
@Suite struct PerformanceTests {
    @Test func parallelSizesAgreeWithHardLinks() async throws {
        let home = try FakeHome()
        try home.file("big/a/one.bin", bytes: 200_000)
        try home.file("big/b/two.bin", bytes: 300_000)
        try home.file("big/top.bin", bytes: 50_000)
        // 同一个文件的硬链接分在两个子文件夹里，拆开统计后也只能算一次
        try FileManager.default.linkItem(atPath: home.path + "/big/a/one.bin", toPath: home.path + "/big/b/link.bin")
        let single = try home.file("single.bin", bytes: 70_000)
        let paths = [home.path + "/big", single, home.path + "/missing"]

        let whole = await DiskUsage.allocatedSizes(ofPaths: paths)
        #expect(whole[home.path + "/big"] == slowSize(home.path + "/big"))
        #expect(whole[home.path + "/big"]! < 700_000)
        #expect(whole[single]! >= 70_000)
    }

    /// 单线程逐个文件 stat 的朴素写法
    func slowSize(_ path: String) -> Int64 {
        var seen = Set<ino_t>()
        var total: Int64 = 0
        DiskUsage.walk(roots: [path]) { e, st in
            if e.isDirectory || st.st_nlink == 1 || seen.insert(st.st_ino).inserted { total += e.size }
            return .next
        }
        return total
    }

    /// 造一棵有硬链接、符号链接、隐藏文件、中文名、深层目录和平铺大目录的树
    func makeTree() throws -> FakeHome {
        let home = try FakeHome()
        for i in 0..<30 {
            try home.file("t/d\(i % 5)/子目录 \(i % 3)/x/y/z/f\(i).bin", bytes: 1000 * (i + 1))
            try home.file("t/d\(i % 5)/.hidden\(i)", bytes: 9000)
        }
        for i in 0..<3000 { try home.file("t/flat/文件-\(i)-\(String(repeating: "n", count: i % 60)).dat", bytes: i % 7 == 0 ? 5000 : 10) }
        let fm = FileManager.default
        try fm.linkItem(atPath: home.path + "/t/d0/子目录 0/x/y/z/f15.bin", toPath: home.path + "/t/d0/子目录 0/same.bin")
        try fm.linkItem(atPath: home.path + "/t/d0/子目录 0/x/y/z/f15.bin", toPath: home.path + "/t/d1/other.bin")
        try fm.createSymbolicLink(atPath: home.path + "/t/d2/loop", withDestinationPath: home.path + "/t")
        try home.dir("t/empty")
        return home
    }

    @Test func parallelWalkMatchesTheSimpleOne() async throws {
        let home = try makeTree()
        #expect(await DiskUsage.allocatedSize(ofPath: home.path + "/t") == slowSize(home.path + "/t"))
        #expect(await DiskUsage.allocatedSize(ofPath: home.path + "/t/flat") == slowSize(home.path + "/t/flat"))
    }

    @Test func spaceLensNestedFoldersMatchScanningThemDirectly() async throws {
        let home = try makeTree()
        let result = await SpaceLens.scan(home.path)
        #expect(result.nodes.map(\.size) == [slowSize(home.path + "/t")])
        #expect(result.nested[home.path + "/t"] != nil)
        #expect(result.nested[home.path + "/t/d0"] != nil)
        for (path, nodes) in result.nested {
            let direct = await SpaceLens.children(of: path)
            #expect(Set(nodes) == Set(direct), "\(path)")
            for node in nodes { #expect(node.size == slowSize(node.path), "\(node.path)") }
        }
    }

    @Test func spaceLensListsNamesBeforeSizes() async throws {
        let home = try makeTree()
        let updates = Updates()
        let result = await SpaceLens.scan(home.path + "/t") { updates.append($0) }
        let first = try #require(updates.all.first)
        #expect(Set(first.map(\.path)) == Set(result.nodes.map(\.path)))
        #expect(first.allSatisfy { $0.size == 0 })
    }

    final class Updates: @unchecked Sendable {
        private let lock = NSLock()
        private var values: [[DiskNode]] = []
        var all: [[DiskNode]] { lock.withLock { values } }
        func append(_ nodes: [DiskNode]) { lock.withLock { values.append(nodes) } }
    }

    @Test func unreadableFolderDoesNotStopTheScan() async throws {
        let home = try FakeHome()
        try home.file("t/ok.bin", bytes: 50_000)
        let locked = try home.dir("t/locked")
        try home.file("t/locked/secret.bin", bytes: 50_000)
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: locked)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: locked) }
        let size = await DiskUsage.allocatedSize(ofPath: home.path + "/t")
        #expect(size >= 50_000 && size < 100_000)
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
