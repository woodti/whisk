import Foundation
import Testing
@testable import WhiskCore

@Suite struct AppTests {
    @Test func lastOpenedFallsBackToExecutableAccessTime() throws {
        let home = try FakeHome()
        let exe = try home.file("Applications/Demo.app/Contents/MacOS/Demo")
        func stamp(accessed: Int, modified: Int) {
            var times = [timeval(tv_sec: accessed, tv_usec: 0), timeval(tv_sec: modified, tv_usec: 0)]
            utimes(exe, &times)
        }
        stamp(accessed: 1_790_000_000, modified: 1_780_000_000)
        #expect(AppInventory.estimatedLastOpened(executable: exe) == Date(timeIntervalSince1970: 1_790_000_000))
        // 装好后没再打开过
        stamp(accessed: 1_780_000_000, modified: 1_780_000_000)
        #expect(AppInventory.estimatedLastOpened(executable: exe) == nil)
        #expect(AppInventory.estimatedLastOpened(executable: exe + "-missing") == nil)
    }

    @Test func leftoverMatching() {
        let id = "com.example.Notes", name = "Notes Pro"
        #expect(LeftoverFinder.matches("com.example.Notes", bundleID: id, appName: name))
        #expect(LeftoverFinder.matches("com.example.Notes.plist", bundleID: id, appName: name))
        #expect(LeftoverFinder.matches("com.example.Notes.savedState", bundleID: id, appName: name))
        #expect(LeftoverFinder.matches("com.example.Notes.helper", bundleID: id, appName: name))
        #expect(LeftoverFinder.matches("ABCDE12345.com.example.Notes", bundleID: id, appName: name))
        #expect(LeftoverFinder.matches("Notes Pro", bundleID: id, appName: name))
        #expect(LeftoverFinder.matches("Notes Pro_2026-01-02-101010_Mac.ips", bundleID: id, appName: name))
        #expect(!LeftoverFinder.matches("com.example.NotesOther", bundleID: id, appName: name))
        #expect(!LeftoverFinder.matches("Notes", bundleID: id, appName: name))
        #expect(!LeftoverFinder.matches("Go", bundleID: "com.x.go", appName: "Go"))
    }

    @Test func leftoversFoundInFakeLibrary() async throws {
        let home = try FakeHome()
        try home.file("Library/Preferences/com.example.Notes.plist")
        try home.file("Library/Application Support/Notes Pro/db.sqlite")
        try home.file("Library/Containers/com.example.Notes/Data/x")
        try home.file("Library/Caches/com.other.App/x")
        let app = InstalledApp(path: "/Applications/Notes Pro.app", name: "Notes Pro", bundleID: "com.example.Notes",
                               version: "1.0", size: 0, lastUsed: nil, fromAppStore: false)
        let items = await LeftoverFinder(home: home.url).leftovers(for: app)
        #expect(Set(items.map(\.name)) == ["com.example.Notes.plist", "Notes Pro", "com.example.Notes"])
    }

    @Test func orphansAreConservative() async throws {
        let home = try FakeHome()
        try home.file("Library/Containers/com.gone.App/Data/x")
        try home.file("Library/Preferences/com.gone.App.plist")
        try home.file("Library/Caches/com.vendor.Updater/x")      // 同开发商还有应用在
        try home.file("Library/Caches/com.apple.Something/x")      // 系统
        try home.file("Library/Application Support/Some Folder/x") // 不像 Bundle ID
        let installed = [InstalledApp(path: "/Applications/V.app", name: "V", bundleID: "com.vendor.Main",
                                      version: nil, size: 0, lastUsed: nil, fromAppStore: false)]
        let items = await LeftoverFinder(home: home.url).orphans(installed: installed)
        #expect(Set(items.map(\.name)) == ["com.gone.App", "com.gone.App.plist"])
        #expect(items.allSatisfy { $0.risk == .caution })
    }
}

