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
#         3 无法判定（认不出格式、文本格式的 EXPLAIN、不带 ANALYZE 又有过滤条件）——不是「没问题」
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

found=0      # 超阈值的全表扫描
nocond=0     # 其中没有过滤条件的（整表都要读，建索引帮不上）
alias_v1=0   # 超阈值的项里来自 MySQL v1 / MariaDB 格式的（表名是别名）
idx_found=0  # 超阈值的整段索引扫描
sort_found=0 # 排序前要读的行数超阈值
unknown=0    # 判断不了的
small=""     # 小表，列出但忽略
rows_md=""
notes=""
for f in "${FILES[@]}"; do
    name="$(basename "$f")"
    if ! out="$(jq -r --argjson min "$MIN" "$JQ" "$f" 2>/dev/null)"; then
        unknown=$((unknown + 1))
        echo "· ${name}：不是 JSON。文本格式的 EXPLAIN 看不出结构，请改用 MySQL 的 EXPLAIN FORMAT=JSON 或 PostgreSQL 的 EXPLAIN (ANALYZE, FORMAT JSON)" >&2
        notes="${notes}- ⚠️ ${name}：不是 JSON，无法判定（改用 FORMAT=JSON 输出）"$'\n'
        continue
    fi
    [ -n "$out" ] || continue
    while IFS=$'\x1f' read -r tbl rows src cond kind how; do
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
            *)     found=$((found + 1)); [ -z "$cond" ] && nocond=$((nocond + 1)) ;;
        esac
        [ "$kind" = v1 ] && alias_v1=1
        c=""; [ -n "$cond" ] && c="\`${cond}\`"
        rows_md="${rows_md}| ${name} | ${tbl} | ${what} | ${rows} | ${src} | ${c} |"$'\n'
    done <<< "$out"
done

echo "EXPLAIN 检查：${#FILES[@]} 个文件，全表扫描 / 整段扫描索引阈值 ${MIN} 行，排序阈值 ${SORT_MIN} 行"
echo ""
total=$((found + idx_found + sort_found))
if [ "$total" -gt 0 ]; then
    echo "| 文件 | 表 | 扫描方式 | 行数 | 依据 | 条件 |"
    echo "|---|---|---|---:|---|---|"
    printf '%s' "$rows_md"
    echo ""
fi
[ -n "$notes" ] && printf '%s' "$notes"
[ -n "$small" ] && echo "- 小表全表扫描，忽略：${small}"
if [ "$total" -gt 0 ]; then
    # v1 格式（MariaDB 同构）只有 table_name，写的是查询里的别名；ORM 几乎总起别名，光看 o1_0 不知道该给哪张表建索引
    [ "$alias_v1" -eq 1 ] && echo "- v1 格式里「表」是查询里的别名（如 Hibernate 的 o1_0，没写别名时就是表名）：对照原句的 FROM 找真实表名；MySQL 8.3+ 可先执行 \`SET explain_json_format_version = 2\` 再导出，v2 带真实表名"
    [ "$nocond" -gt 0 ] && echo "- 其中 ${nocond} 处全表扫描没有过滤条件：整表都要读，建索引帮不上。分页列表先取出这一页再关联、聚合（不要聚合全表再 LIMIT）；确实要全量的（报表、批处理）在查询清单里写明"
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
    exit 1
fi
if [ "$unknown" -gt 0 ]; then
    echo "⚠️ ${unknown} 处无法判定——这不等于没问题"
    exit 3
fi
echo "✅ 没有超过 ${MIN} 行的全表扫描、整段扫描索引，也没有超过 ${SORT_MIN} 行的排序"
exit 0
