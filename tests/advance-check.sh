#!/usr/bin/env bash
# bin/pdlc-advance.sh（阶段收尾推进状态机的唯一写入口）与 bin/pdlc-guard.sh（可选的 Claude Code hooks）的回归测试。
#
# 守的是「状态推进不再靠模型自觉」这件事：检查由脚本自己跑、红了就不推进、tdd 写的测试被改了就不推进，
# 以及对既有项目的兼容——没有 test-commands.yml、旧格式状态文件、没有测试指纹的旧功能，都不能因为
# 换了写入口就被卡住。hooks 默认关闭，没有开关文件时必须一律放行。
# 全部用桩项目跑，不烧模型额度；脚本走 macOS 自带的 /bin/bash（3.2）时也要能过。
# shellcheck disable=SC2015,SC2016  # SC2015：ok / bad 恒返回 0，`条件 && ok || bad` 只在条件不成立时走 bad。SC2016：桩脚本里的 $(…) 是要写进文件的字面量
set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
cd "$SCRIPT_DIR" || exit 1
ADV="$SCRIPT_DIR/bin/pdlc-advance.sh"
GUARD="$SCRIPT_DIR/bin/pdlc-guard.sh"
BASH_BIN="bash"; [ -x /bin/bash ] && BASH_BIN="/bin/bash"

pass=0
fail=0
ok()  { echo "  ✓ $1"; pass=$((pass + 1)); }
bad() { echo "  ✗ $1${2:+（$2）}"; fail=$((fail + 1)); }
eq()  { if [ "$2" = "$3" ]; then ok "$1"; else bad "$1" "期望「$2」，实际「$3」"; fi; }

command -v jq >/dev/null 2>&1 || { echo "⚠️  jq 未安装，无法运行本测试——这不算通过" >&2; exit 1; }

TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
FID="F20261012-090000"

# 桩项目：unit / lint 的退出码由 .unit_rc / .lint_rc 控制；coverage、e2e 留空（→ null）
mkproj() {
    # 不用 $RANDOM 起名：只有 32768 种，上百个项目偶尔会撞名，两个项目的文件混在一起
    local d; d="$(mktemp -d "$TMP/p-XXXXXX")"
    mkdir -p "$d/docs/00_standards" "$d/docs/.pdlc-state" "$d/scripts" "$d/tests" "$d/src"
    printf 'unit: "bash scripts/unit.sh"\ncoverage: ""\nlint: "bash scripts/lint.sh"\ne2e: ""\n' > "$d/docs/00_standards/test-commands.yml"
    printf 'exit "$(cat .unit_rc 2>/dev/null || echo 0)"\n' > "$d/scripts/unit.sh"
    printf 'exit "$(cat .lint_rc 2>/dev/null || echo 0)"\n' > "$d/scripts/lint.sh"
    echo 'echo test' > "$d/tests/test_a.sh"
    printf '%s' "$d"
}
adv() { local d="$1"; shift; ( cd "$d" && "$BASH_BIN" "$ADV" "$@" . ) 2>"$TMP/adv.err"; }
st()  { jq -r "$2 | tostring" "$1/docs/.pdlc-state/$FID.json"; }

echo "Test: 新建与 requirements（不跑检查）"
P="$(mkproj)"
adv "$P" "$FID" --stage requirements --next pdlc-design >/dev/null; rc=$?
eq "缺 --name 新建 → 退出 2" 2 "$rc"
[ -e "$P/docs/.pdlc-state/$FID.json" ] && bad "缺 --name 却建了文件" || ok "缺 --name 不建文件"
adv "$P" "$FID" --stage requirements --next pdlc-design --name calc-x --produced docs/01_requirements/prd/a.md >/dev/null; rc=$?
eq "新建 requirements → 退出 0" 0 "$rc"
eq "current_stage=requirements" requirements "$(st "$P" .current_stage)"
eq "next_step=pdlc-design" pdlc-design "$(st "$P" .next_step)"
eq "advanced_to=design" design "$(st "$P" .last_phase_result.advanced_to)"
eq "requirements 不跑检查 → checks={}" "{}" "$(st "$P" '.last_phase_result.checks | tojson')"
eq "新建时补齐六类关系" 6 "$(st "$P" '.relations | keys | length')"
eq "feature_name 来自 --name" calc-x "$(st "$P" .feature_name)"
grep -qE 'T[0-9]{2}:[0-9]{2}:[0-9]{2}[+-][0-9]{2}:[0-9]{2}$' <<< "$(st "$P" .created_at)" \
    && ok "时间戳是带时刻与时区的 ISO 8601" || bad "时间戳格式不对" "$(st "$P" .created_at)"

echo "Test: tdd 红灯验证与测试指纹"
echo 0 > "$P/.unit_rc"
adv "$P" "$FID" --stage tdd --next pdlc-implement --produced tests/test_a.sh >/dev/null; rc=$?
eq "新测试意外全绿 → 退出 3（不推进）" 3 "$rc"
eq "全绿时 current_stage 仍是 requirements" requirements "$(st "$P" .current_stage)"
eq "全绿时 next_step 不变" pdlc-design "$(st "$P" .next_step)"
grep -q '红灯未验证' <<< "$(st "$P" .last_phase_result.blocked_reason)" && ok "blocked_reason 写明红灯未验证" || bad "blocked_reason 没写原因"
echo 1 > "$P/.unit_rc"
adv "$P" "$FID" --stage tdd --next pdlc-implement --produced tests/test_a.sh,docs/04_testing/unit-tests/plan.md >/dev/null; rc=$?
eq "unit 失败 = 红灯成立 → 退出 0" 0 "$rc"
eq "red_verified=true" true "$(st "$P" .last_phase_result.checks.red_verified)"
eq "指纹只记非 docs/ 的测试文件" '["tests/test_a.sh"]' "$(st "$P" '.history[-1].tests_fingerprint | keys | tojson')"

echo "Test: tdd 指纹只记测试文件（强类型语言红灯要靠空壳实现才编译得过）"
Q="$(mkproj)"
mkdir -p "$Q/src/main/java/shop" "$Q/src/test/java/shop" "$Q/pkg" "$Q/web/src/__tests__" "$Q/src/lib"
for f in src/main/java/shop/Calc.java src/test/java/shop/CalcTest.java pkg/calc.go pkg/calc_test.go \
         web/src/__tests__/calc.ts web/src/calc.spec.ts src/lib/calc.rs; do echo stub > "$Q/$f"; done
echo 1 > "$Q/.unit_rc"
adv "$Q" "$FID" --stage requirements --next pdlc-design --name calc-x >/dev/null
adv "$Q" "$FID" --stage tdd --next pdlc-implement \
    --produced src/main/java/shop/Calc.java,src/test/java/shop/CalcTest.java,pkg/calc.go,pkg/calc_test.go,web/src/__tests__/calc.ts,web/src/calc.spec.ts,src/lib/calc.rs,tests/test_a.sh >/dev/null
eq "只记测试路径（src/test/、*_test.go、__tests__/、*.spec.ts、tests/）" \
    '["pkg/calc_test.go","src/test/java/shop/CalcTest.java","tests/test_a.sh","web/src/__tests__/calc.ts","web/src/calc.spec.ts"]' \
    "$(st "$Q" '.history[-1].tests_fingerprint | keys | sort | tojson')"
grep -q 'src/main/java/shop/Calc.java' "$TMP/adv.err" && ok "stderr 列出没记指纹的空壳实现" || bad "stderr 没列出跳过的文件" "$(cat "$TMP/adv.err")"
echo 0 > "$Q/.unit_rc"
echo 'class Calc { int add(int a, int b) { return a + b; } }' > "$Q/src/main/java/shop/Calc.java"
echo 'fn add() {} #[cfg(test)] mod tests {}' > "$Q/src/lib/calc.rs"
adv "$Q" "$FID" --stage impl --next pdlc-review >/dev/null; rc=$?
eq "实现阶段填空壳实现 → 退出 0（不当成改测试）" 0 "$rc"
eq "不误记「改动 tdd 写的测试」" 0 "$(st "$Q" '.history[-1].auto_decisions // [] | length')"

echo "Test: tdd 漏列进 --produced 的测试文件也记指纹（git 工作区）"
G="$(mkproj)"
mkdir -p "$G/web/e2e" "$G/src/main"
( cd "$G" && git init -q . && git add -A && git -c user.name=t -c user.email=t@t.invalid commit -qm init ) >/dev/null 2>&1
echo 1 > "$G/.unit_rc"
adv "$G" "$FID" --stage requirements --next pdlc-design --name calc-x >/dev/null
echo 'echo new unit' > "$G/tests/test_b.sh"
echo 'echo e2e' > "$G/web/e2e/flow.spec.ts"
echo 'echo changed tracked' > "$G/tests/test_a.sh"
echo 'impl' > "$G/src/main/Calc.java"
echo 'echo deleted' > "$G/tests/test_gone.sh"
( cd "$G" && git add tests/test_gone.sh && git -c user.name=t -c user.email=t@t.invalid commit -qm gone && rm tests/test_gone.sh ) >/dev/null 2>&1
adv "$G" "$FID" --stage tdd --next pdlc-implement --produced tests/test_b.sh >/dev/null; rc=$?
eq "漏列测试文件时 tdd 仍正常推进 → 退出 0" 0 "$rc"
eq "漏列的未跟踪测试、改动过的已跟踪测试都记指纹，非测试路径与已删除文件不记" \
    '["tests/test_a.sh","tests/test_b.sh","web/e2e/flow.spec.ts"]' \
    "$(st "$G" '.history[-1].tests_fingerprint | keys | sort | tojson')"
grep -q '改动过但没列进 --produced 的测试文件，已一并记指纹：.*web/e2e/flow.spec.ts' "$TMP/adv.err" \
    && ok "stderr 列出自动补记的测试文件" || bad "stderr 没列出补记的文件" "$(cat "$TMP/adv.err")"
grep -q 'tests/test_b.sh、\|、tests/test_b.sh' "$TMP/adv.err" && bad "已列进 --produced 的文件不该出现在补记提示里" "$(cat "$TMP/adv.err")" || ok "已列进 --produced 的文件不重复提示"
echo 0 > "$G/.unit_rc"
echo 'echo tampered' > "$G/web/e2e/flow.spec.ts"
adv "$G" "$FID" --stage impl --next pdlc-review >/dev/null; rc=$?
eq "实现阶段改了漏列的 E2E 测试 → 退出 3" 3 "$rc"

