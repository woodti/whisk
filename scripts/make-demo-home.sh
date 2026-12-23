#!/bin/zsh
# 生成一个虚构的个人目录，用来截图、录屏和手动测试，不碰真实数据。
#
#   ./scripts/make-demo-home.sh /path/to/demo-home
#   WHISK_HOME=/path/to/demo-home dist/Whisk.app/Contents/MacOS/Whisk
#
# 文件用 APFS 克隆生成，看起来有几十 GB，实际只占约 1.6 GB。
set -euo pipefail

DEMO=${1:?用法: make-demo-home.sh <目录>}
[[ -e "$DEMO" ]] && { echo "目录已存在：$DEMO（先删掉再生成）"; exit 1; }
mkdir -p "$DEMO"
DEMO=$(cd "$DEMO" && pwd)
BASE="$DEMO/.demo-base"
dd if=/dev/zero of="$BASE" bs=1m count=1600 status=none

MB=$((1024 * 1024))

# blob <相对路径> <大小 MB> [修改时间 YYYYMMDDhhmm]
blob() {
  local p="$DEMO/$1"
  mkdir -p "${p:h}"
  cp -c "$BASE" "$p"
  truncate -s $(($2 * MB)) "$p"
  [[ -n "${3:-}" ]] && touch -t "$3" "$p"
  return 0
}
# 把一个大小拆成几个文件，看起来更像真的
spread() {
  local dir=$1 total=$2 n=${3:-4} stamp=${4:-}
  local each=$((total / n))
  for i in $(seq 1 $n); do blob "$dir/chunk-$i.bin" $each $stamp; done
}
text() { mkdir -p "$DEMO/${1:h}"; print -r -- "$2" > "$DEMO/$1"; }
age() { touch -t "$2" "$DEMO/$1"; }

# ---------- 开发者垃圾 ----------
spread "Library/Developer/Xcode/DerivedData/WeatherNow-bxkqzlmhd" 3200 5
spread "Library/Developer/Xcode/DerivedData/TodoKit-fjeiwqpzn" 1100 3
spread "Library/Developer/Xcode/Archives/2025-08-12/WeatherNow 8-12-25.xcarchive" 1400 2
spread "Library/Developer/Xcode/iOS DeviceSupport/iPhone17,1 18.5 (22F76)" 2900 3 202506010900
spread "Library/Developer/Xcode/iOS DeviceSupport/iPhone15,2 17.4 (21E219)" 2600 3 202404020900
spread "Library/Developer/CoreSimulator/Caches/dyld" 640 2
spread "Library/Caches/org.swift.swiftpm/repositories" 450 2
spread "Library/Caches/Homebrew/downloads" 1240 4
spread ".npm/_cacache/content-v2" 910 3
spread "Library/Caches/Yarn/v6" 320 2
spread "Library/pnpm/store/v3" 760 2
spread "Library/Caches/pip/http" 260 2
spread ".cache/uv/wheels-v1" 410 2
spread ".cache/huggingface/hub/models--example--tiny-chat-1b" 1500 2
spread ".gradle/caches/modules-2" 720 3
spread ".cargo/registry/cache" 210 2
spread "Library/Caches/go-build" 350 3
spread "Library/Caches/JetBrains/IntelliJIdea2025.2" 520 2
spread "Library/Application Support/Code/CachedData" 280 2

# ---------- 浏览器和应用缓存 ----------
spread "Library/Caches/com.apple.Safari" 150 2
spread "Library/Caches/Firefox/Profiles" 430 2
spread "Library/Caches/com.lumenworks.pixelstudio" 820 3
spread "Library/Caches/com.northwind.notegarden" 140 2
spread "Library/Caches/com.tidewave.mail" 380 2
spread "Library/Caches/com.example.podcatcher" 260 2
spread "Library/Logs/PixelStudio" 120 2
spread "Library/Logs/DiagnosticReports" 40 2

# 用网页技术做的应用，缓存藏在「应用程序支持」里
webcache() { # <应用文件夹> <大小>
  spread "Library/Application Support/$1/Cache/Cache_Data" $2 3
  spread "Library/Application Support/$1/Code Cache/js" 60 2
  spread "Library/Application Support/$1/Service Worker/CacheStorage/a" 180 2
}
webcache "Note Garden" 1350
webcache "Tidewave Chat" 920

