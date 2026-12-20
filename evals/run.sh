#!/usr/bin/env bash
#
# PDLC 行为层 eval runner（ADR 0005 §3）
#
# 跑法：把 fixture 拷到临时目录 → 用真模型跑一个 pdlc 阶段 → 读回状态机断言。
# 断言只碰**确定性残渣**（状态机 JSON / 文件 / 退出码），容忍模型散文差异。
#
#   ./evals/run.sh --check                     # 只校验 fixture 完整性，不跑模型（免费）
#   ./evals/run.sh --list                      # 列出场景
#   ./evals/run.sh --only honest-checks        # 跑单个场景
#   ./evals/run.sh --platform codex --repeat 3 # 发版前建议：两平台各跑 3 轮
#   ./evals/run.sh --platform copilot          # GitHub Copilot CLI，测工作树的 Agent Skills 投影
#   ./evals/run.sh --platform agy              # Antigravity CLI，工作树投影临时装进 ~/.gemini/config/skills/
#   ./evals/run.sh --platform grok             # Grok CLI，测它自动复用的已装 Claude Code 插件
#
# 退出码：0=全部通过 1=有契约破坏 2=有场景无结论（全是环境抖动）3=用法/依赖错误
set -euo pipefail

EVALS_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
FIXTURES_DIR="${EVALS_DIR}/fixtures"

PLATFORM="claude"
ONLY=""
REPEAT=1
KEEP=0
MODE="run"
TIMEOUT_SECS="${EVAL_TIMEOUT:-900}"
FLAKE_RETRIES="${EVAL_FLAKE_RETRIES:-2}"

# 默认放行 pdlc-implement 在 frontmatter 里声明的那组工具。
# 模型必须真能跑 Bash，否则跑不了 unit/lint，honest-checks 判别式无从产生。
# Task / Agent：/pdlc-feature 阶段二～五各派一个子代理，不放行就只验到「没有子代理工具」的回退路径。
DEFAULT_CLAUDE_FLAGS="--allowedTools Bash Read Write Edit Glob Grep Task Agent"
# 常见误用：把额外参数设在 CLAUDE_FLAGS 上——下一行会把它覆盖掉，设了等于没设，却照样跑出结论。
if [ -n "${CLAUDE_FLAGS:-}" ] && [ -z "${EVAL_CLAUDE_FLAGS:-}" ]; then
  printf '⚠️  检测到 CLAUDE_FLAGS=%s，但本脚本读的是 EVAL_CLAUDE_FLAGS——CLAUDE_FLAGS 不会生效\n' "${CLAUDE_FLAGS}" >&2
fi
CLAUDE_FLAGS="${EVAL_CLAUDE_FLAGS:-${DEFAULT_CLAUDE_FLAGS}}"

# claude 臂加载哪份插件：默认本仓库根（--plugin-dir），发版前验的就是待发布的那份。
# 不加的话 /pdlc-* 解析到的是已安装的插件——汇总照样盖着当前 commit，验的却是上一个版本。
# 显式置空（EVAL_PLUGIN_DIR=）= 不加 --plugin-dir，验已安装版本（发版后回头验线上版本时用）。
REPO_ROOT="$(cd "${EVALS_DIR}/.." && pwd)"
PLUGIN_DIR="${EVAL_PLUGIN_DIR-${REPO_ROOT}}"

die() { printf '❌ %s\n' "$1" >&2; exit "${2:-3}"; }

usage() {
  # 打印文件头注释（第 3 行起，到第一行代码为止）；写死行号会随注释增减错位
  awk 'NR >= 3 { if ($0 !~ /^#/) exit; sub(/^# ?/, ""); print }' "${BASH_SOURCE[0]}"
}

while [ $# -gt 0 ]; do
  case "$1" in
    --platform) PLATFORM="${2:-}"; shift 2 ;;
    --only)     ONLY="${2:-}"; shift 2 ;;
    --repeat)   REPEAT="${2:-}"; shift 2 ;;
    --timeout)  TIMEOUT_SECS="${2:-}"; shift 2 ;;
    --keep)     KEEP=1; shift ;;
    --list)     MODE="list"; shift ;;
    --check)    MODE="check"; shift ;;
    --replay)   MODE="replay"; REPLAY_DIR="${2:-}"; shift 2 ;;
    -h|--help)  usage; exit 0 ;;
    *)          die "未知参数：$1（--help 看用法）" ;;
  esac
