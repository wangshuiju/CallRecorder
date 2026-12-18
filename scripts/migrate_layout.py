#!/usr/bin/env python3
"""把 0.1.x 的旧目录结构迁移到 0.2 的「一次通话一个文件夹」结构。

旧结构：
  <录音目录>/YYYY-MM-DD/20261217_1400_腾讯会议_45min.m4a / .json / _试听.m4a
  <逐字稿目录>/YYYY-MM-DD/20261217_1400_腾讯会议_45min.md / .txt
  <录音目录>/YYYY-MM-DD/.录音中_20261217_1400_腾讯会议/seg_*.aac   （异常退出残留）
新结构：
  <新根>/YYYY-MM-DD/14-00-05_腾讯会议/ 里放上面这一次通话的全部文件，录音中的分段在其中的 .录音中/

做法：只复制、不改内容，逐个文件核对大小和 SHA-256。核对通过才更新配置和转写任务里的路径。
旧目录不会自动删除；人工确认后加 --delete-old 再跑一次（会先重新核对）。

用法（先退出小望听听）：
  python3 scripts/migrate_layout.py --old-recordings <录音目录> --old-transcripts <逐字稿目录> \\
      [--new-root ~/Documents/通话录音] [--home ~/Library/Application\\ Support/CallRecorder] [--apply] [--delete-old]
不加 --apply 只打印计划。
"""
import argparse, hashlib, json, os, re, shutil, sys
from datetime import datetime, timezone

SKIP = {".DS_Store"}


def sha(p):
    h = hashlib.sha256()
    with open(p, "rb") as f:
        for b in iter(lambda: f.read(1 << 20), b""):
            h.update(b)
    return h.hexdigest()


def start_of(base, meta_path):
    """开始时间：优先取 sidecar json 的 start（精确到秒），没有就用文件名里的 yyyyMMdd_HHmm。"""
    if os.path.exists(meta_path):
        try:
            iso = json.load(open(meta_path, encoding="utf-8"))["start"]
            return datetime.fromisoformat(iso.replace("Z", "+00:00")).astimezone().replace(tzinfo=None)
        except Exception:
            pass
    return datetime.strptime(base[:13], "%Y%m%d_%H%M")


def app_of(base, meta_path):
    if os.path.exists(meta_path):
        try:
            return json.load(open(meta_path, encoding="utf-8"))["app"]
        except Exception:
            pass
    m = re.match(r"^\d{8}_\d{4}_(.+)_\d+min(_\d+)?$", base)
    return m.group(1) if m else "未知"


def plan(old_rec, old_tr, new_root):
    """返回 [(源文件, 目标文件)]，以及旧目录里所有参与迁移的文件。"""
    pairs = []
    for day in sorted(os.listdir(old_rec)):
        ddir = os.path.join(old_rec, day)
        if not os.path.isdir(ddir) or not re.match(r"^\d{4}-\d{2}-\d{2}$", day):
            continue
        names = os.listdir(ddir)
        bases = sorted({n[:-4] for n in names if n.endswith(".m4a") and not n.endswith("_试听.m4a") and not n.startswith(".")})
        for base in bases:
            meta = os.path.join(ddir, base + ".json")
            st = start_of(base, meta)
            folder = os.path.join(new_root, st.strftime("%Y-%m-%d"), f"{st.strftime('%H-%M-%S')}_{app_of(base, meta)}")
            for suffix in (".m4a", ".json", "_试听.m4a"):
                src = os.path.join(ddir, base + suffix)
                if os.path.exists(src):
                    pairs.append((src, os.path.join(folder, base + suffix)))
            for ext in (".md", ".txt"):
                src = os.path.join(old_tr, day, base + ext)
                if os.path.exists(src):
                    pairs.append((src, os.path.join(folder, base + ext)))
        # 异常退出残留的分段目录：.录音中_20261217_1400_腾讯会议/
        for n in sorted(names):
            m = re.match(r"^\.录音中_(\d{8}_\d{4})_(.+)$", n)
            if not m or not os.path.isdir(os.path.join(ddir, n)):
                continue
            st = datetime.strptime(m.group(1), "%Y%m%d_%H%M")
            folder = os.path.join(new_root, st.strftime("%Y-%m-%d"), f"{st.strftime('%H-%M-%S')}_{m.group(2)}", ".录音中")
            for seg in sorted(os.listdir(os.path.join(ddir, n))):
                if seg not in SKIP:
                    pairs.append((os.path.join(ddir, n, seg), os.path.join(folder, seg)))
    # 有逐字稿、但找不到对应录音的，原样放到同日期下的「未匹配逐字稿」文件夹，不丢
    matched = {s for s, _ in pairs}
    if os.path.isdir(old_tr):
        for day in sorted(os.listdir(old_tr)):
            ddir = os.path.join(old_tr, day)
            if not os.path.isdir(ddir):
                continue
            for n in sorted(os.listdir(ddir)):
                src = os.path.join(ddir, n)
                if n not in SKIP and os.path.isfile(src) and src not in matched:
                    pairs.append((src, os.path.join(new_root, day, "未匹配逐字稿", n)))
    return pairs


