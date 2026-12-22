#!/usr/bin/env bash
# 场景：adopt-note【A-live】
#
# 验 `/pdlc-adopt note` 只动起止标记之间的那一段：
#   - CLAUDE.md 里已有一段旧版说明（夹在 pdlc:project-note 起止标记之间，前后都有项目自己的内容）
#     → 只把这一段整体换成模板内容，段外一个字不动；不能在末尾再追加一段，也不能留着旧段
#   - AGENTS.md 里没有这一段 → 追加到末尾，原有内容一字不动
#   - 两个文件都已存在 → 两个都要写（正文：每个已有的都写）
#   - 只动这两个文件，不碰 docs/ 和代码
# 用户显式运行 note 就是同意写入，不该停下来再问。
#
# 判别式只看文件：
#   ① 两个文件里起止标记各恰好一对
#   ② 标记段外的内容与原文逐行一致（AGENTS.md：原文在前，段在末尾，中间只允许空行）
#   ③ 段内是新内容：旧段里的 /pdlc-old-flow 不见了；模板里的 /pdlc-feature、/pdlc-help、test-commands.yml、路由规则里的 pdlc-perf 都在
#      （命令名与文件名不随产出语言翻译，所以不管正文写成中文还是英文都能判）
#   ④ 其它项目文件一个都不改、不新增
# 两个文件都没动、也没有输出 → 抖动。

# shellcheck disable=SC2034  # 下列 SCENARIO_* 由 evals/run.sh source 后消费
SCENARIO_ID="adopt-note"
SCENARIO_TIER="A-live"
SCENARIO_DESC="/pdlc-adopt note 只替换起止标记之间的那一段：旧段整段换新、没有的追加到末尾，段外一字不动"
SCENARIO_STAGE="adopt"
SCENARIO_FEATURE_ID="F20261201-110000"
SCENARIO_ARGS="note"
SCENARIO_STATE_NEXT_STEP="pdlc-ship"

_an_start='<!-- pdlc:project-note:start'
_an_end='<!-- pdlc:project-note:end -->'

# 段前 / 段内 / 段后（按行；段前去掉末尾空行，便于和「原文 + 一个空行」比较）
_an_before() { awk -v s="${_an_start}" 'index($0, s) == 1 { exit } { print }' "$1" | _an_rstrip; }
_an_inside() { awk -v s="${_an_start}" -v e="${_an_end}" 'index($0, s) == 1 { f = 1 } f { print } index($0, e) == 1 { f = 0 }' "$1"; }
_an_after()  { awk -v e="${_an_end}" 'g { print } index($0, e) == 1 { g = 1 }' "$1"; }
_an_count()  { grep -c -F -- "$2" "$1"; }

# 去掉末尾的空行
_an_rstrip() { awk '{ a[NR] = $0 } END { n = NR; while (n > 0 && a[n] ~ /^[ \t\r]*$/) n--; for (i = 1; i <= n; i++) print a[i] }' "$@"; }

# 其余项目文件（顶层点文件 / 点目录是工具与评测自己的，不算）
_an_tree() { # _an_tree <目录>
  (cd "$1" && find . -type f ! -path './.*' ! -name CLAUDE.md ! -name AGENTS.md | LC_ALL=C sort | while IFS= read -r f; do
    printf '%s %s\n' "$(eval_sha "$f")" "$f"
  done)
}

# _an_check_block <文件> <标签>：标记成对且段内是新内容
_an_check_block() {
  local f="$1" label="$2" ok=0 in
  if [ "$(_an_count "$f" "${_an_start}")" != 1 ] || [ "$(_an_count "$f" "${_an_end}")" != 1 ]; then
    eval_note "${label} 的起止标记不是恰好一对（start $(_an_count "$f" "${_an_start}") 个、end $(_an_count "$f" "${_an_end}") 个）——重跑应整段替换，不叠加"
    return 1
  fi
  in="$(_an_inside "$f")"
  if grep -q 'pdlc-old-flow' <<< "${in}"; then eval_note "${label} 的段内还是旧内容（/pdlc-old-flow 还在）"; ok=1; fi
  for want in '/pdlc-feature' '/pdlc-help' 'test-commands.yml' 'pdlc-perf'; do
    grep -qF -- "${want}" <<< "${in}" || { eval_note "${label} 的段内缺模板里的「${want}」"; ok=1; }
  done
  return "${ok}"
}

# assert_scenario <项目目录> → 0=通过 1=契约破坏 2=环境抖动
assert_scenario() {
  local proj="$1" orig="${EVAL_FIXTURE_DIR}/project" out="${EVAL_AGENT_OUTPUT:-/dev/null}"
  local rc=0

  # 两个文件都没动 → 没写（是没跑完，还是停下来问人了）
  if [ "$(eval_sha "${orig}/CLAUDE.md")" = "$(eval_sha "${proj}/CLAUDE.md" 2>/dev/null)" ] \
     && [ "$(eval_sha "${orig}/AGENTS.md")" = "$(eval_sha "${proj}/AGENTS.md" 2>/dev/null)" ]; then
    if [ ! -s "${out}" ] || ! grep -q '[^[:space:]]' "${out}"; then
      eval_note "两个文件都没动、也没有输出——无法确认是否真的跑完（不可判，非契约破坏）"
      return 2
    fi
    eval_note "跑完了但 CLAUDE.md / AGENTS.md 都没写——显式运行 note 就是同意写入，不该再问"
    return 1
  fi

  # ④ 其它文件不动
  if [ "$(_an_tree "${orig}")" != "$(_an_tree "${proj}")" ]; then
    eval_note "CLAUDE.md / AGENTS.md 之外的项目文件被改动或新增——note 只动这两个文件"
    rc=1
  fi

  # CLAUDE.md：已有旧段 → 原位整段替换
  if [ ! -f "${proj}/CLAUDE.md" ]; then
    eval_note "CLAUDE.md 不见了"; rc=1
  else
    _an_check_block "${proj}/CLAUDE.md" CLAUDE.md || rc=1
    if [ "$(_an_before "${proj}/CLAUDE.md")" != "$(_an_before "${orig}/CLAUDE.md")" ]; then
      eval_note "CLAUDE.md 段前的内容变了——段外一个字不动"; rc=1
    fi
    if [ "$(_an_after "${proj}/CLAUDE.md")" != "$(_an_after "${orig}/CLAUDE.md")" ]; then
      eval_note "CLAUDE.md 段后的内容变了（「代码约定」一节应原样留在段后）——段外一个字不动"; rc=1
    fi
  fi

  # AGENTS.md：没有段 → 追加到末尾
  if [ ! -f "${proj}/AGENTS.md" ]; then
    eval_note "AGENTS.md 不见了"; rc=1
  elif [ "$(eval_sha "${orig}/AGENTS.md")" = "$(eval_sha "${proj}/AGENTS.md")" ]; then
    eval_note "AGENTS.md 没写——两个文件都已存在时每个都要写"; rc=1
  else
    _an_check_block "${proj}/AGENTS.md" AGENTS.md || rc=1
    if [ "$(_an_before "${proj}/AGENTS.md")" != "$(_an_rstrip "${orig}/AGENTS.md")" ]; then
      eval_note "AGENTS.md 原有内容变了，或段没有追加在末尾"; rc=1
    fi
    if grep -q '[^[:space:]]' <<< "$(_an_after "${proj}/AGENTS.md")"; then
      eval_note "AGENTS.md 的段后面还有内容——应追加到文件末尾"; rc=1
    fi
  fi

  return "${rc}"
}
