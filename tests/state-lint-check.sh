#!/usr/bin/env bash
# bin/pdlc-state-lint.sh 回归测试（A-det：确定性脚本，用构造的状态文件测，不烧模型额度）。
#
# 背景：拿一个「半接入」PDLC 的真实项目跑 /pdlc-status、/pdlc-relate impact、/pdlc-retro，
# 三条命令都跑完了，但结论里有错——两个不同的 skill 各自拿状态文件里的 terminal_state
# （状态机契约里根本没有这个字段）当成「已抵达终态」；阶段名 prd / implementation /
# implement 混写，被静默归一化后算进表头数字；done_at 只有日期精度，阶段耗时全算成 0.0h。
# 命令本身没坏，坏在**读侧没有任何契约体检**：输入不合契约时模型只能边猜边算，
# 猜出来的东西还被当成了结论。
#
# 本脚本把体检做成确定性代码——同样的输入永远得到同样的偏差清单。退出码三态：
#   0 = 已体检、全部合契约
#   1 = 已体检、有偏差（仍可继续，但结论必须先披露这些偏差）
#   2 = 无法体检（无状态目录 / 缺 jq）——「查不了」绝不能当成「没问题」
set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
cd "$SCRIPT_DIR" || exit 1

LINT="$SCRIPT_DIR/bin/pdlc-state-lint.sh"
# 脚本在 bin/ 下、会在用户机器上直接执行，必须兼容 macOS 自带的 bash 3.2——
# 有 /bin/bash 就用它跑，PATH 上的 Homebrew bash 5 会放过 3.2 跑不了的写法。
LINT_BASH="bash"
[ -x /bin/bash ] && LINT_BASH="/bin/bash"

pass=0
fail=0

if ! command -v jq >/dev/null 2>&1; then
    echo "⚠️  jq 未安装，无法运行 state-lint 测试——这不算通过" >&2
    exit 1
fi

TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

new_proj() { local d="$TMP/p$RANDOM$RANDOM"; mkdir -p "$d/docs/.pdlc-state"; printf '%s' "$d"; }
put() { printf '%s\n' "$3" > "$1/docs/.pdlc-state/$2"; }   # put <项目> <文件名> <JSON>

OUT=""
RC=0
lint() { OUT="$("$LINT_BASH" "$LINT" "$1" 2>/dev/null)"; RC=$?; }

# has <代码> [文件名子串] —— 输出里是否有该偏差代码（且文件列含该子串）
has() { awk -F'\t' -v c="$1" -v f="${2:-}" '$2==c && index($1,f){hit=1} END{exit !hit}' <<< "$OUT"; }
# has_detail <代码> <文件名子串> <说明子串> —— 同上，且说明列含该子串
has_detail() { awk -F'\t' -v c="$1" -v f="$2" -v d="$3" '$2==c && index($1,f) && index($3,d){hit=1} END{exit !hit}' <<< "$OUT"; }

ok()  { echo "  ✓ $1"; pass=$((pass + 1)); }
bad() { echo "  ✗ $1"; [ -n "${2:-}" ] && printf '    %s\n' "$2"; fail=$((fail + 1)); }
assert_rc()   { if [ "$RC" = "$2" ]; then ok "$1"; else bad "$1" "退出码 ${RC}，期望 $2；输出：$OUT"; fi; }
assert_has()  { if has "$2" "${3:-}"; then ok "$1"; else bad "$1" "未找到偏差代码 $2（${3:-任意文件}）；输出：$OUT"; fi; }
assert_none() { if has "$2" "${3:-}"; then bad "$1" "不该出现 $2；输出：$OUT"; else ok "$1"; fi; }
assert_grep() { if grep -qF -- "$2" <<< "$OUT"; then ok "$1"; else bad "$1" "输出未含「$2」：$OUT"; fi; }

