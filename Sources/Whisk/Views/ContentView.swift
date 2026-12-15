import WhiskCore
import SwiftUI

struct ContentView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var model = model
        NavigationSplitView {
            List(selection: $model.pane) {
                ForEach(Pane.allCases) { pane in
                    Label(pane.title, systemImage: pane.symbol).tag(pane)
                }
            }
            .navigationSplitViewColumnWidth(min: 180, ideal: 200)
            .safeAreaBar(edge: .bottom) {
                DiskUsageBar(volume: model.volume)
                    .padding(12)
            }
        } detail: {
            Group {
                switch model.pane {
                case .smartScan: SmartScanView()
                case .uninstaller: UninstallerView()
                case .largeFiles: LargeFilesView()
                case .projects: ProjectsView()
                case .spaceLens: SpaceLensView()
                case .schedules: SchedulesView()
                case .history: HistoryView()
                }
            }
            .navigationTitle(model.pane.title)
        }
        .sheet(item: $model.explainRequest) { request in
            ExplainSheet(request: request)
                .environment(model)
        }
        .task {
            // 便于截图和调试：--pane <名称> 打开指定页面，--scan 启动后立即扫描
            let args = CommandLine.arguments
            if let i = args.firstIndex(of: "--pane"), i + 1 < args.count, let pane = Pane(rawValue: args[i + 1]) { model.pane = pane }
            if args.contains("--scan") { model.startScan() }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            model.refreshSystemState()
        }
    }
}

/// 磁盘占用条
struct DiskUsageBar: View {
    var volume: VolumeInfo?

    var body: some View {
        if let v = volume {
            VStack(alignment: .leading, spacing: 4) {
                ProgressView(value: Double(v.used), total: Double(max(v.total, 1)))
                    .tint(Double(v.available) / Double(max(v.total, 1)) < 0.1 ? .red : .accentColor)
                Text("可用 \(ByteFormat.string(v.available))，共 \(ByteFormat.string(v.total))")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
            }
        }
    }
}

/// 没有完全磁盘访问权限时的提示条
struct FullDiskAccessBanner: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        if !model.hasFullDiskAccess {
            HStack(spacing: 10) {
                Image(systemName: "lock.shield")
                    .foregroundStyle(.orange)
                    .font(.title3)
                VStack(alignment: .leading, spacing: 2) {
                    Text("授予完全磁盘访问权限，扫描会更完整")
                        .font(.callout.weight(.medium))
                    Text("废纸篓、邮件、Safari 等位置需要这项权限。轻扫清理只在本机读取，不上传任何文件。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button("打开系统设置") { NSWorkspace.shared.open(Permissions.fullDiskAccessSettingsURL) }
                HelpButton(slug: "get-started")
            }
            .noticeBox()
        }
    }
}

/// 清理完成横幅，带撤销
struct CleanResultBanner: View {
    @Environment(AppModel.self) private var model
    var record: CleanRecord

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: record.failures.isEmpty ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                .foregroundStyle(record.failures.isEmpty ? .green : .orange)
                .font(.title3)
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.callout.weight(.medium))
                Text(detail)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
            }
            Spacer()
            if record.canUndo {
                Button("撤销") { model.undo(record) }
                    .disabled(model.cleaning)
            }
            Button {
                model.lastRecord = nil
            } label: {
                Image(systemName: "xmark")
            }
            .buttonStyle(.borderless)
        }
        .noticeBox()
    }

    /// 移到废纸篓并不会立刻腾出空间，标题如实说
    var title: String {
        let size = ByteFormat.string(record.freedBytes)
        return record.canUndo ? "已移到废纸篓 \(size)" : "已释放 \(size)"
    }

    var detail: String {
        var s = record.canUndo
            ? "\(record.entries.count) 项，倒空废纸篓后才会腾出空间；倒空前随时可以撤销"
            : "\(record.entries.count) 项已删除"
        if !record.failures.isEmpty {
            s += "，\(record.failures.count) 项失败：\(record.failures.first!.reason)"
        }
        return s
    }
}

extension View {
    /// 提示条统一放进系统 GroupBox，不自己画底色
    func noticeBox() -> some View {
        GroupBox { self.padding(4) }
    }
}

/// 条目右键菜单
struct ItemContextMenu: View {
    @Environment(AppModel.self) private var model
    var item: CleanItem

    var body: some View {
        Button("在访达中显示") { model.reveal(item.path) }
        Button("问 AI：这是什么？") { model.explain(item) }
            .disabled(model.ai == nil)
        Divider()
        Button("加入白名单（以后不再扫描）") { model.addToWhitelist(item.path) }
        Button("拷贝路径") {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(item.path, forType: .string)
        }
    }
}

struct RiskBadge: View {
    var risk: RiskLevel
    var body: some View {
        if risk == .caution {
            Text("需确认")
                .font(.caption2.weight(.medium))
                .padding(.horizontal, 6)
                .padding(.vertical, 2)
                .background(.orange.opacity(0.15), in: .capsule)
                .foregroundStyle(.orange)
        }
    }
}

struct AIBadge: View {
    var recommendation: AIRecommendation
    var body: some View {
        let (text, color): (String, Color) = switch recommendation.action {
        case .clean: ("AI：可清理", .green)
        case .keep: ("AI：保留", .red)
        case .review: ("AI：请确认", .orange)
        }
        Text(text)
            .font(.caption2.weight(.medium))
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(color.opacity(0.15), in: .capsule)
            .foregroundStyle(color)
            .help(recommendation.reason)
    }
}

extension Date {
    var relativeText: String {
        formatted(.relative(presentation: .named))
    }
}
