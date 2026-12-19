#!/usr/bin/env bash
# pdlc-locks.sh —— 读死锁、长事务与锁等待的现场输出，出 Markdown 摘要与对症建议（只读，不连数据库）
#
# 用法：bash pdlc-locks.sh [--long-tx-sec N] [--format auto|mysql|pg] <文件>...
#
#   mysql  MySQL / MariaDB 的 SHOW ENGINE INNODB STATUS 输出（\G 或 mysql -e 的转义单行都认），读
#          LATEST DETECTED DEADLOCK（两个事务的语句、持有与等待的锁、回滚了谁）和 TRANSACTIONS（长事务、LOCK WAIT）；
#          也认 innodb_print_all_deadlocks 写进错误日志的死锁（要 log_error_verbosity = 3，默认的 2 不写事务分隔）
#   pg     PostgreSQL 服务器日志（消息为英文，lc_messages = 'C'）：deadlock detected 与 DETAIL 里的 Process … waits for …；
#          log_lock_waits 打出的 still waiting / acquired；idle-in-transaction 超时断开的连接
#   auto   按内容判断（默认）
#   --long-tx-sec N  MySQL 里 ACTIVE 达到 N 秒算长事务（默认 10）；PostgreSQL 日志不记事务时长，不受它影响
#
# 建议只在输出里看得出依据时才给（加锁顺序相反、等值条件却在主键上加 next-key 锁、插入意向锁等间隙锁、
# 事务空闲却开着、外键检查等锁、改表结构等表锁），看不出就说看不出，不猜。
#
# 退出码：0 没发现死锁、长事务或锁等待 · 1 发现了 · 2 参数错误或文件读不了
#         3 认不出格式（或输出不完整）——不是「没问题」
# 兼容 macOS 自带的 bash 3.2 与 BSD awk（只用 POSIX awk）。
set -u

LONG=10
FORMAT=auto
FILES=()

usage() { sed -n '3,22p' "$0" | sed 's/^# \{0,1\}//' >&2; }
die() { echo "pdlc-locks: $1" >&2; exit 2; }

while [ $# -gt 0 ]; do
    case "$1" in
        --long-tx-sec) [ $# -ge 2 ] || die "--long-tx-sec 需要一个正整数"; LONG="$2"; shift 2 ;;
        --format) [ $# -ge 2 ] || die "--format 需要 auto / mysql / pg"; FORMAT="$2"; shift 2 ;;
        -h|--help) usage; exit 0 ;;
        --) shift; while [ $# -gt 0 ]; do FILES+=("$1"); shift; done ;;
        -*) usage; die "未知参数：$1" ;;
        *) FILES+=("$1"); shift ;;
    esac
done
case "$LONG" in ''|*[!0-9]*|0) die "--long-tx-sec 需要一个正整数，收到「${LONG}」" ;; esac
case "$FORMAT" in auto|mysql|pg) ;; *) die "--format 只支持 auto / mysql / pg，收到「${FORMAT}」" ;; esac
[ "${#FILES[@]}" -gt 0 ] || { usage; die "没有给文件"; }
for f in "${FILES[@]}"; do
    [ -f "$f" ] && [ -r "$f" ] || die "读不了文件：$f"
done

TMP="$(mktemp -d "${TMPDIR:-/tmp}/pdlc-locks.XXXXXX")" || die "无法创建临时目录"
trap 'rm -rf "$TMP"' EXIT

