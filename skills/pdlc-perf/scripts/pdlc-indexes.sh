#!/usr/bin/env bash
# pdlc-indexes.sh —— 找重复、被覆盖、长期没用到的索引，出 Markdown 摘要（只读，不连数据库）
#
# 用法：bash pdlc-indexes.sh --sql mysql|pg                          打印要在库上执行的只读查询
#       bash pdlc-indexes.sh [--min-days N] [--all] <导出文件>...    分析导出结果
#
#   导出：bash pdlc-indexes.sh --sql mysql > q.sql && mysql -N -B -r <连接参数> <库名> < q.sql > idx.json
#         bash pdlc-indexes.sh --sql pg    > q.sql && psql -XAtq <连接参数> -d <库名> -f q.sql > idx.json
#         支持 MySQL 5.7+、MariaDB 10.5+、PostgreSQL 12+。只查索引定义和使用次数，不读业务数据
#   多个文件 = 同一个库的主库和各个从库：使用次数是每个实例各记各的，只看主库会把从库在用的索引当成没用
#   --min-days N  使用统计至少累计 N 天才判「没用到」（默认 30，要盖住月结这类低频任务）
#   --all         每类默认最多列 30 个；加它全部列出
#
# 退出码：0 没发现 · 1 发现重复、被覆盖、没用到或失效的索引 · 2 参数错误、文件读不了或缺 jq
#         3 无法判定：导出不完整、认不出格式、使用统计没开或累计天数不够（MySQL 加删索引会清零该表的统计）——不是「没问题」
# 兼容 macOS 自带的 bash 3.2；jq 1.6 起。
set -u

MIN_DAYS=30
LIMIT=30
SQL=""
FILES=()

usage() { sed -n '3,20p' "$0" | sed 's/^# \{0,1\}//' >&2; }
die() { echo "pdlc-indexes: $1" >&2; exit 2; }

while [ $# -gt 0 ]; do
    case "$1" in
        --sql) [ $# -ge 2 ] || die "--sql 需要 mysql 或 pg"; SQL="$2"; shift 2 ;;
        --min-days) [ $# -ge 2 ] || die "--min-days 需要一个正整数"; MIN_DAYS="$2"; shift 2 ;;
        --all) LIMIT=0; shift ;;
        -h|--help) usage; exit 0 ;;
        --) shift; while [ $# -gt 0 ]; do FILES+=("$1"); shift; done ;;
        -*) usage; die "未知参数：$1" ;;
        *) FILES+=("$1"); shift ;;
    esac
done
case "$MIN_DAYS" in ''|*[!0-9]*|0*|???????*) die "--min-days 需要一个正整数，收到「${MIN_DAYS}」" ;; esac

