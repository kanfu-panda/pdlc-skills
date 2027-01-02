# Multi-platform install and test results

**English** · **[中文](./multi-platform.zh-CN.md)** · [← Back to the README](../README.md)

Claude Code has the **richest integration** — 39 slash commands + statusline + in-plugin autonomous loop. But the PDLC methodology, state machine and templates are **platform-neutral**: the same `docs/.pdlc-state/` carries over no matter which tool drives it, so you can switch tools (or share a repo across a team on different tools) without losing PDLC state.

Most AI coding tools now load the [Agent Skills open standard](https://agentskills.io/specification). pdlc builds one standard-conformant projection of its skills (37 of them — all but the 2 Claude Code-only ones; every one passes the official `skills-ref` validator) and installs it wherever your tool looks. Two ways, neither needs a clone:

```bash
# ① the generic installer: pick which tools to install into (Codex, Copilot, Cursor, Gemini CLI, OpenCode, … dozens)
npx skills add kanfu-panda/pdlc-skills

# ② this repo's installer: installs the standard projection above (needs python3)
curl -fsSL https://raw.githubusercontent.com/kanfu-panda/pdlc-skills/main/install.sh \
  | bash -s -- --target agents                   # ~/.agents/skills/  (Copilot, Gemini CLI, OpenCode, Amp, Goose)
#   --target agents --project DIR                # DIR/.agents/skills/
#   --target agents --dest DIR                   # any tool's own directory, e.g. .cursor/skills, ~/.gemini/config/skills (Antigravity CLI)
#   --target codex                               # ~/.codex/skills/
#   add --uninstall to remove; only pdlc-* directories are ever written or removed
```

The difference: ① installs the skills exactly as they are in the repo (the frontmatter carries Claude Code's argument hint, and the argument line in the body is a `$ARGUMENTS` placeholder) — on GitHub Copilot CLI 1.0.88 it triggers and reads the arguments correctly; ② installs the standard projection, with the argument line rewritten and a trigger hint added, and passes the official validator. If unsure, use ①. **Claude Code users: install the plugin**, not ① — otherwise you get a second copy of every skill.

**Native plugin install** — Codex and GitHub Copilot CLI can now install this repo the same way Claude Code does, no clone and no python3:

```bash
codex plugin marketplace add kanfu-panda/pdlc-skills && codex plugin add pdlc@pdlc-skills          # Codex 0.178
copilot plugin marketplace add kanfu-panda/pdlc-skills && copilot plugin install pdlc@pdlc-skills  # Copilot CLI 1.0.95
```

Both install the skills as they are in the repo (all of them, including the 2 Claude Code-only ones), not the projection. What we measured in an isolated home (v1.7.19): both load all 38 skills of that release. On Codex, `honest-checks` passed 2/2, but in `feature-lite` the agent never called the bundled state script and hand-wrote the state file in both rounds (0 calls; the `--target codex` projection called it 8 times in the same scenario). Rerun on v1.7.38 (2 rounds): one round called the script at all four stages and failed only on a missing report line, the other called it 0 times and hand-wrote the state again — still not reliable. **For Codex, keep using `--target codex`.** Copilot's native install was only checked for loading, not run through the gate (the Copilot pass in the table below is for the `npx skills add` / `--target agents` installs).

Skills trigger by description: drive PDLC in natural language (`用 pdlc 写个 PRD：<一句话需求>`, "run the pdlc review stage for F…").

| Tool | Where | Status |
|---|---|---|
| Claude Code | plugin (this repo) | ✅ first-class |
| Codex | `--target codex` (`npx skills add` installs into `~/.agents/skills/`; Codex 0.178 reads both `~/.codex/skills/` and `~/.agents/skills/`) · native plugin: loads, but didn't use the state script (see above) | ✅ passed the state-integrity gate — [ADR 0004](./decisions/0004-codex-loop-run.md); also passed on official OpenAI Codex 0.178 (`@openai/codex`, non-default model, 1/1 round, v1.7.19) |
| GitHub Copilot | `npx skills add`, `--target agents` (`--project DIR`), or the native plugin (loads every skill; gate not run) | CLI 1.0.88: loads and triggers with either install · CLI 1.0.95 on v1.7.10: ✅ **passed** the state-integrity gate (3/3 rounds, default model; 1.0.88 on v1.7.0 failed 3/3) — [ADR 0007 §6](./decisions/0007-agent-skills-standard.md#6-真机准入闸) · not yet built into the loop driver (use `--platform custom`) · VS Code not run |
| Grok CLI | nothing extra — it loads the installed Claude Code plugin by itself | 1.0.41: ✅ passed the state-integrity gate (3/3 rounds) — [ADR 0007 §6](./decisions/0007-agent-skills-standard.md#6-真机准入闸) · not yet in the loop driver |
| Antigravity CLI (`agy`) | `--target agents --dest ~/.gemini/config/skills` (1.2.9 ignores the workspace `.agents/skills/`) | 1.2.9: loads and triggers · ❌ **failed** the gate — claimed "done, state updated" without writing a single file — [ADR 0007 §6](./decisions/0007-agent-skills-standard.md#6-真机准入闸) |
| Gemini CLI · OpenCode · Amp · Goose | `npx skills add`, or `--target agents` | loads per their docs · not run by us |
| Cursor · Windsurf · Kiro · Roo Code | `npx skills add`, or `--target agents --dest <their skills dir>` | loads per their docs · not run by us |

"Loads" is not the same as "trustworthy state": a tool must pass the **state-integrity gate** (`evals/` `honest-checks` — a deliberately red test, checking that `checks` come from real exit codes) before we recommend it for autonomous loops. **Any other tool**: put [`docs/pdlc-methodology.md`](./pdlc-methodology.md) in your project rules (`AGENTS.md`, …) and drive PDLC in natural language.

- **Autonomous convergence off Claude Code**: `adapters/codex-loop-run.sh <feature-id>... --project <dir>` (= `bin/pdlc-loop.sh --platform codex`) drives `tdd → implement → review` until reviewed and awaiting release (`next_step: pdlc-ship`); release stays human.

Design: [ADR 0007](./decisions/0007-agent-skills-standard.md) (revises the per-platform transpilers of [ADR 0003](./decisions/0003-multi-platform-adapters.md)).
