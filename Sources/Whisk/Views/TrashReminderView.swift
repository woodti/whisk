import SwiftUI
import WhiskCore

/// 「清空废纸篓？」小窗，系统的废纸篓图标加标准的液态玻璃按钮
struct TrashReminderView: View {
    var controller: TrashReminderController

    var body: some View {
        HStack(alignment: .top, spacing: 14) {
            Button { controller.openTrash() } label: {
                Image(nsImage: NSImage(named: isDone ? NSImage.trashEmptyName : NSImage.trashFullName) ?? NSImage())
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
        case .emptying:
            ProgressView().controlSize(.small)
        case .done:
            EmptyView()
        }
    }

    private var isDone: Bool {
        if case .done = controller.phase { true } else { false }
    }

    private var title: String {
        switch controller.phase {
        case .asking: "清空废纸篓？"
        case .emptying: "正在清空…"
        case .done(_, let failed): failed == 0 ? "废纸篓已清空" : "有 \(failed) 项没能删掉"
        }
    }

    private var detail: String {
        switch controller.phase {
        case .asking, .emptying: "废纸篓里有 \(ByteFormat.string(controller.snapshot.size))，清空后无法恢复。"
        case .done(let freed, _): "释放了 \(ByteFormat.string(freed))"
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
