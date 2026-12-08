import AppKit
import JingkongCore
import SwiftUI

@main
struct JingkongApp: App {
    @State private var model = AppModel()
    var body: some Scene {
        Window("净空", id: "main") {
            ContentView()
                .environment(model)
                .frame(minWidth: 860, minHeight: 560)
        }
        .defaultSize(width: 1040, height: 680)
        .commands { CleanCommands(model: model) }

        Settings {
            SettingsView()
                .environment(model)
        }

        MenuBarExtra(isInserted: Binding(
            get: { model.settings.showMenuBarExtra },
            set: { model.settings.showMenuBarExtra = $0 }
        )) {
            MenuBarContent()
                .environment(model)
        } label: {
            Label("净空", systemImage: "sparkles")
        }
        .menuBarExtraStyle(.window)
    }
}

struct MenuBarContent: View {
    @Environment(AppModel.self) private var model
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            DiskUsageBar(volume: model.volume)
            if let report = model.report, !model.scanning {
                Text("上次扫描发现 \(ByteFormat.string(report.totalSize)) 可清理")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
            HStack {
                Button("打开净空") {
                    openWindow(id: "main")
                    NSApp.activate()
                }
                Button("扫描") {
                    openWindow(id: "main")
                    NSApp.activate()
                    model.pane = .smartScan
                    model.startScan()
                }
                .buttonStyle(.borderedProminent)
                Spacer()
                Button("退出") { NSApp.terminate(nil) }
            }
        }
        .padding()
        .frame(width: 300)
        .onAppear { model.refreshSystemState() }
    }
}

/// 菜单栏「清理」菜单。动作本身会检查状态，所以这里不读取会频繁变化的状态，避免扫描时整个菜单反复重建。
struct CleanCommands: Commands {
    let model: AppModel

    var body: some Commands {
        CommandGroup(replacing: .newItem) {}
        CommandMenu("清理") {
            Button("开始扫描") {
                model.pane = .smartScan
                model.startScan()
            }
            .keyboardShortcut("r")
            Button("让 AI 给建议") { model.requestAdvice() }
                .keyboardShortcut("i")
            Divider()
            Button("智能扫描") { model.pane = .smartScan }.keyboardShortcut("1")
            Button("应用卸载") { model.pane = .uninstaller }.keyboardShortcut("2")
            Button("大文件") { model.pane = .largeFiles }.keyboardShortcut("3")
            Button("项目瘦身") { model.pane = .projects }.keyboardShortcut("4")
            Button("空间透镜") { model.pane = .spaceLens }.keyboardShortcut("5")
            Button("定时清理") { model.pane = .schedules }.keyboardShortcut("6")
            Button("清理记录") { model.pane = .history }.keyboardShortcut("7")
        }
    }
}
