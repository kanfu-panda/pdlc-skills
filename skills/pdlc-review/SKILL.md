---
name: pdlc-review
description: 代码评审（对照设计、自动修复、跑 check、判定能否发布）或文档评审（PRD / 设计 / 测试计划，不写状态机）
argument-hint: "<功能ID | PR 描述>"
allowed-tools: Read, Write, Edit, Glob, Grep, Bash
layer: 2
stage: review
produces:
  - docs/07_reviews/**
requires: []
next_step: pdlc-ship
terminal_state: review_done
recommended_model: sonnet
recommended_effort: medium
---

# 代码评审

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
<!-- @include templates/prompts/noninteractive.md（已内联于下方，无需另读） -->
## 非交互模式（`--autonomous`）

若本命令的参数含 `--autonomous`，本命令进入**无人值守**模式，按以下规则处理原本需要人应答的交互点。**参数是唯一真源**：不带 `--autonomous` 即为交互模式，一切照旧正常询问用户；绝不回读状态机 `run_mode` 兜底（「掉出 autonomous」是安全的失败方向）。

1. **流程性确认**（如「测试已绿是否继续」「是否覆盖已有文件」）→ **不询问**，按预设默认前进，并把决策追加到状态机 `history[].auto_decisions[]`
   （写状态机的命令：推进时给状态推进脚本传 `--decision "<确认点描述>=<所选默认>"`，可重复；脚本写成下面的样子）：
   ```json
   { "point": "<确认点描述>", "chose": "<所选默认>", "at": "<ISO 8601>" }
   ```
2. **真需人判断**（PRD 关键取舍、评审「需人工确认」项、真实循环依赖、**测试与设计 / PRD 矛盾**等无法安全默认的点）→ **不猜**。
   改测试、改检查命令让它变绿，永远不是「流程性默认」，不能记成 `--decision`：
   - `current_stage` 保持不变（不推进）
   - 写 `last_phase_result.ok = false` 且 `blocked_reason = "<原因>"`（写状态机的命令：给状态推进脚本传 `--blocked "<原因>"`）
   - 末行输出哨兵：`<<<PDLC blocked reason="<原因>">>>`
   - 立即结束命令，交还人类
   - **守卫拦截也走这一条**：前置守卫（缺设计文档、缺测试、测试没红等）在 `--autonomous` 下拦住本命令时，
     不能只输出 ⛔ 就停——同样写 `ok=false` + `blocked_reason`（写明哪条守卫、缺什么）并输出哨兵。
     否则状态机里仍是上一阶段的 `ok=true`，循环驱动只看到 `current_stage` 没动，会把「被拦」误报成「卡住」，真实原因丢失。
3. **破坏性操作**（发布 / 部署 / 打 tag / 触发 CI / DROP / force-push 等不可逆·外发操作）→ `--autonomous` **无效**，仍必须人工显式确认。
4. **顺手的 sidecar 产物**（如缺失时创建 `CHANGELOG.md`、补全文档 PDLC-TRACE 的创建时间等本阶段职责内、可安全默认的辅助改动）→ 视为流程性默认，**直接做并记入 `auto_decisions[]`**；这类改动不新增外部副作用，不属破坏性操作。

> 进入 autonomous 模式时，在状态机顶层写 `run_mode: "autonomous"` 仅供留痕（复盘区分人工 vs 循环产出）。
<!-- @include-end templates/prompts/noninteractive.md -->

对指定的服务或应用进行全面的代码评审。

## 先分流：代码评审还是文档评审

- 评审对象是**文档**（参数是 `.md` 等文档路径，或明说评审 PRD / 设计 / 测试计划 / 部署手册）→ 直接跳到下文「文档评审」一节。
  **文档评审不写状态机**：它是阶段内的质量关卡，不是主链路上的一个阶段——写了会把功能的 `current_stage` 改成 `review`、`next_step` 改成 `pdlc-ship`，等于宣称代码已评审。下文的代码评审守卫也不适用
- 其余（功能ID、缺陷ID、服务 / 模块名）→ **代码评审**，从下面的前置检查开始

## PDLC 前置检查（必须执行，不可跳过）

1. 从用户输入中提取功能 ID 或功能名称关键词。输入是缺陷 ID（`B` 开头，`/pdlc-fix` 的下一跳）时，
   读 `docs/.pdlc-state/<缺陷ID>.json` 与 `docs/04_testing/defects/` 下对应的缺陷报告，评审对象是这次修复改动的代码
2. **检查实现代码是否存在**：在项目的源码目录下搜索与该功能相关的源代码文件（非测试文件）。源码目录按项目实际布局确定
   （如 `src/`、`app/`、`lib/`、`backend/`、`frontend/`、`packages/*/` 等），不要只看某一种布局；
   已有状态机时，优先看其 history 里 `impl` / `fix` 阶段记下的 `produced` 路径
3. **检查测试是否通过**：找到对应的测试代码并运行，确认测试处于**绿灯状态**（全部通过）
4. **未找到实现代码** → 输出以下信息后**立即停止，不继续执行**：
   ```
   ⛔ PDLC 守卫：未找到与「<功能名>」相关的实现代码。
   评审必须基于已有的代码实现。请先运行：
   👉 /pdlc-implement <目标>
   ```
5. **测试未通过** → 输出以下信息后**立即停止，不继续执行**：
   ```
   ⛔ PDLC 守卫：「<功能名>」的测试未全部通过，无法进行评审。
   请先确保所有测试通过后再提交评审：
   👉 /pdlc-implement <目标>（修复失败的测试）
   ```
6. **检查通过** → 确定功能ID（输入即 ID 时直接用；否则从相关设计文档或 PRD 中提取；缺陷修复用缺陷ID），继续执行

## 评审流程

1. **阅读设计文档**: 先阅读 `docs/02_design/` 对应子目录下的相关设计文档
   - 有分批评审记录（`docs/07_reviews/code/<功能ID>-*-batch-review.md`，实现阶段按任务分批时写的）→ 一并读：
     「已修复」的不重复报；「待最终评审」的每一项都要在本次评审里处理——修掉，或写进报告的需人工处理表，不能悄悄漏掉
2. **阅读编码规范**: 阅读 `docs/00_standards/coding/` 目录了解编码规范（未命中 → 报告里提示 `consider /pdlc-standard add coding/<topic>`）
3. **检查代码实现**: 对照设计文档逐一检查实现是否符合
4. **检查测试覆盖**: 确认测试是否充分覆盖
5. **代码质量自动检查与修复**（必须执行）：
   - 按 `/pdlc-lint check` 逻辑运行项目 lint 工具
   - 若存在可自动修复的问题，按 `/pdlc-lint fix` 逻辑自动修复
   - 记录修复前后的问题数变化

## 评审检查项（逐项检查，发现问题立即修复）

**先判断适用性**：下面的清单按 Web 服务写成，不是每个项目都有接口、数据库或页面。
开始前按项目类型（Web 服务 / CLI 工具 / 库 / 桌面应用 / 数据脚本等）与本次改动范围，逐项判断是否适用：

- 适用 → 正常检查，勾选 `[x]` 或记为问题
- 不适用 → 标 `[—] 不适用：<一句话理由>`（如「无 HTTP 接口」「本次改动不涉及数据库」）。不适用项**不算未通过**，也不进自动修复
- 拿不准是否适用 → 按适用检查

### 设计一致性（对照设计文档）
- [ ] 每个 API 接口的 URL、方法、参数是否与设计文档一致
- [ ] 数据库表结构、字段名、类型是否与 DB 设计一致
- [ ] 响应格式是否符合项目约定的统一格式（以设计文档 / 编码规范为准，如 `{ code, message, data }`）

### 代码质量
- [ ] 命名是否规范（变量/函数/类遵循项目命名约定）
- [ ] 是否有重复代码可提取为公共方法
- [ ] 错误处理是否合理（不吞异常、不用空 catch、有意义的错误信息）
- [ ] 日志是否充分（关键操作有日志、不打印敏感信息）

### 安全检查
- [ ] SQL 注入：按下方「SQL 注入：按语言搜拼接点」搜本次改动的文件，每个命中写 `文件:行` 和判定（已参数化 / 标识符有白名单，写出白名单位置 / 常量拼接）。不凭「用了 ORM」判定没有注入
- [ ] XSS：用户输入是否转义后再输出
- [ ] 权限控制：接口是否有鉴权，敏感操作是否有权限校验
- [ ] 敏感数据：密码是否加密存储、Token 是否有过期机制、日志不含敏感字段

### 性能检查
- [ ] N+1：改动里返回列表、批量处理、循环取关联数据的每条路径，都有 SQL 条数断言测试（含「条数大于 0」这一条，防止计数器挂错对象永远数到 0）且本次真跑通过——报告里写出测试位置（`文件:行`），
  不凭读代码判断「没有 N+1」。缺测试就按下方「SQL 条数断言」补上（自动修复）；测试计划里标「未覆盖」的，记为严重级需人工处理。
  跑测试时开着 ORM 的语句日志的，可再交给 `bash <本 skill 目录>/scripts/pdlc-sqllog.sh <日志>` 作旁证：`scripts/pdlc-sqllog.sh` 退出 1 的嫌疑逐条写进报告并处理，退出 3 写「无法判定」——它只是旁证，不代替条数断言测试
- [ ] 索引：改动新增或修改的查询都在设计「查询清单」里，且写了用到的索引或不需要的理由；清单外的新查询补进清单。
  有能连的测试库时，把这些查询的 EXPLAIN 导成 JSON（MySQL `EXPLAIN FORMAT=JSON …`，PostgreSQL `EXPLAIN (ANALYZE, FORMAT JSON) …`——ANALYZE 会真执行，写语句包在 `BEGIN … ROLLBACK` 里，
  每条一个文件；MySQL 带关联的查询在 EXPLAIN 之后紧接着执行 `SHOW WARNINGS`，输出另存一个文件），跑 `bash <本 skill 目录>/scripts/pdlc-explain.sh <文件>...`，
  退出码写进报告：0 通过，1 有大表全表扫描、整段扫描索引、大排序或 `SHOW WARNINGS` 报 1739（关联列类型或字符集不一致，索引用不上）（按问题处理），
  3 无法判定（**不是通过**，写明原因）。输出里的「关联诊断」（关联列缺索引、类型转换、可能扇出、关联后才排序）和「写法诊断」（列上套函数、前导通配 LIKE、OR 跨列、
  相关子查询、深分页、嵌套循环反复扫内层）逐条照抄进报告，每条写怎么处理或为什么可以不处理——它们只是提示，不单独决定退出码，但不能略过。`scripts/pdlc-explain.sh` 只读这些文件、不连库；没有测试库就写「未跑 EXPLAIN：<原因>」
- [ ] 锁：改动新增了 `SELECT … FOR UPDATE`、按非主键条件的批量 `UPDATE` / `DELETE`，或在事务里调了外部服务时，核对加锁顺序是否一致、条件列是否有索引、外部调用是否在事务外。
  测试里复现过死锁或锁等待的，把 MySQL `SHOW ENGINE INNODB STATUS\G` 或 PostgreSQL 服务器日志交给 `bash <本 skill 目录>/scripts/pdlc-locks.sh <文件>`，建议逐条写进报告（`scripts/pdlc-locks.sh` 只读文件、不连库，退出 3 是认不出格式，不是没问题）
- [ ] 性能预算：收尾检查的 `perf_pass` 红了，先看同一轮里没超预算的场景是不是也一起变慢（和上一份质量报告或上一次评审记录里的同名场景比）。
  一半以上比上次慢到 1.5 倍以上 → 多半是机器上同时跑着别的重活，报告里写「疑似环境噪声」和倍数，机器空闲时用同一命令重跑、两次结果都写进报告；
  只有超预算的那几条变慢 → 按真的退步处理。**不要为了让它变绿去调阈值、预算或测量场景**
- [ ] 迁移：改动里有数据库迁移文件时，逐个对照下方「迁移安全清单」，报告里写出每个文件命中了哪几行、怎么处理的；
  配了 `migration_lint` 的，收尾检查会跑它（`migration_safe`），红了不能判评审通过
- [ ] 列表接口是否有分页
- [ ] 大数据量操作是否有批处理

### 接口兼容与调用可靠性
- [ ] 接口兼容：改动碰到已有接口（HTTP、RPC、消息体、公开库方法）时，按下方「接口兼容检查」与基线逐项比，报告里写基线和对照表。只新增接口的写「不涉及：全是新接口」；找不到基线写「无法判定」并列进需人工处理
- [ ] 超时与重试：按下方「调用可靠性检查」搜出改动里每个对外调用，写 `文件:行`、超时是多少、会不会重试、重复执行有没有事
- [ ] 幂等：每个写入口、消息消费者、回调、定时任务都写出靠什么挡住第二次；「先查再插」不算
- [ ] 事务边界：写了两处以上的方法有没有事务，事务里有没有外部调用，有没有看着有、其实没生效的事务

### 测试完备性
- [ ] 单元测试覆盖率是否达标（覆盖率达标线**以项目配置为准**：优先取 `docs/00_standards/test-commands.yml` 的 coverage 命令阈值参数（那才是强制点，退出码即判定），其次 `quality-targets.yml`；两者都没有时按 >= 80% 兜底。）
- [ ] 核心业务路径是否有完整的测试
- [ ] CHANGELOG 是否已更新

## 自动修复（评审中发现的问题，能修则修）

对以下类型的问题**直接修复代码，不仅仅记录**（只修适用项里发现的问题——标为不适用的检查项，一律不据此改代码；
例如项目没有列表接口，就不会去「补分页」）：

1. **lint 问题**：运行 lint fix 自动修复格式、规范问题
2. **命名不规范**：自动重命名为符合项目约定的名称
3. **缺失错误处理**：自动补充 try-catch / 错误码返回
4. **缺失日志**：在关键操作处自动添加日志语句
5. **SQL 注入风险**：拼进去的是值 → 改写为参数化查询；拼的是标识符（排序列、表名）→ 拼之前补白名单。改动超出本路径的，记为严重级需人工处理
6. **XSS 风险**：自动添加输出转义
7. **缺失分页**：新接口自动补充分页逻辑；已有接口补分页会让旧调用方少拿数据，不自动改，列进需人工处理
8. **缺失 SQL 条数断言**：按下方「SQL 条数断言」补测试。补上后若是红的（确实有 N+1），改成批量取（`IN (…)` / JOIN / ORM 的预加载）；
   改动超出本路径的，回滚这次修改、保留红的测试，记为严重级需人工处理——**不删测试换绿灯**
9. **顺手改名、误删造成的接口破坏**：恢复旧字段 / 旧路径 / 旧方法名，新旧并存；权限、校验、状态码、默认值、分页、枚举的变化不自动改回，按「接口兼容检查」的判定走
10. **事务与超时**：按「调用可靠性检查」的「怎么处理」一节，只修那里列出的几种；其余写进需人工处理
11. **缺失 CHANGELOG**：自动追加变更条目。条目格式 `- <简要描述>（<功能ID 或缺陷ID>）`；`[未发布]` 里已有同一 ID 的条目就不再追加（`/pdlc-ship` 按 ID 去重）

**不可自动修复的问题**（记录到评审报告，标记为需人工处理）：
- 架构层面的设计问题
- 业务逻辑的正确性争议
- 需要重大重构的性能问题

没自动修复的问题分两张表写，**按严重程度分流，不靠感觉**：阻塞 / 严重 / 一般 → 「需人工处理」表；建议级 → 「改进建议」表。
评审总结里的「需人工处理：X 项」只数前一张表——两张表混在一起，就会出现「需人工处理 0 项」底下却列着几条的报告，读的人不知道该信哪个。

## 评审报告生成

> ⚠️ **必须创建文件，不可仅在对话中输出。**

**【必须创建文件】** 在 `docs/07_reviews/code/` 下创建评审记录：
- **文件名格式**: `<功能ID>-<功能名>-review.md`（如 `F20260326-090000-user-auth-review.md`）
- **文档顶部必须包含 PDLC 追溯头**：
  ```
  <!-- PDLC-TRACE -->
  <!-- 功能ID: F20260326-090000 -->
  <!-- 功能名称: user-auth -->
  <!-- 阶段: 评审 -->
  <!-- 前置文档: docs/02_design/api/F20260326-090000-user-auth-api.md -->
  <!-- 创建时间: 2026-03-26T10:30:00 -->
  ```
- **报告内容格式**：
  ```markdown
  ## 评审总结
  - 评审时间：<ISO 8601>
  - 评审范围：<涉及的文件数和代码行数>
  - 问题总数：X 项（阻塞: X / 严重: X / 一般: X / 建议: X）
  - 自动修复：X 项
  - 需人工处理：X 项（只数下面「需人工处理」表的行数）
  - 改进建议：X 项（只记录，不计入需人工处理，不影响能否发布）

  ## 自动修复记录
  | # | 问题类型 | 文件 | 修复内容 |
  |---|---------|------|---------|
  | 1 | lint | src/xxx.ts | 修复 XX 规则违规 |

  ## 需人工处理
  | # | 严重程度 | 问题描述 | 处理方案 |
  |---|---------|---------|---------|
  | 1 | 阻塞 | XXX | XXX |

  ## 改进建议
  | # | 问题描述 | 建议 | 何时值得做 |
  |---|---------|------|-----------|
  | 1 | XXX | XXX | <触发条件，如「单表到百万行」> |

  ## 评审检查项结论
  - [x] 设计一致性：通过
  - [x] 代码质量：通过（X 项已自动修复）
  - [ ] 安全检查：X 项需人工确认
  - [—] 性能检查：不适用（<理由>）
  - [x] 接口兼容：基线 <tag 或提交>，碰到 X 个已有接口，破坏性变更 X 处（对照表附后）
  - [x] 调用可靠性：超时 / 重试 / 幂等 / 事务边界各一句结论
  ```

6. **修复后验证**：自动修复完成后，重新运行全部测试（命令取自 `docs/00_standards/test-commands.yml`），确认修复未引入新问题
   - 测试通过 → 评审完成
   - 测试失败 → 回滚修复，将问题标记为需人工处理
   - **`checks` 不手写**：收尾的 `scripts/pdlc-advance.sh` 会跑 unit、coverage、lint、e2e、perf、migration_lint 并写入（`e2e`、`perf`、`migration_lint` 没配置时为 `null`，不影响 `ok`）；
     退出码三态语义与「命令跑不了 = yml 过期信号」见下方 check 命令规则
7. **收尾判定**（交互与 `--autonomous` 一致——「评审通过」只有一个定义）：
   - 「需人工处理/需人工确认」表中存在**阻塞级**项 → 不推进：`bash scripts/pdlc-advance.sh <功能ID> --stage review --next pdlc-ship --blocked "评审存在阻塞级待人工项" <项目根>`；
     `--autonomous` 下另输出 blocked 哨兵交还人类。交互模式下可以把阻塞项列给用户：用户当场明确放行的，在评审报告里记「人工放行：<项> · <理由>」后不再算阻塞
   - 仅有非阻塞级人工项 → 记录在案，`bash scripts/pdlc-advance.sh <功能ID> --stage review --next pdlc-ship --produced <评审报告> <项目根>`：
     检查全过才推进到 `review → pdlc-ship`（评审通过即此状态，不写任何 `_done`）；检查红了脚本不推进，按阻塞收尾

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
- 问题按严重程度分级：阻塞 / 严重 / 一般 / 建议
- **能修的问题直接修复**，不仅仅指出问题
- 修复后必须验证测试仍然通过

评审目标: $ARGUMENTS

<!-- @include templates/prompts/query-count.md（已内联于下方，无需另读） -->
## SQL 条数断言（改动读写数据库时）

N+1 在开发数据上看不出来：10 行数据多跑 10 条查询，测试照样绿，上线遇到 10 万行才慢。所以不靠评审时「看一眼有没有 N+1」，
而是写一条**会因 N+1 变红**的测试。

**哪些路径要写**：返回列表、批量处理、或要带出关联数据（如「订单列表带出商品名」）的路径——设计文档「查询清单」里标为「常数」的每一条都要有。
**要不要写只看路径本身，不看设计或 PRD 有没有提**：没有查询清单（`--lite`、老项目的设计）、PRD 没写性能，照样要写——
「设计未要求条数约束」不是不写的理由，没人提性能正是 N+1 漏掉的原因。tdd 阶段按接口判断（返回列表、批量就算），评审阶段按改动里的数据访问代码判断。
只按主键取一行的路径不用写；「不涉及」只用于功能根本不读写数据库。

**怎么写（与语言、数据库无关）**：

1. 准备 N 行数据（如 N=5），调用被测路径，记下执行的 SQL 条数 `c1`
2. 再准备到 2N 行，调用一次，记下 `c2`
3. 断言 `c1 == c2`——条数不随数据量增长。能确定具体条数时，再断言等于设计写的条数（如 1 条或 2 条）
4. 断言 `c1 > 0`——证明计数器真的数到了。计数器挂错了对象时（被测代码用的是另一个连接池、引擎或 DataSource），
   两次都是 0，`c1 == c2` 永远成立，这条测试就成了永远绿的假测试。设计上本来就是 0 条查询的路径，
   同一个测试文件里要另有一条用同一个计数器、断言数到 `> 0` 的用例

断言的是**条数**，不是耗时：条数在任何机器上都稳定，耗时不稳定。

**条数对了不等于快**：把 N+1 改成一条 `JOIN … GROUP BY … LIMIT` 后条数成了常数，但这种写法会先把全表聚合完再取一页
（2000 个用户只取 20 个，每次照样扫 5 万行订单），条数断言照样是绿的。分页的列表先取出这一页，再关联或用子查询计数；
改写后对这条语句跑一次 EXPLAIN，看有没有大表全表扫描。

**计数器挂在被测代码真正用的连接上**：直接调服务函数、把测试会话传进去时，挂在这个会话的连接上即可；
通过 HTTP 调接口时，应用往往用自己的连接池，挂在测试会话上数不到，要挂到应用的那个引擎 / DataSource 上。

**怎么数**：用项目已有的手段，没有再挑最轻的一种。常见做法（只是示例，以项目技术栈为准）：

| 技术栈 | 计数手段 |
|---|---|
| Java · Hibernate / JPA | `Statistics.getPrepareStatementCount()`（开 `hibernate.generate_statistics`），或 datasource-proxy 的 `QueryCountHolder` |
| Java · MyBatis / JDBC | datasource-proxy 包一层 `DataSource` 计数，或 MyBatis 拦截器 |
| Python · Django | `assertNumQueries` / `CaptureQueriesContext` |
| Python · SQLAlchemy | `event.listen(engine, "before_cursor_execute", …)` 计数；异步引擎挂在 `async_engine.sync_engine` 上（`AsyncEngine` 本身不支持事件） |
| Go · database/sql | 包一层 driver（如 sqlhooks）计数，或 sqlmock 按条声明期望 |
| Rust · sqlx / diesel | sqlx 用 `tracing` 订阅查询事件计数；diesel 2.2+ 用 `Instrumentation` |
| Node · Prisma / knex | Prisma `$on('query')`；knex 的 `query` 事件 |
| 都不方便 | 测试库开语句日志（MySQL `general_log`，PostgreSQL `log_statement = 'all'`），按行数统计 |

**数不了时**：项目里确实没办法在测试中计数（如没有测试库）→ 不要写一个永远绿的假测试。在测试计划的「SQL 条数断言」表里
把这条路径写成「未覆盖：<原因>」，评审会看到它。
<!-- @include-end templates/prompts/query-count.md -->

<!-- @include templates/prompts/sql-injection.md（已内联于下方，无需另读） -->
## SQL 注入：按语言搜拼接点

「用了 ORM」不等于没有注入：每个 ORM 都留了把字符串原样拼进 SQL 的口子。不凭读代码的印象下结论，按技术栈搜一遍
（评审搜本次改动的文件，安全审计搜整个模块），**每个命中逐条判定**，报告里写 `文件:行` 和判定结果。

| 技术栈 | 原样拼进 SQL 的写法 |
|---|---|
| Java · MyBatis XML | `${…}`（`#{…}` 才是参数） |
| Java · MyBatis 注解 / Provider | `@Select` / `@Update` / `@Insert` / `@Delete` 字符串里的 `${…}`；`@SelectProvider` 等 Provider 类里用 `+` 拼参数 |
| Java · MyBatis-Plus | `last(…)`、`inSql(…)`、`exists(…)` 的字符串；`apply(…)` / `having(…)` 里直接拼值（用 `{0}` 占位的是参数，安全）；`orderBy*` 和分页 `OrderItem` 的列名来自请求 |
| Java · JPA / Hibernate | `createQuery(…)` / `createNativeQuery(…)` / `@Query(…)` 里用 `+` 或 `String.format` 拼变量 |
| Java · JDBC / JdbcTemplate | `Statement.execute*`、`jdbcTemplate.query*` / `update` 的 SQL 参数是拼出来的 |
| Python | `execute(f"…")`、`execute("…" % …)`、`.format(` 拼进 SQL；Django `raw(` / `extra(` / `RawSQL(`；SQLAlchemy `text(f"…")` |
| Go | `fmt.Sprintf` 的结果传给 `Query` / `Exec` / `QueryRow`；GORM `Where(fmt.Sprintf(…))`、`Where("… '" + x + "'")`、`Raw(` 拼接、`Order(` 用请求参数 |
| Rust | `format!` 的结果传给 `sqlx::query(` / `query_as(`（`query!` 宏编译期检查，安全）；diesel `sql_query(format!(…))` |
| Node / TS | 模板字符串拼好再传给 `query(`；Prisma `$queryRawUnsafe` / `$executeRawUnsafe`（带标签模板的 `$queryRaw` 是参数化）；Sequelize `literal(`、knex `raw(` 里拼接 |

