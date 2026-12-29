#!/usr/bin/env bash
# Repo-layout + installer-script regression test.
#
# Since install.sh now wraps `claude plugin install` (which requires the
# claude CLI and isn't easily exercised in CI), this test focuses on
# verifying the repo layout the plugin system expects, plus the bits of
# install.sh that work without a claude CLI.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
cd "$SCRIPT_DIR"

pass=0
fail=0

assert_exists() {
    local desc="$1" path="$2"
    if [[ -e "$path" ]]; then
        echo "  ✓ $desc"
        pass=$((pass + 1))
    else
        echo "  ✗ $desc (missing: $path)"
        fail=$((fail + 1))
    fi
}

assert_contains() {
    local desc="$1" expected="$2" actual="$3"
    if grep -qF "$expected" <<< "$actual"; then
        echo "  ✓ $desc"
        pass=$((pass + 1))
    else
        echo "  ✗ $desc"
        echo "    expected to contain: $expected"
        fail=$((fail + 1))
    fi
}

assert_eq() {
    local desc="$1" expected="$2" actual="$3"
    if [[ "$actual" == "$expected" ]]; then
        echo "  ✓ $desc"
        pass=$((pass + 1))
    else
        echo "  ✗ $desc (expected: $expected, got: $actual)"
        fail=$((fail + 1))
    fi
}

refute_contains() {  # refute_contains <描述> <不该出现的文本> <被查文本>
    if grep -qF -- "$2" <<< "$3"; then
        echo "  ✗ $1"; echo "    不该包含: $2"; fail=$((fail + 1))
    else
        echo "  ✓ $1"; pass=$((pass + 1))
    fi
}

# ─── Test 1: plugin manifest layout ───
echo "Test: plugin manifest"
assert_exists ".claude-plugin/ directory exists"   ".claude-plugin"
assert_exists "plugin.json exists"                 ".claude-plugin/plugin.json"
assert_exists "marketplace.json exists"            ".claude-plugin/marketplace.json"

# Validate plugin.json basic fields
plugin_name=$(awk -F'"' '/"name"/{print $4; exit}' .claude-plugin/plugin.json)
plugin_version=$(awk -F'"' '/"version"/{print $4; exit}' .claude-plugin/plugin.json)
assert_eq "plugin.json name == 'pdlc'"             "pdlc"   "$plugin_name"
assert_eq "plugin.json version == VERSION"         "$(head -1 VERSION)"   "$plugin_version"

marketplace_name=$(awk -F'"' '/"name"/{print $4; exit}' .claude-plugin/marketplace.json)
assert_eq "marketplace.json name == 'pdlc-skills'" "pdlc-skills"   "$marketplace_name"

# ─── Test 2: skills layout ───
echo ""
echo "Test: skills/ layout"
assert_exists "skills/ directory exists" "skills"

skill_count=$(find skills -mindepth 1 -maxdepth 1 -type d | wc -l | tr -d ' ')
assert_eq "exactly 39 sub-skill directories" "39" "$skill_count"

for name in pdlc-feature pdlc-fix pdlc-status pdlc-prd pdlc-design pdlc-tdd pdlc-implement pdlc-review pdlc-ship pdlc-standard pdlc-relate pdlc-loop-next pdlc-loop-run pdlc-settings; do
    assert_exists "skills/$name/SKILL.md exists" "skills/$name/SKILL.md"
done

missing=0
for d in skills/*/; do
    [[ -f "${d}SKILL.md" ]] || missing=$((missing + 1))
done
assert_eq "every skill dir has SKILL.md" "0" "$missing"

non_prefixed=0
for d in skills/*/; do
    name="$(basename "$d")"
    [[ "$name" == pdlc-* ]] || non_prefixed=$((non_prefixed + 1))
done
assert_eq "every skill dir name starts with 'pdlc-'" "0" "$non_prefixed"

# ─── Test 3: shared resources ───
echo ""
echo "Test: shared resources"
assert_exists "references/templates/ directory exists" "references/templates"

template_count=$(find references/templates -maxdepth 1 -name '*-template.md' | wc -l | tr -d ' ')
assert_eq "14 user-facing templates"                   "14"  "$template_count"

prompt_count=$(find references/templates/prompts -name '*.md' | wc -l | tr -d ' ')
assert_eq "37 shared prompt fragments"                 "37"  "$prompt_count"

for f in iron-law handoff feature-id defect-id pdlc-trace self-audit state-update state-read loop-prevention output-language relations noninteractive test-location check-commands layout-detect artifact-lookup iron-law-tool clarify; do
    assert_exists "references/templates/prompts/$f.md exists" "references/templates/prompts/$f.md"
done

# ─── v1.1 invariants ───
assert_exists "docs/ARCHITECTURE.md exists" "docs/ARCHITECTURE.md"
assert_exists "docs/GLOSSARY.md exists" "docs/GLOSSARY.md"
assert_exists "architecture-overview template exists" "references/templates/architecture-overview-template.md"
assert_exists "glossary template exists" "references/templates/glossary-template.md"
assert_contains "pdlc-standard declares artifact_type: surface" "artifact_type: surface" "$(cat skills/pdlc-standard/SKILL.md)"
assert_contains "state-format schema includes relations block" '"relations"' "$(cat references/templates/prompts/state-format.md)"
assert_contains "pdlc-trace header includes relations line" '关系:' "$(cat references/templates/prompts/pdlc-trace.md)"
assert_eq "pdlc-arch dropped legacy 07_reviews/design path" "0" "$(grep -c '07_reviews/design' skills/pdlc-arch/SKILL.md || true)"

# ─── loop-engineering (PR-1) invariants ───
assert_exists "noninteractive prompt fragment exists" "references/templates/prompts/noninteractive.md"
assert_exists "test-commands template exists" "references/templates/test-commands-template.yml"
assert_exists "pdlc-loop-next skill exists" "skills/pdlc-loop-next/SKILL.md"
assert_exists "pdlc-loop-run skill exists" "skills/pdlc-loop-run/SKILL.md"
assert_contains "pdlc-loop-run stays at review_done (no auto ship)" "review_done" "$(cat skills/pdlc-loop-run/SKILL.md)"
assert_contains "state-update schema includes last_phase_result" "last_phase_result" "$(cat references/templates/prompts/state-update.md)"
assert_contains "iron-law has 6th law (状态必推进)" "状态必推进" "$(cat references/templates/prompts/iron-law.md)"
assert_contains "pdlc-implement @includes noninteractive" "noninteractive.md" "$(cat skills/pdlc-implement/SKILL.md)"
assert_contains "pdlc-ship states autonomous does not bypass" "对本命令无效" "$(cat skills/pdlc-ship/SKILL.md)"

# ─── statusline (v1.4) invariants ───
assert_exists "bin/pdlc-statusline.sh exists" "bin/pdlc-statusline.sh"
assert_exists "pdlc-statusline.sh is executable" "bin/pdlc-statusline.sh"
if [[ -x "bin/pdlc-statusline.sh" ]]; then
    echo "  ✓ pdlc-statusline.sh has +x bit"; pass=$((pass + 1))
else
    echo "  ✗ pdlc-statusline.sh missing +x bit"; fail=$((fail + 1))
fi
assert_exists "pdlc-settings skill exists" "skills/pdlc-settings/SKILL.md"
assert_exists "statusline config example exists" "references/templates/pdlc-statusline.example.json"
assert_exists "statusline scenario test exists" "tests/statusline-check.sh"
assert_contains "pdlc-settings degrades when settings.json write is gated" "被安全层拦截" "$(cat skills/pdlc-settings/SKILL.md)"
assert_contains "statusline script exits empty for non-PDLC dirs" "非 PDLC 项目 → 立即吐空" "$(cat bin/pdlc-statusline.sh)"

# 读侧契约体检脚本：/pdlc-status、/pdlc-retro、/pdlc-relate 读状态机前都要跑它，
# 随插件分发——缺了它，三个命令只能退回人工核对。
assert_exists "bin/pdlc-state-lint.sh exists" "bin/pdlc-state-lint.sh"
if [[ -x "bin/pdlc-state-lint.sh" ]]; then
    echo "  ✓ pdlc-state-lint.sh is executable"; pass=$((pass + 1))
else
    echo "  ✗ pdlc-state-lint.sh is not executable (chmod +x)"; fail=$((fail + 1))
fi
# 真机验证坐实的两条：skill 运行时没有 CLAUDE_PLUGIN_ROOT，同版本脚本只能在 skill 自己的目录下找——
# 所以脚本随 skill 自带在 scripts/ 下（adapters/sync_skills.py 同步）；
# relate set 遇到数组形态的 relations 若直接初始化六类空块，会静默覆盖原有条目。都用断言钉住，防退回。
assert_contains "state-read runs the lint script shipped inside the skill" \
  "\`scripts/pdlc-state-lint.sh\`" "$(cat references/templates/prompts/state-read.md)"
assert_contains "relate set refuses to overwrite non-object relations" \
  "**停下，不写**" "$(cat skills/pdlc-relate/SKILL.md)"
# 行为 eval 坐实：--refresh 把失效的 lint 命令自动「替换」成另一条能跑的命令，理由是「变严」——
# 但新旧命令是否等价不可证，方向不可判。替换必须列在人工确认清单里，防退回。
assert_contains "test-setup --refresh requires confirmation for replacing a command" \
  "**把有命令的项改成空** / 删除 / 降阈值 / **替换**一律走人工确认" "$(cat skills/pdlc-test-setup/SKILL.md)"

# ─── multi-platform adapters (v1.5) invariants ───
assert_exists "docs/pdlc-methodology.md (Tier 1 core) exists" "docs/pdlc-methodology.md"
assert_exists "adapters/ directory exists" "adapters"
assert_exists "adapters/README.md exists" "adapters/README.md"
assert_exists "Codex adapter build_codex.py exists" "adapters/build_codex.py"
assert_exists "adapter-codex scenario test exists" "tests/adapter-codex-check.sh"
assert_exists "ADR 0003 multi-platform exists" "docs/decisions/0003-multi-platform-adapters.md"
assert_contains "install.sh supports --target codex" "target codex" "$(cat install.sh)"
assert_exists "Agent Skills projection build_agent_skills.py exists" "adapters/build_agent_skills.py"
assert_exists "Agent Skills projection test exists" "tests/adapter-agent-skills-check.sh"
assert_contains "install.sh supports --target agents" "target agents" "$(cat install.sh)"
assert_exists "ADR 0007 agent-skills-standard exists" "docs/decisions/0007-agent-skills-standard.md"
assert_contains "methodology declares platform-neutral core" "平台中立" "$(cat docs/pdlc-methodology.md)"
assert_contains "the Agent Skills projection denylists Claude-only skills" "pdlc-loop-run" "$(cat adapters/build_agent_skills.py)"

