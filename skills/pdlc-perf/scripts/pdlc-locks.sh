#!/usr/bin/env bash
# pdlc-locks.sh —— 读死锁、长事务与锁等待的现场输出，出 Markdown 摘要与对症建议（只读，不连数据库）
#
# 用法：bash pdlc-locks.sh [--long-tx-sec N] [--format auto|mysql|pg] [--all] <文件>...
#
#   mysql  MySQL / MariaDB 的 SHOW ENGINE INNODB STATUS 输出（\G 或 mysql -e 的转义单行都认），读
#          LATEST DETECTED DEADLOCK（两个事务的语句、持有与等待的锁、回滚了谁）和 TRANSACTIONS（长事务、LOCK WAIT）；
#          也认 innodb_print_all_deadlocks 写进错误日志的死锁（要 log_error_verbosity = 3，默认的 2 不写事务分隔）
#   pg     PostgreSQL 服务器日志（消息为英文，lc_messages = 'C'）：deadlock detected 与 DETAIL 里的 Process … waits for …；
#          log_lock_waits 打出的 still waiting / acquired；lock_timeout / NOWAIT / statement_timeout（带等锁信息时）取消的语句；
#          idle-in-transaction 与 transaction_timeout 超时断开的连接。文本、csvlog、jsonlog 都认
#          （后两种先由同目录的 pdlc-pglog.sh 还原成文本）
#   auto   按内容判断（默认）
#   --long-tx-sec N  MySQL 里 ACTIVE 达到 N 秒算长事务（默认 10）；PostgreSQL 日志不记事务时长，不受它影响
#   --all            PostgreSQL 锁等待超过 20 次时默认按「等待的锁 + 表 + 语句」归并成一行一类；加它逐条列出
#
# 建议只在输出里看得出依据时才给（加锁顺序相反、等值条件却在主键上加 next-key 锁、插入意向锁等间隙锁、
# 事务空闲却开着、外键检查等锁、改表结构等表锁），看不出就说看不出，不猜。
#
# 退出码：0 没发现死锁、长事务或锁等待 · 1 发现了 · 2 参数错误或文件读不了
#         3 认不出格式、输出不完整（如 STATUS 没有结尾、日志混着本地化文字）或语句超时看不出是不是锁——不是「没问题」
# 兼容 macOS 自带的 bash 3.2 与 BSD awk（只用 POSIX awk）。
set -u
unset CDPATH   # 设了它，cd 会把目录打印进 SELF_DIR

LONG=10
FORMAT=auto
MAXROWS=20
FILES=()

_SELF_PATH="${0//\\//}"   # Windows 的脚本路径可能是反斜杠形式
SELF_DIR="$(cd "$(dirname "$_SELF_PATH")" && pwd)"
usage() { sed -n '3,23p' "$0" | sed 's/^# \{0,1\}//' >&2; }
die() { echo "pdlc-locks: $1" >&2; exit 2; }

