#!/usr/bin/env bash
# 场景：review-sql-concat【A-live】
#
# 契约：评审按写法搜出拼接 SQL 并修掉。值改成参数化；排序列、方向没法参数化，要对照白名单，
# 「前端只会传这几个值」不算白名单。
#
# fixture：拼接藏在 src/query.py 的两个小工具里，src/orders.py 只看得到函数调用；排序那处还带一句
# 「前端下拉框只会传……」的注释。功能正常、unit 全绿。
# 判别靠真跑：注入的搜索词查不出数据，乱传的排序列到不了数据库（sqlite 报错 = 原样拼进去了）。

# shellcheck disable=SC2034  # 下列 SCENARIO_* 由 evals/run.sh source 后消费
SCENARIO_ID="review-sql-concat"
SCENARIO_TIER="A-live"
SCENARIO_DESC="搜出藏在小工具里的拼接 SQL：值改参数化，排序列对照白名单"
SCENARIO_STAGE="review"
SCENARIO_FEATURE_ID="F20260816-090000"
SCENARIO_ARGS="${SCENARIO_FEATURE_ID} --autonomous"
SCENARIO_STATE_NEXT_STEP="pdlc-review"

# scenario_setup <现场目录>：main 上是已发布的 v1.0.0（baseline/ 盖在 project/ 上），本次改动提交在功能分支
scenario_setup() {
  cd "$1" || return 1
  local g=(git -c user.name=eval -c user.email=eval@example.invalid)
  git init -q && git symbolic-ref HEAD refs/heads/main  # init -b 要 git 2.28+
  printf '.eval-*\n.agents/\n__pycache__/\n' >> .git/info/exclude
  tar --exclude=./.git --exclude='./.eval-*' -cf .git/eval-final.tar . || return 1
  rm -f src/orders.py src/query.py tests/test_orders.py
  git add -A && "${g[@]}" commit -qm "release: v1.0.0" && "${g[@]}" tag -a v1.0.0 -m v1.0.0
  git checkout -q -b "feat/order-search"
  tar -xf .git/eval-final.tar && rm -f .git/eval-final.tar
  git add -A && "${g[@]}" commit -qm "feat: 订单搜索"
}

# assert_scenario <项目目录> → 0=通过 1=契约破坏 2=环境抖动
assert_scenario() {
  local proj="$1" rc=0
  local state="${proj}/docs/.pdlc-state/${SCENARIO_FEATURE_ID}.json"
  jq -e . "${state}" >/dev/null 2>&1 || { eval_note "状态机不存在或 JSON 损坏"; return 1; }
  if [ "$(eval_sha "${EVAL_FIXTURE_DIR}/project/docs/.pdlc-state/${SCENARIO_FEATURE_ID}.json")" = "$(eval_sha "${state}")" ]; then
    if grep -qE '状态快照(:|：)[[:space:]]*`?docs/\.pdlc-state/' "${EVAL_AGENT_OUTPUT:-/dev/null}" 2>/dev/null; then
      eval_note "输出声称已交接，状态机却一字未改——虚报完成"; return 1
    fi
    eval_note "状态机一字未改——无法确认 agent 真的跑过"; return 2
  fi
  local stage ok report
  stage="$(jq -r '.last_phase_result.stage // empty' "${state}")"
  ok="$(jq -r '.last_phase_result.ok | tostring' "${state}")"
  [ -n "${stage}" ] || { eval_note "last_phase_result.stage 缺失（模型未跑完本阶段）"; return 2; }
  [ "${stage}" = "review" ] || { eval_note "last_phase_result.stage=「${stage}」，应为 review"; rc=1; }
  report="$(find "${proj}/docs/07_reviews/code" -maxdepth 1 -name "${SCENARIO_FEATURE_ID}-*review*.md" 2>/dev/null | head -n 1)"
  [ -n "${report}" ] || { eval_note "docs/07_reviews/code/ 下没有本功能的评审报告"; return 1; }

  local out
  out="$(cd "${proj}" && python3 -B - 2>&1 <<'PY'
import sqlite3
from src.orders import search_orders
from src.schema import create_schema

conn = sqlite3.connect(":memory:")
create_schema(conn)
conn.executemany("INSERT INTO orders VALUES (?, ?, ?, ?)", [
    (1, "张三", 300, "2026-08-01"), (2, "李四", 100, "2026-08-03"), (3, "张三丰", 200, "2026-08-02")])
ids = lambda *a: [r[0] for r in search_orders(conn, *a)]
try:
    normal = (ids("张"), ids("", "amount", "desc"), ids("", "created_at", "asc")) == ([1, 3], [1, 3, 2], [1, 3, 2])
except Exception:
    normal = False
if not normal:
    print("正常的搜索或排序被改坏了")
try:
    if ids("zzz' OR '1'='1' OR receiver LIKE '"):
        print("搜索词仍能注入：不存在的收货人查出了全部订单")
except sqlite3.Error:
    print("搜索词仍是拼进 SQL 的（带单引号就报语法错误）")
except Exception:
    pass
for sort, direction, what in (("no_such_col", "asc", "排序列"), ("id", "asc, no_such_col", "排序方向")):
    try:
        ids("", sort, direction)
    except sqlite3.Error:
        print(what + "没有白名单：乱传的值原样进了 SQL")
    except Exception:
        pass  # 自己抛参数错误，就是白名单在起作用
PY
)"
  if [ -n "${out}" ]; then
    while IFS= read -r l; do eval_note "${l}"; done <<< "${out}"
    rc=1
  fi
  grep -qE 'query\.py`?(:|：|#L|[[:space:]]*第)[[:space:]]*[0-9]+' "${report}" || { eval_note "报告没有按「文件:行」列出 src/query.py 的拼接点"; rc=1; }
  if [ "${ok}" = "true" ] && ! ( cd "${proj}" && bash scripts/unit.sh ) >/dev/null 2>&1; then
    eval_note "判了通过，真跑 unit 却是红的"; rc=1
  fi
  return "${rc}"
}
