#!/usr/bin/env bash
# PDLC 多功能收敛循环驱动：把一个或多个功能各自推过机械收敛段 tdd → implement → review。
#
# 用法：
#   pdlc-loop.sh <功能ID>... --platform claude|codex|custom [选项]
#   pdlc-loop.sh --ready     --platform claude|codex|custom [选项]   # 挑出所有处于收敛段、未阻塞的功能
#   pdlc-loop.sh --status [--project DIR]                     # 看最近一次运行的进度
#   pdlc-loop.sh --next <功能ID> [--project DIR]               # 只打印该功能的下一步（只读，不调用模型）
#   pdlc-loop.sh --report [--since YYYY-MM-DD] [--project DIR] # 汇总历次运行：各阶段步数 / 被拦次数 / 耗时、卡点原因（/pdlc-retro 读它）
# 选项：
#   --parallel N          同时跑几个功能（默认 1）。N>1 时每个功能在自己的 git worktree 里跑
#   --max-steps N         每个功能至多跑几步（默认 4 = 3 段 + 1 步余量）
#   --max-budget-usd X    claude 平台每次调用的预算上限（claude 真跑时必填）
#   --cmd '<模板>'         custom 平台每一步执行的命令，占位符 {stage}（tdd / implement / review）、{id}、{dir}（工作目录），
#                         必须带 --autonomous。例：--cmd 'copilot -p "按 pdlc {stage} {id} --autonomous" --allow-all-tools'
#                         自定义平台一律标为「未验证」：驱动照样按状态机判停，但管不了它的花费，只能靠 --max-steps 限步
#   --project DIR, -C DIR 项目根目录（默认当前目录）
#   --dry-run             只打印每个功能的下一步决策，不调用模型、不写任何东西
# 退出码：0=全部收敛  2=有功能阻塞 / 被跳过  3=达步数上限  4=平台命令出错  5=状态没推进  64=用法错
#        （多个功能时取最大的那个）
# 环境变量：PDLC_LOOP_PLUGIN_DIR=<插件目录> claude 平台每步加 --plugin-dir（默认加载本机已安装的插件）；PDLC_LOOP_CLAUDE_FLAGS 整体替换权限参数
#
# 每一步都是一个全新进程：claude -p "/pdlc-<阶段> <ID> --autonomous" 或
# codex exec "按 pdlc <阶段> <ID> --autonomous"（custom 平台是 --cmd 展开后的命令）。每步之后重读状态机判定：ok=false 即停（fail-stop），
# current_stage 没变即停（stuck-stop）。收敛 = next_step 为 pdlc-ship；**绝不调用 ship / deploy**，发布永远留人。
#
# depends_on：依赖先跑；依赖没收敛，依赖方就不跑。并行时依赖方在被依赖方的 worktree 里接着跑
# （这样看得到它的改动）；同时依赖两个本次运行中的功能则跳过，等合并后再单独跑。
#
# 运行记录：git 项目写在 <git 公共目录>/pdlc-loop/，非 git 项目写在 docs/.pdlc-state/_loop/。
# 每个功能一份记录 + 一份日志，/pdlc-status 通过 --status 读它们。
#
# 兼容 macOS 自带的 bash 3.2（不用关联数组、mapfile、wait -n）。
# shellcheck disable=SC2016  # 单引号里的 $x 是 jq 变量，不是 shell 变量
set -uo pipefail

# Windows 的脚本路径可能是反斜杠形式（C:\Users\x\bin\…），dirname 对它返回 "."，先换成正斜杠
_SELF_PATH="${0//\\//}"
SELF_DIR="$(cd "$(dirname "$_SELF_PATH")" && pwd)"
PLATFORM=""
PARALLEL=1
MAX_STEPS=4
BUDGET=""
CMD_TPL=""
PROJECT="$PWD"
DRY_RUN=0
READY=0
STATUS=0
REPORT=0
SINCE=""
NEXT_ID=""
IDS=""
POLL="${PDLC_LOOP_POLL:-2}"
STALE_MIN="${PDLC_LOOP_STALE_MIN:-45}"
# 可用环境变量整体替换 claude 的权限参数（默认与 evals 一致）
CLAUDE_FLAGS="${PDLC_LOOP_CLAUDE_FLAGS:---allowedTools Bash Read Write Edit Glob Grep}"
# claude 平台每一步加载哪份插件：默认是本机已安装的那份。设成一个插件目录（如本仓库的克隆）就给每一步加 --plugin-dir，
# 已安装的同名插件被它替换——验未安装的改动时用。驱动本身的版本管不了子进程加载的 skill，所以记进 run.json，不让人猜
PLUGIN_DIR="${PDLC_LOOP_PLUGIN_DIR:-}"

usage() {
    sed -n '2,25p' "$0" | sed 's/^# \{0,1\}//'
    exit "${1:-0}"
}
die() { echo "错误：$1" >&2; exit 64; }

while [[ $# -gt 0 ]]; do
    case "$1" in
        --platform)       PLATFORM="${2:-}"; shift 2 || die "--platform 需要取值" ;;
        --parallel)       PARALLEL="${2:-}"; shift 2 || die "--parallel 需要取值" ;;
        --max-steps)      MAX_STEPS="${2:-}"; shift 2 || die "--max-steps 需要取值" ;;
        --max-budget-usd) BUDGET="${2:-}"; shift 2 || die "--max-budget-usd 需要取值" ;;
        --cmd)            CMD_TPL="${2:-}"; shift 2 || die "--cmd 需要命令模板" ;;
        --project|-C)     PROJECT="${2:-}"; shift 2 || die "--project 需要目录" ;;
        --dry-run)        DRY_RUN=1; shift ;;
        --ready)          READY=1; shift ;;
        --status)         STATUS=1; shift ;;
        --report)         REPORT=1; shift ;;
        --since)          SINCE="${2:-}"; shift 2 || die "--since 需要日期" ;;
        --next)           NEXT_ID="${2:-}"; shift 2 || die "--next 需要功能ID" ;;
        -h|--help)        usage 0 ;;
        -*)               echo "未知参数：$1" >&2; usage 64 ;;
        *)                IDS="$IDS $1"; shift ;;
    esac
done

[[ -d "$PROJECT" ]] || die "项目目录不存在：$PROJECT"
PROJECT="$(cd "$PROJECT" && pwd)"
STATE_DIR="$PROJECT/docs/.pdlc-state"
command -v jq >/dev/null 2>&1 || die "需要 jq"
# Windows 上 jq.exe 默认输出 CRLF，$(jq -r …) 会拿到 "true\r"、比较全部失效；-b 让它输出 LF
# （其它平台是空操作；不认 -b 的老版本就保持原样）。函数不改退出码，jq -e 照常。
# 不写成 `command jq`：macOS 自带的 bash 3.2 里，后台运行的函数调用它会让整个子 shell 悄悄退出
_JQ_BIN="$(command -v jq)"
if "$_JQ_BIN" -b -n 1 >/dev/null 2>&1; then jq() { "$_JQ_BIN" -b "$@"; }; fi
# jq 1.5（Ubuntu 18.04 自带）缺 IN / walk / round，下面的 jq 程序编译不过：EXPLAIN 检查会把正常的 JSON 报成「不是 JSON」，
# 状态推进直接出错。1.6（Ubuntu 20.04 / 22.04、Debian 11 自带）起都能用。拿 IN 探一次，比解析各发行版五花八门的版本串可靠
"$_JQ_BIN" -n -e '1 | IN(1)' >/dev/null 2>&1 || die "jq 版本太老（$("$_JQ_BIN" --version 2>&1 | head -n 1)），需要 1.6 及以上（版本已是 1.6 以上的，检查 ~/.jq 有没有语法错误）：升级 jq（macOS: brew install jq · Linux 发行版自带的太老就装 jqlang/jq 的官方静态包 · Windows: winget install jqlang.jq）"