while [ $# -gt 0 ]; do
    case "$1" in
        --long-tx-sec) [ $# -ge 2 ] || die "--long-tx-sec 需要一个正整数"; LONG="$2"; shift 2 ;;
        --format) [ $# -ge 2 ] || die "--format 需要 auto / mysql / pg"; FORMAT="$2"; shift 2 ;;
        --all) MAXROWS=0; shift ;;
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
    awk -v long="$LONG" -v src="$2" -v bom="$(printf '\357\273\277')" '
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
    # MySQL 的 latin1 连接把 UTF-8 的表名按单字节再编码了一次（订单 → è®¢å…），这里尝试还原：
    # 每个字符转回单字节（ISO-8859-1，再加 cp1252 里 0x80–0x9F 那一段的映射），得到的字节串是合法 UTF-8
    # 且含非 ASCII 字符才采用，否则原样保留。用 od / printf 取字节与还原字节，转不了就不动、不报错
    function fixname(t,    esc, cmd, ln, nb, b, i, n, p, c, k, kv, need, nonascii, oct, r, nr, cpv, R) {
        if (t !~ /[^ -~]/) return t
        if (t in FX) return FX[t]
        FX[t] = t
        esc = t; gsub(/\047/, "\047\\\047\047", esc)
        cmd = "printf %s \047" esc "\047 | od -An -v -tu1 2>/dev/null"
        nb = 0
        while ((cmd | getline ln) > 0) { n = split(ln, p, " "); for (i = 1; i <= n; i++) b[++nb] = p[i] + 0 }
        close(cmd)
        if (nb == 0) return t
        if (!cp_init) {
            n = split("8364:128 8218:130 402:131 8222:132 8230:133 8224:134 8225:135 710:136 8240:137 352:138 8249:139 338:140 381:142 8216:145 8217:146 8220:147 8221:148 8226:149 8211:150 8212:151 732:152 8482:153 353:154 8250:155 339:156 382:158 376:159", p, " ")
            for (i = 1; i <= n; i++) { split(p[i], kv, ":"); CP[kv[1]] = kv[2] + 0 }
            cp_init = 1
        }
        # 先把 UTF-8 解成码点，再把每个码点转回一个字节
        nr = 0; i = 1
        while (i <= nb) {
            c = b[i]
            if (c < 128) { cpv = c; need = 0 }
            else if (c >= 194 && c <= 223) { cpv = c - 192; need = 1 }
            else if (c >= 224 && c <= 239) { cpv = c - 224; need = 2 }
            else return t
            for (k = 1; k <= need; k++) { if (i + k > nb || b[i + k] < 128 || b[i + k] > 191) return t; cpv = cpv * 64 + (b[i + k] - 128) }
            i += need + 1
            if (cpv < 256) R[++nr] = cpv
            else if (cpv in CP) R[++nr] = CP[cpv]
            else return t
        }
        # 校验还原出的字节串：合法 UTF-8 且含非 ASCII
        i = 1; nonascii = 0
        while (i <= nr) {
            c = R[i]
            if (c < 128) { i++; continue }
            if (c >= 194 && c <= 223) need = 1
            else if (c >= 224 && c <= 239) need = 2
            else if (c >= 240 && c <= 244) need = 3
            else return t
            for (k = 1; k <= need; k++) if (i + k > nr || R[i + k] < 128 || R[i + k] > 191) return t
            nonascii = 1; i += need + 1
        }
        if (!nonascii) return t
        oct = ""
        for (i = 1; i <= nr; i++) oct = oct sprintf("\\%03o", R[i])
        cmd = "printf \047" oct "\047 2>/dev/null"
        r = ""
        if ((cmd | getline r) > 0 && r != "") FX[t] = r
        close(cmd)
        return FX[t]
    }
    function tblname(l,    t) {
        if (!match(l, /table `[^`]*`(\.`[^`]*`)?/)) return "?"
        t = substr(l, RSTART + 6, RLENGTH - 6); sub(/^`[^`]*`\./, "", t); gsub(/`/, "", t)
        return fixname(t)
    }
    # 语句操作的第一张表（去掉库名与反引号，转小写），认不出返回空
    function stmt_tbl(s,    t) {
        s = plain(s)
        if (match(s, /^update ((low_priority|ignore) )*[^ (,;]+/)) { t = substr(s, RSTART, RLENGTH); sub(/^update ((low_priority|ignore) )*/, "", t) }
        else if (match(s, /^delete .*from [^ (,;]+/)) { t = substr(s, RSTART, RLENGTH); sub(/^.*from /, "", t) }
        else if (match(s, / from [^ (,;]+/)) { t = substr(s, RSTART + 6, RLENGTH - 6) }
        else return ""
        gsub(/`/, "", t); sub(/^[^.]*\./, "", t)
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
    function noindex(owner, sql,    i, c, k, st, other) {
        if (!lockstmt(sql) || !eqonly(sql)) return 0
        st = stmt_tbl(sql); other = ""
        for (i = 1; i <= nl; i++) {
            if (L_own[i] != owner || L_kind[i] != "nk" || L_idx[i] != "PRIMARY") continue
            # 锁所在的表和语句操作的表对不上：这把锁来自该事务更早的语句，不能算到当前语句头上
            if (st == "" || tolower(L_tbl[i]) != st) {
                if (st != "" && index("、" other "、", "、" L_tbl[i] "、") == 0) other = (other == "" ? L_tbl[i] : other "、" L_tbl[i])
                continue
            }
            c = eqcols(sql); k = L_tbl[i] "(" c ")"
            if (!(k in NI_s)) { NI_n++; NI_k[NI_n] = k; NI_t[k] = L_tbl[i]; NI_c[k] = c; NI_s[k] = code(sql) }
            else if (index(NI_s[k], code(sql)) == 0) NI_s[k] = NI_s[k] "、" code(sql)
            return 1
        }
        if (other != "") hint("事务 (" owner ") 在 " other " 的主键上持有 next-key 锁，但它当前语句操作的是 " st "——这把锁来自该事务更早的语句，不能据此判断当前语句缺索引")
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
        if (ntx == 0) {
            # 只有「检测到死锁」的头、没有内容：死锁确实发生过，只是日志被截断了，不能当成没有
            ndl++
            print "### 死锁 " ndl (dl_time != "" ? "（" dl_time "）" : "")
            print ""
            print "- 日志里只有死锁的头，内容被截断，看不到双方事务的语句与锁（日志被截断或轮转了？）。拿完整的错误日志再看，或用 SHOW ENGINE INNODB STATUS\\G 取最近一次死锁\n"
            return
        }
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
    BEGIN { sec = ""; ndl = 0; nt = 0; nlong = 0; nwait = 0; nl = 0; dl_open = 0; T_open = 0; status_form = 0; norph = 0; hdr_wait = 0; mon_hdr = 0; prevdash = 0; trunc = 0; dl_err = 0 }
    {
        line = $0; sub(/\r$/, "", line)
        # Windows 记事本另存的文件开头带 UTF-8 BOM：不去掉的话第一行的段标题就认不出来
        if (NR == 1 && index(line, bom) == 1) line = substr(line, length(bom) + 1)
        # MySQL 状态输出超过 1MB 时删掉事务列表中间一段，换成这一行（开头、结尾都还在）：被删掉的事务看不到
        if (line ~ /^\.\.\. ?truncated\.\.\./) { trunc = 1; next }
        # 错误日志（log_error_verbosity = 3）：头部行带「时间 线程 [Note] [MY-…] [InnoDB] 」前缀，尾部有空格
        if (match(line, /\[InnoDB\] +/)) {
            pre = substr(line, 1, RSTART - 1); line = trim(substr(line, RSTART + RLENGTH))
            if (line ~ /^Transactions deadlock detected/) {
                dl_flush(); dl_reset(); split(pre, pp, " "); dl_time = pp[1]; sec = "dl"; seen_dl = 1; dl_err = 1; next
            }
        }
        # 事务段还没结束就接上了下一份状态输出的开头：前一份在事务列表中途断了（循环追加 SHOW ENGINE INNODB STATUS、最后一份被打断）
        if (line ~ /INNODB MONITOR OUTPUT/ && line !~ /^END OF/ && sec == "tx") trunc = 1
        if (line ~ /INNODB MONITOR OUTPUT/) { status_form = 1; mon_hdr = 1 }
        # 上一行是不是分隔线（段标题夹在两行 ---- 之间）；本行处理完之前先记下，供下面判 TRANSACTIONS 段标题用
        wasdash = prevdash; prevdash = (line ~ /^-+$/)
        # 死锁记录之外出现的「TRANSACTION N, ACTIVE」：log_error_verbosity 低于 3 时写进错误日志的死锁明细——
        # [Note] 级别的「Transactions deadlock detected」和「*** (1) TRANSACTION:」等分隔行被过滤掉了，只剩事务与锁的原始行。
        # 同一份日志里先低后高（照提示调高了 log_error_verbosity）时，前面这些不能悄悄跳过
        # 死锁里真正的事务头紧跟在「*** (N) TRANSACTION:」之后（hdr_wait）；上一次死锁没写完（日志截断、没有 WE ROLL BACK）时，
        # 后面的孤立明细不能顶替那个事务的头
        if (line ~ /^TRANSACTION [0-9]+, ACTIVE/ && !(sec == "dl" && hdr_wait)) { norph++; next }
        if (line == "LATEST DETECTED DEADLOCK") { dl_flush(); dl_reset(); dl_time = ""; sec = "dl"; want_time = 1; seen_dl = 1; dl_err = 0; next }
        # 有 TRANSACTIONS 段就是 InnoDB 状态输出，哪怕只截了中间这一段、没带开头的 INNODB MONITOR OUTPUT（--format mysql 时会走到这里）：
        # 长事务与锁等待照样查了，表格、汇总都按状态输出写，不能说成「错误日志不记录」
        # 死锁记录里多行 SQL 恰好有一行是 TRANSACTIONS（表名）时，那是 SQL 不是段标题：不能把错误日志当成状态输出、再报出假的「长事务 0 个」。
        # 错误日志里的死锁记录后面不会跟状态输出的段，一律不认；状态输出里的死锁段只在「正读着 SQL、上一行又不是分隔线」时不认。
        # 别的情况（前面加了备注、没有分隔线）照认，认漏了事务列表就整段丢了
        if (line == "TRANSACTIONS" && !(sec == "dl" && dl_err) && (wasdash || !(sec == "dl" && inq))) { dl_flush(); sec = "tx"; seen_tx = 1; status_form = 1; next }
        # 只复制了事务列表、没带 TRANSACTIONS 段标题：从会话列表那一行或第一个 ---TRANSACTION 起按事务段读。
        # 直接从某个 ---TRANSACTION 开始的，看不到它前面还有没有别的事务，按可能不全处理
        if (sec == "" && line == "LIST OF TRANSACTIONS FOR EACH SESSION:") { sec = "tx"; seen_tx = 1; status_form = 1; next }
        if (sec == "" && line ~ /^---TRANSACTION [0-9]+,/) { sec = "tx"; seen_tx = 1; status_form = 1; trunc = 1 }
        if (line ~ /^(FILE I\/O|INSERT BUFFER AND ADAPTIVE HASH INDEX|LOG|BUFFER POOL AND MEMORY|ROW OPERATIONS|SEMAPHORES|LATEST FOREIGN KEY ERROR|END OF INNODB MONITOR OUTPUT)$/) {
                dl_flush(); tx_flush(); sec = ""; next
        }
        if (sec == "dl") {
            if (line ~ /^-+$/) next
            if (want_time && line ~ /^[0-9][0-9][0-9][0-9]-/) { split(line, pp, " "); dl_time = pp[1] " " pp[2]; want_time = 0; next }
            if (match(line, /^\*\*\* \([0-9]+\) TRANSACTION:/)) {
                cur = substr(line, 6, RLENGTH - 19) + 0; if (cur > ntx) ntx = cur; part = ""; inq = 0; hdr_wait = 1; next
            }
            if (match(line, /^\*\*\* \([0-9]+\) HOLDS THE LOCK/)) { part = "hold"; inq = 0; next }
            if (match(line, /^\*\*\* \([0-9]+\) WAITING FOR THIS LOCK/)) { part = "wait"; inq = 0; next }
            if (match(line, /^\*\*\* WE ROLL BACK TRANSACTION \([0-9]+\)/)) {
                victim = substr(line, RSTART, RLENGTH); gsub(/[^0-9]/, "", victim); victim += 0; dl_flush(); next
            }
            if (!cur) next
            if (line ~ /^TRANSACTION [0-9]+, ACTIVE/) {
                split(line, pp, /[ ,]+/); a = line; sub(/^.*ACTIVE( \(PREPARED\))? /, "", a); sub(/ sec.*$/, "", a)
                D_hdr[cur] = pp[2] " · ACTIVE " a " 秒"; hdr_wait = 0; next
            }
            if (match(line, /[0-9]+ row lock\(s\)/)) { D_hdr[cur] = D_hdr[cur] " · " substr(line, RSTART, RLENGTH - 12) " 个行锁"; next }
            if (line ~ /^MySQL thread id /) { inq = 1; next }
            if (line ~ /^(RECORD LOCKS|TABLE LOCK)/) { inq = 0; newlock(line, cur, part); next }
            if (line ~ /^Record lock, heap no /) { addrec(line); next }
            if (line ~ /^ [0-9]+: len /) next
            if (line == "") next
            if (line ~ /^[0-9][0-9][0-9][0-9]-[0-9][0-9]-[0-9][0-9][T ]/) { inq = 0; next }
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
            if (line == "") next
            if (line ~ /^(-+|Trx read view.*| [0-9]+: len .*|mysql tables in use.*)$/ || line ~ /^[0-9][0-9][0-9][0-9]-[0-9][0-9]-[0-9][0-9][T ]/) { inq = 0; next }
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
        if (norph > 0) {
            print "### 读不全的死锁明细"
            print ""
            print "- 另有 " norph " 个事务的死锁明细没有「Transactions deadlock detected」和事务分隔（log_error_verbosity 低于 3 时写进来的）：看不出是几处死锁、各自持有和等待哪把锁、回滚了谁，没有计入上面的统计。把 log_error_verbosity 设为 3，之后的死锁就能完整读出；已经发生的这些，只能按里面的语句人工核对"
            print ""
        }
        if (ndl == 0 && nt == 0 && norph == 0) print (status_form ? "没有死锁记录，也没有 ACTIVE ≥ " long " 秒的事务或锁等待。" : "没有死锁记录。")
        if (!status_form && (seen_dl || norph > 0))
            print "- 错误日志只记死锁，不记长事务和锁等待：要查这两项，在出问题时取 SHOW ENGINE INNODB STATUS\\G 交给本脚本；慢日志里 Lock_time 占了大头、Errno 为 1205 的语句，就是等锁超时的那些\n"
        # 每个 TRANSACTIONS 段都要看到它正常结束（后面接 FILE I/O 等段标题或 END）。读到文件尾还在事务段里 = 事务列表可能被截断，看不到的不能当成 0 个
        if (sec == "tx") trunc = 1
        if (trunc) print "@@CUT"
        print "@@COUNTS " ndl " " nlong " " nwait " " (status_form || seen_dl || seen_tx || norph ? 1 : 0) " 0 " norph " " (status_form ? 1 : 0)
    }' < "$1"
}

# ---------------------------------------------------------------- PostgreSQL
pg_awk() {
    awk -v maxrows="$MAXROWS" '
    function trim(s) { sub(/^[ \t]+/, "", s); sub(/[ \t\r]+$/, "", s); return s }
    function code(s) {
        gsub(/[ \t\n]+/, " ", s); s = trim(s); gsub(/\|/, "\\|", s)
        if (length(s) > 200) s = substr(s, 1, 197) "…"
        return index(s, "`") ? "`` " s " ``" : "`" s "`"
    }
    function hint(s) { if (!(s in seen)) { seen[s] = 1; hints = hints "- " s "\n" } }
    # 归并用：单引号字符串和数字字面量换成 ?（$1 这类占位符、标识符里的数字不动），同一条语句不因参数值不同被拆开
    function norm(s,    out, i, j, n, c, p) {
        if (s in NC) return NC[s]
        out = ""; n = length(s); p = ""
        for (i = 1; i <= n; i++) {
            c = substr(s, i, 1)
            if (c == "\047") {
                for (j = i + 1; j <= n; j++) {
                    if (substr(s, j, 1) != "\047") continue
                    if (substr(s, j + 1, 1) == "\047") { j++; continue }
                    break
                }
                out = out "?"; i = j; p = "?"; continue
            }
            if (c ~ /[0-9]/ && p !~ /[A-Za-z0-9_$.]/) {
                while (i < n && substr(s, i + 1, 1) ~ /[0-9.]/) i++
                out = out "?"; p = "?"; continue
            }
            out = out c; p = c
        }
        NC[s] = out
        return out
    }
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
    # 前缀里的进程号（log_line_prefix 含 %p 时是 [123]）；认不出返回空
    function pidof(p) {
        if (!match(p, /\[[0-9]+\]/)) return ""
        return substr(p, RSTART + 1, RLENGTH - 2)
    }
    # 新记一条锁等待
    function addwait(pid, lk, ob, ms, tot, by, ctx, st, note) {
        nw++; W_pid[nw] = pid; W_lk[nw] = lk; W_ob[nw] = ob; W_ms[nw] = ms; W_tot[nw] = tot
        W_by[nw] = by; W_ctx[nw] = ctx; W_st[nw] = st; W_can[nw] = note
        return nw
    }
    # 这个进程正在等的锁因超时 / NOWAIT 被取消了：把还开着的那次等待收尾（之后同一把锁再等算新的一条），返回它的序号，没有返回 0
    function cancelwait(pid, note,    k, hit) {
        hit = 0
        for (k in W_idx) if (index(k, pid "|") == 1) { if (W_idx[k] > hit) hit = W_idx[k]; delete W_idx[k] }
        if (hit) { W_can[hit] = note; if (W_ctx[hit] == "") W_ctx[hit] = context; if (W_st[hit] == "") W_st[hit] = statement }
        return hit
    }
    function flush(    n, i, ls, ln, pid, lk, ob, by, tb, alltx, anyrel, tbls, k, key, nwl, nst, wl, wo, w, note) {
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
            first = ""; tbls = ""; nwl = 0
            for (i = 1; i <= n; i++) {
                ln = trim(ls[i])
                if (ln !~ /^Process [0-9]+ waits for /) continue
                pid = ln; sub(/^Process /, "", pid); sub(/ .*$/, "", pid)
                lk = ln; sub(/^Process [0-9]+ waits for /, "", lk); ob = lk; sub(/ on .*$/, "", lk)
                sub(/^[^ ]+ on /, "", ob); sub(/; blocked by .*$/, "", ob)
                by = ln; sub(/^.*blocked by process /, "", by); sub(/\.$/, "", by)
                if (first == "") first = pid
                nwl++
                if (!(lk == "ShareLock" && ob ~ /^transaction /)) alltx = 0
                if (ob ~ /^relation /) anyrel = 1
                tb = tblof(P_st[pid]); if (tb != "" && index("、" tbls "、", "、" tb "、") == 0) tbls = (tbls == "" ? tb : tbls "、" tb)
                print "| " pid (pid == first ? " · **报错回滚**" : "") " | " lk " on " ob " | " by " | " (trim(P_st[pid]) != "" ? code(P_st[pid]) : "（未记录）") " |"
            }
            print ""
            nst = 0; for (k in P_st) if (trim(P_st[k]) != "") nst++
            if (first != "" && (nwl < 2 || nst < nwl)) print "- 死锁记录不完整：DETAIL 里只有 " nwl " 行「waits for」、" nst " 条语句（日志被截断了？），看不全双方。拿完整的日志再看\n"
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
        } else if (lvl == "ERROR" && (msg ~ /^canceling statement due to (lock|statement) timeout/ || msg ~ /^could not obtain lock on /)) {
            pid = pidof(pfx); wl = ""; wo = ""
            if (match(context, /waiting for [A-Za-z]+ on [^\n]+/)) {
                w = substr(context, RSTART + 12, RLENGTH - 12); wl = w; sub(/ on .*$/, "", wl); wo = w; sub(/^[^ ]+ on /, "", wo)
            }
            if (msg ~ /^canceling statement due to statement timeout/ && wl == "") {
                nstmt++
            } else {
                if (msg ~ /lock timeout/) note = "被 lock_timeout 取消"
                else if (msg ~ /statement timeout/) note = "被 statement_timeout 取消"
                else { note = "NOWAIT：拿不到锁直接报错"; wl = "（NOWAIT）"; wo = msg; sub(/^could not obtain lock on /, "", wo) }
                if (wl == "") { wl = "—"; wo = "（日志没写）" }
                if (!(pid != "" && cancelwait(pid, note))) addwait(pid != "" ? pid : "—", wl, wo, "", "", "", context, statement, note)
            }
        } else if (lvl == "LOG" && msg ~ /^process [0-9]+ (still waiting|acquired) /) {
            pid = msg; sub(/^process /, "", pid); sub(/ .*$/, "", pid)
            lk = msg; sub(/^process [0-9]+ (still waiting for|acquired) /, "", lk); ob = lk; sub(/ on .*$/, "", lk)
            sub(/^[^ ]+ on /, "", ob); ms = ob; sub(/ after .*$/, "", ob); sub(/^.* after /, "", ms); sub(/ ms.*$/, "", ms)
            key = pid "|" lk "|" ob
            if (!(key in W_idx)) W_idx[key] = addwait(pid, lk, ob, "", "", "", context, statement, "")
            i = W_idx[key]
            if (msg ~ / still waiting /) {
                W_ms[i] = ms
                if (match(detail, /holding the lock: [0-9, ]+/)) { W_by[i] = substr(detail, RSTART + 18, RLENGTH - 18); sub(/[, ]+$/, "", W_by[i]) }
            } else W_tot[i] = ms
            if (W_ctx[i] == "") W_ctx[i] = context
            if (W_st[i] == "") W_st[i] = statement
            if (msg ~ / acquired /) delete W_idx[key]
        } else if (lvl == "FATAL" && msg ~ /idle-in-transaction timeout/) {
            nidle++
        } else if (lvl == "FATAL" && msg ~ /terminating connection due to transaction timeout/) {
            ntxto++
        }
        lvl = ""; msg = ""; detail = ""; context = ""; statement = ""; pfx = ""; tag = ""
    }
    BEGIN { ndl = 0; nw = 0; nidle = 0; ntxto = 0; nstmt = 0; lvl = ""; tag = "" }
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
            hints = ""; for (k in seen) delete seen[k]
            if (maxrows > 0 && nw > maxrows) {
                # 次数多时逐条列没法看：同一把锁、同一张表、同一条语句归成一行
                ng = 0
                for (i = 1; i <= nw; i++) {
                    # 只把每次都会变的标识归一（事务号、虚拟事务号、元组位置）；表的 OID、表名里的数字是区分对象的，不动
                    tb = W_ob[i]
                    sub(/^virtual transaction [0-9]+\/[0-9]+/, "virtual transaction N/N", tb)
                    sub(/^transaction [0-9]+/, "transaction N", tb)
                    sub(/^tuple \([0-9]+,[0-9]+\)/, "tuple (N,N)", tb)
                    if (match(W_ctx[i], /in relation "[^"]+"/)) tb = substr(W_ctx[i], RSTART + 13, RLENGTH - 14)
                    st = norm(W_st[i])
                    key = W_lk[i] SUBSEP tb SUBSEP st
                    if (!(key in G)) { ng++; G[key] = ng; G_lk[ng] = W_lk[i]; G_tb[ng] = tb; G_st[ng] = st }
                    g = G[key]; G_n[g]++
                    if (W_tot[i] != "") {
                        G_ok[g]++
                        if (W_tot[i] ~ /^[0-9]+(\.[0-9]+)?$/ && (!(g in G_max) || W_tot[i] + 0 > G_max[g] + 0)) G_max[g] = W_tot[i]
                    } else {
                        G_no[g]++
                        if (W_ms[i] ~ /^[0-9]+(\.[0-9]+)?$/ && (!(g in G_nomax) || W_ms[i] + 0 > G_nomax[g] + 0)) G_nomax[g] = W_ms[i]
                    }
                }
                print "共 " nw " 次，按等待的锁、表和语句归成 " ng " 类，次数多的在前（逐条列出加 --all）："
                print ""
                print "| 次数 | 等待的锁 | 表 / 对象 | 拿到锁的最长等了 | 没拿到（超时、被取消或仍在等） | 语句 |"
                print "|---:|---|---|---|---|---|"
                # 按次数分桶（每类挂到它次数的链表上），从多到少输出：O(n)，类很多时也不慢；同次数的按首次出现的先后
                maxn = 0
                for (g = ng; g >= 1; g--) { c = G_n[g]; NX[g] = HD[c]; HD[c] = g; if (c > maxn) maxn = c }
                for (c = maxn; c >= 1; c--) for (b = HD[c]; b != ""; b = NX[b]) {
                    no = G_no[b] + 0
                    nod = (no == 0 ? "0" : no " 次" ((b in G_nomax) ? "，记到的最长 ≥ " G_nomax[b] " ms" : ""))
                    print "| " G_n[b] " | " G_lk[b] " | " G_tb[b] " | " ((b in G_max) ? G_max[b] " ms" : "—") " | " nod " | " (G_st[b] != "" ? code(G_st[b]) : "—") " |"
                }
            } else {
                print "| 进程 | 等待的锁 | 对象 | 等了多久 | 持锁进程 | 语句 |"
                print "|---|---|---|---|---|---|"
                for (i = 1; i <= nw; i++) {
                    ob = W_ob[i]
                    if (match(W_ctx[i], /in relation "[^"]+"/)) ob = ob "（" substr(W_ctx[i], RSTART + 13, RLENGTH - 14) "）"
                    if (W_tot[i] != "") d = W_tot[i] " ms 后拿到"
                    else if (W_ms[i] != "") d = "≥ " W_ms[i] " ms，日志里没有拿到锁的记录（超时、被取消或仍在等）" (W_can[i] != "" ? "；" W_can[i] : "")
                    else d = W_can[i]
                    print "| " W_pid[i] " | " W_lk[i] " | " ob " | " d " | " (W_by[i] != "" ? W_by[i] : "—") " | " (W_st[i] != "" ? code(W_st[i]) : "—") " |"
                }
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
        if (ntxto > 0) {
            print "### 事务超时（transaction_timeout）"
            print ""
            print "- " ntxto " 个连接因 transaction_timeout 被断开：事务开着超过了上限——事务里夹着远程调用、等用户输入、一次处理太多行，或者忘了提交。把外部调用挪到事务外，大批量分批提交"
            print ""
        }
        if (nstmt > 0) {
            print "### 语句超时"
            print ""
            print "- 语句超时 " nstmt " 次，看不出是不是锁：日志里没有等锁信息（CONTEXT 没有 waiting for …）。语句本身慢、被锁挡住还是别的原因，要开 log_lock_waits 或在出问题时查 pg_stat_activity / pg_locks 才能判断"
            print ""
        }
        if (ndl == 0 && nw == 0 && nidle == 0 && ntxto == 0 && nstmt == 0) print "没有死锁、锁等待或事务空闲超时的记录（锁等待要开 log_lock_waits 才会写进日志）。"
        print "@@COUNTS " ndl " " (nidle + ntxto) " " nw " " (anyline ? 1 : 0) " " nstmt " 0 1"
    }' < "$1"
}

[ -f "$SELF_DIR/pdlc-pglog.sh" ] || die "找不到同目录的 pdlc-pglog.sh"
shapes=""
unknown=0; total_dl=0; total_long=0; total_wait=0; total_stmt=0; total_orph=0; tx_checked=0; notx_files=0
# 非英文的严重级别标签（lc_messages 不是 C 时 PostgreSQL 会按本地语言写，如「错误:」「日志:」「ERREUR:」）
NONEN='(^|[] ])(错误|日志|致命错误|警告|详细信息|详情|语句|上下文|提示|錯誤|日誌|詳細資訊|エラー|ログ|ERREUR|FEHLER|ERRORE|ERRO|AVERTISSEMENT|WARNUNG|AVVISO|JOURNAL|REGISTRO|DÉTAIL|DETALLE|DETALHE|FATALE|致命的エラー):  '
echo "锁与长事务诊断：${#FILES[@]} 个文件，MySQL 长事务阈值 ${LONG} 秒"
for f in "${FILES[@]}"; do
    echo ""
    fmt="$FORMAT"; kind=""; why=""
    # 去掉行尾 \r（CRLF 的输出）后再判断与解析，grep 的 ^…$ 才对得上
    src="$TMP/norm"; pgk="$(bash "$SELF_DIR/pdlc-pglog.sh" --kind "$f" 2>/dev/null)"; pgbad=""
    if [ "$pgk" = "csv?" ]; then
        echo "## ${f}（格式无法识别）"; echo ""
        echo "⚠️ 认不出格式：像 PostgreSQL 的 csvlog，但列对不上（被改写过？），读不了——给服务器写的原始文件"
        unknown=$((unknown + 1)); continue
    elif [ "$pgk" = csv ] || [ "$pgk" = json ]; then
        [ "$fmt" != mysql ] || die "${f} 是 PostgreSQL 的 ${pgk}log，不是 MySQL 的输出"
        bash "$SELF_DIR/pdlc-pglog.sh" "$f" > "$TMP/conv" 2> "$TMP/err"; rc=$?
        case "$rc" in 0) ;; 3) pgbad="$(cat "$TMP/err")" ;; *) die "${f}：$(cat "$TMP/err")" ;; esac
        tr -d '\r' < "$TMP/conv" > "$src"
    else
        pgk=text; tr -d '\r' < "$f" > "$src"
    fi
    if grep -q 'INNODB MONITOR OUTPUT' "$src"; then
        kind="MySQL InnoDB 状态"
        # mysql -e 不带 \G 时整段状态在一行里，换行写成了字面的 \n
        if ! grep -qE '^(TRANSACTIONS|LATEST DETECTED DEADLOCK)$' "$src" && grep -q '\\nTRANSACTIONS\\n' "$src"; then
            awk '{ gsub(/\\n/, "\n"); gsub(/\\t/, "\t"); print }' < "$src" > "$TMP/unescaped"; src="$TMP/unescaped"
        fi
        if ! grep -qE '^(TRANSACTIONS|LATEST DETECTED DEADLOCK)$' "$src"; then
            fmt=bad; kind="格式无法识别"; why="像 InnoDB 状态输出，但没有 TRANSACTIONS 段（输出被截断了？）"
        elif ! grep -q '^END OF INNODB MONITOR OUTPUT' "$src"; then
            fmt=bad; kind="格式无法识别"; why="InnoDB 状态输出不完整：没有结尾的 END OF INNODB MONITOR OUTPUT（输出在中途被截断了？）。看不到后面的事务，不能当成没有问题——重新取一份完整的 SHOW ENGINE INNODB STATUS\\G"
        fi
        [ "$fmt" = auto ] && fmt=mysql
    elif grep -q 'Transactions deadlock detected' "$src"; then
        kind="MySQL 错误日志"; [ "$fmt" = auto ] && fmt=mysql
    elif grep -qE '^TRANSACTION [0-9]+, ACTIVE' "$src" && grep -q '^RECORD LOCKS ' "$src"; then
        fmt=bad; kind="格式无法识别"
        if grep -q '\*\*\* (1) HOLDS THE LOCK' "$src"; then
            why="像 innodb_print_all_deadlocks 写的错误日志，但死锁记录的开头不在这份日志里（被轮转截断了？）：缺 Transactions deadlock detected 那一行与第一个事务的头，看不全双方事务。取包含完整死锁记录的那段日志，或改用 SHOW ENGINE INNODB STATUS\\G"
        else
            why="像 innodb_print_all_deadlocks 写的错误日志，但 log_error_verbosity 不到 3：只有锁的明细，没有事务分隔，也看不出回滚了哪一方。把 log_error_verbosity 设为 3 后再取，或改用 SHOW ENGINE INNODB STATUS\\G"
        fi
    elif grep -qE '^LIST OF TRANSACTIONS FOR EACH SESSION:$|^---TRANSACTION [0-9]+,' "$src"; then
        # 只截了 InnoDB 状态里的事务段（没带开头的 INNODB MONITOR OUTPUT）：照状态输出读，看不到结尾的按可能不全处理。
        # 只认事务列表这两种 MySQL 特有的行；单独一行 TRANSACTIONS 别的日志里也可能有，不能凭它认成 MySQL
        kind="MySQL InnoDB 状态（只有事务段）"; [ "$fmt" = auto ] && fmt=mysql
    elif grep -qE '^TRANSACTIONS$' "$src" && grep -qE '^Trx id counter [0-9]' "$src"; then
        # 事务段只复制了开头几行：服务器总会写 LIST OF TRANSACTIONS FOR EACH SESSION，没有它就看不到有哪些事务
        fmt=bad; kind="格式无法识别"; why="只有 InnoDB 状态事务段的开头（TRANSACTIONS、Trx id counter），没有 LIST OF TRANSACTIONS FOR EACH SESSION 和后面的事务列表，看不到有哪些事务——重新复制，带上整个事务段"
    elif grep -qE '(LOG|ERROR|FATAL|DETAIL|STATEMENT):  ' "$src"; then
        kind="PostgreSQL 日志"; [ "$pgk" = text ] || kind="PostgreSQL ${pgk}log"
        case " $shapes " in *" $pgk "*) ;; *) shapes="$shapes $pgk" ;; esac
        if grep -qE "$NONEN" "$src"; then
            fmt=bad; kind="格式无法识别"; why="日志里有非英文的严重级别标签（如「错误:」「日志:」「ERREUR:」），消息是本地化文字，英文的那几行读得出来、其余读不出来，结果会漏——把 lc_messages 设为 'C' 后再取"
        elif [ "$fmt" = auto ]; then fmt=pg; fi
    elif [ "$fmt" = auto ]; then
        fmt=bad; kind="格式无法识别"; why="不像 SHOW ENGINE INNODB STATUS、MySQL 错误日志或 PostgreSQL 日志。PostgreSQL 消息是中文等本地化文字时认不出（把 lc_messages 设为 'C'）"
    fi
    [ -n "$kind" ] || kind="$fmt"
    echo "## ${f}（${kind}）"
    echo ""
    case "$fmt" in
        mysql) mysql_awk "$src" "$f" > "$TMP/out" ;;
        pg) pg_awk "$src" > "$TMP/out" ;;
        *) echo "⚠️ 认不出格式：${why}"; unknown=$((unknown + 1)); continue ;;
    esac
    c_stmt=0; c_orph=0; c_tx=1
    read -r c_dl c_long c_wait c_ok c_stmt c_orph c_tx <<< "$(sed -n 's/^@@COUNTS //p' "$TMP/out")"
    # 只有 TRANSACTIONS 段、看不到它在哪结束：查出来的长事务 / 锁等待是真的，照常报（列表可能不全）；
    # 一个都没查出来时不能说「没有」——看不到的那部分可能正有，按认不出处理
    cut_note=""
    if grep -q '^@@CUT$' "$TMP/out"; then
        cut_note="⚠️ 事务列表可能不全：只有 TRANSACTIONS 段又看不到它的结尾（后面没有 FILE I/O 等段标题或 END OF INNODB MONITOR OUTPUT），或者输出里有 MySQL 写的「... truncated...」（状态输出超过 1MB 时会删掉中间的事务）"
        if [ "$((${c_dl:-0} + ${c_long:-0} + ${c_wait:-0}))" -eq 0 ]; then
            echo "${cut_note}，没查出问题也不能当成没有问题——重新取一份完整的 SHOW ENGINE INNODB STATUS\\G"
            unknown=$((unknown + 1)); continue
        fi
    fi
    if [ "${c_ok:-0}" != 1 ]; then
        echo "⚠️ 按 ${fmt} 格式没认出任何内容（--format 指定错了？）"; unknown=$((unknown + 1)); continue
    fi
    if [ -n "$pgbad" ]; then
        cut_note="⚠️ ${pgbad}"
        if [ "$((${c_dl:-0} + ${c_long:-0} + ${c_wait:-0} + ${c_stmt:-0}))" -eq 0 ]; then
            echo "${cut_note}，读得出的部分没查出问题，也不能当成没有问题——取一份完整的日志再看"
            unknown=$((unknown + 1)); continue
        fi
    fi
    grep -v '^@@COUNTS \|^@@CUT$' "$TMP/out" | cat -s
    if [ -n "$cut_note" ]; then echo "${cut_note}，上面是看得到的部分，实际可能更多"; echo; fi
    total_dl=$((total_dl + c_dl)); total_long=$((total_long + c_long)); total_wait=$((total_wait + c_wait)); total_stmt=$((total_stmt + ${c_stmt:-0}))
    total_orph=$((total_orph + ${c_orph:-0}))
    if [ "${c_tx:-1}" = 1 ]; then tx_checked=1; else notx_files=$((notx_files + 1)); fi
