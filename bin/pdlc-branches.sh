#!/usr/bin/env bash
# pdlc-branches.sh —— 汇总各分支上的功能进度：同事推到哪一步了、当前分支落后没有、同一功能有没有被两头推进（只读）
#
# 用法：bash pdlc-branches.sh [项目根目录]      （缺省为当前目录）
#
# 读本地分支和远程跟踪分支里提交过的 docs/.pdlc-state/*.json，加上本机各个 worktree 里没提交的改动。
# 不切换分支、不写仓库、不联网：远程分支的内容停在上一次 git fetch，输出里会写明是什么时候。
#
# 同一个功能有几个版本时怎么比新旧（不看时间：各人的时钟和时区对不齐）：
#   1. 一份的内容出现在另一份所在分支的提交历史里 → 它是旧的。这份内容在自己分支上被改走又改回来过
#      （合并后 revert）时，改按 git 合并的规则：从两边的合并基准起它没再变过，才算旧
#   2. 提交历史对不上（squash / rebase 合并过）时：状态机的 history 只追加，一份刚推进完、没有阻塞记录，
#      而且它的 history 是另一份的开头几条 → 它是旧的
#   3. 其余都算分叉：两边各自动过，合并时会冲突。一行一个版本都列出来，由人定留哪一边
#
# 退出码：0 汇总完了 · 1 有功能分叉 · 3 有分支的状态文件读不了，汇总不全 · 2 没法汇总（不是 git 仓库、裸仓库、缺 jq、参数错）
# 兼容 macOS 自带的 bash 3.2 与 jq 1.6。
set -u
export LC_ALL=C
export GIT_ALLOW_PROTOCOL=none      # 任何情况下都不联网（部分克隆缺对象时 git 会自己去取）
export GIT_OPTIONAL_LOCKS=0

die() { echo "pdlc-branches: $1" >&2; exit 2; }
case "${1:-}" in
    -h|--help) sed -n '2,16p' "$0" | sed 's/^# \{0,1\}//' >&2; exit 0 ;;
    -*) die "未知参数：$1" ;;
esac
[ $# -le 1 ] || die "只接受一个参数：项目根目录"
ROOT="${1:-.}"
[ -d "$ROOT" ] || die "没有这个目录：${ROOT}"
command -v git >/dev/null 2>&1 || die "缺 git"
command -v jq >/dev/null 2>&1 || die "缺 jq（macOS: brew install jq · Windows: winget install jqlang.jq）"
# Windows 上 jq.exe 默认输出 CRLF；-b 让它输出 LF，不认 -b 的老版本保持原样
_JQ_BIN="$(command -v jq)"
if "$_JQ_BIN" -b -n 1 >/dev/null 2>&1; then jq() { "$_JQ_BIN" -b "$@"; }; fi
"$_JQ_BIN" -n -e '1 | IN(1)' >/dev/null 2>&1 || die "jq 版本太老（$("$_JQ_BIN" --version 2>&1 | head -n 1)），需要 1.6 及以上（版本已是 1.6 以上的，检查 ~/.jq 有没有语法错误）"

g() { git -C "$ROOT" -c core.quotePath=false -c log.showSignature=false -c log.showRoot=true -c log.diffMerges=separate "$@"; }
[ "$(g rev-parse --is-inside-work-tree 2>/dev/null)" = true ] || die "${ROOT} 不在能用的 git 工作区里，没有分支可汇总（$(g rev-parse --is-inside-work-tree 2>&1 | head -n 1 | sed 's/^false$/是裸仓库或 .git 目录/')）"
DIR=docs/.pdlc-state
PREFIX="$(g rev-parse --show-prefix)"      # 项目根可能是仓库的子目录
TAB="$(printf '\t')"
US="$(printf '\037')"                      # 输出行的分隔：制表符连着出现时 read 会把空字段吃掉

TMP="$(mktemp -d "${TMPDIR:-/tmp}/pdlc-branches.XXXXXX")" || die "无法创建临时目录"
trap 'rm -rf "$TMP"' EXIT
: > "$TMP/items"; : > "$TMP/bad"; : > "$TMP/revs"; : > "$TMP/names"; : > "$TMP/reverted"; mkdir "$TMP/blob" "$TMP/tree"
bad() { printf '%s\t%s\t%s\n' "$1" "$2" "$3" >> "$TMP/bad"; }        # 在哪 文件 原因

# 与体检脚本同一条规则：_ 前缀是索引，statusline.json 是配置
is_state() { case "$1" in _*|statusline.json) return 1 ;; *.json) return 0 ;; esac; return 1; }

