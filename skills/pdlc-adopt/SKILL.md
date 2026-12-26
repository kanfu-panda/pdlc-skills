---
name: pdlc-adopt
description: 已有代码、还没有 PDLC 文档的老项目接入——只读扫描后逆向生成基线文档并做健康检查，不改代码；note 往 CLAUDE.md / AGENTS.md 写一段本项目的 PDLC 用法说明；空目录新项目用 /pdlc-bootstrap
argument-hint: "<scan | init | note [off]> [项目目录] [--slow-log <慢查询日志>...] [--locks <锁现场文件>...] [--indexes <索引导出文件>...] [--top-sql <语句统计导出文件>]"
allowed-tools: Read, Write, Edit, Glob, Grep, Bash
layer: 3
stage: lifecycle
produces:
  - docs/**
  - CLAUDE.md
  - AGENTS.md
requires: []
next_step: null
terminal_state: null
---

# 旧项目接入 PDLC

<!-- @include templates/prompts/iron-law-tool.md（已内联于下方，无需另读） -->
⛔ **IRON LAW · 不可违反的硬门禁（工具型命令）**

本命令不是主链路上的阶段：**不追加 `history`，不改 `current_stage` / `next_step` / `last_phase_result`**，也不为此分配功能ID。以下规则不可协商：

1. **文件必须落盘**：正文要求创建的文件必须作为实际文件写入磁盘，不可仅在对话中输出（只要求在对话里输出的，照正文办）。
2. **自检必须执行**：产出后按本命令的自检项逐项核对，不得以"已经很好了"为由跳过。
3. **防循环**：修复只做一次，不递归。修不了的问题记进报告，继续往下走。

**违反任一条 = 立即中止当前命令，输出违规详情，等待人工介入。**
<!-- @include-end templates/prompts/iron-law-tool.md -->

扫描现有项目结构，逆向生成基线文档，并进行健康检查发现潜在问题。让旧项目平滑接入 PDLC 流程。

## 核心原则

- **只生文档，不动代码**：不修改任何现有代码，仅生成基线文档
- **增量接入**：旧代码标记为"已接入基线"，只有新功能走完整 PDLC
- **守卫畅通**：生成的基线文档满足守卫检查，后续命令不再被阻断

## 子命令解析

从本命令的参数中解析子命令：

| 子命令 | 说明 |
|--------|------|
| `scan` | 扫描项目，输出接入报告 + 健康检查报告（不写任何文件，只读分析） |
| `init` | 根据扫描结果，逆向生成基线文档到 docs/ 目录 |
| `note` | 往项目的 `CLAUDE.md` / `AGENTS.md` 写入（或刷新）一段「本项目用 PDLC」的用法说明；`note off` 移除这段 |

如果未提供子命令或无法识别，输出以上帮助信息后停止。

---

## scan 子命令

**全程只读，不创建/修改任何文件，只在终端输出报告。**

### 第一步：项目结构识别

1. **技术栈检测**
   - 检查特征文件：`package.json`、`pom.xml`、`build.gradle`、`go.mod`、`requirements.txt`、`Pipfile`、`Cargo.toml`、`mix.exs` 等
   - 识别框架：Spring Boot、Express、NestJS、FastAPI、Gin、Echo、Django、Rails 等
   - 检查前端框架：`react`、`vue`、`next`、`angular`（从 package.json 依赖推断）

2. **服务/应用识别**
   - 微服务：扫描 `backend/services/` 或具有独立启动入口的子目录
   - 单体服务：根目录即为服务
   - 前端应用：扫描 `frontend/`、`web/`、`app/` 或具有前端框架特征的目录
   - 记录每个服务/应用的名称、技术栈、入口文件

3. **数据库识别**
   - 从配置文件推断数据库类型（MySQL/PostgreSQL/MongoDB/Redis 等）
   - 扫描 ORM 配置（TypeORM/Sequelize/GORM/SQLAlchemy/MyBatis/JPA 等）
   - 检查已有 migration 目录

### 第二步：API 接口提取

按技术栈扫描路由定义：

| 技术栈 | 扫描目标 |
|--------|---------|
| Spring Boot | `@RequestMapping`、`@GetMapping`、`@PostMapping` 等注解 |
| Express/NestJS | `router.get/post/put/delete`、`@Get/@Post` 装饰器 |
| FastAPI | `@app.get/post/put/delete`、`@router.get/post` |
| Go (Gin/Echo) | `r.GET/POST/PUT/DELETE`、`e.GET/POST` |
| Django | `urlpatterns`、`path()`、`re_path()` |

提取信息：HTTP 方法、路径、处理函数名、参数（如能识别）。

### 第三步：数据库结构提取

| 来源 | 提取方式 |
|------|---------|
| ORM Model | 扫描实体类/模型定义，提取表名、字段名、字段类型、关联关系 |
| Migration 文件 | 扫描 `migrations/`、`db/migrate/` 等目录，提取 DDL 变更历史 |
| SQL 文件 | 扫描 `*.sql` 文件，提取 CREATE TABLE 语句 |

### 第四步：已有文档检测

- 检查 `README.md` 内容丰富度
- 检查 `docs/` 目录及子目录
- 检查是否已有 PDLC 文档（`docs/01_requirements/`、`docs/02_design/` 等）
- 如已有 PDLC 文档，标记为"已存在，跳过生成"

### 第五步：健康检查（潜在问题扫描）

对代码进行静态分析级别的检查，按严重程度分级：

#### 🔴 阻断级（必须修复才能安全上线）

- **安全漏洞**
  - SQL 拼接（字符串拼接构建 SQL 而非参数化查询）
  - 硬编码密钥/密码（代码中直接写死的 secret、password、api_key）
  - 未鉴权的敏感接口（涉及用户数据的接口无鉴权中间件）

#### 🟠 严重级（高风险，建议尽快修复）

- **数据风险**
  - 高频查询字段无索引（WHERE/JOIN 条件中的字段无对应索引）
  - 外键关系逻辑不一致（代码中的关联关系与数据库定义不匹配）
  - 无软删除机制（直接物理删除，无法恢复）
- **API 风险**
  - 接口无参数校验（直接使用用户输入，无 validation）
  - 接口无错误处理（缺少 try-catch 或错误中间件）

#### 🟡 一般级（影响质量，建议改进）

- **一致性问题**
  - 文档与代码不一致（如 README 描述的接口与实际不符）
  - Model 定义与数据库 schema 不一致
  - 命名不规范（混用 camelCase 和 snake_case）
- **代码质量**
  - N+1 查询模式（循环中执行数据库查询）
  - 未使用的依赖包
  - 重复代码块

#### 🔵 建议级（优化项）

- 缺少日志记录
- 缺少监控指标
- 缺少 API 文档注解
- 测试覆盖率不足

### 第六步：慢查询 Top N（给了 `--slow-log` 或 `--top-sql` 时）

线上哪些语句最费时间，静态扫代码看不出来，要看日志。用户用 `--slow-log <文件>`（可多个）给了日志时，运行：

```bash
bash <本 skill 目录>/scripts/pdlc-slowlog.sh --top 10 <日志文件>...
```

`scripts/pdlc-slowlog.sh` 只读给定的文件，不连数据库、不执行 SQL。它认 MySQL 慢查询日志（`slow_query_log`）和
PostgreSQL 的 duration 日志（`log_min_duration_statement`；文本、csvlog、jsonlog 都认，同一服务器的几种格式只给一种），把语句归成指纹（常量换成 `?`），按总耗时排序，输出 Markdown 表。
退出码 `1` = 认不出格式，在报告里如实写「日志格式无法识别」，不要写成「没有慢查询」。

拿到表后逐条补两列，写进报告的「四、慢查询 Top N」：

- **代码位置**：按表名、条件列在代码里找出发出这条语句的地方（`文件:行`）；找不到写「未定位」
- **可能原因**：对照第三步提取的索引——条件列或排序列没有索引、平均扫描行数远大于返回行数、同一语句次数特别多（多为 N+1）
  只写看得到依据的原因，看不出就写「需 EXPLAIN 确认」

总耗时排前三、且看得出原因的，同时记进健康检查的 🟠 严重级。写「需 EXPLAIN 确认」的，在报告里给出下一步：
指纹里的 `?` 没法直接 EXPLAIN，先用 `bash <本 skill 目录>/scripts/pdlc-slowlog.sh --sample <排名> <日志文件>...` 取出这一名里
耗时最长那次的原句（PostgreSQL 扩展协议的占位参数已换成日志里的参数值），再在库上执行 `EXPLAIN FORMAT=JSON <原句>`（MySQL）或
`EXPLAIN (ANALYZE, FORMAT JSON) <原句>`（PostgreSQL，注意 ANALYZE 会真执行，写语句先放进事务再回滚），每条存成一个文件，交给 `/pdlc-perf` 分析。
原句带真实参数值，可能含个人信息：报告里只写排名和指纹，不贴原句。

**没有慢日志、开不了慢日志时**，用数据库自带的语句统计。用户用 `--top-sql <文件>` 给了导出结果时，运行：

```bash
bash <本 skill 目录>/scripts/pdlc-topsql.sh --top 10 <文件>
```

`scripts/pdlc-topsql.sh` 只读给定的文件，不连数据库。它按总耗时排出 Top N，并给出看得出的线索（扫得多用得少、时间花在等锁、单次快但次数多等）。MySQL 预编译语句里写死的常量会留在导出文件里，不要把导出文件提交进仓库。拿到表后和上面一样补「代码位置」「可能原因」，写进同一节，并注明数据来自累计统计、统计了多久。
退出码 `0` 已列出；`3` = 统计没开、导出不完整，或有一部分耗时对不上语句——把它说的原因原样写进报告，表还在就照列，但不要写成「没有慢查询」。
要 EXPLAIN 某一名：`bash <本 skill 目录>/scripts/pdlc-topsql.sh --explain <排名> <文件>` 打印该在库上执行的语句。

慢日志和统计都没给时，在报告里提示怎么取，两种任选：
- 不用改配置：`bash <本 skill 目录>/scripts/pdlc-topsql.sh --sql mysql`（或 `pg`）打印一段只读查询，用户自己拿去库上执行、把输出存成文件交回来（MySQL 默认就在统计；MariaDB 要开 `performance_schema`、PostgreSQL 要装 `pg_stat_statements`）
- 要看具体哪一次慢：MySQL 开 `slow_query_log` 并设 `long_query_time`；PostgreSQL 设 `log_min_duration_statement`

### 第七步：死锁、长事务与锁等待（给了 `--locks` 时）

接口偶发超时、日志里有 `Deadlock found` / `deadlock detected`，慢查询日志却看不出问题时，多半卡在锁上。用户用 `--locks <文件>`（可多个）给了锁现场时，运行：

```bash
bash <本 skill 目录>/scripts/pdlc-locks.sh <文件>...
```

`scripts/pdlc-locks.sh` 只读给定的文件，不连数据库。它认三种：MySQL 的 `SHOW ENGINE INNODB STATUS\G` 输出（最近一次死锁 + ACTIVE 超过 10 秒的事务与锁等待，`--long-tx-sec` 可调）、
`innodb_print_all_deadlocks` 写进错误日志的全部死锁（要 `log_error_verbosity = 3`）、PostgreSQL 服务器日志（文本、csvlog、jsonlog 都认；`deadlock detected`，开了 `log_lock_waits` 时还有锁等待；消息要是英文，`lc_messages = 'C'`）。
它列出每个事务的语句、持有与等待的锁，并只在看得出依据时给建议：加锁顺序相反、等值条件却在主键上逐行加 next-key 锁（条件列疑似没有索引）、插入意向锁等间隙锁（先查后插）、
事务开着却空闲（事务里夹着外部调用）、外键检查等锁（PostgreSQL 子表外键列没有索引）、改表结构等表锁。
PostgreSQL 锁等待超过 20 次时按「等待的锁 + 表 + 语句」归并（语句里的字面量换成 `?`），一类一行；要逐条看加 `--all`。
退出码 `0` 没发现，`1` 有发现，`3` = 认不出格式——在报告里如实写「无法判定」，不要写成「没有锁问题」。

拿到输出后，写进报告的「五、死锁与长事务」：按建议里点名的表、条件列和语句在代码里找出发出它的地方（`文件:行`，找不到写「未定位」），
连同建议一起列出；有死锁或空闲长事务的，同时记进健康检查的 🟠 严重级。

没给文件时，在报告里提示怎么取：MySQL 出问题时在库上执行 `SHOW ENGINE INNODB STATUS\G` 存成文件（它只留最近一次死锁，长期排查开 `innodb_print_all_deadlocks` 并把 `log_error_verbosity` 设为 3）；
PostgreSQL 开 `log_lock_waits`，把服务器日志里 `deadlock detected` 前后的几十行交过来。

### 第八步：重复、被覆盖、没用到的索引（给了 `--indexes` 时）

老项目的索引往往只加不删，每多一个，写入就多维护一份。用户用 `--indexes <文件>` 给了导出结果时，运行：

```bash
bash <本 skill 目录>/scripts/pdlc-indexes.sh <文件>...
```

`scripts/pdlc-indexes.sh` 只读给定的文件，不连数据库。多个文件表示同一个库的主库和各个从库，使用次数会合并。它列出：完全重复的索引、是别人最左前缀的索引、统计满 30 天（`--min-days` 可调）
使用次数仍是 0 的索引、建到一半失效的索引（PostgreSQL），并给出先设为不可见再删的语句。唯一索引、主键、外键列上的索引不会列进「没用到」。
退出码 `0` 没发现，`1` 有发现，`3` = 无法判定（导出不完整、统计没开或天数不够）——如实写「无法判定」，不要写成「索引没问题」。

拿到输出后，写进报告的「六、索引」：每个可以删的索引，先在代码里搜它的名字（`FORCE INDEX` 写死了名字的，删掉后语句会报错；ORM 声明和迁移文件里的也要列出来），
被最左前缀顶替的，再搜有没有「只按这几列查、又按主键排序」的查询，有就标「建议保留」。结果补一列「代码里的引用」（`文件:行` 或「无」）。记进健康检查的 🔵 建议级；**本命令不删索引**，要删走 `/pdlc-db-migrate`。

没给文件时，在报告里提示怎么取：`bash <本 skill 目录>/scripts/pdlc-indexes.sh --sql mysql`（或 `pg`）会打印一段只读查询，用户自己拿去库上执行、把输出存成文件交回来；有从库的每个从库也各导一份。

### 输出格式

```
📊 项目扫描报告
━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━

## 一、项目结构

| 项目 | 详情 |
|------|------|
| 技术栈 | Java Spring Boot 2.7 + MySQL 8.0 |
| 后端服务 | 3 个（user-service, order-service, product-service） |
| 前端应用 | 1 个（web-admin, React 18） |
| 数据库 | MySQL（12 张表） |
| 已有文档 | README.md（简略）、无 PDLC 文档 |

## 二、可生成的基线文档

| 文档类型 | 是否可生成 | 内容预估 |
|---------|-----------|---------|
| 基线 PRD | ✅ 可生成 | 从 README + 服务结构推断，需人工补充业务目标 |
| API 设计文档 | ✅ 可生成 | 提取到 45 个接口定义 |
| DB 设计文档 | ✅ 可生成 | 提取到 12 张表结构 |
| 架构概要 | ✅ 可生成 | 3 服务 + 1 前端的依赖关系图 |

## 三、健康检查报告

### 🔴 阻断 (2)

| # | 位置 | 问题 | 风险 | 修复建议 |
|---|------|------|------|---------|
| 1 | user-service/src/.../UserDao.java:45 | SQL 字符串拼接 | SQL 注入 | 改用 PreparedStatement 参数化查询 |
| 2 | config/application.yml:12 | 数据库密码明文硬编码 | 凭证泄露 | 使用环境变量或密钥管理服务 |

### 🟠 严重 (3)
...

### 🟡 一般 (5)
...

### 🔵 建议 (4)
...

━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━
统计：🔴 2 | 🟠 3 | 🟡 5 | 🔵 4 | 总计 14 个问题

## 四、慢查询 Top N
（给了 --slow-log 时按 scripts/pdlc-slowlog.sh、给了 --top-sql 时按 scripts/pdlc-topsql.sh 的表补「代码位置」「可能原因」；没给写「未提供」并附取数的方法）

## 五、死锁与长事务
（给了 --locks 时按 scripts/pdlc-locks.sh 的输出列出语句、代码位置与建议；没给写「未提供」并附取现场的方法）

## 六、索引
（给了 --indexes 时按 scripts/pdlc-indexes.sh 的输出补「代码里的引用」；没给写「未提供」并附导出方法）

💡 建议：先修复 🔴 阻断级问题，再运行 /pdlc-adopt init 生成基线文档。
```

---

## init 子命令

**建议先运行 `scan` 查看报告，再运行 `init` 生成文档。**

### 执行流程

1. 执行与 `scan` 相同的扫描逻辑（收集项目信息）
2. 检查 `docs/` 下是否已有同名基线文档，已存在则跳过（避免覆盖）
3. 创建 PDLC 标准目录结构（如不存在）：
   ```
   docs/
   ├── 00_standards/
   ├── 01_requirements/prd/
   ├── 02_design/
   │   ├── api/
   │   ├── architecture/
   │   └── database/
   ├── 03_development/
   ├── 04_testing/
   ├── 05_deployment/
   └── 07_reviews/code/
   ```
4. 逆向生成基线文档，并把扫描报告落盘（详见下方）
5. 生成接入状态文件
6. 输出生成结果摘要
7. 问一句：「要不要往 `CLAUDE.md` / `AGENTS.md` 写一段本项目的 PDLC 用法说明，让之后的 AI 会话都按 PDLC 走？」
   展示要写的内容和目标文件；用户同意才按下方「note 子命令」写入，不同意就在摘要里提示以后可以跑 `/pdlc-adopt note`

### 基线文档生成规则

所有基线文档以 `ADOPTED-` 前缀命名，与正常 PDLC 文档区分。

所有文档头部包含接入标记：
```markdown
<!-- PDLC-TRACE -->
<!-- PDLC-ADOPTED -->
<!-- 项目名称: my-project -->
<!-- 接入日期: YYYY-MM-DD -->
<!-- 阶段: 接入基线 -->
<!-- 说明: 由 /pdlc-adopt init 自动生成，内容基于代码逆向推断，需人工审核补充 -->
```

#### 基线 PRD

- 路径：`docs/01_requirements/prd/ADOPTED-<项目名>-prd.md`
- 内容来源：README + 服务列表 + API 接口分组推断功能模块
- 包含：项目背景（从 README 提取）、功能模块清单（从代码推断）、技术栈说明
- **明确标注**：`> ⚠️ 以下内容由代码逆向推断，业务目标和用户故事需人工补充`

#### 基线 API 设计文档

- 路径：`docs/02_design/api/ADOPTED-<服务名>-api.md`（每个服务一个）
- 内容来源：路由定义扫描结果
- 包含：接口列表表格（方法、路径、描述、参数）、按模块分组
- 使用 本 skill 目录下的 `assets/api-design-template.md` 的格式
- **明确标注**：`> ⚠️ 接口描述基于函数名推断，请核对补充`

#### 基线 DB 设计文档

- 路径：`docs/02_design/database/ADOPTED-<服务名>-db.md`（每个服务一个）
- 内容来源：ORM Model / Migration / SQL 文件
- 包含：ER 关系图（文本格式）、表结构定义、索引设计、公共字段约定
- 使用 本 skill 目录下的 `assets/db-design-template.md` 的格式
- **明确标注**：`> ⚠️ 表结构从代码提取，请核对与实际数据库是否一致`

#### 基线架构文档

- 路径：`docs/02_design/architecture/ADOPTED-<项目名>-arch.md`
- 内容来源：服务列表 + 依赖关系 + 配置文件
- 包含：系统架构图（文本格式）、服务清单和职责、技术栈说明、服务间通信方式
- **明确标注**：`> ⚠️ 架构描述基于代码结构推断，请核对补充`

#### 扫描报告

- 路径：`docs/07_reviews/code/ADOPTED-<项目名>-scan-report.md`（已存在就覆盖：它是这次扫描的结果，不是累积的记录）
- 内容：与 `scan` 在终端输出的报告相同——项目概况、健康检查、给了 `--slow-log` / `--top-sql` / `--locks` / `--indexes` 时的「四、慢查询 Top N」「五、死锁与长事务」「六、索引」
- 慢查询只写排名和指纹，不贴带真实参数值的原句（与 scan 同一条规则）
- 下面接入状态文件的「健康检查问题跟踪」表只列问题，细节与依据在这份报告里，表前写一行指向它

#### 接入状态文件

- 路径：`docs/00_standards/adopt-status.md`
- 记录各模块的 PDLC 接入状态：

```markdown
# PDLC 接入状态

> 由 `/pdlc-adopt init` 生成于 YYYY-MM-DD

## 接入概况

| 模块 | 基线 PRD | API 设计 | DB 设计 | 架构文档 | 测试覆盖 | 状态 |
|------|---------|---------|---------|---------|---------|------|
| user-service | ✅ | ✅ | ✅ | ✅ | ⚠️ 待补充 | 基线完成 |
| order-service | ✅ | ✅ | ✅ | ✅ | ⚠️ 待补充 | 基线完成 |

## 健康检查问题跟踪

详细依据见 `docs/07_reviews/code/ADOPTED-<项目名>-scan-report.md`。

| # | 级别 | 位置 | 问题 | 状态 |
|---|------|------|------|------|
| 1 | 🔴 | UserDao.java:45 | SQL 拼接 | 待修复 |
| 2 | 🔴 | application.yml:12 | 密码硬编码 | 待修复 |

## 后续建议

1. 人工审核基线文档，补充业务目标和用户故事
2. 修复 🔴 阻断级健康问题
3. 新功能开发使用 `/pdlc-feature` 走完整 PDLC 流程
4. 旧功能改造时从 `/pdlc-design` 开始（基线 PRD 已满足守卫检查）
5. 逐步为核心模块补充单元测试（使用 `/pdlc-tdd`）
```

---

## note 子命令

让进到这个项目的 AI（换了会话、换了工具都一样）知道这里用 PDLC：往项目的 AI 说明文件里写一小段用法。
用户显式运行 `note` 就是同意写入，不再二次确认；写完把改了哪个文件、写了什么原样列出来。

1. **内容**：读本 skill 目录下的 `assets/project-note-template.md`，原样使用（按「要求」里的产出语言规则翻译正文，起止标记不翻译、不改动）
2. **写到哪**：
   - 项目根已有 `CLAUDE.md` 和 / 或 `AGENTS.md` → 每个已有的都写。两个都在就两个都写：其中一个还没有这段，按第 3 条追加，不是跳过
   - 两个都没有 → 在 Claude Code 里新建 `CLAUDE.md`，在其它工具里新建 `AGENTS.md`
3. **怎么写**（重复运行不叠加）：
   - 文件里已有 `<!-- pdlc:project-note:start` … `<!-- pdlc:project-note:end -->` → 只把这一段整体换成模板内容，段外一个字不动
   - 没有 → 追加到文件末尾，前面空一行
4. **`note off`**：删掉起止标记及其之间的内容，段外不动；删完文件只剩空白的，把文件也删掉并说明
5. 只动这两个文件，不碰 `docs/` 和代码

---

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
- scan 子命令**严格只读**，不创建/修改任何文件
- init 子命令不修改任何现有代码文件，只在 `docs/` 目录下创建文档；结尾问到的用法说明，用户同意后才按 note 子命令写
- note 子命令只改项目根的 `CLAUDE.md` / `AGENTS.md` 里起止标记之间的那一段
- 已存在的文档不覆盖，跳过并提示
- 基线文档中需人工补充的部分用 `> ⚠️` 引用块明确标注
- 健康检查问题必须给出具体的文件路径和行号
- 读取 本 skill 目录下的 `assets/adopt-report-template.md` 模板作为格式参考

接入操作: $ARGUMENTS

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

**本命令的 handoff 输出**（scan / init）：

```
✅ PDLC 接入基线文档 完成
📦 产出：docs/**（基线文档集）
👉 下一步：（本次流程结束，无后续）
```

note 子命令用这一份：

```
✅ 项目 AI 说明：
   CLAUDE.md：<已写入 | 已是最新 | 已移除 | 不存在，未新建>
   AGENTS.md：<已写入 | 已是最新 | 已移除 | 不存在，未新建>
👉 下一步：（本次流程结束，无后续）
```
