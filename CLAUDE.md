# CLAUDE.md

This file provides guidance to Claude Code (claude.ai/code) when working with code in this repository.

## Repository purpose

pdlc-skills is a **Claude Code plugin**. It exposes 39 standardized "Product Development Life Cycle" stages as slash commands (`/pdlc-feature`, `/pdlc-prd`, `/pdlc-tdd`, ..., `/pdlc-onboard`) covering PRD → Design → TDD → Implement → Review → Ship → Deploy → Retro and 24 specialized tools.

The repo is **both a plugin and a single-plugin marketplace** (so `claude plugin marketplace add github:kanfu-panda/pdlc-skills` registers it directly).

Claude Code is the first-class target: it loads `skills/` directly as a plugin. Other tools get a build-time projection that follows the Agent Skills open standard (`adapters/build_agent_skills.py`, installed with `install.sh --target agents | codex`); `skills/` itself is **not** standard-conformant on purpose (it keeps Claude Code's `argument-hint` and our own top-level fields). See `docs/decisions/0007-agent-skills-standard.md`.

## Repository layout

```
pdlc-skills/
├── .claude-plugin/
│   ├── plugin.json                 ← plugin manifest (name, version, author, ...)
│   └── marketplace.json            ← marketplace manifest (so the repo is also a marketplace)
├── skills/                         ← 39 sub-skills (each = one slash command); every folder is self-contained
│   ├── pdlc-feature/SKILL.md       → /pdlc-feature
│   ├── pdlc-prd/SKILL.md           → /pdlc-prd     (+ assets/: synced template copies)
│   ├── pdlc-status/SKILL.md        → /pdlc-status  (+ scripts/: synced pdlc-state-lint.sh)
│   └── ... (39 dirs total)
├── bin/
│   ├── pdlc-statusline.sh          ← optional statusline segment (scanned by /pdlc-settings)
│   ├── pdlc-state-lint.sh          ← state-machine contract check: read side (/pdlc-status · /pdlc-retro · /pdlc-relate) + every state-writing stage after it writes
│   ├── pdlc-branches.sh            ← read-only cross-branch progress (state files committed on local + remote-tracking branches, plus uncommitted state in this machine's worktrees; newer = by git ancestry, then by a clean history prefix, never by timestamps → newest version of each feature, where it is, who committed it, behind / diverged; never fetches; exit 1 = diverged, 3 = something unreadable); /pdlc-status --branches
│   ├── pdlc-checks.sh              ← runs test-commands.yml and prints the checks JSON (three-state); called by pdlc-advance.sh and by quality
│   ├── pdlc-flaky.sh               ← tells a real failure from a flaky test: --names reads failed test names from runner output (JUnit via Surefire / Gradle, pytest, unittest, go, cargo, Jest, Vitest, Playwright, node:test, TAP), --judge compares reruns, --repeat N --cmd "…" runs a command N times (exit 1 = some failed, 3 = cannot judge: cached result, no test ran), --history = the table for /pdlc-retro from `flaky_tests` in the state files, --reach = how many failures never reached an assertion (a tdd red-light warning only); called by pdlc-checks.sh, which reruns a failed unit / coverage / e2e up to twice — a green rerun never turns the check true; ADR 0014
│   ├── pdlc-advance.sh             ← the only state-transition writer: runs the stage's checks itself, refuses to advance on red, when tdd's tests were changed or when a PRD / design doc contains its whole body twice; `--start` records when a stage began (`history[].started_at`), writes history + last_phase_result atomically (all 11 state-writing skills)
│   ├── pdlc-docs.sh                ← read-only: did the PRD / design docs change after something was built from them (compares with the docs_fingerprint in the last history entry; exit 3 = yes, 2 = cannot tell; --diff finds the old text in git by hash; --all for /pdlc-status); called by pdlc-advance.sh and pdlc-loop.sh, shipped next to them via SCRIPT_DEPS; ADR 0011
│   ├── pdlc-ac.sh                  ← read-only: is every numbered acceptance criterion in the PRD (`- AC-1：…`) claimed by a test that isn't skipped (`// <feature-id> AC-1` right above it); names the ones that aren't and tags pointing at no criterion; enforced only once requirements recorded `history[].criteria`; exit 3 = no, 2 = cannot run; without --stage prints the criterion → test list, `--table` prints it as the review report's Markdown table with each test's assertion lines; called by pdlc-advance.sh; ADR 0012
│   ├── pdlc-guard.sh               ← opt-in Claude Code hooks (hooks/hooks.json): deny direct Write/Edit of state files; lint changed state files on Stop. No-op unless docs/00_standards/pdlc-hooks.yml turns them on
│   ├── pdlc-slowlog.sh             ← read-only slow-query summary (MySQL slow log / PostgreSQL duration log → Top N by total time, SQL fingerprinted); /pdlc-adopt --slow-log, /pdlc-perf
│   ├── pdlc-sqllog.sh              ← read-only app SQL-log summary (MyBatis, Hibernate, p6spy, Django, SQLAlchemy, GORM, sqlx → executions per fingerprint, N+1 / row-by-row writes = same statement run ≥ --min times in a row in one thread with different parameters, --sample = the statement with its parameters bound back for EXPLAIN; exit 1 = suspects, 3 = cannot judge); /pdlc-perf, /pdlc-review
│   ├── pdlc-explain.sh             ← read-only EXPLAIN JSON check (MySQL v1/v2, MariaDB, PostgreSQL → full table scans, whole-index scans and large sorts above row thresholds, plus join diagnostics — join column without index, type casts, fan-out, sort after join — slow-pattern hints — function on a column, leading-wildcard LIKE, OR across columns, correlated subqueries, deep OFFSET, nested loop over a full scan — and SHOW WARNINGS 1739; exit 3 = cannot judge); /pdlc-review, /pdlc-perf
│   ├── pdlc-pglog.sh               ← turns PostgreSQL csvlog / jsonlog into the stderr text format, byte for byte (exit 3 = some records unreadable); called by pdlc-slowlog.sh and pdlc-locks.sh, shipped next to them via SCRIPT_DEPS in adapters/sync_skills.py
│   ├── pdlc-locks.sh               ← read-only lock check (MySQL SHOW ENGINE INNODB STATUS / error-log deadlocks, PostgreSQL server log → deadlocks, long transactions, lock waits + the cause when it shows; exit 3 = cannot judge); /pdlc-adopt --locks, /pdlc-perf, /pdlc-review
│   ├── pdlc-indexes.sh             ← read-only index check (--sql prints a read-only query to run on the DB; its export → duplicate / left-prefix-covered / unused / invalid indexes for MySQL, MariaDB, PostgreSQL; several files = primary + replicas; exit 3 = cannot judge); /pdlc-adopt --indexes, /pdlc-perf
│   ├── pdlc-topsql.sh              ← read-only Top SQL without a slow log (--sql prints a read-only query to run on the DB; its export of performance_schema digests / pg_stat_statements → Top N by total time with hints, --before = only what ran between two exports, --explain = the statement to EXPLAIN; exit 3 = cannot judge or ranking incomplete, e.g. server-side prepared statements whose connections are gone); /pdlc-adopt --top-sql, /pdlc-perf
│   ├── pdlc-stacktrace.sh          ← read-only stack-trace locator (Java / Kotlin, Python, Go, Rust, Node.js traces from raw, container-prefixed or JSON-per-line logs → same exception at the same place merged and counted, root cause, first project line checked against --rev or the worktree, last commit touching it; exit 3 = nothing recognised or something not located); /pdlc-fix
│   ├── pdlc-jvm.sh                 ← read-only JVM snapshot analysis (jstack / jcmd / kill -3 thread dumps, top -H or ps -L, jmap -histo, OutOfMemoryError logs → deadlocks, locks held across every dump, exhausted connection pools, threads stuck at the same place, pools with no idle thread, hottest threads, growing classes, kind of OOM, each mapped to a project line; --how prints the export commands; a single dump only says "at this moment"; exit 1 = found something, 3 = cannot judge); /pdlc-fix, /pdlc-perf
│   └── pdlc-loop.sh                ← multi-feature convergence driver (claude | codex | custom --cmd template, unverified; --parallel via worktrees, --status, --report = per-stage steps / blocks across runs for /pdlc-retro, --next = the one next-step mapping that /pdlc-loop-next and /pdlc-loop-run call)
├── hooks/
│   └── hooks.json                  ← plugin hooks (PreToolUse Write|Edit, Stop) → bin/pdlc-guard.sh; registered whenever the plugin is enabled, so the opt-in lives in the script
├── adapters/
│   ├── sync_skills.py              ← inlines fragments + copies templates/scripts into skills/, and refreshes the scenario map in docs/usage-guide.md (rerun after editing any of them)
│   ├── build_agent_skills.py       ← Agent Skills standard projection for non-Claude tools (install.sh --target agents)
│   ├── build_codex.py              ← same projection, default output dist/codex (install.sh --target codex)
│   └── codex-loop-run.sh           ← Codex entry point: bin/pdlc-loop.sh --platform codex
├── references/
│   └── templates/
│       ├── *-template.md           ← user-facing document templates
│       └── prompts/*.md            ← shared prompt fragments (iron-law / handoff / ...)
├── install.sh                      ← curl-based one-line installer wrapping `claude plugin install`
├── docs/
│   └── usage-guide.md              ← single user manual (architecture + reference + scenarios)
├── tests/                          ← 23 scripts, all of them part of the local gate
│   ├── frontmatter-check.sh        ← validates skills/<name>/SKILL.md frontmatter
│   ├── install-smoke.sh            ← end-to-end install layout test
│   ├── statusline-check.sh         ← pdlc-statusline.sh scenario regression
│   ├── adapter-agent-skills-check.sh ← standard projection + install.sh --target agents
│   ├── adapter-codex-check.sh      ← adapters/build_codex.py projection output
│   ├── adapter-codex-loop-run-check.sh ← Codex loop-run mapping + guardrails
│   ├── evals-runner-check.sh       ← evals/run.sh driver (stubbed, no model spend)
│   ├── evals-scenario-check.sh     ← assert_scenario verdicts (stubbed, no model spend)
│   ├── state-lint-check.sh         ← bin/pdlc-state-lint.sh findings + read-only check
│   ├── branches-check.sh           ← bin/pdlc-branches.sh on throwaway git repos: behind / diverged / squash-merged / unreadable (run under /bin/bash 3.2)
│   ├── checks-check.sh             ← bin/pdlc-checks.sh exit-code → checks JSON mapping
│   ├── flaky-check.sh              ← bin/pdlc-flaky.sh on recorded runner outputs + its wiring into checks / advance (run under /bin/bash 3.2)
│   ├── skills-selfcontained-check.sh ← skills self-contained + in sync with their sources
│   ├── loop-driver-check.sh        ← bin/pdlc-loop.sh with stubbed claude / codex (no model spend)
│   ├── advance-check.sh            ← bin/pdlc-advance.sh transitions / fingerprints / legacy compat + bin/pdlc-guard.sh hooks
│   ├── docs-check.sh               ← bin/pdlc-docs.sh + its wiring into advance / loop: requirement changes mid-flight (run under /bin/bash 3.2)
│   ├── ac-check.sh                 ← bin/pdlc-ac.sh + its wiring into advance: criterion numbering forms, test tags per language, skipped tests, legacy features (run under /bin/bash 3.2)
│   ├── sql-tools-check.sh          ← bin/pdlc-slowlog.sh + bin/pdlc-sqllog.sh + bin/pdlc-explain.sh parsing / thresholds / read-only (run under /bin/bash 3.2)
│   ├── indexes-check.sh            ← bin/pdlc-indexes.sh on recorded MySQL / MariaDB / PostgreSQL exports (run under /bin/bash 3.2)
│   ├── topsql-check.sh             ← bin/pdlc-topsql.sh on MySQL / MariaDB / PostgreSQL statement-statistics exports (run under /bin/bash 3.2)
│   ├── stacktrace-check.sh         ← bin/pdlc-stacktrace.sh on recorded traces of each language, log wrappers, version drift (run under /bin/bash 3.2)
│   ├── jvm-check.sh                ← bin/pdlc-jvm.sh on real Java 8 / 11 / 17 / 21 dumps packed in tests/fixtures/jvm/dumps.tar.gz (run under /bin/bash 3.2)
│   └── locks-check.sh              ← bin/pdlc-locks.sh on recorded MySQL 8.4 / PostgreSQL 17 deadlocks, long transactions and lock waits (run under /bin/bash 3.2)
└── VERSION                         ← canonical version (mirrored in plugin.json)
```

## Sub-skill naming

Every sub-skill at `skills/pdlc-<name>/SKILL.md` becomes the slash command `/pdlc-<name>` in Claude Code. The `pdlc-` prefix is **part of the skill name**, not a namespace separator. We chose this over the colon namespace `/pdlc:<name>` for two reasons:

1. Visual distinctiveness — typing `/pdlc-` filters cleanly to all 39 PDLC commands; suffix-only names (`/feature`, `/fix`) collide with built-in commands and other plugins.
2. Backwards compatibility — matches the v1 mental model of `/pdlc-feature`.

The full plugin namespace is `pdlc:pdlc-<name>` formally, but Claude Code's autocomplete simplifies to `/pdlc-<name>` since the suffix is unique. Both invocations route to the same skill.

## Common commands

Install / upgrade / uninstall (uses Claude Code's `claude plugin` CLI under the hood):

```bash
# One-line curl install
curl -fsSL https://raw.githubusercontent.com/kanfu-panda/pdlc-skills/main/install.sh \
  | bash -s -- --global

# Or, equivalent native commands
claude plugin marketplace add kanfu-panda/pdlc-skills
claude plugin install pdlc@pdlc-skills
```

For local development from a clone:

```bash
claude plugin marketplace add /Users/me/projects/pdlc-skills
claude plugin install pdlc@pdlc-skills
```

Tests — **run these locally**; CI only fires on release tags and manual dispatch (see "CI scope" below):

```bash
bash tests/frontmatter-check.sh              # skills/*/SKILL.md frontmatter + VERSION consistency + `claude plugin validate` (skipped when no claude CLI)
bash tests/install-smoke.sh                  # end-to-end install layout assertions
bash tests/statusline-check.sh               # bin/pdlc-statusline.sh render scenarios
bash tests/adapter-agent-skills-check.sh     # Agent Skills projection conforms to the standard; install.sh --target agents
bash tests/adapter-codex-check.sh            # adapters/build_codex.py projection output
bash tests/adapter-codex-loop-run-check.sh   # Codex loop-run mapping + guardrails
bash tests/evals-runner-check.sh             # evals/run.sh driver (stubbed, no model spend)
bash tests/evals-scenario-check.sh           # assert_scenario verdicts (stubbed, no model spend)
bash tests/state-lint-check.sh               # bin/pdlc-state-lint.sh contract-check findings
bash tests/branches-check.sh                 # bin/pdlc-branches.sh cross-branch progress
bash tests/checks-check.sh                   # bin/pdlc-checks.sh three-state checks JSON
bash tests/flaky-check.sh                    # bin/pdlc-flaky.sh real failure vs flaky test, repeated runs, history
bash tests/skills-selfcontained-check.sh     # skills self-contained + in sync with their sources
bash tests/loop-driver-check.sh              # bin/pdlc-loop.sh: scheduling, worktrees, guardrails, --status (stubbed)
bash tests/advance-check.sh                  # bin/pdlc-advance.sh state transitions + bin/pdlc-guard.sh opt-in hooks
bash tests/docs-check.sh                     # bin/pdlc-docs.sh: PRD / design changed after tests or code were built from them
bash tests/ac-check.sh                       # bin/pdlc-ac.sh: every numbered acceptance criterion has a test
bash tests/sql-tools-check.sh                # bin/pdlc-slowlog.sh slow-log Top N (+ csvlog / jsonlog via bin/pdlc-pglog.sh) + bin/pdlc-sqllog.sh app SQL-log N+1 + bin/pdlc-explain.sh full-scan / index-scan / sort / join check (MySQL / PostgreSQL)
bash tests/indexes-check.sh                  # bin/pdlc-indexes.sh duplicate / covered / unused indexes (MySQL / MariaDB / PostgreSQL)
bash tests/topsql-check.sh                   # bin/pdlc-topsql.sh Top SQL from statement statistics (MySQL / MariaDB / PostgreSQL)
bash tests/locks-check.sh                    # bin/pdlc-locks.sh deadlock / long-transaction / lock-wait summary (MySQL / PostgreSQL)
bash tests/jvm-check.sh                      # bin/pdlc-jvm.sh thread dumps / CPU / heap histogram / OOM (Java 8–21)
bash tests/stacktrace-check.sh               # bin/pdlc-stacktrace.sh stack trace → project line, per language / log wrapper

# or the lot, stopping at the first red script
for f in tests/*.sh; do echo "== $f"; bash "$f" || break; done

shellcheck install.sh tests/*.sh bin/*.sh adapters/*.sh evals/run.sh \
  evals/fixtures/*/scenario.sh .githooks/pre-commit docs/assets/demo/*.sh
```

**All twenty-three count** — 4166 assertions at the time of writing; run them for the current number rather
than trusting this one. The list above once named only two, which quietly documented a 221/304 gate;
if you add a script under `tests/`, add it here too.

`statusline-check.sh` additionally needs a run under macOS's stock `/bin/bash` (3.2.57) — the
statusline script is deliberately bash-3.2 compatible (no `mapfile`, no bash-4 syntax), and a
Homebrew bash 5 on `PATH` will happily pass code that breaks on a stock Mac. `state-lint-check.sh`
already invokes `bin/pdlc-state-lint.sh` through `/bin/bash` whenever it exists, for the same reason.

Enable the pre-commit secret scan once per clone (`.githooks/pre-commit`, uses `gitleaks` when present and falls back to a pattern scan with a loud warning when it isn't — "can't scan" must never read as "clean"):

```bash
git config core.hooksPath .githooks
```

**CI scope**: every workflow is `workflow_dispatch` or release-tag triggered — nothing runs on push-to-main or on PRs. Day-to-day checks belong on your machine; CI is reserved for the moment something gets published (`secret-scan` re-scans the full history with `fetch-depth: 0` before a release goes out). Adding a workflow, or widening an existing trigger, needs the maintainer's explicit go-ahead.

Behavioural evals (`evals/`, added v1.5.3) — verify contracts that only hold when a skill *really runs*:

```bash
./evals/run.sh --check            # fixture structure only, no model, free (this is what CI runs)
./evals/run.sh --list             # list scenarios
./evals/run.sh --only honest-checks          # real run — costs one model turn
./evals/run.sh --platform codex --repeat 3   # pre-release: both platforms, 3 rounds each
```

The tier criterion is **who executes the contract**: deterministic code (bash driver, jq mapping) → stub-testable, keep it in `tests/`; the *model following SKILL.md prose* → stubbing the model stubs the object under test, so it needs a real run (`A-live`). Evals are **advisory, never a hard release gate** (a rate-limit shouldn't block a release) and **never run in CI**. Details and cost ledger: `evals/EVALS.md`, ADR `docs/decisions/0005-testing-and-quality-capability.md`.

## How sub-skills compose

Each `skills/pdlc-<name>/SKILL.md` has:

- YAML frontmatter (`name`, `description`, `argument-hint`, `allowed-tools`, plus PDLC-internal fields `layer`, `stage`, `produces`, `requires`, `next_step`, `terminal_state`) — read by Claude Code and our tests, **not shown to the model**
- Markdown body — the workflow Claude follows when the slash command fires
- Shared prompt fragments (IRON LAW, handoff, self-audit, state update, …) — authored once in `references/templates/prompts/<x>.md`, referenced as `<!-- @include templates/prompts/<x>.md -->`, and **inlined at build time** by `adapters/sync_skills.py` between generated begin / end markers
- `assets/` / `scripts/` next to `SKILL.md` — copies of the templates and `bin/` scripts the body references as `` `assets/<file>` `` / `` `scripts/<file>` ``, synced the same way
- `references/` next to `SKILL.md` — long checklists only some runs need (today: `pdlc-review`'s API compatibility, call reliability, submit / upload handling and document review; `pdlc-refactor` reuses the first; the 11 state-writing skills carry `state-format.md`, needed only to hand-write a state file; `pdlc-prd` / `pdlc-feature` carry `relations.md`). The source is still a fragment under `references/templates/prompts/`; the body names it as `` `references/<x>.md` `` instead of `@include`-ing it, and must state **when it has to be read**. Everything a run always needs stays inlined

Why build-time: when a skill fires, the model is handed the skill's base directory and the body — nothing else. It doesn't see the frontmatter (verified), and nothing tells it where `references/` or `bin/` live, so a runtime "go read the fragment" convention was followed only some of the time. Everything the model needs therefore lives inside the skill folder, which is also what the Agent Skills open standard asks for. For the 11 state-writing skills, the sync step also writes the frontmatter's `stage` / `next_step` into the body as a `pdlc:meta` block.

## Layer structure

Sub-skills are grouped by `layer:` in frontmatter (the 39 names below all carry the `pdlc-` prefix):

- **Layer 1 (4)**: `pdlc-feature`, `pdlc-fix`, `pdlc-status`, `pdlc-help` — one-sentence-driven entry points (`pdlc-help` turns "I want to …" into the command to run)
- **Layer 2 (11)**: `pdlc-prd`, `pdlc-design`, `pdlc-tdd`, `pdlc-implement`, `pdlc-review`, `pdlc-e2e`, `pdlc-refactor`, `pdlc-ship`, `pdlc-deploy`, `pdlc-retro`, `pdlc-task` — single-stage fine control
- **Layer 3 (24)**: specialized tools (`pdlc-ui-design`, `pdlc-db-design`, `pdlc-arch`, `pdlc-lint`, `pdlc-perf`, `pdlc-security`, `pdlc-test-setup`, `pdlc-quality`, `pdlc-code-gen`, `pdlc-add-service`, `pdlc-add-app`, `pdlc-api-mock`, `pdlc-db-migrate`, `pdlc-i18n`, `pdlc-changelog`, `pdlc-standard`, `pdlc-relate`, `pdlc-bootstrap`, `pdlc-adopt`, `pdlc-onboard`, `pdlc-ui-design-pro`, `pdlc-loop-next`, `pdlc-loop-run`, `pdlc-settings`)

  `pdlc-loop-next` / `pdlc-loop-run` are loop tooling (Loop 工程 / autonomous drive): `loop-next` prints the next mechanical-convergence command for an outer loop; `loop-run` is the convergence engine that auto-advances `tdd → implement → review` until reviewed and awaiting release (`next_step: pdlc-ship`) or blocked (release always stays human). See `docs/decisions/0001-loop-engineering-integration.md`. For several features, parallel runs or long unattended runs, `bin/pdlc-loop.sh` is the external driver (shipped inside `pdlc-loop-run` and `pdlc-status` as `scripts/pdlc-loop.sh`); its run record (read back by `--status`) lives in `<git common dir>/pdlc-loop/`. See `docs/decisions/0006-multi-feature-loop-driver.md`.

  `pdlc-settings` is the interactive config command (Layer 3); it wires up the optional PDLC statusline (`bin/pdlc-statusline.sh`) — enable/disable/display-items — and toggles the project's opt-in hooks (`docs/00_standards/pdlc-hooks.yml`, ADR 0008). Editing global `~/.claude/settings.json` is backup+diff+confirm-gated and degrades gracefully when the security layer blocks the write. See `docs/decisions/0002-statusline-pdlc-status.md`.

## Invariants enforced by the skills themselves

Every Layer 1/2 sub-skill **that produces artifacts** (i.e. `produces: []` is empty for read-only stages like `pdlc-status`) `@include`s `templates/prompts/iron-law.md`, which states the IRON LAW:

1. Artifacts must be persisted to disk (not just chat output)
2. The state machine `docs/.pdlc-state/<feature-id>.json` must be updated on every stage transition
3. Tests must exist (and be red) before implementation
4. A self-check runs before handoff
5. Auto-repair runs at most once
6. State must advance — a successful stage must change `current_stage`; a stalled stage fails loudly instead of returning silently (so autonomous loops can't spin on stale state), except for a deliberate human-block which records `blocked_reason` (added in v1.2)

Skill bodies follow a four-phase skeleton (execute → self-check → one-shot repair → handoff), with `next_step:` in frontmatter declaring the next stage so multi-stage flows are command-driven, not memorized.

## Target-project contract

When the user invokes a `/pdlc-*` slash command in their project, the skill reads/writes these paths in that project:

- `docs/00_standards/coding/` — coding standards (read by `pdlc-prd` / `pdlc-implement` / `pdlc-tdd` / `pdlc-code-gen` / `pdlc-onboard`; optional)
- `docs/00_standards/pdlc-hooks.yml` — opt-in switches for the Claude Code hooks (`state_write_guard`, `lint_on_stop`), written by `/pdlc-settings hooks on|off`; absent = hooks do nothing; template at `references/templates/pdlc-hooks-template.yml`; optional
- `CLAUDE.md` / `AGENTS.md` (project root) — `/pdlc-adopt note` writes a short "this project uses PDLC" block between `<!-- pdlc:project-note:start … -->` / `<!-- pdlc:project-note:end -->` markers (template `references/templates/project-note-template.md`); a rerun replaces only that block, `note off` removes it, nothing outside the markers is touched. `/pdlc-adopt init` and `/pdlc-bootstrap` offer it at the end and write only on consent; optional
- `docs/00_standards/test-commands.yml` — single source of the project's objective `check` commands (`unit` / `coverage` / `lint` / `e2e` / optional `perf`, whose non-zero exit means over budget, and optional `migration_lint` → `migration_safe`; those two only run at review and in quality), read by `pdlc-tdd` / `pdlc-implement` / `pdlc-review` and the loop drivers so `last_phase_result.checks` come from real exit codes, not model self-audit; template at `references/templates/test-commands-template.yml`; optional
- `docs/01_requirements/prd/`
- `docs/02_design/{api,database,architecture,ui-ux}/`
- `docs/03_development/` — developer manuals (`pdlc-onboard` writes here)
- `docs/04_testing/{unit-tests,e2e-tests,defects,security,perf}/`
- `docs/05_deployment/` — a release-level deploy doc is `guides/v<version>-deploy.md`; `pdlc-ship` writes `releases/v<version>-release-notes.md`, a release summary drafted from the PRDs, review records and checks, ready to use as the PR description (template: `references/templates/release-notes-template.md`; it never opens or merges the PR)
- `docs/06_tasks/`
- `docs/00_standards/quality-targets.yml` — declared quality targets (coverage line, `core_flows`, lint policy, optional `perf.budgets`) read by `pdlc-quality`; template at `references/templates/quality-targets-template.yml`; optional
- `docs/00_standards/e2e-flow-map.yml` — explicit `core_flow → E2E test` map so "all core flows covered" is a mechanical check rather than a model opinion; required once `core_flows` is declared; template at `references/templates/e2e-flow-map-template.yml`
- `docs/07_reviews/{doc,code,design,retro,quality}/` — the `quality/` subdir holds dated `pdlc-quality` reports as a `.md` / `.html` pair. The **`.md` is the source of truth** (`git diff`-able, read by `pdlc-ship` as a release gate); the `.html` is a self-contained view of the same data (template: `references/templates/quality-report-template.html`, zero external assets so it opens offline and prints for sign-off). Numbers in the HTML are copied from the `.md`, never recomputed.
- `docs/.pdlc-state/<feature-id>.json` — per-feature state machine, ID format `F<YYYYMMDD>-<HHMMSS>` (creation-time, collision-safe under parallel work; legacy `-<NN>` still parses). `current_stage` ends in `_done` only once released: `pdlc-ship` writes `ship_done`, `pdlc-deploy` writes `deploy_done`, every other command writes its stage short name ("reviewed, awaiting release" = `next_step: pdlc-ship`)

- `.worktrees/pdlc-loop/<feature-id>/` (branch `pdlc-loop/<feature-id>`) — one git worktree per feature when `bin/pdlc-loop.sh` runs with `--parallel N>1`; the path is added to `.git/info/exclude`, and the driver never commits or merges there
- `<git common dir>/pdlc-loop/` — the driver's run record (`latest`, `<run-id>/run.json`, one `<feature-id>.json` + `.log` per feature, a `lock`); outside a git repo it falls back to `docs/.pdlc-state/_loop/`, which readers skip like every `_`-prefixed entry

Changing this contract requires updating both the relevant `skills/pdlc-*/SKILL.md` bodies AND the `Target-project contract` sections in README and `docs/usage-guide.md`.

## When editing this plugin

- Edit sources under `skills/pdlc-<name>/SKILL.md` (sub-skill bodies), `references/templates/prompts/*.md` (shared fragments), `references/templates/*-template.*` (user document templates) or `bin/*.sh`. Don't edit installed copies in `~/.claude/plugins/cache/`.
- After editing a fragment, a template or a `bin/` script, run `python3 adapters/sync_skills.py`. Never hand-edit an inlined region, a `pdlc:meta` block, or anything under `skills/*/assets/` / `skills/*/scripts/` / `skills/*/references/` — they are regenerated, and `tests/skills-selfcontained-check.sh` fails on drift.
- In a skill body, reference templates and scripts as `` `assets/<file>` `` / `` `scripts/<file>` `` (relative to the skill folder), never as `templates/…` or `../../…` — the model can't resolve those. Use `$ARGUMENTS` exactly once, on its own `label: $ARGUMENTS` line: Claude Code substitutes every occurrence, with an empty string when there are no arguments.
- Scripts that turn input into a pass / fail / "no problem" verdict (`pdlc-checks.sh`, `pdlc-flaky.sh`, `pdlc-advance.sh`, `pdlc-docs.sh`, `pdlc-ac.sh`, `pdlc-guard.sh`, `pdlc-explain.sh`, `pdlc-slowlog.sh`, `pdlc-sqllog.sh`, `pdlc-pglog.sh`, `pdlc-locks.sh`, `pdlc-indexes.sh`, `pdlc-topsql.sh`, `pdlc-stacktrace.sh`, `pdlc-jvm.sh`, `pdlc-state-lint.sh`, `pdlc-branches.sh`) must fail closed: list every input form the format allows (YAML, each DB version's output, log prefixes …), and either read it the way the format means it or report "cannot judge" (`null` / exit 3) — never pass something unrecognised through as clean. Write the tests from that list, compare against a reference parser or a real database where one is available (`tests/checks-check.sh` diffs against Ruby's YAML), and before a release have an agent that sees only the code — not your conclusions — try to break it. Example-based tests written by the same author share the author's blind spots; that is how `lint: >-` came to count as a passing lint.
- New required frontmatter fields → also update `required_fields` in `tests/frontmatter-check.sh`.
- jq 1.6 is the floor (Ubuntu 20.04 / 22.04 and Debian 11 ship it; 1.5 is refused by a capability probe in `pdlc-advance.sh`, `pdlc-explain.sh`, `pdlc-state-lint.sh` and `pdlc-loop.sh`). jq 1.6 rejects keywords as variable names (`$or`, `$and` …) — `install-smoke.sh` guards that — and lacks builtins added in 1.7 and later (e.g. `pick`, `trim`). Your local jq is probably 1.7, so after touching a jq program run the suite on Ubuntu 22.04 (jq 1.6, git 2.34, C locale):

  ```bash
  docker run --rm -v "$PWD":/src:ro ubuntu:22.04 bash -c 'apt-get update -qq >/dev/null && DEBIAN_FRONTEND=noninteractive apt-get install -y -qq jq git python3 ruby curl ca-certificates >/dev/null 2>&1; git config --global --add safe.directory "*"; git config --global user.name t; git config --global user.email t@t; cp -a /src /w && cd /w && rm -rf .git && git init -q && git add -A && git commit -qm s && for f in tests/*.sh; do bash "$f" >/dev/null 2>&1 && echo "ok  $f" || echo "RED $f"; done'
  ```

  Keep regexes locale-independent too: a multibyte character inside a bracket expression (`[:：]`) matches a single byte under the C locale, so write alternations (`(:|：)`).
- Run all twenty-three test scripts and shellcheck before committing (see "Common commands").
- New shared prompt fragments → put under `references/templates/prompts/`, reference via `<!-- @include templates/prompts/<name>.md -->` (path is relative to `references/`), then run the sync. Inside a fragment, don't point at another fragment by file name — after inlining, only the fragments a skill itself includes are there.
- New sub-skill: create `skills/pdlc-<name>/SKILL.md` with the standard frontmatter (`name: pdlc-<name>`, layer/stage, produces/requires, etc.). The `pdlc-` prefix in directory and `name:` is mandatory.

## Bumping versions

`VERSION` and `.claude-plugin/plugin.json`'s `version` field must match. `tests/frontmatter-check.sh` asserts this.

## Notes

- Public-facing entry: `README.md` (English) and `README.zh-CN.md` (Chinese). They mirror each other. Long-form detail lives in `docs/performance.md` and `docs/multi-platform.md` (each with a `.zh-CN.md` mirror); the README keeps a summary and a link, so update both when behaviour changes.
- User manual: `docs/usage-guide.md` — single source containing install, command catalog, contract, scenarios, FAQ.
- This file (`CLAUDE.md`) is contributor-facing only. **It is still shipped to users**, though — see below.
- **Everything in this repo is installed, including dev-only files.** `claude plugin install` copies the whole source directory (minus `.git`) into `~/.claude/plugins/cache/`, so `evals/`, `tests/`, `docs/`, `adapters/`, `.github/` and this file all land on the user's machine (~2.8 MB total as of this writing, of which ~1.2 MB is dev-only).

  The plugin manifest schema has **no** `exclude` / `files` / `ignore` field, and there is no `.claudeignore` — verified against the [plugins reference](https://code.claude.com/docs/en/plugins-reference). The only way to ship less is to move the user-facing parts (`skills/`, `references/`, `bin/`, `.claude-plugin/plugin.json`) into a subdirectory and point the marketplace entry's `source` at it.

  We deliberately have **not** done that: the token cost is zero either way (`claude plugin details` reports ~2,200 always-on tokens, all of it skill descriptions — dev files never enter the context window), so the only gain is ~1.2 MB of disk, against a restructure that touches 26 + 15 + 11 path references and risks silent breakage in the statusline symlink and adapter template paths. Revisit if the plugin grows substantially or if Claude Code adds an exclusion mechanism.
