#!/usr/bin/env bash
# pdlc-ac.sh —— 只读：PRD 里带编号的验收标准，每一条有没有测试对应
#
# 用法：bash pdlc-ac.sh <功能ID> [项目根]                      逐条列出：编号<TAB>状态<TAB>测试位置<TAB>内容（给人看，恒退出 0）
#       bash pdlc-ac.sh <功能ID> --table [项目根]              同上，但输出评审报告用的 Markdown 对照表，带每个测试里的断言片段
#       bash pdlc-ac.sh <功能ID> --stage <阶段短名> [--produced a,b] [项目根]   判定，stdout 一行 JSON（pdlc-advance.sh 推进时调用）
#
# PRD 里怎么写：每条验收标准单独一行，以 AC-<数字> 开头——列表「- AC-1：满 100 减 10」、表格第一格「| AC-1 | … |」、标题「#### AC-1 …」都认。
#   只能靠端到端测试验的标「（E2E）」：实现之后才补得上，评审前先不拦。
#   测不了的写明理由：「- AC-3：界面美观（人工验证：主观判断）」。AC-01 与 AC-1 是同一个。
# 测试里怎么标：紧贴测试写一行带功能ID的注释「F20260101-090000 AC-1」，几条一起写「… AC-1, AC-2」；写进测试名也行。
#   标注下面（或外层）那段代码要像该语言的测试（@Test、def test_、it( …），被注释掉的、写在文件开头的、贴着普通函数的都不算。
#   带功能ID 是因为几个功能会共用一个测试文件，各自都有 AC-1。
#
# 判定（--stage）：
#   requirements / design  只看 PRD 写得对不对：编号重复、写法认不出、同一组里有没编号的、以前删掉的编号又拿来用 → 3
#   tdd / impl / e2e       再看每条都有测试标着它，跳过的测试不算；标了「（E2E）」的先欠着；测试里标了 PRD 里没有的编号 → 3
#   review / ship          同上，「（E2E）」的也要有测试了
#   fix / refactor / deploy  不看
# 什么时候开始核对：history 里记过 criteria（requirements 推进，或拿现成 PRD 新建状态时写）之后。没记过的旧功能不核对（enforced=false），PRD 里碰巧有 AC-1 也不拦。
# 只能证明「有测试声称测了这一条」，测得对不对由评审看。
#
# stdout JSON：{"enforced":…,"total":N,"ids":[…],"texts":{…},"manual":{编号:理由},"new_manual":[…],"changed":[…],"removed":[…],"missing":[…],"unknown":[…],"deferred":[…],"notes":[…],"reason":…|null}
# 退出码：0 通过或不适用 · 3 不通过（原因在 reason）· 2 无法判断（缺工具、文件读不了、参数错）
# 兼容 macOS 自带的 bash 3.2、jq 1.6、mawk（不用 {n} 量词，多字节字符不进方括号）。
set -u
unset CDPATH

die() { echo "pdlc-ac: $1" >&2; exit 2; }
need() { [ $# -ge 2 ] && [ -n "$2" ] || die "$1 需要一个值"; case "$2" in --*) die "$1 需要一个值（后面紧跟的是另一个选项「$2」）" ;; esac; }

_SELF_PATH="${0//\\//}"
SELF_DIR="$(cd "$(dirname "$_SELF_PATH")" && pwd)"
FID=""; STAGE=""; PRODUCED=""; ROOT="."; NPOS=0; TABLE=0
while [ $# -gt 0 ]; do
    case "$1" in
        --stage)    need "$@"; STAGE="$2"; shift 2 ;;
        --produced) need "$@"; PRODUCED="$2"; shift 2 ;;
        --table)    TABLE=1; shift ;;
        -h|--help)  sed -n '3,12p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
        -*)         die "未知参数：$1" ;;
        *)          NPOS=$((NPOS + 1))
                    case "$NPOS" in 1) FID="$1" ;; 2) ROOT="$1" ;; *) die "多余的参数「$1」" ;; esac
                    shift ;;
    esac
done
[ "$TABLE" = 0 ] || [ -z "$STAGE$PRODUCED" ] || die "--table 只列对照表，不和 --stage / --produced 一起用"
command -v jq >/dev/null 2>&1 || die "缺 jq，核对不了验收标准"
# Windows 上 jq.exe 默认输出 CRLF，-b 让它输出 LF（其它平台是空操作，不认 -b 的保持原样）
_JQ_BIN="$(command -v jq)"
if "$_JQ_BIN" -b -n 1 >/dev/null 2>&1; then jq() { "$_JQ_BIN" -b "$@"; }; fi
"$_JQ_BIN" -n -e '1 | IN(1)' >/dev/null 2>&1 || die "jq 版本太老（$("$_JQ_BIN" --version 2>&1 | head -n 1)），需要 1.6 及以上"
case "$STAGE" in ""|requirements|design|tdd|impl|review|e2e|ship|fix|refactor|deploy) ;; *) die "--stage「${STAGE}」不是阶段短名" ;; esac
case "$FID" in *$'\n'*) die "功能ID 里不能有换行" ;; esac
printf '%s' "$FID" | grep -qE '^[FB][0-9]{8}-([0-9]{6}|[0-9]{2})$' || die "功能ID「${FID}」不合法（F/B<YYYYMMDD>-<HHMMSS>）"
ROOT_ABS="$(cd "$ROOT" 2>/dev/null && pwd -P)" || die "项目根「${ROOT}」不存在"
STATE="$ROOT_ABS/docs/.pdlc-state/$FID.json"
TMP="$(mktemp -d)" || die "建不了临时目录"
trap 'rm -rf "$TMP"' EXIT

if [ -f "$STATE" ]; then
    jq -e -s 'length == 1 and (.[0] | type) == "object" and (.[0].history | type | IN("null", "array"))' "$STATE" >/dev/null 2>&1 || die "${STATE} 读不了，或 history 不是数组"
    cat "$STATE" > "$TMP/state.json"
else echo '{}' > "$TMP/state.json"; fi
# 最后一次记下的编号；曾经有过、后来删掉的编号
jq -c '[.history[]? | objects | .criteria | select(. != null)] as $c
    | if any($c[]; (type != "object") or ((.items | type) != "object") or ((.manual | type) != "object") or any(.items[], .manual[]; type != "string")) then error("bad") else
      # retired：以前有过、上次记的时候已经删掉的，留着当时的内容
      {enforced: ($c | length > 0), first: ([.history[]?] | length == 0), items: ($c[-1].items // {}), manual: ($c[-1].manual // {})}
      | .items as $now | .retired = (reduce $c[] as $x ({}; . + $x.items) | with_entries(select(.key as $k | $now | has($k) | not))) end' "$TMP/state.json" > "$TMP/prev.json" 2>/dev/null \
    || die "${STATE} 的 history[].criteria 形态不对"

# ─── PRD ───
# 哪些文件是这个功能的 PRD，和文档比对用同一套规则
[ -f "$SELF_DIR/pdlc-docs.sh" ] || die "找不到同目录的 pdlc-docs.sh"
if [ -n "$PRODUCED" ]; then docs="$(bash "$SELF_DIR/pdlc-docs.sh" "$FID" --stage "${STAGE:-review}" --produced "$PRODUCED" "$ROOT_ABS" 2>"$TMP/err")"; rc=$?
else docs="$(bash "$SELF_DIR/pdlc-docs.sh" "$FID" --stage "${STAGE:-review}" "$ROOT_ABS" 2>"$TMP/err")"; rc=$?; fi
case "$rc" in 0|3) ;; *) die "找 PRD 时出错：$(cat "$TMP/err")" ;; esac
jq -r '.now // {} | keys[] | select(startswith("docs/01_requirements/"))' <<< "$docs" > "$TMP/prds"

# 记过、文件也在，却不归它：别的未发布功能也在用同一份。分不清哪条归谁，不核对，但要说清楚
shared=""
if [ ! -s "$TMP/prds" ]; then
    while IFS= read -r p; do case "$p" in docs/01_requirements/*) [ -f "$ROOT_ABS/$p" ] && { shared="$p"; break; } ;; esac
    done < <({ jq -r '.history[]? | objects | ((select(.stage | IN("requirements", "prd")) | .produced | arrays | .[]), (.docs_fingerprint | objects | keys[])) | strings' "$TMP/state.json"; printf '%s\n' "$PRODUCED" | tr ',' '\n'; } | sed 's/^ *//; s/ *$//; s#^\./##')
