#!/usr/bin/env bash
# pdlc-explain.sh — 检查 EXPLAIN 的 JSON 输出里有没有大表全表扫描、整段扫描索引和大排序，并点名关联与写法上的常见原因（只读，不连库）
#
# 用法：pdlc-explain.sh [--min-rows N] [--min-sort-rows N] <explain.json>...
#
# 每个文件放一条查询的 EXPLAIN JSON，认得三种：
#   MySQL 5.7 / 8.x  EXPLAIN FORMAT=JSON（MariaDB 同构）  → 看 access_type = "ALL"，行数取 rows_examined_per_scan
#                    （MariaDB 是 rows；MariaDB 的 ANALYZE FORMAT=JSON 有 r_rows，取 r_rows × r_loops 实测）
#   MySQL 8.3+       explain_json_format_version = 2（9.x 起默认就是 2）→ 看 operation 以 "Table scan on" 开头的节点，
#                    行数取 estimated_rows；EXPLAIN ANALYZE FORMAT=JSON 有 actual_rows，取 actual_rows × actual_loops 实测
# <temporary>、<derived2> 这类内部临时表的扫描不算（它们不是业务表，底下的真实表另有节点）。
#   PostgreSQL       EXPLAIN (FORMAT JSON) / (ANALYZE, FORMAT JSON) → 看 "Node Type" = "Seq Scan"
#
# PostgreSQL 的坑：不带 ANALYZE 时，带过滤条件的 Seq Scan 的 "Plan Rows" 是**过滤之后**的预估行数，
# 20 万行的表照样可能只显示 6 行——拿它跟阈值比会漏报。所以：
#   带 ANALYZE   → 扫描行数 =（Actual Rows + Rows Removed by Filter）× Actual Loops（并行扫描也对）
#   没过滤条件   → Plan Rows 就是整表的预估行数
#   其余         → 无法判定，要求改用 EXPLAIN (ANALYZE, FORMAT JSON)
#
# 另查两类（v1.7.26，Java + MySQL 真机实测：两次评审和一次性能优化都栽在这两类上，全表扫描检查一次没响）：
#   整段扫描索引  MySQL access_type = "index" / v2 的 "Index scan on"、"Covering index scan on"，PostgreSQL 没有 Index Cond 的 Index Scan。
#                 ORDER BY … LIMIT 让优化器改走排序列的索引、边扫边过滤，过滤条件挑中的行越靠后读得越多（500 万订单读 238 万行）。
#                 MySQL 的预估行数按 LIMIT 折算、PostgreSQL 的 Plan Rows 不折算，两边都看不出实际要读多少：
#                 不带 ANALYZE 又有过滤条件、预估低于阈值 → 无法判定；PostgreSQL 不带 ANALYZE、没有过滤条件 → 不报（读多少由上层 LIMIT 定）
#   排序          MySQL using_filesort / MariaDB filesort 节点 / v2 与 PostgreSQL 的 Sort 节点，行数取排序的输入（下一层输出的行数）。
#                 区间扫描本身的行数不当判据：预估不考虑 LIMIT，能直接按索引顺序取前 N 行的好计划照样显示几十万行
# 分区表：同一个 Append / Merge Append 下同一张分区表的多个 Seq Scan 按合计行数判断（每个分区都低于阈值，合计却是大表）。
# 不带 ANALYZE 时直接位于 LIMIT 下的扫描（MySQL v2、PostgreSQL）读多少由 LIMIT 决定，判「无法判定」。
# 文件可以是 <(cmd)、/dev/stdin；SHOW WARNINGS 要单独存一个文件（和 EXPLAIN 混在一起的判「无法判定」）。
# 扫描行数低于 --min-rows（默认 1000）的全表扫描视为小表，列出来但不算问题；排序的阈值是 --min-sort-rows（默认 10000）。
#
# 退出码：0 没有超阈值的全表扫描、整段扫描索引和排序（且每个都判断得了）
#         1 有超阈值的项
#         2 用法错误 / 文件读不了
#         3 无法判定（空文件、认不出格式、文本格式的 EXPLAIN、不带 ANALYZE 又有过滤条件）——不是「没问题」
# 依赖 jq；兼容 macOS 自带的 bash 3.2。
set -u

usage() { echo "用法：pdlc-explain.sh [--min-rows N] [--min-sort-rows N] <explain.json>..." >&2; exit 2; }

MIN=1000
SORT_MIN=10000
FILES=()
while [ $# -gt 0 ]; do
    case "$1" in
        --min-rows) [ $# -ge 2 ] || usage; MIN="$2"; shift 2 ;;
        --min-sort-rows) [ $# -ge 2 ] || usage; SORT_MIN="$2"; shift 2 ;;
        -h|--help)  usage ;;
        --)         shift; while [ $# -gt 0 ]; do FILES+=("$1"); shift; done ;;
        -*)         echo "未知参数：$1" >&2; usage ;;
        *)          FILES+=("$1"); shift ;;
    esac
done
case "$MIN" in ''|*[!0-9]*) echo "--min-rows 要是非负整数：$MIN" >&2; exit 2 ;; esac
case "$SORT_MIN" in ''|*[!0-9]*) echo "--min-sort-rows 要是非负整数：$SORT_MIN" >&2; exit 2 ;; esac
# 数字过长时 bash 的整数比较会报错、jq 会丢精度，都不该给出结论
[ "${#MIN}" -le 15 ] || { echo "--min-rows 数字过长（最多 15 位）：$MIN" >&2; exit 2; }
[ "${#SORT_MIN}" -le 15 ] || { echo "--min-sort-rows 数字过长（最多 15 位）：$SORT_MIN" >&2; exit 2; }
[ "${#FILES[@]}" -gt 0 ] || usage
command -v jq >/dev/null 2>&1 || { echo "缺 jq，无法解析 EXPLAIN JSON（判定：无法判定）" >&2; exit 3; }
# Windows 上 jq.exe 默认输出 CRLF，$(jq -r …) 会拿到 "true\r"、比较全部失效；-b 让它输出 LF
# （其它平台是空操作；不认 -b 的老版本就保持原样）。函数不改退出码，jq -e 照常。
# 不写成 `command jq`：macOS 自带的 bash 3.2 里，后台运行的函数调用它会让整个子 shell 悄悄退出
_JQ_BIN="$(command -v jq)"
if "$_JQ_BIN" -b -n 1 >/dev/null 2>&1; then jq() { "$_JQ_BIN" -b "$@"; }; fi
# jq 1.5（Ubuntu 18.04 自带）缺 IN / walk / round，下面的 jq 程序编译不过：EXPLAIN 检查会把正常的 JSON 报成「不是 JSON」，
# 状态推进直接出错。1.6（Ubuntu 20.04 / 22.04、Debian 11 自带）起都能用。拿 IN 探一次，比解析各发行版五花八门的版本串可靠
"$_JQ_BIN" -n -e '1 | IN(1)' >/dev/null 2>&1 || { echo "jq 版本太老（$("$_JQ_BIN" --version 2>&1 | head -n 1)），需要 1.6 及以上（版本已是 1.6 以上的，检查 ~/.jq 有没有语法错误），无法解析 EXPLAIN JSON（判定：无法判定）：升级 jq（macOS: brew install jq · Linux 发行版自带的太老就装 jqlang/jq 的官方静态包 · Windows: winget install jqlang.jq）" >&2; exit 3; }
for f in "${FILES[@]}"; do
    # 可读且不是目录即可：<(cmd)、/dev/stdin 这类管道读完就没了，下面会先落到临时文件再反复读
    [ -r "$f" ] && [ ! -d "$f" ] || { echo "读不了文件：$f" >&2; exit 2; }
done
SPOOL="$(mktemp -d)"
trap 'rm -rf "$SPOOL"' EXIT

