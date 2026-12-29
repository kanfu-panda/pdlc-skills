#!/usr/bin/env bash
# pdlc-docs.sh —— 只读：PRD / 设计文档在下游产物做出来之后有没有被改过
#
# 用法：bash pdlc-docs.sh <功能ID> [--stage <阶段短名>] [--produced a,b] [项目根]
#       bash pdlc-docs.sh <功能ID> --diff [项目根]     打印改了什么（旧内容从 git 历史里按哈希找）
#       bash pdlc-docs.sh --all [项目根]               逐个检查未发布的功能，每行：功能ID<TAB>说明
#
# 基准是状态文件 history 里的 docs_fingerprint（pdlc-advance.sh 每次推进时写）。实现 / 评审 / E2E / 发版比的是
# 「最后一次做测试或代码时照着的那一版」，不是最后一次记的那一版——否则重跑一次设计就把改动洗掉了。规则只有一条：
# 已经有东西照着这份文档做出来了，文档再改就拦（blocking=true）。
#   准备写测试（tdd）：设计已经做了 → PRD 改了拦；测试还没写 → 设计改了不拦。测试已经写过 → 都拦
#   准备实现 / 评审 / E2E / 发版（impl / review / e2e / ship）：PRD、设计改了都拦
#   登记过需求变更（--change）、还没重做测试 → 实现 / 评审 / E2E / 发版都拦
#   其它阶段（requirements / design / fix / refactor / deploy）：不拦
# 没有基准的旧功能不比对（baseline=false），下次推进起才有。
#
# 哪些文档算这个功能的：docs/01_requirements/ 与 docs/02_design/ 下，history 里记过的产物，加上文件名或所在目录名以功能ID开头的。
# 不算：design-system/、别的未发布功能的状态文件也记过的（多个功能共用）、文件名带别的功能ID的。认不出的 --produced 写法在 stderr 提示。
# 哈希前去掉行尾 CR（Windows 检出会变成 CRLF）和整行就是一条「<!-- 关系: … -->」注释的行（/pdlc-relate 维护）；
# 含 NUL 的（图片、UTF-16）按原始字节算。内容不变只是改名，不算改动。
# history 里不是对象的条目按体检的老规矩忽略；history 或指纹本身的类型不对就是读不准，退出 2。
#
# --stage requirements / design 时顺带看文档是不是整篇写了两遍（dup）：两个追溯头由 pdlc-advance.sh 拦，同名的一级标题只提醒。代码块里的不算。
#
# stdout（比对）：一行 JSON {"baseline":…,"blocking":…,"changed":[{"path","kind":"prd|design","change":"modified|deleted|added"}],"now":{路径:哈希}|null,"reason":…}
# 退出码：0 不拦（没改，或改了但下游还没做）· 3 拦 · 2 无法判断（缺工具、状态文件或文档读不了）
#         --all：0 都没有 · 3 有功能要处理 · 2 有功能判断不了（仍列出其余的）
# 兼容 macOS 自带的 bash 3.2 与 jq 1.6。
set -u
unset CDPATH

die() { echo "pdlc-docs: $1" >&2; exit 2; }
need() { [ $# -ge 2 ] && [ -n "$2" ] || die "$1 需要一个值"; case "$2" in --*) die "$1 需要一个值（后面紧跟的是另一个选项「$2」）" ;; esac; }

FID=""; STAGE=""; PRODUCED=""; INDEX=""; ROOT="."; MODE=check; NPOS=0
while [ $# -gt 0 ]; do
    case "$1" in
        --stage)    need "$@"; STAGE="$2"; shift 2 ;;
        --produced) need "$@"; PRODUCED="$2"; shift 2 ;;
        --index)    need "$@"; INDEX="$2"; shift 2 ;;   # 只给 --all 自己用：各功能记过的文档，免得每个功能都重读一遍全部状态文件
        --diff)     MODE="diff"; shift ;;
        --all)      MODE=all; shift ;;
        -h|--help)  sed -n '3,7p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
        -*)         die "未知参数：$1" ;;
        *)          NPOS=$((NPOS + 1))
                    if [ "$MODE" = all ] && [ "$NPOS" = 1 ]; then ROOT="$1"
                    elif [ "$NPOS" = 1 ]; then FID="$1"
                    elif [ "$NPOS" = 2 ] && [ "$MODE" != all ]; then ROOT="$1"
                    else die "多余的参数「$1」"; fi
                    shift ;;
    esac
