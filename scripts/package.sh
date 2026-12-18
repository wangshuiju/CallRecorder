#!/bin/bash
# 一条命令出发布用安装包：dist/CallRecorder.dmg（Apple Silicon + Intel 通用，Universal）
# 文件名固定不带版本号，官网下载按钮可以永久直链：
#   https://github.com/wangshuiju/CallRecorder/releases/latest/download/CallRecorder.dmg
# 版本号写在 dmg 卷名和 App 的 Info.plist 里。
# 内容：小望听听.app + 「应用程序」快捷方式，用户拖进去即可。
set -euo pipefail
cd "$(dirname "$0")/.."
UNIVERSAL=1 ./scripts/build.sh
VERSION=$(/usr/libexec/PlistBuddy -c "Print :CFBundleShortVersionString" build/小望听听.app/Contents/Info.plist)
STAGE=build/dmg
DMG="dist/CallRecorder.dmg"
rm -rf "$STAGE" "$DMG"
mkdir -p "$STAGE" dist
cp -R build/小望听听.app "$STAGE/"
ln -s /Applications "$STAGE/Applications"
cp scripts/dmg-readme.txt "$STAGE/打不开请看这里.txt"
hdiutil create -volname "小望听听 $VERSION" -srcfolder "$STAGE" -fs HFS+ -format UDZO -ov "$DMG" >/dev/null
rm -rf "$STAGE"
( cd dist && shasum -a 256 "$(basename "$DMG")" > "$(basename "$DMG").sha256" )
echo "已生成 ${DMG}（版本 ${VERSION}，$(du -h "$DMG" | cut -f1)）"
xcrun lipo -info build/小望听听.app/Contents/MacOS/小望听听
cat "$DMG.sha256"
