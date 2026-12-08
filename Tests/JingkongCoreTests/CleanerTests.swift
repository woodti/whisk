import Foundation
import Testing
@testable import JingkongCore

@Suite struct CleanerTests {
    @Test func safetyPolicyBlocksProtectedLocations() throws {
        let home = try FakeHome()
        let policy = SafetyPolicy(home: home.url, excludedPaths: ["~/keep"])
        func blocked(_ p: String) -> Bool { (try? policy.check(p, mustExist: false)) == nil }

        #expect(blocked("/System/Library"))
        #expect(blocked("/usr/bin"))
        #expect(blocked(home.path))
        #expect(blocked(home.path + "/Documents"))
        #expect(blocked(home.path + "/Library/Caches"))
        #expect(blocked(home.path + "/Library/Keychains/login.keychain-db"))
        #expect(blocked(home.path + "/Library/Mobile Documents/com~apple~CloudDocs/a.txt"))
        #expect(blocked(home.path + "/Pictures/Photos Library.photoslibrary"))
        #expect(blocked(home.path + "/keep/a"))
        #expect(blocked(home.path + "/Library/Caches/../../Documents"))
        #expect(blocked("relative/path"))
        #expect(blocked("/Applications/Utilities")) // 不是 .app

        #expect(!blocked(home.path + "/Library/Caches/com.example"))
        #expect(!blocked(home.path + "/Downloads/a.dmg"))
        #expect(!blocked("/Applications/Foo.app"))
    }

    @Test func cleanMovesToTrashRecordsAndUndoes() throws {
        let home = try FakeHome()
        let target = try home.file("Library/Caches/com.example/data")
        let parent = (target as NSString).deletingLastPathComponent
        let fakeTrash = try home.dir("FakeTrash")
        // 测试里不碰真正的废纸篓，用移动到临时目录代替
        let cleaner = Cleaner(policy: SafetyPolicy(home: home.url)) { url in
            let dest = URL(fileURLWithPath: fakeTrash).appendingPathComponent(url.lastPathComponent)
            try FileManager.default.moveItem(at: url, to: dest)
            return dest
        }
        let item = CleanItem(path: parent, size: 10_000, category: .systemCache, risk: .safe, source: "t", isDirectory: true)
        let blocked = CleanItem(path: home.path + "/Documents", size: 1, category: .largeFile, risk: .caution, source: "t", isDirectory: true)
        try home.dir("Documents")

        let record = cleaner.clean([item, blocked], mode: .trash, origin: "test")
        #expect(record.entries.count == 1)
        #expect(record.failures.count == 1)
        #expect(record.freedBytes == 10_000)
        #expect(record.canUndo)
        #expect(!home.exists("Library/Caches/com.example"))
        #expect(home.exists("Documents"))

        let (restored, failures) = Cleaner.undo(record)
        #expect(failures.isEmpty)
        #expect(restored.entries.allSatisfy { $0.restored })
        #expect(!restored.canUndo)
        #expect(home.exists("Library/Caches/com.example/data"))
    }

    @Test func permanentDeleteForTrashItems() throws {
        let home = try FakeHome()
        let p = try home.file(".Trash/old.zip")
        let cleaner = Cleaner(policy: SafetyPolicy(home: home.url)) { _ in throw CocoaError(.featureUnsupported) }
        let item = CleanItem(path: p, size: 1, category: .trash, risk: .safe, source: "trash", isDirectory: false, requiresPermanentDelete: true)
        let record = cleaner.clean([item], mode: .trash, origin: "test")
        #expect(record.entries.first?.trashedPath == nil)
        #expect(!home.exists(".Trash/old.zip"))
    }

    @Test func historyAndSettingsRoundTrip() throws {
        let home = try FakeHome()
        let store = HistoryStore(url: home.url.appendingPathComponent("h/history.json"))
        let record = CleanRecord(mode: .trash, origin: "t",
                                 entries: [CleanEntry(originalPath: "/a", trashedPath: "/b", size: 5, category: .logs)], failures: [])
        try store.append(record)
        var loaded = try #require(store.load().first)
        #expect(loaded.id == record.id)
        loaded.entries[0].restored = true
        try store.replace(loaded)
        #expect(store.load().first?.canUndo == false)

        // 旧版本/缺字段的设置也能读
        let url = home.url.appendingPathComponent("settings.json")
        try Data(#"{"cleanMode":"permanent"}"#.utf8).write(to: url)
        let s = AppSettings.load(from: url)
        #expect(s.cleanMode == .permanent)
        #expect(s.largeFileThresholdMB == 500)
    }
}