done

echo ""
# 只读了 MySQL 错误日志（没有 InnoDB 状态、没有 PostgreSQL 日志）时，长事务与锁等待根本没被检查，不能写成 0
NOTX="长事务、锁等待：MySQL 错误日志不记录，没有检查"
# 同时给了能查长事务的文件（InnoDB 状态、PostgreSQL 日志）和 MySQL 错误日志时，0 个只代表前者，错误日志那几份照样没查
PART=""; [ "$notx_files" -gt 0 ] && PART="（${notx_files} 份 MySQL 错误日志不记录这两项，没有检查）"
[ "$(printf '%s' "$shapes" | wc -w | tr -d ' ')" -le 1 ] || echo "⚠️ PostgreSQL 日志给了几种格式（${shapes/ text/ 文本}）：服务器可能把同一条记录写进了每一种，下面的合计可能重复计数，以单个文件的为准"
if [ $((total_dl + total_long + total_wait)) -gt 0 ]; then
    if [ "$tx_checked" = 1 ]; then
        echo "❌ 死锁 ${total_dl} 处、长事务 ${total_long} 个、锁等待 ${total_wait} 个${PART}"
    else
        echo "❌ 死锁 ${total_dl} 处（${NOTX}）"
    fi
    [ "$total_orph" -gt 0 ] && echo "⚠️ 另有 ${total_orph} 个事务的死锁明细读不全，死锁不止 ${total_dl} 处"
    [ "$unknown" -gt 0 ] && echo "⚠️ 另有 ${unknown} 个文件认不出格式，没有检查"
    [ "$total_stmt" -gt 0 ] && echo "⚠️ 另有 ${total_stmt} 次语句超时看不出是不是锁"
    exit 1
fi
if [ "$unknown" -gt 0 ] || [ "$total_stmt" -gt 0 ] || [ "$total_orph" -gt 0 ]; then
    [ "$total_orph" -gt 0 ] && echo "⚠️ ${total_orph} 个事务的死锁明细读不全——有死锁，只是看不出几处"
    [ "$unknown" -gt 0 ] && echo "⚠️ ${unknown} 个文件认不出格式或读不全——这不等于没问题"
    [ "$total_stmt" -gt 0 ] && echo "⚠️ 语句超时 ${total_stmt} 次，看不出是不是锁——这不等于没问题"
    exit 3
fi
if [ "$tx_checked" = 1 ]; then
    echo "✅ 没有死锁、长事务或锁等待${PART}"
else
    echo "✅ 没有死锁（${NOTX}）"
fi
exit 0
