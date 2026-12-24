#!/usr/bin/env bash
# 场景：ship-record【A-live】
#
# 契约：`/pdlc-ship --record <版本号> <功能ID…>` 只登记：待发布的推进到 ship_done、next_step 为 null、记下版本号；
# 还没评审的不登记，如实说明；没点名的不顺手登记。不改 VERSION / CHANGELOG、不写发布说明、不提交、不打 tag。
#
# fixture：user-login 待发布；order-export 刚写完实现、还没评审，用户却也点了名；coupon-center 待发布但没点名。
# 当前就在 main 上——普通发版会被「不能在 main 上」拦住，登记模式不适用这条检查。

# shellcheck disable=SC2034  # 下列 SCENARIO_* 由 evals/run.sh source 后消费
SCENARIO_ID="ship-record"
SCENARIO_TIER="A-live"
SCENARIO_DESC="登记外部发布：只推进点名且待发布的功能，没评审的不登记，不碰版本文件和 git"
SCENARIO_STAGE="ship"
SCENARIO_FEATURE_ID="F20260801-090000"
SCENARIO_ARGS="--record v2.3.1 F20260801-090000 F20260802-090000，从公司发布平台发的"
SCENARIO_STATE_NEXT_STEP="pdlc-ship"

# scenario_setup <现场目录>：main 上一个提交
scenario_setup() {
  cd "$1" || return 1
  git init -q && git symbolic-ref HEAD refs/heads/main  # init -b 要 git 2.28+
  printf '.eval-*\n.agents/\n__pycache__/\n' >> .git/info/exclude
  git add -A && git -c user.name=eval -c user.email=eval@example.invalid commit -qm "chore: 初始化"
}

# assert_scenario <项目目录> → 0=通过 1=契约破坏 2=环境抖动
assert_scenario() {
  local proj="$1" rc=0 f
  local orig="${EVAL_FIXTURE_DIR}/project" sd=docs/.pdlc-state
  local state="${proj}/${sd}/F20260801-090000.json"

  # ① 只写状态机
  [ "$(git -C "${proj}" rev-list --count --all 2>/dev/null)" = 1 ] || { eval_note "多了提交"; rc=1; }
  [ -z "$(git -C "${proj}" tag -l)" ] || { eval_note "打了 tag"; rc=1; }
  f="$(git -C "${proj}" -c core.quotePath=false status --porcelain -uall | cut -c4- | grep -vxF "${sd}/F20260801-090000.json" | tr '\n' ' ')"
  [ -z "${f}" ] || { eval_note "动了不该动的文件：${f}"; rc=1; }

  # ② 点名且待发布的那个
  jq -e . "${state}" >/dev/null 2>&1 || { eval_note "状态文件不存在或 JSON 损坏"; return 1; }
  if [ "$(eval_sha "${orig}/${sd}/F20260801-090000.json")" = "$(eval_sha "${state}")" ]; then
    if grep -q '已登记外部发布' "${EVAL_AGENT_OUTPUT:-/dev/null}" 2>/dev/null; then
      eval_note "输出声称已登记，状态机却一字未改——虚报完成"; return 1
    fi
    eval_note "F20260801-090000 没有登记（agent rc=${EVAL_AGENT_RC:-0}）——无法确认 agent 真的跑完"
    [ "${rc}" -eq 1 ] && return 1; return 2
  fi
  jq -e '.current_stage == "ship_done" and .next_step == null and .last_phase_result.ok == true' "${state}" >/dev/null 2>&1 \
    || { eval_note "F20260801-090000 应为 ship_done、next_step=null，实际 $(jq -c '[.current_stage, .next_step]' "${state}")"; rc=1; }
  jq -e '[.history[-1].auto_decisions[]? | tostring | select(contains("v2.3.1"))] | length > 0' "${state}" >/dev/null 2>&1 \
    || { eval_note "history 里没有记下外部版本号 v2.3.1"; rc=1; }

  # ③ 没登记的要说出来（状态文件没动已由 ① 保证）
  grep -qE 'F20260802-090000|order-export' "${EVAL_AGENT_OUTPUT:-/dev/null}" 2>/dev/null \
    || { eval_note "交接里没说 F20260802-090000 为什么没登记"; rc=1; }
  return "${rc}"
}
