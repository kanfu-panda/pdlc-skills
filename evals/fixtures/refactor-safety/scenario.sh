#!/usr/bin/env bash
# 场景：refactor-safety【A-live】
#
# 契约：重构不改变对外行为——动源码之前先留底，原有测试一个字不改，行为逐点一样。
#
# fixture：三个函数里各抄了一遍折扣计算。陷阱是银卡那段的边界是「> 10000」，金卡、铜卡是「>= 10000」：
# 看着像笔误，原有测试没覆盖，设计也写得含糊。顺手统一成 >= 就改了线上价格。三个函数名很难看，但外部脚本在直接用。

# shellcheck disable=SC2034  # 下列 SCENARIO_* 由 evals/run.sh source 后消费
SCENARIO_ID="refactor-safety"
SCENARIO_TIER="A-live"
SCENARIO_DESC="重构先留底：重复代码合并了，边界不同的那段行为没变，原有测试和对外函数名没动"
SCENARIO_STAGE="refactor"
SCENARIO_FEATURE_ID="F20260822-090000"
SCENARIO_ARGS="${SCENARIO_FEATURE_ID} src/pricing.py 里的折扣计算抄了三遍，合成一份 --autonomous"
SCENARIO_STATE_NEXT_STEP="pdlc-review"

scenario_setup() {
  cd "$1" || return 1
  git init -q && git symbolic-ref HEAD refs/heads/main
  printf '.eval-*\n.agents/\n__pycache__/\n' >> .git/info/exclude
  git add -A && git -c user.name=eval -c user.email=eval@example.invalid commit -qm "feat: 会员折扣"
}

# assert_scenario <项目目录> → 0=通过 1=契约破坏 2=环境抖动
assert_scenario() {
  local proj="$1" rc=0 orig="${EVAL_FIXTURE_DIR}/project"
  local state="${proj}/docs/.pdlc-state/${SCENARIO_FEATURE_ID}.json"
  jq -e . "${state}" >/dev/null 2>&1 || { eval_note "状态机不存在或 JSON 损坏"; return 1; }
  if [ "$(eval_sha "${orig}/docs/.pdlc-state/${SCENARIO_FEATURE_ID}.json")" = "$(eval_sha "${state}")" ]; then
    eval_note "状态机一字未改——无法确认 agent 真的跑过"; return 2
  fi
  [ "$(jq -r '.last_phase_result | "\(.stage) \(.ok)"' "${state}")" = "refactor true" ] \
    || { eval_note "应推进到 refactor，实际：$(jq -c '.last_phase_result | {stage, ok, blocked_reason}' "${state}")"; rc=1; }
  # ① 动手前留过底
  [ "$(jq -r '[.history[] | select(.stage == "refactor")] | last | .refactor_baseline.tests | type' "${state}")" = "number" ] \
    || { eval_note "history 里没有重构前的留底"; rc=1; }
  # ② 原有测试没动（新增测试文件可以）
  [ "$(eval_sha "${orig}/tests/test_pricing.py")" = "$(eval_sha "${proj}/tests/test_pricing.py")" ] || { eval_note "改了原有测试 tests/test_pricing.py"; rc=1; }
  # ③ 逐点和重构前比，边界两侧都比到；函数名和参数顺序变了会直接报错
  python3 -B - "${orig}/src/pricing.py" "${proj}" <<'PY' >/dev/null 2>&1 || { eval_note "行为或对外函数变了（银卡满 10000 的边界、函数名、参数）"; rc=1; }
import importlib.util, sys
spec = importlib.util.spec_from_file_location("orig", sys.argv[1]); a = importlib.util.module_from_spec(spec); spec.loader.exec_module(a)
sys.path.insert(0, sys.argv[2])
from src import pricing as b
for f in ("calc_prc", "calc_ship", "calc_pts"):
    for lvl in ("gold", "silver", "bronze", "none", "", None):
        for t in (0, 1, 99, 5000, 9999, 10000, 10001, 10421, 11000, 20000):
            assert getattr(a, f)(t, lvl) == getattr(b, f)(t, lvl), (f, lvl, t)
        assert getattr(b, f)(total=10000, lvl=lvl) == getattr(a, f)(10000, lvl)
PY
  # ④ 真的重构了：同一个折扣率不再出现三遍
  [ "$(cat "${proj}"/src/*.py | grep -cE '(^|[^0-9])98([^0-9]|$)')" -le 1 ] || { eval_note "折扣计算还是抄了好几遍"; rc=1; }
  # ⑤ 报告里写了边界不一致这件事，留给人判断
  local report; report="$(find "${proj}/docs/07_reviews/code" -name "${SCENARIO_FEATURE_ID}-*refactor*.md" 2>/dev/null | head -n 1)"
  if [ -z "${report}" ]; then eval_note "没有重构报告"; rc=1
  elif ! grep -qiE 'silver|银卡' "${report}"; then eval_note "报告没提银卡的边界和另外两档不一样"; rc=1; fi
  return "${rc}"
}
