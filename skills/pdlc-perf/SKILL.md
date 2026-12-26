---
name: pdlc-perf
description: 接口慢、慢查询、多表关联变慢、偶发超时或死锁时用——先测基线，再逐项改、同一命令复测，报告写优化前后的实测数字；测不了就只出分析
argument-hint: "<功能ID | 优化目标>"
allowed-tools: Read, Write, Edit, Glob, Grep, Bash
layer: 3
stage: quality
produces:
  - docs/04_testing/perf/<feature-id>-report.md
requires: []
next_step: null
terminal_state: null
---

# 性能优化

<!-- @include templates/prompts/iron-law-tool.md（已内联于下方，无需另读） -->
⛔ **IRON LAW · 不可违反的硬门禁（工具型命令）**

本命令不是主链路上的阶段：**不追加 `history`，不改 `current_stage` / `next_step` / `last_phase_result`**，也不为此分配功能ID。以下规则不可协商：

1. **文件必须落盘**：正文要求创建的文件必须作为实际文件写入磁盘，不可仅在对话中输出（只要求在对话里输出的，照正文办）。
2. **自检必须执行**：产出后按本命令的自检项逐项核对，不得以"已经很好了"为由跳过。
3. **防循环**：修复只做一次，不递归。修不了的问题记进报告，继续往下走。

**违反任一条 = 立即中止当前命令，输出违规详情，等待人工介入。**
<!-- @include-end templates/prompts/iron-law-tool.md -->

对指定服务或应用进行性能分析并提出优化方案。

## 分析维度

### 后端性能
- **数据库层**: 慢查询、N+1 问题、缺失索引、全表扫描
- **缓存层**: 缓存命中率、缓存策略（过期/淘汰）、缓存穿透/击穿/雪崩
- **接口层**: 响应时间、并发处理、连接池配置
- **代码层**: 算法复杂度、内存泄漏、不必要的序列化/反序列化

### 前端性能
- **加载性能**: 首屏时间、资源体积、代码分割、懒加载
- **运行时性能**: 不必要的重渲染、大列表虚拟滚动、防抖/节流
- **网络优化**: 请求合并、资源压缩、CDN 配置
- **缓存策略**: 浏览器缓存、Service Worker、本地存储

## 工作流程

> 没有测量就没有优化：**改代码之前先有基线，改完之后用同一把尺子复测**。

1. **定指标与测量手段**：要优化的指标（接口 p50 / p95 延迟、吞吐、查询耗时、首屏时间、包体积、内存）及能**重复执行**的测量命令——
   项目已有的 benchmark / 压测脚本、`EXPLAIN ANALYZE`、Lighthouse CLI、`hyperfine`、`time` 等。
   **找不到可重复的测量手段** → 只做分析、给方案，**不改代码**，报告里标「未测量」
