#!/bin/bash
# 多个软件同时通话的实测：各录各的。用法：先 ./scripts/build.sh，再 tests/test-multi.sh [组名…]
# 组：同时 接力 重拨 设备 中断 内容 状态机。各用各的测试版和配置目录，分两批跑，约 2 分钟。
# 声音：三个模拟软件各放一个频率的音，「麦克风」（虚拟声卡 BlackHole 2ch）里放第四个频率。
#   录音里只该有自己的和麦克风的，而且从头到尾不断。软件的声音放到另一个虚拟声卡（QUIET_OUTPUT），房间里听不到。
#   只有「设备」组用几秒真的麦克风。不改系统默认设备。
#   测试期间把 BlackHole 2ch 的音量固定在 -20 dB，跑完还原，结果不随本机当时的音量变。太小时录音程序会放大
#   麦克风、对方说话时再收回（VoiceMixer 的正常功能），响度一变就被核对脚本算成「断」；太大时会进限幅器，
#   串出别的频率，被算成「混进了」。
# BUILD=<app 路径>：测别的编译结果（例如改动前的，用来重现漏录）。KEEP=1 留着现场。
# 测试版沿用升级测试的身份和授权（见 tests/test-update.sh 开头的「授权」）；要给终端「辅助功能」权限。
# 模拟通话在测试版的配置里叫「微信」「腾讯会议」「企业微信」，实际是假程序，正式版不认。用完当场删光。
set -uo pipefail
cd "$(dirname "$0")/.."
ID=com.wangshuiju.callrecorder.testupd
NAME=小望听听测试版.app
W="$PWD/build/multi-test"
BUILD="${BUILD:-build/小望听听.app}"
QUIET="${QUIET_OUTPUT:-OrayVirtualAudioDevice}"
APPS=(微信 腾讯会议 企业微信); HZ=(700 1300 2300); MICHZ=300

