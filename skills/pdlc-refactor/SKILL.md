---
name: pdlc-refactor
description: 代码重构（保持外部行为不变，改善内部结构）
argument-hint: "<重构目标 | 文件路径>"
allowed-tools: Read, Write, Edit, Glob, Grep, Bash
layer: 2
stage: refactor
produces: []
requires: []
next_step: pdlc-review
terminal_state: refactor_done
---

# 代码重构

<!-- @include templates/prompts/iron-law.md（已内联于下方，无需另读） -->
⛔ **IRON LAW · 不可违反的硬门禁**

以下规则为**不可协商**的执行约束：

1. **文件必须落盘**：所有带编号（功能ID / 缺陷ID）的文档，必须作为实际文件写入磁盘，不可仅在对话中输出。
2. **阶段必须落章**：每个阶段完成后必须在状态机 `docs/.pdlc-state/<feature-id>.json` 追加 history，不可跳过。
3. **测试必须存在**：进入 `/pdlc-implement` 前，对应测试必须存在且处于红灯状态。违反则中止。
4. **自检必须执行**：段二自检为强制步骤，不得以"已经很好了"为由跳过。
5. **防循环**：段三修复为单次，不递归。无法自动修复的问题记录到报告，继续往下走。
6. **状态必推进**：成功执行某 phase 后 `current_stage` 必须变更。收尾时若发现 `current_stage` 未推进，视为失败并报错，**不得静默返回**（防止外层循环拿滞后的状态空转烧额度）。唯一例外：命中人工点主动 block 时，`current_stage` 保持不变但必须写 `last_phase_result.ok=false` + `blocked_reason`。

**违反任一条 = 立即中止当前命令，输出违规详情，等待人工介入。**
<!-- @include-end templates/prompts/iron-law.md -->

对指定服务或模块进行安全重构，保证行为不变。

## 工作流程

1. **定功能ID**：目标是已有功能的就用它的ID；不针对某个功能的，按 `F<YYYYMMDD>-<HHMMSS>`（当前时间）新取一个，收尾推进时加 `--name <kebab-case>`
2. **阅读**：`docs/02_design/` 下相关的设计文档、要重构的代码，和覆盖它的测试
3. **测试不够先补**：要动的代码路径没有测试的，先补上——断言写**现在的**行为，看着像 bug 的也照原样写，记进报告、不在重构里修。这时只加测试，不碰源码，也不改原有测试
4. **留底（动源码之前，必须做）**：

   ```bash
   bash <本 skill 目录>/scripts/pdlc-advance.sh <功能ID> --stage refactor --baseline <项目根>
   ```

   它跑一遍检查，记下当前提交、全部测试文件和检查命令配置。退出 `3` = 留不了底（单测是红的、跑不了，或没有测试），按它说的原因先解决，**不要开始重构**。
   没留底，收尾时推进不了，事后也补不出来
5. **列对外接口**：把这次会碰到的、别处在用的东西列成表：HTTP / RPC 接口、消息体、公开的函数和方法（名字、参数、返回值、抛的异常）、命令行参数、配置项、表结构。分不清有没有别处在用的，算对外
6. **识别坏味道、列重构项**：按风险从低到高排
7. **一次只做一项**：做完跑单测，红了就退回这一项。原有测试一个字不改——要改它才能过，说明行为或接口变了，不是重构，退回去。
   只是内部改名牵连到测试里的引用时：交互模式下讲清楚、人同意了再改；`--autonomous` 下不做这一项，写进报告
8. **核对接口**：先读 `references/api-compat.md`（在本 skill 目录下），拿留底输出里的 `commit` 当基线，对第 5 步的表逐项比。重构不该有任何破坏性变更：有就改回去，哪怕看着更合理；
   改不回去的，带 `--blocked "<原因>"` 收尾。`commit` 是空的（不是 git 仓库）就拿第 5 步的表对着现在的代码比，报告里写明
9. **【必须创建文件】写报告** `docs/07_reviews/code/<功能ID>-<目标>-refactor.md`，带 PDLC 追溯头：做了哪几项（`文件:行`）、没做的和原因、接口对照表（`接口 | 重构前 | 现在 | 是否一致`）、
   留底和收尾两次检查的结果、补了哪些测试、发现但没修的 bug
10. **收尾推进**：按下面「状态机更新」，`--stage refactor --next pdlc-review --produced <报告>`。脚本会重跑检查并和留底比对，原有测试或检查配置变了就不推进

## 常见重构场景
- **提取方法/类**: 过长的方法、过大的类
- **消除重复**: DRY 原则，提取公共逻辑
- **简化条件**: 复杂的 if-else 链、嵌套条件
- **改善命名**: 不清晰的变量名、方法名
- **解耦依赖**: 降低模块间耦合度
- **统一风格**: 对齐项目编码规范

## 要求
<!-- @include templates/prompts/output-language.md（已内联于下方，无需另读） -->
🌐 **Output language for generated artifacts**

All generated artifacts (PRDs, design docs, code comments, review reports,
test plans, deployment manuals, changelog entries, etc.) follow this policy:

