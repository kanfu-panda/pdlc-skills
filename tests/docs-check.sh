#!/usr/bin/env bash
# bin/pdlc-docs.sh（PRD / 设计文档在下游做出来之后有没有改过）与它在 pdlc-advance.sh、pdlc-loop.sh 里的接线。
# 守的是：需求中途改了，不能照着旧测试、旧代码一路走到「待发布」；同时不误拦——下游还没做的、换行符不同的、
# 只改了名的、别的功能的文档、没有指纹的旧功能。全部用桩项目跑，不烧模型额度。
# shellcheck disable=SC2015  # ok / bad 恒返回 0
set -uo pipefail
SCRIPT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
cd "$SCRIPT_DIR" || exit 1
ADV="$SCRIPT_DIR/bin/pdlc-advance.sh"; DOCS="$SCRIPT_DIR/bin/pdlc-docs.sh"; LOOP="$SCRIPT_DIR/bin/pdlc-loop.sh"
BASH_BIN="bash"; [ -x /bin/bash ] && BASH_BIN="/bin/bash"
pass=0; fail=0
ok()  { echo "  ✓ $1"; pass=$((pass + 1)); }
bad() { echo "  ✗ $1${2:+（$2）}"; fail=$((fail + 1)); }
eq()  { if [ "$2" = "$3" ]; then ok "$1"; else bad "$1" "期望「$2」，实际「$3」"; fi; }
has() { case "$3" in *"$2"*) ok "$1" ;; *) bad "$1" "没找到「$2」：$3" ;; esac; }
command -v jq >/dev/null 2>&1 || { echo "⚠️  jq 未安装，无法运行本测试——这不算通过" >&2; exit 1; }
TMP="$(mktemp -d)" || exit 1
trap 'rm -rf "${TMP:?}"' EXIT
FID="F20261226-090000"
PRD="docs/01_requirements/prd/$FID-calc-prd.md"; API="docs/02_design/api/$FID-calc-api.md"

adv() { local d="$1"; shift; OUT="$( cd "$d" && "$BASH_BIN" "$ADV" "$FID" "$@" . 2>"$TMP/err" )"; rc=$?; }
chk() { local d="$1"; shift; OUT="$( cd "$d" && "$BASH_BIN" "$DOCS" "$FID" "$@" . 2>"$TMP/err" )"; rc=$?; }
st()  { jq -r "$2 | tostring" "$1/docs/.pdlc-state/$FID.json"; }
nxt() { "$BASH_BIN" "$LOOP" --next "$FID" --project "$1" 2>/dev/null; }
drop_api() { rm "${P:?}/${API:?}"; }
# mk <走到哪个阶段>：requirements / design / tdd / impl / review → 项目目录放在 P。每个阶段只真走一遍，之后复制
mk() {
    if [ ! -d "$TMP/tpl-$1" ]; then P="$TMP/tpl-$1"; build "$1"; fi
    P="$(mktemp -d "$TMP/p-XXXXXX")"; cp -R "$TMP/tpl-$1/." "$P/"
}
build() {
    mkdir -p "$P/docs/00_standards" "$P/docs/01_requirements/prd" "$P/docs/02_design/api" "$P/tests"
    printf 'unit: "sh unit.sh"\n' > "$P/docs/00_standards/test-commands.yml"
    # shellcheck disable=SC2016  # 写进文件的字面量
    echo 'exit "$(cat .unit_rc)"' > "$P/unit.sh"
    echo 'echo t' > "$P/tests/test_a.sh"
    printf '# 需求\n满 100 减 10\n' > "$P/$PRD"
    adv "$P" --stage requirements --next pdlc-design --name calc --produced "$PRD"
    [ "$1" = requirements ] && return
    printf '# 接口\nPOST /calc\n' > "$P/$API"
    adv "$P" --stage design --next pdlc-tdd --produced "$API"
    [ "$1" = design ] && return
    echo 1 > "$P/.unit_rc"; adv "$P" --stage tdd --next pdlc-implement --produced tests/test_a.sh
    [ "$1" = tdd ] && return
    echo 0 > "$P/.unit_rc"; adv "$P" --stage impl --next pdlc-review
    [ "$1" = impl ] && return
    adv "$P" --stage review --next pdlc-ship
}

