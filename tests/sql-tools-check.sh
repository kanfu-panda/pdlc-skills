#!/usr/bin/env bash
# shellcheck disable=SC2016  # 断言里的反引号是 Markdown 表格内容，不是命令替换
# SQL 体检脚本的回归测试：bin/pdlc-slowlog.sh（慢查询日志 Top N）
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

echo ""
echo "Final: $pass passed, $fail failed"
[ "$fail" -eq 0 ]