done

command -v jq >/dev/null 2>&1 || die "缺 jq，判断不了文档有没有改过"
# Windows 上 jq.exe 默认输出 CRLF，-b 让它输出 LF（其它平台是空操作，不认 -b 的保持原样）
_JQ_BIN="$(command -v jq)"
if "$_JQ_BIN" -b -n 1 >/dev/null 2>&1; then jq() { "$_JQ_BIN" -b "$@"; }; fi
"$_JQ_BIN" -n -e '1 | IN(1)' >/dev/null 2>&1 || die "jq 版本太老（$("$_JQ_BIN" --version 2>&1 | head -n 1)），需要 1.6 及以上"
if command -v shasum >/dev/null 2>&1; then sha() { shasum -a 256; }
elif command -v sha256sum >/dev/null 2>&1; then sha() { sha256sum; }
else die "缺 shasum / sha256sum，算不了文档的哈希"; fi

ROOT_ABS="$(cd "$ROOT" 2>/dev/null && pwd -P)" || die "项目根「${ROOT}」不存在"
ROOT_LOG="$(cd "$ROOT" && pwd)"
STATE_DIR="$ROOT_ABS/docs/.pdlc-state"

# 未发布的功能各记过哪些文档：每行 功能ID<TAB>路径。已发布的不算，它的文档不再有人盯，归后来的功能
build_index() {
    local f id
    for f in "$STATE_DIR"/[FB][0-9]*.json; do
        [ -f "$f" ] || continue
        id="${f##*/}"; id="${id%.json}"
        jq -r --arg id "$id" 'select((.current_stage // "" | tostring | endswith("_done")) | not) | .history | arrays | .[] | objects
            | ((select(.stage | IN("requirements", "prd", "design")) | .produced | arrays | .[]), (.docs_fingerprint | objects | keys[])) | strings
            | select(startswith("docs/")) | "\($id)\t\(.)"' "$f" 2>/dev/null
    done | LC_ALL=C sort -u
}

# ─── --all ───
if [ "$MODE" = all ]; then
    [ -z "$STAGE$PRODUCED" ] || die "--all 不接 --stage / --produced"
    [ -d "$STATE_DIR" ] || exit 0
    SELF="${0//\\//}"; rc_all=0
    IDX="$(mktemp)" || die "建不了临时文件"
    trap 'rm -f "$IDX"' EXIT
    build_index > "$IDX"
    for f in "$STATE_DIR"/*.json; do
        [ -f "$f" ] || continue
        id="${f##*/}"; id="${id%.json}"
        case "$id" in _*|statusline) continue ;; esac
        case "$(jq -r '.current_stage // "" | tostring' "$f" 2>/dev/null)" in *_done) continue ;; esac
        out="$(bash "$SELF" "$id" --index "$IDX" "$ROOT_ABS" 2>&1)"; rc=$?
        case "$rc" in
            0) ;;
            3) printf '%s\t%s\n' "$id" "$(jq -r .reason <<< "$out")"; [ "$rc_all" = 0 ] && rc_all=3 ;;
            *) printf '%s\t判断不了：%s\n' "$id" "${out#pdlc-docs: }"; rc_all=2 ;;
        esac
    done
    exit "$rc_all"
fi

case "$STAGE" in ""|requirements|design|tdd|impl|review|e2e|ship|deploy|fix|refactor) ;; *) die "--stage「${STAGE}」不是阶段短名" ;; esac
case "$FID" in *$'\n'*) die "功能ID 里不能有换行" ;; esac
printf '%s' "$FID" | grep -qE '^[FB][0-9]{8}-([0-9]{6}|[0-9]{2})$' || die "功能ID「${FID}」不合法（F/B<YYYYMMDD>-<HHMMSS>）"
STATE="$STATE_DIR/$FID.json"
TMP="$(mktemp -d)" || die "建不了临时目录"
trap 'rm -rf "$TMP"' EXIT
if [ -f "$STATE" ]; then
    jq -e -s 'length == 1 and (.[0] | type) == "object"' "$STATE" >/dev/null 2>&1 || die "${STATE} 读不了，或不是单个合法的 JSON 对象"
    cat "$STATE" > "$TMP/state.json"
