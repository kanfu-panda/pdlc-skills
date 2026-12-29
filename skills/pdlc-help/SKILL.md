---
name: pdlc-help
description: 不知道该用哪个 PDLC 命令时用——说一句想做的事（如「接口偶发超时」「老项目怎么接入」「怎么发版」），结合项目现状推荐命令和先后顺序；只给建议，不替用户去做；不带参数则列出现在能做的事和常见场景
argument-hint: "[想做的事，一句话]"
allowed-tools: Read, Glob, Grep, Bash
layer: 1
stage: ops
produces: []
requires: []
next_step: null
terminal_state: null
---

# PDLC 使用指引

把「我想做 X」翻译成该跑的 PDLC 命令。**只读**：不写任何文件，不替用户执行推荐的命令——推荐给人看，跑不跑由人定。

想做的事听起来像是要你直接动手（「出一份质量报告」「把这个 bug 修了」「发个版」），也一样只回答该跑哪几条命令、按什么顺序、为什么，然后停下。
不要转去执行被推荐的那个命令，也不要自己把事情做了——用户调本命令，就是想先知道该怎么走。

想做的事: $ARGUMENTS

## 第一步：看项目现状（只读，几条命令就够）

在项目根执行，逐项记下结果，后面的推荐要用：

| 看什么 | 怎么看 | 影响推荐 |
|---|---|---|
| 有没有代码 | 项目根除 `docs/`、`.git/` 外有没有源码或构建文件（`package.json`、`pom.xml`、`go.mod`、`pyproject.toml`、`Cargo.toml` 等） | 空目录 → 先 `/pdlc-bootstrap` |
| 接入过 PDLC 没有 | `docs/.pdlc-state/` 下有没有 `F*.json` / `B*.json`，`docs/01_requirements/prd/` 下有没有 PRD | 有代码却都没有 → 先 `/pdlc-adopt scan` |
| 检查命令立起来没有 | `docs/00_standards/test-commands.yml` 是否存在 | 没有 → 各阶段的测试、lint 结果只能记「无法判定」，推荐先 `/pdlc-test-setup` |
| 进行中的功能 | 每个状态文件的 `current_stage`、`next_step`、`last_phase_result.ok`、`blocked_reason`（有 `jq` 用 `jq -r`，没有就 Read） | 有阻塞的先报阻塞原因；有待推进的给出它的下一条命令 |
| 项目里的 AI 知不知道用 PDLC | `CLAUDE.md`、`AGENTS.md` 里有没有 `pdlc:project-note` 标记 | 都没有 → 顺带提一句 `/pdlc-adopt note` |

状态文件很多时只统计各阶段的个数，详细列出阻塞的和最近更新的 3 个，别把整份清单倒出来。

## 第二步：推荐

**带了参数**（用户说了想做什么）：

1. 在下面的场景表里找最贴近的一行或几行。用户的说法和表里不一样很正常（「页面卡」「SQL 跑得慢」「上线前想检查一下」），按意思匹配
2. 结合第一步的现状调整：前置条件没满足的，先推荐前置命令（例如想跑 `/pdlc-quality` 但没有 `test-commands.yml` → 先 `/pdlc-test-setup`）
3. 拿不准是哪一类时，给 2 个候选并写明怎么选（「如果是 A 情况用 X，如果是 B 情况用 Y」），不要只问一句「你想做什么」就停
4. 表里没有对应的事（PDLC 不管的，如改服务器配置、写营销文案）→ 如实说 PDLC 没有对应命令，不硬套

**没带参数**：按现状给出「现在最该做的 1～3 件事」（有阻塞的功能、待推进的功能、缺的地基），再附上场景表各分组的标题和每组最常用的一行，提示「说一句想做的事，我帮你挑命令」。

**只推荐表里有的命令和参数**，不编造不存在的命令、子命令或参数。

## 输出格式

```
📍 项目现状：<一两句话：有没有接入、几个功能在哪一步、缺什么地基>

👉 建议这样做：
1. <命令，可直接复制>    ——<为什么是它，一句话>
2. <下一条命令（如有）>  ——<为什么>

✅ 做完会得到：<落盘的文件 / 状态变化>
⚠️ 先满足：<前置条件；没有就省略这一行>
```

推荐的命令在其它工具里（Codex、Cursor 等没有斜杠命令时）用自然语言说：「按 pdlc-feature 做：<需求>」。

## 场景表

<!-- @include templates/prompts/scenario-map.md（已内联于下方，无需另读） -->
### 开始用

