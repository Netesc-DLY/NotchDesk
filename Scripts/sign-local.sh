#!/bin/bash
# 使用本机自签名代码签名证书为 NotchDesk.app 签名，避免每次重新编译后 TCC 重置权限。
# 用法：
#   1. 在“钥匙串访问 → 证书助理 → 创建证书”创建名为 "NotchDesk Local" 的“代码签名”证书。
#   2. 执行：./Scripts/sign-local.sh "NotchDesk Local"
set -euo pipefail
cd "$(dirname "$0")/.."

identity="${1:-}"
app="${2:-$PWD/.build/Xcode/Build/Products/Release/NotchDesk.app}"

if [[ -z "$identity" ]]; then
    echo "用法: $0 \"<本机代码签名证书名称>\" [NotchDesk.app 路径]" >&2
    exit 64
fi

if [[ ! -d "$app" ]]; then
    echo "未找到 $app，请先运行 ./Scripts/build.sh" >&2
    exit 1
fi

codesign --force --deep --options runtime --sign "$identity" "$app"
codesign --verify --strict --deep "$app"
echo "已使用证书 \"$identity\" 完成签名并验证：$app"
