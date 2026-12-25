#!/usr/bin/env bash
# pdlc-topsql.sh —— 拿不到慢日志时，从数据库自带的语句统计里找最费时间的 SQL，出 Markdown 摘要（只读，不连数据库）
#
# 用法：bash pdlc-topsql.sh --sql mysql|pg                              打印要在库上执行的只读查询
#       bash pdlc-topsql.sh [--top N] [--before <较早的导出>] <导出文件>   按总耗时排出 Top N
#       bash pdlc-topsql.sh --explain K <导出文件>                      打印第 K 名拿去做 EXPLAIN 的语句
#
#   导出：bash pdlc-topsql.sh --sql mysql > q.sql && mysql -N -B -r <连接参数> <库名> < q.sql > top.json
#         bash pdlc-topsql.sh --sql pg    > q.sql && psql -XAtq <连接参数> -d <库名> -f q.sql > top.json
#         支持 MySQL 5.7+、MariaDB 10.5+（要开 performance_schema）、PostgreSQL 12+（要装 pg_stat_statements）
#   统计里的语句已去掉参数值；例外是 MySQL 的预编译语句，写死在代码里的常量会留在导出文件里（摘要里换成 ?）
#   --before  统计是从启动（或上次清零）累计到现在的。隔一段时间导两次，只看这段时间里的：查「现在慢在哪」、对比优化前后都用它
#
# 退出码：0 已输出 · 2 参数错误、文件读不了或缺 jq
#         3 无法判定：导出不完整、统计没开、账号看不到语句、有相当一部分耗时对不上语句（表仍会列出，但排名不全）——不是「没有慢 SQL」
# 兼容 macOS 自带的 bash 3.2；jq 1.6 起。
set -u

TOP=10
SQL=""
BEFORE=""
EXPLAIN=""
FILE=""

usage() { sed -n '4,17p' "$0" | sed 's/^# \{0,1\}//' >&2; }
die() { echo "pdlc-topsql: $1" >&2; exit 2; }

while [ $# -gt 0 ]; do
    case "$1" in
        --sql) [ $# -ge 2 ] || die "--sql 需要 mysql 或 pg"; SQL="$2"; shift 2 ;;
        --top) [ $# -ge 2 ] || die "--top 需要一个正整数"; TOP="$2"; shift 2 ;;
        --explain) [ $# -ge 2 ] || die "--explain 需要一个正整数"; EXPLAIN="$2"; shift 2 ;;
        --before) [ $# -ge 2 ] || die "--before 需要一个文件"; BEFORE="$2"; shift 2 ;;
        -h|--help) usage; exit 0 ;;
        -*) usage; die "未知参数：$1" ;;
        *) [ -z "$FILE" ] || die "一次只看一个实例的导出：主库和从库各导一份、分开看；两次导出对比用 --before"; FILE="$1"; shift ;;
    esac
done
case "$TOP" in ''|*[!0-9]*|0*|???????*) die "--top 需要一个正整数，收到「${TOP}」" ;; esac
case "$EXPLAIN" in '') ;; *[!0-9]*|0*|???????*) die "--explain 需要一个正整数，收到「${EXPLAIN}」" ;; esac

