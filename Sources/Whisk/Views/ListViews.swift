import WhiskCore
import SwiftUI

/// 大文件、项目产物、残留文件共用的列表：勾选 + 底部清理栏
struct CleanItemList: View {
    @Environment(AppModel.self) private var model
    var items: [CleanItem]
    @Binding var selection: Set<String>
    var origin: String
    var emptyText: String
    var onCleaned: (Set<String>) -> Void
    @State private var confirming = false

    var body: some View {
        let chosen = items.filter { selection.contains($0.path) }
        let total = chosen.reduce(0) { $0 + $1.size }
        Group {
            if items.isEmpty {
                ContentUnavailableView(emptyText, systemImage: "checkmark.circle")
            } else {
                List {
                    if let record = model.lastRecord, record.origin == origin {
                        CleanResultBanner(record: record)
                    }
                    ForEach(items) { item in
                        ItemRow(item: item, isOn: Binding(
                            get: { selection.contains(item.path) },
                            set: { if $0 { selection.insert(item.path) } else { selection.remove(item.path) } }
                        ))
                    }
                }
                .listStyle(.inset)
                .safeAreaBar(edge: .bottom) {
                    HStack {
                        Button(chosen.count == items.count ? "全不选" : "全选") {
                            selection = chosen.count == items.count ? [] : Set(items.map(\.path))
                        }
                        Text("已选 \(chosen.count) 项，共 \(ByteFormat.string(total))")
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                        Spacer()
                        Button("移到废纸篓") { confirming = true }
                            .buttonStyle(.borderedProminent)
                            .controlSize(.large)
                            .keyboardShortcut(.delete, modifiers: .command)
                            .disabled(chosen.isEmpty || model.cleaning)
                    }
                    .padding(.horizontal, 20)
                    .padding(.vertical, 12)
                }
            }
        }
        .confirmationDialog("清理 \(ByteFormat.string(total))？", isPresented: $confirming) {
            Button("移到废纸篓", role: .destructive) {
                Task {
                    let removed = await model.cleanList(items, selection: selection, origin: origin)
                    selection.subtract(removed)
                    onCleaned(removed)
                }
            }
        } message: {
            Text("选中的 \(chosen.count) 项会移到废纸篓，可以在「清理记录」里撤销。")
        }
    }
}

struct LargeFilesView: View {
    static let thresholds = [100, 500, 1000, 5000]
    static func thresholdText(_ mb: Int) -> String { mb >= 1000 ? "\(mb / 1000) GB" : "\(mb) MB" }

    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var model = model
        content
            .toolbar {
                ToolbarItemGroup {
                    // 工具栏里的 Picker 只显示标签，不显示当前值，所以用 Menu 把当前值写在标签上
                    Menu {
                        Picker("最小体积", selection: $model.settings.largeFileThresholdMB) {
                            ForEach(Self.thresholds, id: \.self) { mb in
                                Text(Self.thresholdText(mb)).tag(mb)
                            }
                        }
                        .pickerStyle(.inline)
                    } label: {
                        Label("大于 \(Self.thresholdText(model.settings.largeFileThresholdMB))",
                              systemImage: "line.3.horizontal.decrease")
                            .labelStyle(.titleAndIcon)
                    }
                    .fixedSize()
                    .help("只列出大于这个体积的文件")
                    .onChange(of: model.settings.largeFileThresholdMB) { model.loadLargeFiles() }
                    Button { model.loadLargeFiles() } label: { Label("重新查找", systemImage: "arrow.clockwise") }
                }
            }
            .onAppear { if model.largeState == .idle { model.loadLargeFiles() } }
    }

    @ViewBuilder var content: some View {
        @Bindable var model = model
        if model.largeState == .loading {
            ProgressView("正在查找个人目录里的大文件…")
        } else {
            CleanItemList(items: model.largeFiles, selection: $model.largeSelection, origin: "large-files",
                          emptyText: "没有找到超过 \(model.settings.largeFileThresholdMB) MB 的文件") { removed in
                model.largeFiles.removeAll { removed.contains($0.path) }
            }
        }
    }
}

struct ProjectsView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var model = model
        Group {
            if model.projectsState == .loading {
                ProgressView("正在查找 node_modules、.build、target 等目录…")
            } else {
                VStack(spacing: 0) {
                    Text("这些目录都能用 npm install、swift build、cargo build 等命令重新生成。已默认勾选 30 天以上没动过的项目。")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 20)
                        .padding(.vertical, 10)
                    CleanItemList(items: model.projects, selection: $model.projectSelection, origin: "projects",
                                  emptyText: "没有找到项目依赖或构建产物") { removed in
                        model.projects.removeAll { removed.contains($0.path) }
                    }
                }
            }
        }
        .toolbar {
            Button { model.loadProjects() } label: { Label("重新查找", systemImage: "arrow.clockwise") }
        }
        .onAppear { if model.projectsState == .idle { model.loadProjects() } }
    }
}
