import Darwin
import Foundation
import Synchronization

/// 永久删除废纸篓里的东西。能随时看到删了多少，也能中途停下。
///
/// 用 removefile(3)：不跟随符号链接，不跨卷。逐个删除，实测多线程并不稳定更快。
public final class TrashEmptier: Sendable {
    private struct State {
        var freed: [Int64] = []
        var errors: [Int: Int32] = [:]
    }

    private let policy: SafetyPolicy
    private let state = Mutex(State())
    private let stopped = Atomic<Bool>(false)

    public init(policy: SafetyPolicy = SafetyPolicy()) {
        self.policy = policy
    }

    /// 到目前为止腾出的空间
    public var freedBytes: Int64 { state.withLock { $0.freed.reduce(0, +) } }
    public var isStopped: Bool { stopped.load(ordering: .relaxed) }

    /// 停下，已经删掉的不能恢复，没删到的留在废纸篓
    public func stop() { stopped.store(true, ordering: .relaxed) }

    public func run(_ items: [CleanItem], origin: String = "trash") async -> CleanRecord {
        // 删除会阻塞，放在 GCD 线程上，不占用 Swift 并发的线程池
        await withCheckedContinuation { done in
            DispatchQueue.global(qos: .userInitiated).async {
                done.resume(returning: self.empty(items, origin: origin))
            }
        }
    }

    private func empty(_ items: [CleanItem], origin: String) -> CleanRecord {
        var failures: [CleanFailure] = []
        var allowed: [CleanItem] = []
        for item in items {
            do {
                try policy.check(item.path)
                allowed.append(item)
            } catch .missing {
                // 已经不在废纸篓里了
            } catch {
                failures.append(CleanFailure(path: item.path, reason: error.description))
            }
        }
        state.withLock { $0 = State(freed: Array(repeating: 0, count: allowed.count)) }

        for i in allowed.indices { remove(allowed[i].path, item: i) }

        var entries: [CleanEntry] = []
        let result = state.withLock { $0 }
        for (i, item) in allowed.enumerated() {
            if !Self.exists(item.path) {
                entries.append(CleanEntry(originalPath: item.path, trashedPath: nil, size: item.size, category: item.category))
                continue
            }
            // 删掉一部分的也记下来：文件夹已经不完整，不能再当作完好的放回原处
            if result.freed[i] > 0 {
                entries.append(CleanEntry(originalPath: item.path, trashedPath: nil, size: result.freed[i], category: item.category))
            }
            if let code = result.errors[i] {
                failures.append(CleanFailure(path: item.path, reason: NSError(domain: NSPOSIXErrorDomain, code: Int(code)).localizedDescription))
            } else {
                failures.append(CleanFailure(path: item.path, reason: "已停止，还留在废纸篓里"))
            }
        }
        return CleanRecord(mode: .permanent, origin: origin, entries: entries, failures: failures)
    }

    /// removefile 的回调里要用到的东西
    private final class Context {
        let emptier: TrashEmptier
        let item: Int
        var size: Int64 = 0
        var pending: Int64 = 0
        var count = 0

        init(_ emptier: TrashEmptier, item: Int) {
            self.emptier = emptier
            self.item = item
        }

        func flush() {
            guard pending > 0 else { return }
            emptier.state.withLock { $0.freed[item] += pending }
            pending = 0
        }
    }

    private func remove(_ path: String, item: Int) {
        guard !isStopped, Self.exists(path) else { return }
        let context = Context(self, item: item)
        let pointer = Unmanaged.passUnretained(context).toOpaque()

        // 删之前：记下大小，顺便看要不要停
        let confirm: removefile_callback_t = { _, path, context in
            guard let path, let context else { return Int32(REMOVEFILE_PROCEED) }
            let c = Unmanaged<Context>.fromOpaque(context).takeUnretainedValue()
            if c.emptier.isStopped { return Int32(REMOVEFILE_STOP) }
            var st = stat()
            // 还有别的硬链接时，删掉这个并不腾出空间
            c.size = lstat(path, &st) == 0 && (st.st_nlink == 1 || st.st_mode & S_IFMT == S_IFDIR) ? Int64(st.st_blocks) * 512 : 0
            return Int32(REMOVEFILE_PROCEED)
        }
        let removed: removefile_callback_t = { _, _, context in
            guard let context else { return Int32(REMOVEFILE_PROCEED) }
            let c = Unmanaged<Context>.fromOpaque(context).takeUnretainedValue()
            c.pending += c.size
            c.size = 0
            c.count += 1
            if c.count % 64 == 0 { c.flush() }
            return Int32(REMOVEFILE_PROCEED)
        }
        // 某一个删不掉就跳过，继续删其他的
        let failed: removefile_callback_t = { state, _, context in
            guard let context else { return Int32(REMOVEFILE_PROCEED) }
            let c = Unmanaged<Context>.fromOpaque(context).takeUnretainedValue()
            var code: Int32 = 0
            removefile_state_get(state, UInt32(REMOVEFILE_STATE_ERRNO), &code)
            c.emptier.note(code, item: c.item)
            return Int32(REMOVEFILE_PROCEED)
        }

        let state = removefile_state_alloc()
        defer { removefile_state_free(state) }
        for (key, callback) in [(REMOVEFILE_STATE_CONFIRM_CALLBACK, confirm), (REMOVEFILE_STATE_STATUS_CALLBACK, removed),
                                (REMOVEFILE_STATE_ERROR_CALLBACK, failed)] {
            removefile_state_set(state, UInt32(key), unsafeBitCast(callback, to: UnsafeRawPointer.self))
        }
        for key in [REMOVEFILE_STATE_CONFIRM_CONTEXT, REMOVEFILE_STATE_STATUS_CONTEXT, REMOVEFILE_STATE_ERROR_CONTEXT] {
            removefile_state_set(state, UInt32(key), pointer)
        }
        let flags = removefile_flags_t(REMOVEFILE_RECURSIVE | REMOVEFILE_ALLOW_LONG_PATHS)
        let status = withExtendedLifetime(context) { removefile(path, state, flags) }
        let code = errno
        context.flush()
        if status != 0, !isStopped { note(code, item: item) }
    }

    /// 只留第一个原因；外层「文件夹非空」是里面删不掉带来的，不算原因
    private func note(_ code: Int32, item: Int) {
        guard code != 0, code != ENOENT else { return }
        state.withLock {
            if $0.errors[item] == nil || $0.errors[item] == ENOTEMPTY { $0.errors[item] = code }
        }
    }

    private static func exists(_ path: String) -> Bool {
        var st = stat()
        return lstat(path, &st) == 0
    }
}
