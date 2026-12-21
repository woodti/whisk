import Foundation
import Testing
@testable import WhiskCore

@Suite struct SpaceLensCacheTests {
    func dir(_ path: String, _ size: Int64) -> DiskNode {
        DiskNode(path: path, name: (path as NSString).lastPathComponent, size: size, isDirectory: true)
    }

    @Test func removingItemsUpdatesEveryCachedLevelWithoutRescanning() {
        var cache = SpaceLensCache()
        cache.store([dir("/h/Library", 100), dir("/h/code", 50), dir("/h/.Trash", 30)], at: "/h")
        cache.store([dir("/h/Library/Caches", 60), dir("/h/Library/Logs", 40)], at: "/h/Library")
        cache.store([dir("/h/Library/Caches/a", 45), dir("/h/Library/Caches/b", 15)], at: "/h/Library/Caches")

        // 在 Caches 里删 a，在个人目录删 .Trash：一次批量
        cache.apply(removed: ["/h/Library/Caches/a": 45, "/h/.Trash": 30])

        #expect(cache.nodes(at: "/h")?.map(\.path) == ["/h/Library", "/h/code"])
        #expect(cache.nodes(at: "/h")?.first?.size == 55)
        #expect(cache.nodes(at: "/h")?[1].size == 50) // 重新按大小排序
        #expect(cache.nodes(at: "/h/Library")?.first { $0.name == "Caches" }?.size == 15)
        #expect(cache.nodes(at: "/h/Library")?.first?.name == "Logs")
        #expect(cache.nodes(at: "/h/Library/Caches")?.map(\.name) == ["b"])
    }

    @Test func deletedFolderIsDroppedFromCacheAndNestedPathsCountOnce() {
        var cache = SpaceLensCache()
        cache.store([dir("/h/code", 50)], at: "/h")
        cache.store([dir("/h/code/x", 20)], at: "/h/code")
        cache.store([dir("/h/code/x/y", 5)], at: "/h/code/x")

        cache.apply(removed: ["/h/code/x": 20, "/h/code/x/y": 5])

        #expect(cache.nodes(at: "/h")?.first?.size == 30)
        #expect(cache.nodes(at: "/h/code")?.isEmpty == true)
        #expect(cache.nodes(at: "/h/code/x") == nil)
    }

    @Test func similarNamesAreNotTreatedAsParents() {
        let nodes = SpaceLensCache.adjust([dir("/h/code", 50), dir("/h/code-old", 40)], removed: ["/h/code-old/a": 10])
        #expect(nodes.first { $0.name == "code" }?.size == 50)
        #expect(nodes.first { $0.name == "code-old" }?.size == 30)
    }

    @Test func movingToTrashKeepsTheHomeTotalHonest() {
        var cache = SpaceLensCache()
        cache.store([dir("/h/Library", 100), dir("/h/.Trash", 10)], at: "/h")
        cache.store([dir("/h/.Trash/old", 10)], at: "/h/.Trash")
        cache.store([dir("/h/Library/Caches", 60)], at: "/h/Library")

        cache.apply(removed: ["/h/Library/Caches": 60], added: ["/h/.Trash/Caches": 60])

        let home = cache.nodes(at: "/h") ?? []
        #expect(home.first { $0.name == "Library" }?.size == 40)
        #expect(home.first { $0.name == ".Trash" }?.size == 70)
        #expect(home.reduce(0) { $0 + $1.size } == 110)
        // 废纸篓这一层多了一项，下次进去重新统计
        #expect(cache.nodes(at: "/h/.Trash") == nil)
    }

    @Test func cacheKeepsTheMostRecentFolders() {
        var cache = SpaceLensCache(limit: 2)
        cache.store([], at: "/a")
        cache.store([], at: "/b")
        cache.store([], at: "/a")
        cache.store([], at: "/c")
        #expect(cache.nodes(at: "/a") != nil)
        #expect(cache.nodes(at: "/b") == nil)
        #expect(cache.nodes(at: "/c") != nil)
    }

    @Test func nestedFoldersFromOneScanStayInStepAfterDeleting() {
        var cache = SpaceLensCache()
        cache.store([dir("/h/Library", 100)], nested: ["/h/Library": [dir("/h/Library/Caches", 60)],
                                                       "/h/Library/Caches": [dir("/h/Library/Caches/a", 45)]], at: "/h")
        cache.apply(removed: ["/h/Library/Caches/a": 45])
        #expect(cache.nodes(at: "/h")?.first?.size == 55)
        #expect(cache.nodes(at: "/h/Library")?.first?.size == 15)
        #expect(cache.nodes(at: "/h/Library/Caches")?.isEmpty == true)

        // 刷新某一层时，它下面的旧列表也不能再用；上层不受影响
        cache.forget("/h/Library")
        #expect(cache.nodes(at: "/h/Library/Caches") == nil)
        #expect(cache.nodes(at: "/h") != nil)
    }

    @Test func outermostDropsPathsInsideOtherSelectedFolders() {
        #expect(PathTools.outermost(["/h/a/b", "/h/a", "/h/ab", "/h/c/d"]) == ["/h/a", "/h/ab", "/h/c/d"])
    }
}