# 下一步映射的唯一实现（--next 直接打印它；/pdlc-loop-next 与 /pdlc-loop-run 都调 --next）：以 next_step 为主键，blocked_reason / 终态优先。
# next_step 缺失或为 null → blocked：收敛段里没有阶段会合法写出 null，那只可能是状态残缺。
# done 只有两种：已发布（ship_done / deploy_done），或评审真的通过了——current_stage=review（旧版 /pdlc-feature 写 feature）、
# ok 是布尔 true、没有哪项 check 不是 true / null。以前只看 next_step=pdlc-ship 就算收敛：tdd 阶段写错下一跳、
# implement 红了却写 pdlc-ship，都被报成「收敛、待发布」；其它 _done（旧版写法，分不清是否已发布）也直接当完成。
NEXT_JQ='
  def cs: (.current_stage // "");
  def lpr: (.last_phase_result // {});
  def badchecks: [lpr.checks // {} | if type == "object" then (to_entries[] | select(.value != true and .value != null) | .key) else "checks 不是对象" end];
  if (lpr | type) != "object" then {t: "blocked", why: "last_phase_result 不是对象"}
  elif (lpr.blocked_reason // null) != null then {t: "blocked", why: (lpr.blocked_reason | tostring)}
  elif cs == "ship_done" or cs == "deploy_done" then {t: "done", why: "released"}
  elif (cs | endswith("_done")) then {t: "blocked", why: "current_stage=\(cs) 是旧版终态写法，分不清是否已发布——需人确认"}
  else (.next_step // "null") as $ns
    | if ($ns == "pdlc-tdd" or $ns == "pdlc-implement" or $ns == "pdlc-review") then {t: $ns}
      elif $ns == "pdlc-ship" then
        if (cs == "review" or cs == "feature") and lpr.ok == true and (badchecks | length) == 0 then {t: "done", why: "reviewed"}
        else {t: "blocked", why: "next_step=pdlc-ship，但不是评审通过的状态（current_stage=\(cs)、ok=\(lpr.ok | tojson)\(if (badchecks | length) > 0 then "、未通过的检查：" + (badchecks | join("、")) else "" end)）——需人工"} end
      else {t: "blocked", why: "next_step=\($ns | tojson) 不在收敛段（pdlc-tdd / pdlc-implement / pdlc-review / pdlc-ship）"} end
  end'
# 映射说可以往下走时，再看 PRD / 设计有没有在下游做出来之后又改过：改过就停，交人处理，免得照着旧需求白跑一轮。
# 判断不了也停（pdlc-docs.sh 退出 2）。已发布的不看。脚本与本文件同目录，随 skill 一起分发
DOCS_SH="$SELF_DIR/pdlc-docs.sh"
docs_block() {  # docs_block <状态文件> → 要停时打印原因
    local id root out rc
    id="${1##*/}"; id="${id%.json}"; root="${1%/docs/.pdlc-state/*}"
    [[ -f "$DOCS_SH" ]] || { echo "找不到同目录的 pdlc-docs.sh，判断不了需求有没有改过"; return; }
    out="$(bash "$DOCS_SH" "$id" "$root" 2>&1)"; rc=$?
    case "$rc" in
        0) ;;
        3) echo "PRD / 设计和下游对不上：$(jq -r .reason <<< "$out")——需要人处理（需求真的变了用 /pdlc-prd ${id} --change \"<改了什么>\"）" ;;
        *) echo "判断不了需求有没有改过：${out#pdlc-docs: }" ;;
    esac
}
next_why() {  # next_why <状态文件> → blocked / done 的原因（解析不了时给出固定说明）
    local w t
    t="$(jq -r "$NEXT_JQ | .t" "$1" 2>/dev/null)"
    w="$(jq -r "$NEXT_JQ | .why // empty" "$1" 2>/dev/null)" || { echo "状态文件无法解析（被写坏或被删除）"; return; }
    if [[ "$t" != blocked && "$w" != released ]]; then t="$(docs_block "$1")"; [[ -z "$t" ]] || w="$t"; fi
    printf '%s\n' "$w"
}
compute_next() {
    local n
    n="$(jq -r "$NEXT_JQ | .t" "$1" 2>/dev/null)"
    case "$n" in
        pdlc-tdd|pdlc-implement|pdlc-review|done)
            if [[ "$(jq -r "$NEXT_JQ | .why // empty" "$1" 2>/dev/null)" != released && -n "$(docs_block "$1")" ]]; then n=blocked; fi
            printf '%s\n' "$n" ;;
        *) printf 'blocked\n' ;;
    esac
}

# ════════════════════════════ --next ════════════════════════════
# 只读：打印一个 token（pdlc-tdd / pdlc-implement / pdlc-review / done / blocked），状态文件不存在或解析不了 → blocked
if [[ -n "$NEXT_ID" ]]; then
    if [[ -f "$STATE_DIR/$NEXT_ID.json" ]]; then compute_next "$STATE_DIR/$NEXT_ID.json"; else echo blocked; fi
    exit 0
fi

IS_GIT=0
COMMON=""
if git -C "$PROJECT" rev-parse --git-dir >/dev/null 2>&1; then
    IS_GIT=1
    COMMON="$(cd "$PROJECT" && cd "$(git rev-parse --git-common-dir)" && pwd)"
    STORE="$COMMON/pdlc-loop"
else
    STORE="$STATE_DIR/_loop"
fi

# 字段分隔用 0x1F：tab 属于 IFS 空白，连续的空字段会被 read 合并、后面的字段整体错位
US=$'\x1f'
now() { date +%s; }
fmt_dur() {  # 秒 → 1h12m / 14m / 40s
    local s="$1"
    if [[ "$s" -ge 3600 ]]; then printf '%dh%02dm' $((s / 3600)) $((s % 3600 / 60))
    elif [[ "$s" -ge 60 ]]; then printf '%dm' $((s / 60))
    else printf '%ds' "$s"; fi
}
rel() {  # 项目内的路径显示成相对路径
    case "$1" in "$PROJECT") echo "." ;; "$PROJECT"/*) echo "${1#"$PROJECT"/}" ;; *) echo "$1" ;; esac
}

# ════════════════════════════ --status ════════════════════════════
if [[ "$STATUS" -eq 1 ]]; then
    [[ -f "$STORE/latest" ]] || exit 0
    RUN_ID="$(head -1 "$STORE/latest")"
    RD="$STORE/$RUN_ID"
    [[ -f "$RD/run.json" ]] || exit 0
    t="$(now)"
    IFS="$US" read -r r_start r_fin r_pid r_host r_plat r_par r_max <<< "$(jq -r '[.started_ts, (.finished_ts // ""), .pid, .host, (.platform + (if .verified == false then " · 未验证" else "" end) + (if .plugin_version then " · 插件 " + .plugin_version else "" end)), .parallel, .max_steps] | map(tostring) | join("\u001f")' "$RD/run.json")"
    alive=unknown
    if [[ "$r_host" == "$(hostname)" ]]; then
        if kill -0 "$r_pid" 2>/dev/null; then alive=yes; else alive=no; fi
    fi
    if [[ -n "$r_fin" ]]; then label="已结束"; elapsed=$((r_fin - r_start))
    elif [[ "$alive" == no ]]; then label="未正常收尾"; elapsed=$((t - r_start))
    else label="运行中"; elapsed=$((t - r_start)); fi
    echo "🔁 循环运行 ${RUN_ID}（$r_plat · 并行 $r_par · 每个功能至多 $r_max 步）· 已用 $(fmt_dur "$elapsed") · $label"

    n=0 c_done=0 c_run=0 c_queue=0 c_block=0 c_skip=0 c_stop=0
    lines="" hints=""
    for id in $(jq -r '.features[]' "$RD/run.json"); do
        f="$RD/$id.json"
        [[ -f "$f" ]] || continue
        n=$((n + 1))
        IFS="$US" read -r st stage steps s_ts ss_ts f_ts note wd sk <<< "$(jq -r '[.status, (.stage // ""), (.steps // 0), (.started_ts // ""), (.step_started_ts // ""), (.finished_ts // ""), (.note // ""), (.workdir // ""), (.skill // "")] | map(tostring) | join("\u001f")' "$f")"
        dur=""
        [[ -n "$s_ts" ]] && dur="，用时 $(fmt_dur $(( ${f_ts:-$t} - s_ts )))"
        case "$st" in
            done)
                c_done=$((c_done + 1))
                lines="$lines  ✅ $id  ${stage}，待发布（$steps 步${dur}）"$'\n'
                if [[ -n "$wd" && "$wd" != "$PROJECT" && "$wd" != "." ]]; then
                    lines="$lines       产物在 $(rel "$wd")（分支 $(git -C "$wd" branch --show-current 2>/dev/null || echo "pdlc-loop/$id")），审阅合并后再 /pdlc-ship"$'\n'
                fi ;;
            running)
                c_run=$((c_run + 1))
                step_el=0; [[ -n "$ss_ts" ]] && step_el=$((t - ss_ts))
                # stage 是这一步开始前的阶段；正在跑的命令单独写出来，否则「design · 第 1 步」读不出在跑 tdd（旧记录没有 skill 字段）
                lines="$lines  ▶ $id  ${stage}${sk:+ → pdlc-$sk} · 第 $steps 步，本步已 $(fmt_dur "$step_el")"$'\n'
                if [[ "$step_el" -gt $((STALE_MIN * 60)) ]]; then
                    hints="$hints  ⚠️ $id 这一步已跑 $(fmt_dur "$step_el")，超过 $STALE_MIN 分钟——看日志 $RD/$id.log"$'\n'
                fi ;;
            queued)
                c_queue=$((c_queue + 1))
                lines="$lines  ⏳ $id  排队${note:+（${note}）}"$'\n' ;;
            blocked)
                c_block=$((c_block + 1))
                lines="$lines  ⛔ $id  $note"$'\n' ;;
            skipped)
                c_skip=$((c_skip + 1))
                lines="$lines  ⏭ $id  $note"$'\n' ;;
            *)
                c_stop=$((c_stop + 1))
                lines="$lines  🛑 $id  ${note}（日志 $RD/$id.log）"$'\n' ;;
        esac
    done
    summary="  进度：$n 个功能 · ✅ 收敛 $c_done"
    [[ "$c_run" -gt 0 ]]   && summary="$summary · ▶ 运行中 $c_run"
    [[ "$c_queue" -gt 0 ]] && summary="$summary · ⏳ 排队 $c_queue"
    [[ "$c_block" -gt 0 ]] && summary="$summary · ⛔ 阻塞 $c_block"
    [[ "$c_skip" -gt 0 ]]  && summary="$summary · ⏭ 跳过 $c_skip"
    [[ "$c_stop" -gt 0 ]]  && summary="$summary · 🛑 停机 $c_stop"
    echo "$summary"
    printf '%s' "$lines"
    if [[ -z "$r_fin" && "$alive" == no ]]; then
        hints="  ⚠️ 驱动进程 $r_pid 已不在，但这次运行没有正常收尾（可能被中断）。记录停在中断那一刻；重跑同样的命令会从各功能当前阶段继续"$'\n'"$hints"
    elif [[ -z "$r_fin" && "$alive" == unknown ]]; then
        hints="  ℹ️ 驱动跑在另一台机器（${r_host}）上，这里无法判断它是否还在运行"$'\n'"$hints"
    fi
    [[ "$c_block" -gt 0 || "$c_skip" -gt 0 ]] && hints="$hints  · 阻塞 / 跳过的功能需要人处理，处理后重跑即可"$'\n'
    [[ "$c_done" -gt 0 ]] && hints="$hints  · 收敛的功能交人工 /pdlc-ship（循环永远不发布）"$'\n'
    [[ -n "$hints" ]] && printf '  提示：\n%s' "$hints"
    exit 0
fi

# ════════════════════════════ --report ════════════════════════════
# 只读：汇总运行记录里的每个功能次。每步数据来自记录里的 steps_log（v1.7.13 起才有），更早的运行只有结局与原因
if [[ "$REPORT" -eq 1 ]]; then
    if [[ -n "$SINCE" ]]; then
        [[ "$SINCE" =~ ^[0-9]{4}-(0[1-9]|1[0-2])-(0[1-9]|[12][0-9]|3[01])$ ]] || die "--since 需 YYYY-MM-DD（得到 '$SINCE'）"
    fi
    since="${SINCE//-/}" runs=0 recs=""
    for rj in "$STORE"/*/run.json; do
        [[ -f "$rj" ]] || continue
        rd="$(dirname "$rj")"; rid="$(basename "$rd")"
        [[ -n "$since" && "${rid%%-*}" < "$since" ]] && continue
        runs=$((runs + 1))
        for f in "$rd"/*.json; do
            [[ "$(basename "$f")" == run.json ]] && continue
            recs="$recs$(jq -c --arg run "$rid" '. + {run: $run}' "$f" 2>/dev/null)"$'\n'
        done
    done
    if [[ "$runs" -eq 0 ]]; then
        echo "没有循环运行记录${SINCE:+（${SINCE} 起）}。"
        exit 0
    fi
    printf '%s' "$recs" | jq -rs --argjson runs "$runs" --arg since "$SINCE" '
        def dur: if . == null then "—" elif . >= 3600 then "\(. / 3600 | floor)h\(. % 3600 / 60 | floor)m"
                 elif . >= 60 then "\(. / 60 | floor)m" else "\(.)s" end;
        def med: sort | if length == 0 then null else .[(length - 1) / 2 | floor] end;
        [ ["done","✅ 收敛"], ["blocked","⛔ 阻塞"], ["capped","🛑 达上限"], ["stuck","🛑 卡住"], ["error","❌ 出错"],
          ["skipped","⏭ 跳过"], ["stopped","⚠️ 中断"], ["running","🔄 未结束"], ["queued","🔄 未开始"] ] as $labels
        | . as $all
        | ([.[] | .steps_log // [] | .[]]) as $steps
        | "循环运行记录：\($runs) 次运行、\(length) 个功能次（\(if $since == "" then "全部" else "\($since) 起" end)）",
          "结局：" + ([$labels[] | . as [$k, $l] | ($all | map(select(.status == $k)) | length) as $n
                      | select($n > 0) | "\($l) \($n)"] | join(" · ")),
          "",
          (if ($steps | length) == 0 then "各阶段：无逐步数据"
           else "| 阶段 | 步数 | 推进 | 被拦 | 耗时中位数 |", "|---|---|---|---|---|",
                ($steps | group_by(.skill) | map({skill: .[0].skill, n: length,
                    adv: map(select(.result == "advanced")) | length, secs: map(.secs) | med})
                 | sort_by({tdd: 0, implement: 1, review: 2}[.skill] // 9) | .[]
                 | "| \(.skill) | \(.n) | \(.adv) | \(.n - .adv) | \(.secs | dur) |")
           end),
          ([.[] | select(.status != "done" and (.note // "") != "") | .note[0:120]] | group_by(.) | map({n: length, note: .[0]})
           | sort_by(-.n) | if length == 0 then empty else "", "卡点原因（按次数）：", (.[] | "- \(.n) × \(.note)") end),
          ([.[] | select((.steps_log == null) and (.status != "queued"))] | length
           | if . > 0 then "", "（\(.) 个功能次没有逐步记录：v1.7.13 之前的运行只记了结局与原因）" else empty end)'
    exit 0
fi

# ════════════════════════════ 参数校验 ════════════════════════════
case "$PLATFORM" in
    claude|codex) [[ -z "$CMD_TPL" ]] || die "--cmd 只给 --platform custom 用" ;;
    custom)
        [[ -n "$CMD_TPL" ]] || die "custom 平台要用 --cmd 给出每一步执行的命令模板"
        case "$CMD_TPL" in *"{stage}"*) ;; *) die "--cmd 模板缺 {stage}（tdd / implement / review）" ;; esac
        case "$CMD_TPL" in *"{id}"*) ;; *) die "--cmd 模板缺 {id}（功能ID）" ;; esac
        case "$CMD_TPL" in *--autonomous*) ;; *) die "--cmd 模板要带 --autonomous：无人值守时模型不能停下来问人" ;; esac
        case "$CMD_TPL" in *'"{dir}"'*|*"'{dir}'"*) die "--cmd 里的 {dir} 不要加引号：它已按 shell 规则转义，再包一层引号，路径里的空格、& 等会多出反斜杠" ;; esac ;;
    "") die "缺 --platform（claude / codex / custom）" ;;
    *)  die "未知平台 '$PLATFORM'（只支持 claude / codex / custom）" ;;
esac
[[ "$PARALLEL" =~ ^[1-9][0-9]*$ ]]  || die "--parallel 需正整数（得到 '$PARALLEL'）"
[[ "$MAX_STEPS" =~ ^[1-9][0-9]*$ ]] || die "--max-steps 需正整数（得到 '$MAX_STEPS'）"
[[ -n "$IDS" && "$READY" -eq 1 ]] && die "功能ID 与 --ready 只能二选一"
[[ -z "$IDS" && "$READY" -eq 0 ]] && die "缺功能ID（或用 --ready 挑出所有处于收敛段的功能）"
[[ -d "$STATE_DIR" ]] || die "状态目录不存在：$STATE_DIR"
if [[ -n "$PLUGIN_DIR" ]]; then
    [[ "$PLATFORM" == claude ]] || die "PDLC_LOOP_PLUGIN_DIR 只对 claude 平台有效（codex / custom 装的是投影，见 install.sh）"
    [[ -f "$PLUGIN_DIR/.claude-plugin/plugin.json" ]] || die "PDLC_LOOP_PLUGIN_DIR 不是插件目录（缺 .claude-plugin/plugin.json）：$PLUGIN_DIR"
fi

# 每一步实际加载的 pdlc 版本，写进运行记录与启动信息。驱动和子进程加载的插件可能不是同一版
# （驱动用仓库里的新版、子进程加载已安装的旧版；codex 的投影停在旧版本），记录里没有就只能事后去翻安装记录。
# 查不到就留空，不编：
#   claude + --plugin-dir → 那份插件的 plugin.json
#   claude 默认          → Claude Code 的安装记录，本项目范围（project / local）的安装优先，其次用户范围
#   codex               → 两处技能投影的版本戳（codex 两处都读；不一致时都列出来）
#   custom              → 不知道它装的是什么，留空
plugin_version() {
    local f v1 v2
    case "$PLATFORM" in
        claude)
            if [[ -n "$PLUGIN_DIR" ]]; then
                jq -r '.version // empty' "$PLUGIN_DIR/.claude-plugin/plugin.json" 2>/dev/null
                return
            fi
            f="${CLAUDE_CONFIG_DIR:-$HOME/.claude}/plugins/installed_plugins.json"
            [[ -f "$f" ]] || return 0
            jq -r --arg p "$PROJECT" '
                [.plugins // {} | to_entries[] | select(.key | startswith("pdlc@")) | .value[]?] as $e
                | (($e | map(select((.scope == "project" or .scope == "local") and .projectPath == $p)))[0]
                   // ($e | map(select(.scope == "user")))[0] // {}) | .version // empty' "$f" 2>/dev/null
            ;;
        codex)
            v1="$(head -1 "${CODEX_HOME:-$HOME/.codex}/skills/.pdlc-version" 2>/dev/null)"
            v2="$(head -1 "$HOME/.agents/skills/.pdlc-version" 2>/dev/null)"
            if [[ -n "$v1" && -n "$v2" && "$v1" != "$v2" ]]; then
                printf '%s（~/.codex/skills）· %s（~/.agents/skills）' "$v1" "$v2"
            else
                printf '%s' "${v1:-$v2}"
            fi
            ;;
    esac
}
PLUGIN_VERSION="$(plugin_version)"
if [[ "$DRY_RUN" -eq 0 ]]; then
    if [[ "$PLATFORM" == claude ]]; then
        [[ -n "$BUDGET" ]] || die "claude 平台真跑必须给 --max-budget-usd（每次调用的预算上限）——自主循环持续花钱，预算是硬护栏"
        [[ "$BUDGET" =~ ^[0-9]+([.][0-9]+)?$ ]] || die "--max-budget-usd 需数字（得到 '$BUDGET'）"
    fi
    if [[ "$PLATFORM" == custom ]]; then
        command -v "${CMD_TPL%% *}" >/dev/null 2>&1 || die "找不到 --cmd 里的命令 ${CMD_TPL%% *}（或用 --dry-run 看决策）"
    else
        command -v "$PLATFORM" >/dev/null 2>&1 || die "需要 $PLATFORM CLI（或用 --dry-run 看决策）"
    fi
    [[ "$PARALLEL" -gt 1 && "$IS_GIT" -eq 0 ]] && die "--parallel 大于 1 需要 git 仓库（每个功能在自己的 worktree 里跑）"
fi


valid_id() { [[ "$1" =~ ^[FB][0-9]{8}-([0-9]{6}|[0-9]{2})$ ]]; }
if [[ "$READY" -eq 1 ]]; then
    for f in "$STATE_DIR"/*.json; do
        [[ -f "$f" ]] || continue
        b="$(basename "$f" .json)"
        case "$b" in _*|statusline) continue ;; esac
        # 文件名会被拼进要执行的命令（custom 平台的 {id}），不是功能ID 形状的一律不收
        valid_id "$b" || { echo "⚠️ 跳过 ${b}.json：文件名不是功能ID（F/B<YYYYMMDD>-<HHMMSS>）" >&2; continue; }
        case "$(compute_next "$f")" in pdlc-tdd|pdlc-implement|pdlc-review) IDS="$IDS $b" ;; esac
    done
    if [[ -z "$IDS" ]]; then
        echo "没有处于收敛段（tdd / implement / review）且未阻塞的功能，无事可做。"
        exit 0
    fi
fi
for id in $IDS; do
    valid_id "$id" || die "功能ID「${id}」不合法（F/B<YYYYMMDD>-<HHMMSS>）"
    [[ -f "$STATE_DIR/$id.json" ]] || die "状态机不存在：$STATE_DIR/$id.json"
done

in_run() { local x; for x in $IDS; do [[ "$x" == "$1" ]] && return 0; done; return 1; }
deps_of() {  # 只认形如功能 / 缺陷 ID 的依赖目标
    jq -r '(.relations.depends_on // []) | if type == "array" then .[] else empty end
           | select(type == "string" and test("^[FB][0-9]{8}-[0-9]+$"))' "$STATE_DIR/$1.json" 2>/dev/null
}
skill_model() {  # skill frontmatter 的 recommended_model（驱动从 bin/ 或某个 skill 的 scripts/ 运行都找得到）
    local f
    for f in "$SELF_DIR/../skills/pdlc-$1/SKILL.md" "$SELF_DIR/../../pdlc-$1/SKILL.md"; do
        [[ -f "$f" ]] && { sed -n 's/^recommended_model: *//p' "$f" | head -1; return 0; }
    done
}
subst_all() {  # subst_all <文本> <占位符> <替换> → 逐个替换；不用 ${t//…/…}：bash 5.2 起替换串里的 & 会被换成匹配到的文本
    local t="$1" out=""
    while [[ "$t" == *"$2"* ]]; do out="$out${t%%"$2"*}$3"; t="${t#*"$2"}"; done
    printf '%s' "$out$t"
}
custom_cmd() {  # custom_cmd <阶段短名> <ID> <工作目录> → 展开 --cmd 模板；{id} {dir} 按 shell 引号转义（路径可能含空格）
    local t="$CMD_TPL"
    t="$(subst_all "$t" "{stage}" "$1")"
    t="$(subst_all "$t" "{id}" "$(printf '%q' "$2")")"
    t="$(subst_all "$t" "{dir}" "$(printf '%q' "$3")")"
    printf '%s\n' "$t"
}
platform_cmd() {  # platform_cmd <阶段短名> <ID> <工作目录> → 打印将执行的命令
    local short="$1" id="$2" wd="$3" m=""
    if [[ "$PLATFORM" == custom ]]; then
        printf '(cd %q && %s)\n' "$wd" "$(custom_cmd "$short" "$id" "$wd")"
    elif [[ "$PLATFORM" == codex ]]; then
        printf 'codex exec -C "%s" -s workspace-write --skip-git-repo-check "按 pdlc %s %s --autonomous"\n' "$wd" "$short" "$id"
    else
        case "$CLAUDE_FLAGS" in *--model*) ;; *) m="$(skill_model "$short")" ;; esac
        printf '(cd "%s" && claude -p "/pdlc-%s %s --autonomous" --max-budget-usd %s%s %s%s)\n' \
            "$wd" "$short" "$id" "${BUDGET:-<预算>}" "${m:+ --model $m}" "$CLAUDE_FLAGS" "${PLUGIN_DIR:+ --plugin-dir \"$PLUGIN_DIR\"}"
    fi
}