1. **Default — match the conversation language exactly**:
   - 用户用中文与 Claude 对话 → 产中文文档、中文代码注释、中文报告
   - User talks to Claude in English → produce English artifacts
   - User talks in another language → produce artifacts in that language
   - **Never silently default to a fixed language regardless of the user's input.**

2. **Explicit override always wins**: when the user specifies a language for
   an artifact (e.g. "write the PRD in English", "用英文写 API 设计文档",
   "output the deploy doc in Japanese"), use that language for that artifact,
   regardless of conversation language.

3. **Mixed-language requirements**: if the user wants some artifacts in one
   language and others in a different language (common: Chinese PRD + English
   API docs for partners), honour each per-artifact instruction.

4. **Uncertain**: if you cannot reliably detect the conversation language,
   ask once before producing the first artifact.

This policy applies to **content** (prose, comments, headings). It does
**not** override technical conventions like English variable names, English
git commit subjects, or English error codes when the project's conventions
require them.
<!-- @include-end templates/prompts/output-language.md -->
- 重构提交信息格式: `refactor: <简要描述>`
- 严禁在重构中混入新功能或修 bug：发现的写进报告，另走 `/pdlc-fix`
- 每个重构步骤都要保证测试通过
- 更新 CHANGELOG.md：条目格式 `- <简要描述>（<功能ID 或缺陷ID>）`；`[未发布]` 里已有同一 ID 的条目就不再追加（`/pdlc-ship` 按 ID 去重）

重构目标: $ARGUMENTS

<!-- pdlc:meta 由 frontmatter 生成（adapters/sync_skills.py），勿手改 -->
> **本命令的状态机取值**：阶段短名 `refactor`（写进 `history[].stage` 与 `last_phase_result.stage`）；下一跳 `pdlc-review`（写进 `next_step`，交接时提示）。
<!-- pdlc:meta-end -->
<!-- @include templates/prompts/state-update.md（已内联于下方，无需另读） -->
## 状态机更新（段四必须执行）

本命令完成主产出后，必须推进状态机文件 `docs/.pdlc-state/<feature-id>.json`。

### 用脚本推进，不要手写状态 JSON

> **脚本在哪**：本命令里写的 `scripts/…` 一律指**本 skill 目录**下的脚本——`<本 skill 目录>` 就是本 SKILL.md 所在的目录
> （Claude Code 会在开头告知 Base directory；其它工具里就是技能清单给出的 SKILL.md 路径去掉文件名）。命令在项目根执行，
> 所以要写成 `bash <本 skill 目录>/scripts/…`。项目里没有这些脚本，不要在项目里找；**找不到脚本就停下报错，绝不手写状态 JSON 或 `checks` 代替**。

```bash
bash <本 skill 目录>/scripts/pdlc-advance.sh <功能ID> --stage <本阶段短名> --next <下一跳命令名|null> \
  [--produced <产物路径，逗号分隔>] [--autonomous] [--decision "<确认点>=<所选默认>"]... \
  [--name <kebab-case>（状态文件还不存在时）] <项目根>
```

- 脚本是本 skill 自带的 `scripts/pdlc-advance.sh`。阶段短名与下一跳就是本命令正文里「本命令的状态机取值」那两个值；带了 `--autonomous` 就照传
- **检查由脚本自己跑**：它按阶段调用同目录的 `scripts/pdlc-checks.sh`（tdd 验红灯；impl / fix / refactor 跑 unit、coverage、lint；
  review 再加 e2e、perf、migration_lint；e2e 只跑 e2e；文档类阶段不跑），据此判 `ok`、整段写入 history 与 `last_phase_result`，
  写完调用 `scripts/pdlc-state-lint.sh` 体检。**不要**自己先写 `checks`，也不要挑检查项
- tdd 阶段的 `--produced` 必须列出写的测试文件：脚本记下它们的指纹，之后 impl / refactor / review 推进时比对。只有路径像测试的文件记指纹（`test/`、`tests/`、`spec/`、`__tests__/` 目录下，或 `*_test.*`、`*Test.*`、`*.spec.*` 这类文件名）；为了让红灯测试编译通过而写的空壳实现不记，实现阶段照常改；项目是 git 仓库时，工作区里改动过或新增、路径像测试却没列进 `--produced` 的文件，脚本也会一并记指纹并在 stderr 提示，但仍应自己列全
- **PRD、设计文档也记指纹**：脚本调用同目录的 `scripts/pdlc-docs.sh`，照它做出来的设计 / 测试 / 代码已经有了、文档又改了，就不推进。
  本阶段自己补了设计文档（实现时发现设计漏了一处、评审时补查询清单）→ 加 `--docs-changed "<补了什么、为什么>"`，`--autonomous` 下也可以；
  推进之后才改了措辞、错字：不用重跑刚才那一步，下一阶段收尾时带 `--docs-changed "<人给的理由>"` 就会以新内容为准；
  PRD 不许自己改，发现 PRD 有问题按「真需人判断」交还
