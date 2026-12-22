#!/bin/bash
# 软件清单自测：识别企业微信和 Teams、旧配置迁移、文件命名、设置窗口的勾选。不碰音频设备和正式版配置，几秒跑完。
set -euo pipefail
cd "$(dirname "$0")/.."
T=$(mktemp -d)
trap 'rm -rf "$T"' EXIT
SRC=(); for F in Sources/*.swift; do [[ "$F" == Sources/main.swift ]] || SRC+=("$F"); done   # 和转写程序共用的那批源码
xcrun swiftc -swift-version 5 -framework AppKit -framework CoreAudio -framework AudioToolbox -framework AVFoundation -framework IOKit \
  "${SRC[@]}" tests/Apps/main.swift -o "$T/apps-test" 2>"$T/err" || { cat "$T/err"; exit 1; }
CALLRECORDER_HOME="$T/home" "$T/apps-test" "$@"
