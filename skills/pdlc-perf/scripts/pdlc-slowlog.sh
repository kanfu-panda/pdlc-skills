#!/usr/bin/env bash
# pdlc-slowlog.sh —— 汇总慢查询日志：把 SQL 归一成指纹，按总耗时排出 Top N（只读，不连数据库）
#
# 用法：bash pdlc-slowlog.sh [--top N | --sample K] [--format auto|mysql|pg] <日志文件>...
#
#   mysql  MySQL / MariaDB 慢查询日志（slow_query_log）：「# Query_time: … Rows_examined: …」后跟语句
#   pg     PostgreSQL 服务日志（log_min_duration_statement）：「duration: 123.4 ms  statement: …」
#   auto   按内容判断（默认）
#   --sample K  不出表，只输出第 K 名里耗时最长那一次的原句（以分号结尾），拿去库上跑 EXPLAIN。
#               PostgreSQL 扩展协议的 $1 换成紧跟其后的「DETAIL:  Parameters:」里的值（日志里没有就原样留着）。
#               原句带真实参数值，可能含个人信息：只用来跑 EXPLAIN，不要贴进报告。
#
# 指纹：去掉注释（/*+ 提示 */ 与 /*! */ 保留），单引号字符串、数字、$1 这类参数换成 ?，IN (…) 列表折成 (?+)，
# 批量 VALUES 只留第一组，空白合并、转小写——
# 同一条语句换了参数算同一行。只读给定的文件，不连库、不执行任何 SQL。
#
# 输出（stdout）：Markdown 表，按总耗时降序。列：排名 / 次数 / 总耗时 s / 平均 ms / 最大 ms / 平均扫描行数 / 指纹。
# 「平均扫描行数」只有 MySQL 日志有（Rows_examined），PostgreSQL 写 —。
#
# 退出码：0 已输出 · 1 没识别出任何慢查询条目（格式不对或日志为空），或 --sample 超出语句种数 · 2 参数错误或文件读不了。
# 兼容 macOS 自带的 bash 3.2 与 BSD awk（只用 POSIX awk）。
set -u

TOP=10
SAMPLE=""
FORMAT=auto
FILES=""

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

if [ "$FORMAT" = auto ]; then
    first="$(printf '%s\n' "$FILES" | sed -n '2p')"
    if grep -q '^# Query_time:' "$first" 2>/dev/null; then FORMAT=mysql
    elif grep -qE 'duration: [0-9.]+ ms +(statement|execute [^:]*):' "$first" 2>/dev/null; then FORMAT=pg
    else
        echo "pdlc-slowlog: 认不出 ${first} 的格式（不像 MySQL 慢日志，也不像 PostgreSQL 的 duration 日志）；可用 --format 指定" >&2
        exit 1
    fi
fi

