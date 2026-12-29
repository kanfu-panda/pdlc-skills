---
name: pdlc-prd
description: 创建 PRD 文档（自动化生成 + 自检 + handoff）；功能做到一半需求要改时用 <功能ID> --change，列出影响、由人确认从哪一步重做
argument-hint: "<功能描述 | 已有需求文档路径> [--autonomous] | <功能ID> --change \"<改了什么>\""
allowed-tools: Read, Write, Edit, Glob, Grep, Bash
layer: 2
stage: requirements
produces:
  - docs/01_requirements/prd/<feature-id>-<feature-name>-prd.md
requires: []
next_step: pdlc-design
terminal_state: prd_done
---

# 创建 PRD 文档

根据用户提供的需求描述或已有需求文档，在 `docs/01_requirements/prd/` 目录下创建一份完整的 PRD（产品需求文档）。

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

## 先分流：新建还是需求变更

参数带 `--change`（功能做到一半，需求要改）→ 先读 `references/requirement-change.md`（在本 skill 目录下，和本文件同级的 `references/` 里），再按它做，**下面的段一～段四都不适用**。
参数是已有功能的 ID 却没带 `--change`，而且状态文件显示已经做过 PRD 之后的阶段 → 多半是想改需求：问一句，确认后同样按它做；`--autonomous` 下不问，停下说明。
其余情况从段一开始。

## 段一：生成 PRD

### 1.1 输入解析（必须执行）

从本命令的参数中判断输入类型：

1. **检测是否为文件路径**：匹配以下模式之一即视为文件输入：
   - 以 `/`、`./`、`../`、`~` 开头
   - 以 `.md`、`.txt`、`.docx`、`.pdf`、`.doc` 结尾
   - 包含 `docs/` 或 `requirements/` 路径片段
   - 是一个实际存在的文件路径

2. **文件输入处理**：
   - 读取文件内容（支持 Markdown、纯文本、PDF）
   - 若为飞书文档链接，通过飞书 API 获取
   - 从内容提取：功能名称、范围、用户故事、验收标准
   - **保留原文档核心内容**，仅补充和结构化，不重写
   - 在 PRD 中添加：`<!-- 来源文档: <原始路径> -->`

3. **文本输入处理**：先按下文「需求澄清」对照清单，描述太单薄时问一轮（`--autonomous` 下不问、把默认列进「待确认问题」），再推断功能需求

> **核心原则**：文件输入是「基于已有内容结构化」，文本输入是「从零生成」。

<!-- @include templates/prompts/clarify.md（已内联于下方，无需另读） -->
## 需求澄清（文字输入时，写 PRD 之前执行）

只对**文字输入**生效。输入是文件、已有 PRD 或功能ID 时跳过本节——已有文档按原文结构化，不再追问。

参数里的 `--autonomous` 是开关，不是需求的一部分：先把它剥掉，剩下的才是需求描述。

### 1. 对照清单打勾

逐项判断用户的描述里**有没有明说**——看的是「写了没有」，不是「能不能猜出来」：

| 项 | 算「明说」的样子 |
|---|---|
| 给谁用 | 点出了用户角色或使用场景 |
| 要做什么 | 点出了具体行为，不只是一个名词（「登录」不算，「用手机号收验证码登录」算） |
| 明确不做什么 | 划了边界 |
| 怎样算做完 | 给了可观察的结果或验收口径 |
| 有什么限制 | 技术栈、兼容、性能、时间等约束 |

**缺 3 项及以上 = 描述太单薄**，按下面第 2 或第 3 步处理；缺得更少就不问，直接写 PRD（缺的项按推断补，照常写进 PRD）。

### 2. 交互模式：问一轮

- 只问缺的项，**一次最多 3 个**，按「要做什么 → 怎样算做完 → 给谁用 → 明确不做什么 → 有什么限制」的先后挑
- 每个问题后面附上你推断的默认答案，用户回「按默认」或不答，就采纳默认
- **只问这一轮**：拿到回答就开始写，不追问第二轮
- 用户说「别问了 / 直接写」→ 全部按默认
- 问完仍是靠默认补上的项，写进 PRD「待确认问题」一节，状态标「待确认」

### 3. `--autonomous`：不问，把默认摆出来

