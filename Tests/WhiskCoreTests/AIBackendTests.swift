import Foundation
import Testing
@testable import WhiskCore

/// 假模型：按收到的条目逐条回复，记录调用次数
final class FakeBackend: ChatBackend, @unchecked Sendable {
    let lock = NSLock()
    var calls = 0
    var displayName: String { "假模型" }
    var isRemote: Bool { false }
    var preferredBatchSize: Int { 2 }
    let home: URL
    init(home: URL) { self.home = home }

    func complete(_ messages: [ChatMessage], json: Bool) async throws -> String {
        lock.withLock { calls += 1 }
        let text = messages.last!.content
        let paths = text.split(separator: "\n").compactMap { line -> String? in
            guard line.hasPrefix("~/") else { return nil }
            return String(line.split(separator: "\t").first!)
        }
        let recs = paths.map { #"{"path":"\#($0)","action":"\#($0.contains("keep") ? "keep" : "clean")","reason":"测试理由"}"# }
        return #"{"summary":"AI 总结","recommendations":[\#(recs.joined(separator: ","))]}"#
    }

    func stream(_ messages: [ChatMessage]) -> AsyncThrowingStream<String, Error> {
        AsyncThrowingStream { $0.finish() }
    }
}

/// 会出错或卡住的云端模型：每次回复前先执行 before
final class FlakyBackend: ChatBackend, @unchecked Sendable {
    let inner: FakeBackend
    let before: @Sendable (String) async throws -> Void
    var calls: Int { inner.lock.withLock { attempts } }
    private var attempts = 0
    var displayName: String { "假云端" }
    var isRemote: Bool { true }
    var preferredBatchSize: Int { 2 }
    init(home: URL, before: @escaping @Sendable (String) async throws -> Void) {
        inner = FakeBackend(home: home)
        self.before = before
    }

    func complete(_ messages: [ChatMessage], json: Bool) async throws -> String {
        inner.lock.withLock { attempts += 1 }
        try await before(messages.last!.content)
        return try await inner.complete(messages, json: json)
    }

    func stream(_ messages: [ChatMessage]) -> AsyncThrowingStream<String, Error> { inner.stream(messages) }
}

actor ProgressLog {
    var values: [Int] = []
    func add(_ v: Int) { values.append(v) }
}

@Suite struct AIBackendTests {
    let home = URL(fileURLWithPath: "/Users/demo")

    func item(_ name: String, size: Int64, risk: RiskLevel = .safe) -> CleanItem {
        CleanItem(path: "/Users/demo/Library/Caches/\(name)", size: size, category: .systemCache, risk: risk, source: "", isDirectory: true)
    }

    @Test func envUpsertReplacesOrAppends() {
        let text = "# 我的配置\nexport DEEPSEEK_API=old\nOTHER=1"
        #expect(EnvFile.upsert(text, key: "DEEPSEEK_API", value: "sk-new") == "# 我的配置\nDEEPSEEK_API=sk-new\nOTHER=1\n")
        #expect(EnvFile.upsert("OTHER=1\n", key: "DEEPSEEK_API", value: "sk") == "OTHER=1\nDEEPSEEK_API=sk\n")
        #expect(EnvFile.upsert("", key: "K", value: "v") == "K=v\n")
    }

    @Test func envWriteIsPrivate() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        try "A=1\n".write(to: dir.appendingPathComponent(".env"), atomically: true, encoding: .utf8)
        try EnvFile.write(key: "DEEPSEEK_API", value: "sk-test", home: dir)
        let path = dir.appendingPathComponent(".env").path
        #expect(EnvFile.parse(try String(contentsOfFile: path, encoding: .utf8)) == ["A": "1", "DEEPSEEK_API": "sk-test"])
        let perms = try FileManager.default.attributesOfItem(atPath: path)[.posixPermissions] as? Int
        #expect(perms == 0o600)
    }

