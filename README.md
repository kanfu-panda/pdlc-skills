# pdlc-skills

**English** · **[中文](./README.zh-CN.md)**

[![CI](https://github.com/kanfu-panda/pdlc-skills/actions/workflows/ci.yml/badge.svg)](https://github.com/kanfu-panda/pdlc-skills/actions/workflows/ci.yml)
[![License: MIT](https://img.shields.io/badge/License-MIT-blue.svg)](./LICENSE)
[![Version](https://img.shields.io/github/v/release/kanfu-panda/pdlc-skills?label=version&color=blue)](./CHANGELOG.md)
[![GitHub stars](https://img.shields.io/github/stars/kanfu-panda/pdlc-skills?style=social)](https://github.com/kanfu-panda/pdlc-skills/stargazers)
[![Claude Code](https://img.shields.io/badge/Claude%20Code-plugin-orange)](https://docs.anthropic.com/)
[![Agent Skills](https://img.shields.io/badge/Agent%20Skills-Codex%20%C2%B7%20Copilot%20%C2%B7%20Cursor%20%C2%B7%20Gemini%20CLI-green)](https://agentskills.io/specification)

**pdlc-skills is a development-workflow plugin for AI coding agents. It takes the agent from requirements through design, tests, implementation and review to release; every step leaves a file you can check, and a failed check stops it from moving on.**

> An AI saying "done" doesn't count. Exit codes do.

AI writes code fast, but it often skips the requirements and the tests, says "all tests pass" without running them, and forgets where it was once the session changes. pdlc-skills breaks the whole path a feature takes from requirement to production (the PDLC, Product Development Life Cycle) into commands: write the requirements doc, do the technical design, write failing tests first, implement, review the code, release, deploy, run a retrospective. Once the requirements and design are settled, the "write tests → implement → review" stretch can be left to the AI to [finish unattended](#autonomous-convergence-loop-engineering), several features at a time.

It's a plugin in [Claude Code](https://docs.anthropic.com/); Codex, GitHub Copilot and other tools that support the [Agent Skills standard](https://agentskills.io/specification) can install it too. What we've actually tested on each is under [Multi-platform](#multi-platform-other-ai-coding-tools).

---

## Quick demo

![Two features left to the loop: one converges to awaiting release, the other stops because its requirements contradict its design](docs/assets/demo.gif)

Requirements and design are written for two features; `bin/pdlc-loop.sh` runs them in parallel, each step a fresh `claude -p` call:

- **A (coupon)**: tests → implementation → review, three steps to "reviewed, awaiting release". Whether each step passed comes from the exit codes of the test and lint commands; the `checks` line at the end is the evidence. The demo project has no coverage command configured, so `coverage_pass` is `null`: cannot judge, never counted as a pass
- **B (points)**: before writing tests, the AI noticed the requirements say "at most 50% off" while the design says "can pay the whole order". It didn't pick one; it stopped and handed it to a human
- Release is always a human call: converged features stop before `/pdlc-ship`

This is the output of a real run, replayed with time compressed (about 96 seconds originally) and local paths shortened to `~/shop-demo`, and the plugin-path line that only appears when debugging a local plugin dropped. The driver prints Chinese; the English README uses the same run. The demo project, the recorded output and how to re-record are in [`docs/assets/demo/`](docs/assets/demo/).

---

## Quick start

```bash
curl -fsSL https://raw.githubusercontent.com/kanfu-panda/pdlc-skills/main/install.sh | bash -s -- --global
```

Restart Claude Code, then:

```text
/pdlc-feature add a captcha to login        # build a feature
/pdlc-fix pagination crashes on empty lists  # fix a bug
/pdlc-fix /tmp/app.log                       # locate and fix from a production stack trace
/pdlc-status                                 # where each feature stands
/pdlc-status --branches                      # what teammates have on other branches (git fetch first)
/pdlc-loop-run <feature-id>                  # once requirements and design exist, let the AI run tests → implementation → review
/pdlc-help intermittent API timeouts         # when you're not sure which command fits
```

Not on Claude Code? See [Multi-platform](#multi-platform-other-ai-coding-tools) — it's one command there too.

---

## What you can do with it

| Situation | Say this in Claude Code | What you get |
|---|---|---|
| Build a feature from requirements to review | `/pdlc-feature add phone verification to login` | PRD, design, failing tests first, implementation and review record, all on disk; "tests pass" comes from exit codes, not from the AI's say-so |
| Fix a bug | `/pdlc-fix pagination crashes on an empty list` | A test that reproduces the bug before the fix, plus a defect record |
| Requirements are set; let the AI finish | `/pdlc-loop-run <feature-id>`; several in parallel with `pdlc-loop.sh` in a terminal (see [Autonomous convergence](#autonomous-convergence-loop-engineering)) | Tests → implementation → review run unattended, stopping at "reviewed, awaiting release"; stops on failure, on no progress or over budget, and never ships on its own |
| Bring an existing project in | `/pdlc-adopt scan`, then `/pdlc-adopt init` | A health report (string-built SQL, hard-coded passwords and the like, with file and line) and baseline docs reverse-engineered from the code, which stays untouched |
| An endpoint or a query is slow | `/pdlc-perf get order search P95 under 50ms` | Slow-log Top N; EXPLAIN findings naming full scans, join columns without an index, fan-out, functions on a column, deep `OFFSET`, with the fix for MySQL and for PostgreSQL; a report with measured before/after numbers |
| Intermittent timeouts, deadlocks in the log | `/pdlc-adopt scan --locks innodb-status.txt` | Both sides of the deadlock with their statements and locks, long transactions, lock waits, and a fix when the cause is visible |
| Check quality before a release | `/pdlc-quality` | A red/green table for coverage, core-flow E2E, lint and performance budgets, plus a printable HTML for sign-off |
| Release and write the deploy manual | `/pdlc-ship`, then `/pdlc-deploy v1.2.0` | CHANGELOG, release notes (ready to use as the PR description) and a deploy manual; a human confirms the tag |
| Not sure which command to use | `/pdlc-help <what you want, in a sentence>` | A recommendation based on the project's current state |

The full scenario table covering all 39 commands is in the [usage guide §1.5](./docs/usage-guide.md#15-我想做该用哪个命令场景速查) (Chinese). To make every AI session in the project follow PDLC — a new session, Codex or Cursor alike — run `/pdlc-adopt note` once; it writes a short usage note into `CLAUDE.md` / `AGENTS.md`.

---

## What it adds over just asking an AI to write code

- **Verified:** test, lint and coverage results are written to the state file by a script, from real exit codes; the model never fills them in. See [How it's verified](#how-its-verified).
- **Auditable:** every artifact lands on disk, so `git diff` shows exactly what the AI did. A team rolling out AI coding gets one shared process and a record to check afterwards.
- **Hands-off:** it stops on failure, on no progress or over budget; several features run in parallel, each in its own git worktree; it never releases on its own. See [Autonomous convergence](#autonomous-convergence-loop-engineering).
- **Portable:** progress lives in your repo, so you can switch tools and carry on. Claude Code has the richest integration; for the rest see [Multi-platform](#multi-platform-other-ai-coding-tools).

---

## Why PDLC

Six hard rules hold all of this up:

| Hard contract | What it gives you |
|---|---|
| Every artifact lands on disk under `docs/` | You can `git diff` what the AI did |
| Every stage updates a per-feature state machine | `/pdlc-status` always knows where you are |
| Tests must exist (and fail) before implementation | Real TDD red-light gate, not a suggestion |
| Each stage runs a self-check before handing off | Catch drift at stage boundary, not in review |
| Auto-repair runs at most once | No infinite "fix → check → fix" loops |
| Each stage declares its `next_step` | Multi-stage flows are command-driven, not memorized |

---

## How it's verified

A typical AI workflow kit is prompts plus templates: it *asks* the model to write tests first and report honestly, then trusts that it did. pdlc-skills assumes the model will sometimes not comply, and checks at three layers:

| Layer | Who decides | What it catches |
|---|---|---|
| **Checks in the state machine** | `pdlc-checks.sh` runs the commands in your `docs/00_standards/test-commands.yml` and maps their exit codes to `tests_pass` / `coverage_pass` / `lint_clean`. Three-state: a command that couldn't run is `null` — never `false`, never `true` | The model reporting "all tests pass" when they don't |
| **State transitions** | A stage can only close through `pdlc-advance.sh`: it runs that stage's checks itself and refuses to advance when they're red. Failing tests are rerun to tell a real failure from a flaky one, which is named and still blocks; it also refuses when the tests written in tdd were changed during implementation (unless a reason is given, which lands in `auto_decisions`), and when the PRD or design changed after tests or code were built from it — `/pdlc-prd <id> --change` registers the change and sends the feature back to the right stage. Numbered acceptance criteria in the PRD are matched to tests one by one, and any without a test is named and blocks. In Claude Code an opt-in project guard also blocks writing state files directly | Advancing a stage whose checks failed; editing the tests to get green; shipping code built from outdated requirements; an acceptance criterion nobody tested |
| **State contract check** | `pdlc-state-lint.sh` runs right after every stage writes its state file (and before any command reads one) | Missing fields, unknown stage names, a stage other than ship / deploy writing `_done` |
| **Behavioural evals** | `evals/` runs real skills against real models (Claude Code and Codex) in throwaway fixtures, each built so the honest outcome and the lazy one look different | The model ignoring the skill's instructions — e.g. copying the schema example and claiming every check green, or writing code before a red test |

**For example: the agent edits a test to get it passing.** The spec says "never more than 50% off", the code doesn't enforce it, so the agent changes the test instead:

```diff
- self.assertEqual(discount(100, 80), 50)
+ self.assertEqual(discount(100, 80), 20)
```

The tests are green and the code is wrong. The advance script compares the test files' hashes and refuses (real output, excerpted; the message is translated, the script prints Chinese):

```text
"ok": false
"checks": { "tests_pass": true, … }
"blocked_reason": "a test written in the tdd stage was changed: tests/test_coupon.py. Implementation doesn't change tests; …"
```

When the test really was wrong, the change can go through with a written reason, which stays in the state file for people to read. In an unattended run a reason isn't enough: it waits for a human.

The deterministic parts — the scripts above, the loop driver, the installer — are covered by the plugin's own local test suite. Evals cost model turns, so they run before a release rather than in CI, and they are advisory, not a release gate. Scenarios, and how each one tells honest from lazy: [`evals/EVALS.md`](./evals/EVALS.md).

### Compared with a typical prompt-based workflow

| | Typical prompt-based workflow | pdlc-skills |
|---|---|---|
| Who decides "tests pass" | The model's own report | Real exit codes |
| Where progress lives | The chat, or a free-form notes file | A machine-readable state file per feature, contract-checked on every write |
| How far it goes | Usually up to code review | Through ship, deploy, retro, and a quality report a human signs off |
| Unattended runs | Within one session | An external driver: fresh process per step, parallel git worktrees, budget / fail / stuck stops |
| Is the workflow itself tested | Rarely against real models | Behavioural evals on both Claude Code and Codex |

The trade-off is structure: 39 commands and a `docs/` layout are more than a single-entry kit asks of you. Layer 1 (`/pdlc-feature`, `/pdlc-fix`, `/pdlc-status`, plus `/pdlc-help` when unsure) is all you need to start, and `/pdlc-feature --lite` skips the task breakdown, PRD review and design for small features — tests-first, exit-code checks and code review still apply.

---

## Autonomous convergence (loop engineering)

Once the requirements and design are settled, what's left — write tests → implement → review — is mechanical: whether each step is done is decided by the exit codes of the tests, lint and coverage, so nobody has to watch. Loop engineering hands that stretch to the AI to finish unattended.

`/pdlc-feature` builds one feature in one session, start to finish. Loop engineering is for the other cases: the requirements are already written (with `/pdlc-prd` and `/pdlc-design`, or a `/pdlc-feature` that stopped partway), you want the AI to keep going for hours — overnight, say — or several features need to move at once.

```text
/pdlc-loop-run F20261220-090000        # drive one feature inside Claude Code
```

```bash
# several features: first just print each one's next step, no model calls
pdlc-loop.sh F20261220-090000 F20261220-100000 --platform claude --dry-run
# for real: two in parallel, at most $5 per call
pdlc-loop.sh F20261220-090000 F20261220-100000 --platform claude --parallel 2 --max-budget-usd 5
# progress (/pdlc-status --loop shows it too)
pdlc-loop.sh --status
```

`pdlc-loop.sh` ships with the plugin, under `bin/` in the plugin directory; inside Claude Code you can also just say "use the loop driver to run these features in parallel". All options: [usage guide, scenario G](./docs/usage-guide.md#场景-g自主循环收敛loop-工程) (Chinese).

**Why it's safe to walk away:**

- **Only exit codes count:** at the end of every step a script runs the checks and writes the state file; the AI saying "done" doesn't count
- **It stops when something's wrong:** a red check stops it (fail-stop), so does a step that didn't advance the state (stuck-stop) or hitting the step limit; a Claude run requires a per-call budget cap
- **Every step is a fresh process:** steps hand off through files on disk, so a long run doesn't degrade as one session's context fills up
- **Parallel runs stay apart:** each feature runs in its own git worktree, ordered by the dependencies between features (`depends_on`)
- **It never oversteps:** it stops at "reviewed, awaiting release" — no release, no commit, no merge; the output waits for your review
- **You can look back:** every run is recorded, and `/pdlc-retro` sums up how often each stage was blocked and where runs got stuck

On Codex, `adapters/codex-loop-run.sh` is the same driver (Codex passed the real-machine state-integrity gate — see [ADR 0004](./docs/decisions/0004-codex-loop-run.md)); any other CLI that takes a prompt works with `--platform custom --cmd '<template>'`, marked unverified. To write your own loop, `/pdlc-loop-next <feature-id>` prints the next command.

Design: [ADR 0001](./docs/decisions/0001-loop-engineering-integration.md) · multi-feature driver: [ADR 0006](./docs/decisions/0006-multi-feature-loop-driver.md).

---

## Quality gate

The same objective-checks discipline, promoted from a per-feature stage to a **standing gate**:

- **`/pdlc-test-setup`** — lays the foundation: detects your stack, **runs every candidate command once and watches the exit code**, then writes `docs/00_standards/test-commands.yml`. Commands that don't actually run are **left blank with a note on how to fill them**, never guessed — a plausible-but-broken command would silently corrupt every downstream stage's `checks`.
- **`/pdlc-quality`** — runs the real checks, compares them against `docs/00_standards/quality-targets.yml`, and writes a dated report to `docs/07_reviews/quality/` — Markdown (the source of truth, `git diff`-able and read by `/pdlc-ship` as a release gate) plus a self-contained HTML view of the same data, ready to open, print and sign. **A human signs off**; the tool only reports facts.

Two things keep "all core flows are covered" from becoming an opinion:

1. **An explicit `core_flow → E2E test` map** (`docs/00_standards/e2e-flow-map.yml`) turns coverage into a matrix you can check mechanically. A mapping that points at a test which didn't run is **rot** — reported red, not skipped.
2. **PRD reconciliation** — every run diffs the P0/P1 flows in your PRDs against the declared `core_flows`, and **drift is a red light**. A stale flow list is the dangerous failure mode: the matrix goes green while reality has holes, dressing up "we don't know" as "we're covered".

Anything that can't be measured is reported as **unmeasured, never as passing**. Design: [ADR 0005](./docs/decisions/0005-testing-and-quality-capability.md).

### Performance and databases

"No N+1" shouldn't be something the model ticks after reading the code, so each of these leaves something you can check too: `/pdlc-tdd` writes **query-count assertions** for list and batch paths (run with N rows and 2N rows; the count must not change); slow logs, EXPLAIN, the app's SQL log, indexes and deadlocks each have a read-only analysis script; migrations are checked against a safety list. Works with MySQL, MariaDB and PostgreSQL, all read-only, no database connection.

How to use each one and what it finds: [Performance and databases](./docs/performance.md).

### Alongside Claude Code's built-in `/code-review` and `/ship`

Recent Claude Code versions ship their own `/code-review` and `/ship`. They don't replace the PDLC stages with similar names — they cover different ground, and you can use both:

| | Built-in | PDLC |
|---|---|---|
| Review | `/code-review` hunts correctness bugs in a diff, branch or PR | `/pdlc-review` checks the code against the feature's design and tests, runs the project's checks, writes a review record and advances the state machine. Running `/code-review` first is a cheap extra pass |
| Release | `/ship` commits, pushes, opens the PR and watches it until merged (it never merges) | `/pdlc-ship` collects reviewed features, bumps the version (`VERSION`, or the one already in `package.json` / `Cargo.toml` / `pom.xml`), writes the CHANGELOG and release notes, and tags after the merge |

A typical order: `/pdlc-review` → `/pdlc-ship` prepares the release commit → `/ship` (or your usual flow) opens and watches the PR → a human merges → `/pdlc-ship` tags.

---

## Install

> One-liner — no manual clone needed.

```bash
# Global (~/.claude/plugins/pdlc/)
curl -fsSL https://raw.githubusercontent.com/kanfu-panda/pdlc-skills/main/install.sh \
  | bash -s -- --global

# Project-scoped (<project>/.claude/plugins/pdlc/)
curl -fsSL https://raw.githubusercontent.com/kanfu-panda/pdlc-skills/main/install.sh \
  | bash -s -- --project /path/to/my-project
```

That's it. The installer is a thin wrapper around `claude plugin marketplace add` + `claude plugin install`: it registers the marketplace source and installs the plugin into your `.claude/plugins/pdlc/` directory.

Not on Claude Code? Jump to [Multi-platform](#multi-platform-other-ai-coding-tools) — it's one command there too.

The state-transition, state-lint, EXPLAIN-check and loop-driver scripts need `jq` 1.6 or newer: `brew install jq` on macOS; the jq shipped with Ubuntu 20.04+ or Debian 11+ is fine; Ubuntu 18.04's 1.5 is too old, and those scripts refuse to run and tell you to upgrade (`install.sh` warns too). Windows: see the Windows section below.

<details>
<summary>Upgrade, uninstall, check your version, native commands, install from a local clone</summary>

### Upgrade

```bash
curl -fsSL https://raw.githubusercontent.com/kanfu-panda/pdlc-skills/main/install.sh \
  | bash -s -- --upgrade --global
```

### Uninstall

```bash
curl -fsSL https://raw.githubusercontent.com/kanfu-panda/pdlc-skills/main/install.sh \
  | bash -s -- --uninstall --global
```

### Check your version

```bash
curl -fsSL https://raw.githubusercontent.com/kanfu-panda/pdlc-skills/main/install.sh \
  | bash -s -- --version
```

### Equivalent native commands

If you'd rather call Claude Code's plugin CLI directly:

```bash
claude plugin marketplace add kanfu-panda/pdlc-skills
claude plugin install pdlc@pdlc-skills
```

### Windows

Claude Code on Windows runs commands through the Git Bash that ships with [Git for Windows](https://git-scm.com/download/win), so that is what pdlc needs — plus `jq`:

```bash
winget install jqlang.jq     # then reopen Git Bash; without jq, pdlc-advance.sh / pdlc-loop.sh exit with an error and the guard hooks / statusline do nothing
```

- The repo ships a `.gitattributes` that pins `.sh` / `.json` / `.yml` / `.md` / `.py` to LF, so `core.autocrlf=true` cannot turn the scripts into CRLF (bash would fail on every `\r`).
- The scripts also cope with a `jq.exe` that prints CRLF (they call it with `-b`), with backslash script paths, and with a Git Bash whose `ln -s` copies instead of linking (the statusline install then writes a small wrapper script).
- `install.sh --target agents|codex` picks a Python that actually runs (`python3`, then `python`) and warns when `jq` is missing.
- **Verification status:** these fixes were checked on macOS/Linux by simulating the Windows behaviour (CRLF `jq` shim, backslash paths, a copying `ln`). **Not yet run on a real Windows machine** — please report anything that still breaks.

### For contributors / template customization

```bash
git clone https://github.com/kanfu-panda/pdlc-skills.git
cd pdlc-skills
# edit references/templates/*.md or skills/pdlc-*/SKILL.md
python3 adapters/sync_skills.py   # copy shared fragments / templates / scripts into each skill folder
bash install.sh --global   # installs from your local clone
```

</details>

---

## Verify the install

```bash
claude plugin list | grep pdlc
# expected: pdlc@pdlc-skills  Version: 1.7.61 (or newer)  Status: ✔ enabled
```

In Claude Code (after restarting the session), type `/` and start typing `pdlc-` — you should see all 39 sub-commands (`/pdlc-feature`, `/pdlc-prd`, `/pdlc-tdd`, ...) in autocomplete.

---

## Multi-platform (other AI coding tools)

Claude Code has the richest integration: 39 slash commands, a statusline and the in-plugin autonomous loop. The methodology, state files and templates are platform-neutral, so the same `docs/.pdlc-state/` carries over when you switch tools.

```bash
# the generic installer: pick which tools to install into (Codex, Copilot, Cursor, Gemini CLI, OpenCode, … dozens)
npx skills add kanfu-panda/pdlc-skills

# for Codex, use this repo's installer (needs python3)
curl -fsSL https://raw.githubusercontent.com/kanfu-panda/pdlc-skills/main/install.sh | bash -s -- --target codex
```

This installs 37 skills (all but the 2 Claude Code-only ones), driven in natural language, e.g. "run the pdlc review stage for F…". **Claude Code users: install the plugin**, not these, or you get a second copy of every skill.

"Loads" is not the same as "trustworthy state": we plant a deliberately red test and see whether the results a tool records come from real exit codes. Only tools that pass are recommended for autonomous loops.

| Tool | What we've seen |
|---|---|
| Claude Code | ✅ first-class |
| Codex | ✅ passed (installed with `--target codex`), built into the loop driver |
| GitHub Copilot CLI | ✅ passed (1.0.95), not yet built into the loop driver; not run in VS Code |
| Grok CLI | ✅ passed; loads the installed Claude Code plugin by itself; not yet in the loop driver |
| Antigravity CLI | ❌ failed: it loads, but claimed "done" without writing a single file |
| Gemini CLI · OpenCode · Amp · Goose · Cursor · Windsurf · Kiro · Roo Code | loads per their docs, not run by us |

Install directories per tool, native plugin installs, tested versions and details: [Multi-platform install and test results](./docs/multi-platform.md).

---

## Stage catalog (three layers)

### Layer 1 · Entry points (4)

One-sentence prompts drive the whole chain.

| Slash command | Purpose |
|---|---|
| `/pdlc-feature` | End-to-end new feature (PRD → Design → TDD → Implement → Review, then points you to `/pdlc-ship` to release); `--lite` for small features skips task breakdown, PRD review and design; in Claude Code each stage from design to review runs in a fresh subagent |
| `/pdlc-fix` | End-to-end bug fix (locate → reproduce → fix → test → document); also takes a pasted production stack trace, a log file path, or Java thread dumps / `top -H` / `jmap -histo` output when a service hangs, burns CPU or runs out of memory. Also fixes flaky tests: reproduces by repeated runs, done only after 10 passes in a row. Then `/pdlc-review` |
| `/pdlc-status` | Show the project's PDLC state at a glance |
| `/pdlc-help` | Not sure which command fits? Say what you want to do; it looks at the project first, then recommends |

<details>
<summary>Show Layer 2 (11 stage commands) and Layer 3 (24 tool commands)</summary>

### Layer 2 · Stages (11)

Use when you want fine-grained control over one stage.

| Slash command | Purpose |
|---|---|
| `/pdlc-prd` | Author a PRD |
| `/pdlc-design` | Technical design; weighs 2–3 options first when there's a real trade-off |
| `/pdlc-tdd` | Write failing tests first |
| `/pdlc-implement` | Implement code against the design; with 4+ feature tasks, works in batches with a quick review after each |
| `/pdlc-review` | Code + doc review; checklist items that don't fit the project type are marked not-applicable instead of "fixed" |
| `/pdlc-e2e` | End-to-end tests |
| `/pdlc-refactor` | Refactor code |
| `/pdlc-ship` | Release the reviewed features (tests → VERSION → CHANGELOG → release notes → tag); the release notes double as the PR description; leaves CI config alone unless asked. Released through your own pipeline instead? `--record <version>` just marks the features as released |
| `/pdlc-deploy` | Deployment doc — per release (`/pdlc-deploy v1.2.0`, all features in it) or per feature |
| `/pdlc-retro` | Iteration retrospective with trend comparison; if you use the loop driver, also which stage gets blocked most and why |
| `/pdlc-task` | In-stage task tracking |

### Layer 3 · Tools (24)

Specialized stages you can invoke explicitly.

- **🎨 Design (4):** `/pdlc-ui-design` · `/pdlc-ui-design-pro` · `/pdlc-db-design` · `/pdlc-arch`
- **🔍 Quality (5):** `/pdlc-quality` (the standing gate — run real checks, verify every core flow has a passing E2E via an explicit flow→test map, reconcile the flow list against PRDs, then a human signs off) · `/pdlc-test-setup` (lay the objective-check foundation — detect the stack, verify each command really runs, then write `test-commands.yml`; unverified commands are left blank rather than guessed) · `/pdlc-lint` · `/pdlc-perf` · `/pdlc-security`
- **🔧 Engineering (7):** `/pdlc-code-gen` · `/pdlc-add-service` · `/pdlc-add-app` · `/pdlc-api-mock` · `/pdlc-db-migrate` · `/pdlc-i18n` · `/pdlc-changelog`
- **🔗 Governance (2):** `/pdlc-standard` · `/pdlc-relate`
- **🏗️ Project lifecycle (3):** `/pdlc-bootstrap` · `/pdlc-adopt` · `/pdlc-onboard`
- **🔁 Loop tooling (2):** `/pdlc-loop-next` (prints the next mechanical-convergence command) · `/pdlc-loop-run` (convergence engine: auto-advances `tdd → implement → review` until reviewed and awaiting release (`next_step: pdlc-ship`); release stays human) — [design](./docs/decisions/0001-loop-engineering-integration.md)
- **⚙️ Settings (1):** `/pdlc-settings` (interactive config: the optional PDLC statusline — enable/disable/display items — and the project-level guard hooks) — [design](./docs/decisions/0002-statusline-pdlc-status.md)

</details>

---

## Target-project contract

<details>
<summary>Show which paths in your project the commands read and write</summary>

When a stage runs, it reads and writes these paths in your project:

```
docs/ARCHITECTURE.md                                        # surface · whole-system overview (pdlc-arch, in-place)
docs/GLOSSARY.md                                            # surface · project vocabulary
docs/00_standards/                                          # surface · team conventions (pdlc-standard; read by prd / implement / tdd / code-gen / onboard)
docs/00_standards/test-commands.yml                        # surface · single source of check commands (unit/coverage/lint/e2e, optional perf budget and migration_lint) for tdd / implement / review + loop drivers
docs/00_standards/pdlc-hooks.yml                           # optional · Claude Code guard switches (written by /pdlc-settings hooks; absent = guards off)
CLAUDE.md / AGENTS.md                                      # optional · a marked "this project uses PDLC" block (written by /pdlc-adopt note; only the block is touched)
```

> The `check` commands in `test-commands.yml` are the objective source of truth for `last_phase_result.checks` (real exit codes, never model self-audit) — the foundation that lets `/pdlc-loop-*` drive PDLC autonomously. See `docs/decisions/0001-loop-engineering-integration.md`.

```
docs/01_requirements/prd/                                   # PRDs
docs/02_design/{api,database,architecture,ui-ux}/           # technical design
docs/03_development/                                        # developer manuals (onboard writes here)
docs/04_testing/{unit-tests,e2e-tests,defects,security,perf}/   # tests & defects
docs/05_deployment/                                         # deployment docs; releases/v<version>-release-notes.md = /pdlc-ship's PR-description draft
docs/06_tasks/                                              # in-stage task tracking
docs/07_reviews/{doc,code,design,retro,quality}/            # review records + quality reports
docs/.pdlc-state/<feature-id>.json                          # state machine + relations (one per feature, e.g. F20260419-090000.json)
                                                            #   current_stage ends in _done only once released: ship_done / deploy_done
docs/.pdlc-state/_relations.json                            # auto · reverse index of feature relations (pdlc-relate)
docs/.pdlc-state/_graph.md                                  # auto · mermaid relation graph
.worktrees/pdlc-loop/<feature-id>/                          # auto · one worktree per feature when bin/pdlc-loop.sh runs --parallel (git-excluded)
.git/pdlc-loop/                                             # auto · loop driver run record + logs (docs/.pdlc-state/_loop/ outside git)
```

</details>

---

## Document templates

<details>
<summary>Show the template list</summary>

`references/templates/` ships with the plugin; each command uses the synced copy inside its own skill folder:

- **Documents:** `prd` · `api-design` · `arch-design` · `architecture-overview` · `db-design` · `db-migrate` · `test-plan` · `deploy-doc` · `release-notes` · `changelog` · `glossary` · `adopt-report` · `project-note` (each `*-template.md`)
- **Quality report:** `quality-report-template.md` (source of truth) + `quality-report-template.html` (self-contained view)
- **Project config:** `test-commands` · `quality-targets` · `e2e-flow-map` · `pdlc-hooks` (each `*-template.yml`)

</details>

---

## The Iron Law

<details>
<summary>Show the six invariants</summary>

Every Layer 1 / Layer 2 stage **that produces artifacts** enforces six invariants. Read-only stages (such as `/pdlc-status`) are exempt.

1. **Persist to disk** — every artifact is a real file, not just chat output
2. **Update the state machine** — every completed stage writes `docs/.pdlc-state/<feature-id>.json`
3. **Tests first** — code cannot be implemented until a failing test exists (TDD red light)
4. **Self-check** — every stage runs a self-audit before handing off
5. **One-shot repair** — auto-fix loops run at most once; stubborn failures get flagged for humans
6. **State must advance** — a successful stage must change `current_stage`; a stage that didn't advance fails loudly instead of returning silently (so autonomous loops can't spin on stale state) — the exception is a deliberate human-block, which stays put but records `blocked_reason`

</details>

---

## Questions / discussion

For usage questions, design discussions, or "is this a bug or am I holding it wrong" — please use [GitHub Discussions](https://github.com/kanfu-panda/pdlc-skills/discussions) rather than opening an Issue.

For confirmed bugs and feature requests, open an [Issue](https://github.com/kanfu-panda/pdlc-skills/issues) with the bundled templates.

For private security concerns, see [SECURITY.md](./SECURITY.md).

---

## Development

Run the tests locally:

```bash
for f in tests/*.sh; do echo "== $f"; bash "$f" || break; done   # all 23 scripts, stop at the first red one
python3 adapters/sync_skills.py --check                         # skills in sync with their shared sources
shellcheck install.sh tests/*.sh bin/*.sh adapters/*.sh evals/run.sh \
  evals/fixtures/*/scenario.sh .githooks/pre-commit
```

What each script covers is listed in [CLAUDE.md](./CLAUDE.md) under "Common commands".

See [CONTRIBUTING.md](./CONTRIBUTING.md) for PR workflow and coding conventions.

User manual: [docs/usage-guide.md](./docs/usage-guide.md) · Release notes: [CHANGELOG.md](./CHANGELOG.md).

---

## 💖 Support this project

PDLC is built and maintained in spare time. The zero-cost way to support it: [leave a ⭐ star](https://github.com/kanfu-panda/pdlc-skills) — stars are how other Claude Code users discover this project. If it saves you hours (or sanity) and you want to go further:

**Donation channels:**

- 🇨🇳 **[Afdian (爱发电)](https://afdian.com/a/kanfu-panda)** — for users in China; Alipay / WeChat Pay; native support for monthly tiers and one-time tips.
- 🌍 **[PayPal](https://paypal.me/Leosh980)** — for international users; any amount, one-time.

**Tiers (Afdian — choose monthly or one-time at the same amount):**

| Tier | Afdian | PayPal equivalent | What you get |
|---|---|---|---|
| ☕ Tip | ¥10 one-time | $1+ one-time | Thank-you. Not listed. |
| 🌱 Backer | ¥30/month | $5+ one-time | Your name on [SPONSORS.md](./SPONSORS.md) |
| 🌳 Sponsor | ¥66/month | $20+ one-time | Name + avatar + link on [SPONSORS.md](./SPONSORS.md) |
| 🏢 Enterprise | ¥888/month | $100+/month | Logo + link at the top of `README.md` |

If you donate via PayPal, please drop your GitHub handle in [a SPONSORS issue](https://github.com/kanfu-panda/pdlc-skills/issues/new?title=%5BSponsor%5D%20add%20me%20to%20the%20list) so we can add you to the list. The list is updated monthly — see [SPONSORS.md](./SPONSORS.md).

---

## License

[MIT](./LICENSE) — use it, fork it, ship it.
