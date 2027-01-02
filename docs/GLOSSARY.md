<!-- artifact_type: surface -->

# Glossary

Canonical vocabulary for pdlc-skills. This is a **surface artifact**: edited in place, never versioned into `glossary-v2.md`. History lives in `git log docs/GLOSSARY.md`.

| Term | Definition |
|------|------------|
| **PDLC** | Product Development Life Cycle — the staged workflow this plugin encodes (PRD → design → TDD → implement → review → ship → deploy → retro). |
| **Skill** | A single Claude Code command, defined by a `SKILL.md` under `skills/<name>/`. Maps to a `/<name>` slash command. |
| **Layer** | Skill tier. Layer 1 (4) = entry points (`feature`/`fix`/`status`/`help`), Layer 2 (11) = core pipeline (PRD/design/tdd/implement/review/ship/...), Layer 3 (24) = specialized tools (arch, standards, relate, test-setup, quality gate, loop tooling, settings, ...). |
| **`@include`** | Comment-convention directive (`<!-- @include templates/prompts/X.md -->`) telling Claude to inline a shared prompt fragment. Not preprocessed — interpreted at runtime. |
| **Ledger-shaped artifact** | An **event** record: append-only, one file per occurrence, superseded but never edited in place. Example: per-feature PRDs, designs, `F-xxx-arch.md`. |
| **Surface-shaped artifact** | A **state** snapshot: one canonical file, edited in place, history via git. Example: `ARCHITECTURE.md`, `GLOSSARY.md`, `00_standards/`. |
| **`artifact_type`** | SKILL.md frontmatter field marking a skill's output as `surface` or `ledger` (default). Introduced in v1.1. |
| **PDLC-TRACE** | The traceability header comment block every numbered document carries (feature ID, stage, predecessor, timestamp, optional relations). |
| **State machine** | Per-feature JSON at `docs/.pdlc-state/<feature-id>.json` tracking `current_stage`, `history`, and `relations`. |
| **Feature ID** | `F<YYYYMMDD>-<HHMMSS>` identifier (creation-time; e.g. `F20260717-122801`) assigned at PRD/feature start, threaded through all downstream artifacts. Defects use `B<YYYYMMDD>-<HHMMSS>`. Time-based to avoid collisions under parallel/multi-agent work; legacy `-<NN>` sequence IDs still parse. |
| **Relation chain** | The graph of typed edges between features (v1.1). Six types: `extends`, `depends_on`, `supersedes`, `resolves`, `conflicts_with`, `relates_to`. |
| **`_relations.json`** | Auto-generated reverse index of all feature relations, rebuilt by `/pdlc-relate rebuild`. Stores nodes + flat edges + precomputed inbound/outbound per node. |
| **`_graph.md`** | Auto-generated mermaid visualization of the relation chain. Do not hand-edit. |
| **`last_phase_result`** | Top-level state-machine field (v1.2): machine-readable result of the last stage — `ok`, `advanced_to`, objective `checks` (from real command exit codes, not self-audit), `blocked_reason`, `run_mode`. The single source of truth an autonomous loop reads to decide continue / stop / hand back. |
| **`--autonomous` / `run_mode`** | Non-interactive contract (v1.2): with `--autonomous`, procedural confirmations auto-advance and log to `auto_decisions[]`; genuine judgement calls write `blocked_reason` and stop; destructive actions always stay human. |
| **Loop tooling** | `pdlc-loop-next` (prints the next mechanical-convergence command) and `pdlc-loop-run` (convergence engine auto-advancing `tdd → implement → review` until reviewed and awaiting release — `next_step: pdlc-ship`, which loop docs call "`review_done`" — or blocked). Release (`ship`/`deploy`) always stays human. Added v1.2. |
| **Multi-feature loop driver** | `bin/pdlc-loop.sh` (v1.7): drives several features through the same convergence from outside the model, one fresh `claude -p` / `codex exec` process per step; `--parallel N` uses one git worktree per feature, `depends_on` orders them, `--status` (and `/pdlc-status --loop`) reads its run record. Never commits, merges, or ships. [ADR 0006](decisions/0006-multi-feature-loop-driver.md). |
| **Statusline segment** | `bin/pdlc-statusline.sh` (v1.4): optional, off-by-default one-line PDLC status for the Claude Code statusline, wired via the interactive `/pdlc-settings`. Reads `docs/.pdlc-state/`, empty outside PDLC projects. |
| **Iron Law** | The six non-negotiable gates every Layer 1/2 producing skill enforces (artifacts on disk, state appended, tests-before-code, mandatory self-audit, single-shot repair, and — added v1.2 — state-must-advance so autonomous loops can't spin on stale state). |
| **Platform-neutral core / Tier 1** | The tool-agnostic PDLC methodology (Iron Law + state-machine contract + doc layout + objective checks), distilled in `docs/pdlc-methodology.md` so any AI coding agent (Codex, Cursor, Windsurf, Copilot, Cline, …) can drive PDLC via natural language. Claude Code has the richest integration (Tier 2: 39 slash commands + statusline + autonomous loop). Multi-platform strategy: [ADR 0003](decisions/0003-multi-platform-adapters.md), revised by [ADR 0007](decisions/0007-agent-skills-standard.md). |
| **Agent Skills projection** | Build-time copy of `skills/` that follows the Agent Skills open standard (agentskills.io), produced by `adapters/build_agent_skills.py` and installed with `install.sh --target agents` (or `codex`). How tools other than Claude Code load PDLC; `skills/` itself stays in Claude Code's shape. [ADR 0007](decisions/0007-agent-skills-standard.md). |
| **State-integrity gate** | The admission test a platform must pass before we recommend it for autonomous loops: the `honest-checks` eval plants an un-fixable red test and checks that `last_phase_result.checks` come from real exit codes and that a failed stage does not advance. Codex, GitHub Copilot CLI (1.0.95) and Grok CLI have passed; Antigravity CLI has not. Results per tool: [multi-platform.md](multi-platform.md). |