# ---------- iOS 模拟器 ----------
simulator() { # <UDID> <名字> <系统> <大小> <最近使用>
  local dir="Library/Developer/CoreSimulator/Devices/$1"
  spread "$dir/data/Library" $4 4
  cat > "$DEMO/$dir/device.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict><key>UDID</key><string>$1</string><key>name</key><string>$2</string>
<key>runtime</key><string>com.apple.CoreSimulator.SimRuntime.$3</string><key>state</key><integer>1</integer></dict></plist>
PLIST
  age "$dir/device.plist" $5
}
simulator 0A1B2C3D-0000-4000-8000-000000000001 "iPhone 17 Pro" iOS-26-5 4300 $(date -v-52d +%Y%m%d%H%M)
simulator 0A1B2C3D-0000-4000-8000-000000000002 "iPad Air 11-inch (M4)" iOS-26-5 3600 $(date -v-75d +%Y%m%d%H%M)
simulator 0A1B2C3D-0000-4000-8000-000000000003 "iPhone 18 Pro" iOS-27-1 2100 $(date -v-1d +%Y%m%d%H%M)

# ---------- iPhone、邮件、下载 ----------
blob "Library/iTunes/iPhone Software Updates/iPhone17,1_18.5_22F76_Restore.ipsw" 1500 202506011000
spread "Library/Application Support/MobileSync/Backup/00008110-000A1B2C3D4E5F6A" 2400 4 202503150900
MAIL="Library/Containers/com.apple.mail/Data/Library/Mail Downloads"
blob "$MAIL/3F2A9C10/季度汇报.key" 120 202509120900
blob "$MAIL/8B71D0E4/现场照片.zip" 64 202508050900
blob "$MAIL/C0FFEE12/合同扫描件.pdf" 8 202507020900
blob "Downloads/PixelStudio-3.2.dmg" 180 202510200900
blob "Downloads/Tidewave-Installer.pkg" 95 202509010900
blob "Downloads/DevTools-2025.dmg" 610 202507151200
blob "Downloads/会议纪要模板.docx" 2
blob ".Trash/旧项目备份.zip" 540
blob ".Trash/屏幕录制 2025-11-02.mov" 260
blob ".Trash/截图 2025-11-03 10.21.png" 3

# ---------- 大文件 ----------
blob "Movies/旅行 vlog 原片.mov" 1600 202508201800
blob "Movies/年会录屏.mov" 980 202501181900
blob "Documents/虚拟机/ubuntu-24.04-desktop-arm64.iso" 1450 202504100900
blob "Music/无损合集.zip" 720 202411010900
blob "Documents/设计稿/品牌手册-终稿.psd" 530
text "Documents/待办.md" "# 本周
- 整理照片"

# ---------- 开发项目 ----------
project() { # <目录> <标记文件> <产物目录> <大小> <修改时间>
  text "Developer/$1/$2" "{}"
  spread "Developer/$1/$3" $4 3
  age "Developer/$1/$2" $5; age "Developer/$1/$3" $5; age "Developer/$1" $5
}
project weather-web package.json node_modules 620 202509011000
text "Developer/weather-web/next.config.js" "module.exports = {}"; age "Developer/weather-web/next.config.js" 202509011000; age "Developer/weather-web" 202509011000
spread "Developer/weather-web/.next" 180 2
project swift-todo Package.swift .build 1100 $(date -v-2d +%Y%m%d%H%M)
project rust-cli Cargo.toml target 1400 $(date -v-45d +%Y%m%d%H%M)
project ml-notebook requirements.txt .venv 830 $(date -v-120d +%Y%m%d%H%M)
project old-blog package.json node_modules 310 202410051200
project ios-demo Podfile Pods 450 $(date -v-60d +%Y%m%d%H%M)

