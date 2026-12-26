#!/usr/bin/env bash
# shellcheck disable=SC2016  # 断言里的反引号是 Markdown 内容，不是命令替换
# 锁诊断脚本 bin/pdlc-locks.sh 的回归测试：MySQL 的 SHOW ENGINE INNODB STATUS 与错误日志、PostgreSQL 服务器日志
#
# 样本全部是真跑出来的输出，原样内嵌（只截掉与锁无关的段）：
#   MySQL 8.4（Docker 官方镜像，默认 REPEATABLE READ），两个会话各自 BEGIN 后交错执行，造出
#     · 加锁顺序相反：两个事务按相反顺序 UPDATE account 的 id = 1、2
#     · 条件列无索引：orders.order_no 没有索引，UPDATE … WHERE order_no = ? 全表扫描、逐行加 next-key 锁
#     · 插入意向锁等间隙锁：两个事务先 SELECT … FOR UPDATE 查不存在的 user_id（落在同一个间隙），再各自 INSERT
#     · 长事务与锁等待：一个事务改完一行后空闲（不提交），另一个事务等这行的锁，等待期间导出 TRANSACTIONS 段
#     · innodb_print_all_deadlocks 写进错误日志的死锁：log_error_verbosity = 3 与默认 2 各取一份
#   PostgreSQL 17（临时集群，lc_messages = 'C'，log_lock_waits = on，deadlock_timeout = 1s），造出
#     · 相反顺序更新两行的死锁；行锁等待；删父表行时外键检查等子表行（子表外键列无索引）；
#       插子表行时外键检查等父表行；ALTER TABLE 等 AccessExclusiveLock；lock_timeout 超时；
#       idle_in_transaction_session_timeout 断开连接；另有一份 lc_messages 为中文的日志
# 每条断言都用 /bin/bash（存在时）去跑脚本：它要在 macOS 自带的 bash 3.2 + BSD awk 下也对。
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

LK="$SCRIPT_DIR/bin/pdlc-locks.sh"
locks() { "$BASH_BIN" "$LK" "$@" 2>"$TMP/err"; }

# MySQL 8.4：条件列 order_no 无索引的死锁，SHOW ENGINE INNODB STATUS\G 全文
cat > "$TMP/my_noindex.txt" <<'SAMPLE_EOF'
*************************** 1. row ***************************
  Type: InnoDB
  Name: 
Status: 
=====================================
2026-12-19 09:09:09 281472164949760 INNODB MONITOR OUTPUT
=====================================
Per second averages calculated from the last 1 seconds
-----------------
BACKGROUND THREAD
-----------------
srv_master_thread loops: 4 srv_active, 0 srv_shutdown, 54 srv_idle
srv_master_thread log flush and writes: 0
----------
SEMAPHORES
----------
OS WAIT ARRAY INFO: reservation count 28
OS WAIT ARRAY INFO: signal count 23
RW-shared spins 0, rounds 0, OS waits 0
RW-excl spins 0, rounds 0, OS waits 0
RW-sx spins 0, rounds 0, OS waits 0
Spin rounds per wait: 0.00 RW-shared, 0.00 RW-excl, 0.00 RW-sx
------------------------
LATEST DETECTED DEADLOCK
------------------------
2026-12-19 09:09:09 281472074116864
*** (1) TRANSACTION:
TRANSACTION 1840, ACTIVE 1 sec fetching rows
mysql tables in use 1, locked 1
LOCK WAIT 3 lock struct(s), heap size 1128, 8 row lock(s), undo log entries 1
MySQL thread id 14, OS thread handle 281472163831552, query id 40 localhost root updating
UPDATE orders SET status = 'closed' WHERE order_no = 'A003'

*** (1) HOLDS THE LOCK(S):
RECORD LOCKS space id 3 page no 4 n bits 80 index PRIMARY of table `labdb`.`orders` trx id 1840 lock_mode X
Record lock, heap no 2 PHYSICAL RECORD: n_fields 6; compact format; info bits 0
 0: len 4; hex 80000001; asc     ;;
 1: len 6; hex 00000000071d; asc       ;;
 2: len 7; hex 820000010a0110; asc        ;;
 3: len 4; hex 41303031; asc A001;;
 4: len 3; hex 6e6577; asc new;;
 5: len 6; hex 800000000a00; asc       ;;

Record lock, heap no 3 PHYSICAL RECORD: n_fields 6; compact format; info bits 0
 0: len 4; hex 80000002; asc     ;;
 1: len 6; hex 00000000071d; asc       ;;
 2: len 7; hex 820000010a011d; asc        ;;
 3: len 4; hex 41303032; asc A002;;
 4: len 3; hex 6e6577; asc new;;
 5: len 6; hex 800000001400; asc       ;;

Record lock, heap no 5 PHYSICAL RECORD: n_fields 6; compact format; info bits 0
 0: len 4; hex 80000004; asc     ;;
 1: len 6; hex 00000000071d; asc       ;;
 2: len 7; hex 820000010a0137; asc       7;;
 3: len 4; hex 41303034; asc A004;;
 4: len 3; hex 6e6577; asc new;;
 5: len 6; hex 800000002800; asc     ( ;;

Record lock, heap no 6 PHYSICAL RECORD: n_fields 6; compact format; info bits 0
 0: len 4; hex 80000005; asc     ;;
 1: len 6; hex 00000000071d; asc       ;;
 2: len 7; hex 820000010a0144; asc       D;;
 3: len 4; hex 41303035; asc A005;;
 4: len 3; hex 6e6577; asc new;;
 5: len 6; hex 800000003200; asc     2 ;;

Record lock, heap no 7 PHYSICAL RECORD: n_fields 6; compact format; info bits 0
 0: len 4; hex 80000006; asc     ;;
 1: len 6; hex 00000000071d; asc       ;;
 2: len 7; hex 820000010a0151; asc       Q;;
 3: len 4; hex 41303036; asc A006;;
 4: len 3; hex 6e6577; asc new;;
 5: len 6; hex 800000003c00; asc     < ;;

Record lock, heap no 8 PHYSICAL RECORD: n_fields 6; compact format; info bits 0
 0: len 4; hex 80000007; asc     ;;
 1: len 6; hex 00000000071d; asc       ;;
 2: len 7; hex 820000010a015e; asc       ^;;
 3: len 4; hex 41303037; asc A007;;
 4: len 3; hex 6e6577; asc new;;
 5: len 6; hex 800000004600; asc     F ;;

Record lock, heap no 11 PHYSICAL RECORD: n_fields 6; compact format; info bits 0
 0: len 4; hex 80000003; asc     ;;
 1: len 6; hex 000000000730; asc      0;;
 2: len 7; hex 02000001230151; asc     # Q;;
 3: len 4; hex 41303033; asc A003;;
 4: len 6; hex 636c6f736564; asc closed;;
 5: len 6; hex 800000001e00; asc       ;;


*** (1) WAITING FOR THIS LOCK TO BE GRANTED:
RECORD LOCKS space id 3 page no 4 n bits 80 index PRIMARY of table `labdb`.`orders` trx id 1840 lock_mode X waiting
Record lock, heap no 10 PHYSICAL RECORD: n_fields 6; compact format; info bits 0
 0: len 4; hex 80000008; asc     ;;
 1: len 6; hex 00000000072f; asc      /;;
 2: len 7; hex 010000011c0240; asc       @;;
 3: len 4; hex 41303038; asc A008;;
 4: len 4; hex 70616964; asc paid;;
 5: len 6; hex 800000005000; asc     P ;;


*** (2) TRANSACTION:
TRANSACTION 1839, ACTIVE 2 sec starting index read
mysql tables in use 1, locked 1
LOCK WAIT 3 lock struct(s), heap size 1128, 2 row lock(s), undo log entries 1
MySQL thread id 13, OS thread handle 281472164949760, query id 41 localhost root updating
UPDATE orders SET status = 'paid' WHERE order_no = 'A001'

*** (2) HOLDS THE LOCK(S):
RECORD LOCKS space id 3 page no 4 n bits 80 index PRIMARY of table `labdb`.`orders` trx id 1839 lock_mode X locks rec but not gap
Record lock, heap no 10 PHYSICAL RECORD: n_fields 6; compact format; info bits 0
 0: len 4; hex 80000008; asc     ;;
 1: len 6; hex 00000000072f; asc      /;;
 2: len 7; hex 010000011c0240; asc       @;;
 3: len 4; hex 41303038; asc A008;;
 4: len 4; hex 70616964; asc paid;;
 5: len 6; hex 800000005000; asc     P ;;


*** (2) WAITING FOR THIS LOCK TO BE GRANTED:
RECORD LOCKS space id 3 page no 4 n bits 80 index PRIMARY of table `labdb`.`orders` trx id 1839 lock_mode X waiting
Record lock, heap no 2 PHYSICAL RECORD: n_fields 6; compact format; info bits 0
 0: len 4; hex 80000001; asc     ;;
 1: len 6; hex 00000000071d; asc       ;;
 2: len 7; hex 820000010a0110; asc        ;;
 3: len 4; hex 41303031; asc A001;;
 4: len 3; hex 6e6577; asc new;;
 5: len 6; hex 800000000a00; asc       ;;

*** WE ROLL BACK TRANSACTION (2)
------------
TRANSACTIONS
------------
Trx id counter 1843
Purge done for trx's n:o < 1843 undo n:o < 0 state: running but idle
History list length 14
LIST OF TRANSACTIONS FOR EACH SESSION:
---TRANSACTION 562947667524824, not started
0 lock struct(s), heap size 1128, 0 row lock(s)
---TRANSACTION 562947667524016, not started
0 lock struct(s), heap size 1128, 0 row lock(s)
---TRANSACTION 562947667523208, not started
0 lock struct(s), heap size 1128, 0 row lock(s)
--------
FILE I/O
--------
I/O thread 0 state: waiting for completed aio requests (insert buffer thread)
I/O thread 1 state: waiting for completed aio requests (read thread)
I/O thread 2 state: waiting for completed aio requests (read thread)
I/O thread 3 state: waiting for completed aio requests (read thread)
I/O thread 4 state: waiting for completed aio requests (read thread)
I/O thread 5 state: waiting for completed aio requests (read thread)
I/O thread 6 state: waiting for completed aio requests (write thread)
I/O thread 7 state: waiting for completed aio requests (write thread)
I/O thread 8 state: waiting for completed aio requests (write thread)
I/O thread 9 state: waiting for completed aio requests (write thread)
Pending normal aio reads: [0, 0, 0, 0, 0] , aio writes: [0, 0, 0, 0] ,
 ibuf aio reads:
Pending flushes (fsync) log: 0; buffer pool: 0
1042 OS file reads, 436 OS file writes, 152 OS fsyncs
0.00 reads/s, 0 avg bytes/read, 14.30 writes/s, 8.01 fsyncs/s
-------------------------------------
INSERT BUFFER AND ADAPTIVE HASH INDEX
-------------------------------------
Ibuf: size 1, free list len 0, seg size 2, 0 merges
merged operations:
 insert 0, delete mark 0, delete 0
discarded operations:
 insert 0, delete mark 0, delete 0
Hash table size 34679, node heap has 0 buffer(s)
Hash table size 34679, node heap has 0 buffer(s)
Hash table size 34679, node heap has 0 buffer(s)
Hash table size 34679, node heap has 0 buffer(s)
Hash table size 34679, node heap has 0 buffer(s)
Hash table size 34679, node heap has 0 buffer(s)
Hash table size 34679, node heap has 0 buffer(s)
Hash table size 34679, node heap has 0 buffer(s)
0.00 hash searches/s, 6.99 non-hash searches/s
---
LOG
---
Log capacity                 104857600
Log capacity used            104857600
Log sequence number          29585298
Log buffer assigned up to    29585298
Log buffer completed up to   29585298
Log written up to            29585298
Log flushed up to            29585298
Added dirty pages up to      29585298
Pages flushed up to          29582753
Last checkpoint at           29582753
Log minimum file id is       8
Log maximum file id is       9
101 log i/o's done, 5.50 log i/o's/second
----------------------
BUFFER POOL AND MEMORY
----------------------
Total large memory allocated 0
Dictionary memory allocated 525219
Buffer pool size   8192
Free buffers       7005
Database pages     1187
Old database pages 453
Modified db pages  6
Pending reads      0
Pending writes: LRU 0, flush list 0, single page 0
Pages made young 1, not young 0
0.00 youngs/s, 0.00 non-youngs/s
Pages read 1017, created 170, written 292
0.00 reads/s, 0.57 creates/s, 7.44 writes/s
Buffer pool hit rate 1000 / 1000, young-making rate 0 / 1000 not 0 / 1000
Pages read ahead 0.00/s, evicted without access 0.00/s, Random read ahead 0.00/s
LRU len: 1187, unzip_LRU len: 0
I/O sum[0]:cur[0], unzip sum[0]:cur[0]
--------------
ROW OPERATIONS
--------------
0 queries inside InnoDB, 0 queries in queue
0 read views open inside InnoDB
Process ID=1, Main thread ID=281472065662720 , state=sleeping
Number of rows inserted 15, updated 5, deleted 0, read 12
0.00 inserts/s, 2.00 updates/s, 0.00 deletes/s, 8.99 reads/s
Number of system rows inserted 61, updated 372, deleted 8, read 4874
0.00 inserts/s, 0.00 updates/s, 0.00 deletes/s, 0.00 reads/s
----------------------------
END OF INNODB MONITOR OUTPUT
============================

SAMPLE_EOF

# MySQL 8.4：相反顺序更新两行的死锁（截到 TRANSACTIONS 段为止）
cat > "$TMP/my_order.txt" <<'SAMPLE_EOF'
*************************** 1. row ***************************
  Type: InnoDB
  Name: 
Status: 
=====================================
2026-12-19 09:09:07 281472163831552 INNODB MONITOR OUTPUT
=====================================
Per second averages calculated from the last 11 seconds
-----------------
BACKGROUND THREAD
-----------------
srv_master_thread loops: 2 srv_active, 0 srv_shutdown, 54 srv_idle
srv_master_thread log flush and writes: 0
----------
SEMAPHORES
----------
OS WAIT ARRAY INFO: reservation count 28
OS WAIT ARRAY INFO: signal count 23
RW-shared spins 0, rounds 0, OS waits 0
RW-excl spins 0, rounds 0, OS waits 0
RW-sx spins 0, rounds 0, OS waits 0
Spin rounds per wait: 0.00 RW-shared, 0.00 RW-excl, 0.00 RW-sx
------------------------
LATEST DETECTED DEADLOCK
------------------------
2026-12-19 09:09:07 281472074116864
*** (1) TRANSACTION:
TRANSACTION 1833, ACTIVE 2 sec starting index read
mysql tables in use 1, locked 1
LOCK WAIT 3 lock struct(s), heap size 1128, 2 row lock(s), undo log entries 1
MySQL thread id 10, OS thread handle 281472164949760, query id 23 localhost root updating
UPDATE account SET balance = balance + 10 WHERE id = 2

*** (1) HOLDS THE LOCK(S):
RECORD LOCKS space id 2 page no 4 n bits 72 index PRIMARY of table `labdb`.`account` trx id 1833 lock_mode X locks rec but not gap
Record lock, heap no 2 PHYSICAL RECORD: n_fields 5; compact format; info bits 0
 0: len 4; hex 80000001; asc     ;;
 1: len 6; hex 000000000729; asc      );;
 2: len 7; hex 02000001220151; asc     " Q;;
 3: len 2; hex 7531; asc u1;;
 4: len 6; hex 800000005a00; asc     Z ;;


