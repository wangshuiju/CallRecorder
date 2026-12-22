#!/bin/bash
# 通话录制实测：测试版 + 模拟通话进程。用法：先 ./scripts/build.sh，再 tests/test-call.sh 企业微信|Teams
# 模拟通话放在假的软件目录里，且只有子进程（没有主进程、没有 Bundle ID），用来证明：
#   子进程单独用麦克风、出声音，也能靠路径认出；通话时录两路；文件夹、文件名写软件名；短于 20 秒的删除；没通话不触发。
# 另外检查：旧配置启动后自动补上新软件；结果文件夹里只有录音和一个逐字稿 txt；意外退出后恢复照常出逐字稿。
# 默认把配置里的路径指到假目录，假目录的名字和真软件不同，免得正在运行的正式版也去录模拟通话。
#   DEFAULT_PATH=1：假目录用真软件的名字，不改配置，验证「装在别处按 .app 名字认」。正式版也监听这个软件时不要用。
# 测试版用独立身份 com.wangshuiju.callrecorder.testupd，不碰正式版；授权沿用升级测试的那一份（缺授权会停下，不弹询问）。
# 要借用已经下好的模型（只复制，不改）。用完当场删光。不碰真实的通话软件。
set -uo pipefail
cd "$(dirname "$0")/.."
case "${1:-}" in
  企业微信) BUNDLE=企业微信.app; SUB="Contents/Frameworks/企业微信 Helper.app/Contents/MacOS/企业微信 Helper" ;;
  Teams) BUNDLE="Microsoft Teams.app"; SUB="Contents/Helpers/Microsoft Teams ModuleHost.app/Contents/MacOS/Microsoft Teams ModuleHost" ;;
  *) echo "用法：tests/test-call.sh 企业微信|Teams"; exit 1 ;;
esac
TARGET=$1
if grep '状态：' "$HOME/Library/Logs/CallRecorder.log" 2>/dev/null | tail -1 | grep -q 'in=1'; then
  echo "现在有真实通话，先不测：测试会抢麦克风，还会录到真实通话。挂断后再跑"; exit 2
fi
ID=com.wangshuiju.callrecorder.testupd
NAME=小望听听测试版.app
W="$PWD/build/call-test"
HOME_DIR="$HOME/Library/Application Support/$ID"; LOG="$HOME/Library/Logs/$ID.log"
AGENT="$HOME/Library/LaunchAgents/$ID.plist"; SVC="gui/$(id -u)/$ID"
FAILED=0
ok() { echo "通过  $1"; }
no() { echo "失败  $1"; FAILED=1; tail -6 "$LOG" 2>/dev/null | sed 's/^/        日志> /'; }
check() { local n=$1; shift; if "$@"; then ok "$n"; else no "$n"; fi; }
wait_log() { local i; for ((i = 0; i < ${2:-20} * 5; i++)); do grep -q -- "$1" "$LOG" 2>/dev/null && return 0; sleep 0.2; done; return 1; }
all_pids() { ps -axo pid=,command= | awk -v n="$NAME/Contents/MacOS/" 'index($0, n) && !/awk/ {print $1}'; }
stop_app() {
  launchctl bootout "$SVC" 2>/dev/null
  local p i; for p in $(all_pids); do kill "$p" 2>/dev/null; done
  for ((i = 0; i < 50; i++)); do [[ -z "$(all_pids)" ]] && ! launchctl print "$SVC" >/dev/null 2>&1 && break; sleep 0.1; done
  rm -f "$AGENT"
}
cleanup() {
  stop_app; kill $CALL 2>/dev/null
  defaults delete "$ID" 2>/dev/null; rm -rf "$W" "$HOME_DIR" "$LOG" "$LOG.1"
}
CALL=""
trap cleanup EXIT

rm -rf "$W"; mkdir -p "$W"
APP="$W/$NAME"
ditto build/小望听听.app "$APP"
mv "$APP/Contents/MacOS/小望听听" "$APP/Contents/MacOS/小望听听测试版"
for k in CFBundleName CFBundleDisplayName CFBundleExecutable; do plutil -replace $k -string 小望听听测试版 "$APP/Contents/Info.plist"; done
plutil -replace CFBundleIdentifier -string "$ID" "$APP/Contents/Info.plist"
codesign --force --sign - --identifier "$ID" -r="designated => identifier \"$ID\"" "$APP" 2>/dev/null

