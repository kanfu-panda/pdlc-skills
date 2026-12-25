#!/usr/bin/env bash
# shellcheck disable=SC2016  # 断言里的反引号是 Markdown 内容，不是命令替换
# 索引检查脚本 bin/pdlc-indexes.sh 的回归测试：重复、被覆盖、没用到、失效的索引
#
# 样本是把 --sql 打印的查询放到真库上执行的原样输出（Docker 官方镜像：MySQL 8.4、MariaDB 11.8、PostgreSQL 17）；
# 查询本身另在 MySQL 5.7、MariaDB 10.5、PostgreSQL 12 上跑通过。库刚起来，统计时长只有几秒，aged 把它改成 115 天。
#   MY     前缀长度、降序、函数索引、不可见索引、全文索引、外键两侧、名字带反引号 / 竖线 / 反斜杠
#   PG     唯一约束自带的索引、opclass、部分索引、表达式、INCLUDE、GIN、分区表、CONCURRENTLY 失败留下的失效索引
#   *ADV   照着删会出事的：排他约束、复制标识、可延迟约束、分区上的外键、CLUSTER、NULLS NOT DISTINCT、
#          没有显式主键的表、MariaDB 的 WITHOUT OVERLAPS 与系统版本表
# 每条断言都用 /bin/bash（存在时）去跑脚本：它要在 macOS 自带的 bash 3.2 下也对。
set -u
SCRIPT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
cd "$SCRIPT_DIR" || exit 1
pass=0
fail=0
SH=/bin/bash; [ -x "$SH" ] || SH=bash
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
OUT=""; RC=0
run() { OUT="$("$SH" bin/pdlc-indexes.sh "$@" 2>&1)"; RC=$?; }
ok() { pass=$((pass + 1)); echo "  ✓ $1"; }
bad() { fail=$((fail + 1)); echo "  ✗ $1"; }
rc() { if [ "$RC" = "$2" ]; then ok "$1"; else bad "$1（退出码应为 $2，实际 ${RC}）"; printf '%s\n' "$OUT" | head -5; fi; }
has() { case "$OUT" in *"$2"*) ok "$1" ;; *) bad "$1（没找到：$2）" ;; esac; }
no() { case "$OUT" in *"$2"*) bad "$1（不该出现：$2）" ;; *) ok "$1" ;; esac; }
aged() { sed -E 's/"seconds" ?: "?[0-9]+"?/"seconds": 9999999/; s/"age": [0-9]+/"age": 9999999/' "$1"; }

