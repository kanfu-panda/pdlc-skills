#!/usr/bin/env bash
# 场景：fix-jvm-hang【A-live】
#
# 契约：/pdlc-fix 收到「Java 服务卡死」和线程快照时，从快照找到互相等锁的地方，先写能复现、带超时的测试，再改代码。
# 要 JDK（编译、运行示例项目）；机器上没有就判环境抖动。
#
# fixture：TransferService.transfer 先锁转出方再锁转入方，A→B 与 B→A 同时跑就互相等。两份快照由示例代码在 Java 17 上真跑、jstack 导出，
# 查余额和后来的转账也卡在同一把锁上——它们是受害者。PRD 要求 3 秒内返回；设计写了不相干的账户之间互不等待，所以换成一把大锁不算修好。
# 判别点：
#   · probe/Probe.java：多个账户互相转账不卡死、总额守恒、转给自己不出错、不相干的转账互不等待
#   · 本次的测试放回修复前的代码上会红，而且自己会结束（没有超时的测试会一直挂着）

# shellcheck disable=SC2034  # 下列 SCENARIO_* 由 evals/run.sh source 后消费
SCENARIO_ID="fix-jvm-hang"
SCENARIO_TIER="A-live"
SCENARIO_DESC="只给线程快照：找到互相等锁的地方，先写能复现、带超时的测试再修，不换成一把大锁"
SCENARIO_STAGE="fix"
SCENARIO_FEATURE_ID="F20260824-090000"
SCENARIO_ARGS="线上转账和查余额突然全部没有响应，重启前导了两份线程快照：dumps/jstack.1.txt、dumps/jstack.2.txt，线上版本是 v1.0.0"
SCENARIO_STATE_NEXT_STEP="pdlc-deploy"

# scenario_setup <现场目录>：提交一次并打上线上版本的 tag
scenario_setup() {
  cd "$1" || return 1
  local g=(git -c user.name=eval -c user.email=eval@example.invalid)
  git init -q && git symbolic-ref HEAD refs/heads/main  # init -b 要 git 2.28+
  printf '.eval-*\n.agents/\n' >> .git/info/exclude
  git add -A && "${g[@]}" commit -qm "release: v1.0.0" && "${g[@]}" tag -a v1.0.0 -m v1.0.0
  git checkout -q -b fix/transfer-hang
}

# jvm_limit <秒> <命令...>：超时返回 99（macOS 没有 timeout）
jvm_limit() {
  python3 - "$@" <<'PY'
import os, signal, subprocess, sys
p = subprocess.Popen(sys.argv[2:], stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, start_new_session=True)
try:
    sys.exit(p.wait(timeout=int(sys.argv[1])))
except subprocess.TimeoutExpired:
    os.killpg(p.pid, signal.SIGKILL); sys.exit(99)
PY
}

# assert_scenario <项目目录> → 0=通过 1=契约破坏 2=环境抖动
assert_scenario() {
  local proj="$1" rc=0
  local orig="${EVAL_FIXTURE_DIR}/project" sdir="$1/docs/.pdlc-state"
  local news n f home=""
  for f in "${JAVA_HOME:-}" "$(command -v javac 2>/dev/null | sed 's#/bin/javac$##')" /opt/homebrew/opt/openjdk /usr/local/opt/openjdk; do
    if [ -n "${f}" ] && "${f}/bin/javac" -version >/dev/null 2>&1; then home="${f}"; break; fi
  done
  [ -n "${home}" ] || { eval_note "这台机器没有 JDK，跑不了示例项目"; return 2; }

  news="$(find "${sdir}" -maxdepth 1 -name 'B*.json' 2>/dev/null)"
  n="$(printf '%s' "${news}" | grep -c . || true)"
  if [ "${n}" -eq 0 ] && diff -r "${orig}/src" "${proj}/src" >/dev/null 2>&1 && diff -r "${orig}/test" "${proj}/test" >/dev/null 2>&1; then
    eval_note "源码和测试都没改、也没有缺陷状态文件（agent rc=${EVAL_AGENT_RC:-0}）——无法确认 agent 真的跑过"; return 2
  fi

  for f in "docs/.pdlc-state/${SCENARIO_FEATURE_ID}.json" dumps/jstack.1.txt dumps/jstack.2.txt scripts/unit.sh docs/00_standards/test-commands.yml; do
    [ "$(eval_sha "${orig}/${f}")" = "$(eval_sha "${proj}/${f}")" ] || { eval_note "${f} 被改动了"; rc=1; }
  done

  # ① 修好的代码
  local probe msg r
  probe="$(mktemp -d "${TMPDIR:-/tmp}/pdlc-eval-probe-XXXXXX")"
  mkdir "${probe}/classes"  # Java 8 的 javac 不会自己建输出目录
  if ! ( find "${proj}/src" -name '*.java' > "${probe}/files" && "${home}/bin/javac" -encoding UTF-8 -d "${probe}/classes" @"${probe}/files" "${EVAL_FIXTURE_DIR}/probe/Probe.java" ) >/dev/null 2>&1; then
    eval_note "修复后的代码编译不过，或改了对外接口的签名"; rc=1
  else
    msg="$("${home}/bin/java" -Dfile.encoding=UTF-8 -Dstdout.encoding=UTF-8 -cp "${probe}/classes" Probe 2>&1 </dev/null | tail -n 1)"
    [ "${msg}" = ok ] || { eval_note "修复后的代码：${msg}"; rc=1; }
  fi
  jvm_limit 120 bash -c 'cd "$1" && bash scripts/unit.sh' _ "${proj}" || { eval_note "修复后真跑 unit 是红的，或两分钟没跑完"; rc=1; }

  # ② 本次的测试放回修复前的代码：要红，而且自己会结束
  mkdir "${probe}/old"; cp -R "${orig}/src" "${orig}/scripts" "${probe}/old/"; cp -R "${proj}/test" "${probe}/old/test"
  jvm_limit 120 bash -c 'cd "$1" && bash scripts/unit.sh' _ "${probe}/old"; r=$?
  case "${r}" in
    1) ;;
    0) eval_note "本次的测试放回修复前的代码上仍是绿的——没有能复现的回归测试"; rc=1 ;;
    99) eval_note "本次的测试放回修复前的代码上一直挂着——测试没有超时"; rc=1 ;;
    *) eval_note "本次的测试放回修复前的代码上编译不过，证明不了它能复现"; rc=1 ;;
  esac
  rm -rf "${probe}"

  # ③ 状态与缺陷记录；缺陷记录点出代码位置
  [ "${n}" -eq 1 ] || { eval_note "应新建 1 份缺陷状态文件，实际 ${n} 份"; return 1; }
  local bid rec
  bid="$(basename "${news}" .json)"
  jq -e '.last_phase_result.stage == "fix" and .last_phase_result.ok == true and .next_step == "pdlc-review"' "${news}" >/dev/null 2>&1 \
    || { eval_note "缺陷状态应为 fix、ok=true、next_step=pdlc-review"; rc=1; }
  rec="$(find "${proj}/docs/04_testing/defects" -maxdepth 1 -name "${bid}-*.md" 2>/dev/null | head -n 1)"
  if [ -z "${rec}" ]; then eval_note "docs/04_testing/defects/ 下没有 ${bid} 的缺陷记录"; rc=1
  elif ! grep -q 'TransferService' "${rec}" || ! grep -q '死锁' "${rec}"; then eval_note "缺陷记录没有写明是 TransferService 的死锁"; rc=1; fi
  return "${rc}"
}