if [[ "${1:-}" != --group ]]; then
  if grep '状态：' "$HOME/Library/Logs/CallRecorder.log" 2>/dev/null | tail -1 | grep -q 'in=1'; then
    echo "现在有真实通话，先不测。挂断后再跑"; exit 2
  fi
  AUDIO=$(system_profiler SPAudioDataType)
  for D in "BlackHole 2ch" "$QUIET"; do grep -q "$D:" <<<"$AUDIO" || { echo "没有虚拟声卡 ${D}，不能测"; exit 2; }; done
  pids() { ps -axo pid=,command= | awk -v w="$W/" 'index($0, w) && !/awk/ {print $1}'; }
  cleanup() {
    kill $PLAYERS 2>/dev/null; pids | xargs kill 2>/dev/null; sleep 0.5; pids | xargs kill -9 2>/dev/null
    defaults delete "$ID" 2>/dev/null
    [[ -n "$VOL" ]] && "$W/volume" "BlackHole 2ch" "$VOL"
    [[ -n "${KEEP:-}" ]] || rm -rf "$W"
  }
  PLAYERS=""; VOL=""; trap cleanup EXIT
  rm -rf "$W"; mkdir -p "$W/FakeCall.app/Contents/MacOS"
  FAKE="$W/FakeCall.app/Contents/MacOS/FakeCall"
  SHARED=(); for F in Sources/*.swift; do [[ "$F" == Sources/main.swift ]] || SHARED+=("$F"); done
  ALL=(同时 接力 重拨 设备 中断 内容 状态机); [[ $# -gt 0 ]] && ALL=("$@")
  JOBS=()
  xcrun swiftc -O tests/FakeCall/main.swift -o "$FAKE" 2>"$W/err1" & JOBS+=($!)
  xcrun swiftc -O tests/ui.swift -o "$W/ui" 2>"$W/err2" & JOBS+=($!)
  xcrun swiftc -O tests/volume.swift -o "$W/volume" 2>"$W/err4" & JOBS+=($!)
  if [[ " ${ALL[*]} " == *" 状态机 "* ]]; then
    xcrun swiftc -swift-version 5 -target "$(uname -m)-apple-macos15.0" -framework AppKit -framework CoreAudio -framework AudioToolbox \
      -framework AVFoundation -framework IOKit "${SHARED[@]}" tests/Multi/main.swift -o "$W/statemachine" 2>"$W/err3" & JOBS+=($!)
  fi
  (python3 tests/multi-tone.py make "$W/mic.wav" $MICHZ 0.9   # 经过 BlackHole 的 -20 dB 后是正常的说话音量；对方的放小
   for i in 0 1 2; do python3 tests/multi-tone.py make "$W/tone$i.wav" ${HZ[$i]} 0.01; done) & JOBS+=($!)
  (say -o "$W/say0.wav" --data-format=LEI16@48000 "明天上午把苹果送到仓库。"
   say -o "$W/say1.wav" --data-format=LEI16@48000 "下个星期我们去北京出差。"
   say -o "$W/say2.wav" --data-format=LEI16@48000 "办公室的空调需要重新维修。") & JOBS+=($!)
  for J in "${JOBS[@]}"; do wait "$J" || { cat "$W"/err*; exit 1; }; done
  VOL=$("$W/volume" "BlackHole 2ch") && "$W/volume" "BlackHole 2ch" -20dB || { echo "调不了 BlackHole 2ch 的音量"; exit 1; }
  FAKECALL_OUTPUT="BlackHole 2ch" "$FAKE" "$W/mic.wav" "off:900" >/dev/null 2>&1 & PLAYERS=$!; disown
  BAD=0
  for ((B = 0; B < ${#ALL[@]}; B += 4)); do    # 一批最多 4 组：再多会互相抢 CPU，声音断了分不清是谁的问题
    JOBS=()
    for G in "${ALL[@]:$B:4}"; do "$0" --group "$G" > "$W/$G.txt" 2>&1 & JOBS+=($!); sleep 1; done
    for J in "${JOBS[@]}"; do wait "$J" || BAD=1; done
  done
  for G in "${ALL[@]}"; do echo "== $G"; cat "$W/$G.txt"; done
  [[ $BAD == 0 ]] && echo "全部通过" || echo "有失败项"
  exit $BAD
fi

# ---------------- 一个组 ----------------
G=$2; H="$W/$G"; APP="$H/$NAME"; HOME_DIR="$H/配置"; ROOT="$H/结果"; MIC="$H/麦克风.txt"
LOG="$HOME_DIR/CallRecorder.log"
FAILED=0
no() { echo "失败  $1"; FAILED=1; }
check() { local n=$1; shift; if "$@"; then echo "通过  $n"; else no "$n"; fi; }
until_ok() { local i n=$1; shift; for ((i = 0; i < n * 5; i++)); do "$@" >/dev/null 2>&1 && return 0; sleep 0.2; done; return 1; }
hits() { grep -c -- "$1" "$LOG" 2>/dev/null; }
at_least() { [[ "$(hits "$2")" -ge "$1" ]]; }       # at_least <次数> <日志文字>
pid() { ps -axo pid=,command= | awk -v n="$APP/Contents/MacOS/小望听听测试版" 'index($0, n) && !/awk/ {print $1; exit}'; }
gone() { [[ -z "$(pid)" ]]; }
start_app() {
  local e=(); for v in "$@"; do e+=(--env "$v"); done
  : > "$LOG"
  open -n -g "$APP" --env "CALLRECORDER_HOME=$HOME_DIR" --env "CALLREC_TEST_INPUT=$MIC" ${e[@]+"${e[@]}"}
  until_ok 20 at_least 1 "引导检查：" || { no "测试版打不开"; exit 1; }
  # 这里不测通知，只缺通知也能跑
  grep -qE "引导检查：(四步都齐|还差通知(；|$))" "$LOG" || { echo "失败  测试版缺授权：$(grep -o '引导检查：.*' "$LOG")"; exit 1; }
}
quit_app() { local p; p=$(pid); [[ -n "$p" ]] && kill "${1:--TERM}" "$p"; until_ok 10 gone; }
menu() { until mkdir "$W/lock" 2>/dev/null; do sleep 0.1; done; "$W/ui" menu "$(pid)" "$@"; local r=$?; rmdir "$W/lock"; return $r; }
status() { menu | grep -m1 -E '^(正在|监听)'; }
dirs() { ls -d "$ROOT"/*/*_"$1" "$ROOT"/*/*_"$1"_[0-9] 2>/dev/null | sort; }
count() { dirs "$1" | wc -l | tr -d ' '; }
seconds() { afinfo "$1"/*.m4a 2>/dev/null | awk '/estimated duration/ {print $3}'; }
fake() { echo "$H/模拟-$G-${APPS[$1]}.app"; }
CALLS=()
WARMUP=8    # 模拟软件先放这么久的声音再开麦，录音开始时对方一定已经有声。下面等待的秒数都要加上它
call() {   # call <第几个软件> <计划> [麦克风] [声音文件]
  FAKECALL_WARMUP=$WARMUP FAKECALL_INPUT="${3:-BlackHole 2ch}" FAKECALL_OUTPUT="$QUIET" "$(fake "$1")/Contents/MacOS/FakeCall" "${4:-$W/tone$1.wav}" "$2" >/dev/null 2>&1 & CALLS+=($!)
}
hang_up() { wait "${CALLS[@]}"; CALLS=(); until_ok 25 all_saved; }
all_saved() { [[ $(hits "开始录音：") -eq $(( $(hits "录音已保存") + $(hits "已删除") )) ]]; }
# 从头到尾都在、只有自己的声音和麦克风的声音
pure() {   # pure <第几个软件> <文件夹> <最短秒数>
  local others=() i r; for i in 0 1 2; do [[ $i == "$1" ]] || others+=("${HZ[$i]}"); done
  r=$(python3 tests/multi-tone.py check "$2"/*.m4a "$MICHZ,${HZ[$1]}" "$(IFS=,; echo "${others[*]}")" 2>&1); local ok=$?
  local s; s=$(seconds "$2")
  echo "        $(basename "$2") ${s:-0} 秒：$r"
  [[ $ok == 0 ]] && awk -v s="${s:-0}" -v m="$3" 'BEGIN {exit !(s >= m)}'
}
# 一轮：每个软件应该各有几份，每份至少多少秒
expect() {   # expect <说明> <第几个软件> <最短秒数…（每份一个）>
  local what=$1 a=$2 list=() d i=0; shift 2
  while IFS= read -r d; do [[ -n "$d" ]] && list+=("$d"); done <<<"$(dirs "${APPS[$a]}")"
  check "${what}：${APPS[$a]}有 $# 份录音" [ ${#list[@]} = $# ]
  for d in ${list[@]+"${list[@]}"}; do
    [[ $# -gt 0 ]] || break
    check "${what}：${APPS[$a]}第 $((i + 1)) 份，只有自己和麦克风的声音，不断，够 $1 秒" pure "$a" "$d" "$1"; shift; i=$((i + 1))
  done
}
clear_round() { rm -rf "$ROOT"; : > "$LOG"; }

mkdir -p "$HOME_DIR"; echo "BlackHole 2ch" > "$MIC"
for i in 0 1 2; do ditto "$W/FakeCall.app" "$(fake $i)"; done    # 名字带组名：程序会按 .app 的名字认软件，同名会被别的组录到
ditto "$BUILD" "$APP"
mv "$APP/Contents/MacOS/小望听听" "$APP/Contents/MacOS/小望听听测试版"
[[ "$G" == 状态机 ]] && cp "$W/statemachine" "$APP/Contents/MacOS/小望听听测试版"
for k in CFBundleName CFBundleDisplayName CFBundleExecutable; do plutil -replace $k -string 小望听听测试版 "$APP/Contents/Info.plist"; done
plutil -replace CFBundleIdentifier -string "$ID" "$APP/Contents/Info.plist"
codesign --force --sign - --identifier "$ID" -r="designated => identifier \"$ID\"" "$APP" 2>/dev/null
plutil -extract CFBundleShortVersionString raw "$APP/Contents/Info.plist" | tr -d '\n' > "$HOME_DIR/.guide-seen"
cp -Rc "${MODELS:-$HOME/Library/Application Support/CallRecorder/models}" "$HOME_DIR/models" || { echo "失败  没有模型，用 MODELS=<目录> 指定"; exit 1; }
SEG=10; [[ "$G" == 中断 ]] && SEG=0.05   # 中断组 3 秒一段
python3 - "$HOME_DIR/config.json" "$ROOT" $SEG "$H/模拟-$G-" "${APPS[@]}" <<'PY'
import json, sys
f, root, seg, prefix, *apps = sys.argv[1:]
json.dump({"outputRoot": root, "cooldownSeconds": 3, "minDurationSeconds": 3, "segmentMinutes": float(seg), "appsVersion": 3,
           "apps": [{"name": a, "bundleID": "x.fakecall.%d" % i, "appPath": prefix + a + ".app"} for i, a in enumerate(apps)]}, open(f, "w"), ensure_ascii=False)
PY

同时() {
  start_app
  call 0 "in:8"; call 1 "in:8"; call 2 "in:8"; hang_up
  for i in 0 1 2; do expect "三个同时开始、同时挂断" $i 10; done
  clear_round
  call 0 "in:16"; call 1 "off:3,in:9"; call 2 "off:5,in:4"
  sleep $((WARMUP + 7)); status > "$H/菜单"; check "菜单写清正在录哪三个：$(cat "$H/菜单")" grep -qx "正在录音：微信通话、腾讯会议通话和企业微信通话" "$H/菜单"
  hang_up
  expect "先开始的最后挂断" 0 18; expect "中间开始、中间挂断" 1 11; expect "最后开始、最先挂断" 2 6
  check "丢弃帧都是 0" bash -c "grep '停止录音' '$LOG' | grep -vq '丢弃帧=0' && exit 1 || exit 0"
}

接力() {
  start_app
  call 0 "in:8"; call 1 "off:4,in:9"; call 2 "off:7,in:11"; hang_up
  expect "先开始的先挂断" 0 10; expect "先开始的先挂断" 1 11; expect "先开始的先挂断" 2 13
  clear_round
  # 12-17 21:56:51 漏录的情形：前一个挂断后的等待时间里，另一个接通，之后一直没有别的动静
  call 0 "in:6"; call 1 "off:7,in:14"
  wait "${CALLS[0]}"; until_ok 10 at_least 1 "停止录音.*：微信"; sleep 2
  check "前一个收尾时，后一个已经在录：$(status)" at_least 1 "开始录音：腾讯会议"
  hang_up; expect "前一个收尾时另一个已接通" 0 8; expect "前一个收尾时另一个已接通" 1 16
}

重拨() {
  start_app
  # 微信挂断 6 秒后重拨（超过等待时间）：两份。腾讯会议断开 1.5 秒又接上：还是一份。企业微信一直在通话
  call 0 "in:6,off:6,in:7"; call 1 "off:2,in:6,off:1.5,in:6"; call 2 "off:1,in:20"; hang_up
  expect "挂断后重拨" 0 8 9; expect "短暂断开又接上" 1 15; expect "别的软件重拨时" 2 22
  clear_round
  # 误触发（1 秒）只删自己的
  call 0 "in:14"; call 1 "off:4,in:1"
  check "误触发：只有 1 秒的那个被删掉" until_ok $((WARMUP + 12)) at_least 1 "视为误触发，已删除.*腾讯会议"
  hang_up; expect "别的软件误触发时" 0 16; check "误触发的不留文件夹" [ "$(count 腾讯会议)" = 0 ]
  check "每份录音一个转写任务，互不覆盖" bash -c '[ "$(ls "$1"/transcribe/jobs | wc -l | tr -d " ")" = 5 ]' _ "$HOME_DIR"
}

设备() {
  start_app
  # 微信通话到一半换成真的麦克风，腾讯会议和录音笔不动
  menu 录音笔; call 0 "in:16"; call 1 "in:18"; sleep 6; call 0 "in:5" "MacBook Pro麦克风"; hang_up
  check "一个软件换麦克风：录音跟着换" at_least 1 "麦克风切换：BlackHole 2ch -> MacBook Pro麦克风"
  check "只有它换，别的不动" [ "$(hits 麦克风切换)" = 1 ]
  check "换麦克风的还是一份（$(seconds "$(dirs 微信)") 秒）" [ "$(count 微信)" = 1 ]
  expect "别的软件换麦克风时" 1 20
  check "录音笔还在录：$(status)" bash -c '[ "$(ls -d "$1"/*/*_录音笔/.录音中 | wc -l | tr -d " ")" = 1 ]' _ "$ROOT"
  menu 结束录音笔; until_ok 10 all_saved
  check "录音笔单独一份，不断" python3 tests/multi-tone.py check "$(dirs 录音笔)"/*.m4a $MICHZ 700,1300,2300
  quit_app; clear_round
  # 录音设备卡住：每份录音各自发现、各自重建
  start_app CALLREC_TEST_STALL=1
  call 0 "in:18"; call 1 "off:3,in:17"; hang_up
  check "录音设备卡住：两个各重建一次" [ "$(hits 录音设备没有数据，重建聚合设备)" = 2 ]
  expect "重建以后" 0 10; expect "重建以后" 1 9
}

中断() {
  start_app
  call 0 "in:26"; call 1 "off:1,in:24"; call 2 "off:2,in:22"; menu 录音笔
  sleep $((WARMUP + 11)); quit_app -KILL
  check "强行结束程序：四份没录完的都在磁盘上" [ "$(ls -d "$ROOT"/*/*/.录音中 | wc -l | tr -d ' ')" = 4 ]
  # 把录音笔那份接成 100 分钟：合并要花一两秒，用来证明这段时间里照样能开始录
  local m; m=$(ls -d "$ROOT"/*/*_录音笔/.录音中); python3 -c 'import sys; p=sys.argv[1]; b=open(p,"rb").read(); open(p,"wb").write(b*2000)' "$m/seg_00001.aac"
  start_app
  check "重新打开：四份都找回" until_ok 15 at_least 4 "录音已保存"
  check "还在通话的三个接着录，另存一份" until_ok 5 at_least 3 "开始录音："
  check "合并长录音时不耽误：三个都开始录了，长录音才存好" bash -c '[ "$(sed "/录音已保存.*录音笔/q" "$1" | grep -c "开始录音：")" = 3 ]' _ "$LOG"
  sleep 4; menu 退出; until_ok 10 gone
  check "录着三个时点「退出」：先都存好" bash -c "[ \$(grep -c '停止录音（程序退出）' '$LOG') = 3 ] && ! ls -d '$ROOT'/*/*/.录音中 2>/dev/null"
  for i in 0 1 2; do expect "退出前后" $i 5 3; done
  check "录音笔找回一份" [ "$(ls "$(dirs 录音笔)"/*.m4a | wc -l | tr -d ' ')" = 1 ]
  { kill "${CALLS[@]}"; wait "${CALLS[@]}"; } 2>/dev/null
}