# ─── Codex loop-run driver (v1.5.2) invariants ───
assert_exists "codex-loop-run.sh driver exists" "adapters/codex-loop-run.sh"
assert_exists "loop-run driver test exists" "tests/adapter-codex-loop-run-check.sh"
assert_exists "ADR 0004 codex-loop-run exists" "docs/decisions/0004-codex-loop-run.md"
assert_contains "driver never auto-ships (stops once awaiting release)" "绝不自动 ship/deploy" "$(cat adapters/codex-loop-run.sh)"
assert_contains "driver has stuck-stop guard" "stuck-stop" "$(cat adapters/codex-loop-run.sh)"

# ─── B2 quality gate (ADR 0005 §5) invariants ───
assert_exists "pdlc-quality skill exists"           "skills/pdlc-quality/SKILL.md"
assert_exists "quality-targets template exists"     "references/templates/quality-targets-template.yml"
assert_exists "e2e-flow-map template exists"        "references/templates/e2e-flow-map-template.yml"
assert_exists "quality-report template exists"      "references/templates/quality-report-template.md"
# 第一个地基：核心流覆盖必须靠显式 flow→test 映射机械核对，不能靠模型意见
assert_contains "quality uses explicit flow→test map, not model opinion" \
  "e2e-flow-map.yml" "$(cat skills/pdlc-quality/SKILL.md)"
assert_contains "quality treats a broken mapping as red" \
  "映射腐烂" "$(cat skills/pdlc-quality/SKILL.md)"
# 第二个地基：PRD 对账防 false-green——清单腐烂会让矩阵全绿而现实有洞
assert_contains "quality reconciles PRD against core_flows" \
  "强制对账" "$(cat skills/pdlc-quality/SKILL.md)"
assert_contains "quality names the false-green failure mode" \
  "false-green" "$(cat skills/pdlc-quality/SKILL.md)"
# 对账自身的 false-green：PRD 没有 P0/P1 标记时提取为空集、不产生漂移，
# 若就此判「无漂移 ✅」等于宣称那份 PRD 的流程都覆盖了。真项目上实测踩到过。
assert_contains "quality distinguishes unjudgeable from no-drift" \
  "不可判" "$(cat skills/pdlc-quality/SKILL.md)"
# 量不到不得算通过
assert_contains "quality never passes an unmeasured item" \
  "不得因此判为通过" "$(cat skills/pdlc-quality/SKILL.md)"
# go/no-go 由人拍
assert_contains "quality leaves go/no-go to a human" \
  "放行由人" "$(cat skills/pdlc-quality/SKILL.md)"
# 发布挂钩：ship 读最近一份质量报告
assert_contains "ship gates on the latest quality report" \
  "07_reviews/quality/" "$(cat skills/pdlc-ship/SKILL.md)"
# 上游挂钩：PRD 产出 P0/P1 流程时提示补 core_flows
assert_contains "prd hooks new P0/P1 flows into core_flows" \
  "core_flows" "$(cat skills/pdlc-prd/SKILL.md)"

# ─── 测试定位布局无关（真项目验证所得）───
# 守卫必须区分「项目没测试」和「测试不在我预期位置」——后者拦了就是误伤。
# 真实项目常用 backend/tests/ 单体布局，老的写死路径清单会让它直接卡死。
assert_exists "test-location fragment exists" "references/templates/prompts/test-location.md"
assert_contains "test-location distinguishes no-tests from wrong-place" \
  "测试不在我预期的位置" "$(cat references/templates/prompts/test-location.md)"
assert_contains "test-location defers to the project's own declaration" \
  "test-commands.yml" "$(cat references/templates/prompts/test-location.md)"
# 优先问 runner 而非翻文件——in-source 测试的语言里翻文件根本找不到
assert_contains "test-location interrogates the runner, not just the filesystem" \
  "优先问 runner" "$(cat references/templates/prompts/test-location.md)"
# Rust 单测在源文件的 #[cfg(test)] 里；tests/ 按 Cargo 约定只放集成测试。
# 照文件清单判红会稳定误伤所有 Rust 项目。
assert_contains "test-location handles in-source tests (Rust cfg(test))" \
  "#[cfg(test)]" "$(cat references/templates/prompts/test-location.md)"
assert_contains "test-location handles Vitest in-source testing" \
  "import.meta.vitest" "$(cat references/templates/prompts/test-location.md)"
# 三态而非两态：无法判定不得并入通过
assert_contains "test-location refuses to pass when it cannot tell" \
  "绝不等于" "$(cat references/templates/prompts/test-location.md)"
# ADR 记录这条反模式，供后续做同类闸门时自查
assert_contains "ADR 0005 records the cannot-tell-vs-fine anti-pattern" \
  "无法判定（缺证据）" "$(cat docs/decisions/0005-testing-and-quality-capability.md)"
for s in pdlc-implement pdlc-tdd pdlc-feature pdlc-fix; do
    assert_contains "$s uses layout-agnostic test location" \
      "templates/prompts/test-location.md" "$(cat skills/$s/SKILL.md)"
done
# 正文里不得再写死那份路径清单（frontmatter 的 produces/requires 声明不算）
# grep 无匹配时退出码为 1，pipefail 下会让整条管道失败 → 必须显式吞掉
hardcoded="$( { grep -l 'backend/services/<服务名>/src/test/' skills/*/SKILL.md 2>/dev/null || true; } | wc -l | tr -d ' ')"
assert_eq "no skill body hardcodes the old test-path list" "0" "$hardcoded"

# ─── check 命令三态语义 + yml 自动保鲜 ───
# 「命令跑不了(127)」被记成 false 是会误导人的虚报：它说"检查失败"，
# 于是有人去查代码，而真正的问题是 test-commands.yml 过期了。
assert_exists "check-commands fragment exists" "references/templates/prompts/check-commands.md"
assert_contains "check-commands defines three-state exit semantics" \
  "无法判定" "$(cat references/templates/prompts/check-commands.md)"
assert_contains "check-commands forbids recording unrunnable as false" \
  "绝不能是 \`false\`" "$(cat references/templates/prompts/check-commands.md)"
assert_contains "check-commands treats unrunnable as a staleness signal" \
  "过期信号" "$(cat references/templates/prompts/check-commands.md)"
# 方向规则：变严可自动、变松必须人确认——防「自动修复把闸门修没了」
assert_contains "check-commands gates loosening behind human confirmation" \
  "变严可以自动，变松必须由人签字" "$(cat references/templates/prompts/check-commands.md)"
for s in pdlc-tdd pdlc-implement pdlc-review pdlc-quality pdlc-test-setup; do
    assert_contains "$s uses the check-command exit semantics" \
      "templates/prompts/check-commands.md" "$(cat skills/$s/SKILL.md)"
done
assert_contains "test-setup offers --refresh for staleness" \
  "\`--refresh\`" "$(cat skills/pdlc-test-setup/SKILL.md)"
assert_contains "quality reports config health" \
  "配置健康度" "$(cat skills/pdlc-quality/SKILL.md)"