# 每条慢查询输出一行：耗时毫秒 \t 扫描行数（无则 -） \t 指纹 \t 原句（空白合并，PostgreSQL 参数已代入）
records() {
    printf '%s\n' "$FILES" | sed '/^$/d' | while IFS= read -r f; do cat "$f"; echo; done | awk -v fmt="$FORMAT" '
    # 去掉 /* … */ 块注释（Hibernate 的前置注释、sqlcommenter 每次不同的 traceparent）；
    # /*+ 优化器提示 */ 和 /*! 版本注释 */ 会影响执行，保留
    function nocomments(s,    out, i, j, c) {
        out = ""
        while ((i = index(s, "/*")) > 0) {
            j = index(substr(s, i + 2), "*/")
            if (j == 0) break
            c = substr(s, i + 2, 1)
            if (c == "+" || c == "!") out = out substr(s, 1, i + j + 2)
            else out = out substr(s, 1, i - 1) " "
            s = substr(s, i + j + 3)
        }
        return out s
    }
    # 去掉一行里的 -- 行注释（在拼成一条语句之前逐行处理）；-- 前面单引号成对才算，免得删掉字符串里的 --。
    # MySQL 要求 -- 后跟空白才是注释（5--1 是减负数），PostgreSQL 不要求
    function noline(l,    p, q, pre, t, nx) {
        p = index(l, "--")
        while (p > 0) {
            pre = substr(l, 1, p - 1); t = pre; q = gsub(/\047/, "", t)
            nx = substr(l, p + 2, 1)
            if (q % 2 == 0 && (fmt == "pg" || nx == "" || nx == " " || nx == "\t")) return pre
            t = index(substr(l, p + 2), "--")
            if (t == 0) break
            p = p + 1 + t
        }
        return l
    }
    function norm(s,    out, head, tail) {
        s = nocomments(s)
        gsub(/[\r\n\t]+/, " ", s)
        gsub(/\047([^\047\\]|\\.|\047\047)*\047/, "?", s)  # 单引号字符串（含反斜杠转义与 SQL 标准的两个单引号转义）
        gsub(/\$[0-9]+/, "?", s)                           # PostgreSQL 参数 $1
        out = ""
        s = " " s
        while (match(s, /[^A-Za-z0-9_][-]?[0-9]+(\.[0-9]+)?/)) {   # 独立的数字（不碰 t1 这类标识符）
            out = out substr(s, 1, RSTART) "?"
            s = substr(s, RSTART + RLENGTH)
        }
        s = out s
        s = tolower(s)
        gsub(/ +/, " ", s)
        gsub(/ in \( *\?( *, *\?)* *\)/, " in (?+)", s)     # IN (?, ?, ?) → in (?+)，个数不同算同一条；函数参数不动
        if (match(s, / values *\(/)) {                     # 批量插入 VALUES (…), (…) 只留第一组，行数不同算同一条
            head = substr(s, 1, RSTART + RLENGTH - 1); tail = substr(s, RSTART + RLENGTH)
            while (sub(/\) *, *\([^()]*\)/, ")", tail)) ;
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
    function flush(    raw) {
        if (have && sql != "") {
            raw = (bound != "") ? bound : sql; gsub(/[\r\n\t ]+/, " ", raw); sub(/^ /, "", raw); sub(/[ ;]+$/, "", raw)
            printf "%s\t%s\t%s\t%s;\n", ms, rows, norm(sql), raw
        }
        have = 0; sql = ""; bound = ""
    }
    fmt == "mysql" {
        if ($0 ~ /^# Query_time:/) {
            flush()
            have = 1; ms = 0; rows = "-"
            for (i = 1; i <= NF; i++) {
                if ($i == "Query_time:") ms = $(i + 1) * 1000
                if ($i == "Rows_examined:") rows = $(i + 1)
            }
            next
        }
        # 头部还没读到语句时的其它注释行（MariaDB 在 Query_time 后还有 Rows_affected / Full_scan / explain 等行）照常跳过
        if ($0 ~ /^# / && have && sql == "") next
        if ($0 ~ /^# / || $0 ~ /^(\/[^ ]*mysqld|Tcp port|Time +Id)/) { flush(); next }
        if (!have) next
        if ($0 ~ /^(SET timestamp=|use [^ ]+;$)/) next
        sql = sql " " noline($0)
        next
    }
    fmt == "pg" {
        if (match($0, /duration: [0-9.]+ ms +(statement|execute [^:]*): /)) {
            # 先取出位置再 flush：flush 里的 norm() 也调用 match()，会覆盖 RSTART / RLENGTH
            d = substr($0, RSTART, RLENGTH); rest = substr($0, RSTART + RLENGTH)
            flush()
            sub(/^duration: /, "", d); sub(/ ms.*/, "", d)
            have = 1; ms = d + 0; rows = "-"
            sql = noline(rest)
            next
        }
        if (have && $0 ~ /^[\t]/) { sql = sql " " noline($0); next }   # 多行语句的续行以 tab 开头
        # 扩展协议的 execute 后紧跟参数值（新版本写 Parameters，老版本是小写 parameters）。
        # 代入的结果只用作样例原句；指纹仍按带 $n 的原句算，免得 NULL 与普通值把同一条语句拆成两种
        if (have && match($0, /DETAIL:  [Pp]arameters: /)) { params(substr($0, RSTART + RLENGTH)); bound = bindp(sql); flush(); next }
        flush()
        next
    }
    END { flush() }'
}

TMP="$(mktemp "${TMPDIR:-/tmp}/pdlc-slowlog.XXXXXX")" || die "无法创建临时文件"
trap 'rm -f "$TMP"' EXIT
records > "$TMP"
n="$(grep -c . "$TMP" | tr -d ' ')"
if [ "$n" -eq 0 ]; then
    echo "pdlc-slowlog: 按 ${FORMAT} 格式没有识别出任何慢查询条目" >&2
    exit 1
fi

# 按指纹聚合：次数、总耗时、最大耗时、扫描行数之和
awk -F '\t' '
    { if (!($3 in c) || $1 > m[$3]) { m[$3] = $1; s[$3] = $4 }
      c[$3]++; t[$3] += $1
      if ($2 != "-") { r[$3] += $2; rc[$3]++ } }
    END { for (k in c) printf "%d\t%.3f\t%.1f\t%.1f\t%s\t%s\t%s\n", c[k], t[k] / 1000, t[k] / c[k], m[k], (rc[k] ? sprintf("%d", r[k] / rc[k]) : "—"), k, s[k] }
' "$TMP" | sort -t "$(printf '\t')" -k2,2nr -k1,1nr > "$TMP.agg"
uniq_n="$(grep -c . "$TMP.agg" | tr -d ' ')"

if [ -n "$SAMPLE" ]; then
    if [ "$SAMPLE" -gt "$uniq_n" ]; then
        echo "pdlc-slowlog: 没有第 ${SAMPLE} 名，只有 ${uniq_n} 种语句" >&2
        rm -f "$TMP.agg"; exit 1
    fi
    sed -n "${SAMPLE}p" "$TMP.agg" | cut -f 7
    rm -f "$TMP.agg"; exit 0
fi

echo "慢查询汇总（${FORMAT} 格式）：共 ${n} 条，归并为 ${uniq_n} 种语句，按总耗时取前 ${TOP}"
echo ""
echo "| 排名 | 次数 | 总耗时 s | 平均 ms | 最大 ms | 平均扫描行数 | 指纹 |"
echo "|---:|---:|---:|---:|---:|---:|---|"
head -n "$TOP" "$TMP.agg" | awk -F '\t' '{
    fp = $6; gsub(/\|/, "\\|", fp)
    if (length(fp) > 160) fp = substr(fp, 1, 157) "…"
    printf "| %d | %s | %s | %s | %s | %s | `%s` |\n", NR, $1, $2, $3, $4, $5, fp
}'
rm -f "$TMP.agg"
# v1.7.26 真机实测：排行查询（FROM 里的子查询先聚合）实际读几十万行，慢日志的 Rows_examined 只记了几百
if [ "$FORMAT" = mysql ]; then
    echo ""
    echo "- 平均扫描行数取自 Rows_examined：MySQL 不计派生表（FROM 里的子查询）和内部临时表读的行，带子查询、GROUP BY 的语句实际读的可能多得多——别拿它给语句排除嫌疑，以总耗时为准，可疑的用 EXPLAIN ANALYZE 核实"
fi