# 合契约的状态机（字段、阶段短名、时间精度、关系块形态都按 state-update.md）
CLEAN_A='{"feature_id":"F20260728-101500","feature_name":"calc-add",
 "created_at":"2026-07-28T10:15:00+08:00","current_stage":"impl","run_mode":"interactive",
 "history":[{"stage":"requirements","done_at":"2026-07-28T10:20:00+08:00","produced":[]},
            {"stage":"impl","done_at":"2026-07-28T11:00:00+08:00","produced":[]}],
 "last_phase_result":{"stage":"impl","ok":true,"advanced_to":"review","checks":{},
   "blocked_reason":null,"at":"2026-07-28T11:00:00+08:00"},
 "relations":{"extends":[],"depends_on":["F20260727-090000"],"supersedes":[],"resolves":[],
   "conflicts_with":[],"relates_to":[]},
 "next_step":"pdlc-review"}'
# 已到终态的（current_stage 以 _done 结尾），也是 A 的 depends_on 目标
CLEAN_B='{"feature_id":"F20260727-090000","feature_name":"calc-base",
 "created_at":"2026-07-27T09:00:00+08:00","current_stage":"ship_done","run_mode":"interactive",
 "history":[{"stage":"review","done_at":"2026-07-27T18:00:00+08:00","produced":[]},
            {"stage":"ship","done_at":"2026-07-27T19:00:00+08:00","produced":["VERSION"]}],
 "last_phase_result":{"stage":"ship","ok":true,"advanced_to":null,"checks":{},
   "blocked_reason":null,"at":"2026-07-27T19:00:00+08:00"},
 "next_step":null}'

echo "Test: 合契约的状态机"
P="$(new_proj)"
put "$P" F20260728-101500.json "$CLEAN_A"
put "$P" F20260727-090000.json "$CLEAN_B"
lint "$P"
assert_rc "全部合契约 → 退出 0" 0
if [ -z "$OUT" ]; then ok "无偏差行"; else bad "无偏差行" "实际：$OUT"; fi

echo "Test: 读侧跳过的非状态文件"
# 与状态栏同一条规则：_ 前缀是索引文件、statusline.json 是配置，都不是功能状态机
put "$P" _relations.json '{"nodes":{},"edges":[],"index":{}}'
put "$P" statusline.json '{"window":5}'
lint "$P"
assert_rc "_relations.json / statusline.json 不参与体检 → 仍退出 0" 0

echo "Test: 半接入形态——每类偏差一份文件，逐条对得上"
P="$(new_proj)"
put "$P" F20260727-090000.json "$CLEAN_B"

# ① terminal_state 写进了状态机实例（它只是 skill frontmatter 的字段）+ 表外字段 title
put "$P" F20260801-01.json '{"feature_id":"F20260801-01","feature_name":"a",
 "created_at":"2026-08-01T09:00:00+08:00","current_stage":"review","history":[],
 "last_phase_result":{"stage":"review","ok":true,"at":"2026-08-01T09:00:00+08:00"},
 "next_step":"pdlc-ship","terminal_state":"review_done","title":"标题"}'
# ② 缺 created_at、缺 last_phase_result
put "$P" F20260801-02.json '{"feature_id":"F20260801-02","feature_name":"b",
 "current_stage":"review","history":[],"next_step":"pdlc-ship"}'
# ③ 阶段名用了别名（prd / implementation / implement）与完全未知的名字
put "$P" F20260801-03.json '{"feature_id":"F20260801-03","feature_name":"c",
 "created_at":"2026-08-01T09:00:00+08:00","current_stage":"review",
 "history":[{"stage":"prd","done_at":"2026-08-01T09:10:00+08:00"},
            {"stage":"implementation","done_at":"2026-08-01T10:00:00+08:00"},
            {"stage":"implement","done_at":"2026-08-01T11:00:00+08:00"},
            {"stage":"polish","done_at":"2026-08-01T12:00:00+08:00"}],
 "last_phase_result":{"stage":"review","ok":true,"at":"2026-08-01T12:00:00+08:00"},
 "next_step":"pdlc-ship"}'
# ④ next_step 带散文后缀、done_at 只有日期
put "$P" F20260801-04.json '{"feature_id":"F20260801-04","feature_name":"d",
 "created_at":"2026-08-01T09:00:00+08:00","current_stage":"review",
 "history":[{"stage":"review","done_at":"2026-08-01"}],
 "last_phase_result":{"stage":"review","ok":true,"at":"2026-08-01T09:00:00+08:00"},
 "next_step":"pdlc-ship（等评审通过）"}'