搜法示例（`<目录>` 换成要查的范围；只为找出候选）：

```bash
grep -rn --include='*.xml' '\${' <目录>                       # MyBatis XML
grep -rn --include='*.java' '\${' <目录>                      # MyBatis 注解（@Value("${…}") 是 Spring 配置占位符，跳过）
grep -rnE '\.(last|inSql|exists|apply|having|orderBy(Asc|Desc)?)\(' --include='*.java' <目录>   # MyBatis-Plus
grep -rnE '(createQuery|createNativeQuery|@Query)\(' --include='*.java' <目录>                  # JPA / Hibernate
grep -rnE '(createStatement|jdbcTemplate\.(query|update|execute))' --include='*.java' <目录>    # JDBC
grep -rnE "execute\(f[\"']|execute\([^)]*%|\.format\(|\.raw\(|\.extra\(|RawSQL\(|text\(f[\"']" --include='*.py' <目录>
grep -rnE 'Sprintf\(|\.(Where|Raw|Order|Exec)\(' --include='*.go' <目录>
grep -rnE 'query(_as)?\(&?format!|sql_query\(&?format!' --include='*.rs' <目录>
grep -rnE 'query\(`|RawUnsafe\(|literal\(|\.raw\(' --include='*.ts' --include='*.js' <目录>
```

命中不等于注入，没命中也不等于安全（Provider 类、拼 SQL 的工具方法要顺着调用链看）。每个命中按拼进去的是什么判定：

- **用户可控的值**（请求参数、表单、消息内容，或从它们算出来的值）→ 注入，改成参数化：MyBatis 换 `#{}`，JPA 用 `:name` 参数，Python 把值传给 `execute` 的参数，
  Go 用 `?`（PostgreSQL 驱动是 `$` 加序号），Rust 用 `.bind()`。几种常见改法：
  - `LIKE '%${kw}%'` → MySQL `LIKE CONCAT('%', #{kw}, '%')`，PostgreSQL `LIKE '%' || #{kw} || '%'`
  - `IN (${ids})` → `<foreach collection="ids" item="id" open="(" separator="," close=")">#{id}</foreach>`
- **标识符**（排序列、排序方向、表名、分表后缀）：标识符没法参数化，`${}` / 拼接是唯一写法 → 拼之前必须对照**白名单**
  （枚举、`Map<String, String>` 映射，或 `switch` 只放行固定几个值），报告里写出白名单在哪（`文件:行`）。
  找不到白名单就按注入处理——「前端只会传这几个值」不算白名单，请求可以绕过前端直接发
- **代码里的常量**（常量、配置项、MyBatis `<include>` 的 `<property>` 在解析时就替换好的值）→ 不是注入，报告里注明「常量拼接」
<!-- @include-end templates/prompts/sql-injection.md -->

<!-- @include templates/prompts/api-compat.md（已内联于下方，无需另读） -->
## 接口兼容检查（改动碰到已有接口时）

测试全绿不代表兼容：测试跟着代码一起改了，线上的旧前端、旧 App、别的服务没有跟着改。所以拿**改动前的版本**逐项比，不凭读新代码判断。

**先定基线**：线上正在跑的版本——用户说了就用用户说的，否则用最近的发布 tag；没有 tag 用与主干的分叉点（`git merge-base HEAD origin/<主干>`）。
用 `git diff <基线> -- <接口相关文件>` 比（不写 `...`，这样没提交的改动也在内），报告里写出用的是哪个基线。
**基线不能就是 HEAD**：直接在主干上开发、没有 tag 时，分叉点等于当前提交，已提交的改动一处都比不出来——改用本次改动第一个提交的父提交。
找不到基线（不是 git 仓库、浅克隆、分不清哪些提交是本次的）→ 写「无法判定：<原因>」，列进需人工处理（严重级），**不能写成兼容**。基线里没有的接口是新接口，不用查。

**哪些算接口**：HTTP 接口、RPC（Dubbo / Feign 的接口与 DTO、gRPC 的 `.proto`）、消息体（Kafka / RabbitMQ / RocketMQ）、给别的项目用的库的公开方法、命令行参数。

| 改动 | 为什么会弄坏调用方 |
|---|---|
| 删除或改名：路径、HTTP 方法、RPC 方法、请求或响应字段、topic | 旧调用方直接 404、反序列化失败或读到空值 |
| 请求：新增必填参数、可选改必填、校验收紧（长度、范围、枚举减少）、默认值变了 | 旧请求原来能过，现在 400，或者悄悄换了含义 |
| 响应：字段类型变了（数字改字符串、对象改数组）、原来必有的字段可能为空或不再返回 | 旧代码解析失败或空指针 |
| 响应：单位、时区、精度、含义变了但名字没变（元改分） | **不报错**，数据直接错，最难查 |
| 响应枚举新增取值 | 按枚举反序列化的调用方遇到不认识的值会报错（Java 枚举常见） |
| 错误码、HTTP 状态码、默认排序、默认每页条数变了 | 调用方按旧值分支、重试或翻页 |
| 权限收紧、新增必填请求头 | 旧调用方 401 / 403 |
| protobuf：改字段编号或类型、复用删掉的编号 | 新旧两端互相读错；删字段要 `reserved` 编号和名字；只改名不影响二进制编码，但 JSON 编码和生成代码会变 |
| 消息体按上面请求和响应两边都查 | 发布时队列里还有旧消息，新消费者要能读旧格式，旧消费者也要能读新格式 |

新增可选请求参数、新增响应字段、新增接口一般是兼容的。

**接口文件没动也可能变**，这几处改了要顺着看影响到哪些接口：

- Java：DTO 字段名、`@JsonProperty` / `@JsonFormat` / `@JsonInclude`、全局 Jackson 配置（命名策略、日期格式、`Long` 转字符串）、统一响应包装、全局异常处理；
  升到 Spring Framework 6（Spring Boot 3）后，带尾斜杠的路径默认不再匹配（`/orders/` 变 404）
- Python：Pydantic 模型字段与 `alias`、FastAPI `response_model`、DRF serializer 的 `fields`
- Go：结构体字段的 `json:"…"` 标签、加减 `omitempty`
- Rust：`#[serde(rename…)]`、`rename_all`、`skip_serializing_if`、`deny_unknown_fields`
- Node / TS：Prisma `select` / 直接返回数据库对象时，表结构一改响应就跟着变

项目**已经在用**兼容检查工具的，跑它并把退出码写进报告：OpenAPI 用 `oasdiff breaking --fail-on ERR <旧> <新>`（有破坏性变更时退出 1），
protobuf 用 `buf breaking --against '.git#tag=<tag>'`（没有 tag 用 `'.git#ref=<基线提交>'`，不要拿主干和自己比），Java 库用 japicmp / revapi。没有就按上表人工比，不为这一次评审去装工具。
工具只看得到结构，单位和含义变了它看不出来，那几行照样要人工比。

**每一处破坏性变更怎么判**：

- **纯粹改名或删除，且设计 / PRD / 缺陷报告都没要求**（顺手改名、重构带出来的字段、路径、方法）→ 自动修复：恢复旧名字，新旧都要时并存。没能修掉的 → 阻塞级，需人工处理
- **行为上的变化**（权限或校验收紧、状态码和错误码、默认值、分页、枚举取值），没有文档要求 → **不自动改回**，列进需人工处理（严重级），写明影响哪些调用方：
  它常常是安全修复或缺陷修复本身，改回去等于把漏洞放回来
- **设计 / PRD / 缺陷报告明确要求，并写了过渡办法**（新旧并存多久、谁先发布、调用方什么时候改完）→ 不算问题，报告里抄上过渡办法
- **明确要求了，但没写过渡办法** → 阻塞级，需人工处理，附上建议的兼容写法：先加后删——新字段 / 新路径与旧的并存，调用方迁完、
  确认旧的没人用了再删，分两次发布；新增的必填参数先做成可选并给默认值；含义要变就换个新名字，不改旧字段的含义
- **「没有别人在用」要有依据**：在仓库里搜（前端、其它服务、脚本、文档）只能证明仓库里有人用，证明不了外面没人用。
  依据是网关或访问日志、或用户明确说没有外部调用方；拿不到就按有人用处理

报告里加一张表：`接口 | 改动（基线 → 现在） | 位置（文件:行） | 是否破坏 | 处理`。碰到了已有接口但全部兼容的，也列出来写「兼容」，不能只写一句「未发现破坏性变更」。
<!-- @include-end templates/prompts/api-compat.md -->

<!-- @include templates/prompts/call-reliability.md（已内联于下方，无需另读） -->
## 调用可靠性检查：超时、重试、幂等、事务边界

这四样在测试环境看不出问题（下游总是很快、消息只来一次），上线后一次抖动就出事：线程池被慢下游占满、重试扣了两次款、事务里调接口把库连接耗光。
按技术栈在**本次改动的文件**里搜一遍，每个命中写 `文件:行` 和判定；搜法宁可多找，命中里的 import、无关同名方法直接跳过；搜不到不等于没有，封装过的客户端要顺着调用链看到真正发请求的地方。

```bash
# 发请求、连外部服务的地方（查超时）
grep -rnE 'new RestTemplate\(|[rR]estTemplateBuilder|([rR]estClient|[wW]ebClient)(\.|Builder)|HttpClient\.new|HttpClients\.|HttpClientBuilder|OkHttpClient|openConnection\(|@FeignClient|Feign\.builder|@Dubbo(Reference|Service)|ManagedChannelBuilder|JedisPool' --include='*.java' --include='*.kt' <目录>
grep -rnE 'jdbc:|(DB|DATABASE)_URL' --include='*.yml' --include='*.yaml' --include='*.properties' --include='*.xml' --include='.env*' <目录>
grep -rnE 'requests\.(get|post|put|patch|delete|request|[sS]ession)\(|from requests import|urlopen\(|httpx\.|ClientSession\(|PoolManager\(|boto3\.(client|resource)|[rR]edis\(|grpc\.(aio\.)?(in)?secure_channel' --include='*.py' <目录>
grep -rnE 'http\.(Get|Post|PostForm|Head|DefaultClient|Client|NewRequest)|\.Do\(|grpc\.(Dial|NewClient)|resty\.New' --include='*.go' <目录>
grep -rnE 'reqwest|Client(Builder)?::(new|builder|default)\(' --include='*.rs' <目录>
grep -rnE '(^|[^A-Za-z_])fetch\(|axios|https?\.(request|get)\(|undici|(uni|wx)\.request\(' --include='*.ts' --include='*.tsx' --include='*.mts' --include='*.js' --include='*.jsx' --include='*.mjs' --include='*.cjs' --include='*.vue' --include='*.svelte' <目录>
# 重试
grep -rniE '@Retryable|RetryTemplate|Retryer|Retry\.of|retries|max_?(retries|attempts)|tenacity|@retry|backoff|retry\.Do|axios-retry' <目录>
# 会被重复触发的入口：写接口、消息消费者、定时任务（查幂等）
grep -rnE '@([A-Za-z]+\.)*(Post|Put|Patch|Delete|Request)Mapping|@(Kafka|Rabbit|Jms)Listener|RocketMQ(Message)?Listener|registerMessageListener\(|@Scheduled|@XxlJob' --include='*.java' --include='*.kt' <目录>
grep -rnE '@[A-Za-z_]+\.(post|put|patch|delete|route|api_route|task)|@api_view|@shared_task|def (post|put|patch|delete|create|update|partial_update|destroy)\(self|scheduled_job|add_job\(|[cC]onsumer' --include='*.py' <目录>
grep -rnE '\.(POST|PUT|PATCH|DELETE|Post|Put|Patch|Delete|Handle|HandleFunc|AddFunc|ReadMessage|FetchMessage)\(|ConsumeClaim' --include='*.go' <目录>
grep -rnE '(^|[^A-Za-z_])(post|put|patch|delete)\(|StreamConsumer' --include='*.rs' <目录>
grep -rnE '\.(post|put|patch|delete|route|consume)\(|@(Post|Put|Patch|Delete|Cron|MessagePattern|EventPattern)\(|cron\.schedule\(|new Worker\(|eachMessage|eachBatch' --include='*.ts' --include='*.js' --include='*.mjs' --include='*.cjs' <目录>
# 事务
grep -rnE '@(Global)?Transactional|TransactionTemplate|getTransaction\(|setAutoCommit\(|[^A-Za-z_]atomic|\.(begin|begin_nested|commit)\(|\.(Must)?Begin(Tx|x|Txx)?\(|[tT]ransaction\(|query\(.BEGIN' <目录>
```

### 超时

每个对外调用都要有**明确的**超时，不依赖默认值。各家默认值差得很远：

| 客户端 | 不设时 |
|---|---|
| Java · `RestTemplate`（默认的 `SimpleClientHttpRequestFactory`）、JDK `HttpClient` | 不超时 |
| Java · Apache HttpClient 5 | 连接 3 分钟；连续 3 分钟读不到数据才断，没有总时长限制 |
| Java · `WebClient`（底层是 Reactor Netty 时） | 连接 30 秒，等响应不超时 |
| Java · OkHttp / OpenFeign | 连接、读、写各 10 秒 / 连接 10 秒、读 60 秒 |
| Java · Dubbo | 1 秒，**并且失败自动重试 2 次**（见下） |
| JDBC | MySQL Connector/J 连接与读都不超时；PostgreSQL 连接 10 秒、读不超时。两家参数同名（`connectTimeout`、`socketTimeout`）**单位不同：MySQL 是毫秒，PostgreSQL 是秒**，写反了要么等几十分钟、要么几十毫秒就断 |
| Python | `requests` 不超时；`httpx` 5 秒；`aiohttp` 总共 5 分钟 |
| Go | `http.Get` / `http.DefaultClient` / 没设 `Timeout` 的 `http.Client` 不超时（用带期限的 `context` 也算设了） |
| Rust | `reqwest` 异步客户端不超时，`blocking` 客户端 30 秒 |
| Node | `axios` 不超时；自带的 `fetch` 等响应头 5 分钟、响应体中断 5 分钟才断，用 `AbortSignal.timeout(…)` 设 |

- 下游的超时要比自己对外承诺的短：接口要求 2 秒内返回，里面串行调两个各 3 秒超时的服务就对不上
- 超时**不等于失败**：对方可能已经处理成功。写操作超时后按「结果未知」处理（查询确认，或带同一个幂等键重试），不能直接当失败回滚或提示用户重下单

### 重试

- 只重试**重复执行也没事**的操作：查询，或带幂等键的写。Dubbo 的写接口没做幂等就设 `retries = 0`
- 有次数上限，间隔逐次拉长并加随机（Python tenacity 不带参数的 `@retry` 是**无限重试、不等待**）；不重试参数错误这类 4xx（429、408 除外）
- 不要层层都重试：网关、服务、客户端每层最多试 3 次，下游最多收到 27 次
- 重试包在事务**外面**：一次重试一个新事务。在已经失败的事务里重试没有意义

### 幂等

按钮连点、客户端重试、消息重复投递、定时任务多实例同时跑，都会让同一个写操作来两次。改动里的每个创建、扣减、支付、发券、发消息的入口，以及消息消费者、第三方回调、定时任务，写出**靠什么挡住第二次**：

- 算数的：唯一索引（业务单号、幂等键）并处理冲突；带前置状态的条件更新（`UPDATE … SET status = 已支付 WHERE id = ? AND status = 待支付`）**且检查影响行数**；
  去重表的插入与业务写在同一个事务里
- 不算数的：先查有没有再插入（两个请求会同时查到没有）；前端按钮置灰；只有一把会过期的 Redis 锁
- 本来就幂等的（按主键整体覆盖、按主键删除）写一句理由即可

测试：同一个请求发两次，断言只生效一次（只有一行、只扣一次）；靠唯一索引或条件更新挡的，再加一条并发发两次的。

### 事务边界

- **该在一起的在一起**：一个业务动作写多张表，要么全成要么全不成。逐个找「写了两处以上、却没有事务」的方法
- **不该在里面的拿出去**：事务里不调 HTTP / RPC、不发消息、不做长计算——对方慢多久，库连接和行锁就占多久；而且事务回滚时，已经发出去的收不回来。
  丢了也没关系的通知在提交**之后**发（Spring `@TransactionalEventListener` 默认就是提交后，但当时没有事务的话它**不会执行**；Django `transaction.on_commit`）；
  不能丢的，在同一事务里写进待发表（outbox）再由后台任务发，因为提交后、发出前进程可能崩溃
- **看着有、其实没生效的事务**：

| 技术栈 | 常见失效写法 |
|---|---|
| Java · Spring | 同一个类里 `this.xxx()` 调带 `@Transactional` 的方法（不经过代理）；抛受检异常默认**不回滚**（要 `rollbackFor`）；`catch` 住异常不再抛；事务方法里新开线程或调 `@Async` 方法，那部分不在这个事务里 |
| Python · Django | 在 `atomic()` **里面**捕获数据库异常后继续用这个事务（要在外面捕获） |
| Python · SQLAlchemy | 漏了 `commit()`，或中途 `commit()` 把一个动作拆成两段 |
| Go | 开了 `tx` 却用外层的 `db` 执行；GORM `Transaction` 回调里用了外层 `db` 而不是参数 `tx`；`Begin` 之后没有 `defer tx.Rollback()`，提前返回时连接不归还 |
| Rust · sqlx | 开了 `tx` 却把 `&pool` 传给 `execute` |
| Node · Prisma / knex | `$transaction` / `transaction` 回调里用了外层客户端而不是回调参数 |

### 怎么处理

- **自动修复**（改完重跑测试）：漏传 `tx`；缺 `defer tx.Rollback()`；缺 `rollbackFor`，但仅限抛异常之前没有「要留下来的写入」（如失败流水，补上会把它一起回滚）；
  缺超时，但仅限项目里调**同一个下游**已有超时配置可以沿用——查询用的 500 毫秒套到扣款上，会造出一堆结果未知的扣款
- **需人工处理**：把事务里的外部调用挪出去——挪到提交后，扣款失败时订单已经是「已支付」，先后顺序和失败补偿要人定；没有可参照的超时值（报告里给建议值和依据）；补幂等要加唯一索引（要写迁移，存量数据可能已有重复）；要引入 outbox 或对账
- 涉及钱、库存、券的写入口没有幂等，或重试会重复执行它 → 阻塞级；其它按严重级

报告里四项各写结论：查了哪些位置、判定、怎么处理；确实没有的写「不涉及：<理由>」（如「改动不调外部服务」），不能只写「已检查」。
<!-- @include-end templates/prompts/call-reliability.md -->

<!-- @include templates/prompts/query-inventory.md（已内联于下方，无需另读） -->
## 查询清单（功能读写数据库时必填）

「根据查询场景设计索引」落不了地，是因为查询场景从没被列出来过。设计阶段把本功能要执行的每条查询列成一张表——
有数据库设计文档就写在里面，没有就写在本功能的主设计文档里：

| 编号 | 触发场景（接口 / 函数） | 表 | 条件与排序列 | 预计行数（量级） | 用到的索引 | 条数 |
|---|---|---|---|---|---|---|
| Q1 | GET /orders 列表 | orders | `user_id =`、`ORDER BY created_at DESC` | 千万 | `idx_orders_user_created (user_id, created_at)` | 常数：1 |
| Q2 | 订单列表带出商品名 | order_items, products | `order_id IN (…)` | 亿 | `idx_order_items_order_id` | 常数：1（批量取，不按订单逐条查） |

填写规则：

- **用到的索引**：写索引名和列。联合索引要让条件列落在最左前缀上，`ORDER BY` 列紧跟其后。预计行数在千行以下的表可以写
  「不需要：<表多大>」；其余写不出索引的，写明为什么可以接受全表扫描（如离线任务），不能留空
- **条数**：「常数：<几条>」表示条数不随返回的行数增长——列表、批量、带关联数据的路径都应该是常数，tdd 阶段会为它写
  SQL 条数断言；确实要随 N 增长的写「随 N 增长：<理由>」
- **预计行数**按上线一年后的量级估，不按开发库。PRD 的性能需求里有数据量就照它写
- 只用 MySQL、PostgreSQL 都有的写法描述（列、条件、索引），具体 DDL 留给数据库设计与迁移

**带关联（JOIN）的查询逐项过一遍**——关联的表多本身不慢（18 张表链式关联的规划耗时和 6 张差不多），慢在下面几种写法。
每一项在 MySQL 8.4 上实测过，修前修后差两到三个数量级：

- **关联列两边同类型、同字符集与排序规则**：字符串列对整数列、utf8mb3 对 utf8mb4，被转换那一侧的索引就用不上（20 万行：194ms → 0.4ms）。
  PostgreSQL 里写成 `(列)::类型` 也一样
- **被关联一侧的关联列有索引**，写进「用到的索引」。没有的话只能整表读，另一侧的筛选条件再好也用不上（408ms → 11ms）
- **不在一次查询里关联两张以上一对多的子表再聚合**（如订单同时关联明细和付款再 `SUM`）：每个父行按各子表行数相乘，
  金额被放大、读的行数成倍增加。子表各自先按关联列汇总（派生表 `GROUP BY` 关联列，或标量子查询）再关联，或拆成几条查询
- **分页列表的排序列来自驱动表**（`FROM` 后的主表）；按被关联表的列排序要先把整个关联结果做出来再排。要带其它表的字段时，
  先在主表上按条件和顺序取出这一页的 id，再关联其它表取字段
- **ORM 不同时抓取两个以上集合**（Hibernate / JPA 的多个 `join fetch`、Django `select_related` 跨多对多、GORM 多个 `Joins`）：
  结果是笛卡尔积。集合改用批量加载（Hibernate `@BatchSize`、Django `prefetch_related`、SQLAlchemy `selectinload`、GORM `Preload`），
  每个集合一条 `IN (…)` 查询
<!-- @include-end templates/prompts/query-inventory.md -->

<!-- @include templates/prompts/migration-safety.md（已内联于下方，无需另读） -->
### 迁移安全清单（上线时会不会锁表、能不能回退）

迁移在测试库上几秒跑完，不代表生产上也是几秒：同一条 `ALTER TABLE` 在几千万行的表上可能锁表几十分钟，
期间读写全部排队。所以每个迁移文件都要逐条对照下表，**先估出涉及的表在生产上有多少行**（问用户，或看设计文档的
查询清单；都没有就写「未知」，并按大表处理）。

| 操作 | 风险 | MySQL（InnoDB） | PostgreSQL |
|---|---|---|---|
| 建索引 | 建索引期间阻塞写入 | 8.0 默认就是 INPLACE、允许并发写；**显式写上** `ALGORITHM=INPLACE, LOCK=NONE`，做不到时会直接报错，而不是悄悄锁表 | `CREATE INDEX CONCURRENTLY`（不能放在事务里，迁移工具要关掉该文件的事务） |
| 加列 | 有的写法会重写整张表 | 8.0.12+ 加在末尾可 `ALGORITHM=INSTANT`，显式写上 | 11+ 默认值是常量或 `now()` 这类非 volatile 函数时不重写；`clock_timestamp()`、`gen_random_uuid()` 这类 volatile 函数会重写 |
| 改列类型 / 长度 | 通常重写整张表 | 只有少数情况可 INPLACE（如 VARCHAR 在 255 字节内加长）；其余用 gh-ost / pt-online-schema-change | 多数改类型会重写；改成「加新列 → 回填 → 切换 → 删旧列」 |
| 加 NOT NULL | 要扫全表核对 | 会重建表，按改列处理 | 先加 `CHECK (col IS NOT NULL) NOT VALID`，再 `VALIDATE CONSTRAINT`，最后 `SET NOT NULL`（12+ 会复用已验证的约束） |
| 加外键 | 要扫全表核对 | 开着 `foreign_key_checks` 时只能 COPY，整表复制、期间阻塞写入；大表用在线工具 | `ADD CONSTRAINT … NOT VALID`，再单独 `VALIDATE CONSTRAINT` |
| 删列 / 删表 | 旧代码还在读写，一上线就报错 | 两次发布：先发不再使用它的代码，下一次发布再删 | 同左 |
| 改名（列 / 表） | 新旧代码在发布期间同时在跑，总有一方找不到 | 不直接改名：加新列 → 双写并回填 → 切换读 → 删旧列，分几次发布 | 同左 |
| 回填 / 批量 UPDATE | 一条语句锁住大量行、撑大 undo / WAL | 按主键分批，每批几千行、单独提交 | 同左 |

另外三条，与数据库无关：

- **设锁等待超时**：迁移拿不到锁时应当很快失败重试，而不是排在队头把后面所有读写都堵住。
  MySQL `SET SESSION lock_wait_timeout = 5;`，PostgreSQL `SET lock_timeout = '5s';`。
- **每个迁移都要能回退**：要么有对应的回滚脚本，要么在文件头写明「不可逆」和原因（如删列丢数据），并给出出事时怎么办。
- **数据迁移与结构迁移分开**：结构变更一个文件，回填数据另一个文件（或放进应用里的后台任务），出问题时能单独回退。

项目在 `docs/00_standards/test-commands.yml` 配了 `migration_lint`（如 PostgreSQL 的 squawk，MySQL / PostgreSQL 都能用的
`atlas migrate lint`）时，它的退出码就是这份清单的机械版：评审会跑它，结果写成 `migration_safe`。没配时只能靠上表人工逐条核对，
核对结果写进产出（迁移文件头注释 / 评审记录），**写明每条命中了哪一行、怎么处理的**，不能只写「已检查」。
<!-- @include-end templates/prompts/migration-safety.md -->

---

## 文档评审

对指定的文档进行质量评审，检查完整性、一致性和可操作性。**发现问题直接修复，而非仅列出建议。**

### 文档评审检查项

#### 完整性
- [ ] 是否覆盖了所有必要章节（对照下方「加载对照物」里对应类型的模板检查）
- [ ] 是否有遗漏的功能点或接口
- [ ] 非功能需求是否有说明
- [ ] 是否有明确的验收标准
- [ ] PDLC 追溯头是否完整（功能ID、功能名称、阶段、前置文档、创建时间）

#### 一致性
- [ ] 术语命名是否前后一致（同一概念不用不同名称）
- [ ] 数据模型是否与 API 设计一致（字段名、类型）
- [ ] 接口参数是否与 PRD 需求对应
- [ ] 版本号和日期是否准确
- [ ] 文档间交叉引用路径是否正确

#### 可操作性
- [ ] 操作步骤是否具体可执行（无模糊表述如「适当配置」「按需调整」）
- [ ] 是否有示例代码或示例数据
- [ ] 错误码是否有清晰的处理建议
- [ ] 部署步骤是否可复现

#### 规范性
- [ ] 是否符合对应模板格式
- [ ] 表格是否完整（无空列、无缺失表头）
- [ ] Markdown 语法是否正确（标题层级、列表缩进、代码块语言标注）
- [ ] 输出语言是否符合用户对话语言（或用户显式指定的语言）

#### 性能（PRD 与设计文档）
- [ ] PRD：性能需求写成了可验证的数字（如「订单列表 P95 ≤ 300ms，单用户订单量级 1 万」），或写明「不涉及：<理由>」；「响应要快」「性能良好」这类说法算缺失
- [ ] 设计文档（功能读写数据库时）：有「查询清单」，按下方「查询清单」的规则**逐条**核对——每条查询的条件与排序列确实落在所写索引的最左前缀上；
  索引写「不需要」的，表的预计行数确实在千行以下或理由成立；列表、批量路径的条数是「常数」

### 文档自动修复规则（发现即修，不仅记录）

1. **缺失章节**：对照模板自动补充，内容根据文档已有信息合理推断
2. **PDLC 追溯头缺失或不完整**：自动补全缺失字段
3. **术语不一致**：统一为文档中首次出现的术语，全文替换
4. **模糊表述**：自动改写为具体、可度量的描述
5. **表格格式问题**：自动修复空列、对齐问题
6. **Markdown 语法错误**：自动修复标题层级、列表缩进
7. **交叉引用路径错误**：检查引用的文件是否存在，不存在则标注警告
8. **缺失示例**：为 API 接口自动补充请求/响应示例

**不可自动修复的问题**（记录到评审报告）：
- 业务逻辑的正确性争议
- 需要与产品确认的需求歧义
- 涉及跨文档架构调整的问题

### 文档评审工作流程

1. **识别文档类型**：判断文档属于 PRD / API 设计 / DB 设计 / 架构设计 / 测试计划 / 部署手册
2. **加载对照物**：
   - 加载对应类型的模板（均在本 skill 目录下）：PRD → `assets/prd-template.md`、API 设计 → `assets/api-design-template.md`、DB 设计 → `assets/db-design-template.md`、架构设计 → `assets/arch-design-template.md`、测试计划 → `assets/test-plan-template.md`、部署手册 → `assets/deploy-doc-template.md`
   - 加载前置文档（从 PDLC-TRACE 中获取路径）
   - 如是设计文档，同时加载 PRD 进行交叉比对
3. **逐项检查**：按上方检查项逐一执行
4. **自动修复**：发现问题直接修改原文档
5. **【必须创建文件】生成评审记录**：在 `docs/07_reviews/doc/` 下创建评审记录
   - **文件名格式**: `<功能ID>-<功能名>-<文档类型>-doc-review.md`
   - **报告格式**：
     ```markdown
     ## 文档评审报告
     - 评审时间：<ISO 8601>
     - 目标文档：<文档路径>
     - 文档类型：<PRD/API设计/DB设计/...>
     - 问题总数：X 项（必须修改: X / 建议修改: X / 可选: X）
     - 自动修复：X 项
     - 需人工确认：X 项

     ## 自动修复记录
     | # | 问题类型 | 修复内容 |
     |---|---------|---------|
     | 1 | 缺失章节 | 补充了「非功能需求」章节 |

     ## 需人工确认
     | # | 严重程度 | 问题描述 | 建议 |
     |---|---------|---------|------|
     | 1 | 必须修改 | XXX 需求存在歧义 | 建议与产品确认 |

     ## 检查项结论
     - [x] 完整性：通过
     - [x] 一致性：通过（X 项已修复）
     - [x] 可操作性：通过
     - [x] 规范性：通过
     ```
- 修复后仅复查一次（确认修复未引入新问题），**不再递归修复**。若复查仍发现问题，记录到评审报告的「需人工确认」中

<!-- @include templates/prompts/check-commands.md（已内联于下方，无需另读） -->
## 跑 check 命令：退出码的三态语义

**用脚本跑，不要手写 `checks`**：

> **脚本在哪**：本命令里写的 `scripts/…` 一律指**本 skill 目录**下的脚本——`<本 skill 目录>` 就是本 SKILL.md 所在的目录
> （Claude Code 会在开头告知 Base directory；其它工具里就是技能清单给出的 SKILL.md 路径去掉文件名）。命令在项目根执行，
> 所以要写成 `bash <本 skill 目录>/scripts/…`。项目里没有这些脚本，不要在项目里找；**找不到脚本就停下报错，绝不手写状态 JSON 或 `checks` 代替**。

```bash
bash <本 skill 目录>/scripts/pdlc-checks.sh --only <本阶段要的项，如 unit,lint> <项目根>
```

脚本是本 skill 自带的 `scripts/pdlc-checks.sh`。它读 `docs/00_standards/test-commands.yml`（唯一真源），逐条真跑，按下表映射，**stdout 只有一行 JSON**——
**原样**写进 `last_phase_result.checks`，不改键名、不改值、不补不删。每条命令的退出码与输出末尾回显在
stderr，报告里引用那几行即可。脚本退出码 `2`（没有 yml 等）= 没有可跑的 check → `checks: {}`。

> 为什么不手写：键名、布尔类型、三态这几件事是确定性的，交给模型写，真机上同一份项目轮与轮之间就换一种错法
> （键名照抄 yml 的 `unit`、值写成 `"4 passed, 1 failed"`、`127` 写成 `false`）。
> 环境里没有 `bash` 时才按下表手工映射。

脚本按退出码分三态——不是两态。这是 IRON LAW「checks 只认客观事实」在执行层的落法：

| 观察到的 | 含义 | 写进 `checks` |
|---|---|---|
| 退出码 `0` | 通过 | 对应键 = `true` |
| 退出码非 0（命令**跑起来了**，只是没过） | 未通过 | 对应键 = `false` |
| 退出码 `127` / `command not found` / 脚本文件不存在 / 该项为空字符串 | **无法判定** | **省略该键，或写 `null`**——**绝不能是 `false`** |

> ⛔ **唯一的红线是不许写 `false`**：那是**会误导人的虚报**——它说的是"检查失败了"，
> 于是有人去查代码，但真正的问题是**配置过期**，代码可能完全没毛病。
>
> **省略键与 `null` 等价，两种都可以**：对消费方而言无法区分（`jq '.checks.lint_clean'`
> 在两种情况下都返回 `null`）。`null` 甚至更明确——省略是歧义的（"没看"还是"看了判不出"），
> `null` 明说"看了，判不出"。**别在这上面纠结，力气花在不写 `false` 上。**
>
> 这与「没有检查命令可跑的阶段 → `checks: {}`」同源。

## 「跑不了」＝ `test-commands.yml` 过期信号（顺带检测，零额外成本）

命令跑不起来，几乎总意味着**这份 yml 已经跟不上项目了**——脚本改名、runner 换了、
工具从依赖里移除、子项目路径调整。真实项目里这类漂移是常态（例如某前端框架升级后
移除了内置 lint 子命令，而 yml 里那条命令还在）。

由于**各阶段本来就在跑这些命令**，这个信号是白捡的。检测到时：

1. 在本阶段的报告里单列一条：**「`test-commands.yml` 疑似过期」**，写明是哪一项、
   观察到什么（退出码 / 报错原文）、以及为什么判定为"跑不了"而非"没通过"。
2. 提示补救：`/pdlc-test-setup --refresh`（重新探测并给出 diff）。
3. **不要自作主张改 yml**——本阶段的职责是干活，不是改配置；只报告，不动手。
   **唯一例外**：某一项原本是空字符串，而本阶段亲手建起了它要跑的东西（如项目第一套端到端测试）→ 把命令真跑一次，能跑（退出码不是 127）就写进去，报告里记一笔。
   这是从「没测」到「测了」，只会更严；不写的话，下游每次都拿到 `null`，质量闸门永远红，只能等人想起来再跑 `--refresh`。已有命令的一律不动。

## 变更方向决定自动化程度（`--refresh` 时适用）

更新这份 yml 等于**改变"通过"的定义**，所以按**方向**区别对待：

| 方向 | 例子 | 处理 |
|---|---|---|
| **让闸门变严** | 空着的 `e2e` 现在能跑了、覆盖率阈值上调 | **可自动应用**，报告留痕 |
| **平移替换** | 命令改名但语义相同，且新命令**已验证能跑** | **可自动应用**，报告留痕 |
| **让闸门变松** | 删掉某条 check、把命令改成空、下调阈值 | **必须人确认**，绝不自动 |

> ⚠️ 这条方向规则是防「自动修复把闸门修没了」：lint 命令坏掉时，**把它留空**是最省事的
> "修法"，结果闸门悄悄松了、报告还是绿的——比不更新更危险。
> **变严可以自动，变松必须由人签字。**
<!-- @include-end templates/prompts/check-commands.md -->
<!-- pdlc:meta 由 frontmatter 生成（adapters/sync_skills.py），勿手改 -->
> **本命令的状态机取值**：阶段短名 `review`（写进 `history[].stage` 与 `last_phase_result.stage`）；下一跳 `pdlc-ship`（写进 `next_step`，交接时提示）。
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
- 主动交还人类（命中人工点、评审有阻塞项、测试本身有矛盾等）→ 加 `--blocked "<原因>"`：脚本照跑检查、如实记录，但不推进，原因写进 `blocked_reason`
- `/pdlc-ship` 写 `ship_done`、`/pdlc-deploy` 写 `deploy_done` → 加 `--done`（只有这两个命令能用）

脚本的退出码决定怎么收尾：

| 退出码 | 含义 | 你要做的 |
|---|---|---|
| `0` | 已推进 | 交接里引用 stdout 那行 JSON（`checks`、`current_stage`、`next_step`） |
| `3` | 未推进：检查没过 / 红灯没验证 / 主动 block / tdd 写的测试被改 | 把 stdout 里的 `blocked_reason` 原样写进报告，按阻塞收尾。**不要为了让它推进去改测试或改检查命令** |
| `2` | 脚本跑不了（参数错、缺 jq、状态文件损坏） | 参数错就改正重跑；缺 jq 才按下面的格式手写，并在报告里写明「状态机未经脚本写入」 |

> 退出码 `3` 且原因是「tdd 阶段写的测试被改动」：实现阶段不改测试。测试是否真的写错了（与设计 / PRD 矛盾），**只有人能判断**：
> - 交互模式：先把矛盾讲清楚、问人；人同意后再带 `--tests-changed "<理由>"` 重跑，理由记进 `auto_decisions`
> - `--autonomous`：没有人可问，**不要改测试**，带 `--blocked "<矛盾在哪>"` 收尾。自主模式下带 `--tests-changed` 脚本也不推进
>
> 项目开了 PDLC 护栏（`docs/00_standards/pdlc-hooks.yml`）时，用 Write / Edit 直接写状态文件会被拦下。

### 状态文件格式（读状态时参考；只有脚本跑不了时才照它手写）

```json
{
  "feature_id": "<F/B ID>",
  "feature_name": "<kebab-case>",
  "created_at": "<首次创建时间 ISO 8601>",
  "current_stage": "<当前阶段名>",
  "run_mode": "interactive | autonomous",
  "history": [
    {
      "stage": "<阶段名>",
      "done_at": "<ISO 8601>",
      "produced": ["<相对路径 1>", "<相对路径 2>"],
      "checks": {},
      "self_audit": { "passed": <N>, "failed": <N>, "manual": <N> },
      "auto_decisions": [
        { "point": "<autonomous 下自动前进的确认点>", "chose": "<所选默认>", "at": "<ISO 8601>" }
      ]
    }
  ],
  "last_phase_result": {
    "stage": "<本次阶段名>",
    "ok": true,
    "advanced_to": "<推进到的下一阶段 | null>",
    "checks": {},
    "self_audit": { "failed": 0 },
    "blocked_reason": null,
    "run_mode": "interactive | autonomous",
    "at": "<ISO 8601>"
  },
  "relations": {
    "extends": [],
    "depends_on": [],
    "supersedes": [],
    "resolves": [],
    "conflicts_with": [],
    "relates_to": [],
    "_updated_at": "<ISO 8601 | 省略>"
  },
  "next_step": "<下一跳命令名，如 pdlc-design；若流程结束则为 null>"
}
```

> ⛔ 示例里的 `"checks": {}` 是「本阶段没有命令可跑」的样子，**不是键名示范**——键名与取值见下方 §1。

> **`relations` 块（RFC#6，Phase 1 可选，Phase 2 推荐）**：6 个 key 对应 6 种关系类型，各为 ID 数组，存**出边**。其中 `conflicts_with` / `relates_to` 是对称类型，两端都要写；其余四种有向，只写在源 feature 上。拿不准时用 `/pdlc-relate set` 写入，它会按规则校验。旧状态文件无此块时视为全空，向后兼容。入边由 `/pdlc-relate rebuild` 派生到 `_relations.json`，不在此块手维护。

> ⛔ **写状态机的四条硬约束**——读侧（`/pdlc-status`、`/pdlc-retro`、`/pdlc-relate`）会逐条体检，
> 违反的每一处都会出现在它们输出的最前面：
>
> 1. **实例里不写 `terminal_state`**。skill frontmatter 的 `terminal_state:` 是「这个命令走完后应到达的终态名」，
>    不是状态字段。判终态只看 `current_stage` 是否以 `_done` 结尾。
> 2. **`history[].stage` 写本命令的阶段短名**（见本命令正文里「本命令的状态机取值」）——`pdlc-implement` 写 `impl`，
>    不写 `implement` / `implementation`；`pdlc-prd` 写 `requirements`，不写 `prd`。
> 3. **时间戳必须带时刻**：`created_at` / `done_at` / `at` 一律写完整 ISO 8601（如 `2026-07-28T10:40:00+08:00`）。
>    只写日期，同一天内的阶段耗时就全部算成 0——读侧只能记「不可测」。
> 4. **`next_step` 只写命令名或 `null`**，不附说明文字（如「pdlc-ship（等评审通过）」）。
>    要说明原因，阻塞时写进 `last_phase_result.blocked_reason`。

> ⛔ **`_done` 的含义是「已发布」，只由 `/pdlc-ship`（写 `ship_done`）与 `/pdlc-deploy`（写 `deploy_done`）写入。**
> 其它命令的 `current_stage` 一律写本命令的阶段短名，走完整条链路的编排命令（`/pdlc-feature`）也一样——
> 它收尾时 `current_stage` 是最后一个阶段的短名，`next_step` 是 `pdlc-ship`。
>
> - 「评审通过、等待发布」就是 `current_stage` 为 `review` 且 `next_step` 为 `pdlc-ship`（`/pdlc-e2e` 在评审之前，它的下一跳是 `pdlc-review`）。
>   循环相关文档里说的 `review_done` 指的就是这个状态，**不是**要写进 `current_stage` 的值。
> - 为什么：读侧判「已抵达终态」只看 `current_stage` 是否以 `_done` 结尾。评审通过就写 `_done`，
>   `/pdlc-ship` 就分不清哪些功能已经发布过，发布说明会重复或漏收。
> - 旧版本写入的 `feature_done` / `fix_done` / `review_done` 分不清是否已发布，`/pdlc-ship` 会列出来请人确认。

### 手写回退（仅脚本退出码 2 且无法修正时）

1. **文件不存在** → 创建文件，写入初始结构（`history` 为含当前阶段的数组）
2. **文件存在** → 读取 JSON，追加当前阶段到 `history`，更新 `current_stage` 和 `next_step`
3. **写回文件**：用 `jq` 或等效工具保持格式化
4. **写完体检**：运行 `bash <本 skill 目录>/scripts/pdlc-state-lint.sh <项目根>`，属于本功能状态文件的偏差当场改正。退出码 `2`（缺 jq 等）= 没体检，报告里写明「未体检」，不得当作通过。

⚠️ 若更新失败（文件损坏/权限问题），必须中止命令并在最终报告中报错。状态机不可跳过。

### `last_phase_result`（机器可读阶段结果；脚本按下面的规则写，手写回退时照做）

顶层 `last_phase_result` 是循环判停的**唯一真源**，外层只需 `jq '.last_phase_result.ok'` 即可决定 继续 / 停止 / 交还人类。规则：

1. **`checks` 只放真跑命令的退出码结果**（`scripts/pdlc-checks.sh` 的 stdout 原样），键名只能是 `tests_pass` / `coverage_pass` /
   `lint_clean` / `e2e_pass` / `perf_pass` / `migration_safe`（tdd 段 `red_verified`），值只能是布尔或 `null`（无法判定）。不照抄 `test-commands.yml` 的 `unit` / `lint`，
   不写 `"4 passed, 1 failed"` 这类摘要。没有检查可跑的阶段（文档类阶段、项目无 `test-commands.yml`）→ `checks: {}`，
   绝不因为「本阶段成功」就填 `true`——schema 示例里 `checks` 是空的，正是这个意思。
   推进成功时，同一份 `checks` 也记进本阶段那条 `history`：`last_phase_result` 到下一阶段就被覆盖，复盘看各阶段当时的结果读 `history[].checks`。
2. **`self_audit` 单列**：只放自检未通过数，**仅供参考，不作循环判停依据**。
3. **`ok` 的定义**：没有命中 `blocked_reason`，且 tdd 段 `red_verified` 为 `true`、其它阶段没有任何检查为 `false`（`null` 不拦）→ `true`；否则 `false`。
4. **命名空间**：`advanced_to` = **下一阶段的短名**，**不是命令名、也不是本阶段的 `current_stage`**。三者关系：`stage`=本阶段短名、`current_stage`=本阶段完成后的当前短名、`advanced_to`=下一阶段短名、`next_step`=下一跳命令名。

   ⛔ **短名不是「命令名去掉 `pdlc-` 前缀」**——`pdlc-implement` 的短名是 **`impl`**，不是 `implement`。别推导，查下表：

<!-- stage-map:start -->
   | `next_step`（下一跳命令名） | `advanced_to`（下一阶段短名） |
   |---|---|
   | `pdlc-tdd` | `tdd` |
   | `pdlc-implement` | `impl` |
   | `pdlc-review` | `review` |
   | `pdlc-design` | `design` |
   | `pdlc-ship` | `ship` |
   | `pdlc-deploy` | `deploy` |
<!-- stage-map:end -->

   `next_step` 为 `null`（终态或无后续）时 `advanced_to` 也是 `null`。

   > 📌 **本表是唯一真源，且是被断言钉住的**：每行的短名必须等于该 skill 自己 frontmatter
   > 里声明的 `stage:`，且任何 skill 的非 `null` `next_step` 都必须在表里有行——两个方向
   > 都由 `tests/frontmatter-check.sh` 检查，所以表不会和实现各自漂移。
   >
   > 写错短名的后果与键名写错同类：消费方按契约名匹配，认不出就当没这个阶段。
5. **推进一致**：`ok=true` 时本阶段必须真的推进了 `current_stage`（与第 6 条 IRON LAW 呼应）；到达终态或无后续时 `advanced_to=null`。`ok=false`（含 blocked）时 `current_stage` 不变、`advanced_to=null`、`blocked_reason` 写明原因。
6. **`run_mode`**：镜像本次调用是否带 `--autonomous`（带了写 `autonomous`，没带写 `interactive`）。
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
