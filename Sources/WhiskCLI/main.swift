import AppKit
import Foundation
import WhiskCore

// whisk —— 轻扫清理的命令行版本，和应用共用同一套 Core。

let usage = """
轻扫清理 whisk —— Apple Silicon Mac 清理工具

用法：
  whisk scan [--json]                         扫描可清理的垃圾
  whisk suggest [--json]                      找出最值得清理的几类，说明理由
  whisk clean [--yes] [--all] [--permanent]   清理扫描结果（不加 --yes 只预演）
  whisk apps [--json]                         列出已安装应用
  whisk uninstall <应用名或 Bundle ID> [--yes] 卸载应用及其残留
  whisk leftovers [--json]                    查找已删除应用的残留
  whisk large [--min 500MB] [PATH] [--json]   查找大文件
  whisk projects [PATH] [--json]              查找 node_modules、.build 等项目产物
  whisk du [PATH]                             查看目录占用
  whisk explain <PATH>                        让 AI 解释这个文件能不能删
  whisk advise [--json]                       扫描后让 AI 逐项给出清理建议
  whisk schedule [list|run|run-all]           定时清理任务：查看 / 运行到期任务 / 全部立即运行
  whisk history                               查看清理记录
  whisk undo [记录 ID]                        撤销最近一次（或指定）清理
  whisk rules [--json]                        列出清理规则

说明：
  默认移到废纸篓，可用 undo 撤销。--all 包含需要确认的条目。
  AI 密钥从 ~/.env 读取（DEEPSEEK_API / OPENAI_API_KEY + OPENAI_BASE_URL / WHISK_AI_KEY）。
"""

var args = Array(CommandLine.arguments.dropFirst())
@MainActor func flag(_ name: String) -> Bool {
    if let i = args.firstIndex(of: name) { args.remove(at: i); return true }
    return false
}
@MainActor func option(_ name: String) -> String? {
    guard let i = args.firstIndex(of: name), i + 1 < args.count else { return nil }
    let v = args[i + 1]
    args.removeSubrange(i...i + 1)
    return v
}

let home = UserHome.url
let settings = AppSettings.load()
let jsonOut = flag("--json")
let yes = flag("--yes") || flag("-y")
let includeAll = flag("--all")
let permanent = flag("--permanent")
let command = args.isEmpty ? "help" : args.removeFirst()

func short(_ p: String) -> String { PathTools.abbreviate(p, home: home) }
func size(_ b: Int64) -> String { ByteFormat.string(b) }
func pad(_ s: String, _ n: Int) -> String {
    let w = s.reduce(0) { $0 + ($1.unicodeScalars.first!.value > 0x2E80 ? 2 : 1) }
    return s + String(repeating: " ", count: max(0, n - w))
}
func printJSON<T: Encodable>(_ v: T) {
    print(String(decoding: try! JSONStore.encoder.encode(v), as: UTF8.self))
}
/// 命令行工具在 Whisk.app/Contents/Helpers 里，版本号跟着应用走
var appVersion: String {
    let contents = Bundle.main.executableURL?.resolvingSymlinksInPath().deletingLastPathComponent().deletingLastPathComponent()
    let info = contents.flatMap { NSDictionary(contentsOf: $0.appendingPathComponent("Info.plist")) }
    return info?["CFBundleShortVersionString"] as? String ?? "dev"
}

func fail(_ msg: String) -> Never {
    FileHandle.standardError.write(Data("错误：\(msg)\n".utf8))
    exit(1)
}

func printItems(_ items: [CleanItem]) {
    for item in items {
        let mark = item.risk == .safe ? "✓" : "?"
        let title = item.title.map { "\($0)  " } ?? ""
        print("  \(mark) \(pad(size(item.size), 10)) \(title)\(short(item.path))")
    }
}

@MainActor func runClean(_ items: [CleanItem], origin: String) {
    let total = items.reduce(0) { $0 + $1.size }
    guard !items.isEmpty else { print("没有可清理的内容。"); return }
    let mode: CleanMode = permanent ? .permanent : settings.cleanMode
    guard yes else {
        print("\n预演：将\(mode == .trash ? "移到废纸篓" : "直接删除") \(items.count) 项，共 \(size(total))。加上 --yes 执行。")
        return
    }
    let policy = SafetyPolicy(home: home, excludedPaths: settings.excludedPaths)
    let record = Cleaner(policy: policy).clean(items, mode: mode, origin: origin)
    try? HistoryStore().append(record)
    print("\n已清理 \(record.entries.count) 项，释放 \(size(record.freedBytes))。")
    for f in record.failures { print("  ✗ \(short(f.path))：\(f.reason)") }
    if record.canUndo { print("可以用 `whisk undo` 撤销。") }
}

@MainActor func scanJunk() async -> ScanReport {
    let scanner = JunkScanner.withUserRules(at: AppPaths.userRulesFile())
    return await scanner.scan(context: scanContext())
}