# 开头两句只改本次会话：客户端字符集不对时中文会变成 ?；my.cnf 开了 safe-updates 时结果只给前 1000 行。
# 行数先数好放在开头：收到的比它少，就是被截断了。
# 服务端预编译的语句（Go 驱动默认、JDBC 开 useServerPrepStmts）不进按语句汇总的表：总耗时只在 statement/com/Execute 里，
# 语句内容在 prepared_statements_instances 里（用 SQL 写的 PREPARE / EXECUTE 不算：它们在按语句汇总的表里已经有一行），连接一关就没了（MariaDB 那张表还不计数）。两样都导出来，才知道有多少耗时对不上语句
mysql_sql() {
    cat <<'SQLEOF'
SET NAMES utf8mb4;
SET SESSION sql_select_limit=18446744073709551615, sql_big_selects=1;
SELECT JSON_OBJECT('t','meta','engine',IF(VERSION() LIKE '%MariaDB%','mariadb','mysql'),'version',VERSION(),'db',DATABASE(),'now',UNIX_TIMESTAMP(),
 'enabled',IF(@@performance_schema=1
  AND (SELECT COUNT(*) FROM performance_schema.setup_consumers WHERE NAME IN ('global_instrumentation','thread_instrumentation','statements_digest') AND ENABLED='YES')=3
  AND NOT EXISTS(SELECT 1 FROM performance_schema.setup_instruments WHERE (NAME IN ('statement/sql/select','statement/sql/insert','statement/sql/insert_select','statement/sql/update','statement/sql/update_multi','statement/sql/delete','statement/sql/delete_multi','statement/sql/replace','statement/sql/call_procedure','statement/com/Execute')) AND (ENABLED<>'YES' OR TIMED<>'YES'))
  AND EXISTS(SELECT 1 FROM performance_schema.setup_actors WHERE `HOST`='%' AND `USER`='%' AND ENABLED='YES')
  AND NOT EXISTS(SELECT 1 FROM performance_schema.setup_actors WHERE ENABLED<>'YES'),1,0),
 'uptime',(SELECT VARIABLE_VALUE FROM /*!50700 performance_schema.global_status */ /*M! information_schema.GLOBAL_STATUS */ WHERE VARIABLE_NAME='Uptime'),
 'ansi',IF(FIND_IN_SET('ANSI_QUOTES',@@GLOBAL.sql_mode),1,0),
 'since',(SELECT UNIX_TIMESTAMP(MIN(FIRST_SEEN)) FROM performance_schema.events_statements_summary_by_digest),
 'all_ms',(SELECT SUM(SUM_TIMER_WAIT)/1e9 FROM performance_schema.events_statements_summary_by_digest),
 'over_ms',(SELECT SUM(SUM_TIMER_WAIT)/1e9 FROM performance_schema.events_statements_summary_by_digest WHERE DIGEST IS NULL),
 'nodb_ms',(SELECT SUM(SUM_TIMER_WAIT)/1e9 FROM performance_schema.events_statements_summary_by_digest WHERE DIGEST IS NOT NULL AND SCHEMA_NAME IS NULL),
 'ev_ms',(SELECT SUM(SUM_TIMER_WAIT)/1e9 FROM performance_schema.events_statements_summary_global_by_event_name WHERE EVENT_NAME LIKE 'statement/sql/%'),
 'ps_ms',(SELECT SUM(SUM_TIMER_WAIT)/1e9 FROM performance_schema.events_statements_summary_global_by_event_name WHERE EVENT_NAME='statement/com/Execute'),
 'n',(SELECT COUNT(*) FROM performance_schema.events_statements_summary_by_digest WHERE DIGEST IS NOT NULL AND SCHEMA_NAME NOT IN ('mysql','sys','information_schema','performance_schema') AND (DATABASE() IS NULL OR SCHEMA_NAME=DATABASE()))) AS pdlc_topsql;
SELECT JSON_OBJECT('t','sql','id',DIGEST,'first',UNIX_TIMESTAMP(FIRST_SEEN),'schema',SCHEMA_NAME,'text',DIGEST_TEXT,'calls',COUNT_STAR,'ms',SUM_TIMER_WAIT/1e9,'max',MAX_TIMER_WAIT/1e9,'lock',SUM_LOCK_TIME/1e9,
 'scan',SUM_ROWS_EXAMINED,'sent',SUM_ROWS_SENT,'aff',SUM_ROWS_AFFECTED,'noidx',SUM_NO_INDEX_USED,'tmpdisk',SUM_CREATED_TMP_DISK_TABLES) AS pdlc_topsql
FROM performance_schema.events_statements_summary_by_digest
WHERE DIGEST IS NOT NULL AND SCHEMA_NAME NOT IN ('mysql','sys','information_schema','performance_schema') AND (DATABASE() IS NULL OR SCHEMA_NAME=DATABASE());
SELECT JSON_OBJECT('t','ps','id',CONCAT(p.OWNER_THREAD_ID,':',p.STATEMENT_ID,':',p.OBJECT_INSTANCE_BEGIN),'schema',h.PROCESSLIST_DB,'text',p.SQL_TEXT,'calls',p.COUNT_EXECUTE,'ms',p.SUM_TIMER_EXECUTE/1e9,'max',p.MAX_TIMER_EXECUTE/1e9,'lock',p.SUM_LOCK_TIME/1e9,
 'scan',p.SUM_ROWS_EXAMINED,'sent',p.SUM_ROWS_SENT,'aff',p.SUM_ROWS_AFFECTED,'noidx',p.SUM_NO_INDEX_USED,'tmpdisk',p.SUM_CREATED_TMP_DISK_TABLES) AS pdlc_topsql
FROM performance_schema.prepared_statements_instances p LEFT JOIN performance_schema.threads h ON h.THREAD_ID=p.OWNER_THREAD_ID WHERE p.COUNT_EXECUTE>0 AND COALESCE(p.STATEMENT_NAME,'')='';
SELECT JSON_OBJECT('t','end') AS pdlc_topsql;
SQLEOF
}
# 列名各版本不同（12 是 total_time，13 起是 total_exec_time；清零时间 14 起才有）：转成 JSON 再取，少了哪一列都不报错。
# 只有增删改查导出原文。别的语句（建用户、改密码、SELECT INTO……）统计里可能带明文，只导出它是哪类；CALL、EXECUTE、COPY 加上对象名
pg_sql() {
    cat <<'SQLEOF'
SET standard_conforming_strings = on;
SELECT json_build_object('t','meta','engine','pg','version',current_setting('server_version'),'db',current_database(),'now',floor(extract(epoch FROM now()))::bigint,'replica',pg_is_in_recovery(),
  'ext',(SELECT extversion FROM pg_extension WHERE extname='pg_stat_statements'),'max',current_setting('pg_stat_statements.max',true),'track',current_setting('pg_stat_statements.track',true),
  'info',CASE WHEN to_regclass('pg_stat_statements_info') IS NOT NULL THEN query_to_xml('SELECT floor(extract(epoch FROM stats_reset))::bigint AS since, dealloc FROM pg_stat_statements_info',false,false,'')::text END) AS pdlc_topsql;
SELECT json_build_object('t','count','n',count(*)) AS pdlc_topsql FROM pg_stat_statements s JOIN pg_database d ON d.oid=s.dbid WHERE d.datname=current_database();
SELECT json_build_object('t','sql','id',j->>'queryid','user',j->>'userid','top',j->'toplevel','first',j->>'stats_since',
  'text',CASE WHEN q IS NULL OR q LIKE '<%>' THEN q
    WHEN b ~* '^\(*\s*(select|with|insert|update|delete|merge|values|table)\M' AND NOT (b ~* '\minto\M' AND b !~* '\m(insert|merge)\s+into\M') THEN q END,
  'cmd',upper(COALESCE(substring(b from '^(?:[Cc][Aa][Ll][Ll]|[Ee][Xx][Ee][Cc][Uu][Tt][Ee]|[Cc][Oo][Pp][Yy])\s+[\w."]+'),CASE WHEN b ~* '^\(*\s*(select|with|table)\M' THEN 'SELECT INTO' END,substring(b from '^[A-Za-z]+'),'?')),
  'calls',(j->>'calls')::bigint,'ms',COALESCE(j->>'total_exec_time',j->>'total_time')::float8,'max',COALESCE(j->>'max_exec_time',j->>'max_time')::float8,'min',COALESCE(j->>'min_exec_time',j->>'min_time')::float8,
  'sent',(j->>'rows')::bigint,'blk',(j->>'shared_blks_hit')::bigint+(j->>'shared_blks_read')::bigint,'tmpdisk',(j->>'temp_blks_written')::bigint) AS pdlc_topsql
FROM (SELECT to_jsonb(s) j, s.query q, regexp_replace(s.query,'^(\s|/[*]([^*]|[*]+[^*/])*[*]+/|--[^\n]*(\n|$))+','') b FROM pg_stat_statements s JOIN pg_database d ON d.oid=s.dbid WHERE d.datname=current_database()) x;
SELECT json_build_object('t','end') AS pdlc_topsql;
SQLEOF
}

