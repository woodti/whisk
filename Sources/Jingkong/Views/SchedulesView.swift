import JingkongCore
import ServiceManagement
import SwiftUI

struct SchedulesView: View {
    @Environment(AppModel.self) private var model
    @State private var editing: ScheduledTask?
    @State private var deleting: ScheduledTask?

    var body: some View {
        Group {
            if model.schedules.isEmpty {
                ContentUnavailableView {
                    Label("还没有定时清理任务", systemImage: "calendar.badge.clock")
                } description: {
                    Text("按你设定的频率自动清理，比如每周跑一次智能扫描，或每天删掉下载文件夹里两周前的安装包。")
                } actions: {
                    templateMenu.buttonStyle(.borderedProminent)
                }
            } else {
                list
            }
        }
        .toolbar {
            ToolbarItem { templateMenu }
        }
        .sheet(item: $editing) { task in
            ScheduleEditor(task: task).environment(model)
        }
        .confirmationDialog("删除任务「\(deleting?.name ?? "")」？", isPresented: Binding(
            get: { deleting != nil }, set: { if !$0 { deleting = nil } }
        )) {
            Button("删除", role: .destructive) { if let t = deleting { model.deleteSchedule(t) } }
        }
    }

    var templateMenu: some View {
        Menu {
            Button("空白任务…") {
                editing = ScheduledTask(name: "新任务", kind: .folder, frequency: .weekly, folderPath: "~/Downloads", minAgeDays: 30)
            }
            Divider()
            ForEach(ScheduledTask.templates, id: \.name) { t in
                Button(t.name) {
                    var copy = t
                    copy.id = UUID()
                    editing = copy
                }
            }
        } label: {
            Label("新建任务", systemImage: "plus")
        }
    }

    var list: some View {
        List {
            Section {
                Toggle(isOn: Binding(
                    get: { model.backgroundAgentStatus == .enabled },
                    set: { model.setBackgroundAgent($0) }
                )) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("净空没打开时也按时运行")
                        Text(agentHint)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                .toggleStyle(.switch)
            }
            Section("任务") {
                ForEach(model.schedules) { task in
                    row(task)
                }
            }
        }
        .listStyle(.inset)
    }

    var agentHint: String {
        switch model.backgroundAgentStatus {
        case .enabled: "已作为登录项在后台运行，每 30 分钟检查一次到期任务。"
        case .requiresApproval: "需要在「系统设置 › 通用 › 登录项」里允许净空。"
        default: "关闭时只在净空打开期间运行。开启后会添加一个后台登录项。"
        }
    }

    func row(_ task: ScheduledTask) -> some View {
        HStack(spacing: 12) {
            Toggle(isOn: Binding(
                get: { task.enabled },
                set: { var t = task; t.enabled = $0; model.upsertSchedule(t) }
            )) { EmptyView() }
            .toggleStyle(.switch)
            .labelsHidden()
            .controlSize(.small)
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(task.name).font(.headline)
                    if task.mode == .permanent {
                        Text("直接删除")
                            .font(.caption2.weight(.medium))
                            .padding(.horizontal, 6).padding(.vertical, 2)
                            .background(.red.opacity(0.12), in: .capsule)
                            .foregroundStyle(.red)
                    }
                }
                Text(task.summary)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Text(statusLine(task))
                    .font(.caption)
                    .foregroundStyle(.tertiary)
            }
            Spacer()
            if model.runningScheduleIDs.contains(task.id) {
                ProgressView().controlSize(.small)
            } else {
                Button("立即运行") { model.runSchedule(task) }
            }
            Button("编辑") { editing = task }
        }
        .padding(.vertical, 4)
        .contextMenu {
            Button("编辑…") { editing = task }
            Button("立即运行") { model.runSchedule(task) }
            Divider()
            Button("删除…", role: .destructive) { deleting = task }
        }
    }

    func statusLine(_ task: ScheduledTask) -> String {
        var parts: [String] = []
        if let last = task.lastRun {
            parts.append("上次 \(last.relativeText)：\(task.lastMessage ?? "")")
        } else {
            parts.append("还没运行过")
        }
        if task.enabled { parts.append("下次 \(task.nextRun().formatted(date: .abbreviated, time: .shortened))") }
        return parts.joined(separator: " · ")
    }
}