cat > "$T/MY.raw" <<'SAMPLE'
{"t": "meta", "lctn": 0, "engine": "mysql", "version": "8.4.13"}
{"t": "col", "age": 690, "dir": "A", "seq": 1, "sub": null, "ckey": "MUL", "expr": null, "rows": 0, "type": "BTREE", "index": "idx_order", "table": "items", "column": "order_id", "engine": "InnoDB", "schema": "shop", "visible": "YES", "nonunique": 1}
{"t": "col", "age": 690, "dir": "A", "seq": 1, "sub": null, "ckey": "MUL", "expr": null, "rows": 0, "type": "BTREE", "index": "idx_sku", "table": "items", "column": "sku", "engine": "InnoDB", "schema": "shop", "visible": "YES", "nonunique": 1}
{"t": "col", "age": 690, "dir": "A", "seq": 1, "sub": null, "ckey": "PRI", "expr": null, "rows": 0, "type": "BTREE", "index": "PRIMARY", "table": "items", "column": "id", "engine": "InnoDB", "schema": "shop", "visible": "YES", "nonunique": 0}
{"t": "col", "age": 668, "dir": null, "seq": 1, "sub": null, "ckey": "MUL", "expr": null, "rows": 2, "type": "FULLTEXT", "index": "ft", "table": "orders", "column": "memo", "engine": "InnoDB", "schema": "shop", "visible": "YES", "nonunique": 1}
{"t": "col", "age": 668, "dir": "A", "seq": 1, "sub": null, "ckey": null, "expr": "(`status` + 1)", "rows": 2, "type": "BTREE", "index": "idx_fn", "table": "orders", "column": null, "engine": "InnoDB", "schema": "shop", "visible": "YES", "nonunique": 1}
{"t": "col", "age": 668, "dir": "A", "seq": 1, "sub": null, "ckey": "MUL", "expr": null, "rows": 2, "type": "BTREE", "index": "idx_hid", "table": "orders", "column": "created_at", "engine": "InnoDB", "schema": "shop", "visible": "NO", "nonunique": 1}
{"t": "col", "age": 668, "dir": "A", "seq": 1, "sub": null, "ckey": "MUL", "expr": null, "rows": 2, "type": "BTREE", "index": "idx_memo", "table": "orders", "column": "memo", "engine": "InnoDB", "schema": "shop", "visible": "YES", "nonunique": 1}
{"t": "col", "age": 668, "dir": "A", "seq": 1, "sub": null, "ckey": "MUL", "expr": null, "rows": 2, "type": "BTREE", "index": "idx_status", "table": "orders", "column": "status", "engine": "InnoDB", "schema": "shop", "visible": "YES", "nonunique": 1}
{"t": "col", "age": 668, "dir": "A", "seq": 1, "sub": null, "ckey": "MUL", "expr": null, "rows": 2, "type": "BTREE", "index": "idx_user", "table": "orders", "column": "user_id", "engine": "InnoDB", "schema": "shop", "visible": "YES", "nonunique": 1}
{"t": "col", "age": 668, "dir": "A", "seq": 1, "sub": null, "ckey": "MUL", "expr": null, "rows": 2, "type": "BTREE", "index": "idx_user_created", "table": "orders", "column": "user_id", "engine": "InnoDB", "schema": "shop", "visible": "YES", "nonunique": 1}
{"t": "col", "age": 668, "dir": "A", "seq": 2, "sub": null, "ckey": "MUL", "expr": null, "rows": 2, "type": "BTREE", "index": "idx_user_created", "table": "orders", "column": "created_at", "engine": "InnoDB", "schema": "shop", "visible": "YES", "nonunique": 1}
{"t": "col", "age": 668, "dir": "A", "seq": 1, "sub": null, "ckey": "MUL", "expr": null, "rows": 2, "type": "BTREE", "index": "idx_user_created_desc", "table": "orders", "column": "user_id", "engine": "InnoDB", "schema": "shop", "visible": "YES", "nonunique": 1}
{"t": "col", "age": 668, "dir": "D", "seq": 2, "sub": null, "ckey": "MUL", "expr": null, "rows": 2, "type": "BTREE", "index": "idx_user_created_desc", "table": "orders", "column": "created_at", "engine": "InnoDB", "schema": "shop", "visible": "YES", "nonunique": 1}
{"t": "col", "age": 668, "dir": "A", "seq": 1, "sub": null, "ckey": "MUL", "expr": null, "rows": 2, "type": "BTREE", "index": "odd|`i", "table": "orders", "column": "odd`n\"\\\\x", "engine": "InnoDB", "schema": "shop", "visible": "YES", "nonunique": 1}
{"t": "col", "age": 668, "dir": "A", "seq": 1, "sub": null, "ckey": "PRI", "expr": null, "rows": 2, "type": "BTREE", "index": "PRIMARY", "table": "orders", "column": "id", "engine": "InnoDB", "schema": "shop", "visible": "YES", "nonunique": 0}
{"t": "col", "age": 690, "dir": "A", "seq": 1, "sub": null, "ckey": "UNI", "expr": null, "rows": 2, "type": "BTREE", "index": "idx_email", "table": "users", "column": "email", "engine": "InnoDB", "schema": "shop", "visible": "YES", "nonunique": 1}
{"t": "col", "age": 690, "dir": "A", "seq": 1, "sub": null, "ckey": "MUL", "expr": null, "rows": 2, "type": "BTREE", "index": "idx_name", "table": "users", "column": "name", "engine": "InnoDB", "schema": "shop", "visible": "YES", "nonunique": 1}
{"t": "col", "age": 690, "dir": "A", "seq": 1, "sub": 10, "ckey": "MUL", "expr": null, "rows": 2, "type": "BTREE", "index": "idx_name10", "table": "users", "column": "name", "engine": "InnoDB", "schema": "shop", "visible": "YES", "nonunique": 1}
{"t": "col", "age": 690, "dir": "A", "seq": 1, "sub": null, "ckey": "PRI", "expr": null, "rows": 2, "type": "BTREE", "index": "PRIMARY", "table": "users", "column": "id", "engine": "InnoDB", "schema": "shop", "visible": "YES", "nonunique": 0}
{"t": "col", "age": 690, "dir": "A", "seq": 1, "sub": null, "ckey": "UNI", "expr": null, "rows": 2, "type": "BTREE", "index": "uk_email", "table": "users", "column": "email", "engine": "InnoDB", "schema": "shop", "visible": "YES", "nonunique": 0}
{"t": "fk", "name": "shop.items.fk_o", "table": "items", "column": "order_id", "rtable": "orders", "schema": "shop", "rcolumn": "id", "rschema": "shop"}
{"t": "fk", "name": "shop.orders.fk_u", "table": "orders", "column": "user_id", "rtable": "users", "schema": "shop", "rcolumn": "id", "rschema": "shop"}
{"t": "end_structure"}
{"t": "usage", "lost": 0.0, "enabled": 1, "seconds": "691"}
{"n": 0, "t": "use", "index": "PRIMARY", "table": "users", "schema": "shop"}
{"n": 0, "t": "use", "index": "uk_email", "table": "users", "schema": "shop"}
{"n": 0, "t": "use", "index": "idx_email", "table": "users", "schema": "shop"}
{"n": 0, "t": "use", "index": "idx_name10", "table": "users", "schema": "shop"}
{"n": 0, "t": "use", "index": "idx_name", "table": "users", "schema": "shop"}
{"n": 0, "t": "use", "index": "PRIMARY", "table": "orders", "schema": "shop"}
{"n": 1, "t": "use", "index": "idx_user", "table": "orders", "schema": "shop"}
{"n": 0, "t": "use", "index": "idx_user_created", "table": "orders", "schema": "shop"}
{"n": 0, "t": "use", "index": "idx_user_created_desc", "table": "orders", "schema": "shop"}
{"n": 2, "t": "use", "index": "idx_status", "table": "orders", "schema": "shop"}
{"n": 0, "t": "use", "index": "idx_memo", "table": "orders", "schema": "shop"}
{"n": 0, "t": "use", "index": "odd|`i", "table": "orders", "schema": "shop"}
{"n": 0, "t": "use", "index": "idx_hid", "table": "orders", "schema": "shop"}
{"n": 0, "t": "use", "index": "idx_fn", "table": "orders", "schema": "shop"}
{"n": 0, "t": "use", "index": "ft", "table": "orders", "schema": "shop"}
{"n": 0, "t": "use", "index": "PRIMARY", "table": "items", "schema": "shop"}
{"n": 0, "t": "use", "index": "idx_order", "table": "items", "schema": "shop"}
{"n": 0, "t": "use", "index": "idx_sku", "table": "items", "schema": "shop"}
{"t": "end"}
SAMPLE
cat > "$T/PG.raw" <<'SAMPLE'
{"t" : "meta", "engine" : "pg", "version" : "17.10"}
{"t" : "idx", "oid" : "16392", "root" : "16392", "partitioned" : false, "schema" : "public", "table" : "users", "index" : "users_pkey", "unique" : true, "primary" : true, "valid" : true, "constraint" : "users_pkey", "fkref" : true, "fkcol" : false, "replident" : false, "cluster" : false, "excl" : false, "immediate" : true, "am" : "btree", "nkey" : 1, "cols" : ["id"], "opclass" : ["3124"], "coll" : ["0"], "opt" : ["0"], "attopt" : [""], "expr" : false, "pred" : null, "nnd" : "false", "rows" : 2000, "size" : 65536}
{"t" : "idx", "oid" : "16394", "root" : "16394", "partitioned" : false, "schema" : "public", "table" : "users", "index" : "users_email_key", "unique" : true, "primary" : false, "valid" : true, "constraint" : "users_email_key", "fkref" : false, "fkcol" : false, "replident" : false, "cluster" : false, "excl" : false, "immediate" : true, "am" : "btree", "nkey" : 1, "cols" : ["email"], "opclass" : ["3126"], "coll" : ["100"], "opt" : ["0"], "attopt" : [""], "expr" : false, "pred" : null, "nnd" : "false", "rows" : 2000, "size" : 81920}
{"t" : "idx", "oid" : "16396", "root" : "16396", "partitioned" : false, "schema" : "public", "table" : "users", "index" : "idx_email", "unique" : false, "primary" : false, "valid" : true, "constraint" : null, "fkref" : false, "fkcol" : false, "replident" : false, "cluster" : false, "excl" : false, "immediate" : true, "am" : "btree", "nkey" : 1, "cols" : ["email"], "opclass" : ["3126"], "coll" : ["100"], "opt" : ["0"], "attopt" : [""], "expr" : false, "pred" : null, "nnd" : "false", "rows" : 2000, "size" : 81920}
{"t" : "idx", "oid" : "16397", "root" : "16397", "partitioned" : false, "schema" : "public", "table" : "users", "index" : "idx_name", "unique" : false, "primary" : false, "valid" : true, "constraint" : null, "fkref" : false, "fkcol" : false, "replident" : false, "cluster" : false, "excl" : false, "immediate" : true, "am" : "btree", "nkey" : 1, "cols" : ["name"], "opclass" : ["3126"], "coll" : ["100"], "opt" : ["0"], "attopt" : [""], "expr" : false, "pred" : null, "nnd" : "false", "rows" : 2000, "size" : 81920}
{"t" : "idx", "oid" : "16398", "root" : "16398", "partitioned" : false, "schema" : "public", "table" : "users", "index" : "idx_name_pat", "unique" : false, "primary" : false, "valid" : true, "constraint" : null, "fkref" : false, "fkcol" : false, "replident" : false, "cluster" : false, "excl" : false, "immediate" : true, "am" : "btree", "nkey" : 1, "cols" : ["name"], "opclass" : ["4217"], "coll" : ["100"], "opt" : ["0"], "attopt" : [""], "expr" : false, "pred" : null, "nnd" : "false", "rows" : 2000, "size" : 81920}
{"t" : "idx", "oid" : "16399", "root" : "16399", "partitioned" : false, "schema" : "public", "table" : "users", "index" : "idx_name_live", "unique" : false, "primary" : false, "valid" : true, "constraint" : null, "fkref" : false, "fkcol" : false, "replident" : false, "cluster" : false, "excl" : false, "immediate" : true, "am" : "btree", "nkey" : 1, "cols" : ["name"], "opclass" : ["3126"], "coll" : ["100"], "opt" : ["0"], "attopt" : [""], "expr" : false, "pred" : "(NOT deleted)", "nnd" : "false", "rows" : 2000, "size" : 81920}
{"t" : "idx", "oid" : "16400", "root" : "16400", "partitioned" : false, "schema" : "public", "table" : "users", "index" : "idx_lower", "unique" : false, "primary" : false, "valid" : true, "constraint" : null, "fkref" : false, "fkcol" : false, "replident" : false, "cluster" : false, "excl" : false, "immediate" : true, "am" : "btree", "nkey" : 1, "cols" : ["lower(email)"], "opclass" : ["3126"], "coll" : ["100"], "opt" : ["0"], "attopt" : [""], "expr" : true, "pred" : null, "nnd" : "false", "rows" : 2000, "size" : 81920}
{"t" : "idx", "oid" : "16408", "root" : "16408", "partitioned" : false, "schema" : "public", "table" : "orders", "index" : "orders_pkey", "unique" : true, "primary" : true, "valid" : true, "constraint" : "orders_pkey", "fkref" : true, "fkcol" : false, "replident" : false, "cluster" : false, "excl" : false, "immediate" : true, "am" : "btree", "nkey" : 1, "cols" : ["id"], "opclass" : ["3124"], "coll" : ["0"], "opt" : ["0"], "attopt" : [""], "expr" : false, "pred" : null, "nnd" : "false", "rows" : 2000, "size" : 65536}
{"t" : "idx", "oid" : "16415", "root" : "16415", "partitioned" : false, "schema" : "public", "table" : "orders", "index" : "idx_user", "unique" : false, "primary" : false, "valid" : true, "constraint" : null, "fkref" : false, "fkcol" : true, "replident" : false, "cluster" : false, "excl" : false, "immediate" : true, "am" : "btree", "nkey" : 1, "cols" : ["user_id"], "opclass" : ["3124"], "coll" : ["0"], "opt" : ["0"], "attopt" : [""], "expr" : false, "pred" : null, "nnd" : "false", "rows" : 2000, "size" : 65536}
{"t" : "idx", "oid" : "16416", "root" : "16416", "partitioned" : false, "schema" : "public", "table" : "orders", "index" : "idx_user_created", "unique" : false, "primary" : false, "valid" : true, "constraint" : null, "fkref" : false, "fkcol" : true, "replident" : false, "cluster" : false, "excl" : false, "immediate" : true, "am" : "btree", "nkey" : 2, "cols" : ["user_id","created_at"], "opclass" : ["3124","3127"], "coll" : ["0","0"], "opt" : ["0","0"], "attopt" : ["",""], "expr" : false, "pred" : null, "nnd" : "false", "rows" : 2000, "size" : 81920}
{"t" : "idx", "oid" : "16417", "root" : "16417", "partitioned" : false, "schema" : "public", "table" : "orders", "index" : "idx_user_created_d", "unique" : false, "primary" : false, "valid" : true, "constraint" : null, "fkref" : false, "fkcol" : true, "replident" : false, "cluster" : false, "excl" : false, "immediate" : true, "am" : "btree", "nkey" : 2, "cols" : ["user_id","created_at"], "opclass" : ["3124","3127"], "coll" : ["0","0"], "opt" : ["0","3"], "attopt" : ["",""], "expr" : false, "pred" : null, "nnd" : "false", "rows" : 2000, "size" : 81920}
{"t" : "idx", "oid" : "16418", "root" : "16418", "partitioned" : false, "schema" : "public", "table" : "orders", "index" : "idx_st_inc", "unique" : false, "primary" : false, "valid" : true, "constraint" : null, "fkref" : false, "fkcol" : false, "replident" : false, "cluster" : false, "excl" : false, "immediate" : true, "am" : "btree", "nkey" : 1, "cols" : ["status","created_at"], "opclass" : ["1978"], "coll" : ["0"], "opt" : ["0"], "attopt" : ["",""], "expr" : false, "pred" : null, "nnd" : "false", "rows" : 2000, "size" : 114688}
{"t" : "idx", "oid" : "16419", "root" : "16419", "partitioned" : false, "schema" : "public", "table" : "orders", "index" : "idx_st", "unique" : false, "primary" : false, "valid" : true, "constraint" : null, "fkref" : false, "fkcol" : false, "replident" : false, "cluster" : false, "excl" : false, "immediate" : true, "am" : "btree", "nkey" : 1, "cols" : ["status"], "opclass" : ["1978"], "coll" : ["0"], "opt" : ["0"], "attopt" : [""], "expr" : false, "pred" : null, "nnd" : "false", "rows" : 2000, "size" : 49152}
{"t" : "idx", "oid" : "16420", "root" : "16420", "partitioned" : false, "schema" : "public", "table" : "orders", "index" : "idx_gin", "unique" : false, "primary" : false, "valid" : true, "constraint" : null, "fkref" : false, "fkcol" : false, "replident" : false, "cluster" : false, "excl" : false, "immediate" : true, "am" : "gin", "nkey" : 1, "cols" : ["note"], "opclass" : ["10090"], "coll" : ["0"], "opt" : ["0"], "attopt" : [""], "expr" : false, "pred" : null, "nnd" : "false", "rows" : 2000, "size" : 73728}
{"t" : "idx", "oid" : "16421", "root" : "16421", "partitioned" : false, "schema" : "public", "table" : "orders", "index" : "idx_gin2", "unique" : false, "primary" : false, "valid" : true, "constraint" : null, "fkref" : false, "fkcol" : false, "replident" : false, "cluster" : false, "excl" : false, "immediate" : true, "am" : "gin", "nkey" : 1, "cols" : ["note"], "opclass" : ["10091"], "coll" : ["0"], "opt" : ["0"], "attopt" : [""], "expr" : false, "pred" : null, "nnd" : "false", "rows" : 2000, "size" : 73728}
{"t" : "idx", "oid" : "16422", "root" : "16422", "partitioned" : false, "schema" : "public", "table" : "orders", "index" : "odd|\"i", "unique" : false, "primary" : false, "valid" : true, "constraint" : null, "fkref" : false, "fkcol" : false, "replident" : false, "cluster" : false, "excl" : false, "immediate" : true, "am" : "btree", "nkey" : 1, "cols" : ["created_at"], "opclass" : ["3127"], "coll" : ["0"], "opt" : ["0"], "attopt" : [""], "expr" : false, "pred" : null, "nnd" : "false", "rows" : 2000, "size" : 32768}
{"t" : "idx", "oid" : "16428", "root" : "16428", "partitioned" : false, "schema" : "public", "table" : "items", "index" : "items_pkey", "unique" : true, "primary" : true, "valid" : true, "constraint" : "items_pkey", "fkref" : false, "fkcol" : false, "replident" : false, "cluster" : false, "excl" : false, "immediate" : true, "am" : "btree", "nkey" : 1, "cols" : ["id"], "opclass" : ["3124"], "coll" : ["0"], "opt" : ["0"], "attopt" : [""], "expr" : false, "pred" : null, "nnd" : "false", "rows" : 0, "size" : 8192}
{"t" : "idx", "oid" : "16435", "root" : "16435", "partitioned" : false, "schema" : "public", "table" : "items", "index" : "idx_item_order", "unique" : false, "primary" : false, "valid" : true, "constraint" : null, "fkref" : false, "fkcol" : true, "replident" : false, "cluster" : false, "excl" : false, "immediate" : true, "am" : "btree", "nkey" : 1, "cols" : ["order_id"], "opclass" : ["3124"], "coll" : ["0"], "opt" : ["0"], "attopt" : [""], "expr" : false, "pred" : null, "nnd" : "false", "rows" : 0, "size" : 8192}
{"t" : "idx", "oid" : "16445", "root" : "16445", "partitioned" : true, "schema" : "public", "table" : "ev", "index" : "ev_k", "unique" : false, "primary" : false, "valid" : true, "constraint" : null, "fkref" : false, "fkcol" : false, "replident" : false, "cluster" : false, "excl" : false, "immediate" : true, "am" : "btree", "nkey" : 1, "cols" : ["k"], "opclass" : ["1978"], "coll" : ["0"], "opt" : ["0"], "attopt" : [""], "expr" : false, "pred" : null, "nnd" : "false", "rows" : 2000, "size" : 0}
{"t" : "idx", "oid" : "16446", "root" : "16445", "partitioned" : false, "schema" : "public", "table" : "ev1", "index" : "ev1_k_idx", "unique" : false, "primary" : false, "valid" : true, "constraint" : null, "fkref" : false, "fkcol" : false, "replident" : false, "cluster" : false, "excl" : false, "immediate" : true, "am" : "btree", "nkey" : 1, "cols" : ["k"], "opclass" : ["1978"], "coll" : ["0"], "opt" : ["0"], "attopt" : [""], "expr" : false, "pred" : null, "nnd" : "false", "rows" : 0, "size" : 8192}
{"t" : "idx", "oid" : "16447", "root" : "16445", "partitioned" : false, "schema" : "public", "table" : "ev2", "index" : "ev2_k_idx", "unique" : false, "primary" : false, "valid" : true, "constraint" : null, "fkref" : false, "fkcol" : false, "replident" : false, "cluster" : false, "excl" : false, "immediate" : true, "am" : "btree", "nkey" : 1, "cols" : ["k"], "opclass" : ["1978"], "coll" : ["0"], "opt" : ["0"], "attopt" : [""], "expr" : false, "pred" : null, "nnd" : "false", "rows" : 2000, "size" : 65536}
{"t" : "idx", "oid" : "16448", "root" : "16448", "partitioned" : true, "schema" : "public", "table" : "ev", "index" : "ev_k_at", "unique" : false, "primary" : false, "valid" : true, "constraint" : null, "fkref" : false, "fkcol" : false, "replident" : false, "cluster" : false, "excl" : false, "immediate" : true, "am" : "btree", "nkey" : 2, "cols" : ["k","at"], "opclass" : ["1978","3122"], "coll" : ["0","0"], "opt" : ["0","0"], "attopt" : ["",""], "expr" : false, "pred" : null, "nnd" : "false", "rows" : 2000, "size" : 0}
{"t" : "idx", "oid" : "16449", "root" : "16448", "partitioned" : false, "schema" : "public", "table" : "ev1", "index" : "ev1_k_at_idx", "unique" : false, "primary" : false, "valid" : true, "constraint" : null, "fkref" : false, "fkcol" : false, "replident" : false, "cluster" : false, "excl" : false, "immediate" : true, "am" : "btree", "nkey" : 2, "cols" : ["k","at"], "opclass" : ["1978","3122"], "coll" : ["0","0"], "opt" : ["0","0"], "attopt" : ["",""], "expr" : false, "pred" : null, "nnd" : "false", "rows" : 0, "size" : 8192}
{"t" : "idx", "oid" : "16450", "root" : "16448", "partitioned" : false, "schema" : "public", "table" : "ev2", "index" : "ev2_k_at_idx", "unique" : false, "primary" : false, "valid" : true, "constraint" : null, "fkref" : false, "fkcol" : false, "replident" : false, "cluster" : false, "excl" : false, "immediate" : true, "am" : "btree", "nkey" : 2, "cols" : ["k","at"], "opclass" : ["1978","3122"], "coll" : ["0","0"], "opt" : ["0","0"], "attopt" : ["",""], "expr" : false, "pred" : null, "nnd" : "false", "rows" : 2000, "size" : 65536}
{"t" : "idx", "oid" : "16451", "root" : "16451", "partitioned" : true, "schema" : "public", "table" : "ev", "index" : "ev_at", "unique" : false, "primary" : false, "valid" : true, "constraint" : null, "fkref" : false, "fkcol" : false, "replident" : false, "cluster" : false, "excl" : false, "immediate" : true, "am" : "btree", "nkey" : 1, "cols" : ["at"], "opclass" : ["3122"], "coll" : ["0"], "opt" : ["0"], "attopt" : [""], "expr" : false, "pred" : null, "nnd" : "false", "rows" : 2000, "size" : 0}
{"t" : "idx", "oid" : "16452", "root" : "16451", "partitioned" : false, "schema" : "public", "table" : "ev1", "index" : "ev1_at_idx", "unique" : false, "primary" : false, "valid" : true, "constraint" : null, "fkref" : false, "fkcol" : false, "replident" : false, "cluster" : false, "excl" : false, "immediate" : true, "am" : "btree", "nkey" : 1, "cols" : ["at"], "opclass" : ["3122"], "coll" : ["0"], "opt" : ["0"], "attopt" : [""], "expr" : false, "pred" : null, "nnd" : "false", "rows" : 0, "size" : 8192}
{"t" : "idx", "oid" : "16453", "root" : "16451", "partitioned" : false, "schema" : "public", "table" : "ev2", "index" : "ev2_at_idx", "unique" : false, "primary" : false, "valid" : true, "constraint" : null, "fkref" : false, "fkcol" : false, "replident" : false, "cluster" : false, "excl" : false, "immediate" : true, "am" : "btree", "nkey" : 1, "cols" : ["at"], "opclass" : ["3122"], "coll" : ["0"], "opt" : ["0"], "attopt" : [""], "expr" : false, "pred" : null, "nnd" : "false", "rows" : 2000, "size" : 32768}
{"t" : "idx", "oid" : "16465", "root" : "16465", "partitioned" : false, "schema" : "public", "table" : "dup", "index" : "uq_dup", "unique" : true, "primary" : false, "valid" : false, "constraint" : null, "fkref" : false, "fkcol" : false, "replident" : false, "cluster" : false, "excl" : false, "immediate" : true, "am" : "btree", "nkey" : 1, "cols" : ["a"], "opclass" : ["1978"], "coll" : ["0"], "opt" : ["0"], "attopt" : [""], "expr" : false, "pred" : null, "nnd" : "false", "rows" : 2, "size" : 0}
{"t" : "end_structure"}
{"t" : "usage", "enabled" : 1, "lost" : 0, "seconds" : 808}
{"t" : "use", "oid" : "16392", "n" : 2000}
{"t" : "use", "oid" : "16394", "n" : 0}
{"t" : "use", "oid" : "16396", "n" : 0}
{"t" : "use", "oid" : "16397", "n" : 0}
{"t" : "use", "oid" : "16398", "n" : 1}
{"t" : "use", "oid" : "16399", "n" : 0}
{"t" : "use", "oid" : "16400", "n" : 0}
{"t" : "use", "oid" : "16408", "n" : 0}
{"t" : "use", "oid" : "16415", "n" : 0}
{"t" : "use", "oid" : "16416", "n" : 0}
{"t" : "use", "oid" : "16417", "n" : 0}
{"t" : "use", "oid" : "16418", "n" : 0}
{"t" : "use", "oid" : "16419", "n" : 0}
{"t" : "use", "oid" : "16420", "n" : 0}
{"t" : "use", "oid" : "16421", "n" : 0}
{"t" : "use", "oid" : "16422", "n" : 0}
{"t" : "use", "oid" : "16428", "n" : 0}
{"t" : "use", "oid" : "16435", "n" : 0}
{"t" : "use", "oid" : "16446", "n" : 0}
{"t" : "use", "oid" : "16447", "n" : 0}
{"t" : "use", "oid" : "16449", "n" : 0}
{"t" : "use", "oid" : "16450", "n" : 0}
{"t" : "use", "oid" : "16452", "n" : 0}
{"t" : "use", "oid" : "16453", "n" : 1}
{"t" : "use", "oid" : "16465", "n" : 0}
{"t" : "end"}
SAMPLE
cat > "$T/PGADV.raw" <<'SAMPLE'
{"t" : "meta", "engine" : "pg", "version" : "17.10"}
{"t" : "idx", "oid" : "16568", "root" : "16568", "partitioned" : false, "schema" : "public", "table" : "e1", "index" : "e1_one_value", "unique" : false, "primary" : false, "valid" : true, "constraint" : "e1_one_value", "fkref" : false, "fkcol" : false, "replident" : false, "cluster" : false, "excl" : true, "immediate" : true, "am" : "btree", "nkey" : 1, "cols" : ["a"], "opclass" : ["1978"], "coll" : ["0"], "opt" : ["0"], "attopt" : [""], "expr" : false, "pred" : null, "nnd" : "false", "rows" : -1, "size" : 8192}
{"t" : "idx", "oid" : "16570", "root" : "16570", "partitioned" : false, "schema" : "public", "table" : "e1", "index" : "e1_ab", "unique" : false, "primary" : false, "valid" : true, "constraint" : null, "fkref" : false, "fkcol" : false, "replident" : false, "cluster" : false, "excl" : false, "immediate" : true, "am" : "btree", "nkey" : 2, "cols" : ["a","b"], "opclass" : ["1978","1978"], "coll" : ["0","0"], "opt" : ["0","0"], "attopt" : ["",""], "expr" : false, "pred" : null, "nnd" : "false", "rows" : -1, "size" : 8192}
{"t" : "idx", "oid" : "16576", "root" : "16576", "partitioned" : false, "schema" : "public", "table" : "e3", "index" : "e3_overlap", "unique" : false, "primary" : false, "valid" : true, "constraint" : "e3_overlap", "fkref" : false, "fkcol" : false, "replident" : false, "cluster" : false, "excl" : true, "immediate" : true, "am" : "gist", "nkey" : 1, "cols" : ["r"], "opclass" : ["10078"], "coll" : ["0"], "opt" : ["0"], "attopt" : [""], "expr" : false, "pred" : null, "nnd" : "false", "rows" : -1, "size" : 8192}
{"t" : "idx", "oid" : "16578", "root" : "16578", "partitioned" : false, "schema" : "public", "table" : "e3", "index" : "e3_adjacent", "unique" : false, "primary" : false, "valid" : true, "constraint" : "e3_adjacent", "fkref" : false, "fkcol" : false, "replident" : false, "cluster" : false, "excl" : true, "immediate" : true, "am" : "gist", "nkey" : 1, "cols" : ["r"], "opclass" : ["10078"], "coll" : ["0"], "opt" : ["0"], "attopt" : [""], "expr" : false, "pred" : null, "nnd" : "false", "rows" : -1, "size" : 8192}
{"t" : "idx", "oid" : "16586", "root" : "16586", "partitioned" : true, "schema" : "public", "table" : "pt", "index" : "pt_u", "unique" : true, "primary" : false, "valid" : true, "constraint" : null, "fkref" : false, "fkcol" : false, "replident" : false, "cluster" : false, "excl" : false, "immediate" : true, "am" : "btree", "nkey" : 1, "cols" : ["a"], "opclass" : ["1978"], "coll" : ["0"], "opt" : ["0"], "attopt" : [""], "expr" : false, "pred" : null, "nnd" : "false", "rows" : -1, "size" : 0}
{"t" : "idx", "oid" : "16588", "root" : "16588", "partitioned" : true, "schema" : "public", "table" : "pt", "index" : "pt_u2", "unique" : true, "primary" : false, "valid" : true, "constraint" : null, "fkref" : false, "fkcol" : false, "replident" : false, "cluster" : false, "excl" : false, "immediate" : true, "am" : "btree", "nkey" : 1, "cols" : ["a","b"], "opclass" : ["1978"], "coll" : ["0"], "opt" : ["0"], "attopt" : ["",""], "expr" : false, "pred" : null, "nnd" : "false", "rows" : -1, "size" : 0}
{"t" : "idx", "oid" : "16589", "root" : "16588", "partitioned" : false, "schema" : "public", "table" : "pt1", "index" : "pt1_a_b_idx", "unique" : true, "primary" : false, "valid" : true, "constraint" : null, "fkref" : false, "fkcol" : false, "replident" : false, "cluster" : false, "excl" : false, "immediate" : true, "am" : "btree", "nkey" : 1, "cols" : ["a","b"], "opclass" : ["1978"], "coll" : ["0"], "opt" : ["0"], "attopt" : ["",""], "expr" : false, "pred" : null, "nnd" : "false", "rows" : -1, "size" : 8192}
{"t" : "idx", "oid" : "16587", "root" : "16586", "partitioned" : false, "schema" : "public", "table" : "pt1", "index" : "pt1_a_idx", "unique" : true, "primary" : false, "valid" : true, "constraint" : null, "fkref" : false, "fkcol" : false, "replident" : true, "cluster" : false, "excl" : false, "immediate" : true, "am" : "btree", "nkey" : 1, "cols" : ["a"], "opclass" : ["1978"], "coll" : ["0"], "opt" : ["0"], "attopt" : [""], "expr" : false, "pred" : null, "nnd" : "false", "rows" : -1, "size" : 8192}
{"t" : "idx", "oid" : "16593", "root" : "16593", "partitioned" : false, "schema" : "public", "table" : "df", "index" : "df_u", "unique" : true, "primary" : false, "valid" : true, "constraint" : null, "fkref" : false, "fkcol" : false, "replident" : false, "cluster" : false, "excl" : false, "immediate" : true, "am" : "btree", "nkey" : 1, "cols" : ["a"], "opclass" : ["1978"], "coll" : ["0"], "opt" : ["0"], "attopt" : [""], "expr" : false, "pred" : null, "nnd" : "false", "rows" : -1, "size" : 8192}
{"t" : "idx", "oid" : "16594", "root" : "16594", "partitioned" : false, "schema" : "public", "table" : "df", "index" : "df_def", "unique" : true, "primary" : false, "valid" : true, "constraint" : "df_def", "fkref" : false, "fkcol" : false, "replident" : false, "cluster" : false, "excl" : false, "immediate" : false, "am" : "btree", "nkey" : 1, "cols" : ["a"], "opclass" : ["1978"], "coll" : ["0"], "opt" : ["0"], "attopt" : [""], "expr" : false, "pred" : null, "nnd" : "false", "rows" : -1, "size" : 8192}
{"t" : "idx", "oid" : "16600", "root" : "16600", "partitioned" : false, "schema" : "public", "table" : "parent", "index" : "parent_pkey", "unique" : true, "primary" : true, "valid" : true, "constraint" : "parent_pkey", "fkref" : true, "fkcol" : false, "replident" : false, "cluster" : false, "excl" : false, "immediate" : true, "am" : "btree", "nkey" : 1, "cols" : ["id"], "opclass" : ["1978"], "coll" : ["0"], "opt" : ["0"], "attopt" : [""], "expr" : false, "pred" : null, "nnd" : "false", "rows" : -1, "size" : 8192}
{"t" : "idx", "oid" : "16613", "root" : "16613", "partitioned" : true, "schema" : "public", "table" : "ch", "index" : "ch_pid", "unique" : false, "primary" : false, "valid" : true, "constraint" : null, "fkref" : false, "fkcol" : false, "replident" : false, "cluster" : false, "excl" : false, "immediate" : true, "am" : "btree", "nkey" : 1, "cols" : ["pid"], "opclass" : ["1978"], "coll" : ["0"], "opt" : ["0"], "attopt" : [""], "expr" : false, "pred" : null, "nnd" : "false", "rows" : -1, "size" : 0}
{"t" : "idx", "oid" : "16614", "root" : "16613", "partitioned" : false, "schema" : "public", "table" : "ch1", "index" : "ch1_pid_idx", "unique" : false, "primary" : false, "valid" : true, "constraint" : null, "fkref" : false, "fkcol" : true, "replident" : false, "cluster" : false, "excl" : false, "immediate" : true, "am" : "btree", "nkey" : 1, "cols" : ["pid"], "opclass" : ["1978"], "coll" : ["0"], "opt" : ["0"], "attopt" : [""], "expr" : false, "pred" : null, "nnd" : "false", "rows" : -1, "size" : 8192}
{"t" : "idx", "oid" : "16619", "root" : "16619", "partitioned" : false, "schema" : "public", "table" : "cl", "index" : "cl_ab", "unique" : false, "primary" : false, "valid" : true, "constraint" : null, "fkref" : false, "fkcol" : false, "replident" : false, "cluster" : false, "excl" : false, "immediate" : true, "am" : "btree", "nkey" : 2, "cols" : ["a","b"], "opclass" : ["1978","1978"], "coll" : ["0","0"], "opt" : ["0","0"], "attopt" : ["",""], "expr" : false, "pred" : null, "nnd" : "false", "rows" : -1, "size" : 8192}
{"t" : "idx", "oid" : "16618", "root" : "16618", "partitioned" : false, "schema" : "public", "table" : "cl", "index" : "cl_a", "unique" : false, "primary" : false, "valid" : true, "constraint" : null, "fkref" : false, "fkcol" : false, "replident" : false, "cluster" : true, "excl" : false, "immediate" : true, "am" : "btree", "nkey" : 1, "cols" : ["a"], "opclass" : ["1978"], "coll" : ["0"], "opt" : ["0"], "attopt" : [""], "expr" : false, "pred" : null, "nnd" : "false", "rows" : -1, "size" : 8192}
{"t" : "idx", "oid" : "16623", "root" : "16623", "partitioned" : false, "schema" : "public", "table" : "nn", "index" : "nn1", "unique" : true, "primary" : false, "valid" : true, "constraint" : null, "fkref" : false, "fkcol" : false, "replident" : false, "cluster" : false, "excl" : false, "immediate" : true, "am" : "btree", "nkey" : 1, "cols" : ["a"], "opclass" : ["1978"], "coll" : ["0"], "opt" : ["0"], "attopt" : [""], "expr" : false, "pred" : null, "nnd" : "false", "rows" : -1, "size" : 8192}
{"t" : "idx", "oid" : "16624", "root" : "16624", "partitioned" : false, "schema" : "public", "table" : "nn", "index" : "nn2", "unique" : true, "primary" : false, "valid" : true, "constraint" : null, "fkref" : false, "fkcol" : false, "replident" : false, "cluster" : false, "excl" : false, "immediate" : true, "am" : "btree", "nkey" : 1, "cols" : ["a"], "opclass" : ["1978"], "coll" : ["0"], "opt" : ["0"], "attopt" : [""], "expr" : false, "pred" : null, "nnd" : "true", "rows" : -1, "size" : 8192}
{"t" : "idx", "oid" : "16628", "root" : "16628", "partitioned" : false, "schema" : "public", "table" : "ok2", "index" : "ok_a", "unique" : false, "primary" : false, "valid" : true, "constraint" : null, "fkref" : false, "fkcol" : false, "replident" : false, "cluster" : false, "excl" : false, "immediate" : true, "am" : "btree", "nkey" : 1, "cols" : ["a"], "opclass" : ["1978"], "coll" : ["0"], "opt" : ["0"], "attopt" : [""], "expr" : false, "pred" : null, "nnd" : "false", "rows" : -1, "size" : 8192}
{"t" : "idx", "oid" : "16629", "root" : "16629", "partitioned" : false, "schema" : "public", "table" : "ok2", "index" : "ok_ab", "unique" : false, "primary" : false, "valid" : true, "constraint" : null, "fkref" : false, "fkcol" : false, "replident" : false, "cluster" : false, "excl" : false, "immediate" : true, "am" : "btree", "nkey" : 2, "cols" : ["a","b"], "opclass" : ["1978","1978"], "coll" : ["0","0"], "opt" : ["0","0"], "attopt" : ["",""], "expr" : false, "pred" : null, "nnd" : "false", "rows" : -1, "size" : 8192}
{"t" : "idx", "oid" : "16630", "root" : "16630", "partitioned" : false, "schema" : "public", "table" : "ok2", "index" : "ok_b", "unique" : false, "primary" : false, "valid" : true, "constraint" : null, "fkref" : false, "fkcol" : false, "replident" : false, "cluster" : false, "excl" : false, "immediate" : true, "am" : "btree", "nkey" : 1, "cols" : ["b"], "opclass" : ["1978"], "coll" : ["0"], "opt" : ["0"], "attopt" : [""], "expr" : false, "pred" : null, "nnd" : "false", "rows" : -1, "size" : 8192}
{"t" : "end_structure"}
{"t" : "usage", "enabled" : 1, "lost" : 0, "seconds" : 808}
{"t" : "use", "oid" : "16568", "n" : 0}
{"t" : "use", "oid" : "16570", "n" : 0}
{"t" : "use", "oid" : "16576", "n" : 0}
{"t" : "use", "oid" : "16578", "n" : 0}
{"t" : "use", "oid" : "16589", "n" : 0}
{"t" : "use", "oid" : "16587", "n" : 0}
{"t" : "use", "oid" : "16593", "n" : 0}
{"t" : "use", "oid" : "16594", "n" : 0}
{"t" : "use", "oid" : "16600", "n" : 0}
{"t" : "use", "oid" : "16614", "n" : 0}
{"t" : "use", "oid" : "16619", "n" : 0}
{"t" : "use", "oid" : "16618", "n" : 0}
{"t" : "use", "oid" : "16623", "n" : 0}
{"t" : "use", "oid" : "16624", "n" : 0}
{"t" : "use", "oid" : "16628", "n" : 0}
{"t" : "use", "oid" : "16629", "n" : 1}
{"t" : "use", "oid" : "16630", "n" : 1}
{"t" : "end"}
SAMPLE
cat > "$T/MYADV.raw" <<'SAMPLE'
{"t": "meta", "lctn": 0, "engine": "mysql", "version": "8.4.13"}
{"t": "col", "age": 54, "dir": "A", "seq": 1, "sub": null, "ckey": "PRI", "expr": null, "rows": 0, "type": "BTREE", "index": "aa_second", "table": "u", "column": "a", "engine": "InnoDB", "schema": "ixadv", "visible": "YES", "nonunique": 0}
{"t": "col", "age": 54, "dir": "A", "seq": 1, "sub": null, "ckey": "MUL", "expr": null, "rows": 0, "type": "BTREE", "index": "kb", "table": "u", "column": "b", "engine": "InnoDB", "schema": "ixadv", "visible": "YES", "nonunique": 1}
{"t": "col", "age": 54, "dir": "A", "seq": 1, "sub": null, "ckey": "PRI", "expr": null, "rows": 0, "type": "BTREE", "index": "zz_first", "table": "u", "column": "a", "engine": "InnoDB", "schema": "ixadv", "visible": "YES", "nonunique": 0}
{"t": "col", "age": 54, "dir": "A", "seq": 1, "sub": null, "ckey": "PRI", "expr": null, "rows": 1, "type": "BTREE", "index": "PRIMARY", "table": "v", "column": "id", "engine": "InnoDB", "schema": "ixadv", "visible": "YES", "nonunique": 0}
{"t": "col", "age": 54, "dir": "A", "seq": 1, "sub": null, "ckey": "UNI", "expr": null, "rows": 1, "type": "BTREE", "index": "u1", "table": "v", "column": "a", "engine": "InnoDB", "schema": "ixadv", "visible": "YES", "nonunique": 0}
{"t": "col", "age": 54, "dir": "A", "seq": 1, "sub": null, "ckey": "UNI", "expr": null, "rows": 1, "type": "BTREE", "index": "u2", "table": "v", "column": "a", "engine": "InnoDB", "schema": "ixadv", "visible": "YES", "nonunique": 0}
{"t": "fk", "name": "shop.items.fk_o", "table": "items", "column": "order_id", "rtable": "orders", "schema": "shop", "rcolumn": "id", "rschema": "shop"}
{"t": "fk", "name": "shop.orders.fk_u", "table": "orders", "column": "user_id", "rtable": "users", "schema": "shop", "rcolumn": "id", "rschema": "shop"}
{"t": "end_structure"}
{"t": "usage", "lost": 0.0, "enabled": 1, "seconds": "691"}
{"n": 0, "t": "use", "index": "zz_first", "table": "u", "schema": "ixadv"}
{"n": 0, "t": "use", "index": "aa_second", "table": "u", "schema": "ixadv"}
{"n": 1, "t": "use", "index": "kb", "table": "u", "schema": "ixadv"}
{"n": 0, "t": "use", "index": "PRIMARY", "table": "v", "schema": "ixadv"}
{"n": 1, "t": "use", "index": "u1", "table": "v", "schema": "ixadv"}
{"n": 0, "t": "use", "index": "u2", "table": "v", "schema": "ixadv"}
{"t": "end"}
SAMPLE
cat > "$T/MAADV.raw" <<'SAMPLE'
{"t": "meta", "engine": "mariadb", "version": "11.8.10-MariaDB-ubu2404", "lctn": 0}
{"t": "col", "schema": "ixadv", "table": "ov", "index": "PRIMARY", "nonunique": 0, "seq": 1, "column": "pk", "sub": null, "dir": "A", "type": "BTREE", "engine": "InnoDB", "rows": 0, "age": 54, "ckey": "PRI", "ignored": "NO"}
{"t": "col", "schema": "ixadv", "table": "ov", "index": "z_no_overlap", "nonunique": 0, "seq": 1, "column": "id", "sub": null, "dir": "A", "type": "BTREE", "engine": "InnoDB", "rows": 0, "age": 54, "ckey": "MUL", "ignored": "NO"}
{"t": "col", "schema": "ixadv", "table": "ov", "index": "a_plain", "nonunique": 0, "seq": 1, "column": "id", "sub": null, "dir": "A", "type": "BTREE", "engine": "InnoDB", "rows": 0, "age": 54, "ckey": "MUL", "ignored": "NO"}
{"t": "col", "schema": "ixadv", "table": "ov", "index": "z_no_overlap", "nonunique": 0, "seq": 3, "column": "s", "sub": null, "dir": "A", "type": "BTREE", "engine": "InnoDB", "rows": 0, "age": 54, "ckey": "", "ignored": "NO"}
{"t": "col", "schema": "ixadv", "table": "ov", "index": "a_plain", "nonunique": 0, "seq": 3, "column": "s", "sub": null, "dir": "A", "type": "BTREE", "engine": "InnoDB", "rows": 0, "age": 54, "ckey": "", "ignored": "NO"}
{"t": "col", "schema": "ixadv", "table": "ov", "index": "z_no_overlap", "nonunique": 0, "seq": 2, "column": "e", "sub": null, "dir": "A", "type": "BTREE", "engine": "InnoDB", "rows": 0, "age": 54, "ckey": "", "ignored": "NO"}
{"t": "col", "schema": "ixadv", "table": "ov", "index": "a_plain", "nonunique": 0, "seq": 2, "column": "e", "sub": null, "dir": "A", "type": "BTREE", "engine": "InnoDB", "rows": 0, "age": 54, "ckey": "", "ignored": "NO"}
{"t": "col", "schema": "ixadv", "table": "v", "index": "PRIMARY", "nonunique": 0, "seq": 1, "column": "id", "sub": null, "dir": "A", "type": "BTREE", "engine": "InnoDB", "rows": 1, "age": 54, "ckey": "PRI", "ignored": "NO"}
{"t": "col", "schema": "ixadv", "table": "v", "index": "u1", "nonunique": 0, "seq": 1, "column": "a", "sub": null, "dir": "A", "type": "BTREE", "engine": "InnoDB", "rows": 1, "age": 54, "ckey": "UNI", "ignored": "NO"}
{"t": "col", "schema": "ixadv", "table": "v", "index": "u2", "nonunique": 0, "seq": 1, "column": "a", "sub": null, "dir": "A", "type": "BTREE", "engine": "InnoDB", "rows": 1, "age": 54, "ckey": "UNI", "ignored": "NO"}
{"t": "col", "schema": "ixadv", "table": "h", "index": "k1", "nonunique": 1, "seq": 1, "column": "x", "sub": null, "dir": "A", "type": "BTREE", "engine": "InnoDB", "rows": 0, "age": 54, "ckey": "MUL", "ignored": "NO"}
{"t": "col", "schema": "ixadv", "table": "h", "index": "k2", "nonunique": 1, "seq": 1, "column": "x", "sub": null, "dir": "A", "type": "BTREE", "engine": "InnoDB", "rows": 0, "age": 54, "ckey": "MUL", "ignored": "NO"}
{"t": "col", "schema": "ixadv", "table": "u", "index": "zz_first", "nonunique": 0, "seq": 1, "column": "a", "sub": null, "dir": "A", "type": "BTREE", "engine": "InnoDB", "rows": 0, "age": 54, "ckey": "PRI", "ignored": "NO"}
{"t": "col", "schema": "ixadv", "table": "u", "index": "aa_second", "nonunique": 0, "seq": 1, "column": "a", "sub": null, "dir": "A", "type": "BTREE", "engine": "InnoDB", "rows": 0, "age": 54, "ckey": "PRI", "ignored": "NO"}
{"t": "col", "schema": "ixadv", "table": "u", "index": "kb", "nonunique": 1, "seq": 1, "column": "b", "sub": null, "dir": "A", "type": "BTREE", "engine": "InnoDB", "rows": 0, "age": 54, "ckey": "MUL", "ignored": "NO"}
{"t": "fk", "name": "shop.items.fk_o", "schema": "shop", "table": "items", "column": "order_id", "rschema": "shop", "rtable": "orders", "rcolumn": "id"}
{"t": "fk", "name": "shop.orders.fk_u", "schema": "shop", "table": "orders", "column": "user_id", "rschema": "shop", "rtable": "users", "rcolumn": "id"}
{"t": "end_structure"}
{"t": "usage", "enabled": 1, "lost": 0, "seconds": "691"}
{"t": "use", "schema": "ixadv", "table": "u", "index": "zz_first", "n": 0}
{"t": "use", "schema": "ixadv", "table": "u", "index": "aa_second", "n": 0}
{"t": "use", "schema": "ixadv", "table": "u", "index": "kb", "n": 0}
{"t": "use", "schema": "ixadv", "table": "v", "index": "PRIMARY", "n": 0}
{"t": "use", "schema": "ixadv", "table": "v", "index": "u1", "n": 1}
{"t": "use", "schema": "ixadv", "table": "v", "index": "u2", "n": 0}
{"t": "use", "schema": "ixadv", "table": "h", "index": "k1", "n": 0}
{"t": "use", "schema": "ixadv", "table": "h", "index": "k2", "n": 0}
{"t": "use", "schema": "ixadv", "table": "ov", "index": "PRIMARY", "n": 0}
{"t": "use", "schema": "ixadv", "table": "ov", "index": "z_no_overlap", "n": 0}
{"t": "use", "schema": "ixadv", "table": "ov", "index": "a_plain", "n": 0}
{"t": "end"}
SAMPLE

