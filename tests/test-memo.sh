#!/bin/bash
# 录音笔实测：测试版 + 真的点菜单。用法：先 ./scripts/build.sh，再 tests/test-memo.sh [组名…]
# 组：基本 重叠 中断 换麦 没声 失败 状态机。各用各的测试版和配置目录，同时跑，约 1 分钟。SHOTS=<目录>：顺便截菜单。
# 声音：把一段合成语音放到虚拟声卡 BlackHole 2ch，录音笔从它录，房间里听不到。不改系统默认麦克风，不占用蓝牙耳机。
# 测试版沿用升级测试的身份和授权（见 tests/test-update.sh 开头的「授权」）；要给终端「辅助功能」权限。
# 模拟通话在测试版的配置里叫「微信」，实际是假程序，只有测试版认得它，正式版不会录。不碰真的微信。用完当场删光。
set -uo pipefail
cd "$(dirname "$0")/.."
ID=com.wangshuiju.callrecorder.testupd
NAME=小望听听测试版.app
W="$PWD/build/memo-test"

if [[ "${1:-}" != --group ]]; then
  if grep '状态：' "$HOME/Library/Logs/CallRecorder.log" 2>/dev/null | tail -1 | grep -q 'in=1'; then
    echo "现在有真实通话，先不测。挂断后再跑"; exit 2
  fi
  pids() { ps -axo pid=,command= | awk -v w="$W/" 'index($0, w) && !/awk/ {print $1}'; }
  cleanup() {
    kill $PLAYER 2>/dev/null; pids | xargs kill 2>/dev/null; sleep 0.5; pids | xargs kill -9 2>/dev/null
    defaults delete "$ID" 2>/dev/null; [[ -n "${KEEP:-}" ]] || rm -rf "$W"   # KEEP=1 留着现场
  }
  PLAYER=""; trap cleanup EXIT
  rm -rf "$W"; mkdir -p "$W/FakeCall.app/Contents/MacOS"
  FAKE="$W/FakeCall.app/Contents/MacOS/FakeCall"
  SHARED=(); for F in Sources/*.swift; do [[ "$F" == Sources/main.swift ]] || SHARED+=("$F"); done
  JOBS=()
  xcrun swiftc -O tests/FakeCall/main.swift -o "$FAKE" 2>"$W/err1" & JOBS+=($!)
  xcrun swiftc -O tests/ui.swift -o "$W/ui" 2>"$W/err2" & JOBS+=($!)
  xcrun swiftc -swift-version 5 -target "$(uname -m)-apple-macos15.0" -framework AppKit -framework CoreAudio -framework AudioToolbox \
    -framework AVFoundation -framework IOKit "${SHARED[@]}" tests/Memo/main.swift -o "$W/statemachine" 2>"$W/err3" & JOBS+=($!)
  say -o "$W/s.wav" --data-format=LEI16@48000 "今天下午三点开会，报价单明天上午发给你。" & JOBS+=($!)
  for J in "${JOBS[@]}"; do wait "$J" || { cat "$W"/err*; exit 1; }; done
  ALL=(基本 重叠 中断 换麦 没声 失败 状态机); [[ $# -gt 0 ]] && ALL=("$@")
  FAKECALL_OUTPUT="BlackHole 2ch" "$FAKE" "$W/s.wav" "off:600" >/dev/null 2>&1 & PLAYER=$!; disown
  JOBS=()
  for G in "${ALL[@]}"; do "$0" --group "$G" > "$W/$G.txt" 2>&1 & JOBS+=($!); sleep 1; done   # 错开 1 秒，不同时抢同一个设备
  BAD=0
  for J in "${JOBS[@]}"; do wait "$J" || BAD=1; done
  for G in "${ALL[@]}"; do echo "== $G"; cat "$W/$G.txt"; done
  [[ $BAD == 0 ]] && echo "全部通过" || echo "有失败项"
  exit $BAD
fi

# ---------------- 一个组 ----------------
G=$2; H="$W/$G"; APP="$H/$NAME"; HOME_DIR="$H/配置"; ROOT="$H/结果"; MIC="$H/麦克风.txt"
LOG="$HOME_DIR/CallRecorder.log"
FAILED=0
no() { echo "失败  $1"; FAILED=1; tail -8 "$LOG" 2>/dev/null | sed 's/^/        日志> /'; }
check() { local n=$1; shift; if "$@"; then echo "通过  $n"; else no "$n"; fi; }
until_ok() { local i n=$1; shift; for ((i = 0; i < n * 5; i++)); do "$@" >/dev/null 2>&1 && return 0; sleep 0.2; done; return 1; }
has() { grep -q -- "$1" "$LOG" 2>/dev/null; }
wait_log() { until_ok "${2:-15}" has "$1"; }
hasnt() { ! has "$1"; }
pid() { ps -axo pid=,command= | awk -v n="$APP/Contents/MacOS/小望听听测试版" 'index($0, n) && !/awk/ {print $1; exit}'; }
gone() { [[ -z "$(pid)" ]]; }
start_app() {   # start_app [环境变量=值…]
  local e=(); for v in "$@"; do e+=(--env "$v"); done
  : > "$LOG"
  open -n -g "$APP" --env "CALLRECORDER_HOME=$HOME_DIR" --env "CALLREC_TEST_INPUT=$MIC" ${e[@]+"${e[@]}"}
  wait_log "引导检查：" 20 || { no "测试版打不开"; exit 1; }
  [[ "$*" == *denied* ]] || has "引导检查：四步都齐" || { echo "失败  测试版缺授权：$(grep -o '引导检查：.*' "$LOG")"; exit 1; }
}
quit_app() { local p; p=$(pid); [[ -n "$p" ]] && kill "${1:--TERM}" "$p"; until_ok 10 gone; }
# 几个组同时点各自的菜单会互相关掉对方的菜单，排队点
locked() { until mkdir "$W/lock" 2>/dev/null; do sleep 0.1; done; "$@"; local r=$?; rmdir "$W/lock"; return $r; }
menu() { locked "$W/ui" menu "$(pid)" "$@"; }
shot() { [[ -z "${SHOTS:-}" ]] || { mkdir -p "$SHOTS"; locked "$W/ui" shot "$(pid)" "$SHOTS/$1.png"; }; }
text() { "$W/ui" text "$(pid)"; }
shows() { text | grep -q -- "$1"; }
dirs() { ls -d "$ROOT"/*/*_"$1" 2>/dev/null; }
count() { dirs "$1" | wc -l | tr -d ' '; }
seconds() { afinfo "$1"/*.m4a 2>/dev/null | awk '/estimated duration/ {print int($3 + 0.5)}'; }
only_two() { [[ "$(ls -A "$1" | sed -E 's/^[0-9]{8}_[0-9]{4}_'"$2"'_[0-9]+min//')" == "$(printf '.m4a\n_逐字稿.txt')" ]]; }
call() { FAKECALL_INPUT="MacBook Pro麦克风" FAKECALL_OUTPUT="BlackHole 2ch" "$FAKE" "$W/s.wav" "$1" >/dev/null 2>&1 & CALL=$!; }

mkdir -p "$HOME_DIR"; echo "BlackHole 2ch" > "$MIC"
FAKEAPP="$H/模拟通话-$G.app"   # 每组一份，名字也不同：程序会按 .app 的名字认软件，同名会被别的组录到
ditto "$W/FakeCall.app" "$FAKEAPP"; FAKE="$FAKEAPP/Contents/MacOS/FakeCall"
ditto build/小望听听.app "$APP"
mv "$APP/Contents/MacOS/小望听听" "$APP/Contents/MacOS/小望听听测试版"
[[ "$G" == 状态机 ]] && cp "$W/statemachine" "$APP/Contents/MacOS/小望听听测试版"
for k in CFBundleName CFBundleDisplayName CFBundleExecutable; do plutil -replace $k -string 小望听听测试版 "$APP/Contents/Info.plist"; done
plutil -replace CFBundleIdentifier -string "$ID" "$APP/Contents/Info.plist"
codesign --force --sign - --identifier "$ID" -r="designated => identifier \"$ID\"" "$APP" 2>/dev/null
plutil -extract CFBundleShortVersionString raw "$APP/Contents/Info.plist" | tr -d '\n' > "$HOME_DIR/.guide-seen"
cp -Rc "${MODELS:-$HOME/Library/Application Support/CallRecorder/models}" "$HOME_DIR/models" || { echo "失败  没有模型，用 MODELS=<目录> 指定"; exit 1; }
SEG=10; [[ "$G" == 中断 ]] && SEG=0.05   # 中断组 3 秒一段
MIN=20; [[ "$G" == 重叠 ]] && MIN=5   # 重叠组用短通话，省时间
cat > "$HOME_DIR/config.json" <<J
{"outputRoot":"$ROOT","cooldownSeconds":3,"minDurationSeconds":$MIN,"segmentMinutes":$SEG,"appsVersion":3,
 "apps":[{"name":"微信","bundleID":"x.fakecall","appPath":"$FAKEAPP"}]}
J

基本() {
  start_app; menu > "$H/菜单1"; shot 1_平时
  check "平时：菜单里有「录音笔」，状态是监听中" bash -c 'grep -qx 录音笔 "$1" && grep -qx 监听中 "$1"' _ "$H/菜单1"
  menu 录音笔
  check "不在通话时点「录音笔」：开始录音" wait_log "开始录音：录音笔" 5
  check "菜单栏图标变红" wait_log "菜单栏图标切换为「小望听听：正在录音：录音笔」" 3
  check "只录麦克风：录音设备里只有麦克风这一路" bash -c "grep '聚合设备就绪' '$LOG' | grep -Eq '输入流=\[\"[^\"]*\"\] '"
  sleep 6; menu > "$H/菜单2"; shot 2_录音笔录音中
  check "录音时：这一项变成「结束录音笔」，状态是「正在录音：录音笔」" bash -c 'grep -qx 结束录音笔 "$1" && grep -qx "正在录音：录音笔" "$1" && ! grep -qx 录音笔 "$1"' _ "$H/菜单2"
  menu 结束录音笔
  check "点结束：马上保存（不等挂断后的几秒）" wait_log "录音已保存" 10
  python3 - "$LOG" <<'PY' && echo "通过  点结束到保存好不到 1 秒" || no "点结束到保存好不到 1 秒"
import re,sys,datetime as d
s=open(sys.argv[1]).read(); t=lambda k: d.datetime.strptime(re.findall(r'^(\S+ \S+) .*'+k,s,re.M)[-1],'%Y-%m-%d %H:%M:%S.%f')
sys.exit(0 if (t('录音已保存')-t('停止录音')).total_seconds()<1 else 1)
PY
  check "图标变成转写中" wait_log "菜单栏图标切换为「小望听听：正在转写」" 5
  check "转写完成" wait_log "转写：队列处理完" 60
  local d; d=$(dirs 录音笔 | head -1)
  check "不足 20 秒也保留：$(seconds "$d") 秒，文件夹 $(basename "${d:-无}")" [ -n "$d" ]
  check "文件夹里只有录音和逐字稿：$(ls -A "$d" | tr '\n' ' ')" only_two "$d" 录音笔
  check "逐字稿开头写「软件：录音笔」" bash -c '[[ "$(sed -n 2p "$1"/*_逐字稿.txt)" == "软件：录音笔" ]]' _ "$d"
  check "逐字稿里有说的话" grep -q "开会" "$d"/*_逐字稿.txt
  sed 's/^/        | /' "$d"/*_逐字稿.txt
  check "通知已发出" bash -c "sleep 1; ! grep -q '通知没有发' '$LOG'"
  menu > "$H/菜单3"; check "结束后：恢复成「录音笔」" grep -qx 录音笔 "$H/菜单3"
}

重叠() {
  start_app
  # 一、录音笔开着时来了通话
  menu 录音笔; wait_log "开始录音：录音笔" 5; sleep 3
  call "in:10"; check "录音笔开着时来电话：通话照样自动录" wait_log "开始录音：微信" 10
  sleep 3; menu > "$H/菜单1"; shot 3_录音笔和通话同时录
  check "菜单写明两个都在录" grep -qx "正在录音：微信通话和录音笔" "$H/菜单1"
  wait $CALL
  check "挂断：通话按原规则结束并保存" wait_log "停止录音（冷却到期）：微信" 15
  sleep 2; menu > "$H/菜单2"; check "通话结束后录音笔还在录" grep -qx "正在录音：录音笔" "$H/菜单2"
  # 二、通话正在录时点录音笔结束、再点开始
  call "in:10"; until_ok 10 bash -c "[ \$(grep -c '开始录音：微信' '$LOG') = 2 ]"
  menu 结束录音笔; check "通话中结束录音笔：录音笔已保存" wait_log "停止录音（用户结束）：录音笔" 5
  menu > "$H/菜单3"; check "通话没有被打断，状态回到「正在录音」，没有给通话加停止按钮" bash -c 'grep -qx 正在录音 "$1" && grep -qx 录音笔 "$1" && ! grep -q "结束\|停止" "$1"' _ "$H/菜单3"
  menu 录音笔; check "通话正在录时点录音笔：开始录" until_ok 5 bash -c "[ \$(grep -c '开始录音：录音笔' '$LOG') = 2 ]"
  wait $CALL; until_ok 15 bash -c "[ \$(grep -c '停止录音（冷却到期）：微信' '$LOG') = 2 ]"
  menu 结束录音笔; until_ok 10 bash -c "[ \$(grep -c '录音已保存' '$LOG') = 4 ]"
  check "一共四份：两份通话、两份录音笔" [ "$(count 微信)/$(count 录音笔)" = 2/2 ]
  grep -o "停止录音.*" "$LOG" | sed 's/^/        /'
  local c m; c=$(dirs 微信 | sed -n 1p); m=$(dirs 录音笔 | sed -n 1p)
  check "录音笔（$(seconds "$m") 秒）盖住了整个第一通电话（$(seconds "$c") 秒）" [ "$(seconds "$m")" -gt "$(seconds "$c")" -a "$(seconds "$c")" -ge 10 ]
  check "通话两边的声音都录到，没有丢帧" bash -c "[ \$(grep '停止录音.*微信' '$LOG' | grep -v -e '=-inf' | grep -c '丢弃帧=0') = 2 ]"
  check "录音笔没有丢帧" bash -c "[ \$(grep '停止录音.*录音笔' '$LOG' | grep -c '丢弃帧=0') = 2 ]"
}

中断() {
  start_app
  menu 录音笔; wait_log "开始录音：录音笔" 5; sleep 8; quit_app -KILL
  check "录音中强行结束程序：分段文件留在磁盘上（$(ls "$ROOT"/*/*/.录音中/*.aac 2>/dev/null | wc -l | tr -d ' ') 段）" bash -c "ls '$ROOT'/*/*/.录音中/seg_00002.aac >/dev/null"
  start_app
  check "重新打开：找回录音，不足 20 秒也保留" wait_log "录音已保存" 15
  local d; d=$(dirs 录音笔 | head -1)
  check "找回 $(seconds "$d") 秒（录了约 8 秒）" [ "$(seconds "$d")" -ge 7 ]
  check "找回的录音照常出逐字稿" wait_log "转写：队列处理完" 60
  check "找回的文件夹里只有录音和逐字稿：$(ls -A "$d" | tr '\n' ' ')" only_two "$d" 录音笔
  menu 录音笔; until_ok 5 bash -c "grep -q '开始录音：录音笔' '$LOG'"; sleep 4; menu 退出; until_ok 10 gone
  check "录音中点「退出」：先存好再退出" bash -c "grep -q '停止录音（程序退出）：录音笔' '$LOG' && [ \$(ls '$ROOT'/*/*_录音笔/*.m4a | wc -l) = 2 ] && ! ls -d '$ROOT'/*/*/.录音中 2>/dev/null"
}

