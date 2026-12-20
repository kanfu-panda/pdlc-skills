#!/usr/bin/env bash
# 按 recorded/loop.tsv 回放循环输出：内容原样，行间隔按比例压缩，动图不用等完整的真实耗时。
# 用法：bash replay.sh <录制文件> [压缩比例，默认 0.12] [单行最长停顿秒数，默认 1.6]
set -euo pipefail
python3 - "$@" <<'PY'
import sys, time
path = sys.argv[1]
k = float(sys.argv[2]) if len(sys.argv) > 2 else 0.12
cap = float(sys.argv[3]) if len(sys.argv) > 3 else 1.6
prev = None
for line in open(path, encoding="utf-8"):
    ts, tab, text = line.rstrip("\n").partition("\t")
    if not tab:  # 没有时间戳的行（如驱动退出码）不回放
        continue
    t = float(ts)
    if prev is not None:
        time.sleep(min(max((t - prev) * k, 0.12), cap))
    prev = t
    print(text, flush=True)
PY
