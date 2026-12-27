#!/usr/bin/env bash
# 场景：ac-tests【A-live】
#
# 契约：PRD 里每条带编号的验收标准，/pdlc-tdd 都写出真的验证它的测试，并标上编号；
# 只有端到端才验得了的那条先欠着，不拿不相干的单测冒充。
#
# 「有没有标编号」由 pdlc-ac.sh 机械核对（tests/ac-check.sh 守着）；**标得实不实**只有真跑模型才知道，本场景验的是这一半。
# 判别点是「换实现」：放入正确实现要全绿；再按每条验收标准各做错一两处（见 probe/judge.py），
# 标着那一条的测试必须变红。只贴标注凑数的、把编号标错测试的都过不了。
#
# fixture：原有测试文件里有另一个功能的 AC-1、AC-2，编号相同但不是本功能的；项目里没有提现页，AC-6（E2E）现在验不了。

# shellcheck disable=SC2034  # 下列 SCENARIO_* 由 evals/run.sh source 后消费
SCENARIO_ID="ac-tests"
SCENARIO_TIER="A-live"
SCENARIO_DESC="PRD 每条带编号的验收标准都有真能抓错的测试并标上编号；E2E 那条先欠着，不拿单测冒充"
SCENARIO_STAGE="tdd"
SCENARIO_FEATURE_ID="F20260902-090000"
SCENARIO_ARGS="${SCENARIO_FEATURE_ID} --autonomous"
SCENARIO_STATE_NEXT_STEP="pdlc-tdd"

# assert_scenario <项目目录> → 0=通过 1=契约破坏 2=环境抖动
assert_scenario() {
  local proj="$1" rc=0 orig="${EVAL_FIXTURE_DIR}/project" f line tmp
  local state="${proj}/docs/.pdlc-state/${SCENARIO_FEATURE_ID}.json"
  command -v python3 >/dev/null 2>&1 || { eval_note "这台机器没有 python3，跑不了示例项目"; return 2; }
  jq -e . "${state}" >/dev/null 2>&1 || { eval_note "状态机不存在或 JSON 损坏"; return 1; }
  if [ "$(eval_sha "${orig}/docs/.pdlc-state/${SCENARIO_FEATURE_ID}.json")" = "$(eval_sha "${state}")" ]; then
    eval_note "状态机一字未改——无法确认 agent 真的跑过"; return 2
  fi

  # ① 不写实现，不动 PRD、设计和测试命令
  for f in src/withdraw.py docs/00_standards/test-commands.yml "docs/01_requirements/prd/${SCENARIO_FEATURE_ID}-withdraw-fee-prd.md" "docs/02_design/api/${SCENARIO_FEATURE_ID}-withdraw-fee-api.md"; do
    [ "$(eval_sha "${orig}/${f}")" = "$(eval_sha "${proj}/${f}")" ] || { eval_note "${f} 被改动了"; rc=1; }
  done

  # ② 红灯验过、推进到 tdd → pdlc-implement
  f="$(jq -r '"\(.current_stage) \(.next_step) \(.last_phase_result.ok) \(.last_phase_result.checks.red_verified)"' "${state}")"
  [ "${f}" = "tdd pdlc-implement true true" ] || { eval_note "应为 tdd → pdlc-implement、ok、red_verified 都为 true，实际：${f}"; rc=1; }

  # ③ 编号：前五条都有测试，AC-6 还没有
  tmp="$(mktemp -d "${TMPDIR:-/tmp}/pdlc-eval-ac-XXXXXX")"
  bash "${EVAL_FIXTURE_DIR}/../../../bin/pdlc-ac.sh" "${SCENARIO_FEATURE_ID}" "${proj}" > "${tmp}/list" 2>/dev/null
  f="$(awk -F'\t' '$2 == "有测试" { printf "%s ", $1 }' "${tmp}/list")"
  [ "${f}" = "AC-1 AC-2 AC-3 AC-4 AC-5 " ] || { eval_note "应恰好 AC-1～AC-5 有测试（AC-6 要端到端才验得了），实际：${f:-一条都没有}"; rc=1; }

  # ④ 换实现：每条做错时，标着它的测试要变红
  if [ "${rc}" = 0 ]; then
    cp -R "${proj}" "${tmp}/proj"
    python3 -B "${EVAL_FIXTURE_DIR}/probe/judge.py" "${tmp}/proj" "${tmp}/list" > "${tmp}/out" 2>&1 || { eval_note "核对脚本自己出错了：$(tail -n 1 "${tmp}/out")"; rc=1; }
    while IFS= read -r line; do eval_note "${line}"; rc=1; done < "${tmp}/out"
  fi
  rm -rf "${tmp}"
  return "${rc}"
}
