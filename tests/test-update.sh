#!/bin/bash
# 在线更新测试：真的下载、核对、替换、重启。用独立身份的测试版，不碰正式版，不弹更新窗口（换成写日志的替身）。
# 用法：先 ./scripts/build.sh，再 tests/test-update.sh [组名…]   组：升级 引导 拒绝 出错 打断 忙碌 提醒。不写就全跑，约 5 分钟。
# 测试版要有麦克风、系统音频、通知三项权限。开跑前先核对，缺了就停，不会弹系统询问。「打断」「忙碌」「提醒」会用几秒麦克风。
# 换新电脑或授权被清掉后，有人在电脑前时运行一次 tests/test-update.sh 授权，按引导窗口逐项打开。
# 授权跟着测试版的 bundle id 走，测完不删。不要对它用 tccutil reset，否则下次又要人点。
set -uo pipefail
cd "$(dirname "$0")/.."
# 系统自带的 bash 3.2 会把紧跟在变量后面的中文当成变量名，必须写成 ${x}
python3 -c 'import re,sys
bad=["%s:%d" % (f,n) for f in sys.argv[1:] for n,l in enumerate(open(f,encoding="utf8"),1) if re.search(r"\$[A-Za-z_][A-Za-z_0-9]*[^\x00-\x7f]",l)]
if bad: sys.exit("变量后面紧跟中文，请加花括号："+"、".join(bad))' tests/*.sh scripts/*.sh || exit 1
. tests/update-lib.sh
A="$HOME/Applications"
GROUPS_=("$@"); [[ $# -gt 0 ]] || GROUPS_=(升级 引导 拒绝 出错 打断 忙碌 提醒)

stop_app
[[ -n "${REUSE:-}" && -d "$W/feeds/good2" ]] || build_base   # REUSE=1：用上次 KEEP=1 留下的测试包，不重新编译
SRV_PID=""
serve_start() { python3 tests/update-server.py "$SRV" $PORT >> "$W/server.log" 2>&1 & SRV_PID=$!; }
cleanup() {
  stop_app; kill $SRV_PID 2>/dev/null; rm -rf "$A/$NAME" "/Applications/$NAME"
  hdiutil detach "$W/small" >/dev/null 2>&1
  if [[ -z "${KEEP:-}" ]]; then defaults delete "$ID" 2>/dev/null; rm -rf "$W" "$HOME_DIR" "$LOG" "$LOG.1"; fi   # KEEP=1 留着现场
}
trap cleanup EXIT
mkdir -p "$HOME_DIR"; printf 0.5.0 > "$HOME_DIR/.guide-seen"; : > "$UILOG"
echo "{\"outputRoot\":\"$W/结果\",\"minDurationSeconds\":3,\"cooldownSeconds\":3,\"apps\":[{\"name\":\"模拟通话\",\"bundleID\":\"x.fakecall\",\"appPath\":\"$W/FakeCall.app\"}]}" > "$HOME_DIR/config.json"
say -o "$W/s.wav" --data-format=LEI16@48000 "今天下午三点开会，报价单明天上午发给你。"; afconvert -f m4af -d aac "$W/s.wav" "$W/s.m4a"
MODELS="${MODELS:-$HOME/Library/Application Support/CallRecorder/models}"   # 借用已经下好的模型（复制一份，只读不改）
rm -rf "$HOME_DIR/models"; cp -Rc "$MODELS" "$HOME_DIR/models" || { echo "没有模型，用 MODELS=<目录> 指定"; exit 1; }
if [[ ! -d "$W/feeds/good2" ]]; then
  pack good 0.5.1 1001 & pack good2 0.5.2 1002 & pack evil 0.5.1 1001 other "$W/otherpub" & pack old 0.4.0 999 & wait
fi
serve good; serve_start; sleep 0.5

if [[ "${GROUPS_[0]}" == 授权 ]]; then   # 唯一会弹询问的地方
  fresh "$A"; rm -f "$HOME_DIR/.guide-seen"; start_app "$A"; read -rp "请在引导窗口里逐项打开权限，完成后按回车："; exit
fi
fresh "$A"; start_app "$A"; wait_log "引导检查" 10
if ! grep -q "引导检查：四步都齐" "$LOG"; then
  echo "没有开始测试：$(grep -o "引导检查：.*" "$LOG" | head -1)。测试版的授权可能被清掉了，见本文件开头的「授权」"; exit 2
fi

done_update() { wait_ui "窗口：已更新到 ${1:-0.5.1}" 40 && one_process; }
go() { click 菜单; wait_ui "窗口：小望听听有新版本" 10 && click 安装更新; }

升级() {
  local where
  for where in "$A" /Applications; do
    stop_app; rm -rf "$A/$NAME" "/Applications/$NAME"
    serve good; fresh "$where"
    # 起点做成「从网上下载、用户点过仍要打开」的样子：整个 App 带已放行的隔离标记
    find "$where/$NAME" -exec xattr -w com.apple.quarantine "01c1;$(printf %x "$(date +%s)");Safari;$(uuidgen)" {} + 2>/dev/null
    check "${where}：旧版带着已放行的隔离标记，能打开" start_app "$where"
    local d="$W/结果/2026-12-19/10-00-00_模拟通话" before
    mkdir -p "$d" "$HOME_DIR/transcribe/jobs"; cp "$W/s.m4a" "$d/没转完.m4a"; echo 录音 > "$d/旧.m4a"; echo 逐字稿 > "$d/旧_逐字稿.txt"
    local job='{"audio":"%s","app":"模拟通话","recordedAt":"2026-12-19T02:00:00Z","status":"%s","attempts":0,"outputs":[]}'
    printf "$job" "$d/没转完.m4a" pending > "$HOME_DIR/transcribe/jobs/没转完.json"; printf "$job" "$d/旧.m4a" failed > "$HOME_DIR/transcribe/jobs/旧.json"
    data() { find "$d"/旧* "$d/没转完.m4a" "$HOME_DIR/transcribe/jobs/旧.json" "$HOME_DIR/models" "$HOME_DIR/config.json" -type f -print0 | sort -z | xargs -0 shasum -a 256; }
    before=$(data)
    go
    if done_update; then ok "${where}：升级完成，提示新版本号，只有一个进程"; else no "${where}：升级没有完成，后面几项不测"; continue; fi
    check "${where}：磁盘上是新版" [ "$(disk_build "$where")" = 1001 ]
    check "${where}：录音、逐字稿、配置、模型、没转成的任务一个字节没变" [ "$before" = "$(data)" ]
    check "${where}：开机自启指向这里，由系统管理" grep -q "$where/$NAME/Contents/MacOS" "$AGENT"
    check "${where}：没有隔离属性" [ -z "$(xattr -lr "$where/$NAME" | grep quarantine)" ]
    check "${where}：新版签名完整" codesign --verify --deep --strict "$where/$NAME"
    check "${where}：没转完的录音，升级后接着转好" wait_for "$d/没转完_逐字稿.txt" "会" 20
    click 好; check "${where}：三项权限和模型都在，不弹引导窗口" wait_log "引导检查：四步都齐" 5
    check "${where}：升级后退出再打开，系统不拦" start_app "$where"
  done
  rm -rf "/Applications/$NAME" "$W/结果" "$HOME_DIR/transcribe"
  check "服务器收到过检查请求" grep -q "^/appcast.xml" "$W/server.log"
  check "请求里没有用户信息（只有通用的名字和系统自带的请求头）" [ "$(grep appcast "$W/server.log" | grep -vc "'User-Agent': 'CallRecorder'")" = 0 ]
  check "网址不带参数" [ -z "$(grep -E '^/[^ ]*\?' "$W/server.log")" ]
}

reject() {   # reject <名称> <窗口里应有的字>：服务器内容已经摆好。点安装后应被拒绝，旧版照常
  start_app "$A"; go
  if wait_ui "$2" 25 && still_old "$A"; then ok "$1（提示：$(grep -- "$2" "$UILOG" | tail -1 | sed 's/^窗口：//; s/｜\[.*//' )）"; else no "$1"; fi
  click 好
}
reject_feed() { start_app "$A"; click 菜单; if wait_ui "$2" 15 && still_old "$A"; then ok "$1（提示：$(grep -- "$2" "$UILOG" | tail -1 | sed 's/^窗口：//; s/｜\[.*//')）"; else no "$1"; fi; click 好; }

拒绝() {
  local unsafe="更新包没有通过安全核对" feed="更新信息没有通过安全核对" zip
  fresh "$A"
  serve evil; reject_feed "别人用自己的密钥签的清单和更新包" "$feed"
  serve good; edit_feed "测试更新内容" "改过的内容"; reject_feed "清单没有签名" "$feed"
  serve good; LC_ALL=C sed -i '' 's/测试更新内容/篡改更新内容/' "$SRV/appcast.xml"; reject_feed "清单签名后被改过" "$feed"
  serve good; edit_feed "$ID" com.example.other; sign_feed; reject_feed "别的软件的清单" "$feed"
  serve old; reject_feed "清单里的版本比现在的旧" "已经是最新版本"
  serve good; cp "$W/feeds/evil/"*.zip "$SRV/"; edit_feed "x" "x"; reject_feed "清单被重写、没有签名" "$feed"
  serve good; zip=$(ls "$SRV"/*.zip); printf 'X' | dd of="$zip" bs=1 seek=5000000 conv=notrunc 2>/dev/null; reject "更新包被改了一个字节" "$unsafe"
  serve good; cp "$W/feeds/evil/CallRecorder-0.5.1.zip" "$SRV/"; reject "更新包换成冒充者签的（同样的 App 身份）" "$unsafe"
  serve good; cp "$W/feeds/old/"*.zip "$SRV/CallRecorder-0.5.1.zip"; reject "更新包换成我们以前发过的旧版" "$unsafe"
  serve good; cp "$W/feeds/old/"*.zip "$SRV/CallRecorder-0.5.1.zip"; resign_zip; reject "清单写新版、包里是旧版（用真密钥签的）" "没有安装\|$unsafe"
  serve good; mkdir "$W/x"; ditto -x -k "$SRV"/*.zip "$W/x"; echo 1 >> "$W/x/$NAME/Contents/Resources/THIRD-PARTY-NOTICES.txt"
  rm "$SRV"/*.zip; ditto -c -k --keepParent "$W/x/$NAME" "$SRV/CallRecorder-0.5.1.zip"; rm -rf "$W/x"; resign_zip; reject "包里的 App 文件损坏（用真密钥签的）" "$unsafe"
  serve good; edit_feed "http://127.0.0.1:$PORT/Call" "http://www.wangshuiju.com/no-such-file/Call"; sign_feed; reject "更新包地址是 http（不是 https）" "更新没有下载完"
  check "http 地址是被系统拦下的，没有发出请求" wait_log "NSURLErrorDomain -1022" 2
}

出错() {
  fresh "$A"; serve good; mode down; start_app "$A"; click 菜单
  check "手动检查，服务器报错：有提示" wait_ui "更新服务器暂时打不开\|连不上更新服务器" 15; click 好
  kill $SRV_PID; wait $SRV_PID 2>/dev/null; sleep 0.3; : > "$UILOG"; click 菜单
  check "手动检查，连不上：有提示" wait_ui "连不上更新服务器" 15; click 好; sleep 0.5
  start_app_due "$A"; sleep 3
  check "自动检查，连不上：不出声" [ ! -s "$UILOG" ]
  serve good; serve_start; sleep 0.5
  mode down; start_app_due "$A"; sleep 2; check "自动检查，服务器报错：不出声" [ ! -s "$UILOG" ]
  mode cut; start_app "$A"; go; check "下载中断：有提示" wait_ui "更新没有下载完" 30; check "下载中断后旧版照常" still_old "$A"
  click 好; sleep 0.5; mode ""; : > "$UILOG"; go; check "再点一次就能更新" done_update

  fresh "$A"; mode slow; start_app "$A"; go; wait_ui "已下载" 10; click 取消; sleep 1; check "下载时取消，旧版照常" still_old "$A"; mode ""

  fresh "$A"; chmod 555 "$A/$NAME"; start_app "$A"; go; check "没有写入权限：有提示" wait_ui "没有权限替换旧版" 10; check "没有写入权限：旧版照常" still_old "$A"; click 好
  stop_app; chmod 755 "$A/$NAME"; rm -rf "$A/$NAME"

  hdiutil create -size 80m -fs APFS -volname xwtt-small "$W/small.dmg" >/dev/null; mkdir "$W/small"; hdiutil attach "$W/small.dmg" -mountpoint "$W/small" -nobrowse >/dev/null
  fresh "$W/small"; start_app "$W/small"; go; check "磁盘空间不够：有提示" wait_ui "磁盘空间不够" 10; check "磁盘空间不够：旧版照常" still_old "$W/small"; click 好
  stop_app; hdiutil detach "$W/small" >/dev/null
}

works() { [[ $(disk_build "$A") =~ ^100[01]$ ]] && codesign --verify --deep "$A/$NAME" && one_process; }
# 录着音点更新，停在「新版备好、等录音结束」。没停住就算失败，不再往下测：这时更新可能已经装完，后面的结果都不可信
ready_while_recording() {   # ready_while_recording <通话秒数> <名称>
  call "in:$1"; wait_log "开始录音" 10 && go && wait_ui "新版本已经准备好" 20 && [[ -n "$(installer_pids)" ]] && return 0
  no "$2：没能停在「正在录音、新版已备好」，后面几项不测"; kill "$CALL" 2>/dev/null; hang_up; return 1
}

打断() {
  fresh "$A"; serve good; mode slow; start_app "$A"; go; wait_ui "已下载" 10; kill -9 "$(pid)"; sleep 4
  check "下载时本程序被杀：自动重开，还是旧版，能用" still_old "$A"; mode ""

  fresh "$A"; start_app "$A"; go; wait_ui "正在核对更新包" 15; check "核对时杀到了安装程序" kill_installer 500
  check "核对时安装程序被杀：有提示" wait_ui "窗口：更新\|窗口：下载\|窗口：没有" 60; check "核对时安装程序被杀：旧版照常" still_old "$A"; click 好

  # 新版已备好、还没替换时。借一段录音让它停在这一步，时机是确定的
  fresh "$A"; start_app "$A"; ready_while_recording 14 "等待录音结束时安装程序被杀" || return
  check "等待录音结束时杀到了安装程序" kill_installer; check "等待录音结束时安装程序被杀：录音没有断，旧版照常" still_old "$A"
  hang_up; wait_log "录音已保存" 20; check "等待录音结束时安装程序被杀：录完有提示" wait_ui "窗口：更新\|窗口：没有\|窗口：上次" 60
  check "等待录音结束时安装程序被杀：旧版完整能用" works; click 好

  # 旧程序已经退出、新版还没换上的那一刻：先冻住安装程序，用户点退出，等旧程序退了再杀掉它
  local p old d; fresh "$A"; start_app "$A"; ready_while_recording 12 "替换前一刻安装程序被杀" || return
  old=$(pid); p=$(installer_pids); kill -STOP $p; hang_up; wait_log "录音已保存" 20
  osascript -e "tell application id \"$ID\" to quit" >/dev/null 2>&1
  for ((d = 0; d < 50; d++)); do kill -0 "$old" 2>/dev/null || break; sleep 0.2; done
  check "旧程序已退出，磁盘上还是旧版" [ "$(kill -0 "$old" 2>/dev/null; echo $?)/$(disk_build "$A")" = 1/1000 ]
  kill -9 $p; sleep 3; [[ -n "$(pid)" ]] || { echo "        没有自动重开，由用户打开"; open -g "$A/$NAME"; sleep 4; }
  check "替换前一刻安装程序被杀：旧版完整能用" works; check "替换前一刻安装程序被杀：重开后有提示" wait_ui "没有装成" 45; click 好

  # 替换本身不到 0.1 秒，是一次原子交换。换完后马上杀，看新版是否完整
  fresh "$A"; start_app "$A"; go; wait_log "开始替换" 30; kill_installer; sleep 4; [[ -n "$(pid)" ]] || { open -g "$A/$NAME"; sleep 4; }
  check "刚换完时安装程序被杀：留下的 App 完整能用（构建 $(disk_build "$A")）" works

  # 上面最后一次可能已装好；单独造一次「没装成」，看重开后有没有提示
  fresh "$A"; defaults write "$ID" UpdateInstallingFrom -array 1000 0.5.0; start_app "$A"
  check "没装成：重开后约半分钟提示" wait_ui "上次的更新没有装成" 40; click 好
}

call() { FAKECALL_OUTPUT="BlackHole 2ch" "$W/FakeCall.app/Contents/MacOS/FakeCall" "$W/s.wav" "$1" >/dev/null 2>&1 & CALL=$!; }
hang_up() { wait "$CALL" 2>/dev/null; }   # 不能用不带参数的 wait：它会连本机服务器一起等
忙碌() {
  local r n
  # 一、录音时点更新
  fresh "$A"; serve good; start_app "$A"; call "in:14"; wait_log "开始录音" 10; r=$(pid); go
  check "录音时点更新：下载好后等着" wait_ui "新版本已经准备好｜正在录音" 20
  check "等待时菜单有说明" menu_is "新版本 0.5.1 已准备好，空下来就安装（当前 0.5.0）"
  check "录音时没有替换、没有重启" [ "$(disk_build "$A")/$(pid)" = "1000/$r" ]
  check "录音结束后自动装好" done_update
  check "录音完整保存，没有被切断" [ "$(grep -c "录音已保存" "$LOG")/$(grep -c "停止录音（冷却到期）" "$LOG")/$(grep -c "丢弃帧=0" "$LOG")" = 1/1/1 ]
  n=$(grep -nE "录音已保存" "$LOG" | cut -d: -f1); check "先保存录音，再替换" [ "$n" -lt "$(grep -n "开始替换" "$LOG" | cut -d: -f1)" ]
  hang_up

  # 二、等着安装时，本程序意外退出又被系统拉起，而电话还在打：不管谁先谁后，最后都要是新版，录音都在
  fresh "$A"; start_app "$A"; call "in:22"; wait_log "开始录音" 10; sleep 6; go
  check "等待安装时意外退出：先停在等录音结束" wait_ui "新版本已经准备好" 20; kill -9 "$(pid)"
  hang_up; check "等待安装时意外退出：最后换成新版，提示版本号" wait_ui "窗口：已更新到 0.5.1" 60
  sleep 4; check "等待安装时意外退出：前后两段录音都保住" [ "$(grep -c "录音已保存" "$LOG")" = 2 ]; grep -o "录音已保存.*" "$LOG" | sed 's/.*（/        一段 /; s/）//'; check "等待安装时意外退出：只有一个进程" one_process

  # 三、等着安装时用户点退出：录音收好，下次打开就是新版
  fresh "$A"; start_app "$A"; call "in:12"; wait_log "开始录音" 10; sleep 4; go
  check "等待安装时退出：先停在等录音结束" wait_ui "新版本已经准备好" 20
  osascript -e "tell application id \"$ID\" to quit" >/dev/null 2>&1; sleep 4; hang_up
  check "等待安装时退出：录音已保存" grep -q "录音已保存" "$LOG"; check "等待安装时退出：已换成新版" [ "$(disk_build "$A")" = 1001 ]
  rm -rf "$W/结果"

  # 四、正在转写、正在下载模型时（真的从网上下，约 240 MB）
  local d="$W/结果/2026-12-19/11-00-00_模拟通话" i; mkdir -p "$d" "$HOME_DIR/transcribe/jobs"; rm -f "$HOME_DIR/transcribe/jobs/"*
  python3 - "$W/s.wav" "$W/long.wav" <<'PY'
import sys, wave
a = wave.open(sys.argv[1]); d = a.readframes(a.getnframes()); b = wave.open(sys.argv[2], 'wb'); b.setparams(a.getparams())
for _ in range(int(600 * a.getframerate() / a.getnframes())): b.writeframes(d)
b.close()
PY
  afconvert -f m4af -d aac "$W/long.wav" "$d/长.m4a"
  echo "{\"audio\":\"$d/长.m4a\",\"app\":\"模拟通话\",\"recordedAt\":\"2026-12-19T03:00:00Z\",\"status\":\"pending\",\"attempts\":0,\"outputs\":[]}" > "$HOME_DIR/transcribe/jobs/长.json"
  fresh "$A"; start_app "$A"; go; check "转写时点更新：下载好后等着" wait_ui "新版本已经准备好｜正在转写" 20; check "转写时没有替换" [ "$(disk_build "$A")" = 1000 ]
  check "转写完自动装好" wait_ui "窗口：已更新到 0.5.1" 120; check "逐字稿已经转好，没有被打断（只有一个 txt）" [ "$(grep -c "转写：.* 完成" "$LOG")/$(ls "$d" | grep -c 逐字稿)" = 1/1 ]
  rm -rf "$W/结果" "$HOME_DIR/transcribe/jobs"
  mv "$HOME_DIR/models" "$W/models-aside"; fresh "$A"; printf 0.5.0 > "$HOME_DIR/.guide-seen"; start_app "$A"; click 下载模型; wait_ui "开始下载模型" 5; sleep 1; go
  check "下载模型时点更新：等着" wait_ui "新版本已经准备好｜正在下载语音转文字模型" 20; check "下载模型时没有替换" [ "$(disk_build "$A")" = 1000 ]
  check "模型装好后自动更新" wait_ui "窗口：已更新到 0.5.1" 300; check "模型完整" [ "$(stat -f %z "$HOME_DIR"/models/*/model.int8.onnx)" = 239233841 ]
  rm -rf "$HOME_DIR/models"; mv "$W/models-aside" "$HOME_DIR/models"; printf 0.5.0 > "$HOME_DIR/.guide-seen"
}

提醒() {
  fresh "$A"; serve good; start_app_due "$A"
  check "自动查到新版：弹一次，不抢焦点" wait_ui "有新版本 0.5.1.*不抢焦点" 10; click 以后再说; sleep 0.5
  check "菜单变成「有新版本」" menu_is "有新版本 0.5.1（当前 0.5.0）"
  stop_app; make_app "$A" 0.5.0 1000; start_app_due "$A"; wait_log "提醒过了" 10
  check "重开后再查到同一版：不再弹" [ ! -s "$UILOG" ]; check "重开后菜单仍有提示" menu_is "有新版本 0.5.1（当前 0.5.0）"
  serve good2; stop_app; make_app "$A" 0.5.0 1000; start_app_due "$A"; check "又有更新的版本：再提醒一次" wait_ui "有新版本 0.5.2.*不抢焦点" 10; click 以后再说
  serve good; fresh "$A"; call "in:8"; sleep 1; start_app_due "$A"; wait_log "发现新版本" 10; sleep 1
  check "录音时自动查到新版：先不弹" [ ! -s "$UILOG" ]; check "录音结束后再弹" wait_ui "有新版本 0.5.1.*不抢焦点" 25; click 以后再说; hang_up
  sleep 0.5; : > "$UILOG"   # 等「以后再说」被取走，不然会被下一次点击覆盖；再清掉这次弹窗的记录，不然 go 会当成新窗口
  go; check "从提醒升级" done_update; click 好; sleep 0.5; : > "$UILOG"; click 菜单; check "升级后再检查：已是最新" wait_ui "已经是最新版本" 10; click 好
  check "升级后菜单恢复" menu_is "检查更新（当前 0.5.1）"; rm -rf "$W/结果"
}

引导() {   # 这一组会真的弹一次引导窗口
  fresh "$A"; serve good; mv "$HOME_DIR/models" "$W/models-aside"; start_app "$A"; go
  check "缺模型时升级：先提示已更新" done_update; check "关掉提示前不弹引导窗口" [ -z "$(grep 引导检查 "$LOG" | tail -n +2)" ]
  click 好; check "关掉提示后，引导窗口弹一次" wait_log "引导检查：还差.*[^过]$" 5; sleep 1
  stop_app; open -g "$A/$NAME"; check "再次打开：不再弹" wait_log "引导检查：还差.*这个版本已经弹过" 15
  stop_app; mv "$W/models-aside" "$HOME_DIR/models"; printf 0.5.0 > "$HOME_DIR/.guide-seen"
}

for G in "${GROUPS_[@]}"; do echo "== $G"; "$G"; done
[[ $FAILED == 0 ]] && echo "全部通过" || { echo "有失败"; exit 1; }
