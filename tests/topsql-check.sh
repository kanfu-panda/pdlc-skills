#!/usr/bin/env bash
# shellcheck disable=SC2016  # 断言里的反引号是 Markdown 内容，不是命令替换
# 语句统计脚本 bin/pdlc-topsql.sh 的回归测试：没有慢日志时，从数据库自带的统计里排最费时间的 SQL
#
# 样本按真库导出的样子写（MySQL 5.7 / 8.4、MariaDB 11.8、PostgreSQL 12 / 17 / 18 上跑过 --sql 打印的查询），数字改成好核对的整数。
# 每条断言都用 /bin/bash（存在时）去跑脚本：它要在 macOS 自带的 bash 3.2 下也对。
set -u
SCRIPT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
cd "$SCRIPT_DIR" || exit 1
pass=0
fail=0
SH=/bin/bash; [ -x "$SH" ] || SH=bash
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
OUT=""; RC=0
run() { OUT="$("$SH" bin/pdlc-topsql.sh "$@" 2>&1)"; RC=$?; }
ok() { pass=$((pass + 1)); echo "  ✓ $1"; }
bad() { fail=$((fail + 1)); echo "  ✗ $1"; }
rc() { if [ "$RC" = "$2" ]; then ok "$1"; else bad "$1（退出码应为 $2，实际 ${RC}）"; printf '%s\n' "$OUT" | head -5; fi; }
has() { case "$OUT" in *"$2"*) ok "$1" ;; *) bad "$1（没找到：$2）" ;; esac; }
no() { case "$OUT" in *"$2"*) bad "$1（不该出现：$2）" ;; *) ok "$1" ;; esac; }

# my <改 meta 的 jq> <语句行…>：拼一份 MySQL 导出，n 自动数
my() {
    local m="$1" n=0 r; shift
    for r in "$@"; do case "$r" in '{"t":"sql"'*) n=$((n + 1)) ;; esac; done
    jq -cn --argjson n "$n" '{t:"meta",engine:"mysql",version:"8.4.13",db:"shop",now:2000000,enabled:1,since:1136000,all_ms:100000,over_ms:null,nodb_ms:0,ps_ms:0,n:$n} | '"$m"
    printf '%s\n' "$@" '{"t":"end"}'
}
# q <id> <语句> <次数> <总毫秒> [其余字段的 jq]
q() { jq -cn --arg i "$1" --arg x "$2" --argjson c "$3" --argjson m "$4" '{t:"sql",id:$i,schema:"shop",text:$x,calls:$c,ms:$m,max:$m,lock:0,scan:0,sent:0,aff:0,noidx:0,tmpdisk:0} | '"${5:-.}"; }
p() { q "" "$@" | jq -c '.t = "ps" | del(.id)'; }
pgx() {
    local m="$1" n=0 r; shift
    for r in "$@"; do n=$((n + 1)); done
    jq -cn '{t:"meta",engine:"pg",version:"17.1",db:"shop",now:2000000,ext:"1.11",max:"5000",track:"top",info:"<row><since>1136000</since><dealloc>0</dealloc></row>"} | '"$m"
    echo "{\"t\":\"count\",\"n\":$n}"; printf '%s\n' "$@" '{"t":"end"}'
}
A="$(q aa 'SELECT * FROM `orders` WHERE `user_id` = ?' 10 60000 '.scan = 500000 | .sent = 20 | .noidx = 10')"
B="$(q bb 'SELECT * FROM `item` WHERE `order_id` = ?' 20000 30000 '.scan = 40000 | .sent = 40000 | .max = 5')"
C="$(q cc 'UPDATE `stock` SET `n` = `n` - ? WHERE `id` = ?' 100 10000 '.lock = 9000 | .scan = 100 | .aff = 100 | .max = 4000')"

echo "Test: --sql"
run --sql mysql; rc "打印 MySQL 查询" 0
has "按 utf8mb4 导" 'SET NAMES utf8mb4;'; has "不受 safe-updates 的行数限制" 'sql_select_limit=18446744073709551615'
has "带上预编译语句" 'prepared_statements_instances'; no "不导出带真实参数的样本" 'QUERY_SAMPLE_TEXT'
W='^ *(insert|update|delete|alter|drop|create|truncate|set|grant)\b'
if printf '%s\n' "$OUT" | grep -vE '^SET (NAMES utf8mb4|SESSION sql_select_limit=[0-9]+, sql_big_selects=1);$' | grep -qiE "$W"; then bad "MySQL：只有查询"; else ok "MySQL：只有查询"; fi
run --sql pg; rc "打印 PostgreSQL 查询" 0; has "清零时间" 'pg_stat_statements_info'; has "建用户、改密码这类语句只导出是哪类" "'cmd',upper("
if printf '%s\n' "$OUT" | grep -vxF 'SET standard_conforming_strings = on;' | grep -qiE "$W"; then bad "PostgreSQL：只有查询"; else ok "PostgreSQL：只有查询"; fi
run --sql oracle; rc "别的数据库退出 2" 2

