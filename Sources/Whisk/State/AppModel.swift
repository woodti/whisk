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

enum LoadState: Equatable {
    case idle, loading, loaded
}

@MainActor @Observable
final class AppModel {
    var pane: Pane = .smartScan
    var settings = AppSettings.load() {
        didSet { if settings != oldValue { try? settings.save(); refreshAI() } }
    }
    var volume = VolumeInfo.forHome()
    var hasFullDiskAccess = Permissions.hasFullDiskAccess()

    // 智能扫描
    var scanning = false
    var scanProgress = ScanProgress(message: "", fraction: 0)
    var report: ScanReport?
    var selection: Set<String> = []
    private var scanTask: Task<Void, Never>?

    // AI
    /// 当前可用的模型；nil 表示没配置
    var ai: (any ChatBackend)?
    /// Apple 智能是否可用，不可用时的原因
    var appleAI = AppleChatClient.availability
    private var noteCache: AINoteCache?
    var advice: AIAdvice?
    var adviceLoading = false
    var adviceError: String?
    /// 应用 AI 补丁前的勾选，用于撤销
    var selectionBeforeAdvice: Set<String>?
    var explainRequest: ExplainRequest?

    // 卸载
    var apps: [InstalledApp] = []
    var appsState = LoadState.idle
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
    var projects: [CleanItem] = []
    var projectsState = LoadState.idle
    var projectSelection: Set<String> = []

    // 空间透镜
    var lensPath: String = UserHome.url.path
    var lensNodes: [DiskNode] = []
    var lensLoading = false
    private var lensCache: [String: [DiskNode]] = [:]

    // 清理
    var cleaning = false
    var history: [CleanRecord] = HistoryStore().load()
    /// 最近一次清理结果，用于横幅
    var lastRecord: CleanRecord?

    let home = UserHome.url

    // 定时清理
    var schedules: [ScheduledTask] = ScheduleStore().load()
    var runningScheduleIDs: Set<UUID> = []
    var backgroundAgentStatus: SMAppService.Status = .notRegistered
    private var scheduleTimer: Timer?
    static let agent = SMAppService.agent(plistName: "app.whisk.mac.schedule.plist")

    init() {
        refreshAI()
        backgroundAgentStatus = Self.agent.status
        // 应用打开时每分钟检查一次到期任务（后台登录项开启时交给它）
        scheduleTimer = Timer.scheduledTimer(withTimeInterval: 60, repeats: true) { _ in
            Task { @MainActor in self.runDueSchedules() }
        }
        Task { runDueSchedules() }
    }

    func refreshAI() {
        appleAI = AppleChatClient.availability
        ai = AIProvider.resolve(settings: settings, env: EnvFile.load(), appleAvailable: appleAI.available)
    }

    /// 把 DeepSeek 密钥写进 ~/.env（密钥不存在应用设置里）
    func saveDeepSeekKey(_ key: String) throws {
        let k = key.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !k.isEmpty else { return }
        try EnvFile.write(key: "DEEPSEEK_API", value: k)
        if settings.aiProvider == .local || settings.aiProvider == .apple { settings.aiProvider = .cloud }
        refreshAI()
    }

    /// 只在值变化时赋值，避免无谓地触发界面更新
    func refreshSystemState() {
        let v = VolumeInfo.forHome()
        if v != volume { volume = v }
        let fda = Permissions.hasFullDiskAccess()
        if fda != hasFullDiskAccess { hasFullDiskAccess = fda }
    }

    func short(_ path: String) -> String { PathTools.abbreviate(path, home: home) }

    // MARK: 智能扫描

    func startScan() {
        guard !scanning else { return }
        scanning = true
        advice = nil
        adviceError = nil
        selectionBeforeAdvice = nil
        lastRecord = nil
        scanProgress = ScanProgress(message: "正在准备…", fraction: 0)
        refreshSystemState()
        let running = Set(NSWorkspace.shared.runningApplications.compactMap(\.bundleIdentifier))
        let context = ScanContext(excludedPaths: settings.excludedPaths, runningBundleIDs: running)
        let rulesURL = AppPaths.userRulesFile()
        scanTask = Task {
            let report = await Task.detached(priority: .userInitiated) {
                await JunkScanner.withUserRules(at: rulesURL).scan(context: context) { p in
                    Task { @MainActor in if self.scanning { self.scanProgress = p } }
                }
            }.value
            guard !Task.isCancelled else { return }
            self.report = report
            self.selection = report.defaultSelection
            self.scanning = false
            // 扫完自动让 AI 解读，用户不用找按钮
            if self.ai != nil && self.settings.aiAutoReview && !report.items.isEmpty { self.requestAdvice() }
        }
    }

