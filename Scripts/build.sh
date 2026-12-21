#!/bin/bash
# 默认仅构建应用，不启动镜像、不请求权限。
set -euo pipefail
cd "$(dirname "$0")/.."
derived="${NOTCHDESK_DERIVED_DATA:-$PWD/.build/Xcode}"
xcodebuild -quiet -project NotchDesk.xcodeproj -scheme NotchDesk \
    -destination 'platform=macOS,arch=arm64' -configuration Release \
    -derivedDataPath "$derived" build
app="$derived/Build/Products/Release/NotchDesk.app"
plutil -lint "$app/Contents/Info.plist"
codesign --verify --strict --deep "$app"
test -s "$app/Contents/Resources/default.metallib"
printf '已构建并验证 %s\n' "$app"