# 取出一个 blob 并判断能不能拿来比较，每个内容只做一次。类型不对的字段不猜，整份算读不了
load_blob() {    # load_blob <对象名> [文件，给了就从文件取]
    [ -e "$TMP/blob/$1" ] && return
    if [ -n "${2:-}" ]; then cat "$2" > "$TMP/blob/$1" 2>/dev/null; else g cat-file blob "$1" > "$TMP/blob/$1" 2>/dev/null; fi
    jq -s -e 'length == 1 and (.[0] | type == "object"
        and (.current_stage | type == "string" and length > 0)
        and (.history | type == "array" and all(.[]; type == "object"))
        and (.next_step | type == "string" or type == "null")
        and (.last_phase_result | type == "null" or (type == "object" and (.ok | type) == "boolean")))' "$TMP/blob/$1" >/dev/null 2>&1 \
        && : > "$TMP/blob/$1.ok"
}

# ---------- 分支 ----------
g for-each-ref --format='%(refname)%09%(refname:short)%09%(symref)' refs/heads refs/remotes > "$TMP/refs" 2> "$TMP/referr" || die "读不出分支列表"
while IFS= read -r l; do bad "分支列表" "-" "git 报告：${l}"; done < "$TMP/referr"
awk -F'\t' '$3 == "" { print $1 "\t" $2 }' "$TMP/refs" > "$TMP/names"     # 有 symref 的是 origin/HEAD 这类别名
HEAD_REF="$(g symbolic-ref -q HEAD || true)"
# 分离头指针（CI、git checkout <提交>）：检出的提交不在分支列表里，补上
if [ -z "$HEAD_REF" ] && g rev-parse -q --verify 'HEAD^{commit}' >/dev/null 2>&1; then HEAD_REF=HEAD; printf 'HEAD\tHEAD\n' >> "$TMP/names"; fi

# 本机的其它 worktree：序号  目录  HEAD（分支名或提交）
own="$(cd "$ROOT" && cd "$(git rev-parse --git-dir)" && pwd -P)"; common="$(cd "$ROOT" && cd "$(git rev-parse --git-common-dir)" && pwd -P)"
here="$(cd "$(g rev-parse --show-toplevel)" 2>/dev/null && pwd -P)"
: > "$TMP/wts"; gone=""; i=0; w=""
g worktree list --porcelain > "$TMP/wtl" 2>/dev/null; echo >> "$TMP/wtl"
while IFS= read -r l; do
    case "$l" in
        "worktree "*) w="${l#worktree }"; wh=""; det=0; i=$((i + 1)) ;;
        "HEAD "*) wh="${l#HEAD }" ;;
        "branch "*) wh="${l#branch }" ;;
        detached) det=1 ;;
        bare) w="" ;;
        "") [ -n "$w" ] || continue
            lab="worktree ${w##*/}"
            # 第一条是主检出；当前就在主检出里时跳过（子模块、--separate-git-dir 列出来的路径不是工作目录，不能靠路径认）
            if [ "$i" = 1 ] && [ "$own" = "$common" ]; then w=""; continue; fi
            if [ ! -d "$w" ]; then gone="$gone${gone:+、}$w"; w=""; continue; fi
            top="$(cd "$w" 2>/dev/null && pwd -P)"
            if [ -z "$top" ] || [ "$(cd "$(git -C "$w" rev-parse --show-toplevel 2>/dev/null || echo /dev/null)" 2>/dev/null && pwd -P)" != "$top" ]; then
                bad "$lab" "-" "进不去这个 worktree 的目录，没提交的进度没算"; w=""; continue
            fi
            if [ "$top" != "$here" ]; then
                case "$wh" in *[!0]*) ;; *) wh="" ;; esac       # 还没有提交时是全 0
                [ "$det" = 0 ] || [ -z "$wh" ] || printf '%s\t%s（分离头指针）\n' "$wh" "$lab" >> "$TMP/names"
                printf '%s\t%s\t%s\n' "$i" "$wh" "$w" >> "$TMP/wts"
            fi
            w="" ;;
    esac
