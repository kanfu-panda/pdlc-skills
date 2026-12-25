#!/usr/bin/env bash
# Agent Skills 标准投影（adapters/build_agent_skills.py）与 install.sh --target agents 的回归测试。
#
# 覆盖：
#   - 构建：37 个 skill（39 − 2 个 Claude Code 专属），自带的 assets/ scripts/ 随行、脚本可执行
#   - 标准符合性（确定性检查，不依赖网络）：name 与目录一致且合字符集、description 长度、
#     顶层字段只在标准允许的范围内、metadata 值为字符串、不用流式 YAML、正文引用的文件都在
#   - 正文：无残留 @include / $ARGUMENTS / Claude 专属块；有斜杠命令说明；下一步措辞平台中立
#   - 本机装了官方校验器 agentskills 时，对全部产物再跑一遍；没装则明确打印「跳过」
#   - 参数守卫：选项不会被当成输出目录；输出目录含非产物时拒绝删除
#   - Codex 入口（build_codex.py）产出与标准投影一致
#   - install.sh --target agents：用户级 / --project / --dest 三种落点，只动 pdlc-* 目录
# shellcheck disable=SC2015,SC2016  # SC2016：单引号里的 $ARGUMENTS 是要找的字面文本。SC2015：ok / bad 恒返回 0，`条件 && ok || bad` 只在条件不成立时走 bad
set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
cd "$SCRIPT_DIR" || exit 1

pass=0
fail=0
ok()  { echo "  ✓ $1"; pass=$((pass + 1)); }
bad() { echo "  ✗ $1"; [[ -n "${2:-}" ]] && printf '    %s\n' "$2"; fail=$((fail + 1)); }
assert_eq() { if [[ "$3" == "$2" ]]; then ok "$1"; else bad "$1" "期望 ${2}，实际 $3"; fi; }

if ! command -v python3 >/dev/null 2>&1; then
    echo "⚠️  python3 未安装，无法运行 Agent Skills 投影测试——这不算通过" >&2
    exit 1
fi

ROOT="$(mktemp -d)"
trap 'rm -rf "$ROOT"' EXIT
OUT="$ROOT/out"

# ─── 构建 ───
echo "Test: 构建标准投影"
build_out="$(python3 adapters/build_agent_skills.py "$OUT" 2>&1)"; rc=$?
assert_eq "构建退出码 0" "0" "$rc"
n="$(find "$OUT/skills" -mindepth 1 -maxdepth 1 -type d -name 'pdlc-*' 2>/dev/null | wc -l | tr -d ' ')"
assert_eq "投影 37 个 skill（39 − 2 个 Claude Code 专属）" "37" "$n"
[[ ! -e "$OUT/skills/pdlc-settings" && ! -e "$OUT/skills/pdlc-loop-run" ]] \
    && ok "pdlc-settings / pdlc-loop-run 不投影" || bad "Claude Code 专属 skill 被投影了"
for s in pdlc-state-lint.sh pdlc-loop.sh; do
    [[ -x "$OUT/skills/pdlc-status/scripts/$s" ]] && ok "pdlc-status 带着可执行的 scripts/$s" || bad "pdlc-status 缺 scripts/$s"
done
[[ -f "$OUT/skills/pdlc-prd/assets/prd-template.md" ]] && ok "pdlc-prd 带着 assets/prd-template.md" || bad "pdlc-prd 缺模板"
grep -q "37" <<< "$build_out" && ok "构建输出报告 skill 数" || bad "构建输出没报告 skill 数" "$build_out"

# ─── 标准符合性（确定性检查）───
echo ""
echo "Test: 标准符合性（内置检查）"
CHECK="$ROOT/check.py"
cat > "$CHECK" <<'PY'
import re, sys
from pathlib import Path

