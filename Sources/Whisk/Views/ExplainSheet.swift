import WhiskCore
import SwiftUI

/// AI 解释某个文件/文件夹
struct ExplainSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    var request: ExplainRequest
    @State private var text = ""
    @State private var error: String?
    /// 要用户输入密钥：还没配置，或者密钥被拒绝
    @State private var needsKey = false
    /// 加一就重新问一次，上一次的会自动取消
    @State private var attempt = 0

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 10) {
                FileIcon(path: request.path, isDirectory: request.isDirectory, size: 32)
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
                    if needsKey {
                        AIKeyPrompt(message: error) { if needsKey { attempt += 1 } }
                    } else if let error {
                        Label(error, systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
                    } else if text.isEmpty {
                        HStack {
                            ProgressView().controlSize(.small)
                            Text("AI 正在分析…").foregroundStyle(.secondary)
                        }
                    } else {
                        AnswerText(text: text)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(minHeight: 200)
            HStack {
                Text("只发送路径、大小和文件夹内的文件名，不发送文件内容。\(model.ai.map { "模型：\($0.displayName)" } ?? "")")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer()
                Button("在访达中显示") { model.reveal(request.path) }
                if needsKey {
                    Button("取消") { dismiss() }
                        .keyboardShortcut(.cancelAction)
                } else {
                    Button("完成") { dismiss() }
                        .keyboardShortcut(.defaultAction)
                }
            }
        }
        .padding(20)
        .frame(width: 560, height: 420)
        .task(id: attempt) { await run() }
        // 在设置里选了别的 AI 来源后，这里自动接着回答
        .onChange(of: model.ai?.displayName) { _, name in
            if needsKey, name != nil { attempt += 1 }
        }
    }

    func run() async {
        error = nil
        text = ""
        guard let ai = model.ai else {
            needsKey = true
            return
        }
        needsKey = false
        let advisor = CleanAdvisor(client: ai)
        do {
            for try await chunk in advisor.explain(path: request.path, size: request.size, isDirectory: request.isDirectory, modified: request.modified) {
                text += chunk
            }
        } catch {
            guard !Task.isCancelled else { return }
            needsKey = (error as? AIError)?.isUnauthorized == true
            self.error = error.localizedDescription
        }
    }
}

/// 没有可用的 AI 时，直接在弹窗里输入密钥，保存后接着回答
struct AIKeyPrompt: View {
    @Environment(AppModel.self) private var model
    @Environment(\.openSettings) private var openSettings
    @AppStorage("settingsTab") private var settingsTab = "general"
    /// 上一次失败的原因，例如密钥不对
    var message: String?
    var onReady: () -> Void
    @State private var key = ""
    @State private var saving = false
    @State private var saveError: String?
    @FocusState private var focused: Bool

    /// 用的是其他兼容接口时不提 DeepSeek
    private var isDeepSeek: Bool { model.ai?.displayName.hasPrefix("DeepSeek") ?? true }
    private var trimmed: String { key.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        if model.settings.aiEnabled { keyForm } else { turnOn }
    }

    private var turnOn: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("AI 已关闭").font(.headline)
            Text("打开后就能问它这是什么、能不能删。").foregroundStyle(.secondary)
            Button("打开 AI") { model.settings.aiEnabled = true }
                .keyboardShortcut(.defaultAction)
        }
    }

    private var keyForm: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(message != nil ? "重新输入密钥" : "输入 DeepSeek 密钥，就能问 AI").font(.headline)
            Text("只需要输入一次，问一次通常不到一分钱。密钥只保存在这台 Mac 上。")
                .foregroundStyle(.secondary)
            HStack {
                SecureField("密钥", text: $key, prompt: Text(isDeepSeek ? "粘贴密钥，以 sk- 开头" : "粘贴密钥"))
                    .textFieldStyle(.roundedBorder)
                    .focused($focused)
                    .onSubmit(save)
                Button("保存并继续") { save() }
                    .keyboardShortcut(.defaultAction)
                    .disabled(trimmed.isEmpty || saving)
            }
            if let message = saveError ?? message {
                Label(message, systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
            }
            HStack(spacing: 16) {
                if isDeepSeek {
                    Link("申请密钥", destination: URL(string: "https://platform.deepseek.com/api_keys")!)
                }
                Button("用本机模型或其他接口…") {
                    settingsTab = "ai"
                    openSettings()
                }
                .buttonStyle(.link)
            }
        }
        .onAppear { focused = true }
    }

    private func save() {
        guard !trimmed.isEmpty, !saving else { return }
        saving = true
        saveError = nil
        Task {
            do {
                try await model.setUpAI(key: trimmed)
                onReady()
            } catch {
                saveError = "保存失败：\(error.localizedDescription)"
            }
            saving = false
        }
    }
}

/// AI 的回答：文字按 Markdown 显示，命令单独成块
struct AnswerText: View {
    var text: String

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            ForEach(Array(AnswerBlock.parse(text).enumerated()), id: \.offset) { _, block in
                switch block {
                case .text(let s):
                    Text(markdown(s)).lineSpacing(4)
                case .code(let s):
                    GroupBox {
                        Text(s)
                            .font(.callout.monospaced())
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(4)
                    }
                }
            }
        }
        .textSelection(.enabled)
    }

    private func markdown(_ s: String) -> AttributedString {
        (try? AttributedString(markdown: s, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace))) ?? AttributedString(s)
    }
}