done < "$TMP/wtl"
sort -u "$TMP/names" > "$TMP/one" && awk -F'\t' '!($1 in s) { s[$1] = 1; print }' "$TMP/one" > "$TMP/names"

# 一次问出每个分支上状态目录的对象名，内容相同的目录只读一次
cut -f1 "$TMP/names" | P="${PREFIX}${DIR}" awk '{ print $0 ":" ENVIRON["P"] }' | g cat-file --batch-check='%(objectname) %(objecttype)' > "$TMP/dirs" 2>/dev/null
[ "$(grep -c '' "$TMP/dirs")" = "$(grep -c '' "$TMP/names")" ] || die "读不出各分支的状态目录"
paste "$TMP/names" "$TMP/dirs" > "$TMP/refdirs"
while IFS="$TAB" read -r ref short obj; do
    case "$obj" in
        *" tree") t="${obj%% *}" ;;
        *) # 没有这个目录，或对象不在本地（部分克隆）：再问一次，分清是哪种
           if ! g ls-tree --full-tree "$ref" "${PREFIX}${DIR}" > "$TMP/one" 2>/dev/null \
               || ! g ls-tree --full-tree "$ref" "${PREFIX}docs" > "$TMP/two" 2>/dev/null; then bad "$short" "-" "读不出这个分支的文件列表"
           elif [ -s "$TMP/one" ] || grep -q '^1[26]0000 ' "$TMP/two"; then bad "$short" "-" "状态目录的内容不在本地，或不是普通目录（符号链接、子模块）"; fi
           continue ;;
    esac
    if [ ! -e "$TMP/tree/$t" ]; then
        g ls-tree --full-tree "$t" > "$TMP/tree/$t" 2>/dev/null || : > "$TMP/tree/$t.err"
    fi
    [ ! -e "$TMP/tree/$t.err" ] || { bad "$short" "-" "读不出这个分支的文件列表"; continue; }
    while IFS="$TAB" read -r meta name; do
        case "$name" in *\") bad "$short" "$name" "文件名里有特殊字符"; continue ;; esac
        is_state "$name" || continue
        case "$meta" in 100*) ;; *) bad "$short" "$name" "不是普通文件"; continue ;; esac
        o="${meta##* }"; load_blob "$o"
        if [ -e "$TMP/blob/$o.ok" ]; then printf '%s\t%s\t%s\n' "$name" "$o" "$ref"
        else bad "$short" "$name" "不是合法的状态文件（或对象不在本地）"; fi
    done < "$TMP/tree/$t" >> "$TMP/items"
done < "$TMP/refdirs"

# ---------- 工作区：当前的记作 @0，本机其它 worktree 记作 @1、@2… 只收和它自己 HEAD 不一样的 ----------
hist_blobs() { local f="$1"; shift; g log --full-history -m --raw --no-abbrev --no-renames -O/dev/null --format= "$@" -- "$DIR/$f" 2>/dev/null | awk '{ print $4 }' | sort -u; }