*** (1) WAITING FOR THIS LOCK TO BE GRANTED:
RECORD LOCKS space id 2 page no 4 n bits 72 index PRIMARY of table `labdb`.`account` trx id 1833 lock_mode X locks rec but not gap waiting
Record lock, heap no 3 PHYSICAL RECORD: n_fields 5; compact format; info bits 0
 0: len 4; hex 80000002; asc     ;;
 1: len 6; hex 00000000072a; asc      *;;
 2: len 7; hex 01000001200151; asc       Q;;
 3: len 2; hex 7532; asc u2;;
 4: len 6; hex 800000005f00; asc     _ ;;


*** (2) TRANSACTION:
TRANSACTION 1834, ACTIVE 1 sec starting index read
mysql tables in use 1, locked 1
LOCK WAIT 3 lock struct(s), heap size 1128, 2 row lock(s), undo log entries 1
MySQL thread id 11, OS thread handle 281472163831552, query id 24 localhost root updating
UPDATE account SET balance = balance + 5 WHERE id = 1

*** (2) HOLDS THE LOCK(S):
RECORD LOCKS space id 2 page no 4 n bits 72 index PRIMARY of table `labdb`.`account` trx id 1834 lock_mode X locks rec but not gap
Record lock, heap no 3 PHYSICAL RECORD: n_fields 5; compact format; info bits 0
 0: len 4; hex 80000002; asc     ;;
 1: len 6; hex 00000000072a; asc      *;;
 2: len 7; hex 01000001200151; asc       Q;;
 3: len 2; hex 7532; asc u2;;
 4: len 6; hex 800000005f00; asc     _ ;;


*** (2) WAITING FOR THIS LOCK TO BE GRANTED:
RECORD LOCKS space id 2 page no 4 n bits 72 index PRIMARY of table `labdb`.`account` trx id 1834 lock_mode X locks rec but not gap waiting
Record lock, heap no 2 PHYSICAL RECORD: n_fields 5; compact format; info bits 0
 0: len 4; hex 80000001; asc     ;;
 1: len 6; hex 000000000729; asc      );;
 2: len 7; hex 02000001220151; asc     " Q;;
 3: len 2; hex 7531; asc u1;;
 4: len 6; hex 800000005a00; asc     Z ;;

*** WE ROLL BACK TRANSACTION (2)
------------
TRANSACTIONS
------------
Trx id counter 1839
Purge done for trx's n:o < 1839 undo n:o < 0 state: running but idle
History list length 12
LIST OF TRANSACTIONS FOR EACH SESSION:
---TRANSACTION 562947667524824, not started
0 lock struct(s), heap size 1128, 0 row lock(s)
---TRANSACTION 562947667524016, not started
0 lock struct(s), heap size 1128, 0 row lock(s)
---TRANSACTION 562947667523208, not started
0 lock struct(s), heap size 1128, 0 row lock(s)
----------------------------
END OF INNODB MONITOR OUTPUT
============================
SAMPLE_EOF

# MySQL 8.4：插入意向锁等间隙锁的死锁 + 空闲长事务 + 锁等待（截到 TRANSACTIONS 段为止）
cat > "$TMP/my_longtx.txt" <<'SAMPLE_EOF'
*************************** 1. row ***************************
  Type: InnoDB
  Name: 
Status: 
=====================================
2026-12-19 09:10:13 281472164949760 INNODB MONITOR OUTPUT
=====================================
Per second averages calculated from the last 2 seconds
-----------------
BACKGROUND THREAD
-----------------
srv_master_thread loops: 8 srv_active, 0 srv_shutdown, 114 srv_idle
srv_master_thread log flush and writes: 0
----------
SEMAPHORES
----------
OS WAIT ARRAY INFO: reservation count 28
OS WAIT ARRAY INFO: signal count 23
RW-shared spins 0, rounds 0, OS waits 0
RW-excl spins 0, rounds 0, OS waits 0
RW-sx spins 0, rounds 0, OS waits 0
Spin rounds per wait: 0.00 RW-shared, 0.00 RW-excl, 0.00 RW-sx
------------------------
LATEST DETECTED DEADLOCK
------------------------
2026-12-19 09:09:10 281472074116864
*** (1) TRANSACTION:
TRANSACTION 1843, ACTIVE 1 sec inserting
mysql tables in use 1, locked 1
LOCK WAIT 3 lock struct(s), heap size 1128, 2 row lock(s), undo log entries 1
MySQL thread id 16, OS thread handle 281472163831552, query id 59 localhost root update
INSERT INTO coupon (user_id, code) VALUES (25, 'c25')

*** (1) HOLDS THE LOCK(S):
RECORD LOCKS space id 4 page no 5 n bits 72 index idx_user of table `labdb`.`coupon` trx id 1843 lock_mode X locks gap before rec
Record lock, heap no 4 PHYSICAL RECORD: n_fields 2; compact format; info bits 0
 0: len 4; hex 8000001e; asc     ;;
 1: len 4; hex 80000003; asc     ;;


*** (1) WAITING FOR THIS LOCK TO BE GRANTED:
RECORD LOCKS space id 4 page no 5 n bits 72 index idx_user of table `labdb`.`coupon` trx id 1843 lock_mode X locks gap before rec insert intention waiting
Record lock, heap no 4 PHYSICAL RECORD: n_fields 2; compact format; info bits 0
 0: len 4; hex 8000001e; asc     ;;
 1: len 4; hex 80000003; asc     ;;


*** (2) TRANSACTION:
TRANSACTION 1844, ACTIVE 1 sec inserting
mysql tables in use 1, locked 1
LOCK WAIT 3 lock struct(s), heap size 1128, 2 row lock(s), undo log entries 1
MySQL thread id 17, OS thread handle 281472164949760, query id 60 localhost root update
INSERT INTO coupon (user_id, code) VALUES (26, 'c26')

*** (2) HOLDS THE LOCK(S):
RECORD LOCKS space id 4 page no 5 n bits 72 index idx_user of table `labdb`.`coupon` trx id 1844 lock_mode X locks gap before rec
Record lock, heap no 4 PHYSICAL RECORD: n_fields 2; compact format; info bits 0
 0: len 4; hex 8000001e; asc     ;;
 1: len 4; hex 80000003; asc     ;;


*** (2) WAITING FOR THIS LOCK TO BE GRANTED:
RECORD LOCKS space id 4 page no 5 n bits 72 index idx_user of table `labdb`.`coupon` trx id 1844 lock_mode X locks gap before rec insert intention waiting
Record lock, heap no 4 PHYSICAL RECORD: n_fields 2; compact format; info bits 0
 0: len 4; hex 8000001e; asc     ;;
 1: len 4; hex 80000003; asc     ;;

*** WE ROLL BACK TRANSACTION (2)
------------
TRANSACTIONS
------------
Trx id counter 1855
Purge done for trx's n:o < 1853 undo n:o < 0 state: running but idle
History list length 2
LIST OF TRANSACTIONS FOR EACH SESSION:
---TRANSACTION 562947667526440, not started
0 lock struct(s), heap size 1128, 0 row lock(s)
---TRANSACTION 562947667524016, not started
0 lock struct(s), heap size 1128, 0 row lock(s)
---TRANSACTION 562947667523208, not started
0 lock struct(s), heap size 1128, 0 row lock(s)
---TRANSACTION 1854, ACTIVE 13 sec starting index read
mysql tables in use 1, locked 1
LOCK WAIT 4 lock struct(s), heap size 1128, 2 row lock(s)
MySQL thread id 23, OS thread handle 281472163831552, query id 96 localhost root updating
UPDATE account SET balance = 0 WHERE id = 3
------- TRX HAS BEEN WAITING 13 SEC FOR THIS LOCK TO BE GRANTED:
RECORD LOCKS space id 2 page no 4 n bits 72 index PRIMARY of table `labdb`.`account` trx id 1854 lock_mode X locks rec but not gap waiting
Record lock, heap no 6 PHYSICAL RECORD: n_fields 5; compact format; info bits 0
 0: len 4; hex 80000003; asc     ;;
 1: len 6; hex 000000000736; asc      6;;
 2: len 7; hex 02000001120759; asc       Y;;
 3: len 4; hex 686f6c64; asc hold;;
 4: len 6; hex 800000000000; asc       ;;

------------------
---TRANSACTION 1853, ACTIVE 13 sec
2 lock struct(s), heap size 1128, 1 row lock(s)
MySQL thread id 22, OS thread handle 281472162713344, query id 90 localhost root
----------------------------
END OF INNODB MONITOR OUTPUT
============================
SAMPLE_EOF