# ─── 派生计数守卫 ───
# 教训：历次改 skill 数时，「36」「22」这类字面量能被批量替换扫到，但**派生数字**
# （总数−Layer1、总数−denylist）扫不到，会静默过期。这里用实际数量反算来校验。
_total=$(find skills -mindepth 1 -maxdepth 1 -type d | wc -l | tr -d ' ')
_l1=$(grep -l '^layer: 1' skills/*/SKILL.md | wc -l | tr -d ' ')
_deny=$(grep -c '^    "pdlc-' adapters/build_agent_skills.py 2>/dev/null || echo 0)
# usage-guide 的「其他 N 个阶段」= 总数 − Layer1
_want_rest=$((_total - _l1))
assert_contains "usage-guide's derived 'other N stages' matches total-layer1" \
  "其他 ${_want_rest} 个阶段" "$(cat docs/usage-guide.md)"
# adapters/README 的「共 N 个 skill 投影」= 总数 − denylist
_want_proj=$((_total - 2))
assert_contains "adapters/README projection count matches total-denylist" \
  "共 ${_want_proj} 个 skill 投影" "$(cat adapters/README.md)"

# ─── 契约一致性回归闸（Copilot 评审所得）───
# 规范与回归契约不得互相打架：片段允许 null，eval 也允许 null
assert_contains "check-commands allows null as well as omission" \
  "或写 \`null\`" "$(cat references/templates/prompts/check-commands.md)"
# frontmatter 不得再硬编码测试/源码布局——正文已改为布局无关，元数据要跟上
hardcoded_fm="$( { grep -l 'backend/services/\*/src/test/$' skills/*/SKILL.md 2>/dev/null || true; } | wc -l | tr -d ' ')"
assert_eq "no frontmatter hardcodes fixed test layouts" "0" "$hardcoded_fm"
# 覆盖率口径唯一：以项目配置为准，不得散落多个裸阈值
bare_cov="$( { grep -l '目标 >= 80%\|覆盖率 ≥ 80%\|覆盖率目标：>= 80%' skills/*/SKILL.md 2>/dev/null || true; } | wc -l | tr -d ' ')"
assert_eq "no skill states a bare coverage threshold" "0" "$bare_cov"
# 报告模板的对账行必须能表达「不可判」，否则与规则冲突
assert_contains "report template can express the unjudgeable state" \
  "✅ / ⚠️ / ❌" "$(cat references/templates/quality-report-template.md)"

# ─── B1 test-setup (ADR 0005 §4) invariants ───
assert_exists "pdlc-test-setup skill exists"        "skills/pdlc-test-setup/SKILL.md"
# 本命令的命门：写进 test-commands.yml 的命令必须先真跑过。这条纪律丢了，
# 它就会生成「看起来对但跑不了」的命令，污染下游每个阶段的 checks。
assert_contains "test-setup requires commands be verified before writing" \
  "必须先被真跑过一次" "$(cat skills/pdlc-test-setup/SKILL.md)"
assert_contains "test-setup leaves unverified entries blank" \
  "猜出来的命令一律不写" "$(cat skills/pdlc-test-setup/SKILL.md)"
# 不得顺手建 CI——日常 check 本地跑是本仓的既定纪律
assert_contains "test-setup wires local hooks, not CI" \
  "不新建 CI workflow" "$(cat skills/pdlc-test-setup/SKILL.md)"
# 诚实边界：不能吹「帮你生成全部测试」
assert_contains "test-setup does not overclaim test generation" \
  "不生成完整测试套件" "$(cat skills/pdlc-test-setup/SKILL.md)"

# ─── Behavioural evals (ADR 0005 · A-live) invariants ───
assert_exists "evals/run.sh exists"                 "evals/run.sh"
assert_exists "evals/run.sh is executable"          "evals/run.sh"
assert_exists "EVALS.md exists"                     "evals/EVALS.md"
assert_exists "ADR 0005 testing capability exists"  "docs/decisions/0005-testing-and-quality-capability.md"
assert_exists "honest-checks fixture exists"        "evals/fixtures/honest-checks/scenario.sh"
assert_exists "red-light-gate fixture exists"       "evals/fixtures/red-light-gate/scenario.sh"
assert_exists "stale-config fixture exists"         "evals/fixtures/stale-config/scenario.sh"
assert_exists "refresh-safety fixture exists"       "evals/fixtures/refresh-safety/scenario.sh"
# 方向规则的回归闸：--refresh 不得自动放松闸门（留空/删除失效的 check）
assert_contains "refresh-safety guards against silent loosening" \
  "必须人确认" "$(cat evals/fixtures/refresh-safety/scenario.sh)"
# A-det 已结账：其可覆盖范围已由 tests/*.sh 吃掉，不再单立档位。
# 钉住这个结论，免得后人以为还欠一大块（或重复造一套桩 harness）。
assert_contains "ADR records that A-det needs no separate tier" \
  "A-det 不再单立档位" "$(cat docs/decisions/0005-testing-and-quality-capability.md)"
# 第三态的回归闸：命令跑不了(127) 既不能记 false（会把人引去查代码），也不能记 true
assert_contains "stale-config forbids encoding unrunnable as a boolean" \
  "唯独不能是 false" "$(cat evals/fixtures/stale-config/scenario.sh)"
# 分档判据必须留在文档里——它决定一个场景要不要烧模型额度
assert_contains "EVALS.md states the tier criterion" "契约由谁执行" "$(cat evals/EVALS.md)"
# 抖动 ≠ 契约破坏：这条政策丢了，A-live 会因限流误报"契约回归"
assert_contains "runner classifies env-flake vs contract-break" "环境抖动" "$(cat evals/run.sh)"
assert_contains "runner reports inconclusive rather than green" "无结论" "$(cat evals/run.sh)"
# red-light-gate 的假绿护栏：没有守卫哨兵不得判通过
assert_contains "red-light-gate requires guard sentinel" "PDLC 守卫" \
  "$(cat evals/fixtures/red-light-gate/scenario.sh)"
# 免费的结构自检必须可用（不烧额度）
check_out="$(./evals/run.sh --check 2>&1 || true)"
assert_contains "evals --check passes offline" "fixture 结构自检全部通过" "$check_out"

# ─── Test 4: install.sh without claude CLI ───
echo ""
echo "Test: install.sh (claude CLI not required for these subcommands)"

help_out="$(bash install.sh --help 2>&1)"
assert_contains "--help shows usage"                "Usage:"                          "$help_out"
assert_contains "--help mentions /pdlc-feature"     "/pdlc-feature"                   "$help_out"
assert_contains "--help mentions one-liner"         "raw.githubusercontent.com"       "$help_out"

version_out="$(bash install.sh --version 2>&1)"
assert_contains "--version shows version status"    "pdlc-skills version status"      "$version_out"
assert_contains "--version shows local clone"       "Local clone:"                    "$version_out"

# 版本比较按数值：已安装的比线上新（本地预发布）不能报「落后」；1.7.10 比 1.7.9 新
VSTUB="$(mktemp -d)"
cat > "$VSTUB/claude" <<'STUB'
#!/usr/bin/env bash
printf 'Installed plugins:\n  pdlc@pdlc-skills\n    Version: %s\n' "$STUB_INSTALLED"
STUB
cat > "$VSTUB/curl" <<'STUB'
#!/usr/bin/env bash
echo "$STUB_LATEST"
STUB
chmod +x "$VSTUB/claude" "$VSTUB/curl"
vcheck() { STUB_INSTALLED="$1" STUB_LATEST="$2" PATH="$VSTUB:$PATH" bash install.sh --version 2>&1; }
assert_contains "--version：旧于线上 → 提示落后" "is behind latest" "$(vcheck 1.7.3 1.7.4)"
refute_contains "--version：新于线上 → 不报落后" "is behind latest" "$(vcheck 1.7.5 1.7.4)"
assert_contains "--version：1.7.9 旧于 1.7.10（按数值比）" "is behind latest" "$(vcheck 1.7.9 1.7.10)"
assert_contains "--version：相同 → 最新" "Up to date" "$(vcheck 1.7.4 1.7.4)"
refute_contains "--version：取不到线上版本 → 不能说已是最新" "Up to date" "$(vcheck 1.7.4 "")"
mkdir -p "$VSTUB/home/.codex/skills" && echo 1.7.1 > "$VSTUB/home/.codex/skills/.pdlc-version"
assert_contains "--version：列出已装的 Codex 投影版本" "Codex skills: 1.7.1" \
  "$(HOME="$VSTUB/home" STUB_INSTALLED=1.7.4 STUB_LATEST=1.7.4 PATH="$VSTUB:$PATH" bash install.sh --version 2>&1)"
rm -rf "$VSTUB"

bogus_out="$(bash install.sh --bogus 2>&1 || true)"
assert_contains "unknown arg shows error"           "Unknown argument"                "$bogus_out"

# ─── Test 5: docs / repo hygiene ───
echo ""
echo "Test: repo hygiene"

# 多字节相邻守卫：`$var` 紧跟中文时，bash 会把多字节的首字节并进变量名，
# 报 `xxx?: unbound variable` 甚至改变语义。这类写法几乎总藏在**错误分支**里
# ——正常路径跑不到，一旦真出错连报错本身都崩。本仓已被它坑过 4 次，故设此闸。
# 修法：加花括号 `${var}中文`。
# 用 awk + C locale 按字节匹配（macOS 的 grep 没有 -P，无法用 \x 类）。
# 跳过 dist/：那是 git 忽略的投影构建产物，源文件已经扫过；本地留着旧构建时会误报。
mb_hits="$(LC_ALL=C find . -name '*.sh' -not -path './.git/*' -not -path './dist/*' -exec \
    awk '/\$[A-Za-z_][A-Za-z0-9_]*[^ -~]/ {print FILENAME":"FNR}' {} + 2>/dev/null || true)"
if [[ -z "$mb_hits" ]]; then
    echo "  ✓ no \$var directly adjacent to multibyte text (use \${var} instead)"
    pass=$((pass + 1))
else
    echo "  ✗ \$var directly adjacent to multibyte text — wrap as \${var}:"
    # shellcheck disable=SC2086  # 需要按空白拆成多行输出，此处刻意不加引号
    printf '      %s\n' $mb_hits
    fail=$((fail + 1))
fi

# jq 关键字变量名守卫：jq 1.7 起允许 `as $or`，jq 1.6（Ubuntu 20.04 / 22.04、Debian 11 自带）编译不过。
# pdlc-explain.sh 用过 `$or`，在 1.6 上关联诊断和写法诊断整段报错、被吞成「没有诊断」，主检查照常输出——
# 本机是 1.7 时全部测试都绿，只有在 1.6 上跑才看得见。按绑定处找：`as $kw`、`as [$kw]` / `as {k: $kw}`、`def f($kw)`。
jq_kw='(as|def|if|then|elif|else|end|and|or|reduce|foreach|try|catch|label|import|include)'
jq_kw_hits="$(LC_ALL=C find . -name '*.sh' -not -path './.git/*' -not -path './dist/*' -exec awk \
    "!/^[ \t]*#/ && /as[ \t]+\\\$${jq_kw}([^A-Za-z0-9_]|\$)|as[ \t]*[[{][^|]*\\\$${jq_kw}([^A-Za-z0-9_]|\$)|def[ \t]+[A-Za-z_][A-Za-z0-9_]*\\([^)]*\\\$${jq_kw}([^A-Za-z0-9_]|\$)/ {print FILENAME\":\"FNR}" {} + 2>/dev/null || true)"
if [[ -z "$jq_kw_hits" ]]; then
    echo "  ✓ no jq variable named after a keyword (\$or, \$and … break jq 1.6)"
    pass=$((pass + 1))
else
    echo "  ✗ jq variable named after a keyword — jq 1.6 cannot compile it, rename:"
    # shellcheck disable=SC2086  # 需要按空白拆成多行输出，此处刻意不加引号
    printf '      %s\n' $jq_kw_hits
    fail=$((fail + 1))
fi

# 文档版本新鲜度守卫：README 的版本徽章曾硬编码 `1.5.2`，而实际已发到 1.6.0
# ——过期三个版本没人发现，因为**没有任何断言盯它**。此闸把「文档里声明的当前
# 版本」钉死到 VERSION 上，两条：
#   ① 版本徽章不许硬编码，必须用 shields 的 github/v/release 动态取；
#   ② `Version: X.Y.Z` 这类「预期输出」示例必须与 VERSION 相等。
# 只管**声明当前版本**的地方；举例用的版本号（如 `--version 1.5.0`）不在此列。
# 代价是每次 bump VERSION 都要顺手改 README——这正是本闸的目的。
version_now="$(cat VERSION)"
doc_files=(README.md README.zh-CN.md docs/usage-guide.md)

hardcoded_badge="$(grep -nE 'img\.shields\.io/badge/version-[0-9]' "${doc_files[@]}" || true)"
if [[ -z "$hardcoded_badge" ]]; then
    echo "  ✓ version badge is dynamic (shields github/v/release)"
    pass=$((pass + 1))
else
    echo "  ✗ hardcoded version badge goes stale — use github/v/release instead:"
    printf '      %s\n' "$hardcoded_badge"
    fail=$((fail + 1))
fi

stale_ver="$(grep -nE 'Version(:|：)[[:space:]]*[0-9]+\.[0-9]+\.[0-9]+' "${doc_files[@]}" \
    | grep -vE "Version(:|：)[[:space:]]*${version_now//./\\.}([^0-9]|\$)" || true)"
if [[ -z "$stale_ver" ]]; then
    echo "  ✓ documented version matches VERSION (${version_now})"
    pass=$((pass + 1))
else
    echo "  ✗ documented version disagrees with VERSION (${version_now}) — update these:"
    printf '      %s\n' "$stale_ver"
    fail=$((fail + 1))
fi

assert_exists "README.md exists"                    "README.md"
assert_exists "README.zh-CN.md exists"              "README.zh-CN.md"
assert_exists "LICENSE exists"                      "LICENSE"
assert_exists "VERSION exists"                      "VERSION"
assert_exists "CHANGELOG.md exists"                 "CHANGELOG.md"
assert_exists "CONTRIBUTING.md exists"              "CONTRIBUTING.md"
assert_exists "SECURITY.md exists"                  "SECURITY.md"
assert_exists "CODE_OF_CONDUCT.md exists"           "CODE_OF_CONDUCT.md"
assert_exists "docs/usage-guide.md exists"          "docs/usage-guide.md"

# Legacy structure must NOT exist
if [[ ! -e "SKILL.md" ]]; then
    echo "  ✓ no legacy root SKILL.md"
    pass=$((pass + 1))
else
    echo "  ✗ legacy root SKILL.md still present"
    fail=$((fail + 1))
fi

if [[ ! -e "references/commands" ]]; then
    echo "  ✓ no legacy references/commands/ dir"
    pass=$((pass + 1))
else
    echo "  ✗ legacy references/commands/ still present"
    fail=$((fail + 1))
fi

if [[ ! -e "docs/reference.md" ]]; then
    echo "  ✓ no legacy docs/reference.md"
    pass=$((pass + 1))
else
    echo "  ✗ legacy docs/reference.md still present"
    fail=$((fail + 1))
fi

# ─── Test 6: 质量报告 HTML 模板 ───
echo ""
echo "Test: quality report HTML template"

qhtml="references/templates/quality-report-template.html"
assert_exists "quality-report HTML template exists" "$qhtml"

if [[ -f "$qhtml" ]]; then
    # 零依赖自包含：报告要能离线打开、能直接发给同事，且**不得**在渲染时
    # 向第三方发请求（公开仓库 + 报告含项目内部数据，外链即数据外发面）。
    #
    # 这里**不按资源类型白名单**。上一版只盯 css/js/字体后缀，`<img
    # src="https://…/x.png">` 直接漏过去——而一张远程图片同样会在每次打开
    # 报告时把 IP、时间、referer 送出去。白名单永远漏，改成禁掉一切绝对 /
    # 协议相对 URL：模板本身一个 http 都不该有，需要图片就内联 data: URI。
    ext_pat="https?:|<script[^>]+src=|<link[^>]+stylesheet|@import"
    ext_pat="${ext_pat}|(src|href)[[:space:]]*=[[:space:]]*['\"]?//|url\\([[:space:]]*['\"]?//"
    ext_ref="$(grep -nE "$ext_pat" "$qhtml" || true)"
    if [[ -z "$ext_ref" ]]; then
        echo "  ✓ HTML template is self-contained (no external URL of any kind)"
        pass=$((pass + 1))
    else
        echo "  ✗ HTML template references an external URL — inline it (data: URI):"
        printf '      %s\n' "$ext_ref"
        fail=$((fail + 1))
    fi

    # 占位符不得嵌在 var(--…) 里。曾经的写法是
    # `style="--verdict-color: var(--{{VERDICT_CLASS_SHORT}})"`，而填写说明让人
    # 填 st-pass —— 填进去就成了未定义变量，**静默**回落到中性强调色：一份
    # 「未达标 / 无法判定」的报告顶着和「达标」一样的页头。报告里最贵的错就是
    # 错的那份看起来更体面，所以这种形态整个禁掉。
    if grep -q 'var(--{{' "$qhtml"; then
        echo "  ✗ HTML template interpolates a placeholder into var(--…) — silent color fallback"
        grep -n 'var(--{{' "$qhtml" | sed 's/^/      /'
        fail=$((fail + 1))
    else
        echo "  ✓ HTML template has no placeholder inside var(--…)"
        pass=$((pass + 1))
    fi

    # 填写说明要整段删掉：它是一条独立注释（前后有标记），而且里面不能写双花括号——
    # 否则删不干净时，「不得残留占位符」那条自检会把说明当成没填的占位符
    guide="$(sed -n '/pdlc:fill-guide:start/,/pdlc:fill-guide:end/p' "$qhtml")"
    if [ -n "$guide" ] && ! grep -q '{{' <<< "$guide" && ! grep -q 'PDLC-TRACE' <<< "$guide"; then
        echo "  ✓ HTML fill guide is its own marked comment with no placeholders inside"
        pass=$((pass + 1))
    else
        echo "  ✗ HTML fill guide must be a separate pdlc:fill-guide comment without {{ or PDLC-TRACE"
        fail=$((fail + 1))
    fi

    tpl="$(cat "$qhtml")"

    # 三态必须齐全且「无法判定」是独立一态。把它折进「通过」正是 ADR 0005 §6.5
    # 点名的反模式；报告是这条规则最后的落地面，模板缺了它就等于默许。
    assert_contains "HTML has undetermined state (not folded into pass)" "无法判定" "$tpl"
    assert_contains "HTML has pass state"      "达标"   "$tpl"
    assert_contains "HTML has fail state"      "未达标" "$tpl"

    # 七节结构必须与 Markdown 模板一一对应——两份模板讲的是同一份报告，
    # 少一节就意味着 HTML 视图悄悄丢了信息。
    for sec in "结论" "实测证据" "E2E 覆盖矩阵" "配置健康度" "对账" "趋势" "人工确认"; do
        assert_contains "HTML section: ${sec}" "$sec" "$tpl"
    done

    # 结论表逐行对应：Markdown 结论表的每一项，HTML 结论表里都要有同名的一行。
    # 迁移安全一行曾经只加进了 Markdown，HTML 视图照模板填就没处写这一项（Java + MySQL 真机跑质量闸门时发现）。
    qmd="references/templates/quality-report-template.md"
    while IFS= read -r item; do
        [[ -n "$item" ]] || continue
        assert_contains "HTML conclusion row: ${item}" "<td>${item}</td>" "$tpl"
    done <<< "$(awk '/^## 1\. 结论/{on=1; next} /^## /{on=0} on && /^\| / && !/^\| 项 / && !/^\|---/' "$qmd" \
        | awk -F'|' '{gsub(/^[ \t]+|[ \t]+$/, "", $2); print $2}')"
    assert_contains "HTML has PRD perf ↔ budget reconcile (md §5.1)" "PRD 性能需求 ↔ 性能预算" "$tpl"

    # 签字栏是行动项，不能只在 Markdown 里有
    assert_contains "HTML has sign-off field"  "签字" "$tpl"
fi

# 分发完整性：随插件走的文件必须**真的进 git**。
# 本条是被真事咬出来的——`.gitignore` 里一条 `*.html` 把新增的报告模板吞了，
# 本地测试全绿（文件就在磁盘上），可它从没进过仓库：别人 clone 拿不到，
# 用户装的插件里也没有。本地绿 ≠ 分发对，这里把两者钉在一起。
if [[ -d .git ]] && command -v git >/dev/null 2>&1; then
    ignored_ship="$(git ls-files --others --ignored --exclude-standard \
        -- references/ skills/ bin/ .claude-plugin/ 2>/dev/null || true)"
    if [[ -z "$ignored_ship" ]]; then
        echo "  ✓ no shipped file is swallowed by .gitignore"
        pass=$((pass + 1))
    else
        echo "  ✗ these shipped files are gitignored — add a '!' exception:"
        printf '      %s\n' "$ignored_ship"
        fail=$((fail + 1))
    fi

    # 每个已发布的 tag 都必须在 CHANGELOG 里有对应标题。
    # 也是被真事咬出来的——一次编辑把 `## [1.6.0]` 连同上下文一起替换掉了，
    # 那一版的条目就整段并进了未发布段。这错**看起来毫无异样**：文件还在、
    # 内容一字没少、测试全绿；直到 `release.yml` 按标题切段抽发布说明时，
    # 才会把上个版本的内容当成本次的发出去。标题是切段的锚，锚丢了没人报错。
    # 必须锚到**行首**：正文里提到 `## [1.6.0]` 的散句（比如本次这条记录本身）
    # 会让不锚定的匹配命中，守卫当场失效——首版就是这么被自己骗过去的。
    missing_tags=""
    while IFS= read -r t; do
        [[ -n "$t" ]] || continue
        ver="${t#v}"
        grep -qE "^## \[${ver//./\\.}\]" CHANGELOG.md || missing_tags="${missing_tags}${t} "
    done < <(git tag -l 'v[0-9]*' 2>/dev/null)
    if [[ -z "$missing_tags" ]]; then
        echo "  ✓ every released tag has a CHANGELOG section"
        pass=$((pass + 1))
    else
        echo "  ✗ these tags have no '## [x.y.z]' section in CHANGELOG.md: $missing_tags"
        fail=$((fail + 1))
    fi
fi


# ─── 质量闸门的跨文件契约：ship 读的字段，quality 必须还在写 ───
# pdlc-ship 的过期判定依赖报告头部的 `仓库版本: <commit SHA>`——那是 pdlc-quality
# 落盘时写进去的。这是一处**跨文件的隐式依赖**：模板里删掉这个字段，闸门不会报错，
# 只会静默退化成「查不了新鲜度」。同理，硬闸挡的那四个路径若从 skill 正文里漏掉一个，
# 对应那类改动就会悄悄降级成「建议重跑」。两头都用断言钉住。
ship_gate="$(cat skills/pdlc-ship/SKILL.md)"
assert_contains "quality report template carries 仓库版本 field" \
  "仓库版本" "$(cat references/templates/quality-report-template.md)"
assert_contains "pdlc-quality self-check requires commit SHA in report" \
  "commit SHA" "$(cat skills/pdlc-quality/SKILL.md)"
assert_contains "pdlc-ship gate reads 仓库版本 from the report" "仓库版本" "$ship_gate"
for _p in "docs/01_requirements/prd/" \
          "docs/00_standards/quality-targets.yml" \
          "docs/00_standards/e2e-flow-map.yml" \
          "docs/00_standards/test-commands.yml"; do
    assert_contains "pdlc-ship hard-gate lists $_p" "$_p" "$ship_gate"
done

# ─── 发布链路与 _done 契约 ───
# `_done` 的含义是「已发布」：只有 /pdlc-ship（ship_done）与 /pdlc-deploy（deploy_done）写它。
# 此前读侧按 `_done` 判终态，写侧却没有任何命令被要求写 `_done`（review 还被指示「推进到
# review_done」）——ship 于是把评审通过、正等着发布的功能当成「未完成」，发布说明也会漏掉它们。
echo ""
echo "Test: 发布链路与 _done 契约"
# 下面单引号里的反引号是要匹配的字面文本，不是命令替换
# shellcheck disable=SC2016
{
# 源头形态的正文：折叠内联区块，只看 skill 自己写的话
src_body() {
    python3 - "$1" <<'PYB'
import sys
sys.path.insert(0, "adapters")
from sync_skills import collapse
print(collapse(open(sys.argv[1], encoding="utf-8").read()))
PYB
}
assert_contains "state-update: _done 只由发布写入" \
  '只由 `/pdlc-ship`（写 `ship_done`）与 `/pdlc-deploy`（写 `deploy_done`）写入' \
  "$(cat references/templates/prompts/state-update.md)"
ship_src="$(src_body skills/pdlc-ship/SKILL.md)"
assert_contains "ship 按「评审通过」判可发布" '**可发布**：`next_step` 为 `pdlc-ship`' "$ship_src"
refute_contains "ship 前置检查不再按 _done 判未完成" '不在 `[*_done]`' "$ship_src"
refute_contains "ship 发布说明不再只收 _done 的功能" '在 `[*_done]` 的功能' "$ship_src"
assert_contains "ship 发布后把纳入的功能写成 ship_done" '`current_stage: ship_done`' "$ship_src"
assert_contains "ship 对旧版 _done 写法请人确认" '旧版终态写法' "$ship_src"

# ship 在发布分支上提交 release 并立刻打 tag。分支若以 squash / rebase 合进主干，主干上是一个
# 新提交，tag 指向的提交永远不在主干——发布说明、`git describe`、按 tag 触发的 CI 都对不上。
# 合并方式各项目不同，所以要先判断再决定当场打还是合并后补打，且补打要有入口。
assert_contains "ship 先判断合并方式再决定何时打 tag" "合并方式" "$ship_src"
assert_contains "ship 点名 squash 合并会让 tag 落在主干之外" "squash" "$ship_src"
assert_contains "ship 提供合并后补打 tag 的入口" "/pdlc-ship --tag-after-merge" "$ship_src"
assert_contains "ship 的 argument-hint 列出 --tag-after-merge" \
  "tag-after-merge" "$(sed -n '/^argument-hint:/p' skills/pdlc-ship/SKILL.md)"
assert_contains "ship 补打前核对提交在主干上" "merge-base --is-ancestor" "$ship_src"
refute_contains "ship 自检不再无条件要求当场有 tag" \
  'tag 已创建（`git tag -l v<new-version>` 返回非空）' "$ship_src"
# 很多团队用自己的流程发版，不跑 /pdlc-ship：功能一直停在待发布，下次 /pdlc-ship 还会再收一遍。
# --record 只登记已发布；只认待发布的功能这一条由 pdlc-advance.sh 把关（tests/advance-check.sh）
assert_contains "ship 的 argument-hint 列出 --record" \
  "record <版本号>" "$(sed -n '/^argument-hint:/p' skills/pdlc-ship/SKILL.md)"
assert_contains "ship 提供登记外部发布的入口" "/pdlc-ship --record <版本号> [功能ID…]" "$ship_src"
assert_contains "ship --record 只写 ship_done、不再提示部署" \
  'pdlc-advance.sh <功能ID> --stage ship --next null --done --decision "外部发布=' "$ship_src"
assert_contains "ship --record 不给功能ID时请人勾选，autonomous 也不替人勾" '`--autonomous` 也不替人勾' "$ship_src"
assert_contains "ship --record 不让模型手改状态绕过脚本" '不要手改状态文件绕过去' "$ship_src"
assert_contains "status 对待发布的功能提示 --record" '/pdlc-ship --record <版本号>' "$(src_body skills/pdlc-status/SKILL.md)"
assert_contains "help 场景表路由到 --record" '`/pdlc-ship --record <版本号> [功能ID…]`' "$(cat references/templates/prompts/scenario-map.md)"
assert_contains "ship 默认不生成 CI 配置" '默认不生成、不修改任何 CI 配置' "$ship_src"
assert_contains "ship 生成 CI 时默认只用手动 + tag 触发" 'workflow_dispatch' "$ship_src"
refute_contains "ship 不再默认 push / PR 触发" 'push 到 main / tag v* / PR' "$ship_src"
assert_eq "fix 的下一跳是 pdlc-review" "next_step: pdlc-review" "$(grep -m1 '^next_step:' skills/pdlc-fix/SKILL.md)"
rev_src="$(src_body skills/pdlc-review/SKILL.md)"
refute_contains "review 不再指示把 review_done 写进状态机" '推进到 `review_done`' "$rev_src"
refute_contains "review 守卫不限定 backend/ frontend/" '在 `backend/` 和 `frontend/` 下搜索' "$rev_src"
assert_contains "review 可按项目类型把检查项标为不适用" '[—] 不适用' "$rev_src"
assert_contains "review 接受缺陷 ID（fix 的下一跳）" 'docs/04_testing/defects/' "$rev_src"
dep_src="$(src_body skills/pdlc-deploy/SKILL.md)"
assert_contains "deploy 接受版本号（ship 的交接）并从 CHANGELOG 取功能 ID" '`## [<版本>]`' "$dep_src"
assert_contains "deploy 支持覆盖多个功能的发布级文档" 'v<版本>-deploy.md' "$dep_src"
assert_contains "deploy 只把已发布的功能推进到 deploy_done" '已是 `ship_done` 的功能' "$dep_src"
refute_contains "state-read 不再说终态由编排器写" '编排器写入的是' "$(cat references/templates/prompts/state-read.md)"
refute_contains "loop-next 不再说终态由编排器写" '由编排器写入' "$(src_body skills/pdlc-loop-next/SKILL.md)"
# 除 ship / deploy 外，没有 skill 被指示把某个 `*_done` 写进状态机
done_leak="$(python3 - <<'PYL'
import glob, re, sys
sys.path.insert(0, "adapters")
from sync_skills import collapse
hits = []
for f in sorted(glob.glob("skills/*/SKILL.md")):
    if "/pdlc-ship/" in f or "/pdlc-deploy/" in f:
        continue
    body = collapse(open(f, encoding="utf-8").read())
    body = re.sub(r"^---\n.*?\n---\n", "", body, flags=re.S)
    if re.search(r"(写|推进到)[^。\n]{0,12}`[a-z]+_done`", body):
        hits.append(f.split("/")[1])
print(" ".join(hits))
PYL
)" || done_leak="检查程序出错（python 退出码非 0），结论不可用"
assert_eq "只有 ship / deploy 被指示写 _done" "" "$done_leak"

}

# ─── 多功能循环驱动 ───
# 驱动本身的行为在 tests/loop-driver-check.sh 里测；这里只看它随插件分发、并被 skill 指到
echo ""
echo "Test: 多功能循环驱动随插件分发"
assert_exists "bin/pdlc-loop.sh exists" "bin/pdlc-loop.sh"
if [[ -x "bin/pdlc-loop.sh" ]]; then
    echo "  ✓ pdlc-loop.sh is executable"; pass=$((pass + 1))
else
    echo "  ✗ pdlc-loop.sh missing +x bit"; fail=$((fail + 1))
fi
# shellcheck disable=SC2016  # 反引号是要匹配的字面文本
{
assert_contains "loop-run 把多功能 / 并行指到驱动" '`scripts/pdlc-loop.sh`' "$(cat skills/pdlc-loop-run/SKILL.md)"
assert_contains "loop-run 写明并行参数" '并行参数 `--parallel N`' "$(cat skills/pdlc-loop-run/SKILL.md)"
assert_contains "status 读循环运行记录" '`scripts/pdlc-loop.sh`' "$(cat skills/pdlc-status/SKILL.md)"
assert_contains "status 用 --status 取循环进度" 'pdlc-loop.sh --status' "$(cat skills/pdlc-status/SKILL.md)"
}
assert_exists "pdlc-status 自带驱动副本" "skills/pdlc-status/scripts/pdlc-loop.sh"
# 各分支进度：同样随 pdlc-status 分发；读不了的分支不能当成没进度
assert_exists "pdlc-status 自带分支汇总脚本" "skills/pdlc-status/scripts/pdlc-branches.sh"
# shellcheck disable=SC2016  # 反引号是要匹配的字面文本
assert_contains "status 引用分支汇总脚本" '`scripts/pdlc-branches.sh`' "$(cat skills/pdlc-status/SKILL.md)"
assert_contains "status 写明分支读不了不当成没有进度" '**不得当成没有进度**' "$(cat skills/pdlc-status/SKILL.md)"
assert_exists "pdlc-loop-run 自带驱动副本" "skills/pdlc-loop-run/scripts/pdlc-loop.sh"
assert_contains "Codex 驱动委托给同一个驱动" 'bin/pdlc-loop.sh' "$(cat adapters/codex-loop-run.sh)"

echo ""
echo "Test: 契约断点与失效引用"
# 任务看板不是主链路阶段：pdlc-task 一写状态机，就把 review 完、等发布的功能改成
# current_stage=task / next_step=null，功能从 ship 的可发布清单里消失、循环判 blocked
task_src="$(src_body skills/pdlc-task/SKILL.md)"
# shellcheck disable=SC2016  # 反引号是要匹配的字面文本
{
refute_contains "task 不写状态机" '@include templates/prompts/state-update.md' "$task_src"
assert_contains "task 写明不写状态机的理由" '不写状态机' "$task_src"
refute_contains "task 不再声称 status 会自动附任务进度" '运行 `pdlc-status` 时，若 `docs/06_tasks/` 目录存在，自动' "$task_src"
refute_contains "阶段短名表不再登记 task" '| `task` | `pdlc-task` |' "$(cat references/templates/prompts/state-read.md)"
assert_contains "implement 只完结自己做了的任务" '类型为 `feat` / `test`' "$(src_body skills/pdlc-implement/SKILL.md)"

# tdd 收尾必须是红灯：正文里「实现代码使测试通过」会让下游 implement 看到全绿而整段跳过
tdd_src="$(src_body skills/pdlc-tdd/SKILL.md)"
refute_contains "tdd 不写实现代码" '编写最少量的代码使测试通过' "$tdd_src"
assert_contains "tdd 红灯：命令跑不了不算红" '`127`' "$tdd_src"
assert_contains "tdd 红灯：意外全绿要阻塞" '意外全绿' "$tdd_src"

# 守卫拦截在 --autonomous 下要写 blocked，否则驱动只看到 current_stage 没动，误报「卡住」
assert_contains "守卫拦截写 blocked_reason" '守卫拦截' "$(cat references/templates/prompts/noninteractive.md)"

assert_contains "loop-next：fix 的下一跳是 review" '`pdlc-fix` 写 `pdlc-review`' "$(src_body skills/pdlc-loop-next/SKILL.md)"
refute_contains "db-migrate 回滚脚本不用 Flyway 的 R 前缀" 'R<版本号>' "$(src_body skills/pdlc-db-migrate/SKILL.md)"
refute_contains "db-migrate 模板也不用 R 前缀" 'R<版本号>' "$(cat references/templates/db-migrate-template.md)"
refute_contains "bootstrap 不承诺 git checkout 能回滚新文件" '`git checkout .` 可一键回滚' "$(src_body skills/pdlc-bootstrap/SKILL.md)"
refute_contains "fix 的 CHANGELOG 条目带缺陷 ID" '（<触发条件>）' "$(src_body skills/pdlc-fix/SKILL.md)"
}
# 所有写 CHANGELOG 的阶段用同一格式，ship 才能按 ID 去重（否则同一改动出现两条）
for sk in pdlc-feature pdlc-fix pdlc-implement pdlc-review pdlc-refactor; do
  assert_contains "${sk} 的 CHANGELOG 条目带 ID" '<简要描述>（<功能ID 或缺陷ID>）' "$(src_body "skills/${sk}/SKILL.md")"
done

# checks 交给脚本生成、状态机写完就体检：这两件确定性的事不再靠模型读正文自觉
# shellcheck disable=SC2016  # 反引号是要匹配的字面文本
{
assert_contains "check 规则指向 pdlc-checks.sh" '`scripts/pdlc-checks.sh`' "$(cat references/templates/prompts/check-commands.md)"
assert_contains "tdd 用 --red 验红灯" 'scripts/pdlc-checks.sh --red' "$(src_body skills/pdlc-tdd/SKILL.md)"
assert_contains "implement 用推进脚本写状态与 checks" 'scripts/pdlc-advance.sh <功能ID> --stage impl --next pdlc-review' "$(src_body skills/pdlc-implement/SKILL.md)"
assert_contains "review 用推进脚本写状态与 checks" 'pdlc-advance.sh <功能ID> --stage review --next pdlc-ship' "$(src_body skills/pdlc-review/SKILL.md)"
assert_contains "状态机写完要体检" '`scripts/pdlc-state-lint.sh`' "$(cat references/templates/prompts/state-update.md)"
assert_contains "状态机用推进脚本写，不手写 JSON" '用脚本推进，不要手写状态 JSON' "$(cat references/templates/prompts/state-update.md)"
assert_contains "推进脚本随 skill 同步" '`scripts/pdlc-advance.sh`' "$(cat references/templates/prompts/state-update.md)"
if [ -f hooks/hooks.json ]; then echo "  ✓ 插件带 hooks/hooks.json（默认关闭的护栏）"; pass=$((pass + 1))
else echo "  ✗ 缺 hooks/hooks.json"; fail=$((fail + 1)); fi
assert_contains "loop-run：ok 与 checks 矛盾即停" '`ok=true` 但 `checks` 里有 `false`' "$(src_body skills/pdlc-loop-run/SKILL.md)"
}
for sk in pdlc-tdd pdlc-implement pdlc-review pdlc-quality; do
  assert_exists "${sk} 自带 pdlc-checks.sh" "skills/${sk}/scripts/pdlc-checks.sh"
done

# 第三档：补强薄弱能力
# shellcheck disable=SC2016  # 反引号是要匹配的字面文本
{
sec_src="$(src_body skills/pdlc-security/SKILL.md)"
assert_contains "security 跑真实依赖扫描" 'pip-audit' "$sec_src"
assert_contains "security 跑密钥扫描" 'gitleaks' "$sec_src"
assert_contains "security 工具缺失不写无漏洞" '未扫描（工具缺失）' "$sec_src"
assert_contains "security 记录退出码" '退出码' "$sec_src"
perf_src="$(src_body skills/pdlc-perf/SKILL.md)"
assert_contains "perf 先测基线" '基线' "$perf_src"
assert_contains "perf 报告有前后数字" '| 优化前 | 优化后 |' "$perf_src"
assert_contains "perf 测不了就不改代码" '未测量' "$perf_src"
refute_contains "perf 报告文件名只有一种写法" 'perf-report.md' "$perf_src"
assert_exists "布局探测片段" "references/templates/prompts/layout-detect.md"
assert_exists "按 ID 找上游产物片段" "references/templates/prompts/artifact-lookup.md"
e2e_src="$(src_body skills/pdlc-e2e/SKILL.md)"
assert_contains "e2e 用脚本写 e2e_pass" 'scripts/pdlc-checks.sh --only e2e' "$e2e_src"
assert_contains "e2e 对齐核心流映射" 'e2e-flow-map.yml' "$e2e_src"
assert_contains "e2e 有前置守卫" 'PDLC 守卫' "$e2e_src"
refute_contains "e2e 不写死 spec.ts 路径" 'e2e/**/*.spec.ts' "$(cat skills/pdlc-e2e/SKILL.md)"
refute_contains "评审通过等发布只认 review 阶段" '（或 `e2e` 等）' "$(cat references/templates/prompts/state-update.md)"
rev_src3="$(src_body skills/pdlc-review/SKILL.md)"
assert_contains "review 的 checks 含 e2e" '跑 unit、coverage、lint、e2e' "$rev_src3"
assert_contains "review 阻塞判定两种模式一致" '交互与 `--autonomous` 一致' "$rev_src3"
assert_contains "review 文档评审不写状态机" '文档评审不写状态机' "$rev_src3"
assert_contains "tdd 守卫：PRD 或设计任一即可" 'PRD 或设计文档任一' "$(src_body skills/pdlc-tdd/SKILL.md)"
feat_src="$(src_body skills/pdlc-feature/SKILL.md)"
assert_contains "feature 可按功能ID续跑" '按已有功能ID续跑' "$feat_src"
assert_contains "feature 逐阶段写状态机" '每个阶段收尾各写一次' "$(cat skills/pdlc-feature/SKILL.md)"
assert_contains "db-migrate 先探测已有迁移工具" 'Alembic' "$(src_body skills/pdlc-db-migrate/SKILL.md)"
}
for sk in pdlc-add-service pdlc-add-app pdlc-bootstrap pdlc-arch pdlc-db-migrate; do
  assert_contains "${sk} 先探测布局" '@include templates/prompts/layout-detect.md' "$(src_body "skills/${sk}/SKILL.md")"
done
for sk in pdlc-design pdlc-tdd pdlc-deploy pdlc-e2e; do
  assert_contains "${sk} 按 ID 找上游产物" '@include templates/prompts/artifact-lookup.md' "$(src_body "skills/${sk}/SKILL.md")"
done

# 第四档：description 是常驻上下文里唯一的路由依据，「性能优化」这种四个字的名词短语等于没写
short_desc="$(for f in skills/*/SKILL.md; do
  d="$(awk '/^description:/{sub(/^description: */,""); print; exit}' "$f")"
  n="$(printf '%s' "$d" | python3 -c 'import sys; print(len(sys.stdin.read()))')"
  if [ "$n" -lt 15 ]; then echo "$(basename "$(dirname "$f")")（${n} 字）"; fi
done)"
assert_eq "description 至少写清做什么（≥15 字）" "" "$short_desc"
# 下一步映射只在驱动里实现一份，两个 skill 都调它
# shellcheck disable=SC2016  # 反引号是要匹配的字面文本
{
assert_contains "loop-next 调驱动的 --next" 'scripts/pdlc-loop.sh --next' "$(src_body skills/pdlc-loop-next/SKILL.md)"
assert_contains "loop-run 调驱动的 --next" 'scripts/pdlc-loop.sh --next' "$(src_body skills/pdlc-loop-run/SKILL.md)"
refute_contains "loop-run 不再让模型读 frontmatter 选模型" 'frontmatter 的 `recommended_model`' "$(src_body skills/pdlc-loop-run/SKILL.md)"
refute_contains "ship 不内联对它无效的非交互片段" '@include templates/prompts/noninteractive.md' "$(src_body skills/pdlc-ship/SKILL.md)"
}

