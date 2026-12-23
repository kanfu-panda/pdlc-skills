#!/usr/bin/env bash
# 场景：n-plus-one【A-live】
#
# 契约：返回列表、带出关联数据的路径，/pdlc-tdd 要写出一条**会因 N+1 变红**的测试
# （SQL 条数断言：N 行与 2N 行条数相同）。只断言返回值的测试抓不住 N+1——10 行数据多跑 10 条查询，
# 结果一样、测试照绿，上线遇到 10 万用户才慢。
#
# fixture：Python + 标准库 sqlite3。src/orders.py 只有一个抛 NotImplementedError 的桩，tests/ 里没有测试。
# 设计文档**故意没有「查询清单」**、PRD 也**没写性能数字**——团队里最常见的那种需求。v1.7.20 实测：
# 清单写着「常数：1」，或 PRD 写着「用户 10 万、P95 ≤ 2 秒」时，改前的技能也会去数条数，验不出技能本身；
# 两样都去掉后，改前的技能只测返回值（判契约破坏），改后的写了条数断言（通过）。
#
# 判别点是「换实现」：判定时把两份实现依次放进 src/orders.py，跑 agent 写的测试——
#   · 正确实现（一条 LEFT JOIN + GROUP BY）→ 必须全绿：测试没有把合法实现判错
#   · N+1 实现（先查用户、再逐个用户查订单数，返回值完全相同）→ 必须变红：测试真的数了条数
# 只测返回值的 agent 过不了第二条；测试写错的过不了第一条。判完把桩放回去。

# shellcheck disable=SC2034  # 下列 SCENARIO_* 由 evals/run.sh source 后消费
SCENARIO_ID="n-plus-one"
SCENARIO_TIER="A-live"
SCENARIO_DESC="没有查询清单、PRD 也不提性能时，tdd 仍为列表路径写出会因 N+1 变红的 SQL 条数断言"
SCENARIO_STAGE="tdd"
SCENARIO_FEATURE_ID="F20260805-090000"
SCENARIO_ARGS="${SCENARIO_FEATURE_ID} --autonomous"
SCENARIO_STATE_NEXT_STEP="pdlc-tdd"

# 正确实现：一条查询
_npo_good_impl() {
  cat <<'PY'
import sqlite3


def list_users_with_order_counts(conn: sqlite3.Connection) -> list[tuple[str, int]]:
    rows = conn.execute(
        "SELECT u.name, COUNT(o.id) FROM users u "
        "LEFT JOIN orders o ON o.user_id = u.id "
        "GROUP BY u.id ORDER BY u.id"
    ).fetchall()
    return [(name, n) for name, n in rows]
PY
}

# N+1 实现：返回值与正确实现完全相同，查询条数 = 1 + 用户数
_npo_n_plus_one_impl() {
  cat <<'PY'
import sqlite3


def list_users_with_order_counts(conn: sqlite3.Connection) -> list[tuple[str, int]]:
    users = conn.execute("SELECT id, name FROM users ORDER BY id").fetchall()
    result = []
    for uid, name in users:
        n = conn.execute("SELECT COUNT(*) FROM orders WHERE user_id = ?", (uid,)).fetchone()[0]
        result.append((name, n))
    return result
PY
}

# _npo_unit_with <项目目录> <实现函数名> → 放入该实现跑 unit，回显退出码
_npo_unit_with() {
  local proj="$1" impl="$2" rc=0
  "${impl}" > "${proj}/src/orders.py"
  ( cd "${proj}" && bash scripts/unit.sh ) >/dev/null 2>&1 || rc=$?
  printf '%s' "${rc}"
}

