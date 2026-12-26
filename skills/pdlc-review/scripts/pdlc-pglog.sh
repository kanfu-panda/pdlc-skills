#!/usr/bin/env bash
# pdlc-pglog.sh —— 把 PostgreSQL 的 csvlog / jsonlog 还原成 stderr 文本日志（只读；给 pdlc-slowlog.sh、pdlc-locks.sh 用，一般不用直接跑）
#
# 用法：bash pdlc-pglog.sh --kind <文件>     只判格式，输出 csv / json / none；像 csvlog 但列对不上时输出 csv?
#       bash pdlc-pglog.sh <文件>            还原后的文本写到 stdout
#
#   csv    log_destination = 'csvlog'（PostgreSQL 9.0 起，各版本列数不同，前 23 列顺序一样）。字段里的换行、双写引号照 CSV 规则读
#   json   log_destination = 'jsonlog'（PostgreSQL 15 起），一行一个对象；要 jq
#
# 还原成 log_line_prefix = '%m [%p] ' 的样子：「时间 [进程号] 级别:  消息」，后跟 DETAIL / HINT / QUERY / CONTEXT / STATEMENT，
# 每行都带前缀、多行内容的续行以 tab 开头——与服务器自己写的文本日志逐字节一致，后面的解析共用一份。
#
# 退出码：0 全部读出 · 2 参数错误、文件读不了、读 json 却没有 jq · 3 有记录读不出来（文件从中间截断等），读得出的照常输出，stderr 写条数
# 兼容 macOS 自带的 bash 3.2 与 BSD awk、mawk（只用 POSIX awk，不用 {n} 次数写法）。
set -u
unset CDPATH
export LC_ALL=C