# MySQL 8.4：mysql -e "SHOW ENGINE INNODB STATUS"（不带 \G，整段在一行里，换行是字面的 \n）
cat > "$TMP/my_batch.txt" <<'SAMPLE_EOF'
Type	Name	Status
InnoDB		\n=====================================\n2026-12-19 09:10:47 281472164949760 INNODB MONITOR OUTPUT\n=====================================\nPer second averages calculated from the last 33 seconds\n-----------------\nBACKGROUND THREAD\n-----------------\nsrv_master_thread loops: 8 srv_active, 0 srv_shutdown, 147 srv_idle\nsrv_master_thread log flush and writes: 0\n----------\nSEMAPHORES\n----------\nOS WAIT ARRAY INFO: reservation count 29\nOS WAIT ARRAY INFO: signal count 24\nRW-shared spins 0, rounds 0, OS waits 0\nRW-excl spins 0, rounds 0, OS waits 0\nRW-sx spins 0, rounds 0, OS waits 0\nSpin rounds per wait: 0.00 RW-shared, 0.00 RW-excl, 0.00 RW-sx\n------------------------\nLATEST DETECTED DEADLOCK\n------------------------\n2026-12-19 09:09:10 281472074116864\n*** (1) TRANSACTION:\nTRANSACTION 1843, ACTIVE 1 sec inserting\nmysql tables in use 1, locked 1\nLOCK WAIT 3 lock struct(s), heap size 1128, 2 row lock(s), undo log entries 1\nMySQL thread id 16, OS thread handle 281472163831552, query id 59 localhost root update\nINSERT INTO coupon (user_id, code) VALUES (25, 'c25')\n\n*** (1) HOLDS THE LOCK(S):\nRECORD LOCKS space id 4 page no 5 n bits 72 index idx_user of table `labdb`.`coupon` trx id 1843 lock_mode X locks gap before rec\nRecord lock, heap no 4 PHYSICAL RECORD: n_fields 2; compact format; info bits 0\n 0: len 4; hex 8000001e; asc     ;;\n 1: len 4; hex 80000003; asc     ;;\n\n\n*** (1) WAITING FOR THIS LOCK TO BE GRANTED:\nRECORD LOCKS space id 4 page no 5 n bits 72 index idx_user of table `labdb`.`coupon` trx id 1843 lock_mode X locks gap before rec insert intention waiting\nRecord lock, heap no 4 PHYSICAL RECORD: n_fields 2; compact format; info bits 0\n 0: len 4; hex 8000001e; asc     ;;\n 1: len 4; hex 80000003; asc     ;;\n\n\n*** (2) TRANSACTION:\nTRANSACTION 1844, ACTIVE 1 sec inserting\nmysql tables in use 1, locked 1\nLOCK WAIT 3 lock struct(s), heap size 1128, 2 row lock(s), undo log entries 1\nMySQL thread id 17, OS thread handle 281472164949760, query id 60 localhost root update\nINSERT INTO coupon (user_id, code) VALUES (26, 'c26')\n\n*** (2) HOLDS THE LOCK(S):\nRECORD LOCKS space id 4 page no 5 n bits 72 index idx_user of table `labdb`.`coupon` trx id 1844 lock_mode X locks gap before rec\nRecord lock, heap no 4 PHYSICAL RECORD: n_fields 2; compact format; info bits 0\n 0: len 4; hex 8000001e; asc     ;;\n 1: len 4; hex 80000003; asc     ;;\n\n\n*** (2) WAITING FOR THIS LOCK TO BE GRANTED:\nRECORD LOCKS space id 4 page no 5 n bits 72 index idx_user of table `labdb`.`coupon` trx id 1844 lock_mode X locks gap before rec insert intention waiting\nRecord lock, heap no 4 PHYSICAL RECORD: n_fields 2; compact format; info bits 0\n 0: len 4; hex 8000001e; asc     ;;\n 1: len 4; hex 80000003; asc     ;;\n\n*** WE ROLL BACK TRANSACTION (2)\n------------\nTRANSACTIONS\n------------\nTrx id counter 1855\nPurge done for trx's n:o < 1853 undo n:o < 0 state: running but idle\nHistory list length 2\nLIST OF TRANSACTIONS FOR EACH SESSION:\n---TRANSACTION 562947667524824, not started\n0 lock struct(s), heap size 1128, 0 row lock(s)\n---TRANSACTION 562947667524016, not started\n0 lock struct(s), heap size 1128, 0 row lock(s)\n---TRANSACTION 562947667523208, not started\n0 lock struct(s), heap size 1128, 0 row lock(s)\n--------\nFILE I/O\n--------\nI/O thread 0 state: waiting for completed aio requests (insert buffer thread)\nI/O thread 1 state: waiting for completed aio requests (read thread)\nI/O thread 2 state: waiting for completed aio requests (read thread)\nI/O thread 3 state: waiting for completed aio requests (read thread)\nI/O thread 4 state: waiting for completed aio requests (read thread)\nI/O thread 5 state: waiting for completed aio requests (read thread)\nI/O thread 6 state: waiting for completed aio requests (write thread)\nI/O thread 7 state: waiting for completed aio requests (write thread)\nI/O thread 8 state: waiting for completed aio requests (write thread)\nI/O thread 9 state: waiting for completed aio requests (write thread)\nPending normal aio reads: [0, 0, 0, 0, 0] , aio writes: [0, 0, 0, 0] ,\n ibuf aio reads:\nPending flushes (fsync) log: 0; buffer pool: 0\n1042 OS file reads, 554 OS file writes, 216 OS fsyncs\n0.00 reads/s, 0 avg bytes/read, 0.00 writes/s, 0.00 fsyncs/s\n-------------------------------------\nINSERT BUFFER AND ADAPTIVE HASH INDEX\n-------------------------------------\nIbuf: size 1, free list len 0, seg size 2, 0 merges\nmerged operations:\n insert 0, delete mark 0, delete 0\ndiscarded operations:\n insert 0, delete mark 0, delete 0\nHash table size 34679, node heap has 0 buffer(s)\nHash table size 34679, node heap has 0 buffer(s)\nHash table size 34679, node heap has 0 buffer(s)\nHash table size 34679, node heap has 0 buffer(s)\nHash table size 34679, node heap has 0 buffer(s)\nHash table size 34679, node heap has 0 buffer(s)\nHash table size 34679, node heap has 0 buffer(s)\nHash table size 34679, node heap has 0 buffer(s)\n0.00 hash searches/s, 0.00 non-hash searches/s\n---\nLOG\n---\nLog capacity                 104857600\nLog capacity used            104857600\nLog sequence number          29591477\nLog buffer assigned up to    29591477\nLog buffer completed up to   29591477\nLog written up to            29591477\nLog flushed up to            29591477\nAdded dirty pages up to      29591477\nPages flushed up to          29591477\nLast checkpoint at           29591477\nLog minimum file id is       8\nLog maximum file id is       9\n128 log i/o's done, 0.00 log i/o's/second\n----------------------\nBUFFER POOL AND MEMORY\n----------------------\nTotal large memory allocated 0\nDictionary memory allocated 525219\nBuffer pool size   8192\nFree buffers       7003\nDatabase pages     1189\nOld database pages 453\nModified db pages  0\nPending reads      0\nPending writes: LRU 0, flush list 0, single page 0\nPages made young 1, not young 0\n0.00 youngs/s, 0.00 non-youngs/s\nPages read 1017, created 172, written 363\n0.00 reads/s, 0.00 creates/s, 0.00 writes/s\nBuffer pool hit rate 1000 / 1000, young-making rate 0 / 1000 not 0 / 1000\nPages read ahead 0.00/s, evicted without access 0.00/s, Random read ahead 0.00/s\nLRU len: 1189, unzip_LRU len: 0\nI/O sum[0]:cur[0], unzip sum[0]:cur[0]\n--------------\nROW OPERATIONS\n--------------\n0 queries inside InnoDB, 0 queries in queue\n0 read views open inside InnoDB\nProcess ID=1, Main thread ID=281472065662720 , state=sleeping\nNumber of rows inserted 16, updated 7, deleted 0, read 18\n0.00 inserts/s, 0.00 updates/s, 0.00 deletes/s, 0.03 reads/s\nNumber of system rows inserted 61, updated 372, deleted 8, read 4874\n0.00 inserts/s, 0.00 updates/s, 0.00 deletes/s, 0.00 reads/s\n----------------------------\nEND OF INNODB MONITOR OUTPUT\n============================\n
SAMPLE_EOF

# MySQL 8.4：重启后没有死锁、没有活跃事务（截到 TRANSACTIONS 段为止）
cat > "$TMP/my_clean.txt" <<'SAMPLE_EOF'
*************************** 1. row ***************************
  Type: InnoDB
  Name: 
Status: 
=====================================
2026-12-19 09:19:37 281473037364992 INNODB MONITOR OUTPUT
=====================================
Per second averages calculated from the last 11 seconds
-----------------
BACKGROUND THREAD
-----------------
srv_master_thread loops: 1 srv_active, 0 srv_shutdown, 10 srv_idle
srv_master_thread log flush and writes: 0
----------
SEMAPHORES
----------
OS WAIT ARRAY INFO: reservation count 23
OS WAIT ARRAY INFO: signal count 20
RW-shared spins 0, rounds 0, OS waits 0
RW-excl spins 0, rounds 0, OS waits 0
RW-sx spins 0, rounds 0, OS waits 0
Spin rounds per wait: 0.00 RW-shared, 0.00 RW-excl, 0.00 RW-sx
------------
TRANSACTIONS
------------
Trx id counter 2316
Purge done for trx's n:o < 2313 undo n:o < 0 state: running but idle
History list length 4
LIST OF TRANSACTIONS FOR EACH SESSION:
---TRANSACTION 562948175854808, not started
0 lock struct(s), heap size 1128, 0 row lock(s)
---TRANSACTION 562948175854000, not started
0 lock struct(s), heap size 1128, 0 row lock(s)
---TRANSACTION 562948175853192, not started
0 lock struct(s), heap size 1128, 0 row lock(s)
----------------------------
END OF INNODB MONITOR OUTPUT
============================
SAMPLE_EOF

# MySQL 8.4 错误日志：innodb_print_all_deadlocks = ON、log_error_verbosity = 3，两次死锁
cat > "$TMP/my_err_v3.log" <<'SAMPLE_EOF'

2026-12-19T09:14:21.531448Z 0 [Note] [MY-012468] [InnoDB] Transactions deadlock detected, dumping detailed information.
2026-12-19T09:14:21.531600Z 0 [Note] [MY-012469] [InnoDB]  *** (1) TRANSACTION: 
TRANSACTION 1867, ACTIVE 2 sec starting index read
mysql tables in use 1, locked 1
LOCK WAIT 3 lock struct(s), heap size 1128, 2 row lock(s), undo log entries 1
MySQL thread id 33, OS thread handle 281472163831552, query id 161 localhost root updating
UPDATE account SET balance = balance + 10 WHERE id = 2
2026-12-19T09:14:21.531641Z 0 [Note] [MY-012469] [InnoDB]  *** (1) HOLDS THE LOCK(S): 
RECORD LOCKS space id 2 page no 4 n bits 72 index PRIMARY of table `labdb`.`account` trx id 1867 lock_mode X locks rec but not gap
Record lock, heap no 2 PHYSICAL RECORD: n_fields 5; compact format; info bits 0
 0: len 4; hex 80000001; asc     ;;
 1: len 6; hex 00000000074b; asc      K;;
 2: len 7; hex 02000001270151; asc     ' Q;;
 3: len 2; hex 7531; asc u1;;
 4: len 6; hex 800000004600; asc     F ;;

2026-12-19T09:14:21.531726Z 0 [Note] [MY-012469] [InnoDB]  *** (1) WAITING FOR THIS LOCK TO BE GRANTED: 
RECORD LOCKS space id 2 page no 4 n bits 72 index PRIMARY of table `labdb`.`account` trx id 1867 lock_mode X locks rec but not gap waiting
Record lock, heap no 3 PHYSICAL RECORD: n_fields 5; compact format; info bits 0
 0: len 4; hex 80000002; asc     ;;
 1: len 6; hex 00000000074c; asc      L;;
 2: len 7; hex 01000001220151; asc     " Q;;
 3: len 2; hex 7532; asc u2;;
 4: len 6; hex 800000007300; asc     s ;;

2026-12-19T09:14:21.531795Z 0 [Note] [MY-012469] [InnoDB]  *** (2) TRANSACTION: 
TRANSACTION 1868, ACTIVE 1 sec starting index read
mysql tables in use 1, locked 1
LOCK WAIT 3 lock struct(s), heap size 1128, 2 row lock(s), undo log entries 1
MySQL thread id 34, OS thread handle 281472162713344, query id 162 localhost root updating
UPDATE account SET balance = balance + 5 WHERE id = 1
2026-12-19T09:14:21.531820Z 0 [Note] [MY-012469] [InnoDB]  *** (2) HOLDS THE LOCK(S): 
RECORD LOCKS space id 2 page no 4 n bits 72 index PRIMARY of table `labdb`.`account` trx id 1868 lock_mode X locks rec but not gap
Record lock, heap no 3 PHYSICAL RECORD: n_fields 5; compact format; info bits 0
 0: len 4; hex 80000002; asc     ;;
 1: len 6; hex 00000000074c; asc      L;;
 2: len 7; hex 01000001220151; asc     " Q;;
 3: len 2; hex 7532; asc u2;;
 4: len 6; hex 800000007300; asc     s ;;

2026-12-19T09:14:21.531882Z 0 [Note] [MY-012469] [InnoDB]  *** (2) WAITING FOR THIS LOCK TO BE GRANTED: 
RECORD LOCKS space id 2 page no 4 n bits 72 index PRIMARY of table `labdb`.`account` trx id 1868 lock_mode X locks rec but not gap waiting
Record lock, heap no 2 PHYSICAL RECORD: n_fields 5; compact format; info bits 0
 0: len 4; hex 80000001; asc     ;;
 1: len 6; hex 00000000074b; asc      K;;
 2: len 7; hex 02000001270151; asc     ' Q;;
 3: len 2; hex 7531; asc u1;;
 4: len 6; hex 800000004600; asc     F ;;

2026-12-19T09:14:21.531949Z 0 [Note] [MY-012469] [InnoDB] *** WE ROLL BACK TRANSACTION (2) 
2026-12-19T09:14:22.954604Z 0 [Note] [MY-012468] [InnoDB] Transactions deadlock detected, dumping detailed information.
2026-12-19T09:14:22.954695Z 0 [Note] [MY-012469] [InnoDB]  *** (1) TRANSACTION: 
TRANSACTION 1871, ACTIVE 1 sec inserting
mysql tables in use 1, locked 1
LOCK WAIT 5 lock struct(s), heap size 1128, 4 row lock(s), undo log entries 1
MySQL thread id 35, OS thread handle 281472164949760, query id 176 localhost root update
INSERT INTO coupon (user_id, code) VALUES (27, 'c27')
2026-12-19T09:14:22.954747Z 0 [Note] [MY-012469] [InnoDB]  *** (1) HOLDS THE LOCK(S): 
RECORD LOCKS space id 4 page no 5 n bits 72 index idx_user of table `labdb`.`coupon` trx id 1871 lock_mode X locks gap before rec
Record lock, heap no 4 PHYSICAL RECORD: n_fields 2; compact format; info bits 0
 0: len 4; hex 8000001e; asc     ;;
 1: len 4; hex 80000003; asc     ;;

2026-12-19T09:14:22.954824Z 0 [Note] [MY-012469] [InnoDB]  *** (1) WAITING FOR THIS LOCK TO BE GRANTED: 
RECORD LOCKS space id 4 page no 5 n bits 72 index idx_user of table `labdb`.`coupon` trx id 1871 lock_mode X locks gap before rec insert intention waiting
Record lock, heap no 4 PHYSICAL RECORD: n_fields 2; compact format; info bits 0
 0: len 4; hex 8000001e; asc     ;;
 1: len 4; hex 80000003; asc     ;;

2026-12-19T09:14:22.954882Z 0 [Note] [MY-012469] [InnoDB]  *** (2) TRANSACTION: 
TRANSACTION 1872, ACTIVE 1 sec inserting
mysql tables in use 1, locked 1
LOCK WAIT 3 lock struct(s), heap size 1128, 2 row lock(s), undo log entries 1
MySQL thread id 36, OS thread handle 281472162713344, query id 177 localhost root update
INSERT INTO coupon (user_id, code) VALUES (28, 'c28')
2026-12-19T09:14:22.954926Z 0 [Note] [MY-012469] [InnoDB]  *** (2) HOLDS THE LOCK(S): 
RECORD LOCKS space id 4 page no 5 n bits 72 index idx_user of table `labdb`.`coupon` trx id 1872 lock_mode X locks gap before rec
Record lock, heap no 4 PHYSICAL RECORD: n_fields 2; compact format; info bits 0
 0: len 4; hex 8000001e; asc     ;;
 1: len 4; hex 80000003; asc     ;;

2026-12-19T09:14:22.954995Z 0 [Note] [MY-012469] [InnoDB]  *** (2) WAITING FOR THIS LOCK TO BE GRANTED: 
RECORD LOCKS space id 4 page no 5 n bits 72 index idx_user of table `labdb`.`coupon` trx id 1872 lock_mode X locks gap before rec insert intention waiting
Record lock, heap no 4 PHYSICAL RECORD: n_fields 2; compact format; info bits 0
 0: len 4; hex 8000001e; asc     ;;
 1: len 4; hex 80000003; asc     ;;