fi

cat > "$TMP/prd.awk" <<'AWK'
# 输出：D 编号 行 内容 · M 编号 行（提到）· H 编号 行 理由（人工验证）· E 编号 行（要靠 E2E）· P 说明（写得不对）
function trim(s) { gsub(/^[ \t]+|[ \t]+$/, "", s); return s }
function out(a, b, c, d) { gsub(/\t/, " ", d); print a "\t" b "\t" c "\t" d }
function problem(s) { out("P", "-", NR, s) }
# 开头是不是编号：1 是（ID、REST），-1 像编号但写法不对，0 不是
function head(s,   t, n) {
    if (match(s, /^AC-[0-9]+/)) {
        t = substr(s, RLENGTH + 1); n = substr(s, 4, RLENGTH - 3); sub(/^0+/, "", n)
        if (n == "" || t ~ /^[A-Za-z0-9_]/ || t ~ /^[.-][A-Za-z0-9]/) return -1
        ID = "AC-" n; REST = t; return 1
    }
    if (s ~ /^ac-[0-9]/ || s ~ /^[A-Z]+[0-9]*-AC-?[0-9]/ || s ~ /^AC(\(|（)[0-9]/ || s ~ /^AC-[A-Za-z]*[0-9]/ || s ~ /^AC(－|–|—|_|‐|‑)[0-9]/ || s ~ /^AC ?[0-9]+[ \t]*(:|：|\||\.|$)/) return -1
    return 0
}
# 标题、列表项里编号前面常带章节号、符号、「场景」之类，去掉再认；去掉也不是编号就原样还回来
function unprefix(s,   q, w) {
    if (head(s) != 0) return s
    q = s; w = 0
    sub(/^[0-9]+(\.[0-9]+)*(\.|、)?[ \t]+/, "", q)
    if (q ~ /^(场景|验收标准|验收条件|标准|[Ss]cenario|[Cc]riterion)[ \t]*AC/) { sub(/^[^A]*/, "", q); w = 1 }
    while (match(q, /^(✅|✔️|✔|☑️|☑|❌|⭐|📌|【|\[|（|\()[ \t]*/)) q = substr(q, RLENGTH + 1)
    if (head(q) == 0) return s
    if (w && REST !~ /^[ \t]*(：|:|】|）|\)|（|\()/) return s   # 「场景 AC-1 失败时」是在说它
    return q
}
# 文中提到的编号；跟在别的功能ID 后面的是别人的。kind：M 当成引用（编号列、行首），没有定义就要问；V 标题和列表里提到，一条都没定义时才问；W 正文里顺口提到，只提示
function mentions(s, kind,   own, tok, b, r) {
    own = 1; b = ""
    while (match(s, /[FB][0-9][0-9][0-9][0-9][0-9][0-9][0-9][0-9]-[0-9]+|AC-[0-9]+/)) {
        if (RSTART > 1) b = substr(s, RSTART - 1, 1)
        tok = substr(s, RSTART, RLENGTH); r = substr(s, RSTART + RLENGTH); s = r
        if (tok !~ /^AC-/) { own = (tok == FID); b = "0"; continue }
        if (b ~ /[A-Za-z0-9_]/ || r ~ /^[A-Za-z0-9_]/ || r ~ /^[.-][0-9]/) { b = "0"; continue }
        sub(/^AC-0*/, "", tok); if (own && tok != "") out(kind, "AC-" tok, NR, "")
        b = "0"
    }
}
function blank(s) { gsub(/[ \t.,;<>|-]|。|，|；|…|（|）/, "", s); return s == "" }
function manual(s,   r, c, d, i, x) {   # 1 设了 WHY · -1 没写理由 · 0 不是。只认括号里、单元格开头、或单独一行开头的，正文里「转人工验证：」不算
    if (match(s, /(（|\(|\[|【|\|)[ \t]*(P[0-9][ \t]*(，|,|、|；|;)?[ \t]*)?(人工验证|[Mm]anual( check| verification)?)[ \t]*(：|:)/) || match(s, /^(人工验证|[Mm]anual (check|verification))[ \t]*(：|:)/)) {
        c = substr(s, RSTART, 1); r = substr(s, RSTART + RLENGTH)
        if (c == "|") sub(/\|.*$/, "", r)
        else if (s !~ /^(人工验证|[Mm]anual)/) {   # 到配对的括号为止，理由里可以再有括号
            d = 1; x = r; i = 0
            while (match(x, /（|\(|\[|【|）|\)|\]|】/)) {
                c = substr(x, RSTART, RLENGTH); if (c ~ /^(（|\(|\[|【)$/) d++; else d--
                if (d == 0) { r = substr(r, 1, i + RSTART - 1); break }
                i += RSTART + RLENGTH - 1; x = substr(x, RSTART + RLENGTH)
            }
        }
        r = trim(r)
        if (r ~ /^(否|无|不需要|不涉及|不用|[Nn]o|[Nn]one|[Nn]\/[Aa]|-)$/) return 0
        if (blank(r)) return -1
        WHY = r; return 1
    }
    if (s ~ /(（|\(|\[|【|\|)[ \t]*(人工验证|[Mm]anual (check|verification))[ \t]*(）|\)|\]|】|\||$)/) return -1
    return 0
}
function look_manual(s,   m) {
    if (cur == "") return
    if (s ~ /(（|\(|\[|【|，|,|、)[ \t]*(需要|需|用|靠)?[ \t]*(E2E|e2e|端到端)[ \t]*(测试|验证|覆盖|用例)?[ \t]*(）|\)|\]|】)[ \t]*(：|:|\||（|\(|。|；|;|，|,|$)/ || s ~ /\|[ \t]*(E2E|e2e|端到端)[ \t]*(测试|验证|覆盖|用例)?[ \t]*\|/) out("E", cur, NR, "")
    m = manual(s)
    if (m == 1) out("H", cur, NR, WHY)
    else if (m == -1) problem(cur " 标了人工验证但没写理由，写成「（人工验证：<理由>）」，表格里在那一格写「人工验证：<理由>」")
}
function close_empty() { if (empty != "") problem(empty " 没写内容"); empty = "" }
function flush_group(   i, j, kid) {   # 同一个列表里：有编号的旁边还有没编号的。分组用的父项（下面有带编号的）不算
    if (ndef) for (i = 1; i <= nl; i++) {
        if (ldefd[i] || lind[i] > maxd) continue
        if (lind[i] == maxd && lord[i] != dord) continue
        kid = 0; for (j = i + 1; j <= nl && lind[j] > lind[i]; j++) if (ldefd[j]) kid = 1
        if (!kid) out("P", "-", lline[i], "和带编号的验收标准列在一起，却没有编号：" ltext[i] "（是验收标准就编号；是补充说明就缩进到那一条下面，或另起一段）")
    }
    nl = 0; ndef = 0; maxd = -1
}
function item(def, text) { nl++; lind[nl] = ind; lline[nl] = NR; ltext[nl] = text; lord[nl] = ord; ldefd[nl] = def; if (def) { ndef++; if (ind > maxd) { maxd = ind; dord = ord } } }
function flush_table(   i) { if (tdef) for (i = 1; i <= nt; i++) out("P", "-", tline[i], "这一行和带编号的验收标准在同一张表里，却没有编号：" ttext[i] "（补编号；是上一行的续写就并进上一行）"); nt = 0; tdef = 0; tsep = 0; hdr = "" }
function define(id, text, kind) {
    out("D", id, NR, text); seen[id] = 1; cur = id; ckind = kind; cind = ind
    if (blank(text)) empty = id
}
BEGIN { maxd = -1; fence = ""; skip = 0 }
{
    sub(/\r$/, ""); if (NR == 1) sub(/^\357\273\277/, "")
    line = $0
    # 代码块
    t = line; sub(/^[ \t>]*/, "", t)
    if (fence != "") {
        if (substr(t, 1, length(fence)) == fence && t ~ /^(```+|~~~+)[ \t]*$/) { fence = ""; next }
        s = t; sub(/^([-+*]|•|[0-9]+[.)])[ \t]+/, "", s); gsub(/\*\*|`/, "", s)
        if (!skip) mentions(s, (head(s) != 0 || s ~ /^(Scenario|Example|Feature|场景|示例|功能)/) ? "F" : "W")
        next
    }
    if (t ~ /^(```|~~~)/ && !incomment) { match(t, /^(`+|~+)/); fence = substr(t, 1, RLENGTH); fline = NR; next }
    # HTML 注释（行内代码里的 <!-- 不是）
    if (!incomment) gsub(/`[^`]*(<!--|-->)[^`]*`/, "``", line)
    res = ""
    while (1) {
        if (incomment) { p = index(line, "-->"); if (!p) { line = ""; break } line = substr(line, p + 3); incomment = 0 }
        p = index(line, "<!--"); if (!p) break
        res = res substr(line, 1, p - 1); line = substr(line, p + 4); incomment = 1; cline = NR
    }
    line = res line
    if (line ~ /^[ \t]*$/) { flush_table(); next }
    gsub(/\302\240|　/, " ", line)   # 不换行空格、全角空格
    sub(/^[ \t]*(>[ \t]?)+/, "", line)
    match(line, /^[ \t]*/); lead = substr(line, 1, RLENGTH); gsub(/\t/, "    ", lead); ind = length(lead); s = trim(line)
    if (s == "") next
    if (match(s, /^#+[ \t]/)) {   # 标题
        lvl = RLENGTH - 1; s = trim(substr(s, RLENGTH + 1)); flush_table(); flush_group()
        if (!(empty != "" && ckind == "H" && lvl > clvl)) close_empty()
        if (skip && lvl <= skip) skip = 0
        if (skip) next
        # 整个标题就是「变更记录」才跳过；「订单变更记录页面」是需求
        if (s ~ /^([0-9]|\.|、| |一|二|三|四|五|六|七|八|九|十|附录|:|：)*(文档|本文档|PRD|需求)?(变更记录|变更历史|修订记录|修订历史|版本历史|版本记录|更新日志|更新记录|自审记录|审查记录|変更履歴|[Cc]hange ?([Ll]og|[Hh]istory)|[Rr]evision [Hh]istory)[ \t]*(（.*）|\(.*\)|\/.*)?$/) { skip = lvl; cur = ""; next }
        if (!(ckind == "H" && lvl > clvl)) cur = ""
        gsub(/\*\*|__|`/, "", s); s = unprefix(s); h = head(s)
        if (h == 1) { sub(/^[ \t]*(】|\]|）|\))/, "", REST); sub(/^[ \t]*(:|：|\.|、)?[ \t]*/, "", REST); define(ID, trim(REST), "H"); clvl = lvl; look_manual(s) }
        else if (h == -1) problem("编号写法认不出，写成 AC-1、AC-2 这样：" s)
        else mentions(s, "V")
        next
    }
    if (skip) { p = s; sub(/^([-+*|]|•)[ \t]*/, "", p); if (head(p) == 1) out("C", ID, NR, ""); next }
    if (s ~ /^\|/) {   # 表格
        close_empty()
        if (s ~ /^[|: \t-]+$/) { nt = 0; tsep = 1; next }
        n = split(s, c, "|"); f = trim(c[2])
        if (hdr == "") { hdr = s; split(s, hc, "|") }
        if (f ~ /^~~/) next
        gsub(/\*\*|__|`|\[|\]/, "", f); h = head(f)
        if (h == 1 && trim(REST) == "" && tsep && seen[ID] && hdr ~ /用例|测试|追溯|[Tt]est|[Tt]race/) next   # 前面已经定义过，这是测试追溯表
        if (h == 1 && trim(REST) == "") {
            tdef = 1; text = s; sub(/^\|[^|]*\|/, "", text); sub(/\|[ \t]*$/, "", text)
            ind = 0; define(ID, trim(text), "T"); look_manual(s); mentions(text, (text ~ /<br[ \/]*>[ \t*]*AC-[0-9]/) ? "M" : "W"); close_empty(); cur = ""
        } else if (h == -1) problem("编号写法认不出，写成 AC-1、AC-2 这样：" f)
        else {
            c1 = 0
            for (i = 2; i <= n; i++) {   # 编号列、验收列里的是引用；别的列（音频格式 AC-3）只提示
                mentions(c[i], (!tsep || hc[i] ~ /编号|验收|标准|AC|ID|[Cc]riteri|[Aa]ccept/) ? "M" : "W"); if (trim(c[i]) != "") c1++
            }
            if (!(c1 == 1 && f != "") && f !~ /^(合计|总计|共计|[Tt]otal)/) { nt++; tline[nt] = NR; ttext[nt] = s }   # 只有第一格有字的是分组行
        }
        next
    }
    flush_table()
    kind = "B"; ord = (s ~ /^[0-9]/)
    if (match(s, /^([-+*]|•|·|[0-9]+(\.|\)|、|）))[ \t]+/)) { kind = "L"; s = substr(s, RLENGTH + 1) }
    else if (s ~ /^[-+](\*\*|`)?AC/) { kind = "L"; s = substr(s, 2) }
    if (kind == "L" && s ~ /^\[[ xX]\]/) s = trim(substr(s, 4))
    if (s ~ /^~~/) { if (cur != "" && ind <= cind) cur = ""; next }   # 划掉的就是删掉的
    if (empty != "") { if ((ckind == "H") || (ckind == "L" && ind > cind)) empty = ""; else close_empty() }
    if (kind == "B" && ind == 0) flush_group()   # 隔着一段普通文字就是另一个列表了
    if (cur != "" && ckind != "H" && ind <= cind && (kind == "L" || ckind == "B")) cur = ""
    p = s; gsub(/\*\*|__|`/, "", p); if (p ~ /^[*_\[]+[A-Z]/) { sub(/^[*_\[]+/, "", p); sub(/[*_]+/, "", p) }; if (kind == "L") p = unprefix(p); h = head(p)
    if (h == 1) {
        sub(/^[ \t]*(\]|】)/, "", REST); if (kind == "L") sub(/^[ \t]*(）|\))/, "", REST)
        # 「AC-1、AC-2 互斥」是在说它们，不是定义
        if (REST ~ /^[ \t]*(、|,|，|\/|~|～|–|—|-|到|至|和|与|及|&|and)[ \t]*AC-[0-9]/ || REST ~ /^(、|\/|~|～|到|至)[0-9]/) { mentions(p, "M"); next }
        if (kind == "B" && REST !~ /^[ \t]*(（.*）|\([^)]*\))?[ \t]*(：|:|\|)/) { mentions(p, "M"); look_manual(p); next }
        text = REST; sub(/^[ \t]*(：|:|\||、|\.|-|–|—)?[ \t]*/, "", text)
        define(ID, trim(text), kind); if (kind == "L") item(1, p)
        look_manual(p); mentions(text, "W"); next
    }
    if (h == -1) { problem("编号写法认不出，写成 AC-1、AC-2 这样：" p); next }
    if (kind == "L") item(0, p)
    mentions(p, (p ~ /^</ ? "M" : (kind == "L" ? "V" : "W"))); look_manual(p)
}
END {
    flush_table(); flush_group(); close_empty()
    if (fence != "") { NR = fline; problem("代码块没有收尾，后面的内容都读不到") }
    if (incomment) { NR = cline; problem("HTML 注释没有收尾，后面的内容都读不到") }
}
AWK
: > "$TMP/prd.tsv"; : > "$TMP/notes"
[ -z "$shared" ] || echo "${shared} 和别的未发布功能共用，分不清哪条验收标准归谁，没核对。要核对就给每个功能各写一份 PRD" >> "$TMP/notes"
while IFS= read -r p; do
    [ -r "$ROOT_ABS/$p" ] || die "${p} 读不了"
    if [ "$(LC_ALL=C tr -dc '\000' < "$ROOT_ABS/$p" | wc -c | tr -d ' ')" != 0 ]; then
        case "$p" in *.md|*.markdown|*.txt) printf '%s\tP\t-\t1\t不是 UTF-8 文本（多半是 UTF-16），读不了，另存为 UTF-8\n' "$p" >> "$TMP/prd.tsv" ;; *) echo "${p} 不是文本，里面的验收标准读不到" >> "$TMP/notes" ;; esac
        continue
    fi
    LC_ALL=C awk -v FID="$FID" -f "$TMP/prd.awk" < "$ROOT_ABS/$p" > "$TMP/one" || die "解析 ${p} 失败"
    awk -v p="$p" '{ print p "\t" $0 }' "$TMP/one" >> "$TMP/prd.tsv"
done < "$TMP/prds"
jq -R -n --slurpfile prev "$TMP/prev.json" '
    [inputs | split("\t") | {file: .[0], t: .[1], id: .[2], line: (.[3] | tonumber), text: (.[4:] | join(" "))}] as $r
    | def at: "\(.file):\(.line)";
    [$r[] | select(.t == "D")] as $d
    | ($d | group_by(.id) | map(sort_by(.file, .line))) as $g
    | ([$d[].id] | unique | sort_by(.[3:] | tonumber)) as $ids
    | {ids: $ids,
       text: ($g | map({(.[0].id): .[0].text[0:200]}) | add // {}),
       manual: ([$r[] | select(.t == "H")] | map({(.id): .text}) | add // {}),
       e2e: ([$r[] | select(.t == "E") | .id] | unique),
       problems: (
         [$r[] | select(.t == "P") | "\(at) \(.text)"]
         # 同一条在另一份文档里原样抄了一遍不算重复
         + [$g[] | select(([.[] | .text] | unique | length) > 1 or ([.[] | .file] | unique | length) < length) | "\(.[0].id) 写了两次：\(map(at) | join("、"))（整份 PRD 统一编号，各个用户故事接着往下编；只是提到它的，别让编号打头）"]
         + [$r[] | select(.t == "M" or .t == "F" or (($ids | length) == 0 and (.t == "V" or .t == "C"))) | select(.id as $i | $ids | index([$i]) | not)
            | select(.id as $i | ($prev[0].retired + $prev[0].items) | has($i) | not)   # 以前有过、现在删了的，提到它很正常
            | if .t == "F" then "\(at) 的 \(.id) 写在代码块里，不算数，移到外面" else "\(at) 提到 \(.id)，却没有以它开头的一行（写成「- \(.id)：…」）" end]
         + ([$g[] | .[0]] | map(.id as $i | .text[0:200] as $x | $prev[0].retired[$i] | select(. != null and . != $x) | "\($i) 以前是「\(.[0:30])」，删掉过，不能拿来编别的：测试里可能还标着旧的，换一个新编号"))
         | unique),
       hints: ([$r[] | select(.t == "C") | select(.id as $i | ($ids | index([$i]) | not) and (($prev[0].retired + $prev[0].items) | has($i) | not)) | "\(at) 在变更记录一类的章节里，\(.id) 没算成验收标准"]
         + [$r[] | select(.t == "W" or .t == "V") | select(.id as $i | $ids | index([$i]) | not) | "\(at) 提到 \(.id)，PRD 里没有这一条"]
         + (if ($ids | length) == 0 then [] else [range(1; ($ids[-1][3:] | tonumber)) | "AC-\(.)" | select(. as $i | ($ids | index([$i]) | not) and ($prev[0].retired | has($i) | not))]
             | if length == 0 or length > 5 then [] else ["编号中间缺 \(join("、"))：是漏写了，还是写法没认出来？"] end end)
         | unique)}
    ' "$TMP/prd.tsv" > "$TMP/prd.json" || die "汇总 PRD 失败"

# ─── 测试 ───
# 没有测试框架可认的（Shell 等，或自己写断言的脚本）按文件名和位置看；认得出框架的语言看标注下面那段代码像不像测试
is_test_name() {
    case "${1##*/}" in test_*|*_test.*|*.test.*|*.spec.*|*_spec.*|*Test.*|*Tests.*|*Spec.*|*.cy.*|test.*|tests.*|*-test.*|*-spec.*|*_tests.*|*.feature|*.bats|*.robot) return 0 ;; esac
    # 检查命令里点名的脚本
    grep -v '^[ 	]*#' "$ROOT_ABS/docs/00_standards/test-commands.yml" 2>/dev/null | tr '\r"'"'"' \t=;&|()' '[\n*]' | sed 's#^\./##' | grep -qxF -- "$1"
}
is_test_dir() { printf '/%s' "$1" | grep -qE '/([Tt]ests?|testing|specs?|__tests__|e2e|integration|[A-Za-z0-9_.-]+[._-]tests?|[A-Za-z0-9_.-]*Tests?|cypress|playwright|features)/'; }
class_of() {
    case "$1" in
        *.py) echo py ;; *.java|*.kt|*.kts|*.groovy|*.scala) echo jvm ;; *.cs|*.fs|*.vb) echo cs ;; *.rs) echo rs ;; *.go) echo go ;;
        *.js|*.jsx|*.ts|*.tsx|*.mjs|*.cjs|*.mts|*.cts|*.vue|*.svelte) echo js ;; *.php) echo php ;; *.rb) echo rb ;; *.swift) echo swift ;; *.dart) echo dart ;; *.ex|*.exs) echo ex ;;
        *.c|*.cc|*.cpp|*.cxx|*.m|*.mm) echo c ;; *.feature) echo feature ;; *.sh|*.bash|*.zsh|*.bats|*.ps1|*.robot|*.lua|*.pl|*.t|*.r|*.R|*.sql|*.clj|*.erl|*.hs|*.yml|*.yaml) echo sh ;; *) echo "" ;;
    esac
}
cat > "$TMP/test.awk" <<'AWK'
# 输入一个文件，变量 FID、CLS（语言）、ANY（1 = 没有测试框架的脚本，任何代码都算测试）
# 输出：编号 行 状态（ok 真测试 · skip 跳过的 · loose 没贴着测试 · bad 写法认不出） 顺带提到（1 = PRD 里没有也不报）
function trim(s) { gsub(/^[ \t]+|[ \t]+$/, "", s); return s }
function indent(s) { match(s, /^[ \t]*/); s = substr(s, 1, RLENGTH); gsub(/\t/, "    ", s); return length(s) }
# 字符串内容清空、去掉行尾注释：测试名里写「enabled=false」不该影响判断
function plain(s) {
    gsub(/\\["\047\\]/, "", s); gsub(/"[^"]*"/, "\"\"", s); gsub(/\047[^\047]*\047/, "\"\"", s); gsub(/`[^`]*`/, "\"\"", s)
    if (CLS ~ /^(py|rb|sh|ex)$/) sub(/[ \t]#.*$/, "", s); else sub(/[ \t]\/\/.*$/, "", s)
    return s
}
function balance(s, a, b,   i, c, d) { d = 0; for (i = 1; i <= length(s); i++) { c = substr(s, i, 1); if (c == a) d++; else if (c == b) { d--; if (d == 0) return i } } return 0 }
function opens(s,   t, a, b) { t = s; a = gsub(/[(\[]/, "", t); b = gsub(/[)\]]/, "", t); return a - b }
function isdeco(s) {
    if (CLS == "ex" || CLS == "feature") return s ~ /^@/
    if (CLS == "cs") return s ~ /^\[[A-Za-z]/
    if (CLS == "rs" || CLS == "php") return s ~ /^#!?\[/
    if (CLS ~ /^(py|jvm|js|swift|dart)$/) return s ~ /^@[A-Za-z_]/
    return 0
}
# 去掉开头的注解，剩下的是声明；注解没写完（跨行）时 OPEN = 1
function strip(s,   p) {
    OPEN = 0
    if (CLS == "ex" || CLS == "feature") return ""
    while (isdeco(s)) {
        if (s ~ /^@/) { match(s, /^@[A-Za-z_][A-Za-z0-9_.:]*/); s = trim(substr(s, RLENGTH + 1)); if (s !~ /^\(/) continue; p = balance(s, "(", ")") }
        else { sub(/^#!?/, "", s); p = balance(s, "[", "]") }
        if (!p) { OPEN = 1; return "" }
        s = trim(substr(s, p + 1))
    }
    return s
}
function iscont(d) {
    if (CLS == "js" && d ~ /\.forEach\(|^for[ ]*\(/) return 1
    if (d ~ /^(await[ ]+)?(RSpec\.|Pest\.|test\.)?[fx]?(describe|context|suite|feature|Feature|group|Describe|Context|DescribeTable)(\.[A-Za-z]+)*[ ]*[ (]/) return 1
    return d ~ /(^|[ ])(class|object|mod|module|extension|struct)[ ]+[A-Za-z_"]/
}
function istest(h, d) {
    if (ANY) return d !~ /^[})\]{]/ && (CLS == "sh" || (!isimport(d) && d !~ /^((export|default|async|public|private|static)[ ]+)*(def|function|class|const|let|var|func)[ ]/))
    if (CLS == "py") return d ~ /^(async[ ]+)?def[ ]+test/ || h ~ /@scenario/
    if (CLS == "jvm") return h ~ /@([A-Za-z_]+\.)*(Test|TestFactory|TestTemplate|Theory|Property|Example)([^A-Za-z]|$)/ || (h ~ /@([A-Za-z_]+\.)*[A-Z][A-Za-z]*(Test|Theory|Property)([^A-Za-z]|$)/ && !iscont(d)) \
        || d ~ /^([Gg]iven|[Ww]hen|[Tt]hen|[Aa]nd|[Ss]cenario|[Ff]eature|[Ee]xpect)[ ]*\(""/ || d ~ /^""[ ]*-[ ]*\{/ || d ~ /(void|fun)[ ]+test[A-Z0-9_]/ \
        || d ~ /^(test|it|should|scenario|given|expect|xtest|xit|xshould)[ ]*\(""/ || d ~ /^""[ ]*(\.config[ ]*\(.*\))?[ ]*(\{|\()/ || d ~ /^def[ ]+""/ || d ~ /^(""|it|they)[ ]+(should|must|can)[ ].*[ ]in[ ({]/
    if (CLS == "cs") return h ~ /\[([^\]]*[,( ])?([A-Za-z]*Fact|[A-Za-z]*Theory|Test|TestCase|TestCaseSource|TestMethod|DataTestMethod)([^A-Za-z]|$)/
    if (CLS == "rs") return h ~ /#\[([a-z_]+::)*(test|rstest|test_case|wasm_bindgen_test|quickcheck)([^A-Za-z_]|$)/ || d ~ /^proptest!/
    if (CLS == "go") return d ~ /^func[ ]+(\([^)]*\)[ ]*)?(Test|Example|Fuzz)/ || d ~ /^[A-Za-z_.()]+\.Run\(/ || d ~ /^[FPX]?(It|Specify|Entry|Convey|Scenario)\(/
    if (CLS == "js") return (d ~ /^(await[ ]+)?(Deno\.|QUnit\.|t\.)?[fx]?(it|test|specify|scenario|Scenario)(\.[A-Za-z]+)*[ ]*(<.*>)?[ ]*(\(|"")/ && d !~ /^(test|it)\.(before|after|use|extend|setTimeout|slow|info|step|describe)/) || h ~ /@[Tt]est([^A-Za-z]|$)/ || d ~ /^[a-z][A-Za-z0-9]*(Test|It|TestCase)\(""/ || d ~ /^testCase\(/
    if (CLS == "php") return d ~ /function[ ]+test/ || h ~ /#\[[^\]]*Test([^A-Za-z]|$)/ || h ~ /@phptest/ || d ~ /^(it|test|todo)\(/
    if (CLS == "rb") return d ~ /^[fx]?(it|specify|scenario|example|test|should|property)([ (]|$)/ || d ~ /^def[ ]+test_/ || d ~ /^(it_behaves_like|it_should_behave_like|include_examples)[ (]/
    if (CLS == "swift") return d ~ /func[ ]+test/ || h ~ /@Test([^A-Za-z]|$)/ || d ~ /^[fx]?it\(/
    if (CLS == "dart") return d ~ /^(test|testWidgets|blocTest|testGoldens)(<.*>)?\(/
    if (CLS == "ex") return d ~ /^(test|property)[ (]+""/
    if (CLS == "c") return d ~ /^[A-Z_]*(TEST|SCENARIO|SECTION)[A-Z_]*[ ]*\(/
    return 0
}
function isimport(d) { return d ~ /^(package|import|using|use|require|include|namespace|source|set|\.)([ (;]|$)/ || d ~ /^from .* import / || d ~ /^(const|let|var) .*require\(/ || d ~ /^""[;]?$/ }
function skiphead(h, d) {
    return h ~ /@([A-Za-z_]+\.)*(Disabled|Ignore|Ignored|ignore|skip|Skip|wip)([^A-Za-z_]|$)/ || h ~ /(mark|unittest)\.skip([^A-Za-z]|$)/ || h ~ /skip[iI]f\([ ]*[tT]rue/ || h ~ /\.runIf\([ ]*false/ \
        || h ~ /@Test[ ]*\(.*enabled[ ]*=[ ]*false/ || h ~ /\.config[ ]*\(.*enabled[ ]*=[ ]*false/ || (CLS == "cs" && (h ~ /\[([^\]]*[,( ])?(Ignore|Explicit)([^A-Za-z]|$)/ || h ~ /(Skip|Ignore)[ ]*=/)) \
        || h ~ /#\[ignore/ || (CLS == "ex" && h ~ /:skip/) || d ~ /(^|[^A-Za-z0-9_.])(it|test|describe|context|specify|suite|scenario|Scenario)(\.[a-z]+)*\.(skip|todo|fixme)([^A-Za-z]|$)/ \
        || d ~ /(^|[^A-Za-z0-9_.])x(it|test|describe|context|specify|scenario|example|should)[ (.]/ || d ~ /^(todo\(|[PX](It|Describe|Context|Specify|Entry)\()/ \
        || d ~ /[{,(][ ]*(skip|todo|pending):[ ]*(true|"")/ || d ~ /[,(][ ]*:(skip|pending)([^A-Za-z]|$)/ || d ~ /->(skip|todo)\(/ || d ~ /\{[ ]*(t|b|tb|tc)\.Skip/
}
function bodyskip(s) {
    return s ~ /^(return[ ]+)?(t|b|tb|tc|s\.T\(\))\.Skip(f|Now)?\(/ || s ~ /^(return[ ]+|raise[ ]+|throw[ ]+|try[ ]+)*(pytest\.skip|self\.skipTest|unittest\.SkipTest|this\.skip|XCTSkip|((\$this->|self::|static::)markTest(Skipped|Incomplete))|Assert\.(Ignore|Inconclusive))([( ]|$)/ \
        || s ~ /^(test|it)\.(skip|fixme)\([ ]*(true[ ]*[,)]|\))/ || s ~ /^(t|ctx|context|test)\.skip\((""[ ]*)?\)/ || (s ~ /^(skip|pending)([ (]|$)/ && s !~ /([ ]do([ ]|$)|\{)/) || s ~ /^(Assumptions\.|Assume\.)?assumeTrue\([ ]*false/
}
function closer(s) { return s ~ /^([})\]{]|<\/|end([ .)]|$))/ }
function bodyskipped(j,   k, c, first) {
    c = 0; first = -1
    for (k = j + 1; k <= n && c < 6; k++) {
        if (K[k] != "s" && K[k] != "d") continue
        if (I[k] <= I[j]) { if (closer(N[k]) && N[k] !~ /^(\}|end)/) continue; break }
        if (first < 0) first = I[k]
        if (I[k] <= first && bodyskip(N[k])) return 1
        c++
    }
    return 0
}
function hastest(j,   k) { for (k = j + 1; k <= n; k++) { if (K[k] != "s") continue; if (I[k] <= I[j]) { if (closer(N[k])) continue; return 0 } if (TD[k] && !SK[k]) return 1 } return 0 }
function status(i,   d, j, c, live, ci) {
    if (dead) return "skip"
    if (K[i] == "x") return "loose"
    if (K[i] == "c" && codelike(L[i])) return "loose"      # 整个测试被注释掉了
    d = i
    if (K[i] != "s") {
        for (d = i + 1; d <= n && K[d] != "s"; d++) if (K[d] == "c" && codelike(L[d])) return "loose"
        if (d > n) d = 0
    }
    live = 0; ci = I[i]
    if (d && (d == i || !closer(N[d]))) {
        ci = I[d]
        if (SK[d]) return "skip"
        if (TD[d] || (CT[d] && hastest(d))) live = 1
        else if (bodyskip(N[d]) && !ANY) { live = 0 }
    }
    # 往外层找：写在测试体里、用例表里也算；外层整个跳过的不算
    for (j = i - 1; j >= 1 && ci > 0; j--) {
        if (K[j] != "s" || I[j] >= ci || closer(N[j])) continue
        if (SK[j]) return "skip"
        if (TD[j]) live = 1
        ci = I[j]
    }
    return live ? "ok" : "loose"
}
function codelike(s,   t) {
    t = trim(s); sub(/^(\/\/+|\/\*+|\*+|#+|--|;+|%+|"""|\047\047\047)[ \t]*/, "", t); t = plain(t)
    if (ANY) return 0
    if (CLS ~ /^(js|dart|php)$/ && t !~ /\([ ]*""/ && t !~ /^(public |private )?function test/) return 0   # 说明文字里提到 it()
    if ((CLS != "php" && t ~ /^@(Test|test|pytest)/) || t ~ /^\[(Test|Fact)/ || t ~ /^#\[test/) return 1
    t = strip(t); return t != "" && istest("", t)
}
# 这一行打开了跨行的字符串：返回它的收尾符号。里面的内容是数据，不是代码
function openstr(t,   q, p, a, b) {
    if (CLS == "go" || CLS == "js") { t = plain(t); return index(t, "`") ? "`" : "" }
    if (CLS !~ /^(py|jvm|swift|dart|cs|ex)$/) return ""
    while (1) {
        a = index(t, "\"\"\""); b = (CLS == "py" || CLS == "dart") ? index(t, "\047\047\047") : 0
        if (!a && !b) return ""
        if (a && (!b || a < b)) { q = "\"\"\""; p = a } else { q = "\047\047\047"; p = b }
        t = substr(t, p + 3); p = index(t, q); if (!p) return q
        t = substr(t, p + 3)
    }
}
function emit(num, st, soft) { sub(/^0+/, "", num); if (num != "") print "AC-" num "\t" LN "\t" st "\t" soft }
function parse(s, st,   m, a, b, k, sep) {   # 功能ID 后面那一段
    sub(/^([ \t:,_\/#(\[-]|：|，|（|、)*/, "", s)
    if (match(s, /^AC[-_ ]?[0-9]+/)) {
        m = substr(s, 1, RLENGTH); s = substr(s, RLENGTH + 1)
        while (1) {
            a = m; sub(/^[^0-9]*/, "", a)
            if (m !~ /AC-[0-9]+$/ || a ~ /^0+$/ || s ~ /^[A-Za-z0-9]/ || s ~ /^[.-][A-Za-z0-9]/) {
                match(s, /^[A-Za-z0-9.-]*/); sub(/^.*AC/, "AC", m); print m substr(s, 1, RLENGTH) "\t" LN "\tbad\t0"; s = substr(s, RLENGTH + 1); break }
            emit(a, st, 0)
            if (match(s, /^[ \t]*(~|～|到|至|–|—|\.\.)[ \t]*(AC-)?[0-9]+/) || match(s, /^[ \t]*-[ \t]*AC-[0-9]+/)) {
                b = substr(s, 1, RLENGTH); s = substr(s, RLENGTH + 1); sub(/^.*[^0-9]/, "", b)
                for (k = a + 1; k < b + 0 && k < a + 200; k++) emit(k "", st, 0)
                m = "AC-" b; continue
            }
            if (match(s, /^[ \t]*(,|，|、|\/|&|\+|;|；|和|与|and)?[ \t]*AC-[0-9]+/)) { m = substr(s, 1, RLENGTH); sub(/^.*AC-/, "AC-", m); s = substr(s, RLENGTH + 1); continue }
            while (match(s, /^(,|\/|、)[0-9]+/)) {   # AC-1,2 / AC-1/2/3
                b = substr(s, 1, RLENGTH); k = substr(s, RLENGTH + 1); if (k !~ /^([ \t,\/):"\047`]|、|：|$)/) break
                sub(/^.*[^0-9]/, "", b); emit(b, st, 1); s = k
            }
            break
        }
    }
    # 后面的说明里再提到的：PRD 里有就算，没有不当成写错（「支持 AC-3 音轨」）
    while (match(s, /AC-[0-9]+/)) { b = (RSTART > 1) ? substr(s, RSTART - 1, 1) : " "; m = substr(s, RSTART + 3, RLENGTH - 3); s = substr(s, RSTART + RLENGTH); if (b !~ /[A-Za-z0-9_-]/ && s !~ /^([A-Za-z0-9_]|[.-][A-Za-z0-9])/) emit(m, st, 1) }
}
{ sub(/\r$/, ""); L[NR] = $0; n = NR }
END {
    dead = 0; blk = ""; data = ""; acc = ""; od = 0
    for (i = 1; i <= n; i++) {
        t = trim(L[i]); I[i] = indent(L[i])
        if (CLS == "py" && (L[i] ~ /^pytestmark[ ]*=.*mark\.skip([^A-Za-z]|$)/ || L[i] ~ /^pytest\.skip\(.*allow_module_level[ ]*=[ ]*True/)) dead = 1
        if (CLS == "go" && L[i] ~ /^\/\/go:build ignore/) dead = 1
        if (CLS == "js" && L[i] ~ /^test\.(skip|fixme)\([ ]*(true[ ]*[,)]|\))/) dead = 1
        if (data != "") { K[i] = "x"; p = index(t, data); if (p) { q = substr(t, p + length(data)); data = openstr(q); if (od > 0 && data == "") { od += opens(plain(q)); if (od < 0) od = 0 } } continue }
        if (blk != "") { K[i] = "c"; if (CLS == "php" && t ~ /@test([^A-Za-z]|$)/) acc = acc " @phptest"; if (index(t, blk)) blk = ""; continue }
        if (t == "") { K[i] = "b"; if (!od) acc = ""; continue }
        if (od > 0) { K[i] = "d"; x = plain(t); data = openstr(t); if (x !~ /^(#|\/\/)/) { acc = acc " " x; od += opens(x) } continue }
        if (t ~ /^\/\*/) { K[i] = "c"; if (CLS == "php" && t ~ /@test([^A-Za-z]|$)/) acc = acc " @phptest"; p = index(t, "*/"); if (!p) { blk = "*/"; continue } t = trim(substr(t, p + 2)); if (t == "") continue }
        if (CLS == "rb" && t ~ /^=begin/) { K[i] = "c"; blk = "=end"; continue }
        if (CLS == "py" && match(t, /^[rRuUbB]?("""|\047\047\047)/)) { K[i] = "c"; q = substr(t, RLENGTH - 2, 3); if (!index(substr(t, RLENGTH + 1), q)) blk = q; continue }
        if (CLS == "cs" && t ~ /^#/) { K[i] = "c"; if (t ~ /^#if false/) blk = "#endif"; continue }
        if (t ~ /^(\/\/|--|<!--)/ || (t ~ /^#/ && !isdeco(t) && CLS != "cs" && CLS != "c" && CLS != "js") || (t ~ /^;/ && ANY)) { K[i] = "c"; continue }
        x = plain(t); data = openstr(t); if (data != "" && (p = index(x, data == "`" ? "`" : "\"\"\""))) x = substr(x, 1, p - 1)
        if (isdeco(t)) { r = strip(x); if (OPEN) { K[i] = "d"; acc = acc " " x; od = opens(x); if (od < 0) od = 0; continue } if (r == "") { K[i] = "d"; acc = acc " " x; continue } } else r = x
        K[i] = "s"; N[i] = r; H = acc " " x; acc = ""
        TD[i] = istest(H, r); CT[i] = iscont(r); HS[i] = skiphead(H, r) || (CLS == "jvm" && t ~ /^("!|(test|should)\("!)/)
    }
    for (i = 1; i <= n; i++) if (K[i] == "s") SK[i] = HS[i] || ((TD[i] || CT[i]) && bodyskipped(i))
    for (i = 1; i <= n; i++) {
        s = L[i]; if (index(s, FID) == 0) continue
        LN = i; st = ""; mine = 0; seg = ""
        while (match(s, /[FB][0-9][0-9][0-9][0-9][0-9][0-9][0-9][0-9]-[0-9]+/)) {
            tok = substr(s, RSTART, RLENGTH); if (mine) parse(substr(s, 1, RSTART - 1), st)
            s = substr(s, RSTART + RLENGTH); mine = (tok == FID); if (mine && st == "") st = status(i)
        }
        if (mine) parse(s, st)
    }
}
AWK
: > "$TMP/tests.tsv"
case "$STAGE" in requirements|design|fix|refactor|deploy) SCAN=0 ;; *) SCAN=1 ;; esac
if [ "$SCAN" = 1 ]; then
    list() { find "$1" \( -name '.?*' -o -name node_modules -o -name __pycache__ -o -name venv -o -name site-packages \) -prune -o "${@:2}" -print0; }
    ( cd "$ROOT_ABS" && { list . -type f; list . -type l | while IFS= read -r -d '' l; do if [ -d "$l" ]; then list "$l/" -type f; elif [ -f "$l" ]; then printf '%s\0' "$l"; fi; done; } | LC_ALL=C xargs -0 grep -lIF -- "$FID" /dev/null ) > "$TMP/hits" 2>"$TMP/err"
    # 读不了的（数据库数据卷之类）只提示：里面要真有测试，对应的那条会按「没有测试」报出来，不会当成有
    if [ -s "$TMP/err" ]; then echo "扫描测试时有东西读不了，跳过了：$(head -n 1 "$TMP/err")" >> "$TMP/notes"; fi
    in_git=0; git -C "$ROOT_ABS" rev-parse --is-inside-work-tree >/dev/null 2>&1 && in_git=1
    while IFS= read -r p; do
        p="${p#./}"; case "$p" in docs/*) continue ;; esac
        # 构建产物里的旧副本不算：在 git 仓库里看有没有被忽略，不在就按目录名
        case "/$p" in */target/*|*/build/*|*/dist/*|*/out/*|*/bin/*|*/obj/*|*/vendor/*|*/coverage/*)
            if [ "$in_git" = 1 ]; then git -C "$ROOT_ABS" check-ignore -q -- "$p" 2>/dev/null && continue; else continue; fi ;; esac
        cls="$(class_of "$p")"; [ -n "$cls" ] || continue   # 说明文档、数据文件里提到的不算
        any=0; other=""
        case "$cls" in sh|feature) any=1; is_test_name "$p" || is_test_dir "$p" || other=1 ;; esac
        LC_ALL=C awk -v FID="$FID" -v CLS="$cls" -v ANY="$any" -f "$TMP/test.awk" < "$ROOT_ABS/$p" > "$TMP/one" || die "解析 ${p} 失败"
        [ -s "$TMP/one" ] || continue
        # 名字像测试、里面却一个框架写法都没有：自己写断言的脚本，任何代码都算
        if [ "$any" = 0 ] && ! LC_ALL=C awk -F '\t' '$3 != "loose" { f = 1 } END { exit !f }' "$TMP/one" && { is_test_name "$p" || is_test_dir "$p"; } \
            && ! LC_ALL=C grep -qE '(^|[^A-Za-z_])((it|test|describe|scenario)(\.[a-z]+)*[ ]*\(|def test|func Test|function test)|@(Test|test)|#\[(tokio::)?test|\[(Fact|Theory|Test)' "$ROOT_ABS/$p" \
            && LC_ALL=C grep -qiE 'assert|expect|check|exit' "$ROOT_ABS/$p"; then
            LC_ALL=C awk -v FID="$FID" -v CLS="$cls" -v ANY=1 -f "$TMP/test.awk" < "$ROOT_ABS/$p" > "$TMP/one" || die "解析 ${p} 失败"
        fi
        awk -F '\t' -v p="$p" -v other="$other" 'BEGIN { OFS = "\t" } { print p, $1, $2, (other != "" && $3 != "bad" ? "other" : $3), $4 }' "$TMP/one" >> "$TMP/tests.tsv"
    done < <(LC_ALL=C sort -u "$TMP/hits")
fi
jq -R -n '[inputs | split("\t") | {id: .[1], at: "\(.[0]):\(.[2])", st: .[3], soft: (.[4] == "1")}] | unique' "$TMP/tests.tsv" > "$TMP/tests.json" || die "汇总测试失败"
jq -R -n '[inputs]' "$TMP/notes" > "$TMP/notes.json" || die "汇总失败"

RESULT="$(jq -c -n --arg shared "$shared" --arg fid "$FID" --arg stage "$STAGE" --slurpfile v "$TMP/prev.json" --slurpfile p "$TMP/prd.json" --slurpfile t "$TMP/tests.json" --slurpfile notes "$TMP/notes.json" '
    def some($n): if length > $n then (.[0:$n] | join("、")) + " 等 \(length) 处" else join("、") end;
    $v[0] as $prev | $p[0] as $prd | $t[0] as $tests
    | ($stage | IN("requirements", "design", "fix", "refactor", "deploy")) as $doconly
    | ($stage | IN("tdd", "impl", "e2e")) as $early
    | [$prd.ids[] | . as $i | [$tests[] | select(.id == $i)] as $m
        | {id: $i, text: $prd.text[$i], tests: [$m[] | select(.st == "ok") | .at], skip: [$m[] | select(.st == "skip") | .at], loose: [$m[] | select(.st == "loose") | .at], other: [$m[] | select(.st == "other") | .at], manual: $prd.manual[$i], e2e: ($prd.e2e | index([$i]) != null)}
        | . + {state: (if (.tests | length) > 0 then "covered" elif .manual != null then "manual" elif .e2e and $early then "deferred" elif (.skip | length) > 0 then "skipped" else "missing" end)}] as $items
    | [$tests[] | select(.st == "bad" or ((.soft | not) and (.id as $i | $prd.ids | index([$i]) | not)))] as $unknown
    | [$items[] | select($doconly | not) | select(.state == "missing" or .state == "skipped")] as $bad
    # 第一次记：从 requirements 开始，或拿现成 PRD 直接从后面的阶段新建状态。旧版本推进到一半的不记
    | (($prev.enforced or $stage == "requirements" or $stage == "" or ($prev.first and ($prd.ids | length) > 0)) and $shared == "" and ($stage | IN("fix", "refactor", "deploy") | not)) as $on
    | (if ($on | not) then []
       elif $prev.enforced and ($prd.ids | length) == 0 then ["PRD 里带编号的验收标准找不到了（之前记过 \($prev.items | length) 条）。这个功能已经按编号核对，PRD 里至少要有一条「- AC-<数字>：…」"]
       else
         (if ($prd.problems | length) > 0 then ["PRD 的验收标准读不准：\($prd.problems | some(6))"] else [] end)
         + (if $doconly then [] else
             (if ($bad | length) > 0 then ["\($bad | length) 条验收标准没有测试对应：" + ([$bad[] | .id + "（" + (.text | if length > 40 then .[0:40] + "…" else . end) + "）"
                 + (if (.skip | length) > 0 then "，只有跳过的测试 " + .skip[0] elif (.loose | length) > 0 then "，" + .loose[0] + " 标了但没贴着测试（注释下面要直接是测试；用例表放在测试外面的，标到用它的测试上）" elif (.other | length) > 0 then "，" + .other[0] + " 标了但看着不是测试文件" else "" end)] | some(10))
                 + "。补上测试，并紧贴它写一行注释「\($fid) \($bad[0].id)」；确实测不了的，由人在 PRD 那一行注明「（人工验证：<理由>）」"] else [] end)
             + (if ($unknown | length) > 0 then ["测试里标的编号 PRD 里没有：" + ([$unknown[] | "\(.id)（\(.at)）"] | some(6)) + "。写错了就改正，需求删掉了就把测试一起删掉"] else [] end)
           end)
       end) as $why
    | {enforced: $on, total: ($prd.ids | length), ids: $prd.ids, texts: $prd.text, manual: $prd.manual,
       # 新标的、理由变了的、内容换了的都要重新认可；已经有真测试的不算豁免
       new_manual: [$items[] | select(.manual != null and .state != "covered") | .id | select($prev.manual[.] != $prd.manual[.] or $prev.items[.] != $prd.text[.])],
       changed: [$prev.items | to_entries[] | .key as $k | select($prd.text[$k] != null and $prd.text[$k] != .value) | {id: $k, was: .value, now: $prd.text[$k]}],
       removed: [$prev.items | keys[] | select(. as $i | $prd.ids | index([$i]) | not)],
       missing: [$bad[].id], unknown: [$unknown[] | {id, at}], deferred: [$items[] | select($doconly | not) | select(.state == "deferred") | .id], notes: ($notes[0] + (if $on then $prd.hints else [] end)), problems: $prd.problems, items: $items,
       reason: (if ($why | length) > 0 then $why | join("；") else null end)}')" || die "汇总失败"
[ -n "$RESULT" ] || die "汇总失败"

if [ "$TABLE" = 1 ]; then
    # 从标注那一行往下，取这一条测试里的断言。只摘出来给人对照，断言验的是不是这一条由评审判断
    cat > "$TMP/snip.awk" <<'AWK'
function ind(s) { match(s, /^[ \t]*/); s = substr(s, 1, RLENGTH); gsub(/\t/, "    ", s); return length(s) }
function decl(s) {   # 像是声明一个测试、函数或类
    return s ~ /^(await[ ]+)?[A-Za-z_.]*(it|test|describe|context|specify|scenario|suite|should|property|group|Run|Convey|testWidgets)(\.[A-Za-z]+)*(<.*>)?[ ]*(\(|["\047`])/ \
        || s ~ /^(@[^ ]+[ ]+)*((export|pub|public|private|protected|internal|async|static|final|open|override|suspend|default)[ ]+)*(def|func|fun|fn|function|void|class|object|mod|struct)[ ]/ \
        || s ~ /^(@|\[|#\[)/ || s ~ /^(public|private|protected|internal)[ ]/ || s ~ /^["\047`]/ || s ~ /^[A-Z_]*(TEST|SCENARIO|SECTION)[A-Z_]*[ ]*\(/
}
function code(s) { gsub(/\\["\047\\]/, "", s); gsub(/"[^"]*"/, "\"\"", s); gsub(/\047[^\047]*\047/, "\"\"", s); gsub(/`[^`]*`/, "\"\"", s); return s }   # 字符串里的字不算
function isassert(s) { return tolower(s) ~ /assert|expect|should|verify|require[.(]|raises|tobe|check!|\.(errorf?|fatalf?|failnow)\(|(^|[^a-z])fail(ed)?[ (]|(^|[^a-z_])(eq|ne|test|\[\[?|grep|diff|cmp)[ ]/ }
NR < AT { next }
{
    sub(/\r$/, ""); t = $0; sub(/^[ \t]+/, "", t)
    if (t == "") { if (flat && I == 0) exit; next }
    if (doc != "") { if (index(t, doc)) doc = ""; next }
    if (NR > AT && t ~ /[FB][0-9][0-9][0-9][0-9][0-9][0-9][0-9][0-9]-[0-9]+[^A-Za-z0-9]*AC-/ && (head || t !~ /^(\/\/|#|\*|--)/)) exit   # 下一条测试的标注
    if (t ~ /^(\/\/|\/\*|\*|--|<!--)/ || (t ~ /^#/ && t !~ /^#!?\[/)) next
    if (match(t, /^[rRuUbB]?("""|\047\047\047)/)) { q = substr(t, RLENGTH - 2, 3); if (!index(substr(t, RLENGTH + 1), q)) doc = q; if (head) next }   # 文档字符串
    x = code(t)
    if (!head) {
        if (t ~ /^@[A-Za-z_][A-Za-z0-9_.]*(\(.*\))?[ \t]*$/ || t ~ /^#!?\[.*\][ \t]*$/ || t ~ /^\[.*\][ \t]*$/) next
        head = 1; I = ind($0)
        if (decl(t)) {   # 声明那一行只看函数体的部分：名字里的 should、test 不是断言
            if (match(x, /=>|\{|\)[^)]*:[ ]/)) x = substr(x, RSTART + 1); else x = ""
        } else if (I > 0 || x !~ /(\{|\(|:|do)[ \t]*$/) flat = 1      # 标注写在测试体里，或没有缩进结构的脚本
    } else {
        k = ind($0)
        if (flat ? (k < I || (k == I && I > 0 && decl(t) && t !~ /^["\047`]/)) : (k <= I && t !~ /^([{})\]]|end([^A-Za-z]|$))/)) exit
    }
    if (isassert(x)) { gsub(/\t/, " ", t); print t }
}
AWK
    : > "$TMP/snip.tsv"
    while IFS= read -r at; do
        LC_ALL=C awk -v AT="${at##*:}" -f "$TMP/snip.awk" < "$ROOT_ABS/${at%:*}" > "$TMP/one" || die "读 ${at} 的断言失败"
        while IFS= read -r l; do printf '%s\t%s\n' "$at" "$l"; done < "$TMP/one" >> "$TMP/snip.tsv"
    done < <(jq -r '.items[].tests[]' <<< "$RESULT" | LC_ALL=C sort -u)
    jq -R -n '[inputs | index("\t") as $i | {at: .[:$i], code: .[$i + 1:]}] | group_by(.at) | map({(.[0].at): map(.code)}) | add // {}' "$TMP/snip.tsv" > "$TMP/snip.json" || die "汇总断言失败"
    jq -r --slurpfile sn "$TMP/snip.json" '
        def cell: gsub("\\|"; "\\|") | gsub("[\r\n]"; " ");
        def code: (if length > 120 then .[0:120] + "…" else . end) | if test("`") then "`` \(.) ``" else "`\(.)`" end | cell;
        if .total == 0 then "PRD 里没有带编号的验收标准（写成「- AC-1：…」），核对不了测试。" else
        "| 编号 | 内容 | 测试位置 | 断言片段 | 断言验的是不是这一条 |", "|---|---|---|---|---|",
        (.items[] | . as $it | "| \(.id) | \(.text | cell) | " + (
            if .state == "covered" then "\(.tests | join("<br>") | cell) | \([.tests[] as $a | ($sn[0][$a] // []) as $c
                | if ($c | length) == 0 then "没读出断言，打开看" else ($c[0:3] | map(code) | join("<br>")) + (if ($c | length) > 3 then "<br>…另有 \($c | length - 3) 行" else "" end) end] | join("<br>")) | 待核对 |"
            elif .state == "manual" then "人工验证：\(.manual | cell) | — | 待人确认 |"
            elif .state == "skipped" then "只有跳过的测试：\(.skip | join("<br>") | cell) | — | 没测到 |"
            else "没有测试 | — | 没测到 |" end)) end,
        (.unknown[] | "\n· 测试里标的 \(.id)（\(.at)）PRD 里没有"), (.problems[], .notes[] | "\n· " + .)' <<< "$RESULT" || die "输出对照表失败"
    exit 0
fi
if [ -z "$STAGE" ]; then
    jq -r '(.items[] | [.id, ({covered: "有测试", manual: "人工验证", skipped: "只有跳过的测试", missing: "没有测试"}[.state]),
            (if .state == "manual" then .manual else (.tests + .skip) | join("、") end), .text] | @tsv),
        (.unknown[] | [.id, "PRD 里没有", .at, ""] | @tsv), (.problems[] | "· " + .), (.notes[] | "· " + .),
        (if .total == 0 then "PRD 里没有带编号的验收标准（写成「- AC-1：…」），核对不了测试。" else empty end)' <<< "$RESULT"
    exit 0
fi
jq -c 'del(.items, .problems)' <<< "$RESULT"
[ "$(jq -r '.reason == null' <<< "$RESULT")" = true ] || exit 3
exit 0
