import WhiskCore
import SwiftUI

struct SpaceLensView: View {
    @Environment(AppModel.self) private var model
    @State private var selection: Set<String> = []
    /// 等待确认要移到废纸篓的条目
    @State private var confirming: [DiskNode]?
    @State private var showsMarked = false

    var body: some View {
        Group {
            if model.lensLoading, model.lensNodes.isEmpty {
                ProgressView("正在统计 \(model.short(model.lensPath))…")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                list
            }
        }
        .safeAreaBar(edge: .top) { breadcrumbs }
        .safeAreaBar(edge: .bottom) {
            if !model.lensMarked.isEmpty { markedBar }
        }
        .toolbar {
            ToolbarItem {
                Button {
                    let parent = (model.lensPath as NSString).deletingLastPathComponent
                    model.openLens(parent.isEmpty ? "/" : parent)
                } label: {
                    Label("上一级", systemImage: "chevron.up")
                }
                .keyboardShortcut(.upArrow, modifiers: .command)
                .disabled(model.lensPath == "/")
            }
            ToolbarSpacer(.fixed)
            ToolbarItemGroup {
                Button { chooseFolder() } label: { Label("选择文件夹", systemImage: "folder") }
                Button { model.reloadLens() } label: { Label("刷新", systemImage: "arrow.clockwise") }
            }
        }
        .onAppear { if model.lensNodes.isEmpty { model.openLens(model.lensPath) } }
        .onChange(of: model.lensPath) { selection = [] }
        .confirmationDialog(confirmTitle, isPresented: Binding(
            get: { confirming != nil }, set: { if !$0 { confirming = nil } }
        )) {
            Button("移到废纸篓", role: .destructive) {
                guard let nodes = confirming else { return }
                Task { await trash(nodes) }
            }
        } message: {
            Text("可以在「清理记录」里撤销。")
        }
    }

    // MARK: 面包屑

    /// 面包屑：个人目录里的路径从「个人目录」开始，不展开成 /Users/xxx
    var crumbs: [(title: String, path: String)] {
        let home = UserHome.url.path
        let path = model.lensPath
        if path == home || path.hasPrefix(home + "/") {
            var result = [(title: "个人目录", path: home)]
            var current = home
            for part in path.dropFirst(home.count).split(separator: "/") {
                current += "/" + part
                result.append((String(part), current))
            }
            return result
        }
        var result = [(title: "磁盘", path: "/")]
        var current = ""
        for part in path.split(separator: "/") {
            current += "/" + part
            result.append((String(part), current))
        }
        return result
    }

    var breadcrumbs: some View {
        let items = crumbs
        return ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 2) {
                ForEach(items.indices, id: \.self) { i in
                    if i > 0 {
                        Image(systemName: "chevron.right")
                            .font(.caption2)
                            .foregroundStyle(.tertiary)
                    }
                    Button(items[i].title) { model.openLens(items[i].path) }
                        .buttonStyle(.borderless)
                        .fontWeight(i == items.count - 1 ? .semibold : .regular)
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 8)
        }
        .safeAreaInset(edge: .trailing) {
            if model.lensLoading, !model.lensNodes.isEmpty {
                HStack(spacing: 6) {
                    ProgressView().controlSize(.small)
                    Text("正在统计…").font(.callout).foregroundStyle(.secondary)
                }
                .padding(.trailing, 16)
            }
        }
    }

    // MARK: 列表

    var list: some View {
        let total = max(model.lensNodes.reduce(0) { $0 + $1.size }, 1)
        return List(selection: $selection) {
            if let record = model.lastRecord, record.origin == "space-lens" {
                CleanResultBanner(record: record)
                    .selectionDisabled()
            }
            ForEach(model.lensNodes) { node in
                LensRow(node: node, total: total)
                    .tag(node.path)
            }
        }
        .listStyle(.inset)
        .contextMenu(forSelectionType: String.self) { paths in
            menu(for: nodes(paths))
        } primaryAction: { paths in
            if let p = paths.first, let node = model.lensNodes.first(where: { $0.path == p }), node.isDirectory {
                model.openLens(p)
            }
        }
        // 空格勾选或取消勾选选中的行，和访达里按空格一样顺手
        .onKeyPress(.space) {
            guard !model.lensLoading else { return .ignored }
            let chosen = nodes(selection).filter { !model.isLensCoveredByParent($0.path) && model.lensProtection($0.path) == nil }
            guard !chosen.isEmpty else { return .ignored }
            model.setLensMarked(chosen, !chosen.allSatisfy { model.isLensMarked($0.path) })
            return .handled
        }
        .overlay {
            if model.lensNodes.isEmpty {
                ContentUnavailableView("空文件夹或没有权限", systemImage: "folder")
            }
        }
    }

    @ViewBuilder
    func menu(for nodes: [DiskNode]) -> some View {
        if nodes.count == 1, let node = nodes.first {
            if node.isDirectory { Button("打开") { model.openLens(node.path) } }
            Button("在访达中显示") { model.reveal(node.path) }
            Button("问 AI：这是什么？") { model.explain(path: node.path, size: node.size, isDirectory: node.isDirectory) }
            Divider()
        }
        // 大小还没统计完时只能看，不能勾选和删除
        let free = model.lensLoading ? [] : nodes.filter { !model.isLensCoveredByParent($0.path) && model.lensProtection($0.path) == nil }
        if !free.isEmpty {
            if free.allSatisfy({ model.isLensMarked($0.path) }) {
                Button("取消勾选") { model.setLensMarked(free, false) }
            } else {
                Button("勾选") { model.setLensMarked(free, true) }
            }
        }
        let deletable = model.lensLoading ? [] : nodes.filter { model.lensProtection($0.path) == nil }
        Button(deletable.count > 1 ? "把 \(deletable.count) 项移到废纸篓…" : "移到废纸篓…") { confirming = deletable }
            .disabled(deletable.isEmpty)
    }

    // MARK: 已勾选

    var markedBar: some View {
        ActionBar {
            Button("清除勾选") { model.setLensMarked(model.lensMarked, false) }
            Button {
                showsMarked.toggle()
            } label: {
                Label("已勾选 \(model.lensMarked.count) 项，共 \(ByteFormat.string(model.lensMarkedSize))", systemImage: "checklist")
                    .monospacedDigit()
            }
            .help("查看在各个文件夹里勾选的条目")
            .popover(isPresented: $showsMarked, arrowEdge: .top) { MarkedList() }
        } action: {
            Button("移到废纸篓") { confirming = model.lensMarked }
                .keyboardShortcut(.delete, modifiers: .command)
                .disabled(model.cleaning || model.lensLoading)
        }
    }

    var confirmTitle: String {
        guard let nodes = confirming else { return "" }
        let size = ByteFormat.string(nodes.reduce(0) { $0 + $1.size })
        return nodes.count == 1 ? "把「\(nodes[0].name)」移到废纸篓？" : "把 \(nodes.count) 项（\(size)）移到废纸篓？"
    }

    func nodes(_ paths: Set<String>) -> [DiskNode] {
        model.lensNodes.filter { paths.contains($0.path) }
    }

    func trash(_ nodes: [DiskNode]) async {
        showsMarked = false
        // 从右键菜单删的只删那几项，其他勾选保留；删掉的会自动从勾选里去掉
        await model.trashLens(nodes)
        selection = []
    }

    func chooseFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.directoryURL = URL(fileURLWithPath: model.lensPath)
        if panel.runModal() == .OK, let url = panel.url { model.openLens(url.path) }
    }
}