echo "Test: 排名与线索"
my . "$C" "$B" "$A" > "$T/a"; run "$T/a"; rc "正常导出退出 0" 0
has "按总耗时排第一" '| 1 | 60% | 60 | 10 | 6000 | 60000 | 50000 | 2 | `` SELECT * FROM `orders`'
has "第二" '| 2 | 30% | 30 | 20000 | 1.5 |'; has "统计时长" '统计累计了 10 天，共 3 种语句、20110 次执行、总耗时 100 秒'
has "扫得多用得少" '排名 1：平均扫 50000 行只用到 2 行，而且没用索引'
has "次数堆出来的" '排名 2：单次很快，靠次数堆出来的'; no "次数堆出来的不说缺索引" '排名 2：平均扫'
has "时间花在等锁" '排名 3：一半以上时间在等锁'; has "偶尔很慢" '平时快、偶尔很慢（最大 4000 ms）'
has "提醒是累计值" '早就修好的老问题也会排在前面'
run --top 1 "$T/a"; no "--top 1 只列一名" '| 2 | 30%'
my . "$A" "$(q x 'SELECT `JSON_OBJECT` (...) FROM `performance_schema` . `setup_consumers`' 1 99000)" > "$T/x"; run "$T/x"; no "不列自己的导出查询" 'JSON_OBJECT'
my . "$(q a 'SELECT ? FROM `a` WHERE `b` IN (...)' 1 5000)" "$(q b 'SELECT a|b
 FROM `z`' 1 100)" > "$T/x"; run "$T/x"; has "竖线转义、换行压平" 'SELECT a\|b FROM `z`'
L="$(printf 'SELECT %01000d ...' 0)"; my . "$(q a "$L" 1 9)" "$(q b "$L" 1 9)" > "$T/x"; run "$T/x"; has "截断后看着一样的语句不合并" '共 2 种语句'

echo "Test: 预编译语句"
P1="$(p 'select * from t where a = ? and k = 5 and id in (?, ?)' 10 40000)"; P2="$(p 'select * from t where a = ? and k = 77 and id in (?,?,?)' 10 20000)"
my '.ps_ms = 60000' "$A" "$P1" "$P2" > "$T/x"; run "$T/x"; rc "都对得上：退出 0" 0
has "各连接的同一条合并，常量换成 ?" '`select * from t where a = ? and k = ? and id in (...)`（预编译）'; has "次数合计" '| 60 | 20 | 3000 |'
my '.ps_ms = 60000' "$A" "$P2" > "$T/x"; run "$T/x"; rc "执行它的连接已关闭：退出 3" 3; has "说明缺了多少" '有 25% 的语句耗时来自服务端预编译语句'; has "表照样列出" '| 1 |'
my '.ps_ms = 60000 | .all_ms = 0' "$P2" > "$T/x"; run --explain 1 "$T/x"; has "预编译语句没有样本：指向应用日志" 'pdlc-sqllog.sh --sample'

echo "Test: 看不全时不说没问题"
my . > "$T/x"; run "$T/x"; rc "一条都没有：退出 3" 3; no "不说没有慢 SQL" '没有慢'
my '.nodb_ms = 50000' "$A" > "$T/x"; run "$T/x"; rc "一半耗时没选默认库：退出 3" 3; has "提示不带库名导出" '导出时不带库名'
my '.over_ms = 50000' "$A" > "$T/x"; run "$T/x"; rc "统计表装不下：退出 3" 3; has "说明" 'performance_schema_digests_size'
my '.enabled = 0' "$A" > "$T/x"; run "$T/x"; rc "统计没开：退出 3" 3; has "说明" 'performance_schema'
my '.n = 9' "$A" > "$T/x"; run "$T/x"; rc "行数不够：退出 3" 3; has "说明被截断" '结果被截断'
my . "$A" | grep -v '"end"' > "$T/x"; run "$T/x"; rc "没导完整：退出 3" 3
{ my . "$A"; echo 'ERROR 1142 (42000): SELECT command denied'; } > "$T/x"; run "$T/x"; rc "夹着报错：退出 3" 3; has "带出报错" 'command denied'
cat "$T/a" "$T/a" > "$T/x"; run "$T/x"; rc "两份拼在一起：退出 3" 3
: > "$T/x"; run "$T/x"; rc "空文件：退出 3" 3
{ printf '\357\273\277pdlc_topsql\r\n'; sed 's/$/\r/' "$T/a"; } > "$T/x"; run "$T/x"; rc "BOM、CRLF、列名行：照常" 0
iconv -f utf-8 -t utf-16 "$T/a" > "$T/x"; run "$T/x"; rc "UTF-16：退出 3" 3; has "说明是 PowerShell" 'PowerShell'
my '.db = null | .nodb_ms = 50000' "$A" > "$T/x"; run "$T/x"; rc "不带库名导出：没选库的不算缺" 0; has "标出库名" '（库 shop）'