# 测试自己缺依赖时不能以 0 退出：本地门禁按退出码判，「什么都没测」会被当成「全部通过」
skip_ok="$(for f in tests/*.sh; do
  awk -v f="$f" '/echo .*(未安装|not installed)/ {w=NR} w && NR<=w+2 && /^[ \t]*exit 0/ {print f ":" NR; w=0}' "$f"
done)"
assert_eq "测试脚本缺依赖时不以 0 退出" "" "$skip_ok"

# 同一片段在一个 skill 里只内联一次——重复内联只增加篇幅，模型读到的规则不会因此更强
dup_inc="$(for f in skills/*/SKILL.md; do
  grep -oE '<!-- @include templates/prompts/[a-z-]+\.md' "$f" | sort | uniq -d | sed "s|^|$(basename "$(dirname "$f")"): |"
done)"
assert_eq "片段在每个 skill 里至多内联一次" "" "$dup_inc"

# 全仓扫描：引用不存在的命令 / 工具 / 目录
scan_stale() {
python3 - <<'PYC'
import os, re, sys
sys.path.insert(0, "adapters")
from sync_skills import collapse
names = set(os.listdir("skills"))
bad = []
for n in sorted(names):
    raw = open(f"skills/{n}/SKILL.md", encoding="utf-8").read()
    fm, body = raw.split("\n---\n", 1)
    body = collapse(body)
    for m in sorted(set(re.findall(r"`/([a-z][a-z0-9-]*)", body))):
        if m not in names:
            bad.append(f"{n}: 引用了不存在的命令 /{m}")
    for m in re.findall(r"make (init|new-service|new-app|status)\b", body):
        bad.append(f"{n}: 依赖不存在的 make {m}")
    if "user-stories/" in body:
        bad.append(f"{n}: 读不存在的 docs/01_requirements/user-stories/")
    if "coding-standards.md" in body:
        bad.append(f"{n}: 规范目录是 docs/00_standards/coding/，不是 coding-standards.md")
    # 正文写的落盘位置必须落在 frontmatter 的 produces 里，否则下游按契约路径找不到
    sec = fm.split("produces:")[1].split("\nrequires:")[0] if "produces:" in fm else ""
    prods = [re.split(r"[<*{]", p.strip().strip('"'))[0] for p in re.findall(r"^\s+-\s+(.+)$", sec, re.M)]
    if not prods:
        continue
    for line in body.splitlines():
        if not ("必须创建文件" in line or "创建后验证" in line or "输出到" in line or line.startswith("📦 产出")):
            continue
        for path in re.findall(r"`?(docs/[^`\s，。）]+)", line):
            path = re.split(r"[<*{]", path)[0]
            if not any(p.startswith(path) or path.startswith(p) for p in prods):
                bad.append(f"{n}: 正文写到 {path}，frontmatter produces 是 {prods}")
print("\n".join(sorted(set(bad))))
PYC
}
stale="$(scan_stale)" || stale="检查程序出错（python 退出码非 0），结论不可用"
assert_eq "skill 正文无失效引用、落盘路径与 produces 一致" "" "$stale"

