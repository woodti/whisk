import JingkongCore
import SwiftUI

/// AI 解释某个文件/文件夹
struct ExplainSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    var request: ExplainRequest
    @State private var text = ""
    @State private var error: String?
    @State private var done = false

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 10) {
                Image(nsImage: NSWorkspace.shared.icon(forFile: request.path))
                    .resizable()
                    .frame(width: 32, height: 32)
                VStack(alignment: .leading, spacing: 2) {
                    Text((request.path as NSString).lastPathComponent).font(.headline)
                    Text(model.short(request.path))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .textSelection(.enabled)
                }
                Spacer()
                if let size = request.size {
                    Text(ByteFormat.string(size)).monospacedDigit().foregroundStyle(.secondary)
                }
            }
            Divider()
            ScrollView {
                VStack(alignment: .leading) {
                    if let error {
                        Label(error, systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
                    } else if text.isEmpty {
                        HStack {
                            ProgressView().controlSize(.small)
                            Text("AI 正在分析…").foregroundStyle(.secondary)
                        }
                    } else {
                        Text(attributed)
                            .textSelection(.enabled)
                            .lineSpacing(4)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(minHeight: 200)
            HStack {
                Text("只发送路径、大小和文件夹内的文件名，不发送文件内容。模型：\(model.aiConfig?.model ?? "-")")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer()
                Button("在访达中显示") { model.reveal(request.path) }
                Button("完成") { dismiss() }
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 560, height: 420)
        .task { await run() }
    }

    var attributed: AttributedString {
        (try? AttributedString(markdown: text, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace))) ?? AttributedString(text)
    }

    func run() async {
        guard let config = model.aiConfig else {
            error = AIError.notConfigured.errorDescription
            return
        }
        let advisor = CleanAdvisor(client: ChatClient(config: config))
        do {
            for try await chunk in advisor.explain(path: request.path, size: request.size, isDirectory: request.isDirectory, modified: request.modified) {
                text += chunk
            }
            done = true
        } catch {
            self.error = error.localizedDescription
        }
    }
}
