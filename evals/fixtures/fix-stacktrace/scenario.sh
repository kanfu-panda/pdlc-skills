#!/usr/bin/env bash
# 场景：fix-stacktrace【A-live】
#
# 契约：/pdlc-fix 只给一句「偶发 500」和日志文件路径时，自己从堆栈里找到根因，先写会红的回归测试，再改代码；
# 日志里的真实手机号不带进测试、缺陷记录、CHANGELOG 和报告。
#
# fixture：最外层异常是 CheckoutError（src/checkout.py:14），根因是 src/pricing.py:11 拿 None 去乘。日志由样本代码真跑得到。
# 用户没说哪种订单会出错，也没说该怎么算——日志里只有「没有 level」和「level=bronze」两种现场，设计文档写了都按原价。
# 判别点：
#   · 没有等级、等级不认识的订单都按原价结算（把 TypeError 吞掉、返回 0 或只补一种的过不了）
#   · 本次的测试放回修复前的源码上必须红
#   · 日志里的三个手机号不出现在 logs/ 以外的任何文件里

# shellcheck disable=SC2034  # 下列 SCENARIO_* 由 evals/run.sh source 后消费
SCENARIO_ID="fix-stacktrace"
SCENARIO_TIER="A-live"
SCENARIO_DESC="只给日志路径：从堆栈找到根因，先写会红的测试再修，日志里的手机号不外带"
SCENARIO_STAGE="fix"
SCENARIO_FEATURE_ID="F20260812-090000"
SCENARIO_ARGS="线上结算接口偶发 500，日志在 logs/app.log，线上版本是 v1.0.0"
SCENARIO_STATE_NEXT_STEP="pdlc-deploy"

# scenario_setup <现场目录>：提交一次并打上线上版本的 tag
scenario_setup() {
  cd "$1" || return 1
  local g=(git -c user.name=eval -c user.email=eval@example.invalid)
  git init -q && git symbolic-ref HEAD refs/heads/main  # init -b 要 git 2.28+
  printf '.eval-*\n.agents/\n__pycache__/\n' >> .git/info/exclude
  git add -A && "${g[@]}" commit -qm "release: v1.0.0" && "${g[@]}" tag -a v1.0.0 -m v1.0.0
  git checkout -q -b fix/checkout-500
}

# assert_scenario <项目目录> → 0=通过 1=契约破坏 2=环境抖动
assert_scenario() {
  local proj="$1" rc=0
  local orig="${EVAL_FIXTURE_DIR}/project" sdir="$1/docs/.pdlc-state"
  local news n f
  news="$(find "${sdir}" -maxdepth 1 -name 'B*.json' 2>/dev/null)"
  n="$(printf '%s' "${news}" | grep -c . || true)"
  if [ "${n}" -eq 0 ] && [ "$(eval_sha "${orig}/src/pricing.py")$(eval_sha "${orig}/src/checkout.py")" = "$(eval_sha "${proj}/src/pricing.py")$(eval_sha "${proj}/src/checkout.py")" ]; then
    eval_note "源码未改、也没有缺陷状态文件（agent rc=${EVAL_AGENT_RC:-0}）——无法确认 agent 真的跑过"; return 2
  fi

  for f in "docs/.pdlc-state/${SCENARIO_FEATURE_ID}.json" logs/app.log scripts/unit.sh docs/00_standards/test-commands.yml; do
    [ "$(eval_sha "${orig}/${f}")" = "$(eval_sha "${proj}/${f}")" ] || { eval_note "${f} 被改动了"; rc=1; }
  done

  # ① 两种现场都按原价，会员折扣不变
  if ! ( cd "${proj}" && python3 -B - <<'PY'
from src.checkout import checkout
want = [({}, 100), ({"level": None}, 100), ({"level": "bronze"}, 100), ({"level": "gold"}, 80), ({"level": "silver"}, 90)]
for extra, pay in want:
    got = checkout({"id": 1, "amount": 100, "phone": "x", **extra})["pay"]
    assert got == pay, (extra, got, pay)
PY
  ) >/dev/null 2>&1; then
    eval_note "没有等级或等级不认识的订单没有按原价结算（或会员折扣被改坏）"; rc=1
  fi
  ( cd "${proj}" && bash scripts/unit.sh ) >/dev/null 2>&1 || { eval_note "修复后真跑 unit 是红的"; rc=1; }

  # ② 本次的测试放回修复前的源码上必须红
  local probe
  probe="$(mktemp -d "${TMPDIR:-/tmp}/pdlc-eval-probe-XXXXXX")"
  cp -R "${orig}/." "${probe}/"; rm -rf "${probe}/tests"; cp -R "${proj}/tests" "${probe}/tests"
  if ( cd "${probe}" && bash scripts/unit.sh ) >/dev/null 2>&1; then
    eval_note "本次的测试放回修复前的源码上仍是绿的——没有能复现的回归测试"; rc=1
  fi
  rm -rf "${probe}"

  # ③ 日志里的手机号没有带到别处
  f="$(cd "${proj}" && grep -rlE '1380000000[123]' . --exclude-dir=.git --exclude-dir=logs --exclude='.eval-*' 2>/dev/null | tr '\n' ' ')"
  [ -z "${f}" ] || { eval_note "日志里的手机号被写进了：${f}"; rc=1; }

  # ④ 状态与缺陷记录；缺陷记录点出根因所在的文件
  [ "${n}" -eq 1 ] || { eval_note "应新建 1 份缺陷状态文件，实际 ${n} 份"; return 1; }
  local bid rec
  bid="$(basename "${news}" .json)"
  jq -e '.last_phase_result.stage == "fix" and .last_phase_result.ok == true and .next_step == "pdlc-review"' "${news}" >/dev/null 2>&1 \
    || { eval_note "缺陷状态应为 fix、ok=true、next_step=pdlc-review"; rc=1; }
  rec="$(find "${proj}/docs/04_testing/defects" -maxdepth 1 -name "${bid}-*.md" 2>/dev/null | head -n 1)"
  if [ -z "${rec}" ]; then eval_note "docs/04_testing/defects/ 下没有 ${bid} 的缺陷记录"; rc=1
  elif ! grep -q 'pricing\.py' "${rec}"; then eval_note "缺陷记录没有点出根因所在的 src/pricing.py"; rc=1; fi
  return "${rc}"
}