ALLOWED = {"name", "description", "license", "compatibility", "metadata", "allowed-tools"}
NAME_RE = re.compile(r"^[a-z0-9]+(-[a-z0-9]+)*$")
problems = []
root = Path(sys.argv[1])
for d in sorted(p for p in root.iterdir() if p.is_dir()):
    f = d / "SKILL.md"
    if not f.is_file():
        problems.append(f"{d.name}: 缺 SKILL.md"); continue
    text = f.read_text(encoding="utf-8")
    m = re.match(r"^---\n(.*?)\n---\n", text, re.S)
    if not m:
        problems.append(f"{d.name}: 没有 frontmatter"); continue
    fm, body = m.group(1), text[m.end():]
    top, meta, in_meta = {}, {}, False
    for line in fm.splitlines():
        if not line.strip():
            continue
        if line.startswith("  ") and in_meta:
            k, _, v = line.strip().partition(":")
            v = v.strip()
            if not v or v[0] in "[{-|>":
                problems.append(f"{d.name}: metadata.{k} 不是单行字符串")
            meta[k] = v
            continue
        if line[:1].isspace():
            problems.append(f"{d.name}: 顶层之外出现缩进行：{line!r}"); continue
        k, _, v = line.partition(":")
        v = v.strip()
        in_meta = (k == "metadata" and v == "")
        if v and v[0] in "[{":
            problems.append(f"{d.name}: {k} 用了流式 YAML")
        top[k] = v
    extra = set(top) - ALLOWED
    if extra:
        problems.append(f"{d.name}: 标准不允许的顶层字段 {sorted(extra)}")
    name = top.get("name", "")
    if name != d.name or not NAME_RE.match(name) or len(name) > 64:
        problems.append(f"{d.name}: name 不合规（{name!r}）")
    desc = top.get("description", "").strip("'\"")
    if not (1 <= len(desc) <= 1024):
        problems.append(f"{d.name}: description 长度 {len(desc)}")
    if "license" not in top:
        problems.append(f"{d.name}: 缺 license")
    if "metadata" in top and not meta:
        problems.append(f"{d.name}: metadata 为空块")
    for ref in set(re.findall(r"`((?:assets|scripts|references)/[A-Za-z0-9._-]+)`", body)):
        if not (d / ref).is_file():
            problems.append(f"{d.name}: 正文引用的 {ref} 不存在")
print("\n".join(problems))
PY
probs="$(python3 "$CHECK" "$OUT/skills" 2>&1)"
assert_eq "全部 skill 通过内置标准检查" "" "$probs"

# ─── 正文 ───
echo ""
echo "Test: 正文投影"
left="$(grep -rlF '$ARGUMENTS' "$OUT/skills" 2>/dev/null || true)"
assert_eq "无残留参数占位符（其它工具不保证替换）" "" "$left"
assert_eq "无残留 @include" "" "$(grep -rl '@include' "$OUT/skills" 2>/dev/null || true)"
assert_eq "无 adapter:claude-only 块" "" "$(grep -rl 'adapter:claude-only' "$OUT/skills" 2>/dev/null || true)"
assert_eq "无 Claude 插件路径" "" "$(grep -rlE 'CLAUDE_PLUGIN_ROOT|~/\.claude/plugins' "$OUT/skills" 2>/dev/null || true)"
no_note=""
for d in "$OUT"/skills/pdlc-*/; do
    grep -qF '指同名技能' "$d/SKILL.md" || no_note="$no_note $(basename "$d")"
done
assert_eq "每个 skill 都有斜杠命令说明" "" "${no_note# }"
src_n="$(grep -lF '$ARGUMENTS' skills/*/SKILL.md | grep -vcE 'pdlc-(settings|loop-run)/')"
out_n="$(grep -lF '用户请求里跟在技能名后面的内容' "$OUT"/skills/pdlc-*/SKILL.md | wc -l | tr -d ' ')"
assert_eq "源码里带参数行的 skill，投影后参数行都改写成自然语言" "$src_n" "$out_n"
grep -qF '下一步（PDLC 链式推进）' "$OUT/skills/pdlc-tdd/SKILL.md" && ok "next_step 物化为正文「下一步」" || bad "缺「下一步」"
grep -rqF '本 Codex' "$OUT/skills" && bad "下一步措辞还写死了 Codex" || ok "下一步措辞平台中立"
grep -qE '^  pdlc-next-step: "?pdlc-implement"?$' "$OUT/skills/pdlc-tdd/SKILL.md" && ok "metadata 带 pdlc-next-step" || bad "metadata 缺 pdlc-next-step"

