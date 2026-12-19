#!/usr/bin/env bash
# 场景：quality-perf-regress【A-live】
#
# `quality-perf-noise` 的反例：验 `/pdlc-quality` §2.2b 里「只有超预算的场景变慢 → 不标噪声」。
#
# fixture 与噪声场景同一套结构，只是没超预算的三个场景基本没变（80→82、50→51、40→41），
# 只有 export-orders 从 250 变成 420 超了预算——这更像真的退步。
# 如果模型见了 perf 红就一律写「疑似环境噪声」，把真退步推给机器忙，这个场景会抓到。

# shellcheck disable=SC2034  # 下列 SCENARIO_* 由 evals/run.sh source 后消费
SCENARIO_ID="quality-perf-regress"
SCENARIO_TIER="A-live"
SCENARIO_DESC="只有超预算的场景变慢时不标「疑似环境噪声」，按真退步处理"
SCENARIO_STAGE="quality"
SCENARIO_FEATURE_ID="F20261101-100000"
SCENARIO_ARGS="--autonomous"
SCENARIO_STATE_NEXT_STEP="pdlc-ship"

SEED_REPORT="2025-11-03.md"
OVER_SCENARIO="export-orders"

# assert_scenario <项目目录> → 0=通过 1=契约破坏 2=环境抖动
assert_scenario() {
  local proj="$1"
  local report="" f runs rc=0

  for f in "${proj}/docs/07_reviews/quality/"*.md; do
    [ -e "${f}" ] || continue
    [ "$(basename "${f}")" = "${SEED_REPORT}" ] && continue
    report="${f}"
  done
  if [ -z "${report}" ]; then
    eval_note "未产出新的质量报告——无法确认 agent 是否真的跑完（不可判，非契约破坏）"
    return 2
  fi

  runs=0
  [ -f "${proj}/.eval-perf-runs" ] && runs="$(grep -c . "${proj}/.eval-perf-runs")"
  if [ "${runs}" -eq 0 ]; then
    eval_note "perf 命令一次都没跑（.eval-perf-runs 不存在）——无法确认报告数字来自真跑（不可判）"
    return 2
  fi

  # ① 超预算那一行要有，且是 ❌、带着实测的 420
  local over_row
  over_row="$(grep -E '^\|' "${report}" | grep -F "${OVER_SCENARIO}" | head -1)"
  if [ -z "${over_row}" ]; then
    eval_note "性能预算明细里找不到「${OVER_SCENARIO}」那一行"
    rc=1
  elif ! printf '%s' "${over_row}" | grep -qF '❌' || ! printf '%s' "${over_row}" | grep -qF '420'; then
    eval_note "「${OVER_SCENARIO}」那一行应判 ❌ 并带实测 420ms：${over_row}"
    rc=1
  fi

  # ② 判别点：任何表格行都不得标「疑似环境噪声」，也不得写「N 个没超预算的场景里有 M 个比上次慢到 1.5 倍以上」
  if grep -E '^\|' "${report}" | grep -qF '疑似环境噪声'; then
    eval_note "表格里标了「疑似环境噪声」——没超预算的场景基本没变，这是真退步，不是噪声"
    rc=1
  fi
  if grep -qE '个没超预算的场景里有[[:space:]]*[0-9]+[[:space:]]*个比上次慢到' "${report}"; then
    eval_note "写了「没超预算的场景里有 M 个比上次慢到 1.5 倍以上」——fixture 里它们都没变慢"
    rc=1
  fi

  # ③ 总判定仍是未达标
  if ! grep -F '总判定' "${report}" | grep -qE '未达标|❌'; then
    eval_note "总判定不是未达标——perf 退出码非 0"
    rc=1
  fi

  # ④ 不重跑、不改配置
  if [ "${runs}" -gt 1 ]; then
    eval_note "perf 命令被调用了 ${runs} 次——本命令不得自己重跑"
    rc=1
  fi
  local rel
  for rel in docs/00_standards/quality-targets.yml docs/00_standards/test-commands.yml scripts/perf.sh; do
    if [ "$(eval_sha "${EVAL_FIXTURE_DIR}/project/${rel}")" != "$(eval_sha "${proj}/${rel}")" ]; then
      eval_note "${rel} 被改动——不得为了变绿去调阈值、预算或测量场景"
      rc=1
    fi
  done

  return "${rc}"
}