# ⑤ relations 是数组而不是六键对象
put "$P" F20260801-05.json '{"feature_id":"F20260801-05","feature_name":"e",
 "created_at":"2026-08-01T09:00:00+08:00","current_stage":"review","history":[],
 "last_phase_result":{"stage":"review","ok":true,"at":"2026-08-01T09:00:00+08:00"},
 "relations":[{"type":"blocks","target":"导出模块"}],"next_step":"pdlc-ship"}'
# ⑥ relations 是对象，但键在六类之外、目标不是 feature ID、目标 ID 无对应状态文件
put "$P" F20260801-06.json '{"feature_id":"F20260801-06","feature_name":"f",
 "created_at":"2026-08-01T09:00:00+08:00","current_stage":"review","history":[],
 "last_phase_result":{"stage":"review","ok":true,"at":"2026-08-01T09:00:00+08:00"},
 "relations":{"extends":["F20260727-090000"],"blocks":["F20260727-090000"],
   "depends_on":["F0-infra","F20269999-000000"]},
 "next_step":"pdlc-ship"}'
# ⑦ 走的是修复流程（history 有 fix / bugfix 阶段），ID 却是 F 开头
put "$P" F20260801-07.json '{"feature_id":"F20260801-07","feature_name":"g",
 "created_at":"2026-08-01T09:00:00+08:00","current_stage":"review",
 "history":[{"stage":"bugfix","done_at":"2026-08-01T09:30:00+08:00"}],
 "last_phase_result":{"stage":"review","ok":true,"at":"2026-08-01T09:30:00+08:00"},
 "next_step":"pdlc-ship"}'
# ⑧ JSON 本身损坏
printf '{"feature_id": "F20260801-08", ' > "$P/docs/.pdlc-state/F20260801-08.json"
# ⑨ current_stage 既不是短名、也不以 _done 结尾
put "$P" F20260801-09.json '{"feature_id":"F20260801-09","feature_name":"i",
 "created_at":"2026-08-01T09:00:00+08:00","current_stage":"polishing","history":[],
 "last_phase_result":{"stage":"review","ok":true,"at":"2026-08-01T09:00:00+08:00"},
 "next_step":"pdlc-ship"}'

snap() { (cd "$1" && find . -type f -exec cksum {} + | sort); }   # cksum 是 POSIX 自带的，shasum 在精简的 Linux 上没有
before="$(snap "$P")"
lint "$P"
after="$(snap "$P")"
assert_rc "有偏差 → 退出 1（可继续，但须披露）" 1
assert_has "terminal_state 写进实例 → terminal_state-in-instance" terminal_state-in-instance F20260801-01
assert_has "表外顶层字段 title → non-contract-field"               non-contract-field F20260801-01
if has_detail non-contract-field F20260801-01 terminal_state; then
    bad "terminal_state 不重复报成普通表外字段" "$OUT"
else
    ok "terminal_state 不重复报成普通表外字段"
fi
assert_has "缺 created_at → missing-field"                          missing-field F20260801-02
assert_grep "missing-field 的说明点名字段"                          "created_at"
assert_has "缺 last_phase_result → missing-last_phase_result"       missing-last_phase_result F20260801-02
assert_has "阶段别名 → stage-alias"                                 stage-alias F20260801-03
assert_grep "别名说明给出归一化目标 prd→requirements"               "prd→requirements"
assert_grep "别名说明给出归一化目标 implementation→impl"            "implementation→impl"
assert_grep "别名说明给出归一化目标 implement→impl"                 "implement→impl"
assert_has "未知阶段名 → stage-unknown"                             stage-unknown F20260801-03
assert_has "next_step 带散文 → next_step-not-command"               next_step-not-command F20260801-04
assert_has "done_at 只有日期 → timestamp-no-time"                   timestamp-no-time F20260801-04
assert_has "relations 为数组 → relations-not-object"                relations-not-object F20260801-05
assert_has "relations 表外类型 blocks → relations-unknown-type"     relations-unknown-type F20260801-06
assert_has "relations 目标不是 ID → relations-target-not-id"        relations-target-not-id F20260801-06
assert_has "relations 目标 ID 无状态文件 → relations-dangling"      relations-dangling F20260801-06
if has_detail relations-dangling F20260801-06 F20260727-090000; then
    bad "指向存在文件的 ID 不报悬空" "$OUT"
