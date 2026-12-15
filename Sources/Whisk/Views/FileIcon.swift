import AppKit
import SwiftUI

/// 文件图标。`NSWorkspace.icon(forFile:)` 要读盘、解码，放在主线程会让列表掉帧，
/// 返回的 NSImage 还带着全部尺寸。这里在后台画成刚好够用的小图，只缓存有限张。
struct FileIcon: View {
    var path: String
    var isDirectory: Bool
    var size: CGFloat = 20

    @Environment(\.displayScale) private var displayScale
    @State private var loaded: (key: String, image: CGImage)?

    var body: some View {
        let key = IconStore.key(path: path, isDirectory: isDirectory, pixels: pixels)
        let image = IconStore.cached(key) ?? (loaded?.key == key ? loaded?.image : nil)
        Group {
            if let image {
                Image(decorative: image, scale: displayScale).resizable()
            } else {
                Color.clear
            }
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
        .task(id: key) {
            guard IconStore.cached(key) == nil else { return }
            if let image = await IconStore.shared.load(key, path: path, pixels: pixels) { loaded = (key, image) }
        }
    }

    private var pixels: Int { Int((size * displayScale).rounded(.up)) }
}

/// 一次只画一张，滚走的行直接取消，快速滚动时不会堆积。
actor IconStore {
    static let shared = IconStore()

    private final class Box: Sendable {
        let image: CGImage
        init(_ image: CGImage) { self.image = image }
    }

    /// NSCache 本身线程安全；总量上限 4 MB，系统内存紧张时会自动清空
    private nonisolated(unsafe) static let cache: NSCache<NSString, Box> = {
        let c = NSCache<NSString, Box>()
        c.totalCostLimit = 4 * 1024 * 1024
        return c
    }()

    /// 普通文件按扩展名共用一张图标；文件夹、应用和没有扩展名的文件可能有自己的图标，按路径区分
    static func key(path: String, isDirectory: Bool, pixels: Int) -> String {
        let ext = (path as NSString).pathExtension.lowercased()
        return isDirectory || ext.isEmpty ? "\(pixels)|\(path)" : "\(pixels)|.\(ext)"
    }

    static func cached(_ key: String) -> CGImage? { cache.object(forKey: key as NSString)?.image }

    func load(_ key: String, path: String, pixels: Int) -> CGImage? {
        if let hit = Self.cached(key) { return hit }
        guard !Task.isCancelled, let image = Self.render(path: path, pixels: pixels) else { return nil }
        Self.cache.setObject(Box(image), forKey: key as NSString, cost: image.bytesPerRow * image.height)
        return image
    }

    private static func render(path: String, pixels: Int) -> CGImage? {
        autoreleasepool {
            guard let context = CGContext(
                data: nil, width: pixels, height: pixels, bitsPerComponent: 8, bytesPerRow: 0,
                space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ) else { return nil }
            context.interpolationQuality = .high
            let icon = NSWorkspace.shared.icon(forFile: path)
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
            icon.draw(in: NSRect(x: 0, y: 0, width: pixels, height: pixels))
            NSGraphicsContext.restoreGraphicsState()
            return context.makeImage()
        }
    }
}
