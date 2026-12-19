#!/usr/bin/env bash
# pdlc-explain.sh — 检查 EXPLAIN 的 JSON 输出里有没有大表全表扫描、整段扫描索引和大排序（只读，不连库）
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
[ "${#FILES[@]}" -gt 0 ] || usage
command -v jq >/dev/null 2>&1 || { echo "缺 jq，无法解析 EXPLAIN JSON（判定：无法判定）" >&2; exit 3; }
for f in "${FILES[@]}"; do
    [ -f "$f" ] && [ -r "$f" ] || { echo "读不了文件：$f" >&2; exit 2; }
done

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
if type == "array" and length > 0 and (.[0] | type) == "object" and (.[0] | has("Plan")) then
  [.[].Plan | .. | objects | select(has("Node Type"))] | .[] |
  if ."Node Type" == "Seq Scan" then
    ( if has("Actual Rows") then {r: pgrows, s: "实测"}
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
    row($ts[0].table_name; $n; (if ($ts[0] | has("r_rows")) then "实测" elif $n == null then "无行数" else "估算" end); null; "v1"; "SORT") )
elif type == "object" and ([.. | objects | select(has("operation"))] | length > 0) then
  . as $root | [paths(type == "object")] | .[] | . as $p | ($root | getpath($p)) as $n |
  ($n.operation // "" | tostring) as $op |
  # 过滤条件挂在上一层的 Filter 节点（路径 …, "inputs", i）
  (if ($p | length) >= 2 then ($root | getpath($p[:-2])) else null end) as $up |
  (if ($up | type) == "object" and $up.access_type == "filter" then $up.condition else null end) as $c |
  if ($op | startswith("Table scan on")) then
    ($n.table_name // ($op | ltrimstr("Table scan on ") | split(" ")[0])) as $t |
    select(($t | tostring) | startswith("<") | not) |
    ($n | v2rows) as $r |
    row($t; $r; (if $r == null then "无行数" elif ($n | has("actual_rows")) then "实测" else "估算" end); $c; "v2"; "ALL")
  elif ($op | test("^(Covering )?[Ii]ndex scan on ")) then
    ($n.table_name // "?") as $t | ($n | v2rows) as $r |
    if ($n | has("actual_rows") | not) and $c != null and ($r == null or $r < $min) then row($t; null; "LIMIT 折算"; $c; "v2"; "INDEX")
    else row($t; $r; (if $r == null then "无行数" elif ($n | has("actual_rows")) then "实测" else "估算" end); $c; "v2"; "INDEX") end
  elif $n.access_type == "sort" then
    ($n.inputs[0] // {}) as $in | ([$in | .. | objects | .table_name? // empty] | first // "?") as $t | ($in | v2rows) as $r |
    row($t; $r; (if $r == null then "无行数" elif ($in | has("actual_rows")) then "实测" else "估算" end); null; "v2"; "SORT")
  else empty end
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
#           也不看 Index Cond——出现在那里说明索引照样用上了）
#   TMPSORT MySQL 在关联之后才排序：v1 是临时表 + filesort（有 GROUP BY 的不算，按聚合结果排序本来就要先关联），
#           v2 是排序列不在驱动表上
#   FANOUT  MySQL 聚合查询里有两张以上按非唯一索引关联的表（可能是一对多扇出，结果会被放大）
# PostgreSQL 的计划看不出关系是一对多还是多对一，扇出和「关联后排序」只查 MySQL。
# shellcheck disable=SC2016  # jq 程序里的 $min 等是 jq 变量
JQJ='
def num: if . == null then null else (. | tonumber? // null) end;
def nc: gsub("`"; "");
def onlynn: (nc | gsub("[A-Za-z0-9_$.]+ is not null"; "") | gsub("\\band\\b|[()\\s]"; "")) == "";
def nncols: [nc | scan("([A-Za-z0-9_$]+) is not null") | .[0]] | unique | join("、");
def mycasts: [nc | scan("cast\\((?:[A-Za-z_][A-Za-z0-9_$]*\\.)+[A-Za-z_][A-Za-z0-9_$]* as [A-Za-z]+")] | map(. + ")");
def pgcasts: [scan("\\((?:[A-Za-z_][A-Za-z0-9_$]*\\.)?[A-Za-z_][A-Za-z0-9_$]*\\)::(?!text\\b|character varying|bpchar|character\\b|name\\b)[A-Za-z_][A-Za-z0-9_]*")];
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
    ($s | pgout) as $sr | ($o | pgout) as $or |
    select($sr != null and $or != null and $sr >= $min and $or * 10 <= $sr) |
    ($s.Alias // $s."Relation Name") as $a | ($j."Hash Cond" // "") as $hc |
    ([$hc | scan("\\b" + $a + "\\.([A-Za-z_][A-Za-z0-9_$]*)") | .[0]] | unique |
      map(select(. as $c | $hc | contains("(" + $a + "." + $c + ")::") | not)) | join("、")) as $c |
    select($c != "") | out("NOKEY"; "pg"; $s."Relation Name"; $c; (($sr | rr) + "/" + ($or | rr))) )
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
  ( select($nt >= 2 and $nf > 0) | [paths(type == "object")] | .[] | . as $p | ($root | getpath($p)) as $n |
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

# SHOW WARNINGS 的输出（表格、制表符、\G 竖排都行）：认出 1739「因类型或排序规则转换用不上索引」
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
for f in "${FILES[@]}"; do
    name="$(basename "$f")"
    # 空文件：jq 读空输入不报错、什么也不输出，会被当成「没有问题」。多半是导出 EXPLAIN 的命令没跑成
    # （变量没展开、连错库、重定向写错），Java + MySQL 真机评审时就这样报过一次「通过」。
    # 紧跟在 EXPLAIN 之后的 SHOW WARNINGS 至少有一条 1003，也不会是空的
    if ! grep -q '[^[:space:]]' "$f"; then
        unknown=$((unknown + 1))
        echo "· ${name}：空文件——多半是导出 EXPLAIN 的命令没跑成，检查导出命令后重导" >&2
        notes="${notes}- ⚠️ ${name}：空文件，无法判定（导出 EXPLAIN 的命令没跑成）"$'\n'
        continue
    fi
    if ! out="$(jq -r --argjson min "$MIN" "$JQ" "$f" 2>/dev/null)"; then
        if is_warnings "$f"; then
            # 竖排（\G）时 Code 和 Message 分在两行，只认 Message 原文
            while IFS=$'\x1f' read -r w_idx w_col; do
                [ -n "$w_idx" ] || continue
                conv_found=$((conv_found + 1))
                rows_md="${rows_md}| ${name} | — | 用不上索引（1739） | — | SHOW WARNINGS | 索引 \`${w_idx}\`，列 \`${w_col}\` |"$'\n'
            done <<< "$(sed -nE "s/.*Cannot use [a-z]+ access on index '([^']+)' due to type or collation conversion on field '([^']+)'.*/\1$(printf '\037')\2/p" "$f")"
            continue
        fi
        unknown=$((unknown + 1))
        echo "· ${name}：不是 JSON。文本格式的 EXPLAIN 看不出结构，请改用 MySQL 的 EXPLAIN FORMAT=JSON 或 PostgreSQL 的 EXPLAIN (ANALYZE, FORMAT JSON)" >&2
        notes="${notes}- ⚠️ ${name}：不是 JSON，无法判定（改用 FORMAT=JSON 输出）"$'\n'
        continue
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
        rows_md="${rows_md}| ${name} | ${tbl} | ${what} | ${rows} | ${src} | ${c} |"$'\n'
    done <<< "$out"
    jout="$(jq -r --argjson min "$MIN" "$JQJ" "$f" 2>/dev/null)" || jout=""
    [ -n "$jout" ] || continue
    while IFS=$'\x1f' read -r jk jf jt ja jb; do
        case "$jk" in
            NOKEY)
                if [ "$jf" = pg ]; then
                    hint "关联列缺索引：${name} 的 ${jt} 整表读进哈希连接（${jb%%/*} 行），另一侧只有约 ${jb#*/} 行，按 ${ja} 关联。给 ${jt}.${ja} 建索引，优化器就能改成按索引逐行取，不必整表读"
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
if [ "$nhint" -gt 0 ]; then
    echo ""
    echo "关联诊断（${nhint} 条，按 EXPLAIN 的结构推断原因，只作提示，不单独决定退出码）："
    printf '%s' "$hints"
    echo ""
fi
if [ "$total" -gt 0 ]; then
    # v1 格式（MariaDB 同构）只有 table_name，写的是查询里的别名；ORM 几乎总起别名，光看 o1_0 不知道该给哪张表建索引
    [ "$alias_v1" -eq 1 ] && echo "- v1 格式里「表」是查询里的别名（如 Hibernate 的 o1_0，没写别名时就是表名）：对照原句的 FROM 找真实表名；MySQL 8.3+ 可先执行 \`SET explain_json_format_version = 2\` 再导出，v2 带真实表名"
    [ "$nhint" -gt 0 ] && echo "- 关联诊断已点名原因的表，以关联诊断为准；下面几条是通用建议"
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
echo "✅ 没有超过 ${MIN} 行的全表扫描、整段扫描索引，也没有超过 ${SORT_MIN} 行的排序${nhint:+}$([ "$nhint" -gt 0 ] && echo "（另有 ${nhint} 条关联诊断，见上）")"
exit 0
