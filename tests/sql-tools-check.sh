#!/usr/bin/env bash
# shellcheck disable=SC2016  # 断言里的反引号是 Markdown 表格内容，不是命令替换
# SQL 体检脚本的回归测试：bin/pdlc-slowlog.sh（慢查询日志 Top N）、bin/pdlc-explain.sh（EXPLAIN JSON 全表扫描检查）
#
# 这些脚本跑在用户机器上、读用户的日志，必须做到：只读、跨 MySQL / PostgreSQL、在 macOS 自带的
# bash 3.2 + BSD awk 下也对。所以每条断言都用 /bin/bash（存在时）去跑。
set -u
SCRIPT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
cd "$SCRIPT_DIR" || exit 1

pass=0
fail=0
BASH_BIN=bash
[ -x /bin/bash ] && BASH_BIN=/bin/bash

TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

ok() { echo "  ✓ $1"; pass=$((pass + 1)); }
bad() { echo "  ✗ $1"; fail=$((fail + 1)); }
eq() { if [ "$2" = "$3" ]; then ok "$1"; else bad "$1（期望「$2」，实际「$3」）"; fi; }
has() { case "$3" in *"$2"*) ok "$1" ;; *) bad "$1（输出里没有「$2」）"; printf '%s\n' "$3" | sed 's/^/      /' ;; esac; }
hasnt() { case "$3" in *"$2"*) bad "$1（输出里不该有「$2」）" ;; *) ok "$1" ;; esac; }

SL=bin/pdlc-slowlog.sh
slow() { "$BASH_BIN" "$SL" "$@" 2>"$TMP/err"; }

cat > "$TMP/mysql.log" <<'EOF'
/usr/sbin/mysqld, Version: 8.0.36 (MySQL Community Server - GPL). started with:
Tcp port: 3306  Unix socket: /var/run/mysqld/mysqld.sock
Time                 Id Command    Argument
# Time: 2026-12-01T10:00:00.123456Z
# User@Host: app[app] @ localhost []  Id:    12
# Query_time: 2.500000  Lock_time: 0.000100 Rows_sent: 10  Rows_examined: 500000
use shop;
SET timestamp=1764583200;
SELECT * FROM orders
WHERE user_id = 42 AND status = 'paid'
ORDER BY created_at DESC LIMIT 10;
# Time: 2026-12-01T10:00:01.000000Z
# User@Host: app[app] @ localhost []  Id:    13
# Query_time: 1.500000  Lock_time: 0.000100 Rows_sent: 10  Rows_examined: 300000
SET timestamp=1764583201;
SELECT * FROM orders WHERE user_id = 7 AND status = 'it''s' ORDER BY created_at DESC LIMIT 10;
# Time: 2026-12-01T10:00:02.000000Z
# User@Host: app[app] @ localhost []  Id:    14
# Query_time: 0.300000  Lock_time: 0.000000 Rows_sent: 3  Rows_examined: 3
SET timestamp=1764583202;
SELECT name FROM t1 WHERE id IN (1, 2, 3);
EOF

cat > "$TMP/pg.log" <<'EOF'
2026-12-01 10:00:00.123 UTC [1234] LOG:  duration: 1234.567 ms  statement: SELECT * FROM orders
	WHERE user_id = 42 ORDER BY created_at DESC LIMIT 10
2026-12-01 10:00:01.000 UTC [1235] LOG:  duration: 800.000 ms  execute <unnamed>: SELECT * FROM orders WHERE user_id = $1 ORDER BY created_at DESC LIMIT 10
2026-12-01 10:00:02.000 UTC [1236] LOG:  checkpoint starting: time
2026-12-01 10:00:03.000 UTC [1237] LOG:  duration: 50.000 ms  statement: UPDATE users SET name = 'x' WHERE id = 9
EOF

echo "Test: pdlc-slowlog.sh · MySQL 慢查询日志"
before="$(shasum -a 256 "$TMP/mysql.log" | awk '{print $1}')"
out="$(slow "$TMP/mysql.log")"; rc=$?
eq "能解析 → 退出 0" 0 "$rc"
has "识别为 mysql 格式，3 条归并为 2 种" "mysql 格式）：共 3 条，归并为 2 种语句" "$out"
has "换了参数（含转义引号）的同一条语句归成一行：2 次、总 4 秒、平均扫描 40 万行" \
  '| 1 | 2 | 4.000 | 2000.0 | 2500.0 | 400000 | `select * from orders where user_id = ? and status = ? order by created_at desc limit ?` |' "$out"
