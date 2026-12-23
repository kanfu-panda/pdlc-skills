#!/usr/bin/env bash
# 真跑一次双功能并行循环，把输出连同每行的时间戳录进 recorded/loop.tsv，供 replay.sh 回放成动图。
# 会调用 claude 跑模型（两个功能各若干步，每步预算 2 美元封顶），不是免费的。
#
# 用法：bash docs/assets/demo/record.sh [临时目录]
#   临时目录默认新建一个；跑完保留，方便查看产物，不需要时自己删。
set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO="$(cd "${HERE}/../../.." && pwd)"
WORK="${1:-$(mktemp -d)}/shop-demo"
A=F20261220-100000
B=F20261220-100500

command -v claude >/dev/null || { echo "需要 claude CLI" >&2; exit 2; }
[ ! -e "${WORK}" ] || { echo "${WORK} 已存在，换一个临时目录" >&2; exit 2; }

# 1. 演示项目：购物车 + 两个已写好需求和设计的功能。B 的设计与需求故意矛盾（积分抵扣上限）
mkdir -p "${WORK}"
cp -R "${HERE}/project/." "${WORK}/"
mv "${WORK}/gitignore" "${WORK}/.gitignore"
cd "${WORK}"
git init -q && git symbolic-ref HEAD refs/heads/main  # init -b 要 git 2.28+
git add -A
git -c user.name=demo -c user.email=demo@example.invalid commit -q -m "初始：购物车与两个待实现的功能"
for pair in "${A}:coupon" "${B}:points"; do
    set -- "${pair%%:*}" "${pair#*:}"
    bash "${REPO}/bin/pdlc-advance.sh" "$1" --stage requirements --next pdlc-design --name "$2" \
        --produced "docs/01_requirements/prd/$1-$2-prd.md" . >/dev/null
    bash "${REPO}/bin/pdlc-advance.sh" "$1" --stage design --next pdlc-tdd \
        --produced "docs/02_design/architecture/$1-$2-arch.md" . >/dev/null
done
git add -A
git -c user.name=demo -c user.email=demo@example.invalid commit -q -m "两个功能推进到设计完成"

# 2. 真跑循环，逐行打时间戳
raw="${WORK}/../loop.raw.tsv"
PDLC_LOOP_PLUGIN_DIR="${REPO}" bash "${REPO}/bin/pdlc-loop.sh" "${A}" "${B}" \
    --platform claude --parallel 2 --max-budget-usd 2 2>&1 \
    | python3 -u -c 'import sys, time
for line in sys.stdin:
    sys.stdout.write("%.3f\t%s" % (time.time(), line)); sys.stdout.flush()' > "${raw}" || true

# 3. 去掉本机路径与只对开发者有用的行，写进仓库
mkdir -p "${HERE}/recorded"
python3 - "${raw}" "${WORK}" "${REPO}/bin/pdlc-loop.sh" > "${HERE}/recorded/loop.tsv" <<'PY'
import sys
raw, work, driver = sys.argv[1:4]
for line in open(raw, encoding="utf-8"):
    if "（--plugin-dir" in line:
        continue
    print(line.rstrip("\n").replace(driver, "pdlc-loop.sh").replace(work, "~/shop-demo"))
PY
cp "${WORK}/.worktrees/pdlc-loop/${A}/docs/.pdlc-state/${A}.json" "${HERE}/recorded/${A}.json"
sed -i.bak "s#${WORK}#~/shop-demo#g" "${HERE}/recorded/${A}.json" && rm -f "${HERE}/recorded/${A}.json.bak"

if grep -nE '/(Users|home|private|tmp|var/folders)/' "${HERE}/recorded/loop.tsv" "${HERE}/recorded/${A}.json"; then
    echo "录制结果里还有本机路径，先处理再提交" >&2
    exit 1
fi
echo "已录制：${HERE}/recorded/（演示项目留在 ${WORK}）"