    @Test func providerResolution() {
        var s = AppSettings()
        let env = ["DEEPSEEK_API": "sk"]
        // 自动：有云端密钥用云端，没有就看 Apple 智能
        #expect(AIProvider.resolve(settings: s, env: env, appleAvailable: true)?.displayName == "DeepSeek · deepseek-flash")
        #expect(AIProvider.resolve(settings: s, env: [:], appleAvailable: true) is AppleChatClient)
        #expect(AIProvider.resolve(settings: s, env: [:], appleAvailable: false) == nil)
        // 本机模型：没选模型就不可用；不发送密钥；不算远程
        s.aiProvider = .local
        #expect(AIProvider.resolve(settings: s, env: env, appleAvailable: true) == nil)
        s.aiLocalModel = "qwen3:8b"
        let local = AIProvider.resolve(settings: s, env: env, appleAvailable: true) as? ChatClient
        #expect(local?.config.baseURL == AIProvider.defaultLocalBaseURL)
        #expect(local?.config.apiKey == "")
        #expect(local?.isRemote == false)
        #expect(local?.preferredBatchSize == 10)
        // Apple：不可用就是 nil，不会悄悄换成云端
        s.aiProvider = .apple
        #expect(AIProvider.resolve(settings: s, env: env, appleAvailable: false) == nil)
        // 总开关
        s.aiProvider = .auto
        s.aiEnabled = false
        #expect(AIProvider.resolve(settings: s, env: env, appleAvailable: true) == nil)
    }

    @Test func oldSettingsDecodeWithDefaults() throws {
        let old = #"{"schemaVersion":1,"aiEnabled":true,"aiModel":"m"}"#
        let s = try JSONStore.decoder.decode(AppSettings.self, from: Data(old.utf8))
        #expect(s.aiProvider == .auto)
        #expect(s.aiAutoReview)
        let unknown = #"{"aiProvider":"future-thing"}"#
        #expect(try JSONStore.decoder.decode(AppSettings.self, from: Data(unknown.utf8)).aiProvider == .auto)
    }

    @Test func noAuthHeaderForLocalModels() throws {
        let local = ChatClient(config: AIConfig(baseURL: "http://localhost:11434/v1", apiKey: "", model: "m", source: ""))
        #expect(try local.request([.user("hi")], stream: false, json: false).value(forHTTPHeaderField: "Authorization") == nil)
        let cloud = ChatClient(config: AIConfig(baseURL: "https://api.deepseek.com", apiKey: "sk", model: "m", source: ""))
        #expect(try cloud.request([.user("hi")], stream: false, json: false).value(forHTTPHeaderField: "Authorization") == "Bearer sk")
        #expect(cloud.isRemote)
    }