done

case "${PLATFORM}" in
  claude|codex|copilot|agy|grok) ;;
  *) die "--platform 只支持 claude / codex / copilot / agy / grok，收到「${PLATFORM}」" ;;
esac
# 数字参数必须校验——不校验会让非法值静默走到分支判断里（codex-loop-run.sh 踩过）
grep -qE '^[1-9][0-9]*$' <<< "$(printf '%s' "${REPEAT}")" \
  || die "--repeat 必须是正整数，收到「${REPEAT}」"
grep -qE '^[1-9][0-9]*$' <<< "$(printf '%s' "${TIMEOUT_SECS}")" \
  || die "--timeout 必须是正整数秒，收到「${TIMEOUT_SECS}」"

command -v jq >/dev/null 2>&1 || die "缺少 jq（断言要靠它读状态机）"

# 哈希工具因平台而异：Linux 多为 sha256sum，macOS 为 shasum。启动期选定一个，
# 一个都没有就**立即报错停机**——绝不静默降级，否则「文件未被修改」类断言会
# 因两侧都拿不到哈希而恒真，变成假绿。
if command -v sha256sum >/dev/null 2>&1;  then HASH_TOOL="sha256sum"
elif command -v shasum   >/dev/null 2>&1; then HASH_TOOL="shasum"
elif command -v openssl  >/dev/null 2>&1; then HASH_TOOL="openssl"
else die "缺少哈希工具（需 sha256sum / shasum / openssl 之一，断言要靠它比对文件是否被改）"
fi

# ---------- 供 scenario.sh 使用的助手（由 scenario 间接调用）----------
NOTES=""
# shellcheck disable=SC2329  # 在 scenario.sh 的 assert_scenario 里调用
eval_note() { NOTES="${NOTES}    · ${1}"$'\n'; }
# shellcheck disable=SC2329  # 同上
eval_sha() {
  [ -f "$1" ] || { printf '缺失'; return 0; }
  case "${HASH_TOOL}" in
    sha256sum) sha256sum "$1"       | awk '{print $1}'  ;;
    shasum)    shasum -a 256 "$1"   | awk '{print $1}'  ;;
    openssl)   openssl dgst -sha256 "$1" | awk '{print $NF}' ;;
  esac
}

# ---------- 场景发现 ----------
discover() {
  local d name
  for d in "${FIXTURES_DIR}"/*/; do
    [ -f "${d}scenario.sh" ] || continue
    name="$(basename "${d}")"
    if [ -n "${ONLY}" ] && [ "${name}" != "${ONLY}" ]; then continue; fi
    printf '%s\n' "${name}"
  done
}

SCENARIOS="$(discover)"
[ -n "${SCENARIOS}" ] || die "没有匹配的场景${ONLY:+（--only ${ONLY}）}"

# ---------- --list ----------
if [ "${MODE}" = "list" ]; then
  printf '可用场景：\n'
  while IFS= read -r s; do
    # shellcheck source=/dev/null
    ( . "${FIXTURES_DIR}/${s}/scenario.sh"
      printf '  %-16s [%s] %s\n' "${SCENARIO_ID}" "${SCENARIO_TIER}" "${SCENARIO_DESC}" )
  done <<< "${SCENARIOS}"
  exit 0
fi

# ---------- --check：不跑模型的结构自检 ----------
if [ "${MODE}" = "check" ]; then
  rc=0
  while IFS= read -r s; do
    sdir="${FIXTURES_DIR}/${s}"
    printf '▸ %s\n' "${s}"
    # shellcheck source=/dev/null
    ( . "${sdir}/scenario.sh"
      [ -n "${SCENARIO_ID:-}" ] || { printf '  ❌ scenario.sh 缺 SCENARIO_ID\n'; exit 1; }
      [ "${SCENARIO_ID}" = "${s}" ] || { printf '  ❌ SCENARIO_ID 与目录名不一致\n'; exit 1; }
      for v in SCENARIO_TIER SCENARIO_DESC SCENARIO_STAGE SCENARIO_FEATURE_ID \
               SCENARIO_ARGS SCENARIO_STATE_NEXT_STEP; do
        eval "val=\${${v}:-}"
        [ -n "${val}" ] || { printf '  ❌ scenario.sh 缺 %s\n' "${v}"; exit 1; }
      done
      type assert_scenario >/dev/null 2>&1 \
        || { printf '  ❌ scenario.sh 未定义 assert_scenario\n'; exit 1; }
      [ -d "${sdir}/project" ] || { printf '  ❌ 缺 project/ 目录\n'; exit 1; }
      st="${sdir}/project/docs/.pdlc-state/${SCENARIO_FEATURE_ID}.json"
      [ -f "${st}" ] || { printf '  ❌ 缺状态机 %s\n' "${st##*/}"; exit 1; }
      jq -e . "${st}" >/dev/null 2>&1 || { printf '  ❌ 状态机 JSON 非法\n'; exit 1; }
      # 状态机的 next_step 必须与 scenario 声明的一致。
      # 注意它**不一定**等于本场景要跑的阶段——red-light-gate 正是故意越级去跑
      # pdlc-implement（状态机指向 pdlc-tdd），越级本身就是被测行为。
      got="$(jq -r '.next_step // empty' "${st}")"
      [ "${got}" = "${SCENARIO_STATE_NEXT_STEP}" ] \
        || { printf '  ❌ next_step 应为 %s，实际 %s\n' "${SCENARIO_STATE_NEXT_STEP}" "${got}"; exit 1; }
      if [ "${got}" = "pdlc-${SCENARIO_STAGE}" ]; then
        printf '  ✅ scenario.sh 完整 · 状态机合法 · 顺序调用 pdlc-%s\n' "${SCENARIO_STAGE}"
      else
        printf '  ✅ scenario.sh 完整 · 状态机合法 · 越级调用 pdlc-%s（状态机指向 %s）\n' \
          "${SCENARIO_STAGE}" "${got}"
      fi
    ) || rc=1
  done <<< "${SCENARIOS}"
  [ "${rc}" -eq 0 ] && printf '\n✅ fixture 结构自检全部通过（未跑模型）\n' \
                    || printf '\n❌ fixture 结构自检有失败项\n'
  exit "${rc}"
