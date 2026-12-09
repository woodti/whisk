import AppKit
import Foundation

// 生成 macOS 26 的分层图标 Resources/AppIcon.icon（Icon Composer 格式）：
// 背景用系统蓝的自动渐变，前景是一层白色 sparkles 符号。
// 玻璃高光、阴影、深色/着色/透明外观都交给系统渲染，这里不画。
// build-app.sh 再用 actool 把它编译成 Assets.car 和兼容旧系统的 AppIcon.icns。
let outIcon = CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "Resources/AppIcon.icon"

let canvas = 1024
let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: canvas, pixelsHigh: canvas, bitsPerSample: 8,
                           samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                           bytesPerRow: 0, bitsPerPixel: 0)!
NSGraphicsContext.saveGraphicsState()
NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
let s = CGFloat(canvas)
let config = NSImage.SymbolConfiguration(pointSize: s * 0.46, weight: .medium)
    .applying(.init(paletteColors: [.white]))
if let symbol = NSImage(systemSymbolName: "sparkles", accessibilityDescription: nil)?.withSymbolConfiguration(config) {
    let size = symbol.size
    symbol.draw(in: CGRect(x: (s - size.width) / 2, y: (s - size.height) / 2, width: size.width, height: size.height))
}
NSGraphicsContext.restoreGraphicsState()

let json = """
{
  "fill" : {
    "automatic-gradient" : "extended-srgb:0.00000,0.53333,1.00000,1.00000"
  },
  "groups" : [
    {
      "layers" : [
        {
          "image-name" : "sparkles.png",
          "name" : "sparkles"
        }
      ],
      "shadow" : {
        "kind" : "neutral",
        "opacity" : 0.5
      },
      "translucency" : {
        "enabled" : true,
        "value" : 0.4
      }
    }
  ],
  "supported-platforms" : {
    "squares" : "shared"
  }
}

"""

let fm = FileManager.default
let root = URL(fileURLWithPath: outIcon)
try? fm.removeItem(at: root)
try fm.createDirectory(at: root.appendingPathComponent("Assets"), withIntermediateDirectories: true)
try rep.representation(using: .png, properties: [:])!.write(to: root.appendingPathComponent("Assets/sparkles.png"))
try json.write(to: root.appendingPathComponent("icon.json"), atomically: true, encoding: .utf8)
print("icon: \(outIcon)")
