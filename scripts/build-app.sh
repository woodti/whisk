#!/bin/bash
# Builds dist/Whisk.app and dist/Whisk-<version>-arm64.dmg for Apple Silicon (macOS 26+).
#
# Signing priority:
#   SIGN_IDENTITY env -> first "Developer ID Application" certificate in Keychain -> ad-hoc ("-")
# Developer ID builds automatically enable hardened runtime and secure timestamp.
#
# Apple Notarization (NOTARIZE=1, requires Developer ID):
#   NOTARY_PROFILE=<name>                       profile saved via `xcrun notarytool store-credentials`
#   or ASC_KEY_PATH, ASC_KEY_ID, ASC_ISSUER_ID  App Store Connect API key
#
# Example:
#   VERSION=0.4.0 NOTARIZE=1 NOTARY_PROFILE=notary ./scripts/build-app.sh
set -euo pipefail
cd "$(dirname "$0")/.."

VERSION="${VERSION:-0.1.0}"
export CLANG_MODULE_CACHE_PATH="${CLANG_MODULE_CACHE_PATH:-/tmp/whisk-clang-cache}"

if [ -z "${SDKROOT:-}" ] && [ -d "/Library/Developer/CommandLineTools/SDKs/MacOSX26.5.sdk" ] && [ ! -d "/Applications/Xcode.app" ]; then
  export SDKROOT="/Library/Developer/CommandLineTools/SDKs/MacOSX26.5.sdk"
fi

mkdir -p Resources docs dist
if [ ! -d Resources/AppIcon.icon ]; then
  swift -module-cache-path "$CLANG_MODULE_CACHE_PATH" scripts/make-icon.swift Resources/AppIcon.icon
fi

# 公开发布前用正式编译再跑一遍测试：有些问题只在优化后出现，调试版测不出来
if [ "${NOTARIZE:-0}" = 1 ]; then
  swift test --disable-sandbox -c release -Xswiftc -enable-testing --scratch-path .build/release-tests
fi

swift build --disable-sandbox -c release --arch arm64
BIN_DIR="$(swift build --disable-sandbox -c release --arch arm64 --show-bin-path)"
BIN="$BIN_DIR/Whisk"
CLI_BIN="$BIN_DIR/whisk-cli"
APP="$PWD/dist/Whisk.app"

rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Helpers" "$APP/Contents/Resources"
cp "$BIN" "$APP/Contents/MacOS/Whisk"
# The `whisk` command lives in Contents/Helpers so it never collides with Contents/MacOS/Whisk on case-insensitive APFS.
cp "$CLI_BIN" "$APP/Contents/Helpers/whisk"
cp "$CLI_BIN" "$PWD/dist/whisk-cli"
# macOS 26 分层图标：优先用 actool 编译 AppIcon.icon（玻璃、深色、着色外观）；仅安装 CLT 无 actool 时回退到 docs/icon.png 生成 AppIcon.icns
ICON_TMP="$(mktemp -d)"
if xcrun --find actool >/dev/null 2>&1; then
  xcrun actool Resources/AppIcon.icon --compile "$ICON_TMP" --app-icon AppIcon --platform macosx \
    --minimum-deployment-target 26.0 --output-partial-info-plist "$ICON_TMP/partial.plist" >/dev/null
  cp "$ICON_TMP/Assets.car" "$ICON_TMP/AppIcon.icns" "$APP/Contents/Resources/"
  sips -s format png -Z 512 "$ICON_TMP/AppIcon.icns" --out docs/icon.png >/dev/null
elif [ -f docs/icon.png ]; then
  ICONSET="$ICON_TMP/AppIcon.iconset"
  mkdir -p "$ICONSET"
  for sz in 16 32 128 256 512; do
    sips -z "$sz" "$sz" docs/icon.png --out "$ICONSET/icon_${sz}x${sz}.png" >/dev/null
    sz2=$((sz * 2))
    if [ "$sz2" -le 512 ]; then
      sips -z "$sz2" "$sz2" docs/icon.png --out "$ICONSET/icon_${sz}x${sz}@2x.png" >/dev/null
    fi
  done
  iconutil -c icns "$ICONSET" -o "$APP/Contents/Resources/AppIcon.icns"