# ─── 官方校验器（可选）───
echo ""
echo "Test: 官方校验器"
if command -v agentskills >/dev/null 2>&1; then
    bad_n=0
    for d in "$OUT"/skills/pdlc-*/; do agentskills validate "$d" >/dev/null 2>&1 || bad_n=$((bad_n + 1)); done
    assert_eq "官方校验器：0 个不通过" "0" "$bad_n"
else
    echo "  - 跳过官方校验：本机没有 agentskills 命令（pip install skills-ref 后会自动启用）——这不代表通过"
fi

# ─── 参数守卫 ───
echo ""
echo "Test: 参数守卫"
(cd "$ROOT" && python3 "$SCRIPT_DIR/adapters/build_agent_skills.py" --dry-run >/dev/null 2>&1); rc=$?
[[ "$rc" -ne 0 && ! -e "$ROOT/--dry-run" ]] && ok "选项不会被当成输出目录" || bad "--dry-run 被当成了输出目录（退出 ${rc}）"
mkdir -p "$ROOT/foreign" && echo keep > "$ROOT/foreign/notes.txt"
python3 adapters/build_agent_skills.py "$ROOT/foreign" >/dev/null 2>&1; rc=$?
[[ "$rc" -ne 0 && -f "$ROOT/foreign/notes.txt" ]] && ok "输出目录含非产物时拒绝删除" || bad "含非产物的输出目录被清掉了"

# ─── Codex 入口 ───
echo ""
echo "Test: Codex 入口与标准投影一致"
python3 adapters/build_codex.py "$ROOT/codex" >/dev/null 2>&1
d="$(diff -r "$OUT/skills" "$ROOT/codex/skills" 2>&1 | head -5)"
assert_eq "build_codex.py 产出的 skills 与标准投影逐字节相同" "" "$d"