else
    [ "$MODE" = check ] && [ -n "$STAGE" ] || die "${STATE} 不存在"
    echo '{}' > "$TMP/state.json"
fi
jq -e '(.history | type | IN("null", "array")) and ((.history // []) | length == 0 or any(.[]; type == "object")) and ([.history[]? | objects | .docs_fingerprint
    | select(. != null and ((type != "object") or any(.[]; (type != "string") or (test("^sha256:[0-9a-f]{64}$") | not))))] | length == 0)' "$TMP/state.json" >/dev/null 2>&1 \
    || die "${STATE} 的 history 或 docs_fingerprint 形态不对，判断不了文档有没有改过"
if [ -z "$STAGE" ]; then
    STAGE="$(jq -r '{"pdlc-design": "design", "pdlc-tdd": "tdd", "pdlc-implement": "impl", "pdlc-review": "review", "pdlc-ship": "ship"}[.next_step // "" | tostring]
        // (if .next_step == "pdlc-deploy" then "deploy" elif ([.history[]? | objects | .stage | select(IN("tdd", "impl", "review", "e2e"))] | length) > 0 then "review" else "deploy" end)' "$TMP/state.json" 2>/dev/null)"
    [ -n "$STAGE" ] || die "${STATE} 的 history 读不准"
fi

# ─── 哈希 ───
# 含 NUL 的不按行处理：BSD awk 遇到 NUL 会丢掉那一行后面的内容，改了也看不出来
is_text() { [ "$(LC_ALL=C tr -dc '\000' < "$1" | wc -c | tr -d ' ')" = 0 ]; }
normalize() {  # normalize <文件> → stdout
    if is_text "$1"; then LC_ALL=C awk '{ sub(/\r$/, "") } /^<!-- 关系(:|：)[^>]*-->[ \t]*$/ { next } { print }' < "$1"; else cat "$1"; fi
}
# 带 sha256: 前缀：光秃秃的 64 位十六进制跟在「…-api.md」后面，gitleaks 会当成 API 密钥，拦下用户的提交
hash_of() { normalize "$1" | sha | awk '{ print "sha256:" $1 }'; }