has "IN 列表折成 (?+)，表名 t1 里的数字不当常量" '`select name from t1 where id in (?+)`' "$out"
hasnt "SET timestamp / use 不算进语句" "timestamp" "$out"
eq "只读：日志一字未改" "$before" "$(shasum -a 256 "$TMP/mysql.log" | awk '{print $1}')"

echo "Test: pdlc-slowlog.sh · PostgreSQL duration 日志"
out="$(slow --top 1 "$TMP/pg.log")"; rc=$?
eq "能解析 → 退出 0" 0 "$rc"
has "statement 与 execute（\$1 参数）、带续行的同一条语句归成一行" \
  '| 1 | 2 | 2.035 | 1017.3 | 1234.6 | — | `select * from orders where user_id = ? order by created_at desc limit ?` |' "$out"
hasnt "--top 1 只出一行" "update users" "$out"
hasnt "非 duration 的日志行不混进来" "checkpoint" "$out"

echo "Test: pdlc-slowlog.sh · PostgreSQL 17 实际输出（log_min_duration_statement=0）"
# 下面几行摘自 v1.7.21 时用 PostgreSQL 17.10 临时集群真跑出来的日志，未经改写：
# 多行语句的续行以 tab 开头；'it''s' 是 SQL 标准的单引号转义
cat > "$TMP/pg17.log" <<'EOF'
2026-12-18 08:15:08.773 +08 [99010] LOG:  duration: 5.120 ms  statement: SELECT count(*) FROM orders WHERE user_id = 42 AND status = 'paid';
2026-12-18 08:15:08.777 +08 [99010] LOG:  duration: 3.945 ms  statement: SELECT count(*) FROM orders WHERE user_id = 7 AND status = 'new';
2026-12-18 08:15:08.778 +08 [99010] LOG:  duration: 0.503 ms  statement: SELECT name
	  FROM users
	 WHERE name = 'it''s';
EOF
out="$(slow "$TMP/pg17.log")"
has "两条换了参数的 count(*) 归成一行" '| 1 | 2 | 0.009 | 4.5 | 5.1 | — | `select count(*) from orders where user_id = ? and status = ?` |' "$out"
has "tab 续行拼回同一条语句，'' 转义的字符串换成 ?" '`select name from users where name = ?`' "$out"

echo "Test: pdlc-slowlog.sh · 认不出与用错"
printf 'hello\n' > "$TMP/junk.log"
slow "$TMP/junk.log" >/dev/null; eq "认不出格式 → 退出 1（不是假装没有慢查询）" 1 "$?"
slow --format mysql "$TMP/pg.log" >/dev/null; eq "指定的格式对不上内容 → 退出 1" 1 "$?"
slow --top 0 "$TMP/pg.log" >/dev/null; eq "--top 0 → 参数错误 2" 2 "$?"
slow "$TMP/nope.log" >/dev/null; eq "文件不存在 → 2" 2 "$?"
slow >/dev/null; eq "没给文件 → 2" 2 "$?"

# ───────────────────────── pdlc-explain.sh ─────────────────────────
EX=bin/pdlc-explain.sh
explain() { "$BASH_BIN" "$EX" "$@" 2>"$TMP/err"; }