echo "Test: tdd 没有漏列时不出补记提示；非 git 目录不报错"
H="$(mkproj)"
( cd "$H" && git init -q . && git add -A && git -c user.name=t -c user.email=t@t.invalid commit -qm init ) >/dev/null 2>&1
echo 1 > "$H/.unit_rc"
echo 'echo x' > "$H/tests/test_c.sh"
adv "$H" "$FID" --stage requirements --next pdlc-design --name calc-x >/dev/null
adv "$H" "$FID" --stage tdd --next pdlc-implement --produced tests/test_c.sh >/dev/null; rc=$?
eq "没有漏列 → 退出 0" 0 "$rc"
grep -q '没列进 --produced' "$TMP/adv.err" && bad "没有漏列却出了补记提示" "$(cat "$TMP/adv.err")" || ok "没有漏列不出提示"
N="$(mkproj)"; echo 1 > "$N/.unit_rc"
adv "$N" "$FID" --stage requirements --next pdlc-design --name calc-x >/dev/null
adv "$N" "$FID" --stage tdd --next pdlc-implement --produced tests/test_a.sh >/dev/null; rc=$?
eq "非 git 目录 → 退出 0 不报错" 0 "$rc"
eq "非 git 目录只记列出的测试" '["tests/test_a.sh"]' "$(st "$N" '.history[-1].tests_fingerprint | keys | tojson')"

echo "Test: impl——检查红了不推进，测试被改不推进"
adv "$P" "$FID" --stage impl --next pdlc-review >/dev/null; rc=$?
eq "unit 仍红 → 退出 3" 3 "$rc"
eq "红时 current_stage 仍是 tdd" tdd "$(st "$P" .current_stage)"
eq "红时 advanced_to=null" null "$(st "$P" .last_phase_result.advanced_to)"
grep -q 'tests_pass' <<< "$(st "$P" .last_phase_result.blocked_reason)" && ok "blocked_reason 点名 tests_pass" || bad "blocked_reason 没点名失败的检查"
echo 0 > "$P/.unit_rc"
echo 'echo test changed' > "$P/tests/test_a.sh"
adv "$P" "$FID" --stage impl --next pdlc-review >/dev/null; rc=$?
eq "改了 tdd 写的测试 → 退出 3" 3 "$rc"
grep -q 'tests/test_a.sh' <<< "$(st "$P" .last_phase_result.blocked_reason)" && ok "blocked_reason 点名被改的测试文件" || bad "没点名被改的测试"
adv "$P" "$FID" --stage impl --next pdlc-review --autonomous --tests-changed "断言和设计矛盾，改成设计的值" >/dev/null; rc=$?
eq "--autonomous 下带 --tests-changed 也不推进 → 退出 3（模型不能自己批准改测试）" 3 "$rc"
eq "自主模式改测试时 current_stage 仍是 tdd" tdd "$(st "$P" .current_stage)"
grep -q '断言和设计矛盾' <<< "$(st "$P" .last_phase_result.blocked_reason)" && ok "blocked_reason 带上给出的理由，交人判断" || bad "blocked_reason 没带理由" "$(st "$P" .last_phase_result.blocked_reason)"
grep -q 'tests/test_a.sh' <<< "$(st "$P" .last_phase_result.blocked_reason)" && ok "blocked_reason 点名被改的测试文件（自主模式）" || bad "自主模式没点名被改的测试"
adv "$P" "$FID" --stage impl --next pdlc-review --tests-changed "断言写反了，已和设计核对" >/dev/null; rc=$?
eq "交互模式（人已同意）带 --tests-changed → 退出 0" 0 "$rc"
grep -q '改动 tdd 写的测试' <<< "$(st "$P" '.history[-1].auto_decisions[0].point')" && ok "改测试的理由记进 auto_decisions" || bad "理由没记进 auto_decisions"
eq "null（coverage 未配置）不拦" null "$(st "$P" .last_phase_result.checks.coverage_pass)"
eq "lint 通过" true "$(st "$P" .last_phase_result.checks.lint_clean)"
eq "认可改动后以改后内容作新基准" "sha256:$(shasum -a 256 "$P/tests/test_a.sh" 2>/dev/null | awk '{print $1}' || sha256sum "$P/tests/test_a.sh" | awk '{print $1}')" \
    "$(st "$P" '.history[-1].tests_fingerprint["tests/test_a.sh"]')"

echo "Test: review——主动 block 与 lint 红"
adv "$P" "$FID" --stage review --next pdlc-ship --blocked "评审存在阻塞级待人工项" >/dev/null; rc=$?
eq "--blocked → 退出 3" 3 "$rc"
eq "--blocked 照跑检查、如实记录" true "$(st "$P" .last_phase_result.checks.tests_pass)"
eq "--blocked 原因原样写入" "评审存在阻塞级待人工项" "$(st "$P" .last_phase_result.blocked_reason)"
echo 1 > "$P/.unit_rc"
adv "$P" "$FID" --stage review --next pdlc-ship --blocked "测试自相矛盾，交还人类" >/dev/null
eq "--blocked 且 unit 红 → tests_pass=false 照样记下" false "$(st "$P" .last_phase_result.checks.tests_pass)"
eq "--blocked 时 blocked_reason 用调用方给的原因" "测试自相矛盾，交还人类" "$(st "$P" .last_phase_result.blocked_reason)"
echo 0 > "$P/.unit_rc"
echo 1 > "$P/.lint_rc"
adv "$P" "$FID" --stage review --next pdlc-ship >/dev/null; rc=$?
eq "lint 红 → 退出 3" 3 "$rc"
echo 0 > "$P/.lint_rc"
before="$(cat "$P/docs/.pdlc-state/$FID.json")"
for d in "设计方案选 A，理由是改动面小" "=记录在案" "非阻塞人工项="; do
    adv "$P" "$FID" --stage review --next pdlc-ship --autonomous --decision "$d" >/dev/null; rc=$?
    eq "--decision「${d}」格式不对 → 参数错退出 2" 2 "$rc"
done
eq "格式不对时不写状态文件" "$before" "$(cat "$P/docs/.pdlc-state/$FID.json")"
adv "$P" "$FID" --stage review --next pdlc-ship --autonomous --decision "非阻塞人工项=记录在案" --self-audit 9,0,1 >/dev/null; rc=$?
eq "全绿 → 退出 0" 0 "$rc"
eq "review 跑六项检查（yml 没有 perf、migration_lint → 记 null，照样推进）" '["coverage_pass","e2e_pass","lint_clean","migration_safe","perf_pass","tests_pass"]' "$(st "$P" '.last_phase_result.checks | keys | tojson')"
eq "perf 没配置记 null" null "$(st "$P" .last_phase_result.checks.perf_pass)"
eq "run_mode=autonomous" autonomous "$(st "$P" .run_mode)"
eq "self_audit 记进 history" 1 "$(st "$P" .history[-1].self_audit.manual)"
eq "本阶段的 checks 同样记进 history" "$(st "$P" '.last_phase_result.checks | tojson')" "$(st "$P" '.history[-1].checks | tojson')"
eq "review 之后仍能从 history 读到 tdd 当时的 red_verified" true "$(st "$P" '[.history[] | select(.stage == "tdd")] | last | .checks.red_verified')"
eq "不跑检查的阶段在 history 里记 checks={}" "{}" "$(st "$P" '[.history[] | select(.stage == "requirements")] | last | .checks | tojson')"
eq "评审通过不写 _done" review "$(st "$P" .current_stage)"

echo "Test: review 的性能预算"
R="$(mkproj)"
printf 'perf: "exit 1"\n' >> "$R/docs/00_standards/test-commands.yml"
adv "$R" "$FID" --stage requirements --next pdlc-design --name demo >/dev/null
adv "$R" "$FID" --stage review --next pdlc-ship >/dev/null; rc=$?
eq "perf 超出预算 → 退出 3、不推进" 3 "$rc"
eq "perf_pass=false 记下" false "$(st "$R" .last_phase_result.checks.perf_pass)"
adv "$R" "$FID" --stage impl --next pdlc-review >/dev/null; rc=$?
eq "实现阶段不跑 perf（慢的检查只在评审跑）" false "$(st "$R" '.last_phase_result.checks | has("perf_pass")')"

echo "Test: review 的迁移安全检查"
M="$(mkproj)"
printf 'migration_lint: "exit 1"\n' >> "$M/docs/00_standards/test-commands.yml"
adv "$M" "$FID" --stage requirements --next pdlc-design --name demo >/dev/null
adv "$M" "$FID" --stage review --next pdlc-ship >/dev/null; rc=$?
eq "迁移检查红 → 退出 3、不推进" 3 "$rc"
eq "migration_safe=false 记下" false "$(st "$M" .last_phase_result.checks.migration_safe)"
adv "$M" "$FID" --stage impl --next pdlc-review >/dev/null
eq "实现阶段不跑迁移检查" false "$(st "$M" '.last_phase_result.checks | has("migration_safe")')"

echo "Test: ship / deploy 的 --done"
adv "$P" "$FID" --stage review --next pdlc-ship --done >/dev/null; rc=$?
eq "--done 用在 review 上 → 退出 2" 2 "$rc"
adv "$P" "$FID" --stage ship --next pdlc-deploy --done >/dev/null; rc=$?
eq "ship --done → 退出 0" 0 "$rc"
eq "current_stage=ship_done" ship_done "$(st "$P" .current_stage)"
eq "advanced_to=deploy" deploy "$(st "$P" .last_phase_result.advanced_to)"
adv "$P" "$FID" --stage deploy --next null --done >/dev/null
eq "deploy --done → deploy_done" deploy_done "$(st "$P" .current_stage)"
eq "流程结束 next_step=null" null "$(st "$P" .next_step)"
eq "流程结束 advanced_to=null" null "$(st "$P" .last_phase_result.advanced_to)"
lint_out="$("$BASH_BIN" bin/pdlc-state-lint.sh "$P" 2>&1)"; lrc=$?
eq "一路写下来状态体检 0 偏差" 0 "$lrc"
[ "$lrc" -eq 0 ] || echo "$lint_out" | head -5

