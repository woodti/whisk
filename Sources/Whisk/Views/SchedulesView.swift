import WhiskCore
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
                    // 空状态直接列出模板，点一下就进编辑，不用先打开菜单
                    VStack(spacing: 8) {
                        ForEach(ScheduledTask.templates, id: \.name) { t in
                            Button { edit(template: t) } label: {
                                Text(t.name).frame(width: 200)
                            }
                            .controlSize(.large)
                        }
                        Button("从空白任务开始…") { editBlank() }
                            .buttonStyle(.link)
                            .padding(.top, 4)
                    }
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

    func editBlank() {
        editing = ScheduledTask(name: "新任务", kind: .folder, frequency: .weekly, folderPath: "~/Downloads", minAgeDays: 30)
    }

    func edit(template t: ScheduledTask) {
        var copy = t
        copy.id = UUID()
        copy.createdAt = .now
        editing = copy
    }

    var templateMenu: some View {
        Menu {
            Button("空白任务…") { editBlank() }
            Divider()
            ForEach(ScheduledTask.templates, id: \.name) { t in
                Button(t.name) { edit(template: t) }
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
                        Text("轻扫清理没打开时也按时运行")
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
        case .enabled: "已作为登录项在后台运行，每 10 分钟检查一次，到点就运行。"
        case .requiresApproval: "需要在「系统设置 › 通用 › 登录项」里允许轻扫清理。"
        default: "关闭时只在轻扫清理打开期间运行。开启后会添加一个后台登录项。"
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
                    .foregroundStyle(.secondary)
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
        if task.enabled {
            parts.append(task.isDue() ? "下次：马上补跑（错过了预定时间）" : "下次：\(ScheduleTime.format(task.nextRun()))")
        } else {
            parts.append("已暂停")
        }
        if let last = task.lastRun {
            parts.append("上次 \(ScheduleTime.format(last))：\(task.lastMessage ?? "")")
        } else {
            parts.append("还没运行过")
        }
        return parts.joined(separator: " · ")
    }
}

/// 新建 / 编辑定时任务，带预览
enum ScheduleTime {
    /// 「今天 10:00」「明天 10:00」「12月15日 周一 10:00」
    static func format(_ date: Date, now: Date = .now) -> String {
        let cal = Calendar.current
        let time = date.formatted(date: .omitted, time: .shortened)
        if cal.isDateInToday(date) { return "今天 \(time)" }
        if cal.isDateInTomorrow(date) { return "明天 \(time)" }
        if cal.isDateInYesterday(date) { return "昨天 \(time)" }
        let sameYear = cal.component(.year, from: date) == cal.component(.year, from: now)
        let day = date.formatted(sameYear ? .dateTime.month().day().weekday() : .dateTime.year().month().day().weekday())
        return "\(day) \(time)"
    }
}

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
                timeFields
                LabeledContent("下次运行") {
                    Text(ScheduleTime.format(nextRunPreview))
                        .foregroundStyle(.secondary)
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
                HelpButton(slug: "schedules")
                Text("所有路径都会经过安全检查：只处理个人目录，不碰文稿、钥匙串、iCloud 等受保护位置。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer()
                Button("取消") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("保存") {
                    model.upsertSchedule(savedTask)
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

    @ViewBuilder var timeFields: some View {
        switch task.frequency {
        case .hourly:
            Picker("在第几分钟", selection: $task.minute) {
                ForEach(Array(stride(from: 0, through: 55, by: 5)), id: \.self) { Text("第 \($0) 分").tag($0) }
            }
        case .daily:
            timePicker
        case .weekly:
            Picker("星期", selection: $task.weekday) {
                // 从周一排到周日
                ForEach([2, 3, 4, 5, 6, 7, 1], id: \.self) { Text(ScheduledTask.weekdayName($0)).tag($0) }
            }
            timePicker
        case .monthly:
            Picker("日期", selection: $task.dayOfMonth) {
                ForEach(1...28, id: \.self) { Text("\($0) 日").tag($0) }
            }
            timePicker
        }
    }

    var timePicker: some View {
        DatePicker("时间", selection: Binding(
            get: { Calendar.current.date(bySettingHour: task.hour, minute: task.minute, second: 0, of: .now) ?? .now },
            set: {
                let c = Calendar.current.dateComponents([.hour, .minute], from: $0)
                task.hour = c.hour ?? 10
                task.minute = c.minute ?? 0
            }
        ), displayedComponents: .hourAndMinute)
    }

    /// 改了运行时刻，就从现在开始重新算，不会因为新时刻早于现在而立刻跑一次
    var savedTask: ScheduledTask {
        var t = task
        let old = model.schedules.first { $0.id == task.id }
        if old == nil || old!.matchComponents != task.matchComponents || old!.frequency != task.frequency || !(old!.enabled) {
            t.createdAt = .now
        }
        return t
    }

    var nextRunPreview: Date { savedTask.nextRun() }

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