# 每个可疑节点输出一行：表名、行数（空 = 判断不了）、依据、条件、格式（pg / v1 / v2）、类型（ALL 全表 / INDEX 整段索引 / SORT 排序），
# 用 \x1f 分隔；认不出格式输出 FORMAT、原因
# 条件去掉反引号、转义 |，免得弄乱 Markdown 表格
# （不用 tab：IFS 是空白字符时 read 会把连续分隔符合并，空字段就丢了）
# shellcheck disable=SC2016  # jq 程序里的 $r 是 jq 变量
JQ='
def num: if . == null then null else (. | tonumber? // null) end;
def row(t; r; s; c; k; how): [t, (if r == null then "" else (r | round | tostring) end), s, (c // "" | gsub("[\n\t\u001f]"; " ") | gsub("`"; "") | gsub("\\|"; "\\|")), k, how] | join("\u001f");
def realtab: (.table_name | tostring) | startswith("<") | not;
# v1 / MariaDB：一次排序要排的表，往下找，碰到下一层排序就停（那一层自己另算）
def sorttabs: if type == "object" then
    (if has("table_name") then . else empty end),
    (to_entries[] | select(.key != "filesort") | .value | if type == "object" and .using_filesort == true then empty else sorttabs end)
  elif type == "array" then .[] | sorttabs else empty end;
def v1rows: if has("r_rows") then (((.r_rows | num) // 0) * ((.r_loops | num) // 1)) else ((.rows_produced_per_join // .rows_examined_per_scan // .rows) | num) end;
def v2rows: if has("actual_rows") then (((.actual_rows | num) // 0) * ((.actual_loops | num) // 1)) else (.estimated_rows | num) end;
def pgrows: if has("Actual Rows") then (((."Actual Rows" // 0) + (."Rows Removed by Filter" // 0)) * (."Actual Loops" // 1)) else null end;
# 一次扫描读的行数：带 ANALYZE 取实测（含被过滤掉的），没过滤条件取 Plan Rows，其余看不出（null）
def pgscanrows: if has("Actual Rows") then pgrows elif has("Filter") | not then ."Plan Rows" else null end;
# 分区的 Seq Scan 在计划里各是一个节点，每个都可能低于阈值，合计却是大表：同一个 Append / Merge Append 下面
# 同一张分区表（别名去掉结尾的 _数字 后相同）的两个以上 Seq Scan 合成一个节点按合计判断。UNION ALL 的不同表不合并
def partkey: ((.Alias // ."Relation Name" // "?") | sub("_[0-9]+$"; ""));
def partgroup:
  . as $g | ($g | map(pgscanrows)) as $rs | ($rs | map(select(. != null)) | add // 0) as $sum |
  { "Node Type": "PartGroup", "Relation Name": ($g[0] | partkey), n: ($g | length), Filter: ($g | map(.Filter // empty) | first // null),
    r: (if ($rs | index(null)) == null then $sum elif $sum >= $min then $sum else null end),
    s: (if ($g | all(has("Actual Rows"))) then "实测" elif ($rs | index(null)) == null then "估算" elif $sum >= $min then "估算，至少" else "PG 无 ANALYZE" end) };
def pgprep:
  walk(if type == "object" and (."Node Type" // "" | IN("Append", "Merge Append")) and has("Plans") then
         (.Plans | map(select(."Node Type" == "Seq Scan")) | group_by(partkey) | map(select(length >= 2))) as $gs |
         ([$gs[][] | partkey] | unique) as $gk |
         .Plans |= ([.[] | select((."Node Type" == "Seq Scan" and (partkey | IN($gk[]))) | not)] + ($gs | map(partgroup)))
       elif type == "object" and ."Node Type" == "Limit" and has("Plans") then
         # 直接位于 LIMIT 下的 Seq Scan：不带 ANALYZE 时读多少由 LIMIT 决定
         .Plans |= map(if ."Node Type" == "Seq Scan" and (has("Actual Rows") | not) then . + {limited: true} else . end)
       else . end);
if type == "array" and length > 0 and (.[0] | type) == "object" and (.[0] | has("Plan")) then
  [.[] | .Plan | pgprep | .. | objects | select(has("Node Type"))] | .[] |
  if ."Node Type" == "PartGroup" then
    row((."Relation Name" + " 的 " + (.n | tostring) + " 个分区合计"); .r; .s; .Filter; "pg"; "ALL")
  elif ."Node Type" == "Seq Scan" then
    ( if has("Actual Rows") then {r: pgrows, s: "实测"}
      elif .limited == true and (has("Filter") | not) and ."Plan Rows" >= $min then {r: null, s: "LIMIT 无 ANALYZE"}
      elif has("Filter") | not then {r: ."Plan Rows", s: "估算"}
      else {r: null, s: "PG 无 ANALYZE"} end ) as $r |
    row(."Relation Name" // "?"; $r.r; $r.s; .Filter; "pg"; "ALL")
  # 整段扫描索引（没有 Index Cond）：不带 ANALYZE 时 Plan Rows 是整表行数，不按上层 LIMIT 折算，看不出要读多少
  elif (."Node Type" == "Index Scan" or ."Node Type" == "Index Only Scan") and (has("Index Cond") | not) then
    if has("Actual Rows") then row(."Relation Name" // "?"; pgrows; "实测"; .Filter; "pg"; "INDEX")
    elif has("Filter") then row(."Relation Name" // "?"; null; "PG 无 ANALYZE"; .Filter; "pg"; "INDEX")
    else empty end
  # 排序的输入是下一层输出的行数（过滤之后），不带 ANALYZE 时 Plan Rows 也就是它
  elif ."Node Type" == "Sort" then
    (.Plans[0] // {}) as $c |
    ([.. | objects | ."Relation Name"? // empty] | first // "?") as $t |
    row($t; (if ($c | has("Actual Rows")) then (($c."Actual Rows" // 0) * ($c."Actual Loops" // 1)) else $c."Plan Rows" end);
        (if ($c | has("Actual Rows")) then "实测" else "估算" end); null; "pg"; "SORT")
  else empty end
elif type == "object" and has("query_block") then
  ( [.. | objects | select(has("table_name") and .access_type == "ALL" and realtab)] | .[] |
    ( if has("r_rows") then {r: (((.r_rows | num) // 0) * ((.r_loops | num) // 1)), s: "实测"}
      else {r: ((.rows_examined_per_scan // .rows) | num), s: "估算"} end ) as $r |
    row(.table_name; $r.r; (if $r.r == null then "无行数" else $r.s end); .attached_condition; "v1"; "ALL") ),
  # 整段扫描索引：预估行数按 LIMIT 折算；带过滤条件时实际要读多少看过滤条件在索引顺序上的分布，预估低于阈值就判断不了
  ( [.. | objects | select(has("table_name") and .access_type == "index" and realtab)] | .[] |
    ( if has("r_rows") then {r: (((.r_rows | num) // 0) * ((.r_loops | num) // 1)), s: "实测"}
      else {r: ((.rows_examined_per_scan // .rows) | num), s: "估算"} end ) as $r |
    if $r.s == "估算" and .attached_condition != null and ($r.r == null or $r.r < $min) then
      row(.table_name; null; "LIMIT 折算"; .attached_condition; "v1"; "INDEX")
    else row(.table_name; $r.r; (if $r.r == null then "无行数" else $r.s end); .attached_condition; "v1"; "INDEX") end ),
  # 排序：MySQL 是带 using_filesort 的那一层，MariaDB 是 filesort 节点
  ( [.. | objects | select(.using_filesort == true)] + [.. | objects | .filesort? // empty | objects] | .[] |
    [sorttabs] as $ts | select($ts | length > 0) |
    ([$ts[] | v1rows] | map(select(. != null)) | max) as $n |
    row($ts[0].table_name; $n; (if ($ts[0] | has("r_rows")) then "实测" elif $n == null then "无行数" else "估算" end); null; "v1"; "SORT") ),
  # 窗口函数的排序：windowing.windows[].using_filesort，排的是 windowing 里读出来的表（与上面的 using_filesort 对象不重复：窗口对象自己下面没有表）
  ( [.. | objects | select(has("windowing")) | .windowing | select(((.windows // []) | map(select(.using_filesort == true)) | length) > 0)] | .[] |
    . as $w | [$w | sorttabs] as $ts | select($ts | length > 0) |
    ([$ts[] | v1rows] | map(select(. != null)) | max) as $n |
    ($w.windows | map(select(.using_filesort == true)) | length) as $k |
    range(0; $k) as $_ |
    row($ts[0].table_name; $n; (if ($ts[0] | has("r_rows")) then "实测" elif $n == null then "无行数" else "估算" end); null; "v1"; "SORT") )
elif type == "object" and ([.. | objects | select(has("operation"))] | length > 0) then
  . as $root |
  # v2 里单表 UPDATE / DELETE 的计划只有一个 "<not executable by iterator executor>"：没有任何扫描节点，不能当成「没问题」。
  # 认得的节点都带 access_type；没读表的合法计划（INSERT … VALUES、select 1、Impossible WHERE）按 operation 放行
  (if ([.. | objects | select(has("access_type"))] | length) == 0 and
      ([.. | objects | .operation? // empty | strings | select(test("^(Insert into |Rows fetched before execution|Zero rows|No tables used)"))] | length) == 0
   then ["FORMAT", "MySQL v2 计划里没有认得的节点（单表 UPDATE / DELETE 的计划只有 \"<not executable by iterator executor>\"）。请改用 v1 格式（SET explain_json_format_version=1）或 SELECT 形式的 EXPLAIN 再查"] | join("\u001f")
   else empty end),
  ( [[]] + [paths(type == "object")] | .[] | . as $p | ($root | getpath($p)) as $n |
  ($n.operation // "" | tostring) as $op |
  # 过滤条件挂在上一层的 Filter 节点（路径 …, "inputs", i）
  (if ($p | length) >= 2 then ($root | getpath($p[:-2])) else null end) as $up |
  (if ($up | type) == "object" and $up.access_type == "filter" then $up.condition else null end) as $c |
  # 直接位于 LIMIT 下的扫描：不带 ANALYZE 时读多少由 LIMIT 决定，预估的整表行数说明不了问题
  (($up | type) == "object" and $up.access_type == "limit" and ($n | has("actual_rows") | not)) as $lim |
  if ($op | startswith("Table scan on")) then
    ($n.table_name // ($op | ltrimstr("Table scan on ") | split(" ")[0])) as $t |
    select(($t | tostring) | startswith("<") | not) |
    ($n | v2rows) as $r |
    if $lim and ($r == null or $r >= $min) then row($t; null; "LIMIT 无 ANALYZE"; $c; "v2"; "ALL")
    else row($t; $r; (if $r == null then "无行数" elif ($n | has("actual_rows")) then "实测" else "估算" end); $c; "v2"; "ALL") end
  elif ($op | test("^(Covering )?[Ii]ndex scan on ")) then
    ($n.table_name // "?") as $t | ($n | v2rows) as $r |
    if ($n | has("actual_rows") | not) and $c != null and ($r == null or $r < $min) then row($t; null; "LIMIT 折算"; $c; "v2"; "INDEX")
    else row($t; $r; (if $r == null then "无行数" elif ($n | has("actual_rows")) then "实测" else "估算" end); $c; "v2"; "INDEX") end
  elif $n.access_type == "sort" then
    ($n.inputs[0] // {}) as $in | ([$in | .. | objects | .table_name? // empty] | first // "?") as $t | ($in | v2rows) as $r |
    row($t; $r; (if $r == null then "无行数" elif ($in | has("actual_rows")) then "实测" else "估算" end); null; "v2"; "SORT")
  else empty end )
else
  ["FORMAT", "认不出的 JSON（不是 MySQL EXPLAIN FORMAT=JSON，也不是 PostgreSQL EXPLAIN (FORMAT JSON)）"] | join("\u001f")
end
'

# 关联诊断（v1.7.27）：同一份 EXPLAIN 再过一遍，找多表关联里几种常见的慢写法，每处输出一行：
# 类型、格式、表、细节一、细节二（\x1f 分隔）。类型：
#   NOKEY   被关联的大表整表读：MySQL 的条件只剩它自动给关联列加的「列 is not null」，而别的表有自己的筛选条件
#           （本可以先从那边筛出少量行再按关联列逐行查，缺的就是这一侧关联列上的索引）；
#           PostgreSQL 是大表整表读进哈希连接、另一侧行数不到它的 1/10      （细节：关联列、行数 / 另一侧行数）
#   CONVIDX MySQL 整段扫描索引、条件只剩「列 is not null」：关联列上有索引却没拿来查找，多半是两边类型或字符集不一致
#   CAST    条件里对列做了类型转换（MySQL cast(列 as …)；PostgreSQL (列)::类型，不算 ::text 这类不影响索引的转换，
#           也不看 Index Cond——出现在那里说明索引照样用上了；转成 date 的是 DATE(列) 这类写法，归写法诊断的 FUNC）
#   TMPSORT MySQL 在关联之后才排序：v1 是临时表 + filesort（有 GROUP BY 的不算，按聚合结果排序本来就要先关联），
#           v2 是排序列不在驱动表上
#   FANOUT  MySQL 聚合查询里有两张以上按非唯一索引关联的表（可能是一对多扇出，结果会被放大）
# PostgreSQL 的计划看不出关系是一对多还是多对一，扇出和「关联后排序」只查 MySQL（PostgreSQL 带 ANALYZE 时的扇出见下面写法诊断的 FANOUT）。
# shellcheck disable=SC2016  # jq 程序里的 $min 等是 jq 变量
JQJ='
def num: if . == null then null else (. | tonumber? // null) end;
def nc: gsub("`"; "");
def onlynn: (nc | gsub("[A-Za-z0-9_$.]+ is not null"; "") | gsub("\\band\\b|[()\\s]"; "")) == "";
def nncols: [nc | scan("([A-Za-z0-9_$]+) is not null") | .[0]] | unique | join("、");
# DATE(列) 在 MySQL 计划里显示成 cast(列 as date)，那是列上套函数，归写法诊断（FUNC），这里不算
def mycasts: [nc | scan("cast\\((?:[A-Za-z_][A-Za-z0-9_$]*\\.)+[A-Za-z_][A-Za-z0-9_$]* as [A-Za-z]+") | select(endswith(" as date") | not)] | map(. + ")");
def pgcasts: [scan("\\((?:[A-Za-z_][A-Za-z0-9_$]*\\.)?[A-Za-z_][A-Za-z0-9_$]*\\)::(?!text\\b|character varying|bpchar|character\\b|name\\b|date\\b)[A-Za-z_][A-Za-z0-9_]*")];
def conds: [.. | objects | to_entries[] | select(.key | test("condition$")) | .value | strings];
def out(k; f; t; a; b): [k, f, (t // "" | tostring), (a // "" | tostring), (b // "" | tostring)] | join("\u001f");
def rr: if . == null then "" else (round | tostring) end;
def pgout: if has("Actual Rows") then (((."Actual Rows" // 0) + (."Rows Removed by Filter" // 0)) * (."Actual Loops" // 1)) else ."Plan Rows" end;
if type == "array" and length > 0 and (.[0] | type) == "object" and (.[0] | has("Plan")) then
  [.[].Plan | .. | objects | select(has("Node Type"))] as $nodes |
  ( [$nodes[] | (."Hash Cond", ."Merge Cond", ."Join Filter", .Filter) | strings | pgcasts[]] | unique |
    select(length > 0) | out("CAST"; "pg"; ""; join("、"); "") ),
  ( $nodes[] | select(."Node Type" == "Hash Join" and ((.Plans // []) | length) == 2) | . as $j |
    [.Plans[] | if ."Node Type" == "Hash" then (.Plans[0] // {}) else . end] as $k |
    range(0; 2) as $i | $k[$i] as $s | $k[1 - $i] as $o |
    select($s."Node Type" == "Seq Scan") |
    ($s | pgout) as $sr | ($o | pgout) as $orows |
    select($sr != null and $orows != null and $sr >= $min and $orows * 10 <= $sr) |
    ($s.Alias // $s."Relation Name") as $a | ($j."Hash Cond" // "") as $hc |
    ([$hc | scan("\\b" + $a + "\\.([A-Za-z_][A-Za-z0-9_$]*)") | .[0]] | unique |
      map(select(. as $c | $hc | contains("(" + $a + "." + $c + ")::") | not)) | join("、")) as $c |
    select($c != "") | out("NOKEY"; "pg"; $s."Relation Name"; $c; (($sr | rr) + "/" + ($orows | rr))) )
elif type == "object" and has("query_block") then
  [.. | objects | select(has("table_name") and ((.table_name | tostring) | startswith("<") | not))] as $ts |
  ([$ts[] | select(.attached_condition != null and (.attached_condition | onlynn | not)) | .table_name]) as $filtered |
  ( $ts[] | select(($ts | length) >= 2 and (.access_type == "ALL" or .access_type == "index") and .attached_condition != null and (.attached_condition | onlynn)) |
    .table_name as $me | select([$filtered[] | select(. != $me)] | length > 0) |
    (if has("r_rows") then (((.r_rows | num) // 0) * ((.r_loops | num) // 1)) else ((.rows_examined_per_scan // .rows) | num) end) as $r |
    select($r != null and $r >= $min) |
    if .access_type == "index" then out("CONVIDX"; "v1"; .table_name; (.attached_condition | nncols); (($r | rr) + "/" + (.key // "?")))
    else out("NOKEY"; "v1"; .table_name; (.attached_condition | nncols); ($r | rr)) end ),
  ( [conds[] | mycasts[]] | unique | select(length > 0) | out("CAST"; "v1"; ""; join("、"); "") ),
  ( select(($ts | length) >= 2 and ([.. | objects | select(has("grouping_operation"))] | length) == 0 and
      ([.. | objects | select(.using_filesort == true and .using_temporary_table == true)] | length) > 0) |
    out("TMPSORT"; "v1"; $ts[0].table_name; ""; "") ),
  ( [$ts[] | select(.access_type == "ref" or .access_type == "ref_or_null") | .table_name] as $refs |
    select(([.. | objects | select(has("grouping_operation"))] | length) > 0 and ($refs | length) >= 2) |
    out("FANOUT"; "v1"; ($refs | join("、")); ""; "") )
elif type == "object" and ([.. | objects | select(has("operation"))] | length > 0) then
  . as $root |
  ([.. | objects | select(has("table_name") and ((.table_name | tostring) | startswith("<") | not))] | length) as $nt |
  ([.. | objects | select(.access_type == "filter" and (.condition // "" | onlynn | not)) | .condition] | length) as $nf |
  ( select($nt >= 2 and $nf > 0) | [[]] + [paths(type == "object")] | .[] | . as $p | ($root | getpath($p)) as $n |
    ($n.operation // "" | tostring) as $op |
    select(($op | startswith("Table scan on")) or ($op | test("^(Covering )?[Ii]ndex scan on "))) |
    (if ($p | length) >= 2 then ($root | getpath($p[:-2])) else null end) as $up |
    select(($up | type) == "object" and $up.access_type == "filter" and ($up.condition // "" | onlynn)) |
    (if ($n | has("actual_rows")) then ((($n.actual_rows | num) // 0) * (($n.actual_loops | num) // 1)) else ($n.estimated_rows | num) end) as $r |
    select($r != null and $r >= $min) |
    if ($op | startswith("Table scan on")) then out("NOKEY"; "v2"; ($n.table_name // "?"); ($up.condition | nncols); ($r | rr))
    else out("CONVIDX"; "v2"; ($n.table_name // "?"); ($up.condition | nncols); (($r | rr) + "/" + ($n.index_name // "?"))) end ),
  ( [conds[] | mycasts[]] | unique | select(length > 0) | out("CAST"; "v2"; ""; join("、"); "") ),
  ( select($nt >= 2) | [.. | objects | select(.access_type == "sort" and (.sort_fields | type) == "array")] | .[] |
    ([.inputs[0] // {} | .. | objects | .alias? // empty] | first // null) as $drive |
    ([.inputs[0] // {} | .. | objects | select(has("table_name")) | .table_name] | first // "?") as $dt |
    [.sort_fields[] | nc | select(test("^[A-Za-z_][A-Za-z0-9_$]*\\.")) | select(split(".")[0] != $drive)] as $off |
    select($drive != null and ($off | length) > 0) | out("TMPSORT"; "v2"; $dt; ($off | join("、")); "") ),
  ( [.. | objects | .operation? // empty | strings | select(test("^(Covering )?[Ii]ndex lookup on "))] as $lk |
    select(([.. | objects | .operation? // empty | strings | select(test("^(Aggregate|Group aggregate)"))] | length) > 0 and ($lk | length) >= 2) |
    out("FANOUT"; "v2"; ([$lk[] | capture("lookup on (?<a>[^ ]+)").a] | join("、")); ""; "") )
else empty end
'

# 写法诊断（v1.7.28）：第三遍，从条件文本和计划结构认出几种「看着没毛病、跑起来很慢」的写法，每处输出一行：
# 类型、格式、表、细节一、细节二、细节三（\x1f 分隔）。只作提示，不决定退出码。类型：
#   FUNC    全表扫描 / 整段扫描索引的条件里，这张表的列被包进函数：MySQL lower(t.c)、DATE() 显示成的 cast(t.c as date)；
#           PostgreSQL lower((c)::text)、date(c)、(c)::date。只看扫描节点自己的条件（PostgreSQL 的 Filter），
#           Index Cond / Recheck Cond 里有函数说明表达式索引已经用上了，不报
#   LIKE    同上的扫描条件里有以 % 开头的 LIKE（PostgreSQL 显示成 ~~ / ~~*）
#   ORSCAN  全表扫描的条件用 OR 连了这张表的两列以上（同一列的 OR 不算——那是没索引，不是 OR 的事）。
#           MySQL 走了 index_merge（union / sort_union）的不报：实测它就是 OR 的正解（见 CHANGELOG）
#   DEPSUB  MySQL 依赖子查询（v1 的 "dependent": true、v2 的 dependent 子查询节点）：外层每行执行一次
#   SUBPLAN PostgreSQL 的 SubPlan（相关子查询，外层每行执行一次）；hashed SubPlan 只执行一次，不报
#   OFFSET  MySQL v2 的 limit_offset 达到 10000：要先读出再丢掉这么多行。v1 格式里没有 OFFSET，看不出来，不报
#   NLOOP   PostgreSQL 嵌套循环的内层是全表扫描（含 Materialize 之下的），或关联条件（Join Filter）里有 OR——
#           外层每行把内层扫一遍 / 两两比对；带 ANALYZE 用实测次数，不带时用外层预估行数
#   FANOUT  PostgreSQL 扇出，只在带 ANALYZE 时判断：同一个聚合下面两次内连接都把行数放大了（输出比较小一侧的输入多出一成以上），
#           而且两次关联的键落在同一组相等的列上（如 p.order_id = o.id、i.order_id = p.order_id）——同一个父行按两张子表的行数相乘。
#           Inner Unique 不能用：它只说内层唯一，p ⋈ o 这种一对多照样是 true；不带 ANALYZE 的预估行数也不可靠，不判断
# shellcheck disable=SC2016  # jq 程序里的 $min 等是 jq 变量
JQP='
def num: if . == null then null else (. | tonumber? // null) end;
def nc: gsub("`"; "");
def out(k; f; t; a; b; c): [k, f, (t // "" | tostring), (a // "" | tostring), (b // "" | tostring), (c // "" | tostring)] | map(gsub("[\n\t\u001f]"; " ")) | join("\u001f");
def rr: if . == null then "" else (round | tostring) end;
def big: . == null or . >= $min;
def esc: gsub("(?<c>[.$])"; "\\\(.c)");
def isagg: ascii_downcase | IN("count", "sum", "avg", "min", "max", "group_concat");
# MySQL：条件里套在 $a 这张表的列上的函数（DATE() 在计划里是 cast(列 as date)）
def myfuncs($a): [nc | scan("\\b([A-Za-z_][A-Za-z0-9_]*)\\(((?:[A-Za-z0-9_$]+\\.)*" + ($a | esc) + "\\.[A-Za-z0-9_$]+)( as [A-Za-z]+)?([,)]?)") |
    select((.[0] | isagg | not) and (.[0] != "cast" or .[2] == " as date")) |
    .[0] + "(" + .[1] + (.[2] // "") + (if .[3] == "," then ", …)" else ")" end)] +
  [nc | scan("\\bextract\\(\\w+ from (?:[A-Za-z0-9_$]+\\.)*" + ($a | esc) + "\\.[A-Za-z0-9_$]+\\)")] | unique;
def mylikes($a): [nc | scan("(?:[A-Za-z0-9_$]+\\.)*" + ($a | esc) + "\\.[A-Za-z0-9_$]+ (?:not )?like (?:_[a-z0-9]+)?\u0027%[^\u0027]*\u0027")] | unique;
def mycols($a): [nc | scan("(?:[A-Za-z0-9_$]+\\.)*" + ($a | esc) + "\\.([A-Za-z0-9_$]+)") | .[0]] | unique;
# PostgreSQL：扫描节点的 Filter 里列不带表名；varchar 会显示成 (列)::text，不算函数
def pgfuncs: [scan("\\b([a-z_][a-z0-9_]*)\\((?:\u0027[^\u0027]*\u0027(?:::[a-z ]+)?, )?\\(?([a-z_][a-z0-9_]*)\\)?(?:::[a-z ]+?)?([,)])") |
    select((.[0] | isagg | not) and (.[0] | IN("any", "all", "row", "array") | not) and (.[1] | IN("hashed") | not)) | .[0] + "(" + .[1] + (if .[2] == "," then ", …)" else ")" end)] +
  [scan("\\(([a-z_][a-z0-9_]*)\\)::date\\b") | "(" + .[0] + ")::date"] +
  [scan("EXTRACT\\(\\w+ FROM [a-z_][a-z0-9_]*\\)")] | unique;
def pglikes: [scan("\\(?[a-z_][a-z0-9_]*\\)?(?:::[a-z ]+?)? !?~~\\*? \u0027%[^\u0027]*\u0027")] | unique;
def pgcols: [scan("\\(?([a-z_][a-z0-9_]*)\\)?(?:::[a-z ]+?)? (?:=|<>|<=|>=|<|>|!?~~\\*?|IS) ") | .[0]] | unique;
def pgread: if has("Actual Rows") then (((."Actual Rows" // 0) + (."Rows Removed by Filter" // 0)) * (."Actual Loops" // 1))
            elif has("Filter") then null else ."Plan Rows" end;
def tot: ((."Actual Rows" // 0) * (."Actual Loops" // 1));
# 扫描节点上的三种条件写法；$f 是格式，$t 表名，$c 条件，$r 读的行数（空 = 看不出），$cols 函数 / LIKE / OR 的识别结果
def scanpats($f; $t; $c; $r; $funcs; $likes; $cols; $scan):
  ( $funcs | select(length > 0) | out("FUNC"; $f; $t; join("、"); $scan; ($r | rr)) ),
  ( $likes | select(length > 0) | out("LIKE"; $f; $t; join("、"); $scan; ($r | rr)) ),
  ( select($scan == "全表扫描" and ($c | test(" (or|OR) ")) and ($cols | length) >= 2) | out("ORSCAN"; $f; $t; $c; ($cols | join("、")); ($r | rr)) );
if type == "array" and length > 0 and (.[0] | type) == "object" and (.[0] | has("Plan")) then
  (tostring) as $all |
  [.[].Plan | .. | objects | select(has("Node Type"))] as $nodes |
  ( $nodes[] | select(has("Filter") and (."Node Type" == "Seq Scan" or ((."Node Type" | test("^Index (Only )?Scan$")) and (has("Index Cond") | not)))) |
    (.Filter) as $c | pgread as $r | select($r | big) |
    scanpats("pg"; (."Relation Name" // "?"); $c; $r; ($c | pgfuncs); ($c | pglikes); ($c | pgcols); (if ."Node Type" == "Seq Scan" then "全表扫描" else "整段扫描索引" end)) ),
  ( $nodes[] | select(."Parent Relationship" == "SubPlan") | (."Subplan Name" // "SubPlan") as $sn |
    select($all | contains("hashed " + $sn) | not) |
    (if has("Actual Loops") then ."Actual Loops" else null end) as $loops | select($loops == null or $loops >= 2) |
    ([.. | objects | select(."Node Type" == "Seq Scan") |
      ((."Relation Name" // "?") + " 每次全表扫描" + (if has("Actual Rows") then " " + (((."Actual Rows" // 0) + (."Rows Removed by Filter" // 0)) | rr) + " 行" elif has("Filter") then "" else "约 " + (."Plan Rows" | rr) + " 行" end))] | join("、")) as $inner |
    out("SUBPLAN"; "pg"; $sn; ""; ($loops | rr); $inner) ),
  ( $nodes[] | select(."Node Type" == "Nested Loop" and ((.Plans // []) | length) == 2) |
    .Plans[0] as $o | .Plans[1] as $x | (if $x."Node Type" == "Materialize" then ($x.Plans[0] // {}) else $x end) as $b |
    ($b."Node Type" == "Seq Scan") as $seq | (."Join Filter" // "") as $jf | ($jf | test(" OR ")) as $orjoin |
    select($seq or $orjoin) |
    (if ($x | has("Actual Loops")) then
       {m: "实测", loops: $x."Actual Loops",
        n: ((if $x."Node Type" == "Seq Scan" then (($x."Actual Rows" // 0) + ($x."Rows Removed by Filter" // 0)) else ($x."Actual Rows" // 0) end) * $x."Actual Loops")}
     else {m: "估算", loops: $o."Plan Rows", n: ($o."Plan Rows" * $x."Plan Rows")} end) as $e |
    select(($e.m == "估算" or $e.loops >= 2) and $e.n >= $min) |
    out("NLOOP"; "pg"; (if $seq then ($b."Relation Name" // "?") else "" end); (if $orjoin then $jf else "" end); ($e.m + "/" + ($e.loops | rr)); ($e.n | rr)) ),
  ( def keys($j): (if $j."Node Type" == "Nested Loop" then
        ([$j.Plans[1] | .. | objects | select(has("Index Cond"))] | first // {}) as $ix |
        [($ix."Index Cond" // "") | scan("\\(([a-z_][a-z0-9_]*) = ") | ($ix.Alias // "?") + "." + .[0]] + [($ix."Index Cond" // "") + " " + ($j."Join Filter" // "") | scan("[a-z_][a-z0-9_]*\\.[a-z_][a-z0-9_]*")]
      else [($j."Hash Cond" // $j."Merge Cond" // "") | scan("[a-z_][a-z0-9_]*\\.[a-z_][a-z0-9_]*")] end) | unique;
    def below: (.Plans // [])[] | select((."Parent Relationship" // "") | IN("SubPlan", "InitPlan") | not) |
      if ."Node Type" == "Aggregate" then empty elif (."Node Type" | IN("Hash Join", "Merge Join", "Nested Loop")) then ., below else below end;
    $nodes[] | select(."Node Type" == "Aggregate" and has("Actual Rows")) |
    [below | select((."Join Type" // "") == "Inner" and ((.Plans // []) | length) == 2) |
      ([(.Plans[0] | tot), (.Plans[1] | tot)] | min) as $in | tot as $o |
      select($in > 0 and $o > $in * 1.1) | {k: keys(.), i: $in, o: $o}] as $amp |
    [range(0; $amp | length) as $i | range($i + 1; $amp | length) as $j |
      select(([$amp[$i].k[] | . as $x | $amp[$j].k | index([$x])] | map(select(. != null)) | length) > 0) | [$i, $j]] |
    first // empty | . as [$i, $j] |
    out("FANOUT"; "pg"; ""; (($amp[$i].k + $amp[$j].k) | unique | join(" = "));
        (($amp[$j].i | rr) + "→" + ($amp[$j].o | rr) + "、" + ($amp[$i].i | rr) + "→" + ($amp[$i].o | rr)); "") )
elif type == "object" and has("query_block") then
  ( [.. | objects | select(has("table_name") and ((.table_name | tostring) | startswith("<") | not) and (.access_type == "ALL" or .access_type == "index") and .attached_condition != null)] | .[] |
    (if has("r_rows") then (((.r_rows | num) // 0) * ((.r_loops | num) // 1)) else ((.rows_examined_per_scan // .rows) | num) end) as $r | select($r | big) |
    (.attached_condition | nc) as $c | .table_name as $t |
    scanpats("v1"; $t; $c; $r; ($c | myfuncs($t)); ($c | mylikes($t)); ($c | mycols($t)); (if .access_type == "ALL" then "全表扫描" else "整段扫描索引" end)) ),
  ( . as $root | [paths(type == "object" and .dependent == true and has("query_block"))] | .[] | . as $p | ($root | getpath($p)) as $q |
    ({select_list_subqueries: "SELECT 列表", attached_subqueries: "WHERE / 关联条件", having_subqueries: "HAVING", order_by_subqueries: "ORDER BY", group_by_subqueries: "GROUP BY"}[$p[-2] | tostring] // "子查询") as $loc |
    ([$q.query_block | .. | objects | select(has("table_name") and (.access_type == "ALL" or .access_type == "index")) |
      .table_name + " 每次" + (if .access_type == "ALL" then "全表扫描" else "整段扫描索引" end) + (((.rows_examined_per_scan // .rows) | num) as $n | if $n == null then "" else "约 " + ($n | rr) + " 行" end)] | join("、")) as $inner |
    out("DEPSUB"; "v1"; ("select #" + ($q.query_block.select_id | tostring)); $loc; ""; $inner) )
elif type == "object" and ([.. | objects | select(has("operation"))] | length > 0) then
  . as $root |
  ( [[]] + [paths(type == "object")] | .[] | . as $p | ($root | getpath($p)) as $n |
    ($n.operation // "" | tostring) as $op |
    select(($op | startswith("Table scan on")) or ($op | test("^(Covering )?[Ii]ndex scan on "))) |
    (if ($p | length) >= 2 then ($root | getpath($p[:-2])) else null end) as $up |
    select(($up | type) == "object" and $up.access_type == "filter" and $up.condition != null) |
    (if ($n | has("actual_rows")) then ((($n.actual_rows | num) // 0) * (($n.actual_loops | num) // 1)) else ($n.estimated_rows | num) end) as $r | select($r | big) |
    ($up.condition | nc) as $c | ($n.alias // $n.table_name // "?") as $a |
    scanpats("v2"; ($n.table_name // "?"); $c; $r; ($c | myfuncs($a)); ($c | mylikes($a)); ($c | mycols($a)); (if ($op | startswith("Table scan on")) then "全表扫描" else "整段扫描索引" end)) ),
  ( [.. | objects | select(.subquery == true and .dependent == true)] | .[] |
    ((.heading // "") | capture("Select #(?<n>[0-9]+)").n // "?") as $sid |
    ({projection: "SELECT 列表", condition: "WHERE / 关联条件"}[.subquery_location // ""] // (.subquery_location // "子查询")) as $loc |
    ([.. | objects | select((.operation // "" | tostring) | test("^(Table scan on |(Covering )?[Ii]ndex scan on )")) |
      (.table_name // "?") + " 每次" + (if (.operation | startswith("Table")) then "全表扫描" else "整段扫描索引" end) +
      ((if has("actual_rows") then (.actual_rows | num) else (.estimated_rows | num) end) as $n | if $n == null then "" else "约 " + ($n | rr) + " 行" end)] | join("、")) as $inner |
    out("DEPSUB"; "v2"; ("select #" + $sid); $loc; (if has("actual_loops") then (.actual_loops | rr) else "" end); $inner) ),
  ( [.. | objects | select(.access_type == "limit" and ((.limit_offset | num) // 0) >= 10000)] | .[] |
    ([.. | objects | .table_name? // empty] | first // "?") as $t |
    out("OFFSET"; "v2"; $t; (.limit_offset | num | rr); ""; "") )
else empty end
'

# SHOW WARNINGS 的输出（表格、制表符、\G 竖排都行）：认出 1739「因类型或排序规则转换用不上索引」
# 整份文件都是 SHOW WARNINGS 的输出（表头、分隔线、Note / Warning / Error 行、\G 的 Level / Code / Message 行、行数尾行）才算；
# 夹着 EXPLAIN 表头、文本格式 EXPLAIN 或 JSON 的不算——那样 EXPLAIN 部分没被检查过，不能当成干净的放过
only_warnings() {
    local t=$'\t'
    ! tr -d '\r' < "$1" | grep -Ev "^[[:space:]]*$|^\+[-+]+\+$|^\|[[:space:]]*(Level|Note|Warning|Error)[[:space:]]*\||^(Level|Note|Warning|Error)${t}|^\*+ [0-9]+\. row \*+$|^[[:space:]]*(Level|Code):|^[[:space:]]*Message:|^[0-9]+ rows? in set|^Empty set" | grep -q .
}
is_warnings() { grep -Eq '(^|[|[:space:]])(Note|Warning|Error)[[:space:]|]+[0-9]{4}([[:space:]|]|$)|^[[:space:]]*Code:[[:space:]]*[0-9]{4}' "$1"; }

found=0      # 超阈值的全表扫描
nocond=0     # 其中没有过滤条件的（整表都要读，建索引帮不上）
alias_v1=0   # 超阈值的项里来自 MySQL v1 / MariaDB 格式的（表名是别名）
idx_found=0  # 超阈值的整段索引扫描
sort_found=0 # 排序前要读的行数超阈值
unknown=0    # 判断不了的
conv_found=0 # SHOW WARNINGS 里确认用不上索引的（1739）
small=""     # 小表，列出但忽略
rows_md=""
notes=""
hints=""     # 关联诊断
nhint=0
hint() { hints="${hints}- 🔗 $1"$'\n'; nhint=$((nhint + 1)); }
pats=""      # 写法诊断
npat=0
pat() { pats="${pats}- 🐢 $1"$'\n'; npat=$((npat + 1)); }
dfail=""     # 诊断没做完的（jq 报错）：只作提示的部分也不能静默变成「没有提示」
ndfail=0
diagfail() {  # $1 = 诊断名，$2 = jq 的 stderr 文件
    local msg; msg="$(head -n 1 "$2" 2>/dev/null | tr -d '\r')"
    dfail="${dfail}- ⚠️ ${name}：${1}没做完（jq 报错：${msg:-没有报错信息}），没查到的部分不等于没有这类问题"$'\n'
    ndfail=$((ndfail + 1))
}
for f in "${FILES[@]}"; do
    name="$(basename "$f")"
    mdname="${name//|/\\|}"   # 文件名里的 | 会弄乱 Markdown 表格
    spool=0; [ -f "$f" ] || spool=1
    case "$f" in /dev/*) spool=1 ;; esac   # /dev/stdin 重定向自文件时 -f 也为真，但重新打开会从当前偏移读
    if [ "$spool" = 1 ]; then
        # 管道 / 进程替换只能读一次，而下面要读好几遍
        cat "$f" > "$SPOOL/in" 2>/dev/null || { echo "读不了文件：$f" >&2; exit 2; }
        f="$SPOOL/in"
    fi
    # 空文件：jq 读空输入不报错、什么也不输出，会被当成「没有问题」。多半是导出 EXPLAIN 的命令没跑成
    # （变量没展开、连错库、重定向写错），Java + MySQL 真机评审时就这样报过一次「通过」。
    # 紧跟在 EXPLAIN 之后的 SHOW WARNINGS 至少有一条 1003，也不会是空的
    if ! grep -q '[^[:space:]]' "$f"; then
        unknown=$((unknown + 1))
        echo "· ${name}：空文件——多半是导出 EXPLAIN 的命令没跑成，检查导出命令后重导" >&2
        notes="${notes}- ⚠️ ${name}：空文件，无法判定（导出 EXPLAIN 的命令没跑成）"$'\n'
        continue
    fi
    # jq 逐份读文件里的 JSON：前面某一份报错、最后一份正常时退出码照样是 0，所以 stderr 有内容也算出错
    out="$(jq -r --argjson min "$MIN" "$JQ" "$f" 2>"$SPOOL/main.err")"; jrc=$?
    if [ "$jrc" -ne 0 ] && [ ! -s "$SPOOL/main.err" ]; then echo "jq 退出 ${jrc}、没有报错信息" > "$SPOOL/main.err"; fi
    jerr="$(head -n 1 "$SPOOL/main.err" | tr -d '\r')"
    if [ "$jrc" -ne 0 ] && [ -z "$out" ]; then
        if is_warnings "$f"; then
            # 竖排（\G）时 Code 和 Message 分在两行，只认 Message 原文
            while IFS=$'\x1f' read -r w_idx w_col; do
                [ -n "$w_idx" ] || continue
                conv_found=$((conv_found + 1))
                rows_md="${rows_md}| ${mdname} | — | 用不上索引（1739） | — | SHOW WARNINGS | 索引 \`${w_idx}\`，列 \`${w_col}\` |"$'\n'
            done <<< "$(sed -nE "s/.*Cannot use [a-z]+ access on index '([^']+)' due to type or collation conversion on field '([^']+)'.*/\1$(printf '\037')\2/p" "$f")"
            if ! only_warnings "$f"; then
                unknown=$((unknown + 1))
                echo "· ${name}：文件里混着 SHOW WARNINGS 以外的内容（EXPLAIN 表头、文本格式 EXPLAIN 或 JSON），EXPLAIN 部分没法检查。请把 EXPLAIN FORMAT=JSON 和 SHOW WARNINGS 分开存成两个文件" >&2
                notes="${notes}- ⚠️ ${name}：SHOW WARNINGS 输出里混着别的内容，无法判定（把 EXPLAIN JSON 和 SHOW WARNINGS 分开存成两个文件，各自检查）"$'\n'
            fi
            continue
        fi
        unknown=$((unknown + 1))
        if jq -e . "$f" >/dev/null 2>&1; then
            # 是 JSON，只是结构认不出（字段类型不对、版本不认识的写法）：别说成「不是 JSON」，把 jq 的原话给出来
            echo "· ${name}：是 JSON，但结构认不出（jq 报错：${jerr}）" >&2
            notes="${notes}- ⚠️ ${name}：是 JSON，但结构认不出，无法判定（jq 报错：${jerr}）"$'\n'
        else
            echo "· ${name}：不是 JSON。文本格式的 EXPLAIN 看不出结构，请改用 MySQL 的 EXPLAIN FORMAT=JSON 或 PostgreSQL 的 EXPLAIN (ANALYZE, FORMAT JSON)" >&2
            notes="${notes}- ⚠️ ${name}：不是 JSON，无法判定（改用 FORMAT=JSON 输出）"$'\n'
        fi
        continue
    fi
    if [ -s "$SPOOL/main.err" ]; then
        # 读到一半报错：已经读出来的照常报，这个文件整体按无法判定算
        unknown=$((unknown + 1))
        echo "· ${name}：读到一半报错（jq 报错：${jerr}），后面的部分没检查" >&2
        notes="${notes}- ⚠️ ${name}：读到一半报错，没检查完，无法判定（jq 报错：${jerr}）"$'\n'
    fi
    while IFS=$'\x1f' read -r tbl rows src cond kind how; do
        [ -n "$tbl" ] || continue  # 主检查没输出时 here-string 给一行空行，关联诊断照常往下走
        if [ "$tbl" = "FORMAT" ]; then
            unknown=$((unknown + 1))
            echo "· ${name}：${rows}" >&2
            notes="${notes}- ⚠️ ${name}：${rows}，无法判定"$'\n'
            continue
        fi
        case "$how" in
            INDEX) what="整段扫描索引"; lim="$MIN" ;;
            SORT)  what="排序"; [ "$kind" = pg ] || what="排序（filesort）"; lim="$SORT_MIN" ;;
            *)     what="全表扫描"; lim="$MIN" ;;
        esac
        if [ -z "$rows" ]; then
            unknown=$((unknown + 1))
            if [ "$src" = "LIMIT 折算" ]; then
                notes="${notes}- ⚠️ ${name} 的 ${tbl}：整段扫描索引、边扫边过滤，预估行数是按 LIMIT 折算的——实际要读多少取决于过滤条件在索引顺序上的分布，看不出来。改用 EXPLAIN ANALYZE 导出 JSON 再查（MySQL 8.3+ 先 \`SET explain_json_format_version = 2\`）"$'\n'
            elif [ "$src" = "LIMIT 无 ANALYZE" ]; then
                notes="${notes}- ⚠️ ${name} 的 ${tbl}：全表扫描直接位于 LIMIT 下，不带 ANALYZE 时读多少行由 LIMIT 决定，预估的整表行数说明不了问题，看不出来。改用 EXPLAIN ANALYZE 导出 JSON 再查（MySQL 8.3+ 先 \`SET explain_json_format_version = 2\` 再 EXPLAIN ANALYZE FORMAT=JSON；PostgreSQL 用 EXPLAIN (ANALYZE, FORMAT JSON)）"$'\n'
            elif [ "$src" = "PG 无 ANALYZE" ]; then
                notes="${notes}- ⚠️ ${name} 的 ${tbl}：PostgreSQL 不带 ANALYZE 且有过滤条件，Plan Rows 是过滤后的行数，看不出要读多少——改用 EXPLAIN (ANALYZE, FORMAT JSON) 再查"$'\n'
            else
                notes="${notes}- ⚠️ ${name} 的 ${tbl}：${what}，但 EXPLAIN 里没有行数，看不出有多大"$'\n'
            fi
            continue
        fi
        if [ "$rows" -lt "$lim" ]; then
            [ "$how" = ALL ] && small="${small}${small:+、}${tbl}（${rows} 行，低于阈值 ${MIN}）"
            continue
        fi
        case "$how" in
            INDEX) idx_found=$((idx_found + 1)) ;;
            SORT)  sort_found=$((sort_found + 1)) ;;
            *)     found=$((found + 1))
                   # 只剩关联列的 is not null（MySQL 自动加的）等于没有过滤条件
                   [ -z "$(printf '%s' "$cond" | sed -E 's/[A-Za-z0-9_$.]+ is not null//g; s/and|[()[:space:]]//g')" ] && nocond=$((nocond + 1)) ;;
        esac
        [ "$kind" = v1 ] && alias_v1=1
        c=""; [ -n "$cond" ] && c="\`${cond}\`"
        rows_md="${rows_md}| ${mdname} | ${tbl} | ${what} | ${rows} | ${src} | ${c} |"$'\n'
    done <<< "$out"
    pout="$(jq -r --argjson min "$MIN" "$JQP" "$f" 2>"$SPOOL/diag.err")" || : > "$SPOOL/diag.rc"
    { [ -f "$SPOOL/diag.rc" ] || [ -s "$SPOOL/diag.err" ]; } && diagfail "写法诊断" "$SPOOL/diag.err"; rm -f "$SPOOL/diag.rc"
    while IFS=$'\x1f' read -r pk pf pt pa pb pc; do
        my=1; [ "$pf" = pg ] && my=0
        rows=""; [ -n "$pc" ] && rows="（${pc} 行）"
        case "$pk" in
            FUNC)
                if [ "$my" = 1 ]; then
                    dnote=""; case "$pa" in *" as date)"*) dnote="（DATE(列) 在 MySQL 计划里显示成 cast(列 as date)）" ;; esac
                    pat "列上套了函数：${name} 的 ${pt} 是${pb}${rows}，条件 \`${pa}\` 把列包进函数，这一列上的索引用不上${dnote}。把函数挪到常量一侧：DATE(created_at) = '2025-06-01' 写成 created_at >= '2025-06-01' AND created_at < '2025-06-02'；LOWER(email) = 'x' 在默认不区分大小写的排序规则下直接写 email = 'x'。非套不可时 MySQL 8.0.13+ 建函数索引，如 ALTER TABLE users ADD INDEX ((LOWER(email)))，查询原样写"
                else
                    pat "列上套了函数：${name} 的 ${pt} 是${pb}${rows}，条件 \`${pa}\` 把列包进函数，这一列上的普通索引用不上。把函数挪到常量一侧：date(created_at) = '2025-06-01' 写成 created_at >= '2025-06-01' AND created_at < '2025-06-02'；非套不可时建表达式索引，如 CREATE INDEX ON users (lower(name))，查询里的表达式要与索引一字不差"
                fi ;;
            LIKE)
                if [ "$my" = 1 ]; then
                    pat "前导通配：${name} 的 ${pt} 是${pb}${rows}，条件 \`${pa}\` 以 % 开头，B-tree 索引只能按前缀找，用不上。能改成前缀匹配（'abc%'）就改；只要后缀匹配时加一列倒序的生成列并建索引（name_rev VARCHAR(50) AS (REVERSE(name)) STORED），查 name_rev LIKE '54321%'；要包含匹配用 FULLTEXT 索引（中文加 WITH PARSER ngram）配 MATCH … AGAINST"
                else
                    pat "前导通配：${name} 的 ${pt} 是${pb}${rows}，条件 \`${pa}\` 以 % 开头（~~ 是 LIKE、~~* 是 ILIKE），B-tree 索引用不上。能改成前缀匹配（'abc%'）就改；要后缀 / 包含匹配时装 pg_trgm 建 GIN 索引：CREATE EXTENSION pg_trgm; CREATE INDEX ON users USING gin (name gin_trgm_ops)，原句不用改"
                fi ;;
            ORSCAN)
                if [ "$my" = 1 ]; then
                    pat "OR 跨列落到全表扫描：${name} 的 ${pt}${rows}，条件 \`${pa}\` 用 OR 连了 ${pb} 几列，只要有一列没有能用的索引，整个条件就只能逐行判断。给 OR 两边的列都建索引，优化器会改走 index_merge（union / sort_union，分别查两个索引再按行号合并）；或拆成 UNION（两段各走各的索引，UNION 去重，确定不重复时用 UNION ALL）"
                else
                    pat "OR 跨列落到全表扫描：${name} 的 ${pt}${rows}，条件 \`${pa}\` 用 OR 连了 ${pb} 几列，只要有一列没有能用的索引，整个条件就只能逐行判断。给 OR 两边的列都建索引，优化器会改走 BitmapOr（两个索引各查一遍再合并）；或拆成 UNION"
                fi ;;
            DEPSUB)
                n=""; [ -n "$pb" ] && n="，实测执行了 ${pb} 次"
                inner=""; [ -n "$pc" ] && inner="；子查询里 ${pc}"
                pat "依赖子查询：${name} 的 ${pt}（在 ${pa}）引用了外层的列，外层每出一行就执行一次${n}${inner}。改写成关联：子查询按关联列 GROUP BY 先算一遍，作派生表 LEFT JOIN 回来（SELECT u.id, COALESCE(c.n, 0) FROM users u LEFT JOIN (SELECT user_id, COUNT(*) n FROM coupons GROUP BY user_id) c ON c.user_id = u.id）；EXISTS / IN 的可改成 JOIN 或半连接写法。至少给子查询里的关联列建索引，让每次执行变成一次索引查找" ;;
            SUBPLAN)
                n=""; [ -n "$pb" ] && n="，实测执行了 ${pb} 次"
                inner=""; [ -n "$pc" ] && inner="；子查询里 ${pc}"
                pat "相关子查询：${name} 的 ${pt} 引用了外层的列，外层每出一行就执行一次${n}${inner}。改写成关联：子查询按关联列 GROUP BY 先算一遍，作派生表 LEFT JOIN 回来（LEFT JOIN (SELECT user_id, count(*) AS n FROM coupons GROUP BY user_id) c ON c.user_id = u.id）；EXISTS / IN 的 PostgreSQL 多半会自己转成半连接，转不了的改写成 JOIN。至少给子查询里的关联列建索引" ;;
            OFFSET)
                pat "深分页：${name} 的 OFFSET 是 ${pa}，要先按顺序读出 ${pt} 的前 ${pa} 行再丢掉，越往后翻越慢。改成游标分页：记住上一页最后一行的排序列和 id，下一页写 WHERE created_at >= ? AND (created_at > ? OR id > ?) ORDER BY created_at, id LIMIT 20（MySQL 的 (created_at, id) > (?, ?) 行比较走不了索引区间，要拆开写）；必须按页码跳转时，先在覆盖索引上取这一页的 id 再关联回表（延迟关联），能少读回表的行，但跳过的索引项照样要读" ;;
            NLOOP)
                m="${pb%%/*}"; loops="${pb#*/}"
                if [ "$m" = 实测 ]; then times="实测外层 ${loops} 行、内层共读 ${pc} 行"; else times="外层预估 ${loops} 行、内层至少要读 ${pc} 行"; [ "$loops" = 1 ] && times="${times}——预估外层只有 1 行才选了嵌套循环，多个相关条件或表达式条件没有统计信息时这个预估常常偏小，用 EXPLAIN (ANALYZE) 看内层的 Actual Loops"; fi
                if [ -n "$pt" ]; then what="嵌套循环的内层 ${pt} 是全表扫描，外层每出一行就把它整表扫一遍"; else what="嵌套循环的内层要和外层每一行两两比对"; fi
                orc=""; [ -n "$pa" ] && orc="。关联条件 \`${pa}\` 里有 OR，哈希连接、归并连接和索引都用不上，拆成两段等值关联再 UNION"
                pat "嵌套循环反复扫内层：${name} 的${what}（${times}）${orc}。给内层的关联列建索引，内层就变成按索引逐行取；外层预估偏小的，用 CREATE STATISTICS 给相关的列建扩展统计，或把表达式条件改成能用上统计信息的写法" ;;
            FANOUT)
                pat "扇出（实测）：${name} 的一次聚合下面有两次内连接都把行数放大了（${pb} 行），而且关联键是同一组相等的列（${pa}）——每个父行按两张子表的行数相乘，SUM / COUNT 被重复计算，读的行也成倍增加。子表各自先按关联列汇总再关联（CROSS JOIN LATERAL (SELECT sum(qty) FROM order_items WHERE order_id = o.id)，或派生表 GROUP BY 关联列），或拆成几条查询" ;;
        esac
    done <<< "$pout"
    jout="$(jq -r --argjson min "$MIN" "$JQJ" "$f" 2>"$SPOOL/diag.err")" || : > "$SPOOL/diag.rc"
    { [ -f "$SPOOL/diag.rc" ] || [ -s "$SPOOL/diag.err" ]; } && diagfail "关联诊断" "$SPOOL/diag.err"; rm -f "$SPOOL/diag.rc"
    [ -n "$jout" ] || continue
    while IFS=$'\x1f' read -r jk jf jt ja jb; do
        case "$jk" in
            NOKEY)
                if [ "$jf" = pg ]; then
                    hint "关联列缺索引：${name} 的 ${jt} 整表读进哈希连接（${jb%%/*} 行），另一侧只有约 ${jb#*/} 行，按 ${ja} 关联。给 ${jt}.${ja} 建索引，优化器就能改成按索引逐行取，不必整表读。已经有索引的，是优化器估算整表读更便宜（另一侧行数预估偏大时常见），先 SET enable_hashjoin = off 对比实测耗时再定"
                else
                    hint "关联列缺索引：${name} 的 ${jt} 整表读了 ${jb} 行，条件只剩 MySQL 自动给关联列加的 \`${ja} is not null\`——${jt} 是被关联的一侧，${ja} 上没有能用的索引。给 ${jt}.${ja} 建索引（联合索引里放最左），优化器就能先按别的条件筛出少量行、再按索引逐行关联"
                fi ;;
            CONVIDX)
                hint "关联列有索引却没拿来查找：${name} 的 ${jt} 整段扫描了索引 ${jb#*/}（${jb%%/*} 行），条件只剩 \`${ja} is not null\`。多半是关联列两边类型或字符集 / 排序规则不一致（utf8mb3 对 utf8mb4、字符串对整数）。EXPLAIN 之后紧接着执行 SHOW WARNINGS，把输出存成文件一起交给本脚本，报 1739 就是确认了。修法：两边改成同类型、同字符集与排序规则" ;;
            CAST)
                ex='o.user_code = CAST(u.id AS CHAR)'; [ "$jf" = pg ] && ex='o.user_code = u.id::text'
                hint "条件里对列做了类型转换：${name} 的 \`${ja}\`——被转换那一侧的索引用不上。多半是关联列两边类型不一致（字符串对整数、整数对小数），把两边改成同类型；改不了表结构时把转换挪到另一侧（如 \`${ex}\`）" ;;
            TMPSORT)
                if [ -n "$ja" ]; then
                    hint "关联之后才排序：${name} 按 ${ja} 排序，这一列不在驱动表 ${jt} 上，要先把整个关联结果做出来再排。改成按驱动表的列排序；或者先在驱动表上按条件和顺序取出这一页的 id，再关联其它表取字段"
                else
                    hint "关联之后才排序：${name} 要把关联结果整个写进临时表再 filesort（驱动表是 ${jt}），多半是 ORDER BY / GROUP BY 用了非驱动表的列。改成按驱动表的列排序；或者先在驱动表上按条件和顺序取出这一页的 id，再关联其它表取字段"
                fi ;;
            FANOUT)
                hint "可能扇出：${name} 在一次聚合里按非唯一索引关联了 ${jt}——如果它们都是一对多的子表，每个父行会按各子表行数相乘，COUNT / SUM 被放大、读的行数成倍增加。子表各自先按关联列汇总（派生表 GROUP BY 关联列，或标量子查询）再关联，或拆成几条查询。这些关联其实是多对一的话，可以忽略" ;;
        esac
    done <<< "$jout"
done

echo "EXPLAIN 检查：${#FILES[@]} 个文件，全表扫描 / 整段扫描索引阈值 ${MIN} 行，排序阈值 ${SORT_MIN} 行"
echo ""
total=$((found + idx_found + sort_found + conv_found))
if [ "$total" -gt 0 ]; then
    echo "| 文件 | 表 | 扫描方式 | 行数 | 依据 | 条件 |"
    echo "|---|---|---|---:|---|---|"
    printf '%s' "$rows_md"
    echo ""
fi
[ -n "$notes" ] && printf '%s' "$notes"
[ -n "$small" ] && echo "- 小表全表扫描，忽略：${small}"
[ -n "$dfail" ] && printf '%s' "$dfail"
if [ "$nhint" -gt 0 ]; then
    echo ""
    echo "关联诊断（${nhint} 条，按 EXPLAIN 的结构推断原因，只作提示，不单独决定退出码）："
    printf '%s' "$hints"
    echo ""
fi
if [ "$npat" -gt 0 ]; then
    [ "$nhint" -gt 0 ] || echo ""
    echo "写法诊断（${npat} 条，按条件写法与计划结构推断原因，只作提示，不单独决定退出码）："
    printf '%s' "$pats"
    echo ""
fi
if [ "$total" -gt 0 ]; then
    # v1 格式（MariaDB 同构）只有 table_name，写的是查询里的别名；ORM 几乎总起别名，光看 o1_0 不知道该给哪张表建索引
    [ "$alias_v1" -eq 1 ] && echo "- v1 格式里「表」是查询里的别名（如 Hibernate 的 o1_0，没写别名时就是表名）：对照原句的 FROM 找真实表名；MySQL 8.3+ 可先执行 \`SET explain_json_format_version = 2\` 再导出，v2 带真实表名"
    if [ "$npat" -gt 0 ]; then
        echo "- 关联诊断 / 写法诊断已点名原因的表，以诊断为准；下面几条是通用建议"
    elif [ "$nhint" -gt 0 ]; then
        echo "- 关联诊断已点名原因的表，以关联诊断为准；下面几条是通用建议"
    fi
    [ "$nocond" -gt 0 ] && echo "- 其中 ${nocond} 处全表扫描没有过滤条件（只剩关联列的 is not null 也算）：整表都要读，建索引帮不上。分页列表先取出这一页再关联、聚合（不要聚合全表再 LIMIT）；确实要全量的（报表、批处理）在查询清单里写明"
    # 真机实测：ORDER BY … LIMIT 让优化器改走排序列的索引、整段倒扫边扫边过滤，窗口落在老数据时要先跨过之后的全部数据（500 万订单读 238 万行）
    [ "$idx_found" -gt 0 ] && echo "- 整段扫描索引 ${idx_found} 处：多半是 ORDER BY … LIMIT 让优化器改走排序列的索引、边扫边过滤，过滤条件挑中的行越靠后读得越多。让 WHERE 条件用上索引区间（联合索引等值列在前、排序列在后），必要时用索引提示固定成区间扫描"
    # InnoDB 二级索引末尾隐含主键：(created_at) 等于 (created_at, id)，(created_at, status, …) 就不再能免排序 ORDER BY created_at, id
    [ "$sort_found" -gt 0 ] && echo "- 排序前要读的行数超过 ${SORT_MIN} 行 ${sort_found} 处：分页列表让索引顺序直接满足 ORDER BY（联合索引列顺序与 ORDER BY 一致；InnoDB 二级索引末尾隐含主键，覆盖索引多带的列会打断这个顺序）；报表聚合确实要排序的在查询清单里写明。预估行数不考虑 LIMIT，排序节点上面有 LIMIT 时以 EXPLAIN ANALYZE 为准"
    if [ "$found" -gt 0 ] && [ "$nocond" -lt "$found" ]; then
        echo "❌ ${found} 处全表扫描超过 ${MIN} 行：有过滤条件的给条件列建索引（注意联合索引的最左前缀），或在查询清单里写明这是有意的全量查询（报表、批处理）"
    elif [ "$found" -gt 0 ]; then
        echo "❌ ${found} 处全表扫描超过 ${MIN} 行，都没有过滤条件（处理方式见上）"
    fi
    [ "$idx_found" -gt 0 ] && echo "❌ ${idx_found} 处整段扫描索引超过 ${MIN} 行"
    [ "$sort_found" -gt 0 ] && echo "❌ ${sort_found} 处排序前要读超过 ${SORT_MIN} 行"
    [ "$conv_found" -gt 0 ] && echo "❌ ${conv_found} 处 SHOW WARNINGS 报 1739：索引因关联列类型或字符集 / 排序规则转换用不上。把两边的列改成同类型、同字符集与排序规则"
    exit 1
fi
if [ "$unknown" -gt 0 ]; then
    echo "⚠️ ${unknown} 处无法判定——这不等于没问题"
    exit 3
fi
extra=""
[ "$nhint" -gt 0 ] && extra="${nhint} 条关联诊断"
[ "$npat" -gt 0 ] && extra="${extra}${extra:+、}${npat} 条写法诊断"
[ "$ndfail" -gt 0 ] && extra="${extra}${extra:+、}${ndfail} 处诊断没做完"
echo "✅ 没有超过 ${MIN} 行的全表扫描、整段扫描索引，也没有超过 ${SORT_MIN} 行的排序${extra:+（另有 ${extra}，见上）}"
exit 0