echo "Test: ship 只收待发布的功能（/pdlc-ship 发版与 --record 登记外部发布共用）"
S="$(mkproj)"
put_state() {   # put_state <current_stage> <next_step JSON> <ok JSON>
    printf '{"feature_id":"%s","feature_name":"demo","created_at":"2026-12-22T10:00:00+08:00","current_stage":"%s","run_mode":"interactive","history":[{"stage":"impl","done_at":"2026-12-22T10:30:00+08:00","produced":[]}],"last_phase_result":{"stage":"impl","ok":%s,"advanced_to":null,"checks":{},"self_audit":{"failed":0},"blocked_reason":null,"run_mode":"interactive","at":"2026-12-22T10:30:00+08:00"},"next_step":%s}\n' \
        "$FID" "$1" "$3" "$2" > "$S/docs/.pdlc-state/$FID.json"
}
put_state impl '"pdlc-review"' true; before="$(cat "$S/docs/.pdlc-state/$FID.json")"
adv "$S" "$FID" --stage ship --next null --done >/dev/null; rc=$?
eq "还在开发（next_step=pdlc-review）→ 退出 2" 2 "$rc"
eq "拒绝时不动状态文件" "$before" "$(cat "$S/docs/.pdlc-state/$FID.json")"
if grep -qF '不是待发布状态' "$TMP/adv.err"; then ok "报错说明不是待发布状态"; else bad "报错说明不是待发布状态" "$(cat "$TMP/adv.err")"; fi
put_state review '"pdlc-ship"' false
adv "$S" "$FID" --stage ship --next null --done >/dev/null; eq "评审被阻塞（ok=false）→ 退出 2" 2 "$?"
put_state ship_done '"pdlc-deploy"' true
adv "$S" "$FID" --stage ship --next null --done >/dev/null; eq "已经 ship_done → 退出 2，不重复登记" 2 "$?"
put_state deploy_done null true
adv "$S" "$FID" --stage ship --next null --done >/dev/null; eq "已经 deploy_done → 退出 2" 2 "$?"
adv "$S" "F20261222-235959" --stage ship --next null --done --name x >/dev/null; eq "状态文件不存在 → 退出 2，不新建" 2 "$?"
[ ! -e "$S/docs/.pdlc-state/F20261222-235959.json" ] && ok "没有凭空建出状态文件" || bad "没有凭空建出状态文件"
put_state review '"pdlc-ship"' true
jq 'del(.current_stage)' "$S/docs/.pdlc-state/$FID.json" > "$TMP/s.json" && mv "$TMP/s.json" "$S/docs/.pdlc-state/$FID.json"
adv "$S" "$FID" --stage ship --next null --done >/dev/null; eq "缺 current_stage（判断不了）→ 退出 2" 2 "$?"
# 对抗审查找到的绕过：字段类型怪异、尾部换行被 $(…) 吞掉、*_done 通配过宽
weird() {   # weird <说明> <jq 改写>
    put_state review '"pdlc-ship"' true
    jq "$2" "$S/docs/.pdlc-state/$FID.json" > "$TMP/s.json" && mv "$TMP/s.json" "$S/docs/.pdlc-state/$FID.json"
    adv "$S" "$FID" --stage ship --next null --done >/dev/null; eq "$1 → 退出 2" 2 "$?"
}
weird 'last_phase_result 是字符串' '.last_phase_result = "x"'
weird 'last_phase_result 是数组（里面 ok=false）' '.last_phase_result = [{"ok": false}]'
weird 'ok 是字符串 "false"' '.last_phase_result.ok = "false"'
weird 'next_step 带尾部换行' '.next_step = "pdlc-ship\n"'
weird 'current_stage 带尾部换行' '.current_stage = "review\n"'
weird 'current_stage 不是阶段短名' '.current_stage = "whatever"'
weird 'current_stage 是 "_done"' '.current_stage = "_done"'
weird 'current_stage 是 "x\nship_done"' '.current_stage = "x\nship_done"'
weird 'current_stage 是 "Ship_done"' '.current_stage = "Ship_done"'
weird 'current_stage 是 "ship_done\n"' '.current_stage = "ship_done\n"'
put_state review '"pdlc-ship"' null
adv "$S" "$FID" --stage ship --next null --done >/dev/null; eq "ok 为 null（旧状态没写）→ 退出 0" 0 "$?"
echo "  （并发：同一个待发布功能同时登记 4 次）"
put_state review '"pdlc-ship"' true
for _i in 1 2 3 4; do ( cd "$S" && "$BASH_BIN" "$ADV" "$FID" --stage ship --next null --done . >/dev/null 2>&1 ) & done; wait
eq "并发登记只写进一条 ship" 1 "$(st "$S" '[.history[] | select(.stage == "ship")] | length')"
put_state feature_done null true
adv "$S" "$FID" --stage ship --next null --done >/dev/null; eq "旧版终态写法（人已确认归入可发布）→ 退出 0" 0 "$?"
put_state review '"pdlc-ship"' true
adv "$S" "$FID" --stage ship --next null --done --decision "外部发布=v2.3.1（公司发布平台）" >/dev/null; rc=$?
eq "登记外部发布：待发布 → 退出 0" 0 "$rc"
eq "登记后 current_stage=ship_done" ship_done "$(st "$S" .current_stage)"
eq "登记后 next_step=null（部署也由外部流程做了）" null "$(st "$S" .next_step)"
eq "版本号与渠道记进 history" "v2.3.1（公司发布平台）" "$(st "$S" '.history[-1].auto_decisions[0].chose')"
lint_out="$("$BASH_BIN" bin/pdlc-state-lint.sh "$S" 2>&1)"; lrc=$?
eq "登记后状态体检 0 偏差" 0 "$lrc"
[ "$lrc" -eq 0 ] || echo "$lint_out" | head -5

echo "Test: 参数守卫"
adv "$P" "$FID" --stage implement --next pdlc-review >/dev/null; eq "阶段写成命令名 implement → 退出 2" 2 "$?"
adv "$P" "$FID" --stage impl --next "pdlc-review（等评审）" >/dev/null; eq "--next 带说明文字 → 退出 2" 2 "$?"
adv "$P" "$FID" --stage impl >/dev/null; eq "缺 --next → 退出 2" 2 "$?"
adv "$P" "F2026-1" --stage impl --next pdlc-review >/dev/null; eq "功能ID 不合法 → 退出 2" 2 "$?"
adv "$P" "$FID" --stage impl --next pdlc-quality >/dev/null; eq "--next 不在映射表 → 退出 2" 2 "$?"
echo '{broken' > "$P/docs/.pdlc-state/F20261012-090001.json"
adv "$P" F20261012-090001 --stage impl --next pdlc-review >/dev/null; eq "状态文件损坏 → 退出 2" 2 "$?"
eq "损坏的文件原样不动" '{broken' "$(cat "$P/docs/.pdlc-state/F20261012-090001.json")"

echo "Test: 既有项目兼容"
Q="$(mkproj)"; rm "$Q/docs/00_standards/test-commands.yml"
adv "$Q" "$FID" --stage impl --next pdlc-review --name old-proj >/dev/null; rc=$?
eq "没有 test-commands.yml → 照常推进（退出 0）" 0 "$rc"
eq "没有 test-commands.yml → checks={}" "{}" "$(st "$Q" '.last_phase_result.checks | tojson')"
R="$(mkproj)"
cat > "$R/docs/.pdlc-state/F20260501-01.json" <<'EOF'
{ "feature_id": "F20260501-01", "feature_name": "legacy", "created_at": "2026-05-01",
  "current_stage": "tdd", "history": [ { "stage": "tdd", "done_at": "2026-05-01" } ],
  "next_step": "pdlc-implement", "custom_note": "保留我" }
EOF
echo 'echo changed' > "$R/tests/test_a.sh"
( cd "$R" && "$BASH_BIN" "$ADV" F20260501-01 --stage impl --next pdlc-review . ) >/dev/null 2>&1; rc=$?
eq "旧格式状态文件（-NN ID、无 last_phase_result、无指纹）照常推进" 0 "$rc"
eq "旧文件的其它字段原样保留" "保留我" "$(jq -r .custom_note "$R/docs/.pdlc-state/F20260501-01.json")"
eq "旧 history 保留、追加本阶段" "tdd impl" "$(jq -r '[.history[].stage] | join(" ")' "$R/docs/.pdlc-state/F20260501-01.json")"
eq "没有指纹的旧功能改了测试也不拦" impl "$(jq -r .current_stage "$R/docs/.pdlc-state/F20260501-01.json")"

echo "Test: 映射表与 state-update.md 一致"
map_doc="$(awk '/<!-- stage-map:start -->/{f=1;next} /<!-- stage-map:end -->/{f=0} f' references/templates/prompts/state-update.md \
    | awk -F'|' 'NF>=3 { c=$2; s=$3; gsub(/[ `]/,"",c); gsub(/[ `]/,"",s); if (c ~ /^pdlc-/) print c"="s }' | sort)"
map_sh="$(grep -oE 'pdlc-[a-z]+\) echo [a-z]+' bin/pdlc-advance.sh | sed -E 's/\) echo /=/' | sort)"
eq "pdlc-advance.sh 的映射与 stage-map 表逐行相同" "$map_doc" "$map_sh"
legal_lint="$(sed -n 's/^LEGAL_STAGES="\(.*\)"/\1/p' bin/pdlc-state-lint.sh)"
legal_adv="$(sed -n 's/^LEGAL_STAGES="\(.*\)"/\1/p' bin/pdlc-advance.sh)"
eq "合法阶段与 pdlc-state-lint.sh 一致" "$legal_lint" "$legal_adv"

# ─── hooks（Claude Code 专属，默认关闭）───
echo "Test: pdlc-guard.sh——没有开关文件时一律放行"
H="$(mkproj)"
pre() { # pre <项目> <被写的文件绝对路径> → stdout
    jq -n --arg p "$2" --arg c "$1" '{hook_event_name: "PreToolUse", tool_name: "Write", cwd: $c, tool_input: {file_path: $p, content: "x"}}' \
        | CLAUDE_PROJECT_DIR="$1" "$BASH_BIN" "$GUARD" pre
}
out="$(pre "$H" "$H/docs/.pdlc-state/$FID.json")"; rc=$?
eq "未开启：写状态文件 → 退出 0" 0 "$rc"
eq "未开启：不输出任何决定" "" "$out"

echo "Test: pdlc-guard.sh pre——开启后拦直接写状态文件"
printf '# pdlc hooks\nstate_write_guard: on\nlint_on_stop: on\n' > "$H/docs/00_standards/pdlc-hooks.yml"
out="$(pre "$H" "$H/docs/.pdlc-state/$FID.json")"
eq "写 F*.json → deny" deny "$(jq -r '.hookSpecificOutput.permissionDecision // empty' <<< "$out")"
grep -q 'pdlc-advance.sh' <<< "$(jq -r '.hookSpecificOutput.permissionDecisionReason // empty' <<< "$out")" \
    && ok "拒绝理由指向 scripts/pdlc-advance.sh" || bad "拒绝理由没说该怎么写"
out="$(pre "$H" "$H/docs/.pdlc-state/B20261012-090000.json")"
eq "写 B*.json → deny" deny "$(jq -r '.hookSpecificOutput.permissionDecision // empty' <<< "$out")"
eq "写 _relations.json → 放行" "" "$(pre "$H" "$H/docs/.pdlc-state/_relations.json")"
eq "写 statusline.json → 放行" "" "$(pre "$H" "$H/docs/.pdlc-state/statusline.json")"
eq "写源码 → 放行" "" "$(pre "$H" "$H/src/a.sh")"
for v in "$H/docs/.pdlc-state/./$FID.json" "$H/docs/.pdlc-state//$FID.json" "$H/docs//.pdlc-state/$FID.json" \
         "$H/docs/.pdlc-state/x/../$FID.json" "$H/docs/./.pdlc-state/$FID.json" "$H/Docs/.pdlc-state/$FID.json" \
         "$H/docs/.PDLC-STATE/$FID.json" "$H/docs/.pdlc-state/f20261012-090000.json" "$H/docs/.pdlc-state/$FID.JSON" \
         "$H/docs/.pdlc-state/$FID.json." "$H/docs/.pdlc-state/$FID.json " "$H/docs/.pdlc-state/$FID.json::\$DATA" "docs/./.pdlc-state/$FID.json"; do
    eq "同一个状态文件换种写法（${v#"$H"}）→ deny" deny "$(pre "$H" "$v" | jq -r '.hookSpecificOutput.permissionDecision // empty')"
