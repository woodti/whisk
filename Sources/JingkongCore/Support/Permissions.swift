import Foundation

public enum Permissions {
    /// 能读 ~/Library/Safari 就说明有「完全磁盘访问权限」
    public static func hasFullDiskAccess(home: URL = FileManager.default.homeDirectoryForCurrentUser) -> Bool {
        let probes = ["Library/Safari", "Library/Containers/com.apple.stocks", ".Trash"]
        return probes.contains { (try? FileManager.default.contentsOfDirectory(atPath: home.path + "/" + $0)) != nil }
    }

    public static let fullDiskAccessSettingsURL = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles")!
}
