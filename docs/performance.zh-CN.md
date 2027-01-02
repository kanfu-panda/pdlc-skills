# 性能与数据库

**[English](./performance.md)** · **中文** · [← 回到项目说明](../README.zh-CN.md)

N+1 和缺索引总是漏掉，是因为「没有 N+1」原来是模型读完代码自己勾上的。现在每一环都留下可以核对的东西，不绑定数据库或 ORM（MySQL、MariaDB、PostgreSQL 都认）：

- **写下来**：PRD 把性能写成数字；设计列出每条查询的条件与排序列、预计行数、用到的索引和查询条数
- **测出来**：`/pdlc-tdd` 为列表、批量路径写 **SQL 条数断言**（N 行和 2N 行各跑一次，条数不变），N+1 会让单测变红、状态推进不了；可选的 `perf` 命令（超预算就退出非 0 的压测或基准测试）在评审和 `/pdlc-quality` 里跑
- **查得到**：`/pdlc-adopt scan --slow-log <日志>` 把 MySQL 慢查询日志或 PostgreSQL duration 日志按总耗时排出 Top N，没有慢日志就用数据库自带的语句统计（`--top-sql`）；EXPLAIN 导成 JSON 交给评审或 `/pdlc-perf`，点名大表全表扫描、整段扫描索引、大排序，多表关联还会点名关联列缺索引、类型或字符集不一致（含 MySQL `SHOW WARNINGS` 的 1739）、扇出把 `SUM` 放大、列上套函数、前导通配 `LIKE`、深分页
- **从应用日志里找**：`pdlc-sqllog.sh` 读 ORM 自己打的语句日志（MyBatis 的 `==> Preparing`、Hibernate、p6spy、Django、SQLAlchemy、GORM、sqlx），点名同一线程里换着参数反复执行的同一条语句（N+1，或循环里逐条写入），并把日志里的语句还原成能直接 EXPLAIN 的 SQL
- **多余的索引**：`/pdlc-adopt scan --indexes <文件>` 点名重复、被更长的索引覆盖、30 天以上没用到的索引（MySQL / MariaDB / PostgreSQL），给出先设为不可见再删的语句
- **锁也算**：`/pdlc-adopt scan --locks <文件>` 读 InnoDB STATUS、错误日志或 PostgreSQL 日志，列出死锁双方的语句与锁、长事务和锁等待
- **接口和调用稳**：`/pdlc-review` 拿改动的接口、RPC 方法和消息体与线上版本比，点名破坏性变更；并检查改动里的超时、重试、幂等和事务边界，以及提交中关闭弹窗、上传先验登录、图片和压缩包解开后的内存
- **改得稳**：`/pdlc-db-migrate` 逐条对照迁移安全清单（建索引不锁写、`ALGORITHM=INSTANT`、`CONCURRENTLY`、锁等待超时、删列分两次发布），可选的 `migration_lint`（squawk、`atlas migrate lint`）在评审时跑

全部只读、不连库。查询条数怎么取不限工具：Hibernate Statistics、datasource-proxy、Django `assertNumQueries`、SQLAlchemy 事件、sqlx tracing、语句日志都行。设计：[ADR 0010](./decisions/0010-performance-evidence-contract.md)。