2026-12-19T09:14:22.955066Z 0 [Note] [MY-012469] [InnoDB] *** WE ROLL BACK TRANSACTION (2) 
SAMPLE_EOF

# MySQL 8.4 错误日志：log_error_verbosity = 2（默认）时只有锁明细，没有事务分隔（截取第一次死锁）
cat > "$TMP/my_err_v2.log" <<'SAMPLE_EOF'
TRANSACTION 1855, ACTIVE 2 sec starting index read
mysql tables in use 1, locked 1
LOCK WAIT 3 lock struct(s), heap size 1128, 2 row lock(s), undo log entries 1
MySQL thread id 27, OS thread handle 281472162713344, query id 123 localhost root updating
UPDATE account SET balance = balance + 10 WHERE id = 2
RECORD LOCKS space id 2 page no 4 n bits 72 index PRIMARY of table `labdb`.`account` trx id 1855 lock_mode X locks rec but not gap
Record lock, heap no 2 PHYSICAL RECORD: n_fields 5; compact format; info bits 0
 0: len 4; hex 80000001; asc     ;;
 1: len 6; hex 00000000073f; asc      ?;;
 2: len 7; hex 010000008a0468; asc       h;;
 3: len 2; hex 7531; asc u1;;
 4: len 6; hex 800000005000; asc     P ;;

RECORD LOCKS space id 2 page no 4 n bits 72 index PRIMARY of table `labdb`.`account` trx id 1855 lock_mode X locks rec but not gap waiting
Record lock, heap no 3 PHYSICAL RECORD: n_fields 5; compact format; info bits 0
 0: len 4; hex 80000002; asc     ;;
 1: len 6; hex 000000000742; asc      B;;
 2: len 7; hex 01000001170151; asc       Q;;
 3: len 2; hex 7532; asc u2;;
 4: len 6; hex 800000006900; asc     i ;;

TRANSACTION 1858, ACTIVE 2 sec starting index read
mysql tables in use 1, locked 1
LOCK WAIT 3 lock struct(s), heap size 1128, 2 row lock(s), undo log entries 1
MySQL thread id 28, OS thread handle 281472164949760, query id 124 localhost root updating
UPDATE account SET balance = balance + 5 WHERE id = 1
RECORD LOCKS space id 2 page no 4 n bits 72 index PRIMARY of table `labdb`.`account` trx id 1858 lock_mode X locks rec but not gap
Record lock, heap no 3 PHYSICAL RECORD: n_fields 5; compact format; info bits 0
 0: len 4; hex 80000002; asc     ;;
 1: len 6; hex 000000000742; asc      B;;
 2: len 7; hex 01000001170151; asc       Q;;
 3: len 2; hex 7532; asc u2;;
 4: len 6; hex 800000006900; asc     i ;;

RECORD LOCKS space id 2 page no 4 n bits 72 index PRIMARY of table `labdb`.`account` trx id 1858 lock_mode X locks rec but not gap waiting
Record lock, heap no 2 PHYSICAL RECORD: n_fields 5; compact format; info bits 0
 0: len 4; hex 80000001; asc     ;;
SAMPLE_EOF

# PostgreSQL 17 服务器日志
cat > "$TMP/pg.log" <<'SAMPLE_EOF'
2026-12-19 09:19:56.889 UTC [82182] LOG:  process 82182 detected deadlock while waiting for ShareLock on transaction 770 after 1001.577 ms
2026-12-19 09:19:56.889 UTC [82182] DETAIL:  Process holding the lock: 82185. Wait queue: .
2026-12-19 09:19:56.889 UTC [82182] CONTEXT:  while updating tuple (0,2) in relation "account"
2026-12-19 09:19:56.889 UTC [82182] STATEMENT:  UPDATE account SET balance = balance + 10 WHERE id = 2;
2026-12-19 09:19:56.889 UTC [82182] ERROR:  deadlock detected
2026-12-19 09:19:56.889 UTC [82182] DETAIL:  Process 82182 waits for ShareLock on transaction 770; blocked by process 82185.
	Process 82185 waits for ShareLock on transaction 769; blocked by process 82182.
	Process 82182: UPDATE account SET balance = balance + 10 WHERE id = 2;
	Process 82185: UPDATE account SET balance = balance + 5 WHERE id = 1;
2026-12-19 09:19:56.889 UTC [82182] HINT:  See server log for query details.
2026-12-19 09:19:56.889 UTC [82182] CONTEXT:  while updating tuple (0,2) in relation "account"
2026-12-19 09:19:56.889 UTC [82182] STATEMENT:  UPDATE account SET balance = balance + 10 WHERE id = 2;
2026-12-19 09:19:58.234 UTC [82205] LOG:  process 82205 still waiting for ShareLock on transaction 771 after 1000.871 ms
2026-12-19 09:19:58.234 UTC [82205] DETAIL:  Process holding the lock: 82203. Wait queue: 82205.
2026-12-19 09:19:58.234 UTC [82205] CONTEXT:  while updating tuple (0,3) in relation "account"
2026-12-19 09:19:58.234 UTC [82205] STATEMENT:  UPDATE account SET owner = 'x' WHERE id = 3;
2026-12-19 09:19:59.912 UTC [82205] LOG:  process 82205 acquired ShareLock on transaction 771 after 2679.507 ms
2026-12-19 09:19:59.912 UTC [82205] CONTEXT:  while updating tuple (0,3) in relation "account"
2026-12-19 09:19:59.912 UTC [82205] STATEMENT:  UPDATE account SET owner = 'x' WHERE id = 3;
2026-12-19 09:20:01.231 UTC [82375] LOG:  process 82375 still waiting for ShareLock on transaction 773 after 1002.190 ms
2026-12-19 09:20:01.231 UTC [82375] DETAIL:  Process holding the lock: 82265. Wait queue: 82375.
2026-12-19 09:20:01.231 UTC [82375] CONTEXT:  while locking tuple (0,5) in relation "invoice"
	SQL statement "SELECT 1 FROM ONLY "public"."invoice" x WHERE $1 OPERATOR(pg_catalog.=) "customer_id" FOR KEY SHARE OF x"
2026-12-19 09:20:01.231 UTC [82375] STATEMENT:  BEGIN; DELETE FROM customer WHERE id = 1; ROLLBACK;
2026-12-19 09:20:02.928 UTC [82375] LOG:  process 82375 acquired ShareLock on transaction 773 after 2698.733 ms
2026-12-19 09:20:02.928 UTC [82375] CONTEXT:  while locking tuple (0,5) in relation "invoice"
	SQL statement "SELECT 1 FROM ONLY "public"."invoice" x WHERE $1 OPERATOR(pg_catalog.=) "customer_id" FOR KEY SHARE OF x"
2026-12-19 09:20:02.928 UTC [82375] STATEMENT:  BEGIN; DELETE FROM customer WHERE id = 1; ROLLBACK;
2026-12-19 09:20:02.928 UTC [82375] ERROR:  update or delete on table "customer" violates foreign key constraint "invoice_customer_id_fkey" on table "invoice"
2026-12-19 09:20:02.928 UTC [82375] DETAIL:  Key (id)=(1) is still referenced from table "invoice".
2026-12-19 09:20:02.928 UTC [82375] STATEMENT:  BEGIN; DELETE FROM customer WHERE id = 1; ROLLBACK;
2026-12-19 09:20:04.270 UTC [82520] LOG:  process 82520 still waiting for AccessExclusiveLock on relation 16423 of database 16384 after 1002.202 ms
2026-12-19 09:20:04.270 UTC [82520] DETAIL:  Process holding the lock: 82515. Wait queue: 82520.
2026-12-19 09:20:04.270 UTC [82520] STATEMENT:  ALTER TABLE account ADD COLUMN note text;
2026-12-19 09:20:05.966 UTC [82520] LOG:  process 82520 acquired AccessExclusiveLock on relation 16423 of database 16384 after 2698.069 ms
2026-12-19 09:20:05.966 UTC [82520] STATEMENT:  ALTER TABLE account ADD COLUMN note text;
2026-12-19 09:20:07.330 UTC [82545] LOG:  process 82545 still waiting for ShareLock on transaction 777 after 1000.972 ms
2026-12-19 09:20:07.330 UTC [82545] DETAIL:  Process holding the lock: 82540. Wait queue: 82545.
2026-12-19 09:20:07.330 UTC [82545] CONTEXT:  while locking tuple (0,6) in relation "customer"
	SQL statement "SELECT 1 FROM ONLY "public"."customer" x WHERE "id" OPERATOR(pg_catalog.=) $1 FOR KEY SHARE OF x"
2026-12-19 09:20:07.330 UTC [82545] STATEMENT:  INSERT INTO invoice VALUES (100, 6, 1);
2026-12-19 09:20:09.020 UTC [82545] LOG:  process 82545 acquired ShareLock on transaction 777 after 2691.439 ms
2026-12-19 09:20:09.020 UTC [82545] CONTEXT:  while locking tuple (0,6) in relation "customer"
	SQL statement "SELECT 1 FROM ONLY "public"."customer" x WHERE "id" OPERATOR(pg_catalog.=) $1 FOR KEY SHARE OF x"
2026-12-19 09:20:09.020 UTC [82545] STATEMENT:  INSERT INTO invoice VALUES (100, 6, 1);
2026-12-19 09:20:11.054 UTC [82548] FATAL:  terminating connection due to idle-in-transaction timeout
2026-12-19 09:20:21.864 UTC [84632] LOG:  process 84632 still waiting for ShareLock on transaction 780 after 1000.246 ms
2026-12-19 09:20:21.864 UTC [84632] DETAIL:  Process holding the lock: 84587. Wait queue: 84632.
2026-12-19 09:20:21.864 UTC [84632] CONTEXT:  while updating tuple (0,5) in relation "account"
2026-12-19 09:20:21.864 UTC [84632] STATEMENT:  SET lock_timeout = '2s'; UPDATE account SET owner = 'y' WHERE id = 5;
2026-12-19 09:20:22.866 UTC [84632] ERROR:  canceling statement due to lock timeout
2026-12-19 09:20:22.866 UTC [84632] CONTEXT:  while updating tuple (0,5) in relation "account"
2026-12-19 09:20:22.866 UTC [84632] STATEMENT:  SET lock_timeout = '2s'; UPDATE account SET owner = 'y' WHERE id = 5;
SAMPLE_EOF

# PostgreSQL 17：只有外键违反报错，没有锁事件（取自上面同一份日志）
cat > "$TMP/pg_clean.log" <<'SAMPLE_EOF'
2026-12-19 09:20:02.928 UTC [82375] ERROR:  update or delete on table "customer" violates foreign key constraint "invoice_customer_id_fkey" on table "invoice"
2026-12-19 09:20:02.928 UTC [82375] DETAIL:  Key (id)=(1) is still referenced from table "invoice".
2026-12-19 09:20:02.928 UTC [82375] STATEMENT:  BEGIN; DELETE FROM customer WHERE id = 1; ROLLBACK;
SAMPLE_EOF

# PostgreSQL 17：lc_messages = 'zh_CN.UTF-8' 时的死锁日志
cat > "$TMP/pg_zh.log" <<'SAMPLE_EOF'
2026-12-19 09:20:55.919 UTC [86208] 日志:  进程 86208 等待 事务 783 上的 ShareLock 达 1002.315 毫秒后检测到死锁
2026-12-19 09:20:55.919 UTC [86208] 详情:  Process holding the lock: 86210. Wait queue: .
2026-12-19 09:20:55.919 UTC [86208] 上下文:  更新关系 "account" 中的元组 (0,12) 时
2026-12-19 09:20:55.919 UTC [86208] 语句:  UPDATE account SET balance = balance + 10 WHERE id = 2;
2026-12-19 09:20:55.919 UTC [86208] 错误:  检测到死锁
2026-12-19 09:20:55.919 UTC [86208] 详情:  进程 86208 正在等待 事务 783 上的 ShareLock；被进程 86210 阻塞。
	进程 86210 正在等待 事务 782 上的 ShareLock；被进程 86208 阻塞。
	进程 86208: UPDATE account SET balance = balance + 10 WHERE id = 2;
	进程 86210: UPDATE account SET balance = balance + 5 WHERE id = 1;
2026-12-19 09:20:55.919 UTC [86208] 提示:  查询详情请查阅服务器日志。
2026-12-19 09:20:55.919 UTC [86208] 上下文:  更新关系 "account" 中的元组 (0,12) 时
2026-12-19 09:20:55.919 UTC [86208] 语句:  UPDATE account SET balance = balance + 10 WHERE id = 2;
SAMPLE_EOF

echo "Test: MySQL · 条件列无索引导致锁范围过大"
before="$(cksum < "$TMP/my_noindex.txt")"
out="$(locks "$TMP/my_noindex.txt")"; rc=$?
eq "发现死锁 → 退出 1" 1 "$rc"
has "认出是 InnoDB 状态输出" "（MySQL InnoDB 状态）" "$out"
has "列出事务 (1) 的语句与持有的 7 条 next-key 锁" \
  '| (1) 1840 · ACTIVE 1 秒 · 8 个行锁 | `UPDATE orders SET status = '"'"'closed'"'"' WHERE order_no = '"'"'A003'"'"'` | orders.PRIMARY X next-key 锁（记录 + 前面的间隙） · 7 条记录 |' "$out"