echo "Test: pdlc-explain.sh · PostgreSQL 17 实际输出"
# 以下 JSON 是 v1.7.22 时用 PostgreSQL 17.10 临时集群（orders 20 万行、tiny 20 行）真跑的
# EXPLAIN (FORMAT JSON) 输出，只用 jq -c 压成一行，内容未改
cat > "$TMP/pga-seqscan.json" <<'EOF'
[{"Plan":{"Node Type":"Limit","Parallel Aware":false,"Async Capable":false,"Startup Cost":3941.68,"Total Cost":3942.37,"Plan Rows":6,"Plan Width":28,"Actual Startup Time":4.027,"Actual Total Time":4.669,"Actual Rows":10,"Actual Loops":1,"Plans":[{"Node Type":"Gather Merge","Parent Relationship":"Outer","Parallel Aware":false,"Async Capable":false,"Startup Cost":3941.68,"Total Cost":3942.37,"Plan Rows":6,"Plan Width":28,"Actual Startup Time":4.026,"Actual Total Time":4.668,"Actual Rows":10,"Actual Loops":1,"Workers Planned":1,"Workers Launched":1,"Plans":[{"Node Type":"Sort","Parent Relationship":"Outer","Parallel Aware":false,"Async Capable":false,"Startup Cost":2941.67,"Total Cost":2941.68,"Plan Rows":6,"Plan Width":28,"Actual Startup Time":2.872,"Actual Total Time":2.873,"Actual Rows":5,"Actual Loops":2,"Sort Key":["created_at DESC"],"Sort Method":"quicksort","Sort Space Used":25,"Sort Space Type":"Memory","Workers":[{"Worker Number":0,"Sort Method":"quicksort","Sort Space Used":25,"Sort Space Type":"Memory"}],"Plans":[{"Node Type":"Seq Scan","Parent Relationship":"Outer","Parallel Aware":true,"Async Capable":false,"Relation Name":"orders","Alias":"orders","Startup Cost":0.00,"Total Cost":2941.59,"Plan Rows":6,"Plan Width":28,"Actual Startup Time":0.054,"Actual Total Time":2.857,"Actual Rows":5,"Actual Loops":2,"Filter":"(user_id = 42)","Rows Removed by Filter":99995,"Workers":[]}]}]}]},"Planning Time":0.264,"Triggers":[],"Execution Time":4.686}]
EOF
cat > "$TMP/pga-tiny.json" <<'EOF'
[{"Plan":{"Node Type":"Seq Scan","Parallel Aware":false,"Async Capable":false,"Relation Name":"tiny","Alias":"tiny","Startup Cost":0.00,"Total Cost":1.25,"Plan Rows":20,"Plan Width":6,"Actual Startup Time":0.298,"Actual Total Time":0.300,"Actual Rows":20,"Actual Loops":1,"Filter":"(v = 'v'::text)","Rows Removed by Filter":0},"Planning Time":0.306,"Triggers":[],"Execution Time":0.313}]
EOF
cat > "$TMP/pg-seqscan.json" <<'EOF'
[{"Plan":{"Node Type":"Limit","Parallel Aware":false,"Async Capable":false,"Startup Cost":3941.68,"Total Cost":3942.37,"Plan Rows":6,"Plan Width":28,"Plans":[{"Node Type":"Gather Merge","Parent Relationship":"Outer","Parallel Aware":false,"Async Capable":false,"Startup Cost":3941.68,"Total Cost":3942.37,"Plan Rows":6,"Plan Width":28,"Workers Planned":1,"Plans":[{"Node Type":"Sort","Parent Relationship":"Outer","Parallel Aware":false,"Async Capable":false,"Startup Cost":2941.67,"Total Cost":2941.68,"Plan Rows":6,"Plan Width":28,"Sort Key":["created_at DESC"],"Plans":[{"Node Type":"Seq Scan","Parent Relationship":"Outer","Parallel Aware":true,"Async Capable":false,"Relation Name":"orders","Alias":"orders","Startup Cost":0.00,"Total Cost":2941.59,"Plan Rows":6,"Plan Width":28,"Filter":"(user_id = 42)"}]}]}]}}]
EOF
cat > "$TMP/pg-nofilter.json" <<'EOF'
[{"Plan":{"Node Type":"Seq Scan","Parallel Aware":false,"Async Capable":false,"Relation Name":"orders","Alias":"orders","Startup Cost":0.00,"Total Cost":3471.00,"Plan Rows":200000,"Plan Width":28}}]
EOF
cat > "$TMP/pga-index.json" <<'EOF'
[{"Plan":{"Node Type":"Limit","Parallel Aware":false,"Async Capable":false,"Startup Cost":42.32,"Total Cost":42.34,"Plan Rows":10,"Plan Width":28,"Actual Startup Time":0.035,"Actual Total Time":0.037,"Actual Rows":10,"Actual Loops":1,"Plans":[{"Node Type":"Sort","Parent Relationship":"Outer","Parallel Aware":false,"Async Capable":false,"Startup Cost":42.32,"Total Cost":42.34,"Plan Rows":10,"Plan Width":28,"Actual Startup Time":0.035,"Actual Total Time":0.035,"Actual Rows":10,"Actual Loops":1,"Sort Key":["created_at DESC"],"Sort Method":"quicksort","Sort Space Used":25,"Sort Space Type":"Memory","Plans":[{"Node Type":"Bitmap Heap Scan","Parent Relationship":"Outer","Parallel Aware":false,"Async Capable":false,"Relation Name":"orders","Alias":"orders","Startup Cost":4.50,"Total Cost":42.15,"Plan Rows":10,"Plan Width":28,"Actual Startup Time":0.012,"Actual Total Time":0.026,"Actual Rows":10,"Actual Loops":1,"Recheck Cond":"(user_id = 42)","Rows Removed by Index Recheck":0,"Exact Heap Blocks":10,"Lossy Heap Blocks":0,"Plans":[{"Node Type":"Bitmap Index Scan","Parent Relationship":"Outer","Parallel Aware":false,"Async Capable":false,"Index Name":"idx_orders_user_created","Startup Cost":0.00,"Total Cost":4.50,"Plan Rows":10,"Plan Width":0,"Actual Startup Time":0.009,"Actual Total Time":0.010,"Actual Rows":10,"Actual Loops":1,"Index Cond":"(user_id = 42)"}]}]}]},"Planning Time":0.178,"Triggers":[],"Execution Time":0.050}]
EOF
out="$(explain "$TMP/pga-seqscan.json")"; rc=$?
eq "ANALYZE 下的大表全表扫描 → 退出 1" 1 "$rc"
has "并行扫描的行数 =（实际行数 + 过滤掉的行数）× 循环次数 = 整张表" '| pga-seqscan.json | orders | 全表扫描 | 200000 | 实测 | `(user_id = 42)` |' "$out"
out="$(explain "$TMP/pga-index.json")"; rc=$?
eq "走了索引 → 退出 0" 0 "$rc"
has "没有全表扫描时写明通过" "✅" "$out"
out="$(explain "$TMP/pga-tiny.json")"; rc=$?
eq "20 行的小表全表扫描不算问题 → 退出 0" 0 "$rc"
has "小表列出来但标明忽略" "tiny（20 行，低于阈值 1000）" "$out"
explain --min-rows 10 "$TMP/pga-tiny.json" >/dev/null; eq "--min-rows 调低后小表也算 → 退出 1" 1 "$?"
out="$(explain "$TMP/pg-nofilter.json")"; rc=$?
eq "不带 ANALYZE、没有过滤条件：Plan Rows 就是表行数 → 退出 1" 1 "$rc"
has "估算行数标成「估算」" '| pg-nofilter.json | orders | 全表扫描 | 200000 | 估算 |' "$out"
out="$(explain "$TMP/pg-seqscan.json")"; rc=$?
eq "不带 ANALYZE、有过滤条件：Plan Rows 是过滤后的 6 行，看不出表多大 → 无法判定 3" 3 "$rc"
has "无法判定时告诉怎么补" "EXPLAIN (ANALYZE, FORMAT JSON)" "$out"
hasnt "不能把过滤后的 6 行当成表行数报「小表」" "低于阈值" "$out"
explain "$TMP/pg-seqscan.json" "$TMP/pga-seqscan.json" >/dev/null; eq "既有问题又有无法判定 → 以问题为准退出 1" 1 "$?"