for f in MY PG PGADV MYADV MAADV; do aged "$T/$f.raw" > "$T/$f"; done

echo "Test: 打印查询"
for e in mysql pg; do
  run --sql "$e"; rc "--sql $e 退出 0" 0
  has "--sql $e 带两个结束标记" "'end_structure'"
  # MySQL 开头的 SET NAMES、SET SESSION 只影响本次会话；别的写操作和 SET GLOBAL 都不许有
  if printf '%s\n' "$OUT" | grep -vE '^SET (NAMES utf8mb4|SESSION sql_select_limit=[0-9]+, sql_big_selects=1);$' | grep -qiE '^ *(insert|update|delete|alter|drop|create|truncate|set|grant)\b'; then bad "--sql $e 只有查询"; else ok "--sql $e 只有查询"; fi
done

echo "Test: MySQL"
run "$T/MY"; rc "有发现退出 1" 1
has "唯一索引顶替同列普通索引" '| `shop.users` | `idx_email` (email) | `uk_email` (email) | 完全重复 |'
has "整列索引顶替前缀长度的" '| `idx_name10` (name(10)) | `idx_name` (name) | 键列相同，后者更全 |'
has "最左前缀" '| `shop.orders` | `idx_user` (user_id) | `idx_user_created` (user_id, created_at) | 最左前缀 |'
has "最左前缀提醒按主键排序" 'ORDER BY 主键'
no "降序不同不算重复" 'idx_user_created_desc` (user_id, created_at DESC) | `idx'
has "没用到" '| `shop.orders` | `idx_memo` (memo) |'
no "用过的不列" 'ALTER INDEX `idx_status`'
no "全文索引不当成没用到" 'ALTER INDEX `ft`'
has "全文索引说明不计数" '数据库不给这类索引计数'
has "函数索引显示表达式" '`status` + 1'
has "名字里的反引号按双写转义" 'ALTER INDEX `odd|``i` INVISIBLE;'
has "不可见的索引单独说明" '已经设为不可见的索引：`shop.orders` 的 `idx_hid`'
no "外键列的索引不列" 'ALTER INDEX `idx_order`'
has "外键列的索引有说明" '外键列上的索引有'
has "提醒 FORCE INDEX 写死名字" 'FORCE INDEX'
has "提醒从库" '这次只看了一个实例'
run "$T/MY.raw"; has "刚启动的库不判没用到" '**没用到的索引：无法判定**'; no "刚启动的库不给没用到的语句" 'ALTER INDEX `idx_memo`'
sed -E '/"orders"/s/"age": [0-9]+/"age": 60/' "$T/MY" > "$T/x"; run "$T/x"
has "改过结构的表统计从头算" '加删索引会把这张表的使用统计清零'
no "改过结构的表不判没用到" 'ALTER INDEX `idx_memo`'; has "别的表照常判" 'ALTER INDEX `idx_sku`'
sed -E 's/"n": [0-9]+/"n": 0/' "$T/MY" > "$T/x"; run "$T/x"; has "使用次数全是 0 判无法判定" '统计多半刚被清零'
sed -E 's/"enabled": 1/"enabled": 0/' "$T/MY" > "$T/x"; run "$T/x"; has "统计没开判无法判定" '使用统计没打开'
sed -E 's/"lost": [0-9.]+/"lost": 3/' "$T/MY" > "$T/x"; run "$T/x"; has "统计丢失判无法判定" '丢了一部分'
sed '/"usage"/,$d' "$T/MY" > "$T/x"; run "$T/x"; has "没有 performance_schema 权限：结构照查" '完全重复'; has "没有权限：使用情况无法判定" '权限不够或中途断开'
sed 's/8\.4\.[0-9]*/5.7.44/' "$T/MY" > "$T/x"; run "$T/x"; has "5.7 给 DROP INDEX" 'DROP INDEX `idx_user`;'; no "5.7 不给 INVISIBLE" 'INVISIBLE;'
# 被顶替的那个有人用、顶替者自己没用过：两个都列进可以删，就一个都不剩了
jq -c 'if .t == "use" and .index == "idx_user_created" then .n = 0 elif .t == "use" and .index == "idx_user" then .n = 9 elif .t == "fk" then empty else . end' "$T/MY" > "$T/x"
run "$T/x"; has "顶替者照样能顶替" '`idx_user` (user_id) | `idx_user_created`'; no "顶替者不再算没用到" 'ALTER INDEX `idx_user_created` INVISIBLE'

