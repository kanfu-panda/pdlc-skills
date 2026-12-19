<!-- SQL 条数断言（N+1 防线）· 被 pdlc-tdd / pdlc-review @include -->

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