# ─── 这个功能的文档清单 ───
# 别的未发布功能也记过的文档：共用的，改了说不清是为谁改的
OTHERS="$TMP/others"
if [ -n "$INDEX" ]; then cat "$INDEX"; else build_index; fi | awk -F '\t' -v me="$FID" '$1 != me { print $2 }' > "$OTHERS"
# ID 后面不能再跟数字：老式的 F20260101-10 不能认领 F20260101-101010 的文档
own_id() { case "/$1" in */"$FID"|*/"$FID"/*|*/"$FID"[!0-9]*) return 0 ;; esac; return 1; }
keep_doc() {
    case "$1" in docs/01_requirements/*|docs/02_design/*) ;; *) return 1 ;; esac
    case "/$1" in */../*|*/design-system/*|*/.*) return 1 ;; esac
    case "$1" in *$'\n'*|*$'\t'*) return 1 ;; esac
    own_id "$1" && return 0
    printf '%s' "${1##*/}" | grep -qE '^[FB][0-9]{8}-([0-9]{6}|[0-9]{2})' && return 1   # 文件名带的是别的功能的ID
    ! grep -qxF -- "$1" "$OTHERS"
}
ROOT_WIN="$(cd "$ROOT" && pwd -W 2>/dev/null)"   # Git for Windows 才有 -W：C:/… 形式
clean_path() {  # 绝对路径、反斜杠、多余的 / 和 ./ 规范成相对项目根
    local p="$1"
    [ -f "$ROOT_ABS/$p" ] || p="${p//\\//}"
    while :; do case "$p" in *//*) p="${p//\/\///}" ;; */./*) p="${p//\/.\///}" ;; *) break ;; esac; done
    case "$p" in "$ROOT_ABS"/*) p="${p#"$ROOT_ABS"/}" ;; "$ROOT_LOG"/*) p="${p#"$ROOT_LOG"/}" ;; esac
    [ -z "$ROOT_WIN" ] || case "$p" in "$ROOT_WIN"/*) p="${p#"$ROOT_WIN"/}" ;; esac
    while :; do case "$p" in ./*) p="${p#./}" ;; *) break ;; esac; done
    printf '%s' "${p%/}"
}
# 列出目录里的文件和软链（指向文件的软链后面用 -f 认）。不用 find -L：软链成环时 GNU find 报错、BSD find 会把同一份文档换条路径再算一遍。
# 目录名后加 /：目录本身是软链时跟进去
list_files() { ( cd "$ROOT_ABS" && find "$1/" \( -type f -o -type l \) ) | sed 's|//*|/|g'; return "${PIPESTATUS[0]}"; }
expand() {  # 文件原样；目录展开成里面的文件（存放各功能文档的分类目录不展开）
    if [ -d "$ROOT_ABS/$1" ]; then
        case "$1" in docs/02_design/api|docs/02_design/database|docs/02_design/architecture|docs/02_design/ui-ux|docs/01_requirements/prd) ;;
            docs/01_requirements/?*|docs/02_design/?*) list_files "$1" 2>/dev/null ;; esac
    else printf '%s\n' "$1"; fi
}
# 只认写 PRD / 设计的阶段列的产物：实现时顺带列的旧设计不算这个功能新写的
jq -r '.history | arrays | .[] | objects | (select(.stage | IN("requirements", "prd", "design")) | .produced | arrays | .[]), (.docs_fingerprint | objects | keys[]) | strings' "$TMP/state.json" > "$TMP/known"
: > "$TMP/cand"
while IFS= read -r p; do
    [ -n "$p" ] || continue
    p="$(clean_path "$p")"; [ -z "$p" ] || expand "$p" >> "$TMP/cand"
done < "$TMP/known"
printf '%s\n' "$PRODUCED" | tr ',' '\n' | sed 's/^ *//; s/ *$//' > "$TMP/given"
while IFS= read -r raw; do
    case "$raw" in *01_requirements*|*02_design*) ;; *) continue ;; esac
    p="$(clean_path "$raw")"; expand "$p" > "$TMP/one"; hit=0
    while IFS= read -r q; do [ -f "$ROOT_ABS/$q" ] && keep_doc "$q" && { printf '%s\n' "$q" >> "$TMP/cand"; hit=1; }; done < "$TMP/one"
    [ "$hit" = 0 ] || continue
    case "$p" in */design-system/*|*/design-system) continue ;; esac
    if grep -qxF -- "$p" "$OTHERS"; then echo "· 「${raw}」别的未发布功能也在用，算共用文档，改了不会拦" >&2
    else echo "· --produced 里的「${raw}」没跟踪，以后改了发现不了：要写成相对项目根的文件路径（docs/02_design/…），且文件名不带别的功能ID" >&2; fi