done
for v in "$H/docſ/.pdlc-state/$FID.json" "$H/docs/.pdlc-ﬆate/$FID.json" "$H/docs./.pdlc-state/$FID.json" "$H/docs/.pdlc-state. /$FID.json"; do
    eq "Unicode 折叠 / 中间段结尾的点和空格（${v#"$H"}）→ deny" deny "$(pre "$H" "$v" | jq -r '.hookSpecificOutput.permissionDecision // empty')"
done
eq "docs/.pdlc-state/../F….json（其实在 docs/ 下）→ 放行" "" "$(pre "$H" "$H/docs/.pdlc-state/../$FID.json")"
eq "状态目录的子目录里的 f…json（不是状态文件）→ 放行" "" "$(pre "$H" "$H/docs/.pdlc-state/foo/bar.json")"
eq "路径里藏换行（sub<换行>/../F….json）→ deny" deny "$(pre "$H" "$H/docs/.pdlc-state/sub"$'\n'"/../$FID.json" | jq -r '.hookSpecificOutput.permissionDecision // empty')"
printf 'state_write_guard: off\nlint_on_stop: on\n' > "$H/docs/00_standards/pdlc-hooks.yml"
eq "state_write_guard: off → 放行" "" "$(pre "$H" "$H/docs/.pdlc-state/$FID.json")"

echo "Test: pdlc-guard.sh 读开关——照 YAML 的意思读，读不准就当没开（默认不打扰）"
# guard_on <yml 内容> → 开着（会拦）输出 on，否则输出 off
guard_on() {
    printf '%s\n' "$1" > "$H/docs/00_standards/pdlc-hooks.yml"
    [ "$(jq -r '.hookSpecificOutput.permissionDecision // empty' <<< "$(pre "$H" "$H/docs/.pdlc-state/$FID.json")")" = deny ] \
        && echo on || echo off
}
eq "On / TRUE / yes（YAML 1.1 都读成真）→ 开" "on on on" \
    "$(guard_on 'state_write_guard: On') $(guard_on 'state_write_guard: TRUE') $(guard_on 'state_write_guard: yes')"
eq "加引号的 \"on\"、行尾注释 → 开（意思明确，照旧认）" "on on" \
    "$(guard_on 'state_write_guard: "on"') $(guard_on 'state_write_guard: on   # 拦直接写')"
eq "先 on 后 off（YAML 取后一个）→ 不开" off "$(guard_on $'state_write_guard: on\nstate_write_guard: off')"
eq "缩进在别的键下面（不是顶层开关）→ 不开" off "$(guard_on $'hooks:\n  state_write_guard: on')"
eq "on 后面还有续行（YAML 读成字符串 \"on x\"）→ 不开" off "$(guard_on $'state_write_guard: on\n  x')"
eq "块写法 >- → 不开" off "$(guard_on $'state_write_guard: >-\n  on')"
eq "Windows 换行（CRLF）：on / \"on\" / 行尾注释 → 开（CRLF 只是换行）" "on on on" \
    "$(guard_on $'state_write_guard: on\r') $(guard_on $'state_write_guard: "on"\r') $(guard_on $'lint_on_stop: off\r\nstate_write_guard: on # 拦\r')"

# 与标准 YAML 解析器对照：脚本开了的，ruby 的 YAML 读出来也必须是开（真值，或字符串 on/true/yes）；
# 反过来，读不准时不开是允许的——护栏读错的安全方向是「不打扰」
echo "Test: pdlc-guard.sh 与标准 YAML 解析器对照（本机有 ruby 时）"
if command -v ruby >/dev/null 2>&1 && ruby -ryaml -e '' >/dev/null 2>&1; then
    g_bad=0; g_on=0
    while IFS= read -r -d '' sample; do
        got="$(guard_on "$sample")"
        want="$(ruby -ryaml -e '
            begin
              h = YAML.load(File.read(ARGV[0]))
              v = h.is_a?(Hash) ? h["state_write_guard"] : nil
              print((v == true || (v.is_a?(String) && %w[on true yes].include?(v.downcase))) ? "on" : "off")
            rescue Exception
              print "off"
            end' "$H/docs/00_standards/pdlc-hooks.yml")"
        [ "$got" = on ] && g_on=$((g_on + 1))
        if [ "$got" = on ] && [ "$want" != on ]; then
            g_bad=$((g_bad + 1)); bad "护栏与 YAML 不一致：样例「${sample}」" "脚本开了，YAML 读出来是关"
        fi
    done < <(printf '%s\0' \
        'state_write_guard: on' 'state_write_guard: On' 'state_write_guard: ON' 'state_write_guard: yes' 'state_write_guard: true' \
        'state_write_guard: "on"' "state_write_guard: 'yes'" 'state_write_guard: on # 注释' 'state_write_guard:	on' 'state_write_guard : on' \
        'state_write_guard: off' 'state_write_guard: no' 'state_write_guard: y' 'state_write_guard: "off"' 'state_write_guard:' \
        'state_write_guard: on#x' 'state_write_guard:on' '  state_write_guard: on' $'hooks:\n  state_write_guard: on' \
        $'state_write_guard: on\nstate_write_guard: off' $'state_write_guard: off\nstate_write_guard: on' $'state_write_guard: on\n  x' \
        $'state_write_guard: >-\n  on' $'state_write_guard: |\n  on' 'state_write_guard: &a on' 'state_write_guard: [on]' \
        '"state_write_guard": on' '# state_write_guard: on' 'state_write_guard: on x' 'state_write_guard: "on" x' \
        $'state_write_guard: on\r' $'state_write_guard: off\r' $'state_write_guard: on\r\nstate_write_guard: off\r')
    [ "$g_bad" = 0 ] && ok "护栏与 YAML 对照：脚本开着的样例（${g_on} 个），YAML 读出来也都是开"
    [ "$g_on" -ge 8 ] && ok "对照不是靠全都不开混过去的（${g_on} 个样例开着）" || bad "开着的样例只有 ${g_on} 个"
else
    echo "  - 跳过：本机没有带 YAML 库的 ruby"
fi

echo "Test: pdlc-guard.sh stop——只看本次有改动的状态文件"
stop() { jq -n --arg c "$1" --argjson a "$2" '{hook_event_name: "Stop", cwd: $c, stop_hook_active: $a}' \
    | CLAUDE_PROJECT_DIR="$1" "$BASH_BIN" "$GUARD" stop; }
G="$(mkproj)"
printf 'lint_on_stop: on\n' > "$G/docs/00_standards/pdlc-hooks.yml"
( cd "$G" && git init -q && git add -A && git -c user.name=t -c user.email=t@example.invalid commit -qm init ) >/dev/null 2>&1
eq "没有改动的状态文件 → 放行" "" "$(stop "$G" false)"
printf '{"feature_id":"%s","current_stage":"impl","history":[],"next_step":"pdlc-review（等评审）","created_at":"2026-10-12"}\n' "$FID" > "$G/docs/.pdlc-state/$FID.json"
out="$(stop "$G" false)"
eq "改动的状态文件有偏差 → block" block "$(jq -r '.decision // empty' <<< "$out")"
grep -q 'next_step-not-command' <<< "$(jq -r '.reason // empty' <<< "$out")" && ok "block 理由里有体检结果" || bad "block 理由没带体检结果"
eq "stop_hook_active=true → 不再拦（防死循环）" "" "$(stop "$G" true)"
rm -f "$G/docs/.pdlc-state/$FID.json"
( cd "$G" && "$BASH_BIN" "$ADV" "$FID" --stage impl --next pdlc-review --name g . ) >/dev/null 2>&1
eq "经 pdlc-advance.sh 写的状态文件 → 放行" "" "$(stop "$G" false)"
printf 'lint_on_stop: off\n' > "$G/docs/00_standards/pdlc-hooks.yml"
echo '{bad' > "$G/docs/.pdlc-state/F20261012-090002.json"
eq "lint_on_stop: off → 放行" "" "$(stop "$G" false)"
M="$TMP/mono-$RANDOM"; mkdir -p "$M"; ( cd "$M" && git init -q ) >/dev/null 2>&1
SUB="$(mkproj)"; mv "$SUB" "$M/app"; SUB="$M/app"; printf 'lint_on_stop: on\n' > "$SUB/docs/00_standards/pdlc-hooks.yml"
printf '{"feature_id":"%s","current_stage":"impl","history":[],"next_step":"x y","created_at":"2026-10-12"}\n' "$FID" > "$SUB/docs/.pdlc-state/$FID.json"
eq "项目在仓库子目录里也认得出改动的状态文件 → block" block "$(stop "$SUB" false | jq -r '.decision // empty')"
N="$(mkproj)"; printf 'lint_on_stop: on\n' > "$N/docs/00_standards/pdlc-hooks.yml"
echo '{bad' > "$N/docs/.pdlc-state/$FID.json"
eq "不是 git 仓库 → 放行（判断不了哪些是本次改动）" "" "$(stop "$N" false)"

echo "Test: pdlc-guard.sh stop——git 会加引号的文件名、读不了的文件、删除与改名"
K="$(mkproj)"; printf 'lint_on_stop: on\n' > "$K/docs/00_standards/pdlc-hooks.yml"
( cd "$K" && git init -q && "$BASH_BIN" "$ADV" "$FID" --stage requirements --next pdlc-design --name k . && git add -A && git -c user.name=t -c user.email=t@example.invalid commit -qm init ) >/dev/null 2>&1
echo '{"bad":1}' > "$K/docs/.pdlc-state/F1 copy.json"
eq "文件名带空格（Finder 复制出的「F1 copy.json」）改坏 → block" block "$(stop "$K" false | jq -r '.decision // empty')"
rm -f "$K/docs/.pdlc-state/F1 copy.json"; echo '{"bad":1}' > "$K/docs/.pdlc-state/F中.json"
eq "文件名带中文改坏 → block" block "$(stop "$K" false | jq -r '.decision // empty')"
rm -f "$K/docs/.pdlc-state/F中.json"; ln -s "$TMP/nonexist" "$K/docs/.pdlc-state/F20261012-090009.json"
out="$(stop "$K" false)"
eq "悬空的符号链接（体检退出 2，没体检成）→ block" block "$(jq -r '.decision // empty' <<< "$out")"
grep -q '未体检' <<< "$(jq -r '.reason // empty' <<< "$out")" && ok "block 理由说明了没体检成" || bad "block 理由没说为什么没体检成"
rm -f "$K/docs/.pdlc-state/F20261012-090009.json"
eq "删除状态文件 → 放行（删掉的没法体检，也不算写坏）" "" "$( (cd "$K" && git rm -q "docs/.pdlc-state/$FID.json") ; stop "$K" false)"
( cd "$K" && git checkout -q HEAD -- "docs/.pdlc-state/$FID.json" )
( cd "$K" && git mv "docs/.pdlc-state/$FID.json" docs/.pdlc-state/F20261012-090008.json )
eq "改名后文件名与 feature_id 对不上 → block" block "$(stop "$K" false | jq -r '.decision // empty')"
eq "TMPDIR 写不进去也照样体检 → block" block "$(TMPDIR="$TMP/nonexist/dir" stop "$K" false | jq -r '.decision // empty')"
( cd "$K" && git mv docs/.pdlc-state/F20261012-090008.json "docs/.pdlc-state/$FID.json" )
nl="$K/docs/.pdlc-state/E"$'\n'"RX x"; : > "$nl"; echo '{"bad":1}' > "$K/docs/.pdlc-state/F20261012-090007.json"
eq "文件名带换行、伪装成改名项，藏不掉下一个改坏的状态文件 → block" block "$(stop "$K" false | jq -r '.decision // empty')"
rm -f "$nl" "$K/docs/.pdlc-state/F20261012-090007.json"
C="$(mkproj)"; printf 'lint_on_stop: on\n' > "$C/docs/00_standards/pdlc-hooks.yml"
( cd "$C" && git init -q && "$BASH_BIN" "$ADV" "$FID" --stage requirements --next pdlc-design --name c . \
  && git add -A && git -c user.name=t -c user.email=t@example.invalid commit -qm init \
  && git checkout -qb other && git rm -q "docs/.pdlc-state/$FID.json" && git -c user.name=t -c user.email=t@example.invalid commit -qm del \
  && git checkout -q - && jq '.next_step = "x y"' "docs/.pdlc-state/$FID.json" > j && mv j "docs/.pdlc-state/$FID.json" \
  && git -c user.name=t -c user.email=t@example.invalid commit -qam bad; git -c user.name=t -c user.email=t@example.invalid merge -q other ) >/dev/null 2>&1
