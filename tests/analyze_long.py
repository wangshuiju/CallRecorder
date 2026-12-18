#!/usr/bin/env python3
"""长录音测试分析：时长核对、分段接缝相位检查、资源曲线，输出本地 HTML 报告。

用法：analyze_long.py <测试实例 home 目录> <合并后的 m4a> <分段秒数> <输出 html> [kill 测试结果文本]
home 目录里需有 longtest 产生的 samples.csv 和 CallRecorder.log。
右声道应为连续 1kHz 正弦（FakeCall 播 tone60.wav），用过零间隔检查是否丢帧 / 重复帧。
"""
import datetime, html, os, re, subprocess, sys, tempfile
import numpy as np

home, m4a, seg_sec, out = sys.argv[1], sys.argv[2], float(sys.argv[3]), sys.argv[4]
kill_text = open(sys.argv[5]).read() if len(sys.argv) > 5 else ""

# ---------- 日志时间线 ----------
log = open(os.path.join(home, "CallRecorder.log"), encoding="utf-8").read().splitlines()
def ts(pattern):
    for line in log:
        if pattern in line:
            return datetime.datetime.strptime(line[:23], "%Y-%m-%d %H:%M:%S.%f")
    return None
t_start, t_idle, t_stop = ts("开始录音"), ts("放开麦克风"), ts("停止录音")
segment_switches = sum("切换到分段" in l for l in log)
dropped = re.search(r"丢弃帧=(\d+)", "\n".join(log))
dropped = int(dropped.group(1)) if dropped else -1

# ---------- 文件时长 ----------
info = subprocess.run(["afinfo", m4a], capture_output=True, text=True).stdout
container = float(re.search(r"estimated duration: ([\d.]+)", info).group(1))
size_mb = os.path.getsize(m4a) / 1e6
wall = (t_stop - t_start).total_seconds()
priming = 2112 / 48000

