#!/usr/bin/env bash
# pdlc-slowlog.sh —— 汇总慢查询日志：把 SQL 归一成指纹，按总耗时排出 Top N（只读，不连数据库）
#
# 用法：bash pdlc-slowlog.sh [--top N | --sample K] [--format auto|mysql|pg] <日志文件>...
#
#   mysql  MySQL / MariaDB 慢查询日志（slow_query_log）：「# Query_time: … Rows_examined: …」后跟语句
#   pg     PostgreSQL 服务日志（log_min_duration_statement）：「duration: 123.4 ms  statement: …」；文本、csvlog、jsonlog 都认
#   auto   按内容判断（默认）
#   --sample K  不出表，只输出第 K 名里耗时最长那一次的原句（以分号结尾），拿去库上跑 EXPLAIN。
#               PostgreSQL 扩展协议的 $1 换成紧跟其后的「DETAIL:  Parameters:」里的值（日志里没有就原样留着）。
#               原句带真实参数值，可能含个人信息：只用来跑 EXPLAIN，不要贴进报告。
#
# 指纹：按引号状态逐字扫描一遍，去掉注释（/* */、-- 行注释、MySQL 的 # 行注释；/*+ 提示 */ 与 /*! */ 保留），
# 字符串（MySQL 的单双引号、PostgreSQL 的单引号与 $$…$$）、数字（含 0x1F、1e5、.5）、$1 这类参数换成 ?，
# IN (…) 列表折成 (?+)，批量 VALUES 只留第一组，空白合并、转小写——
# 同一条语句换了参数算同一行。只读给定的文件，不连库、不执行任何 SQL。
# 扩展协议的 parse / bind 耗时计入同一语句的总耗时，次数只按 execute / statement 算。
# 逐个文件判格式：空文件跳过，MySQL 与 PostgreSQL 混着给报错；csvlog / jsonlog 先由同目录的 pdlc-pglog.sh 还原成文本再读。
# PostgreSQL 的文本、csv、json 日志不能混着给：服务器会把同一条记录同时写进几种格式，混着读会重复计数。
#
# 输出（stdout）：Markdown 表，按原始精度的总耗时降序。读不懂的记录不静默丢弃：汇总行写明「跳过 N 条（原因）」，
# 疑似被截断的末条在表后标出。列：排名 / 次数 / 总耗时 s / 平均 ms / 最大 ms / 平均扫描行数 / 指纹。
# 「平均扫描行数」只有 MySQL 日志有（Rows_examined），PostgreSQL 写 —。
#
# 退出码：0 已输出 · 1 没识别出任何慢查询条目（格式不对、日志为空），或 --sample 超出语句种数 · 2 参数错误、文件读不了、文件格式不一致。
# 兼容 macOS 自带的 bash 3.2 与 BSD awk（只用 POSIX awk）。
set -u
unset CDPATH   # 设了它，cd 会把目录打印进 SELF_DIR
export LC_ALL=C   # 排序与小数点按 C 语言环境，不受用户 locale 影响

TOP=10
SAMPLE=""
FORMAT=auto
FILES=""

_SELF_PATH="${0//\\//}"   # Windows 的脚本路径可能是反斜杠形式
SELF_DIR="$(cd "$(dirname "$_SELF_PATH")" && pwd)"
usage() { sed -n '3,11p' "$0" | sed 's/^# \{0,1\}//' >&2; }
die() { echo "pdlc-slowlog: $1" >&2; exit 2; }

while [ $# -gt 0 ]; do
    case "$1" in
        --top) [ $# -ge 2 ] || die "--top 需要一个正整数"; TOP="$2"; shift 2 ;;
        --sample) [ $# -ge 2 ] || die "--sample 需要一个正整数"; SAMPLE="$2"; shift 2 ;;
        --format) [ $# -ge 2 ] || die "--format 需要 auto / mysql / pg"; FORMAT="$2"; shift 2 ;;
        -h|--help) usage; exit 0 ;;
        -*) usage; die "未知参数：$1" ;;
        *) [ -r "$1" ] || die "读不了文件：$1"; FILES="$FILES