echo "Test: 归并不把不同的语句并到一起"
# two <说明> <期望种数> <语句 1> <语句 2>：预编译语句两条，看归并后剩几种
two() { my '.ps_ms = 2' "$(p "$3" 1 1)" "$(p "$4" 1 1)" > "$T/x"; run "$T/x"; has "$1" "共 $2 种语句"; }
two "注释里有撇号" 2 "select /* it's */ a from u where p='1'" "select /* it's */ b from u where p='1'"
two "中文表名带数字" 2 'select * from 订单1 where id=?' 'select * from 订单2 where id=?'
two "数字开头的表名" 2 'select * from 2024_log' 'select * from 2025_log'
two "名字里有 \$1" 2 'select * from `a$1`' 'select * from `a$2`'
two "反引号里的数字和引号" 2 "select \`it's 1\` from t" "select \`it's 2\` from t"
two "只有注释不同" 1 '/* trace=1 */ select a from t -- x' '/* trace=2 */ select a from t'
two "提示不同算两种" 2 'select /*+ NO_INDEX(t) */ a from t' 'select a from t'
two "值不同算一种" 1 "select a from t where b = 0xCAFE and c = 1.5e3 and d = 'it''s' and e = \"x\"" "select a from t where b = 0xBEEF and c = 2.5e3 and d = 'no\\'t' and e = \"y\""
my '.ps_ms = 1' "$(p 'select a from u where p="hunter2_DQ" /* don'"'"'t */ and q<>'"'"'secret_SQ'"'"' and r=0xCAFEBABE' 1 1)" > "$T/x"; run "$T/x"
no "双引号里的值不露出来" 'hunter2'; no "单引号里的值不露出来" 'secret'; no "十六进制值不露出来" 'CAFEBABE'
run --explain 1 "$T/x"; no "--explain 也不露出来" 'hunter2'
G3='select * from orders where id = $1'
pgx . "$(q 11 "$G3" 1 9000)" "$(q 12 "$G3" 1 10)" > "$T/x"; run "$T/x"; has "不同 schema 下的同名表分开列" 'queryid 11）'; has "两种" '共 2 种语句'
pgx . "$(q 11 "$G3" 1 9000 '.user = "1"')" "$(q 11 "$G3" 1 10 '.user = "2"')" > "$T/x"; run "$T/x"; has "不同用户执行的同一条合并" '共 1 种语句、2 次'
# shellcheck disable=SC1003
pgx . "$(q 11 'select "A1", E'"'"'it\'"'"'s'"'"', $x$q'"'"'$x$ from t -- 注
where a = $1' 1 9000)" > "$T/x"; run "$T/x"; has "PostgreSQL 的双引号是名字，E 串、美元引号是值，-- 注释不吞后面" '`select "A1", ?, ? from t where a = ?`'
pgx '.track = "all"' "$(q 1 'select f($1)' 1 1000 '.top = true')" "$(q 2 'select pg_sleep($1)' 1 990 '.top = false')" > "$T/x"; run "$T/x"; has "函数里的不重复计时" '总耗时 1 秒'; has "标出在函数里" '（函数里执行的，耗时已算在外层）'
jq -cn '[range(30000) | "?"] | join(",") | {t:"ps",id:"1",schema:"shop",text:("select * from t where id in (" + . + ")"),calls:1,ms:1,max:1}' > "$T/big"
{ my '.ps_ms = 1' "$(p 'select * from t where id in (?)' 1 1)"; } | sed '$d' > "$T/x"; { cat "$T/x" "$T/big"; echo '{"t":"end"}'; } > "$T/y"
S0=$SECONDS; run "$T/y"; has "3 万个参数的 IN 也归成一条" '共 1 种语句'; if [ $((SECONDS - S0)) -le 5 ]; then ok "3 万个参数不超过 5 秒"; else bad "3 万个参数用了 $((SECONDS - S0)) 秒"; fi

