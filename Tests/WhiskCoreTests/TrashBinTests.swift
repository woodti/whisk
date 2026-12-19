import Foundation
import Testing
@testable import WhiskCore

@Suite struct TrashBinTests {
    let gb: Int64 = 1_000_000_000

    @Test func snapshotCountsOnlyWhatWillBeDeleted() async throws {
        let home = try FakeHome()
        try home.file(".Trash/old.zip", bytes: 100_000)
        try home.file(".Trash/folder/a.bin", bytes: 50_000)
        try home.file(".Trash/keep.mov", bytes: 80_000)
        try home.file(".Trash/.DS_Store")
        let policy = SafetyPolicy(home: home.url, excludedPaths: ["~/.Trash/keep.mov"])

        let snapshot = try #require(await TrashBin.snapshot(policy: policy))
        #expect(Set(snapshot.items.map(\.name)) == ["old.zip", "folder"])
        #expect(snapshot.size >= 150_000 && snapshot.size < 230_000)

        let record = Cleaner(policy: policy).clean(snapshot.items, mode: .permanent, origin: "trash")
        #expect(record.failures.isEmpty)
        #expect(!home.exists(".Trash/old.zip") && !home.exists(".Trash/folder"))
        #expect(home.exists(".Trash/keep.mov"))
        #expect(await TrashBin.snapshot(policy: policy)?.items.isEmpty == true)
    }

    @Test func emptyingOnlyRemovesLinksNotTheirTargets() async throws {
        let home = try FakeHome()
        let target = try home.file("Documents/report.txt")
        try home.dir(".Trash")
        try FileManager.default.createSymbolicLink(atPath: home.path + "/.Trash/link", withDestinationPath: target)
        let policy = SafetyPolicy(home: home.url)

        let snapshot = try #require(await TrashBin.snapshot(policy: policy))
        _ = Cleaner(policy: policy).clean(snapshot.items, mode: .permanent, origin: "trash")
        #expect(home.exists("Documents/report.txt"))
        #expect(await TrashBin.snapshot(policy: policy)?.items.isEmpty == true)
    }

    @Test func unreadableTrashIsNotReportedAsEmpty() async throws {
        let home = try FakeHome()
        #expect(await TrashBin.snapshot(policy: SafetyPolicy(home: home.url)) == nil)
    }

    @Test func remindsAtThresholdAndStaysQuietAfterDismissal() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        var reminder = TrashReminder()
        #expect(!reminder.shouldRemind(size: gb - 1, threshold: gb, now: now))
        #expect(reminder.shouldRemind(size: gb, threshold: gb, now: now))

        reminder.dismiss(size: 3 * gb, now: now)
        #expect(!reminder.shouldRemind(size: 3 * gb, threshold: gb, now: now))
        #expect(!reminder.shouldRemind(size: 4 * gb - 1, threshold: gb, now: now))
        #expect(reminder.shouldRemind(size: 4 * gb, threshold: gb, now: now)) // 又多了一个阈值
        #expect(reminder.shouldRemind(size: 3 * gb, threshold: gb, now: now + TrashReminder.quietPeriod))

        reminder.reset()
        #expect(reminder.shouldRemind(size: gb, threshold: gb, now: now))
    }

    @Test func settingsFromOlderVersionsGetReminderDefaults() throws {
        let old = Data(#"{"schemaVersion":1,"largeFileThresholdMB":100}"#.utf8)
        let s = try JSONStore.decoder.decode(AppSettings.self, from: old)
        #expect(s.trashReminderEnabled)
        #expect(s.trashReminderThresholdMB == 1000)
        #expect(s.largeFileThresholdMB == 100)
    }
}