@Suite struct AITests {
    @Test func answerKeepsCommandLinesApart() {
        let answer = "**更好的做法**：用官方命令：\n```bash\nxcrun simctl delete unavailable\nxcrun simctl erase all\n```\n之后重启模拟器。"
        #expect(AnswerBlock.parse(answer) == [
            .text("**更好的做法**：用官方命令："),
            .code("xcrun simctl delete unavailable\nxcrun simctl erase all"),
            .text("之后重启模拟器。"),
        ])
        // 还在输出、代码块没写完
        #expect(AnswerBlock.parse("试试：\n```bash\nbrew cleanup") == [.text("试试："), .code("brew cleanup")])
        #expect(AnswerBlock.parse("第一行\n\n第二行") == [.text("第一行\n\n第二行")])
        #expect(AnswerBlock.parse("").isEmpty)
    }

    @Test func rejectedKeyAsksForNewOne() {
        #expect(AIError.http(401, "Authentication Fails").isUnauthorized)
        #expect(!AIError.http(500, "").isUnauthorized)
        #expect(!AIError.notConfigured.isUnauthorized)
    }

    @Test func envParsing() {
        let env = EnvFile.parse("""
        # comment
        export DEEPSEEK_API="sk-test-123"
        OPENAI_MODEL='gpt-x'
        PLAIN=value # trailing
        EMPTY=
        """)
        #expect(env["DEEPSEEK_API"] == "sk-test-123")
        #expect(env["OPENAI_MODEL"] == "gpt-x")
        #expect(env["PLAIN"] == "value")
        #expect(env["EMPTY"] == "")
    }

    @Test func configResolution() throws {
        let ds = try #require(AIConfig.resolve(env: ["DEEPSEEK_API": "sk-1"]))
        #expect(ds.baseURL == "https://api.deepseek.com")
        #expect(ds.model == "deepseek-flash")
        #expect(ds.chatCompletionsURL?.absoluteString == "https://api.deepseek.com/chat/completions")

        let oa = try #require(AIConfig.resolve(env: ["OPENAI_API_KEY": "k", "OPENAI_BASE_URL": "http://localhost:11434/v1/", "OPENAI_MODEL": "qwen", "DEEPSEEK_API": "sk"]))
        #expect(oa.model == "qwen")
        #expect(oa.chatCompletionsURL?.absoluteString == "http://localhost:11434/v1/chat/completions")

        let jk = try #require(AIConfig.resolve(env: ["WHISK_AI_KEY": "k", "DEEPSEEK_API": "sk"], modelOverride: "m2"))
        #expect(jk.source == "WHISK_AI_KEY")
        #expect(jk.model == "m2")

        #expect(AIConfig.resolve(env: [:]) == nil)
    }

    @Test func sseParsing() {
        #expect(ChatClient.parseSSELine(#"data: {"choices":[{"delta":{"content":"你好"}}]}"#) == "你好")
        #expect(ChatClient.parseSSELine("data: [DONE]") == nil)
        #expect(ChatClient.parseSSELine(": keep-alive") == nil)
        #expect(ChatClient.parseSSELine(#"data: {"choices":[{"delta":{"role":"assistant"}}]}"#) == nil)
    }

    @Test func adviceParsingAndPatch() throws {
        let home = URL(fileURLWithPath: "/Users/demo")
        let text = """
        ```json
        {"summary":"清理 npm 缓存最划算","recommendations":[
          {"path":"~/.npm/_cacache","action":"clean","reason":"可重新下载"},
          {"path":"~/Library/Caches/com.x","action":"keep","reason":"正在使用"},
          {"path":"~/not/scanned","action":"clean","reason":"x"}
        ]}
        ```
        """
        let advice = try CleanAdvisor.parseAdvice(text, home: home)
        #expect(advice.recommendations.first?.path == "/Users/demo/.npm/_cacache")
        let items = [
            CleanItem(path: "/Users/demo/.npm/_cacache", size: 1, category: .developer, risk: .safe, source: "", isDirectory: true),
            CleanItem(path: "/Users/demo/Library/Caches/com.x", size: 1, category: .systemCache, risk: .safe, source: "", isDirectory: true),
        ]
        let patch = CleanAdvisor.patch(from: advice, items: items)
        #expect(patch.select == ["/Users/demo/.npm/_cacache"])
        #expect(patch.deselect == ["/Users/demo/Library/Caches/com.x"])
        #expect(patch.apply(to: ["/Users/demo/Library/Caches/com.x"]) == ["/Users/demo/.npm/_cacache"])
    }

    @Test func promptsNeverContainHomePath() throws {
        let home = URL(fileURLWithPath: "/Users/demo")
        let advisor = CleanAdvisor(client: ChatClient(config: AIConfig(baseURL: "http://x", apiKey: "k", model: "m", source: "t")), home: home)
        let item = CleanItem(path: "/Users/demo/Library/Caches/foo", size: 1, category: .systemCache, risk: .safe, source: "", isDirectory: true)
        let all = (advisor.adviseMessages(items: [item]) + advisor.explainMessages(path: item.path, size: 1, isDirectory: true, modified: nil))
            .map(\.content).joined()
        #expect(!all.contains("/Users/demo"))
        #expect(all.contains("~/Library/Caches/foo"))
    }
}