| 我想… | 用这个 | 会得到什么 |
|---|---|---|
| 空目录起一个新项目 | `/pdlc-bootstrap` | 服务 / 应用拆分、技术栈、目录骨架和 PDLC 文档目录 |
| 已有代码的老项目接入 | `/pdlc-adopt scan`，看过报告再 `/pdlc-adopt init` | scan 只读扫描出健康检查报告；init 逆向生成基线文档，不改代码 |
| 测试、lint、覆盖率按真实命令判定 | `/pdlc-test-setup` | 每条命令真跑过才写进 `test-commands.yml`，之后各阶段按退出码判，不由 AI 自己说「过了」 |
| 让项目里的 AI 知道本项目用 PDLC | `/pdlc-adopt note` | 往 `CLAUDE.md` / `AGENTS.md` 写一小段用法说明，换会话、换工具都照着走 |
| 给新同事一份上手文档 | `/pdlc-onboard` | `docs/03_development/onboard-guide.md` |
| 不知道该用哪个命令 | `/pdlc-help <想做的事>` | 结合项目现状推荐命令和先后顺序 |

### 做功能、修 bug

| 我想… | 用这个 | 会得到什么 |
|---|---|---|
| 一句话做完一个功能 | `/pdlc-feature <需求>`，小功能加 `--lite` | PRD → 设计 → 红灯测试 → 实现 → 评审，停在「评审通过、待发布」 |
| 一步一步自己把关 | `/pdlc-prd` → `/pdlc-design` → `/pdlc-tdd` → `/pdlc-implement` → `/pdlc-review` | 每步一份文档，状态文件记下走到哪一步 |
| 功能做到一半，需求要改 | `/pdlc-prd <功能ID> --change "<改了什么>"` | 改好 PRD，列出受影响的验收标准、设计、测试、代码，由你确认从哪一步重做；没登记就改了 PRD 的，后面的阶段会拦下 |
| 修 bug | `/pdlc-fix <现象>`，再 `/pdlc-review` | 先写复现的测试再修，缺陷记录落盘 |
| 线上报错了，手里有堆栈或日志 | `/pdlc-fix <贴堆栈，或日志文件路径>` | 合并同类异常、定位到出错的代码行，再写测试、修复 |
| Java 服务卡死、CPU 飙高、内存溢出 | `/pdlc-fix <现象>`，再把导出的文件给它 | 先给你导线程快照等文件的命令；再指出死锁、占着锁不放的线程、借光的连接池、最耗 CPU 的代码行、在涨的对象，然后修复 |
| 测试时好时坏 | `/pdlc-fix <哪条测试>` | 先连跑复现、分清是测试的毛病还是代码真有并发问题，修完连跑 10 次都过才算好；推进阶段时脚本会自己重跑核实并点名 |
| 改结构、不改行为 | `/pdlc-refactor <目标>` | 测试不够先补，动手前留底；收尾时原有测试被改过、对外接口变了就不放行 |
| 补端到端测试 | `/pdlc-e2e <功能ID>` | 按 PRD 验收标准写 E2E 用例并真跑 |
| 把功能拆成任务跟踪 | `/pdlc-task <功能ID>` | `docs/06_tasks/` 下的任务清单，每个任务写明改哪些文件、对应哪条验收标准、依赖谁 |
| 看进度、谁卡住了 | `/pdlc-status` | 每个功能在哪一步、卡在哪、下一步该跑什么 |
| 看同事在别的分支上的进度 | `/pdlc-status --branches` | 先 `git fetch`；每个功能最新进度在哪个分支、谁提交的，当前分支落后没有，有没有两个人各推各的 |
| 多个功能无人值守推到待发布 | 一个：`/pdlc-loop-run <功能ID>`；多个并行：外部驱动 `pdlc-loop.sh`（随 `/pdlc-loop-run` 附带，用法见使用手册场景 G） | 每步全新进程，失败、卡住、超预算即停，绝不自动发布 |

### 性能与数据库

| 我想… | 用这个 | 会得到什么 |
|---|---|---|
| 接口慢，要优化 | `/pdlc-perf <目标>` | 先测基线再逐项改，报告写改前改后的实测数字；测不了只出分析、不改代码 |
| 从慢查询日志找最耗时的 SQL | `/pdlc-adopt scan --slow-log <日志>` | MySQL 慢日志或 PostgreSQL duration 日志按总耗时排出 Top N，只读、不连库 |
| 没有慢查询日志，也想找最耗时的 SQL | `/pdlc-adopt scan --top-sql <导出文件>` | 先用 `pdlc-topsql.sh --sql` 打印只读查询去库上导出，再按总耗时排出 Top N（MariaDB 要开 `performance_schema`，PostgreSQL 要装 `pg_stat_statements`） |
| 弄清一条 SQL 为什么慢（多表关联、全表扫描） | EXPLAIN 导成 JSON，交给 `/pdlc-perf` 或 `/pdlc-review` | 点名全表扫描、关联列缺索引、类型转换、扇出、列上套函数、深分页等，给 MySQL / PostgreSQL 各自的改法 |
| 偶发超时、日志里有死锁 | `/pdlc-adopt scan --locks <文件>`，或 `/pdlc-perf` | 读 InnoDB STATUS、错误日志或 PostgreSQL 日志，列出死锁双方、长事务和锁等待，看得出原因时给改法 |
| 索引太多、写入变慢，想清理没用的索引 | `/pdlc-adopt scan --indexes <文件>`，或 `/pdlc-perf` | 点名重复、被覆盖、长期没用到的索引，给出先设为不可见再删的语句；导出用的只读查询由脚本打印 |
| 设计表结构和索引 | `/pdlc-db-design <功能ID>` | 表结构、索引、ER 图 |
| 生成迁移脚本 | `/pdlc-db-migrate <描述>` | 沿用项目的迁移工具，逐条对照迁移安全清单（大表加索引不锁写） |

