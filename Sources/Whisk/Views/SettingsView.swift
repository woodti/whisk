import WhiskCore
import SwiftUI

struct SettingsView: View {
    /// 其他界面可以把它设成 "ai" 再打开设置，直接跳到 AI 页
    @AppStorage("settingsTab") private var tab = "general"

    private var helpSlug: String {
        switch tab {
        case "whitelist": "whitelist"
        case "ai": "ai"
        case "permissions": "get-started"
        default: "welcome"
        }
    }

    var body: some View {
        TabView(selection: $tab) {
            Tab("通用", systemImage: "gearshape", value: "general") { GeneralSettings() }
            Tab("白名单", systemImage: "checklist", value: "whitelist") { WhitelistSettings() }
            Tab("AI", systemImage: "wand.and.sparkles", value: "ai") { AISettings() }
            Tab("权限", systemImage: "lock.shield", value: "permissions") { PermissionSettings() }
        }
        .safeAreaBar(edge: .bottom, alignment: .trailing) {
            HelpButton(slug: helpSlug).padding(16)
        }
        .frame(width: 560, height: 600)
    }
}

struct GeneralSettings: View {
    @Environment(AppModel.self) private var model
    @Environment(AppUpdater.self) private var updater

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
            Section {
                Toggle("废纸篓太满时提醒清空", isOn: $model.settings.trashReminderEnabled)
                Picker("超过多大时提醒", selection: $model.settings.trashReminderThresholdMB) {
                    Text("500 MB").tag(500)
                    Text("1 GB").tag(1000)
                    Text("2 GB").tag(2000)
                    Text("5 GB").tag(5000)
                    Text("10 GB").tag(10000)
                }
                .disabled(!model.settings.trashReminderEnabled)
            } footer: {
                Text(model.hasFullDiskAccess
                    ? "轻扫清理在运行时才会提醒。点「暂不清理」后 7 天内不再提醒，除非又多出这么多。"
                    : "需要先在「权限」里授予完全磁盘访问权限，才能读取废纸篓的大小。")
            }
            if updater.isAvailable {
                Section {
                    LabeledContent("当前版本") {
                        HStack {
                            Text(updater.currentVersion).monospacedDigit()
                            CheckForUpdatesButton(updater: updater)
                        }
                    }
                    Toggle("自动检查更新", isOn: updater.binding(\.automaticallyChecksForUpdates))
                    Toggle("自动下载并安装", isOn: updater.binding(\.automaticallyDownloadsUpdates))
                        .disabled(!updater.automaticallyChecksForUpdates)
                } header: {
                    Text("软件更新")
                } footer: {
                    Text("每天检查一次。自动下载的新版本会在你退出轻扫清理时装好。")
                }
            }
            LabeledContent("自定义规则") {
                Button("在访达中显示 rules.json") {
                    let url = AppPaths.userRulesFile()
                    if !FileManager.default.fileExists(atPath: url.path) {
                        try? JSONStore.save(RuleFile(rules: []), to: url)
                    }
                    NSWorkspace.shared.activateFileViewerSelecting([url])
                }
            }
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
    @State private var keyDraft = ""
    @State private var keyMessage: String?
    @State private var localModels: [String] = []
    @State private var detecting = false
    @State private var detectMessage: String?
    @State private var testResult: String?
    @State private var testing = false

    var body: some View {
        @Bindable var model = model
        Form {
            Section {
                Toggle("启用 AI 解读", isOn: $model.settings.aiEnabled)
                Picker("AI 来源", selection: $model.settings.aiProvider) {
                    ForEach(AIProvider.allCases, id: \.self) { p in
                        Text(p.title).tag(p)
                    }
                }
                LabeledContent("当前") {
                    if let ai = model.ai {
                        Label(ai.displayName, systemImage: "checkmark.circle.fill").foregroundStyle(.green)
                    } else {
                        Label(unavailableReason, systemImage: "exclamationmark.circle").foregroundStyle(.secondary)
                    }
                }
                Toggle("扫描完成后自动解读每一项", isOn: $model.settings.aiAutoReview)
            } footer: {
                Text(model.ai?.isRemote == false
                     ? "所有分析都在这台 Mac 上完成，不联网。"
                     : "AI 只收到路径（个人目录显示为 ~）、大小和日期，从不上传文件内容。解读结果缓存 30 天，同一个文件不会重复问。")
                    .font(.caption).foregroundStyle(.secondary)
            }

            switch model.settings.aiProvider {
            case .auto, .cloud: cloudSection
            case .local: localSection
            case .apple: appleSection
            }

            Section {
                HStack {
                    Button("测试连接") { test() }
                        .disabled(model.ai == nil || testing)
                    if testing { ProgressView().controlSize(.small) }
                    if let testResult { Text(testResult).font(.callout).foregroundStyle(.secondary).lineLimit(2) }
                }
            }
        }
        .formStyle(.grouped)
        .onAppear { model.refreshAI() }
    }

    var unavailableReason: String {
        if !model.settings.aiEnabled { return "已关闭" }
        switch model.settings.aiProvider {
        case .auto, .cloud: return "未配置密钥"
        case .local: return model.settings.aiLocalModel.isEmpty ? "请选择本机模型" : "不可用"
        case .apple: return model.appleAI.reason ?? "不可用"
        }
    }