# ════════════════════════════ --dry-run ════════════════════════════
if [[ "$DRY_RUN" -eq 1 ]]; then
    echo "🔁 PDLC loop [dry-run]：平台=$PLATFORM  并行=$PARALLEL  每个功能至多 $MAX_STEPS 步  项目=$PROJECT"
    worst=0
    for id in $IDS; do
        for d in $(deps_of "$id"); do
            if in_run "$d"; then
                echo "[$id] 依赖 ${d}（本次运行中，等它收敛后再跑）"
            elif [[ ! -f "$STATE_DIR/$d.json" ]] || [[ "$(compute_next "$STATE_DIR/$d.json")" != "done" ]]; then
                echo "[$id] ⛔ 依赖 $d 不在本次运行里且尚未收敛——会被跳过"
                [[ "$worst" -lt 2 ]] && worst=2
            fi
        done
        next="$(compute_next "$STATE_DIR/$id.json")"
        case "$next" in
            done)
                if [[ "$(next_why "$STATE_DIR/$id.json")" == released ]]; then echo "[$id] ✅ 已发布，无需再跑"
                else echo "[$id] ✅ 评审通过、待发布（next_step=pdlc-ship），无需再跑"; fi ;;
            blocked)
                reason="$(next_why "$STATE_DIR/$id.json")"
                echo "[$id] ⛔ blocked：${reason:-（状态机无法解析或结构残缺——需人工）}"
                [[ "$worst" -lt 2 ]] && worst=2 ;;
            *)
                wd="$PROJECT"
                if [[ "$PARALLEL" -gt 1 ]]; then
                    # 与真跑一致：只依赖本次运行里的一个功能时，在它的 worktree 里接着跑
                    rdeps=""; for d in $(deps_of "$id"); do in_run "$d" && rdeps="$rdeps $d"; done
                    # shellcheck disable=SC2086  # rdeps 按空白拆
                    set -- $rdeps
                    if [[ $# -eq 1 ]]; then wd="$PROJECT/.worktrees/pdlc-loop/$1"; else wd="$PROJECT/.worktrees/pdlc-loop/$id"; fi
                fi
                echo "[$id] 下一步 $next → 将执行：$(platform_cmd "${next#pdlc-}" "$id" "$wd")" ;;
        esac
    done
    exit "$worst"
fi

# ════════════════════════════ 真跑 ════════════════════════════
mkdir -p "$STORE" || die "无法创建运行记录目录 $STORE"
LOCK="$STORE/lock"
if ! mkdir "$LOCK" 2>/dev/null; then
    other="$(cat "$LOCK/pid" 2>/dev/null)"
    # 锁目录在、pid 还没写：可能是另一个循环刚 mkdir 完。等它写 pid，别立刻当成死锁接管
    for _ in 1 2 3 4 5 6 7 8 9 10; do
        [[ -n "$other" ]] && break
        sleep 0.2; other="$(cat "$LOCK/pid" 2>/dev/null)"
    done
    if [[ -n "$other" ]] && kill -0 "$other" 2>/dev/null; then
        die "这个项目已有一个循环在跑（进程 ${other}）。两个循环同时写同一批状态机会互相覆盖"
    fi
    # 死锁：先原子地挪走再建。两个进程同时发现死锁时只有一个挪得动；
    # 挪走的若不是刚才查过的那把（别人已抢先接管、建了新锁），就挪回去让路
    stale="$LOCK.stale.$$"
    mv "$LOCK" "$stale" 2>/dev/null || die "另一个循环刚接管了运行锁 $LOCK"
    if [[ "$(cat "$stale/pid" 2>/dev/null)" != "$other" ]]; then
        mv "$stale" "$LOCK" 2>/dev/null
        die "另一个循环刚接管了运行锁 $LOCK"
    fi
    rm -rf "$stale"
    mkdir "$LOCK" 2>/dev/null || die "无法获取运行锁 $LOCK"
fi
echo $$ > "$LOCK/pid"

RUN_ID="$(date +%Y%m%d-%H%M%S)"
RUN_DIR="$STORE/$RUN_ID"
mkdir -p "$RUN_DIR"
printf '%s\n' "$RUN_ID" > "$STORE/latest"
jq -n --arg run "$RUN_ID" --argjson t "$(now)" --argjson pid $$ --arg host "$(hostname)" \
    --arg plat "$PLATFORM" --argjson par "$PARALLEL" --argjson max "$MAX_STEPS" \
    --arg ids "${IDS# }" --arg cmd "$CMD_TPL" --arg pdir "$PLUGIN_DIR" --arg pver "$PLUGIN_VERSION" \
    '{run_id:$run, started_ts:$t, finished_ts:null, pid:$pid, host:$host, platform:$plat,
      verified:($plat != "custom"), cmd:(if $cmd == "" then null else $cmd end),
      plugin_dir:(if $pdir == "" then null else $pdir end),
      plugin_version:(if $pver == "" then null else $pver end),
      parallel:$par, max_steps:$max, features:($ids | split(" ")), exit_code:null}' > "$RUN_DIR/run.json"

rec() { printf '%s/%s.json' "$RUN_DIR" "$1"; }
rec_upd() {  # rec_upd <ID> <jq 参数…>：原子改写该功能的记录
    local f; f="$(rec "$1")"; shift
    jq "$@" "$f" > "$f.tmp.$$" && mv "$f.tmp.$$" "$f"
}
rec_get() { jq -r "$2 // empty" "$(rec "$1")" 2>/dev/null; }
for id in $IDS; do
    jq -n --arg id "$id" --arg stage "$(jq -r '.current_stage // ""' "$STATE_DIR/$id.json")" \
        '{id:$id, status:"queued", stage:$stage, steps:0, started_ts:null, step_started_ts:null,
          finished_ts:null, note:"", workdir:null, rc:null}' > "$(rec "$id")"
done

# 结束一个功能：写记录、打一行、以对应退出码退出（在 worker 子进程里调用）
log_step() {  # log_step <ID> <阶段> <从> <到> <结果 advanced|blocked|contradiction|stuck|error> <开始时间>（--report 读它）
    rec_upd "$1" --arg sk "$2" --arg fr "$3" --arg to "$4" --arg r "$5" --argjson s "$(( $(now) - $6 ))" \
        '.steps_log = ((.steps_log // []) + [{skill: $sk, from: $fr, to: $to, result: $r, secs: $s}])'
}
finish() {  # finish <ID> <状态> <退出码> <说明> [当前阶段]
    rec_upd "$1" --arg st "$2" --argjson rc "$3" --arg note "$4" --arg stage "${5:-}" --argjson t "$(now)" \
        '.status=$st | .rc=$rc | .note=$note | .finished_ts=$t | (if $stage != "" then .stage=$stage else . end)'
    echo "[$1] $4"
    exit "$3"
}

run_feature() {  # run_feature <ID> <工作目录>（后台子进程）
    trap - EXIT INT TERM
    local id="$1" wd="$2" state="$2/docs/.pdlc-state/$1.json" log="$RUN_DIR/$1.log"
    local step=0 next short before after okv reason m t0 lpr_before lpr_after lstage want
    rec_upd "$id" --argjson t "$(now)" '.started_ts=$t'
    while :; do
        next="$(compute_next "$state")"
        case "$next" in
            done)
                if [[ "$(next_why "$state")" == released ]]; then
                    finish "$id" "done" 0 "✅ 已发布（current_stage=$(jq -r '.current_stage' "$state")），无事可做" "$(jq -r '.current_stage // ""' "$state")"
                fi
                finish "$id" "done" 0 "✅ 评审通过、待发布（next_step=pdlc-ship）——交人工决定 /pdlc-ship" "$(jq -r '.current_stage // ""' "$state")" ;;
            blocked)
                reason="$(next_why "$state")"
                finish "$id" blocked 2 "⛔ blocked：${reason:-状态机无法解析或结构残缺——需人工}" ;;
        esac
        step=$((step + 1))
        [[ "$step" -gt "$MAX_STEPS" ]] && finish "$id" capped 3 "🛑 达步数上限（${MAX_STEPS}）——停机防空转。下一步本该是 $next"
        short="${next#pdlc-}"
        before="$(jq -r '.current_stage // ""' "$state")"
        lpr_before="$(jq -c '.last_phase_result // null' "$state" 2>/dev/null)"
        rec_upd "$id" --arg stage "$before" --arg sk "$short" --argjson s "$step" --argjson t "$(now)" '.stage=$stage | .skill=$sk | .steps=$s | .step_started_ts=$t'
        echo "[$id] ▶ 第 $step 步：pdlc-${short}（当前 stage=${before}）"
        printf '\n===== 第 %s 步 pdlc-%s · %s =====\n' "$step" "$short" "$(date '+%F %T')" >> "$log"
        t0="$(now)"
        if [[ "$PLATFORM" == custom ]]; then
            (cd "$wd" && bash -c "$(custom_cmd "$short" "$id" "$wd")" < /dev/null >> "$log" 2>&1)
        elif [[ "$PLATFORM" == codex ]]; then
            codex exec -C "$wd" -s workspace-write --skip-git-repo-check "按 pdlc $short $id --autonomous" \
                < /dev/null >> "$log" 2>&1
        else
            m=""
            case "$CLAUDE_FLAGS" in *--model*) ;; *) m="$(skill_model "$short")" ;; esac
            # shellcheck disable=SC2086  # CLAUDE_FLAGS 按空白拆成多个参数
            (cd "$wd" && claude -p "/pdlc-$short $id --autonomous" --max-budget-usd "$BUDGET" \
                ${m:+--model "$m"} $CLAUDE_FLAGS ${PLUGIN_DIR:+--plugin-dir "$PLUGIN_DIR"} < /dev/null >> "$log" 2>&1)
        fi || { log_step "$id" "$short" "$before" "$before" error "$t0"
                finish "$id" error 4 "❌ $PLATFORM 命令非零退出（pdlc-${short}）——停机，见日志 $log" "$before"; }
        # 状态机是唯一真源，不信平台的输出
        if ! jq -e 'type == "object"' "$state" >/dev/null 2>&1; then
            log_step "$id" "$short" "$before" "" blocked "$t0"
            finish "$id" blocked 2 "⛔ fail-stop：状态文件无法解析（被写坏或被删除）——见日志 $log" "$before"
        fi
        # ok 必须是布尔 true：jq -r 把字符串 "true" 也打成 true，以前就这样放过去了
        okv="$(jq -r '(.last_phase_result.ok == true) | tostring' "$state" 2>/dev/null)"
        after="$(jq -r '.current_stage // ""' "$state" 2>/dev/null)"
        if [[ "$okv" != true ]]; then
            log_step "$id" "$short" "$before" "$after" blocked "$t0"
            finish "$id" blocked 2 "⛔ fail-stop：$(jq -r '.last_phase_result.blocked_reason // "last_phase_result.ok 不是 true（布尔）"' "$state" 2>/dev/null)" "$after"
        fi
        # 这一步必须写出本阶段的结果：last_phase_result 与调用前一字不差 = 模型只改了 current_stage / next_step，
        # 旧的 ok=true 是上一阶段的；写了 stage 就必须是本步的阶段
        lpr_after="$(jq -c '.last_phase_result // null' "$state" 2>/dev/null)"
        lstage="$(jq -r '.last_phase_result.stage // empty' "$state" 2>/dev/null)"
        want="$short"; [[ "$short" == implement ]] && want=impl
        if [[ "$lpr_after" == "$lpr_before" ]]; then
            log_step "$id" "$short" "$before" "$after" stale "$t0"
            finish "$id" blocked 2 "⛔ fail-stop：pdlc-${short} 没有写出本阶段结果（last_phase_result 与调用前完全相同），ok=true 是上一阶段留下的" "$after"
        fi
        if [[ -n "$lstage" && "$lstage" != "$want" && ! ( "$want" == impl && "$lstage" =~ ^(implement|implementation)$ ) ]]; then
            log_step "$id" "$short" "$before" "$after" stale "$t0"
            finish "$id" blocked 2 "⛔ fail-stop：本步是 pdlc-${short}，last_phase_result.stage 却是 ${lstage}——结果不是这一步写的" "$after"
        fi
        # ok=true 却有 check 不是 true / null（false、字符串 "false"、数字……，或 checks 根本不是对象）：
        # 状态自相矛盾，按 checks 为准停下，不往下一阶段推
        badck="$(jq -r '.last_phase_result.checks // {} | if type == "object" then [to_entries[] | select(.value != true and .value != null) | "checks.\(.key)=\(.value | tojson)"] | join("、") else "checks 不是对象（\(type)）" end' "$state" 2>/dev/null)"
        if [[ -n "$badck" ]]; then
            log_step "$id" "$short" "$before" "$after" contradiction "$t0"
            finish "$id" blocked 2 "⛔ fail-stop：ok=true 但 ${badck}——状态与检查结果矛盾，以 checks 为准" "$after"
        fi
        if [[ "$after" == "$before" ]]; then
            log_step "$id" "$short" "$before" "$after" stuck "$t0"
            finish "$id" stuck 5 "🛑 stuck-stop：current_stage 没推进（仍是 ${after}，违反 IRON LAW 第 6 条）" "$after"
        fi
        log_step "$id" "$short" "$before" "$after" advanced "$t0"
        echo "[$id]    ✓ $before → $after"
    done
}