echo "Test: 每个阶段都记指纹，没改就照常走完"
mk review
eq "走到 review" review "$(st "$P" .current_stage)"
eq "五个阶段都有 docs_fingerprint" 5 "$(st "$P" '[.history[] | select(.docs_fingerprint)] | length')"
eq "设计之后记了 PRD 与设计两份" 2 "$(st "$P" '.history[1].docs_fingerprint | length')"
eq "循环驱动：done" "done" "$(nxt "$P")"
adv "$P" --stage ship --next pdlc-deploy --done; eq "发版 → 0" 0 "$rc"
echo 改 >> "$P/$PRD"; eq "已发布的功能，文档再改也不管" "done" "$(nxt "$P")"

echo "Test: 同一份文档正文写了两遍"
HD='<!-- PDLC-TRACE -->'
dup() {  # dup <说明> <内容> <期望退出码> [提示里要有]
    mk requirements; printf '%b' "$2" > "$P/$API"
    adv "$P" --stage design --next pdlc-tdd --produced "$API"; eq "$1" "$3" "$rc"
    [ -z "${4:-}" ] || has "  说清楚" "$4" "$(cat "$TMP/err")$OUT"
}
dup "两个追溯头 → 不推进" "$HD\n# 接口\nx\n$HD\n# 接口\nx\n" 3 "有 2 个追溯头"
eq "  状态没动" requirements "$(st "$P" .current_stage)"
has "  点名文件" "$API" "$(st "$P" .last_phase_result.blocked_reason)"
dup "CRLF、行尾空格也认" "$HD \r\n# a\r\n$HD\r\n# a\r\n" 3 "有 2 个追溯头"
dup "一个追溯头 → 推进" "$HD\n# 接口\nx\n" 0
[ -s "$TMP/err" ] && grep -q '出现' "$TMP/err" && bad "  不该有提示" "$(cat "$TMP/err")" || ok "  没有提示"
dup "代码块里的示例不算" "$HD\n# 接口\n\140\140\140\n$HD\n# 接口\n\140\140\140\n" 0
dup "代码块没收尾，后面又写了一遍 → 照样认得出" "$HD\n# a\n\140\140\140\nx\n$HD\n# a\n" 3 "有 2 个追溯头"
dup "行首是行内代码，不是代码块开头" "$HD\n# a\n\140\140\140x\140\140\140 是行内写法\n\140\140\140\n$HD\n# a\n\140\140\140\n" 0
dup "HTML 注释里留着的不算" "$HD\n# a\n<!--\n$HD\n# a\n-->\n" 0
dup "注释没收尾，后面又写了一遍 → 照样认得出" "$HD\n# a\n<!-- 没写完\n# b\n$HD\n# a\n" 3 "有 2 个追溯头"
dup "一级标题重复 → 只提醒" "# 接口\nx\n# 接口\nx\n" 0 "一级标题「接口」出现 2 次"
dup "标题里有 | 和反引号" "# a | \140b\140\n# a | \140b\140\n" 0 "出现 2 次"
dup "不同的一级标题 → 不提醒" "# 接口\n# 数据\n" 0
grep -q '出现' "$TMP/err" && bad "  不该有提示" "$(cat "$TMP/err")" || ok "  没有提示"
mk design; printf '%s\n# a\n%s\n# a\n' "$HD" "$HD" > "$P/$API"; echo 1 > "$P/.unit_rc"
adv "$P" --stage tdd --next pdlc-implement --produced tests/test_a.sh
eq "写文档之外的阶段不因为它拦（早就有的旧文档）" 0 "$rc"

