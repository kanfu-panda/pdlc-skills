#!/usr/bin/env bash
# pdlc-checks.sh —— 按 test-commands.yml 真跑 check 命令，把退出码按三态映射成状态机的 checks JSON
#
# 用法：bash pdlc-checks.sh [--only unit,coverage,lint,e2e,perf,migration_lint] [--red] [项目根目录]   （项目根缺省为当前目录）
#
#   默认        跑全部六项，stdout 输出 {"tests_pass":…,"coverage_pass":…,"lint_clean":…,"e2e_pass":…,"perf_pass":…,"migration_safe":…}
#   --only      只跑列出的项（本阶段需要哪几项就列哪几项），输出只含对应的键，顺序固定
#   --red       tdd 红灯验证：只跑 unit，输出 {"red_verified":…}——方向与 tests_pass 相反，失败才是要的结果
#
# 三态（references/templates/prompts/check-commands.md）：
#   退出码 0                                → true
#   非 0（命令跑起来了，只是没过）            → false
#   126 / 127、命令为空、仍是模板占位 <…>     → null  （无法判定，多为 yml 过期；绝不能写成 false）
#   coverage 只有 go test / go tool cover     → null  （覆盖率再低也退出 0，不执行）
#   --red 下退出码 > 128（被信号杀掉）       → null  （进程被杀不等于测试失败）
#
# 为什么要有它：键名、布尔类型、三态映射原先全靠模型读正文自己写，真机上同一 fixture 轮与轮之间
# 就换一种错法（键名照抄 yml 的 unit / lint、值写成「4 passed, 1 failed」、127 折成 false）。
# 这些都是确定性的事；模型只负责把 stdout 原样写进 last_phase_result.checks。
#
# 每条命令的退出码、判定与输出末尾回显在 stderr，完整输出存到 stderr 里给出的日志目录。
# perf 的输出里若有一行 `PDLC-PERF-CONDITIONS: …`（测量条件），在 stderr 单独回显；没有就提示缺失。stdout 的 JSON 与三态不受影响。
#
# 退出码：0 已跑完（结果好坏都是 0，看 JSON）· 2 无法执行（没有 yml、参数错误）——此时 stdout 为空。
# 不依赖 jq。兼容 macOS 自带的 bash 3.2（不用 mapfile / 关联数组）。
set -u

ALL_ITEMS="unit coverage lint e2e perf migration_lint"
ONLY=""
RED=0
ROOT="."

usage() { sed -n '3,8p' "$0" | sed 's/^# \{0,1\}//' >&2; }
die() { echo "pdlc-checks: $1" >&2; exit 2; }

while [ $# -gt 0 ]; do
    case "$1" in
        --only) [ $# -ge 2 ] || die "--only 需要参数，如 --only unit,lint"; ONLY="$2"; shift 2 ;;
        --red) RED=1; shift ;;
        -h|--help) usage; exit 0 ;;
        -*) usage; die "未知参数：$1" ;;
        *) ROOT="$1"; shift ;;
    esac
done

YML="$ROOT/docs/00_standards/test-commands.yml"
[ -f "$YML" ] || die "没有 ${YML}，无法判定任何 check（先跑 /pdlc-test-setup）"
# 读不了（权限）时 awk 取到的是空，会和「留空」混在一起判成未配置；先拦下
[ -r "$YML" ] || die "读不了 ${YML}（权限？），无法判定任何 check"

if [ "$RED" = 1 ]; then
    ITEMS="unit"
elif [ -n "$ONLY" ]; then
    ITEMS=""
    for want in $ALL_ITEMS; do
        case ",$ONLY," in *",$want,"*) ITEMS="$ITEMS $want" ;; esac
    done
    for got in $(printf '%s' "$ONLY" | tr ',' ' '); do
        case " $ALL_ITEMS " in *" $got "*) ;; *) die "--only 里的「${got}」不是 check 项（只有 ${ALL_ITEMS}）" ;; esac
    done
else
    ITEMS="$ALL_ITEMS"
fi

