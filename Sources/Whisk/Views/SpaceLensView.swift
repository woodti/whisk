import WhiskCore
import SwiftUI

struct SpaceLensView: View {
    @Environment(AppModel.self) private var model
    @State private var selected: String?
    @State private var confirmTrash: DiskNode?

    var body: some View {
        VStack(spacing: 0) {
            breadcrumbs
            Divider()
            if model.lensLoading {
                ProgressView("正在统计 \(model.short(model.lensPath))…")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                list
            }
        }
        .toolbar {
            ToolbarItemGroup {
                Button {
                    let parent = (model.lensPath as NSString).deletingLastPathComponent
                    model.openLens(parent.isEmpty ? "/" : parent)
                } label: {
                    Label("上一级", systemImage: "chevron.up")
                }
                .keyboardShortcut(.upArrow, modifiers: .command)
                .disabled(model.lensPath == "/")
                Button { chooseFolder() } label: { Label("选择文件夹", systemImage: "folder") }
                Button { model.reloadLens() } label: { Label("刷新", systemImage: "arrow.clockwise") }
            }
        }
        .onAppear { if model.lensNodes.isEmpty { model.openLens(model.lensPath) } }
        .confirmationDialog("把「\(confirmTrash?.name ?? "")」移到废纸篓？", isPresented: Binding(
            get: { confirmTrash != nil }, set: { if !$0 { confirmTrash = nil } }
        )) {
            Button("移到废纸篓", role: .destructive) {
                guard let node = confirmTrash else { return }
                Task {
                    let item = CleanItem(path: node.path, size: node.size, category: .largeFile, risk: .caution,
                                         source: "space-lens", isDirectory: node.isDirectory)
                    await model.clean([item], origin: "space-lens", mode: .trash)
                    model.reloadLens()
                }
            }
        } message: {
            Text("可以在「清理记录」里撤销。")
        }
    }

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
    }

    var list: some View {
        let total = max(model.lensNodes.reduce(0) { $0 + $1.size }, 1)
        return List(model.lensNodes, selection: $selected) { node in
            HStack(spacing: 10) {
                Image(nsImage: NSWorkspace.shared.icon(forFile: node.path))
                    .resizable()
                    .frame(width: 20, height: 20)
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
            .tag(node.path)
            .contextMenu {
                if node.isDirectory { Button("打开") { model.openLens(node.path) } }
                Button("在访达中显示") { model.reveal(node.path) }
                Button("问 AI：这是什么？") { model.explain(path: node.path, size: node.size, isDirectory: node.isDirectory) }
                    .disabled(model.ai == nil)
                Divider()
                Button("移到废纸篓…") { confirmTrash = node }
            }
        }
        .listStyle(.inset)
        .contextMenu(forSelectionType: String.self) { _ in } primaryAction: { paths in
            if let p = paths.first, model.lensNodes.first(where: { $0.path == p })?.isDirectory == true {
                model.openLens(p)
            }
        }
        .overlay {
            if model.lensNodes.isEmpty {
                ContentUnavailableView("空文件夹或没有权限", systemImage: "folder")
            }
        }
    }

    func chooseFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.directoryURL = URL(fileURLWithPath: model.lensPath)
        if panel.runModal() == .OK, let url = panel.url { model.openLens(url.path) }
    }
}