echo "Test: 拦不拦（阶段 × 改了哪份）"
mk requirements; echo 改 >> "$P/$PRD"
chk "$P"; eq "设计还没做，PRD 改了 → 不拦" 0 "$rc"; eq "  但看得出改过" 1 "$(jq '.changed | length' <<< "$OUT")"
adv "$P" --stage design --next pdlc-tdd; eq "  design 推进 → 0" 0 "$rc"
echo 1 > "$P/.unit_rc"; adv "$P" --stage tdd --next pdlc-implement; eq "  新基准生效，tdd 推进 → 0" 0 "$rc"
mk design; echo 改 >> "$P/$API"; echo 1 > "$P/.unit_rc"
adv "$P" --stage tdd --next pdlc-implement --produced tests/test_a.sh; eq "测试还没写，设计改了 → 不拦" 0 "$rc"
mk design; echo 改 >> "$P/$PRD"; echo 1 > "$P/.unit_rc"
adv "$P" --stage tdd --next pdlc-implement --produced tests/test_a.sh; eq "设计做了，PRD 改了 → tdd 拦" 3 "$rc"
has "  原因点名文件" "$PRD" "$(st "$P" .last_phase_result.blocked_reason)"
has "  原因给出变更入口" "--change" "$(st "$P" .last_phase_result.blocked_reason)"
eq "  没推进" design "$(st "$P" .current_stage)"
for f in "$PRD" "$API"; do
    mk tdd; echo 改 >> "$P/$f"; echo 0 > "$P/.unit_rc"
    eq "测试写了，${f%/*} 改了 → 循环驱动 blocked" blocked "$(nxt "$P")"
    adv "$P" --stage impl --next pdlc-review; eq "  impl 拦" 3 "$rc"
    mk tdd; echo 改 >> "$P/$f"; adv "$P" --stage tdd --next pdlc-implement; eq "  重跑 tdd 也拦" 3 "$rc"
    mk impl; echo 改 >> "$P/$f"; adv "$P" --stage review --next pdlc-ship; eq "  review 拦" 3 "$rc"
    mk impl; echo 改 >> "$P/$f"; adv "$P" --stage e2e --next pdlc-review; eq "  e2e 拦" 3 "$rc"
    mk review; echo 改 >> "$P/$f"; before="$(cat "$P/docs/.pdlc-state/$FID.json")"
    eq "  待发布时循环驱动不再报 done" blocked "$(nxt "$P")"
    adv "$P" --stage ship --next pdlc-deploy --done; eq "  ship 拦" 3 "$rc"
    eq "  ship 被拦不写状态机" "$before" "$(cat "$P/docs/.pdlc-state/$FID.json")"
    eq "  ship 的输出是 ok=false" false "$(jq -r .ok <<< "$OUT")"
    adv "$P" --stage ship --next pdlc-deploy --done --docs-changed "只改错字"; eq "  给了理由就能发" 0 "$rc"
done
mk review; echo 改 >> "$P/$PRD"
adv "$P" --stage refactor --baseline; eq "重构不看需求 → 留底照常" 0 "$rc"

echo "Test: 改动的各种形态"
mk tdd; drop_api; chk "$P"; eq "设计被删 → 拦" 3 "$rc"; eq "  记成 deleted" deleted "$(jq -r '.changed[0].change' <<< "$OUT")"
mk tdd; echo x > "$P/docs/02_design/$FID-db.md"; chk "$P"; eq "新增设计文档 → 拦" 3 "$rc"; eq "  记成 added" added "$(jq -r '.changed[0].change' <<< "$OUT")"
mk tdd; mv "$P/$API" "$P/docs/02_design/api/$FID-新名字 v2.md"; chk "$P"; eq "只改名（中文、空格）→ 不拦" 0 "$rc"
echo 改 >> "$P/docs/02_design/api/$FID-新名字 v2.md"; chk "$P"; eq "  改名又改内容 → 拦" 3 "$rc"
mk tdd; awk '{ printf "%s\r\n", $0 }' "$P/$PRD" > "$P/x" && mv "$P/x" "$P/$PRD"; chk "$P"; eq "只是换行符变成 CRLF → 不拦" 0 "$rc"
mk tdd; { echo "<!-- 关系: depends_on=F20260101-090000 -->"; cat "$P/$PRD"; } > "$P/x" && mv "$P/x" "$P/$PRD"; chk "$P"; eq "只加了关系行 → 不拦" 0 "$rc"
mk tdd; printf '# 需求\n满 1000 减 10\n' > "$P/$PRD"; chk "$P"; eq "只多一个字（100 → 1000）→ 拦" 3 "$rc"
mk tdd; echo x > "$P/docs/02_design/api/F20260101-090000-other.md"; echo x > "$P/docs/01_requirements/prd/readme.md"; chk "$P"; eq "别的功能、无关文件 → 不拦" 0 "$rc"
mk requirements; mkdir -p "$P/docs/02_design/ui-ux/design-system"; echo a > "$P/docs/02_design/ui-ux/design-system/tokens.md"; echo a > "$P/docs/02_design/ui-ux/登录页.md"
adv "$P" --stage design --next pdlc-tdd --produced "docs/02_design/ui-ux/design-system/tokens.md, ./docs/02_design/ui-ux/登录页.md"
echo 1 > "$P/.unit_rc"; adv "$P" --stage tdd --next pdlc-implement --produced tests/test_a.sh
echo b >> "$P/docs/02_design/ui-ux/design-system/tokens.md"; chk "$P"; eq "共用的 design-system 改了 → 不拦" 0 "$rc"
echo b >> "$P/docs/02_design/ui-ux/登录页.md"; chk "$P"; eq "产物里记过、文件名不带 ID 的中文文档改了 → 拦" 3 "$rc"
mk tdd; head -c 300 /dev/urandom > "$P/docs/02_design/$FID-ui.png"; adv "$P" --stage tdd --next pdlc-implement --docs-changed "补图"; eq "二进制图片也能记" 0 "$rc"
chk "$P"; eq "  没再改 → 不拦" 0 "$rc"
if [ "$(id -u)" != 0 ]; then
    mk tdd; chmod 000 "$P/$PRD"; chk "$P"; eq "文档读不了 → 退出 2" 2 "$rc"; eq "  循环驱动停下" blocked "$(nxt "$P")"
    echo 0 > "$P/.unit_rc"; adv "$P" --stage impl --next pdlc-review; eq "  推进退出 2，不写状态机" "2 tdd" "$rc $(st "$P" .current_stage)"; chmod 644 "$P/$PRD"
