#!/usr/bin/env bash
# pdlc-jvm.sh —— Java 服务卡死、CPU 飙高、内存溢出：从导出的线程快照、top、对象统计、报错日志里归纳出该看哪里（只读，不连服务器、不联网）
#
# 用法：bash pdlc-jvm.sh [--rev <标签|提交> | --current] [--live] [--root <项目目录>] [--top N] <文件>...
#       bash pdlc-jvm.sh --how      打印在服务器上导出这些文件的命令
#
#   文件类型自动识别，可以混着给：
#     线程快照   jstack / jcmd Thread.print / kill -3 打进日志的（HotSpot 系，Java 8 起）；隔几秒一份，给 2～3 份才看得出「一直」
#     线程 CPU   top -H -b -n2 -p <进程号>，或 ps -L -o tid,pcpu
#     对象统计   jmap -histo[:live] / jcmd GC.class_histogram；按先后顺序给三份才看得出是不是一直在涨
#     报错日志   带 java.lang.OutOfMemoryError 的
#   --rev <标签|提交>  按线上那个版本对照行号；不给就按当前工作区，并注明「行号没核实」
#   --current          快照就是当前工作区的代码跑出来的，行号可信
#   --live             对象统计都是带 :live 导出的；不说明就当里面混着没回收的垃圾，涨了也不下结论
#   --root <目录>      项目目录，默认当前目录
#   --top N            每一类最多列 N 条（默认 10）
#
# 退出码：0 没看到明显问题 · 1 看到了问题 · 2 参数错误、文件或版本读不了
#         3 无法判定（只有一份快照、文件不完整、格式认不出……），不等于没问题
#   看到问题的同时又有文件读不全，仍是 1，读不全的列在最前面。
# 兼容 macOS 自带的 bash 3.2 与 BSD awk（只用 POSIX awk）。
set -u
export LC_ALL=C
unset CDPATH

REV=""
CURRENT=0
LIVE=0
ROOT="."
TOP=10
FILES=()

usage() { sed -n '3,25p' "$0" | sed 's/^# \{0,1\}//' >&2; }
die() { echo "pdlc-jvm: $1" >&2; exit 2; }
how() {
    cat <<'HOW'
先找到进程号：jps -l（容器里通常是 1）。命令要用启动服务的那个系统用户执行；在容器里跑的，先进到容器里再导。
都要在出问题的当下、重启之前导，重启后就没了。

1. 卡死、接口全超时：线程快照导 3 次，每次隔 5 秒（每次停顿通常不到一秒）
   for i in 1 2 3; do jstack -l <进程号> > jstack.$i.txt; sleep 5; done
   堆有几十 GB 的，-l 停得更久，先不带 -l 导；看不到谁拿着锁时再补一份带 -l 的
   没有 jstack（只装了 JRE）：kill -3 <进程号>，快照会打进服务自己的标准输出日志，把那段日志拿来
   ⚠️ 先看启动参数：带了 -Xrs 的，kill -3 会直接把服务杀掉。进程号要确认是 java 本身，不是外面包的 shell

2. CPU 飙高：同一时刻的线程 CPU 和线程快照，做两遍
   for i in 1 2; do top -H -b -n2 -d3 -p <进程号> > top.$i.txt; jstack -l <进程号> > jstack.$i.txt; sleep 5; done
   Alpine 镜像自带的 top 没有 -p：用 top -H -b -n1；没有 top 的精简镜像，Java 11 起只导两份线程快照就够

3. 内存一直涨：对象统计导三次，每次隔几分钟（两次分不清是泄漏还是波动）
   jmap -histo:live <进程号> > histo.1.txt     # 之后 histo.2.txt、histo.3.txt；三份都带 :live 的，给脚本加 --live
   ⚠️ :live 会先做一次完整垃圾回收，服务会停顿，堆越大停得越久（可能几秒以上）；去掉 :live 停得短一些，但还是会停，而且数字里混着还没回收的垃圾

4. 已经内存溢出：带 OutOfMemoryError 的那段日志，加上启动参数里的 -Xmx、-XX:MaxMetaspaceSize 和容器内存上限

不需要完整内存转储（heap dump）：里面有用户数据，这个脚本也不读。
Windows 上用 PowerShell 导出的文件是 UTF-16，脚本能读，不用转。
HOW
}

while [ $# -gt 0 ]; do
    case "$1" in
        --rev) [ $# -ge 2 ] && [ -n "$2" ] || die "--rev 需要一个标签或提交"; REV="$2"; shift 2 ;;
        --current) CURRENT=1; shift ;;
        --root) [ $# -ge 2 ] || die "--root 需要一个目录"; ROOT="$2"; shift 2 ;;
        --top) [ $# -ge 2 ] || die "--top 需要一个正整数"; TOP="$2"; shift 2 ;;
        --live) LIVE=1; shift ;;
        --how) how; exit 0 ;;
        -h|--help) usage; exit 0 ;;
        --) shift; while [ $# -gt 0 ]; do FILES+=("$1"); shift; done ;;
        -*) usage; die "未知参数：$1" ;;
        *) FILES+=("$1"); shift ;;
    esac
done
[ -n "$REV" ] && [ "$CURRENT" = 1 ] && die "--rev 和 --current 只能给一个"
case "$TOP" in ''|*[!0-9]*|0) die "--top 需要一个正整数，收到「${TOP}」" ;; esac
[ "${#FILES[@]}" -gt 0 ] || { usage; die "没有给文件（怎么导出：--how）"; }
[ -d "$ROOT" ] || die "项目目录不存在：$ROOT"

TMP="$(mktemp -d "${TMPDIR:-/tmp}/pdlc-jvm.XXXXXX")" || die "无法创建临时目录"
trap 'rm -rf "$TMP"' EXIT

g() { git -C "$ROOT" -c core.quotepath=false "$@"; }
IS_GIT=0
if g rev-parse --is-inside-work-tree >/dev/null 2>&1; then IS_GIT=1; fi
SHA=""
if [ -n "$REV" ]; then
    [ "$IS_GIT" = 1 ] || die "--rev 只能在 git 仓库里用"
    SHA="$(g rev-parse --verify --quiet "${REV}^{commit}" 2>/dev/null)" || die "找不到版本「${REV}」（标签没拉下来的话先 git fetch --tags）"
    g ls-tree -r --name-only "$SHA" > "$TMP/all" || die "读不了版本「${REV}」的文件列表"
elif [ "$IS_GIT" = 1 ]; then
    g ls-files -co --exclude-standard > "$TMP/all" || die "读不了仓库文件列表"
else
    (cd "$ROOT" && find . -type d \( -name node_modules -o -name target -o -name build -o -name .git \) -prune -o -type f -print) | sed 's|^\./||' > "$TMP/all"
fi
grep -E '\.(java|kt|scala|groovy)$' "$TMP/all" > "$TMP/files"