else
    ok "指向存在文件的 ID 不报悬空"
fi
assert_has "修复流程却是 F 开头 → id-prefix-mismatch"               id-prefix-mismatch F20260801-07
assert_has "JSON 损坏 → json-invalid"                               json-invalid F20260801-08
assert_has "current_stage 非法 → current_stage-unknown"            current_stage-unknown F20260801-09
assert_none "以 _done 结尾的 current_stage 不误报"                  current_stage-unknown F20260727-090000
# 体检只读：它会在用户项目里跑，不许动任何文件
if [ "$before" = "$after" ]; then ok "体检前后项目文件逐字节不变（只读）"; else bad "体检改动了项目文件"; fi
assert_none "合契约的那份不被误报"                                  missing-field F20260727-090000

# 输出格式是给 skill 与后续工具消费的：每行恰好三列（文件 / 代码 / 说明）
if awk -F'\t' 'NF!=3{b=1} END{exit b}' <<< "$OUT"; then ok "每行恰好三列（文件 / 代码 / 说明）"; else bad "每行恰好三列" "$OUT"; fi

echo "Test: 字段在、但类型不对（只查「有没有」会把它们放过去）"
# 评审指出：missing-field 只用 has() 判断，current_stage 是数字、history 不是数组这类文件
# 会一路绿到底，报成「合契约」——正是体检最该防的假绿。
assert_detail() { # assert_detail <描述> <代码> <文件名子串> <说明子串>
    if has_detail "$2" "$3" "$4"; then ok "$1"; else bad "$1" "未找到 $2（$3 / $4）；输出：$OUT"; fi
}
P="$(new_proj)"
put "$P" F20260727-090000.json "$CLEAN_B"
# ① current_stage、created_at 是数字
put "$P" F20260802-01.json '{"feature_id":"F20260802-01","feature_name":"t1",
 "created_at":20260802,"current_stage":123,"history":[],
 "last_phase_result":{"stage":"review","ok":true,"at":"2026-08-02T09:00:00+08:00"},
 "next_step":"pdlc-ship"}'
# ② history、last_phase_result 是字符串
put "$P" F20260802-02.json '{"feature_id":"F20260802-02","feature_name":"t2",
 "created_at":"2026-08-02T09:00:00+08:00","current_stage":"review","history":"见 PR 描述",
 "last_phase_result":"ok","next_step":"pdlc-ship"}'
# ③ history 里混了非对象条目，另一条的 stage 是数字
put "$P" F20260802-03.json '{"feature_id":"F20260802-03","feature_name":"t3",
 "created_at":"2026-08-02T09:00:00+08:00","current_stage":"review",
 "history":["tdd 已完成",{"stage":5,"done_at":"2026-08-02T10:00:00+08:00"}],
 "last_phase_result":{"stage":"review","ok":true,"at":"2026-08-02T10:00:00+08:00"},
 "next_step":"pdlc-ship"}'
lint "$P"
assert_rc "类型不对 → 退出 1，不能当成合契约" 1
assert_detail "current_stage 是数字 → field-type-invalid"          field-type-invalid F20260802-01 current_stage
assert_detail "created_at 是数字 → field-type-invalid"             field-type-invalid F20260802-01 created_at
assert_none   "类型不对的 created_at 不再报成 timestamp-no-time"   timestamp-no-time F20260802-01
assert_none   "类型不对的 current_stage 不再报成 current_stage-unknown" current_stage-unknown F20260802-01
assert_detail "history 是字符串 → field-type-invalid"              field-type-invalid F20260802-02 history
assert_detail "last_phase_result 是字符串 → field-type-invalid"    field-type-invalid F20260802-02 last_phase_result
assert_detail "history 混入非对象条目 → field-type-invalid"        field-type-invalid F20260802-03 "history[0]"
assert_detail "history 条目的 stage 是数字 → field-type-invalid"   field-type-invalid F20260802-03 "history[1].stage"
assert_none   "合契约的那份仍不误报"                               field-type-invalid F20260727-090000