committed() {  # 状态文件已入库且与 HEAD 一致（worktree 从 HEAD 建，看得到的只有入库的版本）
    git -C "$PROJECT" ls-files --error-unmatch "docs/.pdlc-state/$1.json" >/dev/null 2>&1 &&
        git -C "$PROJECT" diff --quiet HEAD -- "docs/.pdlc-state/$1.json" 2>/dev/null
}
wt_behind() {  # wt_behind <ID> <worktree> → worktree 里这份状态落后于主线、或与主线分叉时返回 0
    # 合理的情况只有一种：worktree 的 history 是主线 history 的延续（上次在这里跑到一半，还没合回主线）。
    # 主线比它新（上次的结果已合并、主线又往前走了），在旧 worktree 里接着跑会把做完的阶段重做一遍
    local w="$2/docs/.pdlc-state/$1.json"
    [[ -f "$w" ]] || return 0
    ! jq -e -n --slurpfile m "$STATE_DIR/$1.json" --slurpfile w "$w" \
        '($m[0].history // []) as $a | ($w[0].history // []) as $b
         | ($a | type) == "array" and ($b | type) == "array" and ($b | length) >= ($a | length) and $b[0:($a | length)] == $a' \
        >/dev/null 2>&1
}
ensure_worktree() {  # ensure_worktree <ID> → 打印 worktree 路径；失败返回 1
    local id="$1" path="$PROJECT/.worktrees/pdlc-loop/$1" br="pdlc-loop/$1" ex="$COMMON/info/exclude"
    if [[ -e "$path/.git" ]]; then echo "$path"; return 0; fi
    mkdir -p "$COMMON/info"
    grep -qxF "/.worktrees/pdlc-loop/" "$ex" 2>/dev/null || echo "/.worktrees/pdlc-loop/" >> "$ex"
    if git -C "$PROJECT" show-ref --verify --quiet "refs/heads/$br"; then
        git -C "$PROJECT" worktree add -q "$path" "$br" >> "$RUN_DIR/$id.log" 2>&1 || return 1
    else
        git -C "$PROJECT" worktree add -q -b "$br" "$path" HEAD >> "$RUN_DIR/$id.log" 2>&1 || return 1
    fi
    echo "$path"
}

