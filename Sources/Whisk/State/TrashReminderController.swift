import AppKit
import Observation
import SwiftUI
import WhiskCore

/// 废纸篓太满时，在屏幕右上角弹一个小窗问要不要清空。
/// 应用在运行（包括只留在菜单栏）时每分钟看一眼，废纸篓没变化就不重新统计。
@MainActor @Observable
final class TrashReminderController {
    enum Phase: Equatable {
        case asking
        case emptying
        case done(freed: Int64, failed: Int)
    }

    private(set) var phase: Phase = .asking
    /// 正在询问的内容。清空时只删这里面的，弹窗之后才放进去的不动
    private(set) var snapshot = TrashSnapshot()

    @ObservationIgnored private weak var model: AppModel?
    @ObservationIgnored private var panel: TrashReminderPanel?
    @ObservationIgnored private var timer: Timer?
    @ObservationIgnored private var checking = false
    @ObservationIgnored private var reminder = TrashReminder.load()
    @ObservationIgnored private var cache: (modified: Date, excluded: [String], snapshot: TrashSnapshot)?

    func start(model: AppModel) {
        self.model = model
        timer = Timer.scheduledTimer(withTimeInterval: 60, repeats: true) { _ in
            Task { @MainActor in await self.check() }
        }
        timer?.tolerance = 10
        Task {
            // 让启动先跑完
            try? await Task.sleep(for: .seconds(3))
            await check()
        }
    }

    /// 改了开关或大小：之前的「暂不清理」不再算数
    func settingsChanged() {
        updateReminder { $0.reset() }
        Task { await check() }
    }

    func check() async {
        guard let model, !checking, phase == .asking else { return }
        guard model.settings.trashReminderEnabled else { close(); return }
        guard !model.cleaning else { return }
        checking = true
        defer { checking = false }

        guard let current = await currentSnapshot() else { return }
        // 统计期间可能关掉了提醒，或者已经点了按钮
        guard phase == .asking, model.settings.trashReminderEnabled else { return }
        let threshold = Int64(model.settings.trashReminderThresholdMB) * 1_000_000
        guard current.size >= threshold else {
            updateReminder { $0.reset() }
            close()
            return
        }
        guard panel != nil || reminder.shouldRemind(size: current.size, threshold: threshold) else { return }
        if snapshot != current { snapshot = current }
        show()
    }

    func dismiss() {
        updateReminder { $0.dismiss(size: snapshot.size) }
        close()
    }

    func empty() {
        guard let model, phase == .asking, !model.cleaning else { return }
        phase = .emptying
        Task {
            let shown = Set(snapshot.items.map(\.path))
            let policy = SafetyPolicy(home: model.home, excludedPaths: model.settings.excludedPaths)
            let latest = await offMain { await TrashBin.snapshot(policy: policy) } ?? TrashSnapshot()
            let record = await model.emptyTrash(latest.items.filter { shown.contains($0.path) })
            cache = nil
            updateReminder { $0.reset() }
            phase = .done(freed: record.freedBytes, failed: record.failures.count)
            try? await Task.sleep(for: .seconds(record.failures.isEmpty ? 2.5 : 5))
            // 有删不掉的就先不再问，免得马上又弹出来
            if !record.failures.isEmpty, let left = await currentSnapshot() {
                updateReminder { $0.dismiss(size: left.size) }
            }
            close()
        }
    }

    func openTrash() {
        NSWorkspace.shared.open(TrashBin.url())
    }

    private func currentSnapshot() async -> TrashSnapshot? {
        guard let model else { return nil }
        let policy = SafetyPolicy(home: model.home, excludedPaths: model.settings.excludedPaths)
        guard let modified = TrashBin.modified(home: policy.home) else { return nil }
        if let cache, cache.modified == modified, cache.excluded == policy.excludedPaths { return cache.snapshot }
        guard let fresh = await offMain({ await TrashBin.snapshot(policy: policy) }) else { return nil }
        cache = (modified, policy.excludedPaths, fresh)
        return fresh
    }

    private func updateReminder(_ change: (inout TrashReminder) -> Void) {
        let old = reminder
        change(&reminder)
        if reminder != old { try? reminder.save() }
    }

    private func show() {
        guard panel == nil else { return }
        let panel = TrashReminderPanel(content: TrashReminderView(controller: self))
        self.panel = panel
        panel.present()
    }

    private func close() {
        panel?.dismiss()
        panel = nil
        phase = .asking
    }
}

/// 不抢焦点的浮窗：正在打字时弹出来也不会打断，更不会因为按了回车就清空。
final class TrashReminderPanel: NSPanel {
    init(content: some View) {
        super.init(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false // 阴影由液态玻璃自己画
        level = .floating
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        title = "清空废纸篓"
        let host = FirstClickHostingView(rootView: content)
        contentView = host
        setContentSize(host.fittingSize)
    }

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }

    /// 和系统通知一样放在右上角
    func present() {
        if let area = (NSScreen.main ?? NSScreen.screens.first)?.visibleFrame {
            setFrameOrigin(NSPoint(x: area.maxX - frame.width, y: area.maxY - frame.height))
        }
        alphaValue = 0
        orderFrontRegardless()
        NSAnimationContext.runAnimationGroup { $0.duration = 0.25; animator().alphaValue = 1 }
    }

    func dismiss() {
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.2
            animator().alphaValue = 0
        } completionHandler: {
            Task { @MainActor in self.orderOut(nil) }
        }
    }
}

/// 窗口不在前台时，第一次点击就要生效
private final class FirstClickHostingView<Content: View>: NSHostingView<Content> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}