echo "Test: 主库 + 从库"
jq -c 'if .t == "use" and .index == "idx_memo" then .n = 5 else . end' "$T/MY" > "$T/rep"
run "$T/MY" "$T/rep"; no "从库在用的不算没用到" 'ALTER INDEX `idx_memo`'; has "说明已合并" '已合并 2 个实例'
run "$T/MY" "$T/MY.raw"; has "有一个实例时长不够就不判" '**没用到的索引：无法判定**'
jq -c 'if .index == "idx_user_created" and .t == "col" then .visible = "NO" else . end' "$T/MY" > "$T/rep"
run "$T/MY" "$T/rep"; no "从库上不可见的索引不能顶替别人" '`idx_user` (user_id) | `idx_user_created`'
run "$T/rep" "$T/MY"; no "与文件先后无关" '`idx_user` (user_id) | `idx_user_created`'
grep -v idx_sku "$T/MY" > "$T/rep"; run "$T/MY" "$T/rep"; rc "索引不一样退出 3" 3
run "$T/MY" "$T/PG"; rc "数据库类型不同退出 3" 3

echo "Test: PostgreSQL"
run "$T/PG"; rc "有发现退出 1" 1
has "唯一约束的索引顶替普通索引" '| `idx_email` (email) | `users_email_key` (email) | 完全重复 |'
has "INCLUDE 更全的顶替没有 INCLUDE 的" '| `idx_st` (status) | `idx_st_inc` (status) INCLUDE (created_at) | 键列相同，后者更全 |'
has "分区表只报最上层，不带 CONCURRENTLY" 'DROP INDEX "public"."ev_k";'
no "分区上的子索引不单独报" 'ev1_k_idx'
no "opclass 不同不算重复" '`idx_name_pat` (name text_pattern_ops) | `idx_name`'
no "部分索引不算被完整索引顶替" '`idx_name_live` (name) WHERE (NOT deleted) | `idx_name`'
has "表达式索引有提醒" '表达式索引还给优化器提供统计信息'
has "失效的索引" '- `public.dup`：`uq_dup` (a)'
has "名字里的双引号按双写转义" 'DROP INDEX CONCURRENTLY "public"."odd|""i";'
has "提醒查不出建索引的日期" 'PostgreSQL 查不出索引是哪天建的'