$1"; shift ;;
    esac
done
case "$TOP" in ''|*[!0-9]*|0) die "--top 需要一个正整数，收到「${TOP}」" ;; esac
case "$SAMPLE" in ''|*[!0-9]*|0) [ -z "$SAMPLE" ] || die "--sample 需要一个正整数，收到「${SAMPLE}」" ;; esac
case "$FORMAT" in auto|mysql|pg) ;; *) die "--format 只支持 auto / mysql / pg，收到「${FORMAT}」" ;; esac
[ -n "$FILES" ] || { usage; die "没有给日志文件"; }

# 判断一个文件的格式：mysql / pg / csv / json / none（csvlog 与 jsonlog 的行里也有「duration: … statement:」，要先排除）
detect() {
    local s; s="$(bash "$SELF_DIR/pdlc-pglog.sh" --kind "$1" 2>/dev/null)"
    if [ -n "$s" ] && [ "$s" != none ]; then echo "$s"
    elif grep -q '^# Query_time:' "$1" 2>/dev/null; then echo mysql
    elif grep -qE 'duration: [0-9.]+ ms +(statement|execute [^:]*|parse [^:]*|bind [^:]*):' "$1" 2>/dev/null; then echo pg
    else echo none
    fi
}

# 逐个文件判格式：空文件跳过；csv / json 不支持；认不出的退出 1；MySQL 与 PostgreSQL 混着给退出 2
[ -f "$SELF_DIR/pdlc-pglog.sh" ] || die "找不到同目录的 pdlc-pglog.sh"
TMP="$(mktemp "${TMPDIR:-/tmp}/pdlc-slowlog.XXXXXX")" || die "无法创建临时文件"
trap 'rm -f "$TMP" "$TMP".*' EXIT
: > "$TMP.bad"
USE=""
SEEN=""
SHAPES=""   # PostgreSQL 日志的写法：text / csv / json（要用 wc -w 数，GNU wc 在 C 语言环境下不把中文算成词）
nconv=0
while IFS= read -r f; do
    [ -n "$f" ] || continue
    grep -q '[^[:space:]]' "$f" 2>/dev/null || { echo "pdlc-slowlog: 跳过空文件 ${f}" >&2; continue; }
    k="$(detect "$f")"
    case "$k" in
        "csv?")
            echo "pdlc-slowlog: ${f} 像 PostgreSQL 的 csvlog，但列对不上（被改写过？），读不了：给服务器写的原始文件" >&2
            exit 1 ;;
        csv|json)
            [ "$FORMAT" != mysql ] || die "${f} 是 PostgreSQL 的 ${k}log，不是 MySQL 慢日志"
            nconv=$((nconv + 1))
            bash "$SELF_DIR/pdlc-pglog.sh" "$f" > "$TMP.conv$nconv" 2> "$TMP.err"; rc=$?
            case "$rc" in
                0) ;;
                3) awk '{ for (i = 0; i < $1; i++) print "S\t日志记录读不全" }' "$TMP.err" >> "$TMP.bad" ;;
                *) die "${f}：$(cat "$TMP.err")" ;;
            esac
            case " $SHAPES " in *" $k "*) ;; *) SHAPES="$SHAPES $k" ;; esac
            f="$TMP.conv$nconv"; k=pg ;;
        pg) case " $SHAPES " in *" text "*) ;; *) SHAPES="$SHAPES text" ;; esac ;;
    esac
    if [ "$FORMAT" = auto ]; then
        if [ "$k" = none ]; then
            echo "pdlc-slowlog: 认不出 ${f} 的格式（不像 MySQL 慢日志，也不像 PostgreSQL 的 duration 日志）；可用 --format 指定" >&2
            exit 1
        fi
        case " $SEEN " in *" $k "*) ;; *) SEEN="$SEEN $k" ;; esac
        [ "$(printf '%s' "$SEEN" | wc -w | tr -d ' ')" -le 1 ] || die "文件格式不一致（${SEEN# }）：MySQL 与 PostgreSQL 的日志请分开汇总"
    fi
    [ "$(printf '%s' "$SHAPES" | wc -w | tr -d ' ')" -le 1 ] || die "PostgreSQL 日志的几种格式混着给了（${SHAPES/ text/ 文本}）：服务器可能把同一条记录写进了每一种，混着汇总会重复计数，只给一种"
    USE="$USE