# 取某一项的命令：只认写在冒号后面同一行的单行值——key: "…" / key: '…' / key: 裸值（裸值去掉行尾 # 注释）
# 引号里按 YAML 的规矩还原转义：双引号里 \" → "、\\ → \（\n、\t 等其它反斜杠原样保留，交给 shell），单引号里 '' → '。
# 以前直接找下一个同类引号，命令里写了 \" 就在那里被截断，半截命令语法错误又被记成 false。
# 读不准的写法不去猜，输出标记，由调用方判为 null（无法判定）：
#   MULTILINE —— 块写法（| / > 开头），或值续写到下一行（缩进的续行、没在本行闭合的引号）。
#                以前 >- 被当成命令本身交给 bash，等于「写一个名为 - 的空文件」，退出 0，lint 没跑就判通过；
#                续行则只取第一行，收紧用的参数被悄悄丢掉
#   DUPLICATE —— 同一个键写了不止一次（各家 YAML 解析器取法不一，取哪个都可能和人的预期不一致）
#   UNSUPPORTED —— 单行，但 YAML 读出来的不是这串字面量，或者根本不合法：以 & * ! % @ ` { } [ ] , | > 开头的普通值（锚点、别名、
#                标签、流式集合等）、以「- 」「? 」「: 」开头、普通值里有「冒号加空格」、引号闭合后还跟着注释以外的内容、
#                双引号里除 \" 与 \\ 以外的转义（\t、\n、\x41… 在 YAML 里另有含义）
# 冒号后面必须跟空格或行尾才算这个键（lint:true 在 YAML 里是一整个字符串，不是键值对）。
# tests/checks-check.sh 拿 ruby 的 YAML 解析器逐个对照：脚本照常执行的写法，命令必须和 YAML 读出来的一字不差。
CMD_MULTILINE="@@pdlc-multiline@@"
CMD_DUPLICATE="@@pdlc-duplicate@@"
CMD_UNSUPPORTED="@@pdlc-unsupported@@"
cmd_of() {
    # 先去掉行尾的 \r：Windows 上 git 默认把检出的文件转成 CRLF，按 YAML 规范那只是换行，
    # 不去掉就每条命令都带着回车执行（command not found），全判 null
    awk -v k="$1" -v ML="$CMD_MULTILINE" -v DUP="$CMD_DUPLICATE" -v UNS="$CMD_UNSUPPORTED" '
        { sub(/\r$/, "") }
        $0 ~ "^"k"[ \t]*:([ \t]|$)" { n++; if (n == 1) { raw = $0; after = 1 } else after = 0; next }
        after && /^[ \t]/ { if ($0 !~ /^[ \t]*(#|$)/) cont = 1; next }
        { after = 0 }
        END {
            if (n == 0) exit
            if (n > 1) { print DUP; exit }
            v = raw; sub("^"k"[ \t]*:[ \t]*", "", v)
            q = substr(v, 1, 1)
            if (q == "\"" || q == "\047") {
                out = ""; closed = 0; len = length(v)
                for (i = 2; i <= len; i++) {
                    c = substr(v, i, 1)
                    if (q == "\"" && c == "\\" && i < len) {
                        d = substr(v, i + 1, 1)
                        if (d == "\"" || d == "\\") { out = out d; i++; continue }
                        bad = 1; break
                    }
                    if (c == q) {
                        if (q == "\047" && substr(v, i + 1, 1) == "\047") { out = out c; i++; continue }
                        closed = 1; break
                    }
                    out = out c
                }
                if (bad) { print UNS; exit }
                if (!closed || cont) { print ML; exit }
                rest = substr(v, i + 1)
                if (rest !~ /^([ \t]+#.*)?[ \t]*$/) { print UNS; exit }
                v = out
            } else {
                sub(/[ \t]+#.*$/, "", v); sub(/^#.*$/, "", v); sub(/[ \t]+$/, "", v)
                if (cont || v ~ /^[|>][-+0-9]*$/) { print ML; exit }
                if (v ~ /^[&*!%@`{}\[\],|>]/ || v ~ /^[-?:]([ \t]|$)/ || v ~ /:([ \t]|$)/) { print UNS; exit }
            }
            print v
        }' "$YML"
}

# 覆盖率命令只由 go test / go tool cover / gotestsum 组成 → 它不会因覆盖率不足而失败：
# Go 没有覆盖率达标线参数（-cover / -coverprofile 只打印），也没有配置文件能设，覆盖率再低也退出 0，
# 记成 true 就是虚报「覆盖率达标」。按 && || ; | 切段，去掉 cd、env 和行首的 VAR=值，剩下的每一段都是这几个命令才算；
# 接了任何别的程序（awk 比对、项目脚本、go-test-coverage 之类）就照常执行，由它的退出码说话
coverage_cannot_fail() {
    printf '%s\n' "$1" | awk '
        {
            gsub(/&&|\|\||[;|]/, "\n")
            n = split($0, seg, "\n")
            for (i = 1; i <= n; i++) {
                s = seg[i]; sub(/^[ \t(]+/, "", s); sub(/[ \t)]+$/, "", s)
                sub(/^env[ \t]+/, "", s)
                while (s ~ /^[A-Za-z_][A-Za-z0-9_]*=[^ \t]*[ \t]+/) sub(/^[A-Za-z_][A-Za-z0-9_]*=[^ \t]*[ \t]+/, "", s)
                if (s == "" || s ~ /^cd([ \t]|$)/) continue
                if (s ~ /^([^ \t]*\/)?go[ \t]+(test|tool[ \t]+cover)([ \t]|$)/ || s ~ /^([^ \t]*\/)?gotestsum([ \t]|$)/) { gocmd++; continue }
                other++
            }
        }
        END { exit !(gocmd > 0 && other == 0) }'
}

key_of() {
    case "$1" in
        unit) [ "$RED" = 1 ] && echo red_verified || echo tests_pass ;;
        coverage) echo coverage_pass ;;
        lint) echo lint_clean ;;
        e2e) echo e2e_pass ;;
        perf) echo perf_pass ;;
        migration_lint) echo migration_safe ;;
    esac
}

LOG_DIR="$(mktemp -d "${TMPDIR:-/tmp}/pdlc-checks.XXXXXX")" || die "无法创建日志目录"
json=""
stale=""
unsupported=""
nogate=""
for item in $ITEMS; do
    cmd="$(cmd_of "$item")"
    key="$(key_of "$item")"
    log="$LOG_DIR/$item.log"
    case "$cmd" in
        "")
            # 留空 = 项目没配这一项（e2e、perf、migration_lint 都是可选的），不是配置过期，不报「疑似过期」
            val=null
            echo "· ${item}: 未配置（留空）→ ${key}=null（无法判定）" >&2
            ;;
        "$CMD_MULTILINE")
            val=null
            echo "· ${item}: 命令跨了多行（| / > 块写法，或值续写到下一行）→ ${key}=null（无法判定，没有执行）" >&2
            unsupported="$unsupported $item"
            ;;
        "$CMD_UNSUPPORTED")
            val=null
            echo "· ${item}: 这种写法 YAML 读出来不是这串命令，或者不是合法 YAML（锚点、标签、普通值里有「冒号加空格」、引号后多出内容、反斜杠转义）→ ${key}=null（无法判定，没有执行）" >&2
            unsupported="$unsupported $item"
            ;;
        "$CMD_DUPLICATE")
            val=null
            echo "· ${item}: 这个键在 test-commands.yml 里写了不止一次 → ${key}=null（无法判定，没有执行）" >&2
            unsupported="$unsupported $item"
            ;;
        "<"*">")
            val=null
            echo "· ${item}: 仍是模板占位 ${cmd} → ${key}=null（无法判定）" >&2
            stale="$stale $item"
            ;;
        *)
            # 先只做语法检查：命令本身有语法错误（多半是写 yml 时引号、括号没配好），跑了也只会得到 bash 的退出码 2，
            # 记成 false 就成了「检查没过」——其实检查根本没跑。按读不准处理
            if ! bash -n -c "$cmd" >"$log" 2>&1; then
                val=null
                echo "· ${item}: \`${cmd}\` 有语法错误，没有执行 → ${key}=null（无法判定）" >&2
                sed 's/^/    │ /' "$log" | tail -n 5 >&2
                unsupported="$unsupported $item"
                json="${json:+$json,}\"$key\":$val"
                continue
            fi
            if [ "$item" = coverage ] && coverage_cannot_fail "$cmd"; then
                val=null
                echo "· coverage: \`${cmd}\` 覆盖率再低也会退出 0（Go 没有覆盖率达标线，-cover 只打印）→ ${key}=null（无法判定，没有执行）" >&2
                nogate="$nogate coverage"
                json="${json:+$json,}\"$key\":$val"
                continue
            fi
            ( cd "$ROOT" && bash -c "$cmd" ) >"$log" 2>&1 </dev/null
            rc=$?
            if [ "$rc" = 126 ] || [ "$rc" = 127 ]; then
                val=null; stale="$stale $item"
            elif [ "$RED" = 1 ] && [ "$rc" -gt 128 ]; then
                # 被信号杀掉（137 = kill -9、143 = SIGTERM、超时被杀等）不等于「测试失败」，不能算红灯成立
                val=null
            elif [ "$rc" = 0 ]; then
                if [ "$RED" = 1 ]; then val=false; else val=true; fi
            else
                if [ "$RED" = 1 ]; then val=true; else val=false; fi
            fi
            echo "· ${item}: \`${cmd}\` → exit ${rc} → ${key}=${val}（完整输出：${log}）" >&2
            tail -n 15 "$log" | sed 's/^/    │ /' >&2
            if [ "$item" = perf ] && [ "$rc" != 126 ] && [ "$rc" != 127 ]; then
                # 测量条件行（任何语言的压测脚本一行 print 即可）：取最后一行，行首空白与行内前缀噪声不管，只认标记
                cond="$(grep 'PDLC-PERF-CONDITIONS:' "$log" | tail -n 1 | sed 's/^.*PDLC-PERF-CONDITIONS:[[:space:]]*//')"
                if [ -n "$cond" ]; then
                    echo "  测量条件：PDLC-PERF-CONDITIONS: ${cond}" >&2
                else
                    echo "  ⚠️ perf 输出没有测量条件行（PDLC-PERF-CONDITIONS: rows=…; concurrency=…; rounds=…; cache=cold|warm|unknown; dataset=rebuilt|reused|unknown），质量报告的「测量条件」只能写未核对" >&2
                fi
            fi
            ;;
    esac
    json="${json:+$json,}\"$key\":$val"
done

if [ -n "$stale" ]; then
    echo "⚠️ test-commands.yml 疑似过期：${stale# } 跑不了（126/127 或仍是模板占位），判为「无法判定」而不是「没通过」。补救：/pdlc-test-setup --refresh" >&2
fi
if [ -n "$unsupported" ]; then
    echo "⚠️ test-commands.yml 里 ${unsupported# } 的写法读不准或命令有语法错误，判为「无法判定」而不是去猜：每一项只写一次，命令写成单行放在冒号后面（需要时用引号包住，长命令可改成调用项目里的脚本）" >&2
fi
if [ -n "$nogate" ]; then
    echo "⚠️ coverage 命令不会因覆盖率不足而失败。接一段达标线比对，如：go test ./... -coverprofile=coverage.out && go tool cover -func=coverage.out | awk '/^total:/ { t = \$NF } END { if (!length(t)) exit 2; exit (t + 0 < 85) }'（或 /pdlc-test-setup --refresh）" >&2
fi
if [ "$RED" = 1 ] && [ "$json" = '"red_verified":false' ]; then
    echo "⚠️ 意外全绿：新写的测试一条都没失败——测试没约束住待实现的行为（或代码早已存在），本阶段应阻塞交给人判断" >&2
fi

printf '{%s}\n' "$json"
