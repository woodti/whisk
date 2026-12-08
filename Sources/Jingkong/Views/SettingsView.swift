import JingkongCore
import SwiftUI

struct SettingsView: View {
    var body: some View {
        TabView {
            Tab("通用", systemImage: "gearshape") { GeneralSettings() }
            Tab("白名单", systemImage: "checklist") { WhitelistSettings() }
            Tab("AI", systemImage: "wand.and.sparkles") { AISettings() }
            Tab("权限", systemImage: "lock.shield") { PermissionSettings() }
        }
        .frame(width: 520, height: 380)
    }
}

struct GeneralSettings: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var model = model
        Form {
            Picker("清理方式", selection: $model.settings.cleanMode) {
                ForEach(CleanMode.allCases, id: \.self) { Text($0.title).tag($0) }
            }
            .pickerStyle(.radioGroup)
            Picker("大文件最小体积", selection: $model.settings.largeFileThresholdMB) {
                Text("100 MB").tag(100)
                Text("500 MB").tag(500)
                Text("1 GB").tag(1000)
                Text("5 GB").tag(5000)
            }
            Toggle("在菜单栏显示", isOn: $model.settings.showMenuBarExtra)
            LabeledContent("自定义规则") {
                Button("在访达中显示 rules.json") {
                    let url = AppPaths.userRulesFile()
                    if !FileManager.default.fileExists(atPath: url.path) {
                        try? JSONStore.save(RuleFile(rules: []), to: url)
                    }
                    NSWorkspace.shared.activateFileViewerSelecting([url])
                }
            }
            Text("规则格式见项目文档 docs/RULES.md。命令行版本：应用包内的 Contents/Helpers/jingkong。")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .formStyle(.grouped)
    }
}

struct WhitelistSettings: View {
    @Environment(AppModel.self) private var model
    @State private var selection: Set<String> = []

    var body: some View {
        @Bindable var model = model
        Form {
            Section {
                List(model.settings.excludedPaths, id: \.self, selection: $selection) { path in
                    Text(path)
                }
                .frame(minHeight: 180)
                HStack {
                    Button("添加…") { add() }
                    Button("移除") {
                        model.settings.excludedPaths.removeAll { selection.contains($0) }
                        selection = []
                    }
                    .disabled(selection.isEmpty)
                }
            } footer: {
                Text("白名单里的文件和文件夹永远不会被扫描或清理。也可以在扫描结果里右键「加入白名单」。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
    }

    func add() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = true
        panel.allowsMultipleSelection = true
        panel.showsHiddenFiles = true
        if panel.runModal() == .OK {
            for url in panel.urls { model.addToWhitelist(url.path) }
        }
    }
}

struct AISettings: View {
    @Environment(AppModel.self) private var model
    @State private var testResult: String?
    @State private var testing = false

    var body: some View {
        @Bindable var model = model
        Form {
            Toggle("启用 AI 功能", isOn: $model.settings.aiEnabled)
            LabeledContent("状态") {
                if let c = model.aiConfig {
                    Label("已从 .env 读取 \(c.source)", systemImage: "checkmark.circle.fill")
                        .foregroundStyle(.green)
                } else {
                    Label("未配置", systemImage: "xmark.circle")
                        .foregroundStyle(.secondary)
                }
            }
            TextField("接口地址", text: $model.settings.aiBaseURL, prompt: Text(model.aiConfig?.baseURL ?? AIConfig.deepSeekBaseURL))
            TextField("模型", text: $model.settings.aiModel, prompt: Text(model.aiConfig?.model ?? AIConfig.deepSeekDefaultModel))
            HStack {
                Button("测试连接") { test() }
                    .disabled(model.aiConfig == nil || testing)
                if testing { ProgressView().controlSize(.small) }
                if let testResult { Text(testResult).font(.callout).foregroundStyle(.secondary).lineLimit(2) }
            }
            Section {
                Text("""
                密钥只从 ~/.env 或当前目录的 .env 读取，不会保存在应用里。支持任意 OpenAI 兼容接口：
                DEEPSEEK_API=sk-…（默认 deepseek-flash）
                或 OPENAI_API_KEY + OPENAI_BASE_URL + OPENAI_MODEL
                或 JINGKONG_AI_KEY + JINGKONG_AI_BASE_URL + JINGKONG_AI_MODEL
                AI 只会收到路径（个人目录显示为 ~）、大小和文件名，从不上传文件内容。
                """)
                .font(.caption)
                .foregroundStyle(.secondary)
                .textSelection(.enabled)
            }
        }
        .formStyle(.grouped)
    }

    func test() {
        guard let config = model.aiConfig else { return }
        testing = true
        testResult = nil
        Task {
            do {
                let reply = try await ChatClient(config: config).complete([.user("只回复“连接正常”四个字")])
                testResult = "✓ \(config.model)：\(reply.trimmingCharacters(in: .whitespacesAndNewlines))"
            } catch {
                testResult = error.localizedDescription
            }
            testing = false
        }
    }
}

struct PermissionSettings: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        Form {
            LabeledContent("完全磁盘访问权限") {
                if model.hasFullDiskAccess {
                    Label("已授予", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
                } else {
                    Button("打开系统设置") { NSWorkspace.shared.open(Permissions.fullDiskAccessSettingsURL) }
                }
            }
            Text("""
            没有这项权限也能用，但扫描不到废纸篓、邮件附件、Safari 缓存等受保护的位置。
            授权后如果状态没有变化，请重新打开净空。
            净空只处理当前用户目录和「应用程序」文件夹，从不需要管理员密码，也不碰系统文件。
            """)
            .font(.caption)
            .foregroundStyle(.secondary)
        }
        .formStyle(.grouped)
        .onAppear { model.refreshSystemState() }
    }
}
