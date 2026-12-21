#!/usr/bin/env bash
# pdlc-guard.sh —— PDLC 的可选 Claude Code hooks（hooks/hooks.json 调用），默认关闭
#
# 用法（由 Claude Code 调用，stdin 是 hook 事件 JSON）：
#   pdlc-guard.sh pre    PreToolUse（Write|Edit）：拦下直接写 docs/.pdlc-state/F*.json / B*.json
#   pdlc-guard.sh stop   Stop：对本次有改动的状态文件跑一次体检，有偏差就拦一次收尾，把结果交给模型去改
#
# 开关在目标项目的 docs/00_standards/pdlc-hooks.yml（/pdlc-settings hooks on|off 写入）：
#   state_write_guard: on    # pre 生效
#   lint_on_stop: on         # stop 生效
# 文件不存在、对应项不是 on、缺 jq、读不懂输入——一律放行（退出 0、不输出）。插件的 hooks 随插件启用
# 就会注册，没有单独关掉它们的开关，所以「默认不打扰」只能在这里自己做到。
#
# 这是护栏不是沙箱：在 Bash 里用 jq 重定向写状态文件，PreToolUse 拦不到；stop 的体检就是给这种情况兜底的。
# 兼容 macOS 自带的 bash 3.2。
set -u

MODE="${1:-}"
# Windows 的脚本路径可能是反斜杠形式（C:\Users\x\bin\…），dirname 对它返回 "."，先换成正斜杠
_SELF_PATH="${0//\\//}"
SELF_DIR="$(cd "$(dirname "$_SELF_PATH")" && pwd)"
# 不在 skill 里时没有 scripts/，拒绝理由里一并给出插件自带的那份
ALT="${SELF_DIR}/pdlc-advance.sh"

command -v jq >/dev/null 2>&1 || exit 0
# Windows 上 jq.exe 默认输出 CRLF，$(jq -r …) 会拿到 "true\r"、比较全部失效；-b 让它输出 LF
# （其它平台是空操作；不认 -b 的老版本就保持原样）。函数不改退出码，jq -e 照常。
# 不写成 `command jq`：macOS 自带的 bash 3.2 里，后台运行的函数调用它会让整个子 shell 悄悄退出
_JQ_BIN="$(command -v jq)"
if "$_JQ_BIN" -b -n 1 >/dev/null 2>&1; then jq() { "$_JQ_BIN" -b "$@"; }; fi
INPUT="$(cat 2>/dev/null)" || exit 0
jq -e 'type == "object"' <<< "$INPUT" >/dev/null 2>&1 || exit 0

PROJ="${CLAUDE_PROJECT_DIR:-}"
[ -n "$PROJ" ] || PROJ="$(jq -r '.cwd // empty' <<< "$INPUT")"
[ -n "$PROJ" ] && [ -d "$PROJ" ] || exit 0
CONF="$PROJ/docs/00_standards/pdlc-hooks.yml"
[ -f "$CONF" ] || exit 0

