---
name: pdlc-db-design
description: 按 PRD 设计数据库表结构、索引与 ER 图，产出 docs/02_design/database/ 设计文档；生成迁移脚本用 /pdlc-db-migrate
argument-hint: "<功能ID | 数据模型描述>"
allowed-tools: Read, Write, Edit, Glob, Grep, Bash
layer: 3
stage: design
produces:
  - docs/02_design/database/**
requires: []
next_step: null
terminal_state: null
---

# 数据库设计

<!-- @include templates/prompts/iron-law-tool.md（已内联于下方，无需另读） -->
⛔ **IRON LAW · 不可违反的硬门禁（工具型命令）**

本命令不是主链路上的阶段：**不追加 `history`，不改 `current_stage` / `next_step` / `last_phase_result`**，也不为此分配功能ID。以下规则不可协商：

1. **文件必须落盘**：正文要求创建的文件必须作为实际文件写入磁盘，不可仅在对话中输出（只要求在对话里输出的，照正文办）。
2. **自检必须执行**：产出后按本命令的自检项逐项核对，不得以"已经很好了"为由跳过。
3. **防循环**：修复只做一次，不递归。修不了的问题记进报告，继续往下走。

**违反任一条 = 立即中止当前命令，输出违规详情，等待人工介入。**
<!-- @include-end templates/prompts/iron-law-tool.md -->

根据需求和 API 设计文档，创建数据库设计方案。

## PDLC 前置检查（必须执行，不可跳过）

1. 从用户输入中提取功能名称关键词
2. 在 `docs/01_requirements/prd/` 目录下搜索包含该关键词的 PRD 文档
   - 匹配新格式：`F<日期>-<编号>-*<关键词>*-prd.md`
   - 匹配旧格式：`YYYYMMDD-*<关键词>*-prd.md`
   - 同时检查文件内容中是否包含该关键词
3. **未找到** → 输出以下信息后**立即停止，不继续执行**：
   ```
   ⛔ PDLC 守卫：未找到与「<功能名>」相关的 PRD 文档。
   数据库设计必须基于已有的 PRD。请先运行：
   👉 /pdlc-prd <需求描述>
   ```
4. **找到** → 提取功能ID（如 `F20260326-090000`），读取该 PRD 内容，继续执行

## 工作流程

1. **阅读需求**: 阅读找到的 PRD 文档
2. **阅读 API 设计**: 阅读 `docs/02_design/api/` 下同功能ID的 API 设计文档（如有）
3. **梳理数据模型**: 识别实体、属性、关系
4. **ER 图**: 用文本方式描绘实体关系图
5. **表结构定义**: 逐表定义字段、类型、约束
6. **查询清单与索引设计**: 先按下方「查询清单」列出本功能要执行的每条查询，再按清单设计索引——每个索引都能对应到清单里的查询，
   每条查询都写了用到的索引或不需要的理由
7. **输出设计文档**: 在 `docs/02_design/database/` 下创建数据库设计文档

## 文档内容

- **文件名格式**: `<功能ID>-<功能名>-db.md`（如 `F20260326-090000-user-auth-db.md`）
  - 若 PRD 为旧格式无功能ID，则使用旧格式 `YYYYMMDD-<模块名>-db.md`
- **文档顶部必须包含 PDLC 追溯头**：
  ```
  <!-- PDLC-TRACE -->
  <!-- 功能ID: F20260326-090000 -->
  <!-- 功能名称: user-auth -->
  <!-- 阶段: 设计 -->
  <!-- 前置文档: docs/01_requirements/prd/F20260326-090000-user-auth-prd.md -->
  ```

### ER 图格式
```
[用户] 1──N [订单] N──N [商品]
  │                       │
  └───N [地址]    [库存] 1─┘
```

### 表结构格式
| 字段 | 类型 | 可空 | 默认值 | 索引 | 描述 |
|------|------|------|--------|------|------|

### 必须包含
- 公共字段约定（id、created_at、updated_at、deleted_at 等）
- 主键策略（自增/UUID/雪花ID）
- 软删除策略
- 分表分库策略（如数据量大）
- 数据迁移方案（DDL 变更脚本）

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
- 字段命名使用 snake_case
- 枚举值必须有中文说明
- 考虑数据量增长后的性能影响

设计目标: $ARGUMENTS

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
✅ 数据库设计文档 完成
📦 产出：docs/02_design/database/<功能ID>-<功能名>-db.md
👉 下一步：（本次流程结束，无后续）
```