fi

echo "Test: 说明理由放行"
mk tdd; echo 改 >> "$P/$PRD"; echo 0 > "$P/.unit_rc"
adv "$P" --stage impl --next pdlc-review --docs-changed "只改错字"; eq "交互模式给理由 → 0" 0 "$rc"
has "  理由留档" "只改错字" "$(st "$P" '.history[-1].auto_decisions')"
adv "$P" --stage review --next pdlc-ship; eq "  以改后的内容作新基准，不反复拦" 0 "$rc"
mk tdd; echo 改 >> "$P/$PRD"; echo 0 > "$P/.unit_rc"
adv "$P" --stage impl --next pdlc-review --autonomous --docs-changed "只改错字"; eq "自主模式改 PRD，给理由也拦" 3 "$rc"
mk tdd; echo 改 >> "$P/$API"; echo 0 > "$P/.unit_rc"
adv "$P" --stage impl --next pdlc-review --autonomous --docs-changed "补错误码"; eq "自主模式实现时补设计 → 放行" 0 "$rc"
echo 改 >> "$P/$API"; adv "$P" --stage review --next pdlc-ship --autonomous --docs-changed "补查询清单"; eq "自主模式评审时补设计 → 放行" 0 "$rc"
mk tdd; drop_api; echo 0 > "$P/.unit_rc"
adv "$P" --stage impl --next pdlc-review --autonomous --docs-changed "不要了"; eq "自主模式删设计 → 拦" 3 "$rc"
mk tdd; adv "$P" --stage requirements --next pdlc-design --docs-changed x; eq "requirements 不接 --docs-changed → 2" 2 "$rc"

echo "Test: 需求变更——退回、重写测试"
mk review; printf '# 需求\n满 200 减 10\n' > "$P/$PRD"
adv "$P" --stage requirements --next pdlc-tdd --change "门槛改成 200" --produced "$PRD"; eq "登记变更 → 0" 0 "$rc"
eq "  退回到写测试" pdlc-tdd "$(st "$P" .next_step)"; eq "  历史只追加" 6 "$(st "$P" '.history | length')"
eq "  循环驱动接着走 tdd" pdlc-tdd "$(nxt "$P")"
echo 'echo 200' > "$P/tests/test_a.sh"; echo 1 > "$P/.unit_rc"
adv "$P" --stage tdd --next pdlc-implement --produced tests/test_a.sh --autonomous; eq "  改原有测试不再拦（自主模式也行）" 0 "$rc"
has "  改了哪些测试留档" "tests/test_a.sh" "$(st "$P" '.history[-1].auto_decisions')"
echo 'echo 300' > "$P/tests/test_a.sh"
adv "$P" --stage tdd --next pdlc-implement --autonomous; eq "  授权只用一次：再改测试照样拦" 3 "$rc"
mk review; printf '# 需求\n' > "$P/$PRD"; adv "$P" --stage requirements --next pdlc-design --change "接口要变"; eq "退回到设计" pdlc-design "$(st "$P" .next_step)"
mk design; adv "$P" --stage requirements --next pdlc-tdd --change x --autonomous; eq "--change 不能自主 → 2" 2 "$rc"
adv "$P" --stage design --next pdlc-tdd --change x; eq "--change 只给 requirements → 2" 2 "$rc"
mk review; adv "$P" --stage ship --next pdlc-deploy --done
adv "$P" --stage requirements --next pdlc-tdd --change x; eq "已发布的不在原功能上改 → 2" 2 "$rc"; has "  提示新建功能" "extends $FID" "$(cat "$TMP/err")"

