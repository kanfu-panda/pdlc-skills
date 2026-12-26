#!/usr/bin/env bash
# 多功能收敛循环驱动 bin/pdlc-loop.sh 的回归测试（用假的 claude / codex，不花模型额度）。
#
# 覆盖：
#   - 用法守卫：没给功能也没 --ready、ID 与 --ready 同给、未知平台、非法数字参数、
#     claude 真跑缺 --max-budget-usd、状态机不存在 → 退出 64
#   - --ready 只挑机械收敛段里的功能（tdd / implement / review），跳过已收敛与阻塞的
#   - 串行：多个功能逐个收敛；总退出码取各功能最坏的那个；绝不调用 ship / deploy
#   - claude 平台：命令形态（/pdlc-<阶段> <ID> --autonomous、预算、按 skill 推荐的模型）
#   - depends_on：依赖先跑；依赖没收敛则跳过被依赖者；成环的全部跳过、不调用模型
#   - 并行：每个功能一个 git worktree，互不干扰；确实同时在跑；worktree 目录不污染 git status；
#     状态文件没提交的功能不进 worktree；依赖链在依赖方的 worktree 里接着跑
#   - 运行记录：git 项目记在 .git/pdlc-loop/，非 git 项目记在 docs/.pdlc-state/_loop/（体检不把它当状态机）
#   - --status：计数、每个功能一行、驱动进程已不在 / 单步过久的提示，不给预计完成时间
#   - 每步记录（steps_log）与 --report：按阶段汇总步数 / 推进 / 被拦、卡点原因、结局计数；旧记录无逐步数据也能汇总；
#     --since 按运行日期过滤；没有记录时只说一句、退出 0
#   - 自定义平台（--platform custom --cmd）：用法守卫、占位符展开（目录含空格）、在工作目录里执行、
#     标为「未验证」并记进运行记录与 --status、命令非零退出 → 4、并行时 {dir} 是各自的 worktree
# shellcheck disable=SC2015  # ok / bad 恒返回 0，`条件 && ok || bad` 只在条件不成立时走 bad
set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
cd "$SCRIPT_DIR" || exit 1
DRIVER="$SCRIPT_DIR/bin/pdlc-loop.sh"
# 驱动要兼容 macOS 自带的 bash 3.2：有 /bin/bash 就用它跑，免得 PATH 上的 bash 5 掩盖兼容问题
SH=bash; [[ -x /bin/bash ]] && SH=/bin/bash

pass=0
fail=0
ok()  { echo "  ✓ $1"; pass=$((pass + 1)); }
bad() { echo "  ✗ $1"; [[ -n "${2:-}" ]] && printf '    %s\n' "$2"; fail=$((fail + 1)); }

if ! command -v jq >/dev/null 2>&1; then
    echo "⚠️  jq 未安装，无法运行循环驱动测试——这不算通过" >&2
    exit 1
fi

ROOT="$(mktemp -d)"
trap 'rm -rf "$ROOT"' EXIT

# ─── 假的 claude / codex ───
# 两者都从各自的参数里取出「阶段 + 功能ID」，把调用记进 ${STUB_LOG}，再按 $STUB_PLAN
# （每行「功能ID 行为」）改写当前目录下的状态机。行为：advance（默认）/ failstop / stuck / okliar（ok=true 但 tests_pass=false）/ error。
# STUB_SLEEP 秒数用来制造重叠，验证并行。
BIN="$ROOT/bin"
mkdir -p "$BIN"
cat > "$BIN/stub-core" <<'STUB'
#!/usr/bin/env bash
# 用法：stub-core <平台> <工作目录> <阶段> <功能ID> <完整参数…>
plat="$1" wd="$2" stage="$3" id="$4"; shift 4
printf '%s\t%s\t%s\t%s\tstart\t%s\n' "$plat" "$id" "$stage" "$wd" "$*" >> "$STUB_LOG"
[ -n "${STUB_SLEEP:-}" ] && sleep "$STUB_SLEEP"
beh="$(awk -v i="$id" '$1==i{print $2}' "${STUB_PLAN:-/dev/null}" 2>/dev/null | head -1)"
[ -z "$beh" ] && beh=advance
S="$wd/docs/.pdlc-state/$id.json"; tmp="$S.tmp"
case "$beh" in
  error) printf '%s\t%s\t%s\t%s\tend\n' "$plat" "$id" "$stage" "$wd" >> "$STUB_LOG"; exit 1 ;;
  failstop) jq '.last_phase_result={ok:false,blocked_reason:"stub failstop"}' "$S" > "$tmp" ;;
  stuck)    jq '.last_phase_result={ok:true,blocked_reason:null}' "$S" > "$tmp" ;;
  okliar)   jq '.current_stage="impl"|.next_step="pdlc-review"|.last_phase_result={ok:true,blocked_reason:null,checks:{tests_pass:false,lint_clean:true}}' "$S" > "$tmp" ;;
  # 只改 current_stage / next_step，last_phase_result 原样不动（上一阶段的 ok=true）
  stale)    jq '.current_stage="impl"|.next_step="pdlc-review"' "$S" > "$tmp" ;;
  wrongstg) jq '.current_stage="impl"|.next_step="pdlc-review"|.last_phase_result={stage:"review",ok:true,blocked_reason:null,at:"x"}' "$S" > "$tmp" ;;
  okstr)    jq '.current_stage="impl"|.next_step="pdlc-review"|.last_phase_result={stage:"impl",ok:"true",blocked_reason:null,at:"x"}' "$S" > "$tmp" ;;
  ckstr)    jq '.current_stage="impl"|.next_step="pdlc-review"|.last_phase_result={stage:"impl",ok:true,blocked_reason:null,at:"x",checks:{tests_pass:"false"}}' "$S" > "$tmp" ;;
  corrupt)  printf '{"current_stage":' > "$tmp" ;;
  *)
    case "$stage" in
      # 和真实的 pdlc-advance.sh 一样：每步写出本阶段的 stage 与时间戳（驱动会拒收原样不动的旧结果）
      tdd)       jq '.current_stage="tdd"   |.next_step="pdlc-implement"|.last_phase_result={stage:"tdd",ok:true,blocked_reason:null,at:(now|tostring)}' "$S" > "$tmp" ;;
      implement) jq '.current_stage="impl"  |.next_step="pdlc-review"   |.last_phase_result={stage:"impl",ok:true,blocked_reason:null,at:(now|tostring)}' "$S" > "$tmp" ;;
      *)         jq '.current_stage="review"|.next_step="pdlc-ship"     |.last_phase_result={stage:"review",ok:true,blocked_reason:null,at:(now|tostring)}' "$S" > "$tmp" ;;
    esac ;;