echo "Test: --before"
A2="$(q aa 'SELECT * FROM `orders` WHERE `user_id` = ?' 12 60010)"; N="$(q nn 'SELECT NEW' 5 5000)"
my '.now = 2003600 | .all_ms = 110000' "$A2" "$B" "$C" "$N" > "$T/b"; run --before "$T/a" "$T/b"; rc "两次相减" 0
has "只剩这段时间的" '两次导出之间（60 分钟），共 2 种语句、7 次执行'; has "新出现的排前面" '| 1 | 99.8% | 5 | 5 | 1000 | — |'
run --before "$T/b" "$T/a"; rc "放反了退出 3" 3; has "说明" '放反了'
my '.now = 2003600 | .since = 2001000' "$A2" > "$T/x"; run --before "$T/a" "$T/x"; rc "中间清零过退出 3" 3
my '.now = 2003600' "$(q aa 'SELECT * FROM `orders` WHERE `user_id` = ?' 3 10)" "$B" "$C" > "$T/x"; run --before "$T/a" "$T/x"; rc "次数反而变少退出 3" 3
my '.now = 2003600 | .db = "other"' "$A2" "$B" "$C" > "$T/x"; run --before "$T/a" "$T/x"; rc "不是同一个库退出 3" 3
my '.now = 2003600' "$A" "$B" "$C" > "$T/x"; run --before "$T/a" "$T/x"; rc "这段时间没有语句退出 3" 3

# 预编译语句按连接分开记：旧连接 100 次，关掉后新连接 150 次，这段时间是 150 次
pi() { p "$2" "$3" "$4" | jq -c --arg i "$1" '.id = $i'; }
my '.ps_ms = 3000' "$(pi 1:1 'select ?' 100 3000)" > "$T/x"; my '.now = 2003600 | .ps_ms = 7500' "$(pi 2:1 'select ?' 150 4500)" > "$T/y"
run --before "$T/x" "$T/y"; rc "连接换过：照样算得对" 0; has "新连接从 0 算" '| 150 | 30 |'
my '.now = 2003600 | .ps_ms = 7500' "$(pi 2:1 'select ?' 150 1000)" > "$T/y"; run --before "$T/x" "$T/y"; rc "旧连接关掉前又跑过：退出 3" 3; no "没有负数" ' -'
my '.uptime = 1000' "$A" > "$T/x"; my '.now = 2003600 | .uptime = 500' "$A2" > "$T/y"; run --before "$T/x" "$T/y"; rc "中间重启过退出 3" 3; has "说明重启" '重启过'
my . "$(q a 'SELECT ?' 3 10 '.first = "1.5"')" > "$T/x"; my '.now = 2003600' "$(q a 'SELECT ?' 9 90 '.first = "7.5"')" > "$T/y"; run --before "$T/x" "$T/y"; rc "清零后次数又超过旧值：按起算时间认出来" 3
O='.version = "12.22" | .info = null'
G="$(q 1 'select * from t where a=$1 and b in ($2,$3)' 10 5000 '.blk = 50000')"
G2="$(q 2 'select * from t where a=$1 and b in ($2,$3,$4)' 10 5000 '.blk = 50000')"
pgx "$O" "$(q 1 'select 1' 3 30 '.max = 20 | .min = 2')" > "$T/x"; pgx "$O | .now = 2003600" "$(q 1 'select 1' 10 90 '.max = 12 | .min = 2')" > "$T/y"; run --before "$T/x" "$T/y"; rc "PostgreSQL 12 清零过：最大值变小认出来" 3
pgx "$O | .now = 2003600" "$(q 1 'select 1' 10 90 '.max = 20 | .min = 2')" > "$T/y"; run --before "$T/x" "$T/y"; rc "PostgreSQL 12 没清零：照常" 0; has "提醒这个版本查不出清零" '查不到统计有没有清零过'
H="$(q x '<insufficient privilege>' 5 5000 'del(.id)')"
pgx . "$G" "$H" > "$T/x"; pgx '.now = 2003600' "$(jq -c '.calls = 20 | .ms = 9000' <<< "$G")" "$H" > "$T/y"; run --before "$T/x" "$T/y"; rc "这段时间别人没跑：不报看不全" 0
pgx '.now = 2003600' "$(jq -c '.calls = 20 | .ms = 5001' <<< "$G")" "$(jq -c '.ms = 5300' <<< "$H")" > "$T/y"; run --before "$T/x" "$T/y"; rc "这段时间几乎都是别人跑的：报看不全" 3
pgx '.replica = false' "$G" > "$T/x"; pgx '.now = 2003600 | .replica = true' "$G" > "$T/y"; run --before "$T/x" "$T/y"; rc "一份主库一份从库退出 3" 3
my '.ev_ms = 900000 | .ps_ms = 200000' "$A" > "$T/x"; run "$T/x"; rc "语句统计表清空过：退出 3" 3; has "说明算不出漏了多少" '语句统计表清空过'