echo "Test: 只删需求——没有会先失败的测试"
mk review; printf '# 需求\n' > "$P/$PRD"; adv "$P" --stage requirements --next pdlc-tdd --change "去掉满减"
adv "$P" --stage tdd --next pdlc-implement; eq "全绿 → 照常拦" 3 "$rc"
adv "$P" --stage tdd --next pdlc-implement --no-red "只删不加" --autonomous; eq "自主模式带 --no-red → 拦" 3 "$rc"
echo 127 > "$P/.unit_rc"; adv "$P" --stage tdd --next pdlc-implement --no-red "只删不加"; eq "测试命令跑不了 → 不放行" 3 "$rc"
echo 0 > "$P/.unit_rc"; adv "$P" --stage tdd --next pdlc-implement --no-red "只删不加"; eq "人同意 → 0" 0 "$rc"
eq "  checks 仍如实写 false" false "$(st "$P" .last_phase_result.checks.red_verified)"
eq "  理由写进结果" 只删不加 "$(st "$P" .last_phase_result.red_waived)"
"$BASH_BIN" bin/pdlc-state-lint.sh "$P" >/dev/null; eq "  体检不报偏差" 0 "$?"
adv "$P" --stage impl --next pdlc-review; eq "  实现照常推进" 0 "$rc"
eq "  下一阶段的结果里不留 red_waived" null "$(st "$P" .last_phase_result.red_waived)"
mk design; echo 0 > "$P/.unit_rc"; adv "$P" --stage tdd --next pdlc-implement --no-red x; eq "没登记过变更，--no-red 不管用" 3 "$rc"

echo "Test: 旧功能与 --all"
mk tdd; f="$P/docs/.pdlc-state/$FID.json"; jq 'del(.history[].docs_fingerprint)' "$f" > "$P/x" && mv "$P/x" "$f"
echo 改 >> "$P/$PRD"; chk "$P"; eq "没有指纹 → 不拦" "0 false" "$rc $(jq -r .baseline <<< "$OUT")"
echo 0 > "$P/.unit_rc"; adv "$P" --stage impl --next pdlc-review; eq "  照常推进并开始记" "0 object" "$rc $(st "$P" '.history[-1].docs_fingerprint | type')"
OUT="$("$BASH_BIN" "$DOCS" --all "$P")"; eq "--all：都没改 → 0、无输出" "0:" "$?:$OUT"
echo 改 >> "$P/$PRD"; OUT="$("$BASH_BIN" "$DOCS" --all "$P")"; eq "--all：有改 → 3" 3 "$?"; has "  点名功能" "$FID" "$OUT"
echo '{bad' > "$P/docs/.pdlc-state/F20261226-090001.json"; OUT="$("$BASH_BIN" "$DOCS" --all "$P")"; eq "--all：有读不了的 → 2" 2 "$?"; has "  其余照列" "$FID" "$OUT"

echo "Test: --diff"
commit() { ( cd "$P" && git init -q && git add -A && git -c user.name=t -c user.email=t@t commit -qm "$1" ) >/dev/null 2>&1; }
mk design; commit a
echo 1 > "$P/.unit_rc"; adv "$P" --stage tdd --next pdlc-implement; chk "$P" --diff; has "没改 → 说明一致" "一致" "$OUT"
printf '# 需求\n满 200 减 10\n' > "$P/$PRD"; chk "$P" --diff; has "列出旧的一行" "-满 100 减 10" "$OUT"; has "列出新的一行" "+满 200 减 10" "$OUT"
commit b
printf '# 需求\n满 300 减 10\n' > "$P/$PRD"; chk "$P" --diff; has "中间又提交过 → 仍对着推进时的那一版" "-满 100 减 10" "$OUT"
mk tdd; echo 改 >> "$P/$PRD"; chk "$P" --diff; has "旧内容没提交过 → 明说看不到" "看不到旧内容" "$OUT"