echo "Test: 照着删会出事的"
run "$T/PGADV"
has "普通的最左前缀照常报" '`ok_a` (a) | `ok_ab` (a, b)'
for i in e1_one_value e3_overlap e3_adjacent; do no "排他约束 $i 不列" "\"$i\";"; done
no "某个分区是复制标识，最上层索引不列" '"pt_u"'
no "立即检查的唯一索引不能换成可延迟的" '"df_u"'; no "可延迟约束也不能换成立即检查的" '"df_def"'
no "外键只建在某个分区上，索引也不列" '"ch_pid"'
no "CLUSTER 用的索引不列" '"cl_a"'
no "NULLS NOT DISTINCT 不同不算重复" '"nn'
run "$T/MYADV"
no "没有显式主键：当主键用的唯一索引不列" '`zz_first`'; no "同样条件的另一个也不列" '`aa_second`'
has "有主键的表，重复的唯一索引照常报" '`u2` (a) | `u1` (a) | 完全重复'
run "$T/MAADV"; rc "MariaDB 退出 1" 1
has "系统版本表也查" '`ixadv.h` | `k2` (x) | `k1` (x)'
no "WITHOUT OVERLAPS 不给删除语句" 'ALTER INDEX `z_no_overlap`'; no "与它同列的唯一索引也不给" 'ALTER INDEX `a_plain`'
has "改为提醒看建表语句" '带 `WITHOUT OVERLAPS` 的是在挡重叠时间段'
has "10.6 起用 IGNORED" 'ALTER INDEX `k2` IGNORED;'
sed 's/11\.8\.[0-9]*/10.5.29/' "$T/MAADV" > "$T/x"; run "$T/x"; no "10.5 不给 IGNORED" 'IGNORED;'; has "10.5 给 DROP INDEX" 'DROP INDEX `k2`;'

