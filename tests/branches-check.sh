#!/usr/bin/env bash
# bin/pdlc-branches.sh 回归测试：在临时 git 仓库里造分支，不碰本仓库、不联网。
# 脚本在用户机器上直接跑，必须兼容 macOS 自带的 bash 3.2——有 /bin/bash 就用它跑。
set -uo pipefail
cd "$(dirname "$0")/.." || exit 1
BIN="$PWD/bin"
BASH_BIN=bash; [ -x /bin/bash ] && BASH_BIN=/bin/bash
command -v jq >/dev/null 2>&1 || { echo "⚠️  jq 未安装，无法运行——这不算通过" >&2; exit 1; }

pass=0; fail=0
ok() { pass=$((pass + 1)); echo "  ✓ $1"; }
bad() { fail=$((fail + 1)); echo "  ✗ $1"; }
eq() { if [ "$2" = "$3" ]; then ok "$1"; else bad "$1（期望「$2」，实际「$3」）"; fi; }
has() { case "$3" in *"$2"*) ok "$1" ;; *) bad "$1（输出里没有「$2」）"; printf '%s\n' "$3" | sed 's/^/      /' ;; esac; }
hasnt() { case "$3" in *"$2"*) bad "$1（输出里不该有「$2」）"; printf '%s\n' "$3" | sed 's/^/      /' ;; *) ok "$1" ;; esac; }

TMP="$(mktemp -d)"; trap 'rm -rf "$TMP"' EXIT
# 不受用户 git 配置影响
export GIT_CONFIG_GLOBAL="$TMP/gitconfig" GIT_CONFIG_NOSYSTEM=1 HOME="$TMP"
printf '[user]\n\tname = 甲\n\temail = a@example.com\n[init]\n\tdefaultBranch = main\n[commit]\n\tgpgsign = false\n' > "$GIT_CONFIG_GLOBAL"