echo "Test: 对抗审查找到的绕过"
for how in "design pdlc-tdd" "requirements pdlc-design" "requirements pdlc-tdd"; do
    mk impl; echo 改 >> "$P/$PRD"; adv "$P" --stage "${how% *}" --next "${how#* }" --autonomous
    adv "$P" --stage impl --next pdlc-review --autonomous; eq "重跑 ${how% *}（下一跳 ${how#* }）洗不掉改动：impl 仍拦" 3 "$rc"
done
mk impl; adv "$P" --stage design --next pdlc-tdd; adv "$P" --stage review --next pdlc-ship; eq "重跑设计但文档没变 → 不拦" 0 "$rc"
mk impl; adv "$P" --stage requirements --next pdlc-tdd --change "门槛改成 200"
adv "$P" --stage review --next pdlc-ship; eq "登记变更后跳过测试直接评审 → 拦" 3 "$rc"
has "  说明要先从哪一步重做" "pdlc-tdd" "$(st "$P" .last_phase_result.blocked_reason)"
mk design; printf 'l\0i 100\n' > "$P/$API"; echo 1 > "$P/.unit_rc"; adv "$P" --stage tdd --next pdlc-implement --produced tests/test_a.sh
printf 'l\0i 999\n' > "$P/$API"; chk "$P"; eq "含 NUL 的文档（UTF-16）改了 → 拦" 3 "$rc"
mk tdd; echo '<!-- 关系: extends --> 上限改为 100' >> "$P/$PRD"; chk "$P"; eq "关系行后面夹带正文 → 拦" 3 "$rc"
mk requirements; mkdir -p "$P/docs/02_design/checkout"; echo a > "$P/docs/02_design/checkout/o.md"; echo a > "$P/docs/02_design/api/n.md"
adv "$P" --stage design --next pdlc-tdd --produced 'docs/02_design/checkout,docs//02_design/./api\n.md,docs/02_design/api,web/docs/02_design/api/o.md'
eq "目录、多余斜杠、反斜杠写法都跟踪到" 3 "$(st "$P" '.history[-1].docs_fingerprint | length')"
has "  认不出的写法有提示" "web/docs/02_design/api/o.md" "$(cat "$TMP/err")"; has "  分类目录也提示" "没跟踪" "$(cat "$TMP/err")"
mk design; echo a > "$P/shared.md"; ln -s ../../../shared.md "$P/docs/02_design/api/$FID-z.md"; echo 1 > "$P/.unit_rc"; adv "$P" --stage tdd --next pdlc-implement --produced tests/test_a.sh
echo b >> "$P/shared.md"; chk "$P"; eq "符号链接指向的内容改了 → 拦" 3 "$rc"
mk tdd; mkdir -p "$P/docs/02_design/ui-ux/$FID"; echo a > "$P/docs/02_design/ui-ux/$FID/b.md"; chk "$P"; eq "以功能ID命名的目录里新增文件 → 拦" 3 "$rc"
for q in '.history[].docs_fingerprint = [1]' '.history = {"a": 1}' '.history[-1].docs_fingerprint = {"a": 1}'; do
    mk tdd; f="$P/docs/.pdlc-state/$FID.json"; jq "$q" "$f" > "$P/x" && mv "$P/x" "$f"; chk "$P"; eq "状态形态不对（${q}）→ 2，不当成旧功能" 2 "$rc"
done
mk tdd; echo 改 >> "$P/$PRD"; f="$P/docs/.pdlc-state/$FID.json"; jq 'del(.next_step)' "$f" > "$P/x" && mv "$P/x" "$f"
"$BASH_BIN" "$DOCS" --all "$P" >/dev/null; eq "next_step 缺失，--all 照样报" 3 "$?"
mk tdd; adv "$P" --stage impl --next pdlc-review --docs-changed " "; eq "空白理由 → 2" 2 "$rc"
adv "$P" --stage requirements --next pdlc-tdd --change "  "; eq "空白变更说明 → 2" 2 "$rc"