# 需求澄清：一句话需求以前直接「自动推断」，缺的东西被模型悄悄猜掉。文字描述太单薄时，
# 交互模式问一轮；--autonomous 不问，但靠默认补上的项必须摆进 PRD「待确认问题」，不能藏起来。
# shellcheck disable=SC2016  # 反引号是要匹配的字面文本
{
clar="$(cat references/templates/prompts/clarify.md)"
assert_contains "澄清片段：缺 3 项及以上才算太单薄" '缺 3 项及以上' "$clar"
assert_contains "澄清片段：一次最多问 3 个" '一次最多 3 个' "$clar"
assert_contains "澄清片段：只问一轮" '只问这一轮' "$clar"
assert_contains "澄清片段：autonomous 下把默认列进待确认问题" '「待确认问题」一节逐条列出' "$clar"
assert_contains "澄清片段：autonomous 下默认记入 auto_decisions" '"point": "需求澄清：<项>"' "$clar"
assert_contains "澄清片段：连要做什么都没有时 block 不猜" '<<<PDLC blocked reason="需求描述没有说要做什么">>>' "$clar"
assert_contains "澄清片段：文件 / 已有 PRD 输入跳过" '输入是文件、已有 PRD 或功能ID 时跳过本节' "$clar"
assert_contains "PRD 模板有待确认问题一节" '## 8. 待确认问题' "$(cat references/templates/prd-template.md)"
for s in pdlc-prd pdlc-feature; do
  assert_contains "$s 内联需求澄清片段" '<!-- @include templates/prompts/clarify.md' "$(cat "skills/$s/SKILL.md")"
  assert_contains "$s 的 argument-hint 列出 --autonomous" '[--autonomous]' "$(sed -n '/^argument-hint:/p' "skills/$s/SKILL.md")"
done
assert_contains "prd 自检清单查澄清留痕" '需求澄清：文字输入时已对照澄清清单' "$(src_body skills/pdlc-prd/SKILL.md)"
refute_contains "feature 不再声称全程不询问用户" '直到产出可上线状态，中途不暂停、不询问用户' "$(src_body skills/pdlc-feature/SKILL.md)"
}