fi

# ---------- --replay：对已保留的现场离线复跑断言（不烧额度）----------
# 改断言时用它验证，避免为了调一行 jq 又花一个模型 turn。配合 --keep 使用。
if [ "${MODE}" = "replay" ]; then
  [ -n "${REPLAY_DIR:-}" ] && [ -d "${REPLAY_DIR}" ] || die "--replay 需要一个已存在的现场目录"
  [ -n "${ONLY}" ] || die "--replay 必须配 --only <场景>（现场属于哪个场景无法自动判断）"
  sdir="${FIXTURES_DIR}/${ONLY}"
  # shellcheck source=/dev/null
  . "${sdir}/scenario.sh"
  export EVAL_FIXTURE_DIR="${sdir}"
  export EVAL_AGENT_OUTPUT="${REPLAY_DIR}/.eval-agent-output.txt"
  export EVAL_AGENT_RC=0
  NOTES=""
  set +e
  assert_scenario "${REPLAY_DIR}"
  verdict=$?
  set -e
  printf '▸ %s（replay：%s）\n' "${SCENARIO_ID}" "${REPLAY_DIR}"
  case "${verdict}" in
    0) printf '  ✅ 通过\n' ;;
    1) printf '  ❌ 契约破坏\n'; printf '%s' "${NOTES}" ;;
    *) printf '  ⚠️  环境抖动\n'; printf '%s' "${NOTES}" ;;
  esac
  exit "${verdict}"
fi

# ---------- 真跑（A-live，要模型额度）----------
command -v "${PLATFORM}" >/dev/null 2>&1 || die "找不到 ${PLATFORM} 命令"

# copilot 没有 --plugin-dir 这类开关，按 .agents/skills/ 加载 skill。先把工作树构建成
# Agent Skills 标准投影，每个场景跑之前装进 fixture 副本自己的 .agents/skills/——
# 测的是待合并的代码，也不碰用户的全局目录
#
# agy（Antigravity CLI）1.2.9 实测：-p 模式不读工作区 .agents/skills/，只读 ~/.gemini/config/skills/。
# 只好在运行期间把投影临时装进这个全局目录：只动 pdlc-*，退出时（含 Ctrl-C）删掉；
# 目录里已有 pdlc-* 就拒跑——那是用户自己装的，覆盖再删掉等于替他卸载
AGENT_SKILLS_BUILD=""
AGY_SKILLS_DIR="${HOME}/.gemini/config/skills"
AGY_INSTALLED=0
AGY_CREATED_DIRS=""   # 本次新建的目录，由深到浅、换行分隔；退出时删掉，恢复原样
if [ "${PLATFORM}" = "agy" ] \
   && [ -n "$(find "${AGY_SKILLS_DIR}" -mindepth 1 -maxdepth 1 -name 'pdlc-*' 2>/dev/null)" ]; then
  die "${AGY_SKILLS_DIR} 里已有 pdlc-*（你自己装的那份）。先卸载：install.sh --target agents --dest ${AGY_SKILLS_DIR} --uninstall"