fi
rm -rf "$ICON_TMP"
# 本地化显示名：中文系统显示「轻扫清理」，英文系统显示「Whisk」，聚焦里两个名字都能搜到
cp -R Resources/zh-Hans.lproj Resources/en.lproj "$APP/Contents/Resources/"
mkdir -p "$APP/Contents/Library/LaunchAgents"
cp Resources/LaunchAgents/*.plist "$APP/Contents/Library/LaunchAgents/"


sed "s/__VERSION__/$VERSION/g" Resources/Info.plist.template > "$APP/Contents/Info.plist"

IDENTITY="${SIGN_IDENTITY:-$(security find-identity -v -p codesigning 2>/dev/null | sed -n 's/.*"\(Developer ID Application: [^"]*\)".*/\1/p' | head -1)}"
IDENTITY="${IDENTITY:--}"

SIGN=(codesign --force --sign "$IDENTITY")
[ "$IDENTITY" != "-" ] && SIGN+=(--options runtime --timestamp)

# Inside-out signing: helper CLI first, then the outer .app bundle
"${SIGN[@]}" "$APP/Contents/Helpers/whisk"
"${SIGN[@]}" "$APP"
codesign --verify --strict --deep "$APP"
echo "Signed $APP with: $IDENTITY"

notarize() {
  [ "$IDENTITY" != "-" ] || { echo "Notarization requires a Developer ID Application certificate" >&2; exit 1; }
  local auth
  if [ -n "${NOTARY_PROFILE:-}" ]; then
    auth=(--keychain-profile "$NOTARY_PROFILE")
  else
    auth=(--key "${ASC_KEY_PATH:?set NOTARY_PROFILE or ASC_KEY_PATH/ASC_KEY_ID/ASC_ISSUER_ID}" --key-id "${ASC_KEY_ID:?}" --issuer "${ASC_ISSUER_ID:?}")
  fi
  local out id
  out="$(xcrun notarytool submit "$1" "${auth[@]}" --wait 2>&1)" || true
  echo "$out" | grep -E "id:|status:" | head -4 || true
  if ! echo "$out" | grep -q "status: Accepted"; then
    id="$(echo "$out" | sed -n 's/^ *id: //p' | head -1)"
    [ -n "$id" ] && xcrun notarytool log "$id" "${auth[@]}" >&2 || echo "$out" >&2
    exit 1
  fi
}

if [ "${NOTARIZE:-0}" = 1 ]; then
  ZIP="$(mktemp -d)/Whisk.zip"
  ditto -c -k --keepParent "$APP" "$ZIP"
  notarize "$ZIP"
  xcrun stapler staple -q "$APP"
  rm -f "$ZIP"
  echo "Notarized & stapled: $APP"
fi

if [ "${BUILD_DMG:-1}" = 1 ]; then
  DMG="$PWD/dist/Whisk-${VERSION}-arm64.dmg"
  STAGE="$(mktemp -d)"
  trap 'rm -rf "$STAGE"' EXIT
  ditto "$APP" "$STAGE/Whisk.app"
  ln -s /Applications "$STAGE/Applications"
  rm -f "$DMG"
  hdiutil create -quiet -volname "轻扫清理 $VERSION" -srcfolder "$STAGE" -format UDZO -ov "$DMG"
  [ "$IDENTITY" != "-" ] && codesign --force --sign "$IDENTITY" --timestamp "$DMG"
  if [ "${NOTARIZE:-0}" = 1 ]; then
    notarize "$DMG"
    xcrun stapler staple -q "$DMG"
    echo "Notarized & stapled: $DMG"
  fi
  echo "DMG: $DMG"
  echo "SHA256: $(shasum -a 256 "$DMG" | cut -d' ' -f1)"
fi
