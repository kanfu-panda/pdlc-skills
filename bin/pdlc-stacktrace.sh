#!/usr/bin/env bash
# pdlc-stacktrace.sh —— 从线上日志或粘贴的报错堆栈定位到本项目的代码行（只读，不改任何文件、不联网）
#
# 用法：bash pdlc-stacktrace.sh [--rev <标签|提交> | --current] [--root <项目目录>] [--top N] <日志文件>...（- 表示标准输入）
#
#   认这些堆栈：Java / Kotlin / Scala（含 Caused by、Suppressed、logback 根因在前的 Wrapped by、带 jar 包名的格式）、
#   Python Traceback（含异常链）、Go panic 与 debug.Stack、Rust panic（有没有 backtrace 都行）、Node.js。
#   日志可以带容器前缀（docker json-file、docker compose、Kubernetes CRI），也可以是一行一条的 JSON（堆栈在字符串字段里）。
#
#   同一处的同一种异常合并成一条，按次数排序，每条给出：异常链、根因消息、项目里最先该看的那一行、
#   经过的项目代码、那一行最后是哪次提交改的（最后改动 ≠ 引入问题，只是线索）
#   --rev <标签|提交>  按线上那个版本对照行号；不给就按当前工作区，并注明「行号没核实」
#   --current          堆栈就是当前工作区的代码跑出来的（本地复现），行号可信
#   --root <目录>      项目目录，默认当前目录
#   --top N            只列次数最多的前 N 种（默认 10）
#
# 消息原文可能带用户数据，写进文档前先脱敏。
#
# 退出码：0 列出的每一种都定位到了代码行 · 2 参数错误、文件或版本读不了
#         3 没认出堆栈，或至少有一种没定位准（不在本项目、同名文件不止一个、行号和这个版本对不上、
#           没给版本所以行号没核实、没有栈帧、堆栈不完整）
# 兼容 macOS 自带的 bash 3.2 与 BSD awk（只用 POSIX awk）。
set -u
export LC_ALL=C

REV=""
CURRENT=0
ROOT="."
TOP=10
FILES=()

usage() { sed -n '3,25p' "$0" | sed 's/^# \{0,1\}//' >&2; }
die() { echo "pdlc-stacktrace: $1" >&2; exit 2; }

while [ $# -gt 0 ]; do
    case "$1" in
        --rev) [ $# -ge 2 ] && [ -n "$2" ] || die "--rev 需要一个标签或提交"; REV="$2"; shift 2 ;;
        --current) CURRENT=1; shift ;;
        --root) [ $# -ge 2 ] || die "--root 需要一个目录"; ROOT="$2"; shift 2 ;;
        --top) [ $# -ge 2 ] || die "--top 需要一个正整数"; TOP="$2"; shift 2 ;;
        -h|--help) usage; exit 0 ;;
        --) shift; while [ $# -gt 0 ]; do FILES+=("$1"); shift; done ;;
        -) FILES+=("-"); shift ;;
        -*) usage; die "未知参数：$1" ;;
        *) FILES+=("$1"); shift ;;
    esac
done
[ -n "$REV" ] && [ "$CURRENT" = 1 ] && die "--rev 和 --current 只能给一个"
case "$TOP" in ''|*[!0-9]*|0) die "--top 需要一个正整数，收到「${TOP}」" ;; esac
[ "${#FILES[@]}" -gt 0 ] || { usage; die "没有给日志文件"; }
[ -d "$ROOT" ] || die "项目目录不存在：$ROOT"

TMP="$(mktemp -d "${TMPDIR:-/tmp}/pdlc-stacktrace.XXXXXX")" || die "无法创建临时目录"
trap 'rm -rf "$TMP"' EXIT

: > "$TMP/in"
SRC_RE='[A-Za-z0-9_.-]+ +[|] |[[]pod/[^]]*[]] '
for f in "${FILES[@]}"; do
    if [ "$f" = "-" ]; then cat > "$TMP/one" || die "读不了标准输入"
    else
        [ -f "$f" ] && [ -r "$f" ] || die "读不了文件：$f"
        case "$f" in *.gz) gzip -dc -- "$f" > "$TMP/one" 2>/dev/null || die "解压失败：$f" ;; *) cat -- "$f" > "$TMP/one" || die "读不了文件：$f" ;; esac
    fi
    # docker compose、kubectl --prefix 把几个容器的输出交错在一起：按来源拆开再读，否则一个容器的栈帧会接到另一个的异常头上。
    # 只在栈帧行自己也带来源前缀时才拆：「INFO | 消息」这种应用自己写的格式，栈帧行没有前缀，拆了反而断开
    if grep -Eq "^(${SRC_RE})([[:space:]]+(at [^ ]|File \"|[^ ]+\\.go:[0-9])|thread ')" "$TMP/one"; then
        awk -v re="^(${SRC_RE})" '{ k = match($0, re) ? substr($0, 1, RLENGTH) : ""; if (!(k in N)) O[++m] = k; L[k, ++N[k]] = $0 }
            END { for (i = 1; i <= m; i++) { for (j = 1; j <= N[O[i]]; j++) print L[O[i], j]; print "" } }' "$TMP/one" >> "$TMP/in"
    else cat "$TMP/one" >> "$TMP/in"; fi
    # 两份日志的首尾不能连成一条
    printf '\n' >> "$TMP/in"
done

g() { git -C "$ROOT" -c core.quotepath=false "$@"; }
IS_GIT=0
if g rev-parse --is-inside-work-tree >/dev/null 2>&1; then IS_GIT=1; fi
SHA=""
if [ -n "$REV" ]; then
    [ "$IS_GIT" = 1 ] || die "--rev 只能在 git 仓库里用"
    SHA="$(g rev-parse --verify --quiet "${REV}^{commit}" 2>/dev/null)" || die "找不到版本「${REV}」（标签没拉下来的话先 git fetch --tags）"
    g ls-tree -r --name-only "$SHA" > "$TMP/files" || die "读不了版本「${REV}」的文件列表"
elif [ "$IS_GIT" = 1 ]; then
    g ls-files -co --exclude-standard > "$TMP/files" || die "读不了仓库文件列表"
else
    (cd "$ROOT" && find . -type d \( -name node_modules -o -name .venv -o -name venv -o -name target -o -name .git \) -prune -o -type f -print) \
        | sed 's|^\./||' > "$TMP/files"
fi

# 时间前缀连栈帧行都带着，才是容器工具加的；只有普通日志行带的是应用自己写的，不能剥
# TSP=2 是带时区时间的 syslog（时间 主机 程序:）
TSP=0
if grep -Eq '^[0-9]{4}-[0-9]{2}-[0-9]{2}T[^ ]+ [^ ]+ [^ ]+: ?[[:space:]]+(at [^ ]|File ")' "$TMP/in"; then TSP=2; fi
if grep -Eq '^[0-9]{4}-[0-9]{2}-[0-9]{2}T[^ ]+ [[:space:]]+(at [^ ]|File ")' "$TMP/in"; then TSP=1; fi

