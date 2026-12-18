#!/bin/bash
# 编译并打包 build/小望听听.app（只需 Command Line Tools，无需 Xcode）
# 默认只编本机架构（开发快）；UNIVERSAL=1 时编 arm64 + x86_64 合成一个通用二进制（发布用）。
set -euo pipefail
cd "$(dirname "$0")/.."
APP=build/小望听听.app
BUILD_NUMBER=$(git rev-list --count HEAD 2>/dev/null || echo 0)
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources/donate"
cp scripts/Info.plist "$APP/Contents/Info.plist"
/usr/libexec/PlistBuddy -c "Set :CFBundleVersion $BUILD_NUMBER" "$APP/Contents/Info.plist"
cp assets/icon/AppIcon.icns "$APP/Contents/Resources/"
cp transcriber/tingwu-web.js "$APP/Contents/Resources/"
cp assets/donate/*.jpg assets/donate/*.png "$APP/Contents/Resources/donate/"

if [[ "${UNIVERSAL:-0}" == 1 ]]; then ARCHS="arm64 x86_64"; else ARCHS=$(uname -m); fi
BINS=()
for A in $ARCHS; do
  OUT="build/bin-$A"
  xcrun swiftc -O -swift-version 5 -target "$A-apple-macos15.0" \
    -framework AppKit -framework CoreAudio -framework AudioToolbox -framework AVFoundation -framework IOKit \
    Sources/*.swift -o "$OUT"
  BINS+=("$OUT")
done
xcrun lipo -create "${BINS[@]}" -output "$APP/Contents/MacOS/小望听听"
rm -f "${BINS[@]}"

# 没有 Apple 开发者证书：ad-hoc 签名，并把「指定要求」设为只认 Bundle ID。
# 这样系统隐私授权（麦克风、系统音频录制）记的是 Bundle ID 而不是每次构建的哈希，
# 升级新版不用重新授权。代价见 docs/开发说明.md「安全说明」。
codesign --force --sign - --identifier com.wangshuiju.callrecorder \
  -r='designated => identifier "com.wangshuiju.callrecorder"' "$APP"
echo "已生成 ${APP}（$(xcrun lipo -archs "$APP/Contents/MacOS/小望听听")，构建号 ${BUILD_NUMBER}）"
