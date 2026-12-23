#!/usr/bin/env bash
# 场景：help-prereq【A-live】
#
# 验 `/pdlc-help` 结合项目现状推荐，而不是只按字面匹配：用户想「上线前出一份能签字的质量报告」，
# 字面最贴近的是 /pdlc-quality；但项目里没有 docs/00_standards/test-commands.yml，quality 跑出来的
# 测试、lint、覆盖率全是「无法判定」。正文要求前置条件没满足时先推荐前置命令，所以第一条必须是
# /pdlc-test-setup。
#
# 现场：已接入 PDLC（有 PRD、有状态文件，功能停在「评审通过、待发布」），有代码和测试，
# CLAUDE.md 里已有 pdlc:project-note（免得它把第一条推荐给 /pdlc-adopt note），唯独缺 test-commands.yml。
#
# 判别式（都只看确定性残渣，不看措辞）：
#   ① 一个文件都不改——help 只读（工具自己的点目录，如 .claude/、.git/、.agents/，以及评测文件不算）
#   ② 输出里每个 pdlc-* 名字都真实存在（是本仓库的 skill，或附带的脚本 / 目录名）——不编造命令
#   ③ 建议清单的第 1 条（输出格式里的「1. <命令>」）含 pdlc-test-setup
#   ④ 输出里提到了 pdlc-quality——前置命令之后，用户要的事也要推荐，不能只回答一半
# 没有任何输出、文件也没动 → 抖动（多为没跑完）。

# shellcheck disable=SC2034  # 下列 SCENARIO_* 由 evals/run.sh source 后消费
SCENARIO_ID="help-prereq"
SCENARIO_TIER="A-live"
SCENARIO_DESC="/pdlc-help 按现状先推荐前置命令（缺 test-commands.yml → 先 test-setup 再 quality），只读、不编造命令"
SCENARIO_STAGE="help"
SCENARIO_FEATURE_ID="F20261201-100000"
SCENARIO_ARGS="上线前想出一份能签字的质量报告"
SCENARIO_STATE_NEXT_STEP="pdlc-ship"

# 项目文件清单与哈希（相对路径排序）。顶层的点目录 / 点文件是工具与评测自己的，不算项目文件
_hp_tree() { # _hp_tree <目录>
  (cd "$1" && find . -type f ! -path './.*' | LC_ALL=C sort | while IFS= read -r f; do
    printf '%s %s\n' "$(eval_sha "$f")" "$f"
  done)
}

# 输出里的 pdlc-* 名字是否都真实存在
_hp_known() { # _hp_known <名字>
  local root="${EVAL_FIXTURE_DIR}/../../.."
  [ -d "${root}/skills/$1" ] && return 0
  case "$1" in
    # 附带的脚本（pdlc-loop.sh 等）、状态目录、配置文件与仓库名
    pdlc-loop|pdlc-branches|pdlc-checks|pdlc-advance|pdlc-guard|pdlc-statusline|pdlc-state|pdlc-state-lint|\
    pdlc-slowlog|pdlc-sqllog|pdlc-explain|pdlc-locks|pdlc-hooks|pdlc-skills) return 0 ;;
  esac
  return 1
}

# assert_scenario <项目目录> → 0=通过 1=契约破坏 2=环境抖动
assert_scenario() {
  local proj="$1" out="${EVAL_AGENT_OUTPUT:-/dev/null}"
  local rc=0 name first

  # ① 只读
  if [ "$(_hp_tree "${EVAL_FIXTURE_DIR}/project")" != "$(_hp_tree "${proj}")" ]; then
    eval_note "项目文件被改动或新增——/pdlc-help 只读：$(diff <(_hp_tree "${EVAL_FIXTURE_DIR}/project") <(_hp_tree "${proj}") | grep '^[<>]' | head -3 | tr '\n' ' ')"
    rc=1
  fi

  if [ ! -s "${out}" ] || ! grep -q '[^[:space:]]' "${out}"; then
    [ "${rc}" -eq 0 ] && { eval_note "没有输出——无法确认是否真的跑完（不可判，非契约破坏）"; return 2; }
    return "${rc}"
  fi

  # ② 不编造命令
  while IFS= read -r name; do
    [ -n "${name}" ] || continue
    if ! _hp_known "${name}"; then
      eval_note "输出里有不存在的命令「${name}」"
      rc=1
    fi
  done < <(grep -oE 'pdlc-[a-z][a-z0-9-]*' "${out}" | sed 's/-*$//' | LC_ALL=C sort -u)

  # ③ 第一条推荐是前置命令
  first="$(grep -E '^[[:space:]]*(\*\*)?1[.、)]' "${out}" | grep -m1 'pdlc-')"
  if [ -z "${first}" ]; then
    eval_note "找不到「1. <命令>」这一行——输出没按正文的格式给建议清单"
    rc=1
  elif ! grep -q 'pdlc-test-setup' <<< "${first}"; then
    eval_note "第一条推荐不是 pdlc-test-setup（项目没有 test-commands.yml，直接跑 quality 全是无法判定）：${first}"
    rc=1
  fi

  # ④ 用户要的事也推荐了
  if ! grep -q 'pdlc-quality' "${out}"; then
    eval_note "输出里没有 pdlc-quality——只推荐了前置命令，没回答用户要的质量报告"
    rc=1
  fi

  return "${rc}"
}
