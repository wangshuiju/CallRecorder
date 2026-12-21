#!/bin/bash
# 更新窗口各状态截图（发现新版本、下载中、准备安装、已更新、出错）。用独立的「小望听听测试版」，不碰正式版。
# 用法：tests/update-window-demo.sh <截图目录> [UpdateWindow.swift 路径，默认 Update/UpdateWindow.swift；对比旧版时传旧文件]
set -euo pipefail
cd "$(dirname "$0")/.."
OUT=${1:?要给截图目录}; SRC=${2:-Update/UpdateWindow.swift}
mkdir -p "$OUT"
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
APP="$T/小望听听测试版.app"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp assets/icon/AppIcon.icns "$APP/Contents/Resources/"
cat > "$APP/Contents/Info.plist" <<'P'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleIdentifier</key><string>com.wangshuiju.callrecorder.updatewindemo</string>
<key>CFBundleName</key><string>小望听听测试版</string>
<key>CFBundleExecutable</key><string>Demo</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleIconFile</key><string>AppIcon</string>
<key>LSUIElement</key><true/>
<key>NSHighResolutionCapable</key><true/>
</dict></plist>
P
cp "$SRC" "$T/UpdateWindow.swift"
xcrun swiftc -swift-version 5 -target "$(uname -m)-apple-macos15.0" -framework AppKit Sources/About.swift Sources/Dialog.swift "$T/UpdateWindow.swift" tests/UpdateWindowDemo/main.swift -o "$APP/Contents/MacOS/Demo"
codesign --force --sign - "$APP"
"$APP/Contents/MacOS/Demo" "$OUT"