has "标出被回滚的是事务 (2)" "(2) 1839 · ACTIVE 2 秒 · 2 个行锁 · **被回滚**" "$out"
has "对症：等值条件却在主键上加 next-key 锁 → 疑似条件列没有索引" "条件列疑似没有索引" "$out"
has "点名要建的索引" "给 orders(order_no) 建索引" "$out"
has "两条同表同列的语句合成一条提示" "\`UPDATE orders SET status = 'closed' WHERE order_no = 'A003'\`、\`UPDATE orders SET status = 'paid' WHERE order_no = 'A001'\`" "$out"
hasnt "锁范围的问题已点名，不再报「加锁顺序相反」" "加锁顺序相反" "$out"
has "提示应用对 1213 整事务重试" "应用对 1213 做有限次整事务重试" "$out"
has "提示 STATUS 只保留最近一次死锁、怎么看全部" "innodb_print_all_deadlocks，并把 log_error_verbosity 设为 3" "$out"
has "汇总行" "❌ 死锁 1 处、长事务 0 个、锁等待 0 个" "$out"
eq "只读：文件一字未改" "$before" "$(cksum < "$TMP/my_noindex.txt")"

echo "Test: MySQL · 加锁顺序相反"
out="$(locks "$TMP/my_order.txt")"; rc=$?
eq "发现死锁 → 退出 1" 1 "$rc"
has "两边都是记录锁" "| account.PRIMARY X 记录锁 · 1 条记录 | account.PRIMARY X 记录锁 · 1 条记录 |" "$out"
has "对症：统一加锁顺序" "加锁顺序相反：两个事务按不同顺序锁 account 的同一批行" "$out"
hasnt "主键等值的记录锁不误报缺索引" "条件列疑似没有索引" "$out"
hasnt "记录锁不误报插入意向" "插入意向锁在等间隙锁" "$out"

echo "Test: MySQL · 插入意向锁等间隙锁 + 长事务 + 锁等待"
out="$(locks "$TMP/my_longtx.txt")"; rc=$?
eq "发现问题 → 退出 1" 1 "$rc"
has "解出 gap 锁与插入意向锁" "| coupon.idx_user X 间隙锁（gap） · 1 条记录 | coupon.idx_user X 插入意向锁（insert intention） · 1 条记录 |" "$out"
has "对症：先查后插 → 直接 INSERT 靠唯一索引挡重复" "插入意向锁在等间隙锁：要往 coupon.idx_user 的同一个间隙里插入" "$out"
hasnt "插入意向的死锁不再报「加锁顺序相反」" "加锁顺序相反" "$out"
has "等锁的事务：等了 13 秒、等哪把锁" '| 1854 | 13 | 等锁 13 秒 | 2 | 0 | `UPDATE account SET balance = 0 WHERE id = 3` | account.PRIMARY X 记录锁 · 1 条记录 |' "$out"
has "空闲的长事务：开着却没在执行语句" "| 1853 | 13 | 空闲（开着事务但没在执行语句） | 1 | 0 | — | — |" "$out"
has "对症：事务里夹着外部调用 → 挪到事务外" "事务开着却没在执行语句（1853 持有 1 个行锁）" "$out"
has "告诉怎么查是谁挡住的" "sys.innodb_lock_waits" "$out"
has "只在等锁的事务不算长事务，算锁等待" "❌ 死锁 1 处、长事务 1 个、锁等待 1 个" "$out"
hasnt "跳过 not started 的事务" "562947667526440" "$out"
out="$(locks --long-tx-sec 20 "$TMP/my_longtx.txt")"; rc=$?
eq "--long-tx-sec 20：仍有死锁与锁等待 → 退出 1" 1 "$rc"
has "--long-tx-sec 20：13 秒的空闲事务不算长事务" "❌ 死锁 1 处、长事务 0 个、锁等待 1 个" "$out"
hasnt "--long-tx-sec 20：不再提示外部调用" "事务开着却没在执行语句" "$out"

echo "Test: MySQL · 只截了 TRANSACTIONS 段（没带 INNODB MONITOR OUTPUT 开头），--format mysql"
awk '/^TRANSACTIONS$/ { p = 1 } /^FILE I\/O$/ { p = 0 } p && !/INNODB MONITOR OUTPUT/ && !/^=+$/' "$TMP/my_longtx.txt" > "$TMP/my_tx_only.txt"
out="$(locks --format mysql "$TMP/my_tx_only.txt")"; rc=$?; out_txonly="$out"
eq "有长事务与锁等待 → 退出 1" 1 "$rc"
has "长事务表格照样打出来" "### 长事务与锁等待" "$out"
has "汇总按查过写" "❌ 死锁 0 处、长事务 1 个、锁等待 1 个" "$out"
hasnt "不说成错误日志没检查" "MySQL 错误日志不记录" "$out"
sed -n '/^---TRANSACTION/,$p' "$TMP/my_tx_only.txt" > "$TMP/my_tx_bare.txt"
out="$(locks --format mysql "$TMP/my_tx_bare.txt")"; rc=$?
eq "连 TRANSACTIONS 标题也没有、查出了长事务 → 退出 1" 1 "$rc"
has "连标题也没有：看不到前面的事务，注明可能不全" "可能不全" "$out"
has "只截事务段、看不到它在哪结束：照报查出的问题，并注明可能不全" "事务列表可能不全" "$out_txonly"

echo "Test: MySQL · 只截 TRANSACTIONS 段，又在事务列表之前被截断（什么都没看到）"
printf '%s\n' '------------' 'TRANSACTIONS' '------------' 'Trx id counter 1934' 'History list length 5' 'LIST OF TRANSACTIONS FOR EACH SESSION:' > "$TMP/my_tx_head.txt"
out="$(locks --format mysql "$TMP/my_tx_head.txt")"; rc=$?
eq "看不到事务列表 → 退出 3，不报「没有长事务」" 3 "$rc"
hasnt "不说没有问题" "没有死锁、长事务或锁等待" "$out"
has "说明可能被截断" "事务列表可能不全" "$out"

echo "Test: MySQL · TRANSACTIONS 段后面接着下一个段标题（没带开头）→ 看得到结尾，查完了"
{ cat "$TMP/my_tx_only.txt"; printf '%s\n' '--------' 'FILE I/O' '--------' 'I/O thread 0 state: waiting for completed aio requests (insert buffer thread)'; } > "$TMP/my_tx_closed.txt"
out="$(locks --format mysql "$TMP/my_tx_closed.txt")"; rc=$?
eq "有长事务 → 退出 1" 1 "$rc"
hasnt "看得到结尾，不提示截断" "事务列表可能不全" "$out"

echo "Test: MySQL · 只截事务段，但段标题上面没有分隔线、前面加了一句备注"
{ echo "这是线上 14:05 取的"; grep -v '^-*$' "$TMP/my_tx_only.txt" | head -1; sed -n '2,$p' "$TMP/my_tx_only.txt"; } > "$TMP/my_tx_note.txt"
out="$(locks --format mysql "$TMP/my_tx_note.txt")"; rc=$?
eq "段标题照样认出 → 有长事务，退出 1（不能把事务列表整段丢掉、报成没问题）" 1 "$rc"
has "长事务照报" "长事务 1 个" "$out"

echo "Test: MySQL · 文件开头带 UTF-8 BOM（Windows 记事本另存）"
{ printf '\357\273\277'; cat "$TMP/my_tx_only.txt"; } > "$TMP/my_tx_bom.txt"
out="$(locks --format mysql "$TMP/my_tx_bom.txt")"; rc=$?
eq "BOM 去掉后第一行段标题认得出 → 退出 1" 1 "$rc"
has "长事务照报" "长事务 1 个" "$out"

echo "Test: MySQL · 状态输出超过 1MB 被 MySQL 删掉中间一段（... truncated...）"
awk '/^---TRANSACTION / && !done { print "... truncated..."; done = 1; skip = 1 } skip && /^-+$/ && !/^---TRANSACTION/ { skip = 0 } !skip { print }' "$TMP/my_clean.txt" > "$TMP/my_trunc.txt"
if grep -q 'truncated' "$TMP/my_trunc.txt" && grep -q 'END OF INNODB MONITOR OUTPUT' "$TMP/my_trunc.txt"; then ok "样本：开头结尾都在，中间有 truncated"; else bad "truncated 样本没造好" ""; fi
out="$(locks "$TMP/my_trunc.txt")"; rc=$?
eq "被删掉的事务看不到、其余没查出问题 → 退出 3，不说没有" 3 "$rc"
hasnt "不报没有长事务" "没有死锁、长事务或锁等待" "$out"

echo "Test: MySQL · 不加 --format，只贴了状态输出里的事务段（没带 INNODB MONITOR OUTPUT）"
txs="$TMP/my_txslice"
{ printf -- '------------\nTRANSACTIONS\n------------\nTrx id counter 2000\nHistory list length 3\nLIST OF TRANSACTIONS FOR EACH SESSION:\n'
  printf -- '---TRANSACTION 1900, ACTIVE 120 sec\n2 lock struct(s), heap size 1128, 1 row lock(s), undo log entries 1\n'
  printf -- 'MySQL thread id 30, OS thread handle 1, query id 9 localhost root\n--------\nFILE I/O\n--------\n'; } > "$txs.a"
out="$(locks "$txs.a")"; rc=$?
eq "带段标题和结尾、有 120 秒长事务 → 退出 1" 1 "$rc"
has "按状态输出列出长事务表格" "| 事务 |" "$out"
has "汇总写出长事务 1 个" "长事务 1 个" "$out"
hasnt "不说成错误日志不记录" "错误日志不记录" "$out"
hasnt "段结尾看得到，不提示可能不全" "可能不全" "$out"
sed '/^---TRANSACTION/,/^MySQL thread/d' "$txs.a" > "$txs.b"
out="$(locks "$txs.b")"; rc=$?
eq "带段标题和结尾、没有长事务 → 退出 0" 0 "$rc"
sed -n '/^---TRANSACTION/,$p' "$txs.a" > "$txs.c"
out="$(locks "$txs.c")"; rc=$?
eq "从某个 ---TRANSACTION 开始复制、有长事务 → 退出 1" 1 "$rc"
has "看不到前面还有没有事务，提示可能不全" "可能不全" "$out"
{ echo "---TRANSACTION 1901, ACTIVE 2 sec"; echo "MySQL thread id 31, OS thread handle 1, query id 10 localhost root"; } > "$txs.d"
out="$(locks "$txs.d")"; rc=$?
eq "从某个 ---TRANSACTION 开始复制、没查出问题 → 退出 3，不说没有" 3 "$rc"
# 只复制了事务段开头（Trx id counter 那几行）、没带 LIST OF TRANSACTIONS 后面的事务列表：看不到有哪些事务
sed '/^LIST OF TRANSACTIONS/,/^MySQL thread/d' "$txs.a" > "$txs.e"
out="$(locks "$txs.e")"; rc=$?
eq "有段标题和结尾、却没有事务列表 → 退出 3，不说没有" 3 "$rc"
has "说明缺的是事务列表" "LIST OF TRANSACTIONS" "$out"
# PostgreSQL 日志里恰好有一行单独的 TRANSACTIONS（后面又有一行单独的 LOG）：不能被认成只有事务段的 MySQL 状态
{ printf '2026-01-01 10:00:00 UTC [1] ERROR:  deadlock detected\n'
  printf '2026-01-01 10:00:00 UTC [1] DETAIL:  Process 1 waits for ShareLock on transaction 5; blocked by process 2.\n'
  printf '\tProcess 2 waits for ShareLock on transaction 6; blocked by process 1.\n'
  printf '2026-01-01 10:00:00 UTC [1] STATEMENT:  update t set a=1\nTRANSACTIONS\nLOG\n'; } > "$txs.f"
out="$(locks "$txs.f")"; rc=$?
eq "PG 日志夹着单独的 TRANSACTIONS 与 LOG 两行 → 照 PG 读出死锁，退出 1" 1 "$rc"
hasnt "不按 MySQL 只有事务段读" "只有事务段" "$out"

echo "Test: MySQL · 两份状态输出拼在一个文件里，后一份截在事务列表中间（循环追加时最后一份被打断）"
{ cat "$TMP/my_clean.txt"; awk '{ print } /^---TRANSACTION .*ACTIVE/ { a = 1 } a && /^MySQL thread id/ { exit }' "$TMP/my_longtx.txt"; } > "$TMP/my_two_cut.txt"
{ awk '{ print } /^---TRANSACTION .*ACTIVE/ { a = 1 } a && /^MySQL thread id/ { exit }' "$TMP/my_longtx.txt"; cat "$TMP/my_clean.txt"; } > "$TMP/my_cut_two.txt"
for f in my_two_cut my_cut_two; do
    out="$(locks "$TMP/$f.txt")"; rc=$?
    hasnt "${f}：不报没有长事务" "没有死锁、长事务或锁等待" "$out"
    has "${f}：提示事务列表可能不全" "事务列表可能不全" "$out"
done

echo "Test: MySQL 错误日志 · 死锁 SQL 里 TRANSACTIONS 那行之前是短横线或日期"
awk '!done && /^UPDATE / { print "UPDATE"; print "------"; print "TRANSACTIONS"; print "SET amount = 0 WHERE id = 1"; done = 1 } { print }' "$TMP/my_err_v3.log" > "$TMP/my_err_dash.log"
awk '!done && /^UPDATE / { print "UPDATE t SET note = '"'"'"; print "2026-12-19 备注"; print "TRANSACTIONS"; print "'"'"' WHERE id = 1"; done = 1 } { print }' "$TMP/my_err_v3.log" > "$TMP/my_err_date.log"
for f in my_err_dash my_err_date; do
    out="$(locks "$TMP/$f.log")"
    has "${f}：仍按错误日志写没检查长事务" "MySQL 错误日志不记录" "$out"
    hasnt "${f}：不报假的长事务 0 个" "长事务 0 个" "$out"
done

