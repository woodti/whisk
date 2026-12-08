import Foundation
import Testing
@testable import JingkongCore

@Suite struct ScheduleTests {
    func runner(_ home: FakeHome, trash: String) -> ScheduleRunner {
        let cleaner = Cleaner(policy: SafetyPolicy(home: home.url)) { url in
            let dest = URL(fileURLWithPath: trash).appendingPathComponent(UUID().uuidString + url.lastPathComponent)
            try FileManager.default.moveItem(at: url, to: dest)
            return dest
        }
        return ScheduleRunner(home: home.url, settings: AppSettings(), cleaner: cleaner)
    }

    @Test func folderTaskMatchesPatternAndAge() async throws {
        let home = try FakeHome()
        let old = Date.now.addingTimeInterval(-20 * 86400)
        try home.file("Downloads/a.dmg", modified: old)
        try home.file("Downloads/b.PKG", modified: old)
        try home.file("Downloads/new.dmg")
        try home.file("Downloads/keep.txt", modified: old)
        try home.file("Downloads/sub/c.dmg", modified: old)
        let trash = try home.dir("FakeTrash")
        let task = ScheduledTask(name: "t", kind: .folder, frequency: .weekly, folderPath: "~/Downloads",
                                 pattern: "*.dmg, *.pkg", minAgeDays: 14)
        let r = runner(home, trash: trash)

        let names = Set(await r.matches(for: task).map(\.name))
        #expect(names == ["a.dmg", "b.PKG"])

        var deep = task
        deep.recursive = true
        #expect(Set(await r.matches(for: deep).map(\.name)) == ["a.dmg", "b.PKG", "c.dmg"])

        let (updated, record) = await r.run(task)
        #expect(record.entries.count == 2)
        #expect(record.origin == "schedule")
        #expect(updated.lastRun != nil)
        #expect(!updated.isDue())
        #expect(home.exists("Downloads/new.dmg"))
        #expect(home.exists("Downloads/keep.txt"))
    }

    @Test func folderTaskCannotEscapeSafetyPolicy() async throws {
        let home = try FakeHome()
        try home.file("Library/Keychains/login.keychain-db")
        try home.file("Documents/report.pages")
        let r = runner(home, trash: try home.dir("FakeTrash"))
        let keychain = ScheduledTask(name: "k", kind: .folder, frequency: .daily, folderPath: "~/Library/Keychains")
        #expect(await r.matches(for: keychain).isEmpty)
        // 根目录下的 Documents 文件夹本身受保护，里面的文件可以（用户明确指定）
        let homeAll = ScheduledTask(name: "h", kind: .folder, frequency: .daily, folderPath: "~")
        #expect(!(await r.matches(for: homeAll).contains { $0.name == "Documents" }))
    }

    @Test func smartScanTaskOnlyTakesSafeItems() async throws {
        let home = try FakeHome()
        try home.file("Library/Caches/com.example/x")
        try home.file("Library/Developer/Xcode/Archives/2026/a.xcarchive/x")
        try home.file(".Trash/old")
        let r = runner(home, trash: try home.dir("FakeTrash"))
        let items = await r.matches(for: ScheduledTask(name: "s", kind: .smartScan, frequency: .weekly))
        #expect(items.map(\.name) == ["com.example"])
    }

    @Test func dueAndStoreRoundTrip() throws {
        let home = try FakeHome()
        var t = ScheduledTask(name: "t", kind: .folder, frequency: .daily, folderPath: "~/x")
        #expect(t.isDue())
        t.lastRun = .now.addingTimeInterval(-3600)
        #expect(!t.isDue())
        #expect(t.isDue(at: .now.addingTimeInterval(86400)))
        t.enabled = false
        #expect(!t.isDue(at: .distantFuture))
        #expect(t.patterns == ["*"])

        let store = ScheduleStore(url: home.url.appendingPathComponent("s.json"))
        try store.save([t])
        var changed = t
        changed.name = "被覆盖"
        changed.lastMessage = "ok"
        try store.updateResult(of: changed)
        let loaded = try #require(store.load().first)
        #expect(loaded.name == "t")
        #expect(loaded.lastMessage == "ok")
    }
}