echo "Test: 干净的库"
jq -c 'select(.t != "col" or .index == "PRIMARY")' "$T/MY" | sed -E 's/"n":0/"n":3/' > "$T/x"
run "$T/x"; rc "没有问题退出 0" 0; has "明说没有发现" '没有发现重复、被覆盖或没用到的索引'
jq -c 'select(.t != "col" or .index == "PRIMARY")' "$T/MY.raw" | sed -E 's/"n":0/"n":3/' > "$T/x"
run "$T/x"; rc "结构没问题但时长不够退出 3" 3

echo "Test: 导出不对"
: > "$T/x"; run "$T/x"; rc "空文件退出 3" 3
sed '/end_structure/,$d' "$T/MY" > "$T/x"; run "$T/x"; rc "结构没导完退出 3" 3
{ cat "$T/MY"; echo 'ERROR 2013 (HY000): Lost connection'; } > "$T/x"; run "$T/x"; rc "夹着报错退出 3" 3
cat "$T/MY" "$T/MY" > "$T/x"; run "$T/x"; rc "两份拼在一起退出 3" 3
printf '| pdlc_index |\n| {"t": "meta"} |\n' > "$T/x"; run "$T/x"; rc "表格输出退出 3" 3; has "告诉怎么导" 'mysql -N -B -r'
jq -c 'select((.t == "col" and .index == "idx_user_created" and .seq == 1) | not)' "$T/MY" > "$T/x"; run "$T/x"; rc "索引缺列退出 3" 3
jq -c 'select(.t != "col")' "$T/MY" > "$T/x"; run "$T/x"; rc "一个索引都没有退出 3" 3
awk 'BEGIN { printf "\357\273\277pdlc_index\r\n" } { printf "%s\r\n", $0 }' "$T/MY" > "$T/x"; run "$T/x"; rc "BOM、CRLF、列名表头都认" 1; has "内容照常" '完全重复'
printf '\377\376{\000' > "$T/x"; run "$T/x"; rc "UTF-16 退出 3" 3; has "UTF-16 说明原因" 'PowerShell'