### 质量与安全

| 我想… | 用这个 | 会得到什么 |
|---|---|---|
| 出一份能签字放行的质量报告 | `/pdlc-quality`（第一次加 `--init`） | 覆盖率、核心流程 E2E、lint、性能预算逐项红绿；Markdown 真源 + 可打印的 HTML |
| 改了已有接口，怕影响调用方；调外部服务、收消息，怕超时或重复执行 | `/pdlc-review <功能ID>` | 与线上版本逐项比接口，点名破坏性变更；查超时、重试、幂等、事务边界，每条写到 `文件:行` |
| 安全审计 | `/pdlc-security <模块>` | 先跑依赖漏洞与密钥扫描，再按语言搜拼接 SQL（MyBatis `${}` 等），审鉴权与敏感数据 |
| 跑 lint 并自动修 | `/pdlc-lint` | 按项目的 lint 配置检查、修复 |

### 发布与复盘

| 我想… | 用这个 | 会得到什么 |
|---|---|---|
| 发版 | `/pdlc-ship`；合并后 `/pdlc-ship --tag-after-merge` | 升 VERSION、写 CHANGELOG 和发布说明（可直接当 PR 描述）；打 tag 由人确认 |
| 已经用别的流程发了版，状态还是待发布 | `/pdlc-ship --record <版本号> [功能ID…]` | 只把功能登记成已发布，不改版本号、CHANGELOG、tag；不给功能ID就列出待发布的请你勾选 |
| 写部署手册 | `/pdlc-deploy v<版本>` | 部署步骤、回滚方案、上线前检查清单；只写手册，不执行部署 |
| 还没发版时刷新 CHANGELOG | `/pdlc-changelog` | 按 git 记录更新「未发布」一段 |
| 迭代复盘 | `/pdlc-retro` | 各阶段耗时的趋势报告；用过循环驱动的，另汇总被拦次数和卡点；列出最常时好时坏的测试 |

### 设计与工程

| 我想… | 用这个 | 会得到什么 |
|---|---|---|
| 页面和交互设计 | `/pdlc-ui-design <页面>`；要配色、字体、组件规范用 `/pdlc-ui-design-pro` | 线框、交互流程、四种状态；pro 版加视觉设计系统 |
| 系统架构总览 | `/pdlc-arch` | `docs/ARCHITECTURE.md` |
| 加一个后端服务 / 前端应用 | `/pdlc-add-service <名>` / `/pdlc-add-app <名>` | 跟随项目已有的布局和技术栈 |
| 按设计生成代码骨架 | `/pdlc-code-gen <目标>` | 分层、接口、模型的骨架代码 |
| 前端联调要 Mock | `/pdlc-api-mock <接口>` | Mock 数据与 Mock 服务配置 |
| 国际化 | `/pdlc-i18n <语言>` | 抽出硬编码文案，生成多语言资源文件 |

### 治理与设置

| 我想… | 用这个 | 会得到什么 |
|---|---|---|
| 维护编码规范 | `/pdlc-standard add` | `docs/00_standards/` 下的规范文档与索引 |
| 理清功能之间的依赖、替代关系 | `/pdlc-relate` | 关系图，以及改一个功能会影响哪些 |
| 状态栏、护栏开关 | `/pdlc-settings` | 状态栏显示当前阶段；护栏拦下直接改状态文件 |
| 自己写外层循环，问下一步 | `/pdlc-loop-next <功能ID>` | 只打印下一条该跑的命令 |

> 在没有斜杠命令的工具里（Codex、Cursor 等），用自然语言说「按 pdlc-feature 做：<需求>」即可。
<!-- @include-end templates/prompts/scenario-map.md -->

完整说明、每个命令的参数和典型场景的操作步骤，见使用手册：https://github.com/kanfu-panda/pdlc-skills/blob/main/docs/usage-guide.md

## 自检

- [ ] 推荐的每个命令都在上面的场景表里，参数照表里写
- [ ] 推荐结合了第一步看到的现状（前置条件、阻塞），不是只按字面匹配
- [ ] 没有写入或修改任何文件，没有替用户执行推荐的命令