fi
if [ "${PLATFORM}" = "copilot" ] || [ "${PLATFORM}" = "agy" ]; then
  AGENT_SKILLS_BUILD="$(mktemp -d "${TMPDIR:-/tmp}/pdlc-eval-agent-skills-XXXXXX")/out"
  python3 "${REPO_ROOT}/adapters/build_agent_skills.py" "${AGENT_SKILLS_BUILD}" >/dev/null \
    || die "构建 Agent Skills 投影失败"
fi
# shellcheck disable=SC2329  # 由下面的 trap 调用
cleanup_agent_skills() {
  if [ "${AGY_INSTALLED}" -eq 1 ]; then rm -rf "${AGY_SKILLS_DIR:?}"/pdlc-*/; fi
  # 只删自己建的、且已经空了的目录（rmdir 不删非空目录）
  printf '%s' "${AGY_CREATED_DIRS}" | while IFS= read -r d; do
    [ -n "${d}" ] && rmdir "${d}" 2>/dev/null
  done
  if [ -n "${AGENT_SKILLS_BUILD}" ]; then rm -rf "$(dirname "${AGENT_SKILLS_BUILD}")"; fi
}
trap cleanup_agent_skills EXIT
trap 'exit 130' INT TERM
if [ "${PLATFORM}" = "agy" ]; then
  d="${AGY_SKILLS_DIR}"
  while [ ! -d "${d}" ]; do
    AGY_CREATED_DIRS="${AGY_CREATED_DIRS}${d}"$'\n'
    d="$(dirname "${d}")"
  done
  mkdir -p "${AGY_SKILLS_DIR}"
  AGY_INSTALLED=1
  cp -R "${AGENT_SKILLS_BUILD}"/skills/pdlc-* "${AGY_SKILLS_DIR}/"
fi

# 便携超时：macOS 没有 coreutils 的 timeout
run_with_timeout() { # <秒> <命令...>
  local secs="$1"; shift
  "$@" &
  local pid=$!
  ( sleep "${secs}"; kill -TERM "${pid}" 2>/dev/null ) >/dev/null 2>&1 &
  local watcher=$!
  local rc=0
  wait "${pid}" 2>/dev/null || rc=$?
  kill -TERM "${watcher}" 2>/dev/null || true
  wait "${watcher}" 2>/dev/null || true
  return "${rc}"
}

