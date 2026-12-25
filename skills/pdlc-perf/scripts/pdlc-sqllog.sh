#!/usr/bin/env bash
# pdlc-sqllog.sh —— 读应用自己打的 SQL 日志（ORM 语句日志）：按指纹统计执行次数，找 N+1 和循环逐条写入，取能 EXPLAIN 的原句（只读，不连数据库）
#
# 用法：bash pdlc-sqllog.sh [--min N] [--top N | --sample K] [--format auto|<格式>] <日志文件>...
#
#   格式：mybatis（==> Preparing / ==> Parameters）· hibernate（org.hibernate.SQL、show-sql、参数绑定行）· p6spy
#         django（django.db.backends）· sqlalchemy（echo / sqlalchemy.engine）· gorm（默认 logger）· sqlx（Rust）
#   --min N     同一线程里同一条语句连续执行 N 次及以上、参数各不相同，算嫌疑（默认 5）
#   --top N     表里列前 N 种语句（默认 10）
#   --sample K  不出表，只输出第 K 名语句的一次原句（参数已代回、以分号结尾），拿去库上跑 EXPLAIN。
#               原句带真实参数值，可能含个人信息：只用来跑 EXPLAIN，不要贴进报告。
#
# 「连续」指同一线程里两次执行之间隔着不超过 3 条别的语句——先查列表、再逐行查关联（N+1），或循环里逐条
# insert / update，都是这个样子。线程从日志前缀里取（最后一个方括号里的内容，跳过 INFO 这类级别）；
# 日志没有线程名时整份日志当一个线程，多线程交错会把连续段打断，可能漏报，输出里会注明；交错到语句和参数配不上
# （MyBatis 的语句交错、结果行对不上语句，SQLAlchemy 的参数行对不上语句）时判无法判定。日志没记参数（Hibernate 没开参数绑定、GORM 参数化、
# SQLAlchemy hide_parameters、show-sql、sqlx）按「没记参数」算，不当成参数相同。批量执行（JDBC addBatch、executemany）
# 不算逐条。指纹与 pdlc-slowlog.sh 同一套规则：字符串、数字、参数换成 ?，IN 列表与批量 VALUES 折叠。
#
# 退出码：0 没有嫌疑 · 1 有 N+1 或循环逐条写入的嫌疑 · 3 无法判定（一条语句都没认出来；没有线程名、语句和参数配不准；
#         或没发现嫌疑、但有读不懂的记录）
#         · 2 参数错误、文件读不了、文件格式不一致。--sample 成功退出 0，没有这一名退出 1。
# 兼容 macOS 自带的 bash 3.2 与 BSD awk（只用 POSIX awk）。
set -u
export LC_ALL=C

MIN=5
TOP=10
SAMPLE=""
FORMAT=auto
FILES=""
FORMATS="mybatis hibernate p6spy django sqlalchemy gorm sqlx"

usage() { sed -n '3,12p' "$0" | sed 's/^# \{0,1\}//' >&2; }
die() { echo "pdlc-sqllog: $1" >&2; exit 2; }

while [ $# -gt 0 ]; do
    case "$1" in
        --min) [ $# -ge 2 ] || die "--min 需要一个不小于 2 的整数"; MIN="$2"; shift 2 ;;
        --top) [ $# -ge 2 ] || die "--top 需要一个正整数"; TOP="$2"; shift 2 ;;
        --sample) [ $# -ge 2 ] || die "--sample 需要一个正整数"; SAMPLE="$2"; shift 2 ;;
        --format) [ $# -ge 2 ] || die "--format 需要 auto 或 ${FORMATS}"; FORMAT="$2"; shift 2 ;;
        -h|--help) usage; exit 0 ;;
        -*) usage; die "未知参数：$1" ;;
        *) [ -r "$1" ] || die "读不了文件：$1"; FILES="$FILES
$1"; shift ;;
    esac
done
case "$MIN" in ''|*[!0-9]*|0|1) die "--min 需要一个不小于 2 的整数，收到「${MIN}」" ;; esac
case "$TOP" in ''|*[!0-9]*|0) die "--top 需要一个正整数，收到「${TOP}」" ;; esac
case "$SAMPLE" in ''|*[!0-9]*|0) [ -z "$SAMPLE" ] || die "--sample 需要一个正整数，收到「${SAMPLE}」" ;; esac
case " auto $FORMATS " in *" $FORMAT "*) ;; *) die "--format 只支持 auto / ${FORMATS}，收到「${FORMAT}」" ;; esac
[ -n "$FILES" ] || { usage; die "没有给日志文件"; }

# 判断一个文件是哪种日志：输出匹配上的格式名，空格分隔（可能不止一个）；都不像输出空串
detect() {
    awk '
        { gsub(/\033\[[0-9;]*m/, "") }
        /=+>  ?Preparing: / || /=+> Parameters: / { h["mybatis"] = 1 }
        /(org\.hibernate|o\.h)\.SQL[] \t]*[:-] / || /^Hibernate: / || /binding parameter (\(|\[)[0-9]/ { h["hibernate"] = 1 }
        /(^|[ \t])[0-9]+\|[0-9]+\|(statement|batch|commit|rollback|result|resultset)\|/ { h["p6spy"] = 1 }
        /^\([0-9]+\.[0-9]+\) / || /django\.db\.backends.*\([0-9]+\.[0-9]+\) / { h["django"] = 1 }
        /sqlalchemy\.engine(\.base)?\.Engine[ :]/ { h["sqlalchemy"] = 1 }
        /^\[[0-9.]+ms\] \[rows:[-0-9]+\]/ { h["gorm"] = 1 }
        /db\.statement="/ { h["sqlx"] = 1 }
        END { n = split("mybatis hibernate p6spy django sqlalchemy gorm sqlx", o, " "); for (i = 1; i <= n; i++) if (o[i] in h) printf "%s%s", (s++ ? " " : ""), o[i] }
    ' "$1"
}

TMPD="$(mktemp -d "${TMPDIR:-/tmp}/pdlc-sqllog.XXXXXX")" || die "无法创建临时目录"
trap 'rm -rf "$TMPD"' EXIT
TMP="$TMPD/rows"

# 去掉日志外壳，剩下应用自己打的那一行：BOM、docker compose / kubectl --prefix 的来源前缀（按来源拆开，几个容器交错时各算各的）、
# CRI 前缀（切成几段的长行拼回来）、docker logs -t 的时间、docker json-file，以及一行一条的 JSON 日志（还原成「[线程] 级别 logger - 消息」）
unwrap() {
    local stamp=0
    if ! grep '[^[:space:]]' "$1" | grep -qvE '^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9:.]+(Z|[+-][0-9:]+) '; then stamp=1; fi
    awk -v stamp="$stamp" '
    function hexn(h,    i, v) { v = 0; h = tolower(h); for (i = 1; i <= length(h); i++) v = v * 16 + index("0123456789abcdef", substr(h, i, 1)) - 1; return v }
    function utf8(n) {
        if (n < 128) return sprintf("%c", n)
        if (n < 2048) return sprintf("%c%c", 192 + int(n / 64), 128 + n % 64)
        if (n < 65536) return sprintf("%c%c%c", 224 + int(n / 4096), 128 + int(n / 64) % 64, 128 + n % 64)
        return sprintf("%c%c%c%c", 240 + int(n / 262144), 128 + int(n / 4096) % 64, 128 + int(n / 64) % 64, 128 + n % 64)
    }
    # 进来时 \\\\ 已换成 \001、\\" 换成 \002
    function unesc(v,    o, i, n, m) {
        gsub(/\\n/, "\n", v); gsub(/\\t/, "\t", v); gsub(/\\r/, "", v); gsub(/\\\//, "/", v); gsub(/\\[bf]/, " ", v)
        o = ""
        while (match(v, /\\u[0-9a-fA-F][0-9a-fA-F][0-9a-fA-F][0-9a-fA-F]/)) {
            n = hexn(substr(v, RSTART + 2, 4)); o = o substr(v, 1, RSTART - 1); v = substr(v, RSTART + 6)
            if (n >= 55296 && n < 56320 && v ~ /^\\u[dD][c-fC-F]/) { m = hexn(substr(v, 3, 4)); n = 65536 + (n - 55296) * 1024 + m - 56320; v = substr(v, 7) }
            o = o utf8(n)
        }
        v = o v; gsub(/\002/, "\"", v); gsub(/\001/, "\\", v)
        return v
    }
    function put(src, s,    i, n, a) { n = split(s, a, "\n"); if (n == 0) { a[1] = ""; n = 1 }
        if (!(src in N)) O[++m_] = src; for (i = 1; i <= n; i++) L[src, ++N[src]] = a[i] }
    # 只取最外层、值是字符串的键
    function json(src, s0,    s, q, n, i, k, v, V, d, x) {
        s = s0; gsub(/[\001\002]/, " ", s); gsub(/\\\\/, "\001", s); gsub(/\\"/, "\002", s)
        n = split(s, q, "\""); k = ""; d = 0
        for (i = 1; i <= n; i++) {
            if (i % 2) { x = q[i]; d += gsub(/[{[]/, "", x); x = q[i]; d -= gsub(/[]}]/, "", x); continue }
            if (q[i + 1] ~ /^[ \t]*:/) { k = (d == 1) ? q[i] : ""; continue }
            if (k != "" && q[i - 1] ~ /:[ \t]*$/ && !(k in V)) V[k] = q[i]
            k = ""
        }
        if (("log" in V) && !("message" in V)) {
            v = unesc(V["log"]); sub(/\n$/, "", v)
            if (v ~ /^[ \t]*\{.*\}[ \t]*$/) json(src, v); else put(src, v)
            return
        }
        v = ("message" in V) ? V["message"] : (("msg" in V) ? V["msg"] : "")
        if (v == "") { put(src, s0); return }
        x = ""; if ("thread_name" in V) x = V["thread_name"]; else if ("thread" in V) x = V["thread"]; else if ("threadName" in V) x = V["threadName"]
        k = ""; if ("logger_name" in V) k = V["logger_name"]; else if ("logger" in V) k = V["logger"]; else if ("loggerName" in V) k = V["loggerName"]; else if ("name" in V) k = V["name"]
        x = unesc(x); gsub(/[][]/, "", x)
        put(src, (x == "" ? "" : "[" x "] ") "DEBUG " k (k ~ /^sqlalchemy/ ? " " : (k == "" ? "" : " - ")) unesc(v))
    }
    { sub(/^\357\273\277/, ""); s = $0; src = "" }
    match(s, /^([A-Za-z0-9_.-]+ +\| |\[pod\/[^]]*\] )/) { src = substr(s, 1, RLENGTH); s = substr(s, RLENGTH + 1) }
    s ~ /^[0-9][0-9][0-9][0-9]-[0-9][0-9]-[0-9][0-9]T[^ ]* (stdout|stderr) [FP] / {
        sub(/^[^ ]* /, "", s); u = substr(s, 1, 6); p = substr(s, 8, 1); s = substr(s, 10)
        if (p == "P") { P[src, u] = P[src, u] s; next }
        s = P[src, u] s; P[src, u] = ""
    }
    stamp { sub(/^[^ ]+ /, "", s) }
    { sub(/\r$/, "", s); if (s ~ /^[ \t]*\{.*\}[ \t]*$/ && index(s, "\":")) json(src, s); else put(src, s) }
    END { for (i = 1; i <= m_; i++) { if (i > 1) print "\035"; for (j = 1; j <= N[O[i]]; j++) print L[O[i], j] } }' "$1"
}
# 有没有外壳：来源前缀要出现在语句行上才算（「INFO | 消息」是应用自己的格式）
wrapped() {
    head -c 3 "$1" | grep -q $'^\xef\xbb\xbf' && return 0
    grep -qE '^[[:space:]]*\{.*":|^[0-9]{4}-[0-9]{2}-[0-9]{2}T[^ ]* (stdout|stderr) [FP] |^\[pod/' "$1" && return 0
    grep -qE '^[A-Za-z0-9_.-]+ +\| .*(Preparing: |Parameters: |hibernate|o\.h\.|\|statement\||django\.db|^\([0-9.]+\) |sqlalchemy\.engine|\] \[rows:|db\.statement=)' "$1" && ! grep -qE '^(TRACE|DEBUG|INFO|WARN|WARNING|ERROR) +\| ' "$1" && return 0
    ! grep '[^[:space:]]' "$1" | grep -qvE '^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9:.]+(Z|[+-][0-9:]+) '
}

USE=""
SEEN=""
fno=0
while IFS= read -r f; do
    [ -n "$f" ] || continue
    grep -q '[^[:space:]]' "$f" 2>/dev/null || { echo "pdlc-sqllog: 跳过空文件 ${f}" >&2; continue; }
    fno=$((fno + 1)); u="$f"
    if wrapped "$f"; then u="$TMPD/f$fno"; unwrap "$f" > "$u" || die "读不了文件：$f"; fi
    if [ "$FORMAT" = auto ]; then
        k="$(detect "$u")"
        case "$k" in
            "") echo "pdlc-sqllog: 认不出 ${f} 是哪种 SQL 日志（${FORMATS} 都不像）；可用 --format 指定" >&2; exit 3 ;;
            *" "*) die "${f} 里同时有 ${k} 的日志行，同一次执行可能被记了两遍：用 --format 指定按哪种读" ;;
        esac
        case " $SEEN " in *" $k "*) ;; *) SEEN="$SEEN $k" ;; esac
        [ "$(printf '%s' "$SEEN" | wc -w | tr -d ' ')" -le 1 ] || die "文件格式不一致（${SEEN# }）：不同格式的日志请分开汇总"
    fi
    USE="$USE