case "$(git -C "$C" status --porcelain -- docs/.pdlc-state)" in *U*) ok "样本：合并冲突（一边删、一边改坏）" ;; *) bad "冲突样本没造好" "$(git -C "$C" status --porcelain)" ;; esac
eq "冲突状态 UD / DU、文件还在工作区里且改坏了 → block" block "$(stop "$C" false | jq -r '.decision // empty')"
I="$(mkproj)"; printf 'lint_on_stop: on\n' > "$I/docs/00_standards/pdlc-hooks.yml"
( cd "$I" && git init -q && git add -A && git -c user.name=t -c user.email=t@example.invalid commit -qm init ) >/dev/null 2>&1
printf 'garbage' > "$I/.git/index"
eq "git status 本身失败（索引损坏）→ block，不静默放行" block "$(stop "$I" false | jq -r '.decision // empty')"

echo "Test: hooks.json 接线"
eq "hooks/hooks.json 是合法 JSON" 0 "$(jq empty hooks/hooks.json >/dev/null 2>&1; echo $?)"
eq "PreToolUse 匹配 Write|Edit" "Write|Edit" "$(jq -r '.hooks.PreToolUse[0].matcher' hooks/hooks.json)"
grep -q 'CLAUDE_PLUGIN_ROOT}/bin/pdlc-guard.sh' <<< "$(jq -r '[.. | .command? // empty] | join(" ")' hooks/hooks.json)" \
    && ok "hook 命令走 \${CLAUDE_PLUGIN_ROOT}/bin/pdlc-guard.sh" || bad "hook 命令路径不对"
[ -x "$GUARD" ] && ok "pdlc-guard.sh 可执行" || bad "pdlc-guard.sh 不可执行"

