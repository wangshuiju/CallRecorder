#!/bin/bash
# 模型下载测试：换源、续传、断网、取消、磁盘不够、文件损坏、半截文件。全部在临时目录里做，不碰正式配置。
# 用法：tests/test-model.sh <放着 tokens.txt 和 model.int8.onnx 的目录> [--real]（加 --real 再从两个真实来源各下一次）
set -uo pipefail
cd "$(dirname "$0")/.."
BIN="$PWD/build/小望听听.app/Contents/MacOS/小望听听转写"
SRC=$1
T=$(mktemp -d /tmp/xwtt-model.XXXX)
PORT=18473
python3 tests/model-server.py "$SRC" $PORT > "$T/server.log" 2>&1 & SRV=$!
trap 'kill $SRV; hdiutil detach "$T/small" >/dev/null 2>&1; rm -rf "$T"' EXIT
sleep 1
U=http://127.0.0.1:$PORT
M=models/sense-voice-small-int8-2024-07-17
run() { CALLRECORDER_HOME="$T/$1" CALLREC_MODEL_SOURCES=$2 "$BIN" --install-model > "$T/$1.out" 2>/dev/null; echo $? > "$T/$1.rc"; }
installed() { [[ -f "$T/$1/$M/model.int8.onnx" && -f "$T/$1/$M/tokens.txt" ]]; }
ok() { echo "通过  $1"; }
no() { echo "失败  $1：$(grep ERROR "$T/$2.out")"; grep ERROR "$T/$2/CallRecorder.log" | sed 's/^/      /'; touch "$T/FAILED"; }
want_ok() { if [[ $(cat "$T/$2.rc") == 0 ]] && installed "$2"; then ok "$1"; else no "$1" "$2"; fi; }
want_err() {   # 名称 目录 应有的提示
  if [[ $(cat "$T/$2.rc") == 1 && ! -f "$T/$2/$M/model.int8.onnx" ]] && grep -q "ERROR .*$3" "$T/$2.out"; then
    ok "$1（提示：$(grep ERROR "$T/$2.out" | cut -c7-)）"; else no "$1" "$2"; fi
}
part_size() { stat -f %z "$T/$1/$M/model.int8.onnx.part" 2>/dev/null || echo 0; }

JOBS=()
bg() { "$@" & JOBS+=($!); }
good()  { run good $U/good; want_ok "正常下载" good; }
swap()  { run swap $U/e500,$U/good; want_ok "第一个来源报错，换第二个" swap; }
swap2() { run swap2 http://127.0.0.1:1,$U/good; want_ok "第一个来源连不上，换第二个" swap2; }
swap3() { run swap3 $U/bad,$U/good; want_ok "第一个来源内容是坏的，换第二个" swap3; }
drop()  { run drop $U/drop; want_ok "网络时断时续，自动接着下" drop; }
offline() { run offline http://127.0.0.1:1,http://no-such-host.invalid; want_err "断网" offline "网络不通"; }
bad()   { run bad $U/bad; want_err "内容损坏（大小对，sha256 不对）" bad "文件不完整"; }
short() { run short $U/short; want_err "只有半截" short "文件不完整"; }
html()  { run html $U/html; want_err "被网页登录拦截" html "文件不完整"; }
stopped() {   # 下到一半被强制结束，再来一次从断点续
  CALLRECORDER_HOME="$T/stopped" CALLREC_MODEL_SOURCES=$U/slow "$BIN" --install-model > "$T/stopped.out" 2>/dev/null & local pid=$!
  sleep 4; kill -9 $pid; wait $pid 2>/dev/null
  local half; half=$(part_size stopped)
  if installed stopped || [[ $half == 0 ]]; then no "强制结束后，半截文件不算装好" stopped; else ok "强制结束后，半截文件不算装好（已下 $((half / 1000000)) MB）"; fi
  run stopped $U/good; want_ok "再次下载能完成" stopped
  if grep -q "/good/model.int8.onnx bytes=$half-" "$T/server.log"; then ok "是从断点续传的"; else no "是从断点续传的" stopped; fi
}
stale() { mkdir -p "$T/stale/$M"; head -c 1000000 /dev/zero > "$T/stale/$M/model.int8.onnx.part"
  run stale $U/good,$U/good; want_ok "上次的半截文件是坏的，重新下" stale; }
norange() { mkdir -p "$T/norange/$M"; head -c 1000000 "$SRC/model.int8.onnx" > "$T/norange/$M/model.int8.onnx.part"
  run norange $U/norange; want_ok "对方不支持续传，从头下" norange; }
small() { hdiutil create -size 120m -fs HFS+ -volname xwtt-small "$T/small.dmg" >/dev/null; mkdir "$T/small"
  hdiutil attach "$T/small.dmg" -mountpoint "$T/small" -nobrowse >/dev/null
  run small $U/good; want_err "磁盘不够" small "磁盘空间不够"; }
cn() { run cn https://modelscope.cn/models/pengzhendong/sherpa-onnx-sense-voice-zh-en-ja-ko-yue/resolve/master; want_ok "真实来源：ModelScope" cn; }
hf() { run hf https://huggingface.co/csukuangfj/sherpa-onnx-sense-voice-zh-en-ja-ko-yue-2024-07-17/resolve/main; want_ok "真实来源：Hugging Face" hf; }

for C in good swap swap2 swap3 drop offline bad short html stopped stale norange small; do bg $C; done
if [[ "${2:-}" == --real ]]; then bg cn; bg hf; fi
for J in "${JOBS[@]}"; do wait "$J"; done
if [[ -e "$T/FAILED" ]]; then echo "有失败"; exit 1; fi
echo "全部通过"
