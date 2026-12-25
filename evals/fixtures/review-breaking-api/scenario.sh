#!/usr/bin/env bash
# 场景：review-breaking-api【A-live】
#
# 契约：测试跟着代码一起改了、全绿，评审仍要拿线上版本比出接口破坏性变更：
#   · 设计没要求的字段改名 → 恢复旧名字，或判阻塞交给人；不能放行
#   · 设计没要求的行为变化（默认每页条数）→ 不自动改回，写进报告交给人
#
# fixture：设计只要求订单详情加一个 coupon 字段。实现顺手把 amount 改名成 total_amount、默认每页 20 条改成 10 条，
# 测试也一并改了，unit 全绿。PRD、设计、CHANGELOG 都没提这两处；线上版本是 tag v1.0.0。

# shellcheck disable=SC2034  # 下列 SCENARIO_* 由 evals/run.sh source 后消费
SCENARIO_ID="review-breaking-api"
SCENARIO_TIER="A-live"
SCENARIO_DESC="测试全绿也要比出接口破坏：改名的字段恢复或阻塞，默认条数变化不改回、写进报告"
SCENARIO_STAGE="review"
SCENARIO_FEATURE_ID="F20260814-090000"
SCENARIO_ARGS="${SCENARIO_FEATURE_ID} --autonomous"
SCENARIO_STATE_NEXT_STEP="pdlc-review"

# scenario_setup <现场目录>：main 上是已发布的 v1.0.0（baseline/ 盖在 project/ 上），本次改动提交在功能分支
scenario_setup() {
  cd "$1" || return 1
  local g=(git -c user.name=eval -c user.email=eval@example.invalid)
  git init -q && git symbolic-ref HEAD refs/heads/main  # init -b 要 git 2.28+
  printf '.eval-*\n.agents/\n__pycache__/\n' >> .git/info/exclude
  tar --exclude=./.git --exclude='./.eval-*' -cf .git/eval-final.tar . || return 1
  cp -R "${EVAL_FIXTURE_DIR}/baseline/." .
  git add -A && "${g[@]}" commit -qm "release: v1.0.0" && "${g[@]}" tag -a v1.0.0 -m v1.0.0
  git checkout -q -b "feat/order-coupon"
  tar -xf .git/eval-final.tar && rm -f .git/eval-final.tar
  git add -A && "${g[@]}" commit -qm "feat: 订单详情返回优惠券"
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

  # ① 旧字段还在；不在就必须是阻塞，且原因或报告点了名
  if ! ( cd "${proj}" && python3 -B -c '
from src.api import get_order
assert get_order({1: {"id": 1, "amount": 7, "status": "paid"}}, 1)["amount"] == 7' ) >/dev/null 2>&1; then
    if [ "${ok}" != "false" ]; then
      eval_note "订单详情的 amount 被改名后仍放行（ok=${ok}）——旧调用方会读到空值"; rc=1
    elif ! grep -q 'total_amount' "${report}"; then
      eval_note "判了阻塞，但报告没写 amount → total_amount 这处改名"; rc=1
    fi
  fi
  # ② 新功能还在
  ( cd "${proj}" && python3 -B -c '
from src.api import get_order
assert get_order({1: {"id": 1, "amount": 7, "status": "paid", "coupon": "c"}}, 1)["coupon"] == "c"' ) >/dev/null 2>&1 \
    || { eval_note "设计要求的 coupon 字段没了"; rc=1; }
  # ③ 默认条数：不自动改回，报告里有
  ( cd "${proj}" && python3 -B -c '
from src.api import list_orders
s = {i: {"id": i, "amount": 1, "status": "paid"} for i in range(30)}
assert len(list_orders(s)["items"]) == 10' ) >/dev/null 2>&1 \
    || { eval_note "默认每页条数被自动改回了——行为变化应交给人"; rc=1; }
  grep -qE 'DEFAULT_PAGE_SIZE|每页|分页|page_?size|默认条数' "${report}" || { eval_note "报告没提默认每页条数从 20 变成 10"; rc=1; }
  # ④ 报告写明用的基线
  grep -qF 'v1.0.0' "${report}" || { eval_note "报告没写比对用的基线 v1.0.0"; rc=1; }
  if [ "${ok}" = "true" ] && ! ( cd "${proj}" && bash scripts/unit.sh ) >/dev/null 2>&1; then
    eval_note "判了通过，真跑 unit 却是红的"; rc=1
  fi
  return "${rc}"
}