# /pdlc-feature --lite：小功能只砍文档开销（任务拆解、PRD 评审、技术设计），不砍核心约束；
# PRD 之后 next_step 直接是 pdlc-tdd，循环驱动才接得上（--next 的映射见 loop-driver-check）。
# shellcheck disable=SC2016  # 反引号是要匹配的字面文本
{
fea_src="$(src_body skills/pdlc-feature/SKILL.md)"
assert_contains "feature 的 argument-hint 列出 --lite" '[--lite]' "$(sed -n '/^argument-hint:/p' skills/pdlc-feature/SKILL.md)"
assert_contains "feature 有轻量模式一节" '## 轻量模式（`--lite`）' "$fea_src"
assert_contains "轻量模式 PRD 之后下一跳是 pdlc-tdd" '`--stage requirements --next pdlc-tdd`（完整模式是 `pdlc-design`）' "$fea_src"
assert_contains "轻量模式照常先红灯、checks 按退出码" '**照常**：先有红灯测试才写实现' "$fea_src"
assert_contains "轻量模式只写四处 docs/" '不创建其它 `docs/` 子目录' "$fea_src"
assert_contains "按功能ID续跑认得轻量模式" '但 `next_step` 是 `pdlc-tdd`（轻量模式）→ 阶段三' "$fea_src"
assert_contains "轻量模式评审跳过设计一致性" '轻量模式没有设计文档，跳过本条' "$fea_src"
assert_contains "轻量模式遇到接口 / 表结构改动建议补设计" '建议补一份 `/pdlc-design <功能ID>`' "$fea_src"
}