换麦() {
  start_app
  menu 录音笔; wait_log "开始录音：录音笔" 5; sleep 4
  echo "MacBook Pro麦克风" > "$MIC"
  check "换了默认麦克风：录音笔跟着换" wait_log "麦克风切换：BlackHole 2ch -> MacBook Pro麦克风" 8
  sleep 4; echo 无 > "$MIC"; sleep 6; echo "BlackHole 2ch" > "$MIC"
  check "麦克风没了又接上：接着录" wait_log "麦克风切换：MacBook Pro麦克风 -> BlackHole 2ch" 8
  sleep 3; menu 结束录音笔; check "保存" wait_log "录音已保存" 10
  local r t; r=$(dirs 录音笔 | head -1)
  t=$(python3 -c "
import re,datetime as d
s=open('$LOG').read(); f=lambda k: d.datetime.strptime(re.search(r'^(\S+ \S+) .*'+k,s,re.M)[1],'%Y-%m-%d %H:%M:%S.%f')
print(int((f('停止录音.*录音笔')-f('开始录音：录音笔')).total_seconds()))")
  check "同一份文件，时长 $(seconds "$r") 秒，实际录了 $t 秒" [ "$(count 录音笔)" = 1 -a "$(seconds "$r")" -ge $((t - 2)) ]
}

没声() {
  local silent=${SILENT_INPUT:-OrayVirtualAudioDevice}   # 一个没有程序往里放声音的虚拟声卡
  if system_profiler SPAudioDataType | grep -q "$silent:"; then
    echo "$silent" > "$MIC"; start_app; menu 录音笔
    check "选中的麦克风全是静音：提醒用户" wait_log "录音笔没有听到任何声音，请检查麦克风" 20
    sleep 0.5; menu > "$H/菜单1"; check "菜单里有这条提醒，图标变橙，仍可结束" bash -c 'grep -q "⚠️ 录音笔没有听到任何声音" "$1" && grep -qx 结束录音笔 "$1" && grep -q "图标切换为「小望听听：录音笔没有听到" "$2"' _ "$H/菜单1" "$LOG"
    echo "BlackHole 2ch" > "$MIC"; check "换到有声音的麦克风：提醒消失" wait_log "录音笔恢复正常" 12
    menu 结束录音笔; wait_log "录音已保存" 8; quit_app
  else echo "跳过  全是静音的提醒：没有虚拟声卡 $silent"; fi
  echo "BlackHole 2ch" > "$MIC"; start_app CALLREC_TEST_STALL=late; menu 录音笔; wait_log "开始录音：录音笔" 5; sleep 5
  echo "MacBook Pro麦克风" > "$MIC"
  check "录到一半麦克风没有数据：提醒用户，不停下" wait_log "录音笔现在录不到声音" 25
  menu 结束录音笔; check "已经录下的内容还在" wait_log "录音已保存" 8
  check "保存了 $(seconds "$(dirs 录音笔 | tail -1)") 秒（出问题前录了约 5 秒）" [ "$(seconds "$(dirs 录音笔 | tail -1)")" -ge 4 ]
}

失败() {
  start_app CALLREC_TEST_MIC=denied; menu 录音笔
  check "没有麦克风权限：弹出说明" until_ok 5 shows "没有麦克风权限，录不到声音"
  check "没有权限时没有开始录音，不留文件夹" bash -c "! grep -q '开始录音' '$LOG' && [ ! -e '$ROOT' ]"
  "$W/ui" press "$(pid)" 好; quit_app

  echo 无 > "$MIC"; start_app; menu 录音笔
  check "没有麦克风：弹出说明" until_ok 5 shows "没有找到麦克风"
  "$W/ui" press "$(pid)" 好
  echo "BlackHole 2ch" > "$MIC"; : > "$ROOT"; menu 录音笔   # 该放文件夹的地方是一个文件：写不进去
  check "录音写不进去：弹出说明" until_ok 5 shows "录音文件写不进去"
  "$W/ui" press "$(pid)" 好; rm "$ROOT"; quit_app

  start_app CALLREC_TEST_STALL=forever; menu 录音笔
  check "麦克风一直没有数据：自动停下并弹出说明" until_ok 16 shows "麦克风没有送来声音，这次没有录上"
  menu > "$H/菜单1"; check "停下后菜单恢复成「录音笔」，不留空文件夹" bash -c 'grep -qx 录音笔 "$1" && [ -z "$(ls -A "$2" 2>/dev/null)" ]' _ "$H/菜单1" "$ROOT"
  quit_app

  start_app CALLREC_TEST_STALL=1; menu 录音笔
  check "麦克风卡住一次：自动重建后接着录" wait_log "录音设备没有数据，重建聚合设备" 8
  sleep 3; menu 结束录音笔; check "重建后录到的内容已保存" wait_log "录音已保存" 8
}

状态机() {
  MEMO_OUT="$H/结果.txt"; : > "$LOG"
  open -n -g "$APP" --env "CALLRECORDER_HOME=$HOME_DIR" --env "CALLREC_TEST_INPUT=$MIC" --env "MEMO_TEST_OUT=$MEMO_OUT"
  until_ok 40 grep -qx 完 "$MEMO_OUT" || no "没有跑完"
  grep -v '^完$' "$MEMO_OUT" 2>/dev/null
  if grep -q '^失败' "$MEMO_OUT"; then no "状态机有失败项"; fi
}

"$G"
[[ -n "$(pid)" ]] && quit_app
exit $FAILED