ROOT_A="$(cd "$ROOT" && pwd)" ROOT_P="$(cd "$ROOT" && pwd -P)" awk -v top="$TOP" -v tsp="$TSP" '
function trim(s) { sub(/^[ \t]+/, "", s); sub(/[ \t\r]+$/, "", s); return s }
# 按字节数算长度的 awk（LC_ALL=C）截断时别切断一个汉字
function cut(s, n,    c) {
    gsub(/[\001-\037\177]+/, " ", s); gsub(/  +/, " ", s); s = trim(s)
    if (length(s) <= n) return s
    s = substr(s, 1, n)
    if (bytemode) {
        while (s != "") { c = substr(s, length(s), 1); if (!(c in CONT)) break; s = substr(s, 1, length(s) - 1) }
        c = substr(s, length(s), 1); if (c in LEAD) s = substr(s, 1, length(s) - 1)
    }
    return s "…"
}
function base(p) { sub(/^.*\//, "", p); return p }

# ---- 项目文件：按文件名建索引 ----
function addfile(p,    b) {
    if (p ~ /(^|\/)(node_modules|site-packages|\.venv|venv|third_party)\//) return
    if (p ~ /(^|\/)vendor\// && p !~ /\.(java|kt|scala)$/) return      # vendor 在 JVM 项目里可能是包名
    b = base(p); NB[b]++; BF[b, NB[b]] = p; ISF[p] = 1
}
# 从尾部数有几段路径相同
function common(a, b,    x, y, n, m, k) {
    n = split(a, x, "/"); m = split(b, y, "/"); k = 0
    while (k < n && k < m && x[n - k] == y[m - k]) k++
    CN = n; CM = m
    return k
}
function under(root, p,    f) {
    if (root == "" || substr(p, 1, length(root) + 1) != root "/") return ""
    f = substr(p, length(root) + 2)
    return (f in ISF) ? f : ""
}
# file:// 路径里的中文、空格是 %E4%B8%AD 这种写法
function urldec(s,    o, i, h) {
    o = ""
    while ((i = index(s, "%")) > 0) {
        h = toupper(substr(s, i + 1, 2))
        if (h in HEX) { o = o substr(s, 1, i - 1) HEX[h]; s = substr(s, i + 3) }
        else { o = o substr(s, 1, i); s = substr(s, i + 1) }
    }
    return o s
}
# 像不像 Python 的异常行：内置异常只打类名（首字母大写），别的都带模块名（有点号）
function pyexc(t,    h) {
    if (!match(t, /^[^ \t:"\047()\[\]{},=\/]+(: |:?$)/)) return 0
    h = substr(t, 1, RLENGTH); sub(/: ?$/, "", h)
    return h ~ /^[A-Z]/ || (h ~ /^[^0-9]/ && h ~ /[^.]\.[^.]/)
}
# 链里的原因异常没有自己的 Traceback（raise … from SomeError("…")）：只有一行，就在「The above exception …」前面
function pycause(    t) {
    t = pne
    if ((open && lang == "python" && t == pyex) || !pyexc(t) || t !~ /^[^ :]*(Error|Exception|Exit|Interrupt|Timeout|Refused)(:|$)/) return 0
    ph = ""; start("python"); seg(t, "", "top"); pydone = 1; pyex = t; pyind = 0
    if (match(t, /^[^ :]*: /)) { ST[1] = substr(t, 1, RLENGTH - 2); SM[1] = substr(t, RLENGTH + 1) }
    return 1
}
function islib(p, fn,    h) {
    if (p ~ /(^|\/)[^\/]+@[^\/]+\//) return 1                              # Go -trimpath 与 pnpm：模块名@版本
    if (p ~ /^\/usr\/(local\/)?(lib|share)\//) return 1
    if (p ~ /(^|\/)(site-packages|dist-packages|node_modules|\.cargo\/registry|\.cargo\/git|pkg\/mod|vendor|\.rustup)\//) return 1
    if (p ~ /\/lib(64)?\/python[0-9.]*\// || p ~ /^\/rustc\// || p ~ /^(node|internal|webpack\/runtime):/ || p ~ /^</) return 1
    if (p ~ /\/library\/(std|core|alloc)\/src\//) return 1
    if (p ~ /\.go$/) {
        h = fn; sub(/[.\/(].*$/, "", h)
        if (h in GOSTD && fn !~ /^main\./) return 1
        if (match(p, /\/(go|libexec|go[0-9.-]+)\/src\//)) { h = substr(p, RSTART + RLENGTH); sub(/\/.*$/, "", h); if (h in GOSTD) return 1 }
    }
    return 0
}
# 结果放进 RES 和 RF：
#   strong 整条路径对得上 / part 对上尾部几段且仓库里没有第二个同名的 / root 仓库根目录的文件，线上目录也很浅（/app/main.go）
#   weak 只有文件名像，或堆栈里是构建产物 / ambig 同名不止一个 / none 不是项目代码
# part 与 root 还要文件里有堆栈说的函数名才算数（见后面的 shell 部分）
function resolve(lg, p, fn,    k, b, i, c, best, nbest, full, want, cand, cs) {
    k = lg SUBSEP p SUBSEP (p ~ /\.go$/ ? fn : "")
    if (k in RSC) { RES = RSC[k]; RF = RFC[k]; return }
    RES = "none"; RF = ""
    b = base(p)
    # 本机跑出来的堆栈带着绝对路径：就在 --root 下面、文件也在，不用猜
    if ((c = under(ENVIRON["ROOT_A"], p)) != "" || (c = under(ENVIRON["ROOT_P"], p)) != "") { RES = "strong"; RF = c }
    else if ((b in NB) && (lg == "java" || !islib(p, fn))) {
        if (lg == "java") {
            cand = 0
            for (i = 1; i <= NB[b]; i++) { c = common(p, BF[b, i]); if (c == CN) { cand++; RF = (RF == "" ? BF[b, i] : RF "、" BF[b, i]) } }
            if (cand == 1) RES = "strong"
            else if (cand > 1) RES = "ambig"
            # Kotlin / Scala 的目录可以省掉公共包名，文件不一定在包路径下：唯一同名且末段目录与包名对得上才算线索
            else if (b !~ /\.java$/ && NB[b] == 1 && (common(p, BF[b, 1]) >= 2 || BF[b, 1] ~ /(^|\/)src\/(main\/)?(kotlin|scala)\/[^\/]*$/)) { RES = "part"; RF = BF[b, 1] }
        } else {
            best = 0; nbest = 0
            for (i = 1; i <= NB[b]; i++) {
                c = common(p, BF[b, i]); full = (c == CN || c == CM)
                if (c > best) { best = c; nbest = 1; RF = BF[b, i]; want = full }
                else if (c == best) { nbest++; RF = RF "、" BF[b, i] }
            }
            if (nbest > 1) RES = "ambig"
            # 只有一段（文件名）相同、而堆栈里带着目录：可能是别处的同名文件
            else if (lg == "node" && p ~ /(^|\/)(dist|build|out|\.next|\.output)\// && RF !~ /(^|\/)(dist|build|out|\.next|\.output)\//) RES = "weak"
            else if (want && (best > 1 || p !~ /\//)) RES = "strong"
            else if (best > 1 && NB[b] == 1) RES = "part"
            else RES = (RF !~ /\// && p ~ /^(\/usr\/src\/app|\/[^\/]+(\/[^\/]+)?)\/[^\/]+$/) ? "root" : "weak"
        }
    }
    RSC[k] = RES; RFC[k] = RF
}

# ---- 当前这条堆栈 ----
function reset() { open = 0; lang = ""; ns = 0; nf = 0; chain = 0; pydone = 0; goskip = 0; supind = -1; wrapped = 0; pyroot = 1 }
function seg(ty, msg, kind) {
    ns++; ST[ns] = ty; SM[ns] = msg; SK[ns] = kind; SN[ns] = 0
}
function start(lg) { if (open) finish(); reset(); open = 1; lang = lg; tts = ts }
function frame(p, ln, fn) { nf++; FP[nf] = p; FL[nf] = ln; FN[nf] = fn; FSEG[nf] = ns; FT[nf] = ""; SN[ns]++ }

# 从根因往外找第一个项目里的帧；onlysure 为 1 时只要路径对得上的（用来给「往外一层能确定的」）
function pick(onlysure,    n, i, j, s, from, to, step) {
    for (n = 1; n <= no; n++) {
        s = ORD[n]
        if (lang == "python") { from = nf; to = 0; step = -1 } else { from = 1; to = nf + 1; step = 1 }
        for (i = from; i != to; i += step) {
            if (FSEG[i] != s) continue
            resolve(lang, FP[i], FN[i])
            if (RES != "none" && (!onlysure || RES == "strong")) return i
        }
    }
    return 0
}
function finish(    alt, i, root, s, k, st, at, path, np, ch, raw, from, to, step, key) {
    if (!open) return
    open = 0
    if (ns == 0) return
    for (i = 1; i <= ns; i++) if (ST[i] == "") { ST[i] = "（异常类型缺失）"; if (i == ns) orphan++ }
    # 根因：Java / Node 是最后一个 Caused by（根因在前的格式是第一个）；Python 的 raise … from 链是最早的那个，
    # 「处理异常时又抛了另一个」是后抛的那个（前一个往往是预料之中、正在处理的）
    no = 0
    if (lang == "python") { for (s = pyroot; s <= ns; s++) ORD[++no] = s; for (s = pyroot - 1; s >= 1; s--) ORD[++no] = s }
    else if (wrapped) { for (s = 1; s <= ns; s++) if (SK[s] != "sup") ORD[++no] = s }
    else { for (s = ns; s >= 1; s--) if (SK[s] != "sup") ORD[++no] = s }
    if (no == 0) return
    root = ORD[1]
    ch = ""
    for (i = no; i >= 1; i--) ch = ch (ch == "" ? "" : " → ") ST[ORD[i]]
    at = pick(0); alt = ""
    if (at) {
        resolve(lang, FP[at], FN[at]); st = RES
        if (st != "strong" && (i = pick(1)) && i != at) { resolve(lang, FP[i], FN[i]); alt = RF ":" FL[i] }
        # Rust 的「panicked at」没有函数名，从 backtrace 里同一行的帧补上
        if (FN[at] == "") for (i = 1; i <= nf; i++) if (FN[i] != "" && FL[i] == FL[at] && FP[i] == FP[at]) { FN[at] = FN[i]; break }
    } else st = (nf == 0 ? "noframe" : "none")
    total++
    raw = ""
    if (at) { resolve(lang, FP[at], FN[at]); k = RF ":" FL[at] }
    else {
        for (i = 1; i <= nf; i++) if (FSEG[i] == root) { raw = FP[i] ":" FL[i]; if (lang != "python") break }
        k = ""; for (i = 1; i <= nf; i++) if (FP[i] !~ /^</) k = k "|" FP[i] ":" FL[i]
    }
    key = lang SUBSEP ST[root] SUBSEP st SUBSEP k
    if (!(key in GI)) {
        GI[key] = ++ng; GC[ng] = 0; G0[ng] = tts
        GL[ng] = lang; GT[ng] = ST[root]; GM[ng] = cut(SM[root], 300); GH[ng] = (no > 1 ? ch : "")
        GS[ng] = st; GF[ng] = (at ? RF : ""); GN[ng] = (at ? FL[at] : ""); GU[ng] = (at ? FN[at] : ""); GX[ng] = (at ? FT[at] : "")
        GR[ng] = raw; GA[ng] = alt
        path = ""; np = 0; delete SEEN
        for (i = 1; i <= no && np < 8; i++) {
            if (lang == "python") { from = nf; to = 0; step = -1 } else { from = 1; to = nf + 1; step = 1 }
            for (s = from; s != to && np < 8; s += step) {
                if (FSEG[s] != ORD[i]) continue
                resolve(lang, FP[s], FN[s])
                if (RES != "none" && RES != "ambig" && !((RF ":" FL[s]) in SEEN)) { SEEN[RF ":" FL[s]] = 1; np++; path = path (path == "" ? "" : " ← ") RF ":" FL[s] }
            }
        }
        GP[ng] = (np > 1 ? path : "")
    }
    i = GI[key]; GC[i]++
    if (tts != "") { if (G0[i] == "" || tts < G0[i]) G0[i] = tts; if (tts > G1[i]) G1[i] = tts }
}

# 「异常类型: 消息」——类型进 HT，消息进 HM；at_start 为 0 时允许前面还有别的文字
function header(s, at_start,    p) {
    sub(/^Exception in thread "[^"]*" /, "", s)
    if (at_start) {
        if (!match(s, /^([A-Za-z_$][A-Za-z0-9_$]*\.)+[A-Z][A-Za-z0-9_$]*(:|$)/)) return 0
    } else {
        if (!match(s, /([a-z_][A-Za-z0-9_$]*\.)+[A-Z][A-Za-z0-9_$]*(Exception|Error|Throwable)/)) return 0
    }
    HT = substr(s, RSTART, RLENGTH); sub(/:$/, "", HT)
    HM = substr(s, RSTART + RLENGTH); sub(/^:/, "", HM); HM = trim(HM)
    return 1
}
function jsheader(s) {
    sub(/^(Uncaught |\[cause\]: )/, "", s)
    if (!match(s, /^[A-Za-z_$][A-Za-z0-9_$.]*(Error|Exception)?( \[[A-Z0-9_]+\])?(:|$)/)) return 0
    HT = substr(s, 1, RLENGTH); sub(/:$/, "", HT)
    if (HT !~ /(Error|Exception)( \[[A-Z0-9_]+\])?$/) return 0
    HM = trim(substr(s, RLENGTH + 1)); return 1
}
function droppend() {
    # 只有异常头、后面没有栈帧的 Java 异常（JVM 对高频异常省略堆栈时就是这样）
    if (ph != "" && ph ~ /(Exception|Error|Throwable)$/ && ph ~ /\./) { start("java"); tts = pts; seg(ph, pm, "top"); finish() }
    ph = ""
}
function takepend(lg, prev) {
    start(lg)
    if (lg == "go" || lg == "rust") ph = ""
    if (ph != "") { tts = pts; seg(ph, pm, "top"); ph = ""; return }
    if (lg == "java" && header(prev, 0)) { seg(HT, HM, "top"); return }
    if (lg == "node" && (jsheader(prev) || (match(prev, /[A-Za-z]*Error: /) && jsheader(substr(prev, RSTART))))) { seg(HT, HM, "top"); return }
    if (lg == "go" || lg == "rust") { seg("error", trim(prev), "top"); return }
    seg("（异常头缺失）", "", "top"); orphan++
}

# ---- 一行 ----
function line(s,    t, ind, p, ln, fn, isent, u, pre) {
    pre = length(s)
    if (index(s, "\033")) gsub(/\033\[[0-9;]*[A-Za-z]/, "", s)
    sub(/\r$/, "", s)
    if (s ~ /^[0-9][0-9][0-9][0-9]-[0-9][0-9]-[0-9][0-9]T[^ ]* (stdout|stderr) [FP] /) {
        ts = substr(s, 1, 10) " " substr(s, 12, 8); t = s; sub(/^[^ ]* /, "", t); u = substr(t, 1, 6); p = substr(t, 8, 1); s = substr(t, 10)
        if (p == "P") { CRI[u] = CRI[u] s; return }       # 超过 16 KB 的行被切成几段（P），拼回一整行
        s = CRI[u] s; CRI[u] = ""; pre = length(s) + 1
    }
    if (s ~ /^[A-Za-z0-9_.-]+ +\| /) sub(/^[A-Za-z0-9_.-]+ +\| /, "", s)
    sub(/^\[pod\/[^]]*\] /, "", s)                # kubectl logs --prefix
    # docker logs -t / kubectl --timestamps：每行（包括栈帧）前面都有时间
    if (tsp && s ~ /^[0-9][0-9][0-9][0-9]-[0-9][0-9]-[0-9][0-9]T[^ ]* /) { ts = substr(s, 1, 10) " " substr(s, 12, 8); sub(/^[^ ]* /, "", s); if (tsp == 2) sub(/^[^ ]+ [^ ]+: /, "", s) }
    # syslog / journalctl；rsyslog 会把制表符写成 #011
    if (match(s, /^[A-Z][a-z][a-z] [ 0-9][0-9] [0-9][0-9]:[0-9][0-9]:[0-9][0-9] [^ ]+ [^ ]+: /)) { ts = substr(s, 1, 15); s = substr(s, RLENGTH + 1); gsub(/#011/, "\t", s) }
    # 剥掉前缀后是一行 JSON：按 JSON 日志读（kubectl --timestamps 的时间也算前缀）
    if (s ~ /\}[ \t]*$/ && index(s, "\":")) {
        t = s; if (t ~ /^[0-9][0-9][0-9][0-9]-[0-9][0-9]-[0-9][0-9]T[^ ]* +\{/) sub(/^[^ ]* +/, "", t)
        if (t ~ /^[ \t]*\{/ && length(t) < pre) { json(t); return }
    }
    pne = lne; if (s != "") lne = s
    isent = 0
    if (match(s, /[0-9][0-9][0-9][0-9][-\/][0-9][0-9][-\/][0-9][0-9][T ][0-9][0-9]:[0-9][0-9]:[0-9][0-9]/) && RSTART <= 40 && s !~ /^[ \t]/) {
        isent = 1; ts = substr(s, RSTART, 10) " " substr(s, RSTART + 11, 8); gsub(/\//, "-", ts)
    } else if (s ~ /^\[?[0-9][0-9]:[0-9][0-9]:[0-9][0-9]/ || s ~ /^\[?(TRACE|DEBUG|INFO|WARN|WARNING|ERROR|FATAL|SEVERE)[] :]/) isent = 1
    if (isent) { droppend(); if (open) finish() }

    # ---- Java / Node 的 at 帧 ----
    if (index(s, "at ") && s ~ /^[ \t]*at [^ \t]/) {
        t = s; sub(/^[ \t]*at /, "", t); sub(/[ \t]*\{?[ \t]*$/, "", t)
        if (match(t, /^[^ ()]+\([^()]*\)/) && t !~ /:[0-9]+:[0-9]+\)/ && t !~ /:[0-9]+:[0-9]+$/ && t !~ /^[^(]*\((node|file|\/)/) {
            u = substr(t, 1, RLENGTH)               # 先取出来：takepend 里的 match 会改 RLENGTH
            if (!open || lang != "java") takepend("java", prevl)
            fn = u; sub(/\(.*$/, "", fn); p = u; sub(/^[^(]*\(/, "", p); sub(/\)$/, "", p)
            sub(/^.*\//, "", fn)
            ln = ""; if (match(p, /:[0-9]+$/)) { ln = substr(p, RSTART + 1); p = substr(p, 1, RSTART - 1) }
            u = fn; sub(/\.[^.]*$/, "", u)           # 去掉方法名，剩类的全限定名
            if (p ~ /^(Native Method|Unknown Source|<generated>|SourceFile)$/ || p !~ /\./ || ln == "") p = "<" p ">"
            else if (u ~ /\./) { sub(/\.[^.]*$/, "", u); gsub(/\./, "/", u); p = u "/" p }
            frame(p, ln, fn); prevl = s; return
        }
        if (match(t, /:[0-9]+:[0-9]+\)?$/)) {
            p = t; fn = ""
            # 函数名和路径以第一个「 (」分开：路径里也可能有括号（Next.js 的 src/(auth)/page.js）
            if (p ~ /\)$/ && p !~ /\(eval at / && (u = index(p, " (")) > 0) { fn = substr(p, 1, u - 1); p = substr(p, u + 2); sub(/\)$/, "", p) }
            else if (p ~ /\)$/) { fn = p; sub(/ ?\([^(]*$/, "", fn); sub(/^.*\(/, "", p); sub(/\)$/, "", p) }
            sub(/^async /, "", p); if (sub(/^file:\/\//, "", p)) p = urldec(p)
 gsub(/\\/, "/", p); sub(/^[A-Za-z]:\//, "/", p)
            ln = p; sub(/:[0-9]+$/, "", ln); sub(/^.*:/, "", ln); sub(/:[0-9]+:[0-9]+$/, "", p); sub(/\?.*$/, "", p); sub(/^\.\//, "", p)
            if (p ~ /\.rs$/) {
                if (!open || lang != "rust") takepend("rust", prev2)
                fn = prevl; sub(/^[ \t]*[0-9]+: /, "", fn)
                frame(p, ln, trim(fn)); prevl = s; return
            }
            if (!open || lang != "node") takepend("node", prevl)
            frame(p, ln, trim(fn)); prevl = s; return
        }
        if (t ~ /^(native|<anonymous>|async |new |Array\.|Promise|JSON\.)/ && open && lang == "node") { prevl = s; return }
    }

    # ---- Java 的分段与省略 ----
    if (open && lang == "java") {
        if (s ~ /^[ \t]*\.\.\. [0-9]+ (more|common frames omitted)/) { prevl = s; return }
        if (match(s, /^[ \t]*(Caused by|Suppressed|Wrapped by): /)) {
            t = substr(s, RSTART + RLENGTH); p = substr(s, 1, RLENGTH); ind = match(p, /[^ \t]/) - 1
            if (!header(t, 1)) { HT = t; sub(/: .*$/, "", HT); HM = t; if (!sub(/^[^:]*: /, "", HM)) HM = "" }
            if (supind >= 0 && ind < supind) supind = -1
            if (p ~ /Suppressed/ && supind < 0) supind = ind
            if (p ~ /Wrapped by/ && supind < 0) wrapped = 1
            seg(HT, HM, supind >= 0 ? "sup" : "cause"); prevl = s; return
        }
        if (SN[ns] == 0) { if (SM[ns] == "") SM[ns] = trim(s); prevl = s; return }   # 消息有多行，栈帧还没开始
        finish()
    }
    # ---- Node 的属性与 [cause] ----
    if (open && lang == "node") {
        if (match(s, /^[ \t]+\[cause\]: /)) {
            t = trim(s); if (!jsheader(t)) { HT = "Error"; HM = t; sub(/^\[cause\]: /, "", HM) }
            seg(HT, HM, "cause"); prevl = s; return
        }
        if (SN[ns] == 0 && s != "") { prevl = s; return }
        if (s ~ /^[ \t]/ || s ~ /^\}/) { prevl = s; return }
        finish()
    }

    # ---- Python ----
    if (index(s, "Traceback (most recent call last):")) {
        droppend()
        if (!(open && lang == "python" && chain)) start("python")
        chain = 0; pydone = 0
        t = s; sub(/(Exception Group )?Traceback \(most.*$/, "", t); pyind = (t ~ /^[ \t|+-]*$/ ? length(t) : 0)
        seg("", "", "top"); prevl = s; return
    }
    if (open && lang == "python") {
        t = s; if (pyind > 0 && length(t) >= pyind) t = substr(t, pyind + 1)
        if (!pydone) {
            if (match(t, /^ +File "[^"]*", line [0-9]+/)) {
                u = substr(t, 1, RLENGTH); ln = u; sub(/^.*, line /, "", ln); p = u; sub(/^ +File "/, "", p); sub(/", line [0-9]+$/, "", p)
                fn = substr(t, RLENGTH + 1); if (!sub(/^, in /, "", fn)) fn = ""
                gsub(/\\/, "/", p); sub(/^[A-Za-z]:\//, "/", p); sub(/^\.\//, "", p)
                frame(p, ln, fn); pysrc = 1; prevl = s; return
            }
            if (t ~ /^ / || t == "") { if (pysrc && t != "") { FT[nf] = trim(t); pysrc = 0 } ; prevl = s; return }
            # 异常行被截掉、后面紧跟 Java 异常或别的日志：别把它当成自己的
            if (t ~ /^(java|javax|jakarta|kotlin|scala)\./ || !pyexc(t)) { finish(); line(s); return }
            ST[ns] = t; SM[ns] = ""
            if (match(t, /^[A-Za-z_][A-Za-z0-9_.]*: /)) { ST[ns] = substr(t, 1, RLENGTH - 2); SM[ns] = substr(t, RLENGTH + 1) }
            pydone = 1; pyex = t; prevl = s; return
        }
        if (t ~ /^The above exception was the direct cause of/) { pycause(); chain = 1; prevl = s; return }
        if (t ~ /^During handling of the above exception, another/) { chain = 1; pyroot = ns + 1; prevl = s; return }
        if (t != "") pyrest++
    }

    if (s ~ /^The above exception was the direct cause of/ && pycause()) { chain = 1; prevl = s; return }

    # ---- Rust ----
    if (index(s, "panicked at ") && match(s, /^thread \047.*\047 (\([0-9]+\) )?panicked at /)) {
        droppend(); start("rust"); t = substr(s, RSTART + RLENGTH)
        if (match(t, /^[^\047].*\.rs:[0-9]+:[0-9]+:?$/)) { sub(/:$/, "", t); u = t; rustmsg = 1; seg("panic", "", "top") }
        else {
            u = t; sub(/^.*, /, "", u); sub(/, [^,]*$/, "", t); gsub(/^\047|\047$/, "", t); rustmsg = 0; seg("panic", t, "top")
        }
        if (match(u, /:[0-9]+:[0-9]+$/)) { p = substr(u, 1, RSTART - 1); ln = substr(u, RSTART + 1); sub(/:.*$/, "", ln); gsub(/\\/, "/", p); sub(/^\.\//, "", p); frame(p, ln, "") }
        prevl = s; return
    }
    if (open && lang == "rust") {
        if (rustmsg) { SM[1] = trim(s); rustmsg = 0 }
        prev2 = prevl; prevl = s; return
    }

    # ---- Go ----
    if (match(s, /^[ \t]?(panic|fatal error): /) || match(s, /http: panic serving [^ ]+: /)) {
        t = substr(s, RSTART + RLENGTH)
        if (!(open && lang == "go" && SN[ns] == 0)) { droppend(); start("go"); seg(s ~ /fatal error: / ? "fatal error" : "panic", t, "top"); goskip = 0 }
        prevl = s; return
    }
    if (s ~ /^goroutine [0-9]+ .*\[.*\]:$/) {
        # 同一次 panic 打出的各个 goroutine 之间隔着空行；紧跟在一行文字后面的是又一次 debug.Stack()
        if (open && lang == "go" && (SN[ns] == 0 || prevl == "")) { if (SN[ns] > 0) goskip = 1 }
        else {
            if (open) finish()
            droppend(); start("go"); t = prevl; sub(/^[0-9\/-]+ [0-9:.]+ /, "", t); sub(/^recovered: /, "", t); seg("panic", trim(t), "top") }
        prevl = s; return
    }
    if (index(s, ".go:") && match(s, /^[ \t]+[^ \t].*\.go:[0-9]+( \+0x[0-9a-f]+)?$/)) {
        t = trim(s); sub(/ \+0x[0-9a-f]+$/, "", t); ln = t; sub(/^.*:/, "", ln); p = t; sub(/:[0-9]+$/, "", p); gsub(/\\/, "/", p); sub(/^[A-Za-z]:\//, "/", p)
        if (!open || lang != "go") takepend("go", prev2)
        fn = prevl
        # 连着两次 debug.Stack() 之间也可能是空行：开头这一帧就是它自己，说明是新的一条
        if (goskip && fn ~ /^runtime\/debug\.Stack\(/ && prev2 ~ /^goroutine /) { start("go"); seg("panic", "", "top") }
        if (!goskip && fn !~ /^created by /) {
            # panic 之前的帧是 recover 处理函数自己的，真正出错的在它下面
            if (fn ~ /^panic\(/) { nf = 0; SN[ns] = 0 }
            else { sub(/\([^()]*\)$/, "", fn); sub(/\(\{?0x.*$/, "", fn); frame(p, ln, trim(fn)) }
        }
        prev2 = prevl; prevl = s; return
    }
    # gin Recovery：「文件:行 (0x…)」顶格，函数名和源码在下一行
    if (index(s, ".go:") && match(s, /^[^ \t].*\.go:[0-9]+ \(0x[0-9a-f]+\)$/)) {
        t = s; sub(/ \(0x[0-9a-f]+\)$/, "", t); ln = t; sub(/^.*:/, "", ln); p = t; sub(/:[0-9]+$/, "", p); gsub(/\\/, "/", p); sub(/^[A-Za-z]:\//, "/", p)
        if (!open || lang != "go") { t = prevl; start("go"); ph = ""; seg("panic", trim(t), "top") }
        frame(p, ln, ""); gin = 1; prevl = s; return
    }
    if (open && lang == "go" && gin && s ~ /^\t/) { t = trim(s); sub(/: .*$/, "", t); FN[nf] = "." t; gin = 0; prevl = s; return }
    if (open && lang == "go") {
        if (s ~ /^\.\.\.([0-9]+|additional) frames elided\.\.\.$/) { prevl = s; return }    # 递归太深时省略中间的帧
        # 函数名行后面紧跟文件行；空行、[signal …]、goroutine 之间都不算结束
        if (SN[ns] > 0 && !goskip && s != "" && s !~ /^[^ \t].*(\)|[A-Za-z0-9_])$/ && s !~ /^created by /) finish()
        prev2 = prevl; prevl = s; return
    }

    # ---- 可能是异常头 ----
    # 离栈帧最近的异常头算数；已经有一个像样的异常头时，不像异常名的（a.b.C: …）只当它的多行消息
    if (ph != "" && phn > 200) droppend()
    # 消息以冒号结尾、异常名写在下一行：还是同一个异常的消息
    if (ph != "" && phn == 0 && pm ~ /:$/ && ph ~ /\./ && header(s, 1)) { phn++; pm = pm " " trim(s); prev2 = prevl; prevl = s; return }
    if (!isent && (header(s, 1) || jsheader(s)) && (ph == "" || ph !~ /(Exception|Error|Throwable)$/ || HT ~ /(Exception|Error|Throwable)$/)) {
        if (open) finish()
        droppend(); ph = HT; pm = HM; pts = ts; phn = 0
    } else if (ph != "") { phn++; if (pm == "" && s != "") pm = trim(s) }
    if (s ~ /[a-z]\.[A-Z][A-Za-z]*(Exception|Error)/) named++
    prev2 = prevl; prevl = s
}

# ---- JSON 日志：逐个字符串取值；带换行的值里才可能有堆栈 ----
# 进来的字符串已把 \\ 换成 \001、\" 换成 \002（见 json），这样按引号一次切开，耗时与长度成正比
function unesc(v) {
    if (v ~ /\\/) {
        gsub(/\\n/, "\n", v); gsub(/\\t/, "\t", v); gsub(/\\r/, "", v); gsub(/\\\//, "/", v)
        gsub(/\\u003[cC]/, "<", v); gsub(/\\u003[eE]/, ">", v); gsub(/\\u0026/, "\\&", v); gsub(/\\u0027/, "\047", v); gsub(/\\u0024/, "$", v)
        gsub(/\\u001[bB]/, "\033", v); gsub(/\\u0009/, "\t", v); gsub(/\\u000[aA]/, "\n", v)
    }
    gsub(/\002/, "\"", v); gsub(/\001/, "\\", v)
    return v
}
function json(s,    k, v, n, i, a, q, nv, V, dock, jt, m) {
    nv = 0; dock = ""; jt = ""; k = ""; m = ""
    gsub(/[\001\002]/, " ", s); gsub(/\\\\/, "\001", s); gsub(/\\"/, "\002", s)
    n = split(s, q, "\"")
    for (i = 2; i <= n; i += 2) {
        v = q[i]
        if (q[i + 1] ~ /^[ \t]*:/) { k = v; continue }
        if (k == "log") dock = v
        else if (k ~ /^(@timestamp|timestamp|time|ts|datetime)$/ && jt == "") jt = v
        else if (k ~ /^(message|msg|error)$/ && v !~ /\\n/) m = v
        if (v ~ /\\n|\\u000[aA]/) V[++nv] = v
    }
    if (dock != "") {
        v = unesc(dock); sub(/\n$/, "", v)
        if (jt ~ /^[0-9][0-9][0-9][0-9]-/) ts = substr(jt, 1, 10) " " substr(jt, 12, 8)
        if (v ~ /^\{.*\}$/) { json(v); return }
        n = split(v, a, "\n"); for (i = 1; i <= n; i++) line(a[i])
        return
    }
    droppend(); if (open) finish()
    if (jt ~ /^[0-9][0-9][0-9][0-9]-/) ts = substr(jt, 1, 10) " " substr(jt, 12, 8)
    for (k = 1; k <= nv; k++) {
        prev2 = ""; prevl = unesc(m)
        n = split(unesc(V[k]), a, "\n"); for (i = 1; i <= n; i++) line(a[i])
        droppend(); if (open) finish()
    }
}

BEGIN {
    orphan = 0
    bytemode = (length("中") == 3)
    if (bytemode) { for (i = 128; i < 192; i++) CONT[sprintf("%c", i)] = 1; for (i = 192; i < 256; i++) LEAD[sprintf("%c", i)] = 1 }
    n = split("archive bufio builtin bytes cmp compress container context crypto database debug embed encoding errors expvar flag fmt go hash html image index internal io iter log maps math mime net os path plugin reflect regexp runtime slices sort strconv strings structs sync syscall testing text time unicode unique unsafe weak", z, " ")
    for (i = 1; i <= n; i++) GOSTD[z[i]] = 1
    for (i = 1; i < 256; i++) HEX[sprintf("%02X", i)] = sprintf("%c", i)
    reset(); ph = ""
}
FNR == NR { addfile($0); next }
{ sub(/^\357\273\277/, "") }
/^[ \t]*\{.*\}[ \t\r]*$/ && index($0, "\":") { json($0); next }
{ line($0) }
END {
    droppend(); if (open) finish()
    S = "\037"
    print "T" S total + 0 S ng + 0 S orphan + 0 S named + 0
    for (r = 1; r <= ng && r <= top; r++) {
        b = 0; for (i = 1; i <= ng; i++) if (!(i in DONE) && (b == 0 || GC[i] > GC[b])) b = i
        DONE[b] = 1
        gsub(/\037/, " ", GX[b])
        print "G" S GL[b] S GC[b] S G0[b] S G1[b] S cut(GT[b], 200) S GM[b] S cut(GH[b], 400) S GS[b] S GF[b] S GN[b] S cut(GU[b], 200) S GP[b] S GR[b] S GA[b] S GX[b]
    }
}' "$TMP/files" "$TMP/in" > "$TMP/out" || die "解析失败"

IFS=$'\037' read -r _ total groups orphan named < "$TMP/out"

label="当前工作区"
[ -n "$REV" ] && label="${REV}（${SHA:0:9}）"
echo "## 报错堆栈摘要"
echo ""
if [ "${total:-0}" -eq 0 ]; then
    echo "⚠️ 没认出任何堆栈——这不等于没有报错。"
    [ "${named:-0}" -gt 0 ] && echo "日志里有 ${named} 行提到异常名，但后面没有堆栈：多半是只打了 e.getMessage()，或日志格式关掉了堆栈输出。"
    echo "认的是 Java / Kotlin、Python、Go、Rust、Node.js 的原样堆栈；堆栈被拆成结构化数组（每帧一个 JSON 对象）、压缩成一行去掉换行的都认不出，请给原始日志。"
    exit 3
fi
echo "识别到 ${groups} 种异常，共 ${total} 次。对照版本：${label}"
[ "$groups" -gt "$TOP" ] && echo "只列出次数最多的 ${TOP} 种（--top 可调）。"

# 取对照版本里的文件内容
content() { if [ -n "$REV" ]; then g show "${SHA}:./$1" 2>/dev/null; else cat -- "$ROOT/$1" 2>/dev/null; fi; }
# shellcheck disable=SC2016  # 反引号是 Markdown 的代码标记
tick() { case "$1" in *'`'*) printf '`` %s ``' "$1" ;; *) printf '`%s`' "$1" ;; esac; }

# shellcheck disable=SC2016  # $anonfun$ 是 Scala 生成的方法名
# 从堆栈里的函数名取出源码里该有的名字，放进 names（空格分隔，对上任何一个就算）；取不出就留空
names() {
    local m="$2" cls="" x
    names=""
    case "$1" in
        java)
            cls="${m%.*}"; m="${m##*.}"
            case "$m" in
                '<init>'|'<clinit>') m="" ;;
                lambda\$*) m="${m#lambda\$}"; m="${m%%\$*}" ;;
                '$anonfun$'*) m="${m#\$anonfun\$}"; m="${m%%\$*}" ;;
                *\$*) m="${m%%\$*}" ;;
            esac
            # Kotlin 协程、lambda 的函数名在类名里（S$load$1）；属性的 getter 源码里只有属性名
            case "$3:$m" in
                *.kt:invoke|*.kt:invokeSuspend|*.scala:apply) m="" ;;
                *.kt:get[A-Z]*|*.kt:set[A-Z]*) x="${m#?et}"; m="$m $(printf '%s' "$x" | cut -c1 | tr '[:upper:]' '[:lower:]')${x#?}" ;;
            esac
            if [ -z "$m" ]; then m="$(printf '%s' "${cls##*.}" | tr '$' '\n' | grep -E '^[A-Za-z_][A-Za-z0-9_]*$' | tail -1)"; m="${m%Kt}"; fi ;;
        go)
            m="${m##*/}"; m="${m#*.}"
            m="$(printf '%s' "$m" | sed 's/\[\.\.\.\]//g; s/\.func[0-9].*$//; s/\.gowrap.*$//; s/-fm$//; s/^init\.[0-9]*$/init/; s/^(.*)\.//; s/^.*\.//')"
            [ "$m" = glob ] && m="" ;;
        rust) m="$(printf '%s' "$m" | sed 's/::{{closure}}//g; s/::{closure[^}]*}//g; s/::<.*>$//; s/^.*:://')" ;;
        node)
            m="${m#async }"; m="${m%% \[as *}"
            case "$m" in *'<anonymous>'*|'') m="" ;; new\ *) m="${m#new } constructor" ;; *) m="${m##*.}"; m="${m#\#}" ;; esac ;;
        python) case "$m" in '<module>') m="<module>" ;; '<'*|'') m="" ;; esac; names="$m"; return ;;
    esac
    # 只比标识符；含别的字符（中文、反引号名）就不比
    for x in $m; do case "$x" in *[!A-Za-z0-9_]*|new|null|static) ;; *) names="$names $x" ;; esac; done
    names="${names# }"
}
# 只做得出「明显矛盾」的判断：这一行之前，文件里没有出现过堆栈说的函数名（函数体总在函数名后面）。
# 反过来出现过不等于行号就对——各语言的函数边界靠 awk 猜不准，猜错比说「没核实」更坏
mentioned() {
    head -n "$1" "$TMP/src" > "$TMP/head"
    for x in $names; do grep -qw -- "$x" "$TMP/head" && return 0; done
    return 1
}
# Python 靠缩进：这一行外面最近的 def / class 是不是堆栈说的那个
py_in() {
    awk -v ln="$1" -v name="$2" '
    function indent(s) { match(s, /^[ \t]*/); return RLENGTH }
    { L[NR] = $0; if (NR == ln) exit }
    END {
        cur = indent(L[ln])
        for (i = ln - 1; i >= 1 && cur > 0; i--) {
            if (L[i] ~ /^[ \t]*(#|\)|\]|\}|$)/ || indent(L[i]) >= cur) continue
            cur = indent(L[i])
            if (L[i] ~ /^[ \t]*(async[ \t]+def|def|class)[ \t]/) {
                t = L[i]; sub(/^[ \t]*(async[ \t]+)?(def|class)[ \t]+/, "", t); sub(/[^A-Za-z0-9_].*$/, "", t)
                exit(t == name ? 0 : 1)
            }
        }
        exit(name == "<module>" ? 0 : 1)
    }' "$TMP/src"
}

unsure=0
unver=0
idx=0
while IFS=$'\037' read -r tag lg n t0 t1 ty msg chain st file ln fn path raw alt src; do
    [ "$tag" = G ] || continue
    idx=$((idx + 1))
    echo ""
    when=""
    if [ -n "$t0" ]; then if [ -n "$t1" ] && [ "$t0" != "$t1" ]; then when="（${t0} ～ ${t1}）"; else when="（${t0}）"; fi; fi
    echo "### ${idx}. ${ty} × ${n}${when}"
    echo ""
    [ -n "$chain" ] && echo "- 异常链：$(tick "$chain")（最右是根因）"
    [ -n "$msg" ] && echo "- 根因消息：$(tick "$msg")"
    case "$st" in
        noframe)
            echo "- ⚠️ 只有异常头，没有栈帧，定位不了。JVM 对反复抛出的同一个异常会省略堆栈：往前翻日志找第一次出现的那条，或启动参数加 \`-XX:-OmitStackTraceInFastThrow\`"
            unsure=$((unsure + 1)); continue ;;
        none)
            echo "- ⚠️ 堆栈里没有本项目的代码${raw:+（最上面一帧：$(tick "$raw")）}：可能是依赖或环境的问题（超时、连接、内存、配置），也可能不是这个仓库的日志"
            unsure=$((unsure + 1)); continue ;;
        ambig)
            [ -n "$alt" ] && file="${file}；往外一层能确定的是 ${alt}"
            echo "- ⚠️ 同名文件不止一个，分不清是哪个：${file}（第 ${ln} 行${fn:+，$(tick "$fn")}）"
            unsure=$((unsure + 1)); continue ;;
    esac

    # 明显矛盾的先排除：空行、注释、单独的括号，文件里没有这个函数名，或 Python 堆栈自带的源码和仓库不一样。
    # 没矛盾也不等于核实过：要么给了版本，要么源码逐字对得上、又在同一个函数里（只有 Python 做得到）
    content "$file" > "$TMP/src"
    text="$(sed -n "${ln}p" "$TMP/src" | sed 's/^[[:space:]]*//; s/[[:space:]]*$//' | cut -c1-300)"
    names "$lg" "$fn" "$file"
    drift=""; named=0; sure=0
    # 语言和源码分开判断：拼成一个串再匹配的话，源码自己带冒号（for x in y:、https://…）会被认错
    bad=0
    case "$text" in
        '') drift="这个版本的第 ${ln} 行是空行或不存在" ;;
        '}'|'};'|'})'|'});'|'{'|'*/') bad=1 ;;
        '#'*) [ "$lg" = python ] && bad=1 ;;
        '//'*|'/*'*) [ "$lg" = python ] || bad=1 ;;
        '* '*) case "$lg" in java|node) bad=1 ;; esac ;;
        'import '*|'package '*) [ "$lg" = java ] && bad=1 ;;
    esac
    [ "$bad" = 1 ] && drift="这个版本的第 ${ln} 行是 $(tick "$text")，不会在这里出错"
    if [ -z "$drift" ] && [ "$lg" = python ] && [ -n "$src" ] && [ "$(printf '%s' "$src" | cut -c1-300)" != "$text" ]; then drift="堆栈里这一行是 $(tick "$src")，这个版本里不是"; fi
    if [ -z "$drift" ] && [ -n "$names" ] && [ "$names" != "<module>" ]; then
        if mentioned "$ln"; then named=1
        else drift="堆栈说出错的函数是 $(tick "$fn")，这个版本第 ${ln} 行之前没有它"; fi
    fi
    if [ -n "$REV" ] || [ "$CURRENT" = 1 ]; then sure=1
    elif [ -z "$drift" ] && [ "$lg" = python ] && [ -n "$src" ] && [ -n "$names" ] && py_in "$ln" "$names"; then sure=1; fi
    if [ -n "$drift" ]; then
        if [ "$st" = weak ] || [ "$st" = root ]; then
            echo "- ⚠️ 仓库里有同名文件 \`${file}\`，但和堆栈对不上：${drift}。多半不是同一个文件，或线上不是${label}${alt:+；往外一层能确定的是 ${alt}}"
        else
            echo "- ⚠️ 文件找到了，行号对不上：\`${file}:${ln}\`${fn:+（$(tick "$fn")）}——${drift}。线上跑的多半不是${label}，用 \`--rev <线上版本的标签或提交>\` 重跑"
        fi
        unsure=$((unsure + 1)); continue
    fi
    maybe=""
    case "$st" in
        strong) ;;
        part|root) [ "$named" = 1 ] || maybe="堆栈里的目录和仓库只对上一部分，要确认是不是同一个文件" ;;
        *) if [ "$lg" = python ] && [ "$named" = 1 ] && [ -n "$src" ] && py_in "$ln" "$names"; then :
           else maybe="堆栈里的目录和仓库对不上（可能是构建产物或别处的同名文件），要确认是不是同一个文件"; fi ;;
    esac
    [ "$sure" = 1 ] || maybe="${maybe:+${maybe}；}没给线上版本，行号没核实"
    if [ -n "$maybe" ]; then
        echo "- ⚠️ 可能在这里（${maybe}）：\`${file}:${ln}\`${fn:+（$(tick "$fn")）}${alt:+；往外一层能确定的是 ${alt}}"
        unsure=$((unsure + 1))
    else
        echo "- 先看这里：\`${file}:${ln}\`${fn:+（$(tick "$fn")）}"
    fi
    echo "  - 这一行：$(tick "$text")"
    [ "$sure" = 1 ] || unver=1
    [ -n "$path" ] && echo "- 经过的项目代码（左边最靠近出错点）：${path}"
    if [ "$IS_GIT" = 1 ]; then
        if [ -n "$REV" ]; then g blame -w -L "${ln},${ln}" --porcelain "$SHA" -- "$file" > "$TMP/blame" 2>/dev/null; else g blame -w -L "${ln},${ln}" --porcelain -- "$file" > "$TMP/blame" 2>/dev/null; fi
        c="$(sed -n '1s/ .*//p' "$TMP/blame")"
        case "$c" in
            '') echo "- 这一行最后的改动：查不到（文件没有提交过）" ;;
            0000000*) echo "- 这一行最后的改动：还没提交，是工作区里的修改" ;;
            *)
                who="$(g show -s --date=short --format='%h %ad %an「%s」' "$c" 2>/dev/null)"
                if grep -q '^boundary' "$TMP/blame" && [ "$(g rev-parse --is-shallow-repository 2>/dev/null)" = true ]; then
                    echo "- 这一行最后的改动：查不到（浅克隆，历史不全，先 git fetch --unshallow）"
                else
                    echo "- 这一行最后的改动：${who}——只是线索，不等于它引入了问题"
                fi ;;
        esac
    fi
done < "$TMP/out"

echo ""
[ "${orphan:-0}" -gt 0 ] && echo "⚠️ 有 ${orphan} 段堆栈不完整，看不到异常类型（日志从中间截断的话，往前后多取一些）"
[ "$unsure" -gt 0 ] && echo "⚠️ ${unsure} 种没定位准或没核实，见上面各条的说明"
[ "$unver" = 1 ] && echo "知道线上版本就用 \`--rev <标签或提交>\` 重跑；堆栈就是当前代码跑出来的，用 \`--current\`"
if [ "$unsure" -gt 0 ] || [ "${orphan:-0}" -gt 0 ]; then exit 3; fi
echo "✅ 列出的每一种都定位到了代码行"
exit 0