# ---------- 相位连续性（右声道 1kHz） ----------
tmp = tempfile.mktemp(suffix=".caf")
subprocess.run(["afconvert", "-f", "caff", "-d", "LEI16", m4a, tmp], check=True)
raw = np.memmap(tmp, dtype="<i2", mode="r")
# CAF：找 data 块
b = open(tmp, "rb").read(1 << 16)
off = b.find(b"data") + 12 + 4  # 'data' + size(8) + editCount(4)
pcm = np.memmap(tmp, dtype="<i2", mode="r", offset=off)
pcm = pcm[: (len(pcm) // 2) * 2].reshape(-1, 2)
r = pcm[:, 1].astype(np.int32)
sr = 48000
decoded = len(r) / sr
sign = r >= 0
zc = np.nonzero(sign[1:] != sign[:-1])[0] + 1
loud = np.abs(r) > 2000
# 只看两侧都有足够幅度的过零点（排除开头 / 结尾 / 静音段）
ok = loud[np.clip(zc - 6, 0, len(r) - 1)] & loud[np.clip(zc + 6, 0, len(r) - 1)]
zc = zc[ok]
gaps = np.diff(zc)
valid = gaps < 200                     # 跨静音段的大间隔不算
bad_idx = np.nonzero(valid & ((gaps < 22) | (gaps > 26)))[0]
bad_t = zc[bad_idx] / sr
boundaries = np.arange(seg_sec, decoded, seg_sec)
near_boundary = [t for t in bad_t if np.min(np.abs(boundaries - t)) < 0.05] if len(boundaries) else []
# 每个分段边界 ±50ms 内的过零间隔统计
bstats = []
for bt in boundaries:
    sel = (zc[:-1] > (bt - 0.05) * sr) & (zc[:-1] < (bt + 0.05) * sr) & valid
    g = gaps[sel]
    if len(g):
        bstats.append((bt, int(g.min()), int(g.max()), len(g)))
# 每秒右声道电平，找掉音（RMS 骤降）
sec_rms = [float(np.sqrt(np.mean(r[i:i + sr].astype(np.float64) ** 2))) for i in range(0, len(r) - sr, sr)]
active_secs = int(min(decoded, (t_idle - t_start).total_seconds())) if t_idle else len(sec_rms)
ref = np.median(sec_rms[1:active_secs - 1])
dips = [i for i in range(1, active_secs - 1) if sec_rms[i] < ref * 0.8]
os.remove(tmp)

# ---------- 资源采样 ----------
rows = [l.split(",") for l in open(os.path.join(home, "samples.csv")).read().split("\n")[1:] if l]
t0 = int(rows[0][0])
mins, cpu_pct, foot_mb, seg_mb, segs = [], [], [], [], []
for a, b2 in zip(rows, rows[1:]):
    dt = int(b2[0]) - int(a[0])
    mins.append((int(b2[0]) - t0) / 60)
    cpu_pct.append((float(b2[1]) - float(a[1])) / dt * 100 if dt else 0)
    foot_mb.append(float(b2[2]) / 1024)
    seg_mb.append(float(b2[5]) / 1024)
    segs.append(int(b2[4]))
rec = [c for c, m in zip(cpu_pct, mins) if m > 1]

def svg_chart(xs, ys, title, unit, color, ymax=None):
    w, h, pad = 760, 220, 44
    ymax = ymax or max(ys) * 1.2 or 1
    xmax = max(xs) or 1
    pts = " ".join(f"{pad + x / xmax * (w - pad - 10):.1f},{h - pad + 10 - y / ymax * (h - pad - 10):.1f}" for x, y in zip(xs, ys))
    grid = ""
    for k in range(5):
        y = h - pad + 10 - k / 4 * (h - pad - 10)
        grid += f'<line x1="{pad}" y1="{y:.1f}" x2="{w - 10}" y2="{y:.1f}" class="g"/><text x="{pad - 6}" y="{y + 4:.1f}" text-anchor="end">{ymax * k / 4:.1f}</text>'
    for k in range(0, int(xmax) + 1, 10):
        x = pad + k / xmax * (w - pad - 10)
        grid += f'<text x="{x:.1f}" y="{h - 8}" text-anchor="middle">{k}</text>'
    return (f'<figure><figcaption>{html.escape(title)}（{unit}，横轴：分钟）</figcaption>'
            f'<svg viewBox="0 0 {w} {h}" role="img" aria-label="{html.escape(title)}">{grid}'
            f'<polyline points="{pts}" fill="none" stroke="{color}" stroke-width="2"/></svg></figure>')

verdict_seam = "通过" if not near_boundary else f"不通过：{len(near_boundary)} 处异常"
diff_wall = decoded - priming - wall
rows_html = "".join(f"<tr><td>{bt:.0f}s</td><td>{lo}～{hi}</td><td>{n}</td></tr>" for bt, lo, hi, n in bstats)
page = f"""<!doctype html><html lang="zh-CN"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1">
<title>长录音分段测试报告</title><style>
:root{{--bg:#fff;--fg:#1d1d1f;--mut:#6e6e73;--line:#e5e5ea;--ok:#1a7f37;--bad:#c62828}}
@media (prefers-color-scheme:dark){{:root{{--bg:#1c1c1e;--fg:#f2f2f7;--mut:#a1a1a6;--line:#3a3a3c;--ok:#4cc26b;--bad:#ff6b6b}}}}
body{{background:var(--bg);color:var(--fg);font:15px/1.6 -apple-system,"PingFang SC",sans-serif;max-width:820px;margin:0 auto;padding:24px 16px}}
h1{{font-size:22px}}h2{{font-size:17px;margin-top:28px;border-bottom:1px solid var(--line);padding-bottom:4px}}
table{{border-collapse:collapse;width:100%;font-variant-numeric:tabular-nums}}td,th{{border-bottom:1px solid var(--line);padding:4px 8px;text-align:left}}
.ok{{color:var(--ok);font-weight:600}}.bad{{color:var(--bad);font-weight:600}}figure{{margin:12px 0}}figcaption{{color:var(--mut);font-size:13px}}
svg{{width:100%;height:auto}}svg text{{fill:var(--mut);font-size:11px}}svg .g{{stroke:var(--line)}}pre{{white-space:pre-wrap;font-size:13px;color:var(--mut)}}
</style></head><body>
<h1>长录音分段测试报告</h1>
<p>测试时间 {t_start:%Y-%m-%d %H:%M:%S} → {t_stop:%H:%M:%S}。模拟通话 FakeCall 连续开麦 {(t_idle - t_start).total_seconds() / 60:.1f} 分钟，右声道为连续 1kHz 正弦（输出到 BlackHole，房间里听不到）。分段间隔临时设为 {seg_sec:.0f} 秒，加测切换次数。</p>
<h2>1. 时长核对</h2><table>
<tr><td>录音实例运行时长（开始录音 → 停止录音，日志）</td><td>{wall:.2f} s</td></tr>
<tr><td>合并后 m4a 解码时长（扣除编码器 priming {priming * 1000:.0f} ms）</td><td>{decoded - priming:.2f} s</td></tr>
<tr><td>差值</td><td class="{'ok' if abs(diff_wall) < 1 else 'bad'}">{diff_wall:+.2f} s</td></tr>
<tr><td>m4a 容器标称时长</td><td>{container:.2f} s</td></tr>
<tr><td>分段切换次数（日志）</td><td>{segment_switches}</td></tr>
<tr><td>环形缓冲丢弃帧</td><td class="{'ok' if dropped == 0 else 'bad'}">{dropped}</td></tr>
<tr><td>文件大小</td><td>{size_mb:.1f} MB（{size_mb / (decoded / 3600):.1f} MB/小时）</td></tr></table>
<h2>2. 分段接缝检查：<span class="{'ok' if not near_boundary else 'bad'}">{verdict_seam}</span></h2>
<p>1kHz 正弦在 48kHz 下，过零间隔应恒为 24 个采样。任何丢帧或重复帧都会让间隔偏离 22～26。全文件共检查 {len(gaps)} 个过零间隔，异常 {len(bad_t)} 个，其中分段边界 ±50ms 内 {len(near_boundary)} 个。
其余异常位置（秒）：{', '.join(f'{t:.3f}' for t in bad_t[:30]) or '无'}。每秒电平低于中位数 80% 的秒数：{len(dips)} {dips[:20] if dips else ''}。</p>
<table><tr><th>分段边界</th><th>边界 ±50ms 内过零间隔范围（采样）</th><th>样本数</th></tr>{rows_html}</table>
<h2>3. 资源曲线（录音实例，每 30 秒采样）</h2>
<p>录音中 CPU 平均 {np.mean(rec):.2f}%，最高 {np.max(rec):.2f}%（单核）；内存 phys_footprint {min(foot_mb):.1f}～{max(foot_mb):.1f} MB。</p>
{svg_chart(mins, cpu_pct, "CPU 占用", "%", "#0a84ff", ymax=max(5, max(cpu_pct) * 1.2))}
{svg_chart(mins, foot_mb, "内存 phys_footprint", "MB", "#ff9f0a", ymax=20)}
{svg_chart(mins, seg_mb, "当前分段目录磁盘占用", "MB", "#30b0c7")}
<h2>4. kill -9 丢失实测</h2><pre>{html.escape(kill_text) or '（见汇报）'}</pre>
</body></html>"""
open(out, "w", encoding="utf-8").write(page)
print(f"wall={wall:.2f}s decoded-priming={decoded - priming:.2f}s diff={diff_wall:+.2f}s container={container:.2f}s "
      f"switches={segment_switches} dropped={dropped} size={size_mb:.1f}MB seam_bad_total={len(bad_t)} near_boundary={len(near_boundary)} "
      f"dips={len(dips)} cpu_avg={np.mean(rec):.2f}% cpu_max={np.max(rec):.2f}% mem={min(foot_mb):.1f}-{max(foot_mb):.1f}MB")
print("异常位置:", [round(float(t), 3) for t in bad_t[:30]])
