import Darwin
import Foundation

/// 文件夹里的一项。名字指向读取缓冲区，只在回调期间有效；需要时再转成字符串，省掉几十万次分配。
struct TreeEntry {
    var rawName: UnsafePointer<CChar>
    var isDirectory: Bool
    var isSymbolicLink: Bool
    /// 占用的磁盘空间；文件夹这里是 0，它自身占的在 `TreeVisitor.opened` 里报告
    var size: Int64
    var linkCount: UInt32
    var device: dev_t
    var inode: UInt64
    var modified: time_t

    var name: String { String(cString: rawName) }
}

/// 正在读取的文件夹。`root` 是它属于哪个起点，起点的 depth 为 0。
struct TreeDirectory: Sendable {
    var path: String
    var root: Int
    var depth: Int
    /// 归到哪个文件夹名下统计：深度不超过 `anchorDepth` 的是它自己，更深的跟着上层
    var anchor: String

    func path(of entry: TreeEntry) -> String {
        (path == "/" ? "/" : path + "/") + entry.name
    }
}

/// 遍历时做什么。每个线程各用一份副本，最后由调用方合并，过程中不用加锁。
protocol TreeVisitor: Sendable {
    /// 需要单独统计大小的最深层级，见 `TreeDirectory.anchor`
    var anchorDepth: Int { get }
    /// 打开了一个文件夹，`size` 是它自身占用的空间
    mutating func opened(_ directory: TreeDirectory, size: Int64)
    /// 遇到一项。对文件夹返回 false 就不进入
    mutating func visit(_ entry: TreeEntry, in directory: TreeDirectory) -> Bool
    /// 起点本身是文件
    mutating func file(root: Int, stat: stat)
}

extension TreeVisitor {
    var anchorDepth: Int { 0 }
    mutating func opened(_ directory: TreeDirectory, size: Int64) {}
    mutating func file(root: Int, stat: stat) {}
}

/// 并行遍历目录树：不跟随符号链接，不跨卷。
///
/// 用 getattrlistbulk(2) 一次取回整个文件夹里各项的信息，不必逐个文件 stat；
/// 以单个文件夹为单位分活，一个特别大的子树也能由所有线程一起做完。
enum TreeWalker {
    /// 留一个核给界面和其他任务，扫描时应用仍然跟手。
    /// 实测超过 8 个线程只会在内核里互相等锁，反而更慢。
    static var defaultConcurrency: Int { min(8, max(2, ProcessInfo.processInfo.activeProcessorCount - 1)) }