if [ -n "$SQL" ]; then
    [ -z "$FILE$BEFORE$EXPLAIN" ] || die "--sql 只打印查询，不接别的参数"
    case "$SQL" in
        mysql|mariadb) mysql_sql ;;
        pg|postgres|postgresql) pg_sql ;;
        *) die "--sql 只支持 mysql 或 pg，收到「${SQL}」" ;;
    esac
    exit 0
fi

[ -n "$FILE" ] || { usage; die "没有给导出文件"; }
[ -z "$EXPLAIN" ] || [ -z "$BEFORE" ] || die "--explain 和 --before 不能一起用"
command -v jq >/dev/null 2>&1 || die "需要 jq"
jq -en '[limit(1; 1, 2)] == [1] and ("a" | ascii_downcase) == "a" and ("a1" | gsub("[0-9]"; "?")) == "a?"' >/dev/null 2>&1 || die "jq 版本太旧，需要 1.6 或更高"
for f in "$FILE" ${BEFORE:+"$BEFORE"}; do [ -f "$f" ] && [ -r "$f" ] || die "读不了文件：$f"; done

TMP="$(mktemp -d "${TMPDIR:-/tmp}/pdlc-topsql.XXXXXX")" || die "无法创建临时目录"
trap 'rm -rf "$TMP"' EXIT
giveup() { printf '无法判定：%s\n' "$1"; exit 3; }