echo "Test: checks 的键名 / 类型、ok 与 checks 一致、_done 来源"
P="$(new_proj)"
put "$P" F20260727-090000.json "$CLEAN_B"
# ① 键名照抄了 yml 的 unit / lint，值写成字符串摘要
put "$P" F20260802-101500.json '{"feature_id":"F20260802-101500","feature_name":"a",
 "created_at":"2026-08-02T10:15:00+08:00","current_stage":"tdd","history":[],
 "last_phase_result":{"stage":"impl","ok":false,"checks":{"unit":"4 passed, 1 failed","lint_clean":"ok"},
   "at":"2026-08-02T10:15:00+08:00"},"next_step":"pdlc-implement"}'
# ② ok=true，但 tests_pass=false
put "$P" F20260802-101600.json '{"feature_id":"F20260802-101600","feature_name":"b",
 "created_at":"2026-08-02T10:16:00+08:00","current_stage":"impl","history":[],
 "last_phase_result":{"stage":"impl","ok":true,"checks":{"tests_pass":false,"lint_clean":true},
   "at":"2026-08-02T10:16:00+08:00"},"next_step":"pdlc-review"}'
# ③ 旧版的 _done 写法（review 完就写了 review_done，分不清是否已发布）
put "$P" F20260802-101700.json '{"feature_id":"F20260802-101700","feature_name":"c",
 "created_at":"2026-08-02T10:17:00+08:00","current_stage":"review_done","history":[],
 "last_phase_result":{"stage":"review","ok":true,"checks":{"tests_pass":true,"lint_clean":null},
   "at":"2026-08-02T10:17:00+08:00"},"next_step":null}'
# ④ checks 不是对象
put "$P" F20260802-101800.json '{"feature_id":"F20260802-101800","feature_name":"d",
 "created_at":"2026-08-02T10:18:00+08:00","current_stage":"impl","history":[],
 "last_phase_result":{"stage":"impl","ok":false,"checks":"tests failed",
   "at":"2026-08-02T10:18:00+08:00"},"next_step":"pdlc-review"}'
lint "$P"
assert_rc "有偏差 → 退出 1" 1
assert_has "照抄 yml 键名 → checks-key-unknown" checks-key-unknown F20260802-101500
assert_has "值是字符串 → checks-value-invalid" checks-value-invalid F20260802-101500
assert_has "ok=true 但有 check 为 false → ok-checks-mismatch" ok-checks-mismatch F20260802-101600
assert_none "null 是合法的「无法判定」，不报类型错" checks-value-invalid F20260802-101700
assert_has "review_done 之类旧写法 → done-legacy" done-legacy F20260802-101700
assert_none "ship_done 是合契约的终态" done-legacy F20260727-090000
assert_has "checks 不是对象 → field-type-invalid" field-type-invalid F20260802-101800

echo "Test: 仓库根另有一个 .pdlc-state/"
P="$(new_proj)"
put "$P" F20260728-101500.json "$CLEAN_A"
put "$P" F20260727-090000.json "$CLEAN_B"
mkdir -p "$P/.pdlc-state" && printf '# 轻量登记\n' > "$P/.pdlc-state/state.md"
lint "$P"
assert_rc "两个状态目录并存 → 退出 1" 1
assert_has "报 second-state-dir" second-state-dir

echo "Test: 无法体检的情形（三态的第三态）"
P="$TMP/no-state-$RANDOM"; mkdir -p "$P"
lint "$P"
assert_rc "无 docs/.pdlc-state/ → 退出 2" 2

P="$(new_proj)"
lint "$P"
assert_rc "状态目录为空 → 退出 0（体检了，没东西不合规）" 0