- 不提问。缺的项按推断的默认写进 PRD
- PRD「待确认问题」一节逐条列出：缺的是哪一项、这次采用的默认、状态「待确认」
- 状态机本次 history 条目的 `auto_decisions[]` 每项追加一条：`{ "point": "需求澄清：<项>", "chose": "<采用的默认>", "at": "<ISO 8601>" }`
  ——推进时给状态推进脚本传 `--decision "需求澄清：<项>=<采用的默认>"`，每项一个
- 交接时把这几条列给人看
- **连「要做什么」都没有**（只有一个名词或一句口号）→ 这不是能安全默认的缺口：不分配功能ID、不写任何文件，
  末行输出哨兵 `<<<PDLC blocked reason="需求描述没有说要做什么">>>` 后结束，交还人类
<!-- @include-end templates/prompts/clarify.md -->

<!-- @include templates/prompts/split-prd.md（已内联于下方，无需另读） -->
## 需求太大：先建议分批（写 PRD 之前执行）

文字和文件输入都看；已有 PRD、功能ID、`--change` 跳过。先数一遍需求里要做的功能，并估一下验收标准有几条。
**功能超过 8 个，或验收标准估计超过 20 条** → 建议分批：一份 PRD 要等每条验收标准都有测试才能往下走，太大就会卡很久，评审也看不过来。

- **怎么分**：每批单独能上线、能验收；被别的批依赖的、价值最高的放第一批。列一张表：批次、包含的功能、依赖哪一批、为什么这么排
- **交互模式**：把表给人看，问一次「先做第一批，还是整份一起做」，推荐先做第一批（要澄清需求的，和澄清放在同一轮问）。
  人选分批 → 这份 PRD 只写第一批；其余批次原样列进 PRD「1.3 后续批次」，一条不漏，交接时给出下一批的 `/pdlc-prd` 命令。人选一起做 → 照常写，不再提
- **`--autonomous`**：**不自己砍范围**，整份照写；推进时带 `--decision "需求分批=未拆分（<N> 个功能），建议分 <M> 批"`，交接时把分批表给人看

没超过就不提。
<!-- @include-end templates/prompts/split-prd.md -->

### 1.2 功能ID分配

<!-- @include templates/prompts/feature-id.md（已内联于下方，无需另读） -->
## 功能ID分配（必须执行）

1. 获取当前日期与时分秒：`date +%Y%m%d`（如 `20260717`）、`date +%H%M%S`（如 `122801`）
2. 生成功能ID：`F<YYYYMMDD>-<HHMMSS>`（示例形如 `F20260717-122801`；用执行时的真实日期与时分秒）
3. **本地防撞**：若该 ID 已被占用（`docs/` 或 `docs/.pdlc-state/` 下已有同名前缀），重新读取 `date +%H%M%S` 重取（生成本身有耗时、通常已跨秒；若仍同秒则 `sleep 1` 后再读一次，**不手算时分秒**，天然处理跨天边界）
4. 从用户描述中提取功能名关键词（英文小写+连字符，如 `user-auth`）

**为什么用时分秒而非序号**：多人 / 多 AI 并行开发时，各自独立取「当日序号 max+1」会分到相同编号，合并时状态机文件同名冲突、只能手工重编号。改用创建时刻的 `HHMMSS`：各副本零协调也几乎不撞（仅同一秒创建才可能），合并时文件名互异、git 自动合并。旧的 `F<日期>-<NN>`（2 位序号）ID 仍然有效、可解析。

**注意**：日期与时分秒使用执行时的实际值，**严禁**复制示例值。
<!-- @include-end templates/prompts/feature-id.md -->

### 1.3 生成 PRD 文档

1. 阅读 本 skill 目录下的 `assets/prd-template.md` 获取模板格式
2. 阅读 `docs/00_standards/coding/` 获取编码规范（若存在；**查找未命中 → 在报告里提示 `consider /pdlc-standard add coding/<topic>`**）
3. 文件名格式：`<功能ID>-<功能名>-prd.md`
4. 文档顶部加 PDLC 追溯头：

<!-- @include templates/prompts/pdlc-trace.md（已内联于下方，无需另读） -->
## PDLC 追溯头（文档顶部必须包含）

每个带编号的文档必须以下列注释开头：