echo "Test: PostgreSQL"
pgx . "$G" "$G2" > "$T/x"; run "$T/x"; rc "正常导出退出 0" 0; has "IN 个数不同归成一条" '共 1 种语句、20 次'; has "读块多" '平均读 5000 个数据块（约 39 MB）'
run --explain 1 "$T/x"; has "16 起用通用计划" 'EXPLAIN (GENERIC_PLAN, FORMAT JSON) select * from t'
pgx '.version = "12.22 (Debian 12.22-1)" | .info = null' "$G" > "$T/x"; run "$T/x"; has "查不到起始时间就说" '统计从什么时候开始累计查不到'
run --explain 1 "$T/x"; has "15 及以前用 PREPARE" 'EXPLAIN (FORMAT JSON) EXECUTE pdlc_q(NULL, NULL, NULL);'
pgx . "$G" "$(q 3 '<insufficient privilege>' 5 50000)" > "$T/x"; run "$T/x"; rc "看不到别人的语句：退出 3" 3; has "说明权限" 'pg_read_all_stats'
pgx . "$G" "$(q 4 x 5 50000 '.text = null | .cmd = "FETCH"')" "$(q 5 x 1 9000 '.text = null | .cmd = "CALL MONTHLY"')" > "$T/x"; run "$T/x"; rc "没有原文的语句照样参加排名" 0
has "游标排第一" '| 1 | 78.1% | 50 | 5 |'; has "游标的线索" '排名 1：游标取数'; has "存储过程的线索" '排名 2：存储过程'
run --explain 1 "$T/x"; has "没有原文：说清楚没法 EXPLAIN" '没法 EXPLAIN'
pgx '.ext = null' > "$T/x"; run "$T/x"; rc "没装扩展：退出 3" 3; has "说明怎么装" 'CREATE EXTENSION'
pgx '.max = null | .ext = null' > "$T/x"; run "$T/x"; has "没加载：说明要改配置重启" 'shared_preload_libraries'
pgx '.track = "none"' "$G" > "$T/x"; run "$T/x"; rc "track = none：退出 3" 3
pgx '.info = "<row><since>1136000</since><dealloc>7</dealloc></row>"' "$G" > "$T/x"; run "$T/x"; has "淘汰过语句要说" '淘汰过 7 次'

echo "Test: --explain 与参数"
pgx . "$(q 1 'select a from t where b = $1 -- 注' 1 5)" > "$T/x"; run --explain 1 "$T/x"; has "以注释结尾：分号另起一行" '-- 注
;'
pgx . "$(q 1 'delete from t where b = $1' 1 5)" > "$T/x"; run --explain 1 "$T/x"; has "写语句提醒回滚" 'ROLLBACK'; no "写语句不直接建议 ANALYZE 实测" '要实测，换成'
run --explain 1 "$T/a"; rc "MySQL 8" 0; has "去库里取样本" "WHERE DIGEST='aa' AND SCHEMA_NAME='shop'"
run --explain 9 "$T/a"; rc "超出排名退出 2" 2
for a in "--top 0" "--top x" "--explain 0" "--nope" "$T/a $T/b" "$T/没有" "--explain 1 --before $T/a $T/b" "--sql"; do
    # shellcheck disable=SC2086
    run $a; rc "参数错误退出 2：${a//$T\//}" 2
done
run; rc "不给文件退出 2" 2
cp "$T/a" "$T/keep"; run "$T/a"; if cmp -s "$T/a" "$T/keep"; then ok "不改导出文件"; else bad "不改导出文件"; fi

echo ""
echo "Final: $pass passed, $fail failed"
[ "$fail" -eq 0 ]
