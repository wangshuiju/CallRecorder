#!/bin/bash
# 转写测试：逐字稿格式（一个 txt，开头是会议基础信息）、断点接着转、已有逐字稿不覆盖、坏录音、重试、录音同名、模型损坏、并发。用系统语音合成的假录音，全部在临时目录里做。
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
add() {   # add <实例> <时间> <m4a> [已失败次数] [录音信息 meta 的 JSON]
  local d; d=$(dir "$1" "$2"); mkdir -p "$d"; [[ -n "$3" ]] && cp "$3" "$d/$2.m4a"
  echo "{\"audio\":\"$d/$2.m4a\",\"app\":\"微信\",\"recordedAt\":\"2026-01-02T0${2:1:1}:00:00Z\",\"status\":\"pending\",\"attempts\":${4:-0},\"outputs\":[]${5:+,\"meta\":$5}}" > "$T/$1/transcribe/jobs/$2.json"
}
# 0.5.3 起录音信息记在任务里。字段和 0.5.2 及更早录音旁边的 .json 一样
meta() {   # meta <软件> <开始> <结束>
  echo "{\"audioFile\":\"\",\"app\":\"$1\",\"bundleID\":\"\",\"start\":\"$2\",\"end\":\"$3\",\"durationSeconds\":60,\"activeSeconds\":55,\"sampleRate\":48000,\"channels\":2,\"mixed\":true,\"micDevice\":\"\",\"micDeviceChanges\":0,\"micPeakDb\":\"\",\"remotePeakDb\":\"\",\"stopReason\":\"\",\"transcriptDir\":\"\"}"
}
# 结果文件夹里用户看得到的文件（不含隐藏文件），一行一个
visible() { ls "$1"; }
run() { CALLRECORDER_HOME="$T/$1" "$BIN" --transcribe >/dev/null 2>&1; }
job() { python3 -c 'import json,sys; print(json.load(open(sys.argv[1])).get(sys.argv[2], ""))' "$T/$1/transcribe/jobs/$2.json" "$3"; }
# 每句的数量都不同，按顺序取出来比，就能查出重复和丢失。断点处切句起点略有差别，个别同音字可能不同，不比整句
amounts() { grep -oE '[0-9]+件' "$1"; }