```
<!-- PDLC-TRACE -->
<!-- 功能ID: <F/B 开头的 ID> -->
<!-- 功能名称: <kebab-case 名> -->
<!-- 阶段: <requirements | design | tdd | impl | review | e2e | ship | deploy | retro> -->
<!-- 前置文档: <上一阶段文档路径 | 无> -->
<!-- 创建时间: <执行时的实际 ISO 8601 时间戳> -->
<!-- 关系: <type=id; ... | 整行省略> -->
```

**严禁**把占位符（`<...>`）或示例日期原样写入实际文档。必须用真实值替换。

**关系行（RFC#6，可选）**：表达 feature 间关系链。无关系时**整行省略**（保持旧文档有效）。语法 `type=id` 对，多 id 用 `,` 分隔、多对用 `; ` 分隔，例：`<!-- 关系: extends=F20260510-100000; depends_on=F20260501-090000 -->`。6 种类型：`extends` / `depends_on` / `supersedes` / `resolves`（有向）与 `conflicts_with` / `relates_to`（对称）。
<!-- @include-end templates/prompts/pdlc-trace.md -->

5. 文档必须包含：背景与目标、目标用户、功能需求（含优先级）、非功能需求、验收标准（按下面的写法编号）

<!-- @include templates/prompts/ac-prd.md（已内联于下方，无需另读） -->
## 验收标准：每条一行，带编号

写在 PRD 的「验收标准」一节，功能列表的「验收标准」一列只填编号：

```markdown
- AC-1：满 100 元减 10 元，满 99.99 元不减
- AC-2：优惠后金额保留两位小数，四舍五入
- AC-3：下单、付款、看到优惠明细整条走通（E2E）
- AC-4：优惠标签在列表页醒目（人工验证：主观判断，由产品确认）
```

- 编号只写 `AC-<数字>`，不写 `AC-1.1`、`AC1`。**定了就不重排**；删掉的编号不再用，新增的接着往后编
- 一条只说一件能判断对错的事；两件事拆成两条。整份 PRD 统一编号（几个用户故事接着往下编）。每条都要有编号，同一个列表里不夹没编号的条目，补充说明缩进到那一条下面
- **（E2E）**：只有端到端测试才验得了的才标。评审前先不要求有测试，评审时必须有
- **（人工验证：<理由>）**：确实没法写自动测试的才标，理由必填。先想能不能换成可度量的说法（「响应快」→「P95 ≤ 300ms」）。
  `--autonomous` 下**不能标**，标了脚本不推进：改写成能测的，实在不能的写进「待确认问题」，不列成验收标准；已经记下的条目也不能自己删

推进状态时脚本会记下这些编号，之后写测试、实现、评审、发版都逐条核对有没有测试对应；编号重复、写法认不出、有一条漏了编号，这一步就不推进，按 `blocked_reason` 改好 PRD 重跑。
<!-- @include-end templates/prompts/ac-prd.md -->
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
7. 用户故事使用标准格式："作为[角色]，我希望[功能]，以便[收益]"

### 1.4 关系检测（RFC#6）

从输入检测 feature 关系信号：

1. **关键词扫描**：输入含「基于 / 扩展 / 增强 / based on / extends / 依赖 / 替代 / 修复缺陷」等 → 存在关系
2. **扫描现有 feature**：读 `docs/.pdlc-state/*.json` 列已有 feature 名，判断本 PRD 是否 extends/depends_on 其一
3. **填 §6.1 关系表**：识别到的关系填入模板「6.1 关系」表（类型/目标ID/目标名/原因）。无则留空
4. 识别到关系 → 填表之前先读本 skill 目录下的 `references/relations.md`（六种类型的语义、方向、写在哪几处）；没有关系就不用读

> Phase 2：本步从"被动检测"升级为"主动提示用户确认关系"。

### 1.5 核心流程挂钩（若项目已启用质量闸门）

若存在 `docs/00_standards/quality-targets.yml`：本 PRD 里标为 **P0 / P1** 的流程，
逐条比对该文件的 `core_flows`，**在 handoff 里提示补齐**尚未收录的流程及其 E2E 映射。

> 为什么在这里提示：`core_flows` 清单若靠"事后有人记得改"来维护必然腐烂，
> 而腐烂的清单会让质量报告产出 **false-green**（新增核心流没进清单 → 覆盖矩阵照样全绿）。
> PRD 是这些流程的**上游真源**，在产出时就挂钩，比事后补救可靠。
> `/pdlc-quality` 每次运行还会再做一次强制对账兜底。

## 段二：自检（强制）

