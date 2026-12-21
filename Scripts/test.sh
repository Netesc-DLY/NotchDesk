#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
derived="${NOTCHDESK_DERIVED_DATA:-$PWD/.build/Xcode}"
scheme=NotchDesk
case "${1:-}" in
    "") ;;
    --panel)
        scheme=NotchDesk-Panel
        echo '将短暂展示一个合成测试小窗，测量内置屏真实的 Metal 呈现时间。'
        ;;
    --pipeline)
        scheme=NotchDesk-Pipeline
        echo '临时副屏上只采集测试进程自己的图案窗口，同时在内置屏上用小窗显示。'
        ;;
    --secondary)
        scheme=NotchDesk-Secondary
        echo '将短暂连接虚拟副屏，并在副屏上绘制合成画面。内置屏保持主屏。'
        ;;
    --guardian)
        app="$derived/Build/Products/Release/NotchDesk.app"
        if ! test -x "$app/Contents/MacOS/NotchDesk"; then
            echo '请先运行 ./Scripts/build.sh' >&2
            exit 1
        fi
        "$app/Contents/MacOS/NotchDesk" --check
        "$app/Contents/MacOS/NotchDesk" --check-guardian
        exit 0
        ;;
    *) echo '用法  ./Scripts/test.sh [--secondary | --panel | --pipeline | --guardian]' >&2; exit 64 ;;
esac
xcodebuild -project NotchDesk.xcodeproj -scheme "$scheme" \
    -destination 'platform=macOS,arch=arm64' -configuration Debug \
    -derivedDataPath "$derived" test