SD=docs/.pdlc-state
repo() { R="$TMP/$1"; mkdir -p "$R/$SD"; git -C "$R" init -q; git -C "$R" symbolic-ref HEAD refs/heads/main; echo x > "$R/README"; git -C "$R" add README; git -C "$R" commit -qm init; }
# st <ID> <名称> <下一步|null> <ok|blocked:原因> <done_at> <阶段>... —— 每个阶段一条 history，最后一个是 current_stage；
# 阶段可写成「阶段@时间」，不写时间就用 <done_at>
st() {
    local id="$1" name="$2" next="$3" res="$4" at="$5"; shift 5; mkdir -p "$R/$SD"
    jq -n --arg id "$id" --arg name "$name" --arg next "$next" --arg res "$res" --arg at "$at" --args '
        ($ARGS.positional | map(split("@") | {stage: .[0], done_at: (.[1] // $at)})) as $h
        | {feature_id: $id, feature_name: $name, created_at: "2026-01-01T10:00:00+08:00", current_stage: ($h | last | .stage), history: $h,
           next_step: (if $next == "null" then null else $next end),
           last_phase_result: (if $res == "ok" then {stage: ($h | last | .stage), ok: true, blocked_reason: null, at: ($h | last | .done_at)}
                               else {stage: "x", ok: false, blocked_reason: ($res | sub("^blocked:"; "")), at: $at} end)}' "$@" > "$R/$SD/$id.json"
}
ci() { git -C "$R" add -A && git -C "$R" -c user.name="${2:-甲}" commit -qm "$1"; }
co() { git -C "$R" checkout -q "$@"; }
br() { "$BASH_BIN" "$BIN/pdlc-branches.sh" "${1:-$R}" 2>"$TMP/err"; }
row() { printf '%s\n' "$out" | grep "^| $1 "; }
A=F20260101-100000; B=F20260101-110000; C=F20260101-120000; D=F20260101-130000
T1=2026-01-01T10:00:00+08:00; T2=2026-01-02T10:00:00+08:00; T3=2026-01-03T10:00:00+08:00

echo "Test: 落后、没有、已是最新"
repo basic
st $A login pdlc-design ok $T1 "requirements@$T1"; st $B order pdlc-design ok $T1 "requirements@$T1"; ci base
co -b feat/login; st $A login pdlc-tdd ok $T2 "requirements@$T1" "design@$T2"; st $C 'pay|pal' pdlc-design ok $T2 "requirements@$T2"; ci b 乙
co main
out="$(br)"; rc=$?
eq "没有分叉、都读得了：退出 0" 0 "$rc"
has "落后：显示最新那版的阶段、分支和提交的人" "| login | design | pdlc-tdd | 进行中 | feat/login | 乙 " "$(row $A)"
has "落后：点明当前分支落后" "当前分支落后" "$(row $A)"
eq "旧版本不单独占一行" 1 "$(row $A | grep -c .)"
has "两边一样：已是最新" "| 当前分支、feat/login | 甲 " "$(row $B)"
has "只在别的分支上的功能" "当前分支没有" "$(row $C)"
has "名称里的 | 转义，不切坏表格" 'pay\|pal' "$(row $C)"
git -C "$R" branch 'a|b' feat/login; has "分支名里的 | 转义" 'a\|b' "$(br)"; git -C "$R" branch -qD 'a|b'
has "没有远程分支时说明看不到同事的进度" "没有远程跟踪分支" "$out"
co feat/login; out="$(br)"
has "站在新的那个分支上：已是最新" "| 当前分支 | 乙 " "$(row $A)"
hasnt "站在新的那个分支上：不说落后" "落后" "$out"
co main
eq "只读：工作区和分支都没变" "main:" "$(git -C "$R" symbolic-ref --short HEAD):$(git -C "$R" status --short)"

echo "Test: 工作区没提交的改动"
st $B order pdlc-tdd ok $T2 "requirements@$T1" "design@$T2"
out="$(br)"; has "没提交的进度也算，注明没提交" "| 工作区（没提交） | — | 已是最新（没提交） |" "$(row $B)"
rm "$R/$SD/$B.json"; out="$(br)"; has "工作区里删了、分支上还有" "工作区里删了" "$(row $B)"
git -C "$R" checkout -q -- .
co feat/login; git -C "$R" show "main:$SD/$A.json" > "$R/$SD/$A.json"; out="$(br)"
has "工作区改回旧版：说清楚，不说当前分支落后" "| 当前分支 | 乙 " "$(row $A | grep 工作区改回了旧版)"
git -C "$R" checkout -q -- .; echo '{' > "$R/$SD/$A.json"; out="$(br)"
has "工作区这份坏了：不说成删了" "工作区这份读不了" "$(row $A)"
git -C "$R" checkout -q -- .; co main
git -C "$R" worktree add -q "$TMP/wt2" -b loop; R0="$R"; R="$TMP/wt2"; st $B order pdlc-tdd ok $T2 "requirements@$T1" "design@$T2"; R="$R0"
out="$(br)"; has "别的 worktree 里没提交的进度也读" "| design | pdlc-tdd | 进行中 | worktree wt2（没提交） |" "$(row $B)"
has "别的 worktree 更新：当前分支落后" "当前分支落后" "$(row $B)"
mv "$TMP/wt2" "$TMP/wt3"; out="$(br)"; has "worktree 的目录不见了：提示没算" "目录找不到了" "$out"; mv "$TMP/wt3" "$TMP/wt2"
if [ "$(id -u)" != 0 ]; then chmod 000 "$TMP/wt2"; br >/dev/null; eq "worktree 没权限：退出 3" 3 "$?"; chmod 755 "$TMP/wt2"; fi
git -C "$TMP/wt2" checkout -q --detach; git -C "$TMP/wt2" commit -qam det; out="$(br)"; rc=$?
eq "别的 worktree 分离头指针上提交的进度：不误报分叉" "0 1" "$rc $(row $B | grep -c '分离头指针')"
git -C "$R" worktree remove --force "$TMP/wt2"; git -C "$R" branch -qD loop
git -C "$R" sparse-checkout set --no-cone '/README' 2>/dev/null; out="$(br)"
hasnt "sparse-checkout 没检出：不说成删了" "删了" "$out"; git -C "$R" sparse-checkout disable
if [ "$(id -u)" != 0 ]; then chmod 000 "$R/$SD"; br >/dev/null; eq "状态目录没权限：退出 3" 3 "$?"; chmod 755 "$R/$SD"; fi

echo "Test: 分叉"
repo fork
st $A login pdlc-design ok $T1 "requirements@$T1"; ci base
co -b x; st $A login pdlc-tdd ok $T2 "requirements@$T1" "design@$T2"; ci x 乙
co -b y main; st $A login pdlc-tdd ok $T3 "requirements@$T1" "design@$T3"; ci y 丙
out="$(br)"; rc=$?
eq "两个分支各自推进过：退出 1" 1 "$rc"
eq "分叉：两个版本各一行，共同的旧版本不列" 2 "$(row $A | grep -c '⚠️ 分叉')"
has "分叉：标出当前分支是哪一版" "| 当前分支 | 丙 " "$(row $A | grep 当前分支是这版)"
has "分叉：提醒不要手工拼 history" "不要手工拼 history" "$out"
co main; out="$(br)"; rc=$?
eq "当前分支是旧版本、另外两个分支分叉：照样退出 1" 1 "$rc"
repo block
st $A login pdlc-design ok $T1 "requirements@$T1"; ci base
co -b x; st $A login pdlc-tdd ok $T2 "requirements@$T1" "design@$T2"; ci x
co main; st $A login pdlc-design "blocked:等产品确认" $T3 "requirements@$T1"; ci m
out="$(br)"; rc=$?
eq "一边推进了、另一边后来又阻塞：两边各动过，算分叉" 1 "$rc"
has "阻塞原因写出来" "阻塞：等产品确认" "$out"
repo block2
st $A login pdlc-design ok $T1 "requirements@$T1"; ci base
st $A login pdlc-design "blocked:等产品确认" $T2 "requirements@$T1"; ci blk
co -b x; st $A login pdlc-tdd ok $T3 "requirements@$T1" "design@$T3"; ci x; co main
out="$(br)"; rc=$?
eq "阻塞之后在新分支上接着推进：阻塞那版是旧的，不算分叉" 0 "$rc"
has "阻塞之后接着推进：当前分支落后" "当前分支落后" "$(row $A)"
repo same-history
st $A login pdlc-design ok $T1 "requirements@$T1"; ci base
co -b x; st $A login pdlc-design "blocked:缺环境" $T2 "requirements@$T1"; ci x
co main; out="$(br)"; rc=$?
eq "history 一样、另一边多一次没推进成功：取晚的那份" 0 "$rc"
has "history 一样时取晚的：显示阻塞" "阻塞：缺环境" "$(row $A)"
st $A login pdlc-design "blocked:等 DBA" $T3 "requirements@$T1"; ci z
out="$(br)"; rc=$?
eq "同一基线、两边各自阻塞：算分叉，不按时间丢掉一边" "1 2" "$rc $(row $A | grep -c 分叉)"
has "两边的阻塞原因都在（早的）" "缺环境" "$out"; has "两边的阻塞原因都在（晚的）" "等 DBA" "$out"

echo "Test: 对不上的旧文件、撞 ID、revert"
repo legacy
st $A login pdlc-design ok $T1 "requirements@$T1"; ci base; co -b o; co main
jq '.history = [] | .current_stage = "review" | .next_step = "pdlc-ship"' "$R/$SD/$A.json" > "$TMP/r"; git -C "$R" rm -q "$SD/$A.json"; git -C "$R" commit -qm rm
co --orphan alone; git -C "$R" rm -rqf . ; mkdir -p "$R/$SD"; cp "$TMP/r" "$R/$SD/$A.json"; ci alone
out="$(br)"; rc=$?
eq "history 没跟上阶段（手写、旧文件）：不判成旧版本" 1 "$rc"
repo collide; co -b o; st $A login pdlc-design ok $T1 "requirements@$T1"; ci o2; co main; st $A payment pdlc-tdd ok $T1 "requirements@$T1" "design@$T1"; ci m2
out="$(br)"; rc=$?; eq "两个不同功能撞了同一个 ID：两行都列，算分叉" "1 2" "$rc $(row $A | grep -c .)"
repo revert; st $A login pdlc-design ok $T1 "requirements@$T1"; ci base
co -b f; st $A login pdlc-tdd ok $T2 "requirements@$T1" "design@$T2"; ci f; co main; git -C "$R" merge -q --no-ff -m m f
git -C "$R" revert -m 1 --no-edit HEAD >/dev/null; out="$(br)"; rc=$?
eq "合并后又 revert：按 git 的规则 main 是最新，不建议再合一次" "0 0 1" "$rc $(printf '%s' "$out" | grep -c '先把那个分支合进来') $(row $A | grep -c '| 当前分支 |.*已是最新')"
co f; st $A login pdlc-implement ok $T3 "requirements@$T1" "design@$T2" "tdd@$T3"; ci f2; co main; out="$(br)"; rc=$?
eq "revert 之后原分支接着推进：git merge 会冲突，算分叉" 1 "$rc"
git -C "$R" branch stale main~2 2>/dev/null; br >/dev/null; eq "另有没动过的旧分支也停在同一版：照样算分叉" 1 "$?"
repo cycle; for k in a b c; do st $A login pdlc-design "blocked:$k" $T1 "requirements@$T1"; mv "$R/$SD/$A.json" "$TMP/$k.json"; done
for pr in ca ab bc; do co -b "o$pr" main; mkdir -p "$R/$SD"; cp "$TMP/${pr%?}.json" "$R/$SD/$A.json"; ci 1; cp "$TMP/${pr#?}.json" "$R/$SD/$A.json"; ci 2; done
out="$(br)"; rc=$?; eq "几个版本互相绕成一圈：全列出来，不会一个都不剩" "1 3" "$rc $(row $A | grep -c .)"
repo copied; st $A login pdlc-design ok $T1 "requirements@$T1"; ci base
co -b x; st $A login pdlc-tdd ok $T2 "requirements@$T1" "design@$T2"; ci x1; st $A login pdlc-implement ok $T3 "requirements@$T1" "design@$T2" "tdd@$T3"; ci x2
co main; st $A login pdlc-design "blocked:等确认" $T2 "requirements@$T1"; ci m; git -C "$R" show "x~1:$SD/$A.json" > "$R/$SD/$A.json"
out="$(br)"; rc=$?; eq "工作区拷来对方的旧版：盖不住 HEAD 和对方的分叉" "1 1" "$rc $(printf '%s' "$out" | grep -c 等确认)"
git -C "$R" checkout -q -- .
repo cfg; git -C "$R" checkout -q --orphan r2; st $A login pdlc-design ok $T1 "requirements@$T1"; ci root
co -b f; st $A login pdlc-tdd ok $T2 "requirements@$T1" "design@$T2"; ci f; co r2
a="$(br)"; git -C "$R" config log.showRoot false; git -C "$R" config log.diffMerges off; git -C "$R" config diff.orderFile "$TMP/no-such-file"; eq "用户的 log.* / diff.* 配置不影响结论" "$a" "$(br)"

echo "Test: squash 合并、已发布、relations"
repo squash
st $A login pdlc-design ok $T1 "requirements@$T1"; ci base
co -b x; st $A login pdlc-tdd ok $T2 "requirements@$T1" "design@$T2"; ci x1
co -b old; co x; st $A login pdlc-implement ok $T3 "requirements@$T1" "design@$T2" "tdd@$T3"; ci x2
co main; git -C "$R" merge -q --squash x >/dev/null; ci squash
out="$(br)"; rc=$?
eq "squash 合并后：留着没删的旧分支不算分叉" 0 "$rc"
has "squash 合并后：当前分支已是最新" "已是最新" "$(row $A)"
jq '.relations = {depends_on: ["'$B'"]}' "$R/$SD/$A.json" > "$TMP/r" && cp "$TMP/r" "$R/$SD/$A.json"; ci rel
out="$(br)"; rc=$?
eq "只差 relations：不算分叉，还是一行" "0 1" "$rc $(row $A | grep -c .)"
st $A login null ok $T3 "requirements@$T1" "design@$T2" "tdd@$T3" ship; jq '.current_stage = "ship_done"' "$R/$SD/$A.json" > "$TMP/r" && cp "$TMP/r" "$R/$SD/$A.json"
st $B order pdlc-ship ok $T2 "review@$T2"; ci ship
out="$(br)"
eq "当前分支已发布的功能不占表" "" "$(row $A)"
has "已发布的只计数" "另有 1 个已发布的功能" "$out"
has "评审通过、等发布的写待发布" "| 待发布 |" "$(row $B)"
st $C dep null "blocked:机器没到位" $T3 ship; jq '.current_stage = "ship_done"' "$R/$SD/$C.json" > "$TMP/r" && cp "$TMP/r" "$R/$SD/$C.json"; ci dep
out="$(br)"; has "发布后部署被阻塞：照样列出来" "已发布，之后阻塞：机器没到位" "$(row $C)"
co x; out="$(br)"; has "在旧分支上看：main 已发布，当前分支落后" "| 已发布 | main |" "$(row $A)"
co main; git -C "$R" rm -q "$SD/$B.json"; git -C "$R" commit -qm del; git -C "$R" branch keep HEAD~1
out="$(br)"; has "当前分支删过的功能不说成「没有」" "当前分支删过" "$(row $B)"

echo "Test: 远程分支"
repo up
st $A login pdlc-design ok $T1 "requirements@$T1"; ci base; UP="$R"
git clone -q "$UP" "$TMP/clone"
co -b feat/a; st $A login pdlc-tdd ok $T2 "requirements@$T1" "design@$T2"; ci a 乙
R="$TMP/clone"; out="$(br)"
has "没 fetch 之前看到的是旧的" "| requirements |" "$(row $A)"
has "写明远程内容停在上次 fetch" "停在上次 git fetch" "$out"
refs0="$(git -C "$R" for-each-ref)"; out="$(br)"; eq "脚本自己不 fetch、不改引用" "$refs0" "$(git -C "$R" for-each-ref)"
git -C "$R" fetch -q; out="$(br)"
has "fetch 之后看到同事的分支" "| origin/feat/a | 乙 " "$(row $A)"
has "fetch 时间写出来" "停在上次 git fetch：20" "$out"
hasnt "origin/HEAD 这类别名不当分支" "origin/HEAD" "$out"
git -C "$R" branch -q --track feat/a origin/feat/a; out="$(br)"
has "本地和远程同名分支只写一个" "| feat/a | 乙 " "$(row $A)"
git -C "$R" checkout -q --detach origin/main; out="$(br)"; rc=$?
eq "分离头指针（CI）：能跑" 0 "$rc"
hasnt "分离头指针：提交过的不说成没提交" "没提交）" "$(row $A)"
git -C "$R" remote set-url origin "$TMP/nowhere"; git -C "$R" fetch -q 2>/dev/null; out="$(br)"
has "fetch 失败不刷新时间" "停在上次 git fetch：时间不明" "$out"
R="$UP"; co main; echo y > "$R/README"; ci other 丁
git clone -q --single-branch "file://$UP" "$TMP/single"; R="$TMP/single"; out="$(br)"
has "单分支克隆：说明 fetch 也拿不到别的分支" "git remote set-branches origin" "$out"
git clone -q --depth 1 --no-single-branch "file://$UP" "$TMP/shallow"; R="$TMP/shallow"; out="$(br)"
br >/dev/null; eq "浅克隆里同一功能有几个版本：说不准，退出 3" 3 "$?"
has "浅克隆：说明历史不全" "这是浅克隆" "$out"
hasnt "浅克隆：不把边界提交的人写成最后提交" "丁" "$out"
R="$UP"; git -C "$R" branch origin/feat/a main; git clone -q "$UP" "$TMP/amb"; R="$TMP/amb"; git -C "$R" branch -q origin/feat/a origin/main; out="$(br)"
hasnt "本地分支名和远程的重名：写法分得开" "| origin/feat/a |" "$out"

echo "Test: 读不了就说出来"
repo broken
st $A login pdlc-design ok $T1 "requirements@$T1"; ci base
co -b x; echo '{"feature_id": <<<<<<<' > "$R/$SD/$B.json"; ci x; co main
out="$(br)"; rc=$?
eq "有分支的状态文件是坏的：退出 3" 3 "$rc"
has "点名哪个分支哪个文件" "x：$B.json" "$out"
has "读得了的照样列" "| login |" "$out"
co -b nohist main; for j in '{"current_stage":"review","history":[],"next_step":"pdlc-ship","last_phase_result":"failed"}' '{"current_stage":"review","history":[],"next_step":"pdlc-ship","last_phase_result":{"ok":"false"}}' '[]' '{}' '{"current_stage":"tdd"}' '{"current_stage":3,"history":[]}' '' '{"current_stage":"a","history":[]}{"current_stage":"b","history":[]}'; do
    printf '%s' "$j" > "$R/$SD/$C.json"; out="$(br)"; eq "工作区的状态文件是「${j:-空文件}」：退出 3" 3 "$?"; done
rm "$R/$SD/$C.json"; ln -s "$A.json" "$R/$SD/$D.json"; ci link; co main
out="$(br)"; has "提交成符号链接的：读不了" "$D.json，不是普通文件" "$out"
repo link; st $A login pdlc-design ok $T1 "requirements@$T1"; ci base; co -b x; mv "$R/docs" "$R/d2"; ln -s d2 "$R/docs"; ci x; co main
br >/dev/null; eq "别的分支上 docs 是符号链接：退出 3，不当成没有" 3 "$?"
repo badref; : > "$R/.git/refs/heads/o"; br >/dev/null; eq "损坏的分支引用：退出 3" 3 "$?"
repo idx; echo '[]' > "$R/$SD/_relations.json"; echo '{}' > "$R/$SD/statusline.json"; ci i
out="$(br)"; rc=$?
eq "索引与状态栏配置不当状态文件" 0 "$rc"
has "一个功能都没有时说明" "没有任何分支提交过" "$out"
hasnt "一个功能都没有时不打空表" "| 功能 |" "$out"

echo "Test: 子目录项目、用错"
repo mono; mkdir -p "$R/a&p|p/$SD"; R="$R/a&p|p"; st $A login pdlc-design ok $T1 "requirements@$T1"; ci base
co -b x; st $A login pdlc-tdd ok $T2 "requirements@$T1" "design@$T2"; ci x 乙; co main
out="$(br)"; has "项目在仓库子目录里" "| x | 乙 " "$(row $A)"
mkdir "$TMP/plain"; br "$TMP/plain" >/dev/null; eq "不是 git 仓库：退出 2" 2 "$?"
git init -q --bare "$TMP/bare"; br "$TMP/bare" >/dev/null; eq "裸仓库：退出 2" 2 "$?"
br "$TMP/none" >/dev/null; eq "目录不存在：退出 2" 2 "$?"
br --foo >/dev/null; eq "未知参数：退出 2" 2 "$?"

echo "Test: 真实推进脚本写出来的状态"
repo real
adv() { bash "$BIN/pdlc-advance.sh" "$@" "$R" >/dev/null 2>&1; }
adv $A --stage requirements --next pdlc-design --name login; ci base
co -b x; adv $A --stage design --next pdlc-tdd; ci x 乙
co main; out="$(br)"; rc=$?
eq "推进脚本写的状态：落后、不分叉" "0 1" "$rc $(row $A | grep -c 当前分支落后)"
adv $A --stage design --next pdlc-tdd --blocked "等确认"; ci m
sleep 1; co x; adv $A --stage tdd --next pdlc-implement --blocked "没红"; ci x2 乙
out="$(br)"; rc=$?; eq "推进脚本写的状态：两边各动过算分叉" 1 "$rc"

echo ""
echo "Final: $pass passed, $fail failed"
[ "$fail" -eq 0 ]
