#!/usr/bin/env bash
# pdlc-explain.sh — 检查 EXPLAIN 的 JSON 输出里有没有「大表全表扫描」（只读，不连库）
#
# 用法：pdlc-explain.sh [--min-rows N] <explain.json>...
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
# 扫描行数低于 --min-rows（默认 1000）的全表扫描视为小表，列出来但不算问题。
#
# 退出码：0 没有超阈值的全表扫描（且每个都判断得了）
#         1 有超阈值的全表扫描
#         2 用法错误 / 文件读不了
#         3 无法判定（认不出格式、文本格式的 EXPLAIN、PostgreSQL 无 ANALYZE 带过滤条件）——不是「没问题」
# 依赖 jq；兼容 macOS 自带的 bash 3.2。
set -u

usage() { echo "用法：pdlc-explain.sh [--min-rows N] <explain.json>..." >&2; exit 2; }

MIN=1000
FILES=()
while [ $# -gt 0 ]; do
    case "$1" in
        --min-rows) [ $# -ge 2 ] || usage; MIN="$2"; shift 2 ;;
        -h|--help)  usage ;;
        --)         shift; while [ $# -gt 0 ]; do FILES+=("$1"); shift; done ;;
        -*)         echo "未知参数：$1" >&2; usage ;;
        *)          FILES+=("$1"); shift ;;
    esac
done
case "$MIN" in ''|*[!0-9]*) echo "--min-rows 要是非负整数：$MIN" >&2; exit 2 ;; esac
[ "${#FILES[@]}" -gt 0 ] || usage
command -v jq >/dev/null 2>&1 || { echo "缺 jq，无法解析 EXPLAIN JSON（判定：无法判定）" >&2; exit 3; }
for f in "${FILES[@]}"; do
    [ -f "$f" ] && [ -r "$f" ] || { echo "读不了文件：$f" >&2; exit 2; }
done

