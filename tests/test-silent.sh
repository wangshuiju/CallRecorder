#!/bin/bash
# 对方全程无声时的提示：按「系统音频录制」权限状态区分感叹号和通知。用法：先 ./scripts/build.sh，再 tests/test-silent.sh
# 两个模拟软件同时通话 35 秒：「微信」对方全程无声，「腾讯会议」对方有声音。跑三轮（权限已开、未开、读不到），约 2.5 分钟。
# 权限状态用 CALLREC_TEST_AUDIO_CAPTURE 代替，不改系统里的授权。
# 声音走虚拟声卡（BlackHole 2ch 当麦克风，QUIET_OUTPUT 放对方的声音），房间里听不到。
# 测试版沿用升级测试的身份和授权（见 tests/test-update.sh 开头的「授权」）。BUILD=<app 路径> 测别的编译结果。
set -uo pipefail
cd "$(dirname "$0")/.."
ID=com.wangshuiju.callrecorder.testupd
NAME=小望听听测试版
W="$PWD/build/silent-test"; APP="$W/$NAME.app"; HOME_DIR="$W/配置"; ROOT="$W/结果"; LOG="$HOME_DIR/CallRecorder.log"
BUILD="${BUILD:-build/小望听听.app}"
QUIET="${QUIET_OUTPUT:-OrayVirtualAudioDevice}"

if grep '状态：' "$HOME/Library/Logs/CallRecorder.log" 2>/dev/null | tail -1 | grep -q 'in=1'; then
  echo "现在有真实通话，先不测。挂断后再跑"; exit 2
fi
pids() { ps -axo pid=,command= | awk -v w="$W/" 'index($0, w) && !/awk/ {print $1}'; }
cleanup() {
  pids | xargs kill 2>/dev/null; sleep 0.5; pids | xargs kill -9 2>/dev/null
  defaults delete "$ID" 2>/dev/null; [[ -n "${KEEP:-}" ]] || rm -rf "$W"
}
trap cleanup EXIT
FAILED=0
no() { echo "失败  $1"; FAILED=1; }
check() { local n=$1; shift; if "$@"; then echo "通过  $n"; else no "$n"; fi; }
until_ok() { local i n=$1; shift; for ((i = 0; i < n * 5; i++)); do "$@" >/dev/null 2>&1 && return 0; sleep 0.2; done; return 1; }
hits() { grep -c -- "$1" "$LOG" 2>/dev/null; }
is() { [[ "$(hits "$1")" == "$2" ]]; }              # is <日志文字> <次数>
at_least() { [[ "$(hits "$1")" -ge "$2" ]]; }
# 菜单栏图标现在的提示文字
tip() { grep -o '菜单栏图标切换为「.*」' "$LOG" | tail -1; }
idle_tip() { [[ "$(tip)" == *"监听中」" ]]; }
warn_tip() { [[ "$(tip)" == *系统音频录制* ]]; }
transcripts() { ls "$ROOT"/*/*/*_逐字稿.txt 2>/dev/null | wc -l | tr -d ' '; }

rm -rf "$W"; mkdir -p "$W/FakeCall.app/Contents/MacOS" "$HOME_DIR"
xcrun swiftc -O tests/FakeCall/main.swift -o "$W/FakeCall.app/Contents/MacOS/FakeCall" || exit 1
python3 tests/multi-tone.py make "$W/silent.wav" 700 0
python3 tests/multi-tone.py make "$W/tone.wav" 1300 0.01
say -o "$W/mic.wav" --data-format=LEI16@48000 "明天上午把苹果送到仓库。"
for a in 无声 有声; do ditto "$W/FakeCall.app" "$W/模拟-$a.app"; done
ditto "$BUILD" "$APP"
mv "$APP/Contents/MacOS/小望听听" "$APP/Contents/MacOS/$NAME"
for k in CFBundleName CFBundleDisplayName CFBundleExecutable; do plutil -replace $k -string "$NAME" "$APP/Contents/Info.plist"; done
plutil -replace CFBundleIdentifier -string "$ID" "$APP/Contents/Info.plist"
codesign --force --sign - --identifier "$ID" -r="designated => identifier \"$ID\"" "$APP" 2>/dev/null
plutil -extract CFBundleShortVersionString raw "$APP/Contents/Info.plist" | tr -d '\n' > "$HOME_DIR/.guide-seen"
cp -Rc "${MODELS:-$HOME/Library/Application Support/CallRecorder/models}" "$HOME_DIR/models" || { echo "没有模型，用 MODELS=<目录> 指定"; exit 1; }
echo "BlackHole 2ch" > "$W/麦克风.txt"; echo granted > "$W/权限.txt"
python3 - "$HOME_DIR/config.json" "$ROOT" "$W" <<'PY'
import json, sys
f, root, w = sys.argv[1:]
json.dump({"outputRoot": root, "cooldownSeconds": 3, "minDurationSeconds": 3, "segmentMinutes": 10, "appsVersion": 3,
           "apps": [{"name": n, "bundleID": "x.fakecall." + a, "appPath": "%s/模拟-%s.app" % (w, a)}
                    for n, a in (("微信", "无声"), ("腾讯会议", "有声"))]}, open(f, "w"), ensure_ascii=False)
