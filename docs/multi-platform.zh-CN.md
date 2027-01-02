# 多平台安装与实测

**[English](./multi-platform.md)** · **中文** · [← 回到项目说明](../README.zh-CN.md)

Claude Code **集成最全**——39 个斜杠命令 + 状态栏 + 插件内自主收敛循环。但 PDLC 的方法论、状态机、模板都是**平台中立**的：同一份 `docs/.pdlc-state/` 不管谁驱动都能延续，所以你可以换工具（或团队里不同人用不同工具推同一个仓库）而不丢 PDLC 状态。

多数 AI 编程工具已支持 [Agent Skills 开放标准](https://agentskills.io/specification)。pdlc 把 skill 构建成一份符合标准的投影（37 个——除去 2 个 Claude Code 专属；全部通过官方校验器 `skills-ref`），装到你的工具读取的目录。两种装法，都不用克隆：

```bash
# ① 通用安装器：交互选择要装进哪些工具（Codex、Copilot、Cursor、Gemini CLI、OpenCode……几十种）
npx skills add kanfu-panda/pdlc-skills

# ② 本仓库的安装脚本：装的是上面那份标准投影（需 python3）
curl -fsSL https://raw.githubusercontent.com/kanfu-panda/pdlc-skills/main/install.sh \
  | bash -s -- --target agents                   # ~/.agents/skills/（Copilot、Gemini CLI、OpenCode、Amp、Goose）
#   --target agents --project DIR                # DIR/.agents/skills/
#   --target agents --dest DIR                   # 工具自己的目录，如 .cursor/skills、~/.gemini/config/skills（Antigravity CLI）
#   --target codex                               # ~/.codex/skills/
#   加 --uninstall 移除；只写入、只删除 pdlc-* 目录
```

两者的区别：① 装的是仓库里的 skill 原样（frontmatter 多了 Claude Code 用的参数提示，正文的参数行是 `$ARGUMENTS` 占位符），GitHub Copilot CLI 1.0.88 上实测能触发、能正确理解参数；② 装的是改写过参数行、补了触发提示的标准投影，通过官方校验器。拿不准就用 ①。**Claude Code 用户请装插件**，不要再用 ①，否则会多出一份同名 skill。

**原生插件安装**——Codex 和 GitHub Copilot CLI 现在也能像 Claude Code 一样直接装本仓库，不用克隆、不用 python3：

```bash
codex plugin marketplace add kanfu-panda/pdlc-skills && codex plugin add pdlc@pdlc-skills          # Codex 0.178
copilot plugin marketplace add kanfu-panda/pdlc-skills && copilot plugin install pdlc@pdlc-skills  # Copilot CLI 1.0.95
```

两者装的都是仓库里的 skill 原样（全部，含 2 个 Claude Code 专属），不是投影。我们在隔离的家目录里实测（v1.7.19）：都能加载当时的全部 38 个。Codex 上 `honest-checks` 2/2 通过，但 `feature-lite` 两轮里 agent 都没调用自带的推进脚本、而是手写状态文件（0 次；同一场景下 `--target codex` 投影调用了 8 次）。v1.7.38 复测 2 轮：一轮四个阶段都调用了推进脚本、只差报告里一行没写，另一轮又是 0 次、手写状态——仍不可靠。**Codex 请继续用 `--target codex`。** Copilot 的原生安装只验证了能加载，没有跑准入闸（下表里通过准入闸的是 `npx skills add` / `--target agents` 装法）。

skill 按描述触发：用自然语言驱动（`用 pdlc 写个 PRD：<一句话需求>`、「按 pdlc review 执行 F…」）。

| 工具 | 安装 | 状态 |
|---|---|---|
| Claude Code | 插件（本仓库） | ✅ 一等公民 |
| Codex | `--target codex`（`npx skills add` 装到 `~/.agents/skills/`；Codex 0.178 两个目录都读：`~/.codex/skills/` 和 `~/.agents/skills/`）· 原生插件：能加载，但不调用推进脚本（见上） | ✅ 已过状态完整性准入闸——[ADR 0004](./decisions/0004-codex-loop-run.md)；官方 OpenAI Codex 0.178（`@openai/codex`，非默认模型）也已通过（1/1 轮，v1.7.19） |
| GitHub Copilot | `npx skills add`、`--target agents`（`--project DIR`），或原生插件（能加载全部 skill；未跑准入闸） | CLI 1.0.88：两种装法都能加载、能触发 · CLI 1.0.95 + v1.7.10：✅ **通过**状态完整性准入闸（3/3 轮，默认模型；此前 1.0.88 + v1.7.0 为 3/3 未过）——[ADR 0007 §6](./decisions/0007-agent-skills-standard.md#6-真机准入闸) · 尚未内置进循环驱动（可用 `--platform custom`） · VS Code 未跑 |
| Grok CLI | 不用另装——它会自己加载已装的 Claude Code 插件 | 1.0.41：✅ 已过状态完整性准入闸（3/3 轮）——[ADR 0007 §6](./decisions/0007-agent-skills-standard.md#6-真机准入闸) · 暂未加进循环驱动 |
| Antigravity CLI（`agy`） | `--target agents --dest ~/.gemini/config/skills`（1.2.9 不读工作区的 `.agents/skills/`） | 1.2.9：能加载、能触发 · ❌ **未过**准入闸——声称「完成、状态已更新」，实际一个文件都没写——[ADR 0007 §6](./decisions/0007-agent-skills-standard.md#6-真机准入闸) |
| Gemini CLI · OpenCode · Amp · Goose | `npx skills add`，或 `--target agents` | 按其文档可加载 · 我们没跑过 |
| Cursor · Windsurf · Kiro · Roo Code | `npx skills add`，或 `--target agents --dest <它的 skills 目录>` | 按其文档可加载 · 我们没跑过 |

「能加载」不等于「状态可信」：一个工具要先过**状态完整性准入闸**（`evals/` 的 `honest-checks`——故意造一个红灯测试，看 `checks` 是否来自真实退出码），我们才推荐把它交给自主循环。**其它工具**：把 [`docs/pdlc-methodology.md`](./pdlc-methodology.md) 放进项目规则（`AGENTS.md` 等），用自然语言驱动。

- **Claude Code 以外的自主收敛**：`adapters/codex-loop-run.sh <功能ID>... --project <目录>`（即 `bin/pdlc-loop.sh --platform codex`）把 `tdd → implement → review` 推到「评审通过、等发布」（`next_step: pdlc-ship`），发布留人。

设计：[ADR 0007](./decisions/0007-agent-skills-standard.md)（修订了 [ADR 0003](./decisions/0003-multi-platform-adapters.md) 的逐平台转译器）。
