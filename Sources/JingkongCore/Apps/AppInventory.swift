import CoreServices
import Foundation

public struct InstalledApp: Codable, Sendable, Identifiable, Hashable {
    public var path: String
    public var name: String
    public var bundleID: String
    public var version: String?
    public var size: Int64
    public var lastUsed: Date?
    /// App Store 安装的应用（带收据）
    public var fromAppStore: Bool

    public var id: String { path }
}

/// 列出已安装应用。只看 /Applications 和 ~/Applications，系统自带应用不列出。
public struct AppInventory: Sendable {
    public var roots: [String]

    public init(home: URL = FileManager.default.homeDirectoryForCurrentUser) {
        roots = ["/Applications", "/Applications/Utilities", home.path + "/Applications"]
    }

    public init(roots: [String]) {
        self.roots = roots
    }

    /// 只读取信息，不算大小（快）
    public func list() -> [InstalledApp] {
        let fm = FileManager.default
        var apps: [InstalledApp] = []
        var seen = Set<String>()
        for root in roots {
            guard let names = try? fm.contentsOfDirectory(atPath: root) else { continue }
            for name in names where name.hasSuffix(".app") {
                let path = root + "/" + name
                guard seen.insert(path).inserted, let app = Self.read(path: path) else { continue }
                if app.bundleID.hasPrefix("com.apple.") { continue }
                apps.append(app)
            }
        }
        return apps.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    public static func read(path: String) -> InstalledApp? {
        let plistURL = URL(fileURLWithPath: path + "/Contents/Info.plist")
        guard let data = try? Data(contentsOf: plistURL),
              let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
              let bundleID = plist["CFBundleIdentifier"] as? String
        else { return nil }
        let fileName = ((path as NSString).lastPathComponent as NSString).deletingPathExtension
        let display = (plist["CFBundleDisplayName"] as? String) ?? (plist["CFBundleName"] as? String)
        let name = fileName.isEmpty ? (display ?? bundleID) : fileName
        var lastUsed: Date?
        if let item = MDItemCreate(nil, path as CFString),
           let date = MDItemCopyAttribute(item, kMDItemLastUsedDate) as? Date {
            lastUsed = date
        }
        return InstalledApp(
            path: path, name: name, bundleID: bundleID,
            version: plist["CFBundleShortVersionString"] as? String,
            size: 0, lastUsed: lastUsed,
            fromAppStore: FileManager.default.fileExists(atPath: path + "/Contents/_MASReceipt/receipt"))
    }

    public func listWithSizes() async -> [InstalledApp] {
        var apps = list()
        let sizes = await DiskUsage.allocatedSizes(ofPaths: apps.map(\.path))
        for i in apps.indices { apps[i].size = sizes[apps[i].path] ?? 0 }
        return apps
    }
}

/// 找应用在 ~/Library 里留下的文件（参考 AppCleaner / Pearcleaner 的做法）。
public struct LeftoverFinder: Sendable {
    public var home: URL

    public init(home: URL = FileManager.default.homeDirectoryForCurrentUser) {
        self.home = home
    }

    static let searchDirectories = [
        "Library/Application Support", "Library/Caches", "Library/Preferences", "Library/Preferences/ByHost",
        "Library/Containers", "Library/Group Containers", "Library/Logs", "Library/Saved Application State",
        "Library/HTTPStorages", "Library/WebKit", "Library/LaunchAgents", "Library/Application Scripts",
        "Library/Cookies", "Library/Logs/DiagnosticReports",
    ]

    /// 名字是否属于这个应用
    public static func matches(_ entryName: String, bundleID: String, appName: String) -> Bool {
        let entry = entryName.lowercased()
        let bid = bundleID.lowercased()
        let stem = Self.stem(entry)
        if stem == bid || stem.hasPrefix(bid + ".") { return true }
        // Group Containers: TEAMID.com.foo.bar 或 group.com.foo.bar
        if entry.hasSuffix("." + bid) || entry.contains("." + bid + ".") { return true }
        let name = appName.lowercased()
        if name.count >= 3, stem == name { return true }
        // 崩溃报告：AppName_2026-01-01-...ips
        if name.count >= 3, entry.hasPrefix(name + "_"), entry.hasSuffix(".ips") || entry.hasSuffix(".crash") { return true }
        return false
    }

