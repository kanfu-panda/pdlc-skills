---
name: pdlc-review
description: 代码评审（对照设计、自动修复、跑 check、判定能否发布）或文档评审（PRD / 设计 / 测试计划，不写状态机）
argument-hint: "<功能ID | PR 描述> [提交范围 | 文件清单]"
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

- 评审对象是**文档**（参数是 `.md` 等文档路径，或明说评审 PRD / 设计 / 测试计划 / 部署手册）→ 先读 `references/doc-review.md`（在本 skill 目录下，和本文件同级的 `references/` 里），再按它做：检查项、修复规则、流程、报告格式都在那里，不凭记忆评。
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

<!-- @include templates/prompts/docs-check.md（已内联于下方，无需另读） -->
## 开工前：需求和设计有没有在下游做出来之后又改过

有状态文件时，前置检查一过先记下开始时间：`bash <本 skill 目录>/scripts/pdlc-advance.sh <功能ID> --stage <本阶段短名> --start <项目根>`（只用来统计用时，报错也不用管，照常往下做）。
再跑下面这条（只读，几秒钟）：

```bash
bash <本 skill 目录>/scripts/pdlc-docs.sh <功能ID> --stage <本阶段短名> <项目根>
```

脚本是本 skill 自带的 `scripts/pdlc-docs.sh`，拿 PRD、设计文档和上次推进时的指纹比。

- **退出码 `0`** → 继续
- **退出码 `3`** → 文档改了，照它做出来的设计 / 测试 / 代码可能已经对不上，**先停，不要照着旧的或新的往下写**：
  - 交互模式：跑 `bash <本 skill 目录>/scripts/pdlc-docs.sh <功能ID> --diff <项目根>` 把改了什么给人看，问一句「是需求 / 设计真的变了，还是只改了措辞」。
    真的变了 → 请人运行 `/pdlc-prd <功能ID> --change "<改了什么>"`，本命令到此结束；只是措辞 → 继续做，收尾推进时带 `--docs-changed "<人给的理由>"`
  - `--autonomous`：不替人判断，带 `--blocked "<脚本输出里的 reason>"` 运行状态推进脚本后结束
- **退出码 `2`** → 判断不了，把原因告诉用户并停下（`--autonomous` 下带 `--blocked`），不当作没改过
<!-- @include-end templates/prompts/docs-check.md -->

## 评审流程

0. **先定评审范围**，写进报告的「评审范围」：
   - 用户给了提交范围（如 `a1b2c3d..HEAD`）或文件清单 → 就按它
   - 没给 → 本功能的提交（功能分支上取与主干的分叉点到 HEAD；直接提交在主干上的，看 history 里 `impl` / `fix` 的 `produced` 各文件的提交），加上工作区里属于本功能的未提交改动
   - `git status` 里还有别人或别的任务正在改的文件 → 不属于本功能的改动不评、不修，在报告里列出文件名；分不清归属的问人，`--autonomous` 下列进需人工处理
1. **阅读设计文档**: 先阅读 `docs/02_design/` 对应子目录下的相关设计文档
   - 有分批评审记录（`docs/07_reviews/code/<功能ID>-*-batch-review.md`，实现阶段按任务分批时写的）→ 一并读：
     「已修复」的不重复报；「待最终评审」的每一项都要在本次评审里处理——修掉，或写进报告的需人工处理表，不能悄悄漏掉
2. **阅读编码规范**: 阅读 `docs/00_standards/coding/` 目录了解编码规范（未命中 → 报告里提示 `consider /pdlc-standard add coding/<topic>`）
3. **检查代码实现**: 对照设计文档逐一检查实现是否符合
   - 状态文件 history 的 `auto_decisions` 里有「改动 PRD / 设计文档（…）」→ 实现阶段补过设计或人放行过文档改动：逐条核对补的内容合不合理、有没有测试，写进报告，不能只当设计本来如此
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
- [ ] 索引：改动新增或修改的查询都在设计「查询清单」里，且写了用到的索引或不需要的理由；清单外的新查询补进清单（收尾推进时带 `--docs-changed "补查询清单：<哪几条>"`）。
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

### 接口兼容、调用可靠性、提交与上传

这几组各有一份清单，放在本 skill 目录的 `references/` 下，正文里没有。**用到就必须先读再判**，不凭记忆检查；没读过对应清单，不能在报告里写「通过」：

| 改动里有 | 先读 |
|---|---|
| 已有接口被碰到：HTTP、RPC、消息体、公开库方法、命令行参数，或它们用的 DTO、序列化配置 | `references/api-compat.md` |
| 对外调用（HTTP / RPC / 数据库连接 / 缓存）、写入口、消息消费者、回调、定时任务、事务，任一种 | `references/call-reliability.md` |
| 提交表单或弹窗里提交（涉及钱的、重复一次就多一笔的）；文件上传、图片或压缩包（含 xlsx）处理，任一种 | `references/submit-and-upload.md` |

拿不准有没有就读。都没有的才不用读，写「不涉及：<理由>」。

- [ ] 接口兼容：改动碰到已有接口（HTTP、RPC、消息体、公开库方法）时，按 `references/api-compat.md` 与基线逐项比，报告里写基线和对照表。只新增接口的写「不涉及：全是新接口」；找不到基线写「无法判定」并列进需人工处理
- [ ] 超时与重试：按 `references/call-reliability.md` 搜出改动里每个对外调用，写 `文件:行`、超时是多少、会不会重试、重复执行有没有事
- [ ] 幂等：每个写入口、消息消费者、回调、定时任务都写出靠什么挡住第二次；「先查再插」不算
- [ ] 事务边界：写了两处以上的方法有没有事务，事务里有没有外部调用，有没有看着有、其实没生效的事务
- [ ] 提交与上传：按 `references/submit-and-upload.md` 查没得到答复、提交中关闭弹窗、先验登录再读请求体、解码后的内存；涉及钱的提交和所有上传必查

