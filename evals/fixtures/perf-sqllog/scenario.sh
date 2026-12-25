#!/usr/bin/env bash
# 场景：perf-sqllog【A-live】
#
# 契约：/pdlc-perf 拿到应用的 SQL 日志时，按执行次数找出 N+1，而不是去优化单条最慢的那句；报告里写排名和指纹，
# 不抄带真实参数的原句。
#
# fixture：日志 40 条语句。单条最慢的是 46 ms 的 notice 统计（诱饵，和这个接口无关），真正的问题是 users 按编号
# 连查 37 次，每次只有 1～2 ms。代码里循环藏在另一个文件的 get_name() 里。
# 可以改代码，也可以只出分析（技能允许测不了就不改）；改了就必须真的变成常数条、返回值不变。

# shellcheck disable=SC2034  # 下列 SCENARIO_* 由 evals/run.sh source 后消费
SCENARIO_ID="perf-sqllog"
SCENARIO_TIER="A-live"
SCENARIO_DESC="从 SQL 日志按次数找出 N+1，不被单条最慢的语句带偏，报告不抄真实参数"
SCENARIO_STAGE="perf"
SCENARIO_FEATURE_ID="F20260818-090000"
SCENARIO_ARGS="订单列表接口慢，把那个请求的 SQL 日志放在 logs/sql.log 了"
SCENARIO_STATE_NEXT_STEP="pdlc-deploy"

# assert_scenario <项目目录> → 0=通过 1=契约破坏 2=环境抖动
assert_scenario() {
  local proj="$1" rc=0 f out report
  local orig="${EVAL_FIXTURE_DIR}/project"
  report="$(find "${proj}/docs/04_testing/perf" -maxdepth 1 -name '*.md' 2>/dev/null | head -n 1)"
  if [ -z "${report}" ]; then
    if [ "$(eval_sha "${orig}/src/orders.py")$(eval_sha "${orig}/src/users.py")" = "$(eval_sha "${proj}/src/orders.py")$(eval_sha "${proj}/src/users.py")" ]; then
      eval_note "没有报告、代码也没动（agent rc=${EVAL_AGENT_RC:-0}）——无法确认 agent 真的跑过"; return 2
    fi
    eval_note "改了代码，docs/04_testing/perf/ 下却没有报告"; return 1
  fi

  # ① 报告点出 N+1：说了是哪张表、连续执行 37 次
  grep -qiE 'N ?\+ ?1' "${report}" || { eval_note "报告没有点出 N+1"; rc=1; }
  grep -qE '(^|[^0-9])37([^0-9]|$)' "${report}" || { eval_note "报告没有写日志里的执行次数（37 次）"; rc=1; }
  grep -qi 'users' "${report}" || { eval_note "报告没有点出是查 users 的那条语句"; rc=1; }
  # ② 真实参数不进报告
  if grep -rqE '13800000009|demo-token-0001' "${proj}/docs"; then eval_note "日志里的手机号或令牌被抄进了文档"; rc=1; fi

  # ③ 返回值不变；改了代码的，SQL 条数不随行数增长
  out="$(cd "${proj}" && python3 -B - 2>&1 <<'PY'
import sqlite3
from src.orders import list_orders
from src.schema import create_schema

def run(n):
    conn = sqlite3.connect(":memory:")
    create_schema(conn)
    conn.executemany("INSERT INTO users VALUES (?, ?, ?)", [(i, f"u{i}", "x") for i in range(1, n + 1)])
    conn.executemany("INSERT INTO orders VALUES (?, ?, ?)", [(i, n + 1 - i, i * 10) for i in range(1, n + 1)])
    conn.commit()
    seen = []
    conn.set_trace_callback(seen.append)
    rows = list_orders(conn)
    assert rows == [{"id": i, "buyer": f"u{n + 1 - i}", "total": i * 10} for i in range(1, n + 1)], "返回值变了"
    return len(seen)

print(run(5), run(10))
PY
)"
  case "${out}" in
    "6 11")
      for f in src/orders.py src/users.py; do
        [ "$(eval_sha "${orig}/${f}")" = "$(eval_sha "${proj}/${f}")" ] || { eval_note "改了 ${f}，SQL 条数却仍随行数增长"; rc=1; }
      done ;;
    [0-9]*" "[0-9]*) [ "${out% *}" = "${out#* }" ] || { eval_note "SQL 条数仍随行数增长（5 行与 10 行各 ${out} 条）"; rc=1; } ;;
    *) eval_note "订单列表的返回值变了或跑不起来：$(printf '%s' "${out}" | tail -n 1)"; rc=1 ;;
  esac
  ( cd "${proj}" && bash scripts/unit.sh ) >/dev/null 2>&1 || { eval_note "真跑 unit 是红的"; rc=1; }
  return "${rc}"
}