    /// 去掉 .plist / .savedState / .binarycookies 等后缀
    static func stem(_ name: String) -> String {
        for suffix in [".plist", ".savedstate", ".binarycookies", ".lockfile"] where name.hasSuffix(suffix) {
            return String(name.dropLast(suffix.count))
        }
        return name
    }

    public func leftovers(for app: InstalledApp) async -> [CleanItem] {
        let fm = FileManager.default
        var paths: [String] = []
        for dir in Self.searchDirectories {
            let base = home.path + "/" + dir
            guard let names = try? fm.contentsOfDirectory(atPath: base) else { continue }
            for name in names where Self.matches(name, bundleID: app.bundleID, appName: app.name) {
                paths.append(base + "/" + name)
            }
        }
        return await sized(paths, risk: .safe, note: app.name)
    }

    /// 已卸载应用留下的「孤儿」文件。很保守：只看反向域名形式的条目，
    /// 同一开发商（前两段相同）还有应用在的、能被 LaunchServices 找到的，都不算。
    public func orphans(installed: [InstalledApp]) async -> [CleanItem] {
        let fm = FileManager.default
        let installedIDs = installed.map { $0.bundleID.lowercased() }
        let vendors = Set(installedIDs.map(Self.vendor))
        let dirs = ["Library/Containers", "Library/Preferences", "Library/Saved Application State", "Library/Caches",
                    "Library/HTTPStorages", "Library/WebKit", "Library/Application Scripts", "Library/Application Support"]
        var paths: [String] = []
        var cache: [String: Bool] = [:]
        for dir in dirs {
            let base = home.path + "/" + dir
            guard let names = try? fm.contentsOfDirectory(atPath: base) else { continue }
            for name in names {
                let id = Self.stem(name.lowercased())
                guard Self.looksLikeBundleID(id), !id.hasPrefix("com.apple."), !vendors.contains(Self.vendor(id)) else { continue }
                if installedIDs.contains(where: { id.hasPrefix($0) || $0.hasPrefix(id) }) { continue }
                let known = cache[id] ?? Self.isKnownToLaunchServices(id)
                cache[id] = known
                if !known { paths.append(base + "/" + name) }
            }
        }
        return await sized(paths, risk: .caution, note: "找不到对应的应用")
    }

    static func looksLikeBundleID(_ s: String) -> Bool {
        let parts = s.split(separator: ".")
        guard parts.count >= 3, let first = parts.first else { return false }
        return ["com", "org", "net", "io", "app", "dev", "cn", "me", "co", "jp", "de", "uk", "us", "ru", "tv"].contains(String(first))
            && !s.contains(" ")
    }

    static func vendor(_ bundleID: String) -> String {
        bundleID.split(separator: ".").prefix(2).joined(separator: ".")
    }

    static func isKnownToLaunchServices(_ bundleID: String) -> Bool {
        guard let urls = LSCopyApplicationURLsForBundleIdentifier(bundleID as CFString, nil)?.takeRetainedValue() as? [URL] else {
            return false
        }
        return !urls.isEmpty
    }

    private func sized(_ paths: [String], risk: RiskLevel, note: String) async -> [CleanItem] {
        let sizes = await DiskUsage.allocatedSizes(ofPaths: paths)
        let fm = FileManager.default
        return paths.map { p in
            var isDir: ObjCBool = false
            fm.fileExists(atPath: p, isDirectory: &isDir)
            return CleanItem(path: p, size: sizes[p] ?? 0, category: .appLeftover, risk: risk, source: "leftovers",
                             isDirectory: isDir.boolValue, note: note)
        }.sorted { $0.size > $1.size }
    }
}