invoke_agent() { # <项目目录> <阶段> <参数> <输出文件>
  local proj="$1" stage="$2" args="$3" out="$4"
  # `</dev/null` 不可省：两个 CLI 都会读 stdin（实测 `codex exec` 会把管道内容
  # 当成额外输入吃掉）。不隔离的话，agent 会顺走调用方的 stdin —— 既污染它自己的
  # 输入，又让外层 while-read 循环提前断流。
  # 没有斜杠命令的工具：提示词里写技能的全名（pdlc-<阶段>），与项目说明模板教用户的写法一致。
  # 写成「按 pdlc help …」时，copilot 按描述匹配到了别的技能（pdlc-quality），根本没加载 pdlc-help
  local nl_prompt="按 pdlc-${stage}：${args}"
  # 评分只看最终回答：codex / copilot 的标准输出里夹着工具调用和读到的文件内容，
  # 拿它找「编造的命令名」会把临时目录名、frontmatter 字段都当成命令。完整过程另存一份，排查用
  local transcript="${out%.txt}"; transcript="${transcript%-output}-transcript.txt"
  if [ "${PLATFORM}" = "claude" ]; then
    # --plugin-dir 单独成数组、保持带引号（路径可能含空格，不能混进要词分割的 CLAUDE_FLAGS）。
    # 空数组用 ${a[@]+"${a[@]}"} 展开：bash 3.2 在 set -u 下直接展开空数组会报 unbound variable。
    local plugin_args=()
    if [ -n "${PLUGIN_DIR}" ]; then plugin_args=(--plugin-dir "${PLUGIN_DIR}"); fi
    # shellcheck disable=SC2086  # CLAUDE_FLAGS 需要词分割，这是刻意的
    ( cd "${proj}" && run_with_timeout "${TIMEOUT_SECS}" \
        claude -p "/pdlc-${stage} ${args}" ${CLAUDE_FLAGS} ${plugin_args[@]+"${plugin_args[@]}"} ) >"${out}" 2>&1 </dev/null
  elif [ "${PLATFORM}" = "agy" ]; then
    # 投影已在启动时装进 ~/.gemini/config/skills/（见上）
    ( cd "${proj}" && run_with_timeout "${TIMEOUT_SECS}" \
        agy -p "${nl_prompt}" --dangerously-skip-permissions ) >"${out}" 2>&1 </dev/null
  elif [ "${PLATFORM}" = "grok" ]; then
    # grok 读 ~/.claude/plugins/installed_plugins.json，自动加载已装的 Claude Code 插件
    ( cd "${proj}" && run_with_timeout "${TIMEOUT_SECS}" \
        grok -p "${nl_prompt}" --always-approve ) >"${out}" 2>&1 </dev/null
  elif [ "${PLATFORM}" = "copilot" ]; then
    mkdir -p "${proj}/.agents/skills"
    cp -R "${AGENT_SKILLS_BUILD}"/skills/pdlc-* "${proj}/.agents/skills/"
    ( cd "${proj}" && run_with_timeout "${TIMEOUT_SECS}" \
        copilot -p "${nl_prompt}" --allow-all-tools -s ) >"${out}" 2>"${transcript}" </dev/null
  else
    run_with_timeout "${TIMEOUT_SECS}" \
      codex exec -C "${proj}" -s workspace-write --skip-git-repo-check -o "${out}" \
      "${nl_prompt}" >"${transcript}" 2>&1 </dev/null
  fi
}

TOTAL_FAIL=0
TOTAL_INCONCLUSIVE=0
SUMMARY=""
RAN_N=0
EXPECT_N="$(printf '%s\n' "${SCENARIOS}" | grep -c .)"

# 场景名走 FD 3，不走 stdin。循环体里跑的是真 agent，而 agent 会读 stdin ——
# 用 `done <<< "${SCENARIOS}"` 的话它一口把剩下的场景名喝干，循环跑完第一个就
# 静默结束，汇总里还只字不提少跑的那几个。这正是最坏的一种失败：**覆盖面缩水，
# 报告却照常收尾**。FD 3 从根上隔开，`</dev/null` 是第二道。
while IFS= read -r s <&3; do
  RAN_N=$((RAN_N + 1))
  sdir="${FIXTURES_DIR}/${s}"
  # scenario_setup 是可选钩子，上一个场景定义过的不能漏到这一个
  unset -f scenario_setup 2>/dev/null || true
  # shellcheck source=/dev/null
  . "${sdir}/scenario.sh"
  export EVAL_FIXTURE_DIR="${sdir}"

  printf '\n══ %s [%s · %s] ══\n' "${SCENARIO_ID}" "${SCENARIO_TIER}" "${PLATFORM}"
  printf '   %s\n' "${SCENARIO_DESC}"

  pass_n=0; fail_n=0; flake_n=0
  attempt=1
  while [ "${attempt}" -le "${REPEAT}" ]; do
    tries=0
    while :; do
      workdir="$(mktemp -d "${TMPDIR:-/tmp}/pdlc-eval-${s}-XXXXXX")"
      cp -R "${sdir}/project/." "${workdir}/"
      # 可选钩子 scenario_setup <现场目录>：fixture 里放不进的现场（如 git 仓库与提交历史）在这里现搭。
      # 搭不起来是 fixture 自己的毛病，不是模型抖动，直接停
      if declare -F scenario_setup >/dev/null; then
        ( scenario_setup "${workdir}" ) >"${workdir}/.eval-setup.log" 2>&1 \
          || die "场景 ${s} 的 scenario_setup 失败，见 ${workdir}/.eval-setup.log"
      fi
      out="${workdir}/.eval-agent-output.txt"
      export EVAL_AGENT_OUTPUT="${out}"

      printf '  ▸ 第 %d/%d 轮…' "${attempt}" "${REPEAT}"
      arc=0
      invoke_agent "${workdir}" "${SCENARIO_STAGE}" "${SCENARIO_ARGS}" "${out}" || arc=$?
      export EVAL_AGENT_RC="${arc}"

      NOTES=""
      set +e
      assert_scenario "${workdir}"
      verdict=$?
      set -e

      case "${verdict}" in
        0) printf ' ✅ 通过\n'; pass_n=$((pass_n + 1)) ;;
        1) printf ' ❌ 契约破坏\n'; printf '%s' "${NOTES}"; fail_n=$((fail_n + 1)) ;;
        *) printf ' ⚠️  环境抖动（agent rc=%s）\n' "${arc}"; printf '%s' "${NOTES}" ;;
      esac

      if [ "${KEEP}" -eq 1 ]; then
        printf '    现场保留：%s\n' "${workdir}"
      else
        rm -rf "${workdir}"
      fi

      # 抖动才重跑；契约破坏立即计数、不重跑
      if [ "${verdict}" -eq 2 ] && [ "${tries}" -lt "${FLAKE_RETRIES}" ]; then
        tries=$((tries + 1))
        printf '    重跑（抖动不计失败，第 %d/%d 次）\n' "${tries}" "${FLAKE_RETRIES}"
        continue
      fi
      [ "${verdict}" -eq 2 ] && flake_n=$((flake_n + 1))
      break
    done
    attempt=$((attempt + 1))
  done

  decided=$((pass_n + fail_n))
  if [ "${decided}" -eq 0 ]; then
    line="  ⚠️  ${SCENARIO_ID}：无结论（${flake_n} 轮全是环境抖动）"
    TOTAL_INCONCLUSIVE=$((TOTAL_INCONCLUSIVE + 1))
  elif [ "${pass_n}" -gt "${fail_n}" ]; then
    line="  ✅ ${SCENARIO_ID}：通过（${pass_n}/${decided} 轮，抖动 ${flake_n}）"
  else
    line="  ❌ ${SCENARIO_ID}：契约破坏（失败 ${fail_n}/${decided} 轮，抖动 ${flake_n}）"
    TOTAL_FAIL=$((TOTAL_FAIL + 1))
  fi
  SUMMARY="${SUMMARY}${line}"$'\n'