# 查询分两段：先结构、再使用统计。每段末尾各有一行结束标记——权限不够或中途断开时，
# 缺哪个标记就知道哪一段不完整，不会把半份结果当成全部。
mysql_sql() {
    # 开头两句只改本次会话：客户端默认 latin1 时中文名会导成 ?，不同的列看起来一样；my.cnf 开了 safe-updates 时结果只给前 1000 行
    cat <<'SQLEOF'
SET NAMES utf8mb4;
SET SESSION sql_select_limit=18446744073709551615, sql_big_selects=1;
SELECT JSON_OBJECT('t','meta','engine',IF(VERSION() LIKE '%MariaDB%','mariadb','mysql'),'version',VERSION(),'lctn',@@lower_case_table_names,
 'full',IF(EXISTS(SELECT 1 FROM information_schema.USER_PRIVILEGES WHERE PRIVILEGE_TYPE='SELECT') OR EXISTS(SELECT 1 FROM information_schema.SCHEMA_PRIVILEGES WHERE PRIVILEGE_TYPE='SELECT' AND DATABASE() LIKE TABLE_SCHEMA),1,0)) AS pdlc_index;
SELECT JSON_OBJECT('t','col','schema',s.TABLE_SCHEMA,'table',s.TABLE_NAME,'index',s.INDEX_NAME,'nonunique',s.NON_UNIQUE,'seq',s.SEQ_IN_INDEX,'column',s.COLUMN_NAME,'sub',s.SUB_PART,'dir',s.COLLATION,'type',s.INDEX_TYPE,'engine',t.ENGINE,'rows',t.TABLE_ROWS,'age',TIMESTAMPDIFF(SECOND,t.CREATE_TIME,NOW()),'ckey',c.COLUMN_KEY
 /*!80000 ,'visible',s.IS_VISIBLE */ /*!80013 ,'expr',s.EXPRESSION */ /*M!100600 ,'ignored',s.IGNORED */) AS pdlc_index
FROM information_schema.STATISTICS s JOIN information_schema.TABLES t ON t.TABLE_SCHEMA=s.TABLE_SCHEMA AND t.TABLE_NAME=s.TABLE_NAME AND CAST(t.TABLE_NAME AS BINARY)=CAST(s.TABLE_NAME AS BINARY)
LEFT JOIN information_schema.COLUMNS c ON c.TABLE_SCHEMA=s.TABLE_SCHEMA AND c.TABLE_NAME=s.TABLE_NAME AND CAST(c.TABLE_NAME AS BINARY)=CAST(s.TABLE_NAME AS BINARY) AND c.COLUMN_NAME=s.COLUMN_NAME
WHERE t.TABLE_TYPE IN ('BASE TABLE','SYSTEM VERSIONED') AND s.TABLE_SCHEMA NOT IN ('mysql','sys','information_schema','performance_schema') AND (DATABASE() IS NULL OR s.TABLE_SCHEMA=DATABASE());
SELECT JSON_OBJECT('t','fk','name',CONCAT(k.CONSTRAINT_SCHEMA,'.',k.TABLE_NAME,'.',k.CONSTRAINT_NAME),'schema',k.TABLE_SCHEMA,'table',k.TABLE_NAME,'column',k.COLUMN_NAME,'rschema',k.REFERENCED_TABLE_SCHEMA,'rtable',k.REFERENCED_TABLE_NAME,'rcolumn',k.REFERENCED_COLUMN_NAME) AS pdlc_index
FROM information_schema.KEY_COLUMN_USAGE k WHERE k.REFERENCED_TABLE_NAME IS NOT NULL;
SELECT JSON_OBJECT('t','end_structure','ncol',(SELECT COUNT(*) FROM information_schema.STATISTICS s JOIN information_schema.TABLES t ON t.TABLE_SCHEMA=s.TABLE_SCHEMA AND t.TABLE_NAME=s.TABLE_NAME AND CAST(t.TABLE_NAME AS BINARY)=CAST(s.TABLE_NAME AS BINARY)
 WHERE t.TABLE_TYPE IN ('BASE TABLE','SYSTEM VERSIONED') AND s.TABLE_SCHEMA NOT IN ('mysql','sys','information_schema','performance_schema') AND (DATABASE() IS NULL OR s.TABLE_SCHEMA=DATABASE())),
 'nfk',(SELECT COUNT(*) FROM information_schema.KEY_COLUMN_USAGE k WHERE k.REFERENCED_TABLE_NAME IS NOT NULL)) AS pdlc_index;
SELECT JSON_OBJECT('t','usage','enabled',IF(@@performance_schema=1
 AND EXISTS(SELECT 1 FROM performance_schema.setup_instruments WHERE NAME='wait/io/table/sql/handler' AND ENABLED='YES')
 AND EXISTS(SELECT 1 FROM performance_schema.setup_consumers WHERE NAME='global_instrumentation' AND ENABLED='YES')
 AND EXISTS(SELECT 1 FROM performance_schema.setup_actors WHERE `HOST`='%' AND `USER`='%' AND ENABLED='YES')
 AND NOT EXISTS(SELECT 1 FROM performance_schema.setup_actors WHERE ENABLED<>'YES')
 AND EXISTS(SELECT 1 FROM performance_schema.setup_objects WHERE OBJECT_TYPE='TABLE' AND OBJECT_SCHEMA='%' AND OBJECT_NAME='%' AND ENABLED='YES')
 AND NOT EXISTS(SELECT 1 FROM performance_schema.setup_objects WHERE OBJECT_TYPE='TABLE' AND ENABLED<>'YES' AND OBJECT_SCHEMA NOT IN ('mysql','sys','information_schema','performance_schema')),1,0),
 'lost',(SELECT SUM(VARIABLE_VALUE) FROM performance_schema.global_status WHERE VARIABLE_NAME IN ('Performance_schema_index_stat_lost','Performance_schema_table_handles_lost','Performance_schema_table_instances_lost')),
 'seconds',(SELECT VARIABLE_VALUE FROM /*!50700 performance_schema.global_status */ /*M! information_schema.GLOBAL_STATUS */ WHERE VARIABLE_NAME='Uptime')) AS pdlc_index;
SELECT JSON_OBJECT('t','use','schema',OBJECT_SCHEMA,'table',OBJECT_NAME,'index',INDEX_NAME,'n',COUNT_STAR) AS pdlc_index
FROM performance_schema.table_io_waits_summary_by_index_usage
WHERE INDEX_NAME IS NOT NULL AND OBJECT_SCHEMA NOT IN ('mysql','sys','information_schema','performance_schema') AND (DATABASE() IS NULL OR OBJECT_SCHEMA=DATABASE());
SELECT JSON_OBJECT('t','end','nuse',(SELECT COUNT(*) FROM performance_schema.table_io_waits_summary_by_index_usage WHERE INDEX_NAME IS NOT NULL AND OBJECT_SCHEMA NOT IN ('mysql','sys','information_schema','performance_schema') AND (DATABASE() IS NULL OR OBJECT_SCHEMA=DATABASE()))) AS pdlc_index;
SQLEOF
}
pg_sql() {
    # 后端进程被强杀后数据库自己恢复，使用次数全部归零，而 pg_stat_database.stats_reset 是空的、启动时间也没变（15 起）：
    # 归档统计的重置时间那时会更新，取两者里晚的
    cat <<'SQLEOF'
SELECT json_build_object('t','meta','engine','pg','version',current_setting('server_version'));
SELECT json_build_object('t','idx','oid',ix.indexrelid::text,'root',COALESCE(pg_partition_root(ix.indexrelid)::oid,ix.indexrelid)::text,'partitioned',i.relkind='I',
  'schema',n.nspname,'table',c.relname,'index',i.relname,'unique',ix.indisunique,'primary',ix.indisprimary,'valid',ix.indisvalid AND ix.indisready,
  'constraint',(SELECT min(conname) FROM pg_constraint WHERE conindid=ix.indexrelid AND contype IN ('p','u','x')),
  'fkref',EXISTS(SELECT 1 FROM pg_constraint WHERE conindid=ix.indexrelid AND contype='f'),
  'fkcol',EXISTS(SELECT 1 FROM pg_constraint k WHERE k.contype='f' AND k.conrelid=ix.indrelid
     AND k.conkey @> (string_to_array(ix.indkey::text,' ')::int2[])[1:cardinality(k.conkey)] AND k.conkey <@ (string_to_array(ix.indkey::text,' ')::int2[])[1:cardinality(k.conkey)]),
  'replident',ix.indisreplident,'cluster',ix.indisclustered,'excl',ix.indisexclusion,'immediate',ix.indimmediate,'am',am.amname,'nkey',ix.indnkeyatts,
  'cols',ARRAY(SELECT pg_get_indexdef(ix.indexrelid,k,false) FROM generate_series(1,ix.indnatts) k ORDER BY k),
  'opclass',string_to_array(ix.indclass::text,' '),'coll',string_to_array(ix.indcollation::text,' '),'opt',string_to_array(ix.indoption::text,' '),
  'attopt',ARRAY(SELECT COALESCE(a.attoptions::text,'') FROM pg_attribute a WHERE a.attrelid=ix.indexrelid ORDER BY a.attnum),
  'relopts',COALESCE(to_json(i.reloptions),'[]'::json),'expr',ix.indexprs IS NOT NULL,'pred',pg_get_expr(ix.indpred,ix.indrelid),'nnd',COALESCE(to_jsonb(ix)->>'indnullsnotdistinct','false'),
  'rows',c.reltuples::bigint,'size',pg_relation_size(ix.indexrelid))
FROM pg_index ix JOIN pg_class i ON i.oid=ix.indexrelid JOIN pg_class c ON c.oid=ix.indrelid JOIN pg_namespace n ON n.oid=c.relnamespace JOIN pg_am am ON am.oid=i.relam
WHERE n.nspname NOT IN ('pg_catalog','information_schema') AND n.nspname !~ '^pg_(toast|temp)' AND c.relkind IN ('r','p','m');
SELECT json_build_object('t','end_structure');
SELECT json_build_object('t','usage','enabled',CASE WHEN current_setting('track_counts')::bool THEN 1 ELSE 0 END,'lost',0,
  'seconds',floor(extract(epoch FROM now()-GREATEST(COALESCE(d.stats_reset,pg_postmaster_start_time()),(SELECT stats_reset FROM pg_stat_archiver))))::bigint) FROM pg_stat_database d WHERE d.datname=current_database();
SELECT json_build_object('t','use','oid',indexrelid::text,'n',idx_scan) FROM pg_stat_user_indexes;
SELECT json_build_object('t','end');
SQLEOF
}