# ---- 逐个文件：解码、去掉日志前缀、认类型 ----
: > "$TMP/in"
: > "$TMP/warn"
warn() { printf '%s\n' "$1" >> "$TMP/warn"; }
n=0
for f in "${FILES[@]}"; do
    [ -f "$f" ] && [ -r "$f" ] || die "读不了文件：$f"
    b="${f##*/}"
    case "$f" in *.gz) gzip -dc -- "$f" > "$TMP/raw" 2>/dev/null || die "解压失败：$f" ;; *) cat -- "$f" > "$TMP/raw" || die "读不了文件：$f" ;; esac
    [ -s "$TMP/raw" ] || { warn "${b} 是空的，多半是导出命令没执行成功"; continue; }
    if [ "$(head -c 12 "$TMP/raw" | tr -d '\000')" = "JAVA PROFILE" ]; then warn "${b} 是完整内存转储，这里不读（里面有用户数据）；要看对象占用，导 jmap -histo"; continue; fi
    # Windows PowerShell 的 > 写出来是 UTF-16
    case "$(head -c 2 "$TMP/raw" | od -An -tx1 | tr -d ' \n')" in
        fffe|feff) iconv -f UTF-16 -t UTF-8 "$TMP/raw" > "$TMP/one" 2>/dev/null || { warn "${b} 是 UTF-16，转换失败，另存为 UTF-8 再给"; continue; } ;;
        *) cp "$TMP/raw" "$TMP/one" ;;
    esac
    if [ "$(tr -dc '\000' < "$TMP/one" | wc -c | tr -d ' ')" != 0 ]; then warn "${b} 不是文本文件，读不了"; continue; fi
    # 容器日志前缀（Kubernetes CRI、docker compose、kubectl --prefix、--timestamps）与 docker json-file
    awk '
        NR == 1 { sub(/^\357\273\277/, "") }
        { sub(/\r$/, "") }
        /^\{"log":"/ { sub(/^\{"log":"/, ""); sub(/(\\r)?(\\n)?","stream":.*$/, ""); gsub(/\\t/, "\t"); gsub(/\\"/, "\""); gsub(/\\u003c/, "<"); gsub(/\\u003e/, ">"); gsub(/\\u0026/, "\\&"); print; next }
        {
            sub(/^\[pod\/[^]]*\] /, ""); if ($0 ~ /^[A-Za-z0-9_.-]+ +\| ?/) sub(/^[A-Za-z0-9_.-]+ +\| ?/, "")
            if (sub(/^[0-9][0-9][0-9][0-9]-[0-9][0-9]-[0-9][0-9]T[0-9:.]+(Z|[+-][0-9:]+)( (stdout|stderr) [FP])?( |$)/, "") ) { print; next }
            print
        }' "$TMP/one" > "$TMP/two"
    # 一行 JSON 日志里的堆栈：\n 还原成换行
    if grep -q 'OutOf[A-Za-z]*MemoryError.*\\n\(\\t\)*at ' "$TMP/two"; then awk '{ gsub(/\\n/, "\n"); gsub(/\\t/, "\t"); print }' "$TMP/two" > "$TMP/one"; else mv "$TMP/two" "$TMP/one"; fi
    kinds=""
    grep -q '^Full thread dump' "$TMP/one" && kinds="D"
    if [ -z "$kinds" ]; then
        if grep -q 'Full thread dump' "$TMP/one"; then warn "${b} 里有线程快照，但每行前面带着认不出的前缀，没有读；去掉前缀再给"; continue; fi
        if grep -q '"threadDump"' "$TMP/one" || grep -Eq '^#[0-9]+ ".*"( virtual)?$' "$TMP/one"; then warn "${b} 是 Thread.dump_to_file 导出的（含虚拟线程），里面没有锁和状态，没有分析；请再导一份 jstack -l"; continue; fi
        if grep -Eq '^(0SECTION|1TISIGINFO|NULL  )' "$TMP/one"; then warn "${b} 是 OpenJ9 / IBM JVM 的 javacore，格式不同，没有分析"; continue; fi
        if grep -Eq '^Thread [0-9]+: \(state = ' "$TMP/one"; then warn "${b} 是 jstack -F / jhsdb 导出的，没有线程名和完整的锁信息，没有分析；请不带 -F 再导一份"; continue; fi
        grep -Eq '^ *num +#instances +#bytes +class name' "$TMP/one" && kinds="H"
        if [ -z "$kinds" ] && awk '/%CPU|PCPU/ && /PID|TID|LWP|TIME\+/ { f = 1; exit } END { exit !f }' "$TMP/one"; then kinds="T"; fi
    fi
    # 对象统计里本来就有 OutOfMemoryError 这个类（JVM 预先建好的），那不是报错
    grep -E '(java\.lang\.OutOfMemoryError|OutOfDirectMemoryError)' "$TMP/one" | grep -Evq '^ *[0-9]+: +[0-9]+ +[0-9]+ ' && kinds="${kinds}O"
    if [ -z "$kinds" ]; then
        if grep -Eqi 'No such process|Unable to open socket file|not permitted|DebuggerException|AttachNotSupported|well-known file|command not found' "$TMP/one"; then warn "${b} 是导出失败的提示，不是快照：$(head -n 1 "$TMP/one" | head -c 160)"
        else warn "${b} 认不出是什么，没有分析"; fi
        continue
    fi
    for ((i = 0; i < ${#kinds}; i++)); do
        n=$((n + 1)); { printf '\001%s\001%s\001%s\n' "${kinds:$i:1}" "$b" "$n"; cat "$TMP/one"; printf '\n'; } >> "$TMP/in"
    done
done

cat > "$TMP/jvm.awk" <<'AWK'
function trim(s) { sub(/^[ \t]+/, "", s); sub(/[ \t]+$/, "", s); return s }
function add(s) { OUT[++no] = s }
function problem(s) { bad++; add(s) }
function unsure(s) { unk++; NOTE[++nn] = s }

# ---- 项目代码 ----
function addfile(p,   b) { b = p; sub(/^.*\//, "", b); NB[b]++; BF[b, NB[b]] = p }
# 栈帧 → 项目里的「文件:行」；不是项目代码返回空
function locate(fr,   k, f, l, ln, p, i, c, hit, m, seg) {
    if (fr in LC) return LC[fr]
    LC[fr] = ""
    if (!match(fr, /\([^()]*\)$/)) return ""
    l = substr(fr, RSTART + 1, RLENGTH - 2); f = substr(fr, 1, RSTART - 1)
    sub(/^.*\//, "", l); if (!match(l, /:[0-9]+$/)) return ""
    ln = substr(l, RSTART + 1); l = substr(l, 1, RSTART - 1); if (!(l in NB)) return ""
    sub(/^[^ (]*\//, "", f); m = f; sub(/^.*\./, "", m); sub(/\.[^.]*$/, "", f)
    p = f; if (p !~ /\./) p = ""; else sub(/\.[^.]*$/, "", p)
    gsub(/\./, "/", p); p = (p == "" ? l : p "/" l); hit = ""; c = 0
    for (i = 1; i <= NB[l]; i++) if (BF[l, i] == p || substr(BF[l, i], length(BF[l, i]) - length(p)) == "/" p) { c++; if (hit == "") hit = BF[l, i] }
    # Kotlin / Scala 的目录可以省掉公共包名
    if (c == 0 && l !~ /\.java$/ && NB[l] == 1) { seg = p; sub(/\/[^\/]*$/, "", seg); sub(/^.*\//, "", seg); if (BF[l, 1] ~ ("(^|/)" seg "/[^/]*$") || BF[l, 1] ~ /src\/(main\/)?(kotlin|scala)\/[^\/]*$/) { c = 1; hit = BF[l, 1] } }
    if (c == 0) return ""
    LC[fr] = hit ":" ln
    if (!((hit ":" ln) in LOCM)) LOCM[hit ":" ln] = m
    if (c > 1) LOCN[hit ":" ln] = c
    return LC[fr]
}
function uselc(l) { if (l ~ /\.(java|kt|scala|groovy):[0-9]+$/ && !(l in USED)) { USED[l] = 1; US[++nus] = l } return l }
# 没有一帧对得上项目文件时（--root 给错、代码在别的仓库），退回去用第一个不是 JDK、不是常见框架的栈帧
function app(d, i,   j, l) {
    l = proj(d, i); if (l != "" || !NOPROJ) return l
    for (j = 1; j <= NF_[d, i]; j++) { l = FR[d, i, j]; sub(/^[^ ($]*@[^\/( ]*\//, "", l)
        if (l !~ /^(java|javax|jakarta|jdk|sun|com\.sun|kotlin|kotlinx|scala|org\.(apache|springframework|hibernate|eclipse|jboss|xnio|postgresql|mariadb|h2|quartz|redisson|mybatis|codehaus|aspectj)|io\.(netty|undertow|lettuce|grpc|micrometer|reactivex)|reactor|com\.(mysql|zaxxer|alibaba\.druid|mchange|rabbitmq|google|fasterxml|microsoft|oracle)|redis\.clients|okhttp3|okio|feign)\./ && l ~ /:[0-9]+\)$/) return l }
    return ""
}
# 在处理外部请求的线程
function isreq(d, i,   s) {
    if ((d, i) in RQ) return RQ[d, i]
    s = stack(d, i)
    RQ[d, i] = isloop(NM[d, i]) || (app(d, i) != "" && NM[d, i] ~ /^((https?|ajp)-.*-exec-[0-9]+$|catalina-exec-|tomcat-handler-|qtp[0-9]+-|XNIO-[0-9]+ task-|DubboServerHandler|grpc-default-executor-|default task-)/) || s ~ /(HttpServlet\.service|DispatcherServlet|ApplicationFilterChain|ChannelEventRunnable|ServerCallImpl|HandlerCollection\.handle)/
    return RQ[d, i]
}
# 事件循环线程：一个线程管着很多连接，除了等网络事件，停在哪都不该
function isloop(n) { return n ~ /^(reactor-http-|nioEventLoopGroup-|epollEventLoopGroup-|kqueueEventLoopGroup-|vert\.x-eventloop-|XNIO-[0-9]+ I\/O-)/ }
# 正在跑线程池里的一个任务（不是在等任务）
function intask(s) { return s ~ /(ThreadPoolExecutor\.runWorker|FutureTask\.run|ForkJoinTask\.doExec|TimerThread\.mainLoop)\(/ }
function short(fr) { sub(/\([^()]*\)$/, "", fr); sub(/^[^ $]*@[^\/]*\//, "", fr); return fr }

# ---- 读线程快照 ----
function newdump(file) { nd++; DF[nd] = file; DQ[nd] = curq; DT[nd] = lastts; DN[nd] = 0; DEND[nd] = 0; ndl[nd] = 0; t = 0; sect = ""; indl = 0 }
function dumpline(s,   p, x, a, c, nm) {
    if (s ~ /^[0-9][0-9][0-9][0-9]-[0-9][0-9]-[0-9][0-9] [0-9][0-9]:[0-9][0-9]:[0-9][0-9]$/) { lastts = s; return }
    if (s ~ /^Full thread dump/) { newdump(curf); return }
    if (!nd || DQ[nd] != curq) return
    if (s ~ /^JNI global ref/) { DEND[nd] = 1; t = 0; sect = ""; return }
    if (match(s, /^Found (one|a|[0-9]+) Java-level deadlock/)) { indl = 1; ndl[nd]++; t = 0; dlw = ""; return }
    if (s ~ /^Java stack information for the threads listed above/) { indl = 2; return }
    if (s ~ /^Found [0-9]+ deadlocks?\.?$/) { indl = 0; DEND[nd] = 1; return }
    if (indl == 1) {
        if (match(s, /^".*":$/)) { nm = substr(s, 2, length(s) - 3); DLN[nd, ndl[nd]]++; DL[nd, ndl[nd], DLN[nd, ndl[nd]]] = nm }
        else if (s ~ /waiting (to lock monitor|for ownable synchronizer)/ && match(s, /(object |synchronizer )0x[0-9a-f]+/)) { a = substr(s, RSTART, RLENGTH); sub(/^.* /, "", a); DLA[nd, ndl[nd], DLN[nd, ndl[nd]]] = "<" a ">" }
        else if (s ~ /which is held by "/) { nm = s; sub(/^.*which is held by "/, "", nm); sub(/"[^"]*$/, "", nm); DLH[nd, ndl[nd], DLN[nd, ndl[nd]]] = nm }
        return
    }
    if (indl == 2) return
    if (s ~ /^"/ && match(s, /" (#[0-9]+ |\[[0-9]+\] |daemon |prio=|os_prio=)/)) {
        nm = substr(s, 2, RSTART - 2); x = substr(s, RSTART + 1)
        t = ++DN[nd]; NM[nd, t] = nm; sect = "f"; NF_[nd, t] = 0; pend = 0; INW[nd, t] = (x ~ / in Object\.wait\(\)/)
        a = x; if (sub(/^.* tid=/, "", a)) { sub(/ .*$/, "", a) } else a = ""
        KEY[nd, t] = nm "\002" a; IDX[nd, KEY[nd, t]] = t; BYN[nd, nm] = t
        a = x; if (sub(/^.* nid=/, "", a)) { sub(/ .*$/, "", a); NID[nd, t] = num(a); BYNID[nd, NID[nd, t]] = t }
        if (match(x, / cpu=[0-9.]+ms/)) { CPU[nd, t] = substr(x, RSTART + 5, RLENGTH - 7) + 0; HASCPU = 1 }
        if (match(x, / elapsed=[0-9.]+s/)) EL[nd, t] = substr(x, RSTART + 9, RLENGTH - 10) + 0
        return
    }
    if (!t) return
    if (s ~ /^   java\.lang\.Thread\.State: /) { ST[nd, t] = substr(s, 28); return }
    if (s ~ /^   Carrying virtual thread/) { virt++; return }
    if (s ~ /^   Locked ownable synchronizers/) { sect = "o"; HASL[nd] = 1; return }
    if (s ~ /^[ \t]+at /) { if (sect == "f") { sub(/^[ \t]+at /, "", s); FR[nd, t, ++NF_[nd, t]] = s; if (NF_[nd, t] == 1 && s ~ /^java\.lang\.Object\.wait/) pend = 1 } return }
    if (match(s, /- waiting on the Class initialization monitor for /)) { CI[nd, t] = substr(s, RSTART + RLENGTH); return }
    if (s ~ /^[ \t]+- / && match(s, /<0x[0-9a-f]+>/)) {
        a = substr(s, RSTART, RLENGTH); c = substr(s, RSTART + RLENGTH); sub(/^ \(a /, "", c); sub(/\)$/, "", c)
        if (sect == "o") { if (c !~ /ThreadPoolExecutor\$Worker/) OWN[nd, a] = t }
        else if (s ~ /- waiting to re-lock/ && ST[nd, t] !~ /^BLOCKED/) WON[nd, t] = WON[nd, t] a      # 正常 wait 的线程也打印这一句
        else if (s ~ /- (waiting to lock|waiting to re-lock)/) { WT[nd, t] = a; WC[nd, t] = c; WM[nd, t] = 1 }
        else if (s ~ /- parking to wait for/) { if (c ~ /(Lock|Sync)/ && c !~ /Semaphore|ConditionObject|SynchronousQueue|CountDownLatch|FutureTask/) { WT[nd, t] = a; WC[nd, t] = c } PARK[nd, t] = c }
        else if (s ~ /- waiting on/) { WON[nd, t] = WON[nd, t] a; pend = 0; if (ST[nd, t] ~ /^BLOCKED/) { WT[nd, t] = a; WC[nd, t] = c } }
        # 编译过的 wait() 不打印在等哪个对象：外面这些锁里有一把等待期间已经放开，读完整份再判是哪把（settle）
        else if (pend && s ~ /- locked/) { MLA[nd, t, ++MLN[nd, t]] = a; MLC[nd, t, MLN[nd, t]] = c }
        else if (s ~ /- locked/ && index(WON[nd, t], a) == 0 && WT[nd, t] != a) OWN[nd, a] = t
        return
    }
    if (s == "" && sect == "o") return
}
function settle(d,   i, j, a, n, w, hit, B) {
    for (i = 1; i <= DN[d]; i++) if (WT[d, i] != "") B[WT[d, i]]++
    for (i = 1; i <= DN[d]; i++) if ((n = MLN[d, i])) {
        if (n == 1) { if (ST[d, i] ~ /^BLOCKED/) { WT[d, i] = MLA[d, i, 1]; WC[d, i] = MLC[d, i, 1] } continue }      # 只有一把，放开的就是它
        w = 0; for (j = 1; j <= n; j++) { a = MLA[d, i, j]; if (B[a] && !OWN[d, a]) { w++; hit = a } }
        for (j = 1; j <= n; j++) { a = MLA[d, i, j]; if (B[a] && !OWN[d, a]) { OWN[d, a] = i; if (w > 1) MAYB[d, a] = 1 } }      # 别人在等、又没有别的持有者：就是它还拿着
    }
}
function num(a,   v, i, c) {
    if (a !~ /^0x/) return a + 0
    v = 0; for (i = 3; i <= length(a); i++) { c = index("0123456789abcdef", tolower(substr(a, i, 1))); if (!c) break; v = v * 16 + c - 1 }
    return v
}

# ---- 读 top / ps ----
function topline(s,   i, n, a, id, c, cp) {
    if (s ~ /^top - /) { nt++; TF[nt] = curq; TPN[nt] = 0; return }
    n = split(s, a, " ")
    if (s ~ /%CPU|PCPU/ && s ~ /PID|TID|LWP|TIME\+/) {
        if (!nt || TF[nt] != curq || TPN[nt]) { nt++; TF[nt] = curq; TPN[nt] = 0 }
        cid = 1; ccpu = 0; hn = n
        for (i = 1; i <= n; i++) { if (a[i] == "PID" && cid == 1) cid = i; if (a[i] == "%CPU" || a[i] == "PCPU") ccpu = i }
        for (i = 1; i <= n; i++) if (a[i] ~ /^(TID|LWP|SPID)$/) cid = i
        psf = (s !~ /TIME\+/); if (psf && s !~ /PPID.*STAT/) psavg = 1
        return
    }
    if (!nt || TF[nt] != curq || !hn || n < 2) return
    if (psf) { id = a[cid]; cp = a[ccpu]; c = a[n] }
    else {
        for (i = 3; i <= n; i++) if (a[i] ~ /^[0-9]+(:[0-9]+)+([.,][0-9]+)?$/) break      # 中文界面的表头会错列，认 TIME+ 的样子最稳
        if (i > n) return
        id = a[1]; cp = a[i - 2]; c = a[i + 1]; for (i += 2; i <= n; i++) c = c " " a[i]
    }
    sub(/%$/, "", cp); sub(/,/, ".", cp)
    if (id !~ /^[0-9]+$/ || cp !~ /^[0-9.]+$/) return
    TPN[nt]++; TI[nt, TPN[nt]] = id + 0; TC[nt, TPN[nt]] = cp + 0; TM[nt, TPN[nt]] = c
}

# ---- 读对象统计 ----
function cname(c,   d, b) {
    d = 0; while (substr(c, 1, 1) == "[") { d++; c = substr(c, 2) }
    if (d) { b = substr(c, 1, 1); if (b == "L") { c = substr(c, 2); sub(/;.*$/, "", c) } else c = (b == "B" ? "byte" : b == "C" ? "char" : b == "I" ? "int" : b == "J" ? "long" : b == "Z" ? "boolean" : b == "S" ? "short" : b == "D" ? "double" : b == "F" ? "float" : c) }
    sub(/ \(.*$/, "", c); while (d-- > 0) c = c "[]"
    return c
}
function histoline(s,   a, n, c) {
    if (s ~ /^ *num +#instances/) { nh++; HF[nh] = curf; HQ[nh] = curq; HTOT[nh] = -1; return }
    if (!nh || HQ[nh] != curq) return
    n = split(s, a, " ")
    if (a[1] == "Total" && n >= 3) { HTOT[nh] = a[3] + 0; return }
    if (a[1] !~ /^[0-9]+:$/ || n < 4) return
    c = a[4]; for (n = 5; n in a; n++) c = c " " a[n]
    c = cname(c); HN[nh]++; HC[nh, HN[nh]] = c; HI[nh, c] += a[2]; HB[nh, c] += a[3]; HSUM[nh] += a[3]
}
# 项目里有没有这个类
function projclass(c,   p, b, i) {
    sub(/(\[\])+$/, "", c); sub(/\$.*$/, "", c); if (c !~ /\./) return 0
    gsub(/\./, "/", c); b = c; sub(/^.*\//, "", b)
    for (p in EXT) if ((b p) in NB) for (i = 1; i <= NB[b p]; i++) if (BF[b p, i] == c p || substr(BF[b p, i], length(BF[b p, i]) - length(c p)) == "/" c p) return 1
    return 0
}
function mb(b,   s) { s = (b < 0 ? "-" : ""); if (b < 0) b = -b; if (b >= 1073741824) return s sprintf("%.1f GB", b / 1073741824); if (b >= 1048576) return s sprintf("%.1f MB", b / 1048576); return s sprintf("%.0f KB", b / 1024) }

# ---- 读内存溢出 ----
function oomline(s,   m, k) {
    if (s !~ /^ *[0-9]+: +[0-9]+ +[0-9]+ / && match(s, /java\.lang\.OutOfMemoryError|OutOfDirectMemoryError/)) {
        m = substr(s, RSTART + RLENGTH); oat = 0
        if (m ~ /^ occurred dispatching signal/) return
        k = "other"
        if (m ~ /Java heap space/) k = "heap"
        else if (m ~ /GC overhead limit/) k = "gc"
        else if (m ~ /Compressed class space/) k = "ccs"
        else if (m ~ /Metaspace|PermGen/) k = "meta"
        else if (m ~ /unable to create (new )?native thread/) k = "thread"
        else if (m ~ /[Dd]irect (buffer )?memory/) k = "direct"
        else if (m ~ /Requested array size exceeds|Required (array size|array length|length)/) k = "array"
        else if (m ~ /Out of swap|request [0-9]+ bytes|[Nn]ative memory|malloc/) k = "native"
        if (!(k in OC)) OK[++nok] = k
        OC[k]++; sub(/^: */, "", m); if (!(k in OM)) OM[k] = substr(trim(m), 1, 160)
        oat = 1; ok_ = k; return
    }
    if (!oat) return
    if (s ~ /^[ \t]*at /) { if (oat == 1 && match(s, /at .*\)/)) { m = substr(s, RSTART + 3, RLENGTH - 3); m = locate(m); if (m != "") { oat = 2; if (!((ok_, m) in OS)) { OSN[ok_]++; OSL[ok_, OSN[ok_]] = m } OS[ok_, m]++ } } return }
    if (s !~ /^[ \t]*(\.\.\.|Caused by|Suppressed|$)/) oat = 0
}

# ---- 一个线程在干什么 ----
function stack(d, i,   j, s, k) { k = d SUBSEP i; if (k in SK) return SK[k]; s = ""; for (j = 1; j <= NF_[d, i]; j++) s = s "\n" FR[d, i, j]; SK[k] = s; return s }
function proj(d, i,   j, l) { if ((d, i) in PJ) return PJ[d, i]; l = ""; for (j = 1; j <= NF_[d, i] && l == ""; j++) l = locate(FR[d, i, j]); PJ[d, i] = l; return l }
function idle(d, i,   k) { k = d SUBSEP i; if (!(k in IDC)) IDC[k] = idle_(d, i); return IDC[k] }
function idle_(d, i,   s) {
    s = stack(d, i); if (!(s in IDS)) { IDS[s] = isfree(s); IDV[s] = isidle(s) }
    if (IDS[s]) return 1
    if (isreq(d, i) && !isloop(NM[d, i])) return 0       # 请求线程只有在等下一个请求时才算空闲
    if (IDV[s]) return 1
    if (app(d, i) != "" || isreq(d, i)) return 0
    doing(d, i); if (KIND ~ /^(queue|sem)$/) return 1
    if (intask(s) && NM[d, i] !~ /^RMI TCP/) return 0    # 公共 jar 里的代码占着线程池，也是占着
    return KIND ~ /^(notify|sleep|net|redis|db)$/        # 库自己的工作线程在等活、等消息
}
function isfree(s) {
    if (s ~ /ThreadPoolExecutor\.getTask\(|ForkJoinPool\.awaitWork\(|QueuedThreadPool\.(idleJobPoll|idleWait)/) return 1
    if (s ~ /Object\.wait[^\n]*(\n[^\n]*Object\.wait[^\n]*)*\n[^\n]*TimerThread\.mainLoop/) return 1
    if (s ~ /ForkJoinPool\.runWorker\(/ && s !~ /ForkJoinTask\.doExec|topLevelExec/) return 1
    return s ~ /EnhancedQueueExecutor\$PoolThread|org\.jboss\.threads/ && s !~ /safeRun|doRunTask/
}
function isidle(s) {
    return s ~ /(EPoll\.wait|EPollArrayWrapper\.epollWait|Native\.epollWait|KQueue\.poll|WEPoll\.wait|WindowsSelectorImpl.*poll0|epollWait0?)\(/ || s ~ /(Net|ServerSocketImpl|PlainSocketImpl|DualStackPlainSocketImpl)\.(accept|socketAccept|accept0)\(|NioSocketImpl\.accept\(/ \
        || s ~ /(DatagramChannelImpl|DatagramSocketImpl|DatagramDispatcher)\.[a-zA-Z0-9]*[rR]eceive|WatchService[^\n]*\.(take|poll)|ProcessImpl\.waitForProcessExit|ProcessHandleImpl/ \
        || s ~ /redis\.clients\.jedis\.JedisPubSub\.|com\.github\.shyiko\.|com\.rabbitmq\.client\.|org\.eclipse\.paho\.|okhttp3\.internal\.ws\.|com\.alibaba\.nacos\.client|com\.ctrip\.framework\.apollo/
}
# 返回等什么；KIND：lock conn http net db redis task full queue sleep notify run
function doing(d, i,   k) {
    # 按栈的内容记：几千个线程往往只有几种栈
    k = d SUBSEP i; if (!(k in DR)) DR[k] = ST[d, i] SUBSEP (WT[d, i] != "") SUBSEP CI[d, i] SUBSEP INW[d, i] SUBSEP PARK[d, i] SUBSEP stack(d, i)
    k = DR[k]; if (!(k in DG)) { DG[k] = doing_(d, i); DK[k] = KIND }
    KIND = DK[k]; return DG[k]
}
function doing_(d, i,   s, st) {
    s = stack(d, i); st = ST[d, i]; KIND = "run"
    if (CI[d, i] != "") { KIND = "clinit"; return "等别的线程把类 " CI[d, i] " 初始化完" }
    if (st ~ /^RUNNABLE/ && INW[d, i] && FR[d, i, 1] !~ /^java\.lang\.Object\.wait/) { KIND = "clinit"; return "等别的线程把某个类初始化完" }      # Java 8 不打印是哪个类
    if (s ~ /com\.zaxxer\.hikari\.(pool\.HikariPool\.getConnection|util\.ConcurrentBag\.borrow)/ && s ~ /\.(park|parkNanos)\(/ && s ~ /ConcurrentBag\.borrow/) { KIND = "conn"; return "等数据库连接池（HikariCP）借连接" }
    if (s ~ /com\.alibaba\.druid\.pool\.DruidDataSource\.(takeLast|pollLast)\(/) { KIND = "conn"; return "等数据库连接池（Druid）借连接" }
    if (s ~ /org\.apache\.tomcat\.jdbc\.pool\.ConnectionPool\.borrowConnection\(/ && s ~ /\.(await|park|parkNanos)\(/) { KIND = "conn"; return "等数据库连接池（Tomcat JDBC）借连接" }
    if (s ~ /com\.mchange\.v2\.resourcepool\.BasicResourcePool\.awaitAvailable\(/) { KIND = "conn"; return "等数据库连接池（c3p0）借连接" }
    if (s ~ /org\.apache\.(commons\.pool2?|tomcat\.dbcp\.pool2)\.impl\.[A-Za-z]*(LinkedBlockingDeque\.(takeFirst|pollFirst)|GenericObjectPool\.borrowObject)\(/ && s ~ /\.(await|awaitNanos|park|parkNanos|wait)\(/) {
        KIND = "conn"; return (s ~ /redis\.clients/ ? "等 Redis 连接池（Jedis）借连接" : s ~ /dbcp/ ? "等数据库连接池（DBCP）借连接" : "等对象池（commons-pool）借对象") }
    if (s ~ /org\.apache\.http\.(pool\.AbstractConnPool\.getPoolEntryBlocking|impl\.conn\.tsccm)|org\.apache\.(hc\.core5\.pool\.(StrictConnPool|LaxConnPool)|commons\.httpclient\.MultiThreadedHttpConnectionManager\.doGetConnection)|PoolingHttpClientConnectionManager\$[0-9]+\.get\(/ && st ~ /WAITING/) { KIND = "conn"; return "等 HTTP 客户端连接池借连接" }
    if (st ~ /^BLOCKED/ || WT[d, i] != "") { KIND = "lock"; return "等锁" }
    if (PARK[d, i] ~ /Semaphore/ || s ~ /Semaphore\.(acquire|tryAcquire)/) { KIND = "sem"; return "等信号量（限流名额用完了，或在等别人放行）" }
    if (s ~ /BlockingQueue\.put\(|LinkedBlockingDeque\.put/) { KIND = "full"; return "队列满了，放不进去" }
    if (s ~ /(LettuceFutures|RedissonLock|CommandAsyncService|CommandAsyncExecutor)/) { KIND = "redis"; return "等 Redis 返回" }
    if (s ~ /jdk\.internal\.net\.http\.HttpClient(Impl|Facade)\.send\(/) { KIND = "net"; return "等 HTTP 接口返回" }
    if (s ~ /(FutureTask\.get|CompletableFuture\.(get|join|waitingGet|timedGet)|ForkJoinTask\.(get|join|awaitDone|externalAwaitDone)|CountDownLatch\.await|CyclicBarrier\.|Phaser\.|Thread\.join|ExecutorCompletionService)/ && st ~ /WAITING/) { KIND = "task"; return "等别的任务做完" }
    if (s ~ /(SocketInputStream\.socketRead0|SocketDispatcher\.read0|NioSocketImpl\.(park|implRead|tryRead|timedRead)|SocketChannelImpl\.read|SocketRead)/ || (s ~ /Net\.poll\(/ && s !~ /[cC]onnect\(/)) {
        if (s ~ /\n[^\n]*(com\.mysql\.|org\.mariadb\.jdbc|org\.postgresql\.|oracle\.jdbc|com\.microsoft\.sqlserver|dm\.jdbc|com\.kingbase|com\.oceanbase)/) { KIND = "db"; return "等数据库返回结果" }
        if (s ~ /redis\.clients\.jedis/) { KIND = "redis"; return "等 Redis 返回" }
        if (s ~ /org\.apache\.http|org\.apache\.hc\.|okhttp3|java\.net\.HttpURLConnection|sun\.net\.www\.protocol\.http|feign\./) { KIND = "net"; return "等 HTTP 接口返回" }
        KIND = "net"; return "等网络对端返回数据" }
    if (s ~ /(socketConnect|Net\.(connect0?|pollConnect)|NioSocketImpl\.connect|SocketChannelImpl\.connect)/) { KIND = "net"; return "在建立网络连接（对端连不上或很慢）" }
    if (s ~ /java\.lang\.Thread\.sleep/) { KIND = "sleep"; return "在 Thread.sleep" }
    if (s ~ /(BlockingQueue|TransferQueue|DelayQueue|SynchronousQueue|LinkedBlockingDeque|DelayedWorkQueue)\.(take|poll|takeFirst|pollFirst)/) { KIND = "queue"; return "等队列里来东西" }
    if (st ~ /WAITING/) { KIND = "notify"; return (s ~ /Object\.wait/ ? "在 Object.wait 等通知" : "在等待（park）") }
    return "在执行代码"
}
function who(d, i,   l) { l = app(d, i); return "「" NM[d, i] "」" (l != "" ? " " uselc(l) : NF_[d, i] ? "（没经过项目代码，最上层 " short(FR[d, i, 1]) "）" : "") }
function poolname(s) { if (s !~ /[0-9]/) return ""; gsub(/[0-9]+/, "N", s); return s }
function isgc(n) { return n ~ /^(GC Thread|GC task|G1 |ParGC|CMS|Concurrent Mark|Concurrent GC|VM Thread|ZGC|ZWorker|ZDriver|ZDirector|XWorker|XDriver|Shenandoah|Gang worker|Parallel GC|ParallelGC)/ }
function isjit(n) { return n ~ /^C[12] Comp|^JVMCI/ }

BEGIN { EXT[".java"]; EXT[".kt"]; EXT[".scala"]; EXT[".groovy"]; mode = "" }
FNR == NR { addfile($0); next }
/^\001/ { split($0, H, "\001"); mode = H[2]; curf = H[3]; curq = H[4]; lastts = ""; t = 0; indl = 0; oat = 0; hn = 0; next }
mode == "D" { dumpline($0); next }
mode == "T" { topline($0); next }
mode == "H" { histoline($0); next }
mode == "O" { oomline($0); next }

function sortdumps(   i, j, x, all) {
    for (i = 1; i <= nd; i++) { ORD[i] = i; if (DT[i] == "") all = 1 }
    if (!all) for (i = 2; i <= nd; i++) { x = ORD[i]; for (j = i - 1; j >= 1 && DT[ORD[j]] > DT[x]; j--) ORD[j + 1] = ORD[j]; ORD[j + 1] = x }
    # 同一份给了两遍
    for (i = 1; i <= nd; i++) {
        x = ORD[i]; j = m ? D[m] : 0
        if (j && DT[j] == DT[x] && DN[j] == DN[x] && sig(j) == sig(x)) { NOTE[++nn] = DF[x] " 和 " DF[j] " 是同一份快照，只算一次"; continue }
        D[++m] = x
    }
}
function sig(d,   i, s) { s = ""; for (i = 1; i <= DN[d]; i++) s = s KEY[d, i] CPU[d, i] ST[d, i] stack(d, i); return s }
function days(s,   y, mo) { y = substr(s, 1, 4) + 0; mo = substr(s, 6, 2) + 0; if (mo < 3) { y--; mo += 12 } return 365 * y + int(y / 4) - int(y / 100) + int(y / 400) + int((153 * mo - 457) / 5) + substr(s, 9, 2) }
function secs(s,   a) { split(substr(s, 12), a, ":"); return a[1] * 3600 + a[2] * 60 + a[3] }

function deadlocks(   k, d, j, i, n, s, seen, key, w, x) {
    for (k = 1; k <= m; k++) { d = D[k]
        for (j = 1; j <= ndl[d]; j++) {
            key = ""; for (i = 1; i <= DLN[d, j]; i++) { s = DL[d, j, i]; key = (index(key, "\003" s "\003") ? key : key "\003" s "\003") }
            n = 0; for (w in DLSEEN) if (samenames(w, key)) n = 1
            if (n) continue
            DLSEEN[key] = 1; ndead++
            problem("### ⛔ 死锁：" DLN[d, j] " 个线程互相等，不重启不会恢复")
            for (i = 1; i <= DLN[d, j]; i++) {
                s = 0; for (x = 1; x <= DN[d]; x++) if (NM[d, x] == DL[d, j, i] && WT[d, x] == DLA[d, j, i]) s = x      # 线程可能同名，按它等的锁认
                if (!s) s = BYN[d, DL[d, j, i]]
                if (!s) { add("- 「" DL[d, j, i] "」在等「" DLH[d, j, i] "」手里的锁"); continue }
                INDL[KEY[d, s]] = 1; add("- " who(d, s) "：在等「" DLH[d, j, i] "」手里的锁（" WC[d, s] "）")
            }
            add("  改法：让所有地方按同一个顺序拿这几把锁，或者只用一把；上面每一行是「等第二把锁」的位置，第一把锁在同一个调用链的外层。"); add("")
        }
    }
}
function samenames(a, b,   x, n, i) { if (length(a) != length(b)) return 0; n = split(a, x, "\003"); for (i = 1; i <= n; i++) if (x[i] != "" && index(b, "\003" x[i] "\003") == 0) return 0; return 1 }

# 锁：地址会随垃圾回收搬家，跨快照按「等在同一行、同一种锁」归并，拿锁的人按线程认
function locks(   k, d, i, a, key, o, z, best, r, l, s, okey, x) {
    for (k = 1; k <= m; k++) { d = D[k]; for (i = 1; i <= DN[d]; i++) if (WT[d, i] != "") {
        doing(d, i); if (KIND != "lock") continue
        a = WT[d, i]; l = app(d, i); if (l == "") l = short(FR[d, i, 1])
        o = OWN[d, a]; if (o == i) o = ""
        okey = o ? KEY[d, o] : "?"
        # 一把锁一条：拿锁的人 + 锁的类型
        key = okey "\004" WC[d, i]; if (okey == "?") key = key l
        if (!(key in LK)) { LK[key] = 1; LKK[++nl_] = key }
        LW[key, k]++; LX[key, k] = o; LD[key] = d; LI[key] = o; LA[key] = i
        if (!((key, l) in LS)) { LS[key, l] = 1; LSL[key] = LSL[key] (LSL[key] == "" ? "" : "、") uselc(l) }
        TW[k]++
    } }
    for (z = 1; z <= nl_; z++) {
        key = LKK[z]; LCNT[key] = 0; LMIN[key] = 1e9; LMAX[key] = 0
        for (k = 1; k <= m; k++) { if (LW[key, k]) LCNT[key]++; if (LW[key, k] + 0 < LMIN[key]) LMIN[key] = LW[key, k] + 0; if (LW[key, k] > LMAX[key]) LMAX[key] = LW[key, k] }
    }
    shown = 0; churn = 0
    for (r = 1; r <= nl_; r++) {
        best = 0; for (z = 1; z <= nl_; z++) if (!(z in LDONE) && (!best || LCNT[LKK[z]] > LCNT[LKK[best]] || (LCNT[LKK[z]] == LCNT[LKK[best]] && LMAX[LKK[z]] > LMAX[LKK[best]]))) best = z
        LDONE[best] = 1; key = LKK[best]; d = LD[key]; o = LI[key]
        if (o && (KEY[d, o] in INDL) && ndead) continue
        if (multi && LCNT[key] < m) { churn++; continue }
        if (++shown > top) continue
        s = LMIN[key] == LMAX[key] ? LMAX[key] : LMIN[key] "～" LMAX[key]
        if (multi && !o) { x = "### 🟡 每份快照都有 " s " 个线程在等同一类锁，看不到谁拿着：分不清是一直没放，还是抢得太凶"; if (LMIN[key] >= 3) problem(x); else { add(x); unsure("有线程一直在等锁，但看不到谁拿着，下不了结论") } }
        else if (multi) problem("### 🔴 锁一直没放：" s " 个线程在等，" m " 份快照都这样" span); else add("### 锁：这一刻有 " s " 个线程在等同一把锁")
        if (o) { LOWN[KEY[d, o]] = 1; x = doing(d, o); add("- " (MAYB[d, WT[d, LA[key]]] ? "多半是" : "") "拿着锁的是" who(d, o) "，它" x); if (KIND ~ /^(net|db|redis|conn|sleep|task)$/) add("  拿着锁去等外部的东西：对方一慢，后面全排队。把这一步挪到锁外面，或者设超时"); if (KIND == "notify") add("  它拿着锁在等通知：wait() 只放开它等的那一把，手里别的锁不会放") }
        else add("- 快照里看不到谁拿着这把锁（" WC[d, LA[key]] "）" (WC[d, LA[key]] ~ /ReadWrite/ ? "：读锁的持有者 JVM 不打印，可能是哪里拿了读锁没放" : WC[d, LA[key]] ~ /StampedLock/ ? "：StampedLock 不记录持有者，只能读代码找谁没释放" : HASL[d] ? "：JVM 没有打印" : "，带 -l 再导一份（jstack -l）能看到"))
        add("- 等锁的位置：" LSL[key]); add("")
    }
    if (shown > top) add("（还有 " (shown - top) " 把锁没列，--top 可调）")
    if (multi && churn) { x = 1e9; for (k = 1; k <= m; k++) if (TW[k] + 0 < x) x = TW[k] + 0
        if (x >= 3) { problem("### 🟡 抢锁：每份快照都有至少 " x " 个线程在等锁，但拿锁的线程在换——不是卡死，是锁太热"); for (z = 1; z <= nl_; z++) if (LCNT[LKK[z]] < m && ++y_ <= top) add("- 等锁的位置：" LSL[LKK[z]]); add("") } }
}

# 连接池借不到
function conns(   k, d, i, x, z, l, u, best, holders) {
    for (k = 1; k <= m; k++) { d = D[k]; for (i = 1; i <= DN[d]; i++) { x = doing(d, i); if (KIND != "conn") continue
        if (!(x in CN)) { CN[x] = 1; CNK[++nc] = x } CW[x, k]++; l = app(d, i); if (l != "" && !((x, l) in CL)) { CL[x, l] = 1; CLL[x] = CLL[x] (CLL[x] == "" ? "" : "、") uselc(l) } } }
    for (z = 1; z <= nc; z++) { x = CNK[z]; u = 0; best = 0; for (k = 1; k <= m; k++) { if (CW[x, k]) u++; if (CW[x, k] > best) best = CW[x, k] }
        if (multi && u < m) { NOTE[++nn] = "有线程短暂地" x "（" u "/" m " 份快照），没有一直等"; continue }
        l = "，最多 " best " 个线程"
        if (multi) problem("### 🔴 " x "：" m " 份快照里都有人在等" l); else add("### " x "：这一刻有 " best " 个线程在等")
        if (CLL[x] != "") add("- 在等的位置：" CLL[x])
        add("- 要么被借光了，要么建不出新连接。先看下面「停在同一处」的线程：借到连接的人在那儿干什么、多久才还。常见原因：慢查询、事务里调外部接口、借了没还；确认不是这些再考虑加大池子")
        if (x ~ /数据库/) { u = 0; d = D[m]; for (i = 1; i <= DN[d]; i++) if (NF_[d, i] && !idle(d, i) && (app(d, i) != "" || isreq(d, i)) && NM[d, i] != "main") { doing(d, i); if (KIND != "conn") u++ }
            if (!u) add("- ⚠️ 快照里没有别的线程像是拿着连接的：也可能是连不上数据库、池子里一条连接都没有。先查数据库通不通，再看连接池日志里的报错")
            else add("- 也要排除连不上数据库的情况：看连接池日志里总连接数是不是 0") }
        add("") }
}

# 几份快照都停在同一处
function stuck(   k, d, i, j, key, s, l, x, g, r, z, best, same, cp, e, d1, dm, mv) {
    d1 = D[1]; dm = D[m]
    for (i = 1; i <= DN[d1]; i++) {
        key = KEY[d1, i]; if (!NF_[d1, i]) continue
        s = stack(d1, i); l = app(d1, i)
        if (idle(d1, i)) {      # 库自己的线程停在网络上：不算问题，但列出来，不能一声不吭
            if (isfree(s) || isidle(s)) continue; doing(d1, i); if (KIND !~ /^(net|db|redis)$/) continue
        }
        same = 1; for (k = 2; k <= m && same; k++) { j = IDX[D[k], key]; if (!j || stack(D[k], j) != s) same = 0 }
        x = doing(d1, i); if (!same || KIND == "lock" || KIND == "conn" || (key in INDL) || (key in LOWN) || (KIND == "run" && (NM[d1, i] in ISHOT))) continue
        if (l == "") { if (!isreq(d1, i) && KIND == "run") continue; g = short(FR[d1, i, 1]) } else g = l
        # CPU 时间在走，说明不是停住，是反复做同一件慢事
        j = IDX[dm, key]; mv = ((dm, j) in CPU) ? (CPU[dm, j] - CPU[d1, i] > 0.1 ? "m" : "s") : "?"
        g = x "\004" g "\004" mv "\004" isreq(d1, i) "\004" (l == "" && !isreq(d1, i) ? "lib" : "")
        if (!isreq(d1, i) && KIND ~ /^(queue|sem|notify|sleep)$/ && (s ~ /ScheduledFutureTask\.run|TimerThread\.mainLoop/ || NM[d1, i] ~ /^(task|scheduling)-[0-9]+$/)) TASKW[g] = 1
        if (l == "" && intask(s) && NM[d1, i] !~ /^RMI TCP/) LIBT[g]++
        if (!(g in SG)) { SG[g] = 0; SGK[++ns] = g; SKD[g] = KIND; SE[g] = i } SG[g]++; if (SG[g] <= 3) SGN[g] = SGN[g] (SGN[g] == "" ? "" : "、") NM[d1, i]
    }
    for (r = 1; r <= ns; r++) { best = 0; for (z = 1; z <= ns; z++) if (!(z in SDONE) && (!best || SG[SGK[z]] > SG[SGK[best]])) best = z
        SDONE[best] = 1; g = SGK[best]; split(g, e, "\004"); x = e[1]; k = SKD[g]
        l = SG[g] " 个线程：" uselc(e[2]) "，" x "（" SGN[g] (SG[g] > 3 ? " 等" : "") "）"
        if (TASKW[g]) { TW_[++ntw] = "- " l; continue }
        if (e[5] == "lib" && k != "clinit" && LIBT[g] < 2) { NORM[++nq] = "- " l; continue }
        if (isloop(NM[d1, SE[g]])) l = l "。这是事件循环线程，一个线程管着很多连接，不该在这里等，要挪到别的线程池"
        # 请求线程没有「正常地一直等」这回事
        if (!e[4] && (k ~ /^(queue|sem)$/ || (k ~ /^(sleep|notify)$/ && !nc) || (NM[d1, SE[g]] == "main" && k ~ /^(sleep|notify|task)$/))) { NORM[++nq] = "- " l; continue }
        if (e[3] == "m" && k != "clinit") { SLOW[++nsl] = "- " l; if (e[4] && k ~ /^(sleep|notify|sem|queue)$/) poll_ = 1; continue }
        if (e[3] == "?") old8 = 1
        if (k == "run" && e[3] == "s") l = l "。CPU 时间一点没走，多半卡在系统调用里（读管道、网络盘、域名解析、等子进程）"
        if (k == "clinit") l = l initer(d1, SE[g])
        if (++sh > top) continue
        if (sh == 1) problem("### 🟠 停在同一处：" m " 份快照里，这些线程的调用栈一模一样" span)
        add("- " l (k == "task" ? "。如果它等的任务也排在同一个线程池里，就是自己等自己：池子满了谁也做不完" : "")) }
    if (sh > top) add("（还有 " (sh - top) " 处没列，--top 可调）")
    if (sh) { add("  可能是真卡住，也可能一直在做同一类慢操作；长连接的接收线程、消息消费者本来就这样，对照业务排除"); if (old8) add("  Java 8 的快照没有 CPU 时间，分不清是停住了，还是在反复做同一类慢调用；隔久一点（30 秒）再导一份，还在同一处的更可疑"); add("") }
    if (nsl) { add("### 每份快照都在同一处，但 CPU 时间在走：在反复做同一件事，可能是慢调用，也可能在轮询一个等不到的结果"); for (i = 1; i <= nsl && i <= top; i++) add(SLOW[i]); if (nsl > top) add("（还有 " (nsl - top) " 处）"); add(""); if (poll_) unsure("有请求线程在反复等同一个东西，看代码确认它等的条件会不会到来") }
    if (ntw) { add("### 🟡 定时任务或异步任务每份快照都停在等待里"); for (i = 1; i <= ntw && i <= top; i++) add(TW_[i]); add("  要是它本来就写成一直循环等消息的，属正常；普通任务停在这里就是卡住了，定时线程池默认只有一个线程，后面的定时任务都不会跑"); add(""); unsure("有定时任务或异步任务一直停在等待里，对照代码判断是不是本来就这样写的") }
    if (nq) { add("### 也停在同一处，但多半正常（等任务、定时、等通知），对不上业务再看"); for (i = 1; i <= nq && i <= top; i++) add(NORM[i]); if (nq > top) add("（还有 " (nq - top) " 处）"); add("") }
}

# 谁在初始化那个类
function initer(d, i,   j, s, c, x) {
    c = CI[d, i]; for (j = 1; j <= DN[d]; j++) { if (j == i) continue; s = stack(d, j); if (c != "" ? index(s, "\n" c ".<clinit>(") : s ~ /\.<clinit>\(/) { x = doing(d, j); if (KIND != "clinit") return "。正在初始化的是" who(d, j) "，它" x "：static 代码块里不要做会等的事" } }
    return "。两个类的静态初始化互相等就是死锁，JVM 不会自己报；看各自的 static 代码块里用到了对方没有"
}
# 线程池有没有空闲的
function pools(   k, d, i, p, z, s, b, x, y, first) {
    for (k = 1; k <= m; k++) { d = D[k]; for (i = 1; i <= DN[d]; i++) { if (!NF_[d, i]) continue; p = poolname(NM[d, i]); if (p == "" || isgc(NM[d, i]) || isjit(NM[d, i])) continue
        if (!(p in PN)) { PN[p] = 1; PK[++np] = p } PT[p, k]++; s = stack(d, i); if (idle(d, i)) PI[p, k]++; else { x = doing(d, i); if (!((p, k, x) in PX)) PXL[p, k, ++PXN[p, k]] = x; if (KIND !~ /^(queue|sleep|notify|sem)$/ || isreq(d, i) || s ~ /ScheduledFutureTask\.run/) PBUSY[p] = 1; PX[p, k, x]++ } } }
    for (z = 1; z <= np; z++) { p = PK[z]; b = 1; for (k = 1; k <= m; k++) if (PT[p, k] < 2 || PI[p, k] > 0) b = 0
        if (!PBUSY[p]) b = 0      # 自己写的循环：等活、定时醒来看一眼，就是空闲
        if (!b || p ~ /^(Thread-N|Catalina-utility|Timer-N)/) continue
        s = ""; k = m; for (i = 1; i <= PXN[p, k]; i++) s = s (s == "" ? "" : "，") PX[p, k, PXL[p, k, i]] " 个" PXL[p, k, i]
        if (!first++) add("### 没有空闲线程的线程池" (multi ? "（每份快照都是）" : "（这一刻）"))
        add("- " p "：" PT[p, k] " 个线程全在忙，" s) }
    if (first) { add("  来了新活只能排队。原因看上面它们停在哪；加大线程数通常只是让更多线程一起等"); add(""); if (multi) unsure("有线程池每份快照都没有空闲线程：可能只是忙，也可能快撑不住了，对照流量判断") }
}

function hot(nm, pc, where, src) { if (pc < 10) return; ISHOT[nm] = 1; HNM[++nhot] = nm; HPC[nhot] = pc; HWH[nhot] = where }
function frames_of(key,   k, i, l, s, n, z, cnt, L, r) {
    n = 0; for (k = 1; k <= m; k++) { i = IDX[D[k], key]; if (!i || !NF_[D[k], i]) continue; l = app(D[k], i); l = (l != "" ? uselc(l) : short(FR[D[k], i, 1]))
        for (z = 1; z <= n; z++) if (L[z] == l) break; if (z > n) L[++n] = l; cnt[z]++ }
    r = ""; for (z = 1; z <= n; z++) r = r (r == "" ? "" : "、") L[z] (m > 1 ? "（" cnt[z] "/" m "）" : ""); return r
}
function cpus(   f, i, id, k, j, d, c, z, r, best, gc, jit, tot, x, hit, nf_, last) {
    # 一个文件里 top 刷了几屏，用最后一屏（第一屏是开机以来的平均）；几个文件取平均
    for (i = 1; i <= nt; i++) last[TF[i]] = i
    for (i = 1; i <= nt; i++) if (last[TF[i]] == i && TPN[i] > 0) { nf_++; for (j = 1; j <= TPN[i]; j++) { id = TI[i, j]; if (!(id in TS)) TID[++nid] = id; TS[id] += TC[i, j]; TNM[id] = TM[i, j] } }
    if (nt && !nf_) unsure("线程 CPU 的文件里一行数据都没读到")
    if (nf_) {
        CSRC = " top"
        for (i = 1; i <= nid; i++) { id = TID[i]; c = TS[id] / nf_; tot += c; x = ""; for (k = m; k >= 1 && x == ""; k--) if ((D[k], id) in BYNID) x = BYNID[D[k], id] SUBSEP D[k]
            if (x != "") { hit++; split(x, z_, SUBSEP); TNM[id] = NM[z_[2], z_[1]]; if (isgc(TNM[id])) gc += c; else if (isjit(TNM[id])) jit += c; else hot(TNM[id], c, frames_of(KEY[z_[2], z_[1]])) }
            else if (isgc(TNM[id])) gc += c; else if (isjit(TNM[id])) jit += c; else hot(TNM[id], c, "") }
        if (m && !hit) { unsure("top 里的线程号和快照一个都对不上：多半一个在宿主机上导、一个在容器里导，或者 top 没加 -H。两样都在容器里重导"); nhot = 0; gc = 0; jit = 0; tot = 0 }
        else if (!m) unsure("只有线程 CPU、没有线程快照，不知道最耗 CPU 的线程在跑哪段代码")
        if (psavg) NOTE[++nn] = "ps 给的 CPU 是线程启动以来的平均值，不是当下的；想看当下用 top -H"
    } else if (multi && HASCPU) {
        CSRC = "快照自带的累计 CPU 时间"
        for (i = 1; i <= DN[D[1]]; i++) { x = KEY[D[1], i]; j = IDX[D[m], x]; if (!j || !((D[m], j) in CPU) || EL[D[m], j] - EL[D[1], i] <= 0) continue
            c = (CPU[D[m], j] - CPU[D[1], i]) / ((EL[D[m], j] - EL[D[1], i]) * 10); tot += c
            if (isgc(NM[D[1], i])) gc += c; else if (isjit(NM[D[1], i])) jit += c; else hot(NM[D[1], i], c, frames_of(x)) }
    }
    if (gc >= 50 && gc * 2 >= tot) { problem("### 🔴 垃圾回收占了 " sprintf("%.0f", gc) "% CPU（100% = 一个核）：内存不够用，JVM 在反复回收"); add("- 先别优化代码里的计算。导两次对象统计（jmap -histo:live）看什么在涨，再决定是修泄漏还是加内存"); add("") }
    for (r = 1; r <= nhot; r++) { best = 0; for (z = 1; z <= nhot; z++) if (!(z in HDONE) && (!best || HPC[z] > HPC[best])) best = z
        HDONE[best] = 1; if (r > top) break
        if (r == 1) { if (HPC[best] >= 50) bad++; add("### " (HPC[best] >= 50 ? "🔴 " : "") "最耗 CPU 的线程（100% = 一个核，来自" CSRC "）") }
        add("- " sprintf("%.0f", HPC[best]) "%「" HNM[best] "」" (HWH[best] != "" ? "：" HWH[best] : "")) }
    if (nhot) { add("  几份快照都落在同一个方法里才算找到了热点；位置来回变，说明在一个更大的循环里，看它们共同的调用者"); add("") }
    if (jit >= 50) { add("- JIT 编译线程占了 " sprintf("%.0f", jit) "% CPU：服务刚启动的几分钟里正常，之后还这样再查"); add("") }
    if (CSRC != "" && !nhot && gc < 50) { add("### CPU：没有哪个线程超过 10%（来自" CSRC "）"); add("") }
}

function up_(   i) { if (nh < 3) return 0; for (i = 2; i <= nh; i++) if ((HTOT[i] >= 0 ? HTOT[i] : HSUM[i]) <= (HTOT[i - 1] >= 0 ? HTOT[i - 1] : HSUM[i - 1])) return 0; return 1 }
function histos(   i, c, z, r, best, dlt, n, a, b, grow, both, tot, x, pr) {
    if (!nh) return
    for (i = 1; i <= nh; i++) if (!HN[i]) { unsure(HF[i] " 只有表头，没有数据"); return }
    a = 1; b = nh
    if (nh == 1) {
        add("### 对象占用（" HF[1] (HTOT[1] >= 0 ? "，合计 " mb(HTOT[1]) : "") "）")
        for (i = 1; i <= HN[1] && i <= top; i++) { c = HC[1, i]; add("- " mb(HB[1, c]) "，" HI[1, c] " 个：" c (projclass(c) ? " ← 项目里的类" : "")) }
        add(""); unsure("对象统计只有一份，只能看谁占得多，看不出谁在涨；隔几分钟再导一份"); return
    }
    both = (HTOT[a] >= 0 && HTOT[b] >= 0); dlt = both ? HTOT[b] - HTOT[a] : HSUM[b] - HSUM[a]; tot = both ? HTOT[a] : HSUM[a]
    grow = (tot > 0 && dlt / tot >= 0.1)
    x = "### " (grow ? "🟡 " : "") "对象总量" (both ? "" : "（只算列出来的）") "：" mb(tot) " → " mb(tot + dlt) "（按给的顺序：" HF[a] " → " HF[b] "）"
    # 项目里的类：个数一份比一份多，而且多了一半以上。总量看不出来的泄漏靠它
    for (i = 1; i <= HN[b]; i++) { c = HC[b, i]; if (HI[b, c] < HI[a, c] * 1.5 || HI[b, c] - HI[a, c] < 1000 || !((a, c) in HI) || !projclass(c)) continue
        for (z = 2; z <= nh; z++) if (HI[z, c] <= HI[z - 1, c]) break; if (z > nh) pr = pr (pr == "" ? "" : "、") c "（" HI[a, c] " → " HI[b, c] " 个）" }
    if (grow || pr != "") {
        if (nh < 3) unsure("对象在涨，但只有两份分不清是一直在涨还是正常波动；隔几分钟再导一份，最好带 :live")
        else if (grow && !up_() && pr == "") unsure("对象总量有涨有落，看不出一直在涨")
        else if (!live) unsure("对象一份比一份多，但可能只是还没回收；用 jmap -histo:live 导三份，并给脚本加 --live 再判")
        else { sub(/^### (🟡 )?/, "", x); x = "🔴 " x } }
    if (x ~ /^🔴/) problem("### " x); else add(x)
    if (pr != "") add("- 项目里一直在增加的类：" pr)
    for (i = 1; i <= HN[b]; i++) { c = HC[b, i]; if (!((a, c) in HB) && HTOT[a] < 0) continue; GD[++n] = HB[b, c] - HB[a, c]; GN[n] = c }
    for (r = 1; r <= n && r <= top; r++) { best = 0; for (z = 1; z <= n; z++) if (!(z in GDONE) && (!best || GD[z] > GD[best])) best = z
        GDONE[best] = 1; if (GD[best] <= 0) break; c = GN[best]
        add("- 涨 " mb(GD[best]) "，" (HI[a, c] + 0) " → " HI[b, c] " 个：" c (projclass(c) ? " ← 项目里的类" : "")) }
    if (grow) add("  先看「项目里的类」：谁一直攥着它们不放（静态集合、缓存没上限、监听器没注销）。String、byte[]、char[]、HashMap$Node 多半是跟着业务对象一起涨的。\n  没带 :live 导出的，里面混着还没回收的垃圾，涨了不一定是泄漏")
    else add("  总量没有明显增长（不到 10%）")
    if (dlt < 0 && -dlt > tot * 0.1) NOTE[++nn] = "对象总量在降：如果文件顺序给反了，调换过来再跑一次"
    add("")
}

function ooms(   i, k, j, s) {
    T["heap"] = "堆内存不够（Java heap space）"; W["heap"] = "报错的那一行只是最后一根稻草，不一定是占内存的人。导两次对象统计看什么在涨；一次查出太多数据（没分页、导出全表）也会这样"
    T["gc"] = "堆快满了，几乎全部时间都在回收（GC overhead limit exceeded）"; W["gc"] = W["heap"]
    T["meta"] = "类的元空间不够（Metaspace）"; W["meta"] = "和业务对象无关，加 -Xmx 没用。看是不是在反复生成类：动态代理、脚本引擎、每次请求都新建序列化器或类加载器；只是上限设小了就调大 -XX:MaxMetaspaceSize"
    T["ccs"] = "压缩类空间不够（Compressed class space）"; W["ccs"] = "和业务对象无关。先看是不是在反复生成类；只是上限小了，调的是 -XX:CompressedClassSpaceSize，不是 MaxMetaspaceSize"
    T["thread"] = "建不出新线程（unable to create native thread）"; W["thread"] = "不是堆不够。看有没有每次请求都 new Thread 或新建线程池不关；再看系统和容器的线程数上限（ulimit -u、pids limit）。导一份线程快照数一数线程名"
    T["direct"] = "堆外直接内存不够（Direct buffer memory）"; W["direct"] = "看 Netty、NIO、文件读写里的 ByteBuffer 有没有释放；上限由 -XX:MaxDirectMemorySize 决定"
    T["array"] = "一次要的数组太大"; W["array"] = "加内存没用。看报错那一行的长度是怎么算出来的：多半是算错了，或把整个文件、整张表读进一个数组"
    T["native"] = "操作系统不给内存了"; W["native"] = "JVM 用的总内存超过了机器或容器上限：堆 + 元空间 + 线程栈 + 堆外要一起算"
    T["other"] = "内存溢出，但报错里没写是哪一种"; W["other"] = "找同一时间更早的一条 OutOfMemoryError，完整的类型在那里"
    for (i = 1; i <= nok; i++) { k = OK[i]; problem("### 🔴 " T[k] (OC[k] > 1 ? "（日志里出现 " OC[k] " 行，同一次溢出可能打多行）" : "")); if (OM[k] != "" && k != "other") add("- 原文：" OM[k])
        s = ""; for (j = 1; j <= OSN[k] && j <= top; j++) s = s (s == "" ? "" : "、") uselc(OSL[k, j]) "（" OS[k, OSL[k, j]] " 次）"
        if (s != "") add("- 报错时项目代码走到：" s); add("- " W[k]); add(""); if (k == "other") unk++ }
}

END {
    for (k = 1; k <= nd; k++) settle(k)
    sortdumps(); multi = (m >= 2); span = ""
    # 是不是同一个进程的
    if (multi) { for (k = 2; k <= m; k++) { c = 0; for (i = 1; i <= DN[D[1]]; i++) if ((D[k], KEY[D[1], i]) in IDX) c++
            # 常驻线程的地址在一个进程里不会变；没有它们（快照被截过）才看有多少线程对得上
            x = 0; y = 0; for (i = 1; i <= DN[D[1]]; i++) if (NM[D[1], i] ~ /^(VM Thread|Finalizer|Reference Handler|Signal Dispatcher|VM Periodic Task Thread)$/) { if ((D[k], KEY[D[1], i]) in IDX) x++; else y++ }
            if (y > x || (x == 0 && (c * 2 < DN[D[1]] || c * 2 < DN[D[k]]))) { multi = 0; diff = 1 } }
        if (diff) { unsure("这几份线程快照不像同一个进程的（线程对不上，中间重启过，或来自不同机器），只看第一份：" DF[D[1]]); m = 1 }
        else if (DT[D[1]] != "" && DT[D[m]] != "") { gap = secs(DT[D[m]]) - secs(DT[D[1]]) + 86400 * (days(DT[D[m]]) - days(DT[D[1]])); span = "（前后隔 " gap " 秒）"
            if (gap < 2) { unsure("这几份快照前后只隔 " gap " 秒，太近了，「一直」的结论不可靠；隔 5 秒以上再导"); multi = 0; m = 1; span = "" } } }
    for (k = 1; k <= m; k++) { if (!DN[D[k]]) unsure(DF[D[k]] " 里有快照的开头，但一个线程都没读到"); if (!DEND[D[k]]) unsure(DF[D[k]] " 不完整（没有结尾的 JNI global refs 那一行），后面可能还有线程和死锁信息") }
    if (m) { NOPROJ = 1; for (k = 1; k <= m && NOPROJ; k++) for (i = 1; i <= DN[D[k]]; i++) if (proj(D[k], i) != "") { NOPROJ = 0; break }
        x = 0; if (NOPROJ) for (k = 1; k <= m && !x; k++) for (i = 1; i <= DN[D[k]] && !x; i++) if (NM[D[k], i] != "main" && NF_[D[k], i] && !idle(D[k], i) && app(D[k], i) != "") x = 1
        if (x) unsure("快照里没有一行对得上项目文件，--root 可能给错了（或者代码在别的仓库）；下面的位置是原始栈帧") }
    if (multi && DN[D[m]] >= DN[D[1]] * 1.5 && DN[D[m]] >= DN[D[1]] + 30) {
        for (i = 1; i <= DN[D[1]]; i++) GP[poolname(NM[D[1], i])]--; x = ""; for (i = 1; i <= DN[D[m]]; i++) { y = poolname(NM[D[m], i]); if (++GP[y] > GP[x] && y != "") x = y }
        add("### 🟡 线程数在涨：" DN[D[1]] " → " DN[D[m]] (x != "" ? "，涨得最多的是 " x "（多了 " GP[x] " 个）" : "")); add("- 流量突增会这样；一直不回落就是有线程池没设上限，或每次请求都新建线程"); add(""); unsure("线程数涨得很快，再隔几分钟导一份看会不会回落") }
    for (k = 1; k <= m; k++) for (i = 1; i <= DN[D[k]]; i++) if (NM[D[k], i] ~ /^(Read-Poller|Write-Poller|VirtualThread-unparker|Read-Updater|Write-Updater|MasterPoller)/) virt = 1
    if (virt) unsure("服务用了虚拟线程，jstack 不显示它们在干什么；上面的结论可能不全，它们全卡住了这里也看不到。再导一份：jcmd <进程号> Thread.dump_to_file <文件>，直接读里面的调用栈")
    deadlocks(); if (m) { locks(); conns() }
    cpus(); if (m) { if (multi) stuck(); pools() }
    histos(); ooms()
    if (m == 1) unsure("线程快照只有一份能用，只说明「当时」停在哪，说明不了「一直」；隔 5 秒以上再导两份")
    S = "\037"
    for (i = 1; i <= nn; i++) print "N" S NOTE[i]
    for (i = 1; i <= no; i++) print "O" S OUT[i]
    for (i = 1; i <= nus; i++) print "L" S US[i] S LOCM[US[i]] S LOCN[US[i]]
    if (m) for (k = 1; k <= m; k++) print "I" S "线程快照 " DF[D[k]] (DT[D[k]] != "" ? "（" DT[D[k]] "）" : "") "：" DN[D[k]] " 个线程"
    if (nt) print "I" S "线程 CPU"; if (nh) print "I" S "对象统计 " nh " 份"; if (nok) print "I" S "内存溢出报错"
    print "R" S bad + 0 S unk + 0
}
AWK
awk -v live="$LIVE" -v top="$TOP" -f "$TMP/jvm.awk" "$TMP/files" "$TMP/in" > "$TMP/out" || die "解析失败"
# 项目里一个 JVM 源文件都没有时，awk 的 FNR == NR 会把数据当文件表
[ -s "$TMP/files" ] || { printf '%s\n' '/' > "$TMP/files"; awk -v live="$LIVE" -v top="$TOP" -f "$TMP/jvm.awk" "$TMP/files" "$TMP/in" > "$TMP/out" || die "解析失败"; }

IFS=$'\037' read -r _ bad unk < <(grep '^R' "$TMP/out")
case "${bad:-x}${unk:-x}" in *[!0-9]*) die "分析没跑完，结论不可用" ;; esac   # 读不出结论时绝不能落到「没问题」
echo "## JVM 快照分析"
echo ""
grep '^I' "$TMP/out" | cut -c3- | sed 's/^/- /'
if [ -s "$TMP/warn" ] || grep -q '^N' "$TMP/out"; then
    echo ""
    echo "⚠️ 先看这几条："
    sed 's/^/- /' "$TMP/warn"
    grep '^N' "$TMP/out" | cut -c3- | sed 's/^/- /'
fi
echo ""
grep '^O' "$TMP/out" | cut -c3-

content() { if [ -n "$REV" ]; then g show "${SHA}:./$1" 2>/dev/null; else cat -- "$ROOT/$1" 2>/dev/null; fi; }
if grep -q '^L' "$TMP/out"; then
    if [ -n "$REV" ]; then echo "### 上面提到的代码（对照 ${REV}）"
    elif [ "$CURRENT" = 1 ]; then echo "### 上面提到的代码"
    else echo "### 上面提到的代码（⚠️ 行号没核实：按当前工作区找的，线上可能是别的版本；知道版本就加 --rev）"; fi
    while IFS=$'\037' read -r _ loc meth many; do
        file="${loc%:*}"; ln="${loc##*:}"
        content "$file" > "$TMP/src"
        text="$(sed -n "${ln}p" "$TMP/src" | tr -d '\r' | sed 's/^[[:space:]]*//' | head -c 200 | tr '`' "'")"
        # 匿名函数、构造函数、Kotlin 协程的方法名源码里没有，不比
        case "$meth" in lambda\$*) meth="${meth#lambda\$}"; meth="${meth%%\$*}" ;; esac
        case "$meth" in *[!A-Za-z0-9_]*|new|null|static|invoke|invokeSuspend|apply|'') meth="" ;; esac
        note=""
        if [ -z "$text" ]; then note="  ⚠️ 这一行是空的或不存在，行号对不上这个版本"
        elif [ -n "$meth" ] && ! head -n "$ln" "$TMP/src" | grep -w -- "$meth" >/dev/null; then note="  ⚠️ 这一行之前没出现过 ${meth}，行号对不上这个版本"; fi
        [ -n "$many" ] && note="${note}  ⚠️ 项目里有 ${many} 个同包同名的文件，这里列的是第一个"
        # shellcheck disable=SC2016  # 反引号是 Markdown 的代码标记
        printf -- '- %s `%s`%s\n' "$loc" "$text" "$note"
    done < <(grep '^L' "$TMP/out")
    echo ""
fi

if [ "${bad:-0}" -gt 0 ]; then exit 1; fi
if [ "${unk:-0}" -gt 0 ] || [ -s "$TMP/warn" ] || [ "$n" -eq 0 ]; then echo "无法判定：信息不够，不等于没问题。怎么导出见 --how"; exit 3; fi
echo "没看到死锁、长时间占着的锁、借不到的连接、停在同一处的线程或明显的 CPU / 内存异常。"
echo "只说明导出的这几秒里没有；问题是偶发的，要在它发生的当下再导。"
