import Foundation

/// 删除前的最后一道闸：无论规则、AI 还是 CLI 传来的路径，都要过这里。
public struct SafetyPolicy: Sendable {
    public var home: URL
    public var excludedPaths: [String]

    public init(home: URL = FileManager.default.homeDirectoryForCurrentUser, excludedPaths: [String] = []) {
        self.home = home
        self.excludedPaths = excludedPaths
    }

    public enum Violation: Error, Equatable, CustomStringConvertible {
        case notAbsolute
        case outsideAllowedArea
        case protectedPath(String)
        case userExcluded
        case missing

        public var description: String {
            switch self {
            case .notAbsolute: "不是绝对路径"
            case .outsideAllowedArea: "不在可清理范围内（只允许个人目录和应用程序文件夹里的 .app）"
            case .protectedPath(let p): "受保护的路径：\(p)"
            case .userExcluded: "在白名单中"
            case .missing: "文件不存在"
            }
        }
    }

    /// 个人目录下绝不能整体删除的目录
    var protectedDirectories: [String] {
        let h = home.path
        return [
            "Desktop", "Documents", "Downloads", "Movies", "Music", "Pictures", "Public", "Applications",
            "Library", "Library/Caches", "Library/Logs", "Library/Application Support", "Library/Preferences",
            "Library/Containers", "Library/Group Containers", "Library/Developer", "Library/Developer/Xcode",
            "Library/Mobile Documents", "Library/CloudStorage", ".Trash", ".ssh", ".config", ".cache",
        ].map { h + "/" + $0 }
    }

    /// 个人目录下连内部也不能碰的位置
    var protectedTrees: [String] {
        let h = home.path
        return [
            "Library/Keychains", "Library/Mobile Documents", "Library/CloudStorage", "Library/Mail", "Library/Messages",
            "Library/Accounts", "Library/Cookies", "Library/Calendars", "Library/Safari", ".ssh", ".gnupg",
        ].map { h + "/" + $0 }
    }

    public func check(_ path: String, mustExist: Bool = true) throws(Violation) {
        guard path.hasPrefix("/") else { throw .notAbsolute }
        if path.split(separator: "/").contains("..") { throw .notAbsolute }

        if excludedPaths.contains(where: { PathTools.isSameOrInside(path, PathTools.expand($0, home: home)) }) {
            throw .userExcluded
        }

        let h = home.path
        let isAppBundle = path.hasSuffix(".app")
            && (["/Applications", h + "/Applications"].contains((path as NSString).deletingLastPathComponent)
                || (path as NSString).deletingLastPathComponent.hasPrefix("/Applications/"))
        if isAppBundle {
            if path.hasPrefix("/System/") { throw .protectedPath(path) }
        } else {
            guard PathTools.isSameOrInside(path, h), path != h else { throw .outsideAllowedArea }
            if protectedDirectories.contains(path) { throw .protectedPath(PathTools.abbreviate(path, home: home)) }
            if let tree = protectedTrees.first(where: { PathTools.isSameOrInside(path, $0) }) {
                throw .protectedPath(PathTools.abbreviate(tree, home: home))
            }
            if path.contains(".photoslibrary") { throw .protectedPath("照片图库") }
        }

        if mustExist {
            var st = stat()
            guard lstat(path, &st) == 0 else { throw .missing }
        }
    }
}