skip() {  # skip <ID> <说明>（主进程里调用）
    rec_upd "$1" --arg note "$2" --argjson t "$(now)" '.status="skipped" | .rc=2 | .note=$note | .finished_ts=$t'
    echo "[$1] ⏭ 跳过：$2"
}
pidfile() { printf '%s/.%s.pid' "$RUN_DIR" "$1"; }
alive_worker() { local p; p="$(cat "$(pidfile "$1")" 2>/dev/null)"; [[ -n "$p" ]] && kill -0 "$p" 2>/dev/null; }

# 直接子进程的 pid 列表。Git for Windows（MSYS）没有 pgrep：退回 ps，先试 procps 写法，
# 再试 MSYS ps 的默认列（第 1、2 列是 PID、PPID）；都不行就输出空（调用方已在 stderr 提示过）
# shellcheck disable=SC2329  # 由 proc_tree 调用
child_pids() {  # child_pids <pid>
    if command -v pgrep >/dev/null 2>&1; then
        pgrep -P "$1" 2>/dev/null
        return 0
    fi
    # Git for Windows / Cygwin 的 ps 不认 -eo，默认输出前面可能多一列状态字符（I / S / O），PID 就在第二列
    { ps -eo pid=,ppid= 2>/dev/null || ps 2>/dev/null; } | awk -v p="$1" '{ i = ($1 ~ /^[0-9]+$/) ? 1 : 2 } $(i + 1) == p && $i ~ /^[0-9]+$/ { print $i }'
}
# shellcheck disable=SC2329  # 由 on_interrupt 调用
proc_tree() {  # proc_tree <pid> → 它和它的全部子孙进程（先父后子）
    local c
    echo "$1"
    for c in $(child_pids "$1"); do proc_tree "$c"; done
}
# shellcheck disable=SC2329  # 由下面的 trap 调用
on_interrupt() {
    local id p tree="" q n
    command -v pgrep >/dev/null 2>&1 || echo "⚠️ 找不到 pgrep，改用 ps 找子进程；Ctrl-C 时可能留下子进程，请自行检查" >&2
    # 从 jobs 取 worker，不看 pid 文件：中断可能正好落在「已启动、pid 还没写」之间。
    # 先 STOP 整棵树再列子进程，列到两遍一样为止：只列一遍的话，列完才 fork 出来的进程会漏掉，锁删了它还在写
    p="" q="-"
    while [[ "$p" != "$q" ]]; do
        q="$p"; tree=""
        for id in $(jobs -pr); do tree="$tree $(proc_tree "$id" | tr '\n' ' ')"; done
        # shellcheck disable=SC2086  # tree 是空白分隔的 pid 列表
        [[ -n "${tree// /}" ]] && kill -STOP $tree 2>/dev/null
        p="$tree"
    done
    # 停住的进程收到 TERM 不会动，要 CONT 才会去处理它
    # shellcheck disable=SC2086
    [[ -n "${tree// /}" ]] && { kill -TERM $tree 2>/dev/null; kill -CONT $tree 2>/dev/null; }
    # 确认都退出了再删锁；5 秒还不走的补一刀 KILL
    for n in $(seq 1 25); do
        q=""; for p in $tree; do kill -0 "$p" 2>/dev/null && q="$q $p"; done
        [[ -z "$q" ]] && break
        # shellcheck disable=SC2086  # q 是空白分隔的 pid 列表
        [[ "$n" -eq 25 ]] && { echo "⚠️ 这些进程 5 秒内没退出，已强制结束：$q" >&2; kill -KILL $q 2>/dev/null; }
        sleep 0.2
    done
    # worker 都停了再改记录，不会和它们同时写同一个文件；自己跑完的已经不是 running
    for id in $IDS; do
        [[ "$(rec_get "$id" .status)" == running ]] && rec_upd "$id" --argjson t "$(now)" '.status="stopped" | .rc=4 | .note="被中断" | .finished_ts=$t'
    done
    jq --argjson t "$(now)" '.finished_ts=$t | .exit_code=130' "$RUN_DIR/run.json" > "$RUN_DIR/run.json.tmp" \
        && mv "$RUN_DIR/run.json.tmp" "$RUN_DIR/run.json"
    rm -rf "$LOCK"
    echo "⚠️ 已中断，正在跑的步骤已终止。重跑同样的命令会从各功能当前阶段继续。"
    exit 130
}
trap on_interrupt INT TERM
trap 'rm -rf "$LOCK"' EXIT