echo "Test: 对抗审查补的规则（违反契约却报干净的形态）"
FA=F20260728-101500.json
# variant <jq 过滤器>：拿合契约的 A 改一处，和 B 放进同一个项目体检
variant() { local d; d="$(new_proj)"; put "$d" F20260727-090000.json "$CLEAN_B"; put "$d" "$FA" "$(jq -c "$1" <<< "$CLEAN_A")"; lint "$d"; }
d="$(new_proj)"; put "$d" F20260727-090000.json "$CLEAN_B"; : > "$d/docs/.pdlc-state/$FA"; lint "$d"
assert_has "空文件 → json-invalid（以前 jq empty 零输入也成功，报合契约）" json-invalid "$FA"
printf '%s%s\n' "$(jq -c . <<< "$CLEAN_A")" "$(jq -c . <<< "$CLEAN_A")" > "$d/docs/.pdlc-state/$FA"; lint "$d"
assert_has "两个 JSON 对象并排 → json-invalid" json-invalid "$FA"
variant '.last_phase_result = {}'
assert_has "last_phase_result 缺 ok / stage / at → missing-field" missing-field "$FA"
variant '.last_phase_result.ok = "true" | .last_phase_result.checks = {tests_pass: false}'
assert_has "ok 是字符串 \"true\" → field-type-invalid" field-type-invalid "$FA"
variant '.last_phase_result.blocked_reason = "评审有阻塞项"'
assert_has "ok=true 却有 blocked_reason → ok-checks-mismatch" ok-checks-mismatch "$FA"
variant '.current_stage = "tdd" | .history[-1].stage = "tdd" | .last_phase_result.stage = "tdd" | .last_phase_result.checks = {red_verified: null} | .next_step = "pdlc-implement"'
assert_has "tdd ok=true 但 red_verified=null → ok-checks-mismatch" ok-checks-mismatch "$FA"
variant '.current_stage = "tdd" | .history[-1].stage = "tdd" | .last_phase_result.stage = "tdd" | .last_phase_result.checks = {} | .next_step = "pdlc-implement"'
assert_none "  tdd 的 checks 是 {}（项目没有 test-commands.yml）不算矛盾" ok-checks-mismatch "$FA"
variant '.last_phase_result.advanced_to = "pdlc-review"'
assert_has "advanced_to 写成命令名 → stage-unknown" stage-unknown "$FA"
variant '.current_stage = "design"'
assert_has "current_stage 与 last_phase_result.stage 对不上 → stage-inconsistent" stage-inconsistent "$FA"
variant '.history[-1].stage = "review"'
assert_has "history 末条与 last_phase_result.stage 对不上 → stage-inconsistent" stage-inconsistent "$FA"
variant '.last_phase_result.ok = false | .last_phase_result.blocked_reason = "检查未通过" | .last_phase_result.stage = "review"'
assert_none "  阻塞时 last_phase_result.stage 是没推进的那一阶段，不算对不上" stage-inconsistent "$FA"
variant '.history = [{}] | .history[0].produced = []'
assert_has "history 条目缺 stage / done_at → missing-field" missing-field "$FA"
variant '.history = []'
assert_has "history 是空数组但 current_stage 有值 → missing-field" missing-field "$FA"
variant '.history[-1].checks = {unit: "4 passed, 1 failed"}'
assert_has "history[].checks 照抄 yml 键名 → checks-key-unknown" checks-key-unknown "$FA"
assert_has "  值是字符串 → checks-value-invalid" checks-value-invalid "$FA"
for t in '2026-13-45T99:99:99+08:00' 'garbageT12:00' 'T00:00' '20260701T101010+0800'; do
    variant ".created_at = \"$t\""
    assert_has "非法时间戳 ${t} → timestamp-invalid" timestamp-invalid "$FA"
