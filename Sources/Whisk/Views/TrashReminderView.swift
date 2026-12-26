import SwiftUI
import WhiskCore

/// 「清空废纸篓？」小窗，系统的废纸篓图标加标准的液态玻璃按钮
struct TrashReminderView: View {
    var controller: TrashReminderController

    var body: some View {
        HStack(alignment: .top, spacing: 14) {
            Button { controller.openTrash() } label: {
                Image(nsImage: NSImage(named: isEmptied ? NSImage.trashEmptyName : NSImage.trashFullName) ?? NSImage())
                    .resizable()
                    .scaledToFit()
                    .frame(width: 48, height: 48)
            }
            .buttonStyle(.plain)
            .help("在访达中打开废纸篓")
            .accessibilityLabel("在访达中打开废纸篓")

            VStack(alignment: .leading, spacing: 4) {
                Text(title).font(.headline)
                Text(detail)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
                if controller.phase == .emptying {
                    ProgressView(value: Double(controller.freed), total: Double(max(controller.snapshot.size, 1)))
                        .progressViewStyle(PanelProgressStyle())
                        .accessibilityLabel("清空进度")
                }
                Spacer(minLength: 8)
                HStack {
                    Spacer()
                    buttons
                }
            }
        }
        .padding(18)
        .frame(width: 360, height: 136)
        .glassEffect(.regular, in: .rect(cornerRadius: 26))
        // 给玻璃的阴影留位置
        .padding(16)
    }

    @ViewBuilder private var buttons: some View {
        switch controller.phase {
        case .asking:
            Button("暂不清理") { controller.dismiss() }
                .buttonStyle(PanelButtonStyle(prominent: false))
            Button("清空") { controller.empty() }
                .buttonStyle(PanelButtonStyle(prominent: true))
        case .waiting, .emptying:
            Button(controller.phase == .waiting ? "取消" : "停止") { controller.stop() }
                .buttonStyle(PanelButtonStyle(prominent: false))
                .disabled(controller.stopping)
        case .done:
            EmptyView()
        }
    }

    private var isEmptied: Bool {
        if case .done(_, 0, false) = controller.phase { true } else { false }
    }

    private var title: String {
        switch controller.phase {
        case .asking: "清空废纸篓？"
        case .waiting: "等待清空…"
        case .emptying: controller.stopping ? "正在停止…" : "正在清空…"
        case .done(_, _, true): "已停止清空"
        case .done(_, let failed, false): failed == 0 ? "废纸篓已清空" : "有 \(failed) 项没能删掉"
        }
    }

    private var detail: String {
        switch controller.phase {
        case .waiting: "另一项清理完成后就开始"
        case .emptying: "已释放 \(ByteFormat.string(controller.freed))，共 \(ByteFormat.string(controller.snapshot.size))"
        case .asking: "废纸篓里有 \(ByteFormat.string(controller.snapshot.size))，清空后无法恢复。"
        case .done(let freed, _, _): "释放了 \(ByteFormat.string(freed))"
        }
    }
}

/// 玻璃面板上的胶囊按钮。系统的按钮样式在没有焦点的窗口里会变灰，像不能点一样；
/// 这个小窗故意不抢焦点，所以自己填系统强调色。
private struct PanelButtonStyle: ButtonStyle {
    var prominent: Bool

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.body.weight(.medium))
            .foregroundStyle(prominent ? AnyShapeStyle(.white) : AnyShapeStyle(.primary))
            .padding(.horizontal, 14)
            .frame(height: 28)
            .background(prominent ? AnyShapeStyle(Color(nsColor: .controlAccentColor)) : AnyShapeStyle(.primary.opacity(0.1)),
                        in: .capsule)
            .contentShape(.capsule)
            .opacity(configuration.isPressed ? 0.7 : 1)
    }
}

/// 同样的原因：系统进度条在没有焦点的窗口里是灰的，这里自己填系统强调色
private struct PanelProgressStyle: ProgressViewStyle {
    func makeBody(configuration: Configuration) -> some View {
        Capsule()
            .fill(.primary.opacity(0.1))
            .overlay(alignment: .leading) {
                GeometryReader { geometry in
                    Capsule()
                        .fill(Color(nsColor: .controlAccentColor))
                        .frame(width: geometry.size.width * (configuration.fractionCompleted ?? 0))
                }
            }
            .clipShape(.capsule)
            .frame(height: 6)
    }
}
