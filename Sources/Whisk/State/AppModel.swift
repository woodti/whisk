import AppKit
import WhiskCore
import Observation
import ServiceManagement
import SwiftUI

enum Pane: String, CaseIterable, Identifiable {
    case smartScan, uninstaller, largeFiles, projects, spaceLens, schedules, history
    var id: String { rawValue }
    var title: String {
        switch self {
        case .smartScan: "智能扫描"
        case .uninstaller: "应用卸载"
        case .largeFiles: "大文件"
        case .projects: "项目瘦身"
        case .spaceLens: "空间透镜"
        case .schedules: "定时清理"
        case .history: "清理记录"
        }
    }
    var symbol: String {
        switch self {
        case .smartScan: "sparkles"
        case .uninstaller: "xmark.app"
        case .largeFiles: "doc.richtext"
        case .projects: "folder.badge.gearshape"
        case .spaceLens: "chart.pie"
        case .schedules: "calendar.badge.clock"
        case .history: "clock.arrow.circlepath"
        }
    }
    var shortcut: KeyEquivalent { KeyEquivalent(Character("\(Pane.allCases.firstIndex(of: self)! + 1)")) }
}

/// 要交给 AI 解释的对象
struct ExplainRequest: Identifiable {
    let id = UUID()
    var path: String
    var size: Int64?
    var isDirectory: Bool
    var modified: Date?
}

/// 在后台线程执行。和 `Task.detached` 不同，外层任务取消时这里也会跟着取消。
@concurrent
func offMain<T: Sendable>(_ work: @Sendable () async -> T) async -> T {
    await work()
}

enum LoadState: Equatable {
    case idle, loading, loaded
}

@MainActor @Observable
final class AppModel {
    var pane: Pane = .smartScan
    var settings = AppSettings.load() {
        didSet {
            guard settings != oldValue else { return }
            try? settings.save()
            refreshAI()
            if settings.trashReminderEnabled != oldValue.trashReminderEnabled
                || settings.trashReminderThresholdMB != oldValue.trashReminderThresholdMB { trashReminder.settingsChanged() }
        }
    }
    /// 启动后在后台查询，查到之前为 nil
    var volume: VolumeInfo?
    /// 查到结果之前当作有权限，免得提示条闪一下
    var hasFullDiskAccess = true
    private var systemStateTask: Task<Void, Never>?

    // 智能扫描
    var scanning = false
    var scanProgress = ScanProgress(message: "", fraction: 0)
    var report: ScanReport? {
        didSet { suggestions = report.map(SuggestionBuilder.build) ?? SuggestionList() }
    }
    private(set) var suggestions = SuggestionList()
    /// 常规垃圾已经列出来了，还在后台继续找更多
    var digging = false
    /// 正在等它退出的应用
    var quittingAppID: String?
    var quitError: String?
    /// 交换文件占的空间，重启才能腾出来
    private(set) var swapSize: Int64 = 0
    var selection: Set<String> = []
    /// 扫描时正在运行的应用：Bundle ID → 名字
    private(set) var runningAppNames: [String: String] = [:]
    private var scanTask: Task<Void, Never>?
    private var scanRun = 0

    // AI
    /// 当前可用的模型；nil 表示没配置
    var ai: (any ChatBackend)?
    /// Apple 智能是否可用，不可用时的原因
    var appleAI: (available: Bool, reason: String?) = (false, nil)
    private var aiTask: Task<Void, Never>?
    var advice: AIAdvice? {
        didSet {
            recommendations = Dictionary((advice?.recommendations ?? []).map { ($0.path, $0) }, uniquingKeysWith: { a, _ in a })
        }
    }
    private var recommendations: [String: AIRecommendation] = [:]
    var adviceLoading = false
    private(set) var adviceProgress: AIReviewProgress?
    private var adviceTask: Task<Void, Never>?
    private var adviceRun = 0
    var adviceError: String?
    /// 应用 AI 补丁前的勾选，用于撤销
    var selectionBeforeAdvice: Set<String>?
    var explainRequest: ExplainRequest?

    // 卸载
    var apps: [InstalledApp] = []
    var appsState = LoadState.idle
    /// 读取应用列表时正在运行的应用
    private(set) var openAppIDs: Set<String> = []
    var selectedAppID: String?
    var leftovers: [String: [CleanItem]] = [:]
    var leftoverSelection: Set<String> = []
    var orphans: [CleanItem] = []
    var orphansState = LoadState.idle
    var orphanSelection: Set<String> = []

