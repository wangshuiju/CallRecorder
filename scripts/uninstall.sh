#!/bin/bash
# 停止并卸载。录音文件不会被删除。
set -uo pipefail
LABEL=com.wangshuiju.callrecorder
for L in "$LABEL" "$LABEL.transcribe"; do
  launchctl bootout "gui/$(id -u)/$L" 2>/dev/null
  rm -f "$HOME/Library/LaunchAgents/$L.plist"
done
rm -rf {"$HOME",}/Applications/{小望听听,CallRecorder}.app   # CallRecorder.app 是 0.4.1 及更早的名字
if [[ "${1:-}" == "--all" ]]; then
  rm -rf "$HOME/Library/Application Support/CallRecorder"
  rm -f "$HOME/Library/Logs/CallRecorder.log" "$HOME/Library/Logs/CallRecorder.log.1"
  defaults delete "$LABEL" >/dev/null 2>&1   # 自动更新的上次检查时间等
  tccutil reset Microphone "$LABEL" >/dev/null 2>&1
  tccutil reset AudioCapture "$LABEL" >/dev/null 2>&1
  echo "已清除配置、日志和权限记录。"
fi
echo "已卸载。录音和逐字稿仍保留在结果文件夹（默认 ~/Documents/通话录音）。"