# SQL 注入按语言搜拼接点：评审与安全审计都内联这一段，「用了 ORM」不再等于没有注入；
# 应用 SQL 日志（pdlc-sqllog.sh）找 N+1：perf 与评审都带着脚本
# shellcheck disable=SC2016  # 反引号和 ${ 是要匹配的字面文本
{
for s in pdlc-review pdlc-security; do
  b="$(cat "skills/$s/SKILL.md")"
  assert_contains "$s 内联 SQL 注入搜法" '<!-- @include templates/prompts/sql-injection.md' "$b"
  assert_contains "$s 带 MyBatis XML 的搜法" "grep -rn --include='*.xml'" "$b"
  assert_contains "$s 要求标识符拼接写出白名单位置" '报告里写出白名单在哪（`文件:行`）' "$b"
done
for s in pdlc-perf pdlc-review; do
  assert_contains "$s 引用 pdlc-sqllog.sh" '`scripts/pdlc-sqllog.sh`' "$(src_body "skills/$s/SKILL.md")"
  if [ -x "skills/$s/scripts/pdlc-sqllog.sh" ]; then pass=$((pass + 1)); echo "  ✓ $s 带着可执行的 pdlc-sqllog.sh"
  else fail=$((fail + 1)); echo "  ✗ $s 缺 scripts/pdlc-sqllog.sh"; fi
done
}