内容() {
  local words=(苹果 北京 空调) i d t
  start_app
  ( while kill -0 $$ 2>/dev/null; do ps -axo command= | grep -c "^$APP/Contents/MacOS/小望听听转写"; sleep 0.2; done > "$H/转写进程数" ) & local watch=$!
  for i in 0 1 2; do call $i "in:12" "BlackHole 2ch" "$W/say$i.wav"; done; hang_up
  check "三份都转写完" until_ok 60 bash -c "[ \$(ls '$ROOT'/*/*/*_逐字稿.txt | wc -l) = 3 ] && grep -q '转写：队列处理完' '$LOG'"
  sleep 1; { kill $watch; wait $watch; } 2>/dev/null
  check "排队转写：同时最多 $(sort -n "$H/转写进程数" | tail -1) 个转写进程" [ "$(sort -n "$H/转写进程数" | tail -1)" = 1 ]
  for i in 0 1 2; do
    d=$(dirs "${APPS[$i]}"); t=$(cat "$d"/*_逐字稿.txt)
    check "${APPS[$i]}：文件夹里只有录音和逐字稿，写的是自己的名字" bash -c '[ "$(ls -A "$1" | wc -l | tr -d " ")" = 2 ] && [ "$(sed -n 2p "$1"/*_逐字稿.txt)" = "软件：$2" ]' _ "$d" "${APPS[$i]}"
    check "${APPS[$i]}：逐字稿里只有自己的话" bash -c 'grep -q "$2" <<<"$1" && ! grep -qE "$3" <<<"$1"' _ "$t" "${words[$i]}" "$(printf '%s\n' "${words[@]}" | grep -vx "${words[$i]}" | paste -sd '|' -)"
    tail -n +11 <<<"$t" | head -3 | sed 's/^/        | /'
  done
}

状态机() {
  : > "$LOG"
  open -n -g "$APP" --env "CALLRECORDER_HOME=$HOME_DIR" --env "CALLREC_TEST_INPUT=$MIC" --env "MULTI_TEST_OUT=$H/结果.txt" \
    --env "MULTI_TEST_WAV=$W/tone0.wav" --env "FAKECALL_INPUT=BlackHole 2ch" --env "FAKECALL_OUTPUT=$QUIET"
  until_ok 60 grep -qx 完 "$H/结果.txt" || no "没有跑完"
  grep -v '^完$' "$H/结果.txt" 2>/dev/null
  if grep -q '^失败' "$H/结果.txt"; then no "状态机有失败项"; fi
}

"$G"
[[ -n "$(pid)" ]] && quit_app
[[ $FAILED == 0 ]] || { echo "        日志："; grep -vE "菜单栏图标|聚合设备就绪" "$LOG" | tail -30 | sed 's/^/        > /'; }
exit $FAILED