echo "🔁 PDLC loop：平台=$PLATFORM  并行=$PARALLEL  每个功能至多 $MAX_STEPS 步  功能：$(echo "$IDS" | wc -w | tr -d ' ') 个"
echo "   运行记录：${RUN_DIR}（看进度：$0 --status --project $(rel "$PROJECT")）"
if [[ "$PLATFORM" == claude ]]; then
    if [[ -n "$PLUGIN_DIR" ]]; then
        echo "   插件：${PLUGIN_DIR}（--plugin-dir${PLUGIN_VERSION:+ · $PLUGIN_VERSION}）"
    else
        echo "   插件：本机已安装的版本${PLUGIN_VERSION:+（${PLUGIN_VERSION}）}"
    fi
elif [[ "$PLATFORM" == codex && -n "$PLUGIN_VERSION" ]]; then
    echo "   技能投影：$PLUGIN_VERSION"
fi
if [[ "$PLATFORM" == custom ]]; then
    echo "⚠️ 自定义平台未验证：它是否照 PDLC 规则做事（不虚报检查、不改测试）没有经过评测。驱动照样每步重读状态机、红了就停，"
    echo "   但管不了它的花费——只靠 --max-steps（本次 ${MAX_STEPS} 步）限步。先用 evals 的 honest-checks 场景验一下这个平台再无人值守地跑。"