echo "Test: 第二轮对抗审查"
# 新版导出多了行数、权限、索引参数这几项；在 MySQL 5.7 / 8.4、MariaDB 10.5 / 11、PostgreSQL 12 / 17 上导过，这里从样本改出各种情形
run --sql mysql
has "MySQL：按 utf8mb4 导，中文名不变问号" 'SET NAMES utf8mb4;'
has "MySQL：不受 safe-updates 的行数限制" 'SET SESSION sql_select_limit=18446744073709551615'
has "MySQL：查 setup_actors" 'performance_schema.setup_actors'
has "MariaDB：启动时长从 information_schema 取" '/*M! information_schema.GLOBAL_STATUS */'
run --sql pg; has "PostgreSQL：后端被强杀后统计归零也看得出" 'pg_stat_archiver'
sed 's/idx_memo/idx_?/' "$T/MY" > "$T/x"; run "$T/x"; rc "名字里有 ? 退出 3" 3; has "说明是字符集" '字符集不对'
nc="$(grep -c '"t": "col"' "$T/MY")"; nf="$(grep -c '"t": "fk"' "$T/MY")"; nu="$(grep -c '"t": "use"' "$T/MY")"
sed -e "s/{\"t\": \"end_structure\"}/{\"t\":\"end_structure\",\"ncol\":$nc,\"nfk\":$nf}/" -e "s/{\"t\": \"end\"}/{\"t\":\"end\",\"nuse\":$nu}/" "$T/MY" > "$T/new"
run "$T/new"; rc "行数对得上照常分析" 1; has "使用情况照常判" '### 没用到的索引'
grep -v '"index": "idx_user_created", "table": "orders", "column": "created_at"' "$T/new" > "$T/x"; run "$T/x"; rc "少一行列定义退出 3" 3; has "说明被截断" '结果被截断'
grep -v '"t": "fk", "name": "shop.items' "$T/new" > "$T/x"; run "$T/x"; rc "少一行外键退出 3" 3
grep -v '"t": "use", "index": "idx_user",' "$T/new" > "$T/x"; run "$T/x"; has "少一行使用次数：不当成没用到" '使用统计的行数比库里的少'
no "少一行使用次数：不给没用到的清单" '### 没用到的索引'
# 权限只到单张表：看到的没问题，不等于库里没问题
jq -c 'select(.t != "col" or .index == "PRIMARY") | if .t == "meta" then .full = 0 else . end' "$T/MY" | sed -E 's/"n":0/"n":3/' > "$T/x"
run "$T/x"; rc "账号可能只看到部分表：没发现也退出 3" 3; has "提示权限" '可能只看到了一部分表'; no "不说没有发现" '没有发现重复'
sed 's/"full":0/"full":1/' "$T/x" > "$T/y"; run "$T/y"; rc "整库权限：没发现退出 0" 0
run "$T/MY" "$T/MY"; rc "同一份导出传两次退出 2" 2; has "说明内容一样" '内容完全一样'
# BRIN：pages_per_range 不同就不是重复
brin() { jq -cn --arg n "$1" --argjson o "$2" --argjson r "$3" '{t:"idx",oid:$n,root:$n,partitioned:false,schema:"public",table:"t",index:$n,unique:false,primary:false,valid:true,constraint:null,fkref:false,fkcol:false,replident:false,cluster:false,excl:false,immediate:true,am:"brin",nkey:1,cols:["d"],opclass:["1"],coll:["0"],opt:["0"],attopt:[""],expr:false,pred:null,nnd:"false",rows:9,size:8192} + (if $r then {relopts:$o} else {} end)'; }
pgx() { echo '{"t":"meta","engine":"pg","version":"17.1"}'; cat; echo '{"t":"end_structure"}'; echo '{"t":"usage","enabled":1,"lost":0,"seconds":9999999}'; for x in b1 b2; do echo "{\"t\":\"use\",\"oid\":\"$x\",\"n\":5}"; done; echo '{"t":"end"}'; }
{ brin b1 '["pages_per_range=2"]' true; brin b2 '["pages_per_range=128"]' true; } | pgx > "$T/x"; run "$T/x"; rc "BRIN 参数不同不算重复" 0
{ brin b1 '["pages_per_range=2"]' true; brin b2 '["pages_per_range=2"]' true; } | pgx > "$T/x"; run "$T/x"; rc "BRIN 参数相同算重复" 1
{ brin b1 '[]' false; brin b2 '[]' false; } | pgx > "$T/x"; run "$T/x"; rc "旧版导出没有 BRIN 参数：不算重复" 0
run "$T/MY"; has "提醒改表名也会清零" 'RENAME TABLE'

echo "Test: 参数"
run; rc "没给文件退出 2" 2
run "$T/none"; rc "文件不存在退出 2" 2
run --min-days 0 "$T/MY"; rc "天数不能是 0" 2
run --min-days abc "$T/MY"; rc "天数要是数字" 2
run --sql oracle; rc "不支持的数据库" 2
run --min-days 200 "$T/MY"; has "--min-days 生效" '不到 200 天'
jq -c 'if .t == "col" and .index == "idx_sku" then (range(0; 40) as $i | .index = "sku_\($i)" | .column = "c\($i)") else . end' "$T/MY" > "$T/x"
run "$T/x"; has "超过 30 个会说明还有多少" '个没列出，加 `--all` 看全部'; run --all "$T/x"; no "--all 全部列出" '个没列出'
before="$(cksum "$T/MY")"; run "$T/MY"; if [ "$before" = "$(cksum "$T/MY")" ]; then ok "不改输入文件"; else bad "不改输入文件"; fi

echo ""
echo "Final: $pass passed, $fail failed"
[ "$fail" -eq 0 ]