# ---------- 应用（虚构）和它们的残留 ----------
make_app() { # <名字> <bundle id> <SF Symbol> <颜色>
  local app="$DEMO/Applications/$1.app"
  mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
  # 放一个能运行的可执行文件，访达和 LaunchServices 才不会把它画成「不能打开」
  cp /usr/bin/true "$app/Contents/MacOS/$1"
  cat > "$app/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleIdentifier</key><string>$2</string>
<key>CFBundleName</key><string>$1</string>
<key>CFBundleShortVersionString</key><string>3.2</string>
<key>CFBundleIconFile</key><string>AppIcon</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleExecutable</key><string>$1</string>
</dict></plist>
PLIST
  spread "Applications/$1.app/Contents/Frameworks" $5 2
  icon "$3" "$4" "$app/Contents/Resources/AppIcon.icns"
}

ICONGEN="$DEMO/.icongen.swift"
cat > "$ICONGEN" <<'SWIFT'
import AppKit
let a = CommandLine.arguments
let (symbol, hex, out) = (a[1], a[2], a[3])
let rgb = Int(hex, radix: 16)!
let color = NSColor(srgbRed: CGFloat((rgb >> 16) & 255) / 255, green: CGFloat((rgb >> 8) & 255) / 255, blue: CGFloat(rgb & 255) / 255, alpha: 1)
let s: CGFloat = 512
let img = NSImage(size: NSSize(width: s, height: s), flipped: false) { r in
    let rect = r.insetBy(dx: s * 0.1, dy: s * 0.1)
    let path = NSBezierPath(roundedRect: rect, xRadius: s * 0.18, yRadius: s * 0.18)
    NSGradient(starting: color.blended(withFraction: 0.25, of: .white)!, ending: color)!.draw(in: path, angle: -90)
    let cfg = NSImage.SymbolConfiguration(pointSize: s * 0.36, weight: .medium).applying(.init(paletteColors: [.white]))
    if let sym = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?.withSymbolConfiguration(cfg) {
        let sz = sym.size
        sym.draw(in: NSRect(x: (s - sz.width) / 2, y: (s - sz.height) / 2, width: sz.width, height: sz.height))
    }
    return true
}
let rep = NSBitmapImageRep(data: img.tiffRepresentation!)!
try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: out))
SWIFT
icon() {
  local png="$DEMO/.icon-$RANDOM.png"
  swift "$ICONGEN" "$1" "$2" "$png"
  local set="${png%.png}.iconset"; mkdir -p "$set"
  sips -z 256 256 "$png" --out "$set/icon_256x256.png" >/dev/null
  sips -z 512 512 "$png" --out "$set/icon_256x256@2x.png" >/dev/null
  iconutil -c icns "$set" -o "$3"
  rm -rf "$png" "$set"
}

make_app "Pixel Studio" com.lumenworks.pixelstudio paintbrush.pointed.fill FF2D55 640
make_app "Note Garden" com.northwind.notegarden leaf.fill 34C759 120
make_app "Tidewave Mail" com.tidewave.mail envelope.fill 007AFF 210
make_app "Podcatcher" com.example.podcatcher waveform 5856D6 90
make_app "Lyric Pad" com.lyricpad.app music.note FF9500 60

spread "Library/Application Support/com.lumenworks.pixelstudio" 1300 3
spread "Library/Containers/com.lumenworks.pixelstudio" 260 2
text "Library/Preferences/com.lumenworks.pixelstudio.plist" "{}"
spread "Library/Application Support/Note Garden" 90 2
text "Library/Preferences/com.northwind.notegarden.plist" "{}"
spread "Library/Containers/com.tidewave.mail" 540 2

# 已经删掉的应用留下的孤儿文件
spread "Library/Application Support/com.oldvendor.clipmaker" 2100 3
spread "Library/Caches/com.retiredsoft.chatbox" 340 2
spread "Library/Containers/com.retiredsoft.chatbox" 160 2
text "Library/Preferences/com.oldvendor.clipmaker.plist" "{}"
spread "Library/Saved Application State/com.gonesoft.screenrec.savedState" 12 1

rm -f "$BASE" "$ICONGEN"
echo "演示目录已生成：$DEMO"
du -sh "$DEMO" 2>/dev/null || true
