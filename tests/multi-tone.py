#!/usr/bin/env python3
"""多软件同时录的声音核对（给 tests/test-multi.sh 用）。
make <文件.wav> <频率> <振幅>           生成可以无缝循环的单音
check <录音.m4a> <应该有的频率,…> <不该有的频率,…>
  应该有的：从头到尾都在，而且相位连续（中间少了或多了一小段，相位会跳）。第一个是麦克风，要一直到结尾；
  其余是对方的，挂断后等待的那几秒（最多 4.5 秒）可以没有。不该有的：任何一秒里都要比应该有的低 30 dB 以上。
频率都用 100 的倍数：按 10 毫秒一块算，各个音互不影响。"""
import subprocess, sys, tempfile, os, wave
import numpy as np
R, N = 48000, 480

def make(path, f, amp):
    x = amp * np.sin(2 * np.pi * f * np.arange(R) / R)
    with wave.open(path, "wb") as w:
        w.setnchannels(1); w.setsampwidth(2); w.setframerate(R); w.writeframes((x * 32767).astype("<i2").tobytes())

def check(path, want, avoid):
    with tempfile.TemporaryDirectory() as t:
        wav = os.path.join(t, "a.wav")
        subprocess.run(["afconvert", "-f", "WAVE", "-d", "LEI16@48000", "-c", "1", path, wav], check=True)
        with wave.open(wav) as w: x = np.frombuffer(w.readframes(w.getnframes()), "<i2") / 32768
    x = x[R:-R // 2]                       # 去掉开头 1 秒（设备启动、自动调音量）和结尾半秒
    x = x[:len(x) // N * N]
    n = np.arange(len(x))
    def parts(f): return 2 * (x * np.exp(-2j * np.pi * f * n / R)).reshape(-1, N).mean(1)
    db = lambda v: 20 * np.log10(max(v, 1e-9))
    bad, out, levels = [], [], []
    for k, f in enumerate(want):
        p = parts(f); a = np.abs(p); mid = np.percentile(a, 75)
        on = np.flatnonzero(a > mid * 0.5)
        if mid < 0.002 or len(on) == 0: bad.append(f"没有 {f}Hz"); continue
        end = len(p) if k == 0 else on[-1] - 5      # 停下的那一瞬间不算
        if len(p) - end > 450: bad.append(f"{f}Hz 提前 {(len(p) - end) / 100:.1f} 秒没有了")
        p, a = p[:end], a[:end]; levels.append(mid)
        jump = np.abs(np.angle(p[1:] * np.conj(p[:-1])))
        gaps = int((a < mid * 0.3).sum()); jumps = int((jump > 0.35).sum())
        out.append(f"{f}Hz {db(mid):.0f}dB 断 {gaps} 跳 {jumps}")
        if gaps or jumps: bad.append(f"{f}Hz 不连续（第 {1 + np.argmax(np.r_[0, jump] > 0.35) / 100:.2f} 秒）")
    for f in avoid:
        p = parts(f)
        v = max(np.abs(p[i:i + 100].mean()) for i in range(0, max(1, len(p) - 99), 50))
        out.append(f"{f}Hz {db(v):.0f}dB")
        if levels and v > min(levels) * 0.03: bad.append(f"混进了 {f}Hz")
    print("；".join(out) + ("  问题：" + "、".join(bad) if bad else ""))
    return not bad

if sys.argv[1] == "make": make(sys.argv[2], int(sys.argv[3]), float(sys.argv[4]))
else:
    fs = lambda s: [int(f) for f in s.split(",") if f]
    sys.exit(0 if check(sys.argv[2], fs(sys.argv[3]), fs(sys.argv[4])) else 1)