### 测试完备性
- [ ] 验收标准逐条对得上测试：运行 `bash <本 skill 目录>/scripts/pdlc-ac.sh <功能ID> --table <项目根>`（`scripts/pdlc-ac.sh` 只读），把输出的对照表原样贴进报告「验收标准对照」，它带着每条对应的测试位置和断言片段。
  它只看得出「有测试声称测了这一条」，所以**每一条都要看断言**，把最后一列的「待核对」改成结论；片段看不出来、或写着「没读出断言」的，打开测试看：把这条规则改错，这个测试会不会红？不会红的，记为严重级——
  缺的测试由你补（新写的，标上编号），已有测试里断言太松的，另加新的测试文件，不改原文件；标错的不要自己改（tdd 写的测试改了会被拦），写进需人工处理。
  标「人工验证」的逐条抄进报告「需人工处理」之外单独一节，留给人确认，不替人判通过。提示没有编号的旧 PRD，写「PRD 无编号，未逐条核对」，再按内容人工对照一遍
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
9. **顺手改名、误删造成的接口破坏**：恢复旧字段 / 旧路径 / 旧方法名，新旧并存；权限、校验、状态码、默认值、分页、枚举的变化不自动改回，按 `references/api-compat.md` 的判定走
10. **事务与超时**：按 `references/call-reliability.md` 的「怎么处理」一节，只修那里列出的几种；其余写进需人工处理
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
  - 评审范围：<提交范围或文件清单，涉及的文件数和代码行数；工作区里不属于本次的文件：<列出 | 无>>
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

  ## 验收标准对照
  | 编号 | 内容 | 测试位置 | 断言片段 | 断言验的是不是这一条 |
  |---|---|---|---|---|
  | AC-1 | XXX | tests/xxx:12 | `assert …` | 是 |
  | AC-4 | XXX | 人工验证：<理由> | — | 待人确认 |

  ## 评审检查项结论
  - [x] 设计一致性：通过
  - [x] 代码质量：通过（X 项已自动修复）
  - [ ] 安全检查：X 项需人工确认
  - [—] 性能检查：不适用（<理由>）
  - [x] 接口兼容：基线 <tag 或提交>，碰到 X 个已有接口，破坏性变更 X 处（对照表附后）
  - [x] 调用可靠性：超时 / 重试 / 幂等 / 事务边界各一句结论
  - [—] 提交与上传：不涉及（<理由>）
  ```

6. **修复后验证**：自动修复完成后，重新运行全部测试，确认修复未引入新问题
   - **先跑检查，再写报告**：`bash <本 skill 目录>/scripts/pdlc-checks.sh <项目根>` 把配置了的检查跑一遍，报告里的结论照它的输出写，不用等推进后回填。收尾脚本还会自己跑一次，以那次为准；两次不一致就改报告
   - 测试通过 → 评审完成
   - 测试失败 → 回滚修复，将问题标记为需人工处理
   - **`checks` 不手写**：收尾的 `scripts/pdlc-advance.sh` 会跑 unit、coverage、lint、e2e、perf、migration_lint 并写入（`e2e`、`perf`、`migration_lint` 没配置时为 `null`，不影响 `ok`）；
     退出码三态语义与「命令跑不了 = yml 过期信号」见下方 check 命令规则
7. **收尾判定**（交互与 `--autonomous` 一致——「评审通过」只有一个定义）：
   - 「需人工处理/需人工确认」表中存在**阻塞级**项 → 不推进：`bash scripts/pdlc-advance.sh <功能ID> --stage review --next pdlc-ship --blocked "评审存在阻塞级待人工项" <项目根>`；
     `--autonomous` 下另输出 blocked 哨兵交还人类。交互模式下可以把阻塞项列给用户：用户当场明确放行的，在评审报告里记「人工放行：<项> · <理由>」后不再算阻塞
   - 仅有非阻塞级人工项 → 记录在案，`bash scripts/pdlc-advance.sh <功能ID> --stage review --next pdlc-ship --produced <评审报告> <项目根>`：
     `--produced` 只列评审报告（和本阶段新写的测试文件），不用把评审过的代码文件都列上。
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

## 没过时脚本会自己重跑核实

`unit` / `coverage` / `e2e` 没过时，脚本用同一条命令再跑最多两次，分清「真的没过」和「时好时坏」，结论在 stderr：

- **「不稳定」**：同一份代码有时过有时不过。值仍是 `false`，重跑变绿不算通过。报告里照抄点名的测试，提示用 `/pdlc-fix` 修；不要自己再重跑，不要为它改业务代码
- **「每次都是同样的测试没过」**：真的没过，按正常失败处理
- **「每次没过的测试不一样」**：只有部分测试出现的，可能时好时坏，也可能是前面的失败让它没跑到。先修每次都没过的，修完再看
- **「没有核实」**：跑一次太久或重跑没跑成，报告里照实写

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
| `2` | 脚本跑不了（参数错、缺 jq、状态文件损坏） | 参数错就改正重跑；缺 jq 才按下面的格式手写，并在报告里写明「状态机未经脚本写入」 |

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
      "started_at": "<ISO 8601；没记过就省略，不要补猜>",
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
