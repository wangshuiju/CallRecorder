#!/bin/bash
# 「推荐给朋友」自测：菜单位置、剪贴板内容、提示窗口。不碰正式版，不动系统剪贴板。
set -euo pipefail
cd "$(dirname "$0")/.."
# 菜单里「推荐给朋友」必须紧挨在「打赏作者」正上方，且点它走 recommend
python3 - <<'P'
import re,sys
L=[l.strip() for l in open("Sources/main.swift",encoding="utf8")]
i=next(n for n,l in enumerate(L) if l.startswith('add("推荐给朋友"'))
assert L[i]=='add("推荐给朋友", #selector(recommend))', L[i]
assert L[i+1]=='add("打赏作者", #selector(donate))', "「推荐给朋友」下一行不是「打赏作者」"
assert L[i-1]=='add("产品介绍", #selector(openProductPage))', "其它菜单项顺序变了"
assert 'var productPageURL = "https://www.wangshuiju.com/solutions/call-recorder/"' in open("Sources/Config.swift",encoding="utf8").read(), "Config 里的官网地址变了，请同步 tests/Share/main.swift"
print("通过：菜单里「推荐给朋友」在「打赏作者」正上方")
P
# 打赏窗口和 README 打赏段不求 token、不求支持
python3 - <<'P'
a=open("Sources/About.swift",encoding="utf8").read()
r=open("README.md",encoding="utf8").read(); r=r[r.index("## 打赏作者"):]
assert "如果你觉得好用，就请作者喝杯咖啡吧。" in a and "如果你觉得好用，就请作者喝杯咖啡吧。" in r, "打赏主文案缺失"
assert "打赏完全自愿，不打赏也能一直免费用。" in a and "打赏完全自愿，不打赏也能一直免费用。" in r, "自愿那句缺失"
for bad in ["token", "动力", "烧光", "Windows", "手机版"]:
    assert bad not in a.split("final class DonateWindow")[1] and bad not in r, "打赏文案含「%s」" % bad
print("通过：打赏文案只有咖啡一句和自愿一句")
P
T=$(mktemp -d)
trap 'rm -rf "$T"' EXIT
xcrun swiftc -swift-version 5 -framework AppKit Sources/Share.swift Sources/Log.swift Sources/Instance.swift tests/Share/main.swift -o "$T/share-test" 2>"$T/err" || { cat "$T/err"; exit 1; }
CALLRECORDER_HOME="$T/home" "$T/share-test"
