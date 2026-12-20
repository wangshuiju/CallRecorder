# 在线更新测试共用的函数。由 test-update.sh 载入。
# 测试版有独立的 bundle id、配置、日志、自启服务和更新密钥，不碰正式版。更新窗口换成写日志的替身，不弹窗。
ID=com.wangshuiju.callrecorder.testupd
PORT=18491
NAME=小望听听升级测试版.app
W="$PWD/build/update-test"; SRV="$W/srv"
HOME_DIR="$HOME/Library/Application Support/$ID"; LOG="$HOME/Library/Logs/$ID.log"; UILOG="$HOME_DIR/update-ui.log"
AGENT="$HOME/Library/LaunchAgents/$ID.plist"; SVC="gui/$(id -u)/$ID"
TOOLS=$(./scripts/fetch-sparkle.sh)/bin
FAILED=0
ok() { echo "通过  $1"; }
no() { echo "失败  $1"; FAILED=1; tail -4 "$UILOG" 2>/dev/null | sed 's/^/        窗口> /'; tail -5 "$LOG" 2>/dev/null | sed 's/^/        日志> /'; }
check() { local n=$1; shift; if "$@"; then ok "$n"; else no "$n"; fi; }
resign() { codesign --force --sign - --identifier "$ID" -r="designated => identifier \"$ID\"" "$1" 2>/dev/null; }