# 开关只认顶层、单行、只写一次的 key: on —— on / true / yes 不分大小写（YAML 1.1 都读成真），可加引号、可跟行尾注释。
# 读不准的一律当没开（护栏读错的安全方向是「不打扰」）：写了两次、缩进在别的键下、带续行、块写法、冒号后没空格。
# tests/advance-check.sh 拿 ruby 的 YAML 解析器对照：脚本认为开着的写法，YAML 读出来也必须是开。
enabled() {
    # 先去掉行尾的 \r（CRLF 按 YAML 规范只是换行；不去掉 on 就读成 "on\r"，开关悄悄失效）
    awk -v k="$1" '
        { sub(/\r$/, "") }
        $0 ~ "^"k"[ \t]*:([ \t]|$)" { n++; raw = $0; after = 1; next }
        after && /^[ \t]/ { if ($0 !~ /^[ \t]*(#|$)/) cont = 1; next }
        { after = 0 }
        END {
            if (n != 1 || cont) exit 1
            v = raw; sub("^"k"[ \t]*:[ \t]*", "", v)
            sub(/[ \t]+#.*$/, "", v); sub(/[ \t]+$/, "", v)
            if (v ~ /^".*"$/ || v ~ /^\047.*\047$/) v = substr(v, 2, length(v) - 2)
            v = tolower(v)
            exit !(v == "on" || v == "true" || v == "yes")
        }' "$CONF"
}

case "$MODE" in
    pre)
        enabled state_write_guard || exit 0
        path="$(jq -r '.tool_input.file_path // empty' <<< "$INPUT")"
        path="${path//\\//}"   # Windows 的 C:\proj\docs\.pdlc-state\F….json 先换成正斜杠，下面的 case 才匹配得上
        # 比较前先规范化：同一个文件可以写成 docs/./.pdlc-state、docs//.pdlc-state、x/../F1.json，
        # macOS（APFS 默认）与 Windows 不分大小写，Windows 还会忽略结尾的点和空格、::$DATA 流名——不规范化就能绕过
        # shellcheck disable=SC2016  # \$data 是 sed 里的字面量（Windows 的 ::$DATA 流名），不是要展开的变量
        # APFS 还按 Unicode 折叠：ſ（长 s）、ﬅ / ﬆ（st 连字）和 s / st 指向同一个文件。Windows 每一段结尾的点和空格都忽略，不只最后一段。
        # 认不出的写法（8.3 短名 PDLC-S~1、指向状态目录的符号链接目录）这里拦不住，靠收尾体检兜
        # 路径里的换行先换成别的字符：sed 按行处理，不换的话 sub<换行>/../F1.json 里的 .. 就折叠不掉
        norm="$(printf '%s' "$path" | tr '\n' '\001' | tr '[:upper:]' '[:lower:]' | sed -E -e 's#ſ#s#g' -e 's#ﬅ#st#g' -e 's#ﬆ#st#g' \
            -e 's#/+#/#g' -e 's#::\$data$##' -e 's#[. ]+$##' \
            -e ':a' -e 's#(^|/)\./#\1#' -e 'ta' -e ':b' -e 's#(^|/)[^/]+/\.\./#\1#' -e 'tb' -e 's#([^/.])[. ]+/#\1/#g')"
        # 只认状态目录下的直接子文件（子目录里的 f…json 不是状态文件）
        case "${norm%/*}/" in */docs/.pdlc-state/|docs/.pdlc-state/) ;; *) exit 0 ;; esac
        case "${norm##*/}" in f*.json|b*.json) ;; *) exit 0 ;; esac
        jq -n --arg f "${path##*/}" --arg alt "$ALT" '{hookSpecificOutput: {hookEventName: "PreToolUse", permissionDecision: "deny",
            permissionDecisionReason: ("状态文件 " + $f + " 只能经 pdlc-advance.sh 写入（它会自己跑检查、判 ok、整段写入）：skill 里用自带的 scripts/pdlc-advance.sh，不在 skill 里用 " + $alt + "。用法：bash <脚本> <功能ID> --stage <阶段短名> --next <下一跳命令名|null> [--produced …] <项目根>。本项目开了 PDLC 护栏（docs/00_standards/pdlc-hooks.yml 的 state_write_guard）。")}}'
        ;;
    stop)
        enabled lint_on_stop || exit 0
        [ "$(jq -r '.stop_hook_active // false' <<< "$INPUT")" = "true" ] && exit 0
        git -C "$PROJ" rev-parse --is-inside-work-tree >/dev/null 2>&1 || exit 0
        # -z：不加引号、不转义。默认输出会给带空格或非 ASCII 的文件名（Finder 复制出的「F1 copy.json」、中文名）加引号，
        # 后面按 \.json$ 就匹配不上，这些文件整个看不到。改名（R）/ 复制（C）在 -z 下多跟一项原路径，跳过；删掉的（D）体检不了，也跳过
        # 进程替换拿不到 git 的退出码：先单独探一次，git status 本身失败（索引损坏等）时判断不了哪些是本次改动，拦一次收尾
        if ! git -C "$PROJ" status --porcelain -- docs/.pdlc-state >/dev/null 2>&1; then
            jq -n '{decision: "block", reason: "护栏没能判断本次改动了哪些状态文件：git status 执行失败（索引损坏？）。修好仓库后再收尾，或手动跑 pdlc-state-lint.sh。"}'
            exit 0
        fi
        changed=""; skip=0
        while IFS= read -r -d '' ent; do
            if [ "$skip" = 1 ]; then skip=0; continue; fi
            xy="${ent:0:2}"; p="${ent:3}"
            case "$xy" in *R*|*C*) skip=1 ;; esac
            b="${p##*/}"
            case "$p" in docs/.pdlc-state/"$b"|*/docs/.pdlc-state/"$b") ;; *) continue ;; esac
            case "$b" in [FB]*.json) ;; *) continue ;; esac
            # 删掉的（工作区里已经没有）体检不了，也不算写坏；悬空的符号链接还在，留给体检报「读不了」
            [ -e "$PROJ/docs/.pdlc-state/$b" ] || [ -L "$PROJ/docs/.pdlc-state/$b" ] || continue
            changed="${changed}${b}"$'\n'
        done < <(git -C "$PROJ" status --porcelain -z --untracked-files=all -- docs/.pdlc-state 2>/dev/null)
        changed="${changed%$'\n'}"
        [ -n "$changed" ] || exit 0
        # 判定类脚本失败时关闭：找不到体检脚本不能当成「没问题」放行，拦一次收尾并说清楚
        if [ ! -f "$SELF_DIR/pdlc-state-lint.sh" ]; then
            jq -n --arg d "$SELF_DIR" --arg h "$changed" '{decision: "block",
                reason: ("护栏无法体检本次改动的状态文件：找不到同目录的 pdlc-state-lint.sh（" + $d + "）。请检查插件安装是否完整，或手动跑 pdlc-state-lint.sh。涉及：\n" + $h)}'
            exit 0
        fi
        # 临时文件用 mktemp（不可预测的名字）；建不了就把 stderr 丢掉，体检照跑——不能因为 TMPDIR 写不进去就整个没体检、放行
        errf="$(mktemp "${TMPDIR:-/tmp}/pdlc-guard.XXXXXX" 2>/dev/null)" || errf=/dev/null
        lint="$(bash "$SELF_DIR/pdlc-state-lint.sh" "$PROJ" 2>"$errf")"; lrc=$?
        lerr=""; [ "$errf" = /dev/null ] || { lerr="$(grep '体检' "$errf" | grep -v '份状态文件')"; rm -f "$errf"; }
        # 退出 2 = 没体检成（文件读不了、悬空链接、体检自身出错）：同样不能当成「没问题」放行
        if [ "$lrc" -eq 2 ]; then
            jq -n --arg e "${lerr:-pdlc-state-lint.sh 退出 2（无法体检）}" --arg h "$changed" '{decision: "block",
                reason: ("护栏没能体检本次改动的状态文件：\n" + $e + "\n涉及：\n" + $h + "\n先让文件可读（权限、符号链接），再收尾。")}'
            exit 0
        fi
        hits="$(printf '%s\n' "$lint" | awk -F'\t' -v list="$changed" '
            BEGIN { n = split(list, a, "\n"); for (i = 1; i <= n; i++) want[a[i]] = 1 }
            ($1 in want) { print }')"
        [ -n "$hits" ] || exit 0
        jq -n --arg h "$hits" --arg alt "$ALT" '{decision: "block",
            reason: ("本次改动的状态文件没过契约体检（pdlc-state-lint.sh），先改正再收尾：\n" + $h + "\n推进阶段请用 pdlc-advance.sh（skill 里是自带的 scripts/pdlc-advance.sh，不在 skill 里用 " + $alt + "），不要手写状态 JSON。")}'
        ;;
    *) exit 0 ;;
esac
exit 0
