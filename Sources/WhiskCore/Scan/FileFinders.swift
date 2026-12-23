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

    public func find(limit: Int = 500) async -> [CleanItem] {
        let visitor = Visitor(minSize: minSize)
        let result = await TreeWalker.walk(roots: roots, visitor: visitor).flatMap(\.items)
        return Array(result.sorted { ($0.size, $1.path) > ($1.size, $0.path) }.prefix(limit))
    }

    private struct Visitor: TreeVisitor {
        let minSize: Int64
        var items: [CleanItem] = []

        mutating func visit(_ entry: TreeEntry, in directory: TreeDirectory) -> Bool {
            if entry.isDirectory {
                let name = entry.name
                return !LargeFileFinder.prunedNames.contains(name)
                    && !LargeFileFinder.packageExtensions.contains((name as NSString).pathExtension.lowercased())
            }
            if entry.size >= minSize {
                items.append(CleanItem(path: directory.path(of: entry), size: entry.size, category: .largeFile, risk: .caution,
                                       source: "large-files", isDirectory: false,
                                       modified: Date(timeIntervalSince1970: TimeInterval(entry.modified))))
            }
            return false
        }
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
        let visitor = Visitor(maxDepth: maxDepth, pruned: [home.path + "/Library", home.path + "/.Trash", home.path + "/Applications"])
        let found = await TreeWalker.walk(roots: roots, visitor: visitor).flatMap(\.found)

        let sizes = await DiskUsage.allocatedSizes(ofPaths: found.map(\.path))
        return found.compactMap { f in
            guard let size = sizes[f.path], size > 0 else { return nil }
            let idleDays = f.projectModified.map { Int(now.timeIntervalSince($0) / 86400) }
            let note = idleDays.map { $0 <= 0 ? "\(f.title) · 今天动过" : "\(f.title) · \($0) 天没动过" } ?? f.title
            return CleanItem(path: f.path, size: size, category: .projectArtifact,
                             risk: (idleDays ?? 0) >= 30 ? .safe : .caution,
                             source: "project-artifacts", isDirectory: true, modified: f.projectModified, note: note)
        }.sorted { $0.size > $1.size }
    }

    private struct Visitor: TreeVisitor {
        static let names = Dictionary(grouping: ProjectArtifactFinder.kinds, by: \.directory)
        let maxDepth: Int
        let pruned: Set<String>
        var found: [(path: String, title: String, projectModified: Date?)] = []

        init(maxDepth: Int, pruned: Set<String>) {
            self.maxDepth = maxDepth
            self.pruned = pruned
        }

        /// 项目最近一次有动静：改过配置、重新构建过，或者提交过代码。
        /// 只看 package.json 这类文件不够，天天写代码的项目可能几个月都不改它
        static func lastTouched(project: String, artifact: String, markers: [String]) -> Date? {
            func modified(_ path: String) -> Date? {
                (try? FileManager.default.attributesOfItem(atPath: path))?[.modificationDate] as? Date
            }
            var dates = (markers.map { project + "/" + $0 } + [project, artifact, project + "/Sources", project + "/src"]).compactMap(modified)
            var folder = project
            for _ in 0..<4 {
                if let index = modified(folder + "/.git/index") {
                    dates += [index] + [modified(folder + "/.git/logs/HEAD")].compactMap { $0 }
                    break
                }
                folder = (folder as NSString).deletingLastPathComponent
            }
            return dates.max()
        }

        mutating func visit(_ entry: TreeEntry, in directory: TreeDirectory) -> Bool {
            guard entry.isDirectory, directory.depth < maxDepth else { return false }
            let name = entry.name
            let path = directory.path(of: entry)
            if pruned.contains(path) { return false }
            if let kinds = Self.names[name] {
                let fm = FileManager.default
                if let kind = kinds.first(where: { k in k.markers.contains { fm.fileExists(atPath: directory.path + "/" + $0) } }) {
                    found.append((path, kind.title, Self.lastTouched(project: directory.path, artifact: path, markers: kind.markers)))
                    return false
                }
            }
            // 其他隐藏目录和应用包不深入
            return !name.hasPrefix(".") && !name.hasSuffix(".app")
        }
    }
}