@MainActor func scanContext() -> ScanContext {
    let running = NSWorkspace.shared.runningApplications.compactMap { app in
        app.bundleIdentifier.map { id in
            RunningApp(bundleID: id, names: [app.localizedName, app.bundleURL?.deletingPathExtension().lastPathComponent,
                                             app.executableURL?.lastPathComponent].compactMap { $0 }, pid: app.processIdentifier)
        }
    }
    return ScanContext(excludedPaths: settings.excludedPaths, runningApps: running, fullDiskAccess: Permissions.hasFullDiskAccess(home: home))
}

@MainActor func findApp(_ query: String) -> InstalledApp {
    let apps = AppInventory().list()
    let q = query.lowercased().replacingOccurrences(of: ".app", with: "")
    guard let app = apps.first(where: { $0.bundleID.lowercased() == q || $0.name.lowercased() == q })
        ?? apps.first(where: { $0.name.lowercased().contains(q) })
    else { fail("找不到应用：\(query)") }
    return app
}

switch command {
case "scan", "clean":
    let report = await scanJunk()
    if command == "scan", jsonOut { printJSON(report); break }
    for cat in CleanCategory.junkCategories {
        let items = report.items(in: cat)
        guard !items.isEmpty else { continue }
        print("\n\(cat.title)  \(size(report.size(of: cat)))")
        printItems(Array(items.prefix(command == "scan" ? 8 : .max)))
        if command == "scan", items.count > 8 { print("    … 另外 \(items.count - 8) 项") }
    }
    for s in report.skipped { print("\n跳过 \(short(s.path))：\(s.reason)") }
    let safe = report.items.filter { $0.risk == .safe }
    print("\n共 \(size(report.totalSize))，其中可放心清理 \(size(safe.reduce(0) { $0 + $1.size }))（✓），需确认（?）的默认不清理。")
    if command == "clean" { runClean(includeAll ? report.items : safe, origin: "cli") }

case "suggest":
    let report = await SmartScanner(junk: .withUserRules(at: AppPaths.userRulesFile())).scan(context: scanContext())
    let list = SuggestionBuilder.build(report)
    if jsonOut { printJSON(list); break }
    let items = Dictionary(report.items.map { ($0.path, $0) }, uniquingKeysWith: { a, _ in a })
    print("最多可以腾出 \(size(list.totalSize))")
    for s in list.suggestions {
        print("\n\(s.title)  \(size(s.size))\(s.recommended ? "（可放心清理）" : "（需确认）")\n  \(s.reason)")
        printItems(Array(s.paths.compactMap { items[$0] }.prefix(5)))
        if s.paths.count > 5 { print("    … 另外 \(s.paths.count - 5) 项") }
    }
    if !list.blocked.isEmpty { print("\n退出这些应用后还能清：") }
    for b in list.blocked {
        print("  \(pad(size(b.size), 10)) \(NSRunningApplication.runningApplications(withBundleIdentifier: b.bundleID).first?.localizedName ?? b.bundleID)")
    }

case "apps":
    let apps = await AppInventory().listWithSizes()
    if jsonOut { printJSON(apps); break }
    for a in apps.sorted(by: { $0.size > $1.size }) {
        print("\(pad(size(a.size), 10)) \(pad(a.name, 32)) \(a.bundleID)")
    }

case "uninstall":
    guard let query = args.first else { fail("请指定应用名") }
    let app = findApp(query)
    let appItem = CleanItem(path: app.path, size: await DiskUsage.allocatedSize(ofPath: app.path), category: .appBundle,
                            risk: .safe, source: "uninstall", isDirectory: true)
    let leftovers = await LeftoverFinder().leftovers(for: app)
    print("\(app.name)（\(app.bundleID)）")
    printItems([appItem] + leftovers)
    runClean([appItem] + leftovers, origin: "uninstall")

case "leftovers":
    let items = await LeftoverFinder().orphans(installed: AppInventory().list())
    if jsonOut { printJSON(items); break }
    printItems(items)
    print("\n共 \(items.count) 项，\(size(items.reduce(0) { $0 + $1.size }))。这些条目找不到对应应用，删除前请确认。")

case "large":
    let min = option("--min").flatMap(ByteFormat.parse) ?? Int64(settings.largeFileThresholdMB) * 1_000_000
    let roots = args.isEmpty ? nil : args.map { PathTools.expand($0, home: home) }
    let items = await LargeFileFinder(minSize: min, roots: roots).find()
    if jsonOut { printJSON(items); break }
    for i in items {
        print("  \(pad(size(i.size), 10)) \(i.modified.map { $0.formatted(date: .numeric, time: .omitted) } ?? "")  \(short(i.path))")
    }

case "projects":
    let roots = args.isEmpty ? nil : args.map { PathTools.expand($0, home: home) }
    let items = await ProjectArtifactFinder(roots: roots).find()
    if jsonOut { printJSON(items); break }
    for i in items { print("  \(i.risk == .safe ? "✓" : "?") \(pad(size(i.size), 10)) \(short(i.path))  \(i.note ?? "")") }
    print("\n共 \(size(items.reduce(0) { $0 + $1.size }))。✓ = 项目 30 天以上未改动。")

case "du":
    let path = PathTools.expand(args.first ?? "~", home: home)
    let nodes = await SpaceLens.children(of: path)
    let total = max(nodes.reduce(0) { $0 + $1.size }, 1)
    for n in nodes.prefix(30) {
        let bar = String(repeating: "█", count: Int(Double(n.size) / Double(total) * 30))
        print("\(pad(size(n.size), 10)) \(pad(bar, 31)) \(n.name)\(n.isDirectory ? "/" : "")")
    }

case "explain":
    guard let raw = args.first else { fail("请指定路径") }
    let path = PathTools.expand(raw, home: home)
    guard let ai = AIProvider.resolve(settings: settings, env: EnvFile.load(), appleAvailable: AppleChatClient.availability.available) else {
        fail(AIError.notConfigured.errorDescription!)
    }
    var isDir: ObjCBool = false
    guard FileManager.default.fileExists(atPath: path, isDirectory: &isDir) else { fail("路径不存在") }
    let modified = (try? FileManager.default.attributesOfItem(atPath: path))?[.modificationDate] as? Date
    let advisor = CleanAdvisor(client: ai)
    do {
        for try await chunk in advisor.explain(path: path, size: await DiskUsage.allocatedSize(ofPath: path), isDirectory: isDir.boolValue, modified: modified) {
            print(chunk, terminator: "")
            fflush(stdout)
        }
        print()
    } catch { fail(error.localizedDescription) }

case "advise":
    guard let ai = AIProvider.resolve(settings: settings, env: EnvFile.load(), appleAvailable: AppleChatClient.availability.available) else {
        fail(AIError.notConfigured.errorDescription!)
    }
    let report = await scanJunk()
    do {
        // 和应用共用解读缓存
        var cache = AINoteCache.load()
        let advice = try await CleanAdvisor(client: ai).review(items: report.items, cache: &cache)
        try? cache.save()
        if jsonOut { printJSON(advice); break }
        print(advice.summary + "\n")
        let sizes = Dictionary(report.items.map { ($0.path, $0.size) }, uniquingKeysWith: { a, _ in a })
        for r in advice.recommendations {
            let mark = switch r.action { case .clean: "✓"; case .keep: "✗"; case .review: "?" }
            print("  \(mark) \(pad(size(sizes[r.path] ?? 0), 10)) \(short(r.path))  \(r.reason)")
        }
    } catch { fail(error.localizedDescription) }

case "schedule":
    let sub = args.first ?? "list"
    let store = ScheduleStore()
    switch sub {
    case "run", "run-all":
        let running = Set(NSWorkspace.shared.runningApplications.compactMap(\.bundleIdentifier))
        if sub == "run-all" {
            // 立即运行：清掉上次运行时间，让所有启用的任务都到期
            try? store.save(store.load().map { var t = $0; t.lastRun = nil; return t })
        }
        let done = await ScheduleRunner(settings: settings).runDue(store: store, runningBundleIDs: running)
        if done.isEmpty { print("没有到期的任务。") }
        for (task, _) in done { print("\(task.name)：\(task.lastMessage ?? "")") }
    default:
        let tasks = store.load()
        if jsonOut { printJSON(ScheduleFile(tasks: tasks)); break }
        if tasks.isEmpty { print("还没有定时任务。在轻扫清理的「定时清理」里添加。") }
        for t in tasks {
            let next = t.enabled ? "\(t.whenText)，下次 \(t.nextRun().formatted(date: .numeric, time: .shortened))" : "已停用"
            print("\(t.enabled ? "●" : "○") \(pad(t.name, 24)) \(t.summary)  \(next)")
            if let m = t.lastMessage { print("    上次：\(m)") }
        }
    }

case "history":
    let records = HistoryStore().load()
    if jsonOut { printJSON(records); break }
    for r in records.prefix(20) {
        let undo = r.canUndo ? "可撤销" : (r.entries.contains { $0.restored } ? "已撤销" : "")
        print("\(r.id.uuidString.prefix(8))  \(r.date.formatted(date: .numeric, time: .shortened))  \(pad(size(r.freedBytes), 10)) \(r.entries.count) 项  \(r.origin)  \(undo)")
    }

case "undo":
    let store = HistoryStore()
    let records = store.load()
    let target = args.first.flatMap { id in records.first { $0.id.uuidString.lowercased().hasPrefix(id.lowercased()) } }
        ?? records.first { $0.canUndo }
    guard let record = target else { fail("没有可撤销的记录") }
    let (updated, failures) = Cleaner.undo(record)
    try? store.replace(updated)
    print("已恢复 \(updated.entries.filter(\.restored).count - record.entries.filter(\.restored).count) 项。")
    for f in failures { print("  ✗ \(short(f.path))：\(f.reason)") }

case "rules":
    let rules = JunkScanner.withUserRules(at: AppPaths.userRulesFile()).rules
    if jsonOut { printJSON(RuleFile(rules: rules)); break }
    for r in rules { print("\(pad(r.id, 24)) \(pad(r.category.title, 18)) \(r.risk == .safe ? "✓" : "?") \(r.title)") }

case "help", "-h", "--help":
    print(usage)

case "--version", "version":
    print("whisk \(appVersion)")

default:
    print(usage)
    exit(2)
}
