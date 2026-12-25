<!-- 超时、重试、幂等、事务边界 · pdlc-review 按需读（`references/call-reliability.md`） -->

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