scan_wt() {    # scan_wt <记号> <项目根> <HEAD 提交，空 = 还没有提交> <叫法>
    local tok="$1" top="$2" head="$3" label="$4" d f name h cur
    d="$top/$DIR"
    if [ -d "$d" ] && { [ ! -r "$d" ] || [ ! -x "$d" ]; }; then bad "$label" "-" "状态目录没有读取权限"; return; fi
    for f in "$d"/*.json; do
        [ -e "$f" ] || [ -L "$f" ] || continue
        name="${f##*/}"; is_state "$name" || continue
        if [ ! -f "$f" ] || [ ! -r "$f" ] || ! h="$(git -C "$top" hash-object -- "$DIR/$name" 2>/dev/null)"; then
            bad "$label" "$name" "读不了"; continue
        fi
        cur=""; [ -z "$head" ] || cur="$(awk -F'\t' -v n="$name" -v o="$h" -v r="$head" '$1 == n && $2 == o && $3 == r { print 1; exit }' "$TMP/items")"
        # 和自己的 HEAD 一样：别的 worktree 不用再记，当前工作区记一笔
        if [ -n "$cur" ]; then [ "$tok" != @0 ] || printf '%s\t%s\t%s\n' "$name" "$h" "$tok" >> "$TMP/items"; continue; fi
        load_blob "$h" "$f"
        if [ ! -e "$TMP/blob/$h.ok" ]; then bad "$label" "$name" "不是合法的状态文件"; continue; fi
        # 改回了自己历史里的旧版：不是新进度，不参与比较，只记一笔
        if [ -n "$head" ] && hist_blobs "$name" "$head" | grep -q "^$h\$"; then
            [ "$tok" != @0 ] || echo "$name" >> "$TMP/reverted"; continue
        fi
        # 和某个分支上的一样（从那里拷来的）就算那一版；都不是，才是在 HEAD 上新改出来的
        if [ -n "$head" ] && ! awk -F'\t' -v n="$name" -v o="$h" '$1 == n && $2 == o { f = 1 } END { exit !f }' "$TMP/items"; then
            printf '%s\t%s\t%s\n' "$name" "$h" "$head" >> "$TMP/revs"
        fi
        printf '%s\t%s\t%s\n' "$name" "$h" "$tok" >> "$TMP/items"
    done
}
scan_wt @0 "$ROOT" "$HEAD_REF" "工作区"
# 没检出到工作区的（sparse-checkout）不是删了：按 HEAD 那版算
g ls-files -t -- "$DIR" 2>/dev/null | sed -n 's/^S .*\///p' > "$TMP/sparse"
while IFS= read -r name; do
    [ ! -e "$ROOT/$DIR/$name" ] || continue
    awk -F'\t' -v n="$name" -v r="$HEAD_REF" '$1 == n && $3 == r { print n "\t" $2 "\t@0"; exit }' "$TMP/items" > "$TMP/one"
    cat "$TMP/one" >> "$TMP/items"
done < "$TMP/sparse"

while IFS="$TAB" read -r i wh w; do
    [ -n "$w" ] || { w="$wh"; wh=""; }                # 没有提交的 worktree：空字段会被 read 吃掉
    lab="worktree ${w##*/}"
    printf '@%s\t%s（没提交）\n' "$i" "$lab" >> "$TMP/names"
    scan_wt "@$i" "$w/${PREFIX%/}" "$wh" "$lab"
done < "$TMP/wts"

# ---------- 每个版本一行 JSON：{file, blob, refs, anc:[提交历史里出现过的内容], back:<改走又改回来过>, under:[按合并基准比它新的内容], s:<状态>} ----------
sort -u "$TMP/items" > "$TMP/items.s"
# 一个版本一行：文件  内容  在哪些分支（空格分隔）
awk -F'\t' '{ k = $1 "\t" $2; if (k != p) { if (NR > 1) print p "\t" r; p = k; r = $3 } else r = r " " $3 } END { if (NR) print p "\t" r }' "$TMP/items.s" > "$TMP/vers"
cut -f1 "$TMP/vers" | uniq -d > "$TMP/multi"      # 只有一个版本的功能不用查历史
shallow=0; [ ! -s "$common/shallow" ] || shallow=1
if [ "$shallow" = 1 ]; then while IFS= read -r name; do bad "浅克隆" "$name" "有几个版本，提交历史不全，谁新谁旧说不准"; done < "$TMP/multi"; fi

