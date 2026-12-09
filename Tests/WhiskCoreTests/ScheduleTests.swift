import Foundation
import Testing
@testable import WhiskCore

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
        // 新建的任务不会立刻跑，等到下一个预定时刻
        #expect(!t.isDue())
        #expect(t.isDue(at: .now.addingTimeInterval(86400 + 60)))
        t.lastRun = .now
        #expect(!t.isDue())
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

    @Test func runTimesFollowChosenClock() throws {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "Asia/Shanghai")!
        func d(_ str: String) -> Date {
            let f = DateFormatter(); f.calendar = cal; f.timeZone = cal.timeZone; f.dateFormat = "yyyy-MM-dd HH:mm"
            return f.date(from: str)!
        }
        // 2026-12-08 是周二
        var daily = ScheduledTask(name: "d", kind: .smartScan, frequency: .daily, hour: 18, minute: 30, createdAt: d("2026-12-08 09:00"))
        #expect(daily.nextRun(calendar: cal) == d("2026-12-08 18:30"))
        #expect(!daily.isDue(at: d("2026-12-08 18:29"), calendar: cal))
        #expect(daily.isDue(at: d("2026-12-08 18:31"), calendar: cal))
        daily.lastRun = d("2026-12-08 18:31")
        #expect(daily.nextRun(calendar: cal) == d("2026-12-09 18:30"))
        // 睡眠错过三天：醒来补跑一次，之后回到正常节奏
        #expect(daily.isDue(at: d("2026-12-12 08:00"), calendar: cal))
        daily.lastRun = d("2026-12-12 08:00")
        #expect(daily.nextRun(calendar: cal) == d("2026-12-12 18:30"))

        let weekly = ScheduledTask(name: "w", kind: .smartScan, frequency: .weekly, hour: 9, minute: 0, weekday: 2,
                                   createdAt: d("2026-12-08 09:00"))
        #expect(weekly.nextRun(calendar: cal) == d("2026-12-14 09:00"))
        #expect(weekly.whenText == "每周一 9:00")

        let monthly = ScheduledTask(name: "m", kind: .smartScan, frequency: .monthly, hour: 22, minute: 15, dayOfMonth: 1,
                                    createdAt: d("2026-12-08 09:00"))
        #expect(monthly.nextRun(calendar: cal) == d("2027-01-01 22:15"))

        let hourly = ScheduledTask(name: "h", kind: .smartScan, frequency: .hourly, minute: 45, createdAt: d("2026-12-08 09:50"))
        #expect(hourly.nextRun(calendar: cal) == d("2026-12-08 10:45"))
    }

    @Test func legacyTasksWithoutTimeStartCountingFromNow() throws {
        let json = #"{"id":"6AD851B8-55F8-4C48-AA70-89586FB4FD38","name":"旧","kind":"folder","frequency":"weekly"}"#
        let t = try JSONDecoder().decode(ScheduledTask.self, from: Data(json.utf8))
        #expect(t.hour == 10 && t.weekday == 2)
        // 没运行过的旧任务从现在开始算，不会一读出来就跑
        #expect(!t.isDue())
    }
}
