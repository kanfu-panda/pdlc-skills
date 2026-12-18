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