$u"
done <<EOF
$FILES
EOF
if [ -z "$USE" ]; then
    echo "pdlc-sqllog: 给的日志文件都是空的，无法判定" >&2
    exit 3
fi
FILES="$USE"
[ "$FORMAT" = auto ] && FORMAT="${SEEN# }"

# 解析：每种日志各一段，见各段注释
read -r -d '' PARSE_AWK <<'AWK'
# 读日志，每次执行输出一行（字段用 tab 分隔）：
#   R  线程  耗时毫秒（无则 -）  参数键（区分参数是否相同；日志里没有参数时为 -）  语句（? 占位或已内联）  代回参数的原句（拿不到为空）  是否批量（1 = addBatch / executemany）
#   S  读不懂而跳过的原因
#   X  语句和参数配不准的原因（日志没有线程名、多线程交错）：整份结果不可信，判无法判定
# 语句与原句里的换行写成 \001、tab 写成 \002。
    BEGIN {
        SQ = "\047"; DQ = "\042"; BT = "`"; BS = "\\"
        NUMV = "^-?[0-9]+([.][0-9]+)?([eE][-+]?[0-9]+)?$|^(true|false|TRUE|FALSE)$"    # 数字或布尔：原样代回，不加引号
        MBEND = "(^|, )null$|\\([A-Za-z_$][A-Za-z0-9_.$]*(\\[\\])?\\)$"
        lv["TRACE"] = lv["DEBUG"] = lv["INFO"] = lv["WARN"] = lv["WARNING"] = lv["ERROR"] = lv["FATAL"] = lv["CRITICAL"] = 1
    }
    /^\036[01]$/ { hboth = substr($0, 2) + 0; hshn = hlgn = 0; next }
    { gsub(/\033\[[0-9;]*m/, ""); sub(/\r$/, "") }     # 去掉颜色码（GORM 默认、tracing）和 Windows 行尾
    $0 == "\035" {                                     # 文件分隔：先收尾上一个文件，状态不带到下一个文件
        mbwait(); for (k in mpend) mbflush(k, mbb[k])
        for (k in hpend) hbflush(k)
        # 两路都开着时每次执行各记一条；show-sql 明显多出来，说明有一段时间只开了 show-sql，那一段没算进来
        if (hboth && hshn > hlgn + 1) printf "S\tshow-sql 比 org.hibernate.SQL 多，多出的没算\n"
        hshn = hlgn = 0; hbv = 0; fileno_++
        printf "F\n"
        gmflush(); hcont = ""; for (k in sap) saflush(k, "-", "n", 0); sacont = 0
        if (djpend) printf "S\tDjango 语句没写完\n"; djpend = 0
        for (k in mcur) delete mcur[k]
        for (k in mfresh) delete mfresh[k]
        for (k in mnp) delete mnp[k]
        for (k in mever) delete mever[k]
        gblank = 0
        next
    }
    # 像一条新日志记录的开头（日期、时刻、key=value、JSON、级别、syslog、Java 堆栈）：多行语句的续行遇到它就结束，
    # 免得把应用自己的日志拼进语句
    function logline(s) {
        if (sqlkw(s)) return 0                          # 「AND ERROR IS NULL」不是 ERROR 级别的日志
        return s ~ /^\[?[0-9][0-9][0-9][0-9][-\/][0-9][0-9][-\/][0-9][0-9]/ || s ~ /^\[?[0-9][0-9]:[0-9][0-9]:[0-9][0-9]/ ||
            s ~ /^(time|ts|level|msg|t)=/ || s ~ /^\{"/ || s ~ /^\[?(TRACE|DEBUG|INFO|WARN|WARNING|ERROR|FATAL|CRITICAL)[] :\t]/ ||
            s ~ /^(\[[^]]*\][ \t]*)+(TRACE|DEBUG|INFO|WARN|WARNING|ERROR|FATAL|CRITICAL)[ :\t]/ ||
            s ~ /^[^ \t]+[ \t]+(TRACE|DEBUG|INFO|WARN|WARNING|ERROR|FATAL|CRITICAL)[ :\t]/ ||
            s ~ /^[A-Z][a-z][a-z] [ 0-9][0-9] [0-9][0-9]:/ || s ~ /^[ \t]+at [A-Za-z_$][A-Za-z0-9_$.]*\(/ ||
            s ~ /^[ \t]*\.\.\. [0-9]+ (more|common frames omitted)/ || s ~ /^Caused by: / || s ~ /^Hibernate: / ||
            s ~ /^[a-z][A-Za-z0-9_]*([.][A-Za-z0-9_$]+)+(Exception|Error)(: |$)/
    }
    # 像 SQL 的续行：有缩进，或以 SQL 关键字 / 括号 / 逗号开头（GORM 用它区分多行语句和紧跟着打出来的程序输出）
    function sqllike(s) { return s ~ /^[ \t]/ || s ~ /^[(),;]/ || s ~ /^--/ || sqlkw(s) }
    function sqlkw(s,    u) {
        u = toupper(substr(s, 1, 24))
        return u ~ /^(SELECT|FROM|WHERE|AND|OR|JOIN|LEFT|RIGHT|INNER|OUTER|FULL|CROSS|NATURAL|ON|GROUP|ORDER|HAVING|LIMIT|OFFSET|FETCH|UNION|INTERSECT|EXCEPT|VALUES|SET|RETURNING|INSERT|UPDATE|DELETE|MERGE|REPLACE|WITH|AS|CASE|WHEN|THEN|ELSE|END|IN|NOT|EXISTS|INTO|USING|FOR|WINDOW|PARTITION|BY|ASC|DESC|NULLS|LATERAL|DISTINCT)([ \t(;,]|$)/
    }
    # ESCAPE \047\\\047（PostgreSQL、Oracle、SQL Server 的写法）：反斜杠在这里不是转义，按转义读会把后半句吞进字符串
    function esclit(a, i,    j) {
        if (a[i] != SQ || a[i + 1] != BS || a[i + 2] != SQ || a[i + 3] == SQ) return 0
        j = i - 1; while (a[j] == " " || a[j] == "\n") j--
        return tolower(a[j - 5] a[j - 4] a[j - 3] a[j - 2] a[j - 1] a[j]) == "escape"
    }
    # MyBatis、p6spy 打日志时把语句压成一行：-- 和 # 注释在哪里结束看不出来，后面很可能还有条件。
    # 换成 \003 / \004（指纹里不当注释、后面的内容照留），并记下 CMT：这条不给原句
    function unnl(s,    i, c, q, L, a) {
        CMT = 0
        if (!index(s, "--") && !index(s, "#")) return s
        L = split(s, a, ""); q = ""; pbeg()
        for (i = 1; i <= L; i++) {
            c = a[i]
            if (q != "") { pe(c); if (c == BS && q != BT) { pe(a[i + 1]); i++ } else if (c == q) q = ""; continue }
            if (esclit(a, i)) { pe(c a[i + 1] a[i + 2]); i += 2; continue }
            if (c == SQ || c == DQ || c == BT) { q = c; pe(c); continue }
            if (c == "/" && a[i + 1] == "*") { while (i <= L && !(a[i] == "*" && a[i + 1] == "/" )) { pe(a[i]); i++ } pe("*/"); i++; continue }
            if (c == "-" && a[i + 1] == "-") { pe("\003"); i++; CMT = 1; continue }
            if (c == "#" && a[i + 1] !~ /[>-]/) { pe("\004"); CMT = 1; continue }
            pe(c)
        }
        return pend()
    }
    # 占位符个数：引号外的 ? 与 $1 这类
    function phcount(s,    i, c, q, k, L, a) {
        L = split(s, a, ""); k = 0; q = ""
        for (i = 1; i <= L; i++) {
            c = a[i]
            if (q != "") { if (c == BS && q != BT) i++; else if (c == q) q = ""; continue }
            if (esclit(a, i)) { i += 2; continue }
            if (c == SQ || c == DQ || c == BT) { q = c; continue }
            if (c == "?" || (c == "$" && a[i + 1] ~ /[0-9]/)) k++
        }
        return k
    }
    # 拼长串：先攒小段、再树形拼接，避免逐字拼接 MB 级语句的二次方复杂度
    function pbeg() { pon = 0; pob = "" }
    function pe(x) { pob = pob x; if (length(pob) >= 64) { pop[++pon] = pob; pob = "" } }
    function pend(    i, j, m, t, cnt) {
        if (pob != "") pop[++pon] = pob
        cnt = pon; if (cnt == 0) return ""
        while (cnt > 1) {
            m = 0
            for (i = 1; i <= cnt; i += 32) { t = ""; for (j = i; j < i + 32 && j <= cnt; j++) t = t pop[j]; ptm[++m] = t }
            for (i = 1; i <= m; i++) pop[i] = ptm[i]
            cnt = m
        }
        return pop[1]
    }
    function enc(s) { gsub(/\t/, "\002", s); gsub(/\r?\n/, "\001", s); return s }
    function trim(s) { sub(/^[ \t\r\n]+/, "", s); sub(/[ \t\r\n]+$/, "", s); return s }
    function out(st, ms, pk, tpl, bd, bat) {
        tpl = trim(tpl); if (tpl == "") { printf "S\t语句为空\n"; return }
        printf "R\t%s\t%s\t%s\t%s\t%s\t%d\n", st, ms, enc(pk), enc(tpl), enc(trim(bd)), bat
    }
    # 线程：前缀里最后一个方括号的内容（去空白；跳过空的、INFO 这类级别、traceId / spanId、键=值）。有长得像线程名的优先用它。
    # 没有就是空串，整份日志当一个线程
    function thread(p,    t, r, c, x) {
        r = ""; t = ""
        while (match(p, /\[[^][]*\]/)) {
            c = trim(substr(p, RSTART + 1, RLENGTH - 2))
            p = substr(p, RSTART + RLENGTH)
            if (c == "" || (toupper(c) in lv) || c ~ /=/) continue
            if (length(c) >= 16 && c ~ /[0-9]/ && c ~ /^[0-9a-fA-F, :-]+$/) continue
            if (c ~ /,.*[0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f]/) continue       # Sleuth 的 [应用,traceId,spanId]
            x = tolower(c)
            if (x ~ /^(main|mainthread)$|exec-[0-9]+$|thread|worker|pool-|^(nio|bio|apr|xnio|qtp|task|scheduling|reactor|virtual|dummy|grpc|kafka|lettuce|async)-?/) t = c
            r = c
        }
        return (t != "") ? t : r
    }
    # 把语句里引号外的第 i 个 ? 换成 v[i]；个数对不上返回空串。引号里的反斜杠按转义算（与指纹同一套 MySQL 规则）
    function bindq(s, v, n,    i, c, q, k, L, a) {
        L = split(s, a, ""); k = 0; q = ""; pbeg()
        for (i = 1; i <= L; i++) {
            c = a[i]
            if (q != "") { pe(c); if (c == BS && q != BT) { pe(a[i + 1]); i++ } else if (c == q) q = ""; continue }
            if (esclit(a, i)) { pe(c a[i + 1] a[i + 2]); i += 2; continue }
            if (c == SQ || c == DQ || c == BT) { q = c; pe(c); continue }
            if (c == "?") { k++; if (k > n) return ""; pe(v[k]); continue }
            pe(c)
        }
        return (k == n) ? pend() : ""
    }
    function qcount(s,    i, c, q, k, L, a) {
        L = split(s, a, ""); k = 0; q = ""
        for (i = 1; i <= L; i++) {
            c = a[i]
            if (q != "") { if (c == BS && q != BT) i++; else if (c == q) q = ""; continue }
            if (esclit(a, i)) { i += 2; continue }
            if (c == SQ || c == DQ || c == BT) { q = c; continue }
            if (c == "?") k++
        }
        return k
    }
    # 值里有反斜杠时 MySQL 与 PostgreSQL 读法不同，代回去可能变了意思：记下 NB，这条不代回
    function sqlstr(v) { if (index(v, BS)) NB = 1; gsub(SQ, SQ SQ, v); return SQ v SQ }
    # ---------- MyBatis ----------
    # 「Parameters: 1(Long), O'Brien(String), null」：值后紧跟 (类型)，null 没有类型；值本身不转义，所以按「(类型), 」切，
    # 切出的个数要等于 ? 的个数才代回，否则只用来区分参数
    function mbtype(t) { return t ~ /^(Integer|Long|Short|Byte|Double|Float|BigDecimal|BigInteger|AtomicInteger|AtomicLong|Boolean)$/ }
    function mbparse(t,    n, m, i, x, ty, v) {
        n = 0; MSIG = ""
        gsub(/\([A-Za-z_$][A-Za-z0-9_.$]*\), /, "&\004", t)        # 每个「(类型), 」后面切一刀：一次扫描，不反复截串
        m = split(t, mseg, "[\004]")          # 写成正则：BSD awk 按单个字符切时会顺带在换行处切开
        for (i = 1; i <= m; i++) {
            x = mseg[i]
            while (x == "null" || substr(x, 1, 6) == "null, ") { mv[++n] = "NULL"; MSIG = MSIG "*,"; x = substr(x, 7) }
            if (x == "") continue
            if (!match(x, /\([A-Za-z_$][A-Za-z0-9_.$]*\)(, )?$/)) return -1
            v = substr(x, 1, RSTART - 1); ty = substr(x, RSTART + 1); sub(/\).*$/, "", ty)
            mv[++n] = (mbtype(ty) && v ~ NUMV) ? v : sqlstr(v); MSIG = MSIG ty ","
        }
        return n
    }
    function mbflush(k, bat) {
        if (!(k in mpend)) return
        out(mst[k], "-", mpk[k], mtpl[k], mbd[k], bat)
        delete mpend[k]
    }
    # 两组参数类型是否相容（null 记作 *，和什么都相容）
    function sigok(a, b,    x, y, n, m, i) {
        n = split(a, x, ","); m = split(b, y, ","); if (n != m) return 0
        for (i = 1; i <= n; i++) if (x[i] != y[i] && x[i] != "*" && y[i] != "*") return 0
        return 1
    }
    fmt == "mybatis" && match($0, /=+>  ?Preparing: /) {
        pre = substr($0, 1, RSTART - 1); a = substr($0, RSTART, RLENGTH); sql = substr($0, RSTART + RLENGTH)
        d = a; gsub(/[^=]/, "", d); st = thread(pre); k = st SUBSEP length(d)
        mbwait(); mbflush(k, mbb[k])
        # 没有线程名、上一条 Preparing 还没等到参数又来一条：两个线程的语句交错了，后面谁配谁说不准
        if (st == "" && mfresh[k]) printf "X\tMyBatis 的两条语句交错\n"
        mcur[k] = sql; mfresh[k] = 1; mever[k] = 1
        if ((fileno_, k, sql) in mpi) j_ = mpi[fileno_, k, sql]
        else { j_ = ++mnp[k]; mpi[fileno_, k, sql] = j_; mprep[k, j_] = sql; msig[k, j_] = "" }
        mcix[k] = j_
        next
    }
    fmt == "mybatis" && match($0, /=+> Parameters: ?/) {
        pre = substr($0, 1, RSTART - 1); a = substr($0, RSTART, RLENGTH); p = substr($0, RSTART + RLENGTH)
        d = a; gsub(/[^=]/, "", d); st = thread(pre); k = st SUBSEP length(d)
        mbwait()
        sub(/[ \t]+$/, "", p)
        if (p != "" && p !~ MBEND) { mw = 1; mwk = k; mwst = st; mwn = 1; mwl[1] = p; next }     # 值里有换行：读到「(类型)」收尾的那一行为止
        mbparam(k, st, p); next
    }
    fmt == "mybatis" && mw && !/<=+ +(Total|Updates): / {
        if (logline($0) && $0 !~ /^\{"/) mbwait()
        else { mwl[++mwn] = $0; if ($0 ~ MBEND) mbwait(); next }
    }
    function mbwait(    i, t) {
        if (!mw) return
        mw = 0; pbeg(); for (i = 1; i <= mwn; i++) pe((i > 1 ? "\n" : "") mwl[i]); t = pend(); sub(/[ \t]+$/, "", t)
        mbparam(mwk, mwst, t)
    }
    function mbparam(k, st, p,    got, ci, nc, n, tp_, j_, was) {
        # 批量（addBatch）只打一次 Preparing，后面跟着几组 Parameters、之间没有结果行；每次都重新 Preparing 的是逐条执行，
        # 没有结果行只说明日志没采到（按 ==> 过滤过）或执行出错
        was = (k in mpend) && !mfresh[k]
        mbflush(k, was || mbb[k]); mbb[k] = was
        if (!(k in mcur)) { printf "S\t只有参数没有语句\n"; return }
        NB = 0; MSIG = ""; got = (p == "") ? 0 : mbparse(p)
        if (mfresh[k]) ci = mcix[k]
        else if (mnp[k] == 1) ci = 1
        else {
            # REUSE 执行器只在第一次准备语句时打 Preparing：这组参数属于前面哪一条，按占位符个数和参数类型找，找不出唯一的一条就不算
            ci = 0; nc = 0
            for (j_ = 1; j_ <= mnp[k]; j_++)
                if (got >= 0 && qcount(mprep[k, j_]) == got && (msig[k, j_] == "" || sigok(msig[k, j_], MSIG))) { ci = j_; nc++ }
            if (nc != 1) { printf "S\tREUSE 执行器交替执行几条语句，参数分不清属于哪条\n"; mskip[k] = 1; return }
        }
        mfresh[k] = 0
        if (msig[k, ci] == "" && got >= 0) msig[k, ci] = MSIG
        tp_ = mprep[k, ci]; n = qcount(tp_)
        mpend[k] = 1; mst[k] = st; mtpl[k] = unnl(tp_); mpk[k] = p
        mbd[k] = (got == n && !NB && !CMT) ? bindq(tp_, mv, n) : ""
    }
    fmt == "mybatis" && match($0, /<=+ +(Total|Updates): /) {
        if (mw) { a = $0; mbwait(); $0 = a; match($0, /<=+ +(Total|Updates): /) }
        pre = substr($0, 1, RSTART - 1); a = substr($0, RSTART, RLENGTH)
        d = a; gsub(/[^=]/, "", d); st = thread(pre); k = st SUBSEP length(d)
        if (mskip[k]) { delete mskip[k]; next }          # 上面没算的那次执行的结果行
        if (!(k in mpend)) {                             # 结果行前面没有待配的执行
            # 没有线程名、前面又出现过语句：多线程交错的信号，前面的配对（哪组参数属于哪条语句、算不算批量）都可能错了。
            # 日志从中间截取时开头的结果行只是孤儿，跳过
            if (st == "" && mever[k]) printf "X\tMyBatis 的结果行配不上语句\n"
            else printf "S\t结果行前面没有语句\n"
            next
        }
        mbflush(k, 0); next
    }
    # ---------- Hibernate ----------
    # SQL 行：logger 名 org.hibernate.SQL（缩写成 o.h.SQL 也认）后跟 : 或 -；show-sql 是「Hibernate: 」开头，format_sql 时语句在后面缩进的行里。
    # 绑定行：6.x「binding parameter (1:BIGINT) <- [1]」，5.x「binding parameter [1] as [BIGINT] - [1]」
    function hbtype(t) { return toupper(t) ~ /^(BIGINT|INTEGER|INT|SMALLINT|TINYINT|NUMERIC|DECIMAL|DOUBLE|FLOAT|REAL|BOOLEAN|BIT)$/ }
    function hbflush(st,    n, i, bd) {
        if (!(st in hpend)) return
        n = qcount(htpl[st]); bd = ""; ph = index(htpl[st], "?")
        if (hn[st] > 0 && hn[st] == n && !hnb[st]) { for (i = 1; i <= n; i++) hv[i] = hval[st, i]; bd = bindq(htpl[st], hv, n) }
        else if (hn[st] == 0 && !ph && !hnb[st]) bd = htpl[st]
        # 有绑定行就用绑定的值区分参数；没有绑定行、语句里又有 ?（没开参数绑定日志）记 -：「没记参数」，不是「参数都相同」
        pk = (hshow || (hn[st] == 0 && ph)) ? "-" : (hn[st] > 0 ? hpk[st] : htpl[st])
        out(st, "-", pk, htpl[st], (hshow ? "" : bd), hbat[st])
        delete hpend[st]
    }
    function hbstart(st, sql, show) {
        hbflush(st); hbv = 0; hpend[st] = 1; htpl[st] = sql; hn[st] = 0; hpk[st] = ""; hbat[st] = 0; hnb[st] = 0; hshow = show; hcont = st; hcon = 1
    }
    fmt == "hibernate" && match($0, /(org\.hibernate|o\.h)\.SQL[] \t]*[:-] /) {
        pre = substr($0, 1, RSTART - 1); sql = substr($0, RSTART + RLENGTH)     # 先取出来：thread() 里的 match() 会改 RSTART
        hlgn++; hbstart(thread(pre), sql, 0); next
    }
    # show-sql 与 org.hibernate.SQL 同时开着时每次执行记两遍：只认 org.hibernate.SQL 那一路（hboth 由外面按文件内容给）
    fmt == "hibernate" && /^Hibernate: / { if (hboth) { hshn++; hcon = 0; next } hbstart("", substr($0, 12), 1); next }
    fmt == "hibernate" && match($0, /binding parameter (\([0-9]+:[A-Za-z_]+\) <- \[|\[[0-9]+\] as \[[A-Za-z_]+\] - \[)/) {
        hcon = 0
        pre = substr($0, 1, RSTART - 1); b = substr($0, RSTART + 18, RLENGTH - 18); v = substr($0, RSTART + RLENGTH)
        vml = (v !~ /\][ \t\r]*$/); sub(/\][ \t\r]*$/, "", v)      # 值里有换行时这一行没有右括号：值不完整，这条不代回
        st = thread(pre)
        idx = b; gsub(/[^0-9]/, " ", idx); split(idx, ia, " "); ix = ia[1] + 0
        ty = b; sub(/^[^A-Za-z]*[0-9]+[:\]]( as \[)?/, "", ty); sub(/[^A-Za-z_].*$/, "", ty)
        if (!(st in hpend)) { printf "S\t只有参数没有语句\n"; next }
        if (ix <= hn[st] && ix == 1) {                   # 绑定从 1 重新开始、中间没有新语句：同一条语句又加了一批
            t_ = htpl[st]; hbat[st] = 1; hbflush(st); hbstart(st, t_, 0); hbat[st] = 1
        }
        NB = 0; hval[st, ix] = (v == "null") ? "NULL" : ((hbtype(ty) && v ~ NUMV) ? v : sqlstr(v))    # 枚举存成 TINYINT 时值是名字，要加引号
        if (NB || vml || toupper(ty) ~ /BINARY|BLOB|ARRAY|OTHER|STRUCT|VECTOR|OBJECT|SQLXML|JSON/) hnb[st] = 1     # 二进制、数组打出来的是 toString，不是能写进 SQL 的值
        if (ix > hn[st]) hn[st] = ix
        hpk[st] = hpk[st] ix "=" v "\003"
        hbv = 1; hbst = st; hbm = vml
        next
    }
    # 绑定行后面跟着不像日志的行：值里有换行（第一行可能正好以 ] 结尾），这条不代回
    fmt == "hibernate" && hbv {
        if ($0 !~ /^[ \t]*$/ && !logline($0) && (hbst in hpend)) { hnb[hbst] = 1; if (hbm) hpk[hbst] = hpk[hbst] $0 "\003"; next }
        hbv = 0
    }
    # 多行语句：show-sql + format_sql 的续行有缩进；native query 的续行不像一条新日志（见 logline）
    fmt == "hibernate" && hcon {
        if ($0 ~ /^[ \t]*$/) next                       # 空行不拼进语句，也不打断续行
        if (!logline($0) && (!hshow || $0 ~ /^[ \t]/) && (hcont in hpend)) {
            # 顶格、又不像 SQL，而上一行已经是说得通的结尾：多半是程序自己打印的东西。拿不准语句是不是完整，不给原句
            if (!sqllike($0) && toupper(htpl[hcont]) !~ /([,(=<>+*\/|-]|(^|[ \t\n(])(SELECT|DISTINCT|FROM|WHERE|AND|OR|ON|BY|SET|VALUES|IN|AS|JOIN|LIKE|BETWEEN|NOT|INTO|UPDATE|CASE|WHEN|THEN|ELSE|UNION|ALL|WITH))[ \t]*$/) { hnb[hcont] = 1; hcon = 0; next }
            htpl[hcont] = htpl[hcont] "\n" $0; next
        }
        hcon = 0
    }
    # ---------- p6spy ----------
    function p6norm(s) { gsub(/\047[^\047]*\047|-?[0-9.]+|null|NULL|true|false/, "?", s); gsub(/\?+/, "?", s); return s }
    # 默认单行格式：时间|耗时ms|类别|connection N|url|带 ? 的语句|代入参数的语句。语句里也可能有 |，按两半指纹相同来切
    # 走 SLF4J 时前面还有应用自己的日志前缀，线程名从那里取
    fmt == "p6spy" && match($0, /(^|[ \t])[0-9]+\|[0-9]+\|[a-z]+\|/) {
        pre = substr($0, 1, RSTART - 1); $0 = substr($0, RSTART); sub(/^[ \t]/, ""); st = thread(pre)
        n_ = split($0, pf, "|")
        cat_ = pf[3]
        if (cat_ != "statement" && cat_ != "batch") next
        rest = ""; for (i = 6; i <= n_; i++) rest = rest (i > 6 ? "|" : "") pf[i]
        if (n_ == 7) { tp = pf[6]; bd = pf[7] }
        else {
            tp = ""; m_ = n_ - 6
            for (i = 1; i <= m_; i++) {                   # 第 i 个 | 处切开
                l_ = ""; r_ = ""
                for (j = 6; j <= n_; j++) { if (j - 6 < i) l_ = l_ (j > 6 ? "|" : "") pf[j]; else r_ = r_ (j - 6 > i ? "|" : "") pf[j] }
                cl_ = p6norm(l_); cr_ = p6norm(r_)
                if (cl_ == cr_) { tp = l_; bd = r_; break }
            }
            if (tp == "") { printf "S\tp6spy 行切不开\n"; next }
        }
        pk = bd; tp = unnl(tp); if (CMT) bd = ""
        out(st, pf[2], pk, tp, bd, cat_ == "batch")        # 没有线程名；connection N 不能当线程用：P6DataSource 包在连接池外层时每取一次连接换一个编号
        next
    }
    # ---------- GORM ----------
    # 每条：空行、标题行「2026/12/23 19:40:25 文件:行号[ SLOW SQL >= 50ms | 错误]」、内容「[0.048ms] [rows:10] SQL」；参数已内联（字符串用双引号）。
    # 多行 Raw SQL 接在后面的行里，直到空行或下一条
    # 开了 ParameterizedQueries 时语句里是 ?、不带参数：参数键记 -
    function gmflush() { if (gpend) { if (phcount(gsql) > 0) out("", gms, "-", gsql, "", 0); else out("", gms, gsql, gsql, gsql, 0) } gpend = 0 }
    fmt == "gorm" && match($0, /^\[[0-9.]+ms\] \[rows:[-0-9]+\] ?/) {
        gmflush(); gms = substr($0, 2); sub(/ms\].*/, "", gms); gsql = substr($0, RLENGTH + 1); gpend = 1; gblank = 0
        gq1 = quoted(gsql, "", 1); gq2 = quoted(gsql, "", 0); next
    }
    # 续行要像 SQL（缩进、关键字开头）；空行、新日志、不像 SQL 的程序输出都结束这条语句
    # 字符串值里的换行：引号还没闭合，后面的行不管像不像 SQL 都是这条语句的。反斜杠算不算转义两种读法都没闭合才算
    function quoted(s, q, esc,    i, c, L, a) {
        L = split(s, a, "")
        for (i = 1; i <= L; i++) {
            c = a[i]
            if (q != "") { if (esc && c == BS && q != BT) i++; else if (c == q) q = ""; continue }
            if (c == SQ || c == DQ || c == BT) q = c
        }
        return q
    }
    fmt == "gorm" && gpend && gq1 != "" && gq2 != "" {
        if (logline($0)) { printf "S\tGORM 语句里的字符串没有闭合\n"; gpend = 0; next }
        gsql = gsql "\n" $0; gq1 = quoted($0, gq1, 1); gq2 = quoted($0, gq2, 0); next
    }
    fmt == "gorm" && gpend {
        if ($0 ~ /^[ \t\r]*$/) { gmflush(); gblank = 1; next }
        if (!logline($0) && sqllike($0)) { gsql = gsql "\n" $0; gq1 = quoted($0, "", 1); gq2 = quoted($0, "", 0); next }
        gmflush()
    }
    fmt == "gorm" && gblank {
        if ($0 ~ /^[ \t\r]*$/) next
        gblank = 0
        if (!logline($0) && sqllike($0)) { printf "S\tGORM 语句中间有空行，后半段接不上\n"; gorph = 1; next }
    }
    fmt == "gorm" && gorph { if (!logline($0) && sqllike($0)) next; gorph = 0 }
    # ---------- sqlx ----------
    # 一行一条：summary="…"（会截断）db.statement="\n\n完整语句\n"（Rust 转义）… elapsed_secs=…；不记参数
    function rsdec(s,    o, i, c, L, h) {
        o = ""; L = length(s)
        for (i = 1; i <= L; i++) {
            c = substr(s, i, 1)
            if (c != BS) { o = o c; continue }
            c = substr(s, ++i, 1)
            if (c == "n") o = o "\n"; else if (c == "t") o = o "\t"; else if (c == "r") o = o "\r"
            else if (c == "u" && substr(s, i + 1, 1) == "{") { h = index(substr(s, i), "}"); o = o "?"; i += h - 1 }
            else o = o c
        }
        return o
    }
    # 取 key="…" 里的原文（反斜杠转义照留，交给 rsdec 解）；没闭合时 RSOK = 0
    function rsfield(line, key,    p, r, o, i, c, L, a) {
        RSOK = 0; p = index(line, key "=\""); if (!p) return ""
        r = substr(line, p + length(key) + 2); L = split(r, a, ""); pbeg()
        for (i = 1; i <= L; i++) { c = a[i]; if (c == BS) { pe(c a[i + 1]); i++; continue } if (c == DQ) { RSOK = 1; break } pe(c) }
        return pend()
    }
    fmt == "sqlx" && /db\.statement="/ {
        s_ = rsfield($0, "db.statement"); if (!RSOK) { printf "S\tdb.statement 没有闭合\n"; next }
        if (s_ ~ /^([ \t]|\\n)*$/) {                    # 短语句（不超过 4 个词）只记在 summary 里，db.statement 是空的
            s_ = rsfield($0, "summary"); if (!RSOK) { printf "S\tsummary 没有闭合\n"; next }
        }
        ms_ = "-"; if (match($0, /elapsed_secs=[0-9.eE+-]+/)) ms_ = sprintf("%.6f", substr($0, RSTART + 13, RLENGTH - 13) * 1000)
        out("", ms_, "-", rsdec(s_), "", 0)
        next
    }
    # ---------- Python repr（SQLAlchemy 的参数行）----------
    # 认元组 (1, 'x')、字典 {'k': 1}、None / True / False、数字、Decimal('1.5')、datetime.datetime(…) / datetime.date(…)、psycopg 的 Int4(7)；
    # 认不出的就不代回（PE = -1），只用整行文本区分参数
    function pyskip() { while (substr(PS, PP, 1) == " ") PP++ }
    function pystr(    q, c, o) {
        q = substr(PS, PP, 1); PP++; o = ""
        while (PP <= length(PS)) {
            c = substr(PS, PP, 1)
            if (c == BS) { c = substr(PS, PP + 1, 1); if (c == "x" || c == "u" || c == "U" || c == "N") { PE = -1; return "" }
                           o = o (c == "n" ? "\n" : c == "t" ? "\t" : c == "r" ? "\r" : c); PP += 2; continue }
            if (c == q) { PP++; return sqlstr(o) }
            o = o c; PP++
        }
        PE = -1; return ""
    }
    function pyargs(    o, d, c) {                     # 读到配对的右括号，返回括号里的原文
        d = 1; o = ""; PP++
        while (PP <= length(PS) && d > 0) { c = substr(PS, PP, 1); if (c == "(") d++; else if (c == ")") d--; if (d > 0) o = o c; PP++ }
        if (d > 0) PE = -1
        return o
    }
    function pyval(    t, a, n, i, r) {
        pyskip(); t = substr(PS, PP)
        if (t ~ /^['"]/) return pystr()
        if (t ~ /^None/) { PP += 4; return "NULL" }
        if (t ~ /^True/) { PP += 4; return "TRUE" }
        if (t ~ /^False/) { PP += 5; return "FALSE" }
        if (match(t, /^-?[0-9]+(\.[0-9]+)?([eE][-+]?[0-9]+)?/)) { PP += RLENGTH; return substr(t, 1, RLENGTH) }
        if (match(t, /^(Decimal|Int[248]|Float[48]|Numeric)\(/)) {
            PP += RLENGTH - 1; a = pyargs(); gsub(/['" ]/, "", a); if (a !~ /^-?[0-9.eE+-]+$/) PE = -1; return a
        }
        if (match(t, /^datetime\.(datetime|date)\(/)) {
            r = substr(t, 10, RLENGTH - 10); PP += RLENGTH - 1; a = pyargs(); tz = ""
            if (match(a, /, *tzinfo=/)) {                 # 时区：UTC 与固定偏移换成 +08:00 这种写法，别的（ZoneInfo 等）认不出就不代回
                z = substr(a, RSTART + RLENGTH); a = substr(a, 1, RSTART - 1)
                if (z ~ /^(datetime[.])?timezone[.]utc$/) tz = "+00:00"
                else if (z ~ /^(datetime[.])?timezone\((datetime[.])?timedelta\((days=-1, )?seconds=[0-9]+\)\)$/) {
                    sec = z; sub(/.*seconds=/, "", sec); sub(/[^0-9].*$/, "", sec); sec += 0; if (z ~ /days=-1/) sec -= 86400
                    tz = sprintf("%s%02d:%02d", (sec < 0 ? "-" : "+"), int((sec < 0 ? -sec : sec) / 3600), int(((sec < 0 ? -sec : sec) % 3600) / 60))
                } else { PE = -1; return "" }
            }
            n = split(a, x, /, */); for (i = 1; i <= n; i++) if (x[i] !~ /^[0-9]+$/) { PE = -1; return "" }
            if (r == "date") return sprintf("%s%04d-%02d-%02d%s", SQ, x[1], x[2], x[3], SQ)
            return sprintf("%s%04d-%02d-%02d %02d:%02d:%02d%s%s%s", SQ, x[1], x[2], x[3], x[4], x[5], x[6], (n >= 7 ? sprintf(".%06d", x[7]) : ""), tz, SQ)
        }
        PE = -1; return ""
    }
    # 解析参数行，元组存进 pv[1..n]、字典存进 dv[键]；返回 "t" / "d" / ""（认不出）
    function pyparams(s,    c, k, n) {
        PS = s; PP = 1; PE = 0; NB = 0; for (k in pv) delete pv[k]; for (k in dv) delete dv[k]; pn = 0
        pyskip(); c = substr(PS, PP, 1)
        if (c == "(") {
            PP++
            while (1) {
                pyskip(); if (substr(PS, PP, 1) == ")") return "t"
                pv[++pn] = pyval(); if (PE < 0) return ""
                pyskip(); c = substr(PS, PP, 1); PP++
                if (c == ")") return "t"; if (c != ",") return ""
            }
        }
        if (c == "{") {
            PP++
            while (1) {
                pyskip(); if (substr(PS, PP, 1) == "}") return "d"
                if (substr(PS, PP, 1) !~ /['"]/) return ""
                k = pystr(); if (PE < 0) return ""; k = substr(k, 2, length(k) - 2)
                pyskip(); if (substr(PS, PP, 1) != ":") return ""; PP++
                dv[k] = pyval(); if (PE < 0) return ""
                pyskip(); c = substr(PS, PP, 1); PP++
                if (c == "}") return "d"; if (c != ",") return ""
            }
        }
        return ""
    }
    # 占位符 %s 按顺序换成 pv[i]，%(键)s 换成 dv[键]；引号里的不动；个数或键对不上返回空串。
    # format / pyformat 风格（语句里有 %s、%(…)s）的 %% 是转义过的 %，还原成一个
    function bindpy(s, kind,    i, c, q, k, L, key, j, a, pct) {
        L = split(s, a, ""); k = 0; q = ""; pbeg(); pct = (s ~ /%s|%\(/); nd = 0
        for (i = 1; i <= L; i++) {
            c = a[i]
            if (c == "%" && a[i + 1] == "%" && pct) { pe("%"); i++; continue }
            if (q != "") { pe(c); if (c == q) q = ""; continue }
            if (c == SQ || c == DQ) { q = c; pe(c); continue }
            if (c == "%" && a[i + 1] == "s" && kind == "t") { k++; if (k > pn) return ""; pe(pv[k]); i++; continue }
            if (c == "%" && a[i + 1] == "(" && kind == "d") {
                key = ""; j = i + 2; while (j <= L && !(a[j] == ")" && a[j + 1] == "s")) { key = key a[j]; j++ }
                if (j > L || !(key in dv)) return ""
                pe(dv[key]); nd++; i = j + 1; continue
            }
            if (c == "?" && kind == "t") { k++; if (k > pn) return ""; pe(pv[k]); continue }
            pe(c)
        }
        if (kind == "d") { for (key in dv) return nd ? pend() : ""; return pend() }   # 字典有值却一个 %(键)s 都没代（如 :name 风格）：不算代回
        return (k == pn) ? pend() : ""
    }
    # ---------- SQLAlchemy ----------
    # SQL 那行之后的续行没有前缀；同一线程的下一行「[generated in …] / [cached since …] / [raw sql] / [insertmanyvalues …]」带参数。
    # 按线程各等各的参数行。BEGIN (implicit) / COMMIT / ROLLBACK 不是语句，不计；echo="debug" 的 Row / Col 是结果行，跳过
    function saflush(st, pk, kind, bat,    bd, t) {
        if (!(st in sap)) return
        t = satpl[st]; bd = ""
        if (t ~ / characters truncated \.\.\. /) bd = ""
        else if (kind == "t" || kind == "d") bd = bindpy(t, kind)
        else if (kind == "n" && t !~ /[?]|%s|%\(/) bd = t
        out(st, "-", pk, t, bd, bat); delete sap[st]
    }
    fmt == "sqlalchemy" && match($0, /sqlalchemy\.engine(\.base)?\.Engine[ :]/) {
        pre = substr($0, 1, RSTART + RLENGTH - 1); m = substr($0, RSTART + RLENGTH)
        while (match(m, /^\[[^]]*\] /) && m !~ /^\[(generated in|cached since|caching disabled|raw sql|insertmanyvalues|no key|dialect)/) { pre = pre substr(m, 1, RLENGTH); m = substr(m, RLENGTH + 1) }
        st = thread(pre); sacont = 0
        if (m ~ /^(Row|Col) [(\[]/) next
        if (match(m, /^\[(generated in|cached since|caching disabled|raw sql|insertmanyvalues|no key|dialect)[^]]*\] /)) {
            hd = substr(m, 1, RLENGTH); p = substr(m, RLENGTH + 1)
            if (!(st in sap)) { printf "%s\t只有参数没有语句\n", (st == "" ? "X" : "S"); next }
            hid = (p ~ /^\[SQL parameters hidden/)          # hide_parameters=True：没记参数
            bat = (hd ~ /insertmanyvalues/ || (!hid && p ~ /^\[/)) ? 1 : 0
            # 长参数只显示首尾（characters truncated）、参数组太多只显示几组：显示出来的部分分不出参数是否相同，参数键记 -
            trn = (p ~ /characters truncated|bound parameter sets|parameters truncated/)
            kind = (hid || trn || p ~ /^\[/) ? "" : pyparams(p)    # executemany 的列表、截断的参数不代回
            if (NB) kind = ""
            saflush(st, ((hid || trn) ? "-" : p), kind, bat); next
        }
        if (st in sap) {                                 # 上一条语句没等到参数行
            if (st == "") printf "X\t语句后面没有参数行\n"
            saflush(st, "-", "n", 0)
        }
        if (m ~ /^BEGIN \(implicit[;)]/ || m ~ /^(COMMIT|ROLLBACK)([ \t]*$| using DBAPI )/) next      # 含 AUTOCOMMIT 模式的写法
        sap[st] = 1; satpl[st] = m; salast = st; sacont = 1; next
    }
    fmt == "sqlalchemy" && sacont {
        if (logline($0)) sacont = 0
        else if (salast in sap) { satpl[salast] = satpl[salast] "\n" $0; next }
    }
    # ---------- Django ----------
    # 「(0.001) SQL; args=(…); alias=default」：参数已内联进 SQL（args 是同一份值的第二次展示，不再代回）；
    # 多行 SQL 时「; args=」在最后一行。Django 3.x 没有 alias。executemany 的 args 是列表，SQL 里是 %s
    function djflush(    t, a, bat) {
        if (!djpend) return
        t = djbuf; a = ""
        n_ = split(t, seg, "; args=")                   # 取最后一个「; args=」
        a = seg[n_]; t = substr(t, 1, length(t) - length(a) - 7)
        bat = (a ~ /^\[\(/) ? 1 : 0
        out(djst, djms, t, t, (bat ? "" : t), bat); djpend = 0
    }
    fmt == "django" && (match($0, /^\([0-9]+\.[0-9]+\) /) || (index($0, "django.db.backends") && match($0, /django\.db\.backends.*\([0-9]+\.[0-9]+\) /))) {
        djflush()
        pre = substr($0, 1, RSTART + RLENGTH - 1); rest = substr($0, RSTART + RLENGTH)
        d = pre; sub(/\) $/, "", d); sub(/.*\(/, "", d)
        sub(/\([0-9]+\.[0-9]+\) $/, "", pre)
        djst = thread(pre); djms = sprintf("%.3f", d * 1000); djbuf = rest; djpend = 1
        if (rest ~ /; args=/) djflush()
        next
    }
    fmt == "django" && djpend {
        djbuf = djbuf "\n" $0
        if ($0 ~ /; args=/) djflush()
        next
    }
    END { mbwait(); for (k in mpend) mbflush(k, mbb[k]); for (k in hpend) hbflush(k); gmflush(); for (k in sap) saflush(k, "-", "n", 0) }
AWK

read -r -d '' AGG_AWK <<'AWK'
# 按指纹聚合。输入是上面的 R / S 行；输出：
#   A  次数  指纹  参数组数（-=日志没记参数）  最长连续段  该段参数组数  该段所在线程  总耗时ms（-=没有）  样例原句  样例语句  批量次数  嫌疑（1=逐条执行 2=同一参数反复执行 0=无）
#   M  执行次数  跳过条数  跳过原因  线程数  是否有线程名  配不准的条数  配不准的原因
    BEGIN {
        FS = "\t"
        for (i = 1; i < 128; i++) asc[sprintf("%c", i)] = 1
        w_ = "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ_"
        for (i = 1; i <= length(w_); i++) idst[substr(w_, i, 1)] = 1
        for (i = 0; i <= 9; i++) dig[i ""] = 1
        SQ = "\047"; DQ = "\042"; BT = "`"; BS = "\\"
        fmt = "mysql"     # 应用日志不写是哪种库：逐条语句判断（见 dqscan），默认按 MySQL 的引号规则（双引号是字符串）
        GAP = 3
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
    # 双引号是标识符（PostgreSQL、SQLite、Oracle 等）还是字符串（MySQL 默认）？逐条语句看，因为一份日志里可能有几个库。
    # mode 1：找证据，返回 1 / 0。挨着 . 或后面紧跟 ( 的，跟在 join / into / update / table 这类词或查询的 from 后面的双引号，只能是标识符
    #         （trim(… from "x")、extract(… from "x") 的 from 不算：那一层括号里没有 select / delete / update）。
    #         里面有反斜杠转义引号的是 MySQL 字符串，不算证据。没加引号的表、只有列名带双引号时找不到证据，按字符串算。
    # mode 2：已知是标识符时，把值位置上（比较符、like、between 后面，in (…) / values (…) 里）不挨着 . 的双引号换成 ?，返回改写后的语句。
    #         SQLite 认不出的双引号标识符会当字符串，GORM 的 SQLite 日志也用双引号代回参数：不换的话每个值各算一种语句，会漏报。
    #         函数参数、拼接里的双引号两种都可能，按标识符算。
    function dqscan(s, mode,    i, j, k, c, w, d, tok, prev, esc, isval) {
        delete ch; delete op; on = 0; ob = ""; nn = split(s, ch, "")
        d = 0; dsel[0] = dval[0] = dvs[0] = dbt[0] = 0; tok = prev = ""; i = 1
        while (i <= nn) {
            c = ch[i]; j = i
            if (c == " " || c == "\t" || c == "\n" || c == "\r") { if (mode == 2) emit(c); i++; continue }
            if (c == "-" && ch[i + 1] == "-" && (mode == 2 || ch[i + 2] !~ /[^ \t\r\n]/)) { while (j < nn && ch[j + 1] != "\n") j++ }
            else if (c == "/" && ch[i + 1] == "*") { j = i + 2; while (j < nn && !(ch[j] == "*" && ch[j + 1] == "/")) j++; j++ }
            else if (c == DQ) {
                j = strend(i, DQ, 0)
                if (mode == 1) {
                    k = strend(i, DQ, 1)
                    if (k == j && (ch[i - 1] == "." || ch[j + 1] == "." || ch[j + 1] == "(" || tok ~ /^(join|into|update|table|index|view|truncate|analyze|only|exists|using|savepoint)$/ ||
                        (tok == "from" && dsel[d] && prev != "distinct"))) return 1
                    j = k
                } else if (ch[i - 1] != "." && ch[j + 1] != "." && ch[j + 1] != "(") {
                    isval = dval[d] || tok ~ /^([=<>~]|like|ilike|between|andb|regexp|rlike|glob|match)$/
                    if (isval) { emit("?"); prev = tok; tok = "?"; i = j + 1; continue }
                }
                prev = tok; tok = DQ
            }
            else if (c == SQ) {
                esc = (mode == 1) || (tok == "e" && (ch[i - 1] == "e" || ch[i - 1] == "E"))
                j = (tok == "escape" && ch[i + 1] == BS && ch[i + 2] == SQ && ch[i + 3] != SQ) ? i + 2 : strend(i, SQ, esc); prev = tok; tok = SQ
            }
            else if (c == BT) { j = strend(i, BT, 0); prev = tok; tok = BT }
            else if (isid(c)) {
                w = ""; while (isid(ch[j])) { if (j - i < 16) w = w ch[j]; j++ }      # 只为认关键字，取前 16 个字符就够；0x 长串逐字拼会是二次方
                j--; w = tolower(w)
                if (w == "select" || w == "delete" || w == "update") { dsel[d] = 1; dval[d] = 0 }
                else if (w == "values") dvs[d] = 1
                else if (w == "between") dbt[d] = 1
                else if (w == "and" && dbt[d]) { dbt[d] = 0; w = "andb" }
                else if (w == "on" || w == "returning") dvs[d] = 0
                prev = tok; tok = w
            }
            else {
                if (c == "(") {
                    k = dval[d] || tok == "in" || tok == "values" || (dvs[d] && tok == ",")
                    d++; dval[d] = k; dsel[d] = dvs[d] = dbt[d] = 0
                } else if (c == ")" && d > 0) d--
                prev = tok; tok = c
            }
            if (mode == 2) for (k = i; k <= j && k <= nn; k++) emit(ch[k])
            i = j + 1
        }
        if (mode == 1) return 0
        if (ob != "") op[++on] = ob
        return joinall(op, on)
    }
    # 语句的指纹：先定这条语句的双引号是什么，再归一
    function sqlfp(s) {
        fmt = "mysql"
        if (index(s, DQ) && dqscan(s, 1)) { s = dqscan(s, 2); fmt = "pg" }
        return fp(s)
    }
    function closeb(k, f) {
        if (!(k in blen)) return
        # 参数各不相同的段优先：后面有一段更长、但参数都相同的，不能把它盖掉
        cl = (blen[k] >= MIN && (bno[k] || bpd[k] >= 2)) ? 1 : 0
        if (cl > maxc[f] || (cl == maxc[f] && (blen[k] > maxb[f] || (blen[k] == maxb[f] && bpd[k] > maxbp[f])))) { maxc[f] = cl; maxb[f] = blen[k]; maxbp[f] = bpd[k]; maxbst[f] = bst[k] }
        delete blen[k]; delete bno[k]
    }
    # 换文件（或换容器）：线程同名也不是同一个线程，连续段不跨过去
    $1 == "F" { for (k in blen) { split(k, a_, SUBSEP); closeb(k, a_[2]) } next }
    $1 == "S" { skip[$2]++; nskip++; next }
    $1 == "X" { amb[$2]++; namb++; next }
    $1 == "R" {
        st = $2; ms = $3; pk = $4; tpl = $5; bd = $6; bat = $7
        sql = tpl; gsub(/\001/, "\n", sql); gsub(/\002/, "\t", sql)
        f = sqlfp(sql)
        if (f == "") { skip["语句为空"]++; nskip++; next }
        if (f ~ /^(begin|commit|rollback|start transaction)( (work|transaction))?$/ || f ~ /^(savepoint|release savepoint|rollback to) /) next    # 事务控制不算语句
        n++
        if (!(f in cnt)) nf++
        cnt[f]++
        if (st != "") { hasth = 1 }
        if (!(st in seenst)) { seenst[st] = 1; nst++ }
        if (ms != "-") { tms[f] += ms; hasms[f] = 1 }
        if (pk == "-") pku[f] = 1
        else if (!((f, pk) in pseen)) { pseen[f, pk] = 1; pdist[f]++ }
        if (bd != "" && !(f in samp)) samp[f] = bd
        if (!(f in tsamp)) tsamp[f] = tpl
        if (bat) { nbat[f]++; next }                 # 批量执行不算逐条
        # 连续段：同一线程里，两次执行之间隔着不超过 GAP 条别的语句
        idx[st]++; i = idx[st]; k = st SUBSEP f
        if ((k in blen) && i - last[k] <= GAP + 1) {
            blen[k]++; if (pk == "-") bno[k] = 1
            if (pk != "-" && !((k, bid[k], pk) in bp)) { bp[k, bid[k], pk] = 1; bpd[k]++ }
        } else {
            closeb(k, f); bid[k]++; blen[k] = 1; bst[k] = st; if (pk == "-") bno[k] = 1
            bpd[k] = (pk == "-") ? 0 : 1; if (pk != "-") bp[k, bid[k], pk] = 1
        }
        last[k] = i
    }
    END {
        for (k in blen) { split(k, a_, SUBSEP); closeb(k, a_[2]) }
        for (f in cnt) {
            s = 0
            if (maxb[f] >= MIN) s = maxc[f] ? 1 : 2
            printf "A\t%d\t%s\t%s\t%d\t%s\t%s\t%s\t%s\t%s\t%d\t%d\n", cnt[f], f, (pku[f] ? "-" : pdist[f]), maxb[f], (pku[f] ? "-" : maxbp[f]), maxbst[f], (hasms[f] ? sprintf("%.3f", tms[f]) : "-"), samp[f], tsamp[f], nbat[f], s
        }
        why = ""
        for (r in skip) why = why (why == "" ? "" : "、") r " " skip[r] " 条"
        aw = ""
        for (r in amb) aw = aw (aw == "" ? "" : "、") r " " amb[r] " 处"
        printf "M\t%d\t%d\t%s\t%d\t%d\t%d\t%s\n", n, nskip, why, nst, hasth, namb, aw
    }
AWK

# show-sql 与 org.hibernate.SQL 同时开着（同一次执行记两遍）：只认 org.hibernate.SQL。逐个文件判断，写在 \036 开头的行里交给解析
printf '%s\n' "$FILES" | sed '/^$/d' | while IFS= read -r f; do
    if [ "$FORMAT" = hibernate ]; then
        awk '/^Hibernate: / { s = 1 } /(org\.hibernate|o\.h)\.SQL[] \t]*[:-] / { o = 1 } END { printf "\036%d\n", (s && o) }' "$f"
    fi
    cat "$f"; echo; printf '\035\n'
done | awk -v fmt="$FORMAT" "$PARSE_AWK" > "$TMP"
awk -v MIN="$MIN" "$AGG_AWK" "$TMP" > "$TMP.agg"

meta="$(grep '^M' "$TMP.agg")"
n="$(printf '%s' "$meta" | cut -f2)"; skipn="$(printf '%s' "$meta" | cut -f3)"; skipwhy="$(printf '%s' "$meta" | cut -f4)"
hasth="$(printf '%s' "$meta" | cut -f6)"
ambn="$(printf '%s' "$meta" | cut -f7)"; ambwhy="$(printf '%s' "$meta" | cut -f8)"
if [ "${ambn:-0}" -gt 0 ]; then
    # 没有线程名、又有多线程交错：哪组参数属于哪条语句、算不算批量都可能配错，次数和原句都不可信，不出结果
    msg="日志里没有线程名，又有多条语句交错执行（${ambwhy}）：语句和参数可能配错，次数也不可信。在日志格式里加上线程名（logback / log4j2 的 %thread、Python logging 的 %(threadName)s）后重新采一次"
    if [ -n "$SAMPLE" ]; then echo "pdlc-sqllog: ${msg}" >&2; else echo "结论：无法判定——${msg}"; fi
    exit 3
fi
if [ "${n:-0}" -eq 0 ]; then
    echo "pdlc-sqllog: 按 ${FORMAT} 格式没有认出任何一次语句执行${skipwhy:+（跳过 ${skipn} 条：${skipwhy}）}，无法判定" >&2
    exit 3
fi
# 按次数降序、总耗时降序排；第一列是排名用的次数
grep '^A' "$TMP.agg" | cut -f2- | awk -F '\t' '{ t = ($6 == "-") ? 0 : $6; printf "%s\t%.6f\t%s\n", $1, t, $0 }' \
    | sort -t "$(printf '\t')" -k1,1nr -k2,2nr | cut -f3- > "$TMP"
uniq_n="$(grep -c . "$TMP" | tr -d ' ')"
# 列：1 次数 2 指纹 3 参数组数 4 最长连续 5 该段参数组数 6 线程 7 总耗时 8 样例原句 9 样例语句 10 批量次数 11 嫌疑

if [ -n "$SAMPLE" ]; then
    if [ "$SAMPLE" -gt "$uniq_n" ]; then
        echo "pdlc-sqllog: 没有第 ${SAMPLE} 名，只有 ${uniq_n} 种语句" >&2
        exit 1
    fi
    row="$(sed -n "${SAMPLE}p" "$TMP")"
    s="$(printf '%s' "$row" | cut -f8)"
    if [ -z "$s" ]; then
        s="$(printf '%s' "$row" | cut -f9)"
        case "$s" in
            *" characters truncated ... "*) echo "pdlc-sqllog: 这条语句在日志里就被截断了（SQLAlchemy 会截断长语句），没法还原成完整原句：到代码里找到这条语句再 EXPLAIN" >&2 ;;
            *$'\003'*|*$'\004'*) echo "pdlc-sqllog: 语句里有 -- 或 # 注释，而日志把它压成了一行，注释到哪里结束看不出来：下面这句不能直接跑，到代码里找原句再 EXPLAIN" >&2 ;;
            *) echo "pdlc-sqllog: 这条语句的参数没记在日志里（或认不出），下面是带占位符的原句：把 ? / %s 换成真实值再 EXPLAIN" >&2 ;;
        esac
    fi
    case "$s" in *\\*) echo "pdlc-sqllog: 原句里有反斜杠：MySQL 当转义符、PostgreSQL 当普通字符，日志不一定转义过，跑 EXPLAIN 前先核对" >&2 ;; esac
    printf '%s' "$s" | tr '\001\002' '\n\t' | sed -e $'s/\003/--/g' -e $'s/\004/#/g' | sed -e '$s/[[:space:];]*$//'
    echo ";"
    exit 0
fi

echo "SQL 日志汇总（${FORMAT} 格式）：共 ${n} 次执行，归并为 ${uniq_n} 种语句，按次数取前 ${TOP}${skipwhy:+；跳过 ${skipn} 条（${skipwhy}）}"
[ "$hasth" = 1 ] || echo "（日志里没有线程名：整份日志按一个线程看，多线程交错时连续段会被打断，可能漏报）"
echo ""
echo "| 排名 | 次数 | 参数组数 | 最长连续 | 总耗时 ms | 指纹 |"
echo "|---:|---:|---:|---:|---:|---|"
# shellcheck disable=SC2016  # awk 程序，不展开
# 指纹里有反引号时用两个反引号包；截断不切开汉字（按字节算长度，\200～\277 是一个字的后半截）
FP_AWK='
    function cutfp(s, n) { if (length(s) <= n) return s; n -= 3; while (n > 0 && substr(s, n + 1, 1) >= "\200" && substr(s, n + 1, 1) < "\300") n--; return substr(s, 1, n) "…" }
    function tickfp(s, n) { gsub(/\|/, "\\|", s); s = cutfp(s, n); return index(s, "`") ? "`` " s " ``" : "`" s "`" }
'
head -n "$TOP" "$TMP" | awk -F '\t' "$FP_AWK"'{
    fp = tickfp($2, 160)
    printf "| %d | %s | %s | %s | %s | %s |\n", NR, $1, ($3 == "-" ? "—" : $3), $4, ($7 == "-" ? "—" : $7), fp
}'
notes="$(awk -F '\t' -v MIN="$MIN" "$FP_AWK"'
    function where(t) { return (t == "") ? "" : "在线程 " t " 里" }
    $11 == 1 {
        par = ($5 == "-") ? "日志没记参数" : "参数 " $5 " 组"
        if ($2 ~ /^(select|with|show)/)
            printf "- ⚠️ N+1 嫌疑：排名 %d %s连续执行了 %d 次，%s（%s）。先查列表、再逐行查关联就是这个样子：改成一次批量取（IN (…) / JOIN / ORM 预加载），并补 SQL 条数断言测试\n", NR, where($6), $4, par, tickfp($2, 100)
        else
            printf "- ⚠️ 循环逐条写入：排名 %d %s连续执行了 %d 次，%s（%s）。改成批量写（JDBC batch、多行 VALUES、executemany）\n", NR, where($6), $4, par, tickfp($2, 100)
        sus++
    }
    $11 == 2 { printf "- 提示：排名 %d %s用同一组参数连续执行了 %d 次——同一份数据反复读写，看这次请求里能不能复用结果\n", NR, where($6), $4 }
    $10 > 0 { printf "- 批量执行：排名 %d 有 %d 次是批量（addBatch / executemany），不算逐条\n", NR, $10 }
    END { printf "#%d\n", sus + 0 }
' "$TMP")"
sus="$(printf '%s\n' "$notes" | sed -n 's/^#//p')"
notes="$(printf '%s\n' "$notes" | grep -v '^#')"
if [ -n "$notes" ]; then echo ""; printf '%s\n' "$notes"; fi
echo ""
if [ "$sus" -gt 0 ]; then
    echo "结论：${sus} 处嫌疑（同一线程里连续执行 ${MIN} 次及以上）"
    exit 1
fi
if [ "${skipn:-0}" -gt 0 ]; then
    echo "结论：无法判定——没发现嫌疑，但有 ${skipn} 条读不懂（${skipwhy}），可能正好漏在那里"
    exit 3
fi
echo "结论：没有发现 N+1 或循环逐条写入的嫌疑（同一线程里连续执行 ${MIN} 次及以上才算）"
exit 0
