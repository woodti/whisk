import AppKit
import SwiftUI
import WhiskCore

struct SmartScanView: View {
    @Environment(AppModel.self) private var model
    @State private var confirming = false
    @State private var expanded: Set<String> = []
    /// false 看智能建议，true 按类别看全部
    @State private var showsAll = false
    @AppStorage("hideAIPromo") private var hideAIPromo = false

    var body: some View {
        Group {
            if model.scanning {
                scanningView
            } else if let report = model.report {
                resultView(report)
            } else {
                welcomeView
            }
        }
        .toolbar {
            ToolbarItemGroup {
                if model.report != nil && !model.scanning {
                    Button {
                        model.requestAdvice()
                    } label: {
                        Label("AI 解读", systemImage: "wand.and.sparkles")
                    }
                    .help(model.ai == nil ? "在设置的「AI」里开启后可用" : "让 AI 重新解读扫描结果（⌘I）")
                    .disabled(model.ai == nil || model.adviceLoading)

                    Button {
                        model.startScan()
                    } label: {
                        Label("重新扫描", systemImage: "arrow.clockwise")
                    }
                }
            }
        }
    }

    // MARK: 欢迎

    var welcomeView: some View {
        VStack(spacing: 24) {
            Spacer()
            Image(systemName: "sparkles")
                .font(.largeTitle.weight(.light))
                .imageScale(.large)
                .foregroundStyle(.tint)
            VStack(spacing: 8) {
                Text("给 Mac 腾出空间")
                    .font(.largeTitle.weight(.semibold))
                Text("找出最占地方、又能放心清的，告诉你为什么。默认移到废纸篓，倒空前都能撤销。")
                    .foregroundStyle(.secondary)
            }
            Button {
                model.startScan()
            } label: {
                Text("开始扫描").frame(minWidth: 120)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.extraLarge)
            .keyboardShortcut(.defaultAction)
            DiskUsageBar(volume: model.volume)
                .frame(width: 320)
            Spacer()
            FullDiskAccessBanner()
                .frame(maxWidth: 560)
                .padding(.bottom)
        }
        .padding()
        .frame(maxWidth: .infinity)
    }

    // MARK: 扫描中

    var scanningView: some View {
        VStack(spacing: 16) {
            Spacer()
            ProgressView(value: model.scanProgress.fraction)
                .frame(width: 360)
            Text(model.scanProgress.message)
                .font(.callout)
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .truncationMode(.middle)
                .frame(width: 420)
            Button("停止") { model.cancelScan() }
            Spacer()
        }
        .frame(maxWidth: .infinity)
    }

    // MARK: 结果

