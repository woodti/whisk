import AppKit
import WhiskCore
import SwiftUI

@main
struct WhiskApp: App {
    @NSApplicationDelegateAdaptor private var appDelegate: AppDelegate
    @State private var model = AppModel()
    @State private var updater = AppUpdater()
    var body: some Scene {
        Window("轻扫清理", id: "main") {
            ContentView()
                .environment(model)
                .frame(minWidth: 860, minHeight: 560)
        }
        .defaultSize(width: 1040, height: 680)
        .commands {
            CommandGroup(after: .appInfo) {
                CheckForUpdatesButton(updater: updater)
            }
            CleanCommands(model: model)
            HelpCommands(model: model)
        }

        Settings {
            SettingsView()
                .environment(model)
                .environment(updater)
        }

        // 只在值真的变了才写回：@Observable 对相同值的赋值也会发通知，
        // 无条件写回会让 App.body 和 MenuBarExtra 互相触发，无限递归更新直到崩溃。
        MenuBarExtra(isInserted: Binding(
            get: { model.settings.showMenuBarExtra },
            set: { if model.settings.showMenuBarExtra != $0 { model.settings.showMenuBarExtra = $0 } }
        )) {
            MenuBarContent()
                .environment(model)
        } label: {
            Label("轻扫清理", systemImage: "sparkles")
        }
        .menuBarExtraStyle(.window)
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    /// 菜单栏图标还在时，关掉主窗口不退出：定时清理和废纸篓提醒要继续工作。
    /// 关掉了菜单栏图标，就和以前一样关窗即退出。
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        !AppSettings.load().showMenuBarExtra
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
                Button("打开轻扫清理") {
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
            Button("AI 解读扫描结果") { model.requestAdvice() }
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
