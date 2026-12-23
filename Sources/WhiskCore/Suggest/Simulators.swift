import Foundation

/// iOS 模拟器：每台设备的数据，和每个系统版本的镜像。
/// 两者都交给 Xcode 自带的 simctl 清理，直接删文件会让 Xcode 的设备列表出错。
struct SimulatorFinder: Sendable {
    static let deviceSource = "simulator.device"
    static let runtimeSource = "simulator.runtime"

    var home: URL
    var now: Date
    var control: SimulatorControl? = .system
    var minSize: Int64 = 200_000_000

    struct Device {
        var path: String, udid: String, name: String, runtime: String, booted: Bool, lastUsed: Date
    }

    func find() async -> [CleanItem] {
        let devices = devices()
        let sizes = await DiskUsage.allocatedSizes(ofPaths: devices.map(\.path))
        var items = devices.compactMap { d -> CleanItem? in
            guard !d.booted, let size = sizes[d.path], size >= minSize else { return nil }
            var item = CleanItem(path: d.path, size: size, category: .simulator, risk: .caution, source: Self.deviceSource,
                                 isDirectory: true, modified: d.lastUsed, requiresPermanentDelete: true,
                                 note: "\(Self.idleText(d.lastUsed, now: now))，清空后设备还在，装过的测试应用和数据会没有")
            item.title = "\(d.name)（\(Self.version(d.runtime))）"
            item.reference = d.udid
            return item
        }
        items += runtimes(devices: devices)
        return items
    }

    func devices() -> [Device] {
        let root = home.path + "/Library/Developer/CoreSimulator/Devices"
        return ((try? FileManager.default.contentsOfDirectory(atPath: root)) ?? []).compactMap { udid in
            guard UUID(uuidString: udid) != nil else { return nil }
            let plist = "\(root)/\(udid)/device.plist"
            guard let data = FileManager.default.contents(atPath: plist),
                  let info = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
                  let name = info["name"] as? String, let runtime = info["runtime"] as? String else { return nil }
            // 开机、关机都会改写 device.plist，它的修改时间就是最近一次使用
            let used = (try? FileManager.default.attributesOfItem(atPath: plist))?[.modificationDate] as? Date
            return Device(path: "\(root)/\(udid)", udid: udid, name: name, runtime: runtime,
                          booted: (info["state"] as? Int ?? 1) != 1, lastUsed: used ?? now)
        }
    }

    struct Runtime: Decodable {
        var identifier: String
        var runtimeIdentifier: String?
        var version: String?
        var path: String?
        var sizeBytes: Int64?
        var deletable: Bool?
        var lastUsedAt: Date?
    }

    private func runtimes(devices: [Device]) -> [CleanItem] {
        guard let list = control?.runtimes() else { return [] }
        return Self.runtimeItems(list, devices: devices, now: now)
    }

    /// 最新的系统版本不列出来：那是马上会用到的
    static func runtimeItems(_ list: [Runtime], devices: [Device], now: Date) -> [CleanItem] {
        // 同一份文件可能登记了好几次，占的空间只有一份
        let images = Dictionary(grouping: list.filter { $0.deletable == true && $0.path != nil }, by: { $0.path! })
        func platform(_ r: Runtime) -> String { version(r.runtimeIdentifier ?? "").split(separator: " ").first.map(String.init) ?? "" }
        var newest: [String: String] = [:]
        for r in list {
            let v = r.version ?? "0", p = platform(r)
            if newest[p].map({ $0.compare(v, options: .numeric) == .orderedAscending }) ?? true { newest[p] = v }
        }
        return images.compactMap { path, copies in
            guard let r = copies.first, let id = r.runtimeIdentifier, let v = r.version, newest[platform(r)] != v,
                  let size = copies.compactMap(\.sizeBytes).max(), size > 0 else { return nil }
            let inUse = devices.contains { $0.runtime == id && $0.booted }
            guard !inUse else { return nil }
            let used = (copies.compactMap(\.lastUsedAt) + devices.filter { $0.runtime == id }.map(\.lastUsed)).max()
            var item = CleanItem(path: path, size: size, category: .simulator, risk: .caution, source: runtimeSource,
                                 isDirectory: true, modified: used, requiresPermanentDelete: true,
                                 note: (used.map { idleText($0, now: now) } ?? "没有使用记录") + "，以后要用可以在 Xcode 里重新下载")
            item.title = "\(platform(r)) \(v) 模拟器系统"
            item.reference = copies.map(\.identifier).joined(separator: ",")
            return item
        }
    }