echo "Test: pdlc-explain.sh · MySQL / MariaDB（按官方文档的格式手写，本机无 MySQL）"
cat > "$TMP/my-v1.json" <<'EOF'
{
  "query_block": {
    "select_id": 1,
    "cost_info": { "query_cost": "20180.25" },
    "ordering_operation": {
      "using_filesort": true,
      "table": {
        "table_name": "orders",
        "access_type": "ALL",
        "rows_examined_per_scan": 199528,
        "rows_produced_per_join": 19952,
        "filtered": "10.00",
        "used_columns": ["id", "user_id", "status", "created_at"],
        "attached_condition": "(`shop`.`orders`.`user_id` = 42)"
      }
    }
  }
}
EOF
cat > "$TMP/my-v1-join.json" <<'EOF'
{
  "query_block": {
    "select_id": 1,
    "nested_loop": [
      { "table": { "table_name": "users", "access_type": "ALL", "rows_examined_per_scan": 20, "filtered": "100.00" } },
      { "table": { "table_name": "orders", "access_type": "ref", "possible_keys": ["idx_orders_user_created"],
                   "key": "idx_orders_user_created", "ref": ["shop.users.id"], "rows_examined_per_scan": 10 } }
    ]
  }
}
EOF
cat > "$TMP/my-v2.json" <<'EOF'
{
  "query": "/* select#1 */ select `shop`.`orders`.`id` AS `id` from `shop`.`orders` where (`shop`.`orders`.`user_id` = 42)",
  "inputs": [
    {
      "operation": "Table scan on orders",
      "table_name": "orders",
      "access_type": "table",
      "schema_name": "shop",
      "used_columns": ["id", "user_id"],
      "estimated_rows": 199528.0,
      "estimated_total_cost": 20180.25
    }
  ],
  "condition": "(orders.user_id = 42)",
  "operation": "Filter: (orders.user_id = 42)",
  "access_type": "filter",
  "estimated_rows": 19952.8,
  "estimated_total_cost": 20180.25,
  "json_schema_version": "2.0"
}
EOF
cat > "$TMP/my-v2-index.json" <<'EOF'
{
  "query": "/* select#1 */ select `shop`.`orders`.`id` AS `id` from `shop`.`orders` where (`shop`.`orders`.`user_id` = 42)",
  "operation": "Covering index lookup on orders using idx_orders_user_created (user_id = 42)",
  "table_name": "orders",
  "access_type": "index",
  "index_name": "idx_orders_user_created",
  "estimated_rows": 10.0,
  "json_schema_version": "2.0"
}
EOF
cat > "$TMP/maria.json" <<'EOF'
{
  "query_block": {
    "select_id": 1,
    "table": { "table_name": "orders", "access_type": "ALL", "rows": 199528, "filtered": 100,
               "attached_condition": "orders.user_id = 42" }
  }
}
EOF
out="$(explain "$TMP/my-v1.json")"; rc=$?
eq "MySQL v1：access_type ALL、20 万行 → 退出 1" 1 "$rc"
has "v1 用 rows_examined_per_scan、带上条件" '| my-v1.json | orders | 全表扫描 | 199528 | 估算 | `(`shop`.`orders`.`user_id` = 42)` |' "$out"
out="$(explain "$TMP/my-v1-join.json")"; rc=$?
eq "MySQL v1 嵌套循环：驱动表 20 行全扫、被驱动表走索引 → 退出 0" 0 "$rc"
has "嵌套循环里的小表标明忽略" "users（20 行，低于阈值 1000）" "$out"
out="$(explain "$TMP/my-v2.json")"; rc=$?
eq "MySQL v2：operation 为 Table scan → 退出 1" 1 "$rc"
has "v2 用 Table scan 节点的 estimated_rows（不是 Filter 节点过滤后的行数）" '| my-v2.json | orders | 全表扫描 | 199528 | 估算 |' "$out"
explain "$TMP/my-v2-index.json" >/dev/null; eq "MySQL v2 索引查找 → 退出 0" 0 "$?"
out="$(explain "$TMP/maria.json")"; rc=$?
eq "MariaDB：rows 字段 → 退出 1" 1 "$rc"
has "MariaDB 的行数取 rows" '| maria.json | orders | 全表扫描 | 199528 | 估算 |' "$out"

echo "Test: pdlc-explain.sh · 认不出与用错"
printf '{"hello": 1}\n' > "$TMP/junk.json"
explain "$TMP/junk.json" >/dev/null; eq "认不出的 JSON → 无法判定 3（不是假装没问题）" 3 "$?"
printf 'Seq Scan on orders  (cost=0.00..3000.00 rows=200000 width=28)\n' > "$TMP/text.txt"
explain "$TMP/text.txt" >/dev/null; eq "文本格式的 EXPLAIN → 3，并提示改用 JSON" 3 "$?"
has "提示 FORMAT=JSON" "FORMAT=JSON" "$(cat "$TMP/err")"
explain "$TMP/nope.json" >/dev/null; eq "文件不存在 → 2" 2 "$?"
explain --min-rows abc "$TMP/my-v1.json" >/dev/null; eq "--min-rows 不是数字 → 2" 2 "$?"
explain >/dev/null; eq "没给文件 → 2" 2 "$?"
before="$(cat "$TMP/my-v1.json")"; explain "$TMP/my-v1.json" >/dev/null
eq "只读：输入文件不被改动" "$before" "$(cat "$TMP/my-v1.json")"

echo ""
echo "Final: $pass passed, $fail failed"
[ "$fail" -eq 0 ]
