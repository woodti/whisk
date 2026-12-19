import WhiskCore
import SwiftUI

struct HistoryView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        content
            .task { await model.openHistory() }
            .onDisappear { model.closeHistory() }
            .toolbar {
                Button {
                    let trash = UserHome.override?.appendingPathComponent(".Trash")
                        ?? (try? FileManager.default.url(for: .trashDirectory, in: .userDomainMask, appropriateFor: nil, create: false))
                    if let trash { NSWorkspace.shared.open(trash) }
                } label: {
                    Label("打开废纸篓", systemImage: "trash")
                }
                .help("在访达中打开废纸篓，也可以从那里手动放回")
            }
    }

    @ViewBuilder var content: some View {
        if model.history == nil {
            ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if let history = model.history, history.isEmpty {
            ContentUnavailableView("还没有清理记录", systemImage: "clock.arrow.circlepath",
                                   description: Text("每次清理都会记在这里。移到废纸篓的内容，只要废纸篓还没清空，就能一键放回原处。"))
        } else if let history = model.history {
            List {
                Section {
                    Text("轻扫清理累计帮你释放了 \(ByteFormat.string(model.historyTotal))")
                        .font(.headline)
                }
                ForEach(history) { record in
                    DisclosureGroup {
                        ForEach(record.entries, id: \.originalPath) { entry in
                            HStack {
                                Text(model.short(entry.originalPath))
                                    .lineLimit(1)
                                    .truncationMode(.middle)
                                    .foregroundStyle(entry.restored ? .secondary : .primary)
                                if entry.restored { Text("已恢复").font(.caption).foregroundStyle(.green) }
                                if entry.purged == true { Text("已从废纸篓删除").font(.caption).foregroundStyle(.secondary) }
                                Spacer()
                                Text(ByteFormat.string(entry.size)).monospacedDigit().foregroundStyle(.secondary)
                            }
                            .font(.callout)
                        }
                        ForEach(record.failures, id: \.path) { f in
                            Label("\(model.short(f.path))：\(f.reason)", systemImage: "xmark.circle")
                                .font(.callout)
                                .foregroundStyle(.red)
                        }
                    } label: {
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text("\(originTitle(record.origin))\(taskName(record)) · \(record.entries.count) 项")
                                Text(record.date.formatted(date: .abbreviated, time: .shortened))
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                            Text(ByteFormat.string(record.freedBytes)).monospacedDigit()
                            if record.canRestore() {
                                Button("撤销") { model.undo(record) }
                                    .disabled(model.cleaning)
                            } else if record.mode == .permanent {
                                Text("已删除").font(.caption).foregroundStyle(.secondary)
                            }
                        }
                    }
                }
            }
            .listStyle(.inset)
        }
    }

    func taskName(_ record: CleanRecord) -> String {
        if case .string(let name)? = record.metadata["taskName"] { return "「\(name)」" }
        return ""
    }

    func originTitle(_ origin: String) -> String {
        switch origin {
        case "smart-scan": "智能扫描"
        case "uninstall": "应用卸载"
        case "leftovers": "残留文件"
        case "large-files": "大文件"
        case "projects": "项目瘦身"
        case "space-lens": "空间透镜"
        case "trash": "清空废纸篓"
        case "cli": "命令行"
        case "schedule": "定时清理"
        default: origin
        }
    }
}