private struct LensRow: View {
    @Environment(AppModel.self) private var model
    var node: DiskNode
    var total: Int64

    var body: some View {
        let covered = model.isLensCoveredByParent(node.path)
        let protection = model.lensProtection(node.path)
        HStack(spacing: 10) {
            Toggle(isOn: Binding(
                get: { model.isLensMarked(node.path) },
                set: { model.setLensMarked([node], $0) }
            )) { Text("勾选 \(node.name)") }
                .toggleStyle(.checkbox)
                .labelsHidden()
                .disabled(covered || protection != nil || model.lensLoading)
                .help(protection ?? (covered ? "所在的文件夹已经勾选，会一起移到废纸篓" : "勾选后可以在别的文件夹继续挑，最后一起移到废纸篓"))
            FileIcon(path: node.path, isDirectory: node.isDirectory)
            Text(node.name)
                .lineLimit(1)
                .frame(minWidth: 160, alignment: .leading)
            ProgressView(value: Double(node.size), total: Double(total))
                .frame(maxWidth: 260)
            Text(String(format: "%.1f%%", Double(node.size) / Double(total) * 100))
                .font(.caption)
                .foregroundStyle(.secondary)
                .monospacedDigit()
                .frame(width: 52, alignment: .trailing)
            Spacer()
            Text(ByteFormat.string(node.size))
                .monospacedDigit()
                .foregroundStyle(.secondary)
            Image(systemName: "chevron.right")
                .foregroundStyle(.tertiary)
                .opacity(node.isDirectory ? 1 : 0)
        }
        .contentShape(.rect)
    }
}

/// 跨文件夹勾选的条目，删之前能再看一眼、单独去掉
private struct MarkedList: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        List {
            ForEach(model.lensMarked) { node in
                HStack(spacing: 10) {
                    FileIcon(path: node.path, isDirectory: node.isDirectory)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(node.name).lineLimit(1)
                        Button(folderName((node.path as NSString).deletingLastPathComponent)) {
                            model.openLens((node.path as NSString).deletingLastPathComponent)
                        }
                        .buttonStyle(.link)
                        .font(.caption)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .help("打开所在的文件夹")
                    }
                    Spacer()
                    Text(ByteFormat.string(node.size))
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                    Button("取消勾选", systemImage: "xmark.circle.fill") { model.setLensMarked([node], false) }
                        .labelStyle(.iconOnly)
                        .buttonStyle(.borderless)
                        .foregroundStyle(.secondary)
                }
            }
        }
        .listStyle(.inset)
        .frame(width: 420, height: min(CGFloat(model.lensMarked.count) * 40 + 16, 360))
    }

    func folderName(_ path: String) -> String {
        path == UserHome.url.path ? "个人目录" : model.short(path)
    }
}