die() { echo "pdlc-pglog: $1" >&2; exit 2; }
KIND=0
if [ "${1:-}" = --kind ]; then KIND=1; shift; fi
[ $# -eq 1 ] || die "用法：pdlc-pglog.sh [--kind] <文件>"
F="$1"
[ -f "$F" ] && [ -r "$F" ] || die "读不了文件：$F"

# 文件名带 = 时 awk 会当成变量赋值、以 - 开头时会当成选项，相对路径一律加 ./
case "$F" in /*) ;; *) F="./$F" ;; esac

# CSV 记录的开头：时间,用户,库,进程号,客户端,会话号（十六进制.十六进制）,行号,…
# 时间后面的时区有「 UTC」「 +08」，从日志表 COPY 出来的是「+00」
TS='[0-9][0-9][0-9][0-9]-[0-9][0-9]-[0-9][0-9] [0-9][0-9]:[0-9][0-9]:[0-9][0-9][^,"]*'
Q='("([^"]|"")*"|[^,"]*)'
START="^${TS},${Q},${Q},[0-9]*,${Q},[0-9a-f]+[.][0-9a-f]+,[0-9]+,"
# 到级别和 SQLSTATE 为止都在同一行，拿它判格式，免得把「前缀用逗号隔开的文本日志」认成 CSV
STATE='[0-9A-Z][0-9A-Z][0-9A-Z][0-9A-Z][0-9A-Z]'
FULL="${START}${Q},[^,\"]*,[^,\"]*,[0-9]*,[^,\":]+,${STATE},"
BOM="$(printf '\357\273\277')"

# 看第一处认得出格式的行，不能全文搜：别的日志里的 SQL 可能正好含一行 JSON 或 CSV。
# 像 csvlog（级别后面跟着 SQLSTATE）但列对不上的报 csv?，调用方不能当文本日志读
kind() {
    awk -v full="$FULL" -v state="$STATE" '
        NR == 1 { sub(/^\357\273\277/, "") }
        $0 ~ full { print "csv"; found = 1; exit }
        /^[{]"timestamp" *: *"[0-9].*"error_severity" *: *"/ { print "json"; found = 1; exit }
        $0 ~ ("^[0-9][0-9][0-9][0-9]-.*,\"?(LOG|ERROR|FATAL|PANIC|WARNING|NOTICE|INFO|DEBUG[1-5]?)\"?,\"?" state "\"?,") { print "csv?"; found = 1; exit }
        /^[^\t]*(LOG|ERROR|FATAL|PANIC|WARNING|NOTICE|INFO|DEBUG[1-5]?|DETAIL|STATEMENT):  / || /^# (Time|User@Host|Query_time):/ || /INNODB MONITOR OUTPUT/ || /^[-]*TRANSACTION/ { print "none"; found = 1; exit }
        END { if (!found) print "none" }' "$F" 2>/dev/null
}
K="$(kind)"
if [ "$KIND" = 1 ]; then echo "$K"; exit 0; fi

BADF="$(mktemp "${TMPDIR:-/tmp}/pdlc-pglog.XXXXXX")" || die "无法创建临时文件"
trap 'rm -f "$BADF"' EXIT

case "$K" in
    csv)
        awk -v start="$START" -v badf="$BADF" '
        function joinall(a, cnt,    i, j, m, t) {
            while (cnt > 1) {
                m = 0
                for (i = 1; i <= cnt; i += 32) { t = ""; for (j = i; j < i + 32 && j <= cnt; j++) t = t a[j]; a[++m] = t }
                cnt = m
            }
            return a[1]
        }
        # 多行内容的续行前面的 tab 在读行时已经加好
        function put(tag, v) { printf "%s%s:  %s\n", pre, tag, v }
        function opt(tag, v) { if (v != "") put(tag, v) }
        # 字段内容先攒小段再树形拼接，并且一行一行地切：几 MB 的语句整串 split / gsub 在 BSD awk 上要几十秒
        function add(x) { buf = buf x; if (length(buf) >= 256) { part[++np] = buf; buf = "" } }
        function endfield(    v) { if (np == 0) v = buf; else { part[++np] = buf; v = joinall(part, np) } np = 0; buf = ""; f[++nf] = v }
        function clear(    k) { open = 0; inq = 0; np = 0; buf = ""; nf = 0; for (k in f) delete f[k] }
        # 读一个物理行：按引号切段，每过一个引号进出一次引号内；引号外的空段（不在行的两头）是双写的引号
        function eat(s,    n, k, m, i, a, c) {
            n = split(s, a, /["]/)
            for (k = 1; k <= n; k++) {
                if (k > 1) inq = !inq
                if (inq) { add(a[k]); continue }
                if (a[k] == "") { if (k > 1 && k < n) add("\""); continue }
                m = split(a[k], c, /[,]/)
                add(c[1])
                for (i = 2; i <= m; i++) { endfield(); add(c[i]) }
            }
        }
        function record() {
            endfield()
            # 列数只有三种：12 及以前 23 列、13 是 24 列、14 起 26 列。上一条截断后没换行、下一条直接接在后面时列数会对不上
            # （断在时间那一列时列数不变，但时间里会有两份「时:分:秒」）
            if (f[1] ~ /:.*:.*:.*:/ || (nf != 23 && nf != 24 && nf != 26) || f[4] !~ /^[0-9]*$/ || f[6] !~ /^[0-9a-f]+[.][0-9a-f]+$/ || f[13] !~ /^[0-9A-Z]+$/ || length(f[13]) != 5 || f[18] !~ /^[0-9]*$/ || f[21] !~ /^[0-9]*$/) { bad++; clear(); return }
            pre = f[1] " [" f[4] "] "
            put(f[12], f[14] (f[21] != "" ? " at character " f[21] : (f[18] != "" ? " at character " f[18] : "")))
            opt("DETAIL", f[15]); opt("HINT", f[16]); opt("QUERY", f[17]); opt("CONTEXT", f[19]); opt("STATEMENT", f[20])
            clear()
        }
        NR == 1 { sub(/^\357\273\277/, "") }
        {
            isstart = ($0 ~ start)
            # 引号还没闭合却又来了一条的开头：上一条被截断了，丢掉它重新对齐，不能把后面全读错位
            if (open && isstart) { bad++; clear() }
            if (!open && !isstart) { if ($0 !~ /^[ \t\r]*$/) { stray++; if (!lost) { bad++; lost = 1 } } next }
            lost = 0
            if (open) add("\n\t")
            open = 1
            if ($0 ~ /\r$/) { l = $0; n = gsub(/"/, "\"", l); if ((n % 2 == 1) == inq) sub(/\r$/, "") }   # 记录末尾的 \r 是文件的换行，引号里的是内容
            eat($0)
            if (!inq) record()
        }
        END { if (open) bad++; print bad + 0, stray + 0 > badf }' "$F" ;;
    json)
        command -v jq >/dev/null 2>&1 || die "读 jsonlog 需要 jq（或把 log_destination 改成 stderr / csvlog）"
        JB=""; jq -b -n 1 >/dev/null 2>&1 && JB="-b"
        # shellcheck disable=SC2086  # JB 为空时不能变成一个空参数
        sed "1s/^${BOM}//" "$F" | jq $JB -R -r '
            def line($pre; $tag; $v): "\($pre)\($tag):  \($v | tostring | gsub("\n"; "\n\t"))";
            def opt($pre; $tag; $v): if ($v // "") == "" then empty else line($pre; $tag; $v) end;
            select(test("^\\s*$") | not)
            | (try fromjson catch null) as $r
            | if ($r | type) == "object" and ($r.error_severity | type) == "string" and ($r.timestamp | type) == "string"
              then "\($r.timestamp) [\($r.pid // "")] " as $pre
                 | line($pre; $r.error_severity; ($r.message // "" | tostring) + (($r.cursor_position // $r.internal_position) as $c | if $c == null then "" else " at character \($c)" end)),
                   opt($pre; "DETAIL"; $r.detail), opt($pre; "HINT"; $r.hint), opt($pre; "QUERY"; $r.internal_query), opt($pre; "CONTEXT"; $r.context), opt($pre; "STATEMENT"; $r.statement)
              else "\u0001BAD" end' \
        | awk -v badf="$BADF" '$0 == "\001BAD" { bad++; next } { print } END { print bad + 0 > badf }'
        [ "${PIPESTATUS[1]}" -eq 0 ] || die "jq 读 jsonlog 出错" ;;
    *) die "不是 PostgreSQL 的 csvlog / jsonlog：$F" ;;
esac
read -r bad stray < "$BADF"
case "$bad" in ''|*[!0-9]*) die "转换没做完" ;; 0) exit 0 ;; esac
echo "${bad} 条记录读不全（日志从中间截断，或混进了别的内容）$([ "${stray:-0}" -le 1 ] || echo "，其中 ${stray} 行不属于任何一条记录、没有读")" >&2
exit 3