- **PRD、设计文档别整篇写两遍**：需求和设计阶段，同一份文档里有两个 PDLC 追溯头就不推进；一级标题重复会提醒，看一眼是不是写重了
- **验收标准逐条对测试**：PRD 里带编号的，脚本调用同目录的 `scripts/pdlc-ac.sh` 核对，从 tdd 到 ship 每次都查；没有测试对应的点名、不推进
- 主动交还人类（命中人工点、评审有阻塞项、测试本身有矛盾等）→ 加 `--blocked "<原因>"`：脚本照跑检查、如实记录，但不推进，原因写进 `blocked_reason`
- `/pdlc-ship` 写 `ship_done`、`/pdlc-deploy` 写 `deploy_done` → 加 `--done`（只有这两个命令能用）

脚本的退出码决定怎么收尾：

| 退出码 | 含义 | 你要做的 |
|---|---|---|
| `0` | 已推进 | 交接里引用 stdout 那行 JSON（`checks`、`current_stage`、`next_step`） |
| `3` | 未推进：检查没过 / 红灯没验证 / 主动 block / tdd 写的测试被改 / PRD 或设计在下游做出来之后又改了、或整篇写了两遍 / 有验收标准没有测试对应 | 把 stdout 里的 `blocked_reason` 原样写进报告，按阻塞收尾。**不要为了让它推进去改测试或改检查命令**。原因里有「测试不稳定」的，脚本已经重跑核实过：不要自己再跑一遍碰运气，也不要因此去改业务代码，把点名的测试报给用户，交给 `/pdlc-fix` |
| `2` | 脚本跑不了（参数错、缺 jq、状态文件损坏） | 参数错就改正重跑；缺 jq 才手写：**先读本 skill 目录下的 `references/state-format.md`**，照里面的格式与「手写回退」一节写，并在报告里写明「状态机未经脚本写入」 |

> 退出码 `3` 且原因是「tdd 阶段写的测试被改动」：实现阶段不改测试。测试是否真的写错了（与设计 / PRD 矛盾），**只有人能判断**：
> - 交互模式：先把矛盾讲清楚、问人；人同意后再带 `--tests-changed "<理由>"` 重跑，理由记进 `auto_decisions`
> - `--autonomous`：没有人可问，**不要改测试**，带 `--blocked "<矛盾在哪>"` 收尾。自主模式下带 `--tests-changed` 脚本也不推进
> - 只是想把断言改严（原来的查不出问题）：两种模式都不用改原文件——恢复原样，把更严的断言写进**新的**测试文件
>
> 退出码 `3` 且原因是「文档在下游做出来之后又改了」：不是你这一步改的，就不要自己写 `--docs-changed`。交互模式把改了什么讲给人听：
> 需求真的变了用 `/pdlc-prd <功能ID> --change "<改了什么>"`，只是措辞才带人给的理由重跑；`--autonomous` 直接按阻塞收尾。
>
> 退出码 `3` 且原因是「验收标准没有测试对应」：补上真的验证那一条的测试再标编号，**不要只补标注凑数**，也不要把它改成「人工验证」绕过去。
>
> 项目开了 PDLC 护栏（`docs/00_standards/pdlc-hooks.yml`）时，用 Write / Edit 直接写状态文件会被拦下。

### 读状态文件时要知道的

- `last_phase_result` 是上一步的结果：`ok` 为 `false` 就是没推进，原因在 `blocked_reason`；`checks` 只来自真跑命令的退出码，`null` 是无法判定，`{}` 是这一阶段没有命令可跑
- ⛔ **`_done` 的含义是「已发布」，只由 `/pdlc-ship`（写 `ship_done`）与 `/pdlc-deploy`（写 `deploy_done`）写入。** 其它命令的 `current_stage` 一律是阶段短名；
  「评审通过、等待发布」是 `current_stage` 为 `review` 且 `next_step` 为 `pdlc-ship`
- 阶段短名不是命令名去掉 `pdlc-`：`pdlc-implement` 是 `impl`，`pdlc-prd` 是 `requirements`
- 其余字段的含义、手写时的格式：读本 skill 目录下的 `references/state-format.md`
<!-- @include-end templates/prompts/state-update.md -->
<!-- @include templates/prompts/handoff.md（已内联于下方，无需另读） -->
## 段四：交接（Handoff）

命令完成后必须输出以下格式的最终消息：

```
✅ <阶段名> 完成：<主要产出物路径>
📊 自检：<通过数>/<总数> 通过（若有未通过，附要点）
📦 状态快照：docs/.pdlc-state/<feature-id>.json
👉 下一步：/pdlc-<next_step>
   （如果有分叉）或 /pdlc-<alt>（条件：<选择依据>）
```

**规则：**
- 主流程命令（写状态机的命令；下一跳见正文里「本命令的状态机取值」）必须显式输出"下一步"，不可省略
- 工具型命令（Layer 3）可以没有 `next_step`，此时输出 `👉 下一步：（本次流程结束，无后续）`
- 分叉场景必须说明**选择条件**，例如"若需补充测试用例 → `/pdlc-tdd`；若测试已齐 → `/pdlc-review`"
<!-- @include-end templates/prompts/handoff.md -->
