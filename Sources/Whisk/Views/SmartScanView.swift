import WhiskCore
import SwiftUI

struct SmartScanView: View {
    @Environment(AppModel.self) private var model
    @State private var confirming = false
    @State private var expanded: Set<CleanCategory> = []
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
                Text("扫描缓存、日志、开发工具垃圾和安装包。默认移到废纸篓，倒空废纸篓前都能撤销。")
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
        List {
            Section {
                VStack(alignment: .leading, spacing: 10) {
                    HStack(alignment: .firstTextBaseline) {
                        Text(ByteFormat.string(report.totalSize))
                            .font(.largeTitle.weight(.semibold))
                            .monospacedDigit()
                        Text("可清理")
                            .foregroundStyle(.secondary)
                        Spacer()
                        Text("扫描于 \(report.createdAt.formatted(date: .omitted, time: .shortened))")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    if let record = model.lastRecord { CleanResultBanner(record: record) }
                    adviceBanner
                    if case .array(let ids)? = report.metadata["skippedRulesAppRunning"], !ids.isEmpty {
                        let names = ids.compactMap { v -> String? in
                            guard case .string(let id) = v else { return nil }
                            return BuiltinRules.all.first { $0.id == id }?.title
                        }
                        Label("\(names.joined(separator: "、")) 正在运行，已跳过它的缓存。退出后重新扫描即可清理。", systemImage: "info.circle")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                    }
                    if case .array(let ids)? = report.metadata["skippedCachesAppRunning"], !ids.isEmpty {
                        Label("\(runningAppNames(ids)) 正在运行，已跳过它们的缓存。", systemImage: "info.circle")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                            .lineLimit(2)
                    }
                    FullDiskAccessBanner()
                }
                .padding(.vertical, 6)
            }

            ForEach(CleanCategory.junkCategories) { category in
                let items = report.items(in: category)
                if !items.isEmpty {
                    categorySection(category, items: items)
                }
            }
        }
        .listStyle(.inset)
        .safeAreaBar(edge: .bottom) { bottomBar }
        .confirmationDialog(confirmTitle, isPresented: $confirming) {
            Button(model.settings.cleanMode == .trash ? "移到废纸篓" : "直接删除", role: .destructive) {
                Task { await model.cleanSelectedJunk() }
            }
        } message: {
            Text(confirmMessage)
        }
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

    func categorySection(_ category: CleanCategory, items: [CleanItem]) -> some View {
        @Bindable var model = model
        let paths = Set(items.map(\.path))
        let selected = paths.intersection(model.selection)
        let selectedSize = items.filter { selected.contains($0.path) }.reduce(0) { $0 + $1.size }
        let isExpanded = Binding(
            get: { expanded.contains(category) },
            set: { if $0 { expanded.insert(category) } else { expanded.remove(category) } }
        )
        return Section {
            DisclosureGroup(isExpanded: isExpanded) {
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
                            if on { model.selection.formUnion(paths) } else { model.selection.subtract(paths) }
                        }
                    )) { EmptyView() }
                    .toggleStyle(.checkbox)
                    .labelsHidden()
                    Image(systemName: category.symbol)
                        .foregroundStyle(.tint)
                        .frame(width: 22)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(category.title).font(.headline)
                        Text(category.summary)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                    Spacer()
                    VStack(alignment: .trailing, spacing: 2) {
                        Text(ByteFormat.string(items.reduce(0) { $0 + $1.size }))
                            .monospacedDigit()
                        Text("已选 \(ByteFormat.string(selectedSize))")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .monospacedDigit()
                    }
                }
                .padding(.vertical, 4)
            }
        }
    }

    var bottomBar: some View {
        let items = model.selectedItems
        let total = items.reduce(0) { $0 + $1.size }
        return HStack {
            Text("已选 \(items.count) 项，共 \(ByteFormat.string(total))")
                .monospacedDigit()
                .foregroundStyle(.secondary)
            Spacer()
            Button {
                confirming = true
            } label: {
                if model.cleaning {
                    ProgressView().controlSize(.small)
                } else {
                    Text("清理").frame(minWidth: 72)
                }
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)
            .keyboardShortcut(.delete, modifiers: .command)
            .disabled(items.isEmpty || model.cleaning)
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 12)
    }

    /// Bundle ID 换成应用名，最多列 4 个
    func runningAppNames(_ ids: [JSONValue]) -> String {
        let names = ids.compactMap { v -> String? in
            guard case .string(let id) = v else { return nil }
            return model.runningAppNames[id] ?? id
        }
        return names.count > 4 ? names.prefix(4).joined(separator: "、") + " 等 \(names.count) 个应用" : names.joined(separator: "、")
    }

    var confirmTitle: String {
        let size = ByteFormat.string(model.selectedItems.reduce(0) { $0 + $1.size })
        return model.selectedItems.contains(where: \.requiresPermanentDelete) ? "清理 \(size)，其中有无法撤销的项目？" : "清理 \(size)？"
    }

    var confirmMessage: String {
        let permanent = model.selectedItems.filter(\.requiresPermanentDelete).count
        var s = model.settings.cleanMode == .trash
            ? "选中的 \(model.selectedItems.count) 项会移到废纸篓，可以在「清理记录」里撤销。"
            : "选中的 \(model.selectedItems.count) 项会被直接删除，无法恢复。"
        if permanent > 0 {
            s += "\n废纸篓里的 \(permanent) 项会被永久删除，之前清理记录里的这些文件也将无法撤销。"
        }
        return s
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
            Button {
                model.explain(item)
            } label: {
                Image(systemName: "questionmark.circle")
            }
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
            Button {
                hidden = true
            } label: {
                Image(systemName: "xmark")
            }
            .buttonStyle(.borderless)
            .help("不再提示（以后可以在设置里开启）")
        }
        .noticeBox()
    }
}
