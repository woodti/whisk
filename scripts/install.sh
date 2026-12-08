#!/bin/bash
# 本地构建并安装到 /Applications，同时把命令行工具链接到 /opt/homebrew/bin/jingkong（如可写）。
set -euo pipefail
cd "$(dirname "$0")/.."
BUILD_DMG=0 ./scripts/build-app.sh
pkill -x Jingkong 2>/dev/null || true
rm -rf /Applications/Jingkong.app
ditto dist/Jingkong.app /Applications/Jingkong.app
for dir in /opt/homebrew/bin /usr/local/bin; do
  if [ -w "$dir" ]; then ln -sf /Applications/Jingkong.app/Contents/Helpers/jingkong "$dir/jingkong"; echo "CLI: $dir/jingkong"; break; fi
done
open /Applications/Jingkong.app