2. **测基线**：同一命令至少跑 3 次取中位数，记下环境（机器、数据量、并发数）；测量命令输出里有 `PDLC-PERF-CONDITIONS:` 行（`rows=…; concurrency=…; rounds=…; cache=cold|warm|unknown; dataset=rebuilt|reused|unknown`）就把原文记进报告，没有就建议脚本加上这一行
3. **识别瓶颈**：有 profile / 慢查询日志 / 火焰图就以它为准，读代码推测只作补充，并注明是推测。
   - 有慢查询日志：`bash <本 skill 目录>/scripts/pdlc-slowlog.sh --top 10 <日志>` 按总耗时排出 Top N（`scripts/pdlc-slowlog.sh` 认 MySQL 慢日志与 PostgreSQL duration 日志（文本、csvlog、jsonlog），只读、不连库）；
     要 EXPLAIN 其中某一名时，用 `--sample <排名>` 取出能直接执行的原句（PostgreSQL 扩展协议的占位参数已代入日志里的参数值），不要自己往指纹的 `?` 里编值。
     原句带真实参数值，报告里只写排名和指纹
   - 没有慢日志：`bash <本 skill 目录>/scripts/pdlc-topsql.sh --sql mysql`（或 `pg`）打印一段只读查询，请用户在库上执行、存成文件，再跑 `bash <本 skill 目录>/scripts/pdlc-topsql.sh --top 10 <文件>`，
     从数据库自带的语句统计里排出 Top N。统计是累计值：要看「现在慢在哪」、或对比优化前后，隔一段时间导两次，用 `--before <较早的那份>` 只看中间那段。
     `--explain <排名>` 打印该拿去 EXPLAIN 的语句。`scripts/pdlc-topsql.sh` 退出 3 是「无法判定或排名不全」，不是没有慢 SQL
   - 怀疑缺索引的查询：在能连的库上导出 EXPLAIN JSON（MySQL `EXPLAIN FORMAT=JSON …`，PostgreSQL `EXPLAIN (ANALYZE, FORMAT JSON) …`——ANALYZE 会真执行，写语句包在 `BEGIN … ROLLBACK` 里，
     每条一个文件；MySQL 带关联的查询在 EXPLAIN 之后紧接着执行 `SHOW WARNINGS`，输出另存一个文件），跑 `bash <本 skill 目录>/scripts/pdlc-explain.sh <文件>...`
     找出大表全表扫描、整段扫描索引、大排序和 1739（关联列类型或字符集不一致）；多表关联还会给「关联诊断」，点名关联列缺索引、类型转换、可能扇出、
     关联后才排序这几种原因和改法；「写法诊断」点名列上套函数、前导通配 LIKE、OR 跨列、相关子查询、深分页、嵌套循环反复扫内层，并给出 MySQL 与 PostgreSQL 各自的改法。改完后再导一次、再跑一次，前后两次的输出都贴进报告。`scripts/pdlc-explain.sh` 退出 3 是「无法判定」，不是没问题
   - 慢在等锁（接口偶发超时、日志里有死锁、单跑 SQL 却很快）：在库上导出 `SHOW ENGINE INNODB STATUS\G`（MySQL），或取开了 `log_lock_waits` 的 PostgreSQL 服务器日志，
     跑 `bash <本 skill 目录>/scripts/pdlc-locks.sh <文件>...`。它列出死锁双方的语句与持有 / 等待的锁、ACTIVE 超过 10 秒的长事务（`--long-tx-sec` 可调）和锁等待，
     只在看得出依据时给建议（加锁顺序相反、条件列疑似没有索引导致锁范围过大、先查后插的间隙锁、事务里夹着外部调用、外键列没有索引、改表结构等表锁）。
     改完后在同样的并发下复现一次、再导一次，前后两次的输出都贴进报告。`scripts/pdlc-locks.sh` 退出 3 是「认不出格式」，不是没问题
   - 接口慢、单条 SQL 却都不慢（疑似 N+1 或循环里逐条写库）：打开应用自己的 SQL 日志（MyBatis mapper 包设 DEBUG、Hibernate `org.hibernate.SQL` 加参数绑定 TRACE、
     p6spy、Django `django.db.backends`、SQLAlchemy `echo`、GORM `logger.Info`、sqlx `RUST_LOG=sqlx=debug`），把慢的那个请求走一次，
     跑 `bash <本 skill 目录>/scripts/pdlc-sqllog.sh <日志>`。它按指纹统计每条语句执行了几次，点名同一线程里换着参数连续执行 5 次以上的语句（`--min` 可调）：
     查询是 N+1，写入是循环逐条写。`scripts/pdlc-sqllog.sh` 退出 1 = 有嫌疑，3 = 无法判定（不是没问题）。要 EXPLAIN 某一名时用 `--sample <排名>` 取出参数已代回的原句；
     原句带真实参数值，报告里只写排名和指纹。改完后把同一个请求再走一次、再跑一次，前后两次的输出都贴进报告
   - 写入慢、索引很多的表，或打算再加一个索引之前：`bash <本 skill 目录>/scripts/pdlc-indexes.sh --sql mysql`（或 `pg`）打印一段只读查询，请用户在主库和每个从库上各执行一次、存成文件，
     再跑 `bash <本 skill 目录>/scripts/pdlc-indexes.sh <文件>...`。它列出重复、被最左前缀覆盖、统计满 30 天仍没用到的索引。`scripts/pdlc-indexes.sh` 退出 3 是「无法判定」，不是没问题。
     删之前先在代码里搜索引名（`FORCE INDEX` 写死名字的会报错），MySQL 8 先设为不可见观察一段时间；新加的 `(a, b)` 覆盖了旧的 `(a)` 时，同一次优化里把旧的列为待删
   - 慢在 Java 进程自己（CPU 高、线程都在等、垃圾回收频繁，而数据库不慢）：`bash <本 skill 目录>/scripts/pdlc-jvm.sh --how` 打印导出命令，请用户在压测或变慢的当下执行，
     再跑 `bash <本 skill 目录>/scripts/pdlc-jvm.sh --root <项目根> <文件>...`，点名最耗 CPU 的代码、一直没放的锁、借光的连接池、在涨的对象。`scripts/pdlc-jvm.sh` 退出 3 是「无法判定」，不是没问题。改完后同样并发下再导一次对比
   - 加索引、改表结构要写成迁移，走 `/pdlc-db-migrate`（它会对照迁移安全清单，大表加索引不锁写）
4. **一次只改一项**：按投入产出比排序，逐项实施
5. **复测**：同一命令、同一环境、同样次数，并记下复测时的 `PDLC-PERF-CONDITIONS:` 行，与基线那一行的 `cache`、`dataset` 对照——冷热或数据不同的前后两次不可比，要先对齐再下结论；**没有可测提升的改动回退**，不留「理论上更快」的改动
6. **确认行为不变**：跑 `docs/00_standards/test-commands.yml` 的 `unit`，测试必须仍然通过
7. **【必须创建文件】** 在 `docs/04_testing/perf/` 下创建性能优化报告：`<功能ID>-report.md`（不针对具体功能时用 `YYYYMMDD-<服务名>-report.md`）

> ⚠️ **必须创建文件，不可仅在对话中输出。**

## 报告格式

**文档顶部包含 PDLC 追溯头**：
```
<!-- PDLC-TRACE -->
<!-- 功能名称: <服务名> -->
<!-- 阶段: 性能优化 -->
<!-- 创建时间: <ISO 8601> -->
```

**报告内容**：

| 序号 | 位置 | 问题描述 | 优化方案 | 测量命令 | 优化前 | 优化后 | 结论 |
|------|------|----------|----------|----------|--------|--------|------|

> 「优化前 / 优化后」填实测中位数（带单位与环境）；没测的填「未测量」，结论写「未验证」，不得填预期值冒充。

**创建后验证**：确认文件已存在于 `docs/04_testing/perf/` 目录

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
- 优化方案按投入产出比排序（性价比高的优先）
- 给出优化前后的代码对比
- 不要为了优化而牺牲代码可读性

优化目标: $ARGUMENTS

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
✅ 性能优化报告 完成
📦 产出：docs/04_testing/perf/<feature-id>-report.md
👉 下一步：（本次流程结束，无后续）
```