build_base() {   # 正式代码，只把更新窗口换成替身；只编本机架构
  rm -rf "$W"; mkdir -p "$SRV" "$W/FakeCall.app/Contents/MacOS"
  swift scripts/make-update-key.swift "$W/key.env" > "$W/pub" &        # 临时密钥，测完随目录删除
  swift scripts/make-update-key.swift "$W/other.env" > "$W/otherpub" & # 另一把，扮演冒充者
  cp -Rc "${1:-build/小望听听.app}" "$W/base.app"
  xcrun swiftc -O tests/FakeCall/main.swift -o "$W/FakeCall.app/Contents/MacOS/FakeCall" 2>/dev/null &
  xcrun swiftc -O -whole-module-optimization -swift-version 5 -target "$(uname -m)-apple-macos15.0" Sources/*.swift Update/Updater.swift tests/UpdateWindowStub.swift \
    -F "$TOOLS/.." -framework Sparkle -Xlinker -rpath -Xlinker @executable_path/../Frameworks -o "$W/stub" &
  wait
  rm "$W/base.app/Contents/MacOS/小望听听"; mv "$W/stub" "$W/base.app/Contents/MacOS/小望听听"
}
make_app() {   # make_app <目录> <版本> <构建号> [公钥文件]
  local a="$1/$NAME" p="$1/$NAME/Contents/Info.plist" k
  rm -rf "$a"; mkdir -p "$1"; ditto "$W/base.app" "$a"
  mv "$a/Contents/MacOS/小望听听" "$a/Contents/MacOS/小望听听升级测试版"
  for k in CFBundleName CFBundleDisplayName CFBundleExecutable; do plutil -replace $k -string 小望听听升级测试版 "$p"; done
  plutil -replace CFBundleIdentifier -string "$ID" "$p"
  plutil -replace CFBundleShortVersionString -string "$2" "$p"
  plutil -replace CFBundleVersion -string "$3" "$p"
  plutil -replace SUFeedURL -string "http://127.0.0.1:$PORT/appcast.xml" "$p"
  plutil -replace SUPublicEDKey -string "$(cat "${4:-$W/pub}")" "$p"
  # 只放行 127.0.0.1 的 http，别的地址仍然只许 https，和正式版一样
  plutil -replace NSAppTransportSecurity -json '{"NSExceptionDomains":{"127.0.0.1":{"NSExceptionAllowsInsecureHTTPLoads":true}}}' "$p"
  resign "$a"
}
key() { sed -n 's/^SPARKLE_PRIVATE_KEY=//p' "$W/${1:-key}.env"; }
pack() {   # pack <名字> <版本> <构建号> [密钥名] [公钥文件]：做好一份更新（清单和更新包）存到 $W/feeds/<名字>
  make_app "$W/pkg-$1" "$2" "$3" "${5:-}"
  printf -- '- 测试更新内容\n' > "$W/notes-$1.txt"
  ./scripts/make-update.sh "$W/pkg-$1/$NAME" "$W/feeds/$1" "$W/notes-$1.txt" "$W/${4:-key}.env" "http://127.0.0.1:$PORT/" >/dev/null || echo "做更新包失败：$1"
  rm -rf "$W/pkg-$1"
}
serve() { rm -rf "$SRV"; cp -Rc "$W/feeds/$1" "$SRV"; }   # 让服务器提供这一份
edit_feed() { python3 - "$SRV/appcast.xml" "$@" <<'PY'   # edit_feed 旧 新 [旧 新…]：改清单内容，去掉原签名
import re, sys
p = sys.argv[1]; s = re.sub(r'<!-- sparkle-sign.*?-->\n?', '', open(p).read(), flags=re.S)
for a, b in zip(sys.argv[2::2], sys.argv[3::2]):
    assert a in s, a
    s = s.replace(a, b)
open(p, 'w').write(s)
PY
}
sign_feed() { key "${1:-}" | "$TOOLS/sign_update" --ed-key-file - "$SRV/appcast.xml" >/dev/null; }
resign_zip() {   # 改过更新包之后，用真密钥重签更新包和清单（扮演「我们自己发错了包」）
  local zip sig old; zip=$(ls "$SRV"/*.zip); sig=$(key | "$TOOLS/sign_update" -p --ed-key-file - "$zip")
  old=$(grep -o 'length="[0-9]*" type="application/octet-stream" sparkle:edSignature="[^"]*"' "$SRV/appcast.xml")
  edit_feed "$old" "length=\"$(stat -f %z "$zip")\" type=\"application/octet-stream\" sparkle:edSignature=\"$sig\"" "$@"; sign_feed
}
mode() { if [[ -n "${1:-}" ]]; then echo "$1" > "$SRV/mode"; else rm -f "$SRV/mode"; fi; }

pid() { launchctl print "$SVC" 2>/dev/null | awk '$1 == "pid" {print $3; exit}'; }
all_pids() { ps -axo pid=,command= | awk -v n="$NAME/Contents/MacOS/小望听听升级测试版" 'index($0, n) && !/awk/ {print $1}'; }
installer_pids() {   # Sparkle 的两个进程：Autoupdate（核对和替换，从测试版 App 里运行）、Updater（重新打开，从缓存目录运行）
  ps -axo pid=,command= | awk -v a="/$NAME/Contents/Frameworks/Sparkle.framework/" -v b="Caches/$ID/" '(index($0, a) || index($0, b)) && !/awk/ {print $1}'; }
kill_installer() {   # 等安装程序出现再强行结束，真的杀到了才算成功
  local i p n=0
  for ((i = 0; i < 500; i++)); do
    for p in $(installer_pids); do kill -9 "$p" 2>/dev/null && n=$((n + 1)); done
    [[ $n -gt 0 ]] && return 0; sleep 0.02
  done; return 1
}
one_process() {   # 只剩由系统管理的那一个。刚重开时交接进程要一两秒才退，最多等 5 秒
  local i; for ((i = 0; i < 25; i++)); do [[ $(all_pids) == "$(pid)" && -n "$(pid)" ]] && return 0; sleep 0.2; done; return 1; }
stop_app() {
  launchctl bootout "$SVC" 2>/dev/null
  local p i; for p in $(installer_pids) $(all_pids); do kill "$p" 2>/dev/null; done
  for ((i = 0; i < 50; i++)); do [[ -z "$(all_pids)$(installer_pids)" ]] && ! launchctl print "$SVC" >/dev/null 2>&1 && break; sleep 0.1; done
  rm -f "$AGENT" "$HOME_DIR/update-click"; rm -rf "$HOME/Library/Caches/$ID"   # 没被取走的点击不能留给下一次
}
wait_for() { local i; for ((i = 0; i < ${3:-20} * 5; i++)); do grep -q -- "$2" "$1" 2>/dev/null && return 0; sleep 0.2; done; return 1; }
wait_ui() { wait_for "$UILOG" "$1" "${2:-20}"; }
wait_log() { wait_for "$LOG" "$1" "${2:-20}"; }
click() { echo "$1" > "$HOME_DIR/click.tmp"; mv "$HOME_DIR/click.tmp" "$HOME_DIR/update-click"; }
clear_logs() { : > "$UILOG"; : > "$LOG"; }
launch() { mkdir -p "$HOME_DIR"; clear_logs; open -g "$1/$NAME"; wait_log "分钟后自动检查\|发现新版本\|没有新版本\|没有完成" 20; }
start_app() { stop_app; defaults write "$ID" SULastCheckTime -date "$(date -u +%FT%TZ)"; launch "$1"; }        # 当作刚检查过，不会自动查
start_app_due() { stop_app; defaults write "$ID" SULastCheckTime -date 2020-01-01T00:00:00Z; launch "$1"; }       # 当作一天没查了，启动就自动查
fresh() { stop_app; defaults delete "$ID" 2>/dev/null; make_app "$1" 0.5.0 1000; }                      # 放一份旧版，忘掉更新记录
disk_build() { /usr/libexec/PlistBuddy -c "Print :CFBundleVersion" "$1/$NAME/Contents/Info.plist"; }
still_old() { [[ $(disk_build "$1") == 1000 ]] && one_process; }
menu_is() { click 看菜单; wait_ui "菜单：$1" 5; }