    // 大文件、项目
    var largeFiles: [CleanItem] = []
    var largeState = LoadState.idle
    var largeSelection: Set<String> = []
    private var largeTask: Task<Void, Never>?
    var projects: [CleanItem] = []
    var projectsState = LoadState.idle
    var projectSelection: Set<String> = []
    private var projectsTask: Task<Void, Never>?

    // 空间透镜
    var lensPath: String = UserHome.url.path
    var lensNodes: [DiskNode] = []
    /// 正在统计：`lensNodes` 里是目前为止的结果，大小还会变
    var lensLoading = false
    private var lensRun = 0
    /// 最近看过的文件夹。删了东西就地扣减，不重新统计
    private var lensCache = SpaceLensCache(limit: 16)
    /// 勾选要删的条目，跨文件夹保留，按勾选顺序
    var lensMarked: [DiskNode] = []
    private var lensTask: Task<Void, Never>?

    // 清理
    var cleaning = false
    /// 只在「清理记录」页面打开时才在内存里，nil 表示没有加载
    private(set) var history: [CleanRecord]?
    private(set) var historyTotal: Int64 = 0
    private var showsHistory = false
    /// 最近一次清理结果，用于横幅
    var lastRecord: CleanRecord?

    let home = UserHome.url
    let trashReminder = TrashReminderController()

    // 定时清理
    var schedules: [ScheduledTask] = ScheduleStore().load()
    var runningScheduleIDs: Set<UUID> = []
    var backgroundAgentStatus: SMAppService.Status = .notRegistered
    private var scheduleTimer: Timer?
    nonisolated static let agentPlist = "app.whisk.mac.schedule.plist"
    static let agent = SMAppService.agent(plistName: agentPlist)

    init() {
        refreshAI()
        refreshSystemState()
        trashReminder.start(model: self)
        // 应用打开时每分钟检查一次到期任务（后台登录项开启时交给它）
        scheduleTimer = Timer.scheduledTimer(withTimeInterval: 60, repeats: true) { _ in
            Task { @MainActor in self.runDueSchedules() }
        }
        scheduleTimer?.tolerance = 10
        Task {
            backgroundAgentStatus = await offMain { SMAppService.agent(plistName: Self.agentPlist).status }
            runDueSchedules()
        }
    }

    func refreshAI() {
        aiTask?.cancel()
        let settings = settings
        aiTask = Task {
            let (apple, backend) = await offMain {
                let apple = AppleChatClient.availability
                return (apple, AIProvider.resolve(settings: settings, env: EnvFile.load(), appleAvailable: apple.available))
            }
            guard !Task.isCancelled else { return }
            appleAI = apple
            ai = backend
        }
    }

    /// 把 DeepSeek 密钥写进 ~/.env（密钥不存在应用设置里）
    func saveDeepSeekKey(_ key: String, variable: String = "DEEPSEEK_API") throws {
        let k = key.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !k.isEmpty else { return }
        try EnvFile.write(key: variable, value: k)
        if settings.aiProvider == .local || settings.aiProvider == .apple { settings.aiProvider = .cloud }
        refreshAI()
    }

    /// 在「问 AI」弹窗里输入密钥：保存、打开 AI，并等新配置生效
    func setUpAI(key: String) async throws {
        // 正在用的密钥被拒绝时替换同一个变量，否则新密钥会被旧的盖住
        let source = (ai as? ChatClient)?.config.source ?? ""
        try saveDeepSeekKey(key, variable: source.hasSuffix("_KEY") ? source : "DEEPSEEK_API")
        await aiTask?.value
    }

    /// 只在值变化时赋值，避免无谓地触发界面更新
    func refreshSystemState() {
        systemStateTask?.cancel()
        systemStateTask = Task {
            let (v, fda) = await offMain { (VolumeInfo.forHome(), Permissions.hasFullDiskAccess()) }
            guard !Task.isCancelled else { return }
            if v != volume { volume = v }
            if fda != hasFullDiskAccess { hasFullDiskAccess = fda }
        }
    }

    func short(_ path: String) -> String { PathTools.abbreviate(path, home: home) }

    // MARK: 智能扫描