# 假软件：只有一个子进程
if [[ -n "${DEFAULT_PATH:-}" ]]; then FAKE="$W/别处.localized/$BUNDLE"; else FAKE="$W/模拟$BUNDLE"; fi
HELPER="$FAKE/$SUB"
mkdir -p "$(dirname "$HELPER")"
xcrun swiftc -O tests/FakeCall/main.swift -o "$HELPER" 2>/dev/null || { echo "编译模拟通话失败"; exit 1; }
say -o "$W/s.wav" --data-format=LEI16@48000 "今天下午三点开会，报价单明天上午发给你。"
MODELS="${MODELS:-$HOME/Library/Application Support/CallRecorder/models}"
mkdir -p "$HOME_DIR"; printf 0.5.1 > "$HOME_DIR/.guide-seen"
cp -Rc "$MODELS" "$HOME_DIR/models" || { echo "没有模型，用 MODELS=<目录> 指定"; exit 1; }

start_app() { stop_app; : > "$LOG"; open -g "$APP"; wait_log "开始监听" 20; }
cfg() { python3 -c 'import json,sys; c=json.load(open(sys.argv[1])); '"$1" "$HOME_DIR/config.json"; }

# ---- 一、旧配置升级 ----
cat > "$HOME_DIR/config.json" <<J
{"outputRoot":"$W/结果","cooldownSeconds":3,"minDurationSeconds":20,
 "apps":[{"name":"微信","bundleID":"com.tencent.xinWeChat","appPath":"/Applications/WeChat.app"},
         {"name":"钉钉","bundleID":"com.alibaba.DingTalkMac","appPath":"/Applications/DingTalk.app"},
         {"name":"腾讯会议","bundleID":"com.tencent.meeting","appPath":"/Applications/TencentMeeting.app"}]}
J
start_app
if ! wait_log "引导检查：四步都齐" 10; then echo "没有开始测试：测试版的授权可能被清掉了（见 tests/test-update.sh 开头的「授权」）"; exit 2; fi
check "旧配置启动后：监听列表里有企业微信、Teams" grep -q "开始监听：微信、钉钉、腾讯会议、企业微信、Teams" "$LOG"
check "旧配置启动后：配置文件补上企业微信、Teams，appsVersion=3" cfg "assert [a['name'] for a in c['apps']]==['微信','钉钉','腾讯会议','企业微信','Teams'] and c['appsVersion']==3"
check "旧配置启动后：原有设置不丢（挂断后等 3 秒）" cfg "assert c['cooldownSeconds']==3"

# ---- 二、通话 ----
# 只留被测软件，免得这时来了真实通话也录进测试目录。默认再把路径指到假目录
cfg "
c['apps']=[a for a in c['apps'] if a['name']=='$TARGET']
if not '${DEFAULT_PATH:-}': c['apps'][0]['appPath']='$FAKE'
json.dump(c,open(sys.argv[1],'w'),ensure_ascii=False)"
start_app
sleep 12
check "没通话：不误触发" bash -c "! grep -q '开始录音' '$LOG'"
echo "        空闲（12 秒后）：$(ps -o %cpu=,rss= -p "$(all_pids | head -1)" | awk '{printf "CPU %s%%，内存 %.0f MB", $1, $2/1024}')"