    func resultView(_ report: ScanReport) -> some View {
        let list = model.suggestions
        return List {
            Section {
                VStack(alignment: .leading, spacing: 10) {
                    HStack(alignment: .firstTextBaseline) {
                        Text(ByteFormat.string(showsAll ? report.totalSize : list.totalSize))
                            .font(.largeTitle.weight(.semibold))
                            .monospacedDigit()
                            .contentTransition(.numericText())
                        Text(showsAll ? "可清理" : "建议清理")
                            .foregroundStyle(.secondary)
                        Spacer()
                        if model.digging {
                            ProgressView().controlSize(.small)
                            Text(model.scanProgress.message)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        } else {
                            Text("扫描于 \(report.createdAt.formatted(date: .omitted, time: .shortened))")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                    if let record = model.lastRecord { CleanResultBanner(record: record) }
                    adviceBanner
                    FullDiskAccessBanner()
                    Picker("显示方式", selection: $showsAll) {
                        Text("智能建议").tag(false)
                        Text("按类别").tag(true)
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .fixedSize()
                }
                .padding(.vertical, 6)
            }

            if showsAll {
                ForEach(CleanCategory.scanCategories) { category in
                    let items = report.items(in: category)
                    if !items.isEmpty {
                        ItemGroup(id: category.rawValue, title: category.title, detail: category.summary, symbol: category.symbol,
                                  items: items, expanded: $expanded)
                    }
                }
            } else {
                suggestionSections(report, list)
            }
        }
        .listStyle(.inset)
        .animation(.default, value: list)
        .safeAreaBar(edge: .bottom) { bottomBar }
        .confirmationDialog(confirmTitle, isPresented: $confirming) {
            Button(model.settings.cleanMode == .trash ? "清理" : "直接删除", role: .destructive) {
                Task { await model.cleanSelectedJunk() }
            }
        } message: {
            Text(confirmMessage)
        }
    }

    // MARK: 智能建议

    @ViewBuilder
    func suggestionSections(_ report: ScanReport, _ list: SuggestionList) -> some View {
        let items = Dictionary(report.items.map { ($0.path, $0) }, uniquingKeysWith: { a, _ in a })
        let safe = list.suggestions.filter(\.recommended), ask = list.suggestions.filter { !$0.recommended }
        if list.suggestions.isEmpty, !model.digging {
            ContentUnavailableView("没有值得清理的内容", systemImage: "checkmark.circle",
                                   description: Text("零碎的小项可以在「按类别」里查看。"))
        }
        if !safe.isEmpty {
            Section("可以放心清") { ForEach(safe) { row($0, items) } }
        }
        if !ask.isEmpty {
            Section("占得多，由你决定") { ForEach(ask) { row($0, items) } }
        }
        let blocked = model.quittableCaches
        if !blocked.isEmpty {
            Section("退出应用后还能清") {
                ForEach(blocked) { blockedRow($0) }
                if let error = model.quitError {
                    Label(error, systemImage: "exclamationmark.triangle").font(.callout).foregroundStyle(.secondary)
                }
            }
        }
        if model.swapSize >= 4_000_000_000 {
            Section("不用删东西也能腾出来") {
                HStack(spacing: 10) {
                    Image(systemName: "restart").foregroundStyle(.tint).frame(width: 22)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("重启一次 Mac").font(.headline)
                        Text("内存不够时，系统把一部分数据临时放在了磁盘上，重启后会自动清掉")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Text("约 \(ByteFormat.string(model.swapSize))").monospacedDigit()
                }
                .padding(.vertical, 4)
            }
        }
    }

    func row(_ s: Suggestion, _ items: [String: CleanItem]) -> some View {
        ItemGroup(id: s.id, title: s.title, detail: s.reason, symbol: s.symbol, items: s.paths.compactMap { items[$0] }, expanded: $expanded)
    }

    func blockedRow(_ blocked: BlockedCache) -> some View {
        HStack(spacing: 10) {
            if let app = NSRunningApplication.runningApplications(withBundleIdentifier: blocked.bundleID).first?.bundleURL {
                Image(nsImage: NSWorkspace.shared.icon(forFile: app.path)).resizable().frame(width: 22, height: 22)
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(model.runningAppNames[blocked.bundleID] ?? blocked.bundleID).font(.headline)
                Text("正在运行，它的缓存先不动").font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            Text(ByteFormat.string(blocked.size)).monospacedDigit()
            if model.quittingAppID == blocked.bundleID {
                ProgressView().controlSize(.small)
            } else {
                Button("退出并加入") { model.quitAndInclude(blocked) }
                    .disabled(model.quittingAppID != nil || model.cleaning)
                    .help("请它退出，然后把它的缓存加进来并勾选。没保存的内容它会先问你")
            }
        }
        .padding(.vertical, 4)
    }

    @ViewBuilder
    var adviceBanner: some View {
        if model.ai == nil {
            if !hideAIPromo { AIPromoCard(hidden: $hideAIPromo) }
        } else if model.adviceLoading {
            HStack(spacing: 10) {
                ProgressView().controlSize(.small)
                VStack(alignment: .leading, spacing: 2) {
                    Text(adviceTitle).font(.callout.weight(.medium)).monospacedDigit()
                    Text("由 \(model.ai?.displayName ?? "")解读，读完会在每一项下面写明是什么、能不能删。不用等它，可以先清理。")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                Button("停止") { model.stopAdvice() }
            }
            .noticeBox()
        } else if let error = model.adviceError {
            HStack(spacing: 10) {
                Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange).font(.title3)
                VStack(alignment: .leading, spacing: 2) {
                    Text("AI 解读没有完成").font(.callout.weight(.medium))
                    Text(error).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                }
                Spacer()
                Button("重试") { model.requestAdvice() }
            }
            .noticeBox()
        } else if let advice = model.advice {
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: "wand.and.sparkles")
                    .foregroundStyle(.tint)
                    .font(.title3)
                VStack(alignment: .leading, spacing: 4) {
                    Text("AI 解读").font(.callout.weight(.medium))
                    Text(advice.summary)
                        .font(.callout)
                        .fixedSize(horizontal: false, vertical: true)
                    if let left = advice.unfinished {
                        Text("还有 \(left) 项没有解读。\(advice.problem ?? "")")
                            .font(.callout)
                            .foregroundStyle(.orange)
                    }
                    Text(adviceFootnote)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                if advice.unfinished != nil {
                    Button("继续") { model.requestAdvice() }
                }
                if model.selectionBeforeAdvice != nil {
                    Button("恢复原勾选") { model.revertAdvice() }
                }
            }
            .noticeBox()
        }
    }

    var adviceTitle: String {
        guard let p = model.adviceProgress else { return "AI 正在解读扫描结果…" }
        return "AI 正在解读，已完成 \(p.done) / \(p.total) 项"
    }

    var adviceFootnote: String {
        var parts = ["由 \(model.ai?.displayName ?? "AI")解读"]
        if model.selectionBeforeAdvice != nil { parts.append("已按建议取消勾选需要保留的项") }
        parts.append("规则标为「需确认」的不会被自动勾选")
        return parts.joined(separator: " · ")
    }

    var bottomBar: some View {
        let items = model.selectedItems
        let total = items.reduce(0) { $0 + $1.size }
        return ActionBar {
            Text("已选 \(items.count) 项，共 \(ByteFormat.string(total))")
                .monospacedDigit()
                .foregroundStyle(.secondary)
        } action: {
            Button {
                confirming = true
            } label: {
                if model.cleaning {
                    ProgressView().controlSize(.small)
                } else {
                    Text("清理").frame(minWidth: 72)
                }
            }
            .keyboardShortcut(.delete, modifiers: .command)
            .disabled(items.isEmpty || model.cleaning)
        }
    }

    var confirmTitle: String {
        let size = ByteFormat.string(model.selectedItems.reduce(0) { $0 + $1.size })
        return model.selectedItems.contains(where: \.requiresPermanentDelete) ? "清理 \(size)，其中有无法撤销的项目？" : "清理 \(size)？"
    }

    var confirmMessage: String {
        let items = model.selectedItems
        let simulators = items.filter { $0.category == .simulator }.count
        let trash = items.filter { $0.requiresPermanentDelete && $0.category != .simulator }.count
        let normal = items.count - simulators - trash
        var lines: [String] = []
        if normal > 0 {
            lines.append(model.settings.cleanMode == .trash
                ? "\(normal) 项会移到废纸篓，可以在「清理记录」里撤销。"
                : "\(normal) 项会被直接删除，无法恢复。")
        }
        if simulators > 0 { lines.append("\(simulators) 项模拟器数据会直接清空，无法撤销。") }
        if trash > 0 { lines.append("废纸篓里的 \(trash) 项会被永久删除，之前清理记录里的这些文件也将无法撤销。") }
        return lines.joined(separator: "\n")
    }
}

/// 一组条目：勾选、名称、说明、大小，展开看明细。建议和分类共用
private struct ItemGroup: View {
    @Environment(AppModel.self) private var model
    var id: String
    var title: String
    var detail: String
    var symbol: String
    var items: [CleanItem]
    @Binding var expanded: Set<String>

    var body: some View {
        let paths = Set(items.map(\.path))
        let selected = paths.intersection(model.selection)
        let selectedSize = items.filter { selected.contains($0.path) }.reduce(0) { $0 + $1.size }
        DisclosureGroup(isExpanded: Binding(
            get: { expanded.contains(id) },
            set: { if $0 { expanded.insert(id) } else { expanded.remove(id) } }
        )) {
            ForEach(items) { item in
                ItemRow(item: item, isOn: Binding(
                    get: { model.selection.contains(item.path) },
                    set: { if $0 { model.selection.insert(item.path) } else { model.selection.remove(item.path) } }
                ))
            }
        } label: {
            HStack(spacing: 10) {
                Toggle(isOn: Binding(
                    get: { !selected.isEmpty },
                    set: { on in
                        // 整组勾选时只勾能放心删的；全都要确认的，才由这一下全选
                        let safe = Set(items.filter { $0.risk == .safe }.map(\.path))
                        if on { model.selection.formUnion(safe.isEmpty ? paths : safe) } else { model.selection.subtract(paths) }
                    }
                )) { Text(title) }
                .toggleStyle(.checkbox)
                .labelsHidden()
                Image(systemName: symbol)
                    .foregroundStyle(.tint)
                    .frame(width: 22)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(.headline)
                    Text(detail)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }
                Spacer()
                VStack(alignment: .trailing, spacing: 2) {
                    Text(ByteFormat.string(items.reduce(0) { $0 + $1.size }))
                        .monospacedDigit()
                    if selectedSize > 0 {
                        Text("已选 \(ByteFormat.string(selectedSize))")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .monospacedDigit()
                    }
                }
            }
            .padding(.vertical, 4)
        }
    }
}

/// 一行可勾选的条目
struct ItemRow: View {
    @Environment(AppModel.self) private var model
    var item: CleanItem
    @Binding var isOn: Bool
    var showPath = true

    /// 项目产物显示成「项目名/node_modules」，一排 node_modules 才分得清
    var title: String {
        if let title = item.title { return title }
        guard item.category == .projectArtifact else { return item.name }
        let parent = ((item.path as NSString).deletingLastPathComponent as NSString).lastPathComponent
        return "\(parent)/\(item.name)"
    }

    /// 说明 · 路径；大文件没有说明，就显示多久前改过，方便判断还要不要
    var subtitle: String {
        let path = model.short(item.path)
        if let note = item.note { return "\(note) · \(path)" }
        if item.category == .largeFile, let m = item.modified { return "\(m.relativeText)修改 · \(path)" }
        return path
    }

    var body: some View {
        HStack(spacing: 10) {
            Toggle(isOn: $isOn) { EmptyView() }
                .toggleStyle(.checkbox)
                .labelsHidden()
            FileIcon(path: item.path, isDirectory: item.isDirectory)
            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: 6) {
                    Text(title).lineLimit(1)
                    RiskBadge(risk: item.risk)
                    if let rec = model.recommendation(for: item.path) { AIBadge(recommendation: rec) }
                }
                if showPath {
                    Text(subtitle)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                if let rec = model.recommendation(for: item.path), !rec.reason.isEmpty {
                    Label(rec.reason, systemImage: "sparkles")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }
            }
            Spacer()
            Text(ByteFormat.string(item.size))
                .monospacedDigit()
                .foregroundStyle(.secondary)
            Button("问 AI：这是什么？", systemImage: "questionmark.circle") { model.explain(item) }
                .labelStyle(.iconOnly)
                .buttonStyle(.borderless)
                .help("问 AI：这是什么、能删吗？")
        }
        .contextMenu { ItemContextMenu(item: item) }
    }
}

/// 没有配置 AI 时的入口卡片
struct AIPromoCard: View {
    @Environment(\.openSettings) private var openSettings
    @AppStorage("settingsTab") private var settingsTab = "general"
    @Binding var hidden: Bool

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "wand.and.sparkles")
                .foregroundStyle(.tint)
                .font(.title3)
            VStack(alignment: .leading, spacing: 2) {
                Text("开启 AI 解读").font(.callout.weight(.medium))
                Text("AI 会说明每一项是什么、删了会怎样，并帮你取消勾选该保留的。可以用 DeepSeek，也可以用本机模型，不上传文件内容。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer()
            Button("设置…") {
                settingsTab = "ai"
                openSettings()
            }
            Button("关闭", systemImage: "xmark") { hidden = true }
                .labelStyle(.iconOnly)
                .buttonStyle(.borderless)
                .help("不再提示（以后可以在设置里开启）")
        }
        .noticeBox()
    }
}
