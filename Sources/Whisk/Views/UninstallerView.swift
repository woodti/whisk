import WhiskCore
import SwiftUI

struct UninstallerView: View {
    @Environment(AppModel.self) private var model
    @State private var mode = 0
    @State private var search = ""
    @State private var sortBySize = false
    @State private var confirming = false

    var body: some View {
        @Bindable var model = model
        VStack(spacing: 0) {
            Picker("", selection: $mode) {
                Text("已安装应用").tag(0)
                Text("残留文件").tag(1)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .frame(width: 260)
            .padding(.vertical, 10)

            if mode == 0 { appsView } else { orphansView }
        }
        .onAppear { model.loadApps() }
        // 切到「残留文件」就直接开始查找，不用再点一次
        .onChange(of: mode) { _, new in
            if new == 1, case .idle = model.orphansState { model.loadOrphans() }
        }
    }

    // MARK: 应用

    var filteredApps: [InstalledApp] {
        let list = search.isEmpty ? model.apps : model.apps.filter {
            $0.name.localizedCaseInsensitiveContains(search) || $0.bundleID.localizedCaseInsensitiveContains(search)
        }
        return sortBySize ? list.sorted { $0.size > $1.size } : list
    }

    func usageText(_ app: InstalledApp) -> String {
        if model.openAppIDs.contains(app.bundleID) { return "正在运行" }
        guard let date = app.lastUsed else { return "查不到使用时间" }
        return app.lastUsedIsEstimate == true ? "最近打开：约 \(date.formatted(.relative(presentation: .numeric)))" : "上次使用：\(date.relativeText)"
    }

    var appsView: some View {
        @Bindable var model = model
        return HSplitView {
            VStack(spacing: 0) {
                HStack {
                    TextField("搜索应用", text: $search)
                        .textFieldStyle(.roundedBorder)
                    Picker("", selection: $sortBySize) {
                        Text("按名称").tag(false)
                        Text("按大小").tag(true)
                    }
                    .labelsHidden()
                    .fixedSize()
                }
                .padding(8)
                if model.appsState == .loading {
                    ProgressView("正在读取应用…").frame(maxHeight: .infinity)
                } else {
                    List(filteredApps, selection: $model.selectedAppID) { app in
                        HStack(spacing: 8) {
                            FileIcon(path: app.path, isDirectory: true, size: 28)
                            VStack(alignment: .leading, spacing: 1) {
                                Text(app.name).lineLimit(1)
                                Text(usageText(app))
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                            Text(ByteFormat.string(app.size))
                                .font(.callout)
                                .monospacedDigit()
                                .foregroundStyle(.secondary)
                        }
                        .tag(app.id)
                    }
                }
            }
            .frame(minWidth: 280, idealWidth: 320)

            Group {
                if let app = model.apps.first(where: { $0.id == model.selectedAppID }) {
                    appDetail(app)
                } else {
                    ContentUnavailableView("选择一个应用", systemImage: "xmark.app",
                                           description: Text("轻扫清理会找出它在资源库里留下的配置、缓存和容器，一起清理。"))
                }
            }
            .frame(minWidth: 380, maxWidth: .infinity, maxHeight: .infinity)
        }
        .toolbar {
            Button { model.loadApps(force: true) } label: { Label("刷新", systemImage: "arrow.clockwise") }
        }
    }

    func appDetail(_ app: InstalledApp) -> some View {
        @Bindable var model = model
        let items = model.leftovers[app.id]
        let leftoverSize = (items ?? []).filter { model.leftoverSelection.contains($0.path) }.reduce(0) { $0 + $1.size }
        return VStack(spacing: 0) {
            HStack(spacing: 14) {
                FileIcon(path: app.path, isDirectory: true, size: 56)
                VStack(alignment: .leading, spacing: 3) {
                    Text(app.name).font(.title2.weight(.semibold))
                    Text([app.version.map { "版本 \($0)" }, app.bundleID, app.fromAppStore ? "App Store" : nil]
                        .compactMap { $0 }.joined(separator: " · "))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                }
                Spacer()
            }
            .padding(20)

            List {
                if let record = model.lastRecord, record.origin == "uninstall" {
                    CleanResultBanner(record: record)
                }
                Section("应用本体") {
                    HStack {
                        Text(model.short(app.path))
                        Spacer()
                        Text(ByteFormat.string(app.size)).monospacedDigit().foregroundStyle(.secondary)
                    }
                }
                Section("相关文件") {
                    if let items {
                        if items.isEmpty {
                            Text("没有找到相关文件").foregroundStyle(.secondary)
                        }
                        ForEach(items) { item in
                            ItemRow(item: item, isOn: Binding(
                                get: { model.leftoverSelection.contains(item.path) },
                                set: { if $0 { model.leftoverSelection.insert(item.path) } else { model.leftoverSelection.remove(item.path) } }
                            ))
                        }
                    } else {
                        ProgressView().controlSize(.small)
                    }
                }
            }
            .listStyle(.inset)
            .safeAreaBar(edge: .bottom) {
                HStack {
                    Text("共 \(ByteFormat.string(app.size + leftoverSize))")
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button("卸载") { confirming = true }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.large)
                        .keyboardShortcut(.delete, modifiers: .command)
                        .disabled(model.cleaning)
                }
                .padding(.horizontal, 20)
                .padding(.vertical, 12)
            }
        }
        .onAppear { model.loadLeftovers(for: app) }
        .onChange(of: app.id) { model.loadLeftovers(for: app) }
        .confirmationDialog("卸载「\(app.name)」？", isPresented: $confirming) {
            Button("移到废纸篓", role: .destructive) { Task { await model.uninstall(app) } }
        } message: {
            Text("应用和勾选的相关文件会移到废纸篓，可以在「清理记录」里撤销。如果应用正在运行，请先退出。")
        }
    }

    // MARK: 残留

    @ViewBuilder var orphansView: some View {
        @Bindable var model = model
        switch model.orphansState {
        case .idle:
            ContentUnavailableView {
                Label("查找已删除应用的残留", systemImage: "puzzlepiece.extension")
            } description: {
                Text("直接把应用拖进废纸篓时，它的配置、缓存和容器会留在资源库里。")
            } actions: {
                Button("开始查找") { model.loadOrphans() }
                    .buttonStyle(.borderedProminent)
            }
            .frame(maxHeight: .infinity)
        case .loading:
            ProgressView("正在比对资源库和已安装应用…").frame(maxHeight: .infinity)
        case .loaded:
            VStack(spacing: 0) {
                Label("这些条目找不到对应的应用。识别规则很保守，但仍建议逐项确认，拿不准的可以点 ? 问 AI。",
                      systemImage: "info.circle")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 20)
                    .padding(.bottom, 8)
                CleanItemList(items: model.orphans, selection: $model.orphanSelection, origin: "leftovers",
                              emptyText: "没有发现残留文件") { removed in
                    model.orphans.removeAll { removed.contains($0.path) }
                }
            }
            .toolbar {
                Button { model.loadOrphans() } label: { Label("重新查找", systemImage: "arrow.clockwise") }
            }
        }
    }
}