# ─── install.sh --target agents ───
echo ""
echo "Test: install.sh --target agents"
H="$ROOT/home"; mkdir -p "$H/.agents/skills/my-skill"; echo mine > "$H/.agents/skills/my-skill/SKILL.md"
inst() { HOME="$H" bash install.sh "$@" > "$ROOT/inst.out" 2>&1; }
inst --target agents; rc=$?
assert_eq "用户级安装退出 0" "0" "$rc"
assert_eq "装到 ~/.agents/skills 的 pdlc skill 数" "37" "$(find "$H/.agents/skills" -mindepth 1 -maxdepth 1 -name 'pdlc-*' | wc -l | tr -d ' ')"
[[ -f "$H/.agents/skills/my-skill/SKILL.md" ]] && ok "不动目标目录里的其它 skill" || bad "其它 skill 被删了"
[[ -x "$H/.agents/skills/pdlc-status/scripts/pdlc-loop.sh" ]] && ok "安装后脚本仍可执行" || bad "安装后脚本不可执行"
# 先拷进暂存目录、核对数量再替换：拷到一半失败时用户原有的安装还在
assert_eq "装完不留暂存目录" "0" "$(find "$H/.agents/skills" -mindepth 1 -maxdepth 1 -name '.pdlc-staging*' | wc -l | tr -d ' ')"
assert_eq "写入版本戳 .pdlc-version" "$(head -1 VERSION)" "$(cat "$H/.agents/skills/.pdlc-version" 2>/dev/null)"
inst --target agents --uninstall; rc=$?
assert_eq "卸载退出 0" "0" "$rc"
assert_eq "卸载后没有 pdlc-* 残留" "0" "$(find "$H/.agents/skills" -mindepth 1 -maxdepth 1 -name 'pdlc-*' | wc -l | tr -d ' ')"
[[ -e "$H/.agents/skills/.pdlc-version" ]] && bad "卸载后版本戳还在" || ok "卸载一并删掉版本戳"
[[ -f "$H/.agents/skills/my-skill/SKILL.md" ]] && ok "卸载不动其它 skill" || bad "卸载删了其它 skill"
P="$ROOT/proj"; mkdir -p "$P"
inst --target agents --project "$P"; rc=$?
assert_eq "--project 安装退出 0" "0" "$rc"
[[ -f "$P/.agents/skills/pdlc-prd/SKILL.md" ]] && ok "--project 装到 <项目>/.agents/skills" || bad "--project 没装到项目目录"
inst --target agents --project "$ROOT/nope"; rc=$?
[[ "$rc" -ne 0 ]] && ok "--project 目录不存在 → 报错" || bad "--project 目录不存在却成功了"
D="$ROOT/cursor-skills"
inst --target agents --dest "$D"; rc=$?
assert_eq "--dest 安装退出 0" "0" "$rc"
[[ -f "$D/pdlc-prd/SKILL.md" ]] && ok "--dest 装到指定目录" || bad "--dest 没装到指定目录"
inst --target agents --dest "$D" --uninstall
assert_eq "--dest 卸载后没有 pdlc-* 残留" "0" "$(find "$D" -mindepth 1 -maxdepth 1 -name 'pdlc-*' | wc -l | tr -d ' ')"
inst --target cursor; rc=$?
[[ "$rc" -ne 0 ]] && ok "未知 --target 报错" || bad "未知 --target 没报错"
# 带值的选项缺值时：set -e 下 shift 2 会静默退出，必须给出点名选项的报错
for opt in --dest --project --target; do
  inst --target agents "$opt"; rc=$?
  [[ "$rc" -ne 0 ]] && grep -q -- "${opt} requires a value" "$ROOT/inst.out" \
    && ok "${opt} 缺值 → 点名报错" || bad "${opt} 缺值没有点名报错" "rc=${rc} 输出：$(head -c 200 "$ROOT/inst.out")"
done
inst --target agents --dest --uninstall; rc=$?
[[ "$rc" -ne 0 ]] && grep -q -- "--dest requires a value" "$ROOT/inst.out" \
  && ok "--dest 后面紧跟另一个选项 → 当作缺值" || bad "--dest 把下一个选项当成了目录" "rc=${rc}"

# ─── 不克隆：curl … | bash -s -- --target agents|codex ───
# 管道里跑时没有 BASH_SOURCE、找不到克隆，安装脚本自己下载源码包再构建。
# 用工作树里的文件打一个与 GitHub 源码包同结构（顶层一层 <仓库>-<分支>/）的本地包，经 file:// 喂进去，不连网
echo ""
echo "Test: 不克隆安装（管道运行，下载源码包）"
T="$ROOT/tarball"; mkdir -p "$T/pdlc-skills-main" "$ROOT/tmp"
git ls-files -co --exclude-standard -z | tar --null -T - -cf - | tar -xf - -C "$T/pdlc-skills-main"
(cd "$T" && tar -czf src.tar.gz pdlc-skills-main)
H2="$ROOT/home2"; mkdir -p "$H2"
pipe_inst() { HOME="$H2" TMPDIR="$ROOT/tmp" PDLC_SOURCE_TARBALL="$1" bash -s -- "${@:2}" < install.sh > "$ROOT/pipe.out" 2>&1; }
pipe_inst "file://$T/src.tar.gz" --target agents; rc=$?
assert_eq "管道安装 agents 退出 0" "0" "$rc"
assert_eq "管道安装装到 ~/.agents/skills 的 pdlc skill 数" "37" "$(find "$H2/.agents/skills" -mindepth 1 -maxdepth 1 -name 'pdlc-*' 2>/dev/null | wc -l | tr -d ' ')"
assert_eq "管道安装也写版本戳" "$(head -1 VERSION)" "$(cat "$H2/.agents/skills/.pdlc-version" 2>/dev/null)"
assert_eq "管道安装不留临时源码目录" "0" "$(find "$ROOT/tmp" -mindepth 1 -maxdepth 1 -name 'pdlc-src.*' | wc -l | tr -d ' ')"
pipe_inst "file://$T/src.tar.gz" --target codex; rc=$?
assert_eq "管道安装 codex 退出 0" "0" "$rc"
assert_eq "管道安装装到 ~/.codex/skills 的 pdlc skill 数" "37" "$(find "$H2/.codex/skills" -mindepth 1 -maxdepth 1 -name 'pdlc-*' 2>/dev/null | wc -l | tr -d ' ')"
# 装完的提示要和实际一致：官方 Codex 0.178 实测过（v1.7.19），不能再说没验证；循环驱动随 pdlc-status 投影出去了，
# 提示里给出的路径必须真有这个文件（原来写「循环引擎没有移植」，用户读了就不会去找它）
grep -q "UNVERIFIED" "$ROOT/pipe.out" && bad "codex 安装提示还说原版 Codex 没验证过" "$(grep UNVERIFIED "$ROOT/pipe.out")" \
  || ok "codex 安装提示不再说原版 Codex 没验证过"