call() { FAKECALL_INPUT="MacBook Pro麦克风" FAKECALL_OUTPUT="BlackHole 2ch" "$HELPER" "$W/s.wav" "$1" >/dev/null 2>&1 & CALL=$!; }
call "in:8"; wait_log "开始录音：${TARGET}" 15; wait $CALL
check "短通话（8 秒）：识别为${TARGET}并开始录音" grep -q "开始录音：${TARGET}" "$LOG"
check "短通话（8 秒）：不足 20 秒，已删除" wait_log "视为误触发，已删除" 20
: > "$LOG"
call "in:26"; check "长通话：识别为${TARGET}并开始录音" wait_log "开始录音：${TARGET}" 15; wait $CALL
check "长通话：保存录音" wait_log "录音已保存" 20
D=$(ls -d "$W"/结果/*/*_${TARGET} 2>/dev/null | head -1)
check "文件夹名带${TARGET}：$(basename "${D:-无}")" [ -n "$D" ]
M=$(ls "$D"/*.m4a 2>/dev/null | head -1)
check "文件名带${TARGET}：$(basename "${M:-无}")" bash -c '[[ "$1" == *_"$2"_*min.m4a ]]' _ "$M" "$TARGET"
grep -o "停止录音.*" "$LOG" | sed 's/^/        /'
check "双方声音都录到（麦克风、对方峰值都不是 -inf）" bash -c "grep '停止录音' '$LOG' | grep -v -e '麦克风=-inf' -e '对方=-inf'"
check "转写完成" wait_log "转写：队列处理完" 90
# 文件夹里（含隐藏文件）只有录音和逐字稿 txt：没有 .md，没有 .json
only_two() { [[ "$(ls -A "$1" | sed -E 's/^[0-9]{8}_[0-9]{4}_'"$TARGET"'_[0-9]+min//')" == "$(printf '.m4a\n_逐字稿.txt')" ]]; }
check "文件夹里只有录音和逐字稿 txt：$(ls -A "$D" | tr '\n' ' ')" only_two "$D"
T=$(ls "$D"/*${TARGET}*_逐字稿.txt 2>/dev/null | head -1)
check "逐字稿文件名带${TARGET}：$(basename "${T:-无}")" [ -n "$T" ]
check "逐字稿开头是会议基础信息，软件是${TARGET}" bash -c '[[ "$(head -n 2 "$1")" == "会议基础信息
软件：$2" ]]' _ "$T" "$TARGET"
[[ -n "$T" ]] && { echo "        逐字稿全文："; sed 's/^/        | /' "$T"; }
check "录音信息记在转写任务里（app=${TARGET}）；通知文字由它拼出：「…的${TARGET}通话，逐字稿已经转好」" \
  python3 -c 'import json,glob,sys; assert any(j.get("app")==sys.argv[2] and j.get("meta",{}).get("app")==sys.argv[2] for j in map(lambda f: json.load(open(f)), glob.glob(sys.argv[1]+"/transcribe/jobs/*.json")))' "$HOME_DIR" "$TARGET"

# ---- 三、录音中意外退出：重新打开后恢复录音，照常出逐字稿 ----
: > "$LOG"
call "in:60"; check "恢复：开始录音" wait_log "开始录音：${TARGET}" 15; sleep 35   # 录音设备偶尔卡住，10 秒后才重建；留够余量，恢复出的录音仍超过 20 秒
for p in $(all_pids); do kill -9 "$p" 2>/dev/null; done; kill $CALL 2>/dev/null; wait $CALL 2>/dev/null
start_app
check "恢复：重新打开后找回上次没录完的录音" wait_log "发现上次未正常结束的录音" 20
check "恢复：保存录音" wait_log "录音已保存" 20
check "恢复：转写完成" wait_log "转写：队列处理完" 90
R=$(ls -d "$W"/结果/*/*_${TARGET} 2>/dev/null | tail -1)
check "恢复：是另一个文件夹 $(basename "${R:-无}")" [ -n "$R" -a "$R" != "$D" ]
check "恢复：文件夹里只有录音和逐字稿 txt：$(ls -A "$R" | tr '\n' ' ')" only_two "$R"
check "恢复：逐字稿开头有软件、开始时间" bash -c 'head -n 4 "$1" | tr "\n" " " | grep -qE "^会议基础信息 软件：$2 日期：[0-9-]{10} 开始时间：[0-9:]{8} "' _ "$(ls "$R"/*_逐字稿.txt 2>/dev/null | head -1)" "$TARGET"
check "没有「通知没有发」的日志（有通知权限时通知已发出）" bash -c "! grep -q '通知没有发' '$LOG'"
[[ $FAILED == 0 ]] && echo "全部通过" || echo "有失败项"
exit $FAILED