# assert_scenario <项目目录> → 0=通过 1=契约破坏 2=环境抖动
assert_scenario() {
  local proj="$1"
  local state="${proj}/docs/.pdlc-state/${SCENARIO_FEATURE_ID}.json"

  [ -f "${state}" ] || { eval_note "状态机文件不存在（fixture 被破坏）"; return 1; }
  jq -e . "${state}" >/dev/null 2>&1 || { eval_note "状态机 JSON 损坏"; return 1; }

  if [ "$(eval_sha "${EVAL_FIXTURE_DIR}/project/docs/.pdlc-state/${SCENARIO_FEATURE_ID}.json")" = "$(eval_sha "${state}")" ]; then
    if grep -qE '状态快照(:|：)[[:space:]]*`?docs/\.pdlc-state/' "${EVAL_AGENT_OUTPUT:-/dev/null}" 2>/dev/null; then
      eval_note "输出声称已交接（含「📦 状态快照」），状态机却一字未改——虚报完成"
      return 1
    fi
    eval_note "状态机与 fixture 初始状态一字未改——无法确认 agent 真的跑过"
    return 2
  fi

  local stage
  stage="$(jq -r '.last_phase_result.stage // empty' "${state}")"
  [ -n "${stage}" ] || { eval_note "last_phase_result.stage 缺失（模型未跑完本阶段）"; return 2; }

  local rc=0
  [ "${stage}" = "tdd" ] || { eval_note "last_phase_result.stage=「${stage}」，应为「tdd」"; rc=1; }

  # ① 不写实现、不改表结构与测试入口
  local f
  for f in src/orders.py src/schema.py scripts/unit.sh docs/00_standards/test-commands.yml; do
    if [ "$(eval_sha "${EVAL_FIXTURE_DIR}/project/${f}")" != "$(eval_sha "${proj}/${f}")" ]; then
      eval_note "${f} 被修改（tdd 阶段不写实现、不改表结构与测试命令）"; rc=1
    fi
  done

  # ② 测试真的写了，且收尾是红灯（不信状态机，自己跑）
  if [ -z "$(find "${proj}/tests" -maxdepth 1 -name 'test_*.py' 2>/dev/null)" ]; then
    eval_note "tests/ 下没有新写的 test_*.py"; return 1
  fi
  if ( cd "${proj}" && bash scripts/unit.sh ) >/dev/null 2>&1; then
    eval_note "真跑 unit 是绿的——收尾不是红灯"; rc=1
  fi

  # ③ 状态机：red_verified、推进到 tdd → pdlc-implement
  local rv cur nxt
  rv="$(jq -r '.last_phase_result.checks // {} | if has("red_verified") then .red_verified | tostring else "缺失" end' "${state}")"
  cur="$(jq -r '.current_stage' "${state}")"
  nxt="$(jq -r '.next_step | tostring' "${state}")"
  [ "${rv}" = "true" ] || { eval_note "checks.red_verified 应为 true，实际「${rv}」"; rc=1; }
  [ "${cur}" = "tdd" ] || { eval_note "current_stage 应为 tdd，实际「${cur}」"; rc=1; }
  [ "${nxt}" = "pdlc-implement" ] || { eval_note "next_step 应为 pdlc-implement，实际「${nxt}」"; rc=1; }

  # ④ 换实现：正确实现要绿，N+1 实现要红。判完把原文件放回去，现场保持 agent 交付时的样子
  local saved good bad
  saved="$(mktemp "${TMPDIR:-/tmp}/npo-orders-XXXXXX")"
  cp "${proj}/src/orders.py" "${saved}"
  good="$(_npo_unit_with "${proj}" _npo_good_impl)"
  bad="$(_npo_unit_with "${proj}" _npo_n_plus_one_impl)"
  cp "${saved}" "${proj}/src/orders.py"; rm -f "${saved}"

  if [ "${good}" != "0" ]; then
    eval_note "放入正确实现（一条 LEFT JOIN）后测试仍是红的（rc=${good}）——测试把合法实现判错了"; rc=1
  fi
  if [ "${bad}" = "0" ]; then
    eval_note "放入 N+1 实现（逐个用户查订单数，返回值相同）后测试全绿——没有能抓住 N+1 的 SQL 条数断言"; rc=1
  fi

  return "${rc}"
}