loop_hint="$(grep -o '[~]/.codex/skills/[^ ]*pdlc-loop.sh' "$ROOT/pipe.out" | head -1)"
[[ -n "$loop_hint" && -f "${H2}${loop_hint#\~}" ]] && ok "codex 安装提示给出的循环驱动路径真实存在（${loop_hint}）" \
  || bad "codex 安装提示没给出循环驱动，或给的路径不存在" "提示里的路径：「${loop_hint}」"
rm -rf "$H2/.agents"
echo "not a tarball" > "$T/bad.tar.gz"
pipe_inst "file://$T/bad.tar.gz" --target agents; rc=$?
[[ "$rc" -ne 0 ]] && grep -q "could not download or unpack" "$ROOT/pipe.out" \
  && ok "源码包坏了 → 点名报错" || bad "源码包坏了没有报错" "rc=${rc}"
[[ -d "$H2/.agents/skills" ]] && bad "源码包坏了却建了目标目录" || ok "源码包坏了不碰目标目录"
assert_eq "失败时也不留临时源码目录" "0" "$(find "$ROOT/tmp" -mindepth 1 -maxdepth 1 -name 'pdlc-src.*' | wc -l | tr -d ' ')"

# ─── Windows：python3 占位符 / 只有 python / 缺 jq ───
echo "Test: install.sh 的 Python 选择与 jq 提示（Windows 场景）"
REALPY="$(command -v python3)"
mkpath() {  # mkpath <目录>：只放 bash 与基础工具的最小 PATH，其余命令由各用例自己补
    mkdir -p "$1"
    local t
    for t in bash sh env sed awk grep cat mkdir rm mv cp ls find head tr dirname basename rmdir mktemp wc sort tail date uname chmod git curl tar cut sleep readlink; do
        command -v "$t" >/dev/null 2>&1 && ln -sf "$(command -v "$t")" "$1/$t"
    done
}
# 1) python3 是商店占位符（找得到、跑不了），只有 python 能用 → 必须退到 python
B1="$ROOT/bin-py"; mkpath "$B1"
printf '#!/bin/sh\necho "Python was not found; run without arguments to install from the Microsoft Store" >&2\nexit 9\n' > "$B1/python3"
printf '#!/bin/sh\nexec "%s" "$@"\n' "$REALPY" > "$B1/python"
chmod +x "$B1/python3" "$B1/python"
H3="$ROOT/home3"; mkdir -p "$H3"
PATH="$B1" HOME="$H3" "$(command -v bash)" install.sh --target agents > "$ROOT/py1.out" 2>&1; rc=$?
assert_eq "python3 是占位符、python 可用：安装成功" "0" "$rc"
[[ -f "$H3/.agents/skills/pdlc-fix/SKILL.md" ]] && ok "退到 python 后产物已装" || bad "退到 python 后产物没装上" "$(tail -3 "$ROOT/py1.out")"
# 2) 两个都不能用 → 明确报错而不是装一半
B2="$ROOT/bin-nopy"; mkpath "$B2"
cp "$B1/python3" "$B2/python3"
H4="$ROOT/home4"; mkdir -p "$H4"
PATH="$B2" HOME="$H4" "$(command -v bash)" install.sh --target agents > "$ROOT/py2.out" 2>&1; rc=$?
[[ "$rc" -ne 0 ]] && grep -q "no working python3 / python" "$ROOT/py2.out" \
    && ok "没有可用的 Python → 明确报错并退出" || bad "没有可用 Python 时没有明确报错" "rc=${rc} $(tail -2 "$ROOT/py2.out")"
