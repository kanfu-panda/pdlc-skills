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

SL="$SCRIPT_DIR/bin/pdlc-slowlog.sh"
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
before="$(cksum < "$TMP/mysql.log")"   # cksum 是 POSIX 自带的；shasum 在精简的 Linux 上没有，两边都空会让这条恒真
out="$(slow "$TMP/mysql.log")"; rc=$?
eq "能解析 → 退出 0" 0 "$rc"
has "识别为 mysql 格式，3 条归并为 2 种" "mysql 格式）：共 3 条，归并为 2 种语句" "$out"
has "换了参数（含转义引号）的同一条语句归成一行：2 次、总 4 秒、平均扫描 40 万行" \
  '| 1 | 2 | 4.000 | 2000.0 | 2500.0 | 400000 | `select * from orders where user_id = ? and status = ? order by created_at desc limit ?` |' "$out"
has "IN 列表折成 (?+)，表名 t1 里的数字不当常量" '`select name from t1 where id in (?+)`' "$out"
hasnt "SET timestamp / use 不算进语句" "timestamp" "$out"
has "提示 Rows_examined 不计派生表读的行，别拿它排除嫌疑" "不计派生表" "$out"
eq "只读：日志一字未改" "$before" "$(cksum < "$TMP/mysql.log")"

echo "Test: pdlc-slowlog.sh · PostgreSQL duration 日志"
out="$(slow --top 1 "$TMP/pg.log")"; rc=$?
eq "能解析 → 退出 0" 0 "$rc"
has "statement 与 execute（\$1 参数）、带续行的同一条语句归成一行" \
  '| 1 | 2 | 2.035 | 1017.3 | 1234.6 | — | `select * from orders where user_id = ? order by created_at desc limit ?` |' "$out"
hasnt "--top 1 只出一行" "update users" "$out"
hasnt "非 duration 的日志行不混进来" "checkpoint" "$out"
hasnt "PostgreSQL 没有扫描行数，不出 Rows_examined 的提示" "Rows_examined" "$out"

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

echo "Test: pdlc-slowlog.sh · MySQL 8.0 / MariaDB 11.8 实际输出"
# 下面两段摘自 v1.7.22 时用官方 Docker 镜像真跑出来的慢日志（long_query_time=0），未经改写：
# MySQL 8.0.46 开了 log_slow_extra（Query_time 行后面多一长串字段）；
# MariaDB 11.8.10 开了 log_slow_verbosity=query_plan（Query_time 后还有 Rows_affected / Full_scan 等注释行）
cat > "$TMP/mysql80.log" <<'EOF'
# Time: 2026-12-18T02:52:39.562209Z
# User@Host: root[root] @ localhost []  Id:    11
# Query_time: 0.005293  Lock_time: 0.000002 Rows_sent: 1  Rows_examined: 50000 Thread_id: 11 Errno: 0 Killed: 0 Bytes_received: 73 Bytes_sent: 59 Read_first: 1 Read_last: 0 Read_key: 1 Read_next: 0 Read_prev: 0 Read_rnd: 0 Read_rnd_next: 50001 Sort_merge_passes: 0 Sort_range_count: 0 Sort_rows: 0 Sort_scan_count: 0 Created_tmp_disk_tables: 0 Created_tmp_tables: 0 Start: 2026-12-18T02:52:39.556916Z End: 2026-12-18T02:52:39.562209Z
SET timestamp=1797562359;
SELECT COUNT(*) FROM orders WHERE status = 'paid' AND amount > 500;
# Time: 2026-12-18T02:52:39.567378Z
# User@Host: root[root] @ localhost []  Id:    11
# Query_time: 0.005044  Lock_time: 0.000001 Rows_sent: 1  Rows_examined: 50000 Thread_id: 11 Errno: 0 Killed: 0 Bytes_received: 72 Bytes_sent: 60 Read_first: 1 Read_last: 0 Read_key: 1 Read_next: 0 Read_prev: 0 Read_rnd: 0 Read_rnd_next: 50001 Sort_merge_passes: 0 Sort_range_count: 0 Sort_rows: 0 Sort_scan_count: 0 Created_tmp_disk_tables: 0 Created_tmp_tables: 0 Start: 2026-12-18T02:52:39.562334Z End: 2026-12-18T02:52:39.567378Z
SET timestamp=1797562359;
SELECT COUNT(*) FROM orders WHERE status = 'done' AND amount > 10;
EOF
cat > "$TMP/mariadb.log" <<'EOF'
# User@Host: root[root] @ localhost []
# Thread_id: 6  Schema: t  QC_hit: No
# Query_time: 0.003758  Lock_time: 0.000039  Rows_sent: 1  Rows_examined: 50000
# Rows_affected: 0  Bytes_sent: 68
# Full_scan: Yes  Full_join: No  Tmp_table: No  Tmp_table_on_disk: No
# Filesort: No  Filesort_on_disk: No  Merge_passes: 0  Priority_queue: No
SET timestamp=1797562369;
SELECT COUNT(*) FROM orders WHERE status = 'paid' AND amount > 500;
# User@Host: root[root] @ localhost []
# Thread_id: 6  Schema: t  QC_hit: No
# Query_time: 0.003513  Lock_time: 0.000012  Rows_sent: 1  Rows_examined: 50000
# Rows_affected: 0  Bytes_sent: 69
# Full_scan: Yes  Full_join: No  Tmp_table: No  Tmp_table_on_disk: No
# Filesort: No  Filesort_on_disk: No  Merge_passes: 0  Priority_queue: No
SET timestamp=1797562369;
SELECT COUNT(*) FROM orders WHERE status = 'done' AND amount > 10;
EOF
out="$(slow "$TMP/mysql80.log")"
has "log_slow_extra 的长 Query_time 行照样取到耗时和扫描行数" '| 1 | 2 | 0.010 | 5.2 | 5.3 | 50000 | `select count(*) from orders where status = ? and amount > ?` |' "$out"
out="$(slow "$TMP/mariadb.log")"; rc=$?
eq "MariaDB 慢日志能解析 → 退出 0" 0 "$rc"
has "Query_time 之后的 Rows_affected / Full_scan 注释行不吞掉语句" '| 1 | 2 | 0.007 | 3.6 | 3.8 | 50000 | `select count(*) from orders where status = ? and amount > ?` |' "$out"

echo "Test: pdlc-slowlog.sh · 批量插入"
cat > "$TMP/batch.log" <<'EOF'
# Query_time: 0.200000  Lock_time: 0.000000 Rows_sent: 0  Rows_examined: 0
INSERT INTO order_items (order_id, sku, qty) VALUES (1, 'a', 2), (1, 'b', 1), (1, 'c', 5);
# Query_time: 0.100000  Lock_time: 0.000000 Rows_sent: 0  Rows_examined: 0
INSERT INTO order_items (order_id, sku, qty) VALUES (2, 'x', 1)
ON DUPLICATE KEY UPDATE qty = VALUES(qty);
# Query_time: 0.300000  Lock_time: 0.000000 Rows_sent: 0  Rows_examined: 0
INSERT INTO order_items (order_id, sku, qty) VALUES (3, 'y', 1),(3, 'z', 2);
EOF
out="$(slow "$TMP/batch.log")"
has "VALUES 后的多组只留第一组：行数不同的批量插入算同一条" '| 1 | 2 | 0.500 | 250.0 | 300.0 | 0 | `insert into order_items (order_id, sku, qty) values (?, ?, ?)` |' "$out"
has "VALUES 后面的子句不受影响" 'on duplicate key update qty = values(qty)' "$out"

echo "Test: pdlc-slowlog.sh · SQL 注释"
# ORM / 链路追踪会给每条 SQL 加注释：Hibernate use_sql_comments 加在前面，sqlcommenter（Go / Python / Java 都有）
# 把 traceparent 加在末尾、每次都不同。注释不去掉，同一条语句会被拆成很多行。
cat > "$TMP/comments.log" <<'EOF'
# Query_time: 1.000000  Lock_time: 0.000000 Rows_sent: 1  Rows_examined: 1000
/* load com.shop.Order */ select o.id from orders o where o.user_id = 1;
# Query_time: 2.000000  Lock_time: 0.000000 Rows_sent: 1  Rows_examined: 1000
select o.id from orders o where o.user_id = 2 /*traceparent='00-4bf92f3577b34da6a3ce929d0e0e4736-00f067aa0ba902b7-01',route='/orders'*/;
# Query_time: 3.000000  Lock_time: 0.000000 Rows_sent: 1  Rows_examined: 1000
select o.id from orders o where o.user_id = 3 /*traceparent='00-0af7651916cd43dd8448eb211c80319c-b7ad6b7169203331-01',route='/orders'*/;
# Query_time: 0.500000  Lock_time: 0.000000 Rows_sent: 1  Rows_examined: 10
-- 来自批处理任务
SELECT /*+ INDEX(orders idx_user) */ id FROM orders WHERE user_id = 9;
# Query_time: 0.400000  Lock_time: 0.000000 Rows_sent: 1  Rows_examined: 10
SELECT /*!40001 SQL_NO_CACHE */ note FROM orders WHERE note = 'a -- b';
# Query_time: 0.300000  Lock_time: 0.000000 Rows_sent: 1  Rows_examined: 0
SELECT 5--1, id FROM t2 WHERE id = 1;
EOF
out="$(slow --top 20 "$TMP/comments.log")"
has "前置注释和每次不同的尾随注释都去掉，三条归成一行" '| 1 | 3 | 6.000 | 2000.0 | 3000.0 | 1000 | `select o.id from orders o where o.user_id = ?` |' "$out"
hasnt "注释内容不进指纹" "traceparent" "$out"
has "优化器提示 /*+ */ 保留（它会改变执行计划）；单独一行的 -- 注释去掉" '`select /*+ index(orders idx_user) */ id from orders where user_id = ?`' "$out"
has "/*! */ 版本注释保留；字符串里的 -- 不当注释" '`select /*!? sql_no_cache */ note from orders where note = ?`' "$out"
has "MySQL 的 5--1 是减负数、不是注释" '`select ?-?, id from t2 where id = ?`' "$out"
cat > "$TMP/pg-comments.log" <<'EOF'
2026-12-18 08:15:08.773 +08 [99010] LOG:  duration: 5.000 ms  statement: SELECT id FROM orders WHERE user_id = 42 /*traceparent='00-aa-bb-01'*/
2026-12-18 08:15:08.777 +08 [99010] LOG:  duration: 3.000 ms  statement: SELECT id -- 取订单
	FROM orders WHERE user_id = 7
EOF
out="$(slow "$TMP/pg-comments.log")"
has "PostgreSQL：尾随块注释与续行前的 -- 行注释都去掉，归成一行" '| 1 | 2 | 0.008 | 4.0 | 5.0 | — | `select id from orders where user_id = ?` |' "$out"

echo "Test: pdlc-slowlog.sh · --sample 取能直接 EXPLAIN 的原句"
# 形态照 PostgreSQL 17 + psycopg 3 真跑的日志（扩展协议）：每条查询依次写 parse / bind / execute 三行，
# bind 与 execute 后各跟一行 DETAIL: Parameters；表名、值换成了通用的
cat > "$TMP/pg-ext.log" <<'EOF'
2026-12-18 17:11:41.898 UTC [70] LOG:  duration: 0.139 ms  parse <unnamed>: SELECT o.id, o.note FROM orders o
	WHERE o.user_id = $1::BIGINT AND o.status = $2::VARCHAR AND o.note IS DISTINCT FROM $3 LIMIT $11
2026-12-18 17:11:41.898 UTC [70] LOG:  duration: 0.235 ms  bind <unnamed>: SELECT o.id, o.note FROM orders o
	WHERE o.user_id = $1::BIGINT AND o.status = $2::VARCHAR AND o.note IS DISTINCT FROM $3 LIMIT $11
2026-12-18 17:11:41.898 UTC [70] DETAIL:  Parameters: $1 = '42', $2 = 'paid', $3 = 'x', $11 = '10'
2026-12-18 17:11:41.899 UTC [70] LOG:  duration: 12.000 ms  execute <unnamed>: SELECT o.id, o.note FROM orders o
	WHERE o.user_id = $1::BIGINT AND o.status = $2::VARCHAR AND o.note IS DISTINCT FROM $3 LIMIT $11
2026-12-18 17:11:41.899 UTC [70] DETAIL:  Parameters: $1 = '42', $2 = 'paid', $3 = 'x', $11 = '10'
2026-12-18 17:11:41.950 UTC [70] LOG:  duration: 30.000 ms  execute <unnamed>: SELECT o.id, o.note FROM orders o
	WHERE o.user_id = $1::BIGINT AND o.status = $2::VARCHAR AND o.note IS DISTINCT FROM $3 LIMIT $11
2026-12-18 17:11:41.950 UTC [70] DETAIL:  Parameters: $1 = '7', $2 = 'it''s, $9', $3 = NULL, $11 = '20'
2026-12-18 17:11:42.000 UTC [70] LOG:  duration: 1.000 ms  statement: COMMIT
EOF
out="$(slow "$TMP/pg-ext.log")"
has "扩展协议：parse / bind 不重复计数，只算两次 execute" '| 1 | 2 | 0.042 | 21.2 | 30.0 | — |' "$out"
out="$(slow --sample 1 "$TMP/pg-ext.log")"; rc=$?
eq "--sample 1 → 退出 0" 0 "$rc"
eq "--sample：取耗时最长那次，\$n 换成 DETAIL 里的参数值（\$11 不当成 \$1、NULL 原样、值里的 \$9 不再替换），保留原始换行、以分号结尾" \
    "SELECT o.id, o.note FROM orders o
WHERE o.user_id = '7'::BIGINT AND o.status = 'it''s, \$9'::VARCHAR AND o.note IS DISTINCT FROM NULL LIMIT '20';" "$out"
out="$(slow --sample 1 "$TMP/mysql.log")"
eq "--sample：MySQL 原句本身带值，去掉 use / SET timestamp，保留原始换行，取 2.5 s 那次" \
    "SELECT * FROM orders
WHERE user_id = 42 AND status = 'paid'
ORDER BY created_at DESC LIMIT 10;" "$out"
out="$(slow --sample 2 "$TMP/pg.log")"
hasnt "--sample 只输出一条语句，不带汇总表" "| 排名 |" "$out"
slow --sample 9 "$TMP/pg-ext.log" >/dev/null; eq "--sample 超出语句种数 → 退出 1" 1 "$?"
has "超出时说明一共几种" "只有 2 种" "$(cat "$TMP/err")"
slow --sample x "$TMP/pg-ext.log" >/dev/null; eq "--sample 不是正整数 → 参数错误 2" 2 "$?"

echo "Test: pdlc-slowlog.sh · 主要在等锁的语句（MySQL 8.4 log_slow_extra 实际输出）"
cat > "$TMP/my-lockwait.log" <<'SAMPLE_EOF'
# Time: 2026-12-20T15:18:12.402615Z
# User@Host: root[root] @ localhost []  Id:    25
# Query_time: 5.012540  Lock_time: 5.012185 Rows_sent: 0  Rows_examined: 0 Thread_id: 25 Errno: 1205 Killed: 0 Bytes_received: 60 Bytes_sent: 67 Read_first: 0 Read_last: 0 Read_key: 1 Read_next: 0 Read_prev: 0 Read_rnd: 0 Read_rnd_next: 0 Sort_merge_passes: 0 Sort_range_count: 0 Sort_rows: 0 Sort_scan_count: 0 Created_tmp_disk_tables: 0 Created_tmp_tables: 0 Start: 2026-12-20T15:18:07.390075Z End: 2026-12-20T15:18:12.402615Z
SET timestamp=1766243887;
UPDATE accounts SET balance=balance+1 WHERE user_id=1;
# Time: 2026-12-20T15:18:20.111111Z
# User@Host: root[root] @ localhost []  Id:    40
# Query_time: 5.016802  Lock_time: 5.016514 Rows_sent: 0  Rows_examined: 0 Thread_id: 40 Errno: 1205 Killed: 0 Bytes_received: 60 Bytes_sent: 67 Read_first: 0 Read_last: 0 Read_key: 1 Read_next: 0 Read_prev: 0 Read_rnd: 0 Read_rnd_next: 0 Sort_merge_passes: 0 Sort_range_count: 0 Sort_rows: 0 Sort_scan_count: 0 Created_tmp_disk_tables: 0 Created_tmp_tables: 0 Start: 2026-12-20T15:18:15.094309Z End: 2026-12-20T15:18:20.111111Z
SET timestamp=1766243895;
UPDATE accounts SET balance=balance+1 WHERE user_id=2;
# Time: 2026-12-20T15:18:21.000000Z
# User@Host: root[root] @ localhost []  Id:    41
# Query_time: 0.188300  Lock_time: 0.000004 Rows_sent: 30 Rows_examined: 300273 Thread_id: 41 Errno: 0 Killed: 0 Bytes_received: 90 Bytes_sent: 900 Read_first: 0 Read_last: 0 Read_key: 0 Read_next: 0 Read_prev: 0 Read_rnd: 0 Read_rnd_next: 300274 Sort_merge_passes: 0 Sort_range_count: 0 Sort_rows: 30 Sort_scan_count: 1 Created_tmp_disk_tables: 0 Created_tmp_tables: 1 Start: 2026-12-20T15:18:20.811700Z End: 2026-12-20T15:18:21.000000Z
SET timestamp=1766243900;
SELECT date(created_at) AS d, count(*) FROM ledger_entries GROUP BY date(created_at);
# Time: 2026-12-20T15:18:30.000000Z
# User@Host: root[root] @ localhost []  Id:    42
# Query_time: 1.200000  Lock_time: 0.900000 Rows_sent: 0  Rows_examined: 1 Thread_id: 42 Errno: 0 Killed: 0 Bytes_received: 60 Bytes_sent: 67 Read_first: 0 Read_last: 0 Read_key: 1 Read_next: 0 Read_prev: 0 Read_rnd: 0 Read_rnd_next: 0 Sort_merge_passes: 0 Sort_range_count: 0 Sort_rows: 0 Sort_scan_count: 0 Created_tmp_disk_tables: 0 Created_tmp_tables: 0 Start: 2026-12-20T15:18:28.800000Z End: 2026-12-20T15:18:30.000000Z
SET timestamp=1766243908;
DELETE FROM ledger_entries WHERE id = 7;
SAMPLE_EOF
out="$(slow "$TMP/my-lockwait.log")"; rc=$?
eq "能解析 → 退出 0" 0 "$rc"
has "等锁超时的 UPDATE 点明主要在等锁、带 1205 次数" "排名 1（等锁占 100%，其中 2 次等锁超时 1205）" "$out"
has "没有 1205、但 Lock_time 占大半的也算" "排名 2（等锁占 75%）" "$out"
hasnt "扫全表的报表不算等锁" "排名 3（等锁" "$out"
has "给出查谁挡住的办法" "SHOW ENGINE INNODB STATUS" "$out"
hasnt "没有等锁的 MySQL 日志不出这条提示" "主要在等锁" "$(slow "$TMP/mysql.log" 2>/dev/null)"
hasnt "PostgreSQL 日志不出这条提示" "主要在等锁" "$(slow "$TMP/pg17.log" 2>/dev/null)"
# 对抗审查补的：999 次快执行 + 1 次超时，等锁不占大头，不能说成「主要在等锁」；Lock_time 比 Query_time 大时占比封顶
{
    i=0
    while [ "$i" -lt 9 ]; do
        printf '# Query_time: 0.050000  Lock_time: 0.000100 Rows_sent: 0  Rows_examined: 1 Thread_id: 9 Errno: 0\nUPDATE t SET n = n + 1 WHERE id = %d;\n' "$i"
        i=$((i + 1))
    done
    printf '# Query_time: 0.300000  Lock_time: 0.000100 Rows_sent: 0  Rows_examined: 0 Thread_id: 9 Errno: 1205\nUPDATE t SET n = n + 1 WHERE id = 99;\n'
    printf '# Query_time: 1.000000  Lock_time: 3.000000 Rows_sent: 0  Rows_examined: 0 Thread_id: 9 Errno: 0\nDELETE FROM u WHERE id = 1;\n'
} > "$TMP/my-lockrare.log"
out="$(slow "$TMP/my-lockrare.log")"
has "Lock_time 大于 Query_time：占比封顶 100%" "排名 1（等锁占 100%）" "$out"
hasnt "占比不会超过 100%" "等锁占 300%" "$out"
hasnt "偶发一次超时不算主要在等锁" "排名 2（等锁" "$out"
has "偶发超时单独提" "有过等锁超时（1205）：排名 2（1 次）" "$out"

echo "Test: pdlc-slowlog.sh · 认不出与用错"
printf 'hello\n' > "$TMP/junk.log"
slow "$TMP/junk.log" >/dev/null; eq "认不出格式 → 退出 1（不是假装没有慢查询）" 1 "$?"
slow --format mysql "$TMP/pg.log" >/dev/null; eq "指定的格式对不上内容 → 退出 1" 1 "$?"
slow --top 0 "$TMP/pg.log" >/dev/null; eq "--top 0 → 参数错误 2" 2 "$?"
slow "$TMP/nope.log" >/dev/null; eq "文件不存在 → 2" 2 "$?"
slow >/dev/null; eq "没给文件 → 2" 2 "$?"

echo "Test: pdlc-slowlog.sh · 对抗审查补的问题"
# 样本取自对抗审查里复现的日志，精简后内联；MySQL 头字段与真实日志一致
mkhdr() { printf '# Time: 2026-12-20T03:39:24.134512Z\n# User@Host: app[app] @ localhost []  Id:    42\n# Query_time: %s  Lock_time: 0.000000 Rows_sent: 0  Rows_examined: %s\nSET timestamp=1;\n' "$1" "${2:-1}"; }

# 1. PostgreSQL 扩展协议：parse / bind 的耗时要计入，次数只按 execute / statement 算
cat > "$TMP/pgbind.log" <<'EOF'
2026-12-20 10:00:00.000 UTC [1] LOG:  duration: 5.000 ms  statement: select 1
2026-12-20 10:00:01.000 UTC [1] LOG:  duration: 5.000 ms  parse <unnamed>: select 1
2026-12-20 10:00:01.000 UTC [1] LOG:  duration: 900.000 ms  bind <unnamed>: select * from huge where a = $1
2026-12-20 10:00:01.000 UTC [1] DETAIL:  Parameters: $1 = '1'
2026-12-20 10:00:01.000 UTC [1] LOG:  duration: 1.000 ms  execute <unnamed>: select * from huge where a = $1
2026-12-20 10:00:01.000 UTC [1] DETAIL:  Parameters: $1 = '1'
EOF
out="$(slow "$TMP/pgbind.log")"
has "1. bind 的 900 ms 计入：huge 排第一，总耗时 0.901 s、只算 1 次" '| 1 | 1 | 0.901 | 901.0 | 900.0 | — | `select * from huge where a = ?` |' "$out"
has "1. parse 的耗时计入 select 1、次数仍只算 statement 那 1 次" '| 2 | 1 | 0.010 | 10.0 | 5.0 | — | `select ?` |' "$out"

# 2. 逐个文件判格式：空文件跳过，格式不一致不静默混读
: > "$TMP/empty.log"
printf 'SELECT tail;\n# Time: x\n' > "$TMP/rot.log"
out="$(slow "$TMP/empty.log" "$TMP/mysql.log")"; rc=$?
eq "2. 第一个文件是空的 → 照常读后面的（不整体退出）" 0 "$rc"
has "2. 空文件跳过后 3 条照样解析" "mysql 格式）：共 3 条" "$out"
out="$(slow "$TMP/mysql.log" "$TMP/empty.log")"; rc=$?
eq "2. 空文件在后面也一样" 0 "$rc"
slow "$TMP/mysql.log" "$TMP/pg.log" >/dev/null; eq "2. MySQL 与 PostgreSQL 日志混着给 → 用法错误 2" 2 "$?"
has "2. 说明是格式不一致" "格式不一致" "$(cat "$TMP/err")"
slow "$TMP/pg.log" "$TMP/mysql.log" >/dev/null; eq "2. 换个顺序也一样（不再只看第一个）" 2 "$?"
slow "$TMP/empty.log" >/dev/null; eq "2. 全是空文件 → 退出 1" 1 "$?"
slow "$TMP/rot.log" >/dev/null; eq "2. 轮转后只剩半截、没有头的文件 → 认不出，退出 1" 1 "$?"

# 3. MySQL 多行语句里以「# 」开头的注释行不是记录头
{ mkhdr 5.0 100; printf 'SELECT * FROM big\n# 注释行\n WHERE x = 1;\n'; mkhdr 0.1; printf 'SELECT 1;\n'; } > "$TMP/hashline.log"
out="$(slow --sample 1 "$TMP/hashline.log")"
has "3. # 开头的注释行不截断语句：WHERE 还在" "WHERE x = 1;" "$out"
out="$(slow "$TMP/hashline.log")"
has "3. 指纹里注释行去掉，WHERE 条件在" '`select * from big where x = ?`' "$out"

# 4. MySQL 的 # 行尾注释：指纹里剥掉，--sample 保留换行
{ mkhdr 2.0; printf 'SELECT a FROM t # 取 a\n WHERE x = 1;\n'; mkhdr 1.0; printf 'SELECT a FROM t # 另一个注释\n WHERE x = 2;\n'; } > "$TMP/hashcmt.log"
out="$(slow "$TMP/hashcmt.log")"
has "4. # 行尾注释剥掉，两条归成一行" '| 1 | 2 | 3.000 | 1500.0 | 2000.0 | 1 | `select a from t where x = ?` |' "$out"
out="$(slow --sample 1 "$TMP/hashcmt.log")"
eq "4. --sample 保留原始换行，WHERE 不会被 # 注释吞掉" "$(printf 'SELECT a FROM t # 取 a\n WHERE x = 1;')" "$out"
{ mkhdr 2.0; printf 'SELECT a FROM t WHERE x = 1 -- 末行注释\n'; } > "$TMP/endcmt.log"
out="$(slow --sample 1 "$TMP/endcmt.log")"
eq "4. 最后一行带注释时分号另起一行，不被注释吞掉" "$(printf 'SELECT a FROM t WHERE x = 1 -- 末行注释\n;')" "$out"

# 5. CRLF 换行
{ mkhdr 2.0 | sed 's/$/\r/'; printf 'SELECT * FROM o WHERE id = 1;\r\n'; mkhdr 3.0 | sed 's/$/\r/'; printf 'SELECT * FROM o WHERE id = 2;\r\n'; } > "$TMP/crlf.log"
out="$(slow "$TMP/crlf.log")"
has "5. CRLF 日志：两条换了参数的语句归成一行" '| 1 | 2 | 5.000 | 2500.0 | 3000.0 | 1 | `select * from o where id = ?` |' "$out"

# 6. csvlog / jsonlog：先还原成文本再汇总。tests/fixtures/pglog 是同一个服务器把同一批事件同时写成的几种格式，结论必须一样
FX="$SCRIPT_DIR/tests/fixtures/pglog"; PGL="$SCRIPT_DIR/bin/pdlc-pglog.sh"
pgl() { "$BASH_BIN" "$PGL" "$@" 2>"$TMP/err"; }
for x in pg12.csv pg17.csv pg17.json; do
    t="$FX/${x%.*}.log"
    pgl "$FX/$x" > "$TMP/conv"; eq "6. ${x} 全部读出" 0 "$?"
    # 几个进程同时写时，两种格式里先后可能不同，排序后比
    eq "6. ${x} 还原后与服务器写的文本日志逐字节一致" "$(sort "$t" | cksum)" "$(sort "$TMP/conv" | cksum)"
    eq "6. ${x} 的慢查询汇总与文本日志一样" "$(slow --top 50 "$t")" "$(slow --top 50 "$FX/$x")"
    eq "6. ${x} 取出的原句与文本日志一样" "$(slow --sample 3 "$t")" "$(slow --sample 3 "$FX/$x")"
done
eq "6. 文本日志不会认成 csv / json" none "$(pgl --kind "$FX/pg17.log")"
printf '%s\n' '2026-12-20 03:40:25.798 UTC,postgres,postgres,250,[local],6b2f0ecb.41,5,LOG:  duration: 5000.000 ms  statement: select 1' > "$TMP/comma.log"
eq "6. 前缀用逗号隔开的文本日志不会认成 csv" none "$(pgl --kind "$TMP/comma.log")"
printf '%s\n' '{"level":"info","message":"duration: 5 ms  statement: select 1"}' > "$TMP/app.json"
slow "$TMP/app.json" > /dev/null; pgl "$TMP/app.json" >/dev/null; eq "6. 应用自己的 JSON 日志不会认成 jsonlog" 2 "$?"
for k in csv json; do
    n="$(wc -c < "$FX/pg17.$k" | tr -d ' ')"
    head -c $((n - 60)) "$FX/pg17.$k" > "$TMP/cuttail.$k"; tail -c $((n - 700)) "$FX/pg17.$k" > "$TMP/cuthead.$k"
    for c in cuttail cuthead; do pgl "$TMP/$c.$k" >/dev/null; eq "6. ${k} ${c}：有记录读不全 → 3" 3 "$?"; done
    has "6. ${k} 截断时汇总里写明跳过" "日志记录读不全 1 条" "$(slow "$TMP/cuttail.$k")"
done
l="$(grep -n '^where note' "$FX/pg17.csv" | head -1 | cut -d: -f1)"; tail -n "+$l" "$FX/pg17.csv" > "$TMP/mid.csv"
pgl "$TMP/mid.csv" > "$TMP/conv"; eq "6. 从多行 SQL 中间开始的 csv → 3" 3 "$?"
eq "6.   后面的记录没有错位" 0 "$(sort "$TMP/conv" | comm -23 - <(sort "$FX/pg17.log") | grep -c .)"
{ grep -m1 'statement: select 1' "$FX/pg17.csv"; sed 's/^/x/' "$FX/pg17.csv" | head -1; } > "$TMP/junk.csv"; pgl "$TMP/junk.csv" >/dev/null; eq "6. csv 里混进别的内容 → 3" 3 "$?"
sed 's/$/\r/' "$FX/pg17.json" > "$TMP/crlf.json"; eq "6. CRLF 的 json 照样读" "$(pgl "$FX/pg17.json" | cksum)" "$(pgl "$TMP/crlf.json" | tr -d '\r' | cksum)"
slow "$FX/pg17.log" "$FX/pg17.csv" >/dev/null; eq "6. 同一服务器的两种格式一起给 → 2（会重复计数）" 2 "$?"
has "6.   说明原因" "重复计数" "$(cat "$TMP/err")"
slow --format mysql "$FX/pg17.csv" >/dev/null; eq "6. --format mysql 配 csvlog → 2" 2 "$?"
# 独立审查找出来的
{ cat "$FX/pg17.log"; printf '2026-12-26 01:00:00.000 UTC [200] LOG:  duration: 5000.000 ms  statement: INSERT INTO ev VALUES (\047\n\t{"timestamp":"2026","error_severity": "high"}\047)\n'; } > "$TMP/injson.log"
has "6. 文本日志的 SQL 里有一行像 jsonlog，照样按文本读" "| 1 | 1 | 5.000 |" "$(slow "$TMP/injson.log")"
{ printf '# Time: 2026-12-20T03:40:25Z\n# User@Host: a[a] @ [1.1.1.1]\n# Query_time: 2.0  Lock_time: 0 Rows_sent: 1  Rows_examined: 1\nINSERT INTO ev VALUES (\047\n{"timestamp":"2026-01-01","error_severity": "high"}\n'; grep -m1 'statement: select 1' "$FX/pg17.csv"; printf '\047);\n'; } > "$TMP/injson-my.log"
has "6. MySQL 慢日志的 SQL 里有 JSON 行和 CSV 行，照样按 MySQL 读" "mysql 格式）：共 1 条" "$(slow "$TMP/injson-my.log")"
mkdir -p "$TMP/names"; for n in a.csv n=2.csv; do cp "$FX/pg17.csv" "$TMP/names/$n"; done; sed 's/duration: [0-9.]* ms  statement: select 1/duration: 99999.0 ms  statement: select 1/' "$FX/pg17.csv" > "$TMP/names/c.csv"
one="$(slow "$FX/pg17.csv" | sed -n 's/.*共 \([0-9]*\) 条，.*/\1/p')"
eq "6. 文件名带 = 时不漏读它和后面的文件" $((one * 3)) "$(cd "$TMP/names" && slow a.csv n=2.csv c.csv | sed -n 's/.*共 \([0-9]*\) 条，.*/\1/p')"
r1="$(grep -m1 'statement: select 1' "$FX/pg17.csv")"; lost=0
for ((c = 1; c < ${#r1}; c += 3)); do
    printf '%s%s\n' "${r1:0:c}" "$r1" > "$TMP/glue.csv"; { echo "$r1"; cat "$TMP/glue.csv"; } > "$TMP/glue2.csv"
    pgl "$TMP/glue2.csv" >/dev/null && lost=$((lost + 1))
done
eq "6. 上一条截断没换行、下一条接在后面：任何截断点都不会静默丢" 0 "$lost"
{ printf '\357\273\277'; echo "$r1"; } > "$TMP/bom.csv"; eq "6. 带 BOM 的单条 csv" csv "$(pgl --kind "$TMP/bom.csv")"
sed -E 's/^([0-9-]+ [0-9:.]+) UTC,/\1+00,/' "$FX/pg17.csv" > "$TMP/copy.csv"; eq "6. 从日志表导出的时间写法（+00）" "$(slow "$FX/pg17.csv")" "$(slow "$TMP/copy.csv")"
echo "$r1" | cut -d, -f1-4,7- > "$TMP/cols.csv"; out="$(slow "$TMP/cols.csv")"; rc=$?; eq "6. 像 csvlog 但列对不上 → 1，不当文本读出乱表" "1 " "$rc $out"
eq "6. 设了 CDPATH 也能跑" "$(slow "$FX/pg17.csv")" "$(cd "$SCRIPT_DIR" && CDPATH=".:$TMP" "$BASH_BIN" bin/pdlc-slowlog.sh "$FX/pg17.csv")"
# 规整的 CSV 与 Python 标准解析器对照：几万行、大量双写引号的语句，要在几秒内读完
python3 - "$TMP/big.csv" "$TMP/big.want" <<'PY'
import sys
b="\n".join("('a\"b%d', %d),"%(i,i) for i in range(60000))+"(1,2)"
open(sys.argv[1],"w").write('2026-12-26 00:48:12.413 UTC,"u","d",9,"[local]",6b2f0ecb.41,1,"INSERT",2026-12-26 00:48:11 UTC,3/2,0,LOG,00000,"duration: 5.0 ms  statement: insert into t values '+b.replace('"','""')+'",,,,,,,,,"psql","client backend",,0\n')
open(sys.argv[2],"w").write('2026-12-26 00:48:12.413 UTC [9] LOG:  duration: 5.0 ms  statement: insert into t values '+b.replace("\n","\n\t")+"\n")
PY
t0=$SECONDS; pgl "$TMP/big.csv" > "$TMP/conv"; t1=$((SECONDS - t0))
eq "6. 上 MB 的多行语句还原正确" "$(cksum < "$TMP/big.want")" "$(cksum < "$TMP/conv")"
if [ "$t1" -le 15 ]; then ok "6.   而且不慢"; else bad "6.   而且不慢" "用了 ${t1} 秒"; fi

# 7 / 8. 字符串里的 /* 与块注释里的 --，按引号状态逐字扫描
{ mkhdr 1.0; printf "SELECT * FROM t WHERE a = '/*' AND b = 2 AND c = '*/';\n"; } > "$TMP/strcmt.log"
out="$(slow "$TMP/strcmt.log")"
has "7. 字符串里的 /* 不当注释起点，整条语句还在" '`select * from t where a = ? and b = ? and c = ?`' "$out"
{ mkhdr 1.0; printf 'SELECT /* -- x */ a FROM t WHERE x = 1;\n'; } > "$TMP/blkdash.log"
out="$(slow "$TMP/blkdash.log")"
has "8. 块注释里的 -- 不截掉同行后半句" '`select a from t where x = ?`' "$out"

# 9. 超大单条语句线性：约 1.5 MB 的批量插入要在几秒内跑完（改前是二次方，2 MB 要近一分钟）
{ mkhdr 2.0 0; awk 'BEGIN { printf "insert into t values (0,0,\047n0\047)"; for (i = 1; i < 60000; i++) printf ",(%d,%d,\047name%d\047)", i, i * 2, i; print ";" }'; } > "$TMP/big.log"
# 按 CPU 时间量，不按墙上时间：机器忙（几个测试脚本一起跑）时墙上时间会翻几倍
TIMEFORMAT='%U'
{ time { slow "$TMP/big.log" > "$TMP/big.out"; echo $? > "$TMP/big.rc"; }; } 2> "$TMP/big.sec"
out="$(cat "$TMP/big.out")"; rc="$(cat "$TMP/big.rc")"
took="$(tail -n 1 "$TMP/big.sec")"; took="${took%%[.,]*}"
eq "9. 超大语句 → 退出 0" 0 "$rc"
has "9. 批量 VALUES 折成一组" '`insert into t values (?,?,?)`' "$out"
if [ "$took" -le 15 ]; then ok "9. 1.5 MB 单条语句用了 ${took} 秒 CPU（线性，上限 15 秒）"; else bad "9. 1.5 MB 单条语句用了 ${took} 秒 CPU（上限 15 秒，疑似二次方）"; fi

# 10. 十六进制 / 科学计数 / 点开头小数；MySQL 双引号字符串；PostgreSQL 的 $$…$$（双引号是标识符，不能换）
{ mkhdr 1.0; printf 'SELECT 0x1F, 1e5, .5, "abc", 2.5E-3 FROM t WHERE a = 0xDEADbeef AND b = -7;\n'; } > "$TMP/lits.log"
out="$(slow "$TMP/lits.log")"
has "10. MySQL：十六进制、科学计数、点开头小数、双引号字符串都换成 ?" '`select ?, ?, ?, ?, ? from t where a = ? and b = ?`' "$out"
cat > "$TMP/pglits.log" <<'EOF'
2026-12-20 10:00:00.000 UTC [1] LOG:  duration: 5.000 ms  statement: select $$a'b$$, "mixedcol", $q$x$q$ from t where a = 0x1F and "id" = 1e5
EOF
out="$(slow "$TMP/pglits.log")"
has "10. PostgreSQL：\$\$…\$\$ 与 \$tag\$…\$tag\$ 换成 ?，双引号标识符原样保留" '`select ?, "mixedcol", ? from t where a = ? and "id" = ?`' "$out"

# 11. PostgreSQL 标准字符串里反斜杠不是转义（E'…' 例外）；MySQL 保持反斜杠转义
cat > "$TMP/pgbs.log" <<'EOF'
2026-12-20 10:00:00.000 UTC [1] LOG:  duration: 5.000 ms  statement: select * from t where a = 'C:\' and b = 2
2026-12-20 10:00:01.000 UTC [1] LOG:  duration: 4.000 ms  statement: select * from t where a = E'it\'s' and b = 3
EOF
out="$(slow --top 5 "$TMP/pgbs.log")"
has "11. PostgreSQL：'C:\\' 到引号就结束，后面的条件不被吞" '`select * from t where a = ? and b = ?`' "$out"
has "11. E'…' 里反斜杠仍是转义" '`select * from t where a = e? and b = ?`' "$out"
{ mkhdr 1.0; printf "SELECT * FROM t WHERE a = 'it\\\\'s' AND b = 2;\n"; } > "$TMP/mybs.log"
out="$(slow "$TMP/mybs.log")"
has "11. MySQL：反斜杠转义保持" '`select * from t where a = ? and b = ?`' "$out"

# 12. 亚毫秒级耗时按原始精度排序
{ mkhdr 0.000400; printf 'select a from big1;\n'; mkhdr 0.000100; printf 'select b from small;\n'; mkhdr 0.000100; printf 'select b from small;\n'; } > "$TMP/tie.log"
out="$(slow "$TMP/tie.log")"
has "12. 总耗时 0.4 ms 的排在 0.2 ms 的前面（不按四舍五入后的 0.000 s 比）" '| 1 | 1 | 0.000 | 0.4 | 0.4 | 1 | `select a from big1` |' "$out"

# 13. 读不懂的记录要报数
{ mkhdr 30.0 0; printf '# administrator command: Binlog Dump;\n'; mkhdr 0.5 0; printf 'select 1;\n'; } > "$TMP/adm.log"
out="$(slow "$TMP/adm.log")"; rc=$?
eq "13. 有一条管理命令、一条正常 → 退出 0" 0 "$rc"
has "13. 汇总行写明跳过 1 条及原因" "跳过 1 条（管理命令" "$out"
has "13. 正常那条仍在" '`select ?`' "$out"
printf '# Time: x\n# User@Host: a\n# Query_time: 9.000000  Lock_time: 0.0 Rows_sent: 0  Rows_examined: 5\n' > "$TMP/hdronly.log"
out="$(slow "$TMP/hdronly.log")"; rc=$?
eq "13. 只有头没有语句 → 没有可排名的记录，退出 1" 1 "$rc"
has "13. 说明跳过了 1 条、原因是只有头没有语句" "只有头没有语句" "$(cat "$TMP/err")"
{ mkhdr 9.0 5; printf 'SELECT * FROM orders o JOIN items i ON i.oid=o.id WHERE o.status=1 AND'; } > "$TMP/trunc.log"
out="$(slow "$TMP/trunc.log")"; rc=$?
eq "13. 末条被截断也照常排名 → 退出 0" 0 "$rc"
has "13. 并标出疑似截断" "疑似被截断" "$out"
{ mkhdr 1.0; printf '/* 只有注释 */;\n'; mkhdr 2.0; printf 'select 2;\n'; } > "$TMP/blank.log"
out="$(slow "$TMP/blank.log")"
has "13. 空指纹（只剩注释）不进排名，并计入跳过" "跳过 1 条（语句为空" "$out"
hasnt "13. 排名里没有空指纹行" '| `` |' "$out"

# ───────────────────────── pdlc-sqllog.sh ─────────────────────────
# 样本都是各 ORM 真实打出来的日志（MyBatis 3.5 / Hibernate 5.6、6.6 / p6spy 3.9 / Django 6.1 / SQLAlchemy 2.1 /
# GORM 1.31 / sqlx 0.9），只截取了片段，GORM 标题行里的源码路径换成了 /home/dev/app/。
# 原始的 \r 和 ANSI 颜色码写成 @CR@ / @ESC@，生成时再换回去——直接写进来会被 .gitattributes 的 eol=lf 改掉
SQ=bin/pdlc-sqllog.sh
sq() { "$BASH_BIN" "$SQ" "$@" 2>"$TMP/err"; }
fx() { awk '{ gsub(/@ESC@/, "\033"); gsub(/@CR@/, "\r"); print }' > "$TMP/sq-$1.log"; }
fx mb_n1 <<'EOF'
2026-12-23T19:56:51.214+08:00 DEBUG 51228 --- [           main] demo.mapper.DemoMapper.selectOrders      : ==>  Preparing: select id, user_id, amount, status from t_order order by id limit 10
2026-12-23T19:56:51.215+08:00 DEBUG 51228 --- [           main] demo.mapper.DemoMapper.selectOrders      : ==> Parameters: 
2026-12-23T19:56:51.217+08:00 DEBUG 51228 --- [           main] demo.mapper.DemoMapper.selectOrders      : <==      Total: 10
2026-12-23T19:56:51.217+08:00 DEBUG 51228 --- [           main] demo.mapper.DemoMapper.selectUserById    : ==>  Preparing: select id, name, email from t_user where id = ?
2026-12-23T19:56:51.218+08:00 DEBUG 51228 --- [           main] demo.mapper.DemoMapper.selectUserById    : ==> Parameters: 1(Long)
2026-12-23T19:56:51.218+08:00 DEBUG 51228 --- [           main] demo.mapper.DemoMapper.selectUserById    : <==      Total: 1
2026-12-23T19:56:51.219+08:00 DEBUG 51228 --- [           main] demo.mapper.DemoMapper.selectUserById    : ==>  Preparing: select id, name, email from t_user where id = ?
2026-12-23T19:56:51.219+08:00 DEBUG 51228 --- [           main] demo.mapper.DemoMapper.selectUserById    : ==> Parameters: 2(Long)
2026-12-23T19:56:51.219+08:00 DEBUG 51228 --- [           main] demo.mapper.DemoMapper.selectUserById    : <==      Total: 1
2026-12-23T19:56:51.220+08:00 DEBUG 51228 --- [           main] demo.mapper.DemoMapper.selectUserById    : ==>  Preparing: select id, name, email from t_user where id = ?
2026-12-23T19:56:51.220+08:00 DEBUG 51228 --- [           main] demo.mapper.DemoMapper.selectUserById    : ==> Parameters: 3(Long)
2026-12-23T19:56:51.220+08:00 DEBUG 51228 --- [           main] demo.mapper.DemoMapper.selectUserById    : <==      Total: 1
2026-12-23T19:56:51.220+08:00 DEBUG 51228 --- [           main] demo.mapper.DemoMapper.selectUserById    : ==>  Preparing: select id, name, email from t_user where id = ?
2026-12-23T19:56:51.221+08:00 DEBUG 51228 --- [           main] demo.mapper.DemoMapper.selectUserById    : ==> Parameters: 4(Long)
2026-12-23T19:56:51.221+08:00 DEBUG 51228 --- [           main] demo.mapper.DemoMapper.selectUserById    : <==      Total: 1
2026-12-23T19:56:51.221+08:00 DEBUG 51228 --- [           main] demo.mapper.DemoMapper.selectUserById    : ==>  Preparing: select id, name, email from t_user where id = ?
2026-12-23T19:56:51.222+08:00 DEBUG 51228 --- [           main] demo.mapper.DemoMapper.selectUserById    : ==> Parameters: 5(Long)
2026-12-23T19:56:51.222+08:00 DEBUG 51228 --- [           main] demo.mapper.DemoMapper.selectUserById    : <==      Total: 1
2026-12-23T19:56:51.222+08:00 DEBUG 51228 --- [           main] demo.mapper.DemoMapper.selectUserById    : ==>  Preparing: select id, name, email from t_user where id = ?
2026-12-23T19:56:51.222+08:00 DEBUG 51228 --- [           main] demo.mapper.DemoMapper.selectUserById    : ==> Parameters: 6(Long)
2026-12-23T19:56:51.223+08:00 DEBUG 51228 --- [           main] demo.mapper.DemoMapper.selectUserById    : <==      Total: 1
EOF
fx mb_nested <<'EOF'
2026-12-23T19:56:51.407+08:00 DEBUG 51228 --- [           main] d.m.DemoMapper.selectOrdersWithUser      : ==>  Preparing: select id, user_id, amount, status from t_order order by id limit 10
2026-12-23T19:56:51.407+08:00 DEBUG 51228 --- [           main] d.m.DemoMapper.selectOrdersWithUser      : ==> Parameters: 
2026-12-23T19:56:51.409+08:00 DEBUG 51228 --- [           main] demo.mapper.DemoMapper.selectUserById    : ====>  Preparing: select id, name, email from t_user where id = ?
2026-12-23T19:56:51.409+08:00 DEBUG 51228 --- [           main] demo.mapper.DemoMapper.selectUserById    : ====> Parameters: 1(Long)
2026-12-23T19:56:51.409+08:00 DEBUG 51228 --- [           main] demo.mapper.DemoMapper.selectUserById    : <====      Total: 1
2026-12-23T19:56:51.410+08:00 DEBUG 51228 --- [           main] demo.mapper.DemoMapper.selectUserById    : ====>  Preparing: select id, name, email from t_user where id = ?
2026-12-23T19:56:51.410+08:00 DEBUG 51228 --- [           main] demo.mapper.DemoMapper.selectUserById    : ====> Parameters: 2(Long)
2026-12-23T19:56:51.411+08:00 DEBUG 51228 --- [           main] demo.mapper.DemoMapper.selectUserById    : <====      Total: 1
2026-12-23T19:56:51.411+08:00 DEBUG 51228 --- [           main] demo.mapper.DemoMapper.selectUserById    : ====>  Preparing: select id, name, email from t_user where id = ?
2026-12-23T19:56:51.411+08:00 DEBUG 51228 --- [           main] demo.mapper.DemoMapper.selectUserById    : ====> Parameters: 3(Long)
2026-12-23T19:56:51.411+08:00 DEBUG 51228 --- [           main] demo.mapper.DemoMapper.selectUserById    : <====      Total: 1
2026-12-23T19:56:51.412+08:00 DEBUG 51228 --- [           main] demo.mapper.DemoMapper.selectUserById    : ====>  Preparing: select id, name, email from t_user where id = ?
2026-12-23T19:56:51.412+08:00 DEBUG 51228 --- [           main] demo.mapper.DemoMapper.selectUserById    : ====> Parameters: 4(Long)
2026-12-23T19:56:51.412+08:00 DEBUG 51228 --- [           main] demo.mapper.DemoMapper.selectUserById    : <====      Total: 1
2026-12-23T19:56:51.412+08:00 DEBUG 51228 --- [           main] demo.mapper.DemoMapper.selectUserById    : ====>  Preparing: select id, name, email from t_user where id = ?
2026-12-23T19:56:51.413+08:00 DEBUG 51228 --- [           main] demo.mapper.DemoMapper.selectUserById    : ====> Parameters: 5(Long)
2026-12-23T19:56:51.413+08:00 DEBUG 51228 --- [           main] demo.mapper.DemoMapper.selectUserById    : <====      Total: 1
2026-12-23T19:56:51.413+08:00 DEBUG 51228 --- [           main] demo.mapper.DemoMapper.selectUserById    : ====>  Preparing: select id, name, email from t_user where id = ?
2026-12-23T19:56:51.413+08:00 DEBUG 51228 --- [           main] demo.mapper.DemoMapper.selectUserById    : ====> Parameters: 6(Long)
2026-12-23T19:56:51.414+08:00 DEBUG 51228 --- [           main] demo.mapper.DemoMapper.selectUserById    : <====      Total: 1
2026-12-23T19:56:51.417+08:00 DEBUG 51228 --- [           main] d.m.DemoMapper.selectOrdersWithUser      : <==      Total: 10
EOF
fx mb_reuse <<'EOF'
2026-12-23T19:56:51.436+08:00 DEBUG 51228 --- [           main] demo.mapper.DemoMapper.selectUserById    : ==>  Preparing: select id, name, email from t_user where id = ?
2026-12-23T19:56:51.437+08:00 DEBUG 51228 --- [           main] demo.mapper.DemoMapper.selectUserById    : ==> Parameters: 1(Long)
2026-12-23T19:56:51.437+08:00 DEBUG 51228 --- [           main] demo.mapper.DemoMapper.selectUserById    : <==      Total: 1
2026-12-23T19:56:51.437+08:00 DEBUG 51228 --- [           main] demo.mapper.DemoMapper.selectUserById    : ==> Parameters: 2(Long)
2026-12-23T19:56:51.437+08:00 DEBUG 51228 --- [           main] demo.mapper.DemoMapper.selectUserById    : <==      Total: 1
2026-12-23T19:56:51.438+08:00 DEBUG 51228 --- [           main] demo.mapper.DemoMapper.selectUserById    : ==> Parameters: 3(Long)
2026-12-23T19:56:51.438+08:00 DEBUG 51228 --- [           main] demo.mapper.DemoMapper.selectUserById    : <==      Total: 1
2026-12-23T19:56:51.438+08:00 DEBUG 51228 --- [           main] demo.mapper.DemoMapper.selectUserById    : ==> Parameters: 4(Long)
2026-12-23T19:56:51.439+08:00 DEBUG 51228 --- [           main] demo.mapper.DemoMapper.selectUserById    : <==      Total: 1
2026-12-23T19:56:51.439+08:00 DEBUG 51228 --- [           main] demo.mapper.DemoMapper.selectUserById    : ==> Parameters: 5(Long)
2026-12-23T19:56:51.439+08:00 DEBUG 51228 --- [           main] demo.mapper.DemoMapper.selectUserById    : <==      Total: 1
EOF
fx mb_batch <<'EOF'
2026-12-23T19:56:51.418+08:00 DEBUG 51228 --- [           main] demo.mapper.DemoMapper.insertOrder       : ==>  Preparing: insert into t_order (user_id, amount, status) values (?, ?, ?)
2026-12-23T19:56:51.419+08:00 DEBUG 51228 --- [           main] demo.mapper.DemoMapper.insertOrder       : ==> Parameters: 1(Long), 2.5(BigDecimal), BATCH(String)
2026-12-23T19:56:51.434+08:00 DEBUG 51228 --- [           main] demo.mapper.DemoMapper.insertOrder       : ==> Parameters: 2(Long), 2.5(BigDecimal), BATCH(String)
2026-12-23T19:56:51.434+08:00 DEBUG 51228 --- [           main] demo.mapper.DemoMapper.insertOrder       : ==> Parameters: 3(Long), 2.5(BigDecimal), BATCH(String)
EOF
fx mb_stdout <<'EOF'
Creating a new SqlSession
SqlSession [org.apache.ibatis.session.defaults.DefaultSqlSession@6fbb4061] was not registered for synchronization because synchronization is not active
JDBC Connection [HikariProxyConnection@1674938191 wrapping conn0: url=jdbc:h2:mem:demo user=SA] will not be managed by Spring
==>  Preparing: select id, user_id, amount, status from t_order order by id limit 10
==> Parameters: 
<==    Columns: ID, USER_ID, AMOUNT, STATUS
<==        Row: 1, 1, 10.50, NEW
<==        Row: 2, 2, 20.00, NEW
<==        Row: 3, 3, 30.25, PAID
<==        Row: 4, 4, 40.00, NEW
<==        Row: 5, 5, 50.75, PAID
<==        Row: 6, 6, 60.00, NEW
<==        Row: 7, 7, 70.00, NEW
<==        Row: 8, 8, 80.10, PAID
<==        Row: 9, 9, 90.00, NEW
<==        Row: 10, 1, 100.00, NEW
<==      Total: 10
Closing non transactional SqlSession [org.apache.ibatis.session.defaults.DefaultSqlSession@6fbb4061]
Creating a new SqlSession
SqlSession [org.apache.ibatis.session.defaults.DefaultSqlSession@4b4ee511] was not registered for synchronization because synchronization is not active
JDBC Connection [HikariProxyConnection@526874139 wrapping conn0: url=jdbc:h2:mem:demo user=SA] will not be managed by Spring
==>  Preparing: select id, name, email from t_user where id = ?
==> Parameters: 1(Long)
<==    Columns: ID, NAME, EMAIL
<==        Row: 1, user1, u1@x.com
<==      Total: 1
Closing non transactional SqlSession [org.apache.ibatis.session.defaults.DefaultSqlSession@4b4ee511]
Creating a new SqlSession
SqlSession [org.apache.ibatis.session.defaults.DefaultSqlSession@5a034157] was not registered for synchronization because synchronization is not active
JDBC Connection [HikariProxyConnection@793485742 wrapping conn0: url=jdbc:h2:mem:demo user=SA] will not be managed by Spring
==>  Preparing: select id, name, email from t_user where id = ?
==> Parameters: 2(Long)
<==    Columns: ID, NAME, EMAIL
<==        Row: 2, user2, u2@x.com
<==      Total: 1
Closing non transactional SqlSession [org.apache.ibatis.session.defaults.DefaultSqlSession@5a034157]
Creating a new SqlSession
SqlSession [org.apache.ibatis.session.defaults.DefaultSqlSession@1391af3b] was not registered for synchronization because synchronization is not active
JDBC Connection [HikariProxyConnection@929219836 wrapping conn0: url=jdbc:h2:mem:demo user=SA] will not be managed by Spring
==>  Preparing: select id, name, email from t_user where id = ?
==> Parameters: 3(Long)
<==    Columns: ID, NAME, EMAIL
<==        Row: 3, user3, u3@x.com
<==      Total: 1
Closing non transactional SqlSession [org.apache.ibatis.session.defaults.DefaultSqlSession@1391af3b]
Creating a new SqlSession
SqlSession [org.apache.ibatis.session.defaults.DefaultSqlSession@77ab22be] was not registered for synchronization because synchronization is not active
JDBC Connection [HikariProxyConnection@94354228 wrapping conn0: url=jdbc:h2:mem:demo user=SA] will not be managed by Spring
==>  Preparing: select id, name, email from t_user where id = ?
==> Parameters: 4(Long)
<==    Columns: ID, NAME, EMAIL
<==        Row: 4, user4, u4@x.com
<==      Total: 1
Closing non transactional SqlSession [org.apache.ibatis.session.defaults.DefaultSqlSession@77ab22be]
Creating a new SqlSession
SqlSession [org.apache.ibatis.session.defaults.DefaultSqlSession@1b6924cb] was not registered for synchronization because synchronization is not active
JDBC Connection [HikariProxyConnection@982337150 wrapping conn0: url=jdbc:h2:mem:demo user=SA] will not be managed by Spring
==>  Preparing: select id, name, email from t_user where id = ?
==> Parameters: 5(Long)
<==    Columns: ID, NAME, EMAIL
<==        Row: 5, user5, u5@x.com
<==      Total: 1
Closing non transactional SqlSession [org.apache.ibatis.session.defaults.DefaultSqlSession@1b6924cb]
Creating a new SqlSession
SqlSession [org.apache.ibatis.session.defaults.DefaultSqlSession@141d3d43] was not registered for synchronization because synchronization is not active
JDBC Connection [HikariProxyConnection@1822651119 wrapping conn0: url=jdbc:h2:mem:demo user=SA] will not be managed by Spring
==>  Preparing: select id, name, email from t_user where id = ?
==> Parameters: 6(Long)
<==    Columns: ID, NAME, EMAIL
<==        Row: 6, user6, u6@x.com
<==      Total: 1
Closing non transactional SqlSession [org.apache.ibatis.session.defaults.DefaultSqlSession@141d3d43]
Creating a new SqlSession
SqlSession [org.apache.ibatis.session.defaults.DefaultSqlSession@3ebe4ccc] was not registered for synchronization because synchronization is not active
JDBC Connection [HikariProxyConnection@1859142611 wrapping conn0: url=jdbc:h2:mem:demo user=SA] will not be managed by Spring
EOF
fx mb_threads <<'EOF'
2026-12-23T19:56:51.297+08:00 DEBUG 51228 --- [pool-2-thread-2] demo.mapper.DemoMapper.selectUserById    : ==>  Preparing: select id, name, email from t_user where id = ?
2026-12-23T19:56:51.297+08:00 DEBUG 51228 --- [pool-2-thread-1] demo.mapper.DemoMapper.selectUserById    : ==>  Preparing: select id, name, email from t_user where id = ?
2026-12-23T19:56:51.297+08:00 DEBUG 51228 --- [pool-2-thread-2] demo.mapper.DemoMapper.selectUserById    : ==> Parameters: 4(Long)
2026-12-23T19:56:51.297+08:00 DEBUG 51228 --- [pool-2-thread-1] demo.mapper.DemoMapper.selectUserById    : ==> Parameters: 1(Long)
2026-12-23T19:56:51.298+08:00 DEBUG 51228 --- [pool-2-thread-1] demo.mapper.DemoMapper.selectUserById    : <==      Total: 1
2026-12-23T19:56:51.298+08:00 DEBUG 51228 --- [pool-2-thread-2] demo.mapper.DemoMapper.selectUserById    : <==      Total: 1
2026-12-23T19:56:51.332+08:00 DEBUG 51228 --- [pool-2-thread-1] demo.mapper.DemoMapper.selectUserById    : ==>  Preparing: select id, name, email from t_user where id = ?
2026-12-23T19:56:51.333+08:00 DEBUG 51228 --- [pool-2-thread-1] demo.mapper.DemoMapper.selectUserById    : ==> Parameters: 2(Long)
2026-12-23T19:56:51.333+08:00 DEBUG 51228 --- [pool-2-thread-2] demo.mapper.DemoMapper.selectUserById    : ==>  Preparing: select id, name, email from t_user where id = ?
2026-12-23T19:56:51.333+08:00 DEBUG 51228 --- [pool-2-thread-2] demo.mapper.DemoMapper.selectUserById    : ==> Parameters: 5(Long)
2026-12-23T19:56:51.334+08:00 DEBUG 51228 --- [pool-2-thread-1] demo.mapper.DemoMapper.selectUserById    : <==      Total: 1
2026-12-23T19:56:51.334+08:00 DEBUG 51228 --- [pool-2-thread-2] demo.mapper.DemoMapper.selectUserById    : <==      Total: 1
2026-12-23T19:56:51.369+08:00 DEBUG 51228 --- [pool-2-thread-1] demo.mapper.DemoMapper.selectUserById    : ==>  Preparing: select id, name, email from t_user where id = ?
2026-12-23T19:56:51.369+08:00 DEBUG 51228 --- [pool-2-thread-2] demo.mapper.DemoMapper.selectUserById    : ==>  Preparing: select id, name, email from t_user where id = ?
2026-12-23T19:56:51.369+08:00 DEBUG 51228 --- [pool-2-thread-1] demo.mapper.DemoMapper.selectUserById    : ==> Parameters: 3(Long)
2026-12-23T19:56:51.370+08:00 DEBUG 51228 --- [pool-2-thread-2] demo.mapper.DemoMapper.selectUserById    : ==> Parameters: 6(Long)
2026-12-23T19:56:51.370+08:00 DEBUG 51228 --- [pool-2-thread-1] demo.mapper.DemoMapper.selectUserById    : <==      Total: 1
2026-12-23T19:56:51.370+08:00 DEBUG 51228 --- [pool-2-thread-2] demo.mapper.DemoMapper.selectUserById    : <==      Total: 1
EOF
fx mb_tricky <<'EOF'
2026-12-23T19:56:51.234+08:00 DEBUG 51228 --- [           main] demo.mapper.DemoMapper.insertSpecial     : ==>  Preparing: insert into t_special (str, nullable_str, flag, created_at, birth, amt, big) values (?, ?, ?, ?, ?, ?, ?)
2026-12-23T19:56:51.242+08:00 DEBUG 51228 --- [           main] demo.mapper.DemoMapper.insertSpecial     : ==> Parameters: O'Brien(String), null, true(Boolean), 2026-12-23T10:11:12.345(LocalDateTime), 2026-12-23(LocalDate), 12345.6789(BigDecimal), 9223372036854775807(Long)
2026-12-23T19:56:51.243+08:00 DEBUG 51228 --- [           main] demo.mapper.DemoMapper.insertSpecial     : <==    Updates: 1
2026-12-23T19:56:51.245+08:00 DEBUG 51228 --- [           main] demo.mapper.DemoMapper.insertSpecial     : ==>  Preparing: insert into t_special (str, nullable_str, flag, created_at, birth, amt, big) values (?, ?, ?, ?, ?, ?, ?)
2026-12-23T19:56:51.245+08:00 DEBUG 51228 --- [           main] demo.mapper.DemoMapper.insertSpecial     : ==> Parameters: what?(String), x1(String), false(Boolean), 2026-12-23T10:11:12.345(LocalDateTime), 2026-12-23(LocalDate), 12345.6789(BigDecimal), 9223372036854775807(Long)
2026-12-23T19:56:51.246+08:00 DEBUG 51228 --- [           main] demo.mapper.DemoMapper.insertSpecial     : <==    Updates: 1
2026-12-23T19:56:51.246+08:00 DEBUG 51228 --- [           main] demo.mapper.DemoMapper.insertSpecial     : ==>  Preparing: insert into t_special (str, nullable_str, flag, created_at, birth, amt, big) values (?, ?, ?, ?, ?, ?, ?)
2026-12-23T19:56:51.247+08:00 DEBUG 51228 --- [           main] demo.mapper.DemoMapper.insertSpecial     : ==> Parameters: a, (b)(String), x2(String), true(Boolean), 2026-12-23T10:11:12.345(LocalDateTime), 2026-12-23(LocalDate), 12345.6789(BigDecimal), 9223372036854775807(Long)
2026-12-23T19:56:51.247+08:00 DEBUG 51228 --- [           main] demo.mapper.DemoMapper.insertSpecial     : <==    Updates: 1
2026-12-23T19:56:51.248+08:00 DEBUG 51228 --- [           main] demo.mapper.DemoMapper.insertSpecial     : ==>  Preparing: insert into t_special (str, nullable_str, flag, created_at, birth, amt, big) values (?, ?, ?, ?, ?, ?, ?)
2026-12-23T19:56:51.249+08:00 DEBUG 51228 --- [           main] demo.mapper.DemoMapper.insertSpecial     : ==> Parameters: 张三(String), x3(String), false(Boolean), 2026-12-23T10:11:12.345(LocalDateTime), 2026-12-23(LocalDate), 12345.6789(BigDecimal), 9223372036854775807(Long)
2026-12-23T19:56:51.249+08:00 DEBUG 51228 --- [           main] demo.mapper.DemoMapper.insertSpecial     : <==    Updates: 1
2026-12-23T19:56:51.251+08:00 DEBUG 51228 --- [           main] demo.mapper.DemoMapper.selectSpecial     : ==>  Preparing: select id, str, nullable_str, flag, created_at, birth, amt, big from t_special where str = ? and big = ? and amt = ? and flag = ? and created_at = ?
2026-12-23T19:56:51.253+08:00 DEBUG 51228 --- [           main] demo.mapper.DemoMapper.selectSpecial     : ==> Parameters: O'Brien(String), 9223372036854775807(Long), 12345.6789(BigDecimal), true(Boolean), 2026-12-23T10:11:12.345(LocalDateTime)
2026-12-23T19:56:51.259+08:00 DEBUG 51228 --- [           main] demo.mapper.DemoMapper.selectSpecial     : <==      Total: 1
EOF
fx mb_in <<'EOF'
Creating a new SqlSession
SqlSession [org.apache.ibatis.session.defaults.DefaultSqlSession@6749fe50] was not registered for synchronization because synchronization is not active
JDBC Connection [HikariProxyConnection@1388280822 wrapping conn0: url=jdbc:h2:mem:demo user=SA] will not be managed by Spring
==>  Preparing: select id, name, email from t_user where id in ( ? , ? , ? )
==> Parameters: 1(Long), 2(Long), 3(Long)
<==    Columns: ID, NAME, EMAIL
<==        Row: 1, user1, u1@x.com
<==        Row: 2, user2, u2@x.com
<==        Row: 3, user3, u3@x.com
<==      Total: 3
Closing non transactional SqlSession [org.apache.ibatis.session.defaults.DefaultSqlSession@6749fe50]
EOF
fx h6_n1 <<'EOF'
2026-12-23T19:58:53.765+08:00 DEBUG 53586 --- [           main] org.hibernate.SQL                        : select o1_0.id,o1_0.amount,o1_0.status,o1_0.user_id from t_order o1_0 order by o1_0.id offset ? rows fetch first ? rows only
2026-12-23T19:58:53.766+08:00 TRACE 53586 --- [           main] org.hibernate.orm.jdbc.bind              : binding parameter (1:INTEGER) <- [0]
2026-12-23T19:58:53.766+08:00 TRACE 53586 --- [           main] org.hibernate.orm.jdbc.bind              : binding parameter (2:INTEGER) <- [10]
2026-12-23T19:58:53.772+08:00 DEBUG 53586 --- [           main] org.hibernate.SQL                        : select count(o1_0.id) from t_order o1_0
2026-12-23T19:58:53.774+08:00 DEBUG 53586 --- [           main] org.hibernate.SQL                        : select u1_0.id,u1_0.email,u1_0.name from t_user u1_0 where u1_0.id=?
2026-12-23T19:58:53.774+08:00 TRACE 53586 --- [           main] org.hibernate.orm.jdbc.bind              : binding parameter (1:BIGINT) <- [1]
2026-12-23T19:58:53.775+08:00 DEBUG 53586 --- [           main] org.hibernate.SQL                        : select u1_0.id,u1_0.email,u1_0.name from t_user u1_0 where u1_0.id=?
2026-12-23T19:58:53.775+08:00 TRACE 53586 --- [           main] org.hibernate.orm.jdbc.bind              : binding parameter (1:BIGINT) <- [2]
2026-12-23T19:58:53.776+08:00 DEBUG 53586 --- [           main] org.hibernate.SQL                        : select u1_0.id,u1_0.email,u1_0.name from t_user u1_0 where u1_0.id=?
2026-12-23T19:58:53.776+08:00 TRACE 53586 --- [           main] org.hibernate.orm.jdbc.bind              : binding parameter (1:BIGINT) <- [3]
2026-12-23T19:58:53.776+08:00 DEBUG 53586 --- [           main] org.hibernate.SQL                        : select u1_0.id,u1_0.email,u1_0.name from t_user u1_0 where u1_0.id=?
2026-12-23T19:58:53.777+08:00 TRACE 53586 --- [           main] org.hibernate.orm.jdbc.bind              : binding parameter (1:BIGINT) <- [4]
2026-12-23T19:58:53.777+08:00 DEBUG 53586 --- [           main] org.hibernate.SQL                        : select u1_0.id,u1_0.email,u1_0.name from t_user u1_0 where u1_0.id=?
2026-12-23T19:58:53.777+08:00 TRACE 53586 --- [           main] org.hibernate.orm.jdbc.bind              : binding parameter (1:BIGINT) <- [5]
2026-12-23T19:58:53.778+08:00 DEBUG 53586 --- [           main] org.hibernate.SQL                        : select u1_0.id,u1_0.email,u1_0.name from t_user u1_0 where u1_0.id=?
2026-12-23T19:58:53.778+08:00 TRACE 53586 --- [           main] org.hibernate.orm.jdbc.bind              : binding parameter (1:BIGINT) <- [6]
EOF
fx h6_tricky <<'EOF'
2026-12-23T19:58:53.794+08:00 DEBUG 53586 --- [           main] org.hibernate.SQL                        : insert into t_special (amt,big,birth,created_at,flag,nullable_str,str,id) values (?,?,?,?,?,?,?,default)
2026-12-23T19:58:53.795+08:00 TRACE 53586 --- [           main] org.hibernate.orm.jdbc.bind              : binding parameter (1:NUMERIC) <- [12345.6789]
2026-12-23T19:58:53.795+08:00 TRACE 53586 --- [           main] org.hibernate.orm.jdbc.bind              : binding parameter (2:BIGINT) <- [9223372036854775807]
2026-12-23T19:58:53.795+08:00 TRACE 53586 --- [           main] org.hibernate.orm.jdbc.bind              : binding parameter (3:DATE) <- [2026-12-23]
2026-12-23T19:58:53.796+08:00 TRACE 53586 --- [           main] org.hibernate.orm.jdbc.bind              : binding parameter (4:TIMESTAMP) <- [2026-12-23T10:11:12.345]
2026-12-23T19:58:53.796+08:00 TRACE 53586 --- [           main] org.hibernate.orm.jdbc.bind              : binding parameter (5:BOOLEAN) <- [true]
2026-12-23T19:58:53.797+08:00 TRACE 53586 --- [           main] org.hibernate.orm.jdbc.bind              : binding parameter (6:VARCHAR) <- [null]
2026-12-23T19:58:53.797+08:00 TRACE 53586 --- [           main] org.hibernate.orm.jdbc.bind              : binding parameter (7:VARCHAR) <- [O'Brien]
EOF
fx h6_native <<'EOF'
2026-12-23T19:58:53.860+08:00 DEBUG 53586 --- [           main] org.hibernate.SQL                        : select o1_0.id,o1_0.amount,o1_0.status,o1_0.user_id from t_order o1_0,t_user u1_0 where u1_0.id=o1_0.user_id and o1_0.user_id=? and o1_0.amount>? order by o1_0.id
2026-12-23T19:58:53.861+08:00 TRACE 53586 --- [           main] org.hibernate.orm.jdbc.bind              : binding parameter (1:BIGINT) <- [1]
2026-12-23T19:58:53.862+08:00 TRACE 53586 --- [           main] org.hibernate.orm.jdbc.bind              : binding parameter (2:NUMERIC) <- [5]
2026-12-23T19:58:53.906+08:00 DEBUG 53586 --- [           main] org.hibernate.SQL                        : select o.id,
       o.user_id,
       o.amount,
       o.status
  from t_order o
  join t_user u on u.id = o.user_id
 where o.user_id = ?
   and o.amount > ?
 order by o.id

2026-12-23T19:58:53.907+08:00 TRACE 53586 --- [           main] org.hibernate.orm.jdbc.bind              : binding parameter (1:BIGINT) <- [1]
2026-12-23T19:58:53.908+08:00 TRACE 53586 --- [           main] org.hibernate.orm.jdbc.bind              : binding parameter (2:NUMERIC) <- [5]
EOF
fx h6_threads <<'EOF'
2026-12-23T19:58:53.932+08:00 DEBUG 53586 --- [pool-2-thread-1] org.hibernate.SQL                        : select u1_0.id,u1_0.email,u1_0.name from t_user u1_0 where u1_0.id=?
2026-12-23T19:58:53.932+08:00 DEBUG 53586 --- [pool-2-thread-2] org.hibernate.SQL                        : select u1_0.id,u1_0.email,u1_0.name from t_user u1_0 where u1_0.id=?
2026-12-23T19:58:53.932+08:00 TRACE 53586 --- [pool-2-thread-1] org.hibernate.orm.jdbc.bind              : binding parameter (1:BIGINT) <- [1]
2026-12-23T19:58:53.933+08:00 TRACE 53586 --- [pool-2-thread-2] org.hibernate.orm.jdbc.bind              : binding parameter (1:BIGINT) <- [4]
2026-12-23T19:58:53.967+08:00 DEBUG 53586 --- [pool-2-thread-2] org.hibernate.SQL                        : select u1_0.id,u1_0.email,u1_0.name from t_user u1_0 where u1_0.id=?
2026-12-23T19:58:53.967+08:00 TRACE 53586 --- [pool-2-thread-2] org.hibernate.orm.jdbc.bind              : binding parameter (1:BIGINT) <- [5]
2026-12-23T19:58:53.968+08:00 DEBUG 53586 --- [pool-2-thread-1] org.hibernate.SQL                        : select u1_0.id,u1_0.email,u1_0.name from t_user u1_0 where u1_0.id=?
2026-12-23T19:58:53.968+08:00 TRACE 53586 --- [pool-2-thread-1] org.hibernate.orm.jdbc.bind              : binding parameter (1:BIGINT) <- [2]
2026-12-23T19:58:54.000+08:00 DEBUG 53586 --- [pool-2-thread-2] org.hibernate.SQL                        : select u1_0.id,u1_0.email,u1_0.name from t_user u1_0 where u1_0.id=?
2026-12-23T19:58:54.001+08:00 TRACE 53586 --- [pool-2-thread-2] org.hibernate.orm.jdbc.bind              : binding parameter (1:BIGINT) <- [6]
2026-12-23T19:58:54.003+08:00 DEBUG 53586 --- [pool-2-thread-1] org.hibernate.SQL                        : select u1_0.id,u1_0.email,u1_0.name from t_user u1_0 where u1_0.id=?
2026-12-23T19:58:54.004+08:00 TRACE 53586 --- [pool-2-thread-1] org.hibernate.orm.jdbc.bind              : binding parameter (1:BIGINT) <- [3]
EOF
fx h5_tricky <<'EOF'
2026-12-23 20:00:13.411 DEBUG 55404 --- [           main] org.hibernate.SQL                        : insert into t_special (id, amt, big, birth, created_at, flag, nullable_str, str) values (default, ?, ?, ?, ?, ?, ?, ?)
2026-12-23 20:00:13.412 TRACE 55404 --- [           main] o.h.type.descriptor.sql.BasicBinder      : binding parameter [1] as [NUMERIC] - [12345.6789]
2026-12-23 20:00:13.412 TRACE 55404 --- [           main] o.h.type.descriptor.sql.BasicBinder      : binding parameter [2] as [BIGINT] - [9223372036854775807]
2026-12-23 20:00:13.413 TRACE 55404 --- [           main] o.h.type.descriptor.sql.BasicBinder      : binding parameter [3] as [DATE] - [2026-12-23]
2026-12-23 20:00:13.414 TRACE 55404 --- [           main] o.h.type.descriptor.sql.BasicBinder      : binding parameter [4] as [TIMESTAMP] - [2026-12-23T10:11:12.345]
2026-12-23 20:00:13.415 TRACE 55404 --- [           main] o.h.type.descriptor.sql.BasicBinder      : binding parameter [5] as [BOOLEAN] - [true]
2026-12-23 20:00:13.415 TRACE 55404 --- [           main] o.h.type.descriptor.sql.BasicBinder      : binding parameter [6] as [VARCHAR] - [null]
2026-12-23 20:00:13.415 TRACE 55404 --- [           main] o.h.type.descriptor.sql.BasicBinder      : binding parameter [7] as [VARCHAR] - [O'Brien]
EOF
fx show_n1 <<'EOF'
Hibernate: select o1_0.id,o1_0.amount,o1_0.status,o1_0.user_id from t_order o1_0 order by o1_0.id offset ? rows fetch first ? rows only
Hibernate: select count(o1_0.id) from t_order o1_0
Hibernate: select u1_0.id,u1_0.email,u1_0.name from t_user u1_0 where u1_0.id=?
Hibernate: select u1_0.id,u1_0.email,u1_0.name from t_user u1_0 where u1_0.id=?
Hibernate: select u1_0.id,u1_0.email,u1_0.name from t_user u1_0 where u1_0.id=?
Hibernate: select u1_0.id,u1_0.email,u1_0.name from t_user u1_0 where u1_0.id=?
Hibernate: select u1_0.id,u1_0.email,u1_0.name from t_user u1_0 where u1_0.id=?
Hibernate: select u1_0.id,u1_0.email,u1_0.name from t_user u1_0 where u1_0.id=?
EOF
fx showfmt_n1 <<'EOF'
Hibernate: 
    select
        o1_0.id,
        o1_0.amount,
        o1_0.status,
        o1_0.user_id 
    from
        t_order o1_0 
    order by
        o1_0.id 
    offset
        ? rows 
    fetch
        first ? rows only
Hibernate: 
    select
        count(o1_0.id) 
    from
        t_order o1_0
Hibernate: 
    select
        u1_0.id,
        u1_0.email,
        u1_0.name 
    from
        t_user u1_0 
    where
        u1_0.id=?
Hibernate: 
    select
        u1_0.id,
        u1_0.email,
        u1_0.name 
    from
        t_user u1_0 
    where
        u1_0.id=?
Hibernate: 
    select
        u1_0.id,
        u1_0.email,
        u1_0.name 
    from
        t_user u1_0 
    where
        u1_0.id=?
Hibernate: 
    select
        u1_0.id,
        u1_0.email,
        u1_0.name 
    from
        t_user u1_0 
    where
        u1_0.id=?
Hibernate: 
    select
        u1_0.id,
        u1_0.email,
        u1_0.name 
    from
        t_user u1_0 
    where
        u1_0.id=?
Hibernate: 
    select
        u1_0.id,
        u1_0.email,
        u1_0.name 
    from
        t_user u1_0 
    where
        u1_0.id=?
Hibernate: 
    select
        u1_0.id,
        u1_0.email,
        u1_0.name 
    from
        t_user u1_0 
    where
        u1_0.id=?
Hibernate: 
    select
        u1_0.id,
        u1_0.email,
        u1_0.name 
    from
        t_user u1_0 
    where
        u1_0.id=?
Hibernate: 
    select
        u1_0.id,
        u1_0.email,
        u1_0.name 
    from
        t_user u1_0 
    where
        u1_0.id=?
Hibernate: 
    select
        u1_0.id,
        u1_0.email,
        u1_0.name 
    from
        t_user u1_0 
    where
        u1_0.id=?
EOF
fx p6_n1 <<'EOF'
1798027039588|0|statement|connection 0|url jdbc:p6spy:h2:mem:demo;DB_CLOSE_DELAY=-1|select id, user_id, amount, status from t_order order by id limit 10|select id, user_id, amount, status from t_order order by id limit 10
1798027039590|0|statement|connection 0|url jdbc:p6spy:h2:mem:demo;DB_CLOSE_DELAY=-1|select id, name, email from t_user where id = ?|select id, name, email from t_user where id = 1
1798027039591|0|statement|connection 0|url jdbc:p6spy:h2:mem:demo;DB_CLOSE_DELAY=-1|select id, name, email from t_user where id = ?|select id, name, email from t_user where id = 2
1798027039591|0|statement|connection 0|url jdbc:p6spy:h2:mem:demo;DB_CLOSE_DELAY=-1|select id, name, email from t_user where id = ?|select id, name, email from t_user where id = 3
1798027039592|0|statement|connection 0|url jdbc:p6spy:h2:mem:demo;DB_CLOSE_DELAY=-1|select id, name, email from t_user where id = ?|select id, name, email from t_user where id = 4
1798027039593|0|statement|connection 0|url jdbc:p6spy:h2:mem:demo;DB_CLOSE_DELAY=-1|select id, name, email from t_user where id = ?|select id, name, email from t_user where id = 5
1798027039593|0|statement|connection 0|url jdbc:p6spy:h2:mem:demo;DB_CLOSE_DELAY=-1|select id, name, email from t_user where id = ?|select id, name, email from t_user where id = 6
EOF
fx p6_tricky <<'EOF'
1798027039601|0|statement|connection 0|url jdbc:p6spy:h2:mem:demo;DB_CLOSE_DELAY=-1|insert into t_special (str, nullable_str, flag, created_at, birth, amt, big)     values (?, ?, ?, ?, ?, ?, ?)|insert into t_special (str, nullable_str, flag, created_at, birth, amt, big)     values ('O''Brien', NULL, true, '2026-12-23T10:11:12.345', '2026-12-23', 12345.6789, 9223372036854775807)
EOF
fx dj_n1 <<'EOF'
(0.000) SELECT "orders"."id", "orders"."user_id", "orders"."total" FROM "orders" ORDER BY "orders"."id" ASC LIMIT 10; args=(); alias=default
(0.000) SELECT "users"."id", "users"."name" FROM "users" WHERE "users"."id" = 1 LIMIT 21; args=(1,); alias=default
(0.000) SELECT "users"."id", "users"."name" FROM "users" WHERE "users"."id" = 2 LIMIT 21; args=(2,); alias=default
(0.000) SELECT "users"."id", "users"."name" FROM "users" WHERE "users"."id" = 3 LIMIT 21; args=(3,); alias=default
(0.000) SELECT "users"."id", "users"."name" FROM "users" WHERE "users"."id" = 4 LIMIT 21; args=(4,); alias=default
(0.000) SELECT "users"."id", "users"."name" FROM "users" WHERE "users"."id" = 5 LIMIT 21; args=(5,); alias=default
(0.000) SELECT "users"."id", "users"."name" FROM "users" WHERE "users"."id" = 6 LIMIT 21; args=(6,); alias=default
EOF
fx dj_multi <<'EOF'
2026-12-23 19:59:53,439 DEBUG django.db.backends (0.000) 
SELECT o.id,
       u.name
  FROM orders o
  JOIN users u ON u.id = o.user_id
 WHERE o.total > 50
 ORDER BY o.id
; args=[50]; alias=default
EOF
fx dj_batch <<'EOF'
(0.002) INSERT INTO "orders" ("user_id", "total") VALUES (1, '1'), (2, '2'), (3, '3') RETURNING "orders"."id"; args=(1, Decimal('1'), 2, Decimal('2'), 3, Decimal('3')); alias=default
(0.002) INSERT INTO orders (user_id, total) VALUES (%s, %s); args=[(1, 10), (2, 20), (3, 30)]; alias=default
(0.001) UPDATE "orders" SET "total" = '99.50' WHERE "orders"."id" = 1; args=(Decimal('99.50'), 1); alias=default
EOF
fx dj_pg <<'EOF'
(0.003) INSERT INTO "tricky" ("s", "n", "b", "dt", "dec", "big") VALUES ('O''Brien', NULL, true, '2026-12-23 10:30:45.123456+00:00'::timestamptz, 1234.5600, 9223372036854775807) RETURNING "tricky"."id"; args=("O'Brien", None, True, datetime.datetime(2026, 12, 23, 10, 30, 45, 123456, tzinfo=datetime.timezone.utc), Decimal('1234.5600'), Int8(9223372036854775807)); alias=default
EOF
fx dj_thread <<'EOF'
2026-12-23 19:59:55,447 DEBUG django.db.backends [Worker-A] (0.000) SELECT "users"."id", "users"."name" FROM "users" WHERE "users"."id" = 1 LIMIT 21; args=(1,); alias=default
2026-12-23 19:59:55,463 DEBUG django.db.backends [Worker-B] (0.000) SELECT "users"."id", "users"."name" FROM "users" WHERE "users"."id" = 11 LIMIT 21; args=(11,); alias=default
2026-12-23 19:59:55,499 DEBUG django.db.backends [Worker-A] (0.000) SELECT "users"."id", "users"."name" FROM "users" WHERE "users"."id" = 2 LIMIT 21; args=(2,); alias=default
2026-12-23 19:59:55,516 DEBUG django.db.backends [Worker-B] (0.000) SELECT "users"."id", "users"."name" FROM "users" WHERE "users"."id" = 12 LIMIT 21; args=(12,); alias=default
2026-12-23 19:59:55,551 DEBUG django.db.backends [Worker-A] (0.000) SELECT "users"."id", "users"."name" FROM "users" WHERE "users"."id" = 3 LIMIT 21; args=(3,); alias=default
2026-12-23 19:59:55,571 DEBUG django.db.backends [Worker-B] (0.000) SELECT "users"."id", "users"."name" FROM "users" WHERE "users"."id" = 13 LIMIT 21; args=(13,); alias=default
EOF
fx sa_n1 <<'EOF'
2026-12-23 19:59:56,795 INFO sqlalchemy.engine.Engine BEGIN (implicit)
2026-12-23 19:59:56,797 INFO sqlalchemy.engine.Engine SELECT orders.id, orders.user_id, orders.total 
FROM orders ORDER BY orders.id
 LIMIT ? OFFSET ?
2026-12-23 19:59:56,797 INFO sqlalchemy.engine.Engine [generated in 0.00014s] (10, 0)
2026-12-23 19:59:56,799 INFO sqlalchemy.engine.Engine SELECT users.id, users.name 
FROM users 
WHERE users.id = ?
2026-12-23 19:59:56,799 INFO sqlalchemy.engine.Engine [generated in 0.00009s] (1,)
2026-12-23 19:59:56,799 INFO sqlalchemy.engine.Engine SELECT users.id, users.name 
FROM users 
WHERE users.id = ?
2026-12-23 19:59:56,799 INFO sqlalchemy.engine.Engine [cached since 0.0004522s ago] (2,)
2026-12-23 19:59:56,799 INFO sqlalchemy.engine.Engine SELECT users.id, users.name 
FROM users 
WHERE users.id = ?
2026-12-23 19:59:56,799 INFO sqlalchemy.engine.Engine [cached since 0.0006733s ago] (3,)
2026-12-23 19:59:56,799 INFO sqlalchemy.engine.Engine SELECT users.id, users.name 
FROM users 
WHERE users.id = ?
2026-12-23 19:59:56,799 INFO sqlalchemy.engine.Engine [cached since 0.0008628s ago] (4,)
2026-12-23 19:59:56,800 INFO sqlalchemy.engine.Engine SELECT users.id, users.name 
FROM users 
WHERE users.id = ?
2026-12-23 19:59:56,800 INFO sqlalchemy.engine.Engine [cached since 0.001048s ago] (5,)
2026-12-23 19:59:56,800 INFO sqlalchemy.engine.Engine SELECT users.id, users.name 
FROM users 
WHERE users.id = ?
2026-12-23 19:59:56,800 INFO sqlalchemy.engine.Engine [cached since 0.001219s ago] (6,)
EOF
fx sa_multi <<'EOF'
2026-12-23 20:00:03,307 INFO sqlalchemy.engine.Engine BEGIN (implicit)
2026-12-23 20:00:03,308 INFO sqlalchemy.engine.Engine 
SELECT o.id,
       u.name
  FROM orders o
  JOIN users u ON u.id = o.user_id
 WHERE o.total > ?
 ORDER BY o.id

2026-12-23 20:00:03,308 INFO sqlalchemy.engine.Engine [generated in 0.00040s] (50,)
2026-12-23 20:00:03,309 INFO sqlalchemy.engine.Engine ROLLBACK
EOF
fx sa_batch <<'EOF'
2026-12-23 19:59:58,445 INFO sqlalchemy.engine.Engine BEGIN (implicit)
2026-12-23 19:59:58,446 INFO sqlalchemy.engine.Engine INSERT INTO orders (user_id, total) VALUES (?, ?) RETURNING id
2026-12-23 19:59:58,446 INFO sqlalchemy.engine.Engine [generated in 0.00007s (insertmanyvalues) 1/3 (ordered; batch not supported)] (1, 1.0)
2026-12-23 19:59:58,446 INFO sqlalchemy.engine.Engine INSERT INTO orders (user_id, total) VALUES (?, ?) RETURNING id
2026-12-23 19:59:58,446 INFO sqlalchemy.engine.Engine [insertmanyvalues 2/3 (ordered; batch not supported)] (2, 2.0)
2026-12-23 19:59:58,446 INFO sqlalchemy.engine.Engine INSERT INTO orders (user_id, total) VALUES (?, ?) RETURNING id
2026-12-23 19:59:58,446 INFO sqlalchemy.engine.Engine [insertmanyvalues 3/3 (ordered; batch not supported)] (3, 3.0)
2026-12-23 19:59:58,447 INFO sqlalchemy.engine.Engine INSERT INTO orders (user_id, total) VALUES (?, ?)
2026-12-23 19:59:58,447 INFO sqlalchemy.engine.Engine [generated in 0.00006s] [(1, 10.0), (2, 20.0), (3, 30.0)]
2026-12-23 19:59:58,447 INFO sqlalchemy.engine.Engine UPDATE orders SET total=? WHERE orders.id = ?
2026-12-23 19:59:58,447 INFO sqlalchemy.engine.Engine [generated in 0.00005s] (99.5, 1)
2026-12-23 19:59:58,447 INFO sqlalchemy.engine.Engine COMMIT
EOF
fx sa_pg <<'EOF'
2026-12-23 20:04:43,703 INFO sqlalchemy.engine.Engine BEGIN (implicit)
2026-12-23 20:04:43,706 INFO sqlalchemy.engine.Engine INSERT INTO tricky (s, n, b, dt, dec, big) SELECT p0::VARCHAR, p1::INTEGER, p2::BOOLEAN, p3::TIMESTAMP WITH TIME ZONE, p4::NUMERIC(12, 4), p5::BIGINT FROM (VALUES (%(s__0)s::VARCHAR, %(n__0)s::INTEGER, %(b__0)s, %(dt__0)s::TIMESTAMP WITH TIME ZONE, % ... 531 characters truncated ... en(p0, p1, p2, p3, p4, p5, sen_counter) ORDER BY sen_counter RETURNING tricky.id, tricky.id AS id__1
2026-12-23 20:04:43,706 INFO sqlalchemy.engine.Engine [generated in 0.00018s (insertmanyvalues) 1/1 (ordered)] {'dt__0': datetime.datetime(2026, 12, 23, 10, 30, 45, 123456, tzinfo=datetime.timezone.utc), 's__0': "O'Brien", 'dec__0': Decimal('1234.5600'), 'big__0': 9223372036854775807, 'b__0': True, 'n__0': None, 'dt__1': datetime.datetime(2026, 12, 23, 10, 30, 45, 123456, tzinfo=datetime.timezone.utc), 's__1': 'what?', 'dec__1': Decimal('0.0001'), 'big__1': -9223372036854775807, 'b__1': False, 'n__1': 7, 'dt__2': datetime.datetime(2026, 12, 23, 10, 30, 45, 123456, tzinfo=datetime.timezone.utc), 's__2': 'a, (b)', 'dec__2': Decimal('0.0001'), 'big__2': -9223372036854775807, 'b__2': False, 'n__2': 7, 'dt__3': datetime.datetime(2026, 12, 23, 10, 30, 45, 123456, tzinfo=datetime.timezone.utc), 's__3': '100%', 'dec__3': Decimal('0.0001'), 'big__3': -9223372036854775807, 'b__3': False, 'n__3': 7, 'dt__4': datetime.datetime(2026, 12, 23, 10, 30, 45, 123456, tzinfo=datetime.timezone.utc), 's__4': '张三', 'dec__4': Decimal('0.0001'), 'big__4': -9223372036854775807, 'b__4': False, 'n__4': 7}
EOF
fx gm_n1 <<'EOF'
@CR@
2026/12/23 19:40:25 /home/dev/app/main.go:73
[0.048ms] [rows:10] SELECT * FROM `orders` LIMIT 10
@CR@
2026/12/23 19:40:25 /home/dev/app/main.go:80
[0.071ms] [rows:1] SELECT * FROM `users` WHERE id = 1 ORDER BY `users`.`id` LIMIT 1
@CR@
2026/12/23 19:40:25 /home/dev/app/main.go:80
[0.046ms] [rows:1] SELECT * FROM `users` WHERE id = 2 ORDER BY `users`.`id` LIMIT 1
@CR@
2026/12/23 19:40:25 /home/dev/app/main.go:80
[0.047ms] [rows:1] SELECT * FROM `users` WHERE id = 3 ORDER BY `users`.`id` LIMIT 1
@CR@
2026/12/23 19:40:25 /home/dev/app/main.go:80
[0.044ms] [rows:1] SELECT * FROM `users` WHERE id = 4 ORDER BY `users`.`id` LIMIT 1
@CR@
2026/12/23 19:40:25 /home/dev/app/main.go:80
[0.033ms] [rows:1] SELECT * FROM `users` WHERE id = 5 ORDER BY `users`.`id` LIMIT 1
@CR@
2026/12/23 19:40:25 /home/dev/app/main.go:80
[0.040ms] [rows:1] SELECT * FROM `users` WHERE id = 1 ORDER BY `users`.`id` LIMIT 1
EOF
fx gm_ansi <<'EOF'
@CR@
2026/12/23 19:40:25 @ESC@[32m/home/dev/app/main.go:73
@ESC@[0m@ESC@[33m[0.046ms] @ESC@[34;1m[rows:10]@ESC@[0m SELECT * FROM `orders` LIMIT 10
@CR@
2026/12/23 19:40:25 @ESC@[32m/home/dev/app/main.go:80
@ESC@[0m@ESC@[33m[0.063ms] @ESC@[34;1m[rows:1]@ESC@[0m SELECT * FROM `users` WHERE id = 1 ORDER BY `users`.`id` LIMIT 1
@CR@
2026/12/23 19:40:25 @ESC@[32m/home/dev/app/main.go:80
@ESC@[0m@ESC@[33m[0.041ms] @ESC@[34;1m[rows:1]@ESC@[0m SELECT * FROM `users` WHERE id = 2 ORDER BY `users`.`id` LIMIT 1
@CR@
2026/12/23 19:40:25 @ESC@[32m/home/dev/app/main.go:80
@ESC@[0m@ESC@[33m[0.035ms] @ESC@[34;1m[rows:1]@ESC@[0m SELECT * FROM `users` WHERE id = 3 ORDER BY `users`.`id` LIMIT 1
@CR@
2026/12/23 19:40:25 @ESC@[32m/home/dev/app/main.go:80
@ESC@[0m@ESC@[33m[0.033ms] @ESC@[34;1m[rows:1]@ESC@[0m SELECT * FROM `users` WHERE id = 4 ORDER BY `users`.`id` LIMIT 1
@CR@
2026/12/23 19:40:25 @ESC@[32m/home/dev/app/main.go:80
@ESC@[0m@ESC@[33m[0.032ms] @ESC@[34;1m[rows:1]@ESC@[0m SELECT * FROM `users` WHERE id = 5 ORDER BY `users`.`id` LIMIT 1
@CR@
2026/12/23 19:40:25 @ESC@[32m/home/dev/app/main.go:80
@ESC@[0m@ESC@[33m[0.031ms] @ESC@[34;1m[rows:1]@ESC@[0m SELECT * FROM `users` WHERE id = 1 ORDER BY `users`.`id` LIMIT 1
EOF
fx gm_multi <<'EOF'
@CR@
2026/12/23 19:40:25 /home/dev/app/main.go:106
[0.094ms] [rows:7] 
SELECT u.id,
       u.name,
       o.amount
  FROM users u
  JOIN orders o ON o.user_id = u.id
 WHERE u.id > 2
   AND o.amount < 100
 ORDER BY u.id
EOF
fx gm_tricky <<'EOF'
@CR@
2026/12/23 19:40:25 /home/dev/app/main.go:85
[0.053ms] [rows:1] INSERT INTO `users` (`name`,`note`,`active`,`balance`,`big`,`joined_at`) VALUES ("O'Brien","what?",true,12345.6789,9223372036854775807,"2026-12-23 10:11:12.123") RETURNING `id`
@CR@
2026/12/23 19:40:25 /home/dev/app/main.go:87
[0.053ms] [rows:1] INSERT INTO `users` (`name`,`note`,`active`,`balance`,`big`,`joined_at`) VALUES ("a, (b)",NULL,false,0.1,-9223372036854775808,"2026-01-02 03:04:05") RETURNING `id`
@CR@
2026/12/23 19:40:25 /home/dev/app/main.go:89
[0.050ms] [rows:1] INSERT INTO `users` (`name`,`note`,`active`,`balance`,`big`,`joined_at`) VALUES ("张三",NULL,true,0,0,"0000-00-00 00:00:00") RETURNING `id`
@CR@
2026/12/23 19:40:25 /home/dev/app/main.go:91
[0.080ms] [rows:1] SELECT * FROM `users` WHERE name = "O'Brien" AND note = "what?" AND active = true AND balance > 1.5
@CR@
2026/12/23 19:40:25 /home/dev/app/main.go:92
[0.051ms] [rows:1] SELECT * FROM `users` WHERE name = "a, (b)" AND note IS NULL
@CR@
2026/12/23 19:40:25 /home/dev/app/main.go:93
[0.040ms] [rows:1] SELECT * FROM `users` WHERE name = "张三"
@CR@
2026/12/23 19:40:25 /home/dev/app/main.go:94
[0.088ms] [rows:14] SELECT * FROM `users` WHERE joined_at < "2026-12-23 10:11:12"
@CR@
2026/12/23 19:40:25 /home/dev/app/main.go:95
[0.031ms] [rows:0] SELECT * FROM `users` WHERE name = "it's ""quoted"" \ back"
EOF
fx gm_slow <<'EOF'
@CR@
2026/12/23 19:40:27 /home/dev/app/main.go:131 SLOW SQL >= 50ms
[1758.642ms] [rows:1] WITH RECURSIVE c(x) AS (SELECT 1 UNION ALL SELECT x+1 FROM c WHERE x < 3000000) SELECT count(*) FROM c WHERE x > 5
@CR@
2026/12/23 19:40:27 /home/dev/app/main.go:132
[0.189ms] [rows:1] SELECT * FROM `users` WHERE `users`.`id` = 1 ORDER BY `users`.`id` LIMIT 1
EOF
fx sx_n1 <<'EOF'
[2026-12-23T11:42:21Z DEBUG sqlx::query] summary="PRAGMA foreign_keys = ON; …" db.statement="\n\nPRAGMA foreign_keys = ON; \n" rows_affected=0 rows_returned=0 elapsed=42.041µs elapsed_secs=4.2041e-5
[2026-12-23T11:42:21Z DEBUG sqlx::query] summary="SELECT * FROM orders …" db.statement="\n\nSELECT * FROM orders LIMIT 10\n" rows_affected=0 rows_returned=10 elapsed=695.291µs elapsed_secs=0.000695291
[2026-12-23T11:42:21Z DEBUG sqlx::query] summary="PRAGMA foreign_keys = ON; …" db.statement="\n\nPRAGMA foreign_keys = ON; \n" rows_affected=0 rows_returned=0 elapsed=21.875µs elapsed_secs=2.1875e-5
[2026-12-23T11:42:21Z DEBUG sqlx::query] summary="SELECT * FROM users …" db.statement="\n\nSELECT * FROM users WHERE id = ?\n" rows_affected=0 rows_returned=1 elapsed=285.125µs elapsed_secs=0.000285125
[2026-12-23T11:42:21Z DEBUG sqlx::query] summary="SELECT * FROM users …" db.statement="\n\nSELECT * FROM users WHERE id = ?\n" rows_affected=0 rows_returned=1 elapsed=187.583µs elapsed_secs=0.000187583
[2026-12-23T11:42:21Z DEBUG sqlx::query] summary="SELECT * FROM users …" db.statement="\n\nSELECT * FROM users WHERE id = ?\n" rows_affected=0 rows_returned=1 elapsed=46.708µs elapsed_secs=4.6708e-5
[2026-12-23T11:42:21Z DEBUG sqlx::query] summary="SELECT * FROM users …" db.statement="\n\nSELECT * FROM users WHERE id = ?\n" rows_affected=0 rows_returned=1 elapsed=47.875µs elapsed_secs=4.7875e-5
[2026-12-23T11:42:21Z DEBUG sqlx::query] summary="SELECT * FROM users …" db.statement="\n\nSELECT * FROM users WHERE id = ?\n" rows_affected=0 rows_returned=1 elapsed=41.625µs elapsed_secs=4.1625e-5
[2026-12-23T11:42:21Z DEBUG sqlx::query] summary="SELECT * FROM users …" db.statement="\n\nSELECT * FROM users WHERE id = ?\n" rows_affected=0 rows_returned=1 elapsed=41.625µs elapsed_secs=4.1625e-5
EOF
fx sx_tracing <<'EOF'
@ESC@[2m2026-12-23T11:42:21.818487Z@ESC@[0m @ESC@[34mDEBUG@ESC@[0m @ESC@[2msqlx::query@ESC@[0m@ESC@[2m:@ESC@[0m @ESC@[3msummary@ESC@[0m@ESC@[2m=@ESC@[0m"PRAGMA foreign_keys = ON; …" @ESC@[3mdb.statement@ESC@[0m@ESC@[2m=@ESC@[0m"\n\nPRAGMA foreign_keys = ON; \n" @ESC@[3mrows_affected@ESC@[0m@ESC@[2m=@ESC@[0m0 @ESC@[3mrows_returned@ESC@[0m@ESC@[2m=@ESC@[0m0 @ESC@[3melapsed@ESC@[0m@ESC@[2m=@ESC@[0m37.375µs @ESC@[3melapsed_secs@ESC@[0m@ESC@[2m=@ESC@[0m3.7375e-5
@ESC@[2m2026-12-23T11:42:21.819065Z@ESC@[0m @ESC@[34mDEBUG@ESC@[0m @ESC@[2msqlx::query@ESC@[0m@ESC@[2m:@ESC@[0m @ESC@[3msummary@ESC@[0m@ESC@[2m=@ESC@[0m"SELECT * FROM orders …" @ESC@[3mdb.statement@ESC@[0m@ESC@[2m=@ESC@[0m"\n\nSELECT * FROM orders LIMIT 10\n" @ESC@[3mrows_affected@ESC@[0m@ESC@[2m=@ESC@[0m0 @ESC@[3mrows_returned@ESC@[0m@ESC@[2m=@ESC@[0m10 @ESC@[3melapsed@ESC@[0m@ESC@[2m=@ESC@[0m309.666µs @ESC@[3melapsed_secs@ESC@[0m@ESC@[2m=@ESC@[0m0.000309666
@ESC@[2m2026-12-23T11:42:21.819616Z@ESC@[0m @ESC@[34mDEBUG@ESC@[0m @ESC@[2msqlx::query@ESC@[0m@ESC@[2m:@ESC@[0m @ESC@[3msummary@ESC@[0m@ESC@[2m=@ESC@[0m"PRAGMA foreign_keys = ON; …" @ESC@[3mdb.statement@ESC@[0m@ESC@[2m=@ESC@[0m"\n\nPRAGMA foreign_keys = ON; \n" @ESC@[3mrows_affected@ESC@[0m@ESC@[2m=@ESC@[0m0 @ESC@[3mrows_returned@ESC@[0m@ESC@[2m=@ESC@[0m0 @ESC@[3melapsed@ESC@[0m@ESC@[2m=@ESC@[0m21.958µs @ESC@[3melapsed_secs@ESC@[0m@ESC@[2m=@ESC@[0m2.1958e-5
@ESC@[2m2026-12-23T11:42:21.820050Z@ESC@[0m @ESC@[34mDEBUG@ESC@[0m @ESC@[2msqlx::query@ESC@[0m@ESC@[2m:@ESC@[0m @ESC@[3msummary@ESC@[0m@ESC@[2m=@ESC@[0m"SELECT * FROM users …" @ESC@[3mdb.statement@ESC@[0m@ESC@[2m=@ESC@[0m"\n\nSELECT * FROM users WHERE id = ?\n" @ESC@[3mrows_affected@ESC@[0m@ESC@[2m=@ESC@[0m0 @ESC@[3mrows_returned@ESC@[0m@ESC@[2m=@ESC@[0m1 @ESC@[3melapsed@ESC@[0m@ESC@[2m=@ESC@[0m249.75µs @ESC@[3melapsed_secs@ESC@[0m@ESC@[2m=@ESC@[0m0.00024975
@ESC@[2m2026-12-23T11:42:21.820298Z@ESC@[0m @ESC@[34mDEBUG@ESC@[0m @ESC@[2msqlx::query@ESC@[0m@ESC@[2m:@ESC@[0m @ESC@[3msummary@ESC@[0m@ESC@[2m=@ESC@[0m"SELECT * FROM users …" @ESC@[3mdb.statement@ESC@[0m@ESC@[2m=@ESC@[0m"\n\nSELECT * FROM users WHERE id = ?\n" @ESC@[3mrows_affected@ESC@[0m@ESC@[2m=@ESC@[0m0 @ESC@[3mrows_returned@ESC@[0m@ESC@[2m=@ESC@[0m1 @ESC@[3melapsed@ESC@[0m@ESC@[2m=@ESC@[0m81.5µs @ESC@[3melapsed_secs@ESC@[0m@ESC@[2m=@ESC@[0m8.15e-5
@ESC@[2m2026-12-23T11:42:21.820479Z@ESC@[0m @ESC@[34mDEBUG@ESC@[0m @ESC@[2msqlx::query@ESC@[0m@ESC@[2m:@ESC@[0m @ESC@[3msummary@ESC@[0m@ESC@[2m=@ESC@[0m"SELECT * FROM users …" @ESC@[3mdb.statement@ESC@[0m@ESC@[2m=@ESC@[0m"\n\nSELECT * FROM users WHERE id = ?\n" @ESC@[3mrows_affected@ESC@[0m@ESC@[2m=@ESC@[0m0 @ESC@[3mrows_returned@ESC@[0m@ESC@[2m=@ESC@[0m1 @ESC@[3melapsed@ESC@[0m@ESC@[2m=@ESC@[0m46.25µs @ESC@[3melapsed_secs@ESC@[0m@ESC@[2m=@ESC@[0m4.625e-5
@ESC@[2m2026-12-23T11:42:21.820763Z@ESC@[0m @ESC@[34mDEBUG@ESC@[0m @ESC@[2msqlx::query@ESC@[0m@ESC@[2m:@ESC@[0m @ESC@[3msummary@ESC@[0m@ESC@[2m=@ESC@[0m"SELECT * FROM users …" @ESC@[3mdb.statement@ESC@[0m@ESC@[2m=@ESC@[0m"\n\nSELECT * FROM users WHERE id = ?\n" @ESC@[3mrows_affected@ESC@[0m@ESC@[2m=@ESC@[0m0 @ESC@[3mrows_returned@ESC@[0m@ESC@[2m=@ESC@[0m1 @ESC@[3melapsed@ESC@[0m@ESC@[2m=@ESC@[0m60.167µs @ESC@[3melapsed_secs@ESC@[0m@ESC@[2m=@ESC@[0m6.0167e-5
@ESC@[2m2026-12-23T11:42:21.821070Z@ESC@[0m @ESC@[34mDEBUG@ESC@[0m @ESC@[2msqlx::query@ESC@[0m@ESC@[2m:@ESC@[0m @ESC@[3msummary@ESC@[0m@ESC@[2m=@ESC@[0m"SELECT * FROM users …" @ESC@[3mdb.statement@ESC@[0m@ESC@[2m=@ESC@[0m"\n\nSELECT * FROM users WHERE id = ?\n" @ESC@[3mrows_affected@ESC@[0m@ESC@[2m=@ESC@[0m0 @ESC@[3mrows_returned@ESC@[0m@ESC@[2m=@ESC@[0m1 @ESC@[3melapsed@ESC@[0m@ESC@[2m=@ESC@[0m43.75µs @ESC@[3melapsed_secs@ESC@[0m@ESC@[2m=@ESC@[0m4.375e-5
@ESC@[2m2026-12-23T11:42:21.821468Z@ESC@[0m @ESC@[34mDEBUG@ESC@[0m @ESC@[2msqlx::query@ESC@[0m@ESC@[2m:@ESC@[0m @ESC@[3msummary@ESC@[0m@ESC@[2m=@ESC@[0m"SELECT * FROM users …" @ESC@[3mdb.statement@ESC@[0m@ESC@[2m=@ESC@[0m"\n\nSELECT * FROM users WHERE id = ?\n" @ESC@[3mrows_affected@ESC@[0m@ESC@[2m=@ESC@[0m0 @ESC@[3mrows_returned@ESC@[0m@ESC@[2m=@ESC@[0m1 @ESC@[3melapsed@ESC@[0m@ESC@[2m=@ESC@[0m49.875µs @ESC@[3melapsed_secs@ESC@[0m@ESC@[2m=@ESC@[0m4.9875e-5
EOF
fx sx_multi <<'EOF'
[2026-12-23T11:42:21Z DEBUG sqlx::query] summary="PRAGMA foreign_keys = ON; …" db.statement="\n\nPRAGMA foreign_keys = ON; \n" rows_affected=0 rows_returned=0 elapsed=32.417µs elapsed_secs=3.2417e-5
[2026-12-23T11:42:21Z DEBUG sqlx::query] summary="SELECT u.id, u.name, o.amount …" db.statement="\n\n\nSELECT u.id,\n       u.name,\n       o.amount\n  FROM users u\n  JOIN orders o ON o.user_id = u.id\n WHERE u.id > ?\n   AND o.amount < ?\n ORDER BY u.id\n" rows_affected=0 rows_returned=7 elapsed=392.625µs elapsed_secs=0.000392625
EOF
f() { echo "$TMP/sq-$1.log"; }

echo ""
echo "Test: pdlc-sqllog.sh · MyBatis"
out="$(sq "$(f mb_n1)")"; rc=$?
eq "MyBatis N+1 退出 1" 1 "$rc"
has "认出 MyBatis 格式与执行次数" "（mybatis 格式）：共 7 次执行，归并为 2 种语句" "$out"
has "N+1 嫌疑点名线程、次数、参数组数" "N+1 嫌疑：排名 1 在线程 main 里连续执行了 6 次，参数 6 组" "$out"
has "表里有指纹" '`select id, name, email from t_user where id = ?`' "$out"
out="$(sq "$(f mb_nested)")"; rc=$?
eq "嵌套查询（====>）的 N+1 退出 1" 1 "$rc"
has "嵌套查询按层配对 Preparing / Parameters" "共 7 次执行，归并为 2 种语句" "$out"
out="$(sq "$(f mb_reuse)")"; rc=$?
eq "REUSE 执行器只打一次 Preparing，后面的 Parameters 也算执行" 1 "$rc"
has "REUSE：5 次都算上" "共 5 次执行" "$out"
out="$(sq "$(f mb_batch)")"; rc=$?
eq "BATCH 执行器（只有 Parameters、没有 Updates）不算逐条" 0 "$rc"
has "BATCH：注明批量" "排名 1 有 3 次是批量" "$out"
out="$(sq "$(f mb_stdout)")"; rc=$?
eq "StdOutImpl 格式（无前缀、夹着 Columns / Row 与 SqlSession 行）也认" 1 "$rc"
has "StdOutImpl：执行次数" "共 7 次执行，归并为 2 种语句" "$out"
has "没有线程名时注明可能漏报" "日志里没有线程名" "$out"
out="$(sq "$(f mb_threads)")"; rc=$?
eq "两个线程交错、各查 3 次：按线程分开算，不报" 0 "$rc"
hasnt "有线程名时不提示没有线程名" "日志里没有线程名" "$out"
out="$(sq --sample 1 "$(f mb_tricky)")"
eq "--sample：单引号转义、null、布尔、日期、BigDecimal、Long 按类型代回" "insert into t_special (str, nullable_str, flag, created_at, birth, amt, big) values ('O''Brien', NULL, true, '2026-12-23T10:11:12.345', '2026-12-23', 12345.6789, 9223372036854775807);" "$out"
out="$(sq --sample 1 "$(f mb_in)")"
eq "--sample：IN 列表" "select id, name, email from t_user where id in ( 1 , 2 , 3 );" "$out"
if grep -q 'Parameters: a, (b)' "$(f mb_tricky)"; then ok "样本里有值含「, (」的参数"; else bad "样本里应有值含「, (」的参数"; fi
# 参数个数和 ? 对不上（值里恰好有「(String), 」）：不硬代，退回带 ? 的原句并说明
printf '%s\n' '==>  Preparing: select * from t where a = ?' '==> Parameters: x(String), y(String)' '<==      Total: 0' > "$TMP/sq-mismatch.log"
out="$(sq --sample 1 "$TMP/sq-mismatch.log")"
eq "参数切不准时 --sample 退回带 ? 的原句" "select * from t where a = ?;" "$out"
has "并说明要自己换值" "参数没记在日志里（或认不出）" "$(cat "$TMP/err")"
printf '%s\n' '==> Parameters: 1(Long)' '<==      Total: 1' > "$TMP/sq-orphan.log"
sq "$TMP/sq-orphan.log" > /dev/null; eq "只有参数没有语句：一次都没认出，无法判定" 3 "$?"
{ printf '%s\n' '==>  Preparing: select 1' '==> Parameters: ' '<==      Total: 1'; printf '%s\n' '==> Parameters: 1(Long)' '<==      Total: 1' | sed 's/^/[t2] x : /'; } > "$TMP/sq-part.log"
out="$(sq "$TMP/sq-part.log")"; rc=$?
eq "没发现嫌疑、但有读不懂的记录：无法判定" 3 "$rc"
has "无法判定时写明原因" "只有参数没有语句 1 条" "$out"

echo ""
echo "Test: pdlc-sqllog.sh · Hibernate"
out="$(sq "$(f h6_n1)")"; rc=$?
eq "Hibernate 6 N+1 退出 1" 1 "$rc"
has "Hibernate 6：执行次数与语句种数" "（hibernate 格式）：共 8 次执行，归并为 3 种语句" "$out"
out="$(sq --sample 1 "$(f h6_tricky)")"
eq "Hibernate 6 绑定行（(1:NUMERIC) <- [x]）代回" "insert into t_special (amt,big,birth,created_at,flag,nullable_str,str,id) values (12345.6789,9223372036854775807,'2026-12-23','2026-12-23T10:11:12.345',true,NULL,'O''Brien',default);" "$out"
out="$(sq --sample 1 "$(f h5_tricky)")"
eq "Hibernate 5 绑定行（[1] as [NUMERIC] - [x]）代回" "insert into t_special (id, amt, big, birth, created_at, flag, nullable_str, str) values (default, 12345.6789, 9223372036854775807, '2026-12-23', '2026-12-23T10:11:12.345', true, NULL, 'O''Brien');" "$out"
out="$(sq "$(f h6_native)")"
has "native query 的多行语句接在一起" "共 2 次执行，归并为 2 种语句" "$out"
out="$(sq --sample 1 "$(f h6_native)"; sq --sample 2 "$(f h6_native)")"
has "多行语句代回参数后保留换行" " where o.user_id = 1" "$out"
sq "$(f h6_threads)" > /dev/null; eq "Hibernate 两个线程各查 3 次：不报" 0 "$?"
out="$(sq "$(f show_n1)")"; rc=$?
eq "只开 show-sql（没有参数）也能报 N+1" 1 "$rc"
has "show-sql：注明日志没记参数" "日志没记参数" "$out"
out="$(sq "$(f showfmt_n1)")"; rc=$?
eq "show-sql + format_sql 的多行语句" 1 "$rc"
has "format_sql：多行语句归成一行指纹" '`select u1_0.id, u1_0.email, u1_0.name from t_user u1_0 where u1_0.id=?`' "$out"
sq --sample 1 "$(f show_n1)" > /dev/null
has "没有参数时 --sample 提示自己换值" "把 ? / %s 换成真实值" "$(cat "$TMP/err")"

echo ""
echo "Test: pdlc-sqllog.sh · p6spy"
out="$(sq "$(f p6_n1)")"; rc=$?
eq "p6spy N+1 退出 1" 1 "$rc"
has "p6spy：执行次数" "（p6spy 格式）：共 7 次执行，归并为 2 种语句" "$out"
out="$(sq --sample 1 "$(f p6_tricky)")"
has "p6spy：--sample 用代好参数的那一半" "values ('O''Brien', NULL, true," "$out"
# 语句里有 ||（PostgreSQL 字符串拼接）时，按两半指纹相同来切
printf '%s\n' "1798027039590|2|statement|connection 0|url jdbc:p6spy:postgresql://db/app|select a || ? from t where id = ?|select a || 'x' from t where id = 7" > "$TMP/sq-p6pipe.log"
out="$(sq --sample 1 "$TMP/sq-p6pipe.log")"
eq "p6spy：语句里有 || 也切得开" "select a || 'x' from t where id = 7;" "$out"
out="$(sq "$TMP/sq-p6pipe.log")"
has "p6spy：耗时列取第二段" "| 1 | 1 | 1 | 1 | 2.000 |" "$out"

echo ""
echo "Test: pdlc-sqllog.sh · Django"
out="$(sq "$(f dj_n1)")"; rc=$?
eq "Django N+1 退出 1" 1 "$rc"
has "Django：执行次数" "（django 格式）：共 7 次执行，归并为 2 种语句" "$out"
out="$(sq --sample 1 "$(f dj_multi)")"
eq "Django 多行语句（; args= 在最后一行）" "SELECT o.id,
       u.name
  FROM orders o
  JOIN users u ON u.id = o.user_id
 WHERE o.total > 50
 ORDER BY o.id;" "$out"
out="$(sq "$(f dj_batch)")"
has "Django executemany 算批量" "有 1 次是批量" "$out"
out="$(sq --sample 1 "$(f dj_pg)")"
has "Django（PostgreSQL）参数已内联，原句照用" "VALUES ('O''Brien', NULL, true, '2026-12-23 10:30:45.123456+00:00'::timestamptz" "$out"
sq "$(f dj_thread)" > /dev/null; eq "Django 带线程名的格式：按线程分开" 0 "$?"

echo ""
echo "Test: pdlc-sqllog.sh · SQLAlchemy"
out="$(sq "$(f sa_n1)")"; rc=$?
eq "SQLAlchemy N+1 退出 1" 1 "$rc"
has "SQLAlchemy：BEGIN (implicit) 不算语句" "（sqlalchemy 格式）：共 7 次执行，归并为 2 种语句" "$out"
out="$(sq --sample 1 "$(f sa_multi)")"
has "SQLAlchemy 多行语句 + 元组参数代回" " WHERE o.total > 50" "$out"
out="$(sq "$(f sa_batch)")"
has "SQLAlchemy executemany（参数是列表）与 insertmanyvalues 算批量" "批量执行：排名 1 有 3 次" "$out"
sq --sample 1 "$(f sa_pg)" > /dev/null
has "SQLAlchemy 截断的长语句：说明没法还原" "在日志里就被截断了" "$(cat "$TMP/err")"
printf '%s\n' "2026-12-23 20:04:43,723 INFO sqlalchemy.engine.Engine SELECT users.id FROM users WHERE users.id = %(pk_1)s::INTEGER AND users.name = %(n)s" \
    "2026-12-23 20:04:43,723 INFO sqlalchemy.engine.Engine [generated in 0.00011s] {'pk_1': 7, 'n': \"O'Brien\"}" > "$TMP/sq-sadict.log"
out="$(sq --sample 1 "$TMP/sq-sadict.log")"
eq "SQLAlchemy + psycopg 的字典参数按键代回" "SELECT users.id FROM users WHERE users.id = 7::INTEGER AND users.name = 'O''Brien';" "$out"

echo ""
echo "Test: pdlc-sqllog.sh · GORM"
out="$(sq "$(f gm_n1)")"; rc=$?
eq "GORM N+1 退出 1" 1 "$rc"
has "GORM：参数内联时按 SQL 原文区分参数组（样本里 id=1 查了两次）" "连续执行了 6 次，参数 5 组" "$out"
out="$(sq "$(f gm_ansi)")"; rc=$?
eq "GORM 默认彩色输出（ANSI）也认" 1 "$rc"
has "GORM 彩色：执行次数" "（gorm 格式）：共 7 次执行" "$out"
out="$(sq --sample 1 "$(f gm_multi)")"
has "GORM 多行 Raw SQL 接在一起" " WHERE u.id > 2" "$out"
out="$(sq "$(f gm_tricky)")"
has "GORM 双引号字符串（含单引号、\"\" 转义）归成同一指纹" '`` select * from `users` where name = ? ``' "$out"
out="$(sq "$(f gm_slow)")"
has "GORM SLOW SQL 标题行：耗时取内容行" "1758.642" "$out"

echo ""
echo "Test: pdlc-sqllog.sh · sqlx"
out="$(sq "$(f sx_n1)")"; rc=$?
eq "sqlx N+1 退出 1（中间夹着新连接的 PRAGMA 也连得上）" 1 "$rc"
has "sqlx：不记参数" "日志没记参数" "$out"
out="$(sq "$(f sx_tracing)")"; rc=$?
eq "sqlx 的 tracing 格式（ANSI）也认" 1 "$rc"
out="$(sq --sample 2 "$(f sx_multi)" 2>/dev/null)"
eq "sqlx：db.statement 的转义还原成多行" "SELECT u.id,
       u.name,
       o.amount
  FROM users u
  JOIN orders o ON o.user_id = u.id
 WHERE u.id > ?
   AND o.amount < ?
 ORDER BY u.id;" "$out"

echo ""
echo "Test: pdlc-sqllog.sh · 门槛、认不出与用错"
sq --min 7 "$(f mb_n1)" > /dev/null; eq "--min 7：连续 6 次不算" 0 "$?"
sq --min 1 "$(f mb_n1)" > /dev/null; eq "--min 1 拒绝" 2 "$?"
sq --sample 9 "$(f mb_n1)" > /dev/null; eq "--sample 超出语句种数退出 1" 1 "$?"
printf 'hello\nworld\n' > "$TMP/sq-none.log"
sq "$TMP/sq-none.log" > /dev/null; eq "认不出的日志：无法判定" 3 "$?"
: > "$TMP/sq-empty.log"
sq "$TMP/sq-empty.log" > /dev/null; eq "空文件：无法判定" 3 "$?"
sq "$(f mb_n1)" "$(f dj_n1)" > /dev/null; eq "不同格式的文件混着给退出 2" 2 "$?"
cat "$(f mb_n1)" "$(f p6_n1)" > "$TMP/sq-two.log"
sq "$TMP/sq-two.log" > /dev/null; eq "同一个文件里有两种格式：要求 --format" 2 "$?"
out="$(sq --format mybatis "$TMP/sq-two.log")"
has "--format 指定后只按那种读" "（mybatis 格式）：共 7 次执行" "$out"
sq --format nope "$(f mb_n1)" > /dev/null; eq "--format 不认识的值退出 2" 2 "$?"
before="$(cksum "$(f mb_n1)")"; sq "$(f mb_n1)" > /dev/null
eq "只读：日志文件不变" "$before" "$(cksum "$(f mb_n1)")"
# 指纹规则要和 pdlc-slowlog.sh 一致：fp() 及其辅助函数是拷过去的，改一处要两处一起改
fpdef() { awk '/^    # 标识符字符/{p=1} p{print} p && /^        return s$/{getline; print; exit}' "$1"; }
eq "指纹函数与 pdlc-slowlog.sh 逐字一致" "$(fpdef "$SL")" "$(fpdef "$SQ")"

echo ""
echo "Test: pdlc-sqllog.sh · 第二轮对抗审查"
A2="$TMP/a2.log"
TS='2026-12-25 10:00:00.000 [exec-1] DEBUG m.U -'
# mb <SQL> <参数> [前缀]：一次完整的 MyBatis 执行
mb() { local p="${3:-$TS}"; printf '%s ==>  Preparing: %s\n%s ==> Parameters: %s\n%s <==      Total: 1\n' "$p" "$1" "$p" "$2" "$p"; }
a2() { out="$(sq "$A2")"; rc=$?; eq "$1" "$2" "$rc"; }
smp() { out="$(sq --sample 1 "$A2")"; eq "$1" "$2" "$out"; }
Q='select * from item where order_id = ?'

{ for i in 1 2 3 4 5 6; do mb "$Q" "$i(Long)"; done; for i in 1 2 3 4 5; do mb "select $i from x$i" ""; done; for i in 1 2 3 4 5 6 7; do mb "$Q" "9(Long)"; done; } > "$A2"
a2 "前面有 N+1、后面有一段更长的重复查询：照样报" 1
for i in 1 2 3 4 5 6; do mb "$Q" "$i(Long)"; done | grep '==>' > "$A2"
a2 "MyBatis 只采到 ==> 行：不当成批量" 1
{ printf '%s ==>  Preparing: insert into t values (?)\n' "$TS"; for i in 1 2 3 4 5 6; do printf '%s ==> Parameters: %s(Long)\n' "$TS" "$i"; done; } > "$A2"
a2 "MyBatis addBatch（一次 Preparing、多组参数）：仍算批量" 0
for i in 1 2 3 4 5 6; do mb 'insert into doc(body) values (?)' "$(printf '{\n  "id": %s\n}(String)' "$i")"; done > "$A2"
a2 "MyBatis 参数值里有换行：按完整的值区分" 1
{ mb 'select * from t where a = ? and b = ?' "$(printf 'x\ny(String), 5(Long)')"; } > "$A2"
smp "MyBatis 参数值里有换行：代回完整的值" "$(printf "select * from t where a = 'x\ny' and b = 5;")"
for i in 1 2 3 4 5 6; do mb "$Q" "$i(Long)" "2026-12-25T10:00:00.000+08:00 DEBUG 1 --- [app] [nio-8080-exec-1] [803b448a0489f84084905d3093480352-000000000000${i}eef] m.U :"; done > "$A2"
a2 "线程名后面跟着 traceId-spanId：不当成线程" 1
for i in 1 2 3 4 5 6; do mb "$Q" "$i(Long)" "10:00:00.000 [exec-1] DEBUG [userId=$i] m.U -"; done > "$A2"
a2 "线程名后面跟着 [键=值]：不当成线程" 1
{ mb 'select * from s where o=? and k IN(?)' '1(Long), 1(Long)'; mb 'select * from s where o=? and k IN(?,?)' '2(Long), 1(Long), 2(Long)'; mb 'select * from s where o=? and k in (?,?,?)' '3(Long), 1(Long), 2(Long), 3(Long)'; } > "$A2"
out="$(sq "$A2")"; has "IN 后面没有空格、个数不同：算同一种" "归并为 1 种语句" "$out"
SA='2026-12-25 10:00:00,000 INFO [t1] sqlalchemy.engine.Engine'
for i in 1 2; do printf '%s SELECT s.id \nFROM s \nWHERE s.k IN (%%(k_1_%s)s::INTEGER%s)\n%s [generated in 0.0001s] {}\n' "$SA" "$i" "$([ "$i" = 2 ] && printf ', %%(k_1_9)s::INTEGER')" "$SA"; done > "$A2"
out="$(sq "$A2")"; has "SQLAlchemy 的 IN (%(名字)s::类型)：算同一种" "归并为 1 种语句" "$out"
printf '%s DELETE FROM jobs WHERE state = ?\nAND ERROR IS NULL\nAND owner = ?\n%s [caching disabled 0.0001s] (%s)\n' "$SA" "$SA" "'done', 'bob'" > "$A2"
smp "续行以 AND ERROR 开头：条件不丢；认 caching disabled 标头" "$(printf "DELETE FROM jobs WHERE state = 'done'\nAND ERROR IS NULL\nAND owner = 'bob';")"
mb 'delete from t -- only expired where id = ? and tenant = ?' '5(Long), 7(Long)' > "$A2"
smp "压成一行的 -- 注释：不代回参数" "delete from t -- only expired where id = ? and tenant = ?;"
has "压成一行的 -- 注释：说明不能直接跑" "不能直接跑" "$(cat "$TMP/err")"
{ mb 'select a from t -- x where b = ?' '1(Long)'; mb 'select a from t -- x where c = ?' '1(Long)'; } > "$A2"
out="$(sq "$A2")"; has "压成一行的 -- 注释：后面不同的不并成一种" "归并为 2 种语句" "$out"
for i in 1 2 3 4 5 6; do printf '\n2026/12/23 19:40:25 /a/b.go:12\n[0.048ms] [rows:1] UPDATE posts SET body='"'"'Dear all,\nnote %s'"'"' WHERE id = 1\n' "$i"; done > "$A2"
a2 "GORM 字符串值里有换行：按完整的值区分" 1
smp "GORM 字符串值里有换行：WHERE 不丢" "$(printf "UPDATE posts SET body='Dear all,\nnote 1' WHERE id = 1;")"

HS='10:00:00.000 [exec-1] DEBUG org.hibernate.SQL -'; HB='10:00:00.000 [exec-1] TRACE o.h.orm.jdbc.bind - binding parameter'
for i in 1 2 3 4 5 6; do printf '%s select * from item where order_id=?\nhandling row sku-%s\n' "$HS" "$i"; done > "$A2"
a2 "Hibernate：程序自己打印的行不拼进语句" 1
printf '%s select * from t where code=?\n%s (1:VARCHAR) <- [arr[0]\nsecond line]\n' "$HS" "$HB" > "$A2"
smp "Hibernate：值的第一行正好以 ] 结尾，不代回半截" "select * from t where code=?;"
printf '%s select * from t where h=?\n%s (1:VARBINARY) <- [[1, 2, 3]]\n' "$HS" "$HB" > "$A2"
smp "Hibernate：二进制值不代回" "select * from t where h=?;"
for i in 1 2 3 4 5 6; do echo 'Hibernate: select * from item where order_id=?'; done > "$TMP/a2b.log"
sq "$TMP/a2b.log" "$A2" > /dev/null; eq "两份日志配置不同：只开 show-sql 的那份照样算" 1 "$?"
{ printf '%s select 1\nHibernate: select 1\n' "$HS"; cat "$TMP/a2b.log"; } > "$A2"
a2 "同一份日志里有一段只开了 show-sql：无法判定" 3

{ mb "select data #>> '{a}' from users where id = ?" '1(Long)'; mb "select data #>> '{a}' from items where id = ?" '1(Long)'; } > "$A2"
out="$(sq "$A2")"; has "PostgreSQL 的 #>> 不是注释" "归并为 2 种语句" "$out"
{ mb "select * from u where n like ? escape '\\' and a = ?" '%x(String), 1(Long)'; mb "select * from u where n like ? escape '\\' and b = ?" '%x(String), 1(Long)'; } > "$A2"
out="$(sq "$A2")"; has "ESCAPE '\\'：后半句不吞掉" "归并为 2 种语句" "$out"
smp "ESCAPE '\\'：参数代得回" "select * from u where n like '%x' escape '\\' and a = 1;"
for i in 1 2 3; do mb "$Q" "$i(Long)"; done > "$A2"; for i in 4 5 6; do mb "$Q" "$i(Long)"; done > "$TMP/a2b.log"
sq "$A2" "$TMP/a2b.log" > /dev/null; eq "两份日志的线程同名：连续段不跨文件" 0 "$?"

for i in 1 2 3 4 5 6; do mb "$Q" "$i(Long)"; done > "$A2"
want="$(sq "$A2" | sed 1d)"
python3 - "$A2" "$TMP" <<'PY'
import json, sys
L = open(sys.argv[1], encoding="utf-8").read().splitlines(); d = sys.argv[2]
def w(n, ls): open(f"{d}/w-{n}.log", "w", encoding="utf-8").write("\n".join(ls) + "\n")
w("bom", ["\ufeff" + L[0]] + L[1:])
w("compose", ["app-1  | " + x for x in L])
w("cri", ["2026-12-25T10:00:00.1Z stdout F " + x for x in L])
w("stamp", ["2026-12-25T10:00:00.1Z " + x for x in L])
w("docker", [json.dumps({"log": x + "\n", "stream": "stdout", "time": "2026-12-25T10:00:00Z"}) for x in L])
w("json", [json.dumps({"@timestamp": "t", "thread_name": "exec-1", "logger_name": "m.U", "message": x.split(" - ")[-1], "level": "DEBUG", "mdc": {"message": "z"}}) for x in L])
w("two", [f"{a}  | {y}" for x in L for a, y in (("app-1", x), ("app-2", x.replace("(Long)", "0(Long)")))])
PY
for k in bom compose cri stamp docker; do
    out="$(sq "$TMP/w-$k.log" | sed 1d)"; eq "日志外壳 ${k}：结果和没有外壳时一样" "$want" "$out"
done
out="$(sq "$TMP/w-json.log")"; eq "一行一条的 JSON 日志：报 N+1" 1 "$?"
eq "一行一条的 JSON 日志：原句干净" "select * from item where order_id = 1;" "$(sq --sample 1 "$TMP/w-json.log")"
out="$(sq "$TMP/w-two.log")"; has "compose 两个容器交错：各算各的" "共 12 次执行，归并为 1 种语句" "$out"; has "compose 两个容器交错：最长连续 6" "| 12 | 12 | 6 |" "$out"
printf '%s\n' '{"message":"==>  Preparing: select * from t where n = ?","thread":"main"}' '{"message":"==> Parameters: \u5f20\u4e09 \ud83d\ude00 \"q\"(String)","thread":"main"}' > "$A2"
smp "JSON 日志：\\u 转义还原成文字" "select * from t where n = '张三 😀 \"q\"';"
P6='1700000000000|3|statement|connection 0|jdbc:h2:mem:x'
for i in 1 2 3 4 5 6; do echo "10:00:00.000 [exec-1] INFO p6spy - $P6|select * from i where o=?|select * from i where o=$i"; done > "$A2"
a2 "p6spy 走 SLF4J、带日志前缀：认得出" 1
echo "$P6|select a||b from i where o=? and p=?|select a||b from i where o=null and p=true" > "$A2"
a2 "p6spy：语句里有 ||、参数是 null 和布尔：切得开" 0
smp "p6spy：同上，原句对" "select a||b from i where o=null and p=true;"
mb "select $(printf 'ab'; for i in $(seq 80); do printf '字'; done) from t" "" > "$A2"
if sq "$A2" | iconv -f utf-8 -t utf-8 > /dev/null 2>&1; then ok "长指纹截断不切开汉字"; else bad "长指纹截断不切开汉字"; fi
awk 'BEGIN { for (i = 0; i < 12000; i++) printf "10:00:00.000 [e-1] DEBUG m.U - ==>  Preparing: select c%d from t%d where id = ?\n10:00:00.000 [e-1] DEBUG m.U - ==> Parameters: 1(Long)\n10:00:00.000 [e-1] DEBUG m.U - <==      Total: 1\n", i, i }' > "$A2"
"$BASH_BIN" -c '"$1" "$2" "$3" > /dev/null; times > "$4"' _ "$BASH_BIN" "$SQ" "$A2" "$TMP/times"
cpu="$(awk 'NR == 2 { split($1, a, /[ms]/); split($2, b, /[ms]/); printf "%d", a[1] * 60 + a[2] + b[1] * 60 + b[2] }' "$TMP/times")"
if [ "${cpu:-99}" -le 10 ]; then ok "1.2 万种语句：CPU 时间 ${cpu} 秒，不超过 10 秒"; else bad "1.2 万种语句：CPU 时间 ${cpu} 秒，超过 10 秒"; fi

echo ""
echo "Test: pdlc-sqllog.sh · 日志没记参数、续行吞日志、多线程交错"
# 只开 org.hibernate.SQL、没开参数绑定 TRACE（最常见的配置）：是「没记参数」，不是「参数都相同」
grep -v 'binding parameter' "$(f h6_n1)" > "$TMP/sq-h6nobind.log"
out="$(sq "$TMP/sq-h6nobind.log")"; rc=$?
eq "Hibernate 没开参数绑定日志：照样报 N+1" 1 "$rc"
has "Hibernate 没开参数绑定日志：注明日志没记参数" "日志没记参数" "$out"
# logback 默认格式以时刻开头（不是日期），每条 SQL 后面跟一行应用日志：不能拼进语句
cat > "$TMP/sq-hhmm.log" <<'EOF'
20:42:56.137 [main] DEBUG org.hibernate.SQL - select p1_0.id,p1_0.name from t_pet p1_0 where p1_0.name=?
20:42:56.164 [main] INFO  demo.Runner - checked pet of alice
20:42:56.165 [main] DEBUG org.hibernate.SQL - select p1_0.id,p1_0.name from t_pet p1_0 where p1_0.name=?
20:42:56.165 [main] INFO  demo.Runner - checked pet of bob
20:42:56.166 [main] DEBUG org.hibernate.SQL - select p1_0.id,p1_0.name from t_pet p1_0 where p1_0.name=?
20:42:56.166 [main] INFO  demo.Runner - checked pet of carol
20:42:56.167 [main] DEBUG org.hibernate.SQL - select p1_0.id,p1_0.name from t_pet p1_0 where p1_0.name=?
	at demo.Runner.check(Runner.java:42)
20:42:56.167 [main] DEBUG org.hibernate.SQL - select p1_0.id,p1_0.name from t_pet p1_0 where p1_0.name=?
{"level":"info","msg":"checked pet of erin"}
EOF
out="$(sq "$TMP/sq-hhmm.log")"; rc=$?
eq "以时刻开头的日志、语句后面夹着应用日志 / 堆栈 / JSON：不拼进语句" 1 "$rc"
has "夹着应用日志时仍归成一种语句" "共 5 次执行，归并为 1 种语句" "$out"
out="$(sq --sample 1 "$TMP/sq-hhmm.log" 2>/dev/null)"
eq "--sample 不带应用日志" "select p1_0.id,p1_0.name from t_pet p1_0 where p1_0.name=?;" "$out"
head -1 "$TMP/sq-hhmm.log" > "$TMP/sq-one.log"     # 文件最后一行就是语句：下一个文件的分隔符不能接到它后面
if sq --sample 1 "$TMP/sq-one.log" "$TMP/sq-one.log" 2>/dev/null | od -c | grep -q '035'; then bad "文件分隔符不应进到语句里"; else ok "文件分隔符不进语句"; fi
# GORM 开了 ParameterizedQueries：语句里是 ?、不带参数
sed 's/WHERE id = [0-9]*/WHERE id = ?/' "$(f gm_n1)" > "$TMP/sq-gmpq.log"
sq "$TMP/sq-gmpq.log" > /dev/null; eq "GORM 参数化日志（不带参数）：照样报 N+1" 1 "$?"
# GORM 后面接 logrus 的日志行：不拼进语句
awk '{ print } /^\[[0-9.]+ms\]/ { print "time=\"2026-12-23T19:40:25+08:00\" level=info msg=\"loaded\" user=u" NR }' "$(f gm_n1)" > "$TMP/sq-gmlogrus.log"
out="$(sq "$TMP/sq-gmlogrus.log")"; rc=$?
eq "GORM 后面夹着 logrus 日志：照样报 N+1" 1 "$rc"
has "GORM 夹着 logrus 日志：语句种数不变" "共 7 次执行，归并为 2 种语句" "$out"
# SQLAlchemy hide_parameters=True
sed -E 's/(\[generated in [^]]*\]|\[cached since [^]]*\]) .*/\1 [SQL parameters hidden due to hide_parameters=True]/' "$(f sa_n1)" > "$TMP/sq-sahide.log"
if grep -q 'parameters hidden' "$TMP/sq-sahide.log"; then ok "造出了 hide_parameters 的日志"; else bad "应造出 hide_parameters 的日志"; fi
out="$(sq "$TMP/sq-sahide.log")"; rc=$?
eq "SQLAlchemy hide_parameters：照样报 N+1，不当成批量" 1 "$rc"
hasnt "SQLAlchemy hide_parameters：不算批量" "批量执行" "$out"
# SQLAlchemy echo="debug"：Row / Col 是结果行，不是语句
{ echo "2026-12-23 20:47:45,694 INFO sqlalchemy.engine.Engine select id, uid from o"
  echo "2026-12-23 20:47:45,694 INFO sqlalchemy.engine.Engine [generated in 0.00009s] ()"
  for i in 1 2 3 4 5 6; do
    echo "2026-12-23 20:47:45,695 INFO sqlalchemy.engine.Engine select id from o where uid = ?"
    echo "2026-12-23 20:47:45,695 INFO sqlalchemy.engine.Engine [cached since 0.0004s ago] ($i,)"
    echo "2026-12-23 20:47:45,695 DEBUG sqlalchemy.engine.Engine Col ('id',)"
    echo "2026-12-23 20:47:45,695 DEBUG sqlalchemy.engine.Engine Row ($i,)"
    echo "2026-12-23 20:47:45,695 DEBUG sqlalchemy.engine.Engine Row ($((i + 10)),)"
  done; } > "$TMP/sq-sadebug.log"
out="$(sq "$TMP/sq-sadebug.log")"; rc=$?
eq "SQLAlchemy echo=debug：结果行不算语句，N+1 照报" 1 "$rc"
has "SQLAlchemy echo=debug：只有两种语句" "共 7 次执行，归并为 2 种语句" "$out"
# 没有线程名、两个线程交错：配对不可信，判无法判定；带线程名就各配各的
{ for i in 1 2 3 4 5 6; do
    echo "==>  Preparing: select id from t_user where id = ?"; echo "==> Parameters: $i(Long)"
    echo "==>  Preparing: select id from t_order where uid = ?"; echo "<==      Total: 1"
    echo "==> Parameters: $((i + 100))(Long)"; echo "<==      Total: 1"; done; } > "$TMP/sq-mbstag.log"
out="$(sq "$TMP/sq-mbstag.log")"; rc=$?
eq "MyBatis 没有线程名、两线程交错：无法判定" 3 "$rc"
has "交错时要求加上线程名" "加上线程名" "$out"
sq --sample 1 "$TMP/sq-mbstag.log" > /dev/null; eq "交错时 --sample 也不给可能配错的原句" 3 "$?"
awk '/t_user/ { t = "[A] " } /t_order/ { t = "[B] " } /Parameters: [0-9](\(|$)/ { t = "[A] " } /Parameters: 1[0-9][0-9]/ { t = "[B] " }
     /Total/ { n++; t = (n % 2) ? "[A] " : "[B] " } { print t $0 }' "$TMP/sq-mbstag.log" > "$TMP/sq-mbstagth.log"
out="$(sq "$TMP/sq-mbstagth.log")"; rc=$?
eq "带线程名的交错：各配各的，两条都报" 1 "$rc"
has "带线程名的交错：t_user 6 次连续" "在线程 A 里连续执行了 6 次，参数 6 组" "$out"
has "带线程名的交错：t_order 6 次连续" "在线程 B 里连续执行了 6 次，参数 6 组" "$out"
printf '%s\n' "2026-12-23 20:00:00,001 INFO sqlalchemy.engine.Engine select * from u where name = ?" \
    "2026-12-23 20:00:00,001 INFO sqlalchemy.engine.Engine select * from o where st = ?" \
    "2026-12-23 20:00:00,002 INFO sqlalchemy.engine.Engine [generated in 0.0001s] ('S0',)" \
    "2026-12-23 20:00:00,002 INFO sqlalchemy.engine.Engine [generated in 0.0001s] (2,)" > "$TMP/sq-sathr.log"
sq "$TMP/sq-sathr.log" > /dev/null; eq "SQLAlchemy 没有线程名、语句和参数交错：无法判定" 3 "$?"
sed -e '1s/INFO /INFO [T1] /' -e '3s/INFO /INFO [T1] /' -e '2s/INFO /INFO [T2] /' -e '4s/INFO /INFO [T2] /' "$TMP/sq-sathr.log" > "$TMP/sq-sathr2.log"
out="$(sq --sample 1 "$TMP/sq-sathr2.log"; sq --sample 2 "$TMP/sq-sathr2.log")"
has "SQLAlchemy 带线程名：参数配回自己的语句（字符串）" "select * from u where name = 'S0';" "$out"
has "SQLAlchemy 带线程名：参数配回自己的语句（数字）" "select * from o where st = 2;" "$out"
# p6spy 的 connection N 不能当线程：P6DataSource 包在连接池外层时每取一次连接换一个编号
{ for i in 1 2 3 4 5 6; do
    echo "1798027039588|0|statement|connection $i|url jdbc:p6spy:h2:mem:demo|select * from t_user where id = ?|select * from t_user where id = $i"; done; } > "$TMP/sq-p6conn.log"
sq "$TMP/sq-p6conn.log" > /dev/null; eq "p6spy 每条语句换一个 connection 编号：照样报 N+1" 1 "$?"
# sqlx 短语句（不超过 4 个词）的 db.statement 是空的，完整语句在 summary 里
for i in 1 2 3 4 5 6; do echo '[2026-12-23T11:42:21Z DEBUG sqlx::query] summary="INSERT INTO t VALUES($1,$2)" db.statement="" rows_affected=1 rows_returned=0 elapsed=42.041µs elapsed_secs=4.2041e-5'; done > "$TMP/sq-sxshort.log"
out="$(sq "$TMP/sq-sxshort.log")"; rc=$?
eq "sqlx 短语句：从 summary 取语句，循环插入照报" 1 "$rc"
has "sqlx 短语句：报成循环逐条写入" "循环逐条写入" "$out"

# Hibernate 没有线程名、native query 跨多行、没开参数绑定：续行要接上，参数记「没记」
for i in 1 2 3 4 5 6; do printf '%s\n' "2026-12-23 20:00:0$i.001 DEBUG org.hibernate.SQL - select u.id," "       u.name" "  from t_user u" " where u.id=?"; done > "$TMP/sq-h6ml.log"
out="$(sq "$TMP/sq-h6ml.log")"; rc=$?
eq "Hibernate 没有线程名的多行语句：续行接上、照样报 N+1" 1 "$rc"
has "Hibernate 没有线程名的多行语句：指纹是整条语句" '`select u.id, u.name from t_user u where u.id=?`' "$out"
# PostgreSQL 的 '\'（不是转义）让按 MySQL 规则数出的 ? 个数为 0：没有绑定行时照样记「没记参数」
for i in 1 2 3 4 5 6; do printf '%s\n' "2026-12-23T20:00:00.001+08:00 DEBUG 1 --- [main] org.hibernate.SQL : select replace(f.path, '\\', '/') from t_file f where f.owner_id = ?" \
    "2026-12-23T20:00:00.001+08:00 TRACE 1 --- [main] org.hibernate.orm.jdbc.bind : binding parameter (1:BIGINT) <- [$i]"; done > "$TMP/sq-pgbs.log"
sq "$TMP/sq-pgbs.log" > /dev/null; eq "语句里有 PostgreSQL 的 '\\'（数出的 ? 个数和绑定行对不上）：按绑定的值区分参数" 1 "$?"
sq --sample 1 "$TMP/sq-pgbs.log" > /dev/null
has "个数对不上时不代回、提示自己换值" "参数没记在日志里（或认不出）" "$(cat "$TMP/err")"
# MyBatis 没有线程名：另一个线程的 Preparing 插在 Preparing 和 Parameters 之间
{ for i in 1 2 3 4 5 6; do printf '%s\n' "==>  Preparing: select id from t_user where id = ?" "==>  Preparing: select v from t_config where k = ?" \
    "==> Parameters: $i(Long)" "<==      Total: 1" "==> Parameters: k$i(String)" "<==      Total: 1"; done; } > "$TMP/sq-mbprep2.log"
sq "$TMP/sq-mbprep2.log" > /dev/null; eq "MyBatis 两条 Preparing 紧挨着（没有线程名）：无法判定" 3 "$?"
# MyBatis 中途截取的日志：开头的孤儿结果行不当成交错
{ echo "<==      Total: 1"; cat "$(f mb_stdout)"; } > "$TMP/sq-mbcut.log"
sq "$TMP/sq-mbcut.log" > /dev/null; eq "日志从中间截取、开头有孤儿结果行：照样报 N+1" 1 "$?"
# REUSE 执行器交替执行两条语句：第二轮起不再打 Preparing，按占位符个数和参数类型找回是哪一条
{ printf '%s\n' "==>  Preparing: select id from t_user where id = ?" "==> Parameters: 1(Long)" "<==      Total: 1" \
    "==>  Preparing: select v from t_config where k = ?" "==> Parameters: a(String)" "<==      Total: 1"
  for i in 2 3 4 5 6; do printf '%s\n' "==> Parameters: $i(Long)" "<==      Total: 1" "==> Parameters: a(String)" "<==      Total: 1"; done; } > "$TMP/sq-mbreuse2.log"
out="$(sq "$TMP/sq-mbreuse2.log")"; rc=$?
eq "REUSE 交替执行：按参数类型配回，N+1 照报" 1 "$rc"
has "REUSE 交替执行：t_user 6 次 6 组参数" "连续执行了 6 次，参数 6 组（\`select id from t_user where id = ?\`）" "$out"
out="$(sq --sample 2 "$TMP/sq-mbreuse2.log")"
eq "REUSE 交替执行：t_config 的原句代的是字符串" "select v from t_config where k = 'a';" "$out"
sed 's/where k = ?/where uid = ?/; s/a(String)/7(Long)/' "$TMP/sq-mbreuse2.log" > "$TMP/sq-mbreuse3.log"
out="$(sq "$TMP/sq-mbreuse3.log")"; rc=$?
eq "REUSE 交替执行、两条语句参数类型一样：分不清，无法判定" 3 "$rc"
has "REUSE 分不清时写明原因" "REUSE 执行器交替执行几条语句" "$out"
# GORM + PostgreSQL 开 ParameterizedQueries：占位符是 $1
for i in 1 2 3 4 5 6; do printf '\n%s\n%s\n' "2026/12/23 19:40:25 /home/dev/app/main.go:80" '[0.071ms] [rows:1] SELECT * FROM "users" WHERE id = $1'; done > "$TMP/sq-gmpg.log"
sq "$TMP/sq-gmpg.log" > /dev/null; eq "GORM 的 \$1 占位符：没记参数，照样报 N+1" 1 "$?"
# GORM 后面跟着程序自己的普通输出（不像日志，也不像 SQL）：不拼进语句
awk 'BEGIN { split("alice bob carol dave erin frank grace", nm, " ") } { print } /^\[[0-9.]+ms\]/ { print "loaded order of " nm[++i] }' "$(f gm_n1)" > "$TMP/sq-gmprint.log"
sq "$TMP/sq-gmprint.log" > /dev/null; eq "GORM 后面跟着程序的普通输出：照样报 N+1" 1 "$?"
# GORM 的 Raw SQL 里有空行：后半段接不上，要说出来
for i in 1 2 3 4 5 6; do printf '\n%s\n%s\n%s\n\n%s\n' "2026/12/23 19:40:25 /home/dev/app/main.go:91" "[0.040ms] [rows:1] SELECT u.id, u.name" "FROM users u" "WHERE u.id = $i"; done > "$TMP/sq-gmblank.log"
out="$(sq "$TMP/sq-gmblank.log")"; rc=$?
eq "GORM 语句中间有空行：无法判定" 3 "$rc"
has "GORM 语句中间有空行：写明原因" "GORM 语句中间有空行" "$out"
# Hibernate 日志格式「[%thread] %-5level …」：应用日志行也要认出来
for n in alice bob carol dave erin frank; do printf '%s\n' "[main] DEBUG org.hibernate.SQL - select u.id from t_user u where u.id=?" "[main] INFO  com.example.Svc - loaded $n"; done > "$TMP/sq-h6lvl.log"
out="$(sq "$TMP/sq-h6lvl.log")"; rc=$?
eq "「[线程] 级别」开头的应用日志不拼进语句" 1 "$rc"
has "「[线程] 级别」格式：只有一种语句" "共 6 次执行，归并为 1 种语句" "$out"
# show-sql 与 org.hibernate.SQL 同时开着：同一次执行记两遍，只认一路
# Hibernate 先写 org.hibernate.SQL 日志、再往 stdout 打「Hibernate: 」
awk '{ print } /org\.hibernate\.SQL/ { s = $0; sub(/.*org\.hibernate\.SQL[^:]*: /, "", s); print "Hibernate: " s }' "$(f h6_n1)" > "$TMP/sq-h6both.log"
out="$(sq "$TMP/sq-h6both.log")"
has "show-sql 与 org.hibernate.SQL 同时开：次数不翻倍" "共 8 次执行，归并为 3 种语句" "$out"
sq --sample 1 "$TMP/sq-h6both.log" > "$TMP/sq-h6both.out" 2>&1
hasnt "show-sql 与 org.hibernate.SQL 同时开：参数照样代回" "参数没记在日志里" "$(cat "$TMP/sq-h6both.out")"
# SQLAlchemy：长参数只显示首尾，显示出来的部分一样：不能当成参数相同
for i in 1 2 3 4 5 6; do printf '%s\n' "2026-12-23 19:59:56,797 INFO sqlalchemy.engine.Engine INSERT INTO mail (body) VALUES (?)" \
    "2026-12-23 19:59:56,797 INFO sqlalchemy.engine.Engine [cached since 0.001s ago] ('<html><p>Dear ... (431 characters truncated) ... reply.</p></html>',)"; done > "$TMP/sq-satrunc.log"
out="$(sq "$TMP/sq-satrunc.log")"; rc=$?
eq "SQLAlchemy 截断的长参数：按没记参数算，循环插入照报" 1 "$rc"
# SQLAlchemy AUTOCOMMIT 的 BEGIN / COMMIT 写法不是语句；logging.basicConfig 的默认格式也认
printf '%s\n' "INFO:sqlalchemy.engine.Engine:BEGIN (implicit; DBAPI should not BEGIN due to autocommit mode)" \
    "INFO:sqlalchemy.engine.Engine:select 1" "INFO:sqlalchemy.engine.Engine:[raw sql] ()" \
    "INFO:sqlalchemy.engine.Engine:COMMIT using DBAPI connection.commit(), has no effect due to autocommit mode" > "$TMP/sq-saauto.log"
out="$(sq "$TMP/sq-saauto.log")"; rc=$?
eq "AUTOCOMMIT 的 BEGIN / COMMIT 不算语句、basicConfig 格式也认" 0 "$rc"
has "AUTOCOMMIT：只有 1 次执行" "共 1 次执行，归并为 1 种语句" "$out"
echo ""
echo "Test: pdlc-sqllog.sh · 双引号是标识符还是字符串"
# dq <名字>：从 stdin 读语句（一行一条），包成 Django 的日志行；gdq 包成 GORM 的（SQLite 日志里字符串用双引号）
dq() { awk '{ printf "(0.001) %s; args=(); alias=default\n", $0 }' > "$TMP/dq-$1.log"; }
gdq() { awk '{ printf "\n2026/12/24 10:00:00 /home/dev/app/main.go:10\n[0.048ms] [rows:1] %s\n", $0 }' > "$TMP/dq-$1.log"; }
# dqis <说明> <名字> <期望退出码> <期望归并成几种>
dqis() {
    out="$(sq "$TMP/dq-$2.log")"; rc=$?
    eq "$1：退出码" "$3" "$rc"
    has "$1：归并为 $4 种" "归并为 $4 种语句" "$out"
}
for t in a b c d e f; do echo "SELECT \"t_$t\".\"id\", \"t_$t\".\"name\" FROM \"t_$t\" WHERE \"t_$t\".\"id\" = 1 LIMIT 21"; done | dq tables
dqis "6 张不同的表各查一次，不是 N+1" tables 0 6
has "指纹里保留双引号表名" 'from "t_a" where "t_a"."id" = ?' "$out"
for t in a b c d e f; do echo "SELECT \"id\" FROM \"t_$t\" WHERE \"id\" = 1"; done | dq bare
dqis "列名不带表前缀" bare 0 6
for t in a b c d e f; do echo "SELECT \"$t\" FROM \"t\" WHERE \"$t\" = 1"; done | dq cols
dqis "同一张表按不同的列查" cols 0 6
for t in a b c d e f; do echo "INSERT INTO \"t_$t\" (\"x\") VALUES (1) RETURNING \"t_$t\".\"id\""; done | dq ins
dqis "往不同的表各插一行" ins 0 6
for t in a b c d e f; do echo "UPDATE \"t_$t\" SET \"x\" = 1 WHERE \"id\" = 2"; done | dq upd
dqis "更新不同的表" upd 0 6
for t in a b c d e f; do echo "DELETE FROM \"t_$t\" WHERE \"id\" = 2"; done | dq del
dqis "删不同的表" del 0 6
for t in a b c d e f; do echo "SELECT o.id FROM orders o JOIN \"t_$t\" x ON x.id = o.xid"; done | dq join
dqis "只有 join 的表带双引号" join 0 6
for t in a b c d e f; do echo "SELECT \"t\".\"data\" #>> '{k}' FROM \"t\" JOIN \"t_$t\" ON true"; done | dq json
dqis "PostgreSQL 的 #>> 不当成 MySQL 的 # 注释" json 0 6
for t in a b c d e f; do printf '%s\n' "SELECT \"t\".\"id\" FROM \"t\" WHERE \"t\".\"p\" = 'C:\\' AND \"t\".\"$t\" = 'x'"; done | dq bs
dqis "PostgreSQL 字符串以反斜杠结尾，后面的列名不被吞掉" bs 0 6
for i in 1 2 3 4 5 6; do echo "SELECT \"u\".\"id\" FROM \"u\" WHERE \"u\".\"id\" = $i"; done | dq n1
dqis "带双引号标识符的真 N+1 照样报" n1 1 1

# 反方向：双引号是字符串时仍要归一，否则每个值各算一种语句，漏报
for v in a b c d e f; do echo "SELECT id FROM u WHERE name = \"$v\""; done | dq mystr
dqis "MySQL 的双引号字符串" mystr 1 1
for v in a b c d e f; do echo "SELECT TRIM(BOTH \"$v\" FROM \"x$v\"), EXTRACT(YEAR FROM \"202$v\") FROM u WHERE id = 1"; done | dq trim
dqis "trim / extract 里的 from 后面是字符串，不算标识符的证据" trim 1 1
for v in a b c d e f; do echo "SELECT id FROM u WHERE name = \"it\\\"s from $v\" AND x = \"$v\""; done | dq myesc
dqis "MySQL 双引号字符串里有转义的双引号" myesc 1 1
for v in a b c d e f; do echo "SELECT id FROM u WHERE s = 'select 1 from \"$v\"'"; done | dq insq
dqis "单引号字符串里的双引号不算证据" insq 1 1
for v in a b c d e f; do echo "SELECT id FROM u /* from \"$v\" */ WHERE s = \"$v\""; done | dq incmt
dqis "注释里的双引号不算证据" incmt 1 1
for v in a b c d e f; do echo "SELECT * FROM \"users\" WHERE name = \"$v\""; done | gdq gm
dqis "GORM + SQLite：表名和字符串都是双引号" gm 1 1
has "表名保留、字符串归一" 'from "users" where name = ?' "$out"
for v in a b c d e f; do echo "SELECT * FROM \"users\" WHERE name IN (\"$v\",\"x$v\") AND k BETWEEN \"$v\" AND \"z$v\" AND n LIKE \"$v%\""; done | gdq gmin
dqis "GORM + SQLite：in、between、like 里的字符串" gmin 1 1
for v in a b c d e f; do echo "INSERT INTO \"users\" (\"name\",\"at\") VALUES (\"$v\",\"2$v\"),(\"y$v\",\"3$v\") RETURNING \"id\""; done | gdq gmins
dqis "GORM + SQLite：values 里的字符串" gmins 1 1
has "values 外的列名保留" '("name","at") values' "$out"
# 对抗审查找出的
for v in a b c d e f; do printf '%s\n' "SELECT id FROM t WHERE a = \"edit the \\\".env$v\\\" file\""; done | dq mydot
dqis "MySQL 字符串里转义引号后面紧跟点，不算证据" mydot 1 1
for v in a b c d e f; do printf '%s\n' "SELECT id FROM t WHERE a = \"$v\\\"\" AND b = \".com\""; done | dq mydot2
dqis "MySQL 字符串以转义引号结尾，后面另一个串以点开头" mydot2 1 1
for t in a b c d e f; do echo "CREATE TABLE \"t_$t\" (\"id\" integer)"; done | dq ddl
dqis "建不同的表" ddl 0 6
for t in a b c d e f; do echo "CREATE INDEX \"i_$t\" ON \"t_$t\" (\"x\")"; done | dq idx
dqis "建不同的索引" idx 0 6
for t in a b c d e f; do echo "DROP TABLE IF EXISTS \"t_$t\" CASCADE"; done | dq drop
dqis "删不同的表（IF EXISTS）" drop 0 6
for t in a b c d e f; do echo "TRUNCATE \"t_$t\""; done | dq trunc
dqis "清空不同的表" trunc 0 6
for t in a b c d e f; do echo "UPDATE u SET x = 1 FROM \"t_$t\" WHERE u.id = 1"; done | dq updfrom
dqis "UPDATE … FROM 不同的表" updfrom 0 6
for t in a b c d e f; do echo "SELECT \"fn_$t\"(1)"; done | dq func
dqis "带双引号的函数名" func 0 6
{ for t in a b c d e f; do echo "SAVEPOINT \"s1_x$t\""; echo "INSERT INTO \"t_$t\" (\"x\") VALUES (1)"; echo "RELEASE SAVEPOINT \"s1_x$t\""; done; } | dq sp
dqis "嵌套事务的 SAVEPOINT 不计入" sp 0 6
{ printf '(0.001) INSERT INTO t (a, b) VALUES ("x", 0x'; awk 'BEGIN { for (i = 0; i < 25000; i++) printf "ABCDEF0123456789" }'; echo '); args=(); alias=default'; } > "$TMP/dq-hex.log"
times > "$TMP/hex-t0"
out="$(sq "$TMP/dq-hex.log")"; rc=$?
times > "$TMP/hex-t1"
eq "400KB 的十六进制字面量：能读完" 0 "$rc"
cpu="$(cat "$TMP/hex-t0" "$TMP/hex-t1" | awk 'NR % 2 == 0 { gsub(/[ms]/, " "); c = $1 * 60 + $2 + $3 * 60 + $4; if (NR == 2) a = c; else printf "%.1f", c - a }')"
eq "400KB 的十六进制字面量：不是二次方（CPU 秒数大于 0、小于 6）" yes "$(awk -v c="$cpu" 'BEGIN { print (c > 0 && c < 6) ? "yes" : "no，用了 " c " 秒" }')"
{ for t in a b c d e f; do echo "SELECT \"t_$t\".\"id\" FROM \"t_$t\""; done; for v in a b c d e f; do echo "SELECT id FROM u WHERE name = \"$v\""; done; } | dq mix
dqis "一份日志里两种库都有：逐条判断，只报 MySQL 那条" mix 1 7

echo ""
echo "Test: pdlc-sqllog.sh · 代回参数的边角"
printf '%s\n' "2026-12-23T20:42:30.580+08:00 DEBUG 1 --- [main] org.hibernate.SQL : select p1_0.id from t_pet p1_0 where p1_0.kind=? and p1_0.age=?" \
    "2026-12-23T20:42:30.583+08:00 TRACE 1 --- [main] org.hibernate.orm.jdbc.bind : binding parameter (1:TINYINT) <- [DOG]" \
    "2026-12-23T20:42:30.583+08:00 TRACE 1 --- [main] org.hibernate.orm.jdbc.bind : binding parameter (2:INTEGER) <- [3]" > "$TMP/sq-enum.log"
out="$(sq --sample 1 "$TMP/sq-enum.log")"
eq "类型是数字、值却是名字（枚举）：加引号" "select p1_0.id from t_pet p1_0 where p1_0.kind='DOG' and p1_0.age=3;" "$out"
printf '%s\n' "==>  Preparing: select * from t where a = 'it\\'s ?' and b = ?" '==> Parameters: 5(Integer)' '<==      Total: 1' > "$TMP/sq-bsq.log"
out="$(sq --sample 1 "$TMP/sq-bsq.log")"
eq "引号里反斜杠转义的 ? 不算占位符" "select * from t where a = 'it\\'s ?' and b = 5;" "$out"
printf '%s\n' '==>  Preparing: select * from t where p = ?' '==> Parameters: C:\temp(String)' '<==      Total: 1' > "$TMP/sq-bsv.log"
out="$(sq --sample 1 "$TMP/sq-bsv.log" 2>/dev/null)"
eq "值里有反斜杠（MySQL / PostgreSQL 读法不同）：不代回" "select * from t where p = ?;" "$out"
printf '%s\n' "2026-12-23 20:39:26,775 INFO sqlalchemy.engine.Engine select * from u where name = ?" \
    "2026-12-23 20:39:26,775 INFO sqlalchemy.engine.Engine [generated in 0.00004s] ('xxxxxxxxxx ... (103 characters truncated) ... xx1',)" > "$TMP/sq-salong.log"
out="$(sq --sample 1 "$TMP/sq-salong.log" 2>/dev/null)"
eq "SQLAlchemy 截断的长参数：不代回" "select * from u where name = ?;" "$out"
printf '%s\n' "2026-12-23 20:05:15,641 INFO sqlalchemy.engine.Engine SELECT '100%%', %(p)s, %(a)s, %(b)s, %(c)s" \
    "2026-12-23 20:05:15,641 INFO sqlalchemy.engine.Engine [generated in 0.00261s] {'p': 1, 'a': datetime.datetime(2026, 12, 23, 10, 30, 45, tzinfo=datetime.timezone(datetime.timedelta(seconds=28800))), 'b': datetime.datetime(2026, 12, 23, 10, 30, 45, 5, tzinfo=datetime.timezone(datetime.timedelta(days=-1, seconds=68400))), 'c': datetime.datetime(2026, 12, 23, 1, 2, 3, tzinfo=datetime.timezone.utc)}" > "$TMP/sq-satz.log"
out="$(sq --sample 1 "$TMP/sq-satz.log")"
eq "pyformat 的 %% 还原、时区写成 ±HH:MM" "SELECT '100%', 1, '2026-12-23 10:30:45+08:00', '2026-12-23 10:30:45.000005-05:00', '2026-12-23 01:02:03+00:00';" "$out"
printf '%s\n' "2026-12-23 20:05:15,641 INFO sqlalchemy.engine.Engine SELECT %(a)s" \
    "2026-12-23 20:05:15,641 INFO sqlalchemy.engine.Engine [generated in 0.00261s] {'a': datetime.datetime(2026, 12, 23, 10, 30, 45, tzinfo=zoneinfo.ZoneInfo(key='Asia/Shanghai'))}" > "$TMP/sq-sazone.log"
out="$(sq --sample 1 "$TMP/sq-sazone.log" 2>/dev/null)"
eq "认不出的时区（ZoneInfo）：不代回" "SELECT %(a)s;" "$out"
printf '%s\n' "2026-12-23T19:58:53.860+08:00 DEBUG 1 --- [main] org.hibernate.SQL : update t_note set body=? where id=?" \
    "2026-12-23T19:58:53.861+08:00 TRACE 1 --- [main] org.hibernate.orm.jdbc.bind : binding parameter (1:VARCHAR) <- [first line" "second line]" \
    "2026-12-23T19:58:53.861+08:00 TRACE 1 --- [main] org.hibernate.orm.jdbc.bind : binding parameter (2:BIGINT) <- [7]" > "$TMP/sq-h6mlv.log"
out="$(sq --sample 1 "$TMP/sq-h6mlv.log" 2>/dev/null)"
eq "绑定值里有换行（只看得到第一行）：不代回" "update t_note set body=? where id=?;" "$out"
printf '%s\n' "2026-12-23 19:59:56,797 INFO sqlalchemy.engine.Engine SELECT users.id FROM users WHERE users.id = :id_1" \
    "2026-12-23 19:59:56,797 INFO sqlalchemy.engine.Engine [cached since 0.001s ago] {'id_1': 1}" > "$TMP/sq-sanamed.log"
sq --sample 1 "$TMP/sq-sanamed.log" > /dev/null
has ":name 风格的占位符代不回去：提示自己换值" "参数没记在日志里（或认不出）" "$(cat "$TMP/err")"
# 大 IN 列表：代回是线性的（以前 4 万个参数要一分多钟）
awk 'BEGIN { n = 20000; q = ""; p = ""; for (i = 1; i <= n; i++) { q = q (i > 1 ? "," : "") "?"; p = p (i > 1 ? ", " : "") i "(Long)" }
             print "==>  Preparing: select * from t where id in (" q ")"; print "==> Parameters: " p; print "<==      Total: 0" }' > "$TMP/sq-bigin.log"
t0=$SECONDS; out="$(sq --sample 1 "$TMP/sq-bigin.log" | tail -c 14)"; dt=$((SECONDS - t0))
eq "2 万个参数的 IN 列表照样代回" "19999,20000);" "$out"
if [ "$dt" -le 30 ]; then ok "2 万个参数的 IN 列表 30 秒内跑完（${dt}s）"; else bad "2 万个参数的 IN 列表跑了 ${dt}s"; fi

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

echo "Test: pdlc-explain.sh · MySQL 8.0 / 8.4 / 9.7、MariaDB 11.8 实际输出"
# 以下 JSON 是 v1.7.22 时用官方 Docker 镜像（orders 5 万行、cfg 3 行）真跑的输出，只用 jq -c 压成一行，内容未改
#   my-v1        MySQL 8.0.46  EXPLAIN FORMAT=JSON
#   my-v1-small  MySQL 8.0.46  EXPLAIN FORMAT=JSON，3 行的 cfg 全扫
#   my-v2        MySQL 9.7.4   EXPLAIN FORMAT=JSON（9.x 默认 explain_json_format_version=2，没设也是 v2）
#   my-v2an      MySQL 9.7.4   EXPLAIN ANALYZE FORMAT=JSON，join + GROUP BY（有 Table scan on <temporary>）
#   my-v2-index  MySQL 8.4.13  explain_json_format_version=2，主键等值查询
#   maria / maria-an  MariaDB 11.8.10  EXPLAIN FORMAT=JSON / ANALYZE FORMAT=JSON
cat > "$TMP/my-v1.json" <<'EOF'
{"query_block":{"select_id":1,"cost_info":{"query_cost":"5061.55"},"table":{"table_name":"orders","access_type":"ALL","rows_examined_per_scan":50213,"rows_produced_per_join":1673,"filtered":"3.33","cost_info":{"read_cost":"4894.19","eval_cost":"167.36","prefix_cost":"5061.55","data_read_per_join":"823K"},"used_columns":["id","user_id","status","amount","created_at","note"],"attached_condition":"((`t`.`orders`.`status` = 'paid') and (`t`.`orders`.`amount` > 500.00))"}}}
EOF
cat > "$TMP/my-v1-small.json" <<'EOF'
{"query_block":{"select_id":1,"cost_info":{"query_cost":"0.55"},"table":{"table_name":"cfg","access_type":"ALL","rows_examined_per_scan":3,"rows_produced_per_join":1,"filtered":"33.33","cost_info":{"read_cost":"0.45","eval_cost":"0.10","prefix_cost":"0.55","data_read_per_join":"88"},"used_columns":["k","v"],"attached_condition":"(`t`.`cfg`.`k` = 'a')"}}}
EOF
cat > "$TMP/my-v2.json" <<'EOF'
{"query":"/* select#1 */ select `t`.`orders`.`id` AS `id`,`t`.`orders`.`user_id` AS `user_id`,`t`.`orders`.`status` AS `status`,`t`.`orders`.`amount` AS `amount`,`t`.`orders`.`created_at` AS `created_at`,`t`.`orders`.`note` AS `note` from `t`.`orders` where ((`t`.`orders`.`status` = 'paid') and (`t`.`orders`.`amount` > 500.00))","query_plan":{"inputs":[{"operation":"Table scan on orders","table_name":"orders","access_type":"table","schema_name":"t","used_columns":["id","user_id","status","amount","created_at","note"],"estimated_rows":48775.0,"estimated_total_cost":4917.75}],"condition":"((orders.`status` = 'paid') and (orders.amount > 500.00))","operation":"Filter: ((orders.`status` = 'paid') and (orders.amount > 500.00))","access_type":"filter","estimated_rows":1625.6707957014441,"filter_columns":["t.orders.`status`","t.orders.amount"],"estimated_total_cost":4917.75},"query_type":"select","json_schema_version":"2.0"}
EOF
cat > "$TMP/my-v2an.json" <<'EOF'
{"query":"/* select#1 */ select `u`.`name` AS `name`,sum(`o`.`amount`) AS `SUM(o.amount)` from `t`.`users` `u` join `t`.`orders` `o` where ((`u`.`id` = `o`.`user_id`) and (`u`.`city` = 'sh')) group by `t`.`u`.`name`","query_plan":{"inputs":[{"inputs":[{"inputs":[{"inputs":[{"alias":"o","operation":"Table scan on o","table_name":"orders","access_type":"table","actual_rows":50000.0,"schema_name":"t","actual_loops":1,"used_columns":["id","user_id","amount"],"estimated_rows":48775.0,"actual_last_row_ms":4.289816999999999,"actual_first_row_ms":0.074458,"estimated_total_cost":4917.75}],"condition":"(o.user_id is not null)","operation":"Filter: (o.user_id is not null)","access_type":"filter","actual_rows":50000.0,"actual_loops":1,"estimated_rows":48775.0,"filter_columns":["o.user_id"],"actual_last_row_ms":5.934659,"actual_first_row_ms":0.075292,"estimated_total_cost":4917.75},{"inputs":[{"alias":"u","covering":false,"operation":"Single-row index lookup on u using PRIMARY (id = o.user_id)","index_name":"PRIMARY","table_name":"users","access_type":"index","actual_rows":1.0,"key_columns":["id"],"schema_name":"t","actual_loops":50000,"used_columns":["id","name","city"],"estimated_rows":1.0,"lookup_condition":"id = o.user_id","index_access_type":"index_lookup","lookup_references":["t.o.user_id"],"actual_last_row_ms":0.00034602742,"actual_first_row_ms":0.00032858252,"estimated_total_cost":0.2500004100461363}],"condition":"(u.city = 'sh')","operation":"Filter: (u.city = 'sh')","access_type":"filter","actual_rows":0.2,"actual_loops":50000,"estimated_rows":0.20000000298023224,"filter_columns":["u.city"],"actual_last_row_ms":0.00045870324,"actual_first_row_ms":0.00044870908,"estimated_total_cost":0.2500004100461363}],"join_type":"inner join","operation":"Nested loop inner join","access_type":"join","actual_rows":10000.0,"actual_loops":1,"estimated_rows":9755.000145360827,"join_algorithm":"nested_loop","actual_last_row_ms":32.309456,"actual_first_row_ms":0.16858399999999998,"estimated_total_cost":21989.0}],"operation":"Aggregate using temporary table","access_type":"temp_table_aggregate","actual_rows":600.0,"actual_loops":1,"actual_last_row_ms":34.350125000000006,"actual_first_row_ms":34.350125000000006}],"operation":"Table scan on <temporary>","table_name":"<temporary>","access_type":"table","actual_rows":600.0,"actual_loops":1,"actual_last_row_ms":34.384411,"actual_first_row_ms":34.3515},"query_type":"select","json_schema_version":"2.0"}
EOF
cat > "$TMP/my-v2-index.json" <<'EOF'
{"query":"/* select#1 */ select '42' AS `id`,'u42' AS `name`,'gz' AS `city` from `t`.`users` where true","operation":"Rows fetched before execution","query_type":"select","access_type":"rows_fetched_before_execution","estimated_rows":1.0,"estimated_total_cost":0.0,"estimated_first_row_cost":0.0}
EOF
cat > "$TMP/maria.json" <<'EOF'
{"query_block":{"select_id":1,"cost":8.1269618,"nested_loop":[{"table":{"table_name":"orders","access_type":"ALL","loops":1,"rows":48953,"cost":8.1269618,"filtered":100,"attached_condition":"orders.`status` = 'paid' and orders.amount > 500"}}]}}
EOF
cat > "$TMP/maria-an.json" <<'EOF'
{"query_optimization":{"r_total_time_ms":0.083260114},"query_block":{"select_id":1,"cost":84.69881435,"r_loops":1,"r_total_time_ms":19.80873605,"filesort":{"sort_key":"u.`name`","r_loops":1,"r_total_time_ms":0.096476667,"r_used_priority_queue":false,"r_output_rows":600,"r_buffer_size":"132KiB","r_sort_mode":"packed_sort_key,rowid","temporary_table":{"nested_loop":[{"table":{"table_name":"o","access_type":"ALL","loops":1,"r_loops":1,"rows":48953,"r_rows":50000,"cost":8.1269618,"r_table_time_ms":2.785899264,"r_other_time_ms":1.197995053,"r_engine_stats":{"pages_accessed":150},"filtered":100,"r_total_filtered":100,"attached_condition":"o.user_id is not null","r_filtered":100}},{"table":{"table_name":"u","access_type":"eq_ref","possible_keys":["PRIMARY","idx_city"],"key":"PRIMARY","key_length":"4","used_key_parts":["id"],"ref":["t.o.user_id"],"loops":48953,"r_loops":50000,"rows":1,"r_rows":1,"cost":43.79207492,"r_table_time_ms":11.87038239,"r_other_time_ms":3.835635446,"r_engine_stats":{"pages_accessed":100203},"filtered":20,"r_total_filtered":20,"attached_condition":"u.city = 'sh'","r_filtered":20}}]}}}}
EOF
out="$(explain "$TMP/my-v1.json")"; rc=$?
eq "MySQL v1：access_type ALL、5 万行 → 退出 1" 1 "$rc"
has "v1 用 rows_examined_per_scan，条件去掉反引号" "| my-v1.json | orders | 全表扫描 | 50213 | 估算 | \`((t.orders.status = 'paid') and (t.orders.amount > 500.00))\` |" "$out"
out="$(explain "$TMP/my-v1-small.json")"; rc=$?
eq "MySQL v1：3 行的小表全扫 → 退出 0" 0 "$rc"
has "小表标明忽略" "cfg（3 行，低于阈值 1000）" "$out"
out="$(explain "$TMP/my-v2.json")"; rc=$?
eq "MySQL 9.x 默认的 v2：Table scan → 退出 1" 1 "$rc"
has "v2 用 Table scan 节点的 estimated_rows（不是 Filter 节点过滤后的行数），条件取自上一层 Filter" \
  "| my-v2.json | orders | 全表扫描 | 48775 | 估算 | \`((orders.status = 'paid') and (orders.amount > 500.00))\` |" "$out"
out="$(explain "$TMP/my-v2an.json")"; rc=$?
eq "MySQL v2 ANALYZE：被驱动前的大表全扫 → 退出 1" 1 "$rc"
has "ANALYZE 用 actual_rows × actual_loops" '| my-v2an.json | orders | 全表扫描 | 50000 | 实测 | `(o.user_id is not null)` |' "$out"
hasnt "GROUP BY 的内部临时表 <temporary> 不算" "temporary" "$out"
explain "$TMP/my-v2-index.json" >/dev/null; eq "MySQL v2 主键查找 → 退出 0" 0 "$?"
out="$(explain "$TMP/maria.json")"; rc=$?
eq "MariaDB：rows 字段 → 退出 1" 1 "$rc"
has "MariaDB 的行数取 rows" '| maria.json | orders | 全表扫描 | 48953 | 估算 |' "$out"
out="$(explain "$TMP/maria-an.json")"
has "MariaDB ANALYZE 用 r_rows × r_loops" '| maria-an.json | o | 全表扫描 | 50000 | 实测 | `o.user_id is not null` |' "$out"
printf '{"query_plan":{"operation":"Table scan on t","table_name":"t","access_type":"table"}}\n' > "$TMP/my-norows.json"
out="$(explain "$TMP/my-norows.json")"; rc=$?
eq "MySQL 全表扫描但没有行数 → 无法判定 3" 3 "$rc"
has "说明是没有行数" "EXPLAIN 里没有行数" "$out"
hasnt "不套用 PostgreSQL 的提示" "PostgreSQL" "$out"
printf '{"query_block":{"table":{"table_name":"t","access_type":"ALL","rows_examined_per_scan":5000,"attached_condition":"(a = 1) | (b = 2)"}}}\n' > "$TMP/my-pipe.json"
has "条件里的 | 转义，不拆坏 Markdown 表格" '`(a = 1) \| (b = 2)`' "$(explain "$TMP/my-pipe.json")"

echo "Test: pdlc-explain.sh · Hibernate 别名与没有过滤条件（MySQL 8.4 实际输出）"
# 以下 JSON 是 v1.7.25 时用 MySQL 8.4 + Hibernate 6.6 真跑的 EXPLAIN FORMAT=JSON 输出（users 2000 行、orders 5 万行），
# 只用 jq -c 压成一行，内容未改。Hibernate 给每张表起别名（o1_0、u1_0）
cat > "$TMP/my-hib-alias.json" <<'EOF'
{"query_block":{"select_id":1,"cost_info":{"query_cost":"5069.45"},"table":{"table_name":"o1_0","access_type":"ALL","rows_examined_per_scan":50132,"rows_produced_per_join":5013,"filtered":"10.00","cost_info":{"read_cost":"4568.13","eval_cost":"501.32","prefix_cost":"5069.45","data_read_per_join":"469K"},"used_columns":["id","user_id"],"attached_condition":"(`shop`.`o1_0`.`user_id` = 1)"}}}
EOF
cat > "$TMP/my-hib-groupby.json" <<'EOF'
{"query_block":{"select_id":1,"cost_info":{"query_cost":"7245.16"},"ordering_operation":{"using_filesort":false,"grouping_operation":{"using_temporary_table":true,"using_filesort":true,"nested_loop":[{"table":{"table_name":"u1_0","access_type":"ALL","rows_examined_per_scan":2000,"rows_produced_per_join":2000,"filtered":"100.00","cost_info":{"read_cost":"1.75","eval_cost":"200.00","prefix_cost":"201.75","data_read_per_join":"531K"},"used_columns":["id","name"]}},{"table":{"table_name":"o1_0","access_type":"ref","possible_keys":["idx_orders_user_created"],"key":"idx_orders_user_created","used_key_parts":["user_id"],"key_length":"8","ref":["shop.u1_0.id"],"rows_examined_per_scan":24,"rows_produced_per_join":49415,"filtered":"100.00","using_index":true,"cost_info":{"read_cost":"2101.87","eval_cost":"4941.55","prefix_cost":"7245.16","data_read_per_join":"4M"},"used_columns":["id","user_id"]}}]}}}}
EOF
cat > "$TMP/my-hib-v2.json" <<'EOF'
{"query":"/* select#1 */ select count(`o1_0`.`id`) AS `count(o1_0.id)` from `shop`.`orders` `o1_0` where (`o1_0`.`user_id` = 1)","inputs":[{"inputs":[{"alias":"o1_0","operation":"Table scan on o1_0","table_name":"orders","access_type":"table","schema_name":"shop","used_columns":["id","user_id"],"estimated_rows":50132.0,"estimated_total_cost":5069.45}],"condition":"(o1_0.user_id = 1)","operation":"Filter: (o1_0.user_id = 1)","access_type":"filter","estimated_rows":5013.200074702501,"estimated_total_cost":5069.45}],"functions":["count(o1_0.id)"],"operation":"Aggregate: count(o1_0.id)","query_type":"select","access_type":"aggregate","estimated_rows":1.0,"estimated_total_cost":5570.77000747025}
EOF
out="$(explain "$TMP/my-hib-alias.json")"; rc=$?
eq "Hibernate 查询缺索引 → 退出 1" 1 "$rc"
has "v1 格式的表列是别名，提示去原句 FROM 找真实表名、或改用 v2" "v1 格式里「表」是查询里的别名" "$out"
has "提示里给出切到 v2 的写法" "explain_json_format_version = 2" "$out"
has "有过滤条件时仍是建索引的建议" "给条件列建索引" "$out"
hasnt "有过滤条件时不出「没有过滤条件」的提示" "没有过滤条件" "$out"
out="$(explain "$TMP/my-hib-groupby.json")"; rc=$?
eq "全表聚合再 LIMIT（users 无条件全扫 2000 行）→ 退出 1" 1 "$rc"
has "无条件全表扫描：条件列为空" '| my-hib-groupby.json | u1_0 | 全表扫描 | 2000 | 估算 |  |' "$out"
has "无条件全表扫描给对症的建议：先取这一页再关联、聚合" "没有过滤条件" "$out"
hasnt "全是无条件扫描时不说「给条件列建索引」" "给条件列建索引" "$out"
out="$(explain "$TMP/my-hib-v2.json")"
has "v2 格式报真实表名 orders" '| my-hib-v2.json | orders | 全表扫描 | 50132 | 估算 |' "$out"
hasnt "v2 格式不出别名提示" "别名" "$out"
hasnt "PostgreSQL 不出别名提示" "别名" "$(explain "$TMP/pga-seqscan.json")"

echo "Test: pdlc-explain.sh · 整段扫描索引与大排序（MySQL 8.4 / PostgreSQL 17 实际输出）"
# v1.7.26 用 MySQL 8.4.13（orders 50 万 / 500 万行）与 PostgreSQL 17.12 临时集群（orders 20 万行）真跑，只用 jq -c 压成一行，内容未改
#   *-sort       区间里按非索引列排序取前 20：filesort / Sort 前要读几万行
#   *-idx*       带过滤条件的 ORDER BY created_at LIMIT 20：整段扫描 created_at 索引边扫边过滤
#   my-v1-slowpage  500 万订单的真机慢计划：区间条件 + ORDER BY LIMIT，优化器改成整段倒扫索引，实测读 238 万行、2.3 秒
#   my-v1-hinted    同一查询加索引提示后的区间扫描：预估 92.8 万行（预估不考虑 LIMIT），实测 0.9ms——不能报
#   pg*-idxfull  没有过滤条件的 ORDER BY created_at LIMIT 20：Plan Rows 是整表 20 万，实际只读 20 行——不能报
cat > "$TMP/my-v1-sort.json" <<'EOF'
{"query_block":{"select_id":1,"cost_info":{"query_cost":"14468.97"},"ordering_operation":{"using_filesort":true,"table":{"table_name":"o","access_type":"range","possible_keys":["idx_orders_status_created_cover","idx_orders_created_cover","idx_orders_created"],"key":"idx_orders_status_created_cover","used_key_parts":["status","created_at"],"key_length":"71","rows_examined_per_scan":55389,"rows_produced_per_join":55389,"filtered":"100.00","using_index_for_skip_scan":true,"cost_info":{"read_cost":"8930.07","eval_cost":"5538.90","prefix_cost":"14468.97","data_read_per_join":"5M"},"used_columns":["id","amount","created_at"],"attached_condition":"((`shop_perf`.`o`.`created_at` >= TIMESTAMP'2026-06-01 00:00:00') and (`shop_perf`.`o`.`created_at` < TIMESTAMP'2026-07-02 00:00:00'))"}}}}
EOF
cat > "$TMP/my-v1-sortsmall.json" <<'EOF'
{"query_block":{"select_id":1,"cost_info":{"query_cost":"27.49"},"ordering_operation":{"using_filesort":true,"table":{"table_name":"o","access_type":"ref","possible_keys":["idx_orders_user_created","idx_orders_status_created_cover","idx_orders_created_cover"],"key":"idx_orders_user_created","used_key_parts":["user_id"],"key_length":"8","ref":["const"],"rows_examined_per_scan":25,"rows_produced_per_join":25,"filtered":"100.00","cost_info":{"read_cost":"24.99","eval_cost":"2.50","prefix_cost":"27.49","data_read_per_join":"2K"},"used_columns":["id","user_id","amount"]}}}}
EOF
cat > "$TMP/my-v1-idx.json" <<'EOF'
{"query_block":{"select_id":1,"cost_info":{"query_cost":"51559.43"},"ordering_operation":{"using_filesort":false,"table":{"table_name":"o","access_type":"index","possible_keys":["idx_orders_status_created_cover","idx_orders_created_cover"],"key":"idx_orders_created_cover","used_key_parts":["created_at","status","user_id","amount"],"key_length":"84","rows_examined_per_scan":20,"rows_produced_per_join":166184,"filtered":"33.33","backward_index_scan":true,"using_index":true,"cost_info":{"read_cost":"34941.02","eval_cost":"16618.40","prefix_cost":"51559.43","data_read_per_join":"15M"},"used_columns":["id","amount","created_at"],"attached_condition":"(`shop_perf`.`o`.`amount` > 499.00)"}}}}
EOF
cat > "$TMP/my-v1-slowpage.json" <<'EOF'
{"query_block":{"select_id":1,"cost_info":{"query_cost":"1226494.47"},"ordering_operation":{"using_filesort":false,"nested_loop":[{"table":{"table_name":"o1_0","access_type":"index","possible_keys":["idx_orders_user_created","idx_orders_created_cover","idx_orders_created"],"key":"idx_orders_created","used_key_parts":["created_at"],"key_length":"5","rows_examined_per_scan":53698,"rows_produced_per_join":936564,"filtered":"18.79","backward_index_scan":true,"cost_info":{"read_cost":"104062.98","eval_cost":"93656.40","prefix_cost":"197719.38","data_read_per_join":"85M"},"used_columns":["id","user_id","status","amount","created_at"],"attached_condition":"((`shop_perf_x10`.`o1_0`.`created_at` >= TIMESTAMP'2026-06-01 00:00:00') and (`shop_perf_x10`.`o1_0`.`created_at` < TIMESTAMP'2026-07-02 00:00:00'))"}},{"table":{"table_name":"u1_0","access_type":"eq_ref","possible_keys":["PRIMARY"],"key":"PRIMARY","used_key_parts":["id"],"key_length":"8","ref":["shop_perf_x10.o1_0.user_id"],"rows_examined_per_scan":1,"rows_produced_per_join":936564,"filtered":"100.00","cost_info":{"read_cost":"935118.69","eval_cost":"93656.40","prefix_cost":"1226494.47","data_read_per_join":"242M"},"used_columns":["id","name"]}}]}}}
EOF
cat > "$TMP/my-v1-hinted.json" <<'EOF'
{"query_block":{"select_id":1,"cost_info":{"query_cost":"1213709.09"},"ordering_operation":{"using_filesort":false,"nested_loop":[{"table":{"table_name":"o","access_type":"range","possible_keys":["idx_orders_created"],"key":"idx_orders_created","used_key_parts":["created_at"],"key_length":"5","rows_examined_per_scan":928214,"rows_produced_per_join":928214,"filtered":"100.00","index_condition":"((`shop_perf_x10`.`o`.`created_at` >= TIMESTAMP'2026-06-01 00:00:00') and (`shop_perf_x10`.`o`.`created_at` < TIMESTAMP'2026-07-02 00:00:00'))","backward_index_scan":true,"using_MRR":true,"cost_info":{"read_cost":"796012.79","eval_cost":"92821.40","prefix_cost":"888834.19","data_read_per_join":"84M"},"used_columns":["id","user_id","status","amount","created_at"]}},{"table":{"table_name":"u","access_type":"eq_ref","possible_keys":["PRIMARY"],"key":"PRIMARY","used_key_parts":["id"],"key_length":"8","ref":["shop_perf_x10.o.user_id"],"rows_examined_per_scan":1,"rows_produced_per_join":928214,"filtered":"100.00","cost_info":{"read_cost":"232053.50","eval_cost":"92821.40","prefix_cost":"1213709.09","data_read_per_join":"240M"},"used_columns":["id","name"]}}]}}}
EOF
cat > "$TMP/my-v2-sort.json" <<'EOF'
{"limit":20,"query":"/* select#1 */ select `o`.`id` AS `id`,`o`.`amount` AS `amount` from `shop_perf`.`orders` `o` where ((`o`.`created_at` >= TIMESTAMP'2026-06-01 00:00:00') and (`o`.`created_at` < TIMESTAMP'2026-07-02 00:00:00')) order by `o`.`amount` desc limit 20","inputs":[{"inputs":[{"inputs":[{"alias":"o","ranges":["'2026-06-01 00:00:00' <= created_at < '2026-07-02 00:00:00'"],"covering":true,"operation":"Covering index skip scan on o using idx_orders_status_created_cover over '2026-06-01 00:00:00' <= created_at < '2026-07-02 00:00:00'","index_name":"idx_orders_status_created_cover","table_name":"orders","access_type":"index","schema_name":"shop_perf","used_columns":["id","amount","created_at"],"estimated_rows":55389.0,"index_access_type":"index_skip_scan","estimated_total_cost":14468.970207729471,"estimated_first_row_cost":0.26122461513530615}],"condition":"((o.created_at >= TIMESTAMP'2026-06-01 00:00:00') and (o.created_at < TIMESTAMP'2026-07-02 00:00:00'))","operation":"Filter: ((o.created_at >= TIMESTAMP'2026-06-01 00:00:00') and (o.created_at < TIMESTAMP'2026-07-02 00:00:00'))","access_type":"filter","estimated_rows":55389.0,"estimated_total_cost":14468.970207729471,"estimated_first_row_cost":0.26122461513530615}],"operation":"Sort: o.amount DESC, limit input to 20 row(s) per chunk","access_type":"sort","sort_fields":["o.amount DESC"],"estimated_rows":55389.0,"per_chunk_limit":20,"estimated_total_cost":14468.970207729471}],"operation":"Limit: 20 row(s)","query_type":"select","access_type":"limit","limit_offset":0,"estimated_rows":20.0,"estimated_total_cost":14468.970207729471}
EOF
cat > "$TMP/my-v2an-sort.json" <<'EOF'
{"limit":20,"query":"/* select#1 */ select `o`.`id` AS `id`,`o`.`amount` AS `amount` from `shop_perf`.`orders` `o` where ((`o`.`created_at` >= TIMESTAMP'2026-06-01 00:00:00') and (`o`.`created_at` < TIMESTAMP'2026-07-02 00:00:00')) order by `o`.`amount` desc limit 20","inputs":[{"inputs":[{"inputs":[{"alias":"o","ranges":["'2026-06-01 00:00:00' <= created_at < '2026-07-02 00:00:00'"],"covering":true,"operation":"Covering index skip scan on o using idx_orders_status_created_cover over '2026-06-01 00:00:00' <= created_at < '2026-07-02 00:00:00'","index_name":"idx_orders_status_created_cover","table_name":"orders","access_type":"index","actual_rows":44640.0,"schema_name":"shop_perf","actual_loops":1,"used_columns":["id","amount","created_at"],"estimated_rows":55389.0,"index_access_type":"index_skip_scan","actual_last_row_ms":16.001093,"actual_first_row_ms":3.738917,"estimated_total_cost":14468.970207729471,"estimated_first_row_cost":0.26122461513530615}],"condition":"((o.created_at >= TIMESTAMP'2026-06-01 00:00:00') and (o.created_at < TIMESTAMP'2026-07-02 00:00:00'))","operation":"Filter: ((o.created_at >= TIMESTAMP'2026-06-01 00:00:00') and (o.created_at < TIMESTAMP'2026-07-02 00:00:00'))","access_type":"filter","actual_rows":44640.0,"actual_loops":1,"estimated_rows":55389.0,"actual_last_row_ms":18.815292,"actual_first_row_ms":3.7438749999999996,"estimated_total_cost":14468.970207729471,"estimated_first_row_cost":0.26122461513530615}],"operation":"Sort: o.amount DESC, limit input to 20 row(s) per chunk","access_type":"sort","actual_rows":20.0,"sort_fields":["o.amount DESC"],"actual_loops":1,"estimated_rows":55389.0,"per_chunk_limit":20,"actual_last_row_ms":22.089667,"actual_first_row_ms":22.088957999999998,"estimated_total_cost":14468.970207729471}],"operation":"Limit: 20 row(s)","query_type":"select","access_type":"limit","actual_rows":20.0,"actual_loops":1,"limit_offset":0,"estimated_rows":20.0,"actual_last_row_ms":22.093668,"actual_first_row_ms":22.092333,"estimated_total_cost":14468.970207729471}
EOF
cat > "$TMP/my-v2-idx.json" <<'EOF'
{"limit":20,"query":"/* select#1 */ select `o`.`id` AS `id` from `shop_perf`.`orders` `o` where (`o`.`amount` > 499.00) order by `o`.`created_at` desc limit 20","inputs":[{"inputs":[{"alias":"o","reverse":true,"covering":true,"operation":"Covering index scan on o using idx_orders_created_cover (reverse)","index_name":"idx_orders_created_cover","table_name":"orders","access_type":"index","schema_name":"shop_perf","used_columns":["id","amount","created_at"],"estimated_rows":20.0,"index_access_type":"index_scan","estimated_total_cost":1.4015864339310469}],"condition":"(o.amount > 499.00)","operation":"Filter: (o.amount > 499.00)","access_type":"filter","estimated_rows":6.665999889373779,"estimated_total_cost":1.4015864339310469}],"operation":"Limit: 20 row(s)","query_type":"select","access_type":"limit","limit_offset":0,"estimated_rows":6.665999889373779,"estimated_total_cost":1.4015864339310469}
EOF
cat > "$TMP/my-v2an-idx.json" <<'EOF'
{"limit":20,"query":"/* select#1 */ select `o`.`id` AS `id` from `shop_perf`.`orders` `o` where (`o`.`amount` > 499.00) order by `o`.`created_at` desc limit 20","inputs":[{"inputs":[{"alias":"o","reverse":true,"covering":true,"operation":"Covering index scan on o using idx_orders_created_cover (reverse)","index_name":"idx_orders_created_cover","table_name":"orders","access_type":"index","actual_rows":9502.0,"schema_name":"shop_perf","actual_loops":1,"used_columns":["id","amount","created_at"],"estimated_rows":20.0,"index_access_type":"index_scan","actual_last_row_ms":2.986228,"actual_first_row_ms":0.760375,"estimated_total_cost":1.4015864339310469}],"condition":"(o.amount > 499.00)","operation":"Filter: (o.amount > 499.00)","access_type":"filter","actual_rows":20.0,"actual_loops":1,"estimated_rows":6.665999889373779,"actual_last_row_ms":3.409748,"actual_first_row_ms":0.769582,"estimated_total_cost":1.4015864339310469}],"operation":"Limit: 20 row(s)","query_type":"select","access_type":"limit","actual_rows":20.0,"actual_loops":1,"limit_offset":0,"estimated_rows":6.665999889373779,"actual_last_row_ms":3.413667,"actual_first_row_ms":0.770292,"estimated_total_cost":1.4015864339310469}
EOF
cat > "$TMP/my-v2an-range.json" <<'EOF'
{"limit":20,"query":"/* select#1 */ select /*+ INDEX(`o`@`select#1` `idx_orders_created`) */ `o`.`id` AS `id` from `shop_perf`.`orders` `o` where ((`o`.`created_at` >= TIMESTAMP'2026-06-01 00:00:00') and (`o`.`created_at` < TIMESTAMP'2026-07-02 00:00:00')) order by `o`.`created_at` desc,`o`.`id` desc limit 20","inputs":[{"inputs":[{"alias":"o","ranges":["('2026-06-01 00:00:00' <= created_at < '2026-07-02 00:00:00')"],"reverse":true,"covering":true,"operation":"Covering index range scan on o using idx_orders_created over ('2026-06-01 00:00:00' <= created_at < '2026-07-02 00:00:00') (reverse)","index_name":"idx_orders_created","table_name":"orders","access_type":"index","actual_rows":20.0,"schema_name":"shop_perf","actual_loops":1,"used_columns":["id","created_at"],"estimated_rows":1.0,"index_access_type":"index_range_scan","actual_last_row_ms":0.016205,"actual_first_row_ms":0.009833999999999999,"estimated_total_cost":0.45999999999999996}],"condition":"((o.created_at >= TIMESTAMP'2026-06-01 00:00:00') and (o.created_at < TIMESTAMP'2026-07-02 00:00:00'))","operation":"Filter: ((o.created_at >= TIMESTAMP'2026-06-01 00:00:00') and (o.created_at < TIMESTAMP'2026-07-02 00:00:00'))","access_type":"filter","actual_rows":20.0,"actual_loops":1,"estimated_rows":1.0,"actual_last_row_ms":0.018876999999999998,"actual_first_row_ms":0.011084,"estimated_total_cost":0.45999999999999996}],"operation":"Limit: 20 row(s)","query_type":"select","access_type":"limit","actual_rows":20.0,"actual_loops":1,"limit_offset":0,"estimated_rows":1.0,"actual_last_row_ms":0.020457,"actual_first_row_ms":0.011542,"estimated_total_cost":0.45999999999999996}
EOF
cat > "$TMP/pg-sort.json" <<'EOF'
[{"Plan":{"Node Type":"Limit","Parallel Aware":false,"Async Capable":false,"Startup Cost":2675.98,"Total Cost":2676.03,"Plan Rows":20,"Plan Width":14,"Plans":[{"Node Type":"Sort","Parent Relationship":"Outer","Parallel Aware":false,"Async Capable":false,"Startup Cost":2675.98,"Total Cost":2719.68,"Plan Rows":17481,"Plan Width":14,"Sort Key":["amount DESC"],"Plans":[{"Node Type":"Bitmap Heap Scan","Parent Relationship":"Outer","Parallel Aware":false,"Async Capable":false,"Relation Name":"orders","Alias":"orders","Startup Cost":375.60,"Total Cost":2210.82,"Plan Rows":17481,"Plan Width":14,"Recheck Cond":"((created_at >= '2026-06-01 00:00:00'::timestamp without time zone) AND (created_at < '2026-07-02 00:00:00'::timestamp without time zone))","Plans":[{"Node Type":"Bitmap Index Scan","Parent Relationship":"Outer","Parallel Aware":false,"Async Capable":false,"Index Name":"idx_created","Startup Cost":0.00,"Total Cost":371.23,"Plan Rows":17481,"Plan Width":0,"Index Cond":"((created_at >= '2026-06-01 00:00:00'::timestamp without time zone) AND (created_at < '2026-07-02 00:00:00'::timestamp without time zone))"}]}]}]}}]
EOF
cat > "$TMP/pga-sort.json" <<'EOF'
[{"Plan":{"Node Type":"Limit","Parallel Aware":false,"Async Capable":false,"Startup Cost":2675.98,"Total Cost":2676.03,"Plan Rows":20,"Plan Width":14,"Actual Startup Time":4.078,"Actual Total Time":4.080,"Actual Rows":20,"Actual Loops":1,"Plans":[{"Node Type":"Sort","Parent Relationship":"Outer","Parallel Aware":false,"Async Capable":false,"Startup Cost":2675.98,"Total Cost":2719.68,"Plan Rows":17481,"Plan Width":14,"Actual Startup Time":4.078,"Actual Total Time":4.078,"Actual Rows":20,"Actual Loops":1,"Sort Key":["amount DESC"],"Sort Method":"top-N heapsort","Sort Space Used":26,"Sort Space Type":"Memory","Plans":[{"Node Type":"Bitmap Heap Scan","Parent Relationship":"Outer","Parallel Aware":false,"Async Capable":false,"Relation Name":"orders","Alias":"orders","Startup Cost":375.60,"Total Cost":2210.82,"Plan Rows":17481,"Plan Width":14,"Actual Startup Time":0.616,"Actual Total Time":3.237,"Actual Rows":17045,"Actual Loops":1,"Recheck Cond":"((created_at >= '2026-06-01 00:00:00'::timestamp without time zone) AND (created_at < '2026-07-02 00:00:00'::timestamp without time zone))","Rows Removed by Index Recheck":0,"Exact Heap Blocks":1573,"Lossy Heap Blocks":0,"Plans":[{"Node Type":"Bitmap Index Scan","Parent Relationship":"Outer","Parallel Aware":false,"Async Capable":false,"Index Name":"idx_created","Startup Cost":0.00,"Total Cost":371.23,"Plan Rows":17481,"Plan Width":0,"Actual Startup Time":0.537,"Actual Total Time":0.537,"Actual Rows":17045,"Actual Loops":1,"Index Cond":"((created_at >= '2026-06-01 00:00:00'::timestamp without time zone) AND (created_at < '2026-07-02 00:00:00'::timestamp without time zone))"}]}]}]},"Planning Time":0.194,"Triggers":[],"Execution Time":4.093}]
EOF
cat > "$TMP/pga-sortsmall.json" <<'EOF'
[{"Plan":{"Node Type":"Sort","Parallel Aware":false,"Async Capable":false,"Startup Cost":42.27,"Total Cost":42.30,"Plan Rows":10,"Plan Width":14,"Actual Startup Time":0.043,"Actual Total Time":0.043,"Actual Rows":8,"Actual Loops":1,"Sort Key":["amount DESC"],"Sort Method":"quicksort","Sort Space Used":25,"Sort Space Type":"Memory","Plans":[{"Node Type":"Bitmap Heap Scan","Parent Relationship":"Outer","Parallel Aware":false,"Async Capable":false,"Relation Name":"orders","Alias":"orders","Startup Cost":4.37,"Total Cost":42.11,"Plan Rows":10,"Plan Width":14,"Actual Startup Time":0.016,"Actual Total Time":0.029,"Actual Rows":8,"Actual Loops":1,"Recheck Cond":"(user_id = 123)","Rows Removed by Index Recheck":0,"Exact Heap Blocks":8,"Lossy Heap Blocks":0,"Plans":[{"Node Type":"Bitmap Index Scan","Parent Relationship":"Outer","Parallel Aware":false,"Async Capable":false,"Index Name":"idx_user","Startup Cost":0.00,"Total Cost":4.37,"Plan Rows":10,"Plan Width":0,"Actual Startup Time":0.009,"Actual Total Time":0.009,"Actual Rows":8,"Actual Loops":1,"Index Cond":"(user_id = 123)"}]}]},"Planning Time":0.203,"Triggers":[],"Execution Time":0.063}]
EOF
cat > "$TMP/pg-idxscan.json" <<'EOF'
[{"Plan":{"Node Type":"Limit","Parallel Aware":false,"Async Capable":false,"Startup Cost":0.42,"Total Cost":657.73,"Plan Rows":20,"Plan Width":16,"Plans":[{"Node Type":"Index Scan","Parent Relationship":"Outer","Parallel Aware":false,"Async Capable":false,"Scan Direction":"Backward","Index Name":"idx_created","Relation Name":"orders","Alias":"orders","Startup Cost":0.42,"Total Cost":11996.32,"Plan Rows":365,"Plan Width":16,"Filter":"(amount > '499'::numeric)"}]}}]
EOF
cat > "$TMP/pga-idxscan.json" <<'EOF'
[{"Plan":{"Node Type":"Limit","Parallel Aware":false,"Async Capable":false,"Startup Cost":0.42,"Total Cost":657.73,"Plan Rows":20,"Plan Width":16,"Actual Startup Time":0.387,"Actual Total Time":3.157,"Actual Rows":20,"Actual Loops":1,"Plans":[{"Node Type":"Index Scan","Parent Relationship":"Outer","Parallel Aware":false,"Async Capable":false,"Scan Direction":"Backward","Index Name":"idx_created","Relation Name":"orders","Alias":"orders","Startup Cost":0.42,"Total Cost":11996.32,"Plan Rows":365,"Plan Width":16,"Actual Startup Time":0.386,"Actual Total Time":3.155,"Actual Rows":20,"Actual Loops":1,"Filter":"(amount > '499'::numeric)","Rows Removed by Filter":9277}]},"Planning Time":0.202,"Triggers":[],"Execution Time":3.168}]
EOF
cat > "$TMP/pg-idxfull.json" <<'EOF'
[{"Plan":{"Node Type":"Limit","Parallel Aware":false,"Async Capable":false,"Startup Cost":0.42,"Total Cost":1.57,"Plan Rows":20,"Plan Width":16,"Plans":[{"Node Type":"Index Scan","Parent Relationship":"Outer","Parallel Aware":false,"Async Capable":false,"Scan Direction":"Backward","Index Name":"idx_created","Relation Name":"orders","Alias":"orders","Startup Cost":0.42,"Total Cost":11496.32,"Plan Rows":200000,"Plan Width":16}]}}]
EOF
cat > "$TMP/pga-idxfull.json" <<'EOF'
[{"Plan":{"Node Type":"Limit","Parallel Aware":false,"Async Capable":false,"Startup Cost":0.42,"Total Cost":1.57,"Plan Rows":20,"Plan Width":16,"Actual Startup Time":0.008,"Actual Total Time":0.038,"Actual Rows":20,"Actual Loops":1,"Plans":[{"Node Type":"Index Scan","Parent Relationship":"Outer","Parallel Aware":false,"Async Capable":false,"Scan Direction":"Backward","Index Name":"idx_created","Relation Name":"orders","Alias":"orders","Startup Cost":0.42,"Total Cost":11496.32,"Plan Rows":200000,"Plan Width":16,"Actual Startup Time":0.008,"Actual Total Time":0.037,"Actual Rows":20,"Actual Loops":1}]},"Planning Time":0.192,"Triggers":[],"Execution Time":0.048}]
EOF
out="$(explain "$TMP/my-v1-sort.json")"; rc=$?
eq "MySQL v1：filesort 前要读 5.5 万行 → 退出 1" 1 "$rc"
has "排序行列出输入行数" '| my-v1-sort.json | o | 排序（filesort） | 55389 | 估算 |  |' "$out"
has "排序给对症的建议" "让索引顺序直接满足 ORDER BY" "$out"
explain "$TMP/my-v1-sortsmall.json" >/dev/null; eq "MySQL v1：只排 25 行 → 退出 0" 0 "$?"
explain --min-sort-rows 10 "$TMP/my-v1-sortsmall.json" >/dev/null; eq "--min-sort-rows 调低后小排序也算 → 退出 1" 1 "$?"
explain --min-sort-rows x "$TMP/my-v1-sort.json" >/dev/null; eq "--min-sort-rows 不是数字 → 2" 2 "$?"
out="$(explain "$TMP/my-v1-idx.json")"; rc=$?
eq "MySQL v1：整段扫描索引带过滤、预估按 LIMIT 折算成 20 行 → 无法判定 3" 3 "$rc"
has "提示改用 EXPLAIN ANALYZE" "按 LIMIT 折算" "$out"
out="$(explain "$TMP/my-v1-slowpage.json")"; rc=$?
eq "真机慢计划（整段倒扫索引 5.4 万行预估）→ 退出 1" 1 "$rc"
has "整段扫描索引列出来" '| my-v1-slowpage.json | o1_0 | 整段扫描索引 | 53698 | 估算 |' "$out"
has "整段扫描索引给对症的建议" "让 WHERE 条件用上索引区间" "$out"
out="$(explain "$TMP/my-v1-hinted.json")"; rc=$?
eq "加提示后的区间扫描：预估 92.8 万行但不排序、不整段扫描 → 退出 0（不误报）" 0 "$rc"
out="$(explain "$TMP/my-v2-sort.json")"; rc=$?
eq "MySQL v2：Sort 节点输入 5.5 万行 → 退出 1" 1 "$rc"
has "v2 排序报真实表名" '| my-v2-sort.json | orders | 排序（filesort） | 55389 | 估算 |' "$out"
out="$(explain "$TMP/my-v2an-sort.json")"
has "v2 ANALYZE 取排序输入的实测行数（不是 LIMIT 后的 20 行）" '| my-v2an-sort.json | orders | 排序（filesort） | 44640 | 实测 |' "$out"
explain "$TMP/my-v2-idx.json" >/dev/null; eq "MySQL v2：整段扫描索引带过滤、预估 20 行 → 无法判定 3" 3 "$?"
out="$(explain "$TMP/my-v2an-idx.json")"; rc=$?
eq "MySQL v2 ANALYZE：整段扫描索引实测 9502 行 → 退出 1" 1 "$rc"
has "条件取自上一层 Filter" '| my-v2an-idx.json | orders | 整段扫描索引 | 9502 | 实测 | `(o.amount > 499.00)` |' "$out"
explain "$TMP/my-v2an-range.json" >/dev/null; eq "MySQL v2 区间扫描（Covering index range scan）→ 退出 0" 0 "$?"
out="$(explain "$TMP/pg-sort.json")"; rc=$?
eq "PostgreSQL：Sort 输入 1.7 万行 → 退出 1" 1 "$rc"
has "PG 的排序不写 filesort" '| pg-sort.json | orders | 排序 | 17481 | 估算 |  |' "$out"
has "PG ANALYZE 取 Sort 下一层的实测行数" '| pga-sort.json | orders | 排序 | 17045 | 实测 |  |' "$(explain "$TMP/pga-sort.json")"
explain "$TMP/pga-sortsmall.json" >/dev/null; eq "PostgreSQL：只排 8 行 → 退出 0" 0 "$?"
out="$(explain "$TMP/pg-idxscan.json")"; rc=$?
eq "PostgreSQL 不带 ANALYZE：整段扫描索引带过滤 → 无法判定 3" 3 "$rc"
has "提示改用 ANALYZE" "EXPLAIN (ANALYZE, FORMAT JSON)" "$out"
out="$(explain "$TMP/pga-idxscan.json")"; rc=$?
eq "PostgreSQL ANALYZE：整段扫描索引读 20 + 9277 行 → 退出 1" 1 "$rc"
has "行数 =（实际行数 + 过滤掉的行数）× 循环次数" '| pga-idxscan.json | orders | 整段扫描索引 | 9297 | 实测 |' "$out"
explain "$TMP/pg-idxfull.json" >/dev/null; eq "PostgreSQL 无过滤的整段索引扫描 + LIMIT（Plan Rows 20 万）→ 退出 0（不误报）" 0 "$?"
explain "$TMP/pga-idxfull.json" >/dev/null; eq "同上带 ANALYZE（实读 20 行）→ 退出 0" 0 "$?"
has "既有全表扫描又有排序时分别给出结论" "处排序前要读超过" "$(explain "$TMP/my-v1.json" "$TMP/my-v1-sort.json")"

echo "Test: pdlc-explain.sh · 关联诊断（MySQL 8.4 / PostgreSQL 17 实际输出）"
# 以下样本是 v1.7.27 时用临时库真跑的：users 2 万、orders 20 万、order_items 60 万、payments 40 万，
# 五种慢关联——被关联表的关联列没索引、关联列字符集不一致（utf8mb3 对 utf8mb4）、类型不一致（字符串对整数）、
# 一张订单同时关联两张一对多子表再聚合（扇出）、按非驱动表的列排序。JSON 只用 jq -c 压成一行，SHOW WARNINGS 原样
old_samples=("$TMP"/*.json)
cat > "$TMP/j1-noidx-v1.json" <<'EOF'
{"query_block":{"select_id":1,"cost_info":{"query_cost":"269947.20"},"grouping_operation":{"using_temporary_table":true,"using_filesort":false,"nested_loop":[{"table":{"table_name":"i","access_type":"ALL","rows_examined_per_scan":599081,"rows_produced_per_join":599081,"filtered":"100.00","cost_info":{"read_cost":"360.75","eval_cost":"59908.10","prefix_cost":"60268.85","data_read_per_join":"13M"},"used_columns":["id","order_id","qty"],"attached_condition":"(`joinlab`.`i`.`order_id` is not null)"}},{"table":{"table_name":"o","access_type":"eq_ref","possible_keys":["PRIMARY","idx_created","idx_user_code","idx_buyer"],"key":"PRIMARY","used_key_parts":["id"],"key_length":"4","ref":["joinlab.i.order_id"],"rows_examined_per_scan":1,"rows_produced_per_join":29954,"filtered":"5.00","cost_info":{"read_cost":"149770.25","eval_cost":"2995.41","prefix_cost":"269947.20","data_read_per_join":"3M"},"used_columns":["id","created_at"],"attached_condition":"((`joinlab`.`o`.`created_at` >= TIMESTAMP'2026-06-01 00:00:00') and (`joinlab`.`o`.`created_at` < TIMESTAMP'2026-06-08 00:00:00'))"}}]}}}
EOF
cat > "$TMP/j1-noidx-v2an.json" <<'EOF'
{"query":"/* select#1 */ select `o`.`id` AS `id`,sum(`i`.`qty`) AS `sum(i.qty)` from `joinlab`.`orders` `o` join `joinlab`.`order_items` `i` where ((`o`.`id` = `i`.`order_id`) and (`o`.`created_at` >= TIMESTAMP'2026-06-01 00:00:00') and (`o`.`created_at` < TIMESTAMP'2026-06-08 00:00:00')) group by `joinlab`.`o`.`id`","inputs":[{"inputs":[{"inputs":[{"inputs":[{"alias":"i","operation":"Table scan on i","table_name":"order_items","access_type":"table","actual_rows":600000.0,"schema_name":"joinlab","actual_loops":1,"used_columns":["id","order_id","qty"],"estimated_rows":599081.0,"actual_last_row_ms":46.196714,"actual_first_row_ms":0.40675,"estimated_total_cost":60268.85000000001}],"condition":"(i.order_id is not null)","operation":"Filter: (i.order_id is not null)","access_type":"filter","actual_rows":600000.0,"actual_loops":1,"estimated_rows":599081.0,"actual_last_row_ms":66.797181,"actual_first_row_ms":0.407334,"estimated_total_cost":60268.85000000001},{"inputs":[{"alias":"o","covering":false,"operation":"Single-row index lookup on o using PRIMARY (id=i.order_id)","index_name":"PRIMARY","table_name":"orders","access_type":"index","actual_rows":1.0,"schema_name":"joinlab","actual_loops":600000,"used_columns":["id","created_at"],"estimated_rows":1.0,"lookup_condition":"id=i.order_id","index_access_type":"index_lookup","actual_last_row_ms":0.0004017510733333333,"actual_first_row_ms":0.000386501485,"estimated_total_cost":0.2500000083461169}],"condition":"((o.created_at >= TIMESTAMP'2026-06-01 00:00:00') and (o.created_at < TIMESTAMP'2026-06-08 00:00:00'))","operation":"Filter: ((o.created_at >= TIMESTAMP'2026-06-01 00:00:00') and (o.created_at < TIMESTAMP'2026-06-08 00:00:00'))","access_type":"filter","actual_rows":0.02016,"actual_loops":600000,"estimated_rows":0.05000000074505806,"actual_last_row_ms":0.0005068186533333334,"actual_first_row_ms":0.0005058396466666666,"estimated_total_cost":0.2500000083461169}],"join_type":"inner join","operation":"Nested loop inner join","access_type":"join","actual_rows":12096.0,"actual_loops":1,"estimated_rows":29954.050446350127,"join_algorithm":"nested_loop","actual_last_row_ms":404.198667,"actual_first_row_ms":56.226290999999996,"estimated_total_cost":269947.2}],"operation":"Aggregate using temporary table","access_type":"temp_table_aggregate","actual_rows":4032.0,"actual_loops":1,"actual_last_row_ms":406.122875,"actual_first_row_ms":406.122875}],"operation":"Table scan on <temporary>","query_type":"select","table_name":"<temporary>","access_type":"table","actual_rows":4032.0,"actual_loops":1,"actual_last_row_ms":406.345333,"actual_first_row_ms":406.129125}
EOF
cat > "$TMP/j2-charset-v1.json" <<'EOF'
{"query_block":{"select_id":1,"cost_info":{"query_cost":"89974.10"},"nested_loop":[{"table":{"table_name":"o","access_type":"index","possible_keys":["idx_user_code"],"key":"idx_user_code","used_key_parts":["user_code"],"key_length":"63","rows_examined_per_scan":199533,"rows_produced_per_join":199533,"filtered":"100.00","using_index":true,"cost_info":{"read_cost":"184.25","eval_cost":"19953.30","prefix_cost":"20137.55","data_read_per_join":"24M"},"used_columns":["id","user_code"],"attached_condition":"(`joinlab`.`o`.`user_code` is not null)"}},{"table":{"table_name":"u","access_type":"ref","possible_keys":["PRIMARY","idx_code"],"key":"idx_code","used_key_parts":["code"],"key_length":"83","ref":["joinlab.o.user_code"],"rows_examined_per_scan":1,"rows_produced_per_join":9976,"filtered":"5.00","index_condition":"((`joinlab`.`u`.`id` < 500) and (`joinlab`.`o`.`user_code` = `joinlab`.`u`.`code`))","cost_info":{"read_cost":"49883.25","eval_cost":"997.67","prefix_cost":"89974.10","data_read_per_join":"3M"},"used_columns":["id","code","name","city"],"attached_condition":"(`joinlab`.`u`.`city` = 'sh')"}}]}}
EOF
cat > "$TMP/j2-charset-v2.json" <<'EOF'
{"query":"/* select#1 */ select `u`.`name` AS `name`,`o`.`id` AS `id` from `joinlab`.`users` `u` join `joinlab`.`orders` `o` where ((`u`.`city` = 'sh') and (`u`.`id` < 500) and (`o`.`user_code` = `u`.`code`))","inputs":[{"inputs":[{"alias":"o","covering":true,"operation":"Covering index scan on o using idx_user_code","index_name":"idx_user_code","table_name":"orders","access_type":"index","schema_name":"joinlab","used_columns":["id","user_code"],"estimated_rows":199533.0,"index_access_type":"index_scan","estimated_total_cost":20137.550000000003}],"condition":"(o.user_code is not null)","operation":"Filter: (o.user_code is not null)","access_type":"filter","estimated_rows":199533.0,"estimated_total_cost":20137.550000000003},{"inputs":[{"alias":"u","covering":false,"operation":"Index lookup on u using idx_code (code=o.user_code), with index condition: ((u.id < 500) and (o.user_code = u.`code`))","index_name":"idx_code","table_name":"users","access_type":"index","schema_name":"joinlab","used_columns":["id","code","name","city"],"estimated_rows":1.0,"lookup_condition":"code=o.user_code","index_access_type":"index_lookup","estimated_total_cost":0.25000002505851204,"pushed_index_condition":"((u.id < 500) and (o.user_code = u.`code`))"}],"condition":"(u.city = 'sh')","operation":"Filter: (u.city = 'sh')","access_type":"filter","estimated_rows":0.05000000074505806,"estimated_total_cost":0.25000002505851204}],"join_type":"inner join","operation":"Nested loop inner join","query_type":"select","access_type":"join","estimated_rows":9976.65014866367,"join_algorithm":"nested_loop","estimated_total_cost":89974.1}
EOF
cat > "$TMP/j3-type-v1.json" <<'EOF'
{"query_block":{"select_id":1,"cost_info":{"query_cost":"89974.10"},"nested_loop":[{"table":{"table_name":"o","access_type":"index","possible_keys":["idx_user_code"],"key":"idx_user_code","used_key_parts":["user_code"],"key_length":"63","rows_examined_per_scan":199533,"rows_produced_per_join":199533,"filtered":"100.00","using_index":true,"cost_info":{"read_cost":"184.25","eval_cost":"19953.30","prefix_cost":"20137.55","data_read_per_join":"24M"},"used_columns":["id","user_code"],"attached_condition":"(`joinlab`.`o`.`user_code` is not null)"}},{"table":{"table_name":"u","access_type":"eq_ref","possible_keys":["PRIMARY"],"key":"PRIMARY","used_key_parts":["id"],"key_length":"4","ref":["joinlab.o.user_code"],"rows_examined_per_scan":1,"rows_produced_per_join":19953,"filtered":"10.00","cost_info":{"read_cost":"49883.25","eval_cost":"1995.33","prefix_cost":"89974.10","data_read_per_join":"6M"},"used_columns":["id","name","city"],"attached_condition":"((`joinlab`.`u`.`city` = 'sh') and (`joinlab`.`u`.`id` < 500) and (cast(`joinlab`.`o`.`user_code` as double) = cast(`joinlab`.`u`.`id` as double)))"}}]}}
EOF
cat > "$TMP/j3-type-v2.json" <<'EOF'
{"query":"/* select#1 */ select `u`.`name` AS `name`,`o`.`id` AS `id` from `joinlab`.`users` `u` join `joinlab`.`orders` `o` where ((`u`.`city` = 'sh') and (`u`.`id` < 500) and (cast(`o`.`user_code` as double) = cast(`u`.`id` as double)))","inputs":[{"inputs":[{"alias":"o","covering":true,"operation":"Covering index scan on o using idx_user_code","index_name":"idx_user_code","table_name":"orders","access_type":"index","schema_name":"joinlab","used_columns":["id","user_code"],"estimated_rows":199533.0,"index_access_type":"index_scan","estimated_total_cost":20137.550000000003}],"condition":"(o.user_code is not null)","operation":"Filter: (o.user_code is not null)","access_type":"filter","estimated_rows":199533.0,"estimated_total_cost":20137.550000000003},{"inputs":[{"alias":"u","covering":false,"operation":"Single-row index lookup on u using PRIMARY (id=o.user_code)","index_name":"PRIMARY","table_name":"users","access_type":"index","schema_name":"joinlab","used_columns":["id","name","city"],"estimated_rows":1.0,"lookup_condition":"id=o.user_code","index_access_type":"index_lookup","estimated_total_cost":0.250000050117024}],"condition":"((u.city = 'sh') and (u.id < 500) and (cast(o.user_code as double) = cast(u.id as double)))","operation":"Filter: ((u.city = 'sh') and (u.id < 500) and (cast(o.user_code as double) = cast(u.id as double)))","access_type":"filter","estimated_rows":0.10000000149011612,"estimated_total_cost":0.250000050117024}],"join_type":"inner join","operation":"Nested loop inner join","query_type":"select","access_type":"join","estimated_rows":19953.30029732734,"join_algorithm":"nested_loop","estimated_total_cost":89974.1}
EOF
cat > "$TMP/j4b-fanout-idx-v1.json" <<'EOF'
{"query_block":{"select_id":1,"cost_info":{"query_cost":"17019.36"},"grouping_operation":{"using_temporary_table":true,"using_filesort":false,"nested_loop":[{"table":{"table_name":"o","access_type":"range","possible_keys":["PRIMARY","idx_created","idx_user_code","idx_buyer"],"key":"idx_created","used_key_parts":["created_at"],"key_length":"6","rows_examined_per_scan":4032,"rows_produced_per_join":4032,"filtered":"100.00","using_index":true,"cost_info":{"read_cost":"409.10","eval_cost":"403.20","prefix_cost":"812.30","data_read_per_join":"598K"},"used_columns":["id","created_at"],"attached_condition":"((`joinlab`.`o`.`created_at` >= TIMESTAMP'2026-06-01 00:00:00') and (`joinlab`.`o`.`created_at` < TIMESTAMP'2026-06-08 00:00:00'))"}},{"table":{"table_name":"p","access_type":"ref","possible_keys":["idx_order"],"key":"idx_order","used_key_parts":["order_id"],"key_length":"5","ref":["joinlab.o.id"],"rows_examined_per_scan":1,"rows_produced_per_join":6750,"filtered":"100.00","cost_info":{"read_cost":"6744.32","eval_cost":"675.02","prefix_cost":"8231.64","data_read_per_join":"105K"},"used_columns":["id","order_id","amount"]}},{"table":{"table_name":"i","access_type":"ref","possible_keys":["idx_order"],"key":"idx_order","used_key_parts":["order_id"],"key_length":"5","ref":["joinlab.o.id"],"rows_examined_per_scan":2,"rows_produced_per_join":20226,"filtered":"100.00","using_index":true,"cost_info":{"read_cost":"6765.03","eval_cost":"2022.70","prefix_cost":"17019.36","data_read_per_join":"474K"},"used_columns":["id","order_id"]}}]}}}
EOF
cat > "$TMP/j4b-fanout-idx-v2.json" <<'EOF'
{"query":"/* select#1 */ select `o`.`id` AS `id`,count(`i`.`id`) AS `count(i.id)`,sum(`p`.`amount`) AS `sum(p.amount)` from `joinlab`.`orders` `o` join `joinlab`.`order_items` `i` join `joinlab`.`payments` `p` where ((`p`.`order_id` = `o`.`id`) and (`i`.`order_id` = `o`.`id`) and (`o`.`created_at` >= TIMESTAMP'2026-06-01 00:00:00') and (`o`.`created_at` < TIMESTAMP'2026-06-08 00:00:00')) group by `o`.`id`","inputs":[{"inputs":[{"inputs":[{"inputs":[{"inputs":[{"alias":"o","ranges":["('2026-06-01 00:00:00' <= created_at < '2026-06-08 00:00:00')"],"covering":true,"operation":"Covering index range scan on o using idx_created over ('2026-06-01 00:00:00' <= created_at < '2026-06-08 00:00:00')","index_name":"idx_created","table_name":"orders","access_type":"index","schema_name":"joinlab","used_columns":["id","created_at"],"estimated_rows":4032.0,"index_access_type":"index_range_scan","estimated_total_cost":812.1872008384147}],"condition":"((o.created_at >= TIMESTAMP'2026-06-01 00:00:00') and (o.created_at < TIMESTAMP'2026-06-08 00:00:00'))","operation":"Filter: ((o.created_at >= TIMESTAMP'2026-06-01 00:00:00') and (o.created_at < TIMESTAMP'2026-06-08 00:00:00'))","access_type":"filter","estimated_rows":4032.0,"estimated_total_cost":812.1872008384147},{"alias":"p","covering":false,"operation":"Index lookup on p using idx_order (order_id=o.id)","index_name":"idx_order","table_name":"payments","access_type":"index","schema_name":"joinlab","used_columns":["id","order_id","amount"],"estimated_rows":1.6741646528244019,"lookup_condition":"order_id=o.id","index_access_type":"index_lookup","estimated_total_cost":1.6727393248941467}],"join_type":"inner join","operation":"Nested loop inner join","access_type":"join","estimated_rows":6750.231880187988,"join_algorithm":"nested_loop","estimated_total_cost":8231.52793036513},{"alias":"i","covering":true,"operation":"Covering index lookup on i using idx_order (order_id=o.id)","index_name":"idx_order","table_name":"order_items","access_type":"index","schema_name":"joinlab","used_columns":["id","order_id"],"estimated_rows":2.99648380279541,"lookup_condition":"order_id=o.id","index_access_type":"index_lookup","estimated_total_cost":1.0022359207978304}],"join_type":"inner join","operation":"Nested loop inner join","access_type":"join","estimated_rows":20226.960494096515,"join_algorithm":"nested_loop","estimated_total_cost":17019.249195433582}],"operation":"Aggregate using temporary table","access_type":"temp_table_aggregate"}],"operation":"Table scan on <temporary>","query_type":"select","table_name":"<temporary>","access_type":"table"}
EOF
cat > "$TMP/j5-sortdriven-v1.json" <<'EOF'
{"query_block":{"select_id":1,"cost_info":{"query_cost":"47074.50"},"ordering_operation":{"using_temporary_table":true,"using_filesort":true,"cost_info":{"sort_cost":"19953.30"},"nested_loop":[{"table":{"table_name":"o","access_type":"ALL","rows_examined_per_scan":199533,"rows_produced_per_join":19953,"filtered":"10.00","cost_info":{"read_cost":"18142.22","eval_cost":"1995.33","prefix_cost":"20137.55","data_read_per_join":"2M"},"used_columns":["id","user_id","status"],"attached_condition":"((`joinlab`.`o`.`status` = 'paid') and (`joinlab`.`o`.`user_id` is not null))"}},{"table":{"table_name":"u","access_type":"eq_ref","possible_keys":["PRIMARY"],"key":"PRIMARY","used_key_parts":["id"],"key_length":"4","ref":["joinlab.o.user_id"],"rows_examined_per_scan":1,"rows_produced_per_join":19953,"filtered":"100.00","cost_info":{"read_cost":"4988.33","eval_cost":"1995.33","prefix_cost":"27121.21","data_read_per_join":"6M"},"used_columns":["id","name"]}}]}}}
EOF
cat > "$TMP/j5-sortdriven-v2.json" <<'EOF'
{"limit":20,"query":"/* select#1 */ select `o`.`id` AS `id`,`u`.`name` AS `name` from `joinlab`.`orders` `o` join `joinlab`.`users` `u` where ((`u`.`id` = `o`.`user_id`) and (`o`.`status` = 'paid')) order by `u`.`name` limit 20","inputs":[{"inputs":[{"inputs":[{"inputs":[{"inputs":[{"alias":"o","operation":"Table scan on o","table_name":"orders","access_type":"table","schema_name":"joinlab","used_columns":["id","user_id","status"],"estimated_rows":199533.0,"estimated_total_cost":20137.55}],"condition":"((o.`status` = 'paid') and (o.user_id is not null))","operation":"Filter: ((o.`status` = 'paid') and (o.user_id is not null))","access_type":"filter","estimated_rows":19953.30029732734,"estimated_total_cost":20137.55},{"alias":"u","covering":false,"operation":"Single-row index lookup on u using PRIMARY (id=o.user_id)","index_name":"PRIMARY","table_name":"users","access_type":"index","schema_name":"joinlab","used_columns":["id","name"],"estimated_rows":1.0,"lookup_condition":"id=o.user_id","index_access_type":"index_lookup","estimated_total_cost":0.25000501170225026}],"join_type":"inner join","operation":"Nested loop inner join","access_type":"join","estimated_rows":19953.30029732734,"join_algorithm":"nested_loop","estimated_total_cost":27121.205104064567}],"operation":"Stream results","access_type":"stream","estimated_rows":19953.30029732734,"estimated_total_cost":27121.205104064567}],"operation":"Sort: u.`name`, limit input to 20 row(s) per chunk","access_type":"sort","sort_fields":["u.`name`"],"per_chunk_limit":20}],"operation":"Limit: 20 row(s)","query_type":"select","access_type":"limit","limit_offset":0}
EOF
cat > "$TMP/pg-j1-noidx.json" <<'EOF'
[{"Plan":{"Node Type":"Aggregate","Strategy":"Hashed","Partial Mode":"Finalize","Parallel Aware":false,"Async Capable":false,"Startup Cost":8459.19,"Total Cost":8497.20,"Plan Rows":3801,"Plan Width":12,"Group Key":["o.id"],"Planned Partitions":0,"Plans":[{"Node Type":"Gather","Parent Relationship":"Outer","Parallel Aware":false,"Async Capable":false,"Startup Cost":7622.97,"Total Cost":8421.18,"Plan Rows":7602,"Plan Width":12,"Workers Planned":2,"Single Copy":false,"Plans":[{"Node Type":"Aggregate","Strategy":"Hashed","Partial Mode":"Partial","Parent Relationship":"Outer","Parallel Aware":false,"Async Capable":false,"Startup Cost":6622.97,"Total Cost":6660.98,"Plan Rows":3801,"Plan Width":12,"Group Key":["o.id"],"Planned Partitions":0,"Plans":[{"Node Type":"Hash Join","Parent Relationship":"Outer","Parallel Aware":false,"Async Capable":false,"Join Type":"Inner","Startup Cost":198.95,"Total Cost":6599.21,"Plan Rows":4751,"Plan Width":8,"Inner Unique":true,"Hash Cond":"(i.order_id = o.id)","Plans":[{"Node Type":"Seq Scan","Parent Relationship":"Outer","Parallel Aware":true,"Async Capable":false,"Relation Name":"order_items","Alias":"i","Startup Cost":0.00,"Total Cost":5744.00,"Plan Rows":250000,"Plan Width":8},{"Node Type":"Hash","Parent Relationship":"Inner","Parallel Aware":false,"Async Capable":false,"Startup Cost":151.44,"Total Cost":151.44,"Plan Rows":3801,"Plan Width":4,"Plans":[{"Node Type":"Index Scan","Parent Relationship":"Outer","Parallel Aware":false,"Async Capable":false,"Scan Direction":"Forward","Index Name":"idx_created","Relation Name":"orders","Alias":"o","Startup Cost":0.42,"Total Cost":151.44,"Plan Rows":3801,"Plan Width":4,"Index Cond":"((created_at >= '2026-06-01 00:00:00'::timestamp without time zone) AND (created_at < '2026-06-08 00:00:00'::timestamp without time zone))"}]}]}]}]}]}}]
EOF
cat > "$TMP/pg-j1-noidx-an.json" <<'EOF'
[{"Plan":{"Node Type":"Aggregate","Strategy":"Hashed","Partial Mode":"Finalize","Parallel Aware":false,"Async Capable":false,"Startup Cost":8459.19,"Total Cost":8497.20,"Plan Rows":3801,"Plan Width":12,"Actual Startup Time":18.859,"Actual Total Time":19.142,"Actual Rows":4032,"Actual Loops":1,"Group Key":["o.id"],"Planned Partitions":0,"HashAgg Batches":1,"Peak Memory Usage":465,"Disk Usage":0,"Plans":[{"Node Type":"Gather","Parent Relationship":"Outer","Parallel Aware":false,"Async Capable":false,"Startup Cost":7622.97,"Total Cost":8421.18,"Plan Rows":7602,"Plan Width":12,"Actual Startup Time":17.620,"Actual Total Time":18.237,"Actual Rows":8810,"Actual Loops":1,"Workers Planned":2,"Workers Launched":2,"Single Copy":false,"Plans":[{"Node Type":"Aggregate","Strategy":"Hashed","Partial Mode":"Partial","Parent Relationship":"Outer","Parallel Aware":false,"Async Capable":false,"Startup Cost":6622.97,"Total Cost":6660.98,"Plan Rows":3801,"Plan Width":12,"Actual Startup Time":15.939,"Actual Total Time":16.105,"Actual Rows":2937,"Actual Loops":3,"Group Key":["o.id"],"Planned Partitions":0,"HashAgg Batches":1,"Peak Memory Usage":465,"Disk Usage":0,"Workers":[{"Worker Number":0,"HashAgg Batches":1,"Peak Memory Usage":465,"Disk Usage":0},{"Worker Number":1,"HashAgg Batches":1,"Peak Memory Usage":465,"Disk Usage":0}],"Plans":[{"Node Type":"Hash Join","Parent Relationship":"Outer","Parallel Aware":false,"Async Capable":false,"Join Type":"Inner","Startup Cost":198.95,"Total Cost":6599.21,"Plan Rows":4751,"Plan Width":8,"Actual Startup Time":2.206,"Actual Total Time":15.509,"Actual Rows":4032,"Actual Loops":3,"Inner Unique":true,"Hash Cond":"(i.order_id = o.id)","Workers":[],"Plans":[{"Node Type":"Seq Scan","Parent Relationship":"Outer","Parallel Aware":true,"Async Capable":false,"Relation Name":"order_items","Alias":"i","Startup Cost":0.00,"Total Cost":5744.00,"Plan Rows":250000,"Plan Width":8,"Actual Startup Time":0.004,"Actual Total Time":7.186,"Actual Rows":200000,"Actual Loops":3,"Workers":[]},{"Node Type":"Hash","Parent Relationship":"Inner","Parallel Aware":false,"Async Capable":false,"Startup Cost":151.44,"Total Cost":151.44,"Plan Rows":3801,"Plan Width":4,"Actual Startup Time":0.451,"Actual Total Time":0.451,"Actual Rows":4032,"Actual Loops":3,"Hash Buckets":4096,"Original Hash Buckets":4096,"Hash Batches":1,"Original Hash Batches":1,"Peak Memory Usage":174,"Workers":[],"Plans":[{"Node Type":"Index Scan","Parent Relationship":"Outer","Parallel Aware":false,"Async Capable":false,"Scan Direction":"Forward","Index Name":"idx_created","Relation Name":"orders","Alias":"o","Startup Cost":0.42,"Total Cost":151.44,"Plan Rows":3801,"Plan Width":4,"Actual Startup Time":0.010,"Actual Total Time":0.323,"Actual Rows":4032,"Actual Loops":3,"Index Cond":"((created_at >= '2026-06-01 00:00:00'::timestamp without time zone) AND (created_at < '2026-06-08 00:00:00'::timestamp without time zone))","Rows Removed by Index Recheck":0,"Workers":[]}]}]}]}]}]},"Planning Time":0.324,"Triggers":[],"Execution Time":19.274}]
EOF
cat > "$TMP/pg-j3-cast.json" <<'EOF'
[{"Plan":{"Node Type":"Hash Join","Parallel Aware":false,"Async Capable":false,"Join Type":"Inner","Startup Cost":26.52,"Total Cost":4069.65,"Plan Rows":1000,"Plan Width":10,"Inner Unique":true,"Hash Cond":"((o.user_code)::integer = u.id)","Plans":[{"Node Type":"Seq Scan","Parent Relationship":"Outer","Parallel Aware":false,"Async Capable":false,"Relation Name":"orders","Alias":"o","Startup Cost":0.00,"Total Cost":3468.00,"Plan Rows":200000,"Plan Width":9},{"Node Type":"Hash","Parent Relationship":"Inner","Parallel Aware":false,"Async Capable":false,"Startup Cost":25.27,"Total Cost":25.27,"Plan Rows":100,"Plan Width":10,"Plans":[{"Node Type":"Index Scan","Parent Relationship":"Outer","Parallel Aware":false,"Async Capable":false,"Scan Direction":"Forward","Index Name":"users_pkey","Relation Name":"users","Alias":"u","Startup Cost":0.29,"Total Cost":25.27,"Plan Rows":100,"Plan Width":10,"Index Cond":"(id < 500)","Filter":"((city)::text = 'sh'::text)"}]}]}}]
EOF
cat > "$TMP/pg-j3-castok.json" <<'EOF'
[{"Plan":{"Node Type":"Nested Loop","Parallel Aware":false,"Async Capable":false,"Join Type":"Inner","Startup Cost":0.59,"Total Cost":3407.45,"Plan Rows":1002,"Plan Width":10,"Inner Unique":false,"Plans":[{"Node Type":"Index Scan","Parent Relationship":"Outer","Parallel Aware":false,"Async Capable":false,"Scan Direction":"Forward","Index Name":"users_pkey","Relation Name":"users","Alias":"u","Startup Cost":0.29,"Total Cost":25.27,"Plan Rows":100,"Plan Width":10,"Index Cond":"(id < 500)","Filter":"((city)::text = 'sh'::text)"},{"Node Type":"Index Scan","Parent Relationship":"Inner","Parallel Aware":false,"Async Capable":false,"Scan Direction":"Forward","Index Name":"idx_user_code","Relation Name":"orders","Alias":"o","Startup Cost":0.30,"Total Cost":33.72,"Plan Rows":10,"Plan Width":9,"Index Cond":"((user_code)::text = (u.id)::text)"}]}}]
EOF
cat > "$TMP/pg-j4-fanout.json" <<'EOF'
[{"Plan":{"Node Type":"Aggregate","Strategy":"Hashed","Partial Mode":"Finalize","Parallel Aware":false,"Async Capable":false,"Startup Cost":10926.36,"Total Cost":10973.87,"Plan Rows":3801,"Plan Width":44,"Group Key":["o.id"],"Planned Partitions":0,"Plans":[{"Node Type":"Gather","Parent Relationship":"Outer","Parallel Aware":false,"Async Capable":false,"Startup Cost":10042.62,"Total Cost":10850.34,"Plan Rows":7602,"Plan Width":44,"Workers Planned":2,"Single Copy":false,"Plans":[{"Node Type":"Aggregate","Strategy":"Hashed","Partial Mode":"Partial","Parent Relationship":"Outer","Parallel Aware":false,"Async Capable":false,"Startup Cost":9042.62,"Total Cost":9090.14,"Plan Rows":3801,"Plan Width":44,"Group Key":["o.id"],"Planned Partitions":0,"Plans":[{"Node Type":"Nested Loop","Parent Relationship":"Outer","Parallel Aware":false,"Async Capable":false,"Join Type":"Inner","Startup Cost":199.38,"Total Cost":8971.13,"Plan Rows":9532,"Plan Width":14,"Inner Unique":false,"Plans":[{"Node Type":"Hash Join","Parent Relationship":"Outer","Parallel Aware":false,"Async Capable":false,"Join Type":"Inner","Startup Cost":198.95,"Total Cost":6599.21,"Plan Rows":4751,"Plan Width":12,"Inner Unique":true,"Hash Cond":"(i.order_id = o.id)","Plans":[{"Node Type":"Seq Scan","Parent Relationship":"Outer","Parallel Aware":true,"Async Capable":false,"Relation Name":"order_items","Alias":"i","Startup Cost":0.00,"Total Cost":5744.00,"Plan Rows":250000,"Plan Width":8},{"Node Type":"Hash","Parent Relationship":"Inner","Parallel Aware":false,"Async Capable":false,"Startup Cost":151.44,"Total Cost":151.44,"Plan Rows":3801,"Plan Width":4,"Plans":[{"Node Type":"Index Scan","Parent Relationship":"Outer","Parallel Aware":false,"Async Capable":false,"Scan Direction":"Forward","Index Name":"idx_created","Relation Name":"orders","Alias":"o","Startup Cost":0.42,"Total Cost":151.44,"Plan Rows":3801,"Plan Width":4,"Index Cond":"((created_at >= '2026-06-01 00:00:00'::timestamp without time zone) AND (created_at < '2026-06-08 00:00:00'::timestamp without time zone))"}]}]},{"Node Type":"Index Scan","Parent Relationship":"Inner","Parallel Aware":false,"Async Capable":false,"Scan Direction":"Forward","Index Name":"idx_pay_order","Relation Name":"payments","Alias":"p","Startup Cost":0.42,"Total Cost":0.48,"Plan Rows":2,"Plan Width":10,"Index Cond":"(order_id = i.order_id)"}]}]}]}]}}]
EOF
cat > "$TMP/pg-j5-sortdriven.json" <<'EOF'
[{"Plan":{"Node Type":"Limit","Parallel Aware":false,"Async Capable":false,"Startup Cost":5676.41,"Total Cost":5678.71,"Plan Rows":20,"Plan Width":10,"Plans":[{"Node Type":"Gather Merge","Parent Relationship":"Outer","Parallel Aware":false,"Async Capable":false,"Startup Cost":5676.41,"Total Cost":10242.60,"Plan Rows":39706,"Plan Width":10,"Workers Planned":1,"Plans":[{"Node Type":"Sort","Parent Relationship":"Outer","Parallel Aware":false,"Async Capable":false,"Startup Cost":4676.40,"Total Cost":4775.67,"Plan Rows":39706,"Plan Width":10,"Sort Key":["u.name"],"Plans":[{"Node Type":"Hash Join","Parent Relationship":"Outer","Parallel Aware":false,"Async Capable":false,"Join Type":"Inner","Startup Cost":577.00,"Total Cost":3619.84,"Plan Rows":39706,"Plan Width":10,"Inner Unique":true,"Hash Cond":"(o.user_id = u.id)","Plans":[{"Node Type":"Seq Scan","Parent Relationship":"Outer","Parallel Aware":true,"Async Capable":false,"Relation Name":"orders","Alias":"o","Startup Cost":0.00,"Total Cost":2938.59,"Plan Rows":39706,"Plan Width":8,"Filter":"((status)::text = 'paid'::text)"},{"Node Type":"Hash","Parent Relationship":"Inner","Parallel Aware":false,"Async Capable":false,"Startup Cost":327.00,"Total Cost":327.00,"Plan Rows":20000,"Plan Width":10,"Plans":[{"Node Type":"Seq Scan","Parent Relationship":"Outer","Parallel Aware":false,"Async Capable":false,"Relation Name":"users","Alias":"u","Startup Cost":0.00,"Total Cost":327.00,"Plan Rows":20000,"Plan Width":10}]}]}]}]}]}}]
EOF
cat > "$TMP/j2-warnings-table.txt" <<'EOF'
+----+-------------+-------+------------+-------+------------------+---------------+---------+---------------------+--------+----------+------------------------------------+
| id | select_type | table | partitions | type  | possible_keys    | key           | key_len | ref                 | rows   | filtered | Extra                              |
+----+-------------+-------+------------+-------+------------------+---------------+---------+---------------------+--------+----------+------------------------------------+
|  1 | SIMPLE      | o     | NULL       | index | idx_user_code    | idx_user_code | 63      | NULL                | 194090 |   100.00 | Using where; Using index           |
|  1 | SIMPLE      | u     | NULL       | ref   | PRIMARY,idx_code | idx_code      | 83      | joinlab.o.user_code |      1 |     4.95 | Using index condition; Using where |
+----+-------------+-------+------------+-------+------------------+---------------+---------+---------------------+--------+----------+------------------------------------+
+---------+------+-----------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------+
| Level   | Code | Message                                                                                                                                                                                                                                                               |
+---------+------+-----------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------+
| Warning | 1739 | Cannot use ref access on index 'idx_user_code' due to type or collation conversion on field 'user_code'                                                                                                                                                               |
| Note    | 1003 | /* select#1 */ select `joinlab`.`u`.`name` AS `name`,`joinlab`.`o`.`id` AS `id` from `joinlab`.`users` `u` join `joinlab`.`orders_m3` `o` where ((`joinlab`.`u`.`city` = 'sh') and (`joinlab`.`u`.`id` < 500) and (`joinlab`.`o`.`user_code` = `joinlab`.`u`.`code`)) |
+---------+------+-----------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------+
EOF
cat > "$TMP/j2-warnings-vertical.txt" <<'EOF'
*************************** 1. row ***************************
           id: 1
  select_type: SIMPLE
        table: o
   partitions: NULL
         type: index
possible_keys: idx_user_code
          key: idx_user_code
      key_len: 63
          ref: NULL
         rows: 194090
     filtered: 100.00
        Extra: Using where; Using index
*************************** 2. row ***************************
           id: 1
  select_type: SIMPLE
        table: u
   partitions: NULL
         type: ref
possible_keys: PRIMARY,idx_code
          key: idx_code
      key_len: 83
          ref: joinlab.o.user_code
         rows: 1
     filtered: 4.95
        Extra: Using index condition; Using where
*************************** 1. row ***************************
  Level: Warning
   Code: 1739
Message: Cannot use ref access on index 'idx_user_code' due to type or collation conversion on field 'user_code'
*************************** 2. row ***************************
  Level: Note
   Code: 1003
Message: /* select#1 */ select `joinlab`.`u`.`name` AS `name`,`joinlab`.`o`.`id` AS `id` from `joinlab`.`users` `u` join `joinlab`.`orders_m3` `o` where ((`joinlab`.`u`.`city` = 'sh') and (`joinlab`.`u`.`id` < 500) and (`joinlab`.`o`.`user_code` = `joinlab`.`u`.`code`))
EOF
cat > "$TMP/j2-warnings-tab.txt" <<'EOF'
id	select_type	table	partitions	type	possible_keys	key	key_len	ref	rows	filtered	Extra
1	SIMPLE	o	NULL	index	idx_user_code	idx_user_code	63	NULL	194090	100.00	Using where; Using index
1	SIMPLE	u	NULL	ref	PRIMARY,idx_code	idx_code	83	joinlab.o.user_code	1	4.95	Using index condition; Using where
Level	Code	Message
Warning	1739	Cannot use ref access on index 'idx_user_code' due to type or collation conversion on field 'user_code'
Note	1003	/* select#1 */ select `joinlab`.`u`.`name` AS `name`,`joinlab`.`o`.`id` AS `id` from `joinlab`.`users` `u` join `joinlab`.`orders_m3` `o` where ((`joinlab`.`u`.`city` = 'sh') and (`joinlab`.`u`.`id` < 500) and (`joinlab`.`o`.`user_code` = `joinlab`.`u`.`code`))
EOF
cat > "$TMP/ok-warnings-table.txt" <<'EOF'
+----+-------------+-------+------------+-------+------------------+---------------+---------+----------------+------+----------+-------------+
| id | select_type | table | partitions | type  | possible_keys    | key           | key_len | ref            | rows | filtered | Extra       |
+----+-------------+-------+------------+-------+------------------+---------------+---------+----------------+------+----------+-------------+
|  1 | SIMPLE      | u     | NULL       | range | PRIMARY,idx_code | PRIMARY       | 4       | NULL           |  499 |    10.00 | Using where |
|  1 | SIMPLE      | o     | NULL       | ref   | idx_user_code    | idx_user_code | 83      | joinlab.u.code |    9 |   100.00 | Using index |
+----+-------------+-------+------------+-------+------------------+---------------+---------+----------------+------+----------+-------------+
+-------+------+--------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------+
| Level | Code | Message                                                                                                                                                                                                                                                            |
+-------+------+--------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------+
| Note  | 1003 | /* select#1 */ select `joinlab`.`u`.`name` AS `name`,`joinlab`.`o`.`id` AS `id` from `joinlab`.`users` `u` join `joinlab`.`orders` `o` where ((`joinlab`.`o`.`user_code` = `joinlab`.`u`.`code`) and (`joinlab`.`u`.`city` = 'sh') and (`joinlab`.`u`.`id` < 500)) |
+-------+------+--------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------+
EOF

out="$(explain "$TMP/j1-noidx-v1.json")"; rc=$?
eq "关联列没索引（v1）：大表全表扫描照常判 1" 1 "$rc"
has "v1 点名关联列缺索引、只剩自动加的 is not null" '关联列缺索引：j1-noidx-v1.json 的 i 整表读了 599081 行，条件只剩 MySQL 自动给关联列加的 `order_id is not null`' "$out"
has "给出建索引的列" '给 i.order_id 建索引' "$out"
has "点名原因时通用建议让位" '关联诊断已点名原因的表，以关联诊断为准' "$out"
has "v2 ANALYZE 同样识别，表名是真实表名" '关联列缺索引：j1-noidx-v2an.json 的 order_items 整表读了 600000 行' "$(explain "$TMP/j1-noidx-v2an.json")"
out="$(explain "$TMP/j2-charset-v1.json")"
has "字符集不一致（v1）：关联列有索引却整段扫描" '关联列有索引却没拿来查找：j2-charset-v1.json 的 o 整段扫描了索引 idx_user_code（199533 行）' "$out"
has "提示用 SHOW WARNINGS 确认" 'SHOW WARNINGS' "$out"
hasnt "字符集不一致时计划里没有 cast，不报类型转换" '类型转换' "$out"
has "字符集不一致（v2）同样识别" '关联列有索引却没拿来查找：j2-charset-v2.json 的 orders 整段扫描了索引 idx_user_code' "$(explain "$TMP/j2-charset-v2.json")"
has "类型不一致（v1）：报出 cast 原文" '条件里对列做了类型转换：j3-type-v1.json 的 `cast(joinlab.o.user_code as double)、cast(joinlab.u.id as double)`' "$(explain "$TMP/j3-type-v1.json")"
has "类型不一致（v2）：报出 cast 原文" '`cast(o.user_code as double)、cast(u.id as double)`' "$(explain "$TMP/j3-type-v2.json")"
out="$(explain "$TMP/j4b-fanout-idx-v1.json")"; rc=$?
eq "扇出（加了索引、不再全表扫描）：只是提示，不改退出码 → 0" 0 "$rc"
has "v1 点名可能扇出的两张表" '可能扇出：j4b-fanout-idx-v1.json 在一次聚合里按非唯一索引关联了 p、i' "$out"
has "✅ 行带上关联诊断条数" '（另有 1 条关联诊断，见上）' "$out"
has "v2 同样识别扇出" '可能扇出：j4b-fanout-idx-v2.json 在一次聚合里按非唯一索引关联了 p、i' "$(explain "$TMP/j4b-fanout-idx-v2.json")"
has "按非驱动表排序（v1）：临时表 + filesort" '关联之后才排序：j5-sortdriven-v1.json 要把关联结果整个写进临时表再 filesort（驱动表是 o）' "$(explain "$TMP/j5-sortdriven-v1.json")"
has "按非驱动表排序（v2）：点名排序列与驱动表" '关联之后才排序：j5-sortdriven-v2.json 按 u.name 排序，这一列不在驱动表 orders 上' "$(explain "$TMP/j5-sortdriven-v2.json")"
has "PostgreSQL：大表整表读进哈希连接、另一侧小 → 关联列缺索引（不带 ANALYZE 的并行扫描，Plan Rows 是每个进程的预估）" '关联列缺索引：pg-j1-noidx.json 的 order_items 整表读进哈希连接（250000 行），另一侧只有约 3801 行，按 order_id 关联' "$(explain "$TMP/pg-j1-noidx.json")"
has "PostgreSQL ANALYZE 用实测行数" '关联列缺索引：pg-j1-noidx-an.json 的 order_items 整表读进哈希连接（600000 行）' "$(explain "$TMP/pg-j1-noidx-an.json")"
out="$(explain "$TMP/pg-j3-cast.json")"
has "PostgreSQL：(列)::integer 报类型转换" '条件里对列做了类型转换：pg-j3-cast.json 的 `(o.user_code)::integer`' "$out"
has "PostgreSQL 的改法示例用 ::text" 'o.user_code = u.id::text' "$out"
hasnt "被转换的关联列不再报缺索引（它有索引，是转换让它用不上）" '关联列缺索引' "$out"
out="$(explain "$TMP/pg-j3-castok.json")"; rc=$?
eq "PostgreSQL：varchar 显示成 ::text、转换出现在 Index Cond（索引照样用上）→ 0" 0 "$rc"
hasnt "不把 ::text 当成类型转换" '🔗' "$out"
hasnt "PostgreSQL 不查扇出（计划里看不出一对多）" '可能扇出' "$(explain "$TMP/pg-j4-fanout.json")"
hasnt "PostgreSQL 不查关联后排序" '关联之后才排序' "$(explain "$TMP/pg-j5-sortdriven.json")"

out="$(explain "$TMP/j2-warnings-table.txt")"; rc=$?
eq "SHOW WARNINGS（表格）报 1739 → 退出 1" 1 "$rc"
has "表格里写明索引与列" '| j2-warnings-table.txt | — | 用不上索引（1739） | — | SHOW WARNINGS | 索引 `idx_user_code`，列 `user_code` |' "$out"
has "结论写明改法" '处 SHOW WARNINGS 报 1739' "$out"
explain "$TMP/j2-warnings-vertical.txt" >/dev/null; eq "SHOW WARNINGS（\\G 竖排）→ 1" 1 "$?"
explain "$TMP/j2-warnings-tab.txt" >/dev/null; eq "SHOW WARNINGS（制表符，mysql -e）→ 1" 1 "$?"
# 文件前半是文本格式的 EXPLAIN 表、后半是 SHOW WARNINGS：EXPLAIN 部分没被检查过，不能当成干净的放过（对抗审查后改为 3）
explain "$TMP/ok-warnings-table.txt" >/dev/null; eq "文本 EXPLAIN 表混着只有 Note 1003 的 SHOW WARNINGS → 3" 3 "$?"
sed -n '/^+-------+------+/,$p' "$TMP/ok-warnings-table.txt" > "$TMP/ok-warnings-only.txt"
out="$(explain "$TMP/ok-warnings-only.txt")"; rc=$?
eq "整份只有 Note 1003 的 SHOW WARNINGS → 0（不当成认不出的文本）" 0 "$rc"
hasnt "不提示改用 JSON" 'FORMAT=JSON' "$(cat "$TMP/err")"
eq "EXPLAIN JSON 与 SHOW WARNINGS 一起给 → 1" 1 "$(explain "$TMP/j2-charset-v1.json" "$TMP/j2-warnings-table.txt" >/dev/null; echo $?)"
hinted=""; for f in "${old_samples[@]}"; do explain "$f" | grep -q '🔗' && hinted="${hinted}${hinted:+ }$(basename "$f")"; done
# maria-an / my-v2an：orders.user_id 没有索引（possible_keys 为空）、users 有 city 条件——本该先筛 users 再按 user_id 逐行查，是真问题
eq "此前的 ${#old_samples[@]} 份样本里只有两份出关联诊断（其余单表、真实项目的两表关联、按聚合排序的排行都不出）" "maria-an.json my-v2an.json" "$hinted"
has "MariaDB ANALYZE 样本：orders.user_id 没索引、users 有条件 → 关联列缺索引" '关联列缺索引：maria-an.json 的 o 整表读了 50000 行' "$(explain "$TMP/maria-an.json")"
hasnt "排行（按聚合结果排序）不报关联后排序" '关联之后才排序' "$(explain "$TMP/my-hib-groupby.json")"

echo "Test: pdlc-explain.sh · 写法诊断（MySQL 8.4 / PostgreSQL 17 实际输出）"
# 以下样本是 v1.7.28 时用临时库真跑的：MySQL 8.4.13（Docker 官方镜像）与 PostgreSQL 17.12（临时集群），同一套表——
# users 20 万、orders 100 万、coupons 5 万（user_id 无索引），PostgreSQL 另有 order_items 300 万（每单 3 条）、payments 200 万（每单 2 条）。
# 每种写法都实测了修前修后（见 CHANGELOG），JSON 只用 jq -c 压成一行，内容未改。没有一份是强制计划：
# PostgreSQL 嵌套循环内层全表扫描来自关联条件里的 OR（哈希连接用不上）加上外层预估偏小（id % 5、id % 7 这类表达式条件没有统计信息，预估 1 行、实际 1428 行）
#   w-func-*        DATE(created_at) = …（计划里是 cast(… as date)）、LOWER(email) = …；-fix 改成区间
#   w-depsub-*      SELECT 列表里按外层 u.id 数 coupons 的子查询；-fix 改成 GROUP BY 派生表 LEFT JOIN
#   w-or-*          user_id = ? OR remark = ?（remark 无索引 → 全表扫描）；-fix 给 remark 建索引后走 index_merge union；
#                   sortunion 是两个区间条件的 index_merge sort_union（实测是 OR 的正解，不该报）
#   w-like-*        name LIKE '%12345'；-fix 查倒序生成列 name_rev LIKE '54321%'
#   w-offset-*      ORDER BY created_at LIMIT 20 OFFSET 500000；-fix 游标分页
#   pg-w-nl-*       users JOIN coupons ON c.user_id = u.id OR c.code = u.email；-fix 拆成两段等值关联 UNION；mat 是同一写法、users 只取 2000 行时的 Materialize 计划
#   pg-w-fanout-*   orders 一周（1.4 万单）同时关联 order_items 与 payments 再 GROUP BY o.id；-fix 用两个 LATERAL 子查询各自汇总；
#                   chain 是 users → orders → order_items 的链式一对多（不是扇出），many2one 是 orders → users 的多对一
#   pg-w-func-* / pg-w-like-* / pg-w-or-scan-* / pg-w-subplan-*  同 MySQL 的写法；lower-fix 建了表达式索引 lower(name)，like-fix 建了 pg_trgm GIN 索引；
#                   hashed 是 NOT IN (SELECT user_id FROM coupons)，hashed SubPlan 只执行一次
pre_patterns=("$TMP"/*.json "$TMP"/*.txt)
cat > "$TMP/w-func-date-v1.json" <<'EOF'
{"query_block":{"select_id":1,"cost_info":{"query_cost":"100518.05"},"table":{"table_name":"orders","access_type":"ALL","rows_examined_per_scan":997248,"rows_produced_per_join":997248,"filtered":"100.00","cost_info":{"read_cost":"793.25","eval_cost":"99724.80","prefix_cost":"100518.05","data_read_per_join":"136M"},"used_columns":["id","user_id","created_at"],"attached_condition":"(cast(`slowlab`.`orders`.`created_at` as date) = '2025-06-01')"}}}
EOF
cat > "$TMP/w-func-date-v2an.json" <<'EOF'
{"query":"/* select#1 */ select `slowlab`.`orders`.`id` AS `id`,`slowlab`.`orders`.`user_id` AS `user_id` from `slowlab`.`orders` where (cast(`slowlab`.`orders`.`created_at` as date) = '2025-06-01')","inputs":[{"operation":"Table scan on orders","table_name":"orders","access_type":"table","actual_rows":1000000.0,"schema_name":"slowlab","actual_loops":1,"used_columns":["id","user_id","created_at"],"estimated_rows":997248.0,"actual_last_row_ms":75.07373700000001,"actual_first_row_ms":0.11529199999999999,"estimated_total_cost":100518.05}],"condition":"(cast(orders.created_at as date) = '2025-06-01')","operation":"Filter: (cast(orders.created_at as date) = '2025-06-01')","query_type":"select","access_type":"filter","actual_rows":2000.0,"actual_loops":1,"estimated_rows":997248.0,"actual_last_row_ms":108.882981,"actual_first_row_ms":0.129167,"estimated_total_cost":100518.05}
EOF
cat > "$TMP/w-func-lower-v2.json" <<'EOF'
{"query":"/* select#1 */ select `slowlab`.`users`.`id` AS `id` from `slowlab`.`users` where (lower(`slowlab`.`users`.`email`) = 'u12345@example.com')","inputs":[{"covering":true,"operation":"Covering index scan on users using idx_email","index_name":"idx_email","table_name":"users","access_type":"index","schema_name":"slowlab","used_columns":["id","email"],"estimated_rows":199358.0,"index_access_type":"index_scan","estimated_total_cost":20864.800000000003}],"condition":"(lower(users.email) = 'u12345@example.com')","operation":"Filter: (lower(users.email) = 'u12345@example.com')","query_type":"select","access_type":"filter","estimated_rows":199358.0,"estimated_total_cost":20864.800000000003}
EOF
cat > "$TMP/w-func-date-fix-v2an.json" <<'EOF'
{"query":"/* select#1 */ select `slowlab`.`orders`.`id` AS `id`,`slowlab`.`orders`.`user_id` AS `user_id` from `slowlab`.`orders` where ((`slowlab`.`orders`.`created_at` >= TIMESTAMP'2025-06-01 00:00:00') and (`slowlab`.`orders`.`created_at` < TIMESTAMP'2025-06-02 00:00:00'))","ranges":["('2025-06-01 00:00:00' <= created_at < '2025-06-02 00:00:00')"],"covering":false,"operation":"Index range scan on orders using idx_created over ('2025-06-01 00:00:00' <= created_at < '2025-06-02 00:00:00'), with index condition: ((orders.created_at >= TIMESTAMP'2025-06-01 00:00:00') and (orders.created_at < TIMESTAMP'2025-06-02 00:00:00'))","index_name":"idx_created","query_type":"select","table_name":"orders","access_type":"index","actual_rows":2000.0,"schema_name":"slowlab","actual_loops":1,"used_columns":["id","user_id","created_at"],"estimated_rows":2000.0,"index_access_type":"index_range_scan","actual_last_row_ms":2.2939649999999996,"actual_first_row_ms":0.243417,"estimated_total_cost":900.26,"pushed_index_condition":"((orders.created_at >= TIMESTAMP'2025-06-01 00:00:00') and (orders.created_at < TIMESTAMP'2025-06-02 00:00:00'))"}
EOF
cat > "$TMP/w-depsub-v1.json" <<'EOF'
{"query_block":{"select_id":1,"cost_info":{"query_cost":"1975.80"},"table":{"table_name":"u","access_type":"range","possible_keys":["PRIMARY"],"key":"PRIMARY","used_key_parts":["id"],"key_length":"4","rows_examined_per_scan":9818,"rows_produced_per_join":981,"filtered":"10.00","cost_info":{"read_cost":"1877.62","eval_cost":"98.18","prefix_cost":"1975.80","data_read_per_join":"667K"},"used_columns":["id","city"],"attached_condition":"((`slowlab`.`u`.`city` = 'sh') and (`slowlab`.`u`.`id` <= 5000))"},"select_list_subqueries":[{"dependent":true,"cacheable":false,"query_block":{"select_id":2,"cost_info":{"query_cost":"5054.05"},"table":{"table_name":"c","access_type":"ALL","rows_examined_per_scan":50138,"rows_produced_per_join":5013,"filtered":"10.00","cost_info":{"read_cost":"40.25","eval_cost":"501.38","prefix_cost":"5054.05","data_read_per_join":"470K"},"used_columns":["user_id"],"attached_condition":"(`slowlab`.`c`.`user_id` = `slowlab`.`u`.`id`)"}}}]}}
EOF
cat > "$TMP/w-depsub-v2an.json" <<'EOF'
{"query":"/* select#1 */ select `u`.`id` AS `id`,(/* select#2 */ select count(0) from `slowlab`.`coupons` `c` where (`c`.`user_id` = `u`.`id`)) AS `n` from `slowlab`.`users` `u` where ((`u`.`city` = 'sh') and (`u`.`id` <= 5000))","inputs":[{"alias":"u","ranges":["(id <= 5000)"],"covering":false,"operation":"Index range scan on u using PRIMARY over (id <= 5000)","index_name":"PRIMARY","table_name":"users","access_type":"index","actual_rows":5000.0,"schema_name":"slowlab","actual_loops":1,"used_columns":["id","city"],"estimated_rows":9818.0,"index_access_type":"index_range_scan","actual_last_row_ms":2.0769640000000003,"actual_first_row_ms":0.030417,"estimated_total_cost":1975.7998874254083}],"condition":"((u.city = 'sh') and (u.id <= 5000))","operation":"Filter: ((u.city = 'sh') and (u.id <= 5000))","query_type":"select","access_type":"filter","actual_rows":1000.0,"actual_loops":1,"estimated_rows":981.8000146299601,"actual_last_row_ms":3.0865839999999998,"actual_first_row_ms":0.033417,"estimated_total_cost":1975.7998874254083,"inputs_from_select_list":[{"inputs":[{"inputs":[{"alias":"c","operation":"Table scan on c","table_name":"coupons","access_type":"table","actual_rows":50000.0,"schema_name":"slowlab","actual_loops":1000,"used_columns":["user_id"],"estimated_rows":50138.0,"actual_last_row_ms":2.913707442,"actual_first_row_ms":0.115129822,"estimated_total_cost":541.6300448268653}],"condition":"(c.user_id = u.id)","operation":"Filter: (c.user_id = u.id)","access_type":"filter","actual_rows":0.258,"actual_loops":1000,"estimated_rows":5013.800448268652,"actual_last_row_ms":4.071886613,"actual_first_row_ms":3.51891871,"estimated_total_cost":541.6300448268653}],"heading":"Select #2 (subquery in projection; dependent)","subquery":true,"dependent":true,"functions":["count(0)"],"operation":"Aggregate: count(0)","access_type":"aggregate","actual_rows":1.0,"actual_loops":1000,"estimated_rows":1.0,"subquery_location":"projection","actual_last_row_ms":4.072612491,"actual_first_row_ms":4.072548054,"estimated_total_cost":1043.0100896537306}]}
EOF
cat > "$TMP/w-depsub-fix-v2an.json" <<'EOF'
{"query":"/* select#1 */ select `u`.`id` AS `id`,coalesce(`c`.`n`,0) AS `n` from `slowlab`.`users` `u` left join (/* select#2 */ select `slowlab`.`coupons`.`user_id` AS `user_id`,count(0) AS `n` from `slowlab`.`coupons` group by `slowlab`.`coupons`.`user_id`) `c` on((`c`.`user_id` = `u`.`id`)) where ((`u`.`city` = 'sh') and (`u`.`id` <= 5000))","inputs":[{"inputs":[{"alias":"u","ranges":["(id <= 5000)"],"covering":false,"operation":"Index range scan on u using PRIMARY over (id <= 5000)","index_name":"PRIMARY","table_name":"users","access_type":"index","actual_rows":5000.0,"schema_name":"slowlab","actual_loops":1,"used_columns":["id","city"],"estimated_rows":9818.0,"index_access_type":"index_range_scan","actual_last_row_ms":0.490051,"actual_first_row_ms":0.027667,"estimated_total_cost":1975.7998874254083}],"condition":"((u.city = 'sh') and (u.id <= 5000))","operation":"Filter: ((u.city = 'sh') and (u.id <= 5000))","access_type":"filter","actual_rows":1000.0,"actual_loops":1,"estimated_rows":981.8000146299601,"actual_last_row_ms":0.7074680000000001,"actual_first_row_ms":0.031459,"estimated_total_cost":1975.7998874254083},{"inputs":[{"inputs":[{"inputs":[{"inputs":[{"operation":"Table scan on coupons","table_name":"coupons","access_type":"table","actual_rows":50000.0,"schema_name":"slowlab","actual_loops":1,"used_columns":["id","user_id"],"estimated_rows":50138.0,"actual_last_row_ms":3.163801,"actual_first_row_ms":0.15379099999999998,"estimated_total_cost":5054.05}],"operation":"Aggregate using temporary table","access_type":"temp_table_aggregate","actual_rows":50000.0,"actual_loops":1,"actual_last_row_ms":10.444583,"actual_first_row_ms":10.444583}],"operation":"Table scan on <temporary>","table_name":"<temporary>","access_type":"table","actual_rows":50000.0,"actual_loops":1,"actual_last_row_ms":13.12273,"actual_first_row_ms":10.44525}],"operation":"Materialize","access_type":"materialize","actual_rows":50000.0,"actual_loops":1,"estimated_rows":0.0,"actual_last_row_ms":23.060667,"actual_first_row_ms":23.060667,"estimated_total_cost":0.0,"estimated_first_row_cost":0.0}],"covering":false,"operation":"Index lookup on c using <auto_key0> (user_id=u.id)","index_name":"<auto_key0>","table_name":"c","access_type":"index","actual_rows":0.258,"actual_loops":1000,"used_columns":["user_id","n"],"estimated_rows":10.001595850787952,"lookup_condition":"user_id=u.id","index_access_type":"index_lookup","actual_last_row_ms":0.023337381,"actual_first_row_ms":0.023318382,"estimated_total_cost":2.5014176626054985,"estimated_first_row_cost":0.2501018537365145}],"join_type":"left join","operation":"Nested loop left join","query_type":"select","access_type":"join","actual_rows":1000.0,"actual_loops":1,"estimated_rows":0.0,"join_algorithm":"nested_loop","actual_last_row_ms":24.128881,"actual_first_row_ms":23.098124000000002,"estimated_total_cost":4430.691625582048}
EOF
cat > "$TMP/w-or-scan-v1.json" <<'EOF'
{"query_block":{"select_id":1,"cost_info":{"query_cost":"100518.05"},"table":{"table_name":"orders","access_type":"ALL","possible_keys":["idx_user"],"rows_examined_per_scan":997248,"rows_produced_per_join":99729,"filtered":"10.00","cost_info":{"read_cost":"90545.12","eval_cost":"9972.93","prefix_cost":"100518.05","data_read_per_join":"13M"},"used_columns":["id","user_id","remark"],"attached_condition":"((`slowlab`.`orders`.`user_id` = 4242) or (`slowlab`.`orders`.`remark` = 'r5'))"}}}
EOF
cat > "$TMP/w-or-scan-v2an.json" <<'EOF'
{"query":"/* select#1 */ select `slowlab`.`orders`.`id` AS `id` from `slowlab`.`orders` where ((`slowlab`.`orders`.`user_id` = 4242) or (`slowlab`.`orders`.`remark` = 'r5'))","inputs":[{"operation":"Table scan on orders","table_name":"orders","access_type":"table","actual_rows":1000000.0,"schema_name":"slowlab","actual_loops":1,"used_columns":["id","user_id","remark"],"estimated_rows":997248.0,"actual_last_row_ms":84.045631,"actual_first_row_ms":0.047708,"estimated_total_cost":100518.05}],"condition":"((orders.user_id = 4242) or (orders.remark = 'r5'))","operation":"Filter: ((orders.user_id = 4242) or (orders.remark = 'r5'))","query_type":"select","access_type":"filter","actual_rows":1009.0,"actual_loops":1,"estimated_rows":99729.31154251099,"actual_last_row_ms":125.881256,"actual_first_row_ms":0.050915999999999996,"estimated_total_cost":100518.05}
EOF
cat > "$TMP/w-or-scan-fix-v1.json" <<'EOF'
{"query_block":{"select_id":1,"cost_info":{"query_cost":"506.57"},"table":{"table_name":"orders","access_type":"index_merge","possible_keys":["idx_user","idx_remark"],"key":"union(idx_user,idx_remark)","key_length":"4,83","rows_examined_per_scan":1009,"rows_produced_per_join":1009,"filtered":"100.00","cost_info":{"read_cost":"405.67","eval_cost":"100.90","prefix_cost":"506.57","data_read_per_join":"141K"},"used_columns":["id","user_id","remark"],"attached_condition":"((`slowlab`.`orders`.`user_id` = 4242) or (`slowlab`.`orders`.`remark` = 'r5'))"}}}
EOF
cat > "$TMP/w-or-sortunion-v2an.json" <<'EOF'
{"query":"/* select#1 */ select `slowlab`.`orders`.`id` AS `id`,`slowlab`.`orders`.`amount` AS `amount` from `slowlab`.`orders` where ((`slowlab`.`orders`.`user_id` < 3000) or (`slowlab`.`orders`.`created_at` < TIMESTAMP'2025-01-08 00:00:00'))","inputs":[{"inputs":[{"ranges":["(user_id < 3000)"],"covering":false,"operation":"Index range scan on orders using idx_user over (user_id < 3000)","index_name":"idx_user","table_name":"orders","access_type":"index","actual_rows":14995.0,"schema_name":"slowlab","actual_loops":1,"used_columns":["id","user_id","amount","created_at"],"estimated_rows":28424.0,"index_access_type":"index_range_scan","actual_last_row_ms":1.452337,"actual_first_row_ms":0.09929099999999999,"estimated_total_cost":2849.5924390243904},{"ranges":["(created_at < '2025-01-08 00:00:00')"],"covering":false,"operation":"Index range scan on orders using idx_created over (created_at < '2025-01-08 00:00:00')","index_name":"idx_created","table_name":"orders","access_type":"index","actual_rows":14000.0,"schema_name":"slowlab","actual_loops":1,"used_columns":["id","user_id","amount","created_at"],"estimated_rows":26978.0,"index_access_type":"index_range_scan","actual_last_row_ms":1.313589,"actual_first_row_ms":0.003166,"estimated_total_cost":2705.463128430297}],"operation":"Sort-deduplicate by row ID","access_type":"index_merge","actual_rows":28785.0,"actual_loops":1,"estimated_rows":55402.0,"actual_last_row_ms":23.234983,"actual_first_row_ms":6.6604589999999995,"estimated_total_cost":57608.12970216647}],"condition":"((orders.user_id < 3000) or (orders.created_at < TIMESTAMP'2025-01-08 00:00:00'))","operation":"Filter: ((orders.user_id < 3000) or (orders.created_at < TIMESTAMP'2025-01-08 00:00:00'))","query_type":"select","access_type":"filter","actual_rows":28785.0,"actual_loops":1,"estimated_rows":55402.0,"actual_last_row_ms":24.731907,"actual_first_row_ms":6.666875,"estimated_total_cost":57608.12970216647}
EOF
cat > "$TMP/w-like-v1.json" <<'EOF'
{"query_block":{"select_id":1,"cost_info":{"query_cost":"20864.80"},"table":{"table_name":"users","access_type":"index","key":"idx_name","used_key_parts":["name"],"key_length":"202","rows_examined_per_scan":199358,"rows_produced_per_join":22148,"filtered":"11.11","using_index":true,"cost_info":{"read_cost":"18649.93","eval_cost":"2214.87","prefix_cost":"20864.80","data_read_per_join":"14M"},"used_columns":["id","name"],"attached_condition":"(`slowlab`.`users`.`name` like '%12345')"}}}
EOF
cat > "$TMP/w-like-v2an.json" <<'EOF'
{"query":"/* select#1 */ select `slowlab`.`users`.`id` AS `id` from `slowlab`.`users` where (`slowlab`.`users`.`name` like '%12345')","inputs":[{"covering":true,"operation":"Covering index scan on users using idx_name","index_name":"idx_name","table_name":"users","access_type":"index","actual_rows":200000.0,"schema_name":"slowlab","actual_loops":1,"used_columns":["id","name"],"estimated_rows":199358.0,"index_access_type":"index_scan","actual_last_row_ms":20.194897,"actual_first_row_ms":0.1145,"estimated_total_cost":20864.8}],"condition":"(users.`name` like '%12345')","operation":"Filter: (users.`name` like '%12345')","query_type":"select","access_type":"filter","actual_rows":2.0,"actual_loops":1,"estimated_rows":22148.67442265153,"actual_last_row_ms":30.678415,"actual_first_row_ms":2.416916,"estimated_total_cost":20864.8}
EOF
cat > "$TMP/w-like-fix-v1.json" <<'EOF'
{"query_block":{"select_id":1,"cost_info":{"query_cost":"0.67"},"table":{"table_name":"users","access_type":"range","possible_keys":["idx_name_rev"],"key":"idx_name_rev","used_key_parts":["name_rev"],"key_length":"203","rows_examined_per_scan":2,"rows_produced_per_join":2,"filtered":"100.00","using_index":true,"cost_info":{"read_cost":"0.47","eval_cost":"0.20","prefix_cost":"0.67","data_read_per_join":"1K"},"used_columns":["id","name_rev"],"attached_condition":"(`slowlab`.`users`.`name_rev` like '54321%')"}}}
EOF
cat > "$TMP/w-offset-v1.json" <<'EOF'
{"query_block":{"select_id":1,"cost_info":{"query_cost":"100518.05"},"ordering_operation":{"using_filesort":true,"table":{"table_name":"orders","access_type":"ALL","rows_examined_per_scan":997248,"rows_produced_per_join":997248,"filtered":"100.00","cost_info":{"read_cost":"793.25","eval_cost":"99724.80","prefix_cost":"100518.05","data_read_per_join":"136M"},"used_columns":["id","user_id","amount","created_at"]}}}}
EOF
cat > "$TMP/w-offset-v2.json" <<'EOF'
{"limit":500020,"query":"/* select#1 */ select `slowlab`.`orders`.`id` AS `id`,`slowlab`.`orders`.`user_id` AS `user_id`,`slowlab`.`orders`.`amount` AS `amount` from `slowlab`.`orders` order by `slowlab`.`orders`.`created_at` limit 500000,20","inputs":[{"inputs":[{"operation":"Table scan on orders","table_name":"orders","access_type":"table","schema_name":"slowlab","used_columns":["id","user_id","amount","created_at"],"estimated_rows":997248.0,"estimated_total_cost":100518.05}],"operation":"Sort: orders.created_at, limit input to 500020 row(s) per chunk","access_type":"sort","sort_fields":["orders.created_at"],"estimated_rows":997248.0,"per_chunk_limit":500020,"estimated_total_cost":100518.05}],"operation":"Limit/Offset: 20/500000 row(s)","query_type":"select","access_type":"limit","limit_offset":500000,"estimated_rows":20.0,"estimated_total_cost":100518.05}
EOF
cat > "$TMP/w-offset-v2an.json" <<'EOF'
{"limit":500020,"query":"/* select#1 */ select `slowlab`.`orders`.`id` AS `id`,`slowlab`.`orders`.`user_id` AS `user_id`,`slowlab`.`orders`.`amount` AS `amount` from `slowlab`.`orders` order by `slowlab`.`orders`.`created_at` limit 500000,20","inputs":[{"inputs":[{"operation":"Table scan on orders","table_name":"orders","access_type":"table","actual_rows":1000000.0,"schema_name":"slowlab","actual_loops":1,"used_columns":["id","user_id","amount","created_at"],"estimated_rows":997248.0,"actual_last_row_ms":79.189821,"actual_first_row_ms":0.105874,"estimated_total_cost":100518.05}],"operation":"Sort: orders.created_at, limit input to 500020 row(s) per chunk","access_type":"sort","actual_rows":500020.0,"sort_fields":["orders.created_at"],"actual_loops":1,"estimated_rows":997248.0,"per_chunk_limit":500020,"actual_last_row_ms":193.71733899999998,"actual_first_row_ms":179.27212500000002,"estimated_total_cost":100518.05}],"operation":"Limit/Offset: 20/500000 row(s)","query_type":"select","access_type":"limit","actual_rows":20.0,"actual_loops":1,"limit_offset":500000,"estimated_rows":20.0,"actual_last_row_ms":202.433044,"actual_first_row_ms":202.432042,"estimated_total_cost":100518.05}
EOF
cat > "$TMP/w-offset-fix-v2an.json" <<'EOF'
{"limit":20,"query":"/* select#1 */ select `slowlab`.`orders`.`id` AS `id`,`slowlab`.`orders`.`user_id` AS `user_id`,`slowlab`.`orders`.`amount` AS `amount` from `slowlab`.`orders` where ((`slowlab`.`orders`.`created_at` >= TIMESTAMP'2025-09-07 23:59:09') and ((`slowlab`.`orders`.`created_at` > TIMESTAMP'2025-09-07 23:59:09') or (`slowlab`.`orders`.`id` > 604749))) order by `slowlab`.`orders`.`created_at`,`slowlab`.`orders`.`id` limit 20","inputs":[{"ranges":["('2025-09-07 23:59:09' <= created_at)"],"covering":false,"operation":"Index range scan on orders using idx_created over ('2025-09-07 23:59:09' <= created_at), with index condition: ((orders.created_at >= TIMESTAMP'2025-09-07 23:59:09') and ((orders.created_at > TIMESTAMP'2025-09-07 23:59:09') or (orders.id > 604749)))","index_name":"idx_created","table_name":"orders","access_type":"index","actual_rows":20.0,"schema_name":"slowlab","actual_loops":1,"used_columns":["id","user_id","amount","created_at"],"estimated_rows":498624.0,"index_access_type":"index_range_scan","actual_last_row_ms":2.351668,"actual_first_row_ms":2.349958,"estimated_total_cost":100518.05,"pushed_index_condition":"((orders.created_at >= TIMESTAMP'2025-09-07 23:59:09') and ((orders.created_at > TIMESTAMP'2025-09-07 23:59:09') or (orders.id > 604749)))"}],"operation":"Limit: 20 row(s)","query_type":"select","access_type":"limit","actual_rows":20.0,"actual_loops":1,"limit_offset":0,"estimated_rows":20.0,"actual_last_row_ms":2.353459,"actual_first_row_ms":2.3507919999999998,"estimated_total_cost":100518.05}
EOF
cat > "$TMP/pg-w-nl-seqscan.json" <<'EOF'
[{"Plan":{"Node Type":"Nested Loop","Parallel Aware":false,"Async Capable":false,"Join Type":"Inner","Startup Cost":0.42,"Total Cost":4042.07,"Plan Rows":1,"Plan Width":10,"Inner Unique":false,"Join Filter":"((c.user_id = u.id) OR ((c.code)::text = (u.email)::text))","Plans":[{"Node Type":"Index Scan","Parent Relationship":"Outer","Parallel Aware":false,"Async Capable":false,"Scan Direction":"Forward","Index Name":"users_pkey","Relation Name":"users","Alias":"u","Startup Cost":0.42,"Total Cost":2521.07,"Plan Rows":1,"Plan Width":23,"Index Cond":"(id <= 50000)","Filter":"(((city)::text = 'sh'::text) AND ((id % 5) = 0) AND ((id % 7) = 0))"},{"Node Type":"Seq Scan","Parent Relationship":"Inner","Parallel Aware":false,"Async Capable":false,"Relation Name":"coupons","Alias":"c","Startup Cost":0.00,"Total Cost":771.00,"Plan Rows":50000,"Plan Width":10}]}}]
EOF
cat > "$TMP/pg-w-nl-seqscan-an.json" <<'EOF'
[{"Plan":{"Node Type":"Nested Loop","Parallel Aware":false,"Async Capable":false,"Join Type":"Inner","Startup Cost":0.42,"Total Cost":4042.07,"Plan Rows":1,"Plan Width":10,"Actual Startup Time":17.622,"Actual Total Time":3382.795,"Actual Rows":368,"Actual Loops":1,"Inner Unique":false,"Join Filter":"((c.user_id = u.id) OR ((c.code)::text = (u.email)::text))","Rows Removed by Join Filter":71399632,"Plans":[{"Node Type":"Index Scan","Parent Relationship":"Outer","Parallel Aware":false,"Async Capable":false,"Scan Direction":"Forward","Index Name":"users_pkey","Relation Name":"users","Alias":"u","Startup Cost":0.42,"Total Cost":2521.07,"Plan Rows":1,"Plan Width":23,"Actual Startup Time":0.013,"Actual Total Time":5.927,"Actual Rows":1428,"Actual Loops":1,"Index Cond":"(id <= 50000)","Rows Removed by Index Recheck":0,"Filter":"(((city)::text = 'sh'::text) AND ((id % 5) = 0) AND ((id % 7) = 0))","Rows Removed by Filter":48572},{"Node Type":"Seq Scan","Parent Relationship":"Inner","Parallel Aware":false,"Async Capable":false,"Relation Name":"coupons","Alias":"c","Startup Cost":0.00,"Total Cost":771.00,"Plan Rows":50000,"Plan Width":10,"Actual Startup Time":0.000,"Actual Total Time":1.075,"Actual Rows":50000,"Actual Loops":1428}]},"Planning Time":0.280,"Triggers":[],"Execution Time":3382.831}]
EOF
cat > "$TMP/pg-w-nl-seqscan-fix-an.json" <<'EOF'
[{"Plan":{"Node Type":"Unique","Parallel Aware":false,"Async Capable":false,"Startup Cost":6902.94,"Total Cost":6902.96,"Plan Rows":2,"Plan Width":62,"Actual Startup Time":11.938,"Actual Total Time":11.965,"Actual Rows":368,"Actual Loops":1,"Plans":[{"Node Type":"Sort","Parent Relationship":"Outer","Parallel Aware":false,"Async Capable":false,"Startup Cost":6902.94,"Total Cost":6902.95,"Plan Rows":2,"Plan Width":62,"Actual Startup Time":11.938,"Actual Total Time":11.946,"Actual Rows":368,"Actual Loops":1,"Sort Key":["u.id","c.code"],"Sort Method":"quicksort","Sort Space Used":36,"Sort Space Type":"Memory","Plans":[{"Node Type":"Append","Parent Relationship":"Outer","Parallel Aware":false,"Async Capable":false,"Startup Cost":2521.08,"Total Cost":6902.93,"Plan Rows":2,"Plan Width":62,"Actual Startup Time":3.513,"Actual Total Time":11.902,"Actual Rows":368,"Actual Loops":1,"Subplans Removed":0,"Plans":[{"Node Type":"Hash Join","Parent Relationship":"Member","Parallel Aware":false,"Async Capable":false,"Join Type":"Inner","Startup Cost":2521.08,"Total Cost":3423.33,"Plan Rows":1,"Plan Width":10,"Actual Startup Time":3.513,"Actual Total Time":6.159,"Actual Rows":368,"Actual Loops":1,"Inner Unique":true,"Hash Cond":"(c.user_id = u.id)","Plans":[{"Node Type":"Seq Scan","Parent Relationship":"Outer","Parallel Aware":false,"Async Capable":false,"Relation Name":"coupons","Alias":"c","Startup Cost":0.00,"Total Cost":771.00,"Plan Rows":50000,"Plan Width":10,"Actual Startup Time":0.004,"Actual Total Time":1.218,"Actual Rows":50000,"Actual Loops":1},{"Node Type":"Hash","Parent Relationship":"Inner","Parallel Aware":false,"Async Capable":false,"Startup Cost":2521.07,"Total Cost":2521.07,"Plan Rows":1,"Plan Width":4,"Actual Startup Time":3.502,"Actual Total Time":3.503,"Actual Rows":1428,"Actual Loops":1,"Hash Buckets":2048,"Original Hash Buckets":1024,"Hash Batches":1,"Original Hash Batches":1,"Peak Memory Usage":67,"Plans":[{"Node Type":"Index Scan","Parent Relationship":"Outer","Parallel Aware":false,"Async Capable":false,"Scan Direction":"Forward","Index Name":"users_pkey","Relation Name":"users","Alias":"u","Startup Cost":0.42,"Total Cost":2521.07,"Plan Rows":1,"Plan Width":4,"Actual Startup Time":0.010,"Actual Total Time":3.443,"Actual Rows":1428,"Actual Loops":1,"Index Cond":"(id <= 50000)","Rows Removed by Index Recheck":0,"Filter":"(((city)::text = 'sh'::text) AND ((id % 5) = 0) AND ((id % 7) = 0))","Rows Removed by Filter":48572}]}]},{"Node Type":"Hash Join","Parent Relationship":"Member","Parallel Aware":false,"Async Capable":false,"Join Type":"Inner","Startup Cost":2521.08,"Total Cost":3479.59,"Plan Rows":1,"Plan Width":10,"Actual Startup Time":5.730,"Actual Total Time":5.730,"Actual Rows":0,"Actual Loops":1,"Inner Unique":false,"Hash Cond":"((c_1.code)::text = (u_1.email)::text)","Plans":[{"Node Type":"Seq Scan","Parent Relationship":"Outer","Parallel Aware":false,"Async Capable":false,"Relation Name":"coupons","Alias":"c_1","Startup Cost":0.00,"Total Cost":771.00,"Plan Rows":50000,"Plan Width":6,"Actual Startup Time":0.004,"Actual Total Time":1.047,"Actual Rows":50000,"Actual Loops":1},{"Node Type":"Hash","Parent Relationship":"Inner","Parallel Aware":false,"Async Capable":false,"Startup Cost":2521.07,"Total Cost":2521.07,"Plan Rows":1,"Plan Width":23,"Actual Startup Time":3.047,"Actual Total Time":3.047,"Actual Rows":1428,"Actual Loops":1,"Hash Buckets":2048,"Original Hash Buckets":1024,"Hash Batches":1,"Original Hash Batches":1,"Peak Memory Usage":93,"Plans":[{"Node Type":"Index Scan","Parent Relationship":"Outer","Parallel Aware":false,"Async Capable":false,"Scan Direction":"Forward","Index Name":"users_pkey","Relation Name":"users","Alias":"u_1","Startup Cost":0.42,"Total Cost":2521.07,"Plan Rows":1,"Plan Width":23,"Actual Startup Time":0.010,"Actual Total Time":2.967,"Actual Rows":1428,"Actual Loops":1,"Index Cond":"(id <= 50000)","Rows Removed by Index Recheck":0,"Filter":"(((city)::text = 'sh'::text) AND ((id % 5) = 0) AND ((id % 7) = 0))","Rows Removed by Filter":48572}]}]}]}]}]},"Planning Time":0.425,"Triggers":[],"Execution Time":11.996}]
EOF
cat > "$TMP/pg-w-nl-mat-an.json" <<'EOF'
[{"Plan":{"Node Type":"Nested Loop","Parallel Aware":false,"Async Capable":false,"Join Type":"Inner","Startup Cost":0.42,"Total Cost":1781484.12,"Plan Rows":1017,"Plan Width":10,"Actual Startup Time":0.022,"Actual Total Time":4220.902,"Actual Rows":515,"Actual Loops":1,"Inner Unique":false,"Join Filter":"((c.user_id = u.id) OR ((c.code)::text = (u.email)::text))","Rows Removed by Join Filter":99999485,"Plans":[{"Node Type":"Seq Scan","Parent Relationship":"Outer","Parallel Aware":false,"Async Capable":false,"Relation Name":"coupons","Alias":"c","Startup Cost":0.00,"Total Cost":771.00,"Plan Rows":50000,"Plan Width":10,"Actual Startup Time":0.003,"Actual Total Time":2.596,"Actual Rows":50000,"Actual Loops":1},{"Node Type":"Materialize","Parent Relationship":"Inner","Parallel Aware":false,"Async Capable":false,"Startup Cost":0.42,"Total Cost":93.21,"Plan Rows":2035,"Plan Width":23,"Actual Startup Time":0.000,"Actual Total Time":0.036,"Actual Rows":2000,"Actual Loops":50000,"Plans":[{"Node Type":"Index Scan","Parent Relationship":"Outer","Parallel Aware":false,"Async Capable":false,"Scan Direction":"Forward","Index Name":"users_pkey","Relation Name":"users","Alias":"u","Startup Cost":0.42,"Total Cost":83.03,"Plan Rows":2035,"Plan Width":23,"Actual Startup Time":0.010,"Actual Total Time":0.141,"Actual Rows":2000,"Actual Loops":1,"Index Cond":"(id <= 2000)","Rows Removed by Index Recheck":0}]}]},"Planning Time":0.274,"Triggers":[],"Execution Time":4220.939}]
EOF
cat > "$TMP/pg-w-fanout.json" <<'EOF'
[{"Plan":{"Node Type":"Aggregate","Strategy":"Hashed","Partial Mode":"Finalize","Parallel Aware":false,"Async Capable":false,"Startup Cost":40433.96,"Total Cost":40611.16,"Plan Rows":14176,"Plan Width":44,"Group Key":["o.id"],"Planned Partitions":0,"Plans":[{"Node Type":"Gather","Parent Relationship":"Outer","Parallel Aware":false,"Async Capable":false,"Startup Cost":37138.04,"Total Cost":40150.44,"Plan Rows":28352,"Plan Width":44,"Workers Planned":2,"Single Copy":false,"Plans":[{"Node Type":"Aggregate","Strategy":"Hashed","Partial Mode":"Partial","Parent Relationship":"Outer","Parallel Aware":false,"Async Capable":false,"Startup Cost":36138.04,"Total Cost":36315.24,"Plan Rows":14176,"Plan Width":44,"Group Key":["o.id"],"Planned Partitions":0,"Plans":[{"Node Type":"Nested Loop","Parent Relationship":"Outer","Parallel Aware":false,"Async Capable":false,"Join Type":"Inner","Startup Cost":7857.84,"Total Cost":35857.22,"Plan Rows":37442,"Plan Width":13,"Inner Unique":false,"Join Filter":"(o.id = i.order_id)","Plans":[{"Node Type":"Hash Join","Parent Relationship":"Outer","Parallel Aware":true,"Async Capable":false,"Join Type":"Inner","Startup Cost":7857.41,"Total Cost":29189.25,"Plan Rows":11813,"Plan Width":13,"Inner Unique":true,"Hash Cond":"(p.order_id = o.id)","Plans":[{"Node Type":"Seq Scan","Parent Relationship":"Outer","Parallel Aware":true,"Async Capable":false,"Relation Name":"payments","Alias":"p","Startup Cost":0.00,"Total Cost":19144.33,"Plan Rows":833333,"Plan Width":9},{"Node Type":"Hash","Parent Relationship":"Inner","Parallel Aware":true,"Async Capable":false,"Startup Cost":7783.57,"Total Cost":7783.57,"Plan Rows":5907,"Plan Width":4,"Plans":[{"Node Type":"Bitmap Heap Scan","Parent Relationship":"Outer","Parallel Aware":true,"Async Capable":false,"Relation Name":"orders","Alias":"o","Startup Cost":277.73,"Total Cost":7783.57,"Plan Rows":5907,"Plan Width":4,"Recheck Cond":"((created_at >= '2025-06-01 00:00:00'::timestamp without time zone) AND (created_at < '2025-06-08 00:00:00'::timestamp without time zone))","Plans":[{"Node Type":"Bitmap Index Scan","Parent Relationship":"Outer","Parallel Aware":false,"Async Capable":false,"Index Name":"idx_orders_created","Startup Cost":0.00,"Total Cost":274.19,"Plan Rows":14176,"Plan Width":0,"Index Cond":"((created_at >= '2025-06-01 00:00:00'::timestamp without time zone) AND (created_at < '2025-06-08 00:00:00'::timestamp without time zone))"}]}]}]},{"Node Type":"Index Scan","Parent Relationship":"Inner","Parallel Aware":false,"Async Capable":false,"Scan Direction":"Forward","Index Name":"idx_items_order","Relation Name":"order_items","Alias":"i","Startup Cost":0.43,"Total Cost":0.53,"Plan Rows":3,"Plan Width":8,"Index Cond":"(order_id = p.order_id)"}]}]}]}]}}]
EOF
cat > "$TMP/pg-w-fanout-an.json" <<'EOF'
[{"Plan":{"Node Type":"Aggregate","Strategy":"Hashed","Partial Mode":"Finalize","Parallel Aware":false,"Async Capable":false,"Startup Cost":40433.96,"Total Cost":40611.16,"Plan Rows":14176,"Plan Width":44,"Actual Startup Time":132.244,"Actual Total Time":133.896,"Actual Rows":14000,"Actual Loops":1,"Group Key":["o.id"],"Planned Partitions":0,"HashAgg Batches":1,"Peak Memory Usage":6161,"Disk Usage":0,"Plans":[{"Node Type":"Gather","Parent Relationship":"Outer","Parallel Aware":false,"Async Capable":false,"Startup Cost":37138.04,"Total Cost":40150.44,"Plan Rows":28352,"Plan Width":44,"Actual Startup Time":128.452,"Actual Total Time":129.696,"Actual Rows":14001,"Actual Loops":1,"Workers Planned":2,"Workers Launched":2,"Single Copy":false,"Plans":[{"Node Type":"Aggregate","Strategy":"Hashed","Partial Mode":"Partial","Parent Relationship":"Outer","Parallel Aware":false,"Async Capable":false,"Startup Cost":36138.04,"Total Cost":36315.24,"Plan Rows":14176,"Plan Width":44,"Actual Startup Time":127.001,"Actual Total Time":127.863,"Actual Rows":4667,"Actual Loops":3,"Group Key":["o.id"],"Planned Partitions":0,"HashAgg Batches":1,"Peak Memory Usage":2193,"Disk Usage":0,"Workers":[{"Worker Number":0,"HashAgg Batches":1,"Peak Memory Usage":2193,"Disk Usage":0},{"Worker Number":1,"HashAgg Batches":1,"Peak Memory Usage":2193,"Disk Usage":0}],"Plans":[{"Node Type":"Nested Loop","Parent Relationship":"Outer","Parallel Aware":false,"Async Capable":false,"Join Type":"Inner","Startup Cost":7857.84,"Total Cost":35857.22,"Plan Rows":37442,"Plan Width":13,"Actual Startup Time":1.788,"Actual Total Time":123.980,"Actual Rows":28000,"Actual Loops":3,"Inner Unique":false,"Join Filter":"(o.id = i.order_id)","Rows Removed by Join Filter":0,"Workers":[],"Plans":[{"Node Type":"Hash Join","Parent Relationship":"Outer","Parallel Aware":true,"Async Capable":false,"Join Type":"Inner","Startup Cost":7857.41,"Total Cost":29189.25,"Plan Rows":11813,"Plan Width":13,"Actual Startup Time":1.781,"Actual Total Time":114.432,"Actual Rows":9333,"Actual Loops":3,"Inner Unique":true,"Hash Cond":"(p.order_id = o.id)","Workers":[],"Plans":[{"Node Type":"Seq Scan","Parent Relationship":"Outer","Parallel Aware":true,"Async Capable":false,"Relation Name":"payments","Alias":"p","Startup Cost":0.00,"Total Cost":19144.33,"Plan Rows":833333,"Plan Width":9,"Actual Startup Time":0.347,"Actual Total Time":88.427,"Actual Rows":666667,"Actual Loops":3,"Workers":[]},{"Node Type":"Hash","Parent Relationship":"Inner","Parallel Aware":true,"Async Capable":false,"Startup Cost":7783.57,"Total Cost":7783.57,"Plan Rows":5907,"Plan Width":4,"Actual Startup Time":1.244,"Actual Total Time":1.244,"Actual Rows":4667,"Actual Loops":3,"Hash Buckets":16384,"Original Hash Buckets":16384,"Hash Batches":1,"Original Hash Batches":1,"Peak Memory Usage":736,"Workers":[],"Plans":[{"Node Type":"Bitmap Heap Scan","Parent Relationship":"Outer","Parallel Aware":true,"Async Capable":false,"Relation Name":"orders","Alias":"o","Startup Cost":277.73,"Total Cost":7783.57,"Plan Rows":5907,"Plan Width":4,"Actual Startup Time":0.174,"Actual Total Time":1.048,"Actual Rows":4667,"Actual Loops":3,"Recheck Cond":"((created_at >= '2025-06-01 00:00:00'::timestamp without time zone) AND (created_at < '2025-06-08 00:00:00'::timestamp without time zone))","Rows Removed by Index Recheck":0,"Exact Heap Blocks":1505,"Lossy Heap Blocks":0,"Workers":[],"Plans":[{"Node Type":"Bitmap Index Scan","Parent Relationship":"Outer","Parallel Aware":false,"Async Capable":false,"Index Name":"idx_orders_created","Startup Cost":0.00,"Total Cost":274.19,"Plan Rows":14176,"Plan Width":0,"Actual Startup Time":0.334,"Actual Total Time":0.335,"Actual Rows":14000,"Actual Loops":1,"Index Cond":"((created_at >= '2025-06-01 00:00:00'::timestamp without time zone) AND (created_at < '2025-06-08 00:00:00'::timestamp without time zone))","Workers":[]}]}]}]},{"Node Type":"Index Scan","Parent Relationship":"Inner","Parallel Aware":false,"Async Capable":false,"Scan Direction":"Forward","Index Name":"idx_items_order","Relation Name":"order_items","Alias":"i","Startup Cost":0.43,"Total Cost":0.53,"Plan Rows":3,"Plan Width":8,"Actual Startup Time":0.001,"Actual Total Time":0.001,"Actual Rows":3,"Actual Loops":28000,"Index Cond":"(order_id = p.order_id)","Rows Removed by Index Recheck":0,"Workers":[]}]}]}]}]},"Planning Time":0.541,"Triggers":[],"Execution Time":134.222}]
EOF
cat > "$TMP/pg-w-chain-an.json" <<'EOF'
[{"Plan":{"Node Type":"Aggregate","Strategy":"Hashed","Partial Mode":"Finalize","Parallel Aware":false,"Async Capable":false,"Startup Cost":16480.22,"Total Cost":16500.57,"Plan Rows":2035,"Plan Width":12,"Actual Startup Time":138.888,"Actual Total Time":140.213,"Actual Rows":2000,"Actual Loops":1,"Group Key":["u.id"],"Planned Partitions":0,"HashAgg Batches":1,"Peak Memory Usage":241,"Disk Usage":0,"Plans":[{"Node Type":"Gather","Parent Relationship":"Outer","Parallel Aware":false,"Async Capable":false,"Startup Cost":16032.52,"Total Cost":16459.87,"Plan Rows":4070,"Plan Width":12,"Actual Startup Time":138.332,"Actual Total Time":139.815,"Actual Rows":5182,"Actual Loops":1,"Workers Planned":2,"Workers Launched":2,"Single Copy":false,"Plans":[{"Node Type":"Aggregate","Strategy":"Hashed","Partial Mode":"Partial","Parent Relationship":"Outer","Parallel Aware":false,"Async Capable":false,"Startup Cost":15032.52,"Total Cost":15052.87,"Plan Rows":2035,"Plan Width":12,"Actual Startup Time":137.060,"Actual Total Time":137.151,"Actual Rows":1727,"Actual Loops":3,"Group Key":["u.id"],"Planned Partitions":0,"HashAgg Batches":1,"Peak Memory Usage":241,"Disk Usage":0,"Workers":[{"Worker Number":0,"HashAgg Batches":1,"Peak Memory Usage":241,"Disk Usage":0},{"Worker Number":1,"HashAgg Batches":1,"Peak Memory Usage":241,"Disk Usage":0}],"Plans":[{"Node Type":"Nested Loop","Parent Relationship":"Outer","Parallel Aware":false,"Async Capable":false,"Join Type":"Inner","Startup Cost":85.90,"Total Cost":14969.06,"Plan Rows":12692,"Plan Width":4,"Actual Startup Time":0.270,"Actual Total Time":135.974,"Actual Rows":10000,"Actual Loops":3,"Inner Unique":false,"Workers":[],"Plans":[{"Node Type":"Hash Join","Parent Relationship":"Outer","Parallel Aware":false,"Async Capable":false,"Join Type":"Inner","Startup Cost":85.47,"Total Cost":12698.91,"Plan Rows":4231,"Plan Width":8,"Actual Startup Time":0.241,"Actual Total Time":77.402,"Actual Rows":3333,"Actual Loops":3,"Inner Unique":true,"Hash Cond":"(o.user_id = u.id)","Workers":[],"Plans":[{"Node Type":"Seq Scan","Parent Relationship":"Outer","Parallel Aware":true,"Async Capable":false,"Relation Name":"orders","Alias":"o","Startup Cost":0.00,"Total Cost":11519.67,"Plan Rows":416667,"Plan Width":8,"Actual Startup Time":0.082,"Actual Total Time":63.543,"Actual Rows":333333,"Actual Loops":3,"Workers":[]},{"Node Type":"Hash","Parent Relationship":"Inner","Parallel Aware":false,"Async Capable":false,"Startup Cost":60.03,"Total Cost":60.03,"Plan Rows":2035,"Plan Width":4,"Actual Startup Time":0.148,"Actual Total Time":0.149,"Actual Rows":2000,"Actual Loops":3,"Hash Buckets":2048,"Original Hash Buckets":2048,"Hash Batches":1,"Original Hash Batches":1,"Peak Memory Usage":87,"Workers":[],"Plans":[{"Node Type":"Index Only Scan","Parent Relationship":"Outer","Parallel Aware":false,"Async Capable":false,"Scan Direction":"Forward","Index Name":"users_pkey","Relation Name":"users","Alias":"u","Startup Cost":0.42,"Total Cost":60.03,"Plan Rows":2035,"Plan Width":4,"Actual Startup Time":0.018,"Actual Total Time":0.081,"Actual Rows":2000,"Actual Loops":3,"Index Cond":"(id <= 2000)","Rows Removed by Index Recheck":0,"Heap Fetches":0,"Workers":[]}]}]},{"Node Type":"Index Only Scan","Parent Relationship":"Inner","Parallel Aware":false,"Async Capable":false,"Scan Direction":"Forward","Index Name":"idx_items_order","Relation Name":"order_items","Alias":"i","Startup Cost":0.43,"Total Cost":0.51,"Plan Rows":3,"Plan Width":4,"Actual Startup Time":0.017,"Actual Total Time":0.017,"Actual Rows":3,"Actual Loops":10000,"Index Cond":"(order_id = o.id)","Rows Removed by Index Recheck":0,"Heap Fetches":0,"Workers":[]}]}]}]}]},"Planning Time":0.461,"Triggers":[],"Execution Time":140.289}]
EOF
cat > "$TMP/pg-w-many2one-an.json" <<'EOF'
[{"Plan":{"Node Type":"Aggregate","Strategy":"Sorted","Partial Mode":"Finalize","Parallel Aware":false,"Async Capable":false,"Startup Cost":12588.34,"Total Cost":12589.03,"Plan Rows":5,"Plan Width":43,"Actual Startup Time":10.091,"Actual Total Time":10.820,"Actual Rows":5,"Actual Loops":1,"Group Key":["u.city"],"Plans":[{"Node Type":"Gather Merge","Parent Relationship":"Outer","Parallel Aware":false,"Async Capable":false,"Startup Cost":12588.34,"Total Cost":12588.92,"Plan Rows":5,"Plan Width":43,"Actual Startup Time":10.086,"Actual Total Time":10.813,"Actual Rows":10,"Actual Loops":1,"Workers Planned":1,"Workers Launched":1,"Plans":[{"Node Type":"Sort","Parent Relationship":"Outer","Parallel Aware":false,"Async Capable":false,"Startup Cost":11588.33,"Total Cost":11588.34,"Plan Rows":5,"Plan Width":43,"Actual Startup Time":9.142,"Actual Total Time":9.143,"Actual Rows":5,"Actual Loops":2,"Sort Key":["u.city"],"Sort Method":"quicksort","Sort Space Used":25,"Sort Space Type":"Memory","Workers":[{"Worker Number":0,"Sort Method":"quicksort","Sort Space Used":25,"Sort Space Type":"Memory"}],"Plans":[{"Node Type":"Aggregate","Strategy":"Hashed","Partial Mode":"Partial","Parent Relationship":"Outer","Parallel Aware":false,"Async Capable":false,"Startup Cost":11588.21,"Total Cost":11588.27,"Plan Rows":5,"Plan Width":43,"Actual Startup Time":9.132,"Actual Total Time":9.133,"Actual Rows":5,"Actual Loops":2,"Group Key":["u.city"],"Planned Partitions":0,"HashAgg Batches":1,"Peak Memory Usage":24,"Disk Usage":0,"Workers":[{"Worker Number":0,"HashAgg Batches":1,"Peak Memory Usage":24,"Disk Usage":0}],"Plans":[{"Node Type":"Hash Join","Parent Relationship":"Outer","Parallel Aware":true,"Async Capable":false,"Join Type":"Inner","Startup Cost":7857.41,"Total Cost":11525.80,"Plan Rows":8322,"Plan Width":9,"Actual Startup Time":1.959,"Actual Total Time":8.635,"Actual Rows":7000,"Actual Loops":2,"Inner Unique":false,"Hash Cond":"(u.id = o.user_id)","Workers":[],"Plans":[{"Node Type":"Seq Scan","Parent Relationship":"Outer","Parallel Aware":true,"Async Capable":false,"Relation Name":"users","Alias":"u","Startup Cost":0.00,"Total Cost":3045.47,"Plan Rows":117647,"Plan Width":7,"Actual Startup Time":0.002,"Actual Total Time":2.781,"Actual Rows":100000,"Actual Loops":2,"Workers":[]},{"Node Type":"Hash","Parent Relationship":"Inner","Parallel Aware":true,"Async Capable":false,"Startup Cost":7783.57,"Total Cost":7783.57,"Plan Rows":5907,"Plan Width":10,"Actual Startup Time":1.932,"Actual Total Time":1.932,"Actual Rows":7000,"Actual Loops":2,"Hash Buckets":16384,"Original Hash Buckets":16384,"Hash Batches":1,"Original Hash Batches":1,"Peak Memory Usage":832,"Workers":[],"Plans":[{"Node Type":"Bitmap Heap Scan","Parent Relationship":"Outer","Parallel Aware":true,"Async Capable":false,"Relation Name":"orders","Alias":"o","Startup Cost":277.73,"Total Cost":7783.57,"Plan Rows":5907,"Plan Width":10,"Actual Startup Time":0.239,"Actual Total Time":1.585,"Actual Rows":7000,"Actual Loops":2,"Recheck Cond":"((created_at >= '2025-06-01 00:00:00'::timestamp without time zone) AND (created_at < '2025-06-08 00:00:00'::timestamp without time zone))","Rows Removed by Index Recheck":0,"Exact Heap Blocks":1477,"Lossy Heap Blocks":0,"Workers":[],"Plans":[{"Node Type":"Bitmap Index Scan","Parent Relationship":"Outer","Parallel Aware":false,"Async Capable":false,"Index Name":"idx_orders_created","Startup Cost":0.00,"Total Cost":274.19,"Plan Rows":14176,"Plan Width":0,"Actual Startup Time":0.324,"Actual Total Time":0.324,"Actual Rows":14000,"Actual Loops":1,"Index Cond":"((created_at >= '2025-06-01 00:00:00'::timestamp without time zone) AND (created_at < '2025-06-08 00:00:00'::timestamp without time zone))","Workers":[]}]}]}]}]}]}]}]},"Planning Time":0.420,"Triggers":[],"Execution Time":10.851}]
EOF
cat > "$TMP/pg-w-fanout-fix-an.json" <<'EOF'
[{"Plan":{"Node Type":"Nested Loop","Parallel Aware":false,"Async Capable":false,"Join Type":"Inner","Startup Cost":294.69,"Total Cost":248899.61,"Plan Rows":14176,"Plan Width":44,"Actual Startup Time":0.463,"Actual Total Time":32.171,"Actual Rows":14000,"Actual Loops":1,"Inner Unique":false,"Plans":[{"Node Type":"Nested Loop","Parent Relationship":"Outer","Parallel Aware":false,"Async Capable":false,"Join Type":"Inner","Startup Cost":286.22,"Total Cost":128545.37,"Plan Rows":14176,"Plan Width":12,"Actual Startup Time":0.454,"Actual Total Time":17.138,"Actual Rows":14000,"Actual Loops":1,"Inner Unique":false,"Plans":[{"Node Type":"Bitmap Heap Scan","Parent Relationship":"Outer","Parallel Aware":false,"Async Capable":false,"Relation Name":"orders","Alias":"o","Startup Cost":277.73,"Total Cost":7907.61,"Plan Rows":14176,"Plan Width":4,"Actual Startup Time":0.444,"Actual Total Time":2.463,"Actual Rows":14000,"Actual Loops":1,"Recheck Cond":"((created_at >= '2025-06-01 00:00:00'::timestamp without time zone) AND (created_at < '2025-06-08 00:00:00'::timestamp without time zone))","Rows Removed by Index Recheck":0,"Exact Heap Blocks":2118,"Lossy Heap Blocks":0,"Plans":[{"Node Type":"Bitmap Index Scan","Parent Relationship":"Outer","Parallel Aware":false,"Async Capable":false,"Index Name":"idx_orders_created","Startup Cost":0.00,"Total Cost":274.19,"Plan Rows":14176,"Plan Width":0,"Actual Startup Time":0.319,"Actual Total Time":0.319,"Actual Rows":14000,"Actual Loops":1,"Index Cond":"((created_at >= '2025-06-01 00:00:00'::timestamp without time zone) AND (created_at < '2025-06-08 00:00:00'::timestamp without time zone))"}]},{"Node Type":"Aggregate","Strategy":"Plain","Partial Mode":"Simple","Parent Relationship":"Inner","Parallel Aware":false,"Async Capable":false,"Startup Cost":8.49,"Total Cost":8.50,"Plan Rows":1,"Plan Width":8,"Actual Startup Time":0.001,"Actual Total Time":0.001,"Actual Rows":1,"Actual Loops":14000,"Plans":[{"Node Type":"Index Scan","Parent Relationship":"Outer","Parallel Aware":false,"Async Capable":false,"Scan Direction":"Forward","Index Name":"idx_items_order","Relation Name":"order_items","Alias":"order_items","Startup Cost":0.43,"Total Cost":8.48,"Plan Rows":3,"Plan Width":4,"Actual Startup Time":0.001,"Actual Total Time":0.001,"Actual Rows":3,"Actual Loops":14000,"Index Cond":"(order_id = o.id)","Rows Removed by Index Recheck":0}]}]},{"Node Type":"Aggregate","Strategy":"Plain","Partial Mode":"Simple","Parent Relationship":"Inner","Parallel Aware":false,"Async Capable":false,"Startup Cost":8.47,"Total Cost":8.48,"Plan Rows":1,"Plan Width":32,"Actual Startup Time":0.001,"Actual Total Time":0.001,"Actual Rows":1,"Actual Loops":14000,"Plans":[{"Node Type":"Index Scan","Parent Relationship":"Outer","Parallel Aware":false,"Async Capable":false,"Scan Direction":"Forward","Index Name":"idx_pay_order","Relation Name":"payments","Alias":"payments","Startup Cost":0.43,"Total Cost":8.46,"Plan Rows":2,"Plan Width":5,"Actual Startup Time":0.001,"Actual Total Time":0.001,"Actual Rows":2,"Actual Loops":14000,"Index Cond":"(order_id = o.id)","Rows Removed by Index Recheck":0}]}]},"Planning Time":0.386,"Triggers":[],"Execution Time":32.431}]
EOF
cat > "$TMP/pg-w-func-date-an.json" <<'EOF'
[{"Plan":{"Node Type":"Gather","Parallel Aware":false,"Async Capable":false,"Startup Cost":1000.00,"Total Cost":15103.00,"Plan Rows":5000,"Plan Width":8,"Actual Startup Time":0.073,"Actual Total Time":16.918,"Actual Rows":2000,"Actual Loops":1,"Workers Planned":2,"Workers Launched":2,"Single Copy":false,"Plans":[{"Node Type":"Seq Scan","Parent Relationship":"Outer","Parallel Aware":true,"Async Capable":false,"Relation Name":"orders","Alias":"orders","Startup Cost":0.00,"Total Cost":13603.00,"Plan Rows":2083,"Plan Width":8,"Actual Startup Time":0.021,"Actual Total Time":15.111,"Actual Rows":667,"Actual Loops":3,"Filter":"(date(created_at) = '2025-06-01'::date)","Rows Removed by Filter":332667,"Workers":[]}]},"Planning Time":0.147,"Triggers":[],"Execution Time":16.958}]
EOF
cat > "$TMP/pg-w-func-lower.json" <<'EOF'
[{"Plan":{"Node Type":"Gather","Parallel Aware":false,"Async Capable":false,"Startup Cost":1000.00,"Total Cost":4733.71,"Plan Rows":1000,"Plan Width":4,"Workers Planned":1,"Single Copy":false,"Plans":[{"Node Type":"Seq Scan","Parent Relationship":"Outer","Parallel Aware":true,"Async Capable":false,"Relation Name":"users","Alias":"users","Startup Cost":0.00,"Total Cost":3633.71,"Plan Rows":588,"Plan Width":4,"Filter":"(lower((name)::text) = 'user12345'::text)"}]}}]
EOF
cat > "$TMP/pg-w-func-lower-fix-an.json" <<'EOF'
[{"Plan":{"Node Type":"Bitmap Heap Scan","Parallel Aware":false,"Async Capable":false,"Relation Name":"users","Alias":"users","Startup Cost":24.17,"Total Cost":1657.26,"Plan Rows":1000,"Plan Width":4,"Actual Startup Time":0.015,"Actual Total Time":0.015,"Actual Rows":1,"Actual Loops":1,"Recheck Cond":"(lower((name)::text) = 'user12345'::text)","Rows Removed by Index Recheck":0,"Exact Heap Blocks":1,"Lossy Heap Blocks":0,"Plans":[{"Node Type":"Bitmap Index Scan","Parent Relationship":"Outer","Parallel Aware":false,"Async Capable":false,"Index Name":"idx_users_lower_name","Startup Cost":0.00,"Total Cost":23.92,"Plan Rows":1000,"Plan Width":0,"Actual Startup Time":0.011,"Actual Total Time":0.011,"Actual Rows":1,"Actual Loops":1,"Index Cond":"(lower((name)::text) = 'user12345'::text)"}]},"Planning Time":0.201,"Triggers":[],"Execution Time":0.023}]
EOF
cat > "$TMP/pg-w-like-an.json" <<'EOF'
[{"Plan":{"Node Type":"Seq Scan","Parallel Aware":false,"Async Capable":false,"Relation Name":"users","Alias":"users","Startup Cost":0.00,"Total Cost":4369.00,"Plan Rows":20,"Plan Width":4,"Actual Startup Time":0.506,"Actual Total Time":8.240,"Actual Rows":2,"Actual Loops":1,"Filter":"((name)::text ~~ '%12345'::text)","Rows Removed by Filter":199998},"Planning Time":0.185,"Triggers":[],"Execution Time":8.245}]
EOF
cat > "$TMP/pg-w-like-fix-an.json" <<'EOF'
[{"Plan":{"Node Type":"Bitmap Heap Scan","Parallel Aware":false,"Async Capable":false,"Relation Name":"users","Alias":"users","Startup Cost":38.96,"Total Cost":113.00,"Plan Rows":20,"Plan Width":4,"Actual Startup Time":0.052,"Actual Total Time":0.054,"Actual Rows":2,"Actual Loops":1,"Recheck Cond":"((name)::text ~~ '%12345'::text)","Rows Removed by Index Recheck":0,"Exact Heap Blocks":2,"Lossy Heap Blocks":0,"Plans":[{"Node Type":"Bitmap Index Scan","Parent Relationship":"Outer","Parallel Aware":false,"Async Capable":false,"Index Name":"idx_users_name_trgm","Startup Cost":0.00,"Total Cost":38.95,"Plan Rows":20,"Plan Width":0,"Actual Startup Time":0.045,"Actual Total Time":0.045,"Actual Rows":2,"Actual Loops":1,"Index Cond":"((name)::text ~~ '%12345'::text)"}]},"Planning Time":0.611,"Triggers":[],"Execution Time":0.081}]
EOF
cat > "$TMP/pg-w-or-scan-an.json" <<'EOF'
[{"Plan":{"Node Type":"Gather","Parallel Aware":false,"Async Capable":false,"Startup Cost":1000.00,"Total Cost":14603.50,"Plan Rows":5,"Plan Width":4,"Actual Startup Time":8.018,"Actual Total Time":13.533,"Actual Rows":5,"Actual Loops":1,"Workers Planned":2,"Workers Launched":2,"Single Copy":false,"Plans":[{"Node Type":"Seq Scan","Parent Relationship":"Outer","Parallel Aware":true,"Async Capable":false,"Relation Name":"orders","Alias":"orders","Startup Cost":0.00,"Total Cost":13603.00,"Plan Rows":2,"Plan Width":4,"Actual Startup Time":6.789,"Actual Total Time":11.683,"Actual Rows":2,"Actual Loops":3,"Filter":"((user_id = 4242) OR ((status)::text = 'x'::text))","Rows Removed by Filter":333332,"Workers":[]}]},"Planning Time":0.170,"Triggers":[],"Execution Time":13.542}]
EOF
cat > "$TMP/pg-w-subplan.json" <<'EOF'
[{"Plan":{"Node Type":"Index Scan","Parallel Aware":false,"Async Capable":false,"Scan Direction":"Forward","Index Name":"users_pkey","Relation Name":"users","Alias":"u","Startup Cost":0.42,"Total Cost":880986.31,"Plan Rows":983,"Plan Width":12,"Index Cond":"(id <= 5000)","Filter":"((city)::text = 'sh'::text)","Plans":[{"Node Type":"Aggregate","Strategy":"Plain","Partial Mode":"Simple","Parent Relationship":"SubPlan","Subplan Name":"SubPlan 1","Parallel Aware":false,"Async Capable":false,"Startup Cost":896.00,"Total Cost":896.01,"Plan Rows":1,"Plan Width":8,"Plans":[{"Node Type":"Seq Scan","Parent Relationship":"Outer","Parallel Aware":false,"Async Capable":false,"Relation Name":"coupons","Alias":"c","Startup Cost":0.00,"Total Cost":896.00,"Plan Rows":1,"Plan Width":0,"Filter":"(user_id = u.id)"}]}]}}]
EOF
cat > "$TMP/pg-w-subplan-an.json" <<'EOF'
[{"Plan":{"Node Type":"Index Scan","Parallel Aware":false,"Async Capable":false,"Scan Direction":"Forward","Index Name":"users_pkey","Relation Name":"users","Alias":"u","Startup Cost":0.42,"Total Cost":880986.31,"Plan Rows":983,"Plan Width":12,"Actual Startup Time":1.226,"Actual Total Time":1029.656,"Actual Rows":1000,"Actual Loops":1,"Index Cond":"(id <= 5000)","Rows Removed by Index Recheck":0,"Filter":"((city)::text = 'sh'::text)","Rows Removed by Filter":4000,"Plans":[{"Node Type":"Aggregate","Strategy":"Plain","Partial Mode":"Simple","Parent Relationship":"SubPlan","Subplan Name":"SubPlan 1","Parallel Aware":false,"Async Capable":false,"Startup Cost":896.00,"Total Cost":896.01,"Plan Rows":1,"Plan Width":8,"Actual Startup Time":1.029,"Actual Total Time":1.029,"Actual Rows":1,"Actual Loops":1000,"Plans":[{"Node Type":"Seq Scan","Parent Relationship":"Outer","Parallel Aware":false,"Async Capable":false,"Relation Name":"coupons","Alias":"c","Startup Cost":0.00,"Total Cost":896.00,"Plan Rows":1,"Plan Width":0,"Actual Startup Time":0.883,"Actual Total Time":1.028,"Actual Rows":0,"Actual Loops":1000,"Filter":"(user_id = u.id)","Rows Removed by Filter":50000}]}]},"Planning Time":0.255,"Triggers":[],"Execution Time":1029.700}]
EOF
cat > "$TMP/pg-w-subplan-fix-an.json" <<'EOF'
[{"Plan":{"Node Type":"Hash Join","Parallel Aware":false,"Async Capable":false,"Join Type":"Right","Startup Cost":1239.31,"Total Cost":2370.56,"Plan Rows":983,"Plan Width":12,"Actual Startup Time":5.395,"Actual Total Time":9.818,"Actual Rows":1000,"Actual Loops":1,"Inner Unique":true,"Hash Cond":"(coupons.user_id = u.id)","Plans":[{"Node Type":"Aggregate","Strategy":"Hashed","Partial Mode":"Simple","Parent Relationship":"Outer","Parallel Aware":false,"Async Capable":false,"Startup Cost":1021.00,"Total Cost":1521.00,"Plan Rows":50000,"Plan Width":12,"Actual Startup Time":4.945,"Actual Total Time":8.081,"Actual Rows":50000,"Actual Loops":1,"Group Key":["coupons.user_id"],"Planned Partitions":0,"HashAgg Batches":1,"Peak Memory Usage":4881,"Disk Usage":0,"Plans":[{"Node Type":"Seq Scan","Parent Relationship":"Outer","Parallel Aware":false,"Async Capable":false,"Relation Name":"coupons","Alias":"coupons","Startup Cost":0.00,"Total Cost":771.00,"Plan Rows":50000,"Plan Width":4,"Actual Startup Time":0.003,"Actual Total Time":1.268,"Actual Rows":50000,"Actual Loops":1}]},{"Node Type":"Hash","Parent Relationship":"Inner","Parallel Aware":false,"Async Capable":false,"Startup Cost":206.02,"Total Cost":206.02,"Plan Rows":983,"Plan Width":4,"Actual Startup Time":0.385,"Actual Total Time":0.386,"Actual Rows":1000,"Actual Loops":1,"Hash Buckets":1024,"Original Hash Buckets":1024,"Hash Batches":1,"Original Hash Batches":1,"Peak Memory Usage":44,"Plans":[{"Node Type":"Index Scan","Parent Relationship":"Outer","Parallel Aware":false,"Async Capable":false,"Scan Direction":"Forward","Index Name":"users_pkey","Relation Name":"users","Alias":"u","Startup Cost":0.42,"Total Cost":206.02,"Plan Rows":983,"Plan Width":4,"Actual Startup Time":0.010,"Actual Total Time":0.349,"Actual Rows":1000,"Actual Loops":1,"Index Cond":"(id <= 5000)","Rows Removed by Index Recheck":0,"Filter":"((city)::text = 'sh'::text)","Rows Removed by Filter":4000}]}]},"Planning Time":0.270,"Triggers":[],"Execution Time":9.953}]
EOF
cat > "$TMP/pg-w-hashed-an.json" <<'EOF'
[{"Plan":{"Node Type":"Aggregate","Strategy":"Plain","Partial Mode":"Finalize","Parallel Aware":false,"Async Capable":false,"Startup Cost":5382.76,"Total Cost":5382.77,"Plan Rows":1,"Plan Width":8,"Actual Startup Time":14.430,"Actual Total Time":15.152,"Actual Rows":1,"Actual Loops":1,"Plans":[{"Node Type":"Gather","Parent Relationship":"Outer","Parallel Aware":false,"Async Capable":false,"Startup Cost":5382.65,"Total Cost":5382.76,"Plan Rows":1,"Plan Width":8,"Actual Startup Time":14.378,"Actual Total Time":15.148,"Actual Rows":2,"Actual Loops":1,"Workers Planned":1,"Workers Launched":1,"Single Copy":false,"Plans":[{"Node Type":"Aggregate","Strategy":"Plain","Partial Mode":"Partial","Parent Relationship":"Outer","Parallel Aware":false,"Async Capable":false,"Startup Cost":4382.65,"Total Cost":4382.66,"Plan Rows":1,"Plan Width":8,"Actual Startup Time":13.528,"Actual Total Time":13.528,"Actual Rows":1,"Actual Loops":2,"Workers":[],"Plans":[{"Node Type":"Seq Scan","Parent Relationship":"Outer","Parallel Aware":true,"Async Capable":false,"Relation Name":"users","Alias":"u","Startup Cost":896.00,"Total Cost":4235.59,"Plan Rows":58824,"Plan Width":0,"Actual Startup Time":4.569,"Actual Total Time":12.141,"Actual Rows":75000,"Actual Loops":2,"Filter":"(NOT (ANY (id = (hashed SubPlan 1).col1)))","Rows Removed by Filter":25000,"Workers":[],"Plans":[{"Node Type":"Seq Scan","Parent Relationship":"SubPlan","Subplan Name":"SubPlan 1","Parallel Aware":false,"Async Capable":false,"Relation Name":"coupons","Alias":"coupons","Startup Cost":0.00,"Total Cost":771.00,"Plan Rows":50000,"Plan Width":4,"Actual Startup Time":0.010,"Actual Total Time":1.544,"Actual Rows":50000,"Actual Loops":2,"Workers":[]}]}]}]}]},"Planning Time":0.243,"Triggers":[],"Execution Time":15.192}]
EOF

out="$(explain "$TMP/w-func-date-v1.json")"; rc=$?
eq "列上套函数（v1）：大表全表扫描照常判 1" 1 "$rc"
has "v1 点名套在列上的函数，DATE() 显示成 cast(… as date)" '列上套了函数：w-func-date-v1.json 的 orders 是全表扫描（997248 行），条件 `cast(slowlab.orders.created_at as date)`' "$out"
has "MySQL 改法：写成区间" "created_at >= '2025-06-01' AND created_at < '2025-06-02'" "$out"
has "DATE() 的写法注明计划里显示成 cast" '（DATE(列) 在 MySQL 计划里显示成 cast(列 as date)）' "$out"
hasnt "DATE() 不再当成关联列类型不一致" '条件里对列做了类型转换' "$out"
has "v2 ANALYZE 用实测行数" '列上套了函数：w-func-date-v2an.json 的 orders 是全表扫描（1000000 行）' "$(explain "$TMP/w-func-date-v2an.json")"
out="$(explain "$TMP/w-func-lower-v2.json")"
has "LOWER(email) 走整段扫描索引也识别" '列上套了函数：w-func-lower-v2.json 的 users 是整段扫描索引（199358 行），条件 `lower(users.email)`' "$out"
has "MySQL 给出函数索引写法" 'ADD INDEX ((LOWER(email)))' "$out"
hasnt "不是 DATE() 时不加 cast 的注释" '显示成 cast' "$out"
out="$(explain "$TMP/w-func-date-fix-v2an.json")"; rc=$?
eq "改成区间后 → 0" 0 "$rc"
hasnt "改好的不出写法诊断" '🐢' "$out"

out="$(explain "$TMP/w-depsub-v1.json")"
has "依赖子查询（v1）：点名子查询与位置、子查询里的全表扫描" '依赖子查询：w-depsub-v1.json 的 select #2（在 SELECT 列表）引用了外层的列，外层每出一行就执行一次；子查询里 c 每次全表扫描约 50138 行' "$out"
has "依赖子查询（v2 ANALYZE）：写出实测执行次数" '外层每出一行就执行一次，实测执行了 1000 次；子查询里 coupons 每次全表扫描约 50000 行' "$(explain "$TMP/w-depsub-v2an.json")"
hasnt "改成 GROUP BY 派生表后不再报依赖子查询" '依赖子查询' "$(explain "$TMP/w-depsub-fix-v2an.json")"

out="$(explain "$TMP/w-or-scan-v1.json")"
has "OR 跨列（v1）：点名 OR 连的列" 'OR 跨列落到全表扫描：w-or-scan-v1.json 的 orders（997248 行），条件 `((slowlab.orders.user_id = 4242) or (slowlab.orders.remark = '"'r5'"'))` 用 OR 连了 remark、user_id 几列' "$out"
has "MySQL 改法提到 index_merge" 'index_merge' "$out"
has "OR 跨列（v2 ANALYZE）" 'OR 跨列落到全表扫描：w-or-scan-v2an.json 的 orders（1000000 行）' "$(explain "$TMP/w-or-scan-v2an.json")"
out="$(explain "$TMP/w-or-scan-fix-v1.json" "$TMP/w-or-sortunion-v2an.json")"; rc=$?
eq "index_merge union / sort_union → 0" 0 "$rc"
hasnt "index_merge 是 OR 的正解，不出写法诊断" '🐢' "$out"

out="$(explain "$TMP/w-like-v1.json")"
has "前导通配（v1）" "前导通配：w-like-v1.json 的 users 是整段扫描索引（199358 行），条件 \`slowlab.users.name like '%12345'\`" "$out"
has "MySQL 改法：倒序生成列" 'REVERSE(name)' "$out"
has "前导通配（v2 ANALYZE）" '前导通配：w-like-v2an.json 的 users 是整段扫描索引（200000 行）' "$(explain "$TMP/w-like-v2an.json")"
hasnt "改查倒序列的前缀后不再报" '🐢' "$(explain "$TMP/w-like-fix-v1.json")"

hasnt "深分页：v1 格式里没有 OFFSET，看不出来就不报" '深分页' "$(explain "$TMP/w-offset-v1.json")"
has "深分页（v2）：读 limit_offset" '深分页：w-offset-v2.json 的 OFFSET 是 500000，要先按顺序读出 orders 的前 500000 行再丢掉' "$(explain "$TMP/w-offset-v2.json")"
out="$(explain "$TMP/w-offset-v2an.json")"
has "深分页（v2 ANALYZE）" '深分页：w-offset-v2an.json 的 OFFSET 是 500000' "$out"
has "改法写明行比较走不了索引区间、要拆开写" 'created_at >= ? AND (created_at > ? OR id > ?)' "$out"
hasnt "游标分页后不再报" '🐢' "$(explain "$TMP/w-offset-fix-v2an.json")"

out="$(explain "$TMP/pg-w-nl-seqscan.json")"
has "PostgreSQL 嵌套循环内层全表扫描（不带 ANALYZE）：点名内层表" '嵌套循环反复扫内层：pg-w-nl-seqscan.json 的嵌套循环的内层 coupons 是全表扫描，外层每出一行就把它整表扫一遍' "$out"
has "预估外层 1 行时提示预估可能偏小" '预估外层只有 1 行才选了嵌套循环' "$out"
has "关联条件里的 OR 写成原因" '里有 OR，哈希连接、归并连接和索引都用不上，拆成两段等值关联再 UNION' "$out"
has "带 ANALYZE 用实测次数" '实测外层 1428 行、内层共读 71400000 行' "$(explain "$TMP/pg-w-nl-seqscan-an.json")"
has "Materialize 之下的计划：两两比对" '嵌套循环反复扫内层：pg-w-nl-mat-an.json 的嵌套循环的内层要和外层每一行两两比对（实测外层 50000 行、内层共读 100000000 行）' "$(explain "$TMP/pg-w-nl-mat-an.json")"
hasnt "拆成 UNION 后不再报" '🐢' "$(explain "$TMP/pg-w-nl-seqscan-fix-an.json")"

out="$(explain "$TMP/pg-w-fanout-an.json")"
has "PostgreSQL 扇出（ANALYZE）：两次关联都放大行数、关联键相等" '扇出（实测）：pg-w-fanout-an.json 的一次聚合下面有两次内连接都把行数放大了（14001→27999、27999→84000 行），而且关联键是同一组相等的列（i.order_id = o.id = p.order_id）' "$out"
hasnt "不带 ANALYZE 不判断扇出（预估行数不可靠）" '扇出' "$(explain "$TMP/pg-w-fanout.json")"
hasnt "链式一对多（users → orders → order_items）不是扇出" '扇出' "$(explain "$TMP/pg-w-chain-an.json")"
hasnt "多对一不是扇出" '扇出' "$(explain "$TMP/pg-w-many2one-an.json")"
hasnt "LATERAL 各自汇总后不再报" '🐢' "$(explain "$TMP/pg-w-fanout-fix-an.json")"
out="$(explain --min-rows 100000000 "$TMP/pg-w-fanout-an.json")"; rc=$?
eq "只有写法诊断时不改退出码 → 0" 0 "$rc"
has "✅ 行带上写法诊断条数" '（另有 1 条写法诊断，见上）' "$out"

out="$(explain "$TMP/pg-w-func-date-an.json")"
has "PostgreSQL 列上套函数（ANALYZE）" '列上套了函数：pg-w-func-date-an.json 的 orders 是全表扫描（1000002 行），条件 `date(created_at)`' "$out"
has "PostgreSQL 改法：表达式索引" 'CREATE INDEX ON users (lower(name))' "$out"
out="$(explain "$TMP/pg-w-func-lower.json")"; rc=$?
eq "不带 ANALYZE 有过滤条件：照旧无法判定 3" 3 "$rc"
has "无法判定时照样点出写法，(name)::text 不当函数" '列上套了函数：pg-w-func-lower.json 的 users 是全表扫描，条件 `lower(name)`' "$out"
hasnt "表达式索引用上后（函数在 Index Cond 里）不报" '🐢' "$(explain "$TMP/pg-w-func-lower-fix-an.json")"
out="$(explain "$TMP/pg-w-like-an.json")"
has "PostgreSQL 前导通配：~~" "前导通配：pg-w-like-an.json 的 users 是全表扫描（200000 行），条件 \`(name)::text ~~ '%12345'\`" "$out"
has "PostgreSQL 改法：pg_trgm" 'gin_trgm_ops' "$out"
hasnt "pg_trgm 索引用上后（LIKE 在 Recheck Cond / Index Cond 里）不报" '🐢' "$(explain "$TMP/pg-w-like-fix-an.json")"
has "PostgreSQL OR 跨列，改法提 BitmapOr" 'BitmapOr' "$(explain "$TMP/pg-w-or-scan-an.json")"
out="$(explain "$TMP/pg-w-subplan-an.json")"
has "PostgreSQL 相关子查询（ANALYZE）：实测执行次数与每次读的行" '相关子查询：pg-w-subplan-an.json 的 SubPlan 1 引用了外层的列，外层每出一行就执行一次，实测执行了 1000 次；子查询里 coupons 每次全表扫描 50000 行' "$out"
has "不带 ANALYZE 也识别" '相关子查询：pg-w-subplan.json 的 SubPlan 1' "$(explain "$TMP/pg-w-subplan.json")"
hasnt "hashed SubPlan 只执行一次，不报" '相关子查询' "$(explain "$TMP/pg-w-hashed-an.json")"
hasnt "改成派生表后不再报" '相关子查询' "$(explain "$TMP/pg-w-subplan-fix-an.json")"

flagged=""; for f in "${pre_patterns[@]}"; do explain "$f" | grep -q '🐢' && flagged="${flagged}${flagged:+ }$(basename "$f")"; done
eq "此前的 ${#pre_patterns[@]} 份样本（含关联诊断的样本与 SHOW WARNINGS）一份都不出写法诊断" "" "$flagged"

echo "Test: pdlc-explain.sh · 认不出与用错"
printf '{"hello": 1}\n' > "$TMP/junk.json"
explain "$TMP/junk.json" >/dev/null; eq "认不出的 JSON → 无法判定 3（不是假装没问题）" 3 "$?"
printf 'Seq Scan on orders  (cost=0.00..3000.00 rows=200000 width=28)\n' > "$TMP/text.txt"
explain "$TMP/text.txt" >/dev/null; eq "文本格式的 EXPLAIN → 3，并提示改用 JSON" 3 "$?"
has "提示 FORMAT=JSON" "FORMAT=JSON" "$(cat "$TMP/err")"
: > "$TMP/empty.json"; printf ' \n\n' > "$TMP/blank.json"
explain "$TMP/empty.json" >/dev/null; eq "空文件（导出命令没跑成）→ 3，不是通过" 3 "$?"
has "空文件点明是导出没跑成" "空文件" "$(cat "$TMP/err")"
explain "$TMP/blank.json" >/dev/null; eq "只有空白的文件 → 3" 3 "$?"
explain "$TMP/pga-index.json" "$TMP/empty.json" >/dev/null; eq "一份走索引（单独跑是 0）加一份空文件 → 3" 3 "$?"
explain "$TMP/nope.json" >/dev/null; eq "文件不存在 → 2" 2 "$?"
explain --min-rows abc "$TMP/my-v1.json" >/dev/null; eq "--min-rows 不是数字 → 2" 2 "$?"
explain >/dev/null; eq "没给文件 → 2" 2 "$?"
before="$(cat "$TMP/my-v1.json")"; explain "$TMP/my-v1.json" >/dev/null
eq "只读：输入文件不被改动" "$before" "$(cat "$TMP/my-v1.json")"

echo "Test: pdlc-explain.sh · 对抗审查补的漏报与误报"
# 1. MySQL v2 计划的根节点本身就是扫描或排序节点（jq 的 paths() 不产出根路径）
cat > "$TMP/r1-root-scan.json" <<'JSON'
{"query":"select * from a","operation":"Table scan on a","query_type":"select","table_name":"a","access_type":"table","estimated_rows":50251.0,"estimated_total_cost":5065.35}
JSON
cat > "$TMP/r1-root-index.json" <<'JSON'
{"query":"select id from a","covering":true,"operation":"Covering index scan on a using k","index_name":"k","table_name":"a","access_type":"index","estimated_rows":50251.0,"index_access_type":"index_scan"}
JSON
cat > "$TMP/r1-root-scan-an.json" <<'JSON'
{"operation":"Table scan on a","table_name":"a","access_type":"table","estimated_rows":50251.0,"actual_rows":50000.0,"actual_loops":1}
JSON
cat > "$TMP/r1-root-sort.json" <<'JSON'
{"operation":"Sort: a.v","access_type":"sort","sort_fields":["a.v"],"inputs":[{"operation":"Index range scan on a using k over (k < 9)","table_name":"a","access_type":"index","index_name":"k","estimated_rows":50251.0,"index_access_type":"index_range_scan"}]}
JSON
out="$(explain "$TMP/r1-root-scan.json")"; rc=$?
eq "v2 根节点就是全表扫描（5 万行）→ 1" 1 "$rc"
has "表格里点名这张表" '| r1-root-scan.json | a | 全表扫描 | 50251 |' "$out"
explain "$TMP/r1-root-index.json" >/dev/null; eq "v2 根节点是整段索引扫描 → 1" 1 "$?"
explain "$TMP/r1-root-scan-an.json" >/dev/null; eq "v2 根节点是全表扫描（ANALYZE 实测）→ 1" 1 "$?"
out="$(explain "$TMP/r1-root-sort.json")"; rc=$?
eq "v2 根节点就是排序 → 1" 1 "$rc"
has "排序行写明依据" '| r1-root-sort.json | a | 排序（filesort） | 50251 |' "$out"

# 2. PostgreSQL 分区表：每个分区都低于阈值，合计却是大表
pgpart() { # $1 = 分区数；$2 = 每个分区的节点字段（JSON 片段，不含首尾花括号）
    local n="$1" body="$2" i sep=""
    printf '[{"Plan":{"Node Type":"Append","Parallel Aware":false,"Plan Rows":%s,"Plans":[' "$((n * 300))"
    for ((i = 0; i < n; i++)); do
        printf '%s{"Node Type":"Seq Scan","Parent Relationship":"Member","Relation Name":"pt_%s","Alias":"pt_%s",%s}' "$sep" "$i" "$((i + 1))" "$body"
        sep=","
    done
    printf ']}}]\n'
}
pgpart 5 '"Plan Rows":300' > "$TMP/r2-part.json"
pgpart 5 '"Plan Rows":2,"Actual Rows":10,"Actual Loops":1,"Filter":"(v ~~ '"'"'%9'"'"'::text)","Rows Removed by Filter":290' > "$TMP/r2-part-an.json"
pgpart 5 '"Plan Rows":300,"Filter":"(v ~~ '"'"'%9'"'"'::text)"' > "$TMP/r2-part-filter.json"
pgpart 5 '"Plan Rows":100' > "$TMP/r2-part-small.json"
out="$(explain "$TMP/r2-part.json")"; rc=$?
eq "分区表每个分区 300 行、合计 1500 行 → 1" 1 "$rc"
has "合并成一处，写明分区数与合计行数" '| r2-part.json | pt 的 5 个分区合计 | 全表扫描 | 1500 |' "$out"
eq "只报一处，不是每个分区各一行" "1" "$(printf '%s\n' "$out" | grep -c '^| r2-part.json |')"
out="$(explain "$TMP/r2-part-an.json")"; rc=$?
eq "分区表（ANALYZE，读过的行 = 实际 + 被过滤）→ 1" 1 "$rc"
has "ANALYZE 的合计取实测" '| r2-part-an.json | pt 的 5 个分区合计 | 全表扫描 | 1500 | 实测 |' "$out"
explain "$TMP/r2-part-filter.json" >/dev/null; eq "分区表不带 ANALYZE 且有过滤条件 → 3（看不出读多少）" 3 "$?"
out="$(explain "$TMP/r2-part-small.json")"; rc=$?
eq "分区表合计也低于阈值 → 0" 0 "$rc"
has "合计低于阈值的列在小表里" '小表全表扫描，忽略：pt 的 5 个分区合计（500 行' "$out"
cat > "$TMP/r2-union.json" <<'JSON'
[{"Plan":{"Node Type":"Append","Plan Rows":1200,"Plans":[
 {"Node Type":"Seq Scan","Parent Relationship":"Member","Relation Name":"small_a","Alias":"small_a","Plan Rows":600},
 {"Node Type":"Seq Scan","Parent Relationship":"Member","Relation Name":"other_b","Alias":"other_b","Plan Rows":600}]}}]
JSON
explain "$TMP/r2-union.json" >/dev/null; eq "UNION ALL 两张不相干的小表不当成分区合并 → 0" 0 "$?"

# 3. 文件里混进 SHOW WARNINGS：整份都是 SHOW WARNINGS 才按 warnings 处理
printf 'EXPLAIN\n{\n  "query_block": {"select_id": 1, "table": {"table_name": "a", "access_type": "ALL", "rows_examined_per_scan": 50251}}\n}\nLevel\tCode\tMessage\nNote\t1003\tselect 1\n' > "$TMP/r3-json-warn.txt"
printf 'id\tselect_type\ttable\ttype\trows\n1\tSIMPLE\ta\tALL\t50251\nLevel\tCode\tMessage\nNote\t1003\tselect 1\n' > "$TMP/r3-text-warn.txt"
printf 'Level\tCode\tMessage\nNote\t1003\t/* select#1 */ select 1\n' > "$TMP/r3-pure-warn.txt"
out="$(explain "$TMP/r3-json-warn.txt")"; rc=$?
eq "EXPLAIN JSON 和 SHOW WARNINGS 混在一个文件 → 3，不当成纯 warnings 放过" 3 "$rc"
has "提示分开存两个文件" '分开存' "$out"
explain "$TMP/r3-text-warn.txt" >/dev/null; eq "文本格式 EXPLAIN 夹着 SHOW WARNINGS → 3" 3 "$?"
explain "$TMP/r3-pure-warn.txt" >/dev/null; eq "整份都是 SHOW WARNINGS（只有 Note 1003）→ 0" 0 "$?"
printf '+-------+------+------+\n| Level | Code | Message |\n+-------+------+------+\n| Note  | 1003 | select 1 |\n+-------+------+------+\r\n1 row in set (0.00 sec)\n' > "$TMP/r3-pure-table.txt"
explain "$TMP/r3-pure-table.txt" >/dev/null; eq "整份都是 SHOW WARNINGS（表格，带 CRLF 与行数尾行）→ 0" 0 "$?"
sed 's/^Note.*/Warning\t1739\tCannot use ref access on index '"'"'ix'"'"' due to type or collation conversion on field '"'"'c'"'"'/' "$TMP/r3-text-warn.txt" > "$TMP/r3-text-1739.txt"
explain "$TMP/r3-text-1739.txt" >/dev/null; eq "混着内容但确认了 1739 → 仍然 1（有问题优先于无法判定）" 1 "$?"

# 4. MySQL v2 的 UPDATE / DELETE 计划里没有任何认得的节点
printf '{"operation":"<not executable by iterator executor>","query_type":"delete"}\n' > "$TMP/r4-del.json"
printf '{"query":"select 1 AS `1`","operation":"Rows fetched before execution","query_type":"select","access_type":"rows_fetched_before_execution","estimated_rows":1.0}\n' > "$TMP/r4-nofrom.json"
printf '{"operation":"Zero rows (Impossible WHERE)","query_type":"select","access_type":"zero_rows","estimated_rows":0.0}\n' > "$TMP/r4-zero.json"
printf '{"operation":"Insert into b","query_type":"insert","table_name":"b","schema_name":"audit"}\n' > "$TMP/r4-insert-values.json"
out="$(explain "$TMP/r4-del.json")"; rc=$?
eq "v2 DELETE 计划（not executable by iterator executor）→ 3" 3 "$rc"
has "提示改用 v1 格式" 'explain_json_format_version=1' "$(cat "$TMP/err")"
explain "$TMP/r4-nofrom.json" >/dev/null; eq "select 1（Rows fetched before execution）→ 0" 0 "$?"
explain "$TMP/r4-zero.json" >/dev/null; eq "Zero rows（Impossible WHERE）→ 0" 0 "$?"
explain "$TMP/r4-insert-values.json" >/dev/null; eq "INSERT … VALUES（没有读表）→ 0" 0 "$?"

# 5. MySQL v1 窗口函数的排序
cat > "$TMP/r5-win.json" <<'JSON'
{"query_block":{"select_id":1,"windowing":{"windows":[{"name":"<unnamed window>","using_filesort":true,"filesort_key":["`v`"],"functions":["row_number"]}],"table":{"table_name":"a","access_type":"index","key":"k","rows_examined_per_scan":49289,"rows_produced_per_join":49289}}}}
JSON
sed 's/"using_filesort":true/"using_filesort":false/' "$TMP/r5-win.json" > "$TMP/r5-win-nosort.json"
out="$(explain --min-rows 100000 "$TMP/r5-win.json")"; rc=$?
eq "v1 窗口函数的 filesort（4.9 万行）→ 1" 1 "$rc"
has "排序行写明依据" '| r5-win.json | a | 排序（filesort） | 49289 |' "$out"
explain --min-rows 100000 "$TMP/r5-win-nosort.json" >/dev/null; eq "窗口按索引顺序（using_filesort 为 false）→ 0" 0 "$?"

# 6. 不带 ANALYZE 时直接位于 LIMIT 下的扫描：读多少由 LIMIT 决定，看不出来
cat > "$TMP/r6-limit.json" <<'JSON'
{"limit":10,"inputs":[{"operation":"Table scan on a","table_name":"a","access_type":"table","estimated_rows":50251.0}],"operation":"Limit: 10 row(s)","query_type":"select","access_type":"limit","limit_offset":0,"estimated_rows":10.0}
JSON
cat > "$TMP/r6-limit-an.json" <<'JSON'
{"inputs":[{"operation":"Table scan on a","table_name":"a","access_type":"table","estimated_rows":50251.0,"actual_rows":10.0,"actual_loops":1}],"operation":"Limit: 10 row(s)","access_type":"limit","limit_offset":0,"actual_rows":10.0,"actual_loops":1}
JSON
cat > "$TMP/r6-limit-sort.json" <<'JSON'
{"inputs":[{"inputs":[{"operation":"Table scan on a","table_name":"a","access_type":"table","estimated_rows":50251.0}],"operation":"Sort: a.v, limit input to 10 row(s) per chunk","access_type":"sort","sort_fields":["a.v"]}],"operation":"Limit: 10 row(s)","access_type":"limit","limit_offset":0}
JSON
cat > "$TMP/r6-limit-pg.json" <<'JSON'
[{"Plan":{"Node Type":"Limit","Plan Rows":10,"Plans":[{"Node Type":"Seq Scan","Parent Relationship":"Outer","Relation Name":"a","Alias":"a","Plan Rows":50000}]}}]
JSON
cat > "$TMP/r6-limit-pg-an.json" <<'JSON'
[{"Plan":{"Node Type":"Limit","Plan Rows":10,"Actual Rows":10,"Actual Loops":1,"Plans":[{"Node Type":"Seq Scan","Parent Relationship":"Outer","Relation Name":"a","Alias":"a","Plan Rows":50000,"Actual Rows":10,"Actual Loops":1}]}}]
JSON
cat > "$TMP/r6-limit-pg-sort.json" <<'JSON'
[{"Plan":{"Node Type":"Limit","Plan Rows":10,"Plans":[{"Node Type":"Sort","Parent Relationship":"Outer","Plan Rows":50000,"Plans":[{"Node Type":"Seq Scan","Parent Relationship":"Outer","Relation Name":"a","Alias":"a","Plan Rows":50000}]}]}}]
JSON
out="$(explain "$TMP/r6-limit.json")"; rc=$?
eq "v2 不带 ANALYZE：LIMIT 下直接扫描 → 3，不报全表扫描" 3 "$rc"
hasnt "不出现全表扫描的 ❌" '❌' "$out"
has "提示改用 ANALYZE" 'ANALYZE' "$out"
explain "$TMP/r6-limit-an.json" >/dev/null; eq "v2 带 ANALYZE：实测只读了 10 行 → 0" 0 "$?"
explain "$TMP/r6-limit-sort.json" >/dev/null; eq "v2 LIMIT 下隔着排序：排序要读全表，仍然 1" 1 "$?"
explain "$TMP/r6-limit-pg.json" >/dev/null; eq "PostgreSQL 不带 ANALYZE：LIMIT 下直接 Seq Scan → 3" 3 "$?"
explain "$TMP/r6-limit-pg-an.json" >/dev/null; eq "PostgreSQL 带 ANALYZE → 0" 0 "$?"
explain "$TMP/r6-limit-pg-sort.json" >/dev/null; eq "PostgreSQL LIMIT 下隔着 Sort → 仍然 1" 1 "$?"

# 7. 超长数字的阈值
explain --min-rows 99999999999999999999 "$TMP/r1-root-scan.json" >/dev/null; eq "--min-rows 超过 15 位 → 2" 2 "$?"
explain --min-sort-rows 99999999999999999999 "$TMP/r1-root-scan.json" >/dev/null; eq "--min-sort-rows 超过 15 位 → 2" 2 "$?"
has "说明原因" '过长' "$(cat "$TMP/err")"
explain --min-rows 999999999999999 "$TMP/r1-root-scan.json" >/dev/null; eq "--min-rows 恰好 15 位仍可用 → 0" 0 "$?"

# 8. 文件名里的竖线要转义，免得表格错位
cp "$TMP/r1-root-scan.json" "$TMP/sp ace|pipe.json"
has "表格里文件名的 | 转义成 \\|" '| sp ace\|pipe.json | a |' "$(explain "$TMP/sp ace|pipe.json")"

# 9. 进程替换、/dev/stdin 这类不是普通文件的输入
explain <(cat "$TMP/r1-root-scan.json") >/dev/null; eq "进程替换 <(cmd) → 1（读成功并给出结论）" 1 "$?"
explain /dev/stdin < "$TMP/r1-root-scan.json" >/dev/null; eq "/dev/stdin → 1" 1 "$?"
explain "$TMP" >/dev/null; eq "目录 → 2" 2 "$?"

# 10. jq 版本：1.5 缺 IN / walk / round，以前把正常的 JSON 报成「不是 JSON」；诊断那两段 jq 出错时以前静默变成「没有诊断」
#     （jq 1.6 不认 $or 这样的关键字变量名，关联诊断和写法诊断整段消失，主检查照常输出、退出码也照常）
#     用一个包住真 jq 的假 jq 构造：old = 装成 1.5；failj / failp = 关联诊断 / 写法诊断的程序报错
mkfakejq() {  # mkfakejq <目录> <old|failj|failp>
    local real; real="$(command -v jq)"; mkdir -p "$1"
    cat > "$1/jq" <<EOF
#!/bin/bash
for a in "\$@"; do
    case "$2:\$a" in
        old:*'IN(1)'*) echo 'jq: error: IN/1 is not defined at <top-level>, line 1:' >&2; exit 3 ;;
        old:--version) echo jq-1.5; exit 0 ;;
        failj:*'"NOKEY"'*|failp:*'"NLOOP"'*) echo 'jq: error: syntax error, unexpected or, expecting IDENT' >&2; exit 3 ;;
    esac
done
exec "$real" "\$@"
EOF
    chmod +x "$1/jq"
}
mkfakejq "$TMP/jq-old" old; mkfakejq "$TMP/jq-failj" failj; mkfakejq "$TMP/jq-failp" failp
out="$(PATH="$TMP/jq-old:$PATH" explain "$TMP/j1-noidx-v1.json")"; rc=$?
eq "jq 1.5 → 3（无法判定），不当成不是 JSON" 3 "$rc"
has "jq 1.5 点名版本太老、要 1.6 以上" "jq 版本太老（jq-1.5），需要 1.6 及以上" "$(cat "$TMP/err")"
hasnt "jq 1.5 不再报「不是 JSON」" "不是 JSON" "$out$(cat "$TMP/err")"
out="$(PATH="$TMP/jq-failj:$PATH" explain "$TMP/j1-noidx-v1.json")"; rc=$?
eq "关联诊断报错：主检查照常判 1" 1 "$rc"
has "关联诊断报错时明说没做完，带上 jq 的报错" "j1-noidx-v1.json：关联诊断没做完（jq 报错：jq: error: syntax error" "$out"
hasnt "关联诊断报错时不冒出半截诊断" "关联列缺索引" "$out"
cat > "$TMP/clean-v1.json" <<'EOF'
{"query_block": {"select_id": 1, "table": {"table_name": "t", "access_type": "const", "rows_examined_per_scan": 1, "rows_produced_per_join": 1}}}
EOF
out="$(explain "$TMP/clean-v1.json")"; rc=$?
eq "单行主键查找 → 0（对照）" 0 "$rc"
out="$(PATH="$TMP/jq-failp:$PATH" explain "$TMP/clean-v1.json")"; rc=$?
eq "写法诊断报错：诊断只作提示，退出码照旧 0" 0 "$rc"
has "写法诊断报错时明说没做完" "clean-v1.json：写法诊断没做完（jq 报错：" "$out"
has "结论行带上「诊断没做完」" "1 处诊断没做完" "$out"
# 一个文件里接连放几份 EXPLAIN JSON：jq 在不是最后一份的输入上报错时退出码照样是 0，
# 以前只看退出码，前一份的报错被吞掉、结论 ✅（对抗审查找出；主检查那一路 main 上就有）
cat > "$TMP/m-diagbad.json" <<'EOF'
[{"Plan":{"Node Type":"Nested Loop","Plan Rows":10,"Join Filter":5,"Plans":[{"Node Type":"Index Scan","Relation Name":"a","Alias":"a","Index Cond":"(id = 1)","Plan Rows":10},{"Node Type":"Index Scan","Relation Name":"b","Alias":"b","Index Cond":"(id = 2)","Plan Rows":10}]}}]
EOF
cat > "$TMP/m-clean.json" <<'EOF'
[{"Plan":{"Node Type":"Index Scan","Relation Name":"c","Alias":"c","Index Cond":"(id = 1)","Plan Rows":1}}]
EOF
cat > "$TMP/m-mainbad.json" <<'EOF'
[{"Plan":{"Node Type":"Seq Scan","Relation Name":"orders","Alias":"orders","Plan Rows":500000,"Actual Rows":"500000","Actual Loops":1}}]
EOF
cat "$TMP/m-diagbad.json" "$TMP/m-clean.json" > "$TMP/m-diagbad-then-clean.json"
cat "$TMP/m-mainbad.json" "$TMP/m-clean.json" > "$TMP/m-mainbad-then-clean.json"
out="$(explain "$TMP/m-diagbad-then-clean.json")"; rc=$?
eq "前一份让写法诊断报错、后一份正常：诊断只作提示，退出码仍 0" 0 "$rc"
has "前一份让写法诊断报错、后一份正常：照样记「没做完」" "m-diagbad-then-clean.json：写法诊断没做完（jq 报错：" "$out"
out="$(explain "$TMP/m-mainbad-then-clean.json")"; rc=$?
eq "前一份让主检查报错、后一份正常 → 3，不是 ✅" 3 "$rc"
has "主检查读到一半报错时写明没检查完" "m-mainbad-then-clean.json：读到一半报错，没检查完，无法判定（jq 报错：" "$out"
out="$(explain "$TMP/m-mainbad.json")"; rc=$?
eq "Actual Rows 是字符串 → 3" 3 "$rc"
has "是 JSON 只是结构认不出：带上 jq 的原话" "m-mainbad.json：是 JSON，但结构认不出，无法判定（jq 报错：" "$out"
hasnt "是 JSON 时不再说「不是 JSON」" "不是 JSON" "$out"

echo ""
echo "Final: $pass passed, $fail failed"
[ "$fail" -eq 0 ]
