import Foundation

/// 下载文件夹里能看出「已经没用」的东西。
struct DownloadsFinder: Sendable {
    var home: URL
    var now: Date
    static let installerExtensions: Set<String> = ["dmg", "pkg", "mpkg", "xip"]

    func find() async -> [CleanItem] {
        let fm = FileManager.default
        let base = home.path + "/Downloads"
        guard let names = try? fm.contentsOfDirectory(atPath: base) else { return [] }
        let all = Set(names)
        var found: [(path: String, note: String, risk: RiskLevel, source: String)] = []
        for name in names where !name.hasPrefix(".") {
            let path = base + "/" + name
            guard let attrs = try? fm.attributesOfItem(atPath: path), let modified = attrs[.modificationDate] as? Date,
                  now.timeIntervalSince(modified) > 3 * 86400 else { continue }
            let ext = (name as NSString).pathExtension.lowercased()
            let stem = (name as NSString).deletingPathExtension
            if let original = Self.originalName(of: name), all.contains(original), attrs[.type] as? FileAttributeType == .typeRegular,
               (try? fm.attributesOfItem(atPath: base + "/" + original))?[.size] as? Int == attrs[.size] as? Int,
               fm.contentsEqual(atPath: path, andPath: base + "/" + original) {
                found.append((path, "和「\(original)」内容完全一样", .safe, "downloads.duplicate"))
            } else if ext == "zip", all.contains(stem) {
                found.append((path, "已经解压成「\(stem)」", .caution, "downloads.archive"))
            } else if ext == "app", stem.localizedCaseInsensitiveContains("install") {
                found.append((path, "安装程序，装完就没用了", .caution, "downloads.installer-app"))
            }
        }
        let sizes = await DiskUsage.allocatedSizes(ofPaths: found.map(\.path))
        return found.compactMap { f in
            guard let size = sizes[f.path], size > 0 else { return nil }
            var isDir: ObjCBool = false
            fm.fileExists(atPath: f.path, isDirectory: &isDir)
            return CleanItem(path: f.path, size: size, category: .installers, risk: f.risk, source: f.source,
                             isDirectory: isDir.boolValue, note: f.note)
        }
    }

    /// 「报告 (1).pdf」→「报告.pdf」
    static func originalName(of name: String) -> String? {
        let ext = (name as NSString).pathExtension
        let stem = (name as NSString).deletingPathExtension
        guard let r = stem.range(of: #" ?\(\d+\)$"#, options: .regularExpression) else { return nil }
        let original = String(stem[..<r.lowerBound])
        return original.isEmpty ? nil : (ext.isEmpty ? original : original + "." + ext)
    }

    /// 安装包对应的应用是不是已经装好了
    static func installedApp(for installer: String, in apps: [InstalledApp]) -> InstalledApp? {
        let file = RunningApp.normalize((installer as NSString).deletingPathExtension)
        return apps.filter {
            let name = RunningApp.normalize($0.name)
            return name.count >= 4 && file.hasPrefix(name)
        }.max { $0.name.count < $1.name.count }
    }
}
