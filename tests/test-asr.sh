#!/bin/bash
# 转写测试：断点接着转、已有逐字稿不覆盖、坏录音、模型损坏、并发。用系统语音合成的假录音，全部在临时目录里做。
# 用法：tests/test-asr.sh <放着 tokens.txt 和 model.int8.onnx 的目录>    需要 ffmpeg 和中文语音 Tingting
set -uo pipefail
cd "$(dirname "$0")/.."
BIN="$PWD/build/小望听听.app/Contents/MacOS/小望听听转写"
SRC=$1
T=$(mktemp -d /tmp/xwtt-asr.XXXX)
trap 'rm -rf "$T"' EXIT
M=models/sense-voice-small-int8-2024-07-17
for I in $(seq 1 20); do echo "第${I}句，请把合同明天上午交给客户，数量是$((I * 37))件。[[slnc 900]]"; done > "$T/words.txt"
say -v Tingting -f "$T/words.txt" -o "$T/v.aiff"
ffmpeg -v error -i "$T/v.aiff" -ac 2 -ar 48000 -c:a aac -b:a 64k "$T/v.m4a"

ok() { echo "通过  $1"; }
no() { echo "失败  $1"; touch "$T/FAILED"; }
check() { local name=$1; shift; if "$@"; then ok "$name"; else no "$name"; fi; }
home() {   # home <名字>：建一个装好模型的测试实例
  mkdir -p "$T/$1/models" "$T/$1/transcribe/jobs" "$T/$1/结果"
  cp -cR "$SRC" "$T/$1/$M" 2>/dev/null || cp -R "$SRC" "$T/$1/$M"
  echo "{\"outputRoot\":\"$T/$1/结果\"}" > "$T/$1/config.json"
}
DAY=2026-01-02
dir() { echo "$T/$1/结果/$DAY/$2_微信"; }          # dir <实例> <时间>
add() {   # add <实例> <时间> <m4a> [已失败次数]
  local d; d=$(dir "$1" "$2"); mkdir -p "$d"; [[ -n "$3" ]] && cp "$3" "$d/$2.m4a"
  echo "{\"audio\":\"$d/$2.m4a\",\"app\":\"微信\",\"recordedAt\":\"2026-01-02T0${2:1:1}:00:00Z\",\"status\":\"pending\",\"attempts\":${4:-0},\"outputs\":[]}" > "$T/$1/transcribe/jobs/$2.json"
}
run() { CALLRECORDER_HOME="$T/$1" "$BIN" --transcribe >/dev/null 2>&1; }
job() { python3 -c 'import json,sys; print(json.load(open(sys.argv[1])).get(sys.argv[2], ""))' "$T/$1/transcribe/jobs/$2.json" "$3"; }
# 每句的数量都不同，按顺序取出来比，就能查出重复和丢失。断点处切句起点略有差别，个别同音字可能不同，不比整句
amounts() { grep -oE '[0-9]+件' "$1"; }

home a; home b; home c
resume() {
  add a 01-00-00 "$T/v.m4a"; run a
  local full; full="$(dir a 01-00-00)/01-00-00_逐字稿.txt"
  check "20 句全部转出" test "$(grep -c 件 "$full")" == 20
  check "md 没有摘要、待办标题" bash -c "! grep -qE '摘要|待办' '${full%.txt}.md'"
  # 转到一半强制结束，断点文件末尾再补半行（模拟断电），然后接着转
  add b 01-00-00 "$T/v.m4a"
  CALLRECORDER_HOME="$T/b" "$BIN" --transcribe >/dev/null 2>&1 & local pid=$!
  local part="$T/b/transcribe/parts/01-00-00.jsonl"
  for _ in $(seq 200); do [[ -f "$part" && $(wc -l < "$part") -ge 8 ]] && break; sleep 0.1; done
  # 同时再开一个：应该马上退出，不重复转
  run b; check "已有一个在转，第二个马上退出" test $? == 75
  kill -9 $pid; wait $pid 2>/dev/null
  local n; n=$(wc -l < "$part" | tr -d ' ')
  printf '{"start":99' >> "$part"
  check "强制结束时还没有逐字稿（已转 $n 句）" test ! -e "$(dir b 01-00-00)/01-00-00_逐字稿.txt"
  run b
  check "是从断点接着转的" grep -q "接着转" "$T/b/CallRecorder.log"
  check "接着转的结果和一次转完的逐句对得上，不重复、不丢" diff <(amounts "$full") <(amounts "$(dir b 01-00-00)/01-00-00_逐字稿.txt")
  check "转完后删掉断点文件" test ! -e "$part"
}
odd() {
  # 1 已有逐字稿（旧名字；06 是新名字）  2 录音被删  3 录音损坏  4 连续 3 次意外退出  5 正常
  add c 01-00-00 "$T/v.m4a"; echo "旧逐字稿" > "$(dir c 01-00-00)/01-00-00.md"
  add c 02-00-00 ""
  head -c 100000 "$T/v.m4a" > "$T/broken.m4a"; add c 03-00-00 "$T/broken.m4a"
  add c 04-00-00 "$T/v.m4a" 3
  add c 05-00-00 "$T/v.m4a"
  add c 06-00-00 "$T/v.m4a"; echo "手改过的逐字稿" > "$(dir c 06-00-00)/06-00-00_逐字稿.txt"
  local before; before=$(cd "$T/c/结果" && find . -type f -exec shasum -a 256 {} + | sort)
  run c
  check "已有逐字稿：不重转" test "$(job c 01-00-00 status)" == done -a ! -e "$(dir c 01-00-00)/01-00-00_逐字稿.txt"
  check "已有新名字的逐字稿：不重转、不覆盖" test "$(job c 06-00-00 status)" == done -a "$(cat "$(dir c 06-00-00)/06-00-00_逐字稿.txt")" == 手改过的逐字稿 -a ! -e "$(dir c 06-00-00)/06-00-00_逐字稿.md"
  check "录音被用户删了：跳过，不算失败" test "$(job c 02-00-00 status)" == skipped
  check "录音损坏：标为失败，有原因（$(job c 03-00-00 lastError)）" test "$(job c 03-00-00 status)" == failed
  check "反复意外退出：标为失败（$(job c 04-00-00 lastError)）" test "$(job c 04-00-00 status)" == failed
  check "前面的失败不影响后面的录音" test "$(job c 05-00-00 status)" == done
  check "原有文件逐个字节都没变" test -z "$(comm -23 <(echo "$before") <(cd "$T/c/结果" && find . -type f -exec shasum -a 256 {} + | sort))"
  # 模型坏了
  add c 07-00-00 "$T/v.m4a"; printf x | dd of="$T/c/$M/model.int8.onnx" bs=1 seek=1000 conv=notrunc 2>/dev/null
  run c; check "模型损坏：不用它转写" test $? == 3 -a ! -e "$T/c/$M/model.int8.onnx"
  check "模型损坏：录音留在队列里" test "$(job c 07-00-00 status)" == pending
}
resume & J1=$!; odd & J2=$!; wait $J1; wait $J2
if [[ -e "$T/FAILED" ]]; then echo "有失败"; exit 1; fi
echo "全部通过"