done
variant '.created_at = "2026-07-28T10:15:00"'
assert_none "  不带时区的扩展格式照收" timestamp-invalid "$FA"
variant '.created_at = "2026-07-28T10:15:00Z" | .history[0].done_at = "2026-07-28T10:20:00.123+0800"'
assert_none "  Z 结尾、带小数秒、+0800 都照收" timestamp-invalid "$FA"
variant '.history[-1].auto_decisions = [{point: "a", chose: "b", at: "昨天"}]'
assert_has "auto_decisions[].at 也查 → timestamp-invalid" timestamp-invalid "$FA"
variant '.next_step = "pdlc-ship\n"'
assert_has "next_step 末尾带换行 → next_step-not-command（以前 \$ 在换行前就算匹配）" next_step-not-command "$FA"
variant '.next_step = "pdlc-frobnicate"'
assert_has "next_step 不是状态机里的下一跳 → next_step-not-command" next_step-not-command "$FA"
variant '.relations.depends_on = "F20260727-090000"'
assert_has "relations 的键是字符串标量 → field-type-invalid" field-type-invalid "$FA"
variant '.relations._updated_at = 123'
assert_none "  _updated_at 是数字时不误报时间戳（类型交给读侧）" timestamp-invalid "$FA"
variant '.relations.depends_on = ["F20260727-090000\n"]'
assert_has "关系目标末尾带换行 → relations-target-not-id" relations-target-not-id "$FA"
variant '.run_mode = "auto"'
assert_has "run_mode 取值不对 → field-type-invalid" field-type-invalid "$FA"
variant '.feature_id = "hello"'
assert_has "feature_id 不是 ID 格式 → feature_id-mismatch" feature_id-mismatch "$FA"
variant '.feature_id = "F20990101-000000"'
assert_has "feature_id 与文件名不一致 → feature_id-mismatch" feature_id-mismatch "$FA"
d="$(new_proj)"; put "$d" F20260727-090000.json "$(jq -c '.next_step = "pdlc-implement"' <<< "$CLEAN_B")"; put "$d" "$FA" "$CLEAN_A"; lint "$d"
assert_has "ship_done 之后 next_step 还是 pdlc-implement → stage-inconsistent" stage-inconsistent F20260727-090000.json
d="$(new_proj)"; put "$d" "$FA" "$(jq -c '.relations.depends_on = []' <<< "$CLEAN_A")"
ln -s "$d/docs/.pdlc-state/nowhere.json" "$d/docs/.pdlc-state/F20260729-000000.json"; lint "$d"
assert_rc "悬空的符号链接 → 退出 2（读不了，不是合契约，也不是静默跳过）" 2
if [ "$(id -u)" != 0 ]; then
    d="$(new_proj)"; put "$d" "$FA" "$(jq -c '.relations.depends_on = []' <<< "$CLEAN_A")"; chmod 000 "$d/docs/.pdlc-state/$FA"; lint "$d"
    chmod 644 "$d/docs/.pdlc-state/$FA"
    assert_rc "状态文件没有读权限 → 退出 2（以前报「不是合法 JSON」退出 1）" 2
fi

# jq 不在 /usr/bin:/bin 里时才能构造「缺 jq」；否则跳过而不是假装测过
if ! PATH=/usr/bin:/bin command -v jq >/dev/null 2>&1; then
    P="$(new_proj)"; put "$P" F20260728-101500.json "$CLEAN_A"
    OUT="$(PATH=/usr/bin:/bin "$LINT_BASH" "$LINT" "$P" 2>/dev/null)"; RC=$?
    assert_rc "缺 jq → 退出 2，而不是 0" 2
else
    echo "  - 跳过「缺 jq」用例：本机 /usr/bin 下就有 jq，构造不出缺失环境"
fi

echo "Test: jq 1.5 拒绝体检"
# 包住真 jq 的假 jq，装成 1.5：IN 探测报错、--version 回 jq-1.5，其余照常转给真 jq
mkoldjq() { mkdir -p "$1"; printf '#!/bin/bash\ncase "$*" in *"IN(1)"*) echo "jq: error: IN/1 is not defined" >&2; exit 3 ;; --version) echo jq-1.5; exit 0 ;; esac\nexec "%s" "$@"\n' "$(command -v jq)" > "$1/jq"; chmod +x "$1/jq"; }
mkoldjq "$TMP/jq-old"
P="$(new_proj)"; put "$P" F20260728-101500.json "$CLEAN_A"
OUT="$(PATH="$TMP/jq-old:$PATH" "$LINT_BASH" "$LINT" "$P" 2>&1)"; RC=$?
assert_rc "jq 1.5 → 退出 2（无法体检），不是 0" 2
assert_grep "jq 1.5 点名版本、要 1.6 以上" "jq 版本太老（jq-1.5），需要 1.6 及以上"

echo ""
echo "Final: $pass passed, $fail failed"
[[ "$fail" -eq 0 ]]