    func startScan() {
        guard !scanning else { return }
        scanTask?.cancel()
        scanRun += 1
        let run = scanRun
        scanning = true
        digging = false
        quitError = nil
        swapSize = UserHome.override == nil ? SwapUsage.current() : 0
        discardAdvice()
        lastRecord = nil
        scanProgress = ScanProgress(message: "正在准备…", fraction: 0)
        refreshSystemState()
        runningAppNames = Dictionary(NSWorkspace.shared.runningApplications.compactMap { app in
            app.bundleIdentifier.map { ($0, app.localizedName ?? $0) }
        }, uniquingKeysWith: { a, _ in a })
        let running = NSWorkspace.shared.runningApplications.compactMap { app in
            app.bundleIdentifier.map { id in
                RunningApp(bundleID: id, names: [app.localizedName, app.bundleURL?.deletingPathExtension().lastPathComponent,
                                                 app.executableURL?.lastPathComponent].compactMap { $0 }, pid: app.processIdentifier)
            }
        }
        let context = ScanContext(excludedPaths: settings.excludedPaths, runningApps: running, fullDiskAccess: hasFullDiskAccess && volume != nil)
        let rulesURL = AppPaths.userRulesFile()
        scanTask = Task {
            // 用流按顺序送回来，免得后一批先到
            let (batches, feed) = AsyncStream.makeStream(of: ScanReport.self)
            async let done: Void = offMain {
                await SmartScanner(junk: .withUserRules(at: rulesURL)).scan(context: context) { p in
                    Task { @MainActor in if run == self.scanRun, self.scanning || self.digging { self.scanProgress = p } }
                } onFound: { feed.yield($0) }
                feed.finish()
            }
            for await batch in batches {
                guard !Task.isCancelled, run == self.scanRun else { break }
                if self.scanning {
                    self.report = batch
                    self.selection = batch.defaultSelection
                    self.scanning = false
                    self.digging = true
                } else {
                    // 期间用户可能已经清理或改过勾选，只添新的
                    self.report?.append(batch)
                    self.selection.formUnion(batch.defaultSelection)
                }
            }
            await done
            guard !Task.isCancelled, run == self.scanRun else { return }
            self.digging = false
            await self.aiTask?.value
            // 扫完自动让 AI 解读，用户不用找按钮
            guard self.ai != nil, self.settings.aiAutoReview, self.report != nil else { return }
            self.requestAdvice()
            await self.adviceTask?.value
            guard run == self.scanRun else { return }
            await self.findUnknownFolders(run: run, running: running)
        }
    }

    /// 规则认不出的大文件夹，问 AI 是什么。只列出它认为能删的，从不自动勾选
    private func findUnknownFolders(run: Int, running: [RunningApp]) async {
        guard let ai, let report, adviceError == nil else { return }
        let excluded = settings.excludedPaths
        let found = await offMain { () -> [CleanItem] in
            let items = Array(await UnknownFolderFinder().find(excluding: report, excludedPaths: excluded, running: running).prefix(30))
            guard !items.isEmpty else { return [] }
            var cache = AINoteCache.load()
            guard let advice = try? await CleanAdvisor(client: ai).review(items: items, cache: &cache) else { return [] }
            try? cache.save()
            let reasons = Dictionary(advice.recommendations.filter { $0.action == .clean }.map { ($0.path, $0.reason) }, uniquingKeysWith: { a, _ in a })
            return items.compactMap { item in
                guard let reason = reasons[item.path] else { return nil }
                var item = item
                item.note = reason
                return item
            }
        }
        guard run == scanRun, !found.isEmpty, self.report != nil else { return }
        self.report?.append(ScanReport(items: found))
    }

    /// 请应用退出，退出后把它的缓存加进来并勾上
    func quitAndInclude(_ blocked: BlockedCache) {
        guard quittingAppID == nil else { return }
        quittingAppID = blocked.bundleID
        quitError = nil
        let run = scanRun
        let name = runningAppNames[blocked.bundleID] ?? blocked.bundleID
        Task {
            defer { quittingAppID = nil }
            let apps = NSRunningApplication.runningApplications(withBundleIdentifier: blocked.bundleID)
            apps.forEach { $0.terminate() }
            for _ in 0..<50 where apps.contains(where: { !$0.isTerminated }) { try? await Task.sleep(for: .milliseconds(200)) }
            guard run == scanRun, var report else { return }
            guard apps.allSatisfy(\.isTerminated) else {
                quitError = "\(name) 还没有退出，可能在等你保存内容。退出后重新扫描即可。"
                return
            }
            var items = report.blocked.filter { $0.blockedBy == blocked.bundleID }
            report.blocked.removeAll { $0.blockedBy == blocked.bundleID }
            for i in items.indices {
                items[i].blockedBy = nil
                if items[i].title == nil { items[i].title = "\(name) · 缓存" }
            }
            let batch = ScanReport(items: items)
            report.append(batch)
            withAnimation {
                self.report = report
                self.selection.formUnion(batch.defaultSelection)
            }
        }
    }