echo "Test: 对抗审查补的守卫（参数、阶段、下一跳）"
A="$(mkproj)"
adv "$A" "$FID" --stage requirements --next pdlc-design --name audit >/dev/null
echo 1 > "$A/.unit_rc"
adv "$A" "$FID" --stage tdd --next pdlc-implement --produced tests/test_a.sh >/dev/null
echo 0 > "$A/.unit_rc"; echo 'echo changed' > "$A/tests/test_a.sh"
adv "$A" "$FID" --stage impl --next pdlc-review --tests-changed --autonomous >/dev/null; rc=$?
eq "--tests-changed 漏写值、后面紧跟 --autonomous → 退出 2（以前吞成理由、自主模式变交互、照常推进）" 2 "$rc"
eq "  状态没动" tdd "$(st "$A" .current_stage)"
adv "$A" "$FID" --stage review --next pdlc-ship --produced --blocked "评审有阻塞项" >/dev/null; rc=$?
eq "--produced 漏写值吞掉 --blocked → 退出 2" 2 "$rc"
( cd "$A" && "$BASH_BIN" "$ADV" "$FID" --stage design --next pdlc-tdd . extra ) >/dev/null 2>&1; rc=$?
eq "多余的位置参数 → 退出 2（以前悄悄覆盖项目根）" 2 "$rc"
adv "$A" "$FID" --stage "impl review" --next pdlc-ship >/dev/null; rc=$?
eq "--stage 写成多个词 → 退出 2（以前子串匹配通过、不跑检查就推进）" 2 "$rc"
( cd "$A" && "$BASH_BIN" "$ADV" "$FID"$'\nevil' --stage design --next pdlc-tdd --name x . ) >/dev/null 2>&1; rc=$?
eq "功能ID 带换行 → 退出 2" 2 "$rc"
[ -z "$(find "$A/docs/.pdlc-state" -name '*evil*')" ] && ok "  没有建出带换行的文件名" || bad "建出了带换行的文件名"
adv "$A" "$FID" --stage design --next pdlc-ship >/dev/null; rc=$?
eq "design 直接接 pdlc-ship → 退出 2（不跑检查的阶段不能把功能送到待发布）" 2 "$rc"
adv "$A" "$FID" --stage feature --next pdlc-ship >/dev/null; rc=$?
eq "旧短名 feature 只读不写 → 退出 2" 2 "$rc"
grep -q "旧版短名" "$TMP/adv.err" && ok "  报错说明 feature 是旧版短名" || bad "  报错没说明原因" "$(cat "$TMP/adv.err")"
eq "  状态仍没动" tdd "$(st "$A" .current_stage)"
# 白名单与各 skill frontmatter 的 next_step 一致：每个写状态的 skill 声明的下一跳都必须被允许
allowed_line="$(sed -n 's/^NEXT_ALLOWED="\(.*\)"/\1/p' bin/pdlc-advance.sh)"
drift=""
for f in skills/*/SKILL.md; do
    stg="$(awk -F': *' '/^stage:/{print $2; exit}' "$f")"; nxt="$(awk -F': *' '/^next_step:/{print $2; exit}' "$f")"
    case " $(sed -n 's/^LEGAL_STAGES="\(.*\)"/\1/p' bin/pdlc-advance.sh) " in *" $stg "*) ;; *) continue ;; esac
    [ "$stg" = feature ] && continue
    grep -q "pdlc-advance.sh" "$f" || continue   # 只看写状态的 skill（pdlc-arch 等阶段名也叫 design，但不推进状态）
    al=""; for pair in $allowed_line; do [ "${pair%%:*}" = "$stg" ] && al="${pair#*:}"; done
    case ",$al," in *",$nxt,"*) ;; *) drift="$drift ${stg}→${nxt}" ;; esac
done
eq "每个 skill frontmatter 的「阶段 → 下一跳」都在 NEXT_ALLOWED 里" "" "${drift# }"

echo "Test: 有 yml 时检查脚本没跑成 → 不写状态机"
B="$(mkproj)"
adv "$B" "$FID" --stage requirements --next pdlc-design --name audit >/dev/null
echo 1 > "$B/.unit_rc"
before="$(cat "$B/docs/.pdlc-state/$FID.json")"
( cd "$B" && TMPDIR=/nonexistent/dir "$BASH_BIN" "$ADV" "$FID" --stage impl --next pdlc-review . ) >/dev/null 2>&1; rc=$?
eq "建不了日志目录（检查脚本退出 2）→ 退出 2（以前当成没有 yml，checks={} 推进）" 2 "$rc"
eq "  状态文件原样" "$before" "$(cat "$B/docs/.pdlc-state/$FID.json")"
if [ "$(id -u)" != 0 ]; then
    chmod 000 "$B/docs/00_standards/test-commands.yml"
    adv "$B" "$FID" --stage impl --next pdlc-review >/dev/null; rc=$?
    chmod 644 "$B/docs/00_standards/test-commands.yml"
    eq "test-commands.yml 读不了 → 退出 2（以前全判「未配置」照常推进）" 2 "$rc"
    eq "  状态文件原样" "$before" "$(cat "$B/docs/.pdlc-state/$FID.json")"
fi
rm "$B/docs/00_standards/test-commands.yml"
adv "$B" "$FID" --stage impl --next pdlc-review >/dev/null; rc=$?
eq "真没有 yml 时仍按旧规则 checks={} 推进" 0 "$rc"
printf '{"a":1}{"b":2}' > "$B/docs/.pdlc-state/$FID.json"
adv "$B" "$FID" --stage review --next pdlc-ship >/dev/null; rc=$?
eq "状态文件里并排两个 JSON 值 → 退出 2，不覆盖" 2 "$rc"
eq "  原样" '{"a":1}{"b":2}' "$(cat "$B/docs/.pdlc-state/$FID.json")"

echo "Test: 只想把断言改严——提示写明另写新文件，照做就能推进"
C="$(mkproj)"
adv "$C" "$FID" --stage requirements --next pdlc-design --name audit >/dev/null
echo 1 > "$C/.unit_rc"
adv "$C" "$FID" --stage tdd --next pdlc-implement --produced tests/test_a.sh >/dev/null
cp "$C/tests/test_a.sh" "$C/orig"; echo 0 > "$C/.unit_rc"; echo 'echo stricter' >> "$C/tests/test_a.sh"
adv "$C" "$FID" --stage impl --next pdlc-review >/dev/null; rc=$?
eq "改原文件 → 退出 3" 3 "$rc"
grep -q "恢复原文件，另写新的测试文件" <<< "$(st "$C" .last_phase_result.blocked_reason)" && ok "  提示里写明出路" || bad "  提示没写出路" "$(st "$C" .last_phase_result.blocked_reason)"
adv "$C" "$FID" --stage impl --next pdlc-review --autonomous --tests-changed "断言改严" >/dev/null; rc=$?
eq "自主模式带理由也不放行" 3 "$rc"
grep -q "恢复原文件，另写新的测试文件" <<< "$(st "$C" .last_phase_result.blocked_reason)" && ok "  自主模式的提示也写明出路" || bad "  自主模式的提示没写出路" "$(st "$C" .last_phase_result.blocked_reason)"
mv "$C/orig" "$C/tests/test_a.sh"; echo 'echo stricter' > "$C/tests/test_a_strict.sh"
adv "$C" "$FID" --stage impl --next pdlc-review --autonomous >/dev/null; rc=$?
eq "恢复原文件、另加新文件 → 自主模式也能推进" 0 "$rc"

echo "Test: 重跑 tdd 不能把改过的测试记成新基准"
C="$(mkproj)"
adv "$C" "$FID" --stage requirements --next pdlc-design --name audit >/dev/null
echo 1 > "$C/.unit_rc"
adv "$C" "$FID" --stage tdd --next pdlc-implement --produced tests/test_a.sh >/dev/null
echo 'echo weakened' > "$C/tests/test_a.sh"
adv "$C" "$FID" --stage tdd --next pdlc-implement --produced tests/test_a.sh >/dev/null; rc=$?
eq "改了已记指纹的测试再跑 tdd → 退出 3" 3 "$rc"
grep -q "已记过指纹的测试被改动" <<< "$(st "$C" .last_phase_result.blocked_reason)" && ok "  原因写明" || bad "  原因没写明" "$(st "$C" .last_phase_result.blocked_reason)"
echo 0 > "$C/.unit_rc"
adv "$C" "$FID" --stage impl --next pdlc-review >/dev/null; rc=$?
eq "  之后的 impl 照样被拦" 3 "$rc"
echo 1 > "$C/.unit_rc"; echo 'echo test2' > "$C/tests/test_b.sh"
adv "$C" "$FID" --stage tdd --next pdlc-implement --produced tests/test_b.sh --tests-changed "人确认原断言写错" >/dev/null; rc=$?
eq "人同意（交互模式带 --tests-changed）→ 推进" 0 "$rc"
eq "  新基准同时含旧测试与新测试" '["tests/test_a.sh","tests/test_b.sh"]' "$(st "$C" '.history[-1].tests_fingerprint | keys | tojson')"

echo "Test: --produced 的路径写法"
D="$(mkproj)"; mkdir -p "$D/pkg/testdata" "$D/tests/sub"
echo g > "$D/pkg/testdata/golden.json"; echo t > "$D/tests/sub/test_c.sh"; echo s > "$D/tests/sub/order.snap"
adv "$D" "$FID" --stage requirements --next pdlc-design --name audit >/dev/null
echo 1 > "$D/.unit_rc"
adv "$D" "$FID" --stage tdd --next pdlc-implement --produced "$D/tests/test_a.sh,./pkg/testdata/golden.json,tests/sub/,tests/nope.sh" >/dev/null; rc=$?
eq "绝对路径、./ 前缀、目录混写 → 推进" 0 "$rc"
eq "  全部规范成相对路径记了指纹（目录展开，testdata / .snap 算测试文件）" \
   '["pkg/testdata/golden.json","tests/sub/order.snap","tests/sub/test_c.sh","tests/test_a.sh"]' \
   "$(st "$D" '.history[-1].tests_fingerprint | keys | tojson')"
grep -q "找不到，未记指纹：tests/nope.sh" "$TMP/adv.err" && ok "  找不到的路径在 stderr 点名" || bad "  找不到的路径没提示" "$(cat "$TMP/adv.err")"

echo "Test: git 补记扫描认中文路径"
E="$(mkproj)"
( cd "$E" && git init -q && git add -A && git -c user.email=t@t -c user.name=t commit -qm init )
adv "$E" "$FID" --stage requirements --next pdlc-design --name audit >/dev/null
mkdir -p "$E/tests/订单"; echo x > "$E/tests/订单/test_下单.sh"; echo y > "$E/tests/test with space.sh"
echo 1 > "$E/.unit_rc"
adv "$E" "$FID" --stage tdd --next pdlc-implement >/dev/null
eq "没列进 --produced 的中文、带空格路径都补记了指纹" '["tests/test with space.sh","tests/订单/test_下单.sh"]' \
   "$(st "$E" '.history[-1].tests_fingerprint | keys | tojson')"

echo "Test: 并发推进不丢 history"
F="$(mkproj)"
adv "$F" "$FID" --stage requirements --next pdlc-design --name audit >/dev/null
for i in 1 2 3 4 5 6 7 8; do ( cd "$F" && "$BASH_BIN" "$ADV" "$FID" --stage design --next pdlc-tdd . >/dev/null 2>"$TMP/conc.$i"; echo "$?" >> "$TMP/conc.rc" ) & done; wait
eq "8 个并发的 design 推进 → history 多出 8 条" 9 "$(st "$F" '.history | length')"
eq "  每个都报成功（失败的话原因在这里）" "" "$(grep -v '^0$' "$TMP/conc.rc"; grep -h '^pdlc-advance' "$TMP"/conc.[0-9])"
# 等锁的读到持有者编号之后、动手接管之前，持有者正常结束、锁换了人：以前会先把别人刚拿到的锁挪走再看，
# 这一瞬间第三个进程就能进来，两个同时写。这里把空当撑到 2 秒，中途换人，看它碰不碰活人的锁
mkdir "$TMP/wide" "$TMP/stub"; cp bin/pdlc-*.sh "$TMP/wide/"
awk '{ print } index($0, "holder=\"$(cat \"$LOCK/pid\"") { print "    [ \"$holder\" != 999999 ] || { : > \"$SAW\"; sleep 2; }"; n++ } END { exit n != 1 }' bin/pdlc-advance.sh > "$TMP/wide/pdlc-advance.sh" || bad "没找到撑大空当的位置"
for c in mv rm; do printf '#!/bin/sh\nfor a in "$@"; do case "$a" in *.json.lock) [ "$(cat "$a/pid" 2>/dev/null)" = "$LIVE" ] && echo "%s $a" >> "$TOUCHED" ;; esac; done\nexec %s "$@"\n' "$c" "$(command -v "$c")" > "$TMP/stub/$c"; done; chmod +x "$TMP/stub/"*
F="$(mkproj)"; adv "$F" "$FID" --stage requirements --next pdlc-design --name audit >/dev/null
LK="$F/docs/.pdlc-state/$FID.json.lock"; mkdir "$LK"; echo 999999 > "$LK/pid"
( cd "$F" && PATH="$TMP/stub:$PATH" LIVE="$$" SAW="$TMP/saw" TOUCHED="$TMP/touched" "$BASH_BIN" "$TMP/wide/pdlc-advance.sh" "$FID" --stage design --next pdlc-tdd . >/dev/null 2>&1 ) & waiter=$!
for _ in $(seq 1 200); do [ -e "$TMP/saw" ] && break; sleep 0.1; done
echo "$$" > "$LK/pid"; sleep 3
eq "接管前锁换了人 → 不碰活人的锁" "" "$(cat "$TMP/touched" 2>/dev/null)"
eq "  也没趁机写" 1 "$(st "$F" '.history | length')"
rm -r "${LK:?}"; wait "$waiter"; eq "  锁放开后照常推进" 2 "$(st "$F" '.history | length')"
[ -e "$F/docs/.pdlc-state/$FID.json.lock" ] && bad "  锁没释放" || ok "  锁已释放"

echo "Test: 大状态文件"
G="$(mkproj)"
adv "$G" "$FID" --stage requirements --next pdlc-design --name audit >/dev/null
jq '.history = [range(0; 12000) | {stage: "design", done_at: "2026-12-20T10:00:00+08:00", produced: [], checks: {}}]' \
   "$G/docs/.pdlc-state/$FID.json" > "$G/big.json" && mv "$G/big.json" "$G/docs/.pdlc-state/$FID.json"
adv "$G" "$FID" --stage design --next pdlc-tdd >/dev/null; rc=$?
eq "超过 1MB 的状态文件照常推进（以前超过命令行长度上限）" 0 "$rc"
eq "  history 一条不少" 12001 "$(st "$G" '.history | length')"

echo "Test: 重构——动手前留底，收尾时比对"
rb() { local d="$1"; shift; OUTB="$( cd "$d" && "$BASH_BIN" "$ADV" "$FID" --stage refactor --baseline "$@" . 2>"$TMP/adv.err")"; rc=$?; }
rf() { local d="$1"; shift; OUTB="$( cd "$d" && "$BASH_BIN" "$ADV" "$FID" --stage refactor --next pdlc-review --name old-code "$@" . 2>"$TMP/adv.err")"; rc=$?; }
why() { jq -r '.blocked_reason | tostring' <<< "$OUTB"; }
hasw() { case "$(why)" in *"$2"*) ok "$1" ;; *) bad "$1" "原因是「$(why)」" ;; esac; }
gitp() { local d; d="$(mkproj)"; mkdir -p "$d/a b"; echo x > "$d/a b/中文.spec.ts"; echo 1 > "$d/src/a.sh"; ( cd "$d" && git init -q && git add -A && git -c user.name=t -c user.email=t@t commit -qm i ) >/dev/null 2>&1; printf '%s' "$d"; }
R="$(gitp)"
rf "$R"; eq "没留底就收尾 → 3" 3 "$rc"; hasw "  说明缺留底" '没有重构前的留底'
R="$(gitp)"; BF="$R/docs/.pdlc-state/_refactor-$FID.json"
rb "$R"; eq "留底 → 0" 0 "$rc"
eq "  记下测试数与当前提交" "2 $(git -C "$R" rev-parse HEAD)" "$(jq -r '"\(.tests) \(.commit)"' <<< "$OUTB")"
eq "  测试、检查配置、检查脚本都记了" '["a b/中文.spec.ts","docs/00_standards/test-commands.yml","scripts/lint.sh","scripts/unit.sh","tests/test_a.sh"]' "$(jq -c '.guarded | keys' "$BF")"
[ ! -f "$R/docs/.pdlc-state/$FID.json" ] && ok "  留底不建状态文件" || bad "  留底不建状态文件"
eq "  留底文件不影响状态体检" "" "$("$BASH_BIN" bin/pdlc-state-lint.sh "$R" 2>/dev/null)"
echo 2 > "$R/src/a.sh"; echo new > "$R/tests/test_new.sh"
rf "$R" --autonomous; eq "只改源码、新增测试 → 推进" 0 "$rc"
eq "  history 里记了留底" "2 string" "$(st "$R" '.history[-1].refactor_baseline | "\(.tests) \(.commit | type)"')"
[ ! -f "$BF" ] && ok "  推进后留底删掉" || bad "  推进后留底删掉"
for kind in 改测试 删测试 改检查命令 改检查脚本 改中文路径的测试; do
    R="$(gitp)"; rb "$R"
    case "$kind" in
        改测试) echo y > "$R/tests/test_a.sh"; w=tests/test_a.sh ;;
        删测试) rm "$R/tests/test_a.sh"; w='tests/test_a.sh（已删除）' ;;
        改检查命令) echo 'unit: "true"' > "$R/docs/00_standards/test-commands.yml"; w=test-commands.yml ;;
        改检查脚本) echo 'exit 0' > "$R/scripts/unit.sh"; w=scripts/unit.sh ;;
        改中文路径的测试) echo y > "$R/a b/中文.spec.ts"; w='a b/中文.spec.ts' ;;
    esac
    rf "$R"; eq "${kind} → 3" 3 "$rc"; hasw "  点名是哪个文件" "$w"
done
rf "$R" --tests-changed "改名牵连" --autonomous; eq "自主模式不能自己批准改测试 → 3" 3 "$rc"
rb "$R"; eq "改了测试再重新留底 → 3（不能洗白）" 3 "$rc"; hasw "  说明不能当新基准" '不能把改过的当成新基准'
rb "$R" --tests-changed "x" --autonomous; eq "  自主模式带理由也不行" 3 "$rc"
rf "$R" --tests-changed "改名牵连"; eq "人同意了改测试 → 推进" 0 "$rc"
eq "  理由进 auto_decisions" 1 "$(st "$R" '[.history[-1].auto_decisions[] | select(.chose == "改名牵连")] | length')"
R="$(gitp)"; echo 1 > "$R/.unit_rc"; rb "$R"; eq "重构前单测就红 → 不留底" 3 "$rc"; hasw "  说明先修绿" '先修绿'
R="$(gitp)"; rm "$R/docs/00_standards/test-commands.yml"; rb "$R"; eq "没有检查命令 → 不留底" 3 "$rc"; hasw "  指向 test-setup" 'pdlc-test-setup'
R="$(gitp)"; rm "$R/tests/test_a.sh" "$R/a b/中文.spec.ts"; rb "$R"; eq "没有测试文件 → 不留底" 3 "$rc"; hasw "  让先补测试" '补上测试'
echo '#[cfg(test)] mod tests {}' > "$R/src/lib.rs"; rb "$R"; eq "测试写在源文件里（Rust）→ 可以留底" 0 "$rc"
grep -q '没法按文件比对' "$TMP/adv.err" && ok "  提醒比不了" || bad "  提醒比不了"
R="$(gitp)"; echo 3 > "$R/src/a.sh"; rb "$R"; eq "已有没提交的源码改动：能留底" 0 "$rc"; grep -q 'src/a.sh' "$TMP/adv.err" && ok "  但要提醒" || bad "  但要提醒"
R="$(gitp)"; rb "$R"; echo 1 > "$R/.unit_rc"; rf "$R"; eq "重构后单测红 → 3" 3 "$rc"
[ -f "$R/docs/.pdlc-state/_refactor-$FID.json" ] && ok "  留底还在，修好可以再推进" || bad "  留底还在，修好可以再推进"
R="$(gitp)"; rb "$R"; echo '{' > "$R/docs/.pdlc-state/_refactor-$FID.json"; rf "$R"; eq "留底文件坏了 → 2" 2 "$rc"
R="$(mkproj)"; mkdir -p "$R/node_modules/x" "$R/tests/__pycache__"; echo 1 > "$R/node_modules/x/a.test.js"; echo 1 > "$R/tests/__pycache__/test_a.pyc"
rb "$R"; eq "不是 git 仓库也能留底，commit 是 null，不算依赖和缓存" "0 1 null" "$rc $(jq -r '"\(.tests) \(.commit)"' <<< "$OUTB")"
echo z > "$R/tests/test_a.sh"; rf "$R"; eq "  改测试照样拦" 3 "$rc"
# 独立审查找出来的绕过与误拦
gb() { R="$(gitp)"; "$@"; ( cd "$R" && git add -A && git -c user.name=t -c user.email=t@t commit -qm x ) >/dev/null 2>&1; rb "$R"; }
nogo() { rf "$R"; eq "$1 → 3" 3 "$rc"; }
go() { rf "$R"; eq "$1 → 推进" 0 "$rc"; }
wr() { mkdir -p "$R/$(dirname "$1")"; printf '%s\n' "$2" > "$R/$1"; }
for f in app/tests.py src/foo/tests.rs src/integrationTest/java/Helper.java My.UnitTests/Fixture.cs js/test.js js/foo-test.js src/TestFoo.java pytest.ini package.json Makefile; do gb wr "$f" 1; wr "$f" 2; nogo "改 $f"; done
gb wr .gitignore 'docs/'; wr docs/00_standards/test-commands.yml 'unit: "true"'; nogo "检查配置被 .gitignore 忽略，改了也拦"
ig() { wr .gitignore tests/local_test.py; wr tests/local_test.py 1; }; gb ig; wr tests/local_test.py 2; nogo "被忽略的测试改了也拦"
sc() { wr backend/跑测试.sh 'exit 0'; wr docs/00_standards/test-commands.yml 'unit: "cd backend && bash 跑测试.sh"'; }; gb sc; wr backend/跑测试.sh 'exit 0 # x'; nogo "cd 到子目录跑的中文名脚本改了也拦"
lt() { wr docs/00_standards/test-commands.yml "$(printf 'unit: "bash scripts/unit.sh"\nlint: "true src/a.sh"')"; }; gb lt; wr src/a.sh 2; go "只是被 lint 检查的源码可以改"
gb true; wr tests/conftest.py 'collect_ignore = ["a"]'; nogo "新冒出来的 conftest.py"; hasw "  说明是新增配置" '新增的测试配置'
sl() { mkdir -p "$R/shared"; mv "$R/tests/test_a.sh" "$R/shared/check_a.sh"; rmdir "$R/tests"; ln -s shared "$R/tests"; }; gb sl; wr shared/check_a.sh 2; nogo "测试目录是符号链接"
git init -q "$TMP/subsrc" && ( cd "$TMP/subsrc" && echo 1 > test_s.py && git add -A && git -c user.name=t -c user.email=t@t commit -qm s )
sm() { git -C "$R" -c protocol.file.allow=always submodule add -q "$TMP/subsrc" subm >/dev/null 2>&1; }; gb sm; wr subm/test_s.py 2; nogo "子模块里的测试"
gb true; mv "$R/tests/test_a.sh" "$R/tests/Test_a.sh"; nogo "只改大小写的改名"
gb true; wr tests/last.log 1; wr tests/.DS_Store 1; go "测试跑出来的日志和 .DS_Store 不拦"
jv() { wr src/main/java/x/spec/UserSpec.java 1; }; gb jv; wr src/main/java/x/spec/UserSpec.java 2; go "src/main 下的 Spec 类是源码"
mkdir -p "$TMP/nosha"; printf '#!/bin/sh\nexit 1\n' > "$TMP/nosha/shasum"; cp "$TMP/nosha/shasum" "$TMP/nosha/sha256sum"; chmod +x "$TMP/nosha/"*
R="$(gitp)"; PATH="$TMP/nosha:$PATH" rb "$R"; eq "哈希算不出来 → 2，不能当留好了" 2 "$rc"; [ ! -f "$R/docs/.pdlc-state/_refactor-$FID.json" ] && ok "  没写留底" || bad "  没写留底"
gb true; wr tests/test_a.sh 2; rb "$R" --tests-changed "理由甲"; rf "$R"; eq "重新留底的理由收尾时记进状态" 1 "$(st "$R" '[.history[-1].auto_decisions[] | select(.chose == "理由甲")] | length')"
mkdir -p "$TMP/victim"; echo 1 > "$TMP/victim/f"; R="$(gitp)"; GTMP="$TMP/victim" adv "$R" "$FID" --stage design --next pdlc-tdd --name x >/dev/null; [ -f "$TMP/victim/f" ] && ok "环境里有同名变量时不误删别的目录" || bad "环境里有同名变量时不误删别的目录"
git init -q "$TMP/outer"; echo 'proj/' > "$TMP/outer/.gitignore"; R="$(gitp)"; rm -rf "$R/.git"; cp -R "$R" "$TMP/outer/proj"; R="$TMP/outer/proj"; rb "$R"; eq "项目根被外层仓库忽略也能留底" "0 2 null" "$rc $(jq -r '"\(.tests) \(.commit)"' <<< "$OUTB")"
R="$(mkproj)"; adv "$R" "$FID" --stage impl --baseline >/dev/null; eq "--baseline 只能配 refactor → 2" 2 "$?"
adv "$R" "$FID" --stage refactor --baseline --next pdlc-review >/dev/null; eq "--baseline 不接 --next → 2" 2 "$?"

# ─── Windows（Git for Windows 自带的 Git Bash）：在 macOS 上用垫片模拟，没有真机验证 ───
echo "Test: Windows jq.exe 输出 CRLF——判定必须与正常 jq 一致"
# 垫片：不带 -b 时把输出每行补上 \r（jq.exe 在 Windows 上的默认行为），带 -b 时输出 LF（真 jq.exe 的 -b 行为）
REAL_JQ="$(command -v jq)"
SHIM="$TMP/crlf-jq"; mkdir -p "$SHIM"
cat > "$SHIM/jq" <<SHIMEOF
#!/bin/bash
binary=0; args=()
for a in "\$@"; do
    case "\$a" in -b|--binary) binary=1 ;; *) args[\${#args[@]}]="\$a" ;; esac
done
if [ "\$binary" = 1 ]; then exec "$REAL_JQ" "\${args[@]}"; fi
"$REAL_JQ" "\${args[@]}" | sed 's/\$/\r/'
exit "\${PIPESTATUS[0]}"
SHIMEOF
chmod +x "$SHIM/jq"
eq "垫片自检：不带 -b 输出 CRLF" "true"$'\r' "$(PATH="$SHIM:$PATH" jq -r '.a' <<< '{"a":true}')"
eq "垫片自检：带 -b 输出 LF" "true" "$(PATH="$SHIM:$PATH" jq -b -r '.a' <<< '{"a":true}')"
# 同一套场景跑一遍，把关键判定拼成一行：红灯成立的 rc、绿灯被拒的 rc、checks 合并、指纹键、测试被改后的 rc
win_scenario() {  # win_scenario <PATH 前缀，空串 = 正常 jq>
    local pre="$1" d r1 r2 r3 r4 out
    d="$(mkproj)"
    ( cd "$d" && PATH="${pre}${pre:+:}$PATH" "$BASH_BIN" "$ADV" "$FID" --stage requirements --next pdlc-design --name winx . ) >/dev/null 2>&1
    echo 0 > "$d/.unit_rc"
    ( cd "$d" && PATH="${pre}${pre:+:}$PATH" "$BASH_BIN" "$ADV" "$FID" --stage tdd --next pdlc-implement --produced tests/test_a.sh . ) >/dev/null 2>&1; r1=$?
    echo 1 > "$d/.unit_rc"
    ( cd "$d" && PATH="${pre}${pre:+:}$PATH" "$BASH_BIN" "$ADV" "$FID" --stage tdd --next pdlc-implement --produced tests/test_a.sh . ) >/dev/null 2>&1; r2=$?
    echo 0 > "$d/.unit_rc"
    ( cd "$d" && PATH="${pre}${pre:+:}$PATH" "$BASH_BIN" "$ADV" "$FID" --stage impl --next pdlc-review . ) >/dev/null 2>&1; r3=$?
    echo 'echo tampered' > "$d/tests/test_a.sh"
    ( cd "$d" && PATH="${pre}${pre:+:}$PATH" "$BASH_BIN" "$ADV" "$FID" --stage review --next pdlc-ship . ) >/dev/null 2>&1; r4=$?
    out="$(jq -c '{stage: .current_stage, ok: .last_phase_result.ok, checks: .last_phase_result.checks, fp: ((.history[] | select(.tests_fingerprint != null) | .tests_fingerprint | keys) // null)}' "$d/docs/.pdlc-state/$FID.json")"
    printf 'rc=%s,%s,%s,%s %s' "$r1" "$r2" "$r3" "$r4" "$out"
}
normal_res="$(win_scenario "")"
shim_res="$(win_scenario "$SHIM")"
eq "正常 jq 下场景结果符合预期（绿灯被拒 3、红灯 0、实现 0、测试被改 3）" "rc=3,0,0,3" "${normal_res%% *}"
eq "CRLF jq 垫片下：红灯 / checks 合并 / 指纹的判定与正常 jq 一致" "$normal_res" "$shim_res"

echo "Test: Windows——pdlc-guard.sh 的反斜杠路径与找不到同目录脚本"
WG="$(mkproj)"
printf 'state_write_guard: on\nlint_on_stop: on\n' > "$WG/docs/00_standards/pdlc-hooks.yml"
eq "反斜杠绝对路径（C:\\proj\\docs\\.pdlc-state\\F….json）→ deny" deny \
    "$(pre "$WG" "C:\\proj\\docs\\.pdlc-state\\${FID}.json" | jq -r '.hookSpecificOutput.permissionDecision // empty')"
eq "反斜杠相对路径（docs\\.pdlc-state\\B….json）→ deny" deny \
    "$(pre "$WG" 'docs\.pdlc-state\B20261012-090000.json' | jq -r '.hookSpecificOutput.permissionDecision // empty')"
eq "反斜杠路径但不是状态文件 → 放行" "" "$(pre "$WG" 'C:\proj\src\a.sh')"
eq "CRLF jq 垫片下：写状态文件仍被 deny" deny \
    "$(PATH="$SHIM:$PATH" pre "$WG" "$WG/docs/.pdlc-state/$FID.json" | tr -d '\r' | jq -r '.hookSpecificOutput.permissionDecision // empty')"
# 定位自身目录：脚本文件名里带一个反斜杠（$d/bin\pdlc-guard.sh），dirname 不认它是分隔符 → 得到 $d 而不是 $d/bin。
# 换成正斜杠后才找得到 $d/bin/pdlc-state-lint.sh（在 Windows 上同理：C:\x\bin\g.sh 的 dirname 是 "."）
GD="$TMP/guard-home"; mkdir -p "$GD/bin"
cp bin/pdlc-state-lint.sh "$GD/bin/"; cp bin/pdlc-guard.sh "$GD/bin/pdlc-guard.sh"; cp bin/pdlc-guard.sh "$GD/"'bin\pdlc-guard.sh'
SG="$(mkproj)"
printf 'lint_on_stop: on\n' > "$SG/docs/00_standards/pdlc-hooks.yml"
( cd "$SG" && git init -q && git add -A && git -c user.name=t -c user.email=t@example.invalid commit -qm init ) >/dev/null 2>&1
printf '{"feature_id":"%s","current_stage":"impl","history":[],"next_step":"x y","created_at":"2026-10-12"}\n' "$FID" > "$SG/docs/.pdlc-state/$FID.json"
stop_via() {  # stop_via <守卫脚本路径>
    jq -n --arg c "$SG" '{hook_event_name: "Stop", cwd: $c, stop_hook_active: false}' | CLAUDE_PROJECT_DIR="$SG" "$BASH_BIN" "$1" stop
}
eq "以带反斜杠的路径调用，仍找到同目录的体检脚本 → block" block "$(stop_via "$GD"'/bin\pdlc-guard.sh' | jq -r '.decision // empty')"
# 失败时关闭：同目录没有体检脚本时不能静默放行
mkdir -p "$TMP/guard-alone"; cp bin/pdlc-guard.sh "$TMP/guard-alone/"
out="$(stop_via "$TMP/guard-alone/pdlc-guard.sh")"
eq "找不到同目录的 pdlc-state-lint.sh → block（不静默放行）" block "$(jq -r '.decision // empty' <<< "$out")"
grep -q 'pdlc-state-lint.sh' <<< "$(jq -r '.reason // empty' <<< "$out")" && ok "block 理由点名缺的脚本" || bad "block 理由没点名缺的脚本"

echo "Test: Windows——pdlc-advance.sh 以反斜杠路径调用时仍找得到同目录的 pdlc-checks.sh"
AD="$TMP/adv-home"; mkdir -p "$AD/bin"
cp bin/pdlc-advance.sh bin/pdlc-ac.sh bin/pdlc-checks.sh bin/pdlc-docs.sh bin/pdlc-state-lint.sh "$AD/bin/"; cp bin/pdlc-advance.sh "$AD/"'bin\pdlc-advance.sh'
WA="$(mkproj)"
( cd "$WA" && "$BASH_BIN" "$ADV" "$FID" --stage requirements --next pdlc-design --name winx . ) >/dev/null 2>&1
echo 1 > "$WA/.unit_rc"
( cd "$WA" && "$BASH_BIN" "$AD"'/bin\pdlc-advance.sh' "$FID" --stage tdd --next pdlc-implement --produced tests/test_a.sh . ) >/dev/null 2>"$TMP/adv.err"; rc=$?
eq "反斜杠路径调用 tdd（要跑 checks）→ 退出 0" 0 "$rc"
grep -q '找不到同目录' "$TMP/adv.err" && bad "仍报找不到同目录脚本" "$(cat "$TMP/adv.err")" || ok "没有找不到同目录脚本的报错"

echo "Test: jq 1.5 拒绝运行（缺 IN / walk / round，以前直接出错）"
# 包住真 jq 的假 jq，装成 1.5：IN 探测报错、--version 回 jq-1.5，其余照常转给真 jq
mkoldjq() { mkdir -p "$1"; printf '#!/bin/bash\ncase "$*" in *"IN(1)"*) echo "jq: error: IN/1 is not defined" >&2; exit 3 ;; --version) echo jq-1.5; exit 0 ;; esac\nexec "%s" "$@"\n' "$(command -v jq)" > "$1/jq"; chmod +x "$1/jq"; }
mkoldjq "$TMP/jq-old"
P="$(mkproj)"
( cd "$P" && PATH="$TMP/jq-old:$PATH" "$BASH_BIN" "$ADV" "$FID" --stage requirements --next pdlc-design --name x . ) >/dev/null 2>"$TMP/adv.err"; rc=$?
eq "jq 1.5 → 退出 2" 2 "$rc"
grep -q 'jq 版本太老（jq-1.5），需要 1.6 及以上' "$TMP/adv.err" && ok "jq 1.5 点名版本、要 1.6 以上" || bad "jq 1.5 的报错没点名版本" "$(cat "$TMP/adv.err")"
[ -f "$P/docs/.pdlc-state/$FID.json" ] && bad "jq 1.5 下仍写了状态文件" || ok "jq 1.5 下不写状态文件"

echo "Test: 阶段开始时间"
P="$(mkproj)"; SF="$P/docs/.pdlc-state/_started-$FID.json"
iso='^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9:]{8}[+-][0-9]{2}:[0-9]{2}$'
started() { st "$P" "([.history[] | select(.stage == \"$1\")] | last).started_at"; }
adv "$P" "$FID" --stage design --start >/dev/null; rc=$?
eq "还没有状态文件时记开始 → 0，不挡路" 0 "$rc"; [ -e "$SF" ] && bad "  却写了文件" || ok "  不写文件"
adv "$P" "$FID" --stage requirements --next pdlc-design --name x >/dev/null
eq "功能ID 的时间离现在太远（补录的老功能）→ 不拿它当需求开始时间" null "$(started requirements)"
adv "$P" "$FID" --stage design --start >/dev/null; rc=$?
eq "记开始 → 0" 0 "$rc"
eq "  没动状态机" "requirements|1" "$(st "$P" .current_stage)|$(st "$P" '.history | length')"
jq -c '.at = "2026-01-02T03:04:05+08:00"' "$SF" > "$SF.n" && mv "$SF.n" "$SF"
adv "$P" "$FID" --stage design --start >/dev/null
eq "同一阶段再记一次 → 保留最早的" "2026-01-02T03:04:05+08:00" "$(jq -r .at "$SF")"
adv "$P" "$FID" --stage design --next pdlc-tdd --blocked "等人" >/dev/null
[ -e "$SF" ] && ok "没推进 → 开始时间留着" || bad "没推进却把开始时间丢了"
adv "$P" "$FID" --stage design --next pdlc-tdd >/dev/null
eq "推进时写进 history" "2026-01-02T03:04:05+08:00" "$(started design)"
[ -e "$SF" ] && bad "推进后没清掉" || ok "推进后清掉"
adv "$P" "$FID" --stage tdd --start >/dev/null
grep -qE "$iso" <<< "$(jq -r .at "$SF")" && ok "写的是带时区的时间" || bad "时间格式不对" "$(cat "$SF")"
adv "$P" "$FID" --stage impl --start >/dev/null
eq "换了阶段 → 重新记" impl "$(jq -r .stage "$SF")"
echo 1 > "$P/.unit_rc"; adv "$P" "$FID" --stage tdd --next pdlc-implement --produced tests/test_a.sh >/dev/null
eq "记的是别的阶段 → 不拿来用" null "$(started tdd)"
echo 0 > "$P/.unit_rc"
for v in '{"stage":"impl","at":"2999-01-01T00:00:00+08:00"}' '{"stage":"impl","at":"昨天"}' '{"stage":"impl","at":5}' '[]' '坏的' ''; do
    printf '%s' "$v" > "$SF"; adv "$P" "$FID" --stage impl --next pdlc-review >/dev/null; rc=$?
    eq "开始时间不可信（${v:-空文件}）→ 照常推进，不写" "0|null" "$rc|$(started impl)"
done
adv "$P" "$FID" --stage impl --next pdlc-review >/dev/null; eq "没记过开始 → 照常推进，不写" null "$(started impl)"
adv "$P" "$FID" --stage impl --start --next pdlc-review >/dev/null; eq "--start 不和别的选项混用 → 2" 2 "$?"
adv "$P" "$FID" --stage ship --start >/dev/null; eq "--start 只给干活的阶段 → 2" 2 "$?"
eq "体检没有新偏差" "" "$("$BASH_BIN" bin/pdlc-state-lint.sh "$P" 2>/dev/null | grep started || true)"
F2="F$(date +%Y%m%d-%H%M%S)"; P="$(mkproj)"
adv "$P" "$F2" --stage requirements --next pdlc-design --name x >/dev/null
eq "刚分配的功能ID → 需求从分配那一刻算起" "$(sed -E 's/F(....)(..)(..)-(..)(..)(..)/\1-\2-\3T\4:\5:\6/' <<< "$F2")" "$(jq -r '.history[0].started_at[0:19]' "$P/docs/.pdlc-state/$F2.json")"

F3="F$(date +%Y%m%d)-000000"; adv "$P" "$F3" --stage requirements --next pdlc-design --name x >/dev/null
eq "随手写的整点 ID → 不当成开始时间" null "$(jq -r '.history[0].started_at' "$P/docs/.pdlc-state/$F3.json")"

echo ""
echo "Final: $pass passed, $fail failed"
[[ "$fail" -eq 0 ]]
