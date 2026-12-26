import Observation
import Sparkle
import SwiftUI

/// 应用内更新。检查、下载、校验、替换和重新打开都交给 Sparkle，界面用它自带的系统样式窗口。
/// 更新包要同时通过更新密钥和开发者签名两道校验才会安装，换掉服务器上的文件也骗不过它。
@MainActor @Observable
final class AppUpdater {
    /// 没有更新地址或公钥时（`swift run`、自己编译的版本）为 nil
    @ObservationIgnored private let controller: SPUStandardUpdaterController?
    @ObservationIgnored private var observers: [NSKeyValueObservation] = []

    private(set) var canCheck = false
    private(set) var automaticallyChecksForUpdates = false
    private(set) var automaticallyDownloadsUpdates = false

    var isAvailable: Bool { controller != nil }
    var currentVersion: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? ""
    }

    init() {
        let info = Bundle.main.infoDictionary ?? [:]
        guard info["SUFeedURL"] != nil, let key = info["SUPublicEDKey"] as? String, !key.isEmpty else {
            controller = nil
            return
        }
        let controller = SPUStandardUpdaterController(startingUpdater: true, updaterDelegate: nil, userDriverDelegate: nil)
        self.controller = controller
        observers = [
            observe(controller.updater, \.canCheckForUpdates) { $0.canCheck = $1 },
            observe(controller.updater, \.automaticallyChecksForUpdates) { $0.automaticallyChecksForUpdates = $1 },
            observe(controller.updater, \.automaticallyDownloadsUpdates) { $0.automaticallyDownloadsUpdates = $1 },
        ]
    }

    func checkForUpdates() { controller?.updater.checkForUpdates() }

    /// 开关存在 Sparkle 自己的偏好里，这里只转发
    func binding(_ key: ReferenceWritableKeyPath<SPUUpdater, Bool>) -> Binding<Bool> {
        Binding(
            get: { key == \.automaticallyChecksForUpdates ? self.automaticallyChecksForUpdates : self.automaticallyDownloadsUpdates },
            set: { self.controller?.updater[keyPath: key] = $0 }
        )
    }

    private func observe(_ updater: SPUUpdater, _ key: KeyPath<SPUUpdater, Bool>, _ apply: @escaping @MainActor @Sendable (AppUpdater, Bool) -> Void) -> NSKeyValueObservation {
        updater.observe(key, options: [.initial, .new]) { [weak self] _, change in
            guard let value = change.newValue else { return }
            // Sparkle 只在主线程改这些属性
            MainActor.assumeIsolated {
                guard let self else { return }
                apply(self, value)
            }
        }
    }
}

struct CheckForUpdatesButton: View {
    var updater: AppUpdater

    var body: some View {
        Button("检查更新…") { updater.checkForUpdates() }
            .disabled(!updater.canCheck)
    }
}