    @Test func parsesModelList() throws {
        let data = Data(#"{"object":"list","data":[{"id":"qwen3:8b"},{"id":"llama3.2"}]}"#.utf8)
        #expect(try ChatClient.parseModels(data) == ["llama3.2", "qwen3:8b"])
    }

    @Test func aiCannotSelectCautionItems() {
        let safe = item("safe", size: 1)
        let caution = item("caution", size: 1, risk: .caution)
        var trash = item("trash", size: 1)
        trash.requiresPermanentDelete = true
        let advice = AIAdvice(summary: "", recommendations: [safe, caution, trash].map {
            AIRecommendation(path: $0.path, action: .clean, reason: "")
        })
        let patch = CleanAdvisor.patch(from: advice, items: [safe, caution, trash])
        #expect(patch.select == [safe.path])
        #expect(patch.deselect.isEmpty)
    }

    @Test func reviewBatchesAndUsesCache() async throws {
        let backend = FakeBackend(home: home)
        let advisor = CleanAdvisor(client: backend, home: home)
        let items = [item("a", size: 5), item("keep-b", size: 4), item("c", size: 3), item("d", size: 2), item("tiny", size: 1)]
        var cache = AINoteCache()
        let now = Date(timeIntervalSince1970: 2_000_000_000)

        let first = try await advisor.review(items: items, cache: &cache, maxItems: 4, now: now)
        #expect(backend.calls == 2) // 4 项，每批 2 项
        #expect(first.recommendations.count == 4)
        #expect(!first.recommendations.contains { $0.path.hasSuffix("tiny") }) // 超出上限的小条目不问
        #expect(first.recommendations.first { $0.path.hasSuffix("keep-b") }?.action == .keep)
        #expect(first.summary.contains("3 项可以放心清理"))
        #expect(first.summary.contains("最大的是 a、c、d"))
        #expect(first.summary.contains("1 项建议保留"))
        #expect(cache.entries.count == 4)

        // 第二次全部命中缓存，不再调用
        let second = try await advisor.review(items: items, cache: &cache, maxItems: 4, now: now.addingTimeInterval(3600))
        #expect(backend.calls == 2)
        #expect(second.recommendations.count == 4)

        // 过期后重新问
        _ = try await advisor.review(items: items, cache: &cache, maxItems: 4, now: now.addingTimeInterval(AINoteCache.ttl + 1))
        #expect(backend.calls == 4)
    }

    @Test func trashItemsAreNotSentToAI() async throws {
        let backend = FakeBackend(home: home)
        var trash = item("t", size: 100)
        trash.requiresPermanentDelete = true
        var cache = AINoteCache()
        let advice = try await CleanAdvisor(client: backend, home: home).review(items: [trash, item("a", size: 1)], cache: &cache)
        #expect(advice.recommendations.map(\.path) == [item("a", size: 1).path])
    }

    @Test func singleFreshBatchKeepsAISummary() async throws {
        let advisor = CleanAdvisor(client: FakeBackend(home: home), home: home)
        var cache = AINoteCache()
        let advice = try await advisor.review(items: [item("a", size: 1)], cache: &cache)
        #expect(advice.summary == "AI 总结")
    }

    private func items(_ n: Int) -> [CleanItem] { (0..<n).map { item("i\($0)", size: Int64(1000 - $0)) } }

    @Test func oneBadBatchDoesNotLoseTheRest() async throws {
        let backend = FlakyBackend(home: home) { prompt in
            if prompt.contains("/i0\t") { throw AIError.http(500, "busy") }
        }
        var cache = AINoteCache()
        let seen = ProgressLog()
        let advice = try await CleanAdvisor(client: backend, home: home).review(items: items(8), cache: &cache) { await seen.add($0.done) }
        #expect(advice.recommendations.count == 6)
        #expect(advice.unfinished == 2)
        #expect(advice.problem?.contains("500") == true)
        #expect(await seen.values == [2, 4, 6])
        #expect(cache.entries.count == 6) // 再问时只问剩下的 2 项
    }

    @Test func wrongKeyStopsEarly() async throws {
        let backend = FlakyBackend(home: home) { _ in throw AIError.http(401, "") }
        var cache = AINoteCache()
        let all = items(40)
        await #expect(throws: AIError.self) {
            _ = try await CleanAdvisor(client: backend, home: home).review(items: all, cache: &cache)
        }
        #expect(backend.calls <= 4)
    }

    @Test func stuckServerTimesOut() async throws {
        let backend = FlakyBackend(home: home) { _ in try await Task.sleep(for: .seconds(60)) }
        var cache = AINoteCache()
        let all = items(20)
        let start = ContinuousClock.now
        await #expect(throws: AIError.self) {
            _ = try await CleanAdvisor(client: backend, home: home, deadline: .milliseconds(50)).review(items: all, cache: &cache)
        }
        #expect(ContinuousClock.now - start < .seconds(10))
    }

    @Test func stoppingKeepsFinishedPart() async throws {
        let backend = FlakyBackend(home: home) { prompt in
            if !prompt.contains("/i0\t") { try await Task.sleep(for: .seconds(60)) }
        }
        let all = items(8), home = home
        let seen = ProgressLog()
        let task = Task {
            var cache = AINoteCache()
            return try await CleanAdvisor(client: backend, home: home).review(items: all, cache: &cache) { await seen.add($0.done) }
        }
        while await seen.values.isEmpty { try await Task.sleep(for: .milliseconds(5)) }
        task.cancel()
        let advice = try await task.value
        #expect(advice.recommendations.count == 2)
        #expect(advice.unfinished == 6)
        #expect(advice.problem == nil)
    }

    @Test func cacheRoundTripAndPrune() throws {
        var cache = AINoteCache()
        let old = Date(timeIntervalSince1970: 0), now = Date(timeIntervalSince1970: AINoteCache.ttl * 2)
        cache.store([AIRecommendation(path: "/old", action: .clean, reason: "r")], now: old)
        cache.store([AIRecommendation(path: "/new", action: .keep, reason: "r")], now: now)
        cache.prune(now: now)
        #expect(Array(cache.entries.keys) == ["/new"])
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: url) }
        try cache.save(to: url)
        #expect(AINoteCache.load(from: url) == cache)
    }
}