    /// 返回每个线程的结果。任务取消时尽快停下，返回已经得到的部分。
    /// `onRootDone` 在某个起点全部走完时调用，可能来自任意线程。
    static func walk<V: TreeVisitor>(
        roots: [String], visitor: V, concurrency: Int = defaultConcurrency,
        onRootDone: (@Sendable (Int) -> Void)? = nil
    ) async -> [V] {
        var first = visitor
        var jobs: [Job] = []
        for (i, path) in roots.enumerated() {
            var st = stat()
            guard lstat(path, &st) == 0 else { onRootDone?(i); continue }
            if (st.st_mode & S_IFMT) == S_IFDIR {
                jobs.append(Job(directory: TreeDirectory(path: path, root: i, depth: 0, anchor: path), device: st.st_dev))
            } else {
                first.file(root: i, stat: st)
                onRootDone?(i)
            }
        }
        guard !jobs.isEmpty, !Task.isCancelled else { return [first] }

        let queue = Queue(jobs: jobs.reversed(), rootCount: roots.count)
        let workers = max(1, concurrency)
        let results = Results(first)
        // 读目录会阻塞，放在 GCD 线程上，不占用 Swift 并发的线程池
        await withTaskCancellationHandler {
            await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
                let group = DispatchGroup()
                for _ in 0..<workers {
                    DispatchQueue.global(qos: .userInitiated).async(group: group) {
                        results.append(work(queue, visitor: visitor, onRootDone: onRootDone))
                    }
                }
                group.notify(queue: .global(qos: .userInitiated)) { done.resume() }
            }
        } onCancel: {
            queue.cancel()
        }
        return results.values
    }

    private struct Job: Sendable {
        var directory: TreeDirectory
        var device: dev_t
    }

    private static func work<V: TreeVisitor>(_ queue: Queue, visitor: V, onRootDone: (@Sendable (Int) -> Void)?) -> V {
        var visitor = visitor
        let buffer = UnsafeMutableRawBufferPointer.allocate(byteCount: 128 * 1024, alignment: 8)
        defer { buffer.deallocate() }
        var children: [Job] = []
        var current = queue.next()
        while let job = current {
            children.removeAll(keepingCapacity: true)
            read(job, buffer: buffer, visitor: &visitor, children: &children)
            let (next, finished) = queue.finish(job, adding: children)
            if finished { onRootDone?(job.directory.root) }
            current = next ?? queue.next()
        }
        return visitor
    }

    private static func read<V: TreeVisitor>(_ job: Job, buffer: UnsafeMutableRawBufferPointer, visitor: inout V, children: inout [Job]) {
        let directory = job.directory
        let fd = open(directory.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard fd >= 0 else {
            // 没有权限进入，至少算上文件夹自身
            var st = stat()
            if lstat(directory.path, &st) == 0, st.st_dev == job.device { visitor.opened(directory, size: Int64(st.st_blocks) * 512) }
            return
        }
        defer { close(fd) }
        var st = stat()
        // 别的卷挂载在这里就不进去
        guard fstat(fd, &st) == 0, st.st_dev == job.device else { return }
        visitor.opened(directory, size: Int64(st.st_blocks) * 512)

        var request = attrlist()
        request.bitmapcount = UInt16(ATTR_BIT_MAP_COUNT)
        request.commonattr = Attr.returned | Attr.name | Attr.device | Attr.type | Attr.modified | Attr.fileID | Attr.error
        request.fileattr = Attr.linkCount | Attr.allocatedSize
        while true {
            let count = getattrlistbulk(fd, &request, buffer.baseAddress!, buffer.count, 0)
            guard count > 0 else { return }
            var start = UnsafeRawPointer(buffer.baseAddress!)
            for _ in 0..<count {
                let length = Int(start.loadUnaligned(as: UInt32.self))
                defer { start += length }
                guard let entry = parse(start), visitor.visit(entry, in: directory), entry.isDirectory else { continue }
                let path = directory.path(of: entry)
                let child = TreeDirectory(path: path, root: directory.root, depth: directory.depth + 1,
                                          anchor: directory.depth < visitor.anchorDepth ? path : directory.anchor)
                children.append(Job(directory: child, device: job.device))
            }
        }
    }

    /// 属性按位从低到高排列，只有返回标记里有的才占位置；returned 总在最前，error 紧随其后
    private static func parse(_ start: UnsafeRawPointer) -> TreeEntry? {
        var p = start + MemoryLayout<UInt32>.size
        func take<T: BitwiseCopyable>(_: T.Type) -> T {
            defer { p += MemoryLayout<T>.size }
            return p.loadUnaligned(as: T.self)
        }
        let returned = take(attribute_set_t.self)
        if returned.commonattr & Attr.error != 0, take(UInt32.self) != 0 { return nil }
        guard returned.commonattr & Attr.name != 0 else { return nil }
        let nameField = p
        let name = take(attrreference_t.self)
        let device = returned.commonattr & Attr.device != 0 ? take(dev_t.self) : 0
        let type = returned.commonattr & Attr.type != 0 ? take(fsobj_type_t.self) : 0
        let modified = returned.commonattr & Attr.modified != 0 ? take(timespec.self).tv_sec : 0
        let inode = returned.commonattr & Attr.fileID != 0 ? take(UInt64.self) : 0
        let links = returned.fileattr & Attr.linkCount != 0 ? take(UInt32.self) : 1
        let size = returned.fileattr & Attr.allocatedSize != 0 ? take(off_t.self) : 0
        return TreeEntry(
            rawName: (nameField + Int(name.attr_dataoffset)).assumingMemoryBound(to: CChar.self),
            isDirectory: type == VDIR.rawValue, isSymbolicLink: type == VLNK.rawValue, size: size, linkCount: links, device: device, inode: inode, modified: modified)
    }

    private enum Attr {
        static let returned = attrgroup_t(ATTR_CMN_RETURNED_ATTRS)
        static let name = attrgroup_t(ATTR_CMN_NAME)
        static let device = attrgroup_t(ATTR_CMN_DEVID)
        static let type = attrgroup_t(ATTR_CMN_OBJTYPE)
        static let modified = attrgroup_t(ATTR_CMN_MODTIME)
        static let fileID = attrgroup_t(ATTR_CMN_FILEID)
        static let error = attrgroup_t(ATTR_CMN_ERROR)
        static let linkCount = attrgroup_t(ATTR_FILE_LINKCOUNT)
        static let allocatedSize = attrgroup_t(ATTR_FILE_ALLOCSIZE)
    }

    /// 待读的文件夹。后进先出，队列始终很短；每读完一个文件夹只加一次锁。
    private final class Queue: @unchecked Sendable {
        private let condition = NSCondition()
        private var jobs: [Job]
        /// 每个起点还有多少文件夹没读完
        private var pending: [Int]
        private var remaining: Int
        private var waiting = 0
        private var cancelled = false

        init(jobs: [Job], rootCount: Int) {
            self.jobs = jobs
            remaining = jobs.count
            pending = Array(repeating: 0, count: rootCount)
            for job in jobs { pending[job.directory.root] += 1 }
        }

        /// 没活时等着，全部做完或取消了返回 nil
        func next() -> Job? {
            condition.lock()
            defer { condition.unlock() }
            while !cancelled, remaining > 0 {
                if let job = jobs.popLast() { return job }
                waiting += 1
                condition.wait()
                waiting -= 1
            }
            return nil
        }

        /// 交回做完的，顺手领下一个。`finished` 表示它所属的起点全部走完了
        func finish(_ job: Job, adding children: [Job]) -> (next: Job?, finished: Bool) {
            condition.lock()
            defer { condition.unlock() }
            remaining += children.count - 1
            pending[job.directory.root] += children.count - 1
            if cancelled { return (nil, false) }
            jobs.append(contentsOf: children)
            let next = jobs.popLast()
            if remaining == 0 {
                condition.broadcast()
            } else {
                for _ in 0..<min(waiting, jobs.count) { condition.signal() }
            }
            return (next, pending[job.directory.root] == 0)
        }

        func cancel() {
            condition.lock()
            cancelled = true
            condition.broadcast()
            condition.unlock()
        }
    }

    private final class Results<V: Sendable>: @unchecked Sendable {
        private let lock = NSLock()
        private(set) var values: [V]
        init(_ first: V) { values = [first] }
        func append(_ value: V) { lock.withLock { values.append(value) } }
    }
}