    /// 只在运行中的普通应用才值得提示退出，系统服务和自己除外
    var quittableCaches: [BlockedCache] {
        suggestions.blocked.filter { b in
            b.bundleID != Bundle.main.bundleIdentifier
                && NSRunningApplication.runningApplications(withBundleIdentifier: b.bundleID).contains { $0.activationPolicy == .regular }
        }
    }

    func cancelScan() {
        scanTask?.cancel()
        scanning = false
        digging = false
    }

    var selectedItems: [CleanItem] {
        report?.items.filter { selection.contains($0.path) } ?? []
    }

    // MARK: AI

    func requestAdvice() {
        // 项目产物、模拟器这些规则已经说得很清楚，不用再问 AI，也不把项目名发出去
        guard let ai, let items = report?.items.filter({ CleanCategory.junkCategories.contains($0.category) }), !items.isEmpty, !adviceLoading else { return }
        adviceLoading = true
        adviceError = nil
        adviceProgress = nil
        // 重新解读前先恢复原勾选，避免补丁叠加
        if let before = selectionBeforeAdvice { selection = before; selectionBeforeAdvice = nil }
        adviceRun += 1
        let run = adviceRun
        adviceTask = Task {
            var cache = await offMain { AINoteCache.load() }
            let result: Result<AIAdvice, Error>
            do {
                result = .success(try await CleanAdvisor(client: ai).review(items: items, cache: &cache) { progress in
                    await self.showAdviceProgress(progress, run: run)
                })
            } catch {
                result = .failure(error)
            }
            let updated = cache
            await offMain { try? updated.save() }
            // 期间又重新扫描了，这次的结果作废（已经读过的在缓存里，不会重复问）
            guard run == self.adviceRun else { return }
            self.adviceLoading = false
            switch result {
            case .success(let advice):
                self.advice = advice
                let patch = CleanAdvisor.patch(from: advice, items: items)
                self.selectionBeforeAdvice = self.selection
                withAnimation { self.selection = patch.apply(to: self.selection) }
            case .failure(let error):
                self.advice = nil
                if !(error is CancellationError) { self.adviceError = error.localizedDescription }
            }
        }
    }

    /// 读完一批就先显示一批
    private func showAdviceProgress(_ progress: AIReviewProgress, run: Int) {
        guard run == adviceRun else { return }
        adviceProgress = progress
        advice = AIAdvice(summary: "", recommendations: progress.recommendations)
    }

    /// 停止解读，保留已经读完的部分
    func stopAdvice() {
        adviceTask?.cancel()
    }

    /// 重新扫描时丢掉正在进行的解读
    private func discardAdvice() {
        adviceTask?.cancel()
        adviceRun += 1
        adviceLoading = false
        adviceProgress = nil
        advice = nil
        adviceError = nil
        selectionBeforeAdvice = nil
    }

    func revertAdvice() {
        guard let before = selectionBeforeAdvice else { return }
        withAnimation { selection = before }
        selectionBeforeAdvice = nil
    }

    func recommendation(for path: String) -> AIRecommendation? {
        recommendations[path]
    }

    func explain(_ item: CleanItem) {
        explainRequest = ExplainRequest(path: item.path, size: item.size, isDirectory: item.isDirectory, modified: item.modified)
    }

    func explain(path: String, size: Int64?, isDirectory: Bool) {
        explainRequest = ExplainRequest(path: path, size: size, isDirectory: isDirectory, modified: nil)
    }

    // MARK: 清理