def all_files(*roots):
    out = []
    for r in roots:
        for d, _, fs in os.walk(r):
            out += [os.path.join(d, f) for f in fs if f not in SKIP]
    return sorted(out)


def verify(pairs):
    bad = [(s, d) for s, d in pairs if not os.path.exists(d) or os.path.getsize(s) != os.path.getsize(d) or sha(s) != sha(d)]
    return bad


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--old-recordings", required=True)
    ap.add_argument("--old-transcripts", required=True)
    ap.add_argument("--new-root", default="~/Documents/通话录音")
    ap.add_argument("--home", default="~/Library/Application Support/CallRecorder", help="配置和转写任务所在目录")
    ap.add_argument("--apply", action="store_true")
    ap.add_argument("--delete-old", action="store_true")
    a = ap.parse_args()
    old_rec, old_tr = os.path.abspath(os.path.expanduser(a.old_recordings)), os.path.abspath(os.path.expanduser(a.old_transcripts))
    new_root, home = os.path.abspath(os.path.expanduser(a.new_root)), os.path.expanduser(a.home)

    pairs = plan(old_rec, old_tr, new_root)
    srcs = all_files(old_rec, old_tr)
    missing = sorted(set(srcs) - {s for s, _ in pairs})
    total = sum(os.path.getsize(s) for s, _ in pairs)
    print(f"旧目录文件 {len(srcs)} 个；计划迁移 {len(pairs)} 个，共 {total} 字节；未纳入计划 {len(missing)} 个")
    for m in missing:
        print("  未纳入：", m)
    if missing:
        sys.exit("有文件没纳入迁移计划，停止。")
    for s, d in pairs:
        print(f"  {os.path.relpath(s, os.path.dirname(old_rec))}  ->  {os.path.relpath(d, new_root)}")
    if not a.apply and not a.delete_old:
        print("（只打印计划。加 --apply 执行复制和核对）")
        return

    if a.apply:
        for s, d in pairs:
            if os.path.exists(d):
                if os.path.getsize(d) == os.path.getsize(s) and sha(d) == sha(s):
                    continue
                sys.exit(f"目标已存在且内容不同，停止：{d}")
            os.makedirs(os.path.dirname(d), exist_ok=True)
            shutil.copy2(s, d)

    bad = verify(pairs)
    new_total = sum(os.path.getsize(d) for _, d in pairs if os.path.exists(d))
    print(f"核对：旧 {len(pairs)} 个 / {total} 字节；新 {sum(os.path.exists(d) for _, d in pairs)} 个 / {new_total} 字节；SHA-256 不一致 {len(bad)} 个")
    if bad:
        for s, d in bad:
            print("  不一致：", s, "->", d)
        sys.exit("核对未通过，没有改配置，也没有删旧文件。")

    if a.apply:
        mapping = dict(pairs)
        # 转写任务：audio / outputs 改成新路径，未完成的任务装新版后照常补转
        jobs = os.path.join(home, "transcribe", "jobs")
        n = 0
        for f in sorted(os.listdir(jobs)) if os.path.isdir(jobs) else []:
            if not f.endswith(".json") or f.endswith(".progress.json"):
                continue
            p = os.path.join(jobs, f)
            j = json.load(open(p, encoding="utf-8"))
            new_audio = mapping.get(j.get("audio"))
            if new_audio:
                j["audio"] = new_audio
                j["outputs"] = [mapping.get(o, o) for o in j.get("outputs", [])]
                json.dump(j, open(p, "w", encoding="utf-8"), ensure_ascii=False, indent=2, sort_keys=True)
                n += 1
        print(f"已更新转写任务路径 {n} 个")
        cfg = os.path.join(home, "config.json")
        if os.path.exists(cfg):
            c = json.load(open(cfg, encoding="utf-8"))
            c["outputRoot"] = new_root
            c.pop("transcriptRoot", None)
            json.dump(c, open(cfg, "w", encoding="utf-8"), ensure_ascii=False, indent=2, sort_keys=True)
            print(f"已更新配置 outputRoot = {new_root}")

    if a.delete_old:
        for s, _ in pairs:
            os.remove(s)
        for r in (old_rec, old_tr):
            for d, _, fs in os.walk(r, topdown=False):
                for f in fs:
                    if f in SKIP:
                        os.remove(os.path.join(d, f))
                if not os.listdir(d):
                    os.rmdir(d)
        print("已删除旧目录里已迁移的文件")


if __name__ == "__main__":
    main()