/// 统计每个起点占多少空间，同一起点里的硬链接只算一次
struct SizeVisitor: TreeVisitor {
    private struct Link: Hashable {
        var root: Int
        var device: dev_t
        var inode: UInt64
    }

    private var sizes: [Int64]
    private var links: [Link: Int64] = [:]

    init(rootCount: Int) {
        sizes = Array(repeating: 0, count: rootCount)
    }

    mutating func opened(_ directory: TreeDirectory, size: Int64) { sizes[directory.root] += size }

    mutating func visit(_ entry: TreeEntry, in directory: TreeDirectory) -> Bool {
        if entry.isDirectory { return true }
        add(entry.size, links: Int(entry.linkCount), Link(root: directory.root, device: entry.device, inode: entry.inode))
        return false
    }

    mutating func file(root: Int, stat: stat) {
        add(Int64(stat.st_blocks) * 512, links: Int(stat.st_nlink), Link(root: root, device: stat.st_dev, inode: stat.st_ino))
    }

    private mutating func add(_ size: Int64, links count: Int, _ link: Link) {
        if count > 1 { links[link] = size } else { sizes[link.root] += size }
    }

    static func total(_ parts: [SizeVisitor]) -> [Int64] {
        guard var sizes = parts.first?.sizes else { return [] }
        for part in parts.dropFirst() {
            for i in sizes.indices { sizes[i] += part.sizes[i] }
        }
        var links: [Link: Int64] = [:]
        for part in parts { links.merge(part.links) { a, _ in a } }
        for (link, size) in links { sizes[link.root] += size }
        return sizes
    }
}
