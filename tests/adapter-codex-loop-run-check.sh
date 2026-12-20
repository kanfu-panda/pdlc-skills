#!/usr/bin/env bash
# Codex loop-run 驱动的映射与护栏回归测试。
#
# 覆盖：
#   - loop-next 映射（--dry-run）：tdd/implement/review 前进；ship/deploy/null/终态 → done；
#     prd/design 或未知 → blocked；blocked_reason 非空 → blocked
#   - 用法守卫：缺 ID / 状态机不存在 / --max-steps 非正整数 → 退出 64
#   - 护栏（非 dry-run，用 codex stub 驱动 mock 状态）：advance→收敛 done(0)、
#     max-steps 上限(3)、fail-stop(2)、stuck-stop(5)、codex 非零退出(4)
set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
cd "$SCRIPT_DIR" || exit 1
DRIVER="$SCRIPT_DIR/adapters/codex-loop-run.sh"

pass=0
fail=0

if ! command -v jq >/dev/null 2>&1; then
    echo "⚠️  jq 未安装，无法运行 loop-run 驱动测试——这不算通过" >&2
    exit 1
fi

MK="$(mktemp -d)"
trap 'rm -rf "$MK"' EXIT
mkdir -p "$MK/docs/.pdlc-state"

# 写一个 mock 状态机：write_state <id> <current_stage> <next_step> <blocked_reason|null>
write_state() {
    local id="$1" stage="$2" nxt="$3" reason="$4"
    local rj="null"; [[ "$reason" != "null" ]] && rj="\"$reason\""
    local nj="null"; [[ "$nxt" != "null" ]] && nj="\"$nxt\""
    cat > "$MK/docs/.pdlc-state/$id.json" <<JSON
{ "feature_id": "$id", "current_stage": "$stage", "next_step": $nj,
  "last_phase_result": { "ok": true, "blocked_reason": $rj } }
JSON
}

# 断言：跑驱动（dry-run），stdout 含 needle，退出码 == want_rc
assert_run() {
    local desc="$1" id="$2" want_rc="$3" needle="$4"
    local out rc
    out="$(bash "$DRIVER" "$id" --project "$MK" --dry-run 2>&1)"; rc=$?
    if [[ "$rc" == "$want_rc" ]] && grep -qF "$needle" <<< "$out"; then
        echo "  ✓ $desc"; pass=$((pass + 1))
    else
        echo "  ✗ $desc (退出码 $rc 期望 ${want_rc}；输出未含「${needle}」)"; echo "    实际: $out"; fail=$((fail + 1))
    fi
}

assert_rc() {
    local desc="$1" want_rc="$2"; shift 2
    local rc; bash "$DRIVER" "$@" >/dev/null 2>&1; rc=$?
    if [[ "$rc" == "$want_rc" ]]; then
        echo "  ✓ $desc"; pass=$((pass + 1))
    else
        echo "  ✗ $desc (退出码 $rc 期望 $want_rc)"; fail=$((fail + 1))
    fi
}

echo "Test: loop-next 映射（前进段）"
write_state F20261220-200000      tdd    pdlc-tdd       null
assert_run "next=pdlc-tdd → 决策 pdlc-tdd"           F20261220-200000      0 "按 pdlc tdd"
write_state F20261220-200001     tdd    pdlc-implement null
assert_run "next=pdlc-implement → 决策 pdlc-implement" F20261220-200001   0 "按 pdlc implement"
write_state F20261220-200002   impl   pdlc-review    null
assert_run "next=pdlc-review → 决策 pdlc-review"      F20261220-200002   0 "按 pdlc review"

echo ""
echo "Test: 收敛完成 → done（发布留人）"
write_state F20261220-200003     review pdlc-ship      null
assert_run "评审通过、next=pdlc-ship → done"          F20261220-200003     0 "评审通过、待发布"
write_state F20261220-200004   ship_done pdlc-deploy null
assert_run "已发布（ship_done）→ done"                F20261220-200004   0 "已发布"
write_state F20261220-200005    deploy pdlc-deploy    null
assert_run "没发布却 next=pdlc-deploy → blocked"      F20261220-200005    2 "blocked"
write_state F20261220-200006      feature_done null      null
assert_run "旧版 feature_done 分不清是否已发布 → blocked" F20261220-200006  2 "旧版终态写法"

echo ""
echo "Test: 结构残缺 → blocked（绝不判成收敛完成）"
# 机械收敛段里没有任何阶段会合法写出 next_step=null：
#   pdlc-implement → pdlc-review、pdlc-review → pdlc-ship、pdlc-fix → pdlc-ship。
# 所以 next_step 缺失/为 null 只可能是状态残缺，判 done 等于把「什么都没发生」报成
# 「机械阶段已完成」。展示层早有同样结论（bin/pdlc-statusline.sh 的 is_terminal 注释）。
printf '%s' '{}' > "$MK/docs/.pdlc-state/F20261220-200007.json"
assert_run "空对象 {} → blocked"                     F20261220-200007     2 "blocked"
printf '%s' '{"feature_id":"F20261220-200008","current_stage":"tdd"}' > "$MK/docs/.pdlc-state/F20261220-200008.json"
assert_run "current_stage=tdd 但缺 next_step → blocked" F20261220-200008     2 "blocked"
cat > "$MK/docs/.pdlc-state/F20261220-200009.json" <<'JSON'
{ "feature_id": "F20261220-200009", "current_stage": "impl", "next_step": null,
  "last_phase_result": { "ok": false, "checks": { "tests_pass": false }, "blocked_reason": null } }