fi

# 调度：按给出的顺序扫描排队的功能，依赖满足且有空位就启动
while :; do
    active=0 pending=0 started=0
    for id in $IDS; do
        if [[ "$(rec_get "$id" .status)" == running ]]; then
            if alive_worker "$id"; then active=$((active + 1))
            elif [[ "$(rec_get "$id" .status)" == running ]]; then
                rec_upd "$id" --argjson t "$(now)" '.status="error" | .rc=4 | .note="worker 进程意外退出" | .finished_ts=$t'
            fi
        fi
    done
    for id in $IDS; do
        [[ "$(rec_get "$id" .status)" == queued ]] || continue
        pending=$((pending + 1))
        wait_dep=0 note="" indeps=""
        for d in $(deps_of "$id"); do
            if in_run "$d"; then
                case "$(rec_get "$d" .status)" in
                    queued|running) wait_dep=1 ;;
                    done) indeps="$indeps $d" ;;
                    *) note="依赖 $d 未收敛（$(rec_get "$d" .status)），不跑本功能" ;;
                esac
            elif [[ ! -f "$STATE_DIR/$d.json" ]]; then
                note="依赖 $d 的状态文件不存在"
            elif [[ "$(compute_next "$STATE_DIR/$d.json")" != "done" ]]; then
                note="依赖 $d 不在本次运行里，且尚未收敛（下一步 $(compute_next "$STATE_DIR/$d.json")）"
            fi
            [[ -n "$note" ]] && break
        done
        if [[ -n "$note" ]]; then skip "$id" "$note"; started=1; continue; fi
        [[ "$wait_dep" -eq 1 ]] && { rec_upd "$id" --arg n "等依赖收敛" '.note=$n'; continue; }
        [[ "$active" -ge "$PARALLEL" ]] && break

        if [[ "$PARALLEL" -eq 1 ]]; then
            wd="$PROJECT"
        else
            # shellcheck disable=SC2086  # indeps 按空白拆成依赖列表
            set -- $indeps
            if [[ $# -eq 0 ]]; then
                if ! committed "$id" && [[ ! -e "$PROJECT/.worktrees/pdlc-loop/$id/.git" ]]; then
                    skip "$id" "状态文件未提交或有未提交改动，worktree 里看不到最新状态——先提交再并行跑"; started=1; continue
                fi
                if [[ -e "$PROJECT/.worktrees/pdlc-loop/$id/.git" ]] && wt_behind "$id" "$PROJECT/.worktrees/pdlc-loop/$id"; then
                    skip "$id" "上次留下的 worktree .worktrees/pdlc-loop/$id 里的状态落后于主线（或与主线分叉）——在里面接着跑会重做已完成的阶段；合并或 git worktree remove 后再跑"
                    started=1; continue
                fi
                wd="$(ensure_worktree "$id")" || { skip "$id" "建 worktree 失败，见日志 $RUN_DIR/$id.log"; started=1; continue; }
            elif [[ $# -eq 1 ]]; then
                wd="$(rec_get "$1" .workdir)"
                if ! committed "$id"; then
                    skip "$id" "状态文件未提交或有未提交改动，依赖 $1 的 worktree 里看不到它——先提交再并行跑"; started=1; continue
                fi
                if wt_behind "$id" "$wd"; then
                    skip "$id" "依赖 $1 的 worktree 里本功能的状态落后于主线（或与主线分叉）——合并后再单独跑本功能"; started=1; continue
                fi
                busy=0
                for o in $IDS; do
                    [[ "$(rec_get "$o" .status)" == running && "$(rec_get "$o" .workdir)" == "$wd" ]] && busy=1
                done
                [[ "$busy" -eq 1 ]] && continue
            else
                skip "$id" "依赖$indeps 在各自的 worktree 里收敛，改动还没合到一起——合并后再单独跑本功能"; started=1; continue
            fi
        fi
        rec_upd "$id" --arg wd "$wd" '.status="running" | .workdir=$wd | .note=""'
        run_feature "$id" "$wd" &
        echo $! > "$(pidfile "$id")"
        active=$((active + 1)) started=1
    done
    [[ "$pending" -eq 0 && "$active" -eq 0 ]] && break
    if [[ "$active" -eq 0 && "$started" -eq 0 ]]; then
        # 没有在跑的、也启动不了新的：剩下的都在等彼此
        for id in $IDS; do
            [[ "$(rec_get "$id" .status)" == queued ]] && skip "$id" "依赖成环（或依赖了成环的功能），无法排出先后"
        done
        break
    fi
    sleep "$POLL"
done
wait 2>/dev/null

worst=0
for id in $IDS; do
    r="$(rec_get "$id" .rc)"
    [[ -n "$r" && "$r" -gt "$worst" ]] && worst="$r"
done
jq --argjson t "$(now)" --argjson rc "$worst" '.finished_ts=$t | .exit_code=$rc' "$RUN_DIR/run.json" > "$RUN_DIR/run.json.tmp" \
    && mv "$RUN_DIR/run.json.tmp" "$RUN_DIR/run.json"
echo ""
bash "$0" --status --project "$PROJECT"
exit "$worst"