echo "Test: 对抗审查找到的误拦"
mk tdd; echo 0 > "$P/.unit_rc"; drop_api; mv "$P/$PRD" "$P/old.md"
adv "$P" --stage impl --next pdlc-review --docs-changed "移走了"; adv "$P" --stage review --next pdlc-ship; eq "文档全删、同意过一次 → 不反复拦" 0 "$rc"
mk tdd; mv "$P/$API" "$P/docs/02_design/api/calc.md"; chk "$P"; eq "改成不带功能ID的名字、内容没变 → 不拦" 0 "$rc"
mk requirements; mkdir -p "$P/docs/02_design/database"; echo a > "$P/docs/02_design/database/schema.md"
adv "$P" --stage design --next pdlc-tdd --produced docs/02_design/database/schema.md
jq '.feature_id = "F20260101-010101"' "$P/docs/.pdlc-state/$FID.json" > "$P/docs/.pdlc-state/F20260101-010101.json"
echo 1 > "$P/.unit_rc"; adv "$P" --stage tdd --next pdlc-implement --produced tests/test_a.sh
echo 别的功能的表 >> "$P/docs/02_design/database/schema.md"; chk "$P"; eq "别的功能也记过的共用文档改了 → 不拦" 0 "$rc"
mk tdd; echo 0 > "$P/.unit_rc"; echo a > "$P/docs/02_design/api/common.md"; adv "$P" --stage impl --next pdlc-review --produced docs/02_design/api/common.md; eq "实现时顺带列了一份旧设计 → 不说成新增" 0 "$rc"
mk design; printf 'a\nb\n' > "$P/docs/02_design/api/$FID-x.PROTO"; echo 1 > "$P/.unit_rc"; adv "$P" --stage tdd --next pdlc-implement --produced tests/test_a.sh
printf 'a\r\nb\r\n' > "$P/docs/02_design/api/$FID-x.PROTO"; chk "$P"; eq "任何扩展名，只换行符变了 → 不拦" 0 "$rc"
mk tdd; drop_api; chk "$P"; has "找不到的文档，提示也可能是没提交" "没提交" "$(jq -r .reason <<< "$OUT")"
mk tdd; echo 改 >> "$P/$PRD"; drop_api; chk "$P" --diff; eq "--diff 不往 stderr 报错（bash 3.2）" "" "$(cat "$TMP/err")"; has "  标题写对" "calc-prd.md（改过）" "$OUT"
mk tdd; f="$P/docs/.pdlc-state/$FID.json"; jq '.current_stage = "impl" | .last_phase_result += {stage: "impl", checks: {red_verified: false}, red_waived: "x"}' "$f" > "$P/x" && mv "$P/x" "$f"
has "red_waived 只在 tdd 阶段有效" "red_verified=false" "$("$BASH_BIN" bin/pdlc-state-lint.sh "$P" 2>/dev/null)"