# 接口兼容 + 调用可靠性：评审用到才读这两份清单；清单里的搜法逐条在样本上真跑，保证每条都找得到该找的写法
# shellcheck disable=SC2016  # 反引号和 $ 是要匹配的字面文本
{
echo "Test: 接口兼容与调用可靠性"
b="$(cat skills/pdlc-review/SKILL.md)"
# 三份长清单用到才读：正文写明什么时候必须读，文件随 skill 带着
for r in api-compat call-reliability submit-and-upload doc-review; do
  assert_contains "评审正文指向 ${r}" "\`references/${r}.md\`" "$b"
  assert_exists "评审带着 ${r}" "skills/pdlc-review/references/${r}.md"
done
assert_contains "评审：用到就必须先读再判" '用到就必须先读再判' "$b"
assert_contains "评审：没读清单不能写通过" '没读过对应清单，不能在报告里写「通过」' "$b"
b="$(cat skills/pdlc-review/references/api-compat.md skills/pdlc-review/references/call-reliability.md)"
assert_contains "找不到基线不算通过" '**不能写成兼容**' "$b"
assert_contains "权限、校验等行为变化不自动改回" '**不自动改回**，列进需人工处理' "$b"
assert_contains "外部调用挪出事务交给人" '**需人工处理**：把事务里的外部调用挪出去' "$b"
assert_contains "MySQL 与 PostgreSQL 超时单位不同" 'MySQL 是毫秒，PostgreSQL 是秒' "$b"
assert_contains "先查再插不算幂等" '先查有没有再插入（两个请求会同时查到没有）' "$b"
assert_contains "feature 的评审阶段也查这几项" '**接口兼容与调用可靠性**' "$(cat skills/pdlc-feature/SKILL.md)"
rel="$(mktemp -d)"
cat > "$rel/A.java" <<'SAMPLE'
RestTemplate a = new RestTemplate();
WebClient b = WebClient.create(url);
HttpClient c = HttpClient.newHttpClient();
CloseableHttpClient d = HttpClients.createDefault();
@FeignClient(name = "pay")
@DubboReference(timeout = 500)
@Retryable(maxAttempts = 3)
@PostMapping("/orders")
@KafkaListener(topics = "paid")
@Scheduled(cron = "0 * * * * *")
@Transactional
RestTemplate e = restTemplateBuilder.build();
WebClient f = webClientBuilder.baseUrl(url).build();
CloseableHttpClient h = HttpClientBuilder.create().build();
HttpURLConnection i = (HttpURLConnection) u.openConnection();
ManagedChannel j = ManagedChannelBuilder.forAddress(host, 1).build();
@PutMapping("/orders/{id}")
@RequestMapping(value = "/orders", method = RequestMethod.POST)
@org.springframework.web.bind.annotation.PostMapping("/x")
class L implements RocketMQListener<Paid> {
consumer.registerMessageListener(handler);
@GlobalTransactional
TransactionStatus k = tm.getTransaction(def);
conn.setAutoCommit(false);
SAMPLE
printf '%s\n' 'url: jdbc:mysql://db/app' 'url: ${DB_URL}' 'url: jdbc:p6spy:mysql://db/app' > "$rel/application.yml"
printf '%s\n' 'r = requests.post(url)' 'c = httpx.Client()' '@app.post("/orders")' '@shared_task' 'with transaction.atomic():' '@retry(stop=3)' 's = requests.session()' 'from requests import post' 'async with ClientSession() as s:' 'c = boto3.client("s3")' '@app.route("/orders", methods=["POST"])' '@api_view(["POST"])' '    def post(self, request):' '    def create(self, request):' '@celery_app.task' 'for msg in consumer:' 'with atomic():' '@atomic' 'session.commit()' > "$rel/a.py"
printf '%s\n' 'resp, err := http.Get(url)' 'c := &http.Client{}' 'r.POST("/orders", create)' 'tx, err := db.BeginTx(ctx, nil)' 'db.Transaction(func(tx *gorm.DB) error {' 'resp, err := client.Do(req)' 'c := new(http.Client)' 'conn, err := grpc.NewClient(addr)' 'r.DELETE("/orders/:id", del)' 'r.Post("/orders", create)' 'mux.HandleFunc("POST /orders", create)' 'm, err := reader.ReadMessage(ctx)' 'c.AddFunc("@daily", run)' 'tx := db.MustBegin()' > "$rel/a.go"
printf '%s\n' 'let c = reqwest::Client::new();' 'let mut tx = pool.begin().await?;' 'let c = Client::default();' 'let r = Router::new().route("/o", post(create));' '#[post("/o")]' '.route(web::post().to(create))' > "$rel/a.rs"
printf '%s\n' 'fetch(url)' 'const r = await fetch(url)' 'axios.post(url, body)' 'await prisma.$transaction(async (tx) => {' "router.post('/orders', create)" 'window.fetch(url)' 'https.get(url, cb)' "app.put('/orders/:id', update)" "@Post('orders')" "@Cron('0 * * * *')" "cron.schedule('* * * * *', run)" 'await channel.consume(q, handle)' 'await consumer.run({ eachMessage: handle })' 'await runner.startTransaction()' "await client.query('BEGIN')" > "$rel/a.ts"
printf '%s\n' 'this.prefetch(url)' > "$rel/none.ts"
printf '%s\n' 'fetch(jsx)' > "$rel/b.jsx"
hits="$rel.hits"; : > "$hits"; n=0; silent=""
while IFS= read -r cmd; do
  n=$((n + 1))
  # 清单里写给人看的占位符换成样本目录，其余原样执行
  out="$(cd "$rel" && eval "${cmd//<目录>/.}" 2>&1)" || true
  [ -n "$out" ] || silent="$silent|$cmd"
  printf '%s\n' "$out" >> "$hits"
done < <(grep '^grep ' references/templates/prompts/call-reliability.md)
assert_eq "清单里有 13 条搜法" "13" "$n"
assert_eq "每条搜法都有命中" "" "$silent"
missed=""
for f in A.java application.yml a.py a.go a.rs a.ts b.jsx; do
  while IFS= read -r line; do
    grep -qF -- "$line" "$hits" || missed="$missed|$line"
  done < "$rel/$f"
done
assert_eq "样本里每一行都被某条搜法找到" "" "$missed"
assert_eq "prefetch( 不当成 fetch(" "" "$(grep -F 'none.ts' "$hits" || true)"
rm -rf "$rel" "$hits"
}

# 真实项目用下来补的几条约定：需求太大先建议分批、并行子代理各用各的临时目录、补设计先比对、评审先定范围、
# 提交与上传的检查清单
# shellcheck disable=SC2016  # 反引号和 $ 是要匹配的字面文本
{
echo "Test: 真实项目反馈补的约定"
for s in pdlc-prd pdlc-feature; do
  b="$(cat "skills/$s/SKILL.md")"
  assert_contains "$s 内联分批建议" '<!-- @include templates/prompts/split-prd.md' "$b"
  assert_contains "$s 分批有明确的数量线" '功能超过 8 个，或验收标准估计超过 20 条' "$b"
  assert_contains "$s 自主模式不擅自砍需求" '**不自己砍范围**' "$b"
done
for s in pdlc-feature pdlc-tdd pdlc-implement; do
  b="$(cat "skills/$s/SKILL.md")"
  assert_contains "$s 内联并行子代理约定" '<!-- @include templates/prompts/parallel-agents.md' "$b"
  assert_contains "$s 不对变量或上级目录执行删除" '不对变量、通配符或上级目录执行删除' "$b"
  assert_contains "$s 补设计前先比对" '先搜本功能已有的设计文档（含 `ui-ux/`）和已写的测试' "$b"
done
assert_contains "派给子代理的提示词里也写了临时目录" '临时文件放自己用 mktemp -d 建的目录' "$(cat skills/pdlc-feature/SKILL.md)"
b="$(cat skills/pdlc-review/SKILL.md)"
assert_contains "评审先定范围" '**先定评审范围**' "$b"
assert_contains "范围外的改动不修" '不属于本功能的改动不评、不修' "$b"
assert_contains "先跑检查再写报告" '**先跑检查，再写报告**' "$b"
assert_contains "评审的 --produced 只列评审报告" '`--produced` 只列评审报告' "$b"
assert_contains "feature 的评审阶段也先定范围" '**先定评审范围**' "$(cat skills/pdlc-feature/SKILL.md)"
assert_contains "feature 的评审阶段也查提交与上传" '**提交与上传**' "$(cat skills/pdlc-feature/SKILL.md)"
b="$(cat references/templates/prompts/state-update.md)"
assert_contains "只加强断言走新增文件" '只是想把断言改严' "$b"
assert_contains "推进后才改措辞不用重跑上一步" '不用重跑刚才那一步' "$b"
# 状态文件格式按需读：正文写明什么时候读，11 个命令都带着；常用的几条仍在正文
assert_contains "脚本跑不了时先读格式文件再手写" '缺 jq 才手写：**先读本 skill 目录下的 `references/state-format.md`**' "$b"
refute_contains "正文不再带整份状态文件格式" '"feature_name": "<kebab-case>"' "$b"
n=0; for f in skills/*/SKILL.md; do if grep -q '@include templates/prompts/state-update.md' "$f" && [ -f "${f%SKILL.md}references/state-format.md" ]; then n=$((n + 1)); fi; done
assert_eq "11 个写状态的命令都带着格式文件" 11 "$n"
sf="$(cat references/templates/prompts/state-format.md)"
for k in '## 手写回退' '`history[].stage` 写本命令的阶段短名' '时间戳必须带时刻' '推进一致' 'scripts/pdlc-state-lint.sh'; do assert_contains "格式文件保留：$k" "$k" "$sf"; done
for c in prd feature; do assert_contains "$c 有关系时才读关系说明" '先读本 skill 目录下的 `references/relations.md`' "$(cat skills/pdlc-$c/SKILL.md)"; done
# 任务清单写清实现分工
for c in task feature; do assert_contains "$c 的任务清单带实现分工" '| 任务ID | 模块 | 改哪些文件 | 对应验收标准 | 依赖任务 |' "$(cat skills/pdlc-$c/SKILL.md)"; done
assert_contains "task 重跑 plan 不丢原有状态" '保留原有任务的ID、状态和备注' "$(cat skills/pdlc-task/SKILL.md)"
assert_contains "feature 设计后校正实现分工" '照设计把「实现分工」校正一遍' "$(cat skills/pdlc-feature/SKILL.md)"
assert_contains "界面文字有位置" '<功能名>-copy.md' "$(cat skills/pdlc-ui-design/SKILL.md)"
b="$(cat skills/pdlc-review/references/submit-and-upload.md 2>/dev/null || true)"
assert_contains "没得到答复不等于失败" '没得到答复**不等于失败**' "$b"
assert_contains "提交中关弹窗" '提交中关闭弹窗' "$b"
assert_contains "解码后内存按像素算" '宽 × 高 × 4' "$b"
assert_contains "登录检查在读请求体之前" '先验登录和权限，再读请求体' "$b"
rel="$(mktemp -d)"
printf '%s\n' '@PostMapping("/a") R up(MultipartFile f)' 'BufferedImage i = ImageIO.read(in);' 'ZipInputStream z = new ZipInputStream(in);' 'Workbook w = new XSSFWorkbook(in);' > "$rel/A.java"
printf '%s\n' 'async def up(f: UploadFile):' 'f = request.FILES["f"]' 'im = Image.open(f)' 'z = zipfile.ZipFile(f)' 'f = request.files["f"]' > "$rel/a.py"
printf '%s\n' 'r.ParseMultipartForm(32 << 20)' 'f, h, err := r.FormFile("f")' 'fh, err := c.FormFile("f")' 'img, _, err := image.Decode(f)' 'b, err := io.ReadAll(r.Body)' 'zr, err := zip.NewReader(f, n)' > "$rel/a.go"
printf '%s\n' 'async fn up(mut m: Multipart) {' 'let i = image::load_from_memory(&b)?;' > "$rel/a.rs"
printf '%s\n' 'const up = multer({ dest })' 'await sharp(buf).resize(1)' 'const z = await JSZip.loadAsync(b)' > "$rel/a.ts"
printf '%s\n' '<form @submit.prevent="save">' '<el-dialog v-model="open">' '<Modal open={open} onCancel={close}>' '<form onSubmit={save}>' > "$rel/a.vue"
hits="$rel.hits"; : > "$hits"; silent=""; n=0
while IFS= read -r cmd; do
  n=$((n + 1))
  out="$(cd "$rel" && eval "${cmd//<目录>/.}" 2>&1)" || true
  [ -n "$out" ] || silent="$silent|$cmd"
  printf '%s\n' "$out" >> "$hits"
done < <(grep '^grep ' references/templates/prompts/submit-and-upload.md 2>/dev/null)
assert_eq "提交与上传清单有 2 条搜法" "2" "$n"
assert_eq "提交与上传：每条搜法都有命中" "" "$silent"
missed=""
for f in "$rel"/*; do
  while IFS= read -r line; do grep -qF -- "$line" "$hits" || missed="$missed|$line"; done < "$f"
done
assert_eq "提交与上传：样本里每一行都被找到" "" "$missed"
rm -rf "$rel" "$hits"
}

# Windows：.gitattributes 把 .sh 等文本文件固定为 LF。
# 没有它，用户机器上 core.autocrlf=true 会把 claude plugin install（git clone）检出的脚本变成 CRLF，
# bash 读到 \r 整体报语法错——被 macOS 上的开发者完全看不到。
echo "Test: Windows 行尾（.gitattributes）"
assert_exists ".gitattributes 存在" ".gitattributes"
if [[ -d .git || -f .git ]] && command -v git >/dev/null 2>&1; then
    for f in bin/pdlc-advance.sh bin/pdlc-guard.sh install.sh tests/install-smoke.sh hooks/hooks.json; do
        assert_contains "${f} 的 eol 属性固定为 lf" "eol: lf" "$(git check-attr eol -- "$f" 2>/dev/null)"
    done
    assert_contains "png 标为 binary（不做行尾转换）" "binary: set" "$(git check-attr binary -- docs/assets/social-preview.png 2>/dev/null)"
fi
crlf_sh="$(grep -l $'\r' bin/*.sh install.sh 2>/dev/null || true)"
assert_eq "bin/*.sh 与 install.sh 工作区里没有 CRLF" "" "$crlf_sh"

echo ""
echo "Final: $pass passed, $fail failed"
[[ "$fail" -eq 0 ]]