/// 新建 / 编辑定时任务，带预览
struct ScheduleEditor: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State var task: ScheduledTask
    @State private var preview: [CleanItem]?
    @State private var previewing = false

    var body: some View {
        VStack(spacing: 0) {
            Form {
                TextField("名称", text: $task.name)
                Picker("清理什么", selection: $task.kind) {
                    ForEach(ScheduledTask.Kind.allCases, id: \.self) { Text($0.title).tag($0) }
                }
                if task.kind == .folder {
                    LabeledContent("文件夹") {
                        HStack {
                            TextField("", text: $task.folderPath, prompt: Text("~/Downloads"))
                                .labelsHidden()
                            Button("选择…") { chooseFolder() }
                        }
                    }
                    TextField("文件名匹配", text: $task.pattern, prompt: Text("*.dmg, *.pkg"))
                    Toggle("包含子文件夹里的文件", isOn: $task.recursive)
                    Stepper(value: $task.minAgeDays, in: 0...3650, step: task.minAgeDays >= 30 ? 30 : 1) {
                        Text(task.minAgeDays == 0 ? "不限修改时间" : "只清理 \(task.minAgeDays) 天前修改的")
                    }
                } else {
                    Text("和「智能扫描」相同的规则，只清理标记为可放心清理的项目；需要确认的项目和废纸篓不会动。正在运行的浏览器会被跳过。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Picker("频率", selection: $task.frequency) {
                    ForEach(ScheduledTask.Frequency.allCases, id: \.self) { Text($0.title).tag($0) }
                }
                Picker("清理方式", selection: $task.mode) {
                    ForEach(CleanMode.allCases, id: \.self) { Text($0.title).tag($0) }
                }
                if task.mode == .permanent {
                    Label("直接删除无法撤销，建议先预览确认匹配结果。", systemImage: "exclamationmark.triangle")
                        .foregroundStyle(.orange)
                        .font(.callout)
                }
                Section {
                    previewSection
                } header: {
                    HStack {
                        Text("预览：现在运行会清理")
                        Spacer()
                        Button("刷新预览") { runPreview() }
                            .disabled(previewing)
                    }
                }
            }
            .formStyle(.grouped)

            HStack {
                Text("所有路径都会经过安全检查：只处理个人目录，不碰文稿、钥匙串、iCloud 等受保护位置。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer()
                Button("取消") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("保存") {
                    model.upsertSchedule(task)
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
                .disabled(task.name.trimmingCharacters(in: .whitespaces).isEmpty
                          || (task.kind == .folder && task.folderPath.trimmingCharacters(in: .whitespaces).isEmpty))
            }
            .padding(16)
        }
        .frame(width: 600, height: 640)
        .task { runPreview() }
    }

    @ViewBuilder var previewSection: some View {
        if previewing {
            ProgressView().controlSize(.small)
        } else if let preview {
            if preview.isEmpty {
                Text("目前没有匹配的文件").foregroundStyle(.secondary)
            } else {
                Text("\(preview.count) 项，共 \(ByteFormat.string(preview.reduce(0) { $0 + $1.size }))")
                    .font(.callout.weight(.medium))
                ForEach(preview.prefix(30)) { item in
                    HStack {
                        Text(model.short(item.path))
                            .lineLimit(1)
                            .truncationMode(.middle)
                        Spacer()
                        Text(ByteFormat.string(item.size)).monospacedDigit().foregroundStyle(.secondary)
                    }
                    .font(.callout)
                }
                if preview.count > 30 {
                    Text("… 另外 \(preview.count - 30) 项").font(.caption).foregroundStyle(.secondary)
                }
            }
        }
    }

    func runPreview() {
        previewing = true
        let snapshot = task
        Task {
            preview = await model.previewSchedule(snapshot)
            previewing = false
        }
    }

    func chooseFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.showsHiddenFiles = true
        if panel.runModal() == .OK, let url = panel.url {
            task.folderPath = PathTools.abbreviate(url.path, home: model.home)
            runPreview()
        }
    }
}