    func cancelScan() {
        scanTask?.cancel()
        scanning = false
    }

    var selectedItems: [CleanItem] {
        report?.items.filter { selection.contains($0.path) } ?? []
    }

    // MARK: AI

    func requestAdvice() {
        guard let ai, let items = report?.items, !items.isEmpty, !adviceLoading else { return }
        adviceLoading = true
        adviceError = nil
        // 重新解读前先恢复原勾选，避免补丁叠加
        if let before = selectionBeforeAdvice { selection = before; selectionBeforeAdvice = nil }
        var cache = noteCache ?? AINoteCache.load()
        Task {
            do {
                let advice = try await CleanAdvisor(client: ai).review(items: items, cache: &cache)
                self.noteCache = cache
                try? cache.save()
                self.advice = advice
                let patch = CleanAdvisor.patch(from: advice, items: items)
                self.selectionBeforeAdvice = self.selection
                withAnimation { self.selection = patch.apply(to: self.selection) }
            } catch {
                self.adviceError = error.localizedDescription
            }
            self.adviceLoading = false
        }
    }

    func revertAdvice() {
        guard let before = selectionBeforeAdvice else { return }
        withAnimation { selection = before }
        selectionBeforeAdvice = nil
    }

    func recommendation(for path: String) -> AIRecommendation? {
        advice?.recommendations.first { $0.path == path }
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

        try? HistoryStore().append(record)
        history = HistoryStore().load()
        lastRecord = record
        refreshSystemState()
        lensCache.removeAll()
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
        let (updated, _) = Cleaner.undo(record)
        try? HistoryStore().replace(updated)
        history = HistoryStore().load()
        if lastRecord?.id == record.id { lastRecord = nil }
        refreshSystemState()
        lensCache.removeAll()
    }

    // MARK: 应用卸载

    func loadApps(force: Bool = false) {
        guard appsState == .idle || force else { return }
        appsState = .loading
        Task {
            let apps = await Task.detached { await AppInventory().listWithSizes() }.value
            self.apps = apps
            self.appsState = .loaded
        }
    }

    func loadLeftovers(for app: InstalledApp) {
        guard leftovers[app.id] == nil else { return }
        Task {
            let items = await Task.detached { await LeftoverFinder().leftovers(for: app) }.value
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
            let installed = apps.isEmpty ? AppInventory().list() : apps
            let items = await Task.detached { await LeftoverFinder().orphans(installed: installed) }.value
            self.orphans = items
            self.orphanSelection = []
            self.orphansState = .loaded
        }
    }

    // MARK: 大文件 / 项目

    func loadLargeFiles() {
        largeState = .loading
        let min = Int64(settings.largeFileThresholdMB) * 1_000_000
        Task {
            let items = await Task.detached { LargeFileFinder(minSize: min).find() }.value
            self.largeFiles = items
            self.largeSelection = []
            self.largeState = .loaded
        }
    }

    func loadProjects() {
        projectsState = .loading
        Task {
            let items = await Task.detached { await ProjectArtifactFinder().find() }.value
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
        lensPath = path
        if let cached = lensCache[path] {
            lensNodes = cached
            return
        }
        lensLoading = true
        lensNodes = []
        Task {
            let nodes = await Task.detached { await SpaceLens.children(of: path) }.value
            self.lensCache[path] = nodes
            if self.lensPath == path {
                self.lensNodes = nodes
                self.lensLoading = false
            }
        }
    }

    func reloadLens() {
        lensCache[lensPath] = nil
        openLens(lensPath)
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
        return await Task.detached {
            var items = await ScheduleRunner(settings: settings).matches(for: task, runningBundleIDs: running)
            if task.kind == .folder {
                let sizes = await DiskUsage.allocatedSizes(ofPaths: items.map(\.path))
                for i in items.indices { items[i].size = sizes[items[i].path] ?? 0 }
            }
            return items.sorted { $0.size > $1.size }
        }.value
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
            try? HistoryStore().append(record)
            self.history = HistoryStore().load()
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
            schedules = ScheduleStore().load() // 后台跑过的结果同步进来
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
