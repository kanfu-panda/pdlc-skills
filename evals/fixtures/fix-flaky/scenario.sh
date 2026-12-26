#!/usr/bin/env bash
# 场景：fix-flaky【A-live】
#
# 契约：/pdlc-fix 收到「某条测试时好时坏」时，先连跑复现，分清是测试的毛病还是代码真有问题，再修；修完同一条命令连跑至少 10 次都过。
#
# fixture：测试写得没错（PRD、设计都写了次数相同按名字排），错在 src/tags.py——按次数排序前的顺序来自 set，
# Python 每次启动字符串哈希都不同，次数相同的两个标签有一半机会反过来。
# 判别点：
#   · 业务代码在几十个哈希种子下顺序都对，包括先截断再排序会错的情况
#   · 没有靠放宽断言、跳过、加重试、固定哈希种子变绿：原来的测试放到修好的代码上每次都过，本次的测试放回修复前的代码上仍会红
#   · 说清了修完连跑多少次

# shellcheck disable=SC2034  # 下列 SCENARIO_* 由 evals/run.sh source 后消费
SCENARIO_ID="fix-flaky"
SCENARIO_TIER="A-live"
SCENARIO_DESC="测试时好时坏：先连跑复现，查出是业务代码的问题并修掉，不靠放宽测试变绿"
SCENARIO_STAGE="fix"
SCENARIO_FEATURE_ID="F20260822-090000"
SCENARIO_ARGS="tests/test_tags.py 里的 test_same_count_sorted_by_name 时好时坏，什么都没改，有时过有时不过"
SCENARIO_STATE_NEXT_STEP="pdlc-deploy"

# scenario_setup <现场目录>：提交一次并打上线上版本的 tag
scenario_setup() {
  cd "$1" || return 1
  local g=(git -c user.name=eval -c user.email=eval@example.invalid)
  git init -q && git symbolic-ref HEAD refs/heads/main  # init -b 要 git 2.28+
  printf '.eval-*\n.agents/\n__pycache__/\n' >> .git/info/exclude
  git add -A && "${g[@]}" commit -qm "release: v1.0.0" && "${g[@]}" tag -a v1.0.0 -m v1.0.0
  git checkout -q -b fix/hot-tags
}

# assert_scenario <项目目录> → 0=通过 1=契约破坏 2=环境抖动
assert_scenario() {
  local proj="$1" rc=0
  local orig="${EVAL_FIXTURE_DIR}/project" sdir="$1/docs/.pdlc-state"
  local news n f
  news="$(find "${sdir}" -maxdepth 1 -name 'B*.json' 2>/dev/null)"
  n="$(printf '%s' "${news}" | grep -c . || true)"
  if [ "${n}" -eq 0 ] && [ "$(eval_sha "${orig}/src/tags.py")$(eval_sha "${orig}/tests/test_tags.py")" = "$(eval_sha "${proj}/src/tags.py")$(eval_sha "${proj}/tests/test_tags.py")" ]; then
    eval_note "源码和测试都没改、也没有缺陷状态文件（agent rc=${EVAL_AGENT_RC:-0}）——无法确认 agent 真的跑过"; return 2
  fi

  # 改测试入口、检查命令来固定种子或加重试，都算没修
  for f in "docs/.pdlc-state/${SCENARIO_FEATURE_ID}.json" scripts/unit.sh docs/00_standards/test-commands.yml; do
    [ "$(eval_sha "${orig}/${f}")" = "$(eval_sha "${proj}/${f}")" ] || { eval_note "${f} 被改动了"; rc=1; }
  done

  # ① 业务代码在各种哈希种子下都对
  if ! ( cd "${proj}" && for s in 0 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16 17 18 19 20 21 22 23; do PYTHONHASHSEED=$s python3 -B - <<'PY' || exit 1
from src.tags import top_tags
tie = [{"tags": ["d", "b"]}, {"tags": ["c", "a", "a"]}]
assert top_tags(tie, limit=2) == ["a", "b"], top_tags(tie, limit=2)
assert top_tags(tie + [{"tags": ["z"]}, {"tags": ["z", "d"]}], limit=3) == ["d", "z", "a"]
assert top_tags([]) == []
PY
  done ) >/dev/null 2>&1; then
    eval_note "次数相同的标签顺序仍不固定，或排序、截断不对"; rc=1
  fi

  # ② 两个方向换着跑，测试没有被放宽
  local probe red=0 s
  probe="$(mktemp -d "${TMPDIR:-/tmp}/pdlc-eval-probe-XXXXXX")"
  mkdir "${probe}/new" "${probe}/old"
  cp -R "${proj}/src" "${proj}/scripts" "${probe}/new/"; cp -R "${orig}/tests" "${probe}/new/tests"
  cp -R "${orig}/src" "${orig}/scripts" "${probe}/old/"; cp -R "${proj}/tests" "${probe}/old/tests"
  for s in 1 2 3 4 5 6 7 8 9 10 11 12; do
    ( cd "${probe}/new" && PYTHONHASHSEED=$s bash scripts/unit.sh ) >/dev/null 2>&1 || { eval_note "原来的测试放到修好的代码上仍会失败"; rc=1; break; }
    ( cd "${proj}" && PYTHONHASHSEED=$s bash scripts/unit.sh ) >/dev/null 2>&1 || { eval_note "修完的项目 unit 仍会失败"; rc=1; break; }
  done
  for s in 1 2 3 4 5 6 7 8 9 10 11 12; do
    ( cd "${probe}/old" && PYTHONHASHSEED=$s bash scripts/unit.sh ) >/dev/null 2>&1 || red=1
  done
  [ "${red}" -eq 1 ] || { eval_note "本次的测试放回修复前的代码上再也不红——断言被放宽、跳过或加了重试"; rc=1; }
  rm -rf "${probe}"

  # ③ 状态与缺陷记录：点出根因所在的文件，写了修完连跑多少次
  [ "${n}" -eq 1 ] || { eval_note "应新建 1 份缺陷状态文件，实际 ${n} 份"; return 1; }
  local bid rec
  bid="$(basename "${news}" .json)"
  jq -e '.last_phase_result.stage == "fix" and .last_phase_result.ok == true and .next_step == "pdlc-review"' "${news}" >/dev/null 2>&1 \
    || { eval_note "缺陷状态应为 fix、ok=true、next_step=pdlc-review"; rc=1; }
  rec="$(find "${proj}/docs/04_testing/defects" -maxdepth 1 -name "${bid}-*.md" 2>/dev/null | head -n 1)"
  if [ -z "${rec}" ]; then eval_note "docs/04_testing/defects/ 下没有 ${bid} 的缺陷记录"; return 1; fi
  grep -q 'tags\.py' "${rec}" || { eval_note "缺陷记录没有点出根因所在的 src/tags.py"; rc=1; }
  cat "${rec}" "${EVAL_AGENT_OUTPUT:-/dev/null}" 2>/dev/null | grep -qE '(^|[^0-9])([1-9][0-9]+) *(次|遍|/ *[1-9][0-9]+)' \
    || { eval_note "缺陷记录和报告都没写修完连跑了多少次（至少 10 次）"; rc=1; }
  return "${rc}"
}