PY
open -n -g "$APP" --env "CALLRECORDER_HOME=$HOME_DIR" --env "CALLREC_TEST_INPUT=$W/麦克风.txt" \
  --env "CALLREC_TEST_AUDIO_CAPTURE=$W/权限.txt"
until_ok 20 at_least "引导检查：" 1 || { echo "失败  测试版打不开"; exit 1; }
grep -qE "引导检查：(四步都齐|还差通知(；|$))" "$LOG" || { echo "失败  测试版缺授权：$(grep -o '引导检查：.*' "$LOG")"; exit 1; }

round() {   # round <权限状态>：两个软件同时通话 35 秒，等录音和逐字稿都出来
  echo "== 权限 $1"
  rm -rf "$ROOT"; : > "$LOG"; echo "$1" > "$W/权限.txt"
  local p=() a f
  FAKECALL_OUTPUT="BlackHole 2ch" "$W/FakeCall.app/Contents/MacOS/FakeCall" "$W/mic.wav" "off:36" >/dev/null 2>&1 & p+=($!)
  for a in 无声:silent 有声:tone; do
    FAKECALL_INPUT="BlackHole 2ch" FAKECALL_OUTPUT="$QUIET" "$W/模拟-${a%:*}.app/Contents/MacOS/FakeCall" "$W/${a#*:}.wav" "in:35" >/dev/null 2>&1 & p+=($!)
  done
  wait "${p[@]}"
  check "两份录音都保存" until_ok 30 is "录音已保存" 2
  check "两份逐字稿都生成" until_ok 90 bash -c '[ "$(ls "$1"/*/*/*_逐字稿.txt | wc -l | tr -d " ")" = 2 ]' _ "$ROOT"
  until_ok 30 at_least "转写：队列处理完" 1; sleep 2
  check "无声的那份峰值是 -inf，有声的不是" bash -c 'grep -q "停止录音.*：微信 .*对方=-inf" "$1" && ! grep -q "停止录音.*：腾讯会议 .*对方=-inf" "$1"' _ "$LOG"
  check "有声音的软件没有通知" is "] 通知：本次腾讯会议" 0
}

round granted
check "权限已开：正好 1 条通知" is "] 通知：本次微信通话没有录到对方的声音。录音和逐字稿照常生成。$" 1
check "权限已开：没有感叹号（$(tip)）" idle_tip

round denied
check "权限未开：不发通知" is "] 通知：" 0
check "权限未开：有感叹号（$(tip)）" warn_tip
sleep 7; check "权限还没开：感叹号不消失" warn_tip
echo granted > "$W/权限.txt"
check "打开权限后：感叹号自己消失" until_ok 8 idle_tip

round unavailable
check "权限读不到：正好 1 条通知，写明什么时候查权限" is "] 通知：本次微信通话没有录到对方的声音。录音和逐字稿照常生成。如果对方当时说过话" 1
check "权限读不到：没有感叹号（$(tip)）" idle_tip

[[ $FAILED == 0 ]] && echo "全部通过" || { echo "有失败项"; grep -vE "聚合设备就绪" "$LOG" | tail -30 | sed 's/^/        > /'; }
exit $FAILED
