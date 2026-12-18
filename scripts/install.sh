#!/bin/bash
# 从源码安装：编译 → 复制到 ~/Applications → 注册登录自启和转写服务（LaunchAgent）→ 立即启动
# 用安装包（dmg）的用户不需要这个脚本：第一次打开 App 时它会自己注册。
set -euo pipefail
cd "$(dirname "$0")/.."
LABEL=com.wangshuiju.callrecorder
DEST="$HOME/Applications/小望听听.app"

./scripts/build.sh
launchctl bootout "gui/$(id -u)/$LABEL" 2>/dev/null || true
mkdir -p "$HOME/Applications"
rm -rf "$DEST"
cp -R build/小望听听.app "$DEST"
"$DEST/Contents/MacOS/小望听听" --install-agents
echo "已安装：$DEST"
echo "菜单栏出现「声波加文字行」图标即表示在运行。首次运行请在系统弹窗中允许「麦克风」和「系统音频录制」。"