    /// 执行清理，返回记录。会写入历史并刷新磁盘空间。
    @discardableResult
    func clean(_ items: [CleanItem], origin: String, mode: CleanMode? = nil) async -> CleanRecord {
        cleaning = true
        defer { cleaning = false }
        let policy = SafetyPolicy(home: home, excludedPaths: settings.excludedPaths)
        let mode = mode ?? settings.cleanMode
        var record = await Task.detached(priority: .userInitiated) {
            Cleaner(policy: policy).clean(items, mode: mode, origin: origin)
        }.value

        // /Applications 里不属于当前用户的应用，交给访达（会弹出密码框）
        let appFailures = record.failures.filter { $0.path.hasSuffix(".app") }
        if !appFailures.isEmpty, mode == .trash {
            for f in appFailures {
                let url = URL(fileURLWithPath: f.path)
                if let moved = try? await NSWorkspace.shared.recycle([url]) {
                    let size = items.first { $0.path == f.path }?.size ?? 0
                    record.entries.append(CleanEntry(originalPath: f.path, trashedPath: moved[url]?.path, size: size, category: .appBundle))
                    record.failures.removeAll { $0.path == f.path }
                }
            }
        }

        await finish(record)
        return record
    }

    private func finish(_ record: CleanRecord) async {
        await offMain { try? HistoryStore().append(record) }
        await reloadHistory()
        lastRecord = record
        refreshSystemState()
        applyToLens(record)
    }

    /// 从提醒小窗清空废纸篓。扫描结果里对应的条目一起去掉
    func emptyTrash(_ items: [CleanItem], using emptier: TrashEmptier) async -> CleanRecord {
        cleaning = true
        defer { cleaning = false }
        let record = await emptier.run(items)
        await finish(record)
        // 只删了一部分的还在废纸篓里
        let removed = Set(record.entries.map(\.originalPath)).subtracting(record.failures.map(\.path))
        report?.items.removeAll { removed.contains($0.path) }
        selection.subtract(removed)
        return record
    }

    func cleanSelectedJunk() async {
        let items = selectedItems
        let record = await clean(items, origin: "smart-scan")
        let removed = Set(record.entries.map(\.originalPath))
        report?.items.removeAll { removed.contains($0.path) }
        selection.subtract(removed)
        // 清理过后，原来的总结和「恢复原勾选」都过时了
        if !removed.isEmpty, var advice {
            advice.recommendations.removeAll { removed.contains($0.path) }
            let kept = advice.recommendations.count
            advice.summary = "已清理 \(removed.count) 项，释放 \(ByteFormat.string(record.entries.reduce(0) { $0 + $1.size }))。"
                + (kept > 0 ? "剩下的 \(kept) 项是 AI 建议保留或需要你自己确认的，可以展开逐项看理由。" : "")
            self.advice = advice
            selectionBeforeAdvice = nil
        }
    }

    func undo(_ record: CleanRecord) {
        guard !cleaning else { return }
        cleaning = true
        Task {
            await offMain {
                let (updated, _) = Cleaner.undo(record)
                try? HistoryStore().replace(updated)
            }
            await reloadHistory()
            if lastRecord?.id == record.id { lastRecord = nil }
            cleaning = false
            refreshSystemState()
            // 放回来的东西可能在任何文件夹里，这时才需要重新统计
            lensCache.removeAll()
            if !lensNodes.isEmpty { openLens(lensPath) }
        }
    }

    // MARK: 清理记录

    func openHistory() async {
        showsHistory = true
        await reloadHistory()
    }

    /// 离开页面就释放：几百次清理的明细可能有几万条
    func closeHistory() {
        showsHistory = false
        history = nil
    }

    private func reloadHistory() async {
        guard showsHistory else { return }
        let (records, total) = await offMain {
            let records = HistoryStore().load()
            return (records, CleanRecord.totalFreed(records))
        }
        guard showsHistory else { return }
        history = records
        historyTotal = total
    }

    // MARK: 应用卸载

    func loadApps(force: Bool = false) {
        guard appsState == .idle || force else { return }
        appsState = .loading
        openAppIDs = Set(NSWorkspace.shared.runningApplications.compactMap(\.bundleIdentifier))
        Task {
            let apps = await offMain { await AppInventory().listWithSizes() }
            self.apps = apps
            self.appsState = .loaded
        }
    }

    func loadLeftovers(for app: InstalledApp) {
        guard leftovers[app.id] == nil else { return }
        Task {
            let items = await offMain { await LeftoverFinder().leftovers(for: app) }
            self.leftovers[app.id] = items
            self.leftoverSelection.formUnion(items.map(\.path))
        }
    }