home a; home b; home c; home d
resume() {
  # 录音信息在任务里（0.5.3 起）。开始、结束按本机时区显示：01:00:05Z → 本机时间
  add a 01-00-00 "$T/v.m4a" 0 "$(meta 企业微信 2026-01-02T01:00:05Z 2026-01-02T01:01:10Z)"
  run a
  local full; full="$(dir a 01-00-00)/01-00-00_逐字稿.txt"
  check "20 句全部转出" test "$(grep -cE "[0-9]+件" "$full")" == 20
  check "只出一个逐字稿 txt，没有 .md、.json：$(visible "$(dir a 01-00-00)" | tr '\n' ' ')" \
    test "$(visible "$(dir a 01-00-00)")" == "$(printf '01-00-00.m4a\n01-00-00_逐字稿.txt')"
  local s e; s=$(date -r "$(date -j -u -f %FT%TZ 2026-01-02T01:00:05Z +%s)" +%H:%M:%S); e=$(date -r "$(date -j -u -f %FT%TZ 2026-01-02T01:01:10Z +%s)" +%H:%M:%S)
  check "开头是会议基础信息（软件、日期、开始、结束、时长、录音文件）" bash -c '[[ "$(head -n 6 "$1")" == "会议基础信息
软件：企业微信
日期：2026-01-02
开始时间：$2
结束时间：$3
时长："* ]] && grep -qx "录音文件：01-00-00.m4a" "$1"' _ "$full" "$s" "$e"
  check "会议基础信息后空一行，接着是带时间戳的正文" bash -c 'awk "NF==0{print NR; exit}" "$1" | { read n; sed -n "$((n + 1))p" "$1" | grep -qE "^\[[0-9]{2}:[0-9]{2}\] "; }' _ "$full"
  check "没有 Markdown 符号（# 标题、反引号、- 列表）" bash -c '! grep -qE "^#|\`|^- " "$1"' _ "$full"
  check "没有摘要、待办标题" bash -c "! grep -qE '摘要|待办' '$full'"
  echo "        逐字稿开头："; head -n 11 "$full" | sed 's/^/        | /'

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
  # 8 0.5.2 写的 _逐字稿.md  9 0.5.2 的录音：信息在录音旁边的 .json，还没转
  add c 01-00-00 "$T/v.m4a"; echo "旧逐字稿" > "$(dir c 01-00-00)/01-00-00.md"
  add c 02-00-00 ""
  head -c 100000 "$T/v.m4a" > "$T/broken.m4a"; add c 03-00-00 "$T/broken.m4a"
  add c 04-00-00 "$T/v.m4a" 3
  add c 05-00-00 "$T/v.m4a"
  add c 06-00-00 "$T/v.m4a"; echo "手改过的逐字稿" > "$(dir c 06-00-00)/06-00-00_逐字稿.txt"
  add c 08-00-00 "$T/v.m4a"; echo "0.5.2 的逐字稿" > "$(dir c 08-00-00)/08-00-00_逐字稿.md"
  add c 09-00-00 "$T/v.m4a"; meta 钉钉 2026-01-02T09:00:00Z 2026-01-02T09:01:05Z > "$(dir c 09-00-00)/09-00-00.json"
  local before; before=$(cd "$T/c/结果" && find . -type f -exec shasum -a 256 {} + | sort)
  run c
  check "已有逐字稿：不重转" test "$(job c 01-00-00 status)" == done -a ! -e "$(dir c 01-00-00)/01-00-00_逐字稿.txt"
  check "已有新名字的逐字稿：不重转、不覆盖" test "$(job c 06-00-00 status)" == done -a "$(cat "$(dir c 06-00-00)/06-00-00_逐字稿.txt")" == 手改过的逐字稿 -a ! -e "$(dir c 06-00-00)/06-00-00_逐字稿.md"
  check "录音被用户删了：跳过，不算失败" test "$(job c 02-00-00 status)" == skipped
  check "录音损坏：标为失败，有原因（$(job c 03-00-00 lastError)）" test "$(job c 03-00-00 status)" == failed
  check "反复意外退出：标为失败（$(job c 04-00-00 lastError)）" test "$(job c 04-00-00 status)" == failed
  check "前面的失败不影响后面的录音" test "$(job c 05-00-00 status)" == done
  check "任务里没有录音信息时，从文件夹名取软件、日期、开始时间" bash -c 'head -n 4 "$1" | tr "\n" " " | grep -q "^会议基础信息 软件：微信 日期：2026-01-02 开始时间：05:00:00 "' _ "$(dir c 05-00-00)/05-00-00_逐字稿.txt"
  check "已有 0.5.2 的 _逐字稿.md：不重转、不另写 txt" test "$(job c 08-00-00 status)" == done -a ! -e "$(dir c 08-00-00)/08-00-00_逐字稿.txt"
  check "0.5.2 的录音：照常转，按新格式出，软件取旁边旧 .json 里的" bash -c 'sed -n 2p "$1" | grep -qx "软件：钉钉" && grep -q "^结束时间：" "$1"' _ "$(dir c 09-00-00)/09-00-00_逐字稿.txt"
  check "0.5.2 的录音：不另写 .md" test ! -e "$(dir c 09-00-00)/09-00-00_逐字稿.md"
  check "原有文件（含旧 .md、.json）逐个字节都没变，也没删" test -z "$(comm -23 <(echo "$before") <(cd "$T/c/结果" && find . -type f -exec shasum -a 256 {} + | sort))"
  # 重试：坏录音换成好的，点菜单「重试」= --transcribe-retry
  cp "$T/v.m4a" "$(dir c 03-00-00)/03-00-00.m4a"
  CALLRECORDER_HOME="$T/c" "$BIN" --transcribe-retry >/dev/null 2>&1
  check "重试：没转成的重新转好，按新格式出" bash -c 'test "$(head -n 1 "$1")" == 会议基础信息 && grep -qE "[0-9]+件" "$1"' _ "$(dir c 03-00-00)/03-00-00_逐字稿.txt"
  check "重试：只出一个 txt" test "$(visible "$(dir c 03-00-00)")" == "$(printf '03-00-00.m4a\n03-00-00_逐字稿.txt')"
  # 模型坏了
  add c 07-00-00 "$T/v.m4a"; printf x | dd of="$T/c/$M/model.int8.onnx" bs=1 seek=1000 conv=notrunc 2>/dev/null
  run c; check "模型损坏：不用它转写" test $? == 3 -a ! -e "$T/c/$M/model.int8.onnx"
  check "模型损坏：录音留在队列里" test "$(job c 07-00-00 status)" == pending
}
same() {
  # 不同文件夹里的录音同名（同一分钟里挂断又重拨）：两个都要转，各写各的
  local d1="$T/d/结果/$DAY/10-00-05_微信" d2="$T/d/结果/$DAY/10-00-50_微信"
  mkdir -p "$d1" "$d2"; cp "$T/v.m4a" "$d1/同名.m4a"; cp "$T/v.m4a" "$d2/同名.m4a"
  CALLRECORDER_HOME="$T/d" "$BIN" --transcribe-add "$d1/同名.m4a" "$d2/同名.m4a" >/dev/null 2>&1
  check "录音同名：两个任务文件分开记" test -e "$T/d/transcribe/jobs/同名.json" -a -e "$T/d/transcribe/jobs/同名_2.json"
  check "录音同名：两个都转好" bash -c 'grep -qE "[0-9]+件" "$1" && grep -qE "[0-9]+件" "$2"' _ "$d1/同名_逐字稿.txt" "$d2/同名_逐字稿.txt"
  check "录音同名：开始时间各是各的" bash -c 'grep -qx "开始时间：10:00:05" "$1" && grep -qx "开始时间：10:00:50" "$2"' _ "$d1/同名_逐字稿.txt" "$d2/同名_逐字稿.txt"
  CALLRECORDER_HOME="$T/d" "$BIN" --transcribe-add "$d2/同名.m4a" >/dev/null 2>&1
  check "录音同名：同一个录音再加一次，不重复入队" test ! -e "$T/d/transcribe/jobs/同名_3.json"
}
resume & J1=$!; odd & J2=$!; same & J3=$!; wait $J1; wait $J2; wait $J3
if [[ -e "$T/FAILED" ]]; then echo "有失败"; exit 1; fi
echo "全部通过"