    /// com.apple.CoreSimulator.SimRuntime.iOS-27-0 → iOS 27.0
    static func version(_ runtime: String) -> String {
        let last = runtime.split(separator: ".").last.map(String.init) ?? runtime
        let parts = last.split(separator: "-")
        guard parts.count > 1 else { return last }
        return parts[0] + " " + parts.dropFirst().joined(separator: ".")
    }

    static func idleText(_ date: Date, now: Date) -> String {
        let days = max(0, Int(now.timeIntervalSince(date) / 86400))
        return days == 0 ? "今天用过" : "\(days) 天没用过"
    }
}

/// 调用 Xcode 自带的 simctl。没装 Xcode 时为 nil，不会弹出安装提示。
public struct SimulatorControl: Sendable {
    var simctl: String

    static var system: SimulatorControl? {
        // 演示目录里不碰真实的模拟器
        guard UserHome.override == nil else { return nil }
        let link = "/var/db/xcode_select_link"
        let developer = (try? FileManager.default.destinationOfSymbolicLink(atPath: link)) ?? "/Applications/Xcode.app/Contents/Developer"
        let path = developer + "/usr/bin/simctl"
        return FileManager.default.isExecutableFile(atPath: path) ? SimulatorControl(simctl: path) : nil
    }

    struct Failure: LocalizedError {
        var message: String
        var errorDescription: String? { message }
    }

    func runtimes() -> [SimulatorFinder.Runtime] {
        guard let data = try? run(["runtime", "list", "-j"], timeout: 10) else { return [] }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return (try? decoder.decode([String: SimulatorFinder.Runtime].self, from: data)).map { Array($0.values) } ?? []
    }

    static func remove(_ item: CleanItem) throws {
        guard let ids = item.reference?.split(separator: ",").map(String.init), !ids.isEmpty,
              ids.allSatisfy({ UUID(uuidString: $0) != nil }) else { throw Failure(message: "认不出这台模拟器") }
        if UserHome.override != nil, item.source == SimulatorFinder.deviceSource {
            try FileManager.default.removeItem(atPath: item.path + "/data")
            return
        }
        guard let control = system else { throw Failure(message: "没有找到 Xcode 的模拟器工具") }
        for id in ids {
            _ = try control.run(item.source == SimulatorFinder.runtimeSource ? ["runtime", "delete", id] : ["erase", id], timeout: 120)
        }
    }

    @discardableResult
    func run(_ arguments: [String], timeout: TimeInterval) throws -> Data {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: simctl)
        process.arguments = arguments
        let out = Pipe(), err = Pipe()
        process.standardOutput = out
        process.standardError = err
        try process.run()
        // 模拟器服务偶尔没有反应，不能让扫描一直等着
        let pid = process.processIdentifier
        let watchdog = DispatchWorkItem { kill(pid, SIGTERM) }
        DispatchQueue.global().asyncAfter(deadline: .now() + timeout, execute: watchdog)
        let data = out.fileHandleForReading.readDataToEndOfFile()
        let message = String(decoding: err.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        process.waitUntilExit()
        watchdog.cancel()
        guard process.terminationStatus == 0 else {
            let line = message.split(separator: "\n").last.map(String.init)
            throw Failure(message: line ?? "模拟器工具没有完成")
        }
        return data
    }
}