<!-- @include templates/prompts/self-audit.md（已内联于下方，无需另读） -->
## 段二：自检（强制）

重新阅读本次产出物，按质量关卡清单逐项检查。勾选已通过，标注未通过原因。

> **注意**：自检清单的具体内容由各命令自行定义，本片段只规定结构。

## 段三：修复（单次，不递归）

针对自检段标注为未通过的项：

- **可自动修复**：直接修复（如补缺字段、修正格式、补齐缺失段落）
- **修复后回验**：再次运行自检，确认被修复项现在通过
- **无法自动修复**：记录到自审报告，不再尝试，流程继续

⚠️ 单次修复原则：若一轮修复后仍有项未通过，**不再递归修复**，防止死循环。
<!-- @include-end templates/prompts/self-audit.md -->

### PRD 自检清单（必须全部检查）

**完整性**：
- [ ] 背景与目标：清晰说明为什么做、业务价值是什么
- [ ] 目标用户：至少一类用户角色定义明确
- [ ] 用户故事：≥ 3 条且符合标准格式
- [ ] 功能清单：每条有 P0/P1/P2 优先级标注
- [ ] 验收标准：可度量、可验证（有具体数值或明确通过/不通过条件），每条一行、带 `AC-<数字>` 编号，功能列表里引用的编号都有对应的一行
- [ ] 非功能需求：至少覆盖性能、安全、可用性中的两项
- [ ] 性能写成可验证的数字：关键路径的响应时间（如「P95 ≤ 300ms」）与数据量级（如「单用户订单 1 万、总量千万」），或写明「不涉及：<理由>」；
      「响应要快」「性能良好」不算写了。`--autonomous` 下用户没给数字时，按同类功能给一个默认值并记成自动决策，不要留空
- [ ] 需求澄清：文字输入时已对照澄清清单；靠默认补上的项都列进了「待确认问题」，状态为「待确认」

**一致性**：
- [ ] PDLC 追溯头所有字段齐全且日期是今天实际日期
- [ ] 功能ID 格式正确（F<YYYYMMDD>-<HHMMSS>，兼容旧 F<日期>-<NN>）
- [ ] 文件路径符合规范

## 段三：修复（单次，不递归）

<!-- @include templates/prompts/loop-prevention.md（已内联于下方，无需另读） -->
## 防循环规则

本命令所有的自检-修复循环均受以下约束：

1. **单次检查**：同一个自检清单在本次命令执行中只跑一次（起始 + 修复后验证共两次读）
2. **单次修复**：发现的问题只尝试修复一轮
3. **不递归**：修复后不再重新触发自检的全量重跑
4. **失败降级**：无法自动修复的问题 → 记录到自审报告 → 流程继续 → 最终报告标注待人工处理

这是为了防止 agent 在"修完再查、查完再修"的往返中陷入死循环。
<!-- @include-end templates/prompts/loop-prevention.md -->

针对自检清单中未通过项：
- 可自动修复 → 直接补齐/修正
- 修复后再读一遍确认修复项现在通过
- 无法自动修复 → 记录到自审报告，继续段四

## 段四：更新状态机 + 交接

<!-- pdlc:meta 由 frontmatter 生成（adapters/sync_skills.py），勿手改 -->
> **本命令的状态机取值**：阶段短名 `requirements`（写进 `history[].stage` 与 `last_phase_result.stage`）；下一跳 `pdlc-design`（写进 `next_step`，交接时提示）。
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

**本阶段状态机更新**：`bash scripts/pdlc-advance.sh <功能ID> --stage requirements --next pdlc-design --name <功能名> --produced docs/01_requirements/prd/<...>-prd.md --self-audit <通过>,<未通过>,<需人工> <项目根>`
（新建功能时带 `--name`；`--autonomous` 照传，需求澄清补的默认项各传一个 `--decision "需求澄清：<项>=<采用的默认>"`）。
文档类阶段不跑检查；要交还人类时加 `--blocked "<原因>"`，脚本不推进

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

**本命令的 handoff 输出：**

```
✅ PRD 已创建：docs/01_requirements/prd/<feature-id>-<feature-name>-prd.md
📊 自检：<pass>/<total> 通过
📦 状态快照：docs/.pdlc-state/<feature-id>.json
👉 下一步：/pdlc-design <feature-id>
```

---

**目标需求**: $ARGUMENTS