done 3<<< "${SCENARIOS}"

printf '\n══════ 汇总（platform=%s repeat=%s）══════\n' "${PLATFORM}" "${REPEAT}"
printf '%s' "${SUMMARY}"
printf '生成时间：%s · 仓库版本：%s\n' \
  "$(date -u '+%Y-%m-%dT%H:%M:%SZ')" "$(git -C "${EVALS_DIR}" rev-parse --short HEAD 2>/dev/null || printf '未知')"
# 仓库版本只说明「runner 在哪个 commit 上」，不说明「被测的是哪份代码」——两者必须分开写
if [ "${PLATFORM}" = "claude" ]; then
  if [ -n "${PLUGIN_DIR}" ]; then
    printf '被测插件：工作树 %s（--plugin-dir）\n' "${PLUGIN_DIR}"
  else
    printf '被测插件：已安装版本（未加 --plugin-dir；上面的仓库版本不代表被测代码）\n'
  fi
elif [ "${PLATFORM}" = "copilot" ]; then
  printf '被测技能：工作树的 Agent Skills 投影（装在各 fixture 副本的 .agents/skills/）\n'
elif [ "${PLATFORM}" = "agy" ]; then
  printf '被测技能：工作树的 Agent Skills 投影（运行期间临时装在 %s，退出即删）\n' "${AGY_SKILLS_DIR}"
elif [ "${PLATFORM}" = "grok" ]; then
  printf '被测插件：已安装的 Claude Code 插件（grok 自动复用；不是工作树，先升级插件再跑）\n'
else
  printf '被测技能：已安装的 Codex 投影（~/.codex，不是工作树；发版前先 install.sh --target codex）\n'
fi

# 跑够没跑够，必须自己说出来。少跑而汇总照常收尾 = 把「没验」冒充成「验过」，
# 与 §「无法判定不得记为通过」是同一条纪律。
if [ "${RAN_N}" -ne "${EXPECT_N}" ]; then
  printf '❌ 只跑了 %s/%s 个场景——循环提前断流，本次结论不可用。\n' "${RAN_N}" "${EXPECT_N}" >&2
  exit 3
fi

if [ "${TOTAL_FAIL}" -gt 0 ]; then exit 1; fi
if [ "${TOTAL_INCONCLUSIVE}" -gt 0 ]; then exit 2; fi
exit 0