    func uninstall(_ app: InstalledApp) async {
        let appItem = CleanItem(path: app.path, size: app.size, category: .appBundle, risk: .safe, source: "uninstall", isDirectory: true)
        let extra = (leftovers[app.id] ?? []).filter { leftoverSelection.contains($0.path) }
        let record = await clean([appItem] + extra, origin: "uninstall", mode: .trash)
        if record.entries.contains(where: { $0.originalPath == app.path }) {
            apps.removeAll { $0.id == app.id }
            leftovers[app.id] = nil
            selectedAppID = nil
        }
    }

    func loadOrphans() {
        orphansState = .loading
        Task {
            let known = apps
            let items = await offMain {
                await LeftoverFinder().orphans(installed: known.isEmpty ? AppInventory().list() : known)
            }
            self.orphans = items
            self.orphanSelection = []
            self.orphansState = .loaded
        }
    }

    // MARK: 大文件 / 项目

    func loadLargeFiles() {
        largeState = .loading
        let min = Int64(settings.largeFileThresholdMB) * 1_000_000
        // 换了体积条件就停掉上一次查找，免得旧结果后到、盖掉新的
        largeTask?.cancel()
        largeTask = Task {
            let items = await offMain { await LargeFileFinder(minSize: min).find() }
            guard !Task.isCancelled else { return }
            self.largeFiles = items
            self.largeSelection = []
            self.largeState = .loaded
        }
    }

    func loadProjects() {
        projectsState = .loading
        projectsTask?.cancel()
        projectsTask = Task {
            let items = await offMain { await ProjectArtifactFinder().find() }
            guard !Task.isCancelled else { return }
            self.projects = items
            self.projectSelection = Set(items.filter { $0.risk == .safe }.map(\.path))
            self.projectsState = .loaded
        }
    }

    func cleanList(_ items: [CleanItem], selection: Set<String>, origin: String) async -> Set<String> {
        let record = await clean(items.filter { selection.contains($0.path) }, origin: origin)
        return Set(record.entries.map(\.originalPath))
    }

    // MARK: 空间透镜

    func openLens(_ path: String) {
        // 离开还没统计完的文件夹，就别再占着磁盘
        lensTask?.cancel()
        lensPath = path
        if let cached = lensCache.nodes(at: path) {
            lensNodes = cached
            lensLoading = false
            return
        }
        lensLoading = true
        lensNodes = []
        lensRun += 1
        let run = lensRun
        lensTask = Task {
            let result = await offMain {
                await SpaceLens.scan(path) { partial in
                    Task { @MainActor in
                        // 换了文件夹，或者最终结果已经到了
                        guard run == self.lensRun, self.lensLoading, self.lensPath == path else { return }
                        self.lensNodes = partial
                    }
                }
            }
            guard !Task.isCancelled else { return }
            self.lensCache.store(result.nodes, nested: result.nested, at: path)
            self.lensNodes = result.nodes
            self.lensLoading = false
        }
    }

    func reloadLens() {
        lensCache.forget(lensPath)
        openLens(lensPath)
    }

    /// 已勾选，或者它所在的文件夹已勾选
    func isLensMarked(_ path: String) -> Bool {
        lensMarked.contains { PathTools.isSameOrInside(path, $0.path) }
    }

    /// 它所在的文件夹已勾选：这一项会跟着一起删，勾选框显示为不可改
    func isLensCoveredByParent(_ path: String) -> Bool {
        lensMarked.contains { $0.path != path && PathTools.isSameOrInside(path, $0.path) }
    }

    func setLensMarked(_ nodes: [DiskNode], _ on: Bool) {
        if on {
            for node in nodes where !isLensMarked(node.path) && lensProtection(node.path) == nil {
                // 勾了文件夹，里面单独勾过的就不用再列
                lensMarked.removeAll { PathTools.isSameOrInside($0.path, node.path) }
                lensMarked.append(node)
            }
        } else {
            let paths = Set(nodes.map(\.path))
            lensMarked.removeAll { paths.contains($0.path) }
        }
    }

    /// 不能整个删掉的位置（比如 ~/Library/Caches 本身）返回原因；勾选前就拦住，免得删的时候才失败
    func lensProtection(_ path: String) -> String? {
        do {
            try SafetyPolicy(home: home, excludedPaths: settings.excludedPaths).check(path, mustExist: false)
            return nil
        } catch {
            return error == .userExcluded ? "在白名单里" : "这个位置受保护，不能整个删掉，可以点进去删里面的东西"
        }
    }

    var lensMarkedSize: Int64 { lensMarked.reduce(0) { $0 + $1.size } }