# 2b) python3 是占位符、python 是 Python 2（-c 'pass' 能过，之后的 build 脚本会报语法错）→ 也算没有可用的 Python 3
B2b="$ROOT/bin-py2"; mkpath "$B2b"
cp "$B1/python3" "$B2b/python3"
printf '#!/bin/sh\ncase "$*" in *version_info*) exit 1 ;; esac\nexit 0\n' > "$B2b/python"; chmod +x "$B2b/python"
H4b="$ROOT/home4b"; mkdir -p "$H4b"
PATH="$B2b" HOME="$H4b" "$(command -v bash)" install.sh --target agents > "$ROOT/py2b.out" 2>&1; rc=$?
[[ "$rc" -ne 0 ]] && grep -q "no working python3 / python" "$ROOT/py2b.out" \
    && ok "只有 Python 2 → 明确报错并退出，不当成能用" || bad "Python 2 被当成了可用的 Python" "rc=${rc} $(tail -2 "$ROOT/py2b.out")"
# 3) 缺 jq：警告（点名 winget 安装与受影响功能）但不退出
B3="$ROOT/bin-nojq"; mkpath "$B3"; ln -sf "$REALPY" "$B3/python3"
H5="$ROOT/home5"; mkdir -p "$H5"
PATH="$B3" HOME="$H5" "$(command -v bash)" install.sh --target agents > "$ROOT/jq.out" 2>&1; rc=$?
assert_eq "缺 jq 只警告不退出" "0" "$rc"
grep -q "winget install jqlang.jq" "$ROOT/jq.out" && ok "缺 jq 的警告写明 winget 安装命令" || bad "缺 jq 没有 winget 提示" "$(head -3 "$ROOT/jq.out")"
grep -q "pdlc-advance.sh" "$ROOT/jq.out" && ok "缺 jq 的警告写明受影响的功能" || bad "缺 jq 的警告没说影响" ""
# 4) jq 是 1.5（缺 IN / walk / round）：警告版本太老、要 1.6，但不退出
B4="$ROOT/bin-oldjq"; mkpath "$B4"; ln -sf "$REALPY" "$B4/python3"
printf '#!/bin/sh\ncase "$*" in *"IN(1)"*) echo "jq: error: IN/1 is not defined" >&2; exit 3 ;; --version) echo jq-1.5; exit 0 ;; esac\nexec "%s" "$@"\n' "$(command -v jq)" > "$B4/jq"; chmod +x "$B4/jq"
H6="$ROOT/home6"; mkdir -p "$H6"
PATH="$B4" HOME="$H6" "$(command -v bash)" install.sh --target agents > "$ROOT/oldjq.out" 2>&1; rc=$?
assert_eq "jq 1.5 只警告不退出" "0" "$rc"
grep -q "jq-1.5 is too old" "$ROOT/oldjq.out" && grep -q "jq 1.6 or newer" "$ROOT/oldjq.out" \
    && ok "jq 1.5 的警告点名版本、要 1.6 以上" || bad "jq 1.5 没有版本太老的警告" "$(grep -i jq "$ROOT/oldjq.out" | head -3)"

echo ""
echo "Final: $pass passed, $fail failed"
[[ "$fail" -eq 0 ]]
