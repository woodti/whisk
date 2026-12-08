#!/bin/bash
# 本地构建并安装到 /Applications，同时把命令行工具链接到 /opt/homebrew/bin/whisk（如可写）。
set -euo pipefail
cd "$(dirname "$0")/.."
BUILD_DMG=0 ./scripts/build-app.sh
pkill -x Whisk 2>/dev/null || true
rm -rf /Applications/Whisk.app
ditto dist/Whisk.app /Applications/Whisk.app
/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister -f /Applications/Whisk.app
mdimport /Applications/Whisk.app 2>/dev/null || true
for dir in /opt/homebrew/bin /usr/local/bin; do
  if [ -w "$dir" ]; then ln -sf /Applications/Whisk.app/Contents/Helpers/whisk "$dir/whisk"; echo "CLI: $dir/whisk"; break; fi
done
open /Applications/Whisk.app