esac
mv "$tmp" "$S"
printf '%s\t%s\t%s\t%s\tend\n' "$plat" "$id" "$stage" "$wd" >> "$STUB_LOG"
STUB
cat > "$BIN/claude" <<'STUB'
#!/usr/bin/env bash
# claude -p "/pdlc-<阶段> <ID> --autonomous" …
for a in "$@"; do case "$a" in /pdlc-*) cmd="$a" ;; esac; done
set -- $cmd; stage="${1#/pdlc-}"; id="$2"
exec "$(dirname "$0")/stub-core" claude "$PWD" "$stage" "$id" "$0 ${*} ${ALL_ARGS:-}"
STUB
cat > "$BIN/codex" <<'STUB'
#!/usr/bin/env bash
# codex exec -C <目录> … "按 pdlc <阶段> <ID> --autonomous"
wd="$PWD"; prev=""
for a in "$@"; do
  [ "$prev" = "-C" ] && wd="$a"
  case "$a" in "按 pdlc "*) cmd="$a" ;; esac
  prev="$a"
done
set -- $cmd; stage="$3"; id="$4"
exec "$(dirname "$0")/stub-core" codex "$wd" "$stage" "$id" "$*"
STUB
cat > "$BIN/anyagent" <<'STUB'
#!/usr/bin/env bash
# 任意一个「接受一句提示词」的 CLI：anyagent -p "按 pdlc <阶段> <ID> --autonomous" --dir <目录>
wd="$PWD"; prev=""
for a in "$@"; do
  [ "$prev" = "--dir" ] && wd="$a"
  case "$a" in "按 pdlc "*) cmd="$a" ;; esac
  prev="$a"
