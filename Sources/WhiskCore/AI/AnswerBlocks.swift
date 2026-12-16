import Foundation

/// 把 AI 的回答拆成普通文字和代码块，界面分开显示，多行命令不会挤在一起。
public enum AnswerBlock: Equatable, Sendable {
    case text(String)
    case code(String)

    /// 流式输出时代码块可能还没写完，没有结尾的 ``` 也按代码处理。
    public static func parse(_ answer: String) -> [AnswerBlock] {
        var blocks: [AnswerBlock] = []
        var lines: [String] = []
        var inCode = false

        func flush() {
            let body = lines.joined(separator: "\n").trimmingCharacters(in: inCode ? .newlines : .whitespacesAndNewlines)
            if !body.isEmpty { blocks.append(inCode ? .code(body) : .text(body)) }
            lines = []
        }

        for line in answer.components(separatedBy: "\n") {
            if line.trimmingCharacters(in: .whitespaces).hasPrefix("```") {
                flush()
                inCode.toggle()
            } else {
                lines.append(line)
            }
        }
        flush()
        return blocks
    }
}