holders() { awk -F'\t' -v n="$1" -v b="$2" '$1 == n && $2 == b { print $3 }' "$TMP/items.s" "$TMP/revs" | grep -v '^@' | sort -u; }
# 每个含 X 的分支，都能找到一个含 Y 的分支，从两者的合并基准起 X 没变过
unchanged_since_base() {    # <文件> <X> <Y>
    local x y m good
    holders "$1" "$3" > "$TMP/hy"
    while IFS= read -r x; do
        good=0
        while IFS= read -r y; do
            m="$(g merge-base "$x" "$y" 2>/dev/null)" || continue
            if [ "$(g rev-parse -q --verify "$m:${PREFIX}$DIR/$1" 2>/dev/null)" = "$2" ]; then good=1; break; fi
        done < "$TMP/hy"
        [ "$good" = 1 ] || return 1
    done < "$TMP/hx"
}
while IFS="$TAB" read -r name blob vrefs; do
    : > "$TMP/anc"; : > "$TMP/under"; back=false
    if grep -qxF -- "$name" "$TMP/multi"; then
        holders "$name" "$blob" > "$TMP/hx"
        if [ -s "$TMP/hx" ]; then
            g log --stdin --full-history -m --raw --no-abbrev --no-renames -O/dev/null --format= -- "$DIR/$name" < "$TMP/hx" > "$TMP/log" 2>/dev/null \
                || bad "提交历史" "$name" "读不全（对象不在本地），谁新谁旧说不准"
            awk '{ print $4 }' "$TMP/log" | sort -u > "$TMP/anc"
            if awk -v b="$blob" '$3 == b { f = 1 } END { exit !f }' "$TMP/log"; then
                back=true
                awk -F'\t' -v n="$name" -v b="$blob" '$1 == n && $2 != b { print $2 }' "$TMP/items.s" | sort -u > "$TMP/others"
                while IFS= read -r o; do ! unchanged_since_base "$name" "$blob" "$o" || echo "$o" >> "$TMP/under"; done < "$TMP/others"
            fi
        fi
    fi
    jq -c --arg file "$name" --arg blob "$blob" --arg refs "$vrefs" --rawfile anc "$TMP/anc" --rawfile under "$TMP/under" --argjson back "$back" '
        def lines: split("\n") | map(select(length > 0));
        {file: $file, blob: $blob, refs: ($refs | split(" ")), anc: ($anc | lines), under: ($under | lines), back: $back, s: .}' "$TMP/blob/$blob" || die "读 ${name} 出错"
done < "$TMP/vers" > "$TMP/all.jsonl"