done
[ "$wd" = "$PWD" ] || { echo "anyagent：--dir 与当前目录不一致（${wd} ≠ ${PWD}）" >&2; exit 9; }
set -- ${cmd#按 pdlc }; stage="$1"; id="$2"
exec "$(dirname "$0")/stub-core" anyagent "$wd" "$stage" "$id" "$*"
STUB
chmod +x "$BIN"/*
# claude 桩要看到完整参数（预算、模型）：用一层包装把 "$@" 记进 ALL_ARGS
mv "$BIN/claude" "$BIN/claude-inner"
cat > "$BIN/claude" <<'STUB'
#!/usr/bin/env bash
ALL_ARGS="$*" exec "$(dirname "$0")/claude-inner" "$@"
STUB
chmod +x "$BIN/claude"

# ─── 项目夹具 ───
# mkstate <项目> <ID> <current_stage> <next_step|null> [blocked_reason|null] [依赖ID,…]
mkstate() {
    local proj="$1" id="$2" stage="$3" nxt="$4" reason="${5:-null}" deps="${6:-}"
    mkdir -p "$proj/docs/.pdlc-state"
    jq -n --arg id "$id" --arg st "$stage" --arg nx "$nxt" --arg r "$reason" --arg d "$deps" '
      { feature_id: $id, feature_name: "demo", created_at: "2026-09-24T10:00:00+08:00",
        current_stage: $st, run_mode: "interactive",
        history: [ { stage: $st, done_at: "2026-09-24T10:00:00+08:00", produced: [] } ],
        last_phase_result: { stage: $st, ok: true, advanced_to: null, checks: {}, self_audit: { failed: 0 },
                             blocked_reason: (if $r == "null" then null else $r end), run_mode: "interactive",
                             at: "2026-09-24T10:00:00+08:00" },
        relations: { extends: [], depends_on: ($d | split(",") | map(select(. != ""))), supersedes: [],
                     resolves: [], conflicts_with: [], relates_to: [] },
        next_step: (if $nx == "null" then null else $nx end) }' > "$proj/docs/.pdlc-state/$id.json"
}
mkgit() {  # 把目录变成 git 仓库并提交全部内容
    git -C "$1" init -q && git -C "$1" symbolic-ref HEAD refs/heads/main && git -C "$1" config user.name t && git -C "$1" config user.email t@t \
      && git -C "$1" add -A && git -C "$1" commit -q -m init
}
stage_of() { jq -r '.current_stage' "$1/docs/.pdlc-state/$2.json"; }

# run_driver <项目> [参数…] —— 输出进 ${OUT}，退出码进 ${RC}
run_driver() {
    local proj="$1"; shift
    OUT="$(cd "$proj" && PATH="$BIN:$PATH" STUB_LOG="$STUB_LOG" STUB_PLAN="${STUB_PLAN:-}" \
        STUB_SLEEP="${STUB_SLEEP:-}" PDLC_LOOP_POLL=0.2 "$SH" "$DRIVER" "$@" 2>&1)"
    RC=$?
}
expect_rc() {  # expect_rc <描述> <期望退出码>
    if [[ "${RC}" == "$2" ]]; then ok "$1（退出 ${RC}）"; else bad "$1（退出 ${RC}，期望 $2）" "$OUT"; fi
}
expect_out() {  # expect_out <描述> <应包含的文本>
    if grep -qF -- "$2" <<< "$OUT"; then ok "$1"; else bad "$1" "期望包含「${2}」，实际：$OUT"; fi
}
calls() { if [[ -f "$STUB_LOG" ]]; then grep -c "	start	" "$STUB_LOG"; else echo 0; fi; }

# ═══ 用法守卫 ═══
echo "Test: 用法守卫"
P="$ROOT/usage"; mkstate "$P" F20260924-100000 tdd pdlc-implement
STUB_LOG="$ROOT/usage.log"
run_driver "$P" --platform codex;                              expect_rc "没给功能也没 --ready" 64
run_driver "$P" F20260924-100000 --ready --platform codex;     expect_rc "功能ID 与 --ready 同给" 64
run_driver "$P" F20260924-100000 --platform cursor;            expect_rc "未知平台" 64
run_driver "$P" F20260924-100000 --platform codex --parallel 0; expect_rc "--parallel 非正整数" 64
run_driver "$P" F20260924-100000 --platform codex --max-steps x; expect_rc "--max-steps 非正整数" 64
run_driver "$P" F20260924-100000 --platform claude;            expect_rc "claude 真跑缺 --max-budget-usd" 64
expect_out "缺预算时说明原因" "--max-budget-usd"
run_driver "$P" F20260924-199999 --platform codex;             expect_rc "状态机不存在" 64
run_driver "$P" F20260924-100000;                              expect_rc "缺 --platform" 64
[[ "$(calls)" == "0" ]] && ok "用法错时一次模型都没调用" || bad "用法错时调用了模型"

# ═══ dry-run 与 --ready ═══
echo ""
echo "Test: dry-run 与 --ready 挑选"
P="$ROOT/ready"
mkstate "$P" F20260924-100001 tdd    pdlc-implement
mkstate "$P" F20260924-100002 impl   pdlc-review
mkstate "$P" F20260924-100003 review pdlc-ship               # 已收敛
mkstate "$P" F20260924-100004 impl   pdlc-review "等人确认"   # 阻塞
mkstate "$P" F20260924-100005 requirements pdlc-design       # 收敛段之前
mkstate "$P" F20260924-100006 ship_done pdlc-deploy          # 已发布
STUB_LOG="$ROOT/ready.log"
run_driver "$P" --ready --platform codex --dry-run
expect_rc "dry-run 只看决策" 0
expect_out "--ready 挑中 tdd 段的功能" "F20260924-100001"
expect_out "--ready 挑中 review 段的功能" "F20260924-100002"
for skip in F20260924-100003 F20260924-100004 F20260924-100005 F20260924-100006; do
    grep -qF "$skip" <<< "$OUT" && bad "--ready 不该挑 $skip" "$OUT" || ok "--ready 跳过 $skip"
done
expect_out "dry-run 打印将执行的命令" "按 pdlc implement F20260924-100001 --autonomous"
[[ "$(calls)" == "0" ]] && ok "dry-run 不调用模型" || bad "dry-run 调用了模型"
[[ ! -e "$P/docs/.pdlc-state/_loop" ]] && ok "dry-run 不写运行记录" || bad "dry-run 写了运行记录"
run_driver "$P" F20260924-100004 --platform codex --dry-run
expect_rc "显式给阻塞的功能 → dry-run 报 blocked" 2
expect_out "带出阻塞原因" "等人确认"

# ═══ 串行：codex ═══
echo ""
echo "Test: 串行收敛（codex）"
P="$ROOT/serial"
mkstate "$P" F20260924-110001 tdd  pdlc-implement
mkstate "$P" F20260924-110002 impl pdlc-review
STUB_LOG="$ROOT/serial.log"
run_driver "$P" F20260924-110001 F20260924-110002 --platform codex
expect_rc "两个功能都收敛" 0
[[ "$(stage_of "$P" F20260924-110001)" == review && "$(stage_of "$P" F20260924-110002)" == review ]] \
    && ok "两个功能都推进到 review" || bad "未都推进到 review"
[[ "$(calls)" == "3" ]] && ok "共 3 次调用（2 + 1）" || bad "调用次数 $(calls)，期望 3"
grep -q 'ship\|deploy' <(cut -f3 "$STUB_LOG") && bad "调用了 ship / deploy" || ok "绝不调用 ship / deploy"
[[ -d "$P/docs/.pdlc-state/_loop" ]] && ok "非 git 项目的运行记录在 docs/.pdlc-state/_loop/" || bad "非 git 项目没写运行记录"
lint_out="$(bash bin/pdlc-state-lint.sh "$P" 2>&1)"
grep -q '_loop' <<< "$lint_out" && bad "体检把 _loop 当成了状态机" "$lint_out" || ok "体检不理会 _loop/"
run_driver "$P" --status
expect_out "--status 汇总收敛数" "收敛 2"
expect_out "--status 每个功能一行" "F20260924-110002"
grep -q '预计\|ETA' <<< "$OUT" && bad "--status 不该给预计完成时间" "$OUT" || ok "--status 不给预计完成时间"
rec="$P/docs/.pdlc-state/_loop/$(cat "$P/docs/.pdlc-state/_loop/latest")/F20260924-110002.json"
[[ "$(jq -r '.skill // ""' "$rec")" == review ]] && ok "运行记录写下每一步正在跑的命令（skill）" \
    || bad "运行记录没有 skill 字段" "$(cat "$rec")"

# ═══ 退出码与护栏 ═══
echo ""
echo "Test: 护栏与总退出码"
P="$ROOT/guard"
mkstate "$P" F20260924-120001 tdd pdlc-implement
mkstate "$P" F20260924-120002 tdd pdlc-implement
STUB_LOG="$ROOT/guard.log"
printf 'F20260924-120002 failstop\n' > "$ROOT/plan"
STUB_PLAN="$ROOT/plan" run_driver "$P" F20260924-120001 F20260924-120002 --platform codex
expect_rc "一个收敛、一个 fail-stop → 总退出 2" 2
[[ "$(stage_of "$P" F20260924-120001)" == review ]] && ok "fail-stop 不影响另一个功能" || bad "另一个功能被连累"
run_driver "$P" --status
expect_out "--status 列出阻塞原因" "stub failstop"
mkstate "$P" F20260924-120003 tdd pdlc-implement
run_driver "$P" F20260924-120003 --platform codex --max-steps 1
expect_rc "达步数上限 → 3" 3
mkstate "$P" F20260924-120004 tdd pdlc-implement
printf 'F20260924-120004 stuck\n' > "$ROOT/plan"
STUB_PLAN="$ROOT/plan" run_driver "$P" F20260924-120004 --platform codex
expect_rc "状态没推进 → 5" 5
mkstate "$P" F20260924-120005 tdd pdlc-implement
printf 'F20260924-120005 error\n' > "$ROOT/plan"
STUB_PLAN="$ROOT/plan" run_driver "$P" F20260924-120005 --platform codex
expect_rc "平台命令出错 → 4" 4

# ═══ claude 平台的命令形态 ═══
echo ""
echo "Test: claude 平台"
P="$ROOT/claude"
mkstate "$P" F20260924-130001 impl pdlc-review
STUB_LOG="$ROOT/claude.log"
run_driver "$P" F20260924-130001 --platform claude --max-budget-usd 3
expect_rc "claude 平台收敛" 0
line="$(grep '	start	' "$STUB_LOG" | head -1)"
grep -qF -- '/pdlc-review F20260924-130001 --autonomous' <<< "$line" && ok "命令是 /pdlc-review <ID> --autonomous" || bad "命令形态不对" "$line"
grep -qF -- '--max-budget-usd 3' <<< "$line" && ok "带上预算" || bad "没带预算" "$line"
grep -qF -- '--model sonnet' <<< "$line" && ok "按 skill 推荐的模型" || bad "没按推荐模型" "$line"
grep -qF -- '--plugin-dir' <<< "$line" && bad "没设 PDLC_LOOP_PLUGIN_DIR 却加了 --plugin-dir" "$line" || ok "默认加载已安装的插件（不加 --plugin-dir）"
# PDLC_LOOP_PLUGIN_DIR：子进程加载指定目录的插件（Java + MySQL 真机跑时，驱动是仓库里的新版、子进程却加载已安装的旧版，记录里看不出来）
mkdir -p "$ROOT/plug dir/.claude-plugin" && printf '{"name":"pdlc"}\n' > "$ROOT/plug dir/.claude-plugin/plugin.json"
mkstate "$P" F20260924-130002 impl pdlc-review
: > "$STUB_LOG"
PDLC_LOOP_PLUGIN_DIR="$ROOT/plug dir" run_driver "$P" F20260924-130002 --platform claude --max-budget-usd 3
expect_rc "设了插件目录照常收敛" 0
expect_out "启动时写明加载哪份插件" "插件：$ROOT/plug dir（--plugin-dir）"
line="$(grep '	start	' "$STUB_LOG" | head -1)"
grep -qF -- "--plugin-dir $ROOT/plug dir" <<< "$line" && ok "每一步带 --plugin-dir <插件目录>" || bad "没带 --plugin-dir" "$line"
rj="$P/docs/.pdlc-state/_loop/$(cat "$P/docs/.pdlc-state/_loop/latest")/run.json"
[[ "$(jq -r '.plugin_dir' "$rj")" == "$ROOT/plug dir" ]] && ok "run.json 记下插件目录" || bad "run.json 没记插件目录" "$(cat "$rj")"
PDLC_LOOP_PLUGIN_DIR="$ROOT" run_driver "$P" F20260924-130002 --platform claude --max-budget-usd 3
expect_rc "插件目录缺 .claude-plugin/plugin.json → 64" 64
PDLC_LOOP_PLUGIN_DIR="$ROOT/plug dir" run_driver "$P" F20260924-130002 --platform codex
expect_rc "PDLC_LOOP_PLUGIN_DIR 用在 codex 平台 → 64" 64

# 记下每一步加载的插件版本：真机验证 1.7.35 时，驱动是新版，claude -p 到底加载了哪一版，运行记录里查不到，
# 只能去翻 Claude Code 的安装记录；codex 的投影停在旧版本也看不出来
echo "Test: 运行记录写明插件版本"
P="$ROOT/ver"
CFG="$ROOT/claude-config"; mkdir -p "$CFG/plugins"
mkstate "$P" F20260924-130101 impl pdlc-review
jq -n --arg p "$P" '{version: 2, plugins: {
    "pdlc@some-market": [
      {scope: "project", projectPath: "/elsewhere", version: "4.5.6"},
      {scope: "user", version: "1.2.3"},
      {scope: "project", projectPath: $p, version: "7.8.9"}],
    "other@x": [{scope: "user", version: "0.0.1"}]}}' > "$CFG/plugins/installed_plugins.json"
CLAUDE_CONFIG_DIR="$CFG" run_driver "$P" F20260924-130101 --platform claude --max-budget-usd 3
expect_rc "读得到安装记录照常收敛" 0
expect_out "启动时写明已安装的版本（本项目范围的安装优先）" "插件：本机已安装的版本（7.8.9）"
rj="$P/docs/.pdlc-state/_loop/$(cat "$P/docs/.pdlc-state/_loop/latest")/run.json"
[[ "$(jq -r '.plugin_version' "$rj")" == 7.8.9 ]] && ok "run.json 记下插件版本" || bad "run.json 没记插件版本" "$(cat "$rj")"
run_driver "$P" --status
expect_out "--status 抬头带插件版本" "插件 7.8.9"
jq 'del(.plugins["pdlc@some-market"][2])' "$CFG/plugins/installed_plugins.json" > "$CFG/p.tmp" && mv "$CFG/p.tmp" "$CFG/plugins/installed_plugins.json"
mkstate "$P" F20260924-130102 impl pdlc-review
CLAUDE_CONFIG_DIR="$CFG" run_driver "$P" F20260924-130102 --platform claude --max-budget-usd 3
expect_out "没有本项目范围的安装时用用户范围的" "插件：本机已安装的版本（1.2.3）"
mkstate "$P" F20260924-130103 impl pdlc-review
CLAUDE_CONFIG_DIR="$ROOT/no-such-config" run_driver "$P" F20260924-130103 --platform claude --max-budget-usd 3
expect_rc "查不到安装记录也照常跑" 0
rj="$P/docs/.pdlc-state/_loop/$(cat "$P/docs/.pdlc-state/_loop/latest")/run.json"
[[ "$(jq -r '.plugin_version' "$rj")" == null ]] && ok "查不到版本 → plugin_version 为 null，不编" || bad "查不到却写了版本" "$(cat "$rj")"
mkdir -p "$ROOT/plug ver/.claude-plugin" && printf '{"name":"pdlc","version":"9.9.1"}\n' > "$ROOT/plug ver/.claude-plugin/plugin.json"
mkstate "$P" F20260924-130104 impl pdlc-review
PDLC_LOOP_PLUGIN_DIR="$ROOT/plug ver" run_driver "$P" F20260924-130104 --platform claude --max-budget-usd 3
expect_out "--plugin-dir 时取那份插件自己的版本" "插件：$ROOT/plug ver（--plugin-dir · 9.9.1）"
H2="$ROOT/home-codex"; mkdir -p "$H2/.codex/skills" "$H2/.agents/skills"
echo 1.7.17 > "$H2/.codex/skills/.pdlc-version"; echo 1.7.36 > "$H2/.agents/skills/.pdlc-version"
mkstate "$P" F20260924-130105 impl pdlc-review
HOME="$H2" CODEX_HOME="" run_driver "$P" F20260924-130105 --platform codex
expect_out "codex 平台写明两处技能投影各自的版本（不一致一眼看得出）" "技能投影：1.7.17（~/.codex/skills）· 1.7.36（~/.agents/skills）"

# ═══ depends_on ═══
echo ""
echo "Test: depends_on 排序与跳过"
P="$ROOT/deps"
mkstate "$P" F20260924-140001 impl pdlc-review null F20260924-140002   # 依赖 140002
mkstate "$P" F20260924-140002 impl pdlc-review
STUB_LOG="$ROOT/deps.log"
run_driver "$P" F20260924-140001 F20260924-140002 --platform codex
expect_rc "依赖链收敛" 0
first="$(grep '	start	' "$STUB_LOG" | head -1 | cut -f2)"
[[ "$first" == F20260924-140002 ]] && ok "被依赖的先跑（虽然排在后面）" || bad "先跑的是 $first"
P="$ROOT/deps-fail"
mkstate "$P" F20260924-141001 impl pdlc-review null F20260924-141002
mkstate "$P" F20260924-141002 impl pdlc-review
STUB_LOG="$ROOT/deps-fail.log"
printf 'F20260924-141002 failstop\n' > "$ROOT/plan"
STUB_PLAN="$ROOT/plan" run_driver "$P" F20260924-141001 F20260924-141002 --platform codex
expect_rc "依赖没收敛 → 总退出 2" 2
grep -q 'F20260924-141001' <(cut -f2 "$STUB_LOG") && bad "依赖没收敛还跑了依赖方" || ok "依赖没收敛就不跑依赖方"
run_driver "$P" --status
expect_out "--status 说明跳过原因" "依赖 F20260924-141002"
P="$ROOT/deps-cycle"
mkstate "$P" F20260924-142001 impl pdlc-review null F20260924-142002
mkstate "$P" F20260924-142002 impl pdlc-review null F20260924-142001
STUB_LOG="$ROOT/deps-cycle.log"
run_driver "$P" F20260924-142001 F20260924-142002 --platform codex
expect_rc "依赖成环 → 2" 2
[[ "$(calls)" == "0" ]] && ok "成环时一次模型都没调用" || bad "成环时调用了模型"
expect_out "说明成环" "成环"
P="$ROOT/deps-outside"
mkstate "$P" F20260924-143001 impl pdlc-review null F20260924-143002
mkstate "$P" F20260924-143002 design pdlc-tdd      # 不在本次运行里，也没收敛
STUB_LOG="$ROOT/deps-outside.log"
run_driver "$P" F20260924-143001 --platform codex
expect_rc "依赖不在本次运行且没收敛 → 2" 2
[[ "$(calls)" == "0" ]] && ok "不跑依赖未满足的功能" || bad "跑了依赖未满足的功能"

# ═══ 并行 + worktree ═══
echo ""
echo "Test: 并行（git worktree）"
P="$ROOT/par"
mkstate "$P" F20260924-150001 impl pdlc-review
mkstate "$P" F20260924-150002 impl pdlc-review
mkstate "$P" F20260924-150003 impl pdlc-review null F20260924-150001   # 依赖 150001
mkgit "$P"
mkstate "$P" F20260924-150004 impl pdlc-review                          # 未提交
STUB_LOG="$ROOT/par.log"
STUB_SLEEP=1 run_driver "$P" F20260924-150001 F20260924-150002 F20260924-150003 F20260924-150004 --platform codex --parallel 2
expect_rc "有功能因状态文件未提交被跳过 → 2" 2
W1="$P/.worktrees/pdlc-loop/F20260924-150001"; W2="$P/.worktrees/pdlc-loop/F20260924-150002"
[[ -d "$W1" && -d "$W2" ]] && ok "每个功能一个 worktree" || bad "没建 worktree" "$OUT"
[[ "$(stage_of "$W1" F20260924-150001)" == review && "$(stage_of "$W2" F20260924-150002)" == review ]] \
    && ok "worktree 里的功能推进到 review" || bad "worktree 里没推进"
[[ "$(stage_of "$P" F20260924-150001)" == impl ]] && ok "主工作区的状态文件不被改动" || bad "主工作区被改动"
[[ "$(git -C "$W1" branch --show-current)" == pdlc-loop/F20260924-150001 ]] \
    && ok "worktree 在 pdlc-loop/<ID> 分支上" || bad "分支名不对"
# 同时在跑：某个功能的 start 出现在另一个的 start 与 end 之间
overlap="$(awk -F'\t' '$5=="start"{s[$2]=NR} $5=="end"{e[$2]=NR} END{
    for (a in s) for (b in s) if (a!=b && s[b]>s[a] && s[b]<e[a]) {print "yes"; exit}}' "$STUB_LOG")"
[[ "$overlap" == yes ]] && ok "两个功能确实同时在跑" || bad "没有重叠，像是串行" "$(cat "$STUB_LOG")"
[[ "$(grep '	F20260924-150003	' "$STUB_LOG" | head -1 | cut -f4)" == "$W1" ]] \
    && ok "依赖方在被依赖方的 worktree 里接着跑" || bad "依赖方没在被依赖方的 worktree 里跑" "$(cat "$STUB_LOG")"
[[ "$(stage_of "$W1" F20260924-150003)" == review ]] && ok "依赖方也收敛" || bad "依赖方没收敛"
grep -q 'F20260924-150004' <(cut -f2 "$STUB_LOG") && bad "状态文件未提交的功能进了 worktree" || ok "状态文件未提交的功能不进 worktree"
st="$(git -C "$P" status --porcelain | grep -v 'F20260924-150004' || true)"
[[ -z "$st" ]] && ok "worktree 目录不出现在 git status 里" || bad "git status 有多余内容" "$st"
[[ -d "$P/.git/pdlc-loop" ]] && ok "git 项目的运行记录在 .git/pdlc-loop/" || bad "git 项目没把运行记录放 .git/pdlc-loop/"
run_driver "$P" --status
expect_out "--status 说明未提交的原因" "未提交"
expect_out "--status 指出产物所在 worktree" ".worktrees/pdlc-loop/F20260924-150001"

# ═══ 运行锁与中断 ═══
echo ""
echo "Test: 运行锁与中断"
P="$ROOT/lock"
mkstate "$P" F20260924-170001 impl pdlc-review
STUB_LOG="$ROOT/lock.log"
mkdir -p "$P/docs/.pdlc-state/_loop/lock"; echo $$ > "$P/docs/.pdlc-state/_loop/lock/pid"
run_driver "$P" F20260924-170001 --platform codex
expect_rc "已有循环在跑（锁里的进程还活着）→ 64" 64
expect_out "说明已有循环在跑" "已有一个循环在跑"
[[ "$(calls)" == "0" ]] && ok "被锁挡住时不调用模型" || bad "被锁挡住仍调用了模型"
echo 999999 > "$P/docs/.pdlc-state/_loop/lock/pid"
run_driver "$P" F20260924-170001 --platform codex
expect_rc "锁里的进程已不在 → 接管锁照常跑" 0
[[ ! -e "$P/docs/.pdlc-state/_loop/lock" ]] && ok "跑完释放锁" || bad "跑完没释放锁"
[[ -z "$(find "$P/docs/.pdlc-state/_loop" -maxdepth 1 -name 'lock.stale*' 2>/dev/null)" ]] && ok "接管死锁不留旧锁目录" || bad "接管死锁留下了旧锁目录"
P="$ROOT/intr"
mkstate "$P" F20260924-171001 impl pdlc-review
STUB_LOG="$ROOT/intr.log"
( cd "$P" && PATH="$BIN:$PATH" STUB_LOG="$STUB_LOG" STUB_SLEEP=5 PDLC_LOOP_POLL=0.2 \
    exec "$SH" "$DRIVER" F20260924-171001 --platform codex > "$ROOT/intr.out" 2>&1 ) &
dpid=$!
for _ in 1 2 3 4 5 6 7 8 9 10; do grep -q 'start' "$STUB_LOG" 2>/dev/null && break; sleep 0.3; done
kill -TERM "$dpid"; wait "$dpid"; RC=$?; OUT="$(cat "$ROOT/intr.out")"
expect_rc "收到 SIGTERM → 130" 130
expect_out "说明已中断" "已中断"
[[ "$(stage_of "$P" F20260924-171001)" == impl ]] && ok "被打断的那一步没有写状态机" || bad "被打断的一步写了状态机"
run_driver "$P" --status
expect_out "--status 标出被中断的功能" "被中断"
expect_out "--status 显示这次运行已结束" "已结束"
[[ ! -e "$P/docs/.pdlc-state/_loop/lock" ]] && ok "中断后释放锁" || bad "中断后没释放锁"

# ═══ --status 的异常提示 ═══
echo ""
echo "Test: --status 提示"
P="$ROOT/status"; mkdir -p "$P/docs/.pdlc-state"
run_driver "$P" --status
expect_rc "没有运行记录 → 0" 0
[[ -z "$OUT" ]] && ok "没有运行记录时什么都不输出" || bad "没有运行记录却有输出" "$OUT"
# 伪造一次中断的运行：驱动进程已不在、某功能的这一步开始于 2 小时前
R="$P/docs/.pdlc-state/_loop/20260924-080000"; mkdir -p "$R"
printf '20260924-080000\n' > "$P/docs/.pdlc-state/_loop/latest"
now="$(date +%s)"
jq -n --argjson t "$((now - 7300))" --arg h "$(hostname)" '{run_id:"20260924-080000", started_ts:$t, finished_ts:null,
    pid:999999, host:$h, platform:"claude", parallel:1, max_steps:4, features:["F20260924-160001"]}' > "$R/run.json"
jq -n --argjson t "$((now - 7200))" '{id:"F20260924-160001", status:"running", stage:"impl", steps:2,
    started_ts:$t, step_started_ts:$t, finished_ts:null, note:"", workdir:"."}' > "$R/F20260924-160001.json"
run_driver "$P" --status
expect_out "驱动进程已不在 → 提示可能被中断" "中断"
expect_out "单步过久 → 提示看日志" "日志"
expect_out "运行中的功能标出阶段" "impl"
# 记录里有正在跑的命令（skill）时一并写出：只写开始前的阶段，读不出这一步在跑什么
jq '.skill = "review"' "$R/F20260924-160001.json" > "$R/x.tmp" && mv "$R/x.tmp" "$R/F20260924-160001.json"
run_driver "$P" --status
expect_out "运行中的功能写出正在跑的命令" "impl → pdlc-review · 第 2 步"

echo "Test: --next 只打印下一步（loop-next / loop-run 的唯一映射）"
P="$ROOT/next"
mkstate "$P" F20260924-160001 tdd pdlc-implement
mkstate "$P" F20260924-160002 review pdlc-ship
mkstate "$P" F20260924-160003 impl pdlc-review "等人确认接口"
mkstate "$P" F20260924-160004 ship_done null
printf '{}' > "$P/docs/.pdlc-state/F20260924-160005.json"
mkstate "$P" F20260924-160006 requirements pdlc-design
mkstate "$P" F20260924-160007 requirements pdlc-tdd   # /pdlc-feature --lite：PRD 之后直接进 tdd
for pair in "F20260924-160001 pdlc-implement" "F20260924-160002 done" "F20260924-160003 blocked" \
            "F20260924-160004 done" "F20260924-160005 blocked" "F20260924-169999 blocked" \
            "F20260924-160006 blocked" "F20260924-160007 pdlc-tdd"; do
    nid="${pair% *}"; want="${pair#* }"
    run_driver "$P" --next "$nid"
    if [[ "$RC" == 0 && "$OUT" == "$want" ]]; then ok "--next $nid → $want"; else bad "--next $nid → $want" "退出 ${RC}，输出：${OUT}"; fi
done
STUB_LOG="$ROOT/next.log"
run_driver "$P" --next F20260924-160001
[[ "$(calls)" == "0" ]] && ok "--next 不调用模型" || bad "--next 调用了模型"

echo "Test: ok 与 checks 矛盾即停"
P="$ROOT/okliar"
mkstate "$P" F20260924-150001 tdd pdlc-implement
STUB_LOG="$ROOT/okliar.log"
printf 'F20260924-150001 okliar\n' > "$ROOT/plan"
STUB_PLAN="$ROOT/plan" run_driver "$P" F20260924-150001 --platform codex
expect_rc "ok=true 但 tests_pass=false → 按阻塞停（不往 review 推）" 2
expect_out "说明是哪一项矛盾" "checks.tests_pass=false"
[[ "$(calls)" == "1" ]] && ok "矛盾后不再调用下一步" || bad "矛盾后仍继续调用（共 $(calls) 次）"

echo "Test: 对抗审查补的判停规则"
# --next：只有已发布（ship_done / deploy_done）或评审真的通过才算 done
P="$ROOT/next2"
mkstate "$P" F20261220-100001 tdd pdlc-ship                     # tdd 写错下一跳
mkstate "$P" F20261220-100002 review pdlc-ship
jq '.last_phase_result.checks = {tests_pass: false}' "$P/docs/.pdlc-state/F20261220-100002.json" > "$P/x" && mv "$P/x" "$P/docs/.pdlc-state/F20261220-100002.json"
mkstate "$P" F20261220-100003 review_done null                  # 旧版终态写法
mkstate "$P" F20261220-100004 deploy_done null
mkstate "$P" F20261220-100005 review pdlc-ship
jq '.last_phase_result.ok = "true"' "$P/docs/.pdlc-state/F20261220-100005.json" > "$P/x" && mv "$P/x" "$P/docs/.pdlc-state/F20261220-100005.json"
mkstate "$P" F20261220-100006 feature pdlc-ship                 # 旧版 /pdlc-feature 收尾，照旧算评审通过
for pair in "F20261220-100001 blocked" "F20261220-100002 blocked" "F20261220-100003 blocked" \
            "F20261220-100004 done" "F20261220-100005 blocked" "F20261220-100006 done"; do
    nid="${pair% *}"; want="${pair#* }"
    run_driver "$P" --next "$nid"
    if [[ "$RC" == 0 && "$OUT" == "$want" ]]; then ok "--next $nid → $want"; else bad "--next $nid → $want" "退出 ${RC}，输出：${OUT}"; fi
done
run_driver "$P" F20261220-100001 --platform codex --dry-run
expect_out "dry-run 说明 next_step=pdlc-ship 却不是评审通过" "不是评审通过的状态"
run_driver "$P" F20261220-100003 --platform codex --dry-run
expect_out "dry-run 说明旧版终态分不清是否已发布" "旧版终态写法"
# 每步必须写出本阶段的结果
for m in "stale 没有写出本阶段结果" "wrongstg last_phase_result.stage 却是 review" "okstr 不是 true（布尔）" \
         "ckstr checks.tests_pass=\"false\"" "corrupt 状态文件无法解析"; do
    beh="${m%% *}"; want="${m#* }"
    P="$ROOT/beh-$beh"; mkstate "$P" F20261220-110001 tdd pdlc-implement
    printf 'F20261220-110001 %s\n' "$beh" > "$ROOT/plan"
    STUB_LOG="$ROOT/beh-$beh.log" STUB_PLAN="$ROOT/plan" run_driver "$P" F20261220-110001 --platform codex
    expect_rc "桩写 ${beh} → 按阻塞停" 2
    expect_out "  原因：${want}" "$want"
done
# 文件名会被拼进命令：不是功能ID 形状的一律不收
P="$ROOT/inject"; mkstate "$P" F20261220-120001 impl pdlc-review
cp "$P/docs/.pdlc-state/F20261220-120001.json" "$P/docs/.pdlc-state/x;touch PWNED.json"
STUB_LOG="$ROOT/inject.log"
run_driver "$P" --ready --platform custom --cmd 'anyagent {stage} {id} --autonomous'
[[ ! -e "$P/PWNED" ]] && ok "--ready 不把怪文件名拼进命令执行" || bad "文件名里的命令被执行了"
expect_out "  提示跳过了哪份文件" "不是功能ID"
run_driver "$P" 'F20261220-120001;id' --platform codex --dry-run
expect_rc "命令行给的 ID 不合法 → 64" 64
run_driver "$P" F20261220-120001 --platform custom --cmd 'anyagent {stage} {id} --autonomous --dir "{dir}"' --dry-run
expect_rc "{dir} 外面又加了引号 → 64" 64
P="$ROOT/amp&dir"; mkstate "$P" F20261220-120002 impl pdlc-review
run_driver "$P" F20261220-120002 --platform custom --cmd 'anyagent {stage} {id} --autonomous --dir {dir}' --dry-run
expect_out "{dir} 里的 & 原样转义（不被换成匹配文本）" 'amp\&dir'
# 中断要杀到孙进程：custom 命令自己再起一个后台写文件的进程
P="$ROOT/orphan"; mkstate "$P" F20261220-130001 impl pdlc-review
( cd "$P" && PATH="$BIN:$PATH" PDLC_LOOP_POLL=0.2 exec "$SH" "$DRIVER" F20261220-130001 --platform custom \
    --cmd 'bash -c "sleep 3; touch LATE_WRITE" {stage} {id} --autonomous' > "$ROOT/orphan.out" 2>&1 ) &
dpid=$!
sleep 1; kill -TERM "$dpid"; wait "$dpid"; sleep 3
[[ ! -e "$P/LATE_WRITE" ]] && ok "中断后孙进程也被结束，不会在锁删掉后接着写" || bad "孙进程在中断后还写了文件"
# 列进程的当口又冒出新的子进程：只列一遍就杀会漏掉它们。靠碰时刻撞不准（机器一忙就测不到），
# 所以让命令每 0.05 秒起一个后台进程，再把「列子进程」放慢，旧写法必漏
P="$ROOT/spawner"; mkstate "$P" F20261220-130001 impl pdlc-review
mkdir -p "$ROOT/slowbin"
# shellcheck disable=SC2016  # $2、$1 是写进桩脚本的字面量
printf '#!/bin/sh\n# pgrep -P <pid>\nps -eo pid=,ppid= | awk -v p="$2" "\\$2 == p { print \\$1 }"\nsleep 0.1\n' > "$ROOT/slowbin/pgrep"; chmod +x "$ROOT/slowbin/pgrep"
mark="47.$$"   # 用独特的睡眠秒数认出自己起的进程
left() { ps -eo pid=,args= | awk -v m="$mark" '$2 == "sleep" && $3 == m { print $1 }'; }
( cd "$P" && PATH="$ROOT/slowbin:$BIN:$PATH" PDLC_LOOP_POLL=0.2 exec "$SH" "$DRIVER" F20261220-130001 --platform custom \
    --cmd "bash -c \"while :; do sleep $mark & sleep 0.05; done\" {stage} {id} --autonomous" > "$ROOT/spawner.out" 2>&1 ) &
dpid=$!; n=0
until [[ "$(left | wc -l)" -ge 3 || $n -ge 600 ]]; do n=$((n + 1)); sleep 0.05; done
begun="$(left | wc -l | tr -d ' ')"
kill -TERM "$dpid"; wait "$dpid"; sleep 0.3
rest="$(left)"
[[ "$begun" -ge 3 && -z "$rest" ]] && ok "边列边冒新进程时也一个不漏" || bad "边列边冒新进程时也一个不漏" "中断前有 ${begun} 个，中断后还剩 $(echo "$rest" | grep -c .) 个"
# shellcheck disable=SC2086  # rest 是空白分隔的 pid 列表
[[ -z "$rest" ]] || kill $rest 2>/dev/null
# 锁目录在、pid 还没写：等一会儿，pid 一直不来才接管
P="$ROOT/lock2"; mkstate "$P" F20261220-140001 impl pdlc-review
mkdir -p "$P/docs/.pdlc-state/_loop/lock"
( sleep 0.5; echo $$ > "$P/docs/.pdlc-state/_loop/lock/pid" ) &
STUB_LOG="$ROOT/lock2.log" run_driver "$P" F20261220-140001 --platform codex; wait
expect_rc "没 pid 的锁：等到对方写进 pid 且进程活着 → 64，不抢" 64
rm -rf "$P/docs/.pdlc-state/_loop/lock"; mkdir -p "$P/docs/.pdlc-state/_loop/lock"
STUB_LOG="$ROOT/lock2.log" run_driver "$P" F20261220-140001 --platform codex
expect_rc "没 pid 的锁一直没人认领 → 接管照常跑" 0
# 并行：上次留下的 worktree 落后于主线时不在里面接着跑
P="$ROOT/wtold"; mkstate "$P" F20261220-150001 tdd pdlc-implement; mkgit "$P"
STUB_LOG="$ROOT/wtold.log" run_driver "$P" F20261220-150001 --platform codex --parallel 2
expect_rc "第一次并行跑收敛" 0
# 主线另走了一步（比如上次的结果被丢掉、换了人重做 tdd）：worktree 的 history 不再是主线的延续
jq '.history += [{stage: "tdd", done_at: "2026-12-20T12:00:00+08:00", produced: []}]' "$P/docs/.pdlc-state/F20261220-150001.json" > "$P/x" \
    && mv "$P/x" "$P/docs/.pdlc-state/F20261220-150001.json" && git -C "$P" commit -qam "主线前进"
STUB_LOG="$ROOT/wtold2.log" run_driver "$P" F20261220-150001 --platform codex --parallel 2
expect_rc "旧 worktree 落后于主线 → 跳过（2）" 2
expect_out "  说明 worktree 是旧的" "落后于主线"
[[ ! -f "$ROOT/wtold2.log" ]] && ok "  没在旧 worktree 里调用模型" || bad "在旧 worktree 里调用了模型"
P="$ROOT/dryw"
mkstate "$P" F20261220-160001 impl pdlc-review
mkstate "$P" F20261220-160002 impl pdlc-review null F20261220-160001
run_driver "$P" F20261220-160001 F20261220-160002 --platform codex --parallel 2 --dry-run
expect_out "dry-run 打印依赖方将在被依赖方的 worktree 里跑" "[F20261220-160002] 下一步 pdlc-review → 将执行：codex exec -C \"$P/.worktrees/pdlc-loop/F20261220-160001\""

echo "Test: 自定义平台（--platform custom --cmd）"
P="$ROOT/custom proj"   # 目录含空格：{dir} 必须按 shell 引号展开
mkstate "$P" F20260924-180001 tdd pdlc-implement
TPL='anyagent -p "按 pdlc {stage} {id} --autonomous" --dir {dir}'
run_driver "$P" F20260924-180001 --platform custom;                         expect_rc "custom 缺 --cmd" 64
run_driver "$P" F20260924-180001 --platform codex --cmd "$TPL";              expect_rc "--cmd 只给 custom 用" 64
run_driver "$P" F20260924-180001 --platform custom --cmd 'anyagent -p "按 pdlc {stage} --autonomous"'
expect_rc "模板缺 {id}" 64
run_driver "$P" F20260924-180001 --platform custom --cmd 'anyagent -p "按 pdlc {id} --autonomous"'
expect_rc "模板缺 {stage}" 64
run_driver "$P" F20260924-180001 --platform custom --cmd 'anyagent -p "按 pdlc {stage} {id}"'
expect_rc "模板缺 --autonomous（无人值守时不能停下来问人）" 64
run_driver "$P" F20260924-180001 --platform custom --cmd "$TPL" --dry-run
expect_rc "custom dry-run" 0
expect_out "dry-run 打印展开后的命令" "anyagent -p \"按 pdlc implement F20260924-180001 --autonomous\" --dir "
STUB_LOG="$ROOT/custom.log"
run_driver "$P" F20260924-180001 --platform custom --cmd "$TPL"
expect_rc "custom 平台收敛" 0
[[ "$(stage_of "$P" F20260924-180001)" == review ]] && ok "推到 review" || bad "没推到 review：$(stage_of "$P" F20260924-180001)"
[[ "$(cut -f3 <<< "$(grep '	start	' "$STUB_LOG")" | tr '\n' ' ')" == "implement review " ]] \
    && ok "按 implement → review 逐步调用" || bad "调用顺序不对" "$(cat "$STUB_LOG")"
[[ "$(cut -f4 <<< "$(grep '	start	' "$STUB_LOG" | head -1)")" == "$P" ]] \
    && ok "{dir} 展开为含空格的项目目录，命令在那里执行" || bad "{dir} 展开不对" "$(cat "$STUB_LOG")"
expect_out "启动时标明未验证" "未验证"
expect_out "提示驱动管不了它的花费" "--max-steps"
rj="$(find "$P/docs/.pdlc-state/_loop" -name run.json | head -1)"
[[ "$(jq -r '.platform + " " + (.verified|tostring) + " " + .cmd' "$rj")" == "custom false $TPL" ]] \
    && ok "运行记录写下 platform=custom、verified=false 与模板" || bad "运行记录不对" "$(cat "$rj")"
run_driver "$P" --status
expect_out "--status 标明未验证" "custom · 未验证"
P="$ROOT/custom-err"
mkstate "$P" F20260924-180002 tdd pdlc-implement
printf 'F20260924-180002 error\n' > "$ROOT/plan"
STUB_PLAN="$ROOT/plan" run_driver "$P" F20260924-180002 --platform custom --cmd "$TPL"
expect_rc "自定义命令非零退出 → 4" 4
P="$ROOT/custom-par"
mkstate "$P" F20260924-181001 tdd pdlc-implement
mkstate "$P" F20260924-181002 tdd pdlc-implement
mkgit "$P"
STUB_LOG="$ROOT/custom-par.log"
run_driver "$P" F20260924-181001 F20260924-181002 --platform custom --cmd "$TPL" --parallel 2
expect_rc "custom 并行收敛" 0
[[ "$(grep '	start	' "$STUB_LOG" | cut -f4 | sort -u | grep -c '/.worktrees/pdlc-loop/')" == 2 ]] \
    && ok "并行时 {dir} 是各自的 worktree" || bad "并行时 {dir} 不对" "$(cat "$STUB_LOG")"

echo "Test: 每步记录与 --report（/pdlc-retro 读它）"
P="$ROOT/report"
mkstate "$P" F20260924-190001 tdd pdlc-implement
mkstate "$P" F20260924-190002 tdd pdlc-implement
run_driver "$P" --report
expect_rc "没有运行记录 → 0" 0
expect_out "没有运行记录时说一句" "没有循环运行记录"
STUB_LOG="$ROOT/report.log"
printf 'F20260924-190002 failstop\n' > "$ROOT/plan"
STUB_PLAN="$ROOT/plan" run_driver "$P" F20260924-190001 F20260924-190002 --platform codex
expect_rc "一个收敛、一个被拦 → 2" 2
rd="$(dirname "$(find "$P/docs/.pdlc-state/_loop" -name run.json | head -1)")"
[[ "$(jq -c '[.steps_log[] | [.skill, .from, .to, .result]]' "$rd/F20260924-190001.json")" == '[["implement","tdd","impl","advanced"],["review","impl","review","advanced"]]' ]] \
    && ok "收敛的功能每步都有记录（阶段、从哪到哪、结果）" || bad "steps_log 不对" "$(jq -c .steps_log "$rd/F20260924-190001.json")"
[[ "$(jq -c '[.steps_log[] | [.skill, .result]]' "$rd/F20260924-190002.json")" == '[["implement","blocked"]]' ]] \
    && ok "被拦的那一步记为 blocked" || bad "被拦的 steps_log 不对" "$(jq -c .steps_log "$rd/F20260924-190002.json")"
[[ "$(jq -r '.steps_log[0].secs | type' "$rd/F20260924-190001.json")" == number ]] && ok "每步记下耗时（秒）" || bad "没记耗时"
# 一次旧版本留下的运行：记录里没有 steps_log
O="$P/docs/.pdlc-state/_loop/20200101-080000"; mkdir -p "$O"
jq -n '{run_id:"20200101-080000", started_ts:1577836800, finished_ts:1577837000, pid:1, host:"h", platform:"claude",
    parallel:1, max_steps:4, features:["F20200101-080000"], exit_code:3}' > "$O/run.json"
jq -n '{id:"F20200101-080000", status:"capped", stage:"impl", steps:4, started_ts:1577836800, step_started_ts:1577836900,
    finished_ts:1577837000, note:"🛑 达步数上限（4）", workdir:".", rc:3}' > "$O/F20200101-080000.json"
run_driver "$P" --report
expect_rc "--report 退出 0" 0
expect_out "统计运行次数与功能次" "2 次运行、3 个功能次"
expect_out "按结局计数" "✅ 收敛 1 · ⛔ 阻塞 1 · 🛑 达上限 1"
expect_out "implement 一行：2 步、推进 1、被拦 1" "| implement | 2 | 1 | 1 |"
expect_out "review 一行：1 步、推进 1、被拦 0" "| review | 1 | 1 | 0 |"
expect_out "卡点原因按次数列出" "1 × ⛔ fail-stop：stub failstop"
expect_out "旧记录没有逐步数据也点明" "1 个功能次没有逐步记录"
run_driver "$P" --report --since 2026-01-01
expect_out "--since 过滤掉更早的运行" "1 次运行、2 个功能次"
grep -qF "没有逐步记录" <<< "$OUT" && bad "--since 之后不该再提旧记录" "$OUT" || ok "--since 之后不再提旧记录"
run_driver "$P" --report --since 2026-13-45
expect_rc "--since 日期非法 → 64" 64
[[ "$(calls)" == "3" ]] && ok "--report 不调用模型" || bad "--report 调用了模型（共 $(calls) 次）"

echo "Test: jq 1.5 拒绝运行"
# 包住真 jq 的假 jq，装成 1.5：IN 探测报错、--version 回 jq-1.5，其余照常转给真 jq
mkoldjq() { mkdir -p "$1"; printf '#!/bin/bash\ncase "$*" in *"IN(1)"*) echo "jq: error: IN/1 is not defined" >&2; exit 3 ;; --version) echo jq-1.5; exit 0 ;; esac\nexec "%s" "$@"\n' "$(command -v jq)" > "$1/jq"; chmod +x "$1/jq"; }
mkoldjq "$ROOT/jq-old"
P="$ROOT/oldjq"; mkstate "$P" F20260924-100000 tdd pdlc-implement
STUB_LOG="$ROOT/oldjq.log"
PATH="$ROOT/jq-old:$PATH" run_driver "$P" --platform codex F20260924-100000
expect_rc "jq 1.5 → 用法错 64，不调模型" 64
expect_out "jq 1.5 点名版本、要 1.6 以上" "jq 版本太老（jq-1.5），需要 1.6 及以上"
[[ "$(calls)" == "0" ]] && ok "jq 1.5 下没调用模型" || bad "jq 1.5 下仍调用了模型（$(calls) 次）"

echo ""
echo "Final: $pass passed, $fail failed"
[[ "$fail" -eq 0 ]]