    @ViewBuilder var cloudSection: some View {
        @Bindable var model = model
        Section {
            LabeledContent("DeepSeek 密钥") {
                HStack {
                    SecureField("sk-…", text: $keyDraft, prompt: Text(model.ai?.isRemote == true ? "已配置，粘贴新的可替换" : "sk-…"))
                        .labelsHidden()
                        .frame(minWidth: 180)
                        .onSubmit(saveKey)
                    Button("保存") { saveKey() }
                        .disabled(keyDraft.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            }
            if let keyMessage { Text(keyMessage).font(.caption).foregroundStyle(.secondary) }
            LabeledContent("还没有密钥？") {
                Link("去 DeepSeek 开放平台申请", destination: URL(string: "https://platform.deepseek.com/api_keys")!)
            }
            DisclosureGroup("高级：其他 OpenAI 兼容接口") {
                TextField("接口地址", text: $model.settings.aiBaseURL, prompt: Text(AIConfig.deepSeekBaseURL))
                TextField("模型", text: $model.settings.aiModel, prompt: Text(AIConfig.deepSeekDefaultModel))
                Text("也可以直接在 ~/.env 里写 OPENAI_API_KEY + OPENAI_BASE_URL + OPENAI_MODEL，或 WHISK_AI_KEY 等变量。")
                    .font(.caption).foregroundStyle(.secondary)
            }
        } header: {
            Text("云端")
        } footer: {
            Text("密钥保存在 ~/.env（只有你能读），不存在轻扫清理的设置里。解读一次扫描结果通常只要几分钱。")
                .font(.caption).foregroundStyle(.secondary)
        }
    }

    @ViewBuilder var localSection: some View {
        @Bindable var model = model
        Section {
            TextField("接口地址", text: $model.settings.aiLocalBaseURL, prompt: Text(AIProvider.defaultLocalBaseURL))
            LabeledContent("模型") {
                HStack {
                    if localModels.isEmpty {
                        TextField("模型", text: $model.settings.aiLocalModel, prompt: Text("例如 qwen3:8b"))
                            .labelsHidden()
                    } else {
                        Picker("模型", selection: $model.settings.aiLocalModel) {
                            if !localModels.contains(model.settings.aiLocalModel) { Text("请选择").tag(model.settings.aiLocalModel) }
                            ForEach(localModels, id: \.self) { Text($0).tag($0) }
                        }
                        .labelsHidden()
                    }
                    Button("检测") { detect() }.disabled(detecting)
                    if detecting { ProgressView().controlSize(.small) }
                }
            }
            if let detectMessage { Text(detectMessage).font(.caption).foregroundStyle(.secondary) }
        } header: {
            Text("本机模型")
        } footer: {
            Text("支持 Ollama（默认 localhost:11434/v1）和 LM Studio（改成 localhost:1234/v1）。推荐 Qwen3 8B 以上的中文模型。")
                .font(.caption).foregroundStyle(.secondary)
        }
        .task { if localModels.isEmpty { detect() } }
    }

    @ViewBuilder var appleSection: some View {
        Section {
            if model.appleAI.available {
                Label("Apple 智能可用，不需要任何配置", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
            } else {
                Label(model.appleAI.reason ?? "不可用", systemImage: "info.circle")
                Text("可以先用 DeepSeek 或本机模型。Apple 智能可用后，「自动」模式会在没有密钥时自动用它。")
                    .font(.caption).foregroundStyle(.secondary)
            }
        } header: {
            Text("Apple 智能")
        }
    }

    func saveKey() {
        do {
            try model.saveDeepSeekKey(keyDraft)
            keyDraft = ""
            keyMessage = "已保存到 ~/.env"
        } catch {
            keyMessage = "保存失败：\(error.localizedDescription)"
        }
    }

    func detect() {
        let base = model.settings.aiLocalBaseURL.trimmingCharacters(in: .whitespaces)
        let client = ChatClient(config: AIConfig(baseURL: base.isEmpty ? AIProvider.defaultLocalBaseURL : base, apiKey: "", model: "", source: ""))
        detecting = true
        detectMessage = nil
        Task {
            do {
                localModels = try await client.listModels()
                if localModels.isEmpty {
                    detectMessage = "服务在运行，但还没有下载模型。例如：ollama pull qwen3:8b"
                } else if model.settings.aiLocalModel.isEmpty {
                    model.settings.aiLocalModel = localModels[0]
                }
            } catch {
                localModels = []
                detectMessage = "连不上本机模型服务。请先启动 Ollama 或 LM Studio。"
            }
            detecting = false
        }
    }

    func test() {
        guard let ai = model.ai else { return }
        testing = true
        testResult = nil
        Task {
            do {
                let reply = try await ai.complete([.user("只回复“连接正常”四个字")], json: false)
                testResult = "✓ \(reply.trimmingCharacters(in: .whitespacesAndNewlines))"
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
            授权后如果状态没有变化，请重新打开轻扫清理。
            轻扫清理只处理当前用户目录和「应用程序」文件夹，从不需要管理员密码，也不碰系统文件。
            """)
            .font(.caption)
            .foregroundStyle(.secondary)
        }
        .formStyle(.grouped)
        .onAppear { model.refreshSystemState() }
    }
}