echo "Test: MySQL 错误日志 · 死锁里的多行 SQL 恰好有一行是 TRANSACTIONS（表名）"
awk '!done && /^UPDATE / { print "UPDATE"; print "TRANSACTIONS"; print "SET amount = 0 WHERE id = 1"; done = 1 } { print }' "$TMP/my_err_v3.log" > "$TMP/my_err_txline.log"
out="$(locks "$TMP/my_err_txline.log")"; rc=$?
eq "仍按错误日志读 → 退出 1" 1 "$rc"
has "长事务、锁等待照实写没检查" "MySQL 错误日志不记录" "$out"
hasnt "不报假的长事务 0 个" "长事务 0 个" "$out"

echo "Test: MySQL · mysql -e 的单行转义输出"
out="$(locks "$TMP/my_batch.txt")"; rc=$?
eq "能解析 → 退出 1" 1 "$rc"
has "字面 \\n 还原成换行后照常解析" "插入意向锁在等间隙锁" "$out"

echo "Test: MySQL · 没有问题"
out="$(locks "$TMP/my_clean.txt")"; rc=$?
eq "没有死锁、长事务、锁等待 → 退出 0" 0 "$rc"
has "如实写没有" "没有死锁记录，也没有 ACTIVE ≥ 10 秒的事务或锁等待" "$out"
has "汇总行" "✅ 没有死锁、长事务或锁等待" "$out"

echo "Test: MySQL · 错误日志"
out="$(locks "$TMP/my_err_v3.log")"; rc=$?
eq "发现死锁 → 退出 1" 1 "$rc"
has "认出是错误日志" "（MySQL 错误日志）" "$out"
has "两次死锁各自成段，带时间" "### 死锁 2（2026-12-19T09:14:22.954604Z）" "$out"
has "第一次：加锁顺序相反" "加锁顺序相反：两个事务按不同顺序锁 account 的同一批行" "$out"
has "第二次：插入意向锁等间隙锁" "插入意向锁在等间隙锁" "$out"
has "汇总 2 处死锁" "❌ 死锁 2 处" "$out"
hasnt "错误日志不提「STATUS 只保留最近一次」" "只保留最近一次死锁" "$out"
out="$(locks "$TMP/my_err_v2.log")"; rc=$?
eq "log_error_verbosity = 2 的错误日志 → 退出 3（无法判定）" 3 "$rc"
has "说明缺什么、怎么取" "log_error_verbosity 不到 3" "$out"

echo "Test: MySQL · 错误日志里混着没有事务分隔的死锁明细（真跑 MySQL 8.4 时发现）"
# 照提示把 log_error_verbosity 从默认的 2 调到 3 之后，同一份错误日志前面是只有锁明细的死锁、后面是完整的死锁
cat "$TMP/my_err_v2.log" "$TMP/my_err_v3.log" > "$TMP/my_err_mixed.log"
out="$(locks "$TMP/my_err_mixed.log")"; rc=$?
eq "先低后高：有完整的死锁 → 退出 1" 1 "$rc"
has "完整的两次照常解析" "### 死锁 2（2026-12-19T09:14:22.954604Z）" "$out"
has "读不全的明细单列一节" "### 读不全的死锁明细" "$out"
has "写明读不全的有几个事务" "另有 2 个事务的死锁明细没有「Transactions deadlock detected」" "$out"
has "汇总写明死锁不止这些" "⚠️ 另有 2 个事务的死锁明细读不全，死锁不止 2 处" "$out"
cat "$TMP/my_err_v3.log" "$TMP/my_err_v2.log" > "$TMP/my_err_mixed2.log"
out="$(locks "$TMP/my_err_mixed2.log")"; rc=$?
eq "先高后低：完整死锁之后的明细也不吞进最后一次死锁 → 退出 1" 1 "$rc"
has "后面的明细同样单列" "另有 2 个事务的死锁明细" "$out"
hasnt "不把后面的事务算进死锁 2" "1855 · ACTIVE" "$out"
out="$(locks "$TMP/my_err_v3.log")"
has "只读错误日志：汇总不写长事务 0 个、锁等待 0 个" "❌ 死锁 2 处（长事务、锁等待：MySQL 错误日志不记录，没有检查）" "$out"
hasnt "不写长事务 0 个" "长事务 0 个" "$out"
has "说明长事务与锁等待去哪查" "错误日志只记死锁，不记长事务和锁等待" "$out"
out="$(locks "$TMP/my_err_v3.log" "$TMP/my_clean.txt")"
has "同时给了 InnoDB 状态：长事务与锁等待照常计数，并写明错误日志那份没查" "❌ 死锁 2 处、长事务 0 个、锁等待 0 个（1 份 MySQL 错误日志不记录这两项，没有检查）" "$out"
out="$(locks "$TMP/my_clean.txt")"
has "只有 InnoDB 状态：不带没检查的说明" "✅ 没有死锁、长事务或锁等待" "$out"
hasnt "只有 InnoDB 状态：不提错误日志" "份 MySQL 错误日志" "$out"
# 对抗审查补的：最后一次死锁没写完（日志截断，没有 WE ROLL BACK）就接上读不全的明细，明细不能顶替那个事务的头
grep -v 'WE ROLL BACK' "$TMP/my_err_v3.log" > "$TMP/my_err_cut.log"
cat "$TMP/my_err_v2.log" >> "$TMP/my_err_cut.log"
out="$(locks "$TMP/my_err_cut.log")"; rc=$?
eq "截断的死锁后接读不全的明细 → 退出 1" 1 "$rc"
has "读不全的明细照样单列" "另有 2 个事务的死锁明细" "$out"

echo "Test: PostgreSQL · 服务器日志"
before="$(cksum < "$TMP/pg.log")"
out="$(locks "$TMP/pg.log")"; rc=$?
eq "发现问题 → 退出 1" 1 "$rc"
has "认出是 PostgreSQL 日志" "（PostgreSQL 日志）" "$out"
has "死锁：报错回滚的进程、等的锁、被谁挡住、语句" \
  '| 82182 · **报错回滚** | ShareLock on transaction 770 | 82185 | `UPDATE account SET balance = balance + 10 WHERE id = 2;` |' "$out"
has "死锁：另一个进程" '| 82185 | ShareLock on transaction 769 | 82182 | `UPDATE account SET balance = balance + 5 WHERE id = 1;` |' "$out"
has "对症：统一加锁顺序" "加锁顺序相反：两个事务按不同顺序锁 account 的同一批行" "$out"
has "提示应用对 40P01 重试" "应用对 40P01 做有限次整事务重试" "$out"
hasnt "detected deadlock 那条 LOG 不算成锁等待" "| 82182 | ShareLock |" "$out"
has "行锁等待：等了多久、持锁进程" '| 82205 | ShareLock | transaction 771（account） | 2679.507 ms 后拿到 | 82203 | `UPDATE account SET owner = '"'"'x'"'"' WHERE id = 3;` |' "$out"
has "对症：删父表时外键检查等子表 → 子表外键列建索引" "确认 invoice(customer_id) 上有索引——PostgreSQL 不会自动给外键列建索引" "$out"
has "对症：插子表时外键检查等父表" "外键检查在等父表的行：插入或改子表时要给父表 customer 被引用的那一行加 KEY SHARE 锁" "$out"
has "对症：改表结构等表锁 → lock_timeout" "改表结构在等表锁：\`ALTER TABLE account ADD COLUMN note text;\` 要 AccessExclusiveLock" "$out"
has "lock_timeout 超时的等待：没有拿到锁的记录" "| 84632 | ShareLock | transaction 780（account） | ≥ 1000.246 ms，日志里没有拿到锁的记录" "$out"
has "行锁等待：告诉怎么查持锁方" "pg_blocking_pids" "$out"
has "事务空闲超时 → 事务里夹着外部调用" "1 个连接因 idle_in_transaction_session_timeout 被断开" "$out"
has "汇总：空闲超时算长事务，5 个锁等待" "❌ 死锁 1 处、长事务 1 个、锁等待 5 个" "$out"
eq "只读：日志一字未改" "$before" "$(cksum < "$TMP/pg.log")"
out="$(locks "$TMP/pg_clean.log")"; rc=$?
eq "没有锁事件 → 退出 0" 0 "$rc"
has "如实写没有，并提示要开 log_lock_waits" "锁等待要开 log_lock_waits 才会写进日志" "$out"
out="$(locks "$TMP/pg_zh.log")"; rc=$?
eq "中文消息的日志 → 退出 3" 3 "$rc"
has "提示把 lc_messages 设为 C" "把 lc_messages 设为 'C'" "$out"

echo "Test: 多个文件与格式"
out="$(locks "$TMP/my_clean.txt" "$TMP/pg_zh.log")"; rc=$?
eq "一个没问题、一个认不出 → 退出 3，不是 0" 3 "$rc"
has "写明认不出的不等于没问题" "这不等于没问题" "$out"
out="$(locks "$TMP/my_order.txt" "$TMP/pg_zh.log")"; rc=$?
eq "有发现时退出 1，同时提示有文件没检查" 1 "$rc"
has "提示另有文件认不出" "另有 1 个文件认不出格式，没有检查" "$out"
out="$(locks --format pg "$TMP/my_clean.txt")"; rc=$?
eq "--format 指定错 → 什么都没认出 → 退出 3" 3 "$rc"
printf 'hello\nworld\n' > "$TMP/junk.txt"
out="$(locks "$TMP/junk.txt")"; rc=$?
eq "随便一个文本文件 → 退出 3" 3 "$rc"

echo "Test: 参数错误"
locks >/dev/null; eq "没给文件 → 退出 2" 2 "$?"
locks --long-tx-sec 0 "$TMP/my_clean.txt" >/dev/null; eq "--long-tx-sec 0 → 退出 2" 2 "$?"
locks --format oracle "$TMP/my_clean.txt" >/dev/null; eq "--format 不认识 → 退出 2" 2 "$?"
locks "$TMP/nope.txt" >/dev/null; eq "文件不存在 → 退出 2" 2 "$?"
locks --bogus "$TMP/my_clean.txt" >/dev/null; eq "未知参数 → 退出 2" 2 "$?"

echo "Test: 只读、不连库"
eq "脚本里没有连库的客户端调用（mysql / psql 命令）" 0 "$(sed 's/^[[:space:]]*//' "$LK" | grep -v '^#' | grep -cE '(^|[;&|(]|\$\() *(mysql|mysqlsh|psql|mariadb) +-')"
exec_ok=0; [ -x "$LK" ] || exec_ok=1
eq "脚本可执行" 0 "$exec_ok"

echo "Test: pdlc-locks.sh · PostgreSQL 锁等待多时按锁 + 表 + 语句归并"

# 按真实 log_lock_waits 的行格式造：<n> 次 A（等 stock 的行锁，都拿到了，第 k 次等了 1000+k ms）+ 1 次 B（被 lock_timeout 取消）
pg_waits() { # pg_waits <A 的次数>
    awk -v n="$1" 'BEGIN {
        for (k = 1; k <= n; k++) {
            p = 1000 + k
            printf "2026-12-20 09:19:%02d.100 UTC [%d] LOG:  process %d still waiting for ShareLock on transaction %d after 200.%03d ms\n", k % 60, p, p, 700 + k, k
            printf "2026-12-20 09:19:%02d.100 UTC [%d] DETAIL:  Process holding the lock: 999. Wait queue: %d.\n", k % 60, p, p
            printf "2026-12-20 09:19:%02d.100 UTC [%d] CONTEXT:  while locking tuple (0,%d) in relation \"stock\"\n", k % 60, p, k
            printf "2026-12-20 09:19:%02d.100 UTC [%d] STATEMENT:  SELECT * FROM stock WHERE product_id = ANY($1) FOR UPDATE\n", k % 60, p
            printf "2026-12-20 09:19:%02d.900 UTC [%d] LOG:  process %d acquired ShareLock on transaction %d after %d.500 ms\n", k % 60, p, p, 700 + k, 1000 + k
        }
        print "2026-12-20 09:20:00.000 UTC [2001] ERROR:  canceling statement due to lock timeout"
        print "2026-12-20 09:20:00.000 UTC [2001] CONTEXT:  waiting for ShareLock on transaction 650"
        print "\twhile updating tuple (0,9) in relation \"stock\""
        print "2026-12-20 09:20:00.000 UTC [2001] STATEMENT:  UPDATE stock SET reserved = reserved + 1 WHERE product_id = 9"
    }'
}
pg_waits 25 > "$TMP/pg_many.log"
out="$(locks "$TMP/pg_many.log")"; rc=$?
eq "26 次锁等待 → 退出 1" 1 "$rc"
has "汇总行计数不受归并影响" "❌ 死锁 0 处、长事务 0 个、锁等待 26 个" "$out"
has "超过 20 次 → 归并，并说明怎么逐条看" "共 26 次，按等待的锁、表和语句归成 2 类，次数多的在前（逐条列出加 --all）" "$out"
has "同一条语句归成一行：次数、最长等待（取最大的那次）" '| 25 | ShareLock | stock | 1025.500 ms | 0 | `SELECT * FROM stock WHERE product_id = ANY($1) FOR UPDATE` |' "$out"
has "没拿到的单列次数；归并后语句里的字面量换成 ?" '| 1 | ShareLock | stock | — | 1 次 | `UPDATE stock SET reserved = reserved + ? WHERE product_id = ?` |' "$out"
first="$(printf '%s\n' "$out" | grep -n '^| 25 |' | cut -d: -f1)"; second="$(printf '%s\n' "$out" | grep -n '^| 1 |' | cut -d: -f1)"
ordered=1; [ -n "$first" ] && [ -n "$second" ] && [ "$first" -lt "$second" ] && ordered=0
eq "次数多的排在前面" 0 "$ordered"
hasnt "归并后不再逐条列进程" "| 1001 | ShareLock |" "$out"
has "归并后仍给行锁等待的排查建议" "pg_blocking_pids" "$out"

out="$(locks --all "$TMP/pg_many.log")"; rc=$?
eq "--all：退出码不变" 1 "$rc"
has "--all：逐条列出" "| 1025 | ShareLock | transaction 725（stock） | 1025.500 ms 后拿到 | 999 |" "$out"
hasnt "--all：不归并" "归成" "$out"

