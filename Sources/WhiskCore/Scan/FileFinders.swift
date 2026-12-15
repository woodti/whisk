import Foundation

/// 大文件查找。
public struct LargeFileFinder: Sendable {
    public var minSize: Int64
    public var roots: [String]
    public var home: URL

    /// 这些目录不进入：系统库、废纸篓、依赖目录、版本库
    static let prunedNames: Set<String> = [
        "Library", ".Trash", "node_modules", ".git", ".build", ".cache", ".npm", ".gradle", ".cargo", "DerivedData",
    ]
    /// 这些「包」整体当作文件对待，不深入（照片图库等不应拆开删）
    static let packageExtensions: Set<String> = ["app", "photoslibrary", "musiclibrary", "tvlibrary", "fcpbundle", "logicx", "imovielibrary"]

    public init(minSize: Int64 = 500_000_000, roots: [String]? = nil, home: URL = UserHome.url) {
        self.minSize = minSize
        self.home = home
        self.roots = roots ?? [home.path]
    }

    public func find(limit: Int = 500) -> [CleanItem] {
        var result: [CleanItem] = []
        let libraryPath = home.path + "/Library"
        DiskUsage.walk(roots: roots, includeFile: { Int64($0.st_blocks) * 512 >= minSize }) { e, _ in
            if Task.isCancelled { return .stop }
            if e.isDirectory {
                if roots.contains(e.path) { return .next }
                if e.path == libraryPath || Self.prunedNames.contains(e.name) { return .skip }
                if Self.packageExtensions.contains((e.name as NSString).pathExtension.lowercased()) { return .skip }
                return .next
            }
            if e.size >= minSize {
                result.append(CleanItem(path: e.path, size: e.size, category: .largeFile, risk: .caution,
                                        source: "large-files", isDirectory: false, modified: e.modified))
            }
            return .next
        }
        return Array(result.sorted { $0.size > $1.size }.prefix(limit))
    }
}

/// 开发项目里可重新生成的目录（node_modules、.build、target…），类似 npkill。
public struct ProjectArtifactFinder: Sendable {
    public struct Kind: Sendable {
        public var directory: String
        /// 父目录里存在任意一个标记文件，才算项目产物，避免误判
        public var markers: [String]
        public var title: String
    }

    public static let kinds: [Kind] = [
        Kind(directory: "node_modules", markers: ["package.json"], title: "Node.js 依赖"),
        Kind(directory: ".build", markers: ["Package.swift"], title: "SwiftPM 构建"),
        Kind(directory: "target", markers: ["Cargo.toml", "pom.xml"], title: "Rust/Maven 构建"),
        Kind(directory: "build", markers: ["build.gradle", "build.gradle.kts", "CMakeLists.txt"], title: "Gradle/CMake 构建"),
        Kind(directory: "Pods", markers: ["Podfile"], title: "CocoaPods 依赖"),
        Kind(directory: ".venv", markers: ["pyproject.toml", "requirements.txt", "setup.py", "uv.lock"], title: "Python 虚拟环境"),
        Kind(directory: "venv", markers: ["pyproject.toml", "requirements.txt", "setup.py"], title: "Python 虚拟环境"),
        Kind(directory: ".next", markers: ["next.config.js", "next.config.mjs", "next.config.ts"], title: "Next.js 构建"),
        Kind(directory: ".nuxt", markers: ["nuxt.config.ts", "nuxt.config.js"], title: "Nuxt 构建"),
        Kind(directory: ".dart_tool", markers: ["pubspec.yaml"], title: "Dart/Flutter 工具缓存"),
        Kind(directory: ".gradle", markers: ["settings.gradle", "settings.gradle.kts", "build.gradle"], title: "Gradle 项目缓存"),
    ]

    public var roots: [String]
    public var home: URL
    public var maxDepth: Int

    public init(roots: [String]? = nil, home: URL = UserHome.url, maxDepth: Int = 8) {
        self.home = home
        self.roots = roots ?? [home.path]
        self.maxDepth = maxDepth
    }

    public func find(now: Date = .now) async -> [CleanItem] {
        let fm = FileManager.default
        let names = Dictionary(grouping: Self.kinds, by: \.directory)
        let pruned: Set<String> = [home.path + "/Library", home.path + "/.Trash", home.path + "/Applications"]
        var found: [(path: String, title: String, projectModified: Date?)] = []

        for root in roots {
            let baseDepth = root.split(separator: "/").count
            DiskUsage.walk(roots: [root], includeFile: { _ in false }) { e, _ in
                if Task.isCancelled { return .stop }
                guard e.isDirectory else { return .next }
                if e.path == root { return .next }
                if pruned.contains(e.path) { return .skip }
                if e.path.split(separator: "/").count - baseDepth > maxDepth { return .skip }
                if let kinds = names[e.name] {
                    if let kind = kinds.first(where: { k in k.markers.contains { fm.fileExists(atPath: e.parentPath + "/" + $0) } }) {
                        let modified = kind.markers.compactMap {
                            (try? fm.attributesOfItem(atPath: e.parentPath + "/" + $0))?[.modificationDate] as? Date
                        }.max()
                        found.append((e.path, kind.title, modified))
                        return .skip
                    }
                }
                // 其他隐藏目录和应用包不深入
                if e.name.hasPrefix(".") || e.name.hasSuffix(".app") { return .skip }
                return .next
            }
        }

        let sizes = await DiskUsage.allocatedSizes(ofPaths: found.map(\.path))
        return found.compactMap { f in
            guard let size = sizes[f.path], size > 0 else { return nil }
            let idleDays = f.projectModified.map { Int(now.timeIntervalSince($0) / 86400) }
            let note = idleDays.map { "\(f.title) · 项目 \($0) 天未改动" } ?? f.title
            return CleanItem(path: f.path, size: size, category: .projectArtifact,
                             risk: (idleDays ?? 0) >= 30 ? .safe : .caution,
                             source: "project-artifacts", isDirectory: true, modified: f.projectModified, note: note)
        }.sorted { $0.size > $1.size }
    }
}

/// 空间透镜：逐层查看目录占用。
public struct DiskNode: Sendable, Identifiable, Hashable {
    public var path: String
    public var name: String
    public var size: Int64
    public var isDirectory: Bool
    public var id: String { path }
}

public enum SpaceLens {
    public static func children(of path: String) async -> [DiskNode] {
        let fm = FileManager.default
        guard let names = try? fm.contentsOfDirectory(atPath: path) else { return [] }
        let base = path == "/" ? "" : path
        var dirs: [String: Bool] = [:]
        var paths: [String] = []
        for name in names {
            let p = base + "/" + name
            guard let attrs = try? fm.attributesOfItem(atPath: p),
                  let type = attrs[.type] as? FileAttributeType, type != .typeSymbolicLink else { continue }
            dirs[p] = type == .typeDirectory
            paths.append(p)
        }
        let sizes = await DiskUsage.allocatedSizes(ofPaths: paths, splitLarge: true)
        return paths.map {
            DiskNode(path: $0, name: ($0 as NSString).lastPathComponent, size: sizes[$0] ?? 0, isDirectory: dirs[$0] ?? false)
        }.sorted { $0.size > $1.size }
    }
}
