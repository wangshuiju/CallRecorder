#!/bin/bash
# 引导窗口的演示和截图。接的是假权限、假下载，不弹系统询问。
#   tests/guide-demo.sh                 打开窗口，可以点一遍
#   tests/guide-demo.sh --flow          流程自测，窗口不显示
#   tests/guide-demo.sh --shots <目录>  出齐各状态的截图（窗口在屏幕外，不抢焦点）
set -euo pipefail
cd "$(dirname "$0")/.."
APP=build/引导窗口演示.app
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp -R assets/guide "$APP/Contents/Resources/guide"
cat > "$APP/Contents/Info.plist" <<'P'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleIdentifier</key><string>com.wangshuiju.callrecorder.guidedemo</string>
<key>CFBundleName</key><string>小望听听测试版</string>
<key>CFBundleExecutable</key><string>GuideDemo</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>LSUIElement</key><true/>
<key>NSHighResolutionCapable</key><true/>
</dict></plist>
P
SRC=(); for F in Sources/*.swift; do [[ "$F" == Sources/main.swift ]] || SRC+=("$F"); done
xcrun swiftc -swift-version 5 -target "$(uname -m)-apple-macos15.0" "${SRC[@]}" tests/GuideDemo/*.swift -o "$APP/Contents/MacOS/GuideDemo"
codesign --force --sign - "$APP"
"$APP/Contents/MacOS/GuideDemo" "$@"