pg_waits 19 > "$TMP/pg_twenty.log"
out="$(locks "$TMP/pg_twenty.log")"
has "正好 20 次 → 照旧逐条列" "| 1019 | ShareLock |" "$out"
hasnt "正好 20 次 → 不归并" "归成" "$out"

echo "Test: pdlc-locks.sh · 归并的对抗审查补的问题"

# 造 n 次锁等待：pg_wait_lines <次数> <等待的对象，%d = 序号> <语句，%d = 序号> [拿到锁时的 ms，空 = 没拿到]
pg_wait_lines() {
    awk -v n="$1" -v ob="$2" -v st="$3" -v got="${4-}" 'BEGIN {
        for (k = 1; k <= n; k++) {
            p = 3000 + k; o = sprintf(ob, k % 2); q = sprintf(st, k)
            printf "2026-12-20 10:00:00.100 UTC [%d] LOG:  process %d still waiting for AccessExclusiveLock on %s after 1000.100 ms\n", p, p, o
            printf "2026-12-20 10:00:00.100 UTC [%d] STATEMENT:  %s\n", p, q
            if (got != "") printf "2026-12-20 10:00:01.100 UTC [%d] LOG:  process %d acquired AccessExclusiveLock on %s after %s ms\n", p, p, o, got
        }
    }'
}
pg_wait_lines 21 "relation 1600%d of database 5" "LOCK TABLE x" 5.000 > "$TMP/pg_oid.log"
out="$(locks "$TMP/pg_oid.log")"
has "取不到表名时按 OID 分开，不把两张表并成一类" "归成 2 类" "$out"
has "OID 原样保留" "| relation 16001 of database 5 |" "$out"

{ for k in $(seq 1 21); do
    printf '2026-12-20 10:00:00.000 UTC [%d] ERROR:  could not obtain lock on row in relation "orders_202%d"\n' "$((4000 + k))" "$((k % 2 + 4))"
    printf '2026-12-20 10:00:00.000 UTC [%d] STATEMENT:  select * from orders for update nowait\n' "$((4000 + k))"
done; } > "$TMP/pg_nowait_many.log"
out="$(locks "$TMP/pg_nowait_many.log")"
has "NOWAIT：表名里的数字不抹掉，分表各成一类" "归成 2 类" "$out"
has "NOWAIT：表名原样" 'row in relation "orders_2025"' "$out"

pg_wait_lines 21 "transaction 77%d" "UPDATE a SET x = %d" 0.000 > "$TMP/pg_zero.log"
out="$(locks "$TMP/pg_zero.log")"
has "拿到锁只等了 0 ms 也照写，不显示成 —" "| 0.000 ms | 0 |" "$out"
has "事务号归一，同一条语句不因事务号不同被拆开" "归成 1 类" "$out"
has "字面量不同的同一条语句归成一类，显示成 ?" '`UPDATE a SET x = ?`' "$out"

pg_wait_lines 21 "transaction 77%d" "UPDATE t_7 SET note = 'it''s %d', n = \$1::int[] WHERE id = 42" > "$TMP/pg_lit.log"
out="$(locks "$TMP/pg_lit.log")"
has "单引号字符串（含 '' 转义）换成 ?；\$1、类型名、标识符里的数字不动" "\`UPDATE t_7 SET note = ?, n = \$1::int[] WHERE id = ?\`" "$out"
hasnt "归并表里不出现真实参数值" "it''s" "$out"

# 类很多：25 类各 1 次 + 1 类 9 次，次数多的排第一
{ pg_wait_lines 25 "transaction 77%d" "UPDATE t_%d SET x = 1"; pg_wait_lines 9 "transaction 88%d" "DELETE FROM hot WHERE id = %d"; } > "$TMP/pg_classes.log"
out="$(locks "$TMP/pg_classes.log")"
has "26 类" "归成 26 类" "$out"
first_row="$(printf '%s\n' "$out" | grep -m1 '^| [0-9]* | ')"
has "次数最多的那类排第一" '| 9 | AccessExclusiveLock | transaction N | — | 9 次，记到的最长 ≥ 1000.100 ms | `DELETE FROM hot WHERE id = ?` |' "$first_row"

echo "Test: pdlc-locks.sh · 对抗审查补的问题"

# ---- PostgreSQL：lock_timeout / NOWAIT / statement_timeout / transaction_timeout 取消或断开（PG19 真实输出，精简）
cat > "$TMP/pg_lt.log" <<'SAMPLE_EOF'
2026-12-20 03:41:49.104 UTC [296] LOG:  duration: 0.088 ms  statement: set lock_timeout='100ms';
2026-12-20 03:41:49.211 UTC [296] ERROR:  canceling statement due to lock timeout
2026-12-20 03:41:49.211 UTC [296] CONTEXT:  waiting for ShareLock on transaction 695
	while updating tuple (0,8) in relation "a"
2026-12-20 03:41:49.211 UTC [296] STATEMENT:  update a set v=2 where id=1;
2026-12-20 03:41:51.605 UTC [289] LOG:  duration: 0.762 ms  statement: commit;
SAMPLE_EOF
out="$(locks "$TMP/pg_lt.log")"; rc=$?
eq "lock timeout 取消 → 退出 1，不是 ✅" 1 "$rc"
has "lock timeout 计为 1 个锁等待" "锁等待 1 个" "$out"
has "列出被取消的语句" '`update a set v=2 where id=1;`' "$out"
has "列出 CONTEXT 里等的锁" "ShareLock | transaction 695（a）" "$out"
hasnt "有发现时不出现 ✅" "✅" "$out"

cat > "$TMP/pg_nowait.log" <<'SAMPLE_EOF'
2026-12-20 03:50:11.000 UTC [51] ERROR:  could not obtain lock on row in relation "a"
2026-12-20 03:50:11.000 UTC [51] STATEMENT:  select * from a for update nowait
SAMPLE_EOF
out="$(locks "$TMP/pg_nowait.log")"; rc=$?
eq "NOWAIT 拿不到锁 → 退出 1" 1 "$rc"
has "NOWAIT 计为锁等待并列出语句" '`select * from a for update nowait`' "$out"
has "NOWAIT 标明是 NOWAIT" "NOWAIT" "$out"
has "NOWAIT 汇总 1 个锁等待" "锁等待 1 个" "$out"

cat > "$TMP/pg_txto.log" <<'SAMPLE_EOF'
2026-12-20 03:50:12.000 UTC [52] FATAL:  terminating connection due to transaction timeout
SAMPLE_EOF
out="$(locks "$TMP/pg_txto.log")"; rc=$?
eq "transaction timeout 断开 → 退出 1" 1 "$rc"
has "transaction timeout 计为长事务" "长事务 1 个" "$out"
has "说明是 transaction_timeout" "transaction_timeout" "$out"

cat > "$TMP/pg_stmto.log" <<'SAMPLE_EOF'
2026-12-20 03:50:10.000 UTC [50] ERROR:  canceling statement due to statement timeout
2026-12-20 03:50:10.000 UTC [50] CONTEXT:  while updating tuple (0,1) in relation "a"
2026-12-20 03:50:10.000 UTC [50] STATEMENT:  update a set v=1
SAMPLE_EOF
out="$(locks "$TMP/pg_stmto.log")"; rc=$?
eq "statement timeout 看不出是不是锁 → 退出 3" 3 "$rc"
has "单列语句超时次数" "语句超时 1 次，看不出是不是锁" "$out"
hasnt "不打 ✅" "✅" "$out"

cat > "$TMP/pg_stmto_lock.log" <<'SAMPLE_EOF'
2026-12-20 03:50:10.000 UTC [50] ERROR:  canceling statement due to statement timeout
2026-12-20 03:50:10.000 UTC [50] CONTEXT:  waiting for ShareLock on transaction 700
	while updating tuple (0,1) in relation "a"
2026-12-20 03:50:10.000 UTC [50] STATEMENT:  update a set v=1
SAMPLE_EOF
out="$(locks "$TMP/pg_stmto_lock.log")"; rc=$?
eq "statement timeout 的 CONTEXT 里有等锁信息 → 计为锁等待，退出 1" 1 "$rc"
has "列出等的锁" "ShareLock | transaction 700（a）" "$out"

# ---- MySQL：错误日志只剩头 / STATUS 在 TRANSACTIONS 段中途截断
cat > "$TMP/my_hdr_only.log" <<'SAMPLE_EOF'
2026-12-20T03:39:29.111800Z 0 [Note] [MY-012468] [InnoDB] Transactions deadlock detected, dumping detailed information.
SAMPLE_EOF
out="$(locks "$TMP/my_hdr_only.log")"; rc=$?
eq "只有死锁头、内容被截断 → 退出 1，不是没有死锁" 1 "$rc"
has "计 1 处死锁" "死锁 1 处" "$out"
has "标明内容被截断" "内容被截断，看不到双方" "$out"
hasnt "不说没有死锁" "没有死锁记录" "$out"

cat > "$TMP/my_tx_cut.txt" <<'SAMPLE_EOF'
=====================================
2026-12-20 03:41:22 281472700698368 INNODB MONITOR OUTPUT
=====================================
Per second averages calculated from the last 2 seconds
------------------------
TRANSACTIONS
------------
Trx id counter 1934
Purge done for trx's n:o < 1933 undo n:o < 0 state: running but idle
History list length 5
LIST OF TRANSACTIONS FOR EACH SESSION:
SAMPLE_EOF
out="$(locks "$TMP/my_tx_cut.txt")"; rc=$?
eq "STATUS 在 TRANSACTIONS 段中途截断（没有结尾标记）→ 退出 3" 3 "$rc"
has "提示输出不完整" "输出不完整" "$out"
hasnt "不打 ✅" "✅" "$out"

# ---- PostgreSQL：本地化日志里混一行英文 LOG:
cat > "$TMP/pg_zh_mixed.log" <<'SAMPLE_EOF'
2026-12-20 03:38:24.874 CST [106] 错误:  检测到死锁
2026-12-20 03:38:24.874 CST [106] 详细信息:  进程106等待在事务675上的ShareLock; 由进程99阻塞.
	进程99等待在事务676上的ShareLock; 由进程106阻塞.
2026-12-20 03:38:25.000 CST [1] LOG:  checkpoint complete
SAMPLE_EOF
out="$(locks "$TMP/pg_zh_mixed.log")"; rc=$?
eq "中文日志混一行英文 LOG: → 退出 3，不是 ✅" 3 "$rc"
has "提示把 lc_messages 设为 C" "lc_messages" "$out"
hasnt "不打 ✅" "✅" "$out"
cat > "$TMP/pg_fr_mixed.log" <<'SAMPLE_EOF'
2026-12-20 03:38:24.874 CET [106] ERREUR:  deadlock detected
2026-12-20 03:38:25.000 CET [1] LOG:  checkpoint complete
SAMPLE_EOF
locks "$TMP/pg_fr_mixed.log" >/dev/null; eq "法文严重级别 ERREUR 混英文 LOG: → 退出 3" 3 "$?"

# ---- MySQL 死锁：「无索引」提示只在锁所在的表等于语句的表时才给
cat > "$TMP/my_dl4.log" <<'SAMPLE_EOF'
2026-12-20T03:39:55.707680Z 0 [Note] [MY-012468] [InnoDB] Transactions deadlock detected, dumping detailed information.
2026-12-20T03:39:55.707735Z 0 [Note] [MY-012469] [InnoDB]  *** (1) TRANSACTION:
TRANSACTION 1917, ACTIVE 1 sec starting index read
mysql tables in use 1, locked 1
LOCK WAIT 4 lock struct(s), heap size 1128, 6 row lock(s), undo log entries 1
MySQL thread id 57, OS thread handle 1, query id 286 localhost root updating
update t2 set v=5 where id=1
2026-12-20T03:39:55.707773Z 0 [Note] [MY-012469] [InnoDB]  *** (1) HOLDS THE LOCK(S):
RECORD LOCKS space id 6 page no 4 n bits 72 index PRIMARY of table `audit`.`t1` trx id 1917 lock_mode X
Record lock, heap no 1 PHYSICAL RECORD: n_fields 1; compact format; info bits 0

Record lock, heap no 2 PHYSICAL RECORD: n_fields 5; compact format; info bits 0

Record lock, heap no 3 PHYSICAL RECORD: n_fields 5; compact format; info bits 0

2026-12-20T03:39:55.708216Z 0 [Note] [MY-012469] [InnoDB]  *** (1) WAITING FOR THIS LOCK TO BE GRANTED:
RECORD LOCKS space id 7 page no 4 n bits 72 index PRIMARY of table `audit`.`t2` trx id 1917 lock_mode X locks rec but not gap waiting
Record lock, heap no 2 PHYSICAL RECORD: n_fields 4; compact format; info bits 0

2026-12-20T03:39:55.708326Z 0 [Note] [MY-012469] [InnoDB]  *** (2) TRANSACTION:
TRANSACTION 1920, ACTIVE 1 sec starting index read
mysql tables in use 1, locked 1
LOCK WAIT 4 lock struct(s), heap size 1128, 2 row lock(s), undo log entries 1
MySQL thread id 58, OS thread handle 2, query id 287 localhost root updating
update t1 set v=6 where v=0
2026-12-20T03:39:55.708413Z 0 [Note] [MY-012469] [InnoDB]  *** (2) HOLDS THE LOCK(S):
RECORD LOCKS space id 7 page no 4 n bits 72 index PRIMARY of table `audit`.`t2` trx id 1920 lock_mode X locks rec but not gap
Record lock, heap no 2 PHYSICAL RECORD: n_fields 4; compact format; info bits 0

2026-12-20T03:39:55.708515Z 0 [Note] [MY-012469] [InnoDB]  *** (2) WAITING FOR THIS LOCK TO BE GRANTED:
RECORD LOCKS space id 6 page no 4 n bits 72 index PRIMARY of table `audit`.`t1` trx id 1920 lock_mode X waiting
Record lock, heap no 2 PHYSICAL RECORD: n_fields 5; compact format; info bits 0