    /// 移到废纸篓；同时选了文件夹和它里面的东西时只删外层
    func trashLens(_ nodes: [DiskNode]) async {
        let keep = Set(PathTools.outermost(nodes.map(\.path)))
        let items = nodes.filter { keep.contains($0.path) }.map {
            CleanItem(path: $0.path, size: $0.size, category: .largeFile, risk: .caution,
                      source: "space-lens", isDirectory: $0.isDirectory)
        }
        await clean(items, origin: "space-lens", mode: .trash)
    }

    /// 删掉的东西从各级统计里扣掉；没删成的保留勾选，方便再试
    private func applyToLens(_ record: CleanRecord) {
        var removed: [String: Int64] = [:]
        var added: [String: Int64] = [:]
        for entry in record.entries {
            removed[entry.originalPath] = entry.size
            if let trashed = entry.trashedPath { added[trashed] = entry.size }
        }
        guard !removed.isEmpty else { return }
        lensCache.apply(removed: removed, added: added)
        if !lensNodes.isEmpty, SpaceLensCache.listsDirectly(lensPath, added) {
            reloadLens()
        } else {
            lensNodes = SpaceLensCache.adjust(lensNodes, removed: removed, added: added)
        }
        lensMarked.removeAll { node in removed.keys.contains { PathTools.isSameOrInside(node.path, $0) } }
    }

    // MARK: 定时清理

    func saveSchedules() {
        try? ScheduleStore().save(schedules)
    }

    func upsertSchedule(_ task: ScheduledTask) {
        if let i = schedules.firstIndex(where: { $0.id == task.id }) { schedules[i] = task } else { schedules.append(task) }
        saveSchedules()
    }

    func deleteSchedule(_ task: ScheduledTask) {
        schedules.removeAll { $0.id == task.id }
        saveSchedules()
    }

    func previewSchedule(_ task: ScheduledTask) async -> [CleanItem] {
        let settings = settings
        let running = Set(NSWorkspace.shared.runningApplications.compactMap(\.bundleIdentifier))
        return await offMain {
            var items = await ScheduleRunner(settings: settings).matches(for: task, runningBundleIDs: running)
            if task.kind == .folder {
                let sizes = await DiskUsage.allocatedSizes(ofPaths: items.map(\.path))
                for i in items.indices { items[i].size = sizes[items[i].path] ?? 0 }
            }
            return items.sorted { $0.size > $1.size }
        }
    }

    func runSchedule(_ task: ScheduledTask) {
        guard !runningScheduleIDs.contains(task.id) else { return }
        runningScheduleIDs.insert(task.id)
        let settings = settings
        let running = Set(NSWorkspace.shared.runningApplications.compactMap(\.bundleIdentifier))
        Task {
            let (updated, record) = await Task.detached {
                await ScheduleRunner(settings: settings).run(task, runningBundleIDs: running)
            }.value
            await offMain { try? HistoryStore().append(record) }
            await self.reloadHistory()
            if let i = self.schedules.firstIndex(where: { $0.id == task.id }) {
                self.schedules[i].lastRun = updated.lastRun
                self.schedules[i].lastFreedBytes = updated.lastFreedBytes
                self.schedules[i].lastMessage = updated.lastMessage
            }
            self.saveSchedules()
            self.runningScheduleIDs.remove(task.id)
            self.refreshSystemState()
        }
    }

    func runDueSchedules() {
        guard backgroundAgentStatus != .enabled else {
            let saved = ScheduleStore().load() // 后台跑过的结果同步进来
            if saved != schedules { schedules = saved }
            return
        }
        for task in schedules where task.isDue() { runSchedule(task) }
    }

    func setBackgroundAgent(_ on: Bool) {
        do {
            if on { try Self.agent.register() } else { try Self.agent.unregister() }
        } catch {
            if on { SMAppService.openSystemSettingsLoginItems() }
        }
        backgroundAgentStatus = Self.agent.status
    }

    // MARK: 白名单

    func addToWhitelist(_ path: String) {
        let p = short(path)
        guard !settings.excludedPaths.contains(p) else { return }
        settings.excludedPaths.append(p)
        report?.items.removeAll { PathTools.isSameOrInside($0.path, path) }
        selection = selection.filter { !PathTools.isSameOrInside($0, path) }
    }

    func reveal(_ path: String) {
        NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)])
    }
}
