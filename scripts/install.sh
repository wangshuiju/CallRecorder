#!/bin/bash
# 从源码安装：编译 → 复制到 ~/Applications → 注册登录自启（LaunchAgent）→ 立即启动
# 用安装包（dmg）的用户不需要这个脚本：第一次打开 App 时它会自己注册。
set -euo pipefail
cd "$(dirname "$0")/.."
LABEL=com.wangshuiju.callrecorder
DEST="$HOME/Applications/小望听听.app"

# 用 dmg 装过的在 /Applications。两份并存会互相抢开机自启，先让用户删掉
if [[ -d "/Applications/小望听听.app" ]]; then
  echo "「应用程序」里已经有用安装包装的小望听听。请先点菜单栏图标 ›「退出」，把它拖到废纸篓，再运行本脚本。录音、设置和模型不受影响。" >&2
  exit 1
fi

./scripts/build.sh
launchctl bootout "gui/$(id -u)/$LABEL" 2>/dev/null || true
mkdir -p "$HOME/Applications"
rm -rf "$DEST"
cp -R build/小望听听.app "$DEST"
"$DEST/Contents/MacOS/小望听听" --install-agents
echo "已安装：$DEST"
echo "菜单栏出现「声波加文字行」图标即表示在运行。首次运行请按引导窗口打开权限、下载模型。"