if [ -n "$SQL" ]; then
    [ "${#FILES[@]}" -eq 0 ] || die "--sql 只打印查询，不接文件"
    case "$SQL" in
        mysql|mariadb) mysql_sql ;;
        pg|postgres|postgresql) pg_sql ;;
        *) die "--sql 只支持 mysql 或 pg，收到「${SQL}」" ;;
    esac
    exit 0
fi

[ "${#FILES[@]}" -gt 0 ] || { usage; die "没有给导出文件"; }
command -v jq >/dev/null 2>&1 || die "需要 jq"
jq -en '[limit(1; 1, 2)] == [1] and ("a" | ascii_downcase) == "a" and ([{"a":1}] | group_by(.a) | length) == 1' >/dev/null 2>&1 \
    || die "jq 版本太旧，需要 1.6 或更高"
for f in "${FILES[@]}"; do
    [ -f "$f" ] && [ -r "$f" ] || die "读不了文件：$f"
done

TMP="$(mktemp -d "${TMPDIR:-/tmp}/pdlc-indexes.XXXXXX")" || die "无法创建临时目录"
trap 'rm -rf "$TMP"' EXIT
giveup() { printf '无法判定：%s\n' "$1"; exit 3; }

# 逐行解析：一行一个 JSON 对象。认不出的行不跳过，整份判「无法判定」。
n=0
for f in "${FILES[@]}"; do
    n=$((n + 1))
    if LC_ALL=C od -An -tx1 -N2 "$f" | grep -qE '^ *(ff *fe|fe *ff)'; then
        giveup "${f} 是 UTF-16（多半是 PowerShell 的 > 写的）。改在 cmd 或 Git Bash 里重新导出"
    fi
    LC_ALL=C sed -e $'1s/^\xef\xbb\xbf//' -e $'s/\r$//' "$f" \
        | jq -R -c 'select(test("^\\s*$") or . == "pdlc_index" or test("^(mysql|mariadb): \\[Warning\\]") | not)
            | (try fromjson catch null) as $o
            | if ($o | type) == "object" and ($o.t | type) == "string" then $o else {t: "bad", line: .[0:120]} end' > "$TMP/$n.jsonl" \
        || giveup "${f} 解析失败"