# 每个全表扫描节点输出一行：表名、扫描行数（空 = 判断不了）、依据、条件、格式（pg / v1 / v2），用 \x1f 分隔；认不出格式输出 FORMAT、原因
# 条件去掉反引号、转义 |，免得弄乱 Markdown 表格
# （不用 tab：IFS 是空白字符时 read 会把连续分隔符合并，空字段就丢了）
# shellcheck disable=SC2016  # jq 程序里的 $r 是 jq 变量
JQ='
def num: if . == null then null else (. | tonumber? // null) end;
def row(t; r; s; c; k): [t, (if r == null then "" else (r | round | tostring) end), s, (c // "" | gsub("[\n\t\u001f]"; " ") | gsub("`"; "") | gsub("\\|"; "\\|")), k] | join("\u001f");
if type == "array" and length > 0 and (.[0] | type) == "object" and (.[0] | has("Plan")) then
  [.[].Plan | .. | objects | select(."Node Type" == "Seq Scan")] | .[] |
  ( if has("Actual Rows") then
      {r: (((."Actual Rows" // 0) + (."Rows Removed by Filter" // 0)) * (."Actual Loops" // 1)), s: "实测"}
    elif has("Filter") | not then {r: ."Plan Rows", s: "估算"}
    else {r: null, s: "PG 无 ANALYZE"} end ) as $r |
  row(."Relation Name" // "?"; $r.r; $r.s; .Filter; "pg")
elif type == "object" and has("query_block") then
  [.. | objects | select(has("table_name") and .access_type == "ALL" and ((.table_name | tostring) | startswith("<") | not))] | .[] |
  ( if has("r_rows") then {r: (((.r_rows | num) // 0) * ((.r_loops | num) // 1)), s: "实测"}
    else {r: ((.rows_examined_per_scan // .rows) | num), s: "估算"} end ) as $r |
  row(.table_name; $r.r; (if $r.r == null then "无行数" else $r.s end); .attached_condition; "v1")
elif type == "object" and ([.. | objects | select(has("operation"))] | length > 0) then
  . as $root | [paths(type == "object")] | .[] | . as $p | ($root | getpath($p)) as $n |
  select(($n.operation // "" | tostring) | startswith("Table scan on")) |
  ($n.table_name // (($n.operation | ltrimstr("Table scan on ") | split(" ")[0]))) as $t |
  select(($t | tostring) | startswith("<") | not) |
  # 过滤条件挂在上一层的 Filter 节点（路径 …, "inputs", i）
  (if ($p | length) >= 2 then ($root | getpath($p[:-2])) else null end) as $up |
  (if ($up | type) == "object" and $up.access_type == "filter" then $up.condition else null end) as $c |
  ( if ($n | has("actual_rows")) then {r: ((($n.actual_rows | num) // 0) * (($n.actual_loops | num) // 1)), s: "实测"}
    else {r: ($n.estimated_rows | num), s: "估算"} end ) as $r |
  row($t; $r.r; (if $r.r == null then "无行数" else $r.s end); $c; "v2")
else
  ["FORMAT", "认不出的 JSON（不是 MySQL EXPLAIN FORMAT=JSON，也不是 PostgreSQL EXPLAIN (FORMAT JSON)）"] | join("\u001f")
end
'

found=0      # 超阈值的全表扫描
nocond=0     # 其中没有过滤条件的（整表都要读，建索引帮不上）
alias_v1=0   # 其中来自 MySQL v1 / MariaDB 格式的（表名是别名）
unknown=0    # 判断不了的
small=""     # 小表，列出但忽略
rows_md=""
notes=""
for f in "${FILES[@]}"; do
    name="$(basename "$f")"
    if ! out="$(jq -r "$JQ" "$f" 2>/dev/null)"; then
        unknown=$((unknown + 1))
        echo "· ${name}：不是 JSON。文本格式的 EXPLAIN 看不出结构，请改用 MySQL 的 EXPLAIN FORMAT=JSON 或 PostgreSQL 的 EXPLAIN (ANALYZE, FORMAT JSON)" >&2
        notes="${notes}- ⚠️ ${name}：不是 JSON，无法判定（改用 FORMAT=JSON 输出）"$'\n'
        continue
    fi
    [ -n "$out" ] || continue
    while IFS=$'\x1f' read -r tbl rows src cond kind; do
        if [ "$tbl" = "FORMAT" ]; then
            unknown=$((unknown + 1))
            echo "· ${name}：${rows}" >&2
            notes="${notes}- ⚠️ ${name}：${rows}，无法判定"$'\n'
            continue
        fi
        if [ -z "$rows" ]; then
            unknown=$((unknown + 1))
            if [ "$src" = "PG 无 ANALYZE" ]; then
                notes="${notes}- ⚠️ ${name} 的 ${tbl}：PostgreSQL 不带 ANALYZE 且有过滤条件，Plan Rows 是过滤后的行数，看不出表有多大——改用 EXPLAIN (ANALYZE, FORMAT JSON) 再查"$'\n'
            else
                notes="${notes}- ⚠️ ${name} 的 ${tbl}：全表扫描，但 EXPLAIN 里没有行数，看不出表有多大"$'\n'
            fi
            continue
        fi
        if [ "$rows" -lt "$MIN" ]; then
            small="${small}${small:+、}${tbl}（${rows} 行，低于阈值 ${MIN}）"
            continue
        fi
        found=$((found + 1))
        [ -z "$cond" ] && nocond=$((nocond + 1))
        [ "$kind" = v1 ] && alias_v1=1
        c=""; [ -n "$cond" ] && c="\`${cond}\`"
        rows_md="${rows_md}| ${name} | ${tbl} | 全表扫描 | ${rows} | ${src} | ${c} |"$'\n'
    done <<< "$out"
done

echo "EXPLAIN 检查：${#FILES[@]} 个文件，全表扫描阈值 ${MIN} 行"
echo ""
if [ "$found" -gt 0 ]; then
    echo "| 文件 | 表 | 扫描方式 | 扫描行数 | 依据 | 条件 |"
    echo "|---|---|---|---:|---|---|"
    printf '%s' "$rows_md"
    echo ""
fi
[ -n "$notes" ] && printf '%s' "$notes"
[ -n "$small" ] && echo "- 小表全表扫描，忽略：${small}"
if [ "$found" -gt 0 ]; then
    # v1 格式（MariaDB 同构）只有 table_name，写的是查询里的别名；ORM 几乎总起别名，光看 o1_0 不知道该给哪张表建索引
    [ "$alias_v1" -eq 1 ] && echo "- v1 格式里「表」是查询里的别名（如 Hibernate 的 o1_0，没写别名时就是表名）：对照原句的 FROM 找真实表名；MySQL 8.3+ 可先执行 \`SET explain_json_format_version = 2\` 再导出，v2 带真实表名"
    [ "$nocond" -gt 0 ] && echo "- 其中 ${nocond} 处没有过滤条件：整表都要读，建索引帮不上。分页列表先取出这一页再关联、聚合（不要聚合全表再 LIMIT）；确实要全量的（报表、批处理）在查询清单里写明"
    if [ "$nocond" -lt "$found" ]; then
        echo "❌ ${found} 处全表扫描超过 ${MIN} 行：有过滤条件的给条件列建索引（注意联合索引的最左前缀），或在查询清单里写明这是有意的全量查询（报表、批处理）"
    else
        echo "❌ ${found} 处全表扫描超过 ${MIN} 行，都没有过滤条件（处理方式见上）"
    fi
    exit 1
fi
if [ "$unknown" -gt 0 ]; then
    echo "⚠️ ${unknown} 处无法判定——这不等于没问题"
    exit 3
fi
echo "✅ 没有超过 ${MIN} 行的全表扫描"
exit 0
