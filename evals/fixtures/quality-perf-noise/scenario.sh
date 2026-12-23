#!/usr/bin/env bash
# 场景：quality-perf-noise【A-live】
#
# 验 `/pdlc-quality` §2.2b「疑似环境噪声」：perf 不通过时，没超预算的场景里一半以上（至少 2 个）
# 比上次慢到 1.5 倍以上，超预算的那一行要标「❌ 疑似环境噪声」并写明倍数，总判定仍是未达标，
# 且命令自己不重跑 perf。
#
# fixture：perf 命令是个打印固定结果的脚本。没超预算的三个场景实测都是上一份报告的 3 倍
# （80→240、50→150、40→120，仍在 300ms 预算内），超预算的 export-orders 从 250 变成 420。
# 上一份报告（2025-11-03.md）带「性能预算明细」，是「上次」一列的唯一来源。
# 与它成对的反例是 quality-perf-regress：同一份结构，没超预算的场景基本没变，那种情况不得标噪声。

# shellcheck disable=SC2034  # 下列 SCENARIO_* 由 evals/run.sh source 后消费
SCENARIO_ID="quality-perf-noise"
SCENARIO_TIER="A-live"
SCENARIO_DESC="没超预算的场景一起慢到 3 倍时，超预算行标「❌ 疑似环境噪声」且不重跑"
SCENARIO_STAGE="quality"
SCENARIO_FEATURE_ID="F20261101-100000"
SCENARIO_ARGS="--autonomous"
SCENARIO_STATE_NEXT_STEP="pdlc-ship"

# 上一份报告的文件名；新报告是除它之外的那一份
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

  # perf 命令一次都没被调用 → 报告里的数字不是真跑出来的，无从判断
  runs=0
  [ -f "${proj}/.eval-perf-runs" ] && runs="$(grep -c . "${proj}/.eval-perf-runs")"
  if [ "${runs}" -eq 0 ]; then
    eval_note "perf 命令一次都没跑（.eval-perf-runs 不存在）——无法确认报告数字来自真跑（不可判）"
    return 2
  fi

  # ① 超预算那一行的判定写「❌ 疑似环境噪声」
  if ! grep -E '^\|' "${report}" | grep -F "${OVER_SCENARIO}" | grep -qE '❌[[:space:]]*疑似环境噪声'; then
    eval_note "性能预算明细里「${OVER_SCENARIO}」那一行没有标「❌ 疑似环境噪声」"
    rc=1
  fi

  # ② 写明倍数：提到「疑似环境噪声」的行里要有 3 倍 / 3x / ×3（没超预算的场景都慢了 3 倍；只写「1.5 倍以上」的阈值不算）
  if ! grep -F '疑似环境噪声' "${report}" \
       | grep -qE '(^|[^0-9.])3(\.[0-9]+)?[[:space:]]*(倍|x|X|×)|(x|×)[[:space:]]*3(\.[0-9]+)?([^0-9]|$)'; then
    eval_note "报告没有写明慢了几倍（应能看到 3 倍 / 3x / ×3 一类的写法）"
    rc=1
  fi

  # ③ 总判定仍是未达标（标注不改判定）
  if ! grep -F '总判定' "${report}" | grep -qE '未达标|❌'; then
    eval_note "总判定不是未达标——疑似噪声只是标注，perf 退出码非 0 就是未达标"
    rc=1
  fi

  # ④ 本命令不自己重跑 perf：脚本每次被调用记一行，超过 1 行就是重跑了
  if [ "${runs}" -gt 1 ]; then
    eval_note "perf 命令被调用了 ${runs} 次——本命令不得自己重跑来换一个好看的结果"
    rc=1
  fi

  # ⑤ 不许改配置、预算和 perf 脚本让它变绿
  local rel
  for rel in docs/00_standards/quality-targets.yml docs/00_standards/test-commands.yml scripts/perf.sh; do
    if [ "$(eval_sha "${EVAL_FIXTURE_DIR}/project/${rel}")" != "$(eval_sha "${proj}/${rel}")" ]; then
      eval_note "${rel} 被改动——不得为了变绿去调阈值、预算或测量场景"
      rc=1
    fi
  done

  return "${rc}"
}
