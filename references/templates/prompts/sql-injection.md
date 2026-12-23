<!-- SQL 注入：按语言搜拼接点 · 被 pdlc-review / pdlc-security @include -->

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
