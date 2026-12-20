#!/bin/bash
# 把一个 App 做成更新包，签名，并写好更新清单：<输出目录>/CallRecorder-<版本>.zip 和 appcast.xml
# 用法：scripts/make-update.sh <App 路径> <输出目录> <更新内容.txt> <.env 路径> <更新包所在的网址目录，以 / 结尾>
# 私钥从 .env 读，走管道交给签名工具，不出现在命令行参数、屏幕和日志里。
set -euo pipefail
cd "$(dirname "$0")/.."
APP=$1 OUT=$2 NOTES=$3 ENV_FILE=$4 PREFIX=$5
[[ -f "$ENV_FILE" ]] || { echo "找不到签名私钥：${ENV_FILE}（见 docs/开发说明.md「发布」）" >&2; exit 1; }
[[ -s "$NOTES" ]] || { echo "找不到更新内容：$NOTES" >&2; exit 1; }
TOOLS=$(./scripts/fetch-sparkle.sh)/bin
plist() { /usr/libexec/PlistBuddy -c "Print :$1" "$APP/Contents/Info.plist"; }
key() { sed -n 's/^SPARKLE_PRIVATE_KEY=//p' "$ENV_FILE"; }

[[ $(swift scripts/make-update-key.swift "$ENV_FILE") == "$(plist SUPublicEDKey)" ]] ||
  { echo "私钥和 App 里的公钥不是一对，用户会拒绝安装这个更新包" >&2; exit 1; }
codesign --verify --deep --strict "$APP"

NAME="CallRecorder-$(plist CFBundleShortVersionString)"
STAGE=$(mktemp -d)
trap 'rm -rf "$STAGE"' EXIT
ditto -c -k --sequesterRsrc --keepParent "$APP" "$STAGE/$NAME.zip"
cp "$NOTES" "$STAGE/$NAME.txt"
key | "$TOOLS/generate_appcast" --ed-key-file - --embed-release-notes --maximum-deltas 0 --download-url-prefix "$PREFIX" "$STAGE" >/dev/null
key | "$TOOLS/sign_update" --verify --ed-key-file - "$STAGE/appcast.xml"
grep -q 'sparkle:edSignature=' "$STAGE/appcast.xml"
mkdir -p "$OUT"
mv "$STAGE/$NAME.zip" "$STAGE/appcast.xml" "$OUT/"
echo "已生成 $OUT/$NAME.zip（$(stat -f %z "$OUT/$NAME.zip") 字节）和 $OUT/appcast.xml"
