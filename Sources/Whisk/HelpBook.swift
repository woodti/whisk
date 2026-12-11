import AppKit
import SwiftUI

/// 使用手册在官网上：https://woodui.com/whisk/docs/。
/// 文章的 slug 和官网 whisk-site/src/data/docs.ts 一一对应，改名要两边一起改。
enum HelpBook {
    static let base = URL(string: "https://woodui.com/whisk/docs/")!
    static let issues = URL(string: "https://github.com/woodti/whisk/issues")!
    static let website = URL(string: "https://woodui.com/whisk/")!

    static func url(_ slug: String? = nil) -> URL {
        guard let slug, slug != "welcome" else { return base }
        return base.appending(path: slug + "/", directoryHint: .isDirectory)
    }

    static func open(_ slug: String? = nil) {
        NSWorkspace.shared.open(url(slug))
    }
}

extension Pane {
    /// 这一页对应的使用手册文章
    var helpSlug: String {
        switch self {
        case .smartScan: "smart-scan"
        case .uninstaller: "uninstall"
        case .largeFiles: "large-files"
        case .projects: "projects"
        case .spaceLens: "space-lens"
        case .schedules: "schedules"
        case .history: "clean-and-undo"
        }
    }
}

/// 「帮助」菜单：使用手册（⌘?）、当前页面的帮助、反馈问题。
struct HelpCommands: Commands {
    let model: AppModel

    var body: some Commands {
        CommandGroup(replacing: .help) {
            Button("轻扫清理使用手册") { HelpBook.open() }
                .keyboardShortcut("?", modifiers: .command)
            // 标题不读 model.pane，避免切页时整个菜单重建；点的时候再取当前页
            Button("当前页面的帮助") { HelpBook.open(model.pane.helpSlug) }
            Button("键盘快捷键") { HelpBook.open("shortcuts") }
            Divider()
            Button("轻扫清理官网") { NSWorkspace.shared.open(HelpBook.website) }
            Button("反馈问题…") { NSWorkspace.shared.open(HelpBook.issues) }
        }
    }
}

/// 表单、弹窗右下角的「?」按钮，和系统应用一样
struct HelpButton: View {
    let slug: String
    var body: some View {
        HelpLink { HelpBook.open(slug) }
    }
}