done < "$TMP/given"
for d in docs/01_requirements docs/02_design docs/01_requirements/prd docs/02_design/api docs/02_design/database docs/02_design/architecture docs/02_design/ui-ux; do
    [ -d "$ROOT_ABS/$d" ] || continue
    # 分类目录只在自己是软链时单独扫，否则上一级已经扫到了
    case "$d" in docs/*/*) [ -L "$ROOT_ABS/$d" ] || continue ;; esac
    list_files "$d" > "$TMP/one" || die "${d} 下有目录或文件读不了"
    while IFS= read -r p; do own_id "$p" && printf '%s\n' "$p"; done < <(grep -F -- "$FID" "$TMP/one") >> "$TMP/cand"
done
: > "$TMP/now.tsv"
add_now() {  # add_now <路径>
    local h
    [ -r "$ROOT_ABS/$1" ] || die "${1} 读不了，判断不了有没有改过"
    h="$(hash_of "$ROOT_ABS/$1")"
    [ "${#h}" = 71 ] || die "${1} 的哈希没算出来"
    printf '%s\t%s\n' "$1" "$h" >> "$TMP/now.tsv"
}
while IFS= read -r p; do
    keep_doc "$p" && [ -f "$ROOT_ABS/$p" ] || continue
    add_now "$p"
done < <(LC_ALL=C sort -u "$TMP/cand")
# 本次要比的那一份基准
jq --arg stage "$STAGE" --arg mode "$MODE" '
    def built: IN("tdd", "impl", "implement", "implementation", "review", "e2e", "feature");
    def fp: .docs_fingerprint | select(type == "object");
    [(.history | arrays | .[]) | select(type == "object")] as $h
    | ([$h[] | fp] | last) as $latest
    | ([$h[] | select(.stage | built) | fp] | last) as $made   # 最后一次做测试 / 代码时照着的那一版
    | ([$h | to_entries[] | select(.value.change | type == "object") | .key] | last // -1) as $ck
    | ([$h | to_entries[] | select(.value.stage | built) | .key] | last // -1) as $bk
    | if ($stage | IN("impl", "review", "e2e", "ship")) or ($mode == "diff" and $ck > $bk) then $made // $latest else $latest end
    ' "$TMP/state.json" > "$TMP/base.json" || die "读基准失败"
# 基准里有、现在找不到的：同一类文档里有没有内容一样、只是换了名字的（新名字不带功能ID时上面扫不到）
jq -r '. // {} | to_entries[] | "\(.key)\t\(.value)"' "$TMP/base.json" > "$TMP/old.tsv"
: > "$TMP/drop"
while IFS=$'\t' read -r p want; do
    keep_doc "$p" || { printf '%s\n' "$p" >> "$TMP/drop"; continue; }   # 后来成了共用的：两边都不比
    [ ! -f "$ROOT_ABS/$p" ] || continue
    cut -f2 "$TMP/now.tsv" | grep -xF -- "$want" >/dev/null && continue   # 已经有一份内容一样的
    top="${p#docs/}"; top="docs/${top%%/*}"
    [ -d "$ROOT_ABS/$top" ] || continue
    while IFS= read -r q; do
        if [ ! -f "$ROOT_ABS/$q" ] || [ ! -r "$ROOT_ABS/$q" ] || ! keep_doc "$q"; then continue; fi
        [ "$(hash_of "$ROOT_ABS/$q")" = "$want" ] && { add_now "$q"; break; }
    done < <(list_files "$top" 2>/dev/null)
done < "$TMP/old.tsv"
jq -R -n '[inputs | split("\t") | {key: .[0], value: .[1]}] | from_entries' "$TMP/now.tsv" > "$TMP/now.json" || die "汇总哈希失败"
jq -R -n '[inputs]' "$TMP/drop" > "$TMP/drop.json" || die "汇总哈希失败"

# ─── 有没有整篇写了两遍 ───
: > "$TMP/dup.tsv"
case "$MODE$STAGE" in checkrequirements|checkdesign)
    while IFS=$'\t' read -r p _; do
        case "$p" in *.md|*.markdown) is_text "$ROOT_ABS/$p" || continue ;; *) continue ;; esac
        LC_ALL=C awk '
            { sub(/\r$/, ""); if (NR == 1) sub(/^\357\273\277/, ""); L[NR] = $0 }
            function fence(s,   t) { t = s; sub(/^[ \t>]*/, "", t); if (t !~ /^(```|~~~)/) return ""; match(t, /^(`+|~+)/); REST = substr(t, RLENGTH + 1); if (t ~ /^`/ && REST ~ /`/) return ""; return substr(t, 1, RLENGTH) }
            END {
                for (i = 1; i <= NR; i++) {
                    f = fence(L[i])
                    if (f != "") {   # 没有收尾的不当代码块，免得把后面重复的内容藏起来
                        for (j = i + 1; j <= NR; j++) { g = fence(L[j]); if (g != "" && substr(g, 1, length(f)) == f && REST ~ /^[ \t]*$/) break }
                        if (j <= NR) { i = j; continue }
                    }
                    if (L[i] ~ /<!--/ && L[i] !~ /-->/) {   # 跨行的注释，同样要有收尾；注释里不能套注释，下一个「单独一行的 -->」才算
                        for (j = i + 1; j <= NR; j++) if (L[j] ~ /-->/ && L[j] !~ /<!--/) break
                        if (j <= NR) { i = j; continue }
                    }
                    if (L[i] ~ /^ ? ? ?<!--[ \t]*PDLC-TRACE[ \t]*-->[ \t]*$/) h++
                    else if (L[i] ~ /^ ? ? ?#[ \t]+[^ \t]/) { t = L[i]; sub(/^ *#[ \t]+/, "", t); sub(/[ \t]+#*[ \t]*$/, "", t); gsub(/\t/, " ", t); if (!(t in c)) ord[++n] = t; c[t]++ }
                }
                if (h > 1) print "head\t" h "\t"
                for (i = 1; i <= n; i++) if (c[ord[i]] > 1) print "title\t" c[ord[i]] "\t" ord[i]
            }' < "$ROOT_ABS/$p" > "$TMP/one" || die "解析 ${p} 失败"
        while IFS= read -r l; do printf '%s\t%s\n' "$p" "$l"; done < "$TMP/one" >> "$TMP/dup.tsv"
    done < "$TMP/now.tsv" ;;
esac
jq -R -n '[inputs | split("\t") | {path: .[0], what: .[1], count: (.[2] | tonumber), title: (.[3] // "")}]' "$TMP/dup.tsv" > "$TMP/dup.json" || die "汇总重复检查失败"

# ─── 比对 ───
RESULT="$(jq -c --slurpfile n "$TMP/now.json" --slurpfile drop "$TMP/drop.json" --slurpfile base "$TMP/base.json" --slurpfile dup "$TMP/dup.json" --arg stage "$STAGE" '
    def kind: if startswith("docs/01_requirements/") then "prd" else "design" end;
    def zh: {modified: "改过", deleted: "找不到了：删了，或没提交、这个工作目录里看不到", added: "新增"}[.];
    $n[0] as $now
    | [(.history | if type == "array" then .[] else empty end) | select(type == "object")] as $h
    | def built: IN("tdd", "impl", "implement", "implementation", "review", "e2e", "feature");
    def fp: .docs_fingerprint | select(type == "object");
    ([$h[] | fp] | last) as $latest
    | ($base[0]
       | if . == null then null else with_entries(select(.key as $k | $drop[0] | index([$k]) | not)) end) as $old
    | (if $old == null then [] else
        ([$old | to_entries[] | .key as $k | select($now | has($k) | not)]) as $gone
        | ([$now | to_entries[] | .key as $k | select($old | has($k) | not)]) as $new
        | [$old | to_entries[] | .key as $k | .value as $v | select($now | has($k)) | select($now[$k] != $v) | {path: $k, kind: ($k | kind), change: "modified", was: $v}]
          # 同一类文档、内容一样、只是换了路径：改名，不算改动
          + [$gone[] | . as $g | select([$new[] | select(.value == $g.value and (.key | kind) == ($g.key | kind))] | length == 0) | {path: .key, kind: (.key | kind), change: "deleted", was: .value}]
          + [$new[] | . as $a | select([$gone[] | select(.value == $a.value and (.key | kind) == ($a.key | kind))] | length == 0) | {path: .key, kind: (.key | kind), change: "added"}]
      end) as $changed
    # 最后一次写 PRD / 设计之后，又走过哪些阶段
    | ([$h | to_entries[] | select(.value.stage == "requirements" or .value.stage == "prd" or .value.stage == "design")] | last) as $doc
    | ([$h[(if $doc then $doc.key + 1 else 0 end):][] | .stage | select(built)] | length > 0) as $built
    | ([$h | to_entries[] | select(.value.change | type == "object") | .key] | last // -1) as $ck
    | ([$h | to_entries[] | select(.value.stage | built) | .key] | last // -1) as $bk
    # 登记过变更、还没按它重做
    | (if $ck <= $bk then false elif ($stage | IN("impl", "review", "e2e", "ship")) then true
       else $stage == "tdd" and .next_step == "pdlc-design" and $doc.key == $ck end) as $pending
    | (if ($stage | IN("impl", "review", "e2e", "ship")) then $changed
       elif $stage == "tdd" then (if $built then $changed elif ($doc.value.stage // "") == "design" then [$changed[] | select(.kind == "prd")] else [] end)
       else [] end) as $hit
    | {baseline: ($old != null), blocking: (($hit | length > 0) or $pending), pending: $pending, changed: $changed,
       now: (if ($now | length) > 0 then $now elif $latest != null then {} else null end),
       reason: (if $pending then "登记过需求变更（\($h[$ck].change.summary // "")），还没从 \(if (.next_step | IN("pdlc-design", "pdlc-tdd")) then .next_step else $h[$ck].change.next // "pdlc-tdd" end) 重做"
           elif ($hit | length) == 0 then null else
           "\([$hit[] | "\(.path)（\(.change | zh)）"] | join("、"))：照它做出来的\(if $stage == "tdd" and ($built | not) then "设计" else "测试 / 代码" end)可能已经对不上" end)}
    | if ($stage | IN("requirements", "design")) then . + {dup: $dup[0]} else . end
    ' "$TMP/state.json")" || die "比对失败"
[ -n "$RESULT" ] || die "比对失败"

if [ "$MODE" = check ]; then
    printf '%s\n' "$RESULT"
    [ "$(jq -r '.blocking | tostring' <<< "$RESULT")" = true ] && exit 3
    exit 0
fi

# ─── --diff ───
PENDING="$(jq -r '[.history[]? | objects] as $h | ([$h | to_entries[] | select(.value.change | type == "object")] | last) as $c
    | if $c == null then "" elif any($h[$c.key + 1:][]; .stage | IN("tdd", "impl", "implement", "implementation", "review", "e2e", "feature")) then ""
      else "登记过需求变更（\($c.value.change.summary // "")），下游还没重做。下面是和下游照着的那一版的差别：" end' "$TMP/state.json")"
[ -z "$PENDING" ] || printf '%s\n' "$PENDING"
[ "$(jq -r '.baseline | tostring' <<< "$RESULT")" = true ] || { echo "这个功能还没有记过文档指纹（旧版本推进的），看不出改了什么。"; exit 0; }
[ "$(jq -r '.changed | length' <<< "$RESULT")" != 0 ] || { echo "PRD 和设计文档与上次推进时一致。"; exit 0; }
IN_GIT=0; git -C "$ROOT_ABS" rev-parse --is-inside-work-tree >/dev/null 2>&1 && IN_GIT=1
while IFS=$'\t' read -r change path want; do
    # 不写成 $(case …)：bash 3.2 解析不了双引号里的它
    case "$change" in modified) label="改过" ;; deleted) label="找不到了" ;; *) label="新增" ;; esac
    echo "=== ${path}（${label}）"
    [ "$change" != added ] || continue
    found=""
    if [ "$IN_GIT" = 1 ]; then
        # 暂存区里的那一版，再往回翻提交历史；哈希对得上才算找到，不拿「上一次提交」凑数
        for rev in "" $(git -C "$ROOT_ABS" log -n 300 --format=%H --all -- "$path" 2>/dev/null); do
            git -C "$ROOT_ABS" show "$rev:./$path" > "$TMP/old.raw" 2>/dev/null || continue
            [ "$(hash_of "$TMP/old.raw")" = "$want" ] && { found=1; break; }
        done
    fi
    if [ -z "$found" ]; then echo "（看不到旧内容：上次推进时的那一版没有提交到 git）"; continue; fi
    if ! is_text "$TMP/old.raw"; then echo "（不是文本文件，不展示差异）"; continue; fi
    normalize "$TMP/old.raw" > "$TMP/old"
    if [ -f "$ROOT_ABS/$path" ]; then normalize "$ROOT_ABS/$path" > "$TMP/new"; else : > "$TMP/new"; fi
    diff -u "$TMP/old" "$TMP/new" | sed '1,2d'
done < <(jq -r '.changed[] | [.change, .path, (.was // "-")] | @tsv' <<< "$RESULT")
exit 0