JSON
assert_run "ok=false/测试失败/next=null/无阻塞原因 → blocked" F20261220-200009 2 "blocked"
write_state F20261220-200010     review null           null
assert_run "next=null（结构完整但无下一跳）→ blocked"  F20261220-200010     2 "blocked"

echo ""
echo "Test: 超出收敛段 / blocked → blocked（退出 2）"
write_state F20261220-200011      requirements pdlc-prd  null
assert_run "next=pdlc-prd（tdd 之前）→ blocked"       F20261220-200011      2 "blocked"
write_state F20261220-200012   impl   pdlc-implement "PRD 取舍需人工"
assert_run "blocked_reason 非空 → blocked（带原因）"  F20261220-200012   2 "PRD 取舍需人工"

echo ""
echo "Test: 用法守卫"
assert_rc "缺功能ID → 退出 64" 64 --project "$MK"
assert_rc "状态机不存在 → 退出 64" 64 NOPE --project "$MK"
assert_rc "--max-steps 非正整数 → 退出 64" 64 F20261220-200001 --project "$MK" --max-steps foo
assert_rc "--dry-run 缺 codex 也能跑决策 → 退出 0" 0 F20261220-200001 --project "$MK" --dry-run

echo ""
echo "Test: 非 dry-run 护栏（用 codex stub 驱动 mock 状态）"
# 假 codex：按 STUB_BEHAVIOR 改 STUB_STATE，覆盖 dry-run 覆盖不到的护栏分支
BIN="$(mktemp -d)"
cat > "$BIN/codex" <<'STUB'
#!/usr/bin/env bash
[ "${STUB_BEHAVIOR:-}" = error ] && exit 1
S="$STUB_STATE"; tmp="$S.tmp"
cur="$(jq -r '.current_stage' "$S")"
case "${STUB_BEHAVIOR:-}" in
  advance)  # tdd→impl（下一步 review）；impl→review（下一步 ship→done）
    if [ "$cur" = tdd ]; then
      jq '.current_stage="impl"|.next_step="pdlc-review"|.last_phase_result={stage:"impl",ok:true,blocked_reason:null,at:(now|tostring)}' "$S" >"$tmp"
    else
      jq '.current_stage="review"|.next_step="pdlc-ship"|.last_phase_result={stage:"review",ok:true,blocked_reason:null,at:(now|tostring)}' "$S" >"$tmp"
    fi ;;
  failstop) jq '.last_phase_result={ok:false,blocked_reason:"stub failstop"}' "$S" >"$tmp" ;;   # 不推进 current_stage
  stuck)    jq '.last_phase_result={stage:"impl",ok:true,blocked_reason:null,at:(now|tostring)}' "$S" >"$tmp" ;;   # ok=true 但不推进 → stuck
  *)        cp "$S" "$tmp" ;;
esac
mv "$tmp" "$S"; exit 0
STUB
chmod +x "$BIN/codex"

# run_guard <desc> <behavior> <want_rc> [额外 driver 参数...]
run_guard() {
    local desc="$1" behavior="$2" want_rc="$3"; shift 3
    cat > "$MK/docs/.pdlc-state/F20261220-209999.json" <<'J'
{ "feature_id":"F20261220-209999","current_stage":"tdd","next_step":"pdlc-implement","last_phase_result":{"ok":true,"blocked_reason":null} }
J
    local rc
    STUB_STATE="$MK/docs/.pdlc-state/F20261220-209999.json" STUB_BEHAVIOR="$behavior" PATH="$BIN:$PATH" \
        bash "$DRIVER" F20261220-209999 --project "$MK" "$@" >/dev/null 2>&1
    rc=$?
    if [[ "$rc" == "$want_rc" ]]; then
        echo "  ✓ ${desc}（退出 ${rc}）"; pass=$((pass + 1))
    else
        echo "  ✗ $desc (退出码 $rc 期望 $want_rc)"; fail=$((fail + 1))
    fi
}

run_guard "advance → tdd→impl→review→收敛 done" advance 0
run_guard "max-steps 上限停机（advance 但限 1 步）" advance 3 --max-steps 1
run_guard "fail-stop（stub 写 ok=false）" failstop 2
run_guard "stuck-stop（ok=true 但 current_stage 未推进）" stuck 5
run_guard "codex exec 非零退出" error 4
rm -rf "$BIN"

echo ""
echo "Final: $pass passed, $fail failed"
[[ "$fail" -eq 0 ]]