$f"
done <<EOF
$FILES
EOF
if [ -z "$USE" ]; then
    echo "pdlc-slowlog: 给的日志文件都是空的，没有可汇总的慢查询" >&2
    exit 1
fi
FILES="$USE"
[ "$FORMAT" = auto ] && FORMAT="${SEEN# }"

# 每条记录输出一行，字段用 tab 分隔：
#   R  耗时毫秒  扫描行数（无则 -）  指纹  原句（换行写成 \001、tab 写成 \002，PostgreSQL 参数已代入）  计次（parse / bind 为 0）  是否疑似截断
#   S  读不懂而跳过的原因
records() {
    printf '%s\n' "$FILES" | sed '/^$/d' | while IFS= read -r f; do cat "$f"; echo; printf '\035\n'; done | awk -v fmt="$FORMAT" '
    BEGIN {
        for (i = 1; i < 128; i++) asc[sprintf("%c", i)] = 1
        w_ = "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ_"
        for (i = 1; i <= length(w_); i++) idst[substr(w_, i, 1)] = 1
        for (i = 0; i <= 9; i++) dig[i ""] = 1
        SQ = "\047"; DQ = "\042"; BT = "`"; BS = "\\"
        nl = 0; have = 0
    }
    # 标识符字符：字母数字下划线，以及非 ASCII（中文表名等）；空串（越界）不是
    function isid(c) { if (c == "") return 0; return (c in idst) || (c in dig) || !(c in asc) }
    function ishex(c) { return c != "" && c ~ /^[0-9A-Fa-f]$/ }
    # 输出缓冲：先攒小段、再树形拼接，避免对 MB 级语句逐字拼接的二次方复杂度
    function emit(x) { ob = ob x; if (length(ob) >= 64) { op[++on] = ob; ob = "" } }
    function joinall(a, cnt,    i, j, m, t) {
        if (cnt == 0) return ""
        while (cnt > 1) {
            m = 0
            for (i = 1; i <= cnt; i += 32) {
                t = ""
                for (j = i; j < i + 32 && j <= cnt; j++) t = t a[j]
                tm[++m] = t
            }
            for (i = 1; i <= m; i++) a[i] = tm[i]
            cnt = m
        }
        return a[1]
    }
    # 引号串的结尾位置（ch[i] 是开头引号）：q 双写算转义，esc 为真时反斜杠也转义；没闭合就到末尾
    function strend(i, q, esc,    j, x) {
        j = i + 1
        while (j <= nn) {
            x = ch[j]
            if (esc && x == BS) { j += 2; continue }
            if (x == q) { if (ch[j + 1] == q) { j += 2; continue } return j }
            j++
        }
        return nn
    }
    # 指纹：从左到右按引号 / 注释状态逐字扫描一遍（线性）。
    # 去注释（/*+ 与 /*! 保留）、字符串 → ?、数字 → ?、$n 与 $$…$$ → ?、空白合并；再折 IN 列表与批量 VALUES
    function fp(s,    i, j, k, c, c1, m, q, w, tl, isnum, found, ws, pw, hint, depth, estr, lastc, esc) {
        delete ch; delete op; on = 0; ob = ""; endcmt = 0
        nn = split(s, ch, "")
        lastc = ""; ws = 1; hint = 0; estr = 0
        i = 1
        while (i <= nn) {
            c = ch[i]
            if (c == " " || c == "\t" || c == "\n" || c == "\r") { if (!ws) { emit(" "); ws = 1 } i++; continue }
            pw = ws; ws = 0
            if (c == SQ) {
                if (ch[i + 1] == BS && ch[i + 2] == SQ && ch[i + 3] != SQ && lastw == "escape") { emit("?"); lastc = "?"; estr = 0; i += 3; continue }    # ESCAPE \047\\\047
                esc = (fmt == "mysql") || estr; estr = 0
                i = strend(i, SQ, esc) + 1; emit("?"); lastc = "?"; continue
            }
            if (c == DQ) {
                j = strend(i, DQ, fmt == "mysql")
                if (fmt == "mysql") emit("?")
                else for (k = i; k <= j; k++) emit(ch[k])     # PostgreSQL 的双引号是标识符，原样保留
                lastc = (fmt == "mysql") ? "?" : DQ; i = j + 1; continue
            }
            if (c == BT) { j = strend(i, BT, 0); for (k = i; k <= j; k++) emit(ch[k]); lastc = BT; i = j + 1; continue }
            if (c == "/" && ch[i + 1] == "*") {
                c1 = ch[i + 2]
                if (c1 == "+" || c1 == "!") { hint = 1; emit("/*" c1); lastc = c1; i += 3; continue }   # 提示与版本注释影响执行，保留
                depth = 1; j = i + 2
                while (j <= nn && depth > 0) {
                    if (ch[j] == "*" && ch[j + 1] == "/") { depth--; j += 2 }
                    else if (fmt == "pg" && ch[j] == "/" && ch[j + 1] == "*") { depth++; j += 2 }
                    else j++
                }
                if (!pw) emit(" "); ws = 1; i = j; continue
            }
            if (c == "*" && hint && ch[i + 1] == "/") { emit("*/"); hint = 0; lastc = "/"; i += 2; continue }
            if ((c == "-" && ch[i + 1] == "-" && (fmt == "pg" || ch[i + 2] == "" || ch[i + 2] == " " || ch[i + 2] == "\t" || ch[i + 2] == "\n" || ch[i + 2] == "\r")) || (c == "#" && fmt == "mysql" && ch[i + 1] !~ /[>-]/)) {
                j = i + 1
                while (j <= nn && ch[j] != "\n") j++
                k = j; while (k <= nn && (ch[k] == " " || ch[k] == "\t" || ch[k] == "\n" || ch[k] == "\r")) k++
                if (k > nn) endcmt = 1                         # 注释是最后一行：补的分号要另起一行
                if (!pw) emit(" "); ws = 1; i = j; continue
            }
            isnum = 0; j = i
            if (c in dig) isnum = 1
            else if (c == "." && (ch[i + 1] in dig) && !isid(ch[i - 1]) && ch[i - 1] != ")") isnum = 1
            else if (c == "-" && ((ch[i + 1] in dig) || (ch[i + 1] == "." && (ch[i + 2] in dig))) && !isid(lastc) && lastc != ")" && lastc != "?" && lastc != "]") { isnum = 1; j = i + 1 }
            if (isnum) {
                if (ch[j] == "0" && (ch[j + 1] == "x" || ch[j + 1] == "X") && ishex(ch[j + 2])) { j += 2; while (ishex(ch[j])) j++ }
                else {
                    while (ch[j] in dig) j++
                    if (ch[j] == "." && (ch[j + 1] in dig)) { j++; while (ch[j] in dig) j++ }
                    if (ch[j] == "e" || ch[j] == "E") {
                        k = j + 1; if (ch[k] == "+" || ch[k] == "-") k++
                        if (ch[k] in dig) { while (ch[k] in dig) k++; j = k }
                    }
                }
                emit("?"); lastc = "?"; i = j; continue
            }
            if (isid(c)) {
                j = i; w = ""
                while (isid(ch[j]) || ch[j] == "$") { w = w ch[j]; j++ }
                if (fmt == "pg" && (w == "E" || w == "e") && ch[j] == SQ) estr = 1
                emit(w); lastw = tolower(w); lastc = ch[j - 1]; i = j; continue
            }
            # Python 的 %(名字)s：和 ? 一样是占位符，IN 列表里每个元素名字不同
            if (c == "%" && ch[i + 1] == "(") {
                j = i + 2; while (j <= nn && isid(ch[j])) j++
                if (j > i + 2 && ch[j] == ")" && ch[j + 1] == "s") { emit("?"); lastc = "?"; i = j + 2; continue }
            }
            if (c == "$") {
                if (ch[i + 1] in dig) { j = i + 1; while (ch[j] in dig) j++; emit("?"); lastc = "?"; i = j; continue }
                if (fmt == "pg" && !isid(ch[i - 1]) && ch[i - 1] != "$") {
                    j = i + 1
                    while ((ch[j] in idst) || (ch[j] in dig)) j++
                    if (ch[j] == "$") {                          # $$ 或 $tag$ 开头的美元引号串
                        tl = j - i + 1; k = j + 1; found = 0
                        while (k <= nn) {
                            if (ch[k] == "$") { m = 1; while (m < tl && ch[k + m] == ch[i + m]) m++; if (m == tl) { found = 1; break } }
                            k++
                        }
                        emit("?"); lastc = "?"; i = found ? k + tl : nn + 1; continue
                    }
                }
            }
            emit(c); lastc = c; i++
        }
        if (ob != "") op[++on] = ob
        s = tolower(joinall(op, on))
        if (index(s, "\003")) gsub(/\003/, "--", s)
        if (index(s, "\004")) gsub(/\004/, "#", s)
        gsub(/ in *\( *\?(::[a-z_][a-z0-9_]*(\(\?\))?)?( *, *\?(::[a-z_][a-z0-9_]*(\(\?\))?)?)* *\)/, " in (?+)", s)       # IN (?, ?, ?) → in (?+)，个数不同算同一条；函数参数不动
        if (match(s, / values *\(/)) {                         # 批量插入 VALUES (…), (…) 只留第一组，行数不同算同一条
            head = substr(s, 1, RSTART + RLENGTH - 1); tail = substr(s, RSTART + RLENGTH)
            while (gsub(/\) *, *\([^()]*\)/, ")", tail) > 0) ;   # 每轮删掉隔一组，轮数是对数级
            s = head tail
        }
        sub(/^ +/, "", s); sub(/[ ;]+$/, "", s)
        return s
    }
    # 解析「$1 = 单引号串, $2 = NULL, …」：值是单引号串（两个单引号为转义）或 NULL，存进 pv[编号]；格式不对就停，已解析的照用
    # （这段 awk 程序整体在 shell 单引号里，注释也不能出现单引号）
    function params(t,    n, v, i, c) {
        for (n in pv) delete pv[n]
        while (match(t, /^\$[0-9]+ = /)) {
            n = substr(t, 2, RLENGTH - 4) + 0; t = substr(t, RLENGTH + 1)
            if (substr(t, 1, 4) == "NULL") { v = "NULL"; t = substr(t, 5) }
            else if (substr(t, 1, 1) == "\047") {
                i = 2
                while (1) {
                    c = substr(t, i, 1)
                    if (c == "") return                                   # 引号没闭合（值被截断或跨行）
                    if (c == "\047") { if (substr(t, i + 1, 1) == "\047") { i += 2; continue } break }
                    i++
                }
                v = substr(t, 1, i); t = substr(t, i + 1)
            } else return
            pv[n] = v
            sub(/^, /, "", t)
        }
    }
    # 从左往右把 $n 换成参数值；换进去的值不再扫描，所以值里的 $9 不会被二次替换，$11 也不会被当成 $1
    function bindp(s,    out, n) {
        out = ""
        while (match(s, /\$[0-9]+/)) {
            n = substr(s, RSTART + 1, RLENGTH - 1) + 0
            out = out substr(s, 1, RSTART - 1) ((n in pv) ? pv[n] : substr(s, RSTART, RLENGTH))
            s = substr(s, RSTART + RLENGTH)
        }
        return out s
    }
    # 语句行追加进 ln（保留原始换行，最后树形拼接）；空白行在语句开头不算
    function addline(l) {
        if (nl == 0 && l ~ /^[ \t]*$/) return
        ln[++nl] = l "\n"
        if (l !~ /^[ \t]*$/) { nonblank = 1; lastl = l }
    }
    function curtext() { if (nl > 1) { ln[1] = joinall(ln, nl); nl = 1 } return (nl == 1) ? ln[1] : "" }
    function reset() { have = 0; nl = 0; nonblank = 0; bound = ""; admin = 0; lastl = "" }
    function skip(why) { printf "S\t%s\n", why }
    function flush(    sql, f, raw) {
        if (!have) return
        if (!nonblank) { skip(admin ? "管理命令" : "只有头没有语句"); reset(); return }
        sql = curtext()
        f = fp(sql)                                     # fp 里有 match()，先算指纹再做别的
        if (f == "") { skip("语句为空"); reset(); return }
        raw = (bound != "") ? bound : sql
        sub(/^[ \t\r\n]+/, "", raw); sub(/[ \t\r\n;]+$/, "", raw)
        raw = raw (endcmt ? "\n;" : ";")                # 末行带行注释时，分号另起一行才不会被注释吞掉
        gsub(/\t/, "\002", raw); gsub(/\n/, "\001", raw)
        printf "R\t%.6f\t%s\t%s\t%s\t%d\t%d\t%.6f\t%d\n", ms, rows, f, raw, cnt, trunc, lkms, lkto
        reset()
    }
    # 一个文件读完：MySQL 慢日志每条语句都以分号结尾，最后一条没有就是被截断了
    function fileend() {
        trunc = (fmt == "mysql" && have && nonblank && lastl !~ /;[ \t]*$/) ? 1 : 0
        flush(); trunc = 0; reset()
    }
    { sub(/\r$/, "") }
    $0 == "\035" { fileend(); next }
    fmt == "mysql" {
        if ($0 ~ /^# Query_time:/) {
            flush()
            have = 1; ms = 0; rows = "-"; cnt = 1; lkms = 0; lkto = 0
            for (i = 1; i <= NF; i++) {
                if ($i == "Query_time:") ms = $(i + 1) * 1000
                if ($i == "Rows_examined:") rows = $(i + 1)
                # Lock_time 从 MySQL 8.0.28 起含行锁等待；Errno 要开 log_slow_extra 才有，1205 = 等锁超时
                if ($i == "Lock_time:") lkms = $(i + 1) * 1000
                if ($i == "Errno:" && $(i + 1) == "1205") lkto = 1
            }
            if (lkms > ms) lkms = ms   # 8.0.28 起 Lock_time 可能比 Query_time 还大，等锁最多算满整条语句
            next
        }
        if ($0 ~ /^(\/[^ ]*mysqld|Tcp port|Time +Id)/) { flush(); next }
        if (!have) next
        # 只有真正的记录头（# Time: / # User@Host:）才断开记录；语句中间以 # 开头的行是 SQL 注释
        if ($0 ~ /^# (Time|User@Host):/) { flush(); next }
        if (nl == 0) {
            if ($0 ~ /^# administrator command:/) { admin = 1; next }
            # 语句前面其它的注释行（MariaDB 在 Query_time 后还有 Rows_affected / Full_scan / explain 等行）照常跳过
            if ($0 ~ /^# /) next
            if ($0 ~ /^(SET timestamp=|use [^ ]+;$)/) next
        }
        addline($0)
        next
    }
    fmt == "pg" {
        if (match($0, /duration: [0-9.]+ ms +(statement|execute [^:]*|parse [^:]*|bind [^:]*): /)) {
            # 先取出位置再 flush：flush 里的 fp() 也调用 match()，会覆盖 RSTART / RLENGTH
            d = substr($0, RSTART, RLENGTH); rest = substr($0, RSTART + RLENGTH)
            flush()
            k_ = d; sub(/^duration: /, "", d); sub(/ ms.*/, "", d)
            have = 1; ms = d + 0; rows = "-"; cnt = (k_ ~ / ms +(parse|bind) /) ? 0 : 1; lkms = 0; lkto = 0
            addline(rest)
            next
        }
        if (have && $0 ~ /^[\t]/) { l_ = $0; sub(/^\t/, "", l_); addline(l_); next }   # 多行语句的续行以 tab 开头
        # 扩展协议的 bind / execute 后紧跟参数值（新版本写 Parameters，老版本是小写 parameters）。
        # 代入的结果只用作样例原句；指纹仍按带 $n 的原句算，免得 NULL 与普通值把同一条语句拆成两种
        if (have && match($0, /DETAIL:  [Pp]arameters: /)) { params(substr($0, RSTART + RLENGTH)); bound = bindp(curtext()); flush(); next }
        flush()
        next
    }
    END { flush() }'
}

records > "$TMP"
cat "$TMP.bad" >> "$TMP"

# 跳过的记录按原因汇总：「总数 TAB 管理命令 1 条、只有头没有语句 2 条」
awk -F '\t' '
    $1 == "S" { c[$2]++; t++ }
    END {
        if (!t) exit
        split("管理命令 只有头没有语句 语句为空 日志记录读不全", ord, " ")
        for (i = 1; i <= 4; i++) if (c[ord[i]]) s = s (s == "" ? "" : "、") ord[i] " " c[ord[i]] " 条"
        printf "%d\t%s\n", t, s
    }' "$TMP" > "$TMP.skip"
skipn=0; skipwhy=""
if [ -s "$TMP.skip" ]; then skipn="$(cut -f1 "$TMP.skip")"; skipwhy="$(cut -f2 "$TMP.skip")"; fi
n="$(grep -c '^R' "$TMP" | tr -d ' ')"
if [ "$n" -eq 0 ]; then
    echo "pdlc-slowlog: 按 ${FORMAT} 格式没有识别出任何慢查询条目${skipwhy:+（跳过 ${skipn} 条：${skipwhy}）}" >&2
    exit 1
fi

# 按指纹聚合：次数（parse / bind 不计，只有它们时按行数）、总耗时、最大耗时、扫描行数之和；
# 第一列是原始精度的总耗时（毫秒），排序用，输出时再切掉
awk -F '\t' '
    $1 == "R" { k = $4
      if (!(k in all) || $2 > m[k]) { m[k] = $2; s[k] = $5 }
      all[k]++; c[k] += $6; t[k] += $2; tr[k] += $7; lk[k] += $8; to[k] += $9
      if ($3 != "-") { r[k] += $3; rc[k]++ } }
    END { for (k in all) { q = c[k] ? c[k] : all[k]
          printf "%.6f\t%d\t%.3f\t%.1f\t%.1f\t%s\t%s\t%s\t%d\t%.6f\t%d\n", t[k], q, t[k] / 1000, t[k] / q, m[k], (rc[k] ? sprintf("%d", r[k] / rc[k]) : "—"), k, s[k], tr[k], lk[k], to[k] } }
' "$TMP" | sort -t "$(printf '\t')" -k1,1nr -k2,2nr > "$TMP.agg"
uniq_n="$(grep -c . "$TMP.agg" | tr -d ' ')"
truncn="$(awk -F '\t' '$9 > 0 { n++ } END { print n + 0 }' "$TMP.agg")"

if [ -n "$SAMPLE" ]; then
    if [ "$SAMPLE" -gt "$uniq_n" ]; then
        echo "pdlc-slowlog: 没有第 ${SAMPLE} 名，只有 ${uniq_n} 种语句" >&2
        exit 1
    fi
    [ "$skipn" -eq 0 ] || echo "pdlc-slowlog: 跳过 ${skipn} 条（${skipwhy}）" >&2
    [ "$(sed -n "${SAMPLE}p" "$TMP.agg" | cut -f 9)" -eq 0 ] || echo "pdlc-slowlog: 这条语句疑似被日志截断（末尾没有分号），原句可能不全" >&2
    sed -n "${SAMPLE}p" "$TMP.agg" | cut -f 8 | tr '\001\002' '\n\t'
    exit 0
fi

echo "慢查询汇总（${FORMAT} 格式）：共 ${n} 条，归并为 ${uniq_n} 种语句，按总耗时取前 ${TOP}${skipwhy:+；跳过 ${skipn} 条（${skipwhy}）}"
echo ""
echo "| 排名 | 次数 | 总耗时 s | 平均 ms | 最大 ms | 平均扫描行数 | 指纹 |"
echo "|---:|---:|---:|---:|---:|---:|---|"
head -n "$TOP" "$TMP.agg" | awk -F '\t' '{
    fp = $7; gsub(/\|/, "\\|", fp)
    if (length(fp) > 160) fp = substr(fp, 1, 157) "…"
    printf "| %d | %s | %s | %s | %s | %s | `%s` |\n", NR, $2, $3, $4, $5, $6, fp
}'
if [ "$truncn" -gt 0 ]; then
    echo ""
    echo "- 疑似被截断：排名 $(awk -F '\t' '$9 > 0 { printf "%s%d", (s ? "、" : ""), NR; s = 1 }' "$TMP.agg") 的语句在日志末尾没写完（没有以分号结束），指纹和原句可能不全"
fi
# 前 N 名里耗时大半花在等锁上的（Lock_time 占总耗时一半以上）：慢的不是语句，是被别的事务挡住了。
# v1.7.38 后真跑 MySQL 8.4 时，慢日志第 2 名就是三次 5 秒的等锁超时，按慢查询去 EXPLAIN 只会白忙
lockrows="$(head -n "$TOP" "$TMP.agg" | awk -F '\t' '$1 > 0 && $10 / $1 >= 0.5 {
    printf "%s排名 %d（等锁占 %d%%%s）", (s ? "、" : ""), NR, $10 / $1 * 100 + 0.5, ($11 > 0 ? "，其中 " $11 " 次等锁超时 1205" : ""); s = 1 }')"
# 等锁不占大头、但有过等锁超时的：偶发被挡，单独提一句，不说成「主要在等锁」
torows="$(head -n "$TOP" "$TMP.agg" | awk -F '\t' '$11 > 0 && !($1 > 0 && $10 / $1 >= 0.5) {
    printf "%s排名 %d（%d 次）", (s ? "、" : ""), NR, $11; s = 1 }')"
if [ -n "$lockrows" ]; then
    echo ""
    echo "- 主要在等锁：${lockrows}。时间花在等别的事务放锁上，不是语句本身慢，EXPLAIN 看不出问题。查是谁挡住了：出问题时取 SHOW ENGINE INNODB STATUS\\G 交给 pdlc-locks.sh，或在库上查 sys.innodb_lock_waits"
fi
if [ -n "$torows" ]; then
    echo ""
    echo "- 有过等锁超时（1205）：${torows}。等锁不占这条语句的大头，是偶尔被别的事务挡住；超时的那几次同样要查是谁持锁"
fi
# v1.7.26 真机实测：排行查询（FROM 里的子查询先聚合）实际读几十万行，慢日志的 Rows_examined 只记了几百
if [ "$FORMAT" = mysql ]; then
    echo ""
    echo "- 平均扫描行数取自 Rows_examined：MySQL 不计派生表（FROM 里的子查询）和内部临时表读的行，带子查询、GROUP BY 的语句实际读的可能多得多——别拿它给语句排除嫌疑，以总耗时为准，可疑的用 EXPLAIN ANALYZE 核实"
fi