# ---------------------------------------------------------------- MySQL / InnoDB
# 输出 Markdown，最后一行是「@@COUNTS 死锁数 长事务数 锁等待数」
mysql_awk() {
    awk -v long="$LONG" -v src="$2" '
    function trim(s) { sub(/^[ \t]+/, "", s); sub(/[ \t\r]+$/, "", s); return s }
    function code(s) {
        gsub(/[ \t]+/, " ", s); s = trim(s); gsub(/\|/, "\\|", s)
        if (length(s) > 200) s = substr(s, 1, 197) "…"
        return index(s, "`") ? "`` " s " ``" : "`" s "`"
    }
    # 去掉开头的注释与空白，转小写，单引号字符串换成 ?
    function plain(s) {
        s = tolower(s)
        while (match(s, /^[ \t]*\/\*/)) { if (!sub(/^[ \t]*\/\*([^*]|\*[^\/])*\*\//, "", s)) break }
        gsub(/\047([^\047\\]|\\.|\047\047)*\047/, "?", s)
        gsub(/[ \t\r\n]+/, " ", s)
        return trim(s)
    }
    function lockstmt(s) { s = plain(s); return (s ~ /^(update|delete) / || s ~ / for update| for share| lock in share mode/) }
    # WHERE 部分（到 ORDER BY / GROUP BY / LIMIT / FOR UPDATE 为止），没有 WHERE 返回空
    function wherepart(s,    w) {
        s = plain(s)
        if (!match(s, / where /)) return ""
        w = substr(s, RSTART + RLENGTH)
        sub(/ (order by|group by|limit|for update|for share|lock in share mode).*$/, "", w)
        return w
    }
    function eqonly(s,    w) {
        w = wherepart(s)
        if (w == "" || index(w, "=") == 0) return 0
        if (w ~ /[<>!]/ || w ~ /(^| )(between|like|in|or) / || w ~ / in\(/) return 0
        return 1
    }
    function eqcols(s,    w, out, c) {
        w = wherepart(s); out = ""
        while (match(w, /[a-z_][a-z0-9_$`.]* *=/)) {
            c = substr(w, RSTART, RLENGTH); sub(/ *=$/, "", c); gsub(/`/, "", c)
            if (index("、" out "、", "、" c "、") == 0) out = (out == "" ? c : out "、" c)
            w = substr(w, RSTART + RLENGTH)
        }
        return out
    }
    function tblname(l,    t) {
        if (!match(l, /table `[^`]*`(\.`[^`]*`)?/)) return "?"
        t = substr(l, RSTART + 6, RLENGTH - 6); sub(/^`[^`]*`\./, "", t); gsub(/`/, "", t)
        return t
    }
    # 解析一行 RECORD LOCKS / TABLE LOCK，记成第 nl 把锁
    function newlock(l, owner, part,    m) {
        nl++; L_own[nl] = owner; L_part[nl] = part; L_recs[nl] = 0; L_sup[nl] = 0; L_keys[nl] = " "
        L_tbl[nl] = tblname(l); L_idx[nl] = ""; L_sp[nl] = ""
        m = ""
        if (match(l, /lock[ _]mode [A-Z-]+/)) { m = substr(l, RSTART, RLENGTH); sub(/^lock[ _]mode /, "", m) }
        L_mode[nl] = m
        if (l ~ /^TABLE LOCK/) { L_kind[nl] = "table"; return }
        if (match(l, /index [^ ]+ of table/)) { L_idx[nl] = substr(l, RSTART + 6, RLENGTH - 15); gsub(/`/, "", L_idx[nl]) }
        if (match(l, /space id [0-9]+ page no [0-9]+/)) { L_sp[nl] = substr(l, RSTART, RLENGTH); gsub(/[^0-9]+/, ":", L_sp[nl]) }
        if (l ~ /insert intention/) L_kind[nl] = "ii"
        else if (l ~ /locks gap before rec/) L_kind[nl] = "gap"
        else if (l ~ /locks rec but not gap/) L_kind[nl] = "rec"
        else L_kind[nl] = "nk"
    }
    function addrec(l,    h) {
        if (!nl || !match(l, /heap no [0-9]+/)) return
        h = substr(l, RSTART + 8, RLENGTH - 8)
        L_recs[nl]++; L_keys[nl] = L_keys[nl] L_sp[nl] ":" h " "
        if (h == 1) L_sup[nl] = 1
    }
    function kindname(k) {
        if (k == "ii") return "插入意向锁（insert intention）"
        if (k == "gap") return "间隙锁（gap）"
        if (k == "rec") return "记录锁"
        if (k == "nk") return "next-key 锁（记录 + 前面的间隙）"
        return "表锁"
    }
    function lockdesc(i,    s) {
        s = L_tbl[i] (L_idx[i] != "" ? "." L_idx[i] : "") " " L_mode[i] " " kindname(L_kind[i])
        if (L_recs[i] > 0) s = s " · " L_recs[i] " 条记录"
        if (L_sup[i]) s = s "（含 supremum：锁到索引末尾）"
        return s
    }
    function locksof(owner, part,    i, s) {
        s = ""
        for (i = 1; i <= nl; i++) if (L_own[i] == owner && L_part[i] == part) s = (s == "" ? "" : s "；") lockdesc(i)
        return s
    }
    # owner 等待的记录里有没有 other 持有的（同一 space:page:heap）
    function blocks(waiter, holder,    i, j, n, k, ks) {
        for (i = 1; i <= nl; i++) {
            if (L_own[i] != waiter || L_part[i] != "wait") continue
            n = split(trim(L_keys[i]), ks, " ")
            for (j = 1; j <= nl; j++) {
                if (L_own[j] != holder || L_part[j] != "hold") continue
                for (k = 1; k <= n; k++) if (index(L_keys[j], " " ks[k] " ")) return 1
            }
        }
        return 0
    }
    function hint(s) { if (!(s in seen)) { seen[s] = 1; hints = hints "- " s "\n" } }
    # 等值条件、却在主键（聚簇索引）上加 next-key 锁：按主键等值命中只锁记录本身，按唯一键找不到是间隙锁，
    # 出现 next-key 多半是条件列没有可用索引、全表扫描，扫过的行全被锁住
    # 同一张表、同一组条件列的语句合成一条提示
    function ni_emit(    i, k) {
        for (i = 1; i <= NI_n; i++) {
            k = NI_k[i]
            hint("条件列疑似没有索引：" NI_s[k] " 的条件是等值（" NI_c[k] "），却在 " NI_t[k] " 的主键 PRIMARY 上加了 next-key 锁——按索引等值定位只会锁命中的记录，锁在主键上逐行加 next-key 多半是全表扫描，扫过的每一行都被锁到事务结束（REPEATABLE READ）。给 " k " 建索引（先用 EXPLAIN 确认是 type: ALL），或改用有索引的列定位要改的行")
            delete NI_s[k]
        }
        NI_n = 0
    }
    function noindex(owner, sql,    i, c, k) {
        if (!lockstmt(sql) || !eqonly(sql)) return 0
        for (i = 1; i <= nl; i++) {
            if (L_own[i] != owner || L_kind[i] != "nk" || L_idx[i] != "PRIMARY") continue
            c = eqcols(sql); k = L_tbl[i] "(" c ")"
            if (!(k in NI_s)) { NI_n++; NI_k[NI_n] = k; NI_t[k] = L_tbl[i]; NI_c[k] = c; NI_s[k] = code(sql) }
            else if (index(NI_s[k], code(sql)) == 0) NI_s[k] = NI_s[k] "、" code(sql)
            return 1
        }
        return 0
    }
    function dl_reset(    i) {
        for (i in D_hdr) delete D_hdr[i]
        for (i in D_sql) delete D_sql[i]
        nl = 0; ntx = 0; cur = 0; part = ""; victim = ""; inq = 0; dl_open = 1
    }
    function dl_flush(    i, j, row, ni, gi, ordered, tbls, t) {
        if (!dl_open) return
        dl_open = 0; inq = 0; cur = 0
        if (ntx == 0) return
        ndl++
        hints = ""; for (i in seen) delete seen[i]
        print "### 死锁 " ndl (dl_time != "" ? "（" dl_time "）" : "")
        print ""
        print "| 事务 | 当前语句 | 持有的锁 | 等待的锁 |"
        print "|---|---|---|---|"
        for (i = 1; i <= ntx; i++) {
            row = "(" i ") " D_hdr[i] (victim == i ? " · **被回滚**" : "")
            print "| " row " | " (D_sql[i] != "" ? code(D_sql[i]) : "（未记录）") " | " \
                (locksof(i, "hold") != "" ? locksof(i, "hold") : "（输出未列出）") " | " \
                (locksof(i, "wait") != "" ? locksof(i, "wait") : "—") " |"
        }
        print ""
        ni = 0
        for (i = 1; i <= ntx; i++) ni += noindex(i, D_sql[i])
        ni_emit()
        gi = 0
        for (i = 1; i <= nl; i++) {
            if (L_part[i] != "wait" || L_kind[i] != "ii") continue
            for (j = 1; j <= ntx; j++) if (j != L_own[i] && blocks(L_own[i], j)) gi = 1
            if (gi) {
                hint("插入意向锁在等间隙锁：要往 " L_tbl[i] "." L_idx[i] " 的同一个间隙里插入，间隙被对方的 gap / next-key 锁占着，两边都插不进去。间隙锁是事务里更早的语句加的（这里只显示当前语句），常见是先用 SELECT … FOR UPDATE 查一个不存在的值、查不到再 INSERT（「先查后插」），或按范围 / 不存在的值 UPDATE、DELETE。改法：去掉「先锁后插」，直接 INSERT 靠唯一索引挡重复（捕获重复键错误）或用 INSERT … ON DUPLICATE KEY UPDATE；业务能接受时隔离级别用 READ COMMITTED（不加间隙锁）")
                break
            }
        }
        ordered = 0
        if (!ni && !gi) {
            for (i = 1; i <= ntx; i++) for (j = i + 1; j <= ntx; j++) if (blocks(i, j) && blocks(j, i)) ordered = 1
        }
        if (ordered) {
            tbls = ""
            for (i = 1; i <= nl; i++) if (L_part[i] == "wait" && index("、" tbls "、", "、" L_tbl[i] "、") == 0) tbls = (tbls == "" ? L_tbl[i] : tbls "、" L_tbl[i])
            t = (index(tbls, "、") ? "按不同顺序锁 " tbls " 的行" : "按不同顺序锁 " tbls " 的同一批行")
            hint("加锁顺序相反：两个事务" t "，各自先锁住一行、再去等对方已锁住的那行。统一加锁顺序：按主键升序处理；批量时先排序，或先 SELECT … WHERE id IN (…) ORDER BY id FOR UPDATE 一次锁齐再改")
        }
        if (!ni && !gi && !ordered) hint("成因从输出里看不出来：两边的语句与锁已列在上表，按表和索引核对两段代码的加锁顺序；当前语句之前的加锁语句不会出现在这里")
        if (victim != "") hint("被回滚的是事务 (" victim ")，它收到错误 1213（SQLSTATE 40001）。死锁无法完全避免：应用对 1213 做有限次整事务重试（不是只重试那一条语句）")
        printf "%s\n", hints
    }
    function tx_flush(    st) {
        if (!T_open) return
        T_open = 0; inq = 0
        if (T_active == "" || (T_active + 0 < long + 0 && !T_lw)) return
        nt++
        # 等锁的事务扣掉等待时间再比：只是一直在等锁的不算长事务，算锁等待
        lt = (T_active - (T_lw ? T_wsec : 0) >= long + 0)
        if (lt) nlong++
        if (T_lw) nwait++
        if (T_lw) st = "等锁 " T_wsec " 秒"
        else if (trim(T_q) == "") st = "空闲（开着事务但没在执行语句）"
        else st = "执行中"
        R_line[nt] = "| " T_id " | " T_active " | " st " | " T_rows " | " T_undo " | " (trim(T_q) != "" ? code(T_q) : "—") " | " (T_wlk ? lockdesc(T_wlk) : "—") " |"
        R_idle[nt] = (!T_lw && trim(T_q) == "" && lt) ? T_id " 持有 " T_rows " 个行锁" : ""
        R_run[nt] = (!T_lw && trim(T_q) != "" && lt)
        R_wait[nt] = T_lw
        R_rows[nt] = T_rows + 0
        R_id[nt] = T_id
        R_q[nt] = T_q
    }
    BEGIN { sec = ""; ndl = 0; nt = 0; nlong = 0; nwait = 0; nl = 0; dl_open = 0; T_open = 0; status_form = 0 }
    {
        line = $0; sub(/\r$/, "", line)
        # 错误日志（log_error_verbosity = 3）：头部行带「时间 线程 [Note] [MY-…] [InnoDB] 」前缀，尾部有空格
        if (match(line, /\[InnoDB\] +/)) {
            pre = substr(line, 1, RSTART - 1); line = trim(substr(line, RSTART + RLENGTH))
            if (line ~ /^Transactions deadlock detected/) {
                dl_flush(); dl_reset(); split(pre, pp, " "); dl_time = pp[1]; sec = "dl"; seen_dl = 1; next
            }
        }
        if (line ~ /INNODB MONITOR OUTPUT/) status_form = 1
        if (line == "LATEST DETECTED DEADLOCK") { dl_flush(); dl_reset(); dl_time = ""; sec = "dl"; want_time = 1; seen_dl = 1; next }
        if (line == "TRANSACTIONS") { dl_flush(); sec = "tx"; seen_tx = 1; next }
        if (line ~ /^(FILE I\/O|INSERT BUFFER AND ADAPTIVE HASH INDEX|LOG|BUFFER POOL AND MEMORY|ROW OPERATIONS|SEMAPHORES|LATEST FOREIGN KEY ERROR|END OF INNODB MONITOR OUTPUT)$/) {
            dl_flush(); tx_flush(); sec = ""; next
        }
        if (sec == "dl") {
            if (line ~ /^-+$/) next
            if (want_time && line ~ /^[0-9][0-9][0-9][0-9]-/) { split(line, pp, " "); dl_time = pp[1] " " pp[2]; want_time = 0; next }
            if (match(line, /^\*\*\* \([0-9]+\) TRANSACTION:/)) {
                cur = substr(line, 6, RLENGTH - 19) + 0; if (cur > ntx) ntx = cur; part = ""; inq = 0; next
            }
            if (match(line, /^\*\*\* \([0-9]+\) HOLDS THE LOCK/)) { part = "hold"; inq = 0; next }
            if (match(line, /^\*\*\* \([0-9]+\) WAITING FOR THIS LOCK/)) { part = "wait"; inq = 0; next }
            if (match(line, /^\*\*\* WE ROLL BACK TRANSACTION \([0-9]+\)/)) {
                victim = substr(line, RSTART, RLENGTH); gsub(/[^0-9]/, "", victim); victim += 0; dl_flush(); next
            }
            if (!cur) next
            if (line ~ /^TRANSACTION [0-9]+, ACTIVE/) {
                split(line, pp, /[ ,]+/); a = line; sub(/^.*ACTIVE( \(PREPARED\))? /, "", a); sub(/ sec.*$/, "", a)
                D_hdr[cur] = pp[2] " · ACTIVE " a " 秒"; next
            }
            if (match(line, /[0-9]+ row lock\(s\)/)) { D_hdr[cur] = D_hdr[cur] " · " substr(line, RSTART, RLENGTH - 12) " 个行锁"; next }
            if (line ~ /^MySQL thread id /) { inq = 1; next }
            if (line ~ /^(RECORD LOCKS|TABLE LOCK)/) { inq = 0; newlock(line, cur, part); next }
            if (line ~ /^Record lock, heap no /) { addrec(line); next }
            if (line ~ /^ [0-9]+: len /) next
            if (line == "") { inq = 0; next }
            if (inq) D_sql[cur] = D_sql[cur] " " line
            next
        }
        if (sec == "tx") {
            if (line ~ /^---TRANSACTION /) {
                tx_flush(); T_open = 1; T_active = ""; T_lw = 0; T_q = ""; T_rows = 0; T_undo = 0; T_wsec = 0; T_wlk = 0; T_wl = 0; T_expect = 0
                T_id = line; sub(/^---TRANSACTION /, "", T_id); sub(/,.*$/, "", T_id)
                if (match(line, /ACTIVE( \(PREPARED\))? [0-9]+ sec/)) { T_active = substr(line, RSTART, RLENGTH); gsub(/[^0-9]/, "", T_active) }
                next
            }
            if (!T_open) next
            if (line ~ /^LOCK WAIT/) T_lw = 1
            if (match(line, /[0-9]+ row lock\(s\)/)) { T_rows = substr(line, RSTART, RLENGTH - 12) + 0; if (match(line, /undo log entries [0-9]+/)) { T_undo = substr(line, RSTART, RLENGTH); gsub(/[^0-9]/, "", T_undo) }; next }
            if (line ~ /^MySQL thread id /) { inq = 1; next }
            if (match(line, /^------- TRX HAS BEEN WAITING [0-9]+ SEC/)) { T_wsec = substr(line, RSTART, RLENGTH); gsub(/[^0-9]/, "", T_wsec); T_expect = 1; inq = 0; next }
            if (line ~ /^(RECORD LOCKS|TABLE LOCK)/) {
                inq = 0
                if (T_expect) { newlock(line, "tx" nt + 1, "wait"); T_wlk = nl; T_wl = nt + 1; T_expect = 0 }
                next
            }
            if (line ~ /^Record lock, heap no /) { if (T_wl == nt + 1) addrec(line); next }
            if (line ~ /^(-+|Trx read view.*| [0-9]+: len .*|mysql tables in use.*)$/ || line == "") { inq = 0; next }
            if (inq) T_q = T_q " " line
            next
        }
    }
    END {
        dl_flush(); tx_flush()
        if (status_form && ndl > 0)
            print "- SHOW ENGINE INNODB STATUS 只保留最近一次死锁。要看全部：开 innodb_print_all_deadlocks，并把 log_error_verbosity 设为 3（默认 2 时错误日志里只有锁的明细，没有事务分隔，也不写回滚了哪一方），再把错误日志交给本脚本\n"
        if (status_form && nt > 0) {
            print "### 长事务与锁等待（ACTIVE ≥ " long " 秒，或正在等锁）"
            print ""
            print "| 事务 | 已开（秒） | 状态 | 行锁 | undo 条数 | 当前语句 | 等待的锁 |"
            print "|---|---:|---|---:|---:|---|---|"
            for (i = 1; i <= nt; i++) print R_line[i]
            print ""
            hints = ""; for (i in seen) delete seen[i]
            idle = ""; run = 0; big = ""; w = 0
            for (i = 1; i <= nt; i++) {
                if (R_idle[i] != "") idle = (idle == "" ? R_idle[i] : idle "、" R_idle[i])
                if (R_run[i]) run = 1
                if (R_wait[i]) w = 1
                if (R_rows[i] >= 1000) big = (big == "" ? R_id[i] : big "、" R_id[i])
            }
            for (i = 1; i <= nt; i++) if (R_wait[i]) noindex("tx" i, R_q[i])
            ni_emit()
            if (idle != "") hint("事务开着却没在执行语句（" idle "）：应用开了事务之后在做别的事——远程调用、发消息、读写文件、等用户输入——或者忘了提交，锁一直不放。把外部调用挪到事务外，事务里只留数据库读写（如 Spring 的 @Transactional 方法里别调 HTTP / RPC）")
            if (run) hint("长事务正在执行语句：语句本身慢就按慢查询处理（EXPLAIN 看是否全表扫描），批量改大量行就分批提交（每批几百到几千行）")
            if (big != "") hint("一个事务持有上千个行锁（" big "）：锁的范围太大，多半是条件走不了索引或一次处理太多行。让条件用上索引，或分批")
            if (w) hint("SHOW ENGINE INNODB STATUS 不写是谁挡住了等锁的事务：等待再出现时在库上查 sys.innodb_lock_waits（MySQL 8.0 起是 performance_schema.data_lock_waits），拿到持锁方的线程再看它在做什么" (idle != "" ? "；同一时刻开着、空闲且持有行锁的事务最可疑，用这个查询确认" : ""))
            printf "%s\n", hints
        }
        if (ndl == 0 && nt == 0) print (status_form ? "没有死锁记录，也没有 ACTIVE ≥ " long " 秒的事务或锁等待。" : "没有死锁记录。")
        print "@@COUNTS " ndl " " nlong " " nwait " " (status_form || seen_dl || seen_tx ? 1 : 0)
    }' "$1"
}

# ---------------------------------------------------------------- PostgreSQL
pg_awk() {
    awk '
    function trim(s) { sub(/^[ \t]+/, "", s); sub(/[ \t\r]+$/, "", s); return s }
    function code(s) {
        gsub(/[ \t\n]+/, " ", s); s = trim(s); gsub(/\|/, "\\|", s)
        if (length(s) > 200) s = substr(s, 1, 197) "…"
        return index(s, "`") ? "`` " s " ``" : "`" s "`"
    }
    function hint(s) { if (!(s in seen)) { seen[s] = 1; hints = hints "- " s "\n" } }
    function tblof(s,    t) {
        s = tolower(s); gsub(/[ \t\n]+/, " ", s); s = trim(s)
        if (match(s, /^(update( only)?|delete from( only)?|insert into) [a-z0-9_."]+/)) { t = substr(s, RSTART, RLENGTH); sub(/^.* /, "", t) }
        else if (s ~ / for (update|share|no key update|key share)/ && match(s, / from [a-z0-9_."]+/)) { t = substr(s, RSTART + 6, RLENGTH - 6) }
        else return ""
        gsub(/"/, "", t); return t
    }
    # 外键检查的内部语句：SELECT 1 FROM ONLY "s"."t" x WHERE …  FOR KEY SHARE OF x
    function ri(ctx,    s, t, cols, c, w) {
        if (!match(ctx, /SELECT 1 FROM ONLY "[^"]*"\."[^"]*" x WHERE [^\n]*/)) return 0
        s = substr(ctx, RSTART, RLENGTH)
        t = s; sub(/^SELECT 1 FROM ONLY "[^"]*"\."/, "", t); sub(/".*$/, "", t)
        w = s; sub(/^.* x WHERE /, "", w); cols = ""
        if (w ~ /^\$[0-9]+ OPERATOR/) {
            # 父表被删 / 改主键时检查子表：$1 = "子表列"
            while (match(w, /OPERATOR\(pg_catalog\.=\) "[^"]+"/)) {
                c = substr(w, RSTART + 24, RLENGTH - 25); cols = (cols == "" ? c : cols ", " c); w = substr(w, RSTART + RLENGTH)
            }
            hint("外键检查在等子表的行：删除或改主键的父表行被子表 " t " 引用，检查要按 " t "(" cols ") 找出引用行并加锁，等的是正在改这些子表行的事务。确认 " t "(" cols ") 上有索引——PostgreSQL 不会自动给外键列建索引，没有索引时每删一次父表行都要全表扫子表，持锁时间随子表变大而变长")
        } else {
            hint("外键检查在等父表的行：插入或改子表时要给父表 " t " 被引用的那一行加 KEY SHARE 锁，挡住它的事务正在删除这一行或改它的主键 / 唯一键。缩短删、改父表的事务；只改父表普通列的 UPDATE 不会挡外键检查")
        }
        return 1
    }
    function flush(    n, i, ls, ln, pid, lk, ob, by, tb, alltx, anyrel, tbls, k, key) {
        if (lvl == "") return
        if (lvl == "ERROR" && msg ~ /^deadlock detected/) {
            ndl++; hints = ""; for (k in seen) delete seen[k]
            print "### 死锁 " ndl (pfx != "" ? "（" trim(pfx) "）" : "")
            print ""
            print "| 进程 | 等待的锁 | 被谁挡住 | 当前语句 |"
            print "|---|---|---|---|"
            n = split(detail, ls, "\n"); np = 0; alltx = 1; anyrel = 0
            for (k in P_st) delete P_st[k]
            for (i = 1; i <= n; i++) {
                ln = trim(ls[i])
                if (match(ln, /^Process [0-9]+: /)) { pid = substr(ln, 9, RLENGTH - 10); P_st[pid] = substr(ln, RLENGTH + 1) }
            }
            first = ""; tbls = ""
            for (i = 1; i <= n; i++) {
                ln = trim(ls[i])
                if (ln !~ /^Process [0-9]+ waits for /) continue
                pid = ln; sub(/^Process /, "", pid); sub(/ .*$/, "", pid)
                lk = ln; sub(/^Process [0-9]+ waits for /, "", lk); ob = lk; sub(/ on .*$/, "", lk)
                sub(/^[^ ]+ on /, "", ob); sub(/; blocked by .*$/, "", ob)
                by = ln; sub(/^.*blocked by process /, "", by); sub(/\.$/, "", by)
                if (first == "") first = pid
                if (!(lk == "ShareLock" && ob ~ /^transaction /)) alltx = 0
                if (ob ~ /^relation /) anyrel = 1
                tb = tblof(P_st[pid]); if (tb != "" && index("、" tbls "、", "、" tb "、") == 0) tbls = (tbls == "" ? tb : tbls "、" tb)
                print "| " pid (pid == first ? " · **报错回滚**" : "") " | " lk " on " ob " | " by " | " (pid in P_st ? code(P_st[pid]) : "（未记录）") " |"
            }
            print ""
            if (first == "") {
                print "- DETAIL 里没有解析出 Process … waits for …（日志被截断，或消息是本地化文字：把 lc_messages 设为 \047C\047）\n"
                lvl = ""; msg = ""; detail = ""; context = ""; statement = ""; pfx = ""; tag = ""
                return
            }
            if (context != "") print "冲突位置：" code(context) "\n"
            k = ri(context)
            if (!k && alltx && tbls != "") {
                if (index(tbls, "、")) hint("加锁顺序相反：两个事务按不同顺序改 " tbls "，各自先锁住一张表的行、再去等对方已锁住的。统一访问顺序（所有代码路径都按同一顺序改这几张表）")
                else hint("加锁顺序相反：两个事务按不同顺序锁 " tbls " 的同一批行，各自先改了一行、再去改对方已改过的那行。统一加锁顺序：按主键升序处理；批量时先 SELECT … WHERE id IN (…) ORDER BY id FOR UPDATE 一次锁齐再改")
                k = 1
            }
            if (anyrel) { hint("死锁里有表级锁：多半是改表结构（DDL）、LOCK TABLE 或 VACUUM FULL 和业务事务交错。DDL 前先 SET lock_timeout 并在失败时重试，避开业务高峰"); k = 1 }
            if (!k) hint("成因从日志里看不出来：两边的语句已列在上表，按表核对两段代码的加锁顺序；DETAIL 只写当前语句，之前加锁的语句不在这里")
            hint("报错回滚的是进程 " first "，应用收到 SQLSTATE 40P01。死锁无法完全避免：应用对 40P01 做有限次整事务重试")
            printf "%s\n", hints
        } else if (lvl == "LOG" && msg ~ /^process [0-9]+ (still waiting|acquired) /) {
            pid = msg; sub(/^process /, "", pid); sub(/ .*$/, "", pid)
            lk = msg; sub(/^process [0-9]+ (still waiting for|acquired) /, "", lk); ob = lk; sub(/ on .*$/, "", lk)
            sub(/^[^ ]+ on /, "", ob); ms = ob; sub(/ after .*$/, "", ob); sub(/^.* after /, "", ms); sub(/ ms.*$/, "", ms)
            key = pid "|" lk "|" ob
            if (!(key in W_idx)) {
                nw++; W_idx[key] = nw; W_pid[nw] = pid; W_lk[nw] = lk; W_ob[nw] = ob; W_ms[nw] = ""; W_tot[nw] = ""
                W_by[nw] = ""; W_ctx[nw] = context; W_st[nw] = statement; W_pfx[nw] = trim(pfx)
            }
            i = W_idx[key]
            if (msg ~ / still waiting /) {
                W_ms[i] = ms
                if (match(detail, /holding the lock: [0-9, ]+/)) { W_by[i] = substr(detail, RSTART + 18, RLENGTH - 18); sub(/[, ]+$/, "", W_by[i]) }
            } else W_tot[i] = ms
            if (W_ctx[i] == "") W_ctx[i] = context
            if (W_st[i] == "") W_st[i] = statement
        } else if (lvl == "FATAL" && msg ~ /idle-in-transaction timeout/) {
            nidle++
        }
        lvl = ""; msg = ""; detail = ""; context = ""; statement = ""; pfx = ""; tag = ""
    }
    BEGIN { ndl = 0; nw = 0; nidle = 0; lvl = ""; tag = "" }
    {
        line = $0; sub(/\r$/, "", line)
        if (line ~ /^\t/ && tag != "") {
            t = substr(line, 2)
            if (tag == "DETAIL") detail = detail "\n" t
            else if (tag == "CONTEXT") context = context "\n" t
            else if (tag == "STATEMENT") statement = statement "\n" t
            else if (tag == "MSG") msg = msg "\n" t
            next
        }
        if (match(line, /(LOG|ERROR|FATAL|PANIC|WARNING|NOTICE|INFO|DEBUG[1-5]?|DETAIL|HINT|CONTEXT|STATEMENT|QUERY|LOCATION):  /)) {
            anyline = 1
            tg = substr(line, RSTART, RLENGTH - 3); txt = substr(line, RSTART + RLENGTH); p = substr(line, 1, RSTART - 1)
            if (tg == "DETAIL") { detail = txt; tag = tg }
            else if (tg == "CONTEXT") { context = txt; tag = tg }
            else if (tg == "STATEMENT") { statement = txt; tag = tg }
            else if (tg == "HINT" || tg == "QUERY" || tg == "LOCATION") tag = "SKIP"
            else { flush(); lvl = tg; msg = txt; pfx = p; tag = "MSG" }
            next
        }
        tag = ""
    }
    END {
        flush()
        if (nw > 0) {
            print "### 锁等待（log_lock_waits）"
            print ""
            print "| 进程 | 等待的锁 | 对象 | 等了多久 | 持锁进程 | 语句 |"
            print "|---|---|---|---|---|---|"
            hints = ""; for (k in seen) delete seen[k]
            for (i = 1; i <= nw; i++) {
                ob = W_ob[i]
                if (match(W_ctx[i], /in relation "[^"]+"/)) ob = ob "（" substr(W_ctx[i], RSTART + 13, RLENGTH - 14) "）"
                d = (W_tot[i] != "" ? W_tot[i] " ms 后拿到" : "≥ " W_ms[i] " ms，日志里没有拿到锁的记录（超时、被取消或仍在等）")
                print "| " W_pid[i] " | " W_lk[i] " | " ob " | " d " | " (W_by[i] != "" ? W_by[i] : "—") " | " (W_st[i] != "" ? code(W_st[i]) : "—") " |"
            }
            print ""
            row = 0
            for (i = 1; i <= nw; i++) {
                if (ri(W_ctx[i])) continue
                if (W_lk[i] == "AccessExclusiveLock" && W_ob[i] ~ /^relation /)
                    hint("改表结构在等表锁：" code(W_st[i]) " 要 AccessExclusiveLock，任何开着的事务（哪怕只读过这张表）都会挡住它，而它排队期间又会挡住后面所有读写。迁移里先 SET lock_timeout = \0473s\047 再执行、拿不到就失败重试，避开业务高峰（/pdlc-db-migrate 的迁移安全清单）")
                else if (W_ob[i] ~ /^(transaction|tuple) /) row = 1
            }
            if (row) hint("行锁等待：日志不写持锁进程在做什么。等待再出现时在库上查 SELECT pid, state, xact_start, query FROM pg_stat_activity WHERE pid = ANY(pg_blocking_pids(<等待进程>))——state 是 idle in transaction 说明持锁的事务里夹着别的事（远程调用、等用户输入）或忘了提交；xact_start 很早说明事务太长")
            printf "%s\n", hints
        }
        if (nidle > 0) {
            print "### 事务空闲超时"
            print ""
            print "- " nidle " 个连接因 idle_in_transaction_session_timeout 被断开：应用开了事务之后长时间不发语句——事务里夹着远程调用、发消息、等用户输入，或者忘了提交。把外部调用挪到事务外，事务里只留数据库读写"
            print ""
        }
        if (ndl == 0 && nw == 0 && nidle == 0) print "没有死锁、锁等待或事务空闲超时的记录（锁等待要开 log_lock_waits 才会写进日志）。"
        print "@@COUNTS " ndl " " nidle " " nw " " (anyline ? 1 : 0)
    }' "$1"
}

unknown=0; total_dl=0; total_long=0; total_wait=0
echo "锁与长事务诊断：${#FILES[@]} 个文件，MySQL 长事务阈值 ${LONG} 秒"
for f in "${FILES[@]}"; do
    echo ""
    fmt="$FORMAT"; src="$f"; kind=""; why=""
    if grep -q 'INNODB MONITOR OUTPUT' "$f"; then
        kind="MySQL InnoDB 状态"
        # mysql -e 不带 \G 时整段状态在一行里，换行写成了字面的 \n
        if ! grep -qE '^(TRANSACTIONS|LATEST DETECTED DEADLOCK)$' "$f" && grep -q '\\nTRANSACTIONS\\n' "$f"; then
            src="$TMP/unescaped"; awk '{ gsub(/\\n/, "\n"); gsub(/\\t/, "\t"); print }' "$f" > "$src"
        fi
        if ! grep -qE '^(TRANSACTIONS|LATEST DETECTED DEADLOCK)$' "$src"; then
            fmt=bad; kind="格式无法识别"; why="像 InnoDB 状态输出，但没有 TRANSACTIONS 段（输出被截断了？）"
        fi
        [ "$fmt" = auto ] && fmt=mysql
    elif grep -q 'Transactions deadlock detected' "$f"; then
        kind="MySQL 错误日志"; [ "$fmt" = auto ] && fmt=mysql
    elif grep -qE '^TRANSACTION [0-9]+, ACTIVE' "$f" && grep -q '^RECORD LOCKS ' "$f"; then
        fmt=bad; kind="格式无法识别"; why="像 innodb_print_all_deadlocks 写的错误日志，但 log_error_verbosity 不到 3：只有锁的明细，没有事务分隔，也看不出回滚了哪一方。把 log_error_verbosity 设为 3 后再取，或改用 SHOW ENGINE INNODB STATUS\\G"
    elif grep -qE '(LOG|ERROR|FATAL|DETAIL|STATEMENT):  ' "$f"; then
        kind="PostgreSQL 日志"; [ "$fmt" = auto ] && fmt=pg
    elif [ "$fmt" = auto ]; then
        fmt=bad; kind="格式无法识别"; why="不像 SHOW ENGINE INNODB STATUS、MySQL 错误日志或 PostgreSQL 日志（PostgreSQL 消息是中文等本地化文字时也认不出：把 lc_messages 设为 'C'）"
    fi
    [ -n "$kind" ] || kind="$fmt"
    echo "## ${f}（${kind}）"
    echo ""
    case "$fmt" in
        mysql) mysql_awk "$src" "$f" > "$TMP/out" ;;
        pg) pg_awk "$f" > "$TMP/out" ;;
        *) echo "⚠️ 认不出格式：${why}"; unknown=$((unknown + 1)); continue ;;
    esac
    read -r c_dl c_long c_wait c_ok <<< "$(sed -n 's/^@@COUNTS //p' "$TMP/out")"
    if [ "${c_ok:-0}" != 1 ]; then
        echo "⚠️ 按 ${fmt} 格式没认出任何内容（--format 指定错了？）"; unknown=$((unknown + 1)); continue
    fi
    grep -v '^@@COUNTS ' "$TMP/out" | cat -s
    total_dl=$((total_dl + c_dl)); total_long=$((total_long + c_long)); total_wait=$((total_wait + c_wait))
done

echo ""
if [ $((total_dl + total_long + total_wait)) -gt 0 ]; then
    echo "❌ 死锁 ${total_dl} 处、长事务 ${total_long} 个、锁等待 ${total_wait} 个"
    [ "$unknown" -gt 0 ] && echo "⚠️ 另有 ${unknown} 个文件认不出格式，没有检查"
    exit 1
fi
if [ "$unknown" -gt 0 ]; then
    echo "⚠️ ${unknown} 个文件认不出格式——这不等于没问题"
    exit 3
fi
echo "✅ 没有死锁、长事务或锁等待"
exit 0