done

# 同一份导出传了两次：会被当成两个实例，让人以为从库也查过了
i=2
while [ "$i" -le "$n" ]; do
    j=1
    while [ "$j" -lt "$i" ]; do
        if cmp -s "$TMP/$i.jsonl" "$TMP/$j.jsonl"; then die "${FILES[$((j - 1))]} 和 ${FILES[$((i - 1))]} 内容完全一样：同一份导出不要传两次，从库要在从库上另导"; fi
        j=$((j + 1))
    done
    i=$((i + 1))
done

i=1
: > "$TMP/list"
while [ "$i" -le "$n" ]; do echo "$TMP/$i.jsonl" >> "$TMP/list"; i=$((i + 1)); done

cat > "$TMP/load.jq" <<'JQEOF'
# 一份导出 → {file, engine, problem, usage_problem, days, indexes:[…]}
def num: if type == "number" then . elif type == "string" then (tonumber? // null) else null end;
def lost_name: type == "string" and test("[?\uFFFD]");
def low($on): if $on and type == "string" then ascii_downcase else . end;
def days($u): (($u.seconds | num) // 0) / 86400;
def usage_problem($u; $ended; $short):
  if ($u | not) or ($ended | not) then "使用统计没导出来（权限不够或中途断开）"
  elif $short then "使用统计的行数比库里的少，没导完整"
  elif ($u.enabled | num) != 1 then "使用统计没打开，或 setup_objects / setup_actors 关掉了一部分表或账号（MySQL / MariaDB 要开 performance_schema，PostgreSQL 要开 track_counts）"
  elif ($u.lost | num) == null or ($u.seconds | num) == null then "使用统计读不全"
  elif ($u.lost | num) > 0 then "performance_schema 的索引统计装不下，丢了一部分"
  else null end;
. as $rows
| ($rows | map(select(.t == "bad"))) as $bad
| ($rows | map(select(.t == "meta"))) as $metas
| ($metas[0] // {}) as $meta
| ($rows | any(.t == "end_structure")) as $s_end
| ($rows | any(.t == "end")) as $u_end
| ($rows | map(select(.t == "usage")) | .[0]) as $u
| ($rows | map(select(.t == "end_structure")) | .[0]) as $se
| (reduce $rows[] as $x ({}; .[$x.t] += 1)) as $cnt
| ((($rows | map(select(.t == "end")) | .[0].nuse) | num) as $n | $n != null and ($cnt.use // 0) < $n) as $short
| (if ($bad | length) > 0 then "有认不出的行：\($bad[0].line)（要用 mysql -N -B -r 或 psql -XAtq 导出）"
   elif ($metas | length) != 1 then "开头的版本信息有 \($metas | length) 份（应当正好 1 份；多个实例请分成多个文件）"
   elif ($meta.engine | IN("mysql", "mariadb", "pg") | not) then "认不出数据库类型"
   elif ($s_end | not) then "索引定义没有导完整（查询中途报错或断开）"
   elif (($se.ncol | num) != null and ($cnt.col // 0) != ($se.ncol | num)) or (($se.nfk | num) != null and ($cnt.fk // 0) != ($se.nfk | num))
     then "导出的行数和库里的对不上：结果被截断了（客户端开了 safe-updates / select_limit），或导出时正好有人改表结构"
   elif $meta.engine != "pg" and any($rows[] | select(.t == "col") | .schema, .table, .index, .column; lost_name)
     then "表名、索引名或列名里有 ?：多半是导出时字符集不对，中文变成了问号，不同的列会看起来一样。用新版 --sql 打印的查询重新导出"
   else null end) as $problem
| if $problem then {problem: $problem}
  else
    (usage_problem($u; $u_end; $short)) as $up
    | (if $meta.engine == "pg" then
         (reduce ($rows[] | select(.t == "use")) as $r ({}; .[$r.oid] = ($r.n | num))) as $use
         | ($rows | map(select(.t == "idx"))) as $all
         # 分区表：子分区上的索引不能单独删，只看最上层那一个，使用次数取各分区之和
         | (reduce $all[] as $x ({}; .[$x.root] += [if $x.partitioned then 0 else $use[$x.oid] end])) as $sum
         | (reduce $all[] as $x ({}; .[$x.root] += ($x.size // 0))) as $size
         # 约束、复制标识、外键可能只挂在某个分区的索引上，删最上层会连带删掉：任一分区有就算有
         | (reduce $all[] as $x ({}; reduce ("fkref", "fkcol", "replident", "cluster", "excl") as $f (.; if $x[$f] then .[$x.root][$f] = true else . end))) as $has
         | $all | map(select(.oid == .root) | . as $x | {
             schema, table, index, unique, primary, valid, constraint, partitioned, expr, size: $size[$x.root], immediate,
             rows: (if .partitioned and .rows <= 0 then null else .rows end),
             pinned: any($has[$x.root] | .fkref, .replident, .cluster, .excl; . == true), fk: ($has[$x.root].fkcol == true), age: 1e9, type: .am, visible: true, prefixable: (.am == "btree"), pred: (.pred // ""), nnd,
             keys: [range(0; .nkey) as $k | [$x.cols[$k], $x.opclass[$k], $x.coll[$k], $x.opt[$k], ($x.attopt[$k] // "")]],
             include: ($x.cols[$x.nkey:]), labels: $x.cols,
             # BRIN 的 pages_per_range 这类参数决定索引的精细程度；旧版导出里没有这一项，就当各不相同
             aopt: (if .am == "btree" or .am == "hash" then "" elif .relopts then (.relopts | sort | join(",")) else "?" + .oid end), uses: ($sum[$x.root] | if any(. == null) then null else add end)})
       else
         (($meta.lctn | num) != 0) as $ci
         | (reduce ($rows[] | select(.t == "use")) as $r ({}; .[[($r.schema, $r.table) | low($ci)] + [$r.index | ascii_downcase] | tojson] = ($r.n | num))) as $use
         | ($rows | map(select(.t == "fk")) | group_by(.name) | map(
             {k: ([.[0].schema, .[0].table] | map(low($ci))), c: (map(.column | ascii_downcase) | sort)},
             {k: ([.[0].rschema, .[0].rtable] | map(low($ci))), c: (map(.rcolumn | ascii_downcase) | sort)})) as $fks
         | (reduce ($rows[] | select(.t == "col" and .index == "PRIMARY")) as $r ({}; .[[$r.schema, $r.table] | tojson] = true)) as $haspk
         | $rows | map(select(.t == "col")) | group_by([.schema, .table, .index]) | map(sort_by(.seq | num) | . as $cs | .[0] as $x
           | ([$x.schema, $x.table] | map(low($ci))) as $tk
           | [$cs[] | (.column // "" | ascii_downcase)] as $names
           | {schema: $x.schema, table: $x.table, index: $x.index, unique: (($x.nonunique | num) == 0), 
              # 没有显式主键时，InnoDB 拿第一个全列非空的唯一索引当主键（COLUMN_KEY 显示 PRI）：不能隐藏，也不该删
              primary: ($x.index == "PRIMARY" or (($x.nonunique | num) == 0 and ($haspk[[$x.schema, $x.table] | tojson] | not) and all($cs[]; .ckey == "PRI"))),
              valid: true, constraint: null, pinned: false, immediate: true, partitioned: false, expr: any($cs[]; .column == null), rows: ($x.rows | num), size: null,
              # 加删索引会把这张表的使用统计清零，建表时间也随之更新：统计时长按两者里短的算
              age: ((($x.age | num) // 0) / 86400),
              broken: (([$cs[].seq | num]) != [range(1; ($cs | length) + 1)]),
              fk: any($fks[]; .k == $tk and ((.c | length) as $n | .c == ($names[0:$n] | sort))),
              type: $x.type, aopt: "", visible: (($x.visible // "YES") == "YES" and ($x.ignored // "NO") == "NO"), prefixable: ($x.type == "BTREE"), pred: "", nnd: "",
              innodb: (($x.engine // "") | ascii_downcase == "innodb"),
              keys: [$cs[] | [(if .column != null then (.column | ascii_downcase) elif .expr != null then "(" + .expr + ")" else "?" + (.index | tojson) end), (.sub | num), .dir]],
              include: [], labels: [$cs[] | (.column // (if .expr then "(" + .expr + ")" else "（表达式）" end)) + (if .sub != null then "(\(.sub))" else "" end) + (if .dir == "D" then " DESC" else "" end)],
              uses: ($use[$tk + [$x.index | ascii_downcase] | tojson] // 0)})
       end) as $idx
    | (if $up then $up elif ($idx | length) > 0 and all($idx[]; .uses == 0) then "所有索引的使用次数都是 0，统计多半刚被清零，或导出的是没有流量的库" else null end) as $up
    | if ($idx | length) == 0 then {problem: "导出里一个索引都没有（库名不对，或账号看不到这些表）"}
      elif any($idx[]; .broken == true) then {problem: "有索引的列不连续，导出不完整"}
      else {engine: $meta.engine, version: $meta.version, partial: ($meta.engine != "pg" and ($meta | has("full")) and ($meta.full | num) != 1), usage_problem: $up, days: days($u // {}), indexes: $idx} end
  end
JQEOF

i=1
while [ "$i" -le "$n" ]; do
    jq -s -c -f "$TMP/load.jq" "$TMP/$i.jsonl" > "$TMP/$i.json" 2> "$TMP/err" || giveup "${FILES[$((i - 1))]} 的内容和预期不符（$(head -c 200 "$TMP/err")）"
    p="$(jq -r '.problem // empty' "$TMP/$i.json")"
    [ -z "$p" ] || giveup "${FILES[$((i - 1))]}：$p"
    i=$((i + 1))
done

cat > "$TMP/report.jq" <<'JQEOF'
def id: [.schema, .table, .index];
def shape: [.unique, .primary, .type, .aopt, .pred, .nnd, .keys, .include];
def cell: tostring | gsub("[\r\n]+"; " ") | gsub("\\|"; "\\|");
def tick: cell | if contains("`") then "`` \(.) ``" else "`\(.)`" end;
def tbl: "\(.schema).\(.table)" | tick;
def cols: "(\(.labels[0:(.keys | length)] | join(", ")))" + (if (.include | length) > 0 then " INCLUDE (\(.include | join(", ")))" else "" end)
  + (if .pred != "" then " WHERE \(.pred)" else "" end);
def human: if . == null then "—" elif . >= 1073741824 then "\((. / 1073741824 * 10 | floor) / 10) GB" elif . >= 1048576 then "\((. / 1048576 * 10 | floor) / 10) MB" else "\((. / 1024) | floor) KB" end;
def rowsof: if .rows == null or .rows < 0 then "未知" else "约 \(.rows)" end;
def qm: "`" + gsub("`"; "``") + "`";
def qp: "\"" + gsub("\""; "\"\"") + "\"";

# b 的一个键能不能顶替 a 的同位置键。MySQL 的前缀长度：整列能顶替前缀，反过来不行
def keycover($eng; $a; $b):
  if $eng == "pg" then $a == $b
  else $a[0] == $b[0] and $a[2] == $b[2] and ($b[1] == null or ($a[1] != null and $b[1] >= $a[1])) end;
def samekeys($eng; $a; $b): ($a | length) == ($b | length) and all(range(0; $a | length); keycover($eng; $a[.]; $b[.]));
def usable: .valid and .visible;
# a 可以被 b 顶替：完全重复，或 a 是 b 的最左前缀。唯一索引还担着约束，只有 b 也是同样列的唯一索引才算
def covered($eng; $a; $b):
  ($a.keys | length) as $n | ($b.keys | length) as $m
  | ($a.type == $b.type) and ($a.aopt == $b.aopt) and ($a.pred == $b.pred) and ($b | usable) and ($a.type != "FULLTEXT")
  and ($n == $m or ($n < $m and $a.prefixable))
  and samekeys($eng; $a.keys; $b.keys[0:$n])
  and (($a.include - (($b.labels) // [])) | length) == 0
  and (if $a.unique then $n == $m and $b.unique and $a.nnd == $b.nnd and ($a.keys == $b.keys) and $a.immediate == $b.immediate else true end);
# 互相能顶替时留哪个：主键 > 被外键引用 > 约束 > 唯一 > 用得多 > 名字靠前
def rank: [(if .primary then 0 else 1 end), (if .pinned then 0 else 1 end), (if .immediate then 0 else 1 end), (if .constraint then 0 else 1 end), (if .unique then 0 else 1 end), -(.uses // 0), .index];
def counted: .type != "FULLTEXT" and .type != "SPATIAL";
def droppable: (.primary or .pinned) | not;
def ver: [(.version | tostring | scan("[0-9]+")) | tonumber] | .[0:2];
def can_hide: if .engine == "mariadb" then ver >= [10, 6] else ver >= [8, 0] end;

def cap($lim): if $lim > 0 and length > $lim then .[0:$lim] else . end;
def more($lim): if $lim > 0 and length > $lim then ["", "还有 \(length - $lim) 个没列出，加 `--all` 看全部。"] else [] end;

. as $files
| $files[0] as $m
| if any($files[]; .engine != $m.engine) then {code: 3, out: ["无法判定：几份导出来自不同的数据库类型。多个文件只用于同一个库的主库和从库"]}
  elif any($files[]; ([.indexes[] | {k: id, s: shape}] | sort_by(.k)) != ([$m.indexes[] | {k: id, s: shape}] | sort_by(.k)))
  then {code: 3, out: ["无法判定：几份导出的索引不一样，不是同一个库的主库和从库（或从库上单独加减过索引），请分开检查"]}
  else
    ([$files[].usage_problem | select(. != null)] | .[0]) as $up
    | ([$files[].days] | min) as $days
    | (reduce $files[].indexes[] as $x ({}; ($x | id | tojson) as $k | .[$k] += [$x.uses])) as $uses
    | (reduce $files[] as $f ({}; reduce $f.indexes[] as $x (.; ($x | id | tojson) as $k | .[$k] = ([.[$k] // 1e9, $x.age, $f.days] | min)))) as $span
    # 某个实例上不可见或失效的索引，在那个实例上顶替不了别人：各实例都可用才算可用
    | (reduce $files[].indexes[] as $x ({}; ($x | id | tojson) as $k | .[$k] = {visible: ((.[$k].visible != false) and $x.visible), valid: ((.[$k].valid != false) and $x.valid)})) as $ok
    | [$m.indexes[] | (id | tojson) as $k | .visible = $ok[$k].visible | .valid = $ok[$k].valid | .span = $span[$k] | .uses = ($uses[$k] | if any(. == null) then null else add end)] as $idx
    | [$idx | group_by([.schema, .table])[] | . as $g
        | [range(0; length) as $i | $g[$i] as $a | select(($a | droppable) and ($a | usable))
           | [range(0; $g | length) | select(. != $i) | $g[.] | select(covered($m.engine; $a; .))
              | select((covered($m.engine; .; $a) | not) or (rank < ($a | rank)))] as $by
           | select(($by | length) > 0) | {a: $a, by: $by}] as $red
        | ([$red[].a.index]) as $gone
        | $red[] | {a, b: (([.by[] | select(.index as $n | $gone | index([$n]) | not)] + .by) | .[0])}] as $red
    # MariaDB 的 UNIQUE(… WITHOUT OVERLAPS) 在 information_schema 里和普通唯一索引一模一样，分不出来就不建议删
    | [$red[] | select($m.engine == "mariadb" and .a.unique)] as $unsure
    | [$red[] | select(($m.engine == "mariadb" and .a.unique) | not)] as $red
    | ([$red[] | .a | id]) as $redids
    # 顶替了别人的索引：被顶替的那个只要有人用过（或查不到），删掉它之后就全靠这一个，不能再算没用到
    | ([$red[] | select(.a.uses != 0) | .b | id]) as $heirs
    | [$idx[] | select(.valid | not)] as $invalid
    | [$idx[] | select(.visible | not)] as $hidden
    | [$idx[] | select(.valid and .visible and (.unique | not) and droppable and (.constraint == null)) | select((id) as $x | $redids | index([$x]) | not) | select((id) as $x | $heirs | index([$x]) | not)] as $cand
    | [$cand[] | select(.uses == 0 and counted)] as $zero
    | [$cand[] | select(.uses == 0 and (counted | not))] as $nocount
    | [$zero[] | select(.fk)] as $fkidx
    | [$zero[] | select((.fk | not) and .span < $min)] as $young
    | ([$zero[] | select((.fk | not) and .span >= $min)] | sort_by([-(.size // 0), -(.rows // 0), .schema, .table, .index])) as $unused
    | any($cand[]; .uses == null) as $nousage
    | (if $up then $up elif $days < $min then "使用统计只累计了 \(($days * 10 | floor) / 10) 天，不到 \($min) 天" elif $nousage then "有索引查不到使用次数" else null end) as $why
    | (if $why then [] else $unused end) as $drop
    | any($files[]; .partial) as $partial
    | {code: (if (($red | length) + ($drop | length) + ($invalid | length) + ($unsure | length)) > 0 then 1 elif $why or $partial or ($young | length) > 0 then 3 else 0 end),
       out: (
        ["## 索引检查（\({mysql: "MySQL", mariadb: "MariaDB", pg: "PostgreSQL"}[$m.engine]) \($m.version | cell)）", "",
         "看了 \($idx | length) 个索引、\([$idx[] | [.schema, .table]] | unique | length) 张表、\($files | length) 个实例；使用统计：\(if $up then $up else "最短的一个实例累计 \(($days * 10 | floor) / 10) 天" end)。", ""]
        + (if $partial then ["**可能只看到了一部分表**：导出用的账号没有整个库的 SELECT 权限（或权限来自角色，查不出来）。对一下上面的表数，对不上就换个账号重新导出。", ""] else [] end)
        + (if ($red | length) > 0 then
            ["### 重复或被覆盖的索引（\($red | length) 个）", "", "| 表 | 可以删 | 被谁顶替 | 关系 | 大小 | 表行数 |", "|---|---|---|---|---|---|"]
            + ($red | cap($lim) | map("| \(.a | tbl) | \(.a.index | tick) \(.a | cols | cell) | \(.b.index | tick) \(.b | cols | cell) | \(if (.a.keys | length) < (.b.keys | length) then "最左前缀" elif .a.keys == .b.keys and .a.include == .b.include then "完全重复" else "键列相同，后者更全" end) | \(.a.size | human) | \(.a | rowsof) |"))
            + ($red | more($lim)) + [""]
            + (if $m.engine != "pg" and any($red[]; .a.innodb and (.a.keys | length) < (.b.keys | length)) then
                ["- 最左前缀的先查一遍代码：InnoDB 的二级索引末尾自带主键，`WHERE a = ? ORDER BY 主键` 用 `(a)` 不用排序，换成 `(a, b)` 就要排序。有这种查询就留着", ""] else [] end)
            + (if any($red[]; .a.constraint) then ["- 其中有的是唯一约束自带的索引，要删约束，不能直接 `DROP INDEX`", ""] else [] end)
           else [] end)
        + (if ($drop | length) > 0 then
            ["### 没用到的索引（\($drop | length) 个，统计满 \($min) 天）", "", "| 表 | 索引 | 大小 | 表行数 | 注意 |", "|---|---|---|---|---|"]
            + ($drop | cap($lim) | map("| \(tbl) | \(.index | tick) \(cols | cell) | \(.size | human) | \(rowsof) | \(if .expr and $m.engine == "pg" then "表达式索引还给优化器提供统计信息，删前后各看一次 EXPLAIN" else "—" end) |"))
            + ($drop | more($lim)) + [""]
            + (if $m.engine == "pg" then ["PostgreSQL 查不出索引是哪天建的：先到迁移记录里确认它建了不止 \($min) 天，刚建的当然还没人用。", ""]
               else ["有两种清零这里看不出来（时长仍按启动时间算）：手工清空过 `performance_schema` 的统计表，或给表改过名（MySQL 8 的 `RENAME TABLE`）。先问一声 DBA。", ""] end)
           else [] end)
        + (if ($invalid | length) > 0 then
            ["### 失效的索引（\($invalid | length) 个）", "", "多半是 `CREATE INDEX CONCURRENTLY` 中途失败留下的：查询用不上，写入照样要维护。先确认没有正在建的索引（`pg_stat_progress_create_index`），再删掉重建。分区表最上层的索引失效，是还有分区没挂上对应的索引，补上即可。", ""]
            + ($invalid | cap($lim) | map("- \(tbl)：\(.index | tick) \(cols | cell)")) + ($invalid | more($lim)) + [""]
           else [] end)
        + (if $why then ["**没用到的索引：无法判定**——\($why)。" + (if ($up | not) and (($unused + $young) | length) > 0 then "目前有 \(($unused + $young) | length) 个使用次数是 0，攒够天数再判。" else "" end), ""]
           elif ($young | length) > 0 then ["**有 \($young | length) 个索引无法判定有没有用**：使用次数是 0，但所在的表最近改过结构（加删索引会把这张表的使用统计清零），统计不到 \($min) 天。涉及 \([$young[] | tbl] | unique | join("、"))。", ""]
           else [] end)
        + (if ($nocount | length) > 0 then ["全文 / 空间索引有 \($nocount | length) 个显示使用次数是 0，但数据库不给这类索引计数（实际用了也是 0），不能据此说没用到。", ""] else [] end)
        + (if ($fkidx | length) > 0 and ($why | not) then ["外键列上的索引有 \($fkidx | length) 个使用次数是 0，没有列进来：删改父表的行、检查外键都要用它（MySQL 也不让删）。", ""] else [] end)
        + (if ($unsure | length) > 0 then ["列相同的唯一索引有 \($unsure | length) 对：\([$unsure[] | "\(.a | tbl) 的 \(.a.index | tick) 与 \(.b.index | tick)"] | join("、"))。先看 `SHOW CREATE TABLE`：带 `WITHOUT OVERLAPS` 的是在挡重叠时间段，不能删；都不带才是重复。", ""] else [] end)
        + (if ($hidden | length) > 0 then ["已经设为不可见的索引：\([$hidden[] | "\(tbl) 的 \(.index | tick)"] | join("、"))。观察期过了、没有变慢，就可以删。", ""] else [] end)
        + (if (($red | length) + ($drop | length)) > 0 then
            ["### 怎么删", "",
             "1. 在代码里搜索引名：`FORCE INDEX` / `USE INDEX` 写死了名字的，删掉索引后语句会直接报错；ORM 的索引声明（`@Index`、`models.Index`、Prisma `@@index`）也要一起去掉，否则下次又建回来",
             "2. " + (if ($files | length) == 1 then "这次只看了一个实例。有从库就在每个从库上也导一份，一起传进来——从库上的查询不计入主库的次数" else "已合并 \($files | length) 个实例的使用次数；确认没有漏掉的从库" end),
             "3. " + (if $m.engine == "pg" then "先存下 `pg_get_indexdef` 的结果，再用 `DROP INDEX CONCURRENTLY` 删（不锁写，不能放在事务里；分区表最上层的索引不支持 CONCURRENTLY，要挑低峰）"
                      elif ($m | can_hide | not) then "这个版本不能把索引设为不可见，先存下 `SHOW CREATE TABLE` 的结果再删，挑低峰"
                      elif $m.engine == "mariadb" then "先设为忽略：`ALTER TABLE … ALTER INDEX … IGNORED`（随时能改回 `NOT IGNORED`），观察至少一个业务周期，没有变慢再 `DROP INDEX`"
                      else "先设为不可见：`ALTER TABLE … ALTER INDEX … INVISIBLE`（瞬间完成，随时能改回 `VISIBLE`），观察至少一个业务周期，没有变慢再 `DROP INDEX`" end),
             "4. 一次删一个，写成迁移（`/pdlc-db-migrate`），回滚脚本就是重建它", ""]
            + ["```sql"]
            + ([($red[] | .a), $drop[]] | cap($lim) | map(
                if $m.engine == "pg" then
                  (if .constraint then "ALTER TABLE \(.schema | qp).\(.table | qp) DROP CONSTRAINT \(.constraint | qp);"
                   else "DROP INDEX \(if .partitioned then "" else "CONCURRENTLY " end)\(.schema | qp).\(.index | qp);" end)
                elif ($m | can_hide | not) then "ALTER TABLE \(.schema | qm).\(.table | qm) DROP INDEX \(.index | qm);"
                elif $m.engine == "mariadb" then "ALTER TABLE \(.schema | qm).\(.table | qm) ALTER INDEX \(.index | qm) IGNORED;"
                else "ALTER TABLE \(.schema | qm).\(.table | qm) ALTER INDEX \(.index | qm) INVISIBLE;" end))
            + ["```"]
            + ([$red[], $drop[]] | more($lim))
           elif ($invalid | length) == 0 and ($why | not) and ($young | length) == 0 and ($unsure | length) == 0 and ($partial | not) then ["没有发现重复、被覆盖或没用到的索引。"] else [] end))}
  end
JQEOF

set --
while IFS= read -r p; do set -- "$@" "${p%.jsonl}.json"; done < "$TMP/list"
jq -s -c --argjson min "$MIN_DAYS" --argjson lim "$LIMIT" -f "$TMP/report.jq" "$@" > "$TMP/out.json" 2> "$TMP/err" \
    || giveup "分析失败（$(head -c 300 "$TMP/err")）"
jq -r '.out[]' "$TMP/out.json"
exit "$(jq -r '.code' "$TMP/out.json")"