echo "Test: 复核找到的误拦与误报"
mk tdd; echo 0 > "$P/.unit_rc"; echo a > "$P/docs/02_design/api/common.md"; adv "$P" --stage impl --next pdlc-review --produced docs/02_design/api/common.md
adv "$P" --stage review --next pdlc-ship; eq "实现时列过的旧设计，下一阶段也不说成新增" 0 "$rc"
mk tdd; f="$P/docs/.pdlc-state/F20261226-09.json"; sed "s/$FID/F20261226-09/g" "$P/docs/.pdlc-state/$FID.json" | jq '.history[].docs_fingerprint = {}' > "$f"
( cd "$P" && "$BASH_BIN" "$DOCS" F20261226-09 --stage impl . ) >/dev/null 2>&1; eq "老式短 ID 不认领更长 ID 的文档" 0 "$?"
mk tdd; ln -s . "$P/docs/02_design/latest"; ln -s ../../.. "$P/docs/02_design/api/up"; ln -s loop "$P/docs/02_design/loop"; chk "$P"; eq "软链成环、指向上层 → 不拦也不报错" 0 "$rc"
mk design; mv "$P/docs/02_design" "$P/real"; ln -s ../real "$P/docs/02_design"; echo 1 > "$P/.unit_rc"; adv "$P" --stage tdd --next pdlc-implement --produced tests/test_a.sh
echo x > "$P/real/api/$FID-new.md"; chk "$P"; eq "docs/02_design 整个是软链，新增文档照样看得到" 3 "$rc"
mk tdd; cp "$P/$API" "$P/docs/02_design/api/tpl.md"; drop_api; echo 0 > "$P/.unit_rc"
adv "$P" --stage impl --next pdlc-review --docs-changed "删了"; adv "$P" --stage review --next pdlc-ship; eq "删掉的文档另有同内容的文件 → 不说成新增" 0 "$rc"
mk tdd; cp "$P/$API" "$P/docs/02_design/api/a-copy.md"; mv "$P/$API" "$P/docs/02_design/api/$FID-n.md"; echo 0 > "$P/.unit_rc"
adv "$P" --stage impl --next pdlc-review; adv "$P" --stage review --next pdlc-ship; eq "改名又有一份同内容的 → 都不拦" 0 "$rc"
mk review; adv "$P" --stage requirements --next pdlc-design --change "换接口"; adv "$P" --stage refactor --baseline
adv "$P" --stage fix --next pdlc-review; adv "$P" --stage review --next pdlc-ship; has "变更后插了一次修复，仍说该从设计重做" "还没从 pdlc-design 重做" "$(st "$P" .last_phase_result.blocked_reason)"
mk review; commit a; printf '# 需求\n满 200 减 10\n' > "$P/$PRD"; adv "$P" --stage requirements --next pdlc-tdd --change "门槛改成 200"
chk "$P" --diff; has "刚登记完变更，--diff 对着下游照着的那一版" "-满 100 减 10" "$OUT"; has "  并写明还没重做" "门槛改成 200" "$OUT"
mk tdd; f="$P/docs/.pdlc-state/$FID.json"; jq '.history |= map(tojson)' "$f" > "$P/x" && mv "$P/x" "$f"; chk "$P"; eq "history 没有一条是对象 → 2" 2 "$rc"
mk requirements; echo a > "$P/docs/02_design/api/orders.md"; jq '.current_stage = "ship_done" | .history[0].produced = ["docs/02_design/api/orders.md"]' "$P/docs/.pdlc-state/$FID.json" > "$P/docs/.pdlc-state/F20260101-010101.json"
adv "$P" --stage design --next pdlc-tdd --produced docs/02_design/api/orders.md; echo 1 > "$P/.unit_rc"; adv "$P" --stage tdd --next pdlc-implement --produced tests/test_a.sh
echo b >> "$P/docs/02_design/api/orders.md"; chk "$P"; eq "只有已发布的功能记过 → 归新功能，改了照拦" 3 "$rc"
mk requirements; mkdir -p "$P/docs/02_design/ui-ux/design-system"; echo a > "$P/docs/02_design/ui-ux/design-system/tokens.md"; adv "$P" --stage design --next pdlc-tdd --produced docs/02_design/ui-ux/design-system/tokens.md
eq "design-system 是正常产物，不提示路径写错" "" "$(grep -F tokens.md "$TMP/err")"

echo "Test: 指纹的写法"
mk tdd; eq "指纹都带 sha256: 前缀（不带的会被 gitleaks 当成密钥）" true "$(st "$P" '[.history[] | (.docs_fingerprint, .tests_fingerprint) | objects | .[] | startswith("sha256:")] | length > 0 and all')"
if command -v gitleaks >/dev/null 2>&1; then
    echo t > "$P/tests/user_api_test.sh"; adv "$P" --stage tdd --next pdlc-implement --produced tests/user_api_test.sh
    gitleaks detect --no-git --no-banner -s "$P/docs/.pdlc-state" >/dev/null 2>&1; eq "  gitleaks 扫状态文件不误报" 0 "$?"
else echo "  ⚠️  没装 gitleaks，跳过误报对照（未计为通过）"; fi
mk tdd; f="$P/docs/.pdlc-state/$FID.json"; jq '.history |= map(if .tests_fingerprint then .tests_fingerprint |= map_values(sub("^sha256:"; "")) else . end)' "$f" > "$P/x" && mv "$P/x" "$f"
echo 0 > "$P/.unit_rc"; adv "$P" --stage impl --next pdlc-review; eq "旧版本写的测试指纹（没前缀）照认" 0 "$rc"
echo x >> "$P/tests/test_a.sh"; adv "$P" --stage review --next pdlc-ship; eq "  改了测试照拦" 3 "$rc"

echo "Test: 参数"
chk "$P" --stage --diff; eq "--stage 缺值 → 2" 2 "$rc"
chk "$P" --stage implement; eq "阶段名写错 → 2，不当作不拦" 2 "$rc"
"$BASH_BIN" "$DOCS" "../x" "$P" >/dev/null 2>&1; eq "非法功能ID → 2" 2 "$?"
"$BASH_BIN" "$DOCS" "F20261226-090009" "$P" >/dev/null 2>&1; eq "没有状态文件 → 2" 2 "$?"

echo ""
echo "Final: $pass passed, $fail failed"
[[ "$fail" -eq 0 ]]