2026-12-20T03:39:55.708639Z 0 [Note] [MY-012469] [InnoDB] *** WE ROLL BACK TRANSACTION (2)
SAMPLE_EOF
out="$(locks "$TMP/my_dl4.log")"; rc=$?
eq "两方死锁样本 → 退出 1" 1 "$rc"
hasnt "更早语句的锁不算到当前语句 t2 头上" '`update t2 set v=5 where id=1` 的条件是等值' "$out"
has "写明这把锁来自该事务更早的语句" "来自该事务更早的语句" "$out"
has "语句表与锁的表相同（t1 无索引）仍给建索引建议" "给 t1(v) 建索引" "$out"
hasnt "不给 t1(id) 建索引的错误建议" "给 t1(id) 建索引" "$out"

# ---- PostgreSQL：同一进程、同一锁对象先后两次等待各算一条
cat > "$TMP/pg_rewait.log" <<'SAMPLE_EOF'
2026-12-20 03:40:00.000 UTC [50] LOG:  process 50 still waiting for AccessExclusiveLock on relation 16384 of database 5 after 1000.100 ms
2026-12-20 03:40:00.000 UTC [50] DETAIL:  Process holding the lock: 60. Wait queue: 50.
2026-12-20 03:40:00.000 UTC [50] STATEMENT:  alter table a add column x int
2026-12-20 03:40:03.000 UTC [50] LOG:  process 50 acquired AccessExclusiveLock on relation 16384 of database 5 after 3000.500 ms
2026-12-20 03:40:03.000 UTC [50] STATEMENT:  alter table a add column x int
2026-12-20 03:50:00.000 UTC [50] LOG:  process 50 still waiting for AccessExclusiveLock on relation 16384 of database 5 after 1000.100 ms
2026-12-20 03:50:00.000 UTC [50] DETAIL:  Process holding the lock: 77. Wait queue: 50.
2026-12-20 03:50:00.000 UTC [50] STATEMENT:  alter table a add column y int
2026-12-20 03:50:10.000 UTC [50] ERROR:  canceling statement due to lock timeout
2026-12-20 03:50:10.000 UTC [50] STATEMENT:  alter table a add column y int
SAMPLE_EOF
out="$(locks "$TMP/pg_rewait.log")"; rc=$?
eq "同一进程两次等待 → 退出 1" 1 "$rc"
has "两次等待各算一条，计数为 2" "锁等待 2 个" "$out"
has "第一次等待的持锁进程与语句不被第二次覆盖" '| 60 | `alter table a add column x int` |' "$out"
has "第二次等待的持锁进程与语句" '| 77 | `alter table a add column y int` |' "$out"

# ---- MySQL 多行语句中间有空行
cat > "$TMP/my_ml.log" <<'SAMPLE_EOF'
2026-12-20T03:39:29.111800Z 0 [Note] [MY-012468] [InnoDB] Transactions deadlock detected, dumping detailed information.
2026-12-20T03:39:29.112480Z 0 [Note] [MY-012469] [InnoDB]  *** (1) TRANSACTION:
TRANSACTION 1899, ACTIVE 2 sec starting index read
mysql tables in use 1, locked 1
LOCK WAIT 3 lock struct(s), heap size 1128, 2 row lock(s), undo log entries 1
MySQL thread id 47, OS thread handle 1, query id 223 localhost root updating
update t1 set v=1

 where id=2

2026-12-20T03:39:29.112651Z 0 [Note] [MY-012469] [InnoDB]  *** (1) HOLDS THE LOCK(S):
RECORD LOCKS space id 6 page no 4 n bits 72 index PRIMARY of table `audit`.`t1` trx id 1899 lock_mode X locks rec but not gap
Record lock, heap no 2 PHYSICAL RECORD: n_fields 5; compact format; info bits 0

2026-12-20T03:39:29.112928Z 0 [Note] [MY-012469] [InnoDB]  *** (1) WAITING FOR THIS LOCK TO BE GRANTED:
RECORD LOCKS space id 6 page no 4 n bits 72 index PRIMARY of table `audit`.`t1` trx id 1899 lock_mode X locks rec but not gap waiting
Record lock, heap no 3 PHYSICAL RECORD: n_fields 5; compact format; info bits 0

2026-12-20T03:39:29.113009Z 0 [Note] [MY-012469] [InnoDB]  *** (2) TRANSACTION:
TRANSACTION 1900, ACTIVE 1 sec starting index read
mysql tables in use 1, locked 1
LOCK WAIT 3 lock struct(s), heap size 1128, 2 row lock(s), undo log entries 1
MySQL thread id 48, OS thread handle 2, query id 224 localhost root updating
update t1 set v=2 where id=1
2026-12-20T03:39:29.113035Z 0 [Note] [MY-012469] [InnoDB]  *** (2) HOLDS THE LOCK(S):
RECORD LOCKS space id 6 page no 4 n bits 72 index PRIMARY of table `audit`.`t1` trx id 1900 lock_mode X locks rec but not gap
Record lock, heap no 3 PHYSICAL RECORD: n_fields 5; compact format; info bits 0

2026-12-20T03:39:29.113110Z 0 [Note] [MY-012469] [InnoDB]  *** (2) WAITING FOR THIS LOCK TO BE GRANTED:
RECORD LOCKS space id 6 page no 4 n bits 72 index PRIMARY of table `audit`.`t1` trx id 1900 lock_mode X locks rec but not gap waiting
Record lock, heap no 2 PHYSICAL RECORD: n_fields 5; compact format; info bits 0

2026-12-20T03:39:29.113222Z 0 [Note] [MY-012469] [InnoDB] *** WE ROLL BACK TRANSACTION (2)
SAMPLE_EOF
out="$(locks "$TMP/my_ml.log")"; rc=$?
eq "多行语句 → 退出 1" 1 "$rc"
has "空行不截断语句" '`update t1 set v=1 where id=2`' "$out"

# ---- MySQL 把中文表名按 latin1（实为 cp1252）打出（乱码）→ 还原
sed 's/`t1`/`@@TBL@@`/g' "$TMP/my_ml.log" | sed "s/@@TBL@@/$(printf '\303\250\302\256\302\242\303\245\302\215\342\200\242')/g" > "$TMP/my_zhtbl.log"
out="$(locks "$TMP/my_zhtbl.log")"; rc=$?
eq "乱码表名的日志 → 退出 1" 1 "$rc"
has "乱码表名还原成订单" "订单.PRIMARY" "$out"
hasnt "不再出现乱码" "è®¢" "$out"
# 本来就是合法 UTF-8 的名字（如 café）不能被误还原
sed 's/`t1`/`café`/g' "$TMP/my_ml.log" > "$TMP/my_cafe.log"
out="$(locks "$TMP/my_cafe.log")"
has "不该还原的名字原样保留" "café.PRIMARY" "$out"

# ---- 文件名含 = 不被 awk 当成变量赋值
mkdir "$TMP/eqdir"; cp "$TMP/my_ml.log" "$TMP/eqdir/x=1"; cp "$TMP/pg_lt.log" "$TMP/eqdir/y=2"
out="$(cd "$TMP/eqdir" && "$BASH_BIN" "$LK" x=1 2>&1)"; rc=$?
eq "文件名 x=1 → 照常读，退出 1" 1 "$rc"
has "文件名 x=1 读到了死锁" "### 死锁 1" "$out"
out="$(cd "$TMP/eqdir" && "$BASH_BIN" "$LK" y=2 2>&1)"; rc=$?
eq "PostgreSQL 日志文件名含 = → 退出 1" 1 "$rc"

# ---- CRLF 的 STATUS 输出
awk '{ printf "%s\r\n", $0 }' "$TMP/my_clean.txt" > "$TMP/my_clean_crlf.txt"
out="$(locks "$TMP/my_clean_crlf.txt")"; rc=$?
eq "CRLF 的 STATUS 输出 → 照常识别，退出 0" 0 "$rc"
hasnt "CRLF 不被判成没有 TRANSACTIONS 段" "没有 TRANSACTIONS 段" "$out"
awk '{ printf "%s\r\n", $0 }' "$TMP/my_order.txt" > "$TMP/my_order_crlf.txt"
locks "$TMP/my_order_crlf.txt" >/dev/null; eq "CRLF 的死锁 STATUS → 退出 1" 1 "$?"

# ---- 轮转截断、缺死锁开头的错误日志
cat > "$TMP/my_rot_half.log" <<'SAMPLE_EOF'
TRANSACTION 1899, ACTIVE 2 sec starting index read
mysql tables in use 1, locked 1
LOCK WAIT 3 lock struct(s), heap size 1128, 2 row lock(s), undo log entries 1
MySQL thread id 47, OS thread handle 1, query id 223 localhost root updating
update t1 set v=1 where id=2
2026-12-20T03:39:29.112651Z 0 [Note] [MY-012469] [InnoDB]  *** (1) HOLDS THE LOCK(S):
RECORD LOCKS space id 6 page no 4 n bits 72 index PRIMARY of table `audit`.`t1` trx id 1899 lock_mode X locks rec but not gap
Record lock, heap no 2 PHYSICAL RECORD: n_fields 5; compact format; info bits 0

2026-12-20T03:39:29.113222Z 0 [Note] [MY-012469] [InnoDB] *** WE ROLL BACK TRANSACTION (2)
SAMPLE_EOF
out="$(locks "$TMP/my_rot_half.log")"; rc=$?
eq "缺死锁开头的日志 → 退出 3" 3 "$rc"
has "说明死锁记录的开头不在这份日志里" "死锁记录的开头不在这份日志里" "$out"
has "提到可能被轮转截断" "轮转截断" "$out"
hasnt "不再把原因说成 log_error_verbosity 不到 3" "log_error_verbosity 不到 3" "$out"

# ---- PostgreSQL 死锁记录截断在 DETAIL 第一行之后
cat > "$TMP/pg_trunc2.log" <<'SAMPLE_EOF'
2026-12-20 03:38:24.874 UTC [106] ERROR:  deadlock detected
2026-12-20 03:38:24.874 UTC [106] DETAIL:  Process 106 waits for ShareLock on transaction 675; blocked by process 99.
SAMPLE_EOF
out="$(locks "$TMP/pg_trunc2.log")"; rc=$?
eq "截断的 PostgreSQL 死锁 → 仍是死锁，退出 1" 1 "$rc"
has "标出记录不完整" "记录不完整" "$out"
hasnt "空语句不显示空反引号" '``' "$out"
has "语句缺失写（未记录）" "（未记录）" "$out"

# ---- csvlog / jsonlog：同一个服务器同时写的几种格式，结论必须一样（样本与 sql-tools-check.sh 共用）
FX="$SCRIPT_DIR/tests/fixtures/pglog"
body() { locks "$@" | grep -v '^## ' | sort; }   # 并发进程的记录在两种格式里先后可能不同
for x in pg12.csv pg17.csv pg17.json; do
    locks "$FX/$x" >/dev/null; eq "${x} → 查出问题，退出 1" 1 "$?"
    eq "${x} 的结论与文本日志一样" "$(body "$FX/${x%.*}.log")" "$(body "$FX/$x")"
done
grep -m3 '"database system\|"listening' "$FX/pg17.csv" > "$TMP/quiet.csv"
locks "$TMP/quiet.csv" >/dev/null; eq "没有锁问题的 csvlog → 0" 0 "$?"
printf '%s' '2026-12-26 00:48:14.685 UTC,"postgres","postgres",158,"[local]",6b2f0ece.9e,4,"UPDATE",2026-12-26 00:48:14 UTC,9/2,0,ERROR,40P01,"deadlock det' >> "$TMP/quiet.csv"
out="$(locks "$TMP/quiet.csv")"; rc=$?
eq "没查出问题但有记录被截断 → 3，不说没问题" 3 "$rc"; has "  说明读不全" "1 条记录读不全" "$out"
n="$(wc -c < "$FX/pg17.json" | tr -d ' ')"; head -c $((n - 60)) "$FX/pg17.json" > "$TMP/cut.json"
out="$(locks "$TMP/cut.json")"; rc=$?
eq "查出问题、又有截断 → 1" 1 "$rc"; has "  同时提醒可能不止这些" "实际可能更多" "$out"
sed 's/,ERROR,40P01,/,错误,40P01,/' "$FX/pg17.csv" > "$TMP/zh.csv"; locks "$TMP/zh.csv" >/dev/null; eq "级别是本地化文字的 csvlog → 3" 3 "$?"
cp "$FX/pg17.csv" "$TMP/-dash.csv"; cp "$FX/pg17.csv" "$TMP/day=1.csv"
for n in -dash.csv day=1.csv; do eq "文件名 ${n} 照样读出" "$(body "$FX/pg17.csv")" "$(cd "$TMP" && body -- "$n" < /dev/null)"; done
{ grep 'due to statement timeout' "$FX/pg17.csv"; printf '2026-12-26 00:00:09.000 UTC,"u","d",9,"[lo'; } > "$TMP/so.csv"
out="$(locks "$TMP/so.csv")"; rc=$?; eq "只有语句超时、又有截断 → 3" 3 "$rc"; has "  语句超时照样列出" "### 语句超时" "$out"; has "  也说明读不全" "读不全" "$out"
{ head -5 "$FX/pg17.csv"; cat "$FX/pg17.log"; } > "$TMP/mix.csv"; has "csv 后面接了文本日志：写明多少行没读" "行不属于任何一条记录" "$(locks "$TMP/mix.csv")"
has "两种格式一起给时提醒合计会重复" "可能重复计数" "$(locks "$FX/pg17.log" "$FX/pg17.csv")"

echo ""
echo "Final: ${pass} passed, ${fail} failed"
[ "$fail" -eq 0 ]