cat > "$TMP/load.jq" <<'JQEOF'
# 一份导出 → {meta…, problem, raw: [每条统计一行]}。归并放在相减之后做（report.jq）
def num: if type == "number" then . elif type == "string" then (tonumber? // null) else null end;
. as $r
| ($r | map(select(.t == "bad"))) as $bad
| ($r | map(select(.t == "meta"))) as $ms
| ($ms[0] // {}) as $m
| ($r | map(select(.t == "sql"))) as $sql
| ($r | map(select(.t == "ps"))) as $ps
| (($r | map(select(.t == "count")) | .[0].n) // $m.n | num) as $n
| ($m.engine == "pg") as $pg
| (if ($bad | length) > 0 then
     (if any($bad[]; .line | test("pg_stat_statements")) then "查不了 pg_stat_statements：\($bad[0].line)" else "有认不出的行：\($bad[0].line)（要用 mysql -N -B -r 或 psql -XAtq 导出）" end)
   elif ($ms | length) != 1 then "开头的版本信息有 \($ms | length) 份（应当正好 1 份；一次只看一个实例）"
   elif ($m.engine | IN("mysql", "mariadb", "pg") | not) then "认不出数据库类型"
   elif $pg and $m.max == null then "pg_stat_statements 没有加载：在 shared_preload_libraries 里加上它、重启，再在这个库里执行 CREATE EXTENSION pg_stat_statements（云数据库在控制台的参数和插件里开）"
   elif $pg and $m.ext == null then "这个库没有装 pg_stat_statements：执行 CREATE EXTENSION pg_stat_statements 后重新导出（它从加载时就在记，装上就能看到）"
   elif $pg and $m.track == "none" then "pg_stat_statements.track 是 none，没有在记语句"
   elif ($pg | not) and ($m.enabled | num) != 1 then "语句统计没打开，或 setup_consumers / setup_instruments / setup_actors 关掉了一部分（要开 performance_schema；MariaDB 默认是关的，要改配置并重启）"
   elif any($r[]; .t == "end") | not then "没有导完整（查询中途报错或断开；PostgreSQL 还可能是扩展装在 search_path 以外的 schema）"
   elif $n == null or ($sql | length) < $n then "应有 \($n // "?") 种语句，只收到 \($sql | length) 种：结果被截断了（客户端开了 safe-updates / select_limit），或统计正好在淘汰旧语句，重新导一次"
   elif any($sql[], $ps[]; (.calls | num) == null or (.ms | num) == null) then "有语句缺次数或耗时"
   else null end) as $problem
| if $problem then {problem: $problem} else
    {engine: $m.engine, version: $m.version, db: $m.db, now: ($m.now | num), track: $m.track, replica: $m.replica, ansi: ($m.ansi == 1),
     boot: (if ($m.uptime | num) then ($m.now | num) - ($m.uptime | num) else null end),
     since: (if $pg then ((($m.info // "") | capture("<since>(?<x>[0-9]+)</since>").x | num) // null) else ($m.since | num) end),
     dealloc: (if $pg then ((($m.info // "") | capture("<dealloc>(?<x>[0-9]+)</dealloc>").x | num) // null) else null end),
     over: ($m.over_ms | num // 0), nodb: (if $m.db then ($m.nodb_ms | num // 0) else 0 end), all: ($m.all_ms | num // 0), ev: ($m.ev_ms | num // 0), ps: ($m.ps_ms | num // 0),
     raw: [$sql[], $ps[] | {t, schema: (.schema // ""), text, cmd, id, first, nest: (.top == false),
         # 同一条统计在两次导出里的身份。没有 queryid 的（没权限看）认不出是哪条
         key: (if .id == null then null else [.t, .id, (.schema // ""), .user, .top] | tojson end),
         calls: (.calls | num), ms: (.ms | num), max: (.max | num // 0), min: (.min | num), lock: (.lock | num // 0), scan: (.scan | num // 0), sent: (.sent | num // 0),
         aff: (.aff | num // 0), noidx: (.noidx | num // 0), tmpdisk: (.tmpdisk | num // 0), blk: (.blk | num // 0)}]}
  end
JQEOF

# 逐行解析：一行一个 JSON 对象。认不出的行不跳过
load() { # load <导出文件> <输出>
    if LC_ALL=C od -An -tx1 -N2 "$1" | grep -qE '^ *(ff *fe|fe *ff)'; then giveup "$1 是 UTF-16（多半是 PowerShell 的 > 写的）。改在 cmd 或 Git Bash 里重新导出"; fi
    LC_ALL=C sed -e $'1s/^\xef\xbb\xbf//' -e $'s/\r$//' "$1" \
        | jq -R -c 'select(test("^\\s*$") or . == "pdlc_topsql" or test("^(mysql|mariadb): \\[Warning\\]") | not)
            | (try fromjson catch null) as $o
            | if ($o | type) == "object" and ($o.t | type) == "string" then $o else {t: "bad", line: .[0:200]} end' > "$TMP/lines" || giveup "$1 解析失败"
    jq -s -c -f "$TMP/load.jq" "$TMP/lines" > "$2" 2> "$TMP/err" || giveup "$1 的内容和预期不符（$(head -c 200 "$TMP/err")）"
    local p; p="$(jq -r '.problem // empty' "$2")"
    [ -z "$p" ] || giveup "$1：$p"
}
load "$FILE" "$TMP/now.json"
if [ -n "$BEFORE" ]; then load "$BEFORE" "$TMP/before.json"; else echo null > "$TMP/before.json"; fi

cat > "$TMP/report.jq" <<'JQEOF'
def cell: tostring | gsub("[\r\n]+"; " ") | gsub("\\|"; "\\|");
def cut($n): if length > $n then .[0:$n] + "…" else . end;
def tick: if contains("`") then "`` \(.) ``" else "`\(.)`" end;
def r($d): . as $x | (reduce range(0; $d) as $_ (1; . * 10)) as $k | ($x * $k + 0.5 | floor) / $k;
def human: if . >= 100 then r(0) elif . >= 1 then r(1) else r(3) end | tostring;
def span: if . == null then "时长不明" elif . >= 172800 then "\(. / 86400 | r(1)) 天" elif . >= 7200 then "\(. / 3600 | r(1)) 小时" else "\(. / 60 | r(1)) 分钟" end;
def pct($t): if $t > 0 then . * 100 / $t else 0 end;
def total(f): map(f) | add // 0;
def key_in($o): .key != null and $o[.key] != null;

# 归并用的语句：先切成一个个词，值换成 ?，普通注释去掉——引号里、注释里、名字里的字符互不干扰。
# 双引号在 PostgreSQL（和开了 ANSI_QUOTES 的 MySQL）里是名字，别处是字符串
def words($pg):
  [match(if $pg then "/\\*(?:[^*]|\\*(?!/))*(?:\\*/|$)|--[^\n]*|[eE]'(?:[^'\\\\]|''|\\\\[\\s\\S])*(?:'|$)|'(?:[^']|'')*(?:'|$)|\"(?:[^\"]|\"\")*(?:\"|$)|\\$[0-9]+|\\$(?<g>[A-Za-z_]*)\\$[\\s\\S]*?\\$\\k<g>\\$|[\\p{L}_][\\p{L}\\p{N}_$]*|[0-9]+(?:\\.[0-9]*)?(?:[eE][+-]?[0-9]+)?|\\s+|[\\s\\S]"
         else "/\\*(?:[^*]|\\*(?!/))*(?:\\*/|$)|--(?=\\s|$)[^\n]*|#[^\n]*|'(?:[^'\\\\]|''|\\\\[\\s\\S])*(?:'|$)|\"(?:[^\"\\\\]|\"\"|\\\\[\\s\\S])*(?:\"|$)|`(?:[^`]|``)*(?:`|$)|[0-9]+\\.[0-9]*(?:[eE][+-]?[0-9]+)?|[0-9]+[eE][+-][0-9]+|[\\p{L}\\p{N}_$]+|\\s+|[\\s\\S]" end; "g").string];
def value($pg; $ansi):
  .[0:1] as $h
  # 字母、下划线、反引号、中文开头的是名字或关键字（e 除外：可能是 E'…'），单个标点也是，直接留下——绝大多数词走这里，省时间
  | if ($h >= "A" and $h != "E" and $h != "e") or (length == 1 and ($h < "0" or $h > "9")) then .
  elif startswith("/*+") or startswith("/*!") then .
  elif startswith("/*") or (startswith("--")) or (startswith("#") and ($pg | not)) then " "
  elif startswith("'") or test("^[eE]'") then "?"
  elif startswith("\"") then (if $pg or $ansi then . else "?" end)
  elif startswith("$") and $pg then "?"
  elif test("^(0[xX][0-9a-fA-F]+|0[bB][01]+|[0-9]+([.][0-9]*)?([eE][+-]?[0-9]+)?)$") then "?"
  else . end;
# 参数个数不同的 IN 列表、行数不同的批量 VALUES 归成一条（PostgreSQL 18 以前、预编译语句都会各算各的）。上万个参数的先折一次，不然很慢
def fold: gsub("(?<a>\\$[0-9]+|\\?|\\b[0-9]+)(?:, ?(?:\\$[0-9]+|\\?|[0-9]+\\b)){50,}"; "\(.a)");
def norm($pg; $ansi):
  fold | .[0:20000] | words($pg) | map(value($pg; $ansi)) | join("")
  | gsub("\\s+"; " ") | sub("^ "; "") | sub("[ ;]+$"; "")
  | gsub(" \\. "; ".") | gsub("\\( "; "(") | gsub(" (?<x>[,)])"; "\(.x)")
  | gsub("(?<k>\\b[Ii][Nn]) ?\\(\\?(?:::[a-z ]+)?(?:, ?\\?(?:::[a-z ]+)?)*\\)"; "\(.k) (...)")
  | gsub("(?<k>\\b[Vv][Aa][Ll][Uu][Ee][Ss]) ?(?<g>\\([^()]*\\))(?:, ?\\([^()]*\\))+"; "\(.k) \(.g)");
def add_rows: {calls: total(.calls), ms: total(.ms), max: (map(.max) | max), lock: total(.lock), scan: total(.scan), sent: total(.sent), aff: total(.aff), noidx: total(.noidx), tmpdisk: total(.tmpdisk), blk: total(.blk)};

.[0] as $b | .[1] as $a
| ($a.engine == "pg") as $pg
| (reduce (($b.raw // [])[] | select(.key != null)) as $x ({}; .[$x.key] = $x)) as $old
| (reduce ($a.raw[] | select(.key != null)) as $x ({}; .[$x.key] = $x)) as $cur
# 同一条统计有没有重新起算过：能看到起算时间就看它；看不到就看只增不减的几个数有没有往回走
| def restarted($x; $o): $x.calls < $o.calls or
    (if $x.first != null and $o.first != null then $x.first != $o.first
     else $x.ms < $o.ms * 0.999999 or $x.max < $o.max * 0.999999 or ($x.min != null and $o.min != null and $x.min > $o.min * 1.000001) end);
  ($pg and $a.dealloc != null and ($b.dealloc // 0) < $a.dealloc) as $evicted
| [$cur[] | select(key_in($old)) | select(restarted(.; $old[.key]))] as $re
| [$old[] | select(.t == "sql" and (key_in($cur) | not))] as $lost
| (if $b == null then null
   elif $b.engine != $a.engine or $b.version != $a.version or $b.db != $a.db or $b.replica != $a.replica then "两份导出不是同一个库（类型、版本、库名或主从角色不同）"
   elif $a.now <= $b.now then "--before 给的那份反而更晚，两份放反了"
   elif $a.boot != null and $b.boot != null and ($a.boot - $b.boot | . > 5 or . < -5) then "两次导出之间数据库重启过，或不是同一个实例，没法相减"
   elif $a.since != null and $b.since != null and $a.since > $b.since then "两次导出之间统计被清零过（重启或手工清空），没法相减"
   elif ($evicted | not) and ($re | length) > 0 then "有 \($re | length) 种语句的统计重新起算过：两次之间统计被清零过，或不是同一个实例"
   # PostgreSQL 13 及以前看不到淘汰了几次，少几条可能只是被淘汰
   elif ($lost | length) > 0 and (($pg | not) or ($a.dealloc != null and ($evicted | not))) then "有 \($lost | length) 种语句不见了：两次之间统计被清零过，或不是同一个实例"
   else null end) as $bad
| if $bad then {code: 3, out: ["无法判定：\($bad)"]}
  else
    # 先逐条相减，再归并。预编译语句按连接分开记，新连接的从 0 算
    (if $b == null then $a.raw else
       [$a.raw[] | . as $x | (if key_in($old) then $old[.key] else null end) as $o
        | if $o == null or restarted($x; $o) then $x
          else reduce ("calls", "ms", "lock", "scan", "sent", "aff", "noidx", "tmpdisk", "blk") as $k ($x; .[$k] = $x[$k] - $o[$k]) end
        | select(.calls > 0 or .key == null)]
     end) as $raw
    # 没有权限看的、语句文本丢了的：只有合计
    | def hidden: .text != null and (.text | test("^<insufficient"));
      def notext: .text == null and (.cmd == null or .cmd == "?");
      def gone(f): (($a.raw | map(select(f)) | total(.ms)) - (($b.raw // []) | map(select(f)) | total(.ms))) | if . < 0 then 0 else . end;
      gone(hidden) as $hid | gone(notext) as $nul
    | [$raw[] | select((hidden or notext) | not)
       | select(.t != "ps" or $a.db == null or .schema == "" or .schema == $a.db)
       # 本脚本自己的导出查询不算
       | select((.text // "") | (test("pdlc_topsql") or (test("performance_schema") and test("^SELECT `?JSON_OBJECT`? "))) | not)
       | .util = (.text == null) | .k = (if .t == "ps" then "ps" elif .nest then "in" else "" end)
       | .x = (if .util then .cmd else (.text | norm($pg; $a.ansi)) end)
       # MySQL 的语句文本默认只留 1024 字节，截断后看着一样的可能是不同语句：不合并
       | .c = (if .util then "" elif ((.text | length) > 20000 and (.text | fold | length) > 20000) or ((.x | test("\\.\\.\\.$")) and (.text | utf8bytelength) >= 900) then .id else "" end)]
    # 文字一模一样、统计却分开记的，是不同的表（多个 schema 下同名）：不合并
    | (group_by([.k, .schema, .x, .c]) | map(
        (any(group_by(.text)[]; .[0].t == "sql" and (.[0].util | not) and (map(.id) | unique | length) > 1)) as $twin
        | if $twin then (group_by(.id) | map(map(.twin = true)))[] else . end)
      | map(max_by(.ms) as $top | {kind: .[0].k, schema: .[0].schema, text: .[0].x, util: .[0].util, twin: .[0].twin, id: $top.id, raw: (if .[0].k == "ps" then .[0].x else $top.text end)} + add_rows)
      | sort_by(-.ms, .text)) as $rows
    | def d($k): if $b then ($a[$k] - $b[$k]) else $a[$k] end;
      # 函数里面的语句已经算在外层那条里了，合计只加外层
      ($rows | map(select(.kind != "in")) | total(.ms)) as $sum
    | (if $b then $a.now - $b.now elif $a.since then $a.now - $a.since else null end) as $win
    # 对不上语句的耗时：预编译语句里连接已经关掉的部分。这些数是整个实例的，所以拿整个实例的总数来比。
    # 按语句汇总的表清空过时，另外两个总数不会跟着清，算的是更长的时间
    | ($b == null and ($pg | not) and $a.all < $a.ev * 0.8) as $cleared
    | (if $pg then 0 else ([d("ps") - ($raw | map(select(.t == "ps")) | total(.ms)), 0] | max) end) as $psgone
    | (if $pg then ($sum + $hid + $nul) elif $cleared then $a.ev + $a.ps else (d("all") + d("ps")) end) as $whole
    | ([
        (if $psgone | pct($whole) < 10 then empty
         elif $cleared then "**可能不全**：语句统计表清空过，而服务端预编译语句的合计没有跟着清，算不出这段时间里漏了多少。隔一段时间再导一次，用 `--before <这一份>` 就能算清"
         else "**排名不全**：整个实例有 \($psgone | pct($whole) | r(0))% 的语句耗时来自服务端预编译语句，而执行它们的连接已经关闭（MariaDB 则根本不记），看不到是哪些语句。Go 的 MySQL 驱动默认这样执行，JDBC 开了 `useServerPrepStmts` 也是。在业务高峰、连接还开着时重新导出；或临时改成客户端预编译（Go 加 `interpolateParams=true`，JDBC 设 `useServerPrepStmts=false`）再采" end),
        (if ($hid | pct($whole)) >= 1 then "**排名不全**：账号看不到别的用户执行的语句，占总耗时 \($hid | pct($whole) | r(0))%。换管理员导出，或执行 `GRANT pg_read_all_stats TO <账号>`" else empty end),
        (if ($nul | pct($whole)) >= 1 then "**排名不全**：有 \($nul | pct($whole) | r(0))% 的耗时，数据库没有留下语句文本" else empty end),
        (if (d("over") | pct($whole)) >= 10 then "**排名不全**：语句种类太多，统计表装不下，有 \(d("over") | pct($whole) | r(0))% 的耗时被并到一起。调大 `performance_schema_digests_size`，并看看是不是有语句把值拼进了 SQL" else empty end),
        (if (d("nodb") | pct($whole)) >= 10 then "**排名不全**：有 \(d("nodb") | pct($whole) | r(0))% 的耗时来自没选默认库的连接，分不清属于哪个库。导出时不带库名，就能看到全部" else empty end)
      ]) as $gaps
    | if ($rows | length) == 0 then {code: 3, out: (["无法判定：" + (if $b then "两次导出之间没有记到语句" else "一条语句都没有（库名不对，或统计刚清零）" end)] + $gaps)}
      else {code: (if ($gaps | length) > 0 then 3 else 0 end),
        rows: $rows,
        out: (
          ["## 最费时间的 SQL（\({mysql: "MySQL", mariadb: "MariaDB", pg: "PostgreSQL"}[$a.engine]) \($a.version | cell)\(if $a.db then "，库 \($a.db | cell | tick)" else "" end)）", "",
           (if $b then "两次导出之间（\($win | span)）" elif $win == null then "统计从什么时候开始累计查不到" else "统计累计了 \($win | span)" end) + "，共 \($rows | length) 种语句、\($rows | total(.calls)) 次执行、总耗时 \($sum / 1000 | human) 秒，按总耗时取前 \($top)。", ""]
          + (if $gaps | length > 0 then ($gaps | map(., "")) else [] end)
          + ["| 排名 | 占比 | 总耗时 s | 次数 | 平均 ms | 最大 ms | \(if $pg then "平均读数据块" else "平均扫描行" end) | 平均\(if $pg then "" else "返回 / " end)影响行 | 语句 |", "|---:|---:|---:|---:|---:|---:|---:|---:|---|"]
          + [range(0; [$top, ($rows | length)] | min) as $i | $rows[$i]
             | "| \($i + 1) | \(.ms | pct($sum) | r(1))% | \(.ms / 1000 | human) | \(.calls) | \(.ms / .calls | human) | \(if $b then "—" else (.max | human) end) | \((if $pg then .blk else .scan end) / .calls | human) | \((if $pg then .sent else ([.sent, .aff] | max) end) / .calls | human) | \(.text | cell | cut(200) | tick)\(if .kind == "ps" then "（预编译）" elif .kind == "in" then "（函数里执行的，耗时已算在外层）" else "" end)\(if .twin then "（文字相同但不是同一张表或参数类型不同，queryid \(.id)）" else "" end)\(if $a.db == null and .schema != "" then "（库 \(.schema | cell)）" else "" end) |"]
          + ["", "看得出的线索（只看得到统计，原因要用 EXPLAIN 确认）："]
          + ([range(0; [$top, ($rows | length)] | min) as $i | $rows[$i] | . as $x | (.ms / .calls) as $avg
              | [ (if $pg and .util and (.text | test("^(FETCH|MOVE)")) then "游标取数，统计里看不到是哪条查询：到代码里找用游标的地方" else empty end),
                  (if $pg and .util and (.text | test("^CALL")) and $a.track != "all" then "存储过程：把 `pg_stat_statements.track` 设为 all 才看得到里面的语句" else empty end),
                  (if ($pg | not) and .lock >= .ms * 0.5 and .ms >= 100 then "一半以上时间在等锁，用 `pdlc-locks.sh` 查，加索引不一定有用" else empty end),
                  (if ($pg | not) and .scan / .calls >= 1000 and .scan >= 100 * ([.sent, .aff, .calls] | max) then
                     "平均扫 \(.scan / .calls | r(0)) 行只用到 \([.sent, .aff] | max / $x.calls | human) 行\(if .noidx >= .calls * 0.5 then "，而且没用索引" else "" end)：多半缺合适的索引（`COUNT`、`SUM` 这类汇总除外）" else empty end),
                  (if $pg and (.util | not) and .blk / .calls >= 1000 and .blk >= 10 * ([.sent, .calls] | max) then "平均读 \(.blk / .calls | r(0)) 个数据块（约 \(.blk / .calls / 128 | r(0)) MB）只返回或影响 \(.sent / .calls | human) 行：多半缺合适的索引（汇总除外）" else empty end),
                  (if .tmpdisk > 0 and ($pg or .tmpdisk >= .calls * 0.1) then (if $pg then "排序或哈希放不进内存，写了临时文件" else "用到磁盘临时表" end) else empty end),
                  (if $avg < 10 and .calls >= 1000 and (.ms | pct($sum)) >= 5 then "单次很快，靠次数堆出来的：看是不是 N+1（`pdlc-sqllog.sh`）或能不能缓存" else empty end),
                  (if $b == null and .max >= 1000 and .max >= 20 * $avg then "平时快、偶尔很慢（最大 \(.max | human) ms）：看那时是不是在等锁，或不同参数的数据量差很多" else empty end) ]
              | select(length > 0) | "- 排名 \($i + 1)：\(join("；"))"] | if length == 0 then ["- 没有明显特征"] else . end)
          + [""]
          + (if $b then ["最大耗时是累计值，没法相减，所以不列。"] else ["这是累计值，早就修好的老问题也会排在前面。要看现在：隔一段时间再导一次，用 `--before <这一份>` 只看中间那段。"] end)
          + (if $a.dealloc != null and $a.dealloc > 0 then ["PostgreSQL 淘汰过 \($a.dealloc) 次不常用的语句（`pg_stat_statements.max` 偏小）：前几名一般不受影响，次数少的语句可能不在表里。"] else [] end)
          + (if $pg and $b != null and $a.since == null then ["这个版本查不到统计有没有清零过。两次导出之间要是手工清过，上面的数会偏小。"] else [] end)
          + (if $pg and $a.track == "all" and any($a.raw[]; .nest) == false and $a.since == null then ["`pg_stat_statements.track` 是 all，而这个版本分不出函数里外：函数和它里面的语句会各算一次，占比偏小。"] else [] end)
          + ["只含这一个实例执行的语句：有从库就在每个从库上另导一份，分开看。"])}
      end
  end
JQEOF
jq -s -c --argjson top "$TOP" -f "$TMP/report.jq" "$TMP/before.json" "$TMP/now.json" > "$TMP/out.json" 2> "$TMP/err" || giveup "分析失败（$(head -c 300 "$TMP/err")）"

if [ -n "$EXPLAIN" ]; then
    total="$(jq '.rows // [] | length' "$TMP/out.json")"
    [ "$total" -gt 0 ] || { jq -r '.out[0]' "$TMP/out.json"; exit 3; }
    [ "$EXPLAIN" -le "$total" ] || die "没有第 ${EXPLAIN} 名，只有 ${total} 种语句"
    # 统计里没有参数值，直接 EXPLAIN 不了：PostgreSQL 出通用执行计划；MySQL 8 去库里取它自己留的样本
    jq -r --argjson k "$EXPLAIN" --slurpfile a "$TMP/now.json" -n 'input | .rows[$k - 1] as $x | $a[0] as $m
        | ([$m.version | tostring | scan("[0-9]+") | tonumber]) as $v
        | (($x.raw // "") | sub("[;\\s]+$"; "")) as $q
        | (if $q | test("\\b(insert|update|delete|merge)\\b"; "i") then "这是写语句：EXPLAIN 不会执行它，但 EXPLAIN ANALYZE 会真的改数据，要实测必须放在 BEGIN 和 ROLLBACK 之间"
           else "要实测，换成真实参数再用 EXPLAIN (ANALYZE, FORMAT JSON)" end) as $how
        | "-- 统计里没有参数值，这是不看具体值的通用计划。\($how)。报参数类型不明确时，给占位符加上类型，如 $1::int" as $note
        # 语句可能以 -- 注释结尾，分号要另起一行
        | if $x.util then "-- 统计里没有这条语句的原文（\($x.text)），没法 EXPLAIN：到代码或存储过程里找它执行的查询"
          elif $m.engine == "pg" and ($q | test("\\$[0-9]") | not) then "EXPLAIN (FORMAT JSON) \($q)\n;"
          elif $m.engine == "pg" and $v[0] >= 16 then "\($note)\nEXPLAIN (GENERIC_PLAN, FORMAT JSON) \($q)\n;"
          elif $m.engine == "pg" then
            ([$q | scan("\\$[0-9]+") | .[1:] | tonumber] | max) as $n
            | "\($note)\nSET plan_cache_mode = force_generic_plan;\nPREPARE pdlc_q AS \($q)\n;\nEXPLAIN (FORMAT JSON) EXECUTE pdlc_q(\([range(0; $n) | "NULL"] | join(", ")));\nDEALLOCATE pdlc_q;"
          elif $x.kind == "" and $m.engine == "mysql" and $v[0] >= 8 then
            "-- 取库里留的一条真实样本，在前面加上 EXPLAIN FORMAT=JSON 再执行。样本带真实参数值，不要贴进报告\nSELECT QUERY_SAMPLE_TEXT FROM performance_schema.events_statements_summary_by_digest WHERE DIGEST=\u0027\($x.id | gsub("[^0-9a-fA-F]"; ""))\u0027 AND SCHEMA_NAME=\u0027\($x.schema | gsub("\\\\"; "\\\\") | gsub("\u0027"; "\u0027\u0027"))\u0027;"
          else "-- 这个版本（或预编译语句）没有留样本：从应用的 SQL 日志里取一条真实参数的（pdlc-sqllog.sh --sample），再 EXPLAIN。语句是：\n-- \($q | gsub("[\r\n]+"; " "))" end' "$TMP/out.json"
    exit 0
fi
jq -r '.out[]' "$TMP/out.json"
exit "$(jq -r '.code' "$TMP/out.json")"
