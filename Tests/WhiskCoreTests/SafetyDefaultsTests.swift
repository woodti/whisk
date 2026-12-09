import Foundation
import Testing
@testable import WhiskCore

/// 来自真实使用的回归：清理一次后再扫描，废纸篓被默认勾选，导致刚移进去的文件被永久删除。
@Suite struct SafetyDefaultsTests {
    @Test func trashIsNeverSelectedByDefault() async throws {
        let home = try FakeHome()
        try home.file(".Trash/old.dmg")
        let report = await JunkScanner().scan(context: ScanContext(home: home.url))
        let trash = try #require(report.items.first { $0.category == .trash })
        #expect(trash.requiresPermanentDelete)
        #expect(!report.defaultSelection.contains(trash.path))
    }

    @Test func cachesOfRunningAppsAreSkipped() async throws {
        let home = try FakeHome()
        try home.file("Library/Caches/com.example.running/db")
        try home.file("Library/Caches/com.example.idle/db")
        let report = await JunkScanner().scan(context: ScanContext(home: home.url, runningBundleIDs: ["com.example.running"]))
        let names = Set(report.items.map { ($0.path as NSString).lastPathComponent })
        #expect(names.contains("com.example.idle"))
        #expect(!names.contains("com.example.running"))
        #expect(report.metadata["skippedCachesAppRunning"] == .array([.string("com.example.running")]))
    }

    @Test func undoableCountIgnoresFilesGoneFromTrash() {
        let record = CleanRecord(mode: .trash, origin: "t", entries: [
            CleanEntry(originalPath: "/a", trashedPath: "/trash/a", size: 1, category: .logs),
            CleanEntry(originalPath: "/b", trashedPath: "/trash/b", size: 1, category: .logs),
            CleanEntry(originalPath: "/c", trashedPath: "/trash/c", size: 1, category: .logs, restored: true),
        ], failures: [])
        #expect(record.undoableCount { $0 == "/trash/a" } == 1)
        #expect(record.undoableCount { _ in false } == 0)
    }
}

@Suite struct HistoryPurgeTests {
    @Test func emptyingTrashInvalidatesOlderUndoAndIsNotCountedTwice() throws {
        let home = try FakeHome()
        let store = HistoryStore(url: home.url.appendingPathComponent("history.json"))
        let first = CleanRecord(mode: .trash, origin: "t", entries: [
            CleanEntry(originalPath: "/c/a", trashedPath: "/T/a", size: 100, category: .systemCache),
            CleanEntry(originalPath: "/c/b", trashedPath: "/T/b", size: 50, category: .systemCache),
        ], failures: [])
        try store.append(first)
        // 第二次：永久删除了废纸篓里的 /T/a，又把新生成的缓存移到了同名的 /T/b
        let second = CleanRecord(mode: .trash, origin: "t", entries: [
            CleanEntry(originalPath: "/T/a", trashedPath: nil, size: 100, category: .trash),
            CleanEntry(originalPath: "/c/b", trashedPath: "/T/b", size: 10, category: .systemCache),
        ], failures: [])
        try store.append(second)

        let records = store.load()
        #expect(records.count == 2)
        #expect(!records[1].canUndo)
        #expect(records[0].canUndo)
        #expect(CleanRecord.totalFreed(records) == 160)

        let undone = Cleaner.undo(records[1])
        #expect(undone.failures.count == 2)
        #expect(undone.failures.allSatisfy { $0.reason.contains("永久删除") })
    }
}