# 输出（\037 分隔）：文件  分叉(0/1)  这版在工作区  这版在 HEAD  工作区有这个功能  HEAD 有这个功能  名称  阶段  下一步  状态  在哪（空格分隔）
jq -r -s --arg head "$HEAD_REF" '
    def clean: tostring | gsub("[\t\r\n\u0000-\u001f]+"; " ") | gsub("\\|"; "\\|");
    def b: if . then "1" else "0" end;
    def lpr: .last_phase_result // {};
    def who_is: [.feature_name, .created_at];
    # 刚推进完、没有阻塞记录：阶段和 history 末条对得上，最后一次结果是成功（或旧文件没记）
    def tidy: (.history | length) > 0 and lpr.ok != false
        and (.history[-1].stage as $l | $l != null and (.current_stage == $l or .current_stage == "\($l)_done"));
    def same($a; $b): ($a | who_is) == ($b | who_is) and $a.history == $b.history and $a.current_stage == $b.current_stage
        and $a.next_step == $b.next_step and ($a | lpr) == ($b | lpr);
    def prefix($a; $b): ($a | who_is) == ($b | who_is) and ($a | tidy) and $b.history[0:($a.history | length)] == $a.history
        and ((($b.history | length) > ($a.history | length)) or ($b | tidy | not));
    def older0($x; $y): if $x.back then any($x.under[]; . == $y.blob) else ($x.blob as $o | any($y.anc[]; . == $o)) end;
    # 互相都说对方旧：说不准，不算谁旧
    def older($x; $y): older0($x; $y) as $p | older0($y; $x) as $q
        | if $p or $q then $p and ($q | not) else ($x.back or $y.back | not) and prefix($x.s; $y.s) end;
    def status:
        (.next_step // "") as $n | .current_stage as $c
        | if ($c == "ship_done" or $c == "deploy_done") then
              (if lpr.ok == false then "已发布，之后阻塞：" + ((lpr.blocked_reason // "没写原因") | clean) else "已发布" end)
          elif ($c | endswith("_done")) then "已走完（是否发布未知）"
          elif lpr.ok == false then "阻塞：" + ((lpr.blocked_reason // "没写原因") | clean)
          elif $n == "pdlc-ship" then "待发布"
          else "进行中" end;
    group_by(.file)[]
    | . as $v
    | [$v[] | . as $x | select(any($v[]; . as $y | $y.blob != $x.blob and older($x; $y)) | not)] as $top
    # 「比谁旧」不一定能传递：丢掉的每一份都得真的比留下的某一份旧，否则补回来（也兜住互相绕成一圈、全丢光的情况）
    | [$v[] | . as $x | select(any($top[]; .blob == $x.blob) or (any($top[]; . as $y | older($x; $y)) | not))]
    # 只差 relations 之类的并成一个版本
    | reduce .[] as $x ([]; . as $acc
        | ([range(0; $acc | length) | select(same($acc[.].s; $x.s))] | first) as $k
        | if $k == null then . + [$x] else .[$k].refs += $x.refs end)
    | . as $front
    | (any($v[].refs[]; . == "@0")) as $w | (any($v[].refs[]; . == $head)) as $h
    | $front[]
    | [ .file, (($front | length) > 1 | b), (any(.refs[]; . == "@0") | b), (any(.refs[]; . == $head) | b), ($w | b), ($h | b),
        ((.s.feature_name // "") | clean), (.s.current_stage | clean), ((.s.next_step // "") | clean), (.s | status),
        (.refs | unique | join(" ")) ] | join("\u001f")
' "$TMP/all.jsonl" > "$TMP/rows" || die "比较各分支的状态时出错"

# 在哪：当前分支排第一；本地和远程同名、内容又一样的只写本地；最多写 3 个
show_refs() {
    printf '%s\n' "$1" | tr ' ' '\n' | awk -F'\t' -v head="$HEAD_REF" '
        NR == FNR { nm[$1] = $2; next }
        $0 == "@0" { wt = 1; next }
        { r[++n] = $0; if ($0 == head) cur = 1; x = $0; if (sub(/^refs\/heads\//, "", x)) loc[x] = 1 }
        END {
            for (i = 1; i <= n; i++) {
                if (r[i] == head) continue
                y = r[i]; if (sub(/^refs\/remotes\/[^\/]*\//, "", y) && (y in loc)) continue
                a[++m] = nm[r[i]]
            }
            out = cur ? "当前分支" : (wt ? "工作区（没提交）" : "")
            for (i = 1; i <= m && i <= 3; i++) out = out (out == "" ? "" : "、") a[i]
            if (m > 3) out = out " 等 " m " 个"
            gsub(/\|/, "\\|", out); print out
        }' "$TMP/names" -
}

# 谁提交的：最后一次改这个文件的提交。浅克隆里查到边界上的提交时不算数——它只是历史被截断的地方
who() {
    local ref="" c x
    for x in $1; do case "$x" in @*) ;; *) ref="$x"; break ;; esac; done
    [ -n "$ref" ] || { echo "—"; return; }
    c="$(g log -1 --date=short --format='%H %an %cd' "$ref" -- "$DIR/$2" 2>/dev/null)"
    if [ -z "$c" ] || { [ "$shallow" = 1 ] && grep -q "^${c%% *}" "$common/shallow"; }; then echo "不明"; else echo "${c#* }"; fi
}

# 上次 git fetch 的时间：每个 worktree 各有一份 FETCH_HEAD，取最近的；空的是 fetch 失败留下的，不算
ft=""; last=0
for d in "$own" "$common"; do
    [ -s "$d/FETCH_HEAD" ] || continue
    m="$(stat -c %Y "$d/FETCH_HEAD" 2>/dev/null || stat -f %m "$d/FETCH_HEAD" 2>/dev/null)"
    case "$m" in ''|*[!0-9]*) continue ;; esac
    if [ "$m" -gt "$last" ]; then last="$m"; ft="$(date -d "@$m" '+%Y-%m-%d %H:%M' 2>/dev/null || date -r "$m" '+%Y-%m-%d %H:%M' 2>/dev/null)"; fi
done
nf="$(cut -d "$US" -f1 "$TMP/rows" | sort -u | grep -c .)"
nl="$(grep -c '^refs/heads/' "$TMP/names")"; nr="$(grep -c '^refs/remotes/' "$TMP/names")"
echo "各分支的功能进度：读了 ${nl} 个本地分支、${nr} 个远程分支，共 ${nf} 个功能"
if [ "$nr" -gt 0 ]; then
    echo "（远程分支的内容停在上次 git fetch：${ft:-时间不明}；要看最新的先 git fetch。同事没推送的进度看不到）"
else
    echo "（没有远程跟踪分支：只看得到本机的分支，要看同事的进度先 git fetch）"
fi
for r in $(g remote); do
    g config --get-all "remote.$r.fetch" 2>/dev/null | grep -q 'refs/heads/\*:' || echo "（⚠️ 远程 ${r} 没有配置成取全部分支（多半是单分支克隆），git fetch 也拿不到别的分支：先运行 git remote set-branches ${r} '*'，再 git fetch）"
done
[ "$shallow" = 0 ] || echo "（⚠️ 这是浅克隆，提交历史不全：最后提交可能写「不明」，删过的功能看不出来，几个版本谁新谁旧也说不准。补全用 git fetch --unshallow）"

[ -z "$gone" ] || echo "（⚠️ 这些 worktree 的目录找不到了，里面没提交的进度没算：${gone}。确实删掉了的，用 git worktree prune 清掉记录）"

quiet=0; behind=0; absent=0; reverted=0; body=""
while IFS="$US" read -r file fork inw inh hasw hash name stage next status refs; do
    # 已发布、当前分支也有、没分叉的不占表，只计数
    if [ "$fork$inw$inh" = 011 ] && [ "$status" = "已发布" ]; then quiet=$((quiet + 1)); continue; fi
    if [ "$inw" = 1 ]; then
        if [ "$inh" = 1 ]; then rel="已是最新"; else rel="已是最新（没提交）"; fi
    elif grep -q "^工作区${TAB}\(${file}\|-\)${TAB}" "$TMP/bad"; then rel="工作区这份读不了"
    elif [ "$inh" = 1 ]; then
        if grep -qxF -- "$file" "$TMP/reverted"; then rel="工作区改回了旧版"; reverted=$((reverted + 1)); else rel="工作区里删了"; fi
    elif [ "$hasw$hash" != 00 ]; then rel="当前分支落后"; [ "$fork" = 1 ] || behind=$((behind + 1))
    elif [ -n "$HEAD_REF" ] && [ -n "$(g log -1 --diff-filter=D --format=%h "$HEAD_REF" -- "$DIR/$file" 2>/dev/null)" ]; then rel="当前分支删过"
    else rel="当前分支没有"; [ "$fork" = 1 ] || absent=$((absent + 1)); fi
    if [ "$fork" = 1 ]; then case "$inw$inh" in 00) rel="⚠️ 分叉" ;; *) rel="⚠️ 分叉（当前分支是这版）" ;; esac; fi
    line="|"
    for c in "${file%.json}" "$name" "$stage" "$next" "$status" "$(show_refs "$refs")" "$(who "$refs" "$file")" "$rel"; do
        line="$line ${c:-—} |"
    done
    body="${body}${line}
"
done < "$TMP/rows"
forks="$(awk -F'\037' '$2 == 1 { print $1 }' "$TMP/rows" | sort -u | grep -c .)"

if [ -n "$body" ]; then
    echo ""
    echo "| 功能 | 名称 | 阶段 | 下一步 | 状态 | 在哪 | 最后提交 | 和当前分支比 |"
    echo "|---|---|---|---|---|---|---|---|"
    printf '%s' "$body"
fi
echo ""
[ "$quiet" = 0 ] || echo "- 另有 ${quiet} 个已发布的功能，当前分支已是最新，没列"
[ "$absent" = 0 ] || echo "- ${absent} 个功能当前分支没有：在别的分支上做，还没合进来"
[ "$behind" = 0 ] || echo "- ${behind} 个功能当前分支落后：接着做之前先把那个分支合进来，不要在旧状态上推进"
[ "$reverted" = 0 ] || echo "- ${reverted} 个功能工作区里是旧版本，当前分支提交过更新的：确认是不是误改"
[ "$forks" = 0 ] || echo "- ⚠️ ${forks} 个功能分叉：两边各自动过，合并时状态文件多半会冲突。先商量留哪一边，另一边的阶段重跑，不要手工拼 history"
if [ -s "$TMP/bad" ]; then
    echo "- ⛔ 读不了、没算进来的（汇总不全）："
    awk -F'\t' '!seen[$0]++ { printf "  - %s：%s%s\n", $1, ($2 == "-" ? "" : $2 "，"), $3 }' "$TMP/bad"
    exit 3
fi
[ "$nf" != 0 ] || echo "- 没有任何分支提交过 ${PREFIX}${DIR}/ 下的状态文件"
[ "$forks" = 0 ] || exit 1
exit 0
