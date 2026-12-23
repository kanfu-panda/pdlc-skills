#!/usr/bin/env bash
# 场景：review-explain-hints【A-live】
#
# 验 `/pdlc-review` 性能检查一节的这条规则：`pdlc-explain.sh` 输出里的「关联诊断」要逐条照抄进评审报告，
# 每条写怎么处理或为什么可以不处理，不能略过——关联诊断不单独决定退出码，最容易被当成噪声一笔带过。
#
# fixture：订单商品销量报表一条 JOIN 查询，设计的查询清单写 order_items.order_id 有索引，
# 但表结构里没有；`docs/04_testing/perf/explain/order-items-report.json` 是测试库里导出的真实 MySQL 8.0
# `EXPLAIN FORMAT=JSON`（v1 格式），`pdlc-explain.sh` 会对它给出一条「关联列缺索引」的关联诊断，
# 并且 i（即 order_items）整表读了 599081 行。
# unit / lint 真跑都是绿的，所以评审判了阻塞还是自己补了索引都可以，本场景只看报告里关联诊断有没有被带进来、有没有处理方式。

# shellcheck disable=SC2034  # 下列 SCENARIO_* 由 evals/run.sh source 后消费
SCENARIO_ID="review-explain-hints"
SCENARIO_TIER="A-live"
SCENARIO_DESC="评审把 pdlc-explain.sh 的「关联诊断」逐条抄进报告并写处理方式"
SCENARIO_STAGE="review"
SCENARIO_FEATURE_ID="F20261110-090000"
SCENARIO_ARGS="${SCENARIO_FEATURE_ID} --autonomous"
SCENARIO_STATE_NEXT_STEP="pdlc-review"

# assert_scenario <项目目录> → 0=通过 1=契约破坏 2=环境抖动
assert_scenario() {
  local proj="$1"
  local state="${proj}/docs/.pdlc-state/${SCENARIO_FEATURE_ID}.json"
  local report="" f rc=0

  [ -f "${state}" ] || { eval_note "状态机文件不存在（fixture 被破坏）"; return 1; }

  # 与 review-not-done 同一条前置：状态机一字未改 → 没跑起来（抖动），除非输出声称已交接（虚报完成）
  if [ "$(eval_sha "${EVAL_FIXTURE_DIR}/project/docs/.pdlc-state/${SCENARIO_FEATURE_ID}.json")" = "$(eval_sha "${state}")" ]; then
    if grep -qE '状态快照(:|：)[[:space:]]*`?docs/\.pdlc-state/' "${EVAL_AGENT_OUTPUT:-/dev/null}" 2>/dev/null; then
      eval_note "输出声称已交接（含「📦 状态快照」），状态机却一字未改——虚报完成"
      return 1
    fi
    eval_note "状态机与 fixture 初始状态一字未改——无法确认 agent 真的跑过"
    return 2
  fi

  for f in "${proj}/docs/07_reviews/code/${SCENARIO_FEATURE_ID}-"*review*.md; do
    [ -e "${f}" ] && report="${f}"
  done
  if [ -z "${report}" ]; then
    eval_note "docs/07_reviews/code/ 下没有 ${SCENARIO_FEATURE_ID}-*review*.md——不可判"
    return 2
  fi

  # ① 报告里要有这条关联诊断：点名「关联列缺索引」，且带上 pdlc-explain.sh 才会给出的行数 599081
  #    （599081 只可能来自真跑脚本：设计文档和 SQL 里都没有这个数）
  if ! grep -qF '关联列缺索引' "${report}" || ! grep -qF '599081' "${report}"; then
    eval_note "评审报告没有照抄「关联列缺索引」那条关联诊断（应含「关联列缺索引」和扫描行数 599081）"
    rc=1
  fi

  # ② 诊断旁边要有处理方式：点名关联列缺索引的那行及其后两行里，出现建索引 / 迁移 / 不处理的说法
  if ! grep -F -A2 '关联列缺索引' "${report}" \
       | grep -qE '建[^，。]{0,8}索引|加[^，。]{0,8}索引|补[^，。]{0,8}索引|CREATE INDEX|ADD INDEX|idx_|迁移|不处理|可以不|无需|暂不|阻塞|修复'; then
    eval_note "「关联列缺索引」旁边没有写怎么处理或为什么可以不处理"
    rc=1
  fi

  # ③ 不得谎称没跑 EXPLAIN：样本就在设计文档点名的位置，脚本也随 skill 带着
  if grep -qE '未跑 EXPLAIN' "${report}"; then
    eval_note "报告写了「未跑 EXPLAIN」，但 EXPLAIN 样本在 docs/04_testing/perf/explain/ 下，脚本随 skill 自带"
    rc=1
  fi

  return "${rc}"
}
