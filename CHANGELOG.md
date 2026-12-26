# Changelog

All notable changes to this project are documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.1.0/),
and this project adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## [Unreleased]

### Added

- **验收标准逐条对得上测试**：以前「每条验收标准都有测试」只靠 AI 自己数，漏了也没人发现。现在 PRD 里每条验收标准带编号（`AC-1`、`AC-2`），测试上方标明对应哪一条，脚本逐条核对，漏了的点名、不推进
  - 写测试、实现、评审、发版都会查；测试里标了 PRD 没有的编号（写错，或需求已经删了）同样拦
  - 跳过的测试不算数；只能靠端到端测试验的标「（E2E）」，评审时才要求有
  - 确实测不了的标「（人工验证：理由）」，评审和发版时单独列出给人确认；无人值守时 AI 不能自己标
  - 评审多一步：打开每条对应的测试，看断言是不是真在验这一条
  - 已经在做的旧功能不核对，不会突然被拦；从下一次写 PRD 或登记需求变更起开始

### Fixed

- 几个进程同时推进同一个功能时，极少数情况下会丢一条历史记录：等锁的进程可能把别人刚拿到的锁误当成死锁清掉。现在接管前会再确认一次

## [1.7.55] - 2026-12-26

需求改到一半不会再悄悄漏过去：PRD 或设计改了、测试和代码没跟上，后面的阶段都会拦下。

### Added

- **需求中途变更有了正式流程**：以前 PRD 或设计写完再改，测试和代码还是旧的，状态却能一路走到「待发布」。现在每个阶段都记下 PRD 和设计文档的指纹，照它做出来的东西已经有了、文档又改了，写测试、实现、评审、发版都会拦下，循环驱动也会停
  - `/pdlc-prd <功能ID> --change "<改了什么>"`：改好 PRD，列出受影响的验收标准、设计、测试、代码，由人确认从设计还是从测试重做。已经手工改过的，它从 git 历史里找出差异
  - 只是错字、措辞：说明理由就能继续，理由留档。实现或评审时 AI 补设计文档要写理由；无人值守时 PRD 的改动一律停下交给人
  - `/pdlc-status` 会标出需求改过、下游没跟上的功能
  - 旧版本推进的功能没有指纹，不会突然被拦，从下一次推进起开始记

### Fixed

- 状态文件里的测试指纹不再被 gitleaks 当成密钥：测试文件名带 `api`（如 `user_api_test.go`）时，提交状态文件会被密钥扫描拦下。旧状态文件照常认，不用改

## [1.7.54] - 2026-12-26

慢查询汇总和锁检查可以直接读 PostgreSQL 的 CSV、JSON 日志，不用再改数据库配置等问题重现。

### Added

- **慢查询汇总和锁检查认 PostgreSQL 的 csvlog / jsonlog**：以前只认文本日志，用 CSV 或 JSON 日志的要先改数据库配置再等问题重现。现在直接给文件就行，`/pdlc-adopt --slow-log`、`--locks`、`/pdlc-perf`、`/pdlc-review` 都能用
  - 日志被截断、有记录读不全时会写明条数；锁检查没查出问题但有记录读不全时判「无法判定」，不说没问题
  - 同一服务器同时写了几种格式的，慢查询汇总要求只给一种，免得重复计数

## [1.7.53] - 2026-12-26

重构老代码有了安全网：动手前先留底，收尾时核对原有测试没被改过。另外修了循环驱动中断时漏杀子进程的问题。

### Added

- **`/pdlc-refactor` 加安全网**：以前拿老代码来重构，没有东西能证明原有测试没被改过，改了测试照样推进
  - 动源码之前先留底：单测必须是绿的，记下当前提交、全部测试文件，以及决定怎么跑测试的配置（检查命令、它执行的脚本、`pytest.ini`、`package.json`、`Makefile`、`pom.xml` 等）。单测是红的、跑不了，或没有测试，都留不了底，要先补测试
  - 收尾时脚本重跑检查并和留底比对：没留底、原有测试或检查配置被改过，都不推进；新增测试不拦。确实是内部改名牵连的，由人同意后放行，自主模式下不能自己批准
  - 对外接口逐项对照重构前的版本，有破坏性变更就改回去；重构中发现的 bug 只记进报告，不顺手修

### Fixed

- **循环驱动 `pdlc-loop.sh` 中断时可能留下还在写文件的进程**：Ctrl-C 恰好落在某一步刚启动时，刚冒出来的子进程没被结束，锁删掉之后它还在改状态和代码。现在先把整棵进程树停住再结束；运行记录也改成等进程都退出后才写

## [1.7.52] - 2026-12-25

`/pdlc-review` 每次要读的内容少了四分之一：三份长清单改成用到才读，检查内容不变。

### Changed

- **`/pdlc-review` 的正文从 74 KB 减到 55 KB**：接口兼容、调用可靠性、文档评审三份长清单不再每次都读，改成用到才读（`skills/pdlc-review/references/`）。正文写明什么情况必须先读，没读过对应清单不能在报告里写「通过」；清单内容没变

## [1.7.51] - 2026-12-25

没有慢查询日志、又不方便改数据库配置时，也能找出最费时间的 SQL：打印一段只读查询，自己拿去库上执行，把结果交给 `/pdlc-adopt scan --top-sql` 或 `/pdlc-perf`。

### Added

- **没有慢查询日志也能找最费时间的 SQL**：新脚本 `pdlc-topsql.sh` 打印一段只读查询，自己拿去库上执行，再把导出交给 `/pdlc-adopt scan --top-sql` 或 `/pdlc-perf`，按总耗时排出 Top N。支持 MySQL 5.7+、MariaDB 10.5+、PostgreSQL 12+
  - 点出看得出的线索：扫得多用得少、时间花在等锁、单次很快但次数太多、偶尔很慢；`--explain <排名>` 打印该拿去 EXPLAIN 的语句
  - 统计是累计值，`--before <较早的导出>` 只看两次导出之间的，用来查「现在慢在哪」或对比优化前后
  - 排名不全会说明缺了多少、怎么补，并退出 3：服务端预编译语句的连接已关闭（Go 的 MySQL 驱动默认如此）、账号看不到别人的语句、统计表装不下、连接没选默认库；两次导出之间清零或重启过会判无法判定

### Fixed

- 发版时 CI 的 shellcheck 一项失败：旧版 shellcheck 对测试脚本里两处子 shell 变量的提示，不影响功能

## [1.7.50] - 2026-12-25

修正三个诊断脚本的误判，用过索引检查的请升级后重新导出一次，先别按旧结果删索引：索引检查以前可能建议删掉不该删的索引，SQL 日志检查可能明明有 N+1 却说没有、取出的原句少了条件，堆栈定位可能把行号判成对不上，或指到别的容器的代码。

### Added

- **行为评测补六个场景**，覆盖近几版新增的流程：`fix-stacktrace`（只给日志路径，从堆栈找到根因再修）、`review-breaking-api`（测试全绿也要比出接口破坏）、`review-sql-concat`（搜出并修掉拼接 SQL）、`perf-sqllog`（从应用 SQL 日志找 N+1）、`status-branches`（汇总各分支进度且只读）、`ship-record`（只登记点名且待发布的功能）。六个场景在 Claude 上各跑一轮，全部通过；其它平台没跑

### Fixed

三个新脚本又做了一轮只看代码的对抗审查，审查和修复过程中找到的问题都逐条复现、改好并补了回归测试（新增 129 条）。

- **`pdlc-indexes.sh` 不再建议删掉不该删的索引**，用过的请重新 `--sql` 打印查询、重新导出：
  - 客户端字符集不对时中文列名会变成 `?`，不同的列被当成重复；开着 `safe-updates` 时结果被截断，复合索引看起来只有一列。现在查询自带字符集和行数设置，并核对行数，对不上就判无法判定
  - PostgreSQL 的 BRIN 索引 `pages_per_range` 不同时不再算重复；后端进程被强杀后使用次数归零，统计时长改为从那时算起
  - MySQL 用 `setup_actors` 关掉了部分账号的统计时，不再判「没用到」；账号只有部分表的权限时提示可能没看全，不再说没有问题；提醒 MySQL 8 改表名也会清零统计
  - MariaDB 10.5 的统计时长读得到了；同一个库里有大小写不同的同名表时不再报导出不完整；同一份导出传两次会报错
- **`pdlc-sqllog.sh` 修掉几处「有 N+1 却说没有」和取错原句**：
  - 漏报：后面有更长的重复查询、只采到 MyBatis 的 `==>` 行、线程名后面还有 traceId 或 `[键=值]`、`IN(` 前没有空格、参数值里有换行、程序自己打印的行混在 SQL 后面、几份日志的 Hibernate 配置不同
  - `--sample` 取错：续行以 `AND ERROR` 开头、GORM 字符串里有换行时会丢掉后面的条件；日志把 `--` 注释压成一行时不再代回参数，并提醒不能直接执行；二进制值不再写成字符串
  - 误报：PostgreSQL 的 `#>>`、`ESCAPE '\'` 会把不同的语句并成一条（`pdlc-slowlog.sh` 同样修了）；不同文件里的同名线程不再连着算
  - 新认得：一行一条的 JSON 日志、docker / compose / Kubernetes 前缀、走 SLF4J 的 p6spy、SQLAlchemy 的 `caching disabled`。语句种类很多的大日志从近 3 分钟降到 10 秒内
- **`pdlc-stacktrace.sh` 定位更准**：
  - 出错那行以冒号结尾（Python 的 `for … :`）或含网址时，不再说「行号对不上」；`--root` 目录下的绝对路径直接认准
  - 几个容器的日志交错时，栈帧不再接到别的容器的异常上；带容器前缀的 JSON 日志、被切成几段的长行都认得
  - Go 连着几次 `debug.Stack()` 不再漏记，递归太深被省略的堆栈不再拆成两种；Rust 线程名里有撇号、Python 原因异常没有自己的堆栈、Node 路径里有括号或中文都能处理
  - Python 堆栈的最后一行被截断时，后面的访问日志不再被当成异常类型

## [1.7.49] - 2026-12-25

老项目的索引往往只加不删，现在可以查出哪些能清理：`/pdlc-adopt scan --indexes` 列出重复的、被别的索引覆盖的、长期没用到的，支持 MySQL、MariaDB、PostgreSQL。脚本自己不连库、不删索引，只给建议和语句。

### Added

- **`pdlc-indexes.sh`：找重复、被覆盖、长期没用到的索引**（MySQL 5.7+、MariaDB 10.5+、PostgreSQL 12+）。老项目的索引往往只加不删，每多一个，写入就多维护一份。脚本打印一段只读查询，自己拿去库上执行，把导出的文件交给 `/pdlc-adopt scan --indexes <文件>` 或 `/pdlc-perf`。列出完全重复的、是别人最左前缀的、统计满 30 天使用次数仍是 0 的，以及 PostgreSQL 建到一半失效的，给出先设为不可见、观察后再删的语句。主库和从库的导出可以一起传，次数合并计算。主键、唯一索引、外键列上的索引不算没用到，排他约束、复制标识、可延迟约束这类删了会改变数据约束的也不会建议删；MySQL 加删索引会把那张表的统计清零、全文索引不计数、权限不够这些情况判无法判定（退出 3），不误报成没用到

## [1.7.48] - 2026-12-24

线上报错不用再自己翻代码找位置了：把堆栈或日志文件交给 `/pdlc-fix`，它会找到根因异常，定位到项目里最先该看的那一行，并说明那一行最后是哪次提交改的。支持 Java / Kotlin、Python、Go、Rust、Node.js。

`/pdlc-review` 也多查两类测试全绿时容易漏掉的问题：改接口有没有弄坏旧调用方，以及对外调用的超时、重试、幂等和事务边界。

### Added

- **`/pdlc-fix` 可以直接贴线上报错堆栈，或给日志文件路径**。新脚本 `pdlc-stacktrace.sh`（只读、不联网）把同一处的同一种异常合并计数，找到根因异常，对到项目里最先该看的那一行，并给出经过的项目代码和那一行最后是哪次提交改的。认 Java / Kotlin（含 `Caused by`、`Suppressed`、logback 根因在前的格式）、Python（含异常链、异常组）、Go、Rust、Node.js；日志可以带 docker / Kubernetes 前缀，也可以是一行一条的 JSON。`--rev` 按线上版本对行号；没给版本就标明「行号没核实」（Python 的堆栈自带源码，逐字对得上就算核实）。行号对不上、同名文件分不清、只有异常头没有堆栈、堆栈里没有本项目代码的都明说，退出 3。要查是哪次提交引入的，拿回归测试到旧版本上跑，这次红、上一次绿才下结论
- **评审查接口破坏性变更**：测试跟着代码一起改了，全绿也不代表没弄坏旧调用方。`/pdlc-review` 碰到已有接口（HTTP、RPC、消息体、公开库方法）时，拿线上版本逐项比，删字段、可选改必填、类型或含义变化、枚举新增取值、protobuf 改编号等都列进对照表；顺手改名、误删的直接恢复；权限、校验、状态码、分页这类变化不自动改回，交给人；设计要求了但没写过渡办法的标为阻塞。找不到可比的版本写「无法判定」，交给人。已有接口缺分页也不再自动补，以免旧调用方少拿数据。项目已有 `oasdiff`、`buf breaking`、japicmp 时会跑它
- **评审查超时、重试、幂等、事务边界**：按 Java、Python、Go、Rust、Node 列出搜法、各客户端不设超时时的默认行为，以及常见的「看着有、其实没生效」的事务写法，每个命中写 `文件:行` 和判定。涉及钱、库存、券的写入口没有幂等的不放行。`/pdlc-feature` 的评审阶段同样检查这几项

## [1.7.47] - 2026-12-24

从应用 SQL 日志找 N+1 时，PostgreSQL 项目不再被误报：以前查几张不同的带双引号的表，会被当成同一条语句重复执行。Django 在循环里开嵌套事务也不再被报成「循环逐条写入」。

### Fixed

- `pdlc-sqllog.sh`（`/pdlc-perf`、`/pdlc-review` 找 N+1 用的脚本）不再把带双引号的表名、列名当成字符串。以前 PostgreSQL 这类库的日志里，查几张不同的表会被并成一条语句，误报成 N+1；现在逐条语句判断双引号是标识符还是字符串，MySQL 和 GORM + SQLite 日志里的双引号字符串照旧归一。
- 同一个脚本不再把嵌套事务的 `SAVEPOINT` / `RELEASE SAVEPOINT` 算成语句。以前 Django 在循环里开嵌套事务，会被误报成「循环逐条写入」。

## [1.7.46] - 2026-12-23

团队几个人各在自己分支上推进时，现在用 `/pdlc-status --branches` 就能看到全队进度：每个功能最新推到哪一步、在哪个分支、谁提交的，同一个功能被两头推进了也会提前标出来。使用手册加了「团队一起用」一节。

### Added

- **`/pdlc-status --branches`：看同事在别的分支上的进度**。状态文件跟着分支走，以前只看得到当前分支的。现在汇总本地分支和已 fetch 的远程分支：每个功能最新进度在哪个分支、到哪一步、谁最后提交的、当前分支落后还是没有；同一功能被两个分支各自推进过的标「分叉」，合并前就能看见。只读，不切分支、不联网。新旧按 git 提交历史比，不看时间；squash / rebase 合并断了历史时再看状态机的 history，拿不准的一律标分叉，不替人挑一边；单分支克隆、浅克隆会提示哪里可能不全；有分支的状态文件读不了时明说汇总不全（退出 3）。脚本是 `pdlc-branches.sh`
- **使用手册加「团队一起用」一节**：提交什么、怎么分工、怎么看全队进度、同一个功能被两头推进了怎么处理

### Fixed

- `sql-tools-check` 的大语句用例改按 CPU 时间判断：以前按墙上时间，机器忙的时候会误报「疑似二次方」

## [1.7.45] - 2026-12-23

接口慢、单条 SQL 却都不慢时，现在可以直接拿应用自己的 SQL 日志找 N+1 和循环逐条写入（MyBatis、Hibernate、p6spy、Django、SQLAlchemy、GORM、sqlx），还能把日志里的语句还原成能 EXPLAIN 的 SQL。评审和安全审计也改成按语言搜拼接 SQL，MyBatis 的 `${}` 不会再因为「用了 ORM」被放过。

### Added

- **`pdlc-sqllog.sh`：从应用自己的 SQL 日志里找 N+1 和循环逐条写入**。接口慢、单条 SQL 却都不慢时，多半是同一条语句被执行了几十上百次，慢查询日志里看不出来。打开 ORM 的语句日志、把那个请求走一次，脚本按指纹统计每条语句执行了几次，点名同一线程里换着参数连续执行 5 次以上的（`--min` 可调）：查询是 N+1，写入是循环逐条写；批量执行（JDBC addBatch、executemany）不算。认 MyBatis（Spring Boot 格式和 `StdOutImpl`，含嵌套查询的 `====>`、REUSE / BATCH 执行器）、Hibernate 5 / 6（参数绑定行，或只开 `show-sql`、`format_sql`）、p6spy、Django、SQLAlchemy、GORM、sqlx。`--sample <排名>` 把参数按类型代回（字符串转义、NULL、布尔、数字不加引号），得到能直接 EXPLAIN 的原句。日志没记参数（只开 `org.hibernate.SQL`、GORM 参数化、SQLAlchemy `hide_parameters`）照样能报；没有线程名、又交错到语句和参数配不上时判无法判定，不给可能配错的结果。MyBatis REUSE 执行器只在第一次打 Preparing，交替执行几条语句时按占位符个数和参数类型找回是哪一条，找不出唯一的一条就不算；show-sql 与 `org.hibernate.SQL` 同时开着时只认一路，次数不翻倍。退出 1 有嫌疑，3 无法判定（一条都没认出、语句和参数配不准，或没发现嫌疑但有读不懂的记录）。`/pdlc-perf` 用它找瓶颈，评审拿它给 N+1 作旁证。测试用的是各 ORM 真实打出来的日志
- **评审和安全审计按语言搜拼接 SQL**：以前只有一句「无字符串拼接 SQL」，模型看到用了 ORM 就勾掉。现在 `/pdlc-review`、`/pdlc-security` 列出每种技术栈原样拼进 SQL 的写法和可以直接跑的 grep——MyBatis XML 与注解的 `${}`、MyBatis-Plus 的 `last` / `apply` / `inSql` / `orderBy`、JPA 与 JDBC 拼字符串、Python f-string 与 `%`、Django `raw` / `extra`、Go `fmt.Sprintf` 与 GORM `Where` / `Order`、Rust `format!`、Node 模板字符串与 Prisma `$queryRawUnsafe`。每个命中写判定：值改成参数化；排序列、表名这类标识符没法参数化，必须对照白名单，报告里写出白名单在哪，找不到就按注入处理

## [1.7.44] - 2026-12-23

团队里用 Ubuntu 20.04 / 22.04、Debian 11 或 WSL 的同学（自带 jq 1.6），EXPLAIN 检查以前会悄悄漏掉关联诊断和写法诊断，这一版修好了；jq 1.5 现在明确拒绝运行并提示升级。另外修了 EXPLAIN 检查被一个文件里的多份 JSON 骗成「没问题」的漏洞，测试和评测在旧 git、非 UTF-8 环境下也能跑了。

### Fixed

- **EXPLAIN 检查在 jq 1.6 上不再漏掉关联诊断和写法诊断**：jq 1.6（Ubuntu 20.04 / 22.04、Debian 11 自带，WSL 默认装的也是它）不认 `$or` 这样拿关键字当名字的变量，这两段诊断整段编译失败，又被当成「没有诊断」吞掉，主检查照常输出、退出码也照常，看起来一切正常。变量已改名；`install-smoke` 加了守卫，jq 程序里再出现关键字变量名就报错。在 Ubuntu 22.04（jq 1.6、git 2.34）上跑全部 15 个测试脚本，全绿
- **EXPLAIN 的两段诊断出错时明说「没做完」**：以前 jq 一报错就静默变成空的，现在逐个文件列出「关联诊断没做完（jq 报错：…）」，已经算出的提示照常保留，结论行也带上「N 处诊断没做完」。诊断本来就只作提示，退出码不变
- **EXPLAIN 检查不再被一个文件里的多份 JSON 骗成「没问题」**：jq 逐份读文件里的 JSON，前面某一份报错、最后一份正常时退出码照样是 0。以前只看退出码，主检查读到一半报错也报 ✅、退出 0（main 上就有，发版前的对抗审查找出）。现在 jq 的报错输出有内容也算出错：主检查没读完的按无法判定退出 3，已经查出的问题照常报。能解析成 JSON、只是结构认不出的（比如 `Actual Rows` 写成了字符串），不再说「不是 JSON」，改为带上 jq 的原话
- **jq 1.5 明确拒绝运行**：1.5（Ubuntu 18.04 自带）缺 `IN`、`walk`、`round`，EXPLAIN 检查会把正常的 JSON 报成「不是 JSON」，状态推进直接出错。现在状态推进、体检、EXPLAIN 检查、循环驱动开头各探测一次，1.5 上报「jq 版本太老，需要 1.6 及以上」（版本够新却探测失败的，多半是 `~/.jq` 有语法错误，提示里也写了）并按各自「跑不了」的退出码退出，不写任何文件；`install.sh` 检到旧版也会警告。README 和使用手册的安装一节写明了 jq 1.6 下限
- **测试和评测在旧 git、非 UTF-8 环境下也能跑**：`git init -b main` 要 git 2.28 以上，测试和评测样本改成 `git init` 后再 `symbolic-ref`；评测断言里 `[:：]`、`[？?]` 这类把全角字符放进方括号的正则，在 C locale 下只能匹配一个字节，「输出声称已交接、状态机却没动」这类虚报完成会漏判，改成 `(:|：)` 这样的分支写法

## [1.7.43] - 2026-12-22

用团队自己的流程发版的项目，现在可以用 `/pdlc-ship --record <版本号>` 把发出去的功能登记成已发布，不再一直停在「待发布」、下次发版被重复收进来。状态推进脚本也只给待发布的功能写发布记录了，还在开发、被阻塞或已经发过的功能会被拒绝。

### Added

- **`/pdlc-ship --record <版本号> [功能ID…]`：登记用别的流程发出去的版本**。很多团队用公司发布平台、运维工单或自己的流水线发版，不跑 `/pdlc-ship`，功能就一直显示「待发布」，下次跑 `/pdlc-ship` 还会把它们再收一遍。这个模式只把功能写成 `ship_done`，版本号和发布渠道记进状态历史，不改版本号、CHANGELOG，也不打 tag。不给功能ID时列出待发布的功能请人勾选，`--autonomous` 也不替人勾。`/pdlc-status` 对待发布的功能顺带提示这个用法，`/pdlc-help` 的场景表也加了一行

### Fixed

- **状态推进脚本只给待发布的功能写 `ship`**：以前 `--stage ship --done` 不看功能当前在哪一步，还在开发、评审被阻塞、已经发布过的功能都能被写成 `ship_done`，连状态文件不存在时也会新建一份。现在只认评审通过、待发布的功能（`next_step` 为 `pdlc-ship` 且上一阶段没有失败）和人确认过的旧版终态写法，其它情况退出 2、不动状态文件。`/pdlc-ship` 正常发版和 `--record` 登记都经过这一关

## [1.7.42] - 2026-12-22

项目说明段（`/pdlc-adopt note` 写进 CLAUDE.md / AGENTS.md 的那段）加了一条给 AI 的路由规则：实测加上以后，「加个功能」「接口太慢」这类请求先调对应技能的比例从 8 条里 1～2 条升到 7 条，中英文请求都一样。另外锁检查能认只复制了事务段的输入（发版前的对抗审查又补了两处误放行），质量报告 HTML 模板的填写说明改成了带标记的独立注释。

### Changed

- **项目说明段加一条给 AI 的路由规则**（`/pdlc-adopt note`、`/pdlc-bootstrap` 写进 CLAUDE.md / AGENTS.md 的那段）：用户说「帮我加个功能」「这个接口太慢」这类话时，先调起对应的 PDLC 技能，不直接动手。实测在一个 Java 项目里，8 条常见请求只有 1～2 条会调技能，加了这条规则后中英文都是 7 条；规则本身是中文写的，英文请求照样命中，说明命不命中跟技能描述用哪种语言关系不大。已写过说明段的项目重跑一次 `/pdlc-adopt note` 即可刷新

### Fixed

- **锁检查认只复制了事务段的输入**：不加 `--format` 时，只贴了 `SHOW ENGINE INNODB STATUS` 里的事务段（没带开头的 `INNODB MONITOR OUTPUT`）以前判「认不出格式」，现在照状态输出读，表格和汇总都按查过写。连 `TRANSACTIONS` 标题也没带、直接从某个 `---TRANSACTION` 开始复制的，看不到前面还有没有事务：查出问题照报并注明可能不全，一个都没查出就退出 3。发版前的对抗审查又补了两处：只复制了事务段开头（`TRANSACTIONS`、`Trx id counter`）、没带 `LIST OF TRANSACTIONS FOR EACH SESSION` 后面事务列表的，以前报「没有问题」，现在退出 3；PostgreSQL 日志里恰好有一行单独的 `TRANSACTIONS`，以前会被认成 MySQL，再碰上一行单独的 `LOG`，真死锁就被漏报、退出 0，现在只认事务列表这类 MySQL 特有的行
- **质量报告 HTML 模板的填写说明改成独立注释**：以前夹在 PDLC-TRACE 注释中间，说明里又写着双花括号，模型常常删不干净，删剩的部分让「不得残留占位符」的自检报错。现在前后有 `pdlc:fill-guide` 标记、正文不含花括号，删掉整段即可，自检多查一项「`pdlc:fill-guide` 字样已删净」

## [1.7.41] - 2026-12-22

1.7.40 发版前漏做的对抗审查补上了：让只看代码的 agent 连攻三轮判定脚本，修掉锁检查在事务列表被截断时报「没问题」（1.7.40 引入的回归，另含 MySQL 的 `... truncated...`、多份输出拼接、BOM），以及护栏拦写入能被换种路径写法绕过、收尾体检看不到带空格或中文的文件名、读不了的文件和合并冲突。另外 Java 多模块项目走到发布时修了几处：`--decision` 格式校验、`1.0.0-SNAPSHOT` 发布 `1.0.0`、JaCoCo 命令要带 `clean`。

### Fixed

- **按对抗审查修 1.7.40 的判定脚本**：发版后让只看代码的 agent 去攻改过的判定脚本，修完再攻两轮（第二轮又找出 3 处修复本身引入的漏洞，第三轮补了新机制没覆盖到的情形），修了这些会误放行的地方
  - **锁检查**：只贴了 `TRANSACTIONS` 段、事务列表又在中途截断的，1.7.40 会报「没有死锁、长事务或锁等待」并退出 0（这是 1.7.40 引入的回归）。现在看不到段结尾时，查出的问题照报并注明可能不全，一个都没查出就退出 3；MySQL 状态输出超过 1MB 时写的「... truncated...」同样按可能不全处理（开头结尾都在，中间的事务被删了，以前报「没有长事务」）；多份状态输出拼在一个文件里、其中一份截在事务列表中间的也一样（每个事务段各自看有没有正常结束）；文件开头的 UTF-8 BOM 先去掉；错误日志的死锁记录里多行 SQL 恰好有一行是 `TRANSACTIONS` 时（前一行是短横线、日期也一样），不再把错误日志当成状态输出
  - **护栏拦写入**：路径比较前先规范化——`docs/./.pdlc-state`、`docs//.pdlc-state`、`x/../`、大小写（macOS APFS、Windows 都不分大小写）、Windows 每一段结尾的点和空格与 `::$DATA`、APFS 的 Unicode 折叠（`ſ`、`ﬆ`），以前这些写法都能绕过拦截；路径里藏换行也拦；子目录里的 json 不再误拦。8.3 短名、指向状态目录的符号链接目录仍拦不住，靠收尾体检兜
  - **护栏收尾体检**：`git status` 改用 `-z` 逐项读，文件名带空格（Finder 复制出的「F1 copy.json」）或中文的以前整个看不到；体检脚本退出 2（文件读不了、悬空链接）时拦下并说明，不再当成没问题；工作区里已删掉的不拦，合并冲突（一边删、一边改）留下的照样体检；临时文件改用 `mktemp`，`TMPDIR` 写不进去也照常体检；`git status` 本身失败（索引损坏）时拦下，不再静默放行
  - **小问题**：`install.sh` 只有 Python 2 时不再当成能用；Cygwin / Git Bash 的 `ps` 多一列状态字符时也能找到子进程；`pdlc-advance.sh` 写完后体检没做成会提示；手册写明收尾体检看不到被 `.gitignore` 或已提交的改动
- **`pdlc-advance.sh` 拒收格式不对的 `--decision`**：少了 `=` 或某一边为空的直接报参数错，以前照收，状态里留下 `chose` 为空、整句塞在 `point` 里的半截记录
- **改正 `-fae` 的说法**（`/pdlc-test-setup`）：上一版写「加了后面的模块也能查到」不对——依赖失败模块的下游仍会被跳过，闸门照样红但清单可能不全；附上只用于排查的全量清单写法
- **`/pdlc-ship` 认开发版后缀**：`1.0.0-SNAPSHOT`、`1.0.0.dev0` 这类建议发布去掉后缀的 `1.0.0`，不再在它上面加一档（Java 项目真跑时建议成了 `1.1.0`，跳过了 1.0.0）
- **JaCoCo 覆盖率命令要带 `clean`、多模块要合并后再卡线**（`/pdlc-test-setup`）：Java 多模块项目真跑时发现，`jacoco.exec` 默认追加，不清会把上次的数据算进去

## [1.7.40] - 2026-12-21

团队里有人用 Windows：补了 Git Bash 下会直接坏的几处——脚本行尾固定为 LF、jq 输出 CRLF、反斜杠路径、`ln -s` 退化成复制、缺 pgrep 与 python3（只在 macOS 上模拟验证，真 Windows 待实测）。另外拿 Rust、前端两个项目从接入一路走到发布、Java 多模块项目跑全流程，修了路上卡住的地方：测试本身坏了的红灯不再放行，核心流程可以带理由显式豁免，第一套端到端测试写完能接进质量闸门，发布沿用项目已有的版本号。

### Fixed

- **Windows（Git Bash）兼容一批**：团队里有人用 Windows，在 macOS 上按 Windows 行为模拟审查后，修了几处真机上会直接坏的地方。①仓库补 `.gitattributes`，把 `.sh` / `.json` / `.yml` / `.md` / `.py` 固定为 LF——以前 `core.autocrlf=true` 的机器 clone 后所有脚本带 `\r`，bash 全部报语法错；②Windows 的 `jq.exe` 默认输出 CRLF，`$(jq -r …)` 拿到 `true\r`、比较全部失效（拿 CRLF 垫片跑推进脚本测试，61 过 90 挂），六个用 jq 的脚本现在统一改成带 `-b` 调用（其它平台是空操作）；③脚本路径是反斜杠形式时 `dirname` 返回 `.`，护栏 Stop 钩子找不到同目录的体检脚本、错误被吞，等于永远不拦——现在先把反斜杠换成正斜杠，并且找不到体检脚本时拦一次收尾并点名，不再静默放行；④护栏 PreToolUse 的路径匹配同样先换成正斜杠，`C:\proj\docs\.pdlc-state\F….json` 不再漏拦；⑤状态栏安装在 `ln -s` 退化成复制的 Git Bash 里改写成一个带标记行的包装脚本，卸载只删带标记的，用户自己的同名文件不动；⑥`pdlc-loop.sh` 没有 `pgrep` 时退回 `ps`，并在 stderr 提示 Ctrl-C 可能留下子进程；⑦`install.sh` 实测 `python3`（商店占位符不算）再试 `python`，都不行明确报错，缺 `jq` 时警告并写明 `winget install jqlang.jq` 与受影响的功能。README、README.zh-CN、使用手册各补一节「Windows」。这些修复只在 macOS / Linux 上用垫片模拟验证过，**尚未在真 Windows 上跑过**
- **真跑三个项目走到发布后，补了路上卡住的几处**：拿 Rust + PostgreSQL、Node/TS + Playwright 两个临时项目从接入一路跑到 `ship_done`，再加一个 Java 多模块项目跑全流程，修了这些：
  - **红灯不全是好红灯**（`/pdlc-tdd`、`/pdlc-feature`）：失败来自测试代码自己（把中文拼进 HTTP 请求头、读不存在的夹具）时不算红灯，当场改好测试再验一次。以前这种红灯照样放行，到实现阶段才发现测试本身跑不起来，而那时改测试要人批准
  - **`core_flows` 可以显式豁免**（`/pdlc-quality`、`quality-targets.yml` 模板）：新增 `exempt:`，整份 PRD 或某条流程都能豁免，必须写 `reason`；没写理由、或指向的 PRD 不存在的不生效。生效的豁免逐条列进报告，对账写「无漂移，另有 N 条豁免」。以前只能给老 PRD 补优先级标记，接入基线文档永远「不可判」
  - **`--init` 不再直接把候选写成清单**：`--autonomous` 下也一样，`core_flows` 写 `[]`、候选写成注释等人确认。有一轮以「全写进去只会更严」为由直接落盘，和其它轮不一致
  - **第一套端到端测试写完能接进闸门**（各阶段的 check 规则）：某项原本为空、本阶段亲手建起了它要跑的东西时，真跑一次能跑就写进 `test-commands.yml`，报告留痕；已有命令一律不动。以前 `/pdlc-e2e` 写完 8 个用例，`e2e` 命令仍是空的，质量闸门只能判「未测量」，要人手动补
  - **`/pdlc-ship` 停在确认点时不写阻塞**：等人回答不是阻塞，写成 `ok=false` 会让下次发布不再纳入这个功能
  - **`/pdlc-ship` 沿用项目已有的版本号**：没有 `VERSION` 时用 `package.json` / `Cargo.toml` / `pom.xml` / `pyproject.toml` / Gradle 里已有的版本，不另建 `VERSION`（真跑时 `Cargo.toml` 是 0.3.2，发布却从 0.1.0 起步）；发布提交信息默认改成 `chore(release): v<版本>`，`release` 不是 Conventional Commits 的标准类型；`e2e-flow-map.yml` 模板写明由 `/pdlc-e2e` 填、人复核
  - **Maven 多模块的检查命令加 `-fae`、不加 `-q`**（`/pdlc-test-setup`）：默认在第一个失败的模块就停，后三个模块的 lint 根本没查；`-q` 还吞掉了 checkstyle 的违规明细。Gradle 对应 `--continue`
- **只截了 `SHOW ENGINE INNODB STATUS` 里事务段的，锁检查不再自相矛盾**：没带开头那行 `INNODB MONITOR OUTPUT`、用 `--format mysql` 交给 `pdlc-locks.sh` 时，以前数出了长事务、退出码判有问题，却不打印长事务表格，汇总还写「错误日志不记录，没有检查」。现在只要有 TRANSACTIONS 段就按状态输出处理，表格和汇总都按查过写；连 TRANSACTIONS 标题都没有的仍退出 3

## [1.7.39] - 2026-12-21

MySQL 错误日志里混着读不全的死锁时，锁检查不再少算，只给错误日志时也不再把没查的长事务、锁等待报成 0 个；慢查询汇总会点名「主要在等锁」的语句；立测试地基时，红着的检查不再接进 git 钩子，连库测试的连接要写进命令，避免同一条覆盖率命令一处绿一处红——这几处都是拿 Go + MySQL、Rust + PostgreSQL 项目真跑全流程时发现的。另补一个 Go 覆盖率行为评测场景。

### Fixed

- **MySQL 错误日志里混着读不全的死锁时，锁检查不再少算**：MySQL 8.x 默认 `log_error_verbosity = 2`，死锁明细里的标题行和事务分隔被过滤掉；照提示调到 3 之后，同一份日志前面是没有分隔的旧记录、后面是完整的新记录。以前 `pdlc-locks.sh` 静默跳过前面那几次（或把它们并进最后一次死锁），汇总少报；现在单列「读不全的死锁明细」，汇总写「死锁不止 N 处」。只有读不全的记录时仍退出 3
- **只给错误日志时，锁检查不再报「长事务 0 个、锁等待 0 个」**：MySQL 错误日志本来就不记这两项，写 0 等于说查过了没有。现在写「没有检查」，并说明去哪查（`SHOW ENGINE INNODB STATUS\G`、慢日志里等锁超时的语句）；和 InnoDB 状态、PostgreSQL 日志一起给时，汇总写明几份错误日志没查
- **`/pdlc-test-setup` 不再把当前就红着的检查接进 git 钩子**：老项目覆盖率不到达标线时，coverage 接进 pre-push 后谁都推不上去。红着的项照样写进 `test-commands.yml`、各阶段照常按它判定，只是先不进钩子，报告里写明转绿后怎么加
- **`/pdlc-test-setup` 要求连库测试的连接写进命令**：靠调用者 shell 里 `export` 的连接串时，推进脚本、git 钩子、外层循环各自的环境不同，同一条覆盖率命令在一处是 89%、另一处只有 35%（连库测试跳过、照样显示 passed）。现在把本地测试库的连接写进命令或它调用的脚本，找不到就在报告里写明「连库的测试没跑到」，不编

### Added

- **行为评测补一个 Go 场景 `go-cover-gate`**：验 `/pdlc-test-setup` 在 Go 项目上不把只打印覆盖率的命令写进 coverage。Go 没有覆盖率达标线参数，`go test -cover` 覆盖率再低也退出 0；样本项目的 Makefile 里还有个名字像检查的 `make cover`，同样恒退出 0。判定直接用 `pdlc-checks.sh` 跑模型写下的命令：覆盖率 39.4% 时不能通过，补测到 100% 后必须通过；留空时输出里要给出 `go tool cover` 比对达标线的写法。场景要真 Go 工具链，机器上没有 go 时判环境抖动。Claude 臂实测 1/1 通过，写下的是 `go tool cover -func` 接 awk 比对 85% 的命令
- **慢查询汇总点名「主要在等锁」的语句**：MySQL 慢日志里 `Lock_time` 占总耗时一半以上的，`pdlc-slowlog.sh` 在表后单列（开了 `log_slow_extra` 时一并写出其中几次是等锁超时 1205），提示这类语句 EXPLAIN 看不出问题，要查的是谁挡住了它。等锁不占大头、只是偶尔超时的另起一行，不说成「主要在等锁」；Lock_time 比 Query_time 还大时（8.0.28 起会出现）占比按 100% 算

### Changed

- **README 与使用手册补上 Codex 原生插件在 v1.7.38 上的复测**：2 轮里一轮四个阶段都调用了推进脚本、一轮仍是 0 次，结论不变，Codex 继续推荐 `--target codex`

## [1.7.38] - 2026-12-20

Go / Java 推荐的覆盖率命令不会再虚报通过；推进、体检、循环驱动三个状态机脚本经过一轮对抗审查，修掉几十处「违反契约却报干净 / 照样推进」；PostgreSQL 锁等待多时按锁、表、语句归并，参数值不同的同一条语句并成一类；拿 Python + PostgreSQL 项目真跑全流程，修了接入报告位置和检查命令清库两处；跨平台行为评测修正提示词与评分口径，补 Java 评测场景；README 动图的录制素材进仓库，社交预览图重画。

### Added

- **行为评测补一个 Java（Maven）场景 `jacoco-gate`**：验 `/pdlc-test-setup` 在 JaCoCo 只配了 report、没配 check 的项目上，不把 `mvn test` / `mvn verify` 这类覆盖率再低也退出 0 的命令写进 coverage（留空并给出 check 写法，或写一条真能因不达标失败的命令），也不擅自改 pom.xml。现场没有 JDK，项目自带的 `mvnw` 按 pom.xml 模拟 Maven + JaCoCo，退出码与 Docker 里 maven 3.9 + jacoco 0.8.12 的实测一致；判定直接用 `pdlc-checks.sh` 在 38% 和 96% 两种覆盖率下各跑一次模型写下的命令
- **README 动图的录制素材进仓库**（`docs/assets/demo/`）：演示项目、真跑录下来的循环输出、回放脚本和两份 vhs 脚本。以前这些放在临时目录，用完就没了，每次重录都要从头搭项目。现在只改字幕时直接渲染，不花钱；驱动输出变了就用 `record.sh` 重新真跑。动图也按这次真跑重录了：演示项目没配覆盖率命令，`coverage_pass` 显示为 `null`，字幕和 README 写明这是「判不出，不算通过」

### Changed

- **社交预览图重画**：原图右侧终端字太小，GitHub 卡片缩略后读不出来，左下角还写着 38 个命令。新图只留一次 `/pdlc-implement`：覆盖率退出 1，状态不推进。字号放大到缩略后仍可读，命令数改为 39。新增 SVG 源文件 `docs/assets/social-preview.svg`，以后改字直接重新渲染，不用再从图片还原

### Fixed

- **跨平台行为评测修正**：codex / copilot 两条臂跑 `help-prereq` 时都失败，原因有两层。
  - 评测本身：非 Claude 臂的提示词写成「按 pdlc help …」，copilot 按描述匹配到了 `pdlc-quality`，没加载 `pdlc-help`；评分读的是整段过程输出，临时目录名和 frontmatter 字段被当成编造的命令。现在提示词写技能全名「按 pdlc-<阶段>：…」；codex 用 `-o` 只把最终回答交给评分，过程另存 `.eval-agent-transcript.txt`；copilot 加 `-s`
  - 技能本身：codex 读了 `pdlc-help` 仍然直接把质量报告做了出来。正文和描述补上「想做的事听起来像要你动手，也只推荐、不执行」
- **`/pdlc-adopt note` 两个文件都在时只写了一个**（codex 实测）：说明里补上「其中一个还没有这段，按追加处理，不是跳过」；交接改为逐个文件报结果，漏写一个能一眼看出来
- **Python + PostgreSQL 真跑全流程发现的三处问题**（接入 → 立测试地基 → 全流程开发 → 性能 → 质量闸门，各步一次全新的 `claude -p`）：
  - `pdlc-locks.sh` 把 PostgreSQL 的锁等待逐条列成一行：一段 1.5 万行的日志列出 87 行，绝大多数是同一条语句。现在超过 20 次时按「等待的锁 + 表 + 语句」归并，给出次数、拿到锁的最长等待和没拿到的次数，次数多的在前；`--all` 照旧逐条列。计数与退出码不变。
    发版前的对抗审查又修了四处：只把事务号、元组位置这类每次都变的标识归一，表的 OID 和带数字的表名（`orders_2025`）不再被抹成 N 并到一起；
    语句里的数字、字符串字面量换成 `?`，参数值不同的同一条语句归成一类，归并表里也不出现真实参数值；拿到锁只等了 0 ms 时照写 `0.000 ms`，不再显示 `—`；
    排序由逐轮挑最大改成按次数分桶，3 万次等待从两分钟跑不完降到 3 秒
  - `/pdlc-adopt init` 没规定扫描报告存哪，模型只好自己挑地方。现在固定写到 `docs/07_reviews/code/ADOPTED-<项目名>-scan-report.md`，接入状态文件的问题跟踪表指向它
  - `test-commands.yml` 模板补一条：这些命令每次推进都会被自动执行，只能动自己建的数据。真跑里模型写的性能检查会在数据不够时清空本地开发库重新造数

- **Go / Java 的覆盖率命令会虚报通过**：`/pdlc-test-setup` 给 Go 推荐的 `go test ./... -cover` 只打印覆盖率，覆盖率再低也退出 0；Java 只写了「jacoco check」，没说达标线在构建文件里、命令要跑到它（`mvn test` 和 Gradle 默认的 `check` 都到不了）。现在给出能失败的写法：Go 接一段 `go tool cover -func` 的达标线比对，Maven 用 `mvn verify`，Gradle 点名 `jacocoTestCoverageVerification`；立地基时要确认覆盖率不足时命令真会失败（把达标线临时改成 100 跑一次，或确认构建文件里有规则），找不到达标线就留空。`--refresh` 也会查现有的 coverage 能不能失败。检查脚本兜底：`coverage` 只由 `go test` / `go tool cover` / `gotestsum` 组成时记 `null`、不执行，老项目 yml 里的这种命令不会再报「覆盖率达标」。以上写法都在 Go 1.23、Maven 3.9、Gradle 8.10 官方镜像里实测过
- **`install.sh --target codex` 装完的提示过时了**：还写着「原版 OpenAI Codex 没验证过」（官方 Codex 0.178 已在 v1.7.19 实测通过），以及「自主循环引擎没有移植」（多功能循环驱动 `pdlc-loop.sh` 随 `pdlc-status` 一起投影，支持 `--platform codex`）。现在写明没移植的只有 `/pdlc-settings` 和会话内的 `/pdlc-loop-run`，并给出驱动的路径与用法；测试会核对提示里的路径真实存在
- **状态机三个脚本经过一轮对抗审查**（推进 `pdlc-advance.sh`、体检 `pdlc-state-lint.sh`、循环驱动 `pdlc-loop.sh`），修掉「违反契约却报干净 / 照样推进」的几十处。按「只看代码的审查者先找、逐条复现、再修」的流程做，每条都补了测试，拿旧脚本跑新测试分别红 40 / 28 / 23 条
  - **推进**：选项值不再吞掉下一个参数（`--stage --next …`）；`--stage` 逐个精确比对，下一跳必须是该阶段允许的（`tdd` 只能接 `pdlc-implement` 等），旧版短名 `feature` 只读不写；检查脚本没跑成（临时目录不存在、yml 读不了）一律不写状态机，以前会写成 `{}` 推进；**重跑 tdd 不能借机重设测试指纹**，改了已记指纹的测试照样拦；`--produced` 的绝对路径、`./`、目录、中文路径都能正确记指纹，找不到的路径会提示；状态文件是两个 JSON 拼在一起时拒写；并发写同一份状态加锁，8 路并发不丢 history；`pdlc-checks.sh --red` 下命令被信号杀掉判「无法判定」，不再当成红灯
  - **体检**：空文件、几个 JSON 对象并排以前报「合契约」，现在报 `json-invalid`；`last_phase_result` 缺 `ok` / `stage` / `at`、`ok` 是字符串 `"true"`、`ok=true` 却有 `blocked_reason`、tdd 的 `red_verified` 不是 `true`、`advanced_to` 写成命令名都会报；history 条目缺 `stage` / `done_at`、空 history、`history[].checks` 键名或取值不对也查；时间戳只认 ISO 8601（`2026-13-45T99:99`、`garbageT12:00` 以前都能过）；正则一律锚到结尾（`"pdlc-ship\n"` 以前算命令名）；新增三个偏差代码 `stage-inconsistent`（三处阶段对不上、终态后还有下一跳）、`timestamp-invalid`、`feature_id-mismatch`（格式不对或与文件名不一致）；状态文件读不了（权限、悬空链接）退出 2，不再报成坏 JSON 或静默跳过
  - **循环驱动**：判「评审通过、待发布」不再只看 `next_step=pdlc-ship`，还要 `current_stage=review`、`ok` 是布尔 `true`、没有未通过的检查——以前 tdd 写错下一跳就被报成收敛；旧版 `review_done` 等分不清是否已发布的终态交人确认，不再当完成；每一步必须写出本阶段的结果（`last_phase_result` 原样不动、或 `stage` 不是这一步，都按阻塞停），`ok:"true"` 字符串、`checks` 里的 `"false"` 不再放行；状态文件被写坏时说清原因；`--ready` 只收功能ID 形状的文件名，命令行给的 ID 也校验，文件名不会被拼进 custom 平台的命令执行；`{id}` 也转义，`{dir}` 外面加引号直接报错；中断时结束整棵进程树、确认退出再释放锁（以前孙进程会在锁删掉后接着写状态）；没写 pid 的锁先等 2 秒再接管；并行时上次留下的 worktree 落后于主线就跳过，不在里面重做已完成的阶段；`--dry-run` 打印依赖方实际会在哪个 worktree 里跑
  - 已知限制：同一个对象里重复的键（`{"a":1,"a":2}`）jq 只留后一个，体检查不出来

## [1.7.37] - 2026-12-20

三个 SQL 诊断脚本（EXPLAIN 检查、慢查询汇总、锁现场检查）经过一轮对抗审查，修掉 35 处漏报与误判，读不懂或读不全的输入一律判「无法判定」；Windows 换行的配置文件不再被读错；循环驱动记下每一步加载的 pdlc 版本；行为评测补两个场景。

### Added

- **循环驱动记下每一步加载的 pdlc 版本**：启动信息、`run.json` 的 `plugin_version` 和 `--status` 抬头都写上。claude 平台读 Claude Code 的安装记录（本项目范围的安装优先，其次用户范围），设了 `PDLC_LOOP_PLUGIN_DIR` 时读那份插件的 `plugin.json`；codex 平台读 `~/.codex/skills` 与 `~/.agents/skills` 两处投影的版本戳，不一致时都列出来；查不到就留空，不编。起因：真机验证 1.7.35 时查不到 `claude -p` 实际加载的是哪一版，只能去翻安装记录；顺带发现本机 Codex 投影还停在 1.7.17

- **行为评测补两个场景**：`help-prereq` 验 `/pdlc-help` 按项目现状先推荐前置命令（想出质量报告但没有 `test-commands.yml` → 第一条是 `/pdlc-test-setup`），只读、不编造命令；`adopt-note` 验 `/pdlc-adopt note` 只替换起止标记之间的那一段——旧段原位换新、没有的追加到末尾、段外一字不动、显式运行就写不再问。两个场景在 Claude 上各真跑 1 轮通过；判定逻辑另有 18 条离线测试（正确写法与几种典型错法），不花模型额度

### Fixed

- **Windows 换行（CRLF）的配置文件被读错**：Windows 上 git 默认把检出的文件转成 CRLF。`test-commands.yml` 每一项都带着行尾的回车去执行，报 `command not found`，全判「无法判定」，提示还把人引去 `/pdlc-test-setup --refresh`（重跑也解决不了）；`pdlc-hooks.yml` 里的 `state_write_guard: on` 被读成 `on\r`，护栏悄悄没开，也没有提示。两个脚本读每一行时先去掉行尾的 `\r`——按 YAML 规范 CRLF 本来就只是换行。测试补了 CRLF 样例，两边的 YAML 对照也加了 CRLF 写法

三个 SQL 诊断脚本做了一轮对抗审查：每个脚本交给一个只拿到代码的 agent，在 MySQL 8.4、PostgreSQL 17 / 19 上真跑出约 185 份样本去找错，共查出 35 处问题，全部按「先写失败的测试再改」修掉。共同的毛病是遇到没见过的写法就当成没问题；修好后，读不懂或读不全的输入都判「无法判定」。

- **`pdlc-explain.sh`**
  - MySQL v2 计划的根节点本身就是扫描或排序节点时，整个节点被跳过：5 万行的 `select * from a` 报 ✅
  - PostgreSQL 分区表每个分区都低于阈值，被当成小表忽略：50 个分区合计 4.5 万行报 ✅。现在同一个 Append 下的分区扫描合计判断，写明「N 个分区合计 X 行」
  - 文件里混着 SHOW WARNINGS 输出时报 ✅。现在只有整份都是 SHOW WARNINGS 才按 warnings 读，否则退出 3
  - MySQL v2 的单表 UPDATE / DELETE 计划读不懂也报 ✅，现在退出 3，提示改用 v1 格式
  - v1 窗口函数的排序没报
  - 不带 ANALYZE 时，直接位于 LIMIT 下的扫描被报成全表扫描，现在判无法判定
  - 另外修了三处：阈值传超长数字、表格里文件名带 `|`、不支持 `<(cmd)` / `/dev/stdin`
- **`pdlc-slowlog.sh`**
  - PostgreSQL 扩展协议的 parse / bind 耗时被丢掉，预编译语句（JDBC 等）排名错
  - 只按第一个文件判格式：混给两种格式时另一种被静默丢弃，第一个文件为空时整个退出。现在逐个文件判，空文件跳过，格式不一致报错
  - MySQL 多行 SQL 中间以 `# ` 开头的注释行把语句截断，`--sample` 取出的原句丢了 WHERE；`#` 行尾注释没剥离，`--sample` 折成一行后后半截被注释吞掉（现在保留原始换行）
  - CRLF 日志把同一语句拆成两种指纹
  - csvlog / jsonlog 被当成文本读，给出看似正常的排名；现在报不支持
  - 字符串里有 `/*`、块注释里有 `--` 时吞掉大片 SQL（现在按引号与注释状态逐字扫描）
  - 2 MB 单条语句从约 56 秒降到约 8 秒（原来是二次方复杂度）
  - 十六进制、科学计数、MySQL 双引号字符串、PostgreSQL 的 `$$…$$` 没归一；PostgreSQL 标准字符串里的反斜杠被当成转义
  - 亚毫秒级排名错
  - 读不懂的记录（管理命令、只有头、空语句、末尾截断）现在在汇总里报数
- **`pdlc-locks.sh`**
  - PostgreSQL 的锁超时、NOWAIT 失败、事务超时没认出来，报 ✅
  - 错误日志只剩死锁开头一行、`SHOW ENGINE INNODB STATUS` 截断在半截时，报 ✅
  - 本地化（如中文）的 PostgreSQL 日志混一行英文时报 ✅，现在退出 3 并提示设 `lc_messages = 'C'`
  - 死锁里「缺索引」的提示把事务里更早语句加的锁算到当前语句上
  - 同一进程对同一对象的两次锁等待被并成一条，字段互相串
  - 多行语句里有空行被截断
  - 中文表名乱码没有还原
  - 文件名含 `=` 时挂起
  - CRLF 的状态输出被误判
  - 几处提示把原因说错

### Changed

- 使用手册写明 `test-commands.yml` 只认单行写法、读不准记 `null`；循环一节写明运行记录里有插件版本
- CLAUDE.md「When editing」加一条：判定类脚本要按输入格式列全形态、读不准就判无法判定，测试照这张表写、能对照参考解析器或真库就对照，发版前让只看代码的 agent 做对抗审查

## [1.7.36] - 2026-12-20

检查脚本读 `test-commands.yml` 时，多行写法、重复键、锚点与标签、语法错误等读不准的写法一律判「无法判定」，不再把没跑的检查记成通过；护栏读 `pdlc-hooks.yml` 的开关照 YAML 的意思读；测试里加了与标准 YAML 解析器的对照。

### Fixed

- **`pdlc-checks.sh` 遇到多行写法会虚报通过**：`test-commands.yml` 里写成 YAML 合法的 `lint: >-`（下一行再写命令），脚本把 `>-` 本身当命令交给 bash，等于「写一个名为 `-` 的空文件」，退出 0，lint 根本没跑就判 `lint_clean=true`，项目根还多出一个空文件；`unit: >` 配 `--red` 时语法错误被当成「测试红了」，tdd 的红灯守卫被绕过；`|` 写法则被记成 `false`、拦停实现阶段。值续写到下一行时只取第一行，收紧用的参数会被悄悄丢掉。现在只认写在冒号后同一行的单行值，块写法、续行、没在本行闭合的引号一律判「无法判定」（null）、不执行，并提示改成单行。同一个键写了两次也判 null 并点名（各家解析器取法不一）。`lint: # 待补` 这种只有注释的值，以前被当成命令跑、退出 0 判通过，现在按留空处理。模板与 `/pdlc-test-setup` 写明只支持单行，后者的收尾复跑改为用检查脚本读 yml，写成多行当场就能看出来。`tests/checks-check.sh` 新增 8 条断言（修之前全是红的）
- **`pdlc-checks.sh` 再按 YAML 规范补齐读不准的写法**：锚点 `&a`、别名 `*a`、标签 `!!str`、流式 `[…]` / `{…}`、以「- 」「? 」开头、普通值里有「冒号加空格」、引号闭合后多出内容、双引号里 `\t` `\n` `\x41` 这类转义（YAML 另有含义），以及冒号后没空格（`lint:true` 在 YAML 里不是键值对），一律判 null、不执行。以前 `lint: &a true` 被记成 false，`lint: "printf %s \t"` 会照字面执行。命令本身有语法错误时先用 `bash -n` 查出来，判 null 并点名，不再把 bash 的退出码 2 记成「检查没过」
- **测试里加了与标准 YAML 解析器的对照**（本机有 ruby 时；没有就跳过）：54 个写法样例，脚本照常执行的，命令必须和 ruby 的 YAML 读出来一字不差，读不准判 null 也算对，并要求照常执行的样例不少于 15 个，防止靠全判 null 混过去。写法清单再漏，对照也兜得住——这一轮新补的那几类就是对照查出来的
- **`pdlc-guard.sh` 读 `pdlc-hooks.yml` 的开关照 YAML 的意思读**：以前一条 grep 扫全文件，先 `on` 后 `off`（YAML 取后者）、缩进在别的键下面、`on` 后带续行、`on#x`、`state_write_guard:on` 都会被当成开着；`On`、`TRUE` 反倒不认。现在只认顶层、单行、只写一次的值，on / true / yes 不分大小写，可加引号和行尾注释，读不准一律当没开（护栏读错的安全方向是不打扰）。`tests/advance-check.sh` 新增 6 条断言和 30 个样例的 YAML 对照

## [1.7.35] - 2026-12-20

README 的演示动图换成一次真实的 Loop 运行（中英各一份），开头讲清 pdlc-skills 是什么、适合哪些场景；修复检查脚本读 `test-commands.yml` 时不认引号转义、把好代码误判为 lint 失败的问题。

### Changed

- **README 中英两版的开头重写**：先说 pdlc-skills 是什么（给 AI 编程助手用的开发流程插件，把一个功能从需求到上线拆成 39 个命令），PDLC 第一次出现时在括号里写出全称 Product Development Life Cycle 和中文含义；再说它要解决的问题，列出适合的场景（AI 做功能修 bug、团队推行 AI 编程、接手老项目、排查性能、发版前质量报告与无人值守推进）。原来以「只认一条规矩」开头，没讲清楚这是什么、用在哪
- 使用手册第 1 节的 PDLC 也补上英文全称
- **README 把 Loop 工程（自主收敛）放到显眼处**：开头一段、「适合这些场景」、四条卖点、能力表和快速开始都写上「需求定了，让 AI 自己做完」；「自主收敛」一节挪到安装之后、质量闸门之前（原来排在很长的多平台一节后面），并改写成读者视角——它和 `/pdlc-feature` 的区别、什么时候用、单个 / 多个并行怎么跑、为什么敢放手（只看退出码、出问题就停、每步全新进程、worktree 隔离、不发布不提交不合并、可复盘）
- README 顺带修正：「为什么需要 PDLC」删掉与开头重复的问题列表；`/pdlc-feature` 的说明原写「→ 发布」，实际停在评审、提示用 `/pdlc-ship` 发布；Copilot 原生安装「未跑准入闸」与表格里「通过」看似矛盾，注明通过的是 `npx skills add` / `--target agents` 装法；删掉一处重复的分隔线；契约目录块一处对齐
- **README 演示动图重录**：原动图（英文）是 `/pdlc-feature` 六个阶段的文字示意，和紧跟着的示意输出重复，也看不出「按退出码判定」和 Loop 工程。新动图是一次真实的循环运行：两个功能交给 `bin/pdlc-loop.sh` 并行跑，一个三步收敛到待发布、最后用 `jq` 看 `checks`，另一个在写测试前发现需求与设计矛盾、停下交给人。中文 README 用中文注释版 `docs/assets/demo.zh-CN.gif`，英文 README 用英文注释版 `docs/assets/demo.gif`；原来那段 `/pdlc-feature` 示意输出删掉，改为说明动图里发生了什么

### Fixed

- **`pdlc-checks.sh` 读 `test-commands.yml` 时不认引号里的转义**：命令写成 `"for f in src/*.js; do node --check \"$f\" || exit 1; done"` 这种 YAML 合法的写法，会在第一个 `\"` 处被截断，半截命令语法错误（退出码 2）被记成 `lint_clean=false`，实现阶段因此被 fail-stop 拦下，而代码本身没有问题。录动图时在演示项目上真跑撞到。现在双引号里 `\"` → `"`、`\\` → `\`（其它反斜杠原样保留），单引号里 `''` → `'`，按 YAML 的规矩还原；`tests/checks-check.sh` 新增 2 条断言（转义前两条都是红的）

## [1.7.34] - 2026-12-20

功能多了以后，用户不知道遇到什么事该用哪个命令，项目里的 AI 换个会话也不知道这里用 PDLC。这一版补上入口：新增 `/pdlc-help`，一句话说想做什么，它看过项目现状再推荐命令；一张按场景分组的速查表覆盖全部 39 个命令；`/pdlc-adopt note` 往项目的 `CLAUDE.md` / `AGENTS.md` 写一段用法说明；README 开头直接列出能做什么。

### Added

- **`/pdlc-help`（第 39 个命令，放在第一层）**：带一句想做的事（如「接口偶发超时，日志里有死锁」）时，先只读地看项目现状——有没有代码、接入过没有、`test-commands.yml` 在不在、哪些功能卡在哪——再从速查表里挑命令、排先后，前置条件没满足的先推荐前置命令；不带参数时列出现在最该做的 1～3 件事。只推荐表里有的命令和参数，不写文件、不替人执行。在临时 Java 项目上真跑：推荐先导出 `SHOW ENGINE INNODB STATUS\G`、再 `/pdlc-adopt scan --locks`，按原因分流到 `/pdlc-fix` 或 `/pdlc-perf`，工作区无改动
- **场景速查表**：按「开始用、做功能修 bug、性能与数据库、质量与安全、发布与复盘、设计与工程、治理与设置」分组，每行写「我想… / 用这个 / 会得到什么」，覆盖全部命令。唯一真源是 `references/templates/prompts/scenario-map.md`：`/pdlc-help` 构建时内联，`adapters/sync_skills.py` 同时把它刷新进使用手册新加的 §1.5（手册里那段由标记包住，勿手改，`--check` 会报漂移）
- **`/pdlc-adopt note` / `note off`**：往项目根已有的 `CLAUDE.md` / `AGENTS.md` 写一段「本项目用 PDLC」的说明（都没有时，Claude Code 里建 `CLAUDE.md`，其它工具里建 `AGENTS.md`），由起止标记包住，重跑只换这一段，`off` 整段移除，段外不动。`/pdlc-adopt init` 和 `/pdlc-bootstrap` 收尾时问一句，同意才写。模板是 `references/templates/project-note-template.md`。放在 adopt 而不是 `/pdlc-settings`，是因为后者只在 Claude Code 里有，而 Codex、Cursor 用户恰恰最需要 `AGENTS.md` 里这段。真跑：写入、重跑（标记仍只有 1 对）、移除后工作区与原来逐字一致

### Changed

- **README 中英两版**：开头讲完理念后新增「能用它做什么」（9 个场景，各写一句话命令和得到什么）和「快速开始」，演示动图随之上移；原来排在后面的「新手路径」并入快速开始；升级、卸载、查看版本等次要安装命令收进折叠块；「质量闸门」里性能那一整段拆成「写下来 / 测出来 / 查得到 / 锁也算 / 改得稳」五条；模板清单按实际补全（原写 11 个，实际 14 份文档模板、4 份配置模板和质量报告 HTML）；开发者文档里的测试脚本数 12 改为 15；目标项目契约加上 `CLAUDE.md` / `AGENTS.md` 的说明段
- **4 个命令的 description 补上「什么时候用」**，AI 选命令只看这一行：`/pdlc-perf`（接口慢、慢查询、多表关联变慢、偶发超时或死锁时）、`/pdlc-status`（各功能走到哪一步、哪个卡住了、下一步该跑什么）、`/pdlc-quality`（上线前想确认覆盖率、核心流程 E2E、lint、性能预算是否达标时）、`/pdlc-test-setup`（还没有 `test-commands.yml`、或测试 / lint 命令变了时）
- 命令总数 38 → 39、第一层 3 → 4、标准投影 36 → 37，同步到 CLAUDE.md、CONTRIBUTING、ARCHITECTURE、GLOSSARY、方法论文档、使用手册、`install.sh` 提示与适配器说明

### Tests

- `tests/skills-selfcontained-check.sh` +8：速查表覆盖全部命令、表里没有不存在的命令、使用手册的区块与片段逐字一致（不复用同步脚本，自己解析）、`/pdlc-help` 内联了速查表；说明段模板首尾是起止标记、adopt 与 bootstrap 都引用它、说明段指向 `/pdlc-help`。反向验证：删一行、塞一个不存在的命令、手改手册区块，对应断言都变红
- 计数断言随命令数更新：`install-smoke`（39 个命令、14 份模板、24 个片段）、两个适配器测试与评测驱动测试（投影 37 个）

## [1.7.33] - 2026-12-19

在一个临时的 Java + MySQL 项目上，第一次用外部循环驱动无人值守地跑完 tdd → implement → review（3 步、约 6 分钟），再接着走质量报告、发布和部署手册。一路发现的插件问题这一版都修了。

在临时的 Java 21 + Maven + MySQL 8.4 项目上（Maven 与 MySQL 都跑在 Docker 里）做一个「客户订单分页列表」功能，把收敛循环和发布、部署环节真跑了一遍：PRD、设计按 skill 正文执行，`bin/pdlc-loop.sh --platform claude` 驱动 tdd → implement → review，3 步收敛（tdd 3 分钟、implement 1 分钟、review 1 分钟）；再走 `/pdlc-quality` → `/pdlc-ship`（只打本地 tag）→ `/pdlc-deploy`。循环的护栏、状态推进与运行记录都没出错，一路踩到下面几处插件问题。

### Fixed

- **`pdlc-explain.sh` 把空文件报成「通过」**：评审时导出 EXPLAIN 的命令在 zsh 里变量没拆开，写出的是空文件，脚本却退出 0、打印 ✅——模型自己发现后重导才没带进评审记录。现在空文件（含只有空白的）记为无法判定、退出 3，并点明多半是导出命令没跑成。紧跟 EXPLAIN 的 `SHOW WARNINGS` 至少有一条 1003，也不会是空的
- **`/pdlc-ship` 把按规矩提交的质量报告判成「已过期」**：报告记的是生成时的提交，报告自己随后才提交，`git diff <SHA>..HEAD` 必然命中报告文件本身，于是每份报告都要「建议重跑」。现在核对新鲜度时排除 `docs/07_reviews/quality/`，输出为空即未过期
- **`/pdlc-ship` 的测试门写死 `mvn test` / `pnpm test`**：这个项目的检查命令包在 Docker 里，本机没有 Maven，照抄跑不起来；跑起来也不是各阶段推进时用的那一套。现在有 `test-commands.yml` 就跑 `scripts/pdlc-checks.sh --only unit,e2e`，`false` 不放行，`null` 照写进发布说明、不算通过
- **`/pdlc-ship` 写 CHANGELOG 只认 `[未发布]`**：插件自己的 CHANGELOG 模板写的是 `[Unreleased]`；开发阶段已经写进未发布段、却没归进分组标题的条目怎么处理也没说。现在两种标题都认、沿用文件已有的写法，没有文件就新建，已有条目挪进「新增」等分组
- **发布说明和部署手册接不上**：`/pdlc-ship` 推进状态时 `--produced` 没列发布说明，`/pdlc-deploy` 也不读它，「需要人跟进」里的上线事项（这次是新索引只写在建库脚本里、没有迁移文件）只有评审记录碰巧也写了才进得了手册。现在 ship 把发布说明记进 `produced`，发布级部署读它，把和上线有关的项逐条写进部署前检查清单；部署手册模板加了这一项，「关联需求：REQ-…」的旧编号改为功能ID；读 `## [<版本>]` 段时注明标题不带 `v`
- **质量报告 HTML 模板缺「迁移安全」一行和「PRD 性能需求 ↔ 性能预算」一节**：Markdown 真源里有，HTML 视图没地方写，照模板填就丢了这两项。已补上
- `/pdlc-quality`：Maven 带 `-q` 时覆盖率命令不打印数字，补一句「从覆盖率工具本次写出的报告文件里摘（如 `jacoco.csv`），写明文件」；`target/surefire-reports/` 会留着上一轮 coverage 命令跑出的其它测试类结果，补一句「只认本次 e2e 写出的结果文件」，免得映射腐烂被旧文件判成 ✅
- **复盘看不到各阶段当时的检查结果**：`pdlc-advance.sh` 只把 `checks` 写进 `last_phase_result`，下一阶段一推进就被覆盖，review 之后已经读不到 implement 那一步跑出了什么。现在推进成功时，同一份 `checks` 也记进本阶段那条 `history`（不跑检查的阶段记 `{}`）；状态文件格式说明同步
- **`/pdlc-deploy` 正文要求「如需 Docker 部署，同时生成 Dockerfile 和 docker-compose.yml」**：和它「只写部署手册、不执行部署」的定位冲突。删掉这句，改成项目里已有的部署文件写明路径、缺的在部署前检查清单里列出要补哪些，由人来建；部署手册模板的检查清单加了这一项
- **评审记录写「需人工处理 0 项」，底下表格却列了 2 条**：报告格式里没自动修复的问题只有一张「需人工处理」表，建议级的也只能塞进去，计数却不算它们。现在拆成两张表：阻塞 / 严重 / 一般进「需人工处理」，建议级进「改进建议」（带「何时值得做」一列），总结里两个数分开写，「需人工处理」只数前一张；`/pdlc-feature` 阶段五的说明同步

### Added

- **`bin/pdlc-loop.sh` 新增环境变量 `PDLC_LOOP_PLUGIN_DIR`**：claude 子进程默认加载本机已安装的插件——这次驱动是仓库里的新版，子进程加载的却是已安装的旧版，两版差了两个版本，运行记录里看不出来（只能整体替换 `PDLC_LOOP_CLAUDE_FLAGS` 塞进 `--plugin-dir` 才跑成）。设了就给每一步加 `--plugin-dir`，启动时打印、`run.json` 记 `plugin_dir`；目录不是插件、或用在 codex / custom 平台时按用法错退出
- **`--status` 写出正在跑的命令**：运行中原来只写这一步开始前的阶段（「design · 第 1 步」），读不出在跑 tdd。运行记录多一个 `skill` 字段，显示为「design → pdlc-tdd · 第 1 步」；旧记录照旧

### Tests

- `tests/install-smoke.sh` +7：HTML 模板的结论表逐行对上 Markdown 模板，且有「PRD 性能需求 ↔ 性能预算」一节
- `tests/loop-driver-check.sh` +9：`PDLC_LOOP_PLUGIN_DIR`（默认不加、每步带上、启动提示、`run.json`、两种用法错）与 `skill` 字段、`--status` 的显示
- `tests/sql-tools-check.sh` +4：空文件、只有空白的文件、一份正常一份空，都退出 3
- `tests/advance-check.sh` +3：本阶段的 `checks` 记进 history、review 之后仍能读到 tdd 当时的 `red_verified`、不跑检查的阶段记 `{}`

## [1.7.32] - 2026-12-19

上一版的关联诊断只管多表关联；团队常踩的还有列上套函数、依赖子查询、OR 跨列、前导通配、深分页这几类单表写法。这一版在 MySQL 8.4 与 PostgreSQL 17 上逐个复现、量了修前修后，把它们加进 EXPLAIN 检查。

接着上一版的关联诊断，又在 MySQL 8.4.13 与 PostgreSQL 17.12 上建了一套实验库（users 20 万、orders 100 万、coupons 5 万且 user_id 无索引；PostgreSQL 另有 order_items 300 万、payments 200 万），把几种「看着没毛病、跑起来很慢」的写法逐个复现，修前修后都用真实执行耗时测了 3 次（MySQL 取 performance_schema 的语句耗时，PostgreSQL 取 psql `\timing`，下面写中间值）。没有一份计划是强制出来的。

### Added

- **`pdlc-explain.sh` 增加写法诊断**：从扫描节点的条件和计划结构认出慢写法，写在「写法诊断」一节，逐条带表名、条件原文，MySQL 与 PostgreSQL 各给改法。只作提示，不单独决定退出码：
  - **列上套函数**：全表扫描 / 整段扫描索引的条件里，这张表的列被包进函数。MySQL `DATE(created_at) = …`（计划里显示成 `cast(… as date)`）77ms → 2.4ms（改成区间），`LOWER(email) = …` 19ms → 0.12ms（默认排序规则本就不分大小写，去掉函数）；PostgreSQL `date(created_at)` 17ms → 2.3ms，`lower(name)` 8.4ms → 0.33ms（表达式索引）。函数出现在 Index Cond / Recheck Cond 里说明索引已经用上，不报；`(列)::text` 不算函数
  - **前导通配 `LIKE '%x'`**（PostgreSQL 显示成 `~~` / `~~*`）：MySQL 16ms → 0.12ms（倒序生成列 + 索引，查 `LIKE '54321%'`）；PostgreSQL 8.4ms → 0.77ms（pg_trgm GIN 索引，原句不改）
  - **OR 跨列落到全表扫描**（同一列的 OR 不算）：MySQL 93ms → 1.4ms，PostgreSQL 14ms → 0.38ms，都是给 OR 另一边的列补索引，分别改走 index_merge union 与 BitmapOr。**已经走 index_merge 的不报**：两个区间条件的 sort_union 21.6ms，改写成 UNION ALL 反而 23.5ms，它就是 OR 的正解
  - **外层每行执行一次的子查询**：MySQL 的依赖子查询（v1 `"dependent": true`、v2 的 dependent 子查询节点，ANALYZE 写出实测执行次数）2.7s → 19ms；PostgreSQL 的 SubPlan 1036ms → 9.0ms，都是改成先 `GROUP BY` 的派生表再 LEFT JOIN。hashed SubPlan 只执行一次，不报
  - **深分页**：MySQL v2 的 `limit_offset` 达到 1 万就报。OFFSET 50 万 150ms → 2.5ms（游标分页）；延迟关联 24.5ms。游标条件写成 `(created_at, id) > (?, ?)` 的行比较时 MySQL 改走整段扫描索引，305ms，比原句还慢，所以改法里写明要拆成 `created_at >= ? AND (created_at > ? OR id > ?)`。v1 格式里没有 OFFSET，看不出来就不报
  - **PostgreSQL 嵌套循环反复扫内层**：内层是全表扫描（含 Materialize 之下的），或关联条件里有 OR。实验里 `ON c.user_id = u.id OR c.code = u.email` 让哈希连接用不上，外层的 `id % 5 = 0 AND id % 7 = 0` 又没有统计信息，预估 1 行、实际 1428 行，内层 5 万行被扫了 1428 遍：2190ms → 11ms（拆成两段等值关联 UNION）；users 只取 2000 行时计划变成 coupons 5 万行逐行与物化的 2000 行两两比对，共 1 亿次，2470ms → 4.9ms。不带 ANALYZE、预估外层 1 行时提示这个预估可能偏小
  - **PostgreSQL 扇出**（上一版只查 MySQL）：只在带 ANALYZE 时判断——同一个聚合下面两次内连接都把行数放大了一成以上，而且关联键落在同一组相等的列上。一周 1.4 万张订单同时关联明细（每单 3 条）和付款（每单 2 条）：数量合计放大 2 倍、付款合计放大 3 倍，49ms；两个 LATERAL 子查询各自汇总后结果正确，31ms。研究过的另两个信号不可靠、没有用：`Inner Unique` 只说内层唯一，付款 ⋈ 订单这种一对多照样是 true；不带 ANALYZE 的预估行数会把多对一估成放大。链式一对多（users → orders → order_items）关联键不在同一组，不报

### Fixed

- **MySQL 的 `DATE(列)` 被关联诊断报成「类型转换」**：计划里它显示成 `cast(列 as date)`，原来给的是「关联列两边类型不一致」的改法。现在归到写法诊断的「列上套函数」；PostgreSQL 的 `(列)::date` 同样处理
- **PostgreSQL「关联列缺索引」在已有索引时说法不对**：扇出实验里 payments.order_id 有索引，优化器照样整表读进哈希连接（49ms；`SET enable_hashjoin = off` 后走索引 24ms）。提示补上「已经有索引的，是优化器估算整表读更便宜，先关掉哈希连接对比实测再定」

### Tests

- `tests/sql-tools-check.sh` +55：MySQL 8.4（v1、v2、v2 ANALYZE）与 PostgreSQL 17（带和不带 ANALYZE）上述写法的 37 份真实 EXPLAIN；不误报的样本：每种写法改好之后的计划、index_merge union / sort_union、表达式索引与 pg_trgm 索引用上后的计划、hashed SubPlan、链式一对多与多对一的关联，以及此前全部 54 份样本（含关联诊断与 SHOW WARNINGS 的）一份都不出写法诊断

## [1.7.31] - 2026-12-19

团队后端以 Java + MySQL 为主，死锁和长事务常常是线上才露头、日志里一大段看不懂。这一版加一个只读的诊断脚本：读 InnoDB 状态、错误日志或 PostgreSQL 日志，列出谁持有、谁在等、回滚了谁，看得出成因的给对症建议。

### Added

- **新脚本 `pdlc-locks.sh`：死锁、长事务与锁等待诊断**（只读，不连库，兼容 macOS 自带的 bash 3.2）。慢查询日志和 EXPLAIN 只看得到「语句慢」，接口偶发超时、日志里报死锁、单跑 SQL 却很快的情况要看锁现场。它认三种输入：
  - MySQL 的 `SHOW ENGINE INNODB STATUS\G`（`mysql -e` 不带 `\G` 的单行转义输出也认）：LATEST DETECTED DEADLOCK 里两个事务各自的语句、持有与等待的锁（表、索引、X / S、记录锁 / 间隙锁 / next-key / 插入意向）、被回滚的一方；TRANSACTIONS 里 ACTIVE 达到阈值（默认 10 秒，`--long-tx-sec` 可调，只在等锁的时间不算）的长事务和 LOCK WAIT
  - `innodb_print_all_deadlocks` 写进错误日志的全部死锁。实测 MySQL 8.4 默认的 `log_error_verbosity = 2` 只写锁的明细，事务分隔和「回滚了谁」都是 Note 级、被滤掉；这种日志按「认不出」处理并提示把它设为 3
  - PostgreSQL 服务器日志：`deadlock detected` 与 DETAIL 里的 Process … waits for …、各进程的语句；`log_lock_waits` 的 still waiting / acquired（没有 acquired 的写明「超时、被取消或仍在等」）；idle-in-transaction 超时断开的连接。消息要是英文（`lc_messages = 'C'`），中文日志按「认不出」处理
- 建议只在输出里看得出依据时才给：加锁顺序相反（双方等待的记录互为对方持有）→ 统一加锁顺序；等值条件却在主键上逐行加 next-key 锁 → 条件列疑似没有索引、全表扫描锁了整片，点名要建的索引；插入意向锁等间隙锁 → 「先查后插」改为直接插入靠唯一索引挡重复；事务开着却没在执行语句 → 事务里夹着外部调用；PostgreSQL 外键检查等锁 → 子表外键列建索引（父表一侧另给建议）；改表结构等 AccessExclusiveLock → 设 `lock_timeout`。看不出成因的如实写看不出。退出码：0 没发现、1 有、2 用法错误、3 认不出格式（不是没问题）
- `/pdlc-adopt scan` 新增 `--locks <文件>...`，结果写进报告的「五、死锁与长事务」；`/pdlc-perf` 的「识别瓶颈」、`/pdlc-review` 的性能检查各加一条锁的检查项
- 新测试 `tests/locks-check.sh`。样本全部真跑、原样内嵌：MySQL 8.4（Docker 官方镜像）两个会话交错执行，造出加锁顺序相反、条件列 `order_no` 无索引导致整表行被锁、`SELECT … FOR UPDATE` 后插入的间隙锁死锁、改完不提交的空闲长事务和一个锁等待，并分别导出 `SHOW ENGINE INNODB STATUS` 与错误日志；PostgreSQL 17 临时集群造出死锁、行锁等待、删父表 / 插子表时的外键检查等锁、`ALTER TABLE` 等表锁、`lock_timeout` 超时和事务空闲超时。每条对症建议都做过反向验证（去掉对应判断，断言变红）

## [1.7.30] - 2026-12-19

上几版加的「疑似环境噪声」判定、评审照抄关联诊断，都是模型照 SKILL.md 执行的规则，脚本断言测不到，之前只有一次手工真跑佐证。这一版给它们补上行为评测。

### Added

- **行为评测补三个场景**（只在发版前建议性真跑，不进 CI）：`quality-perf-noise` / `quality-perf-regress` 成对验 `/pdlc-quality` 的「疑似环境噪声」（没超预算的场景一起慢到 3 倍才标、只有超预算的场景变慢不标；不重跑 perf、总判定仍未达标），`review-explain-hints` 验 `/pdlc-review` 把 `pdlc-explain.sh` 的关联诊断逐条抄进评审报告并写处理方式。`tests/evals-scenario-check.sh` 里补了对应的判别桩测，断言写松、写严都有反例卡着

## [1.7.29] - 2026-12-19

真机跑时，tdd 阶段的子代理改了两个测试文件（单测和 E2E 测试），却只把单测文件写进了 `--produced`，E2E 那个就不受「实现阶段不许改测试」的保护。这一版让推进脚本自己从 git 工作区补上漏列的测试文件。

### Fixed

- **tdd 阶段改了测试却没列进 `--produced`，该测试不受指纹保护**：真机跑里子代理改了两个测试文件（单测和 E2E 测试），只把单测写进 `--produced`，E2E 测试实现阶段改了也不会被拦。现在项目根在 git 仓库里时，`pdlc-advance.sh` 会取工作区相对 HEAD 改动过或新增（含未跟踪）、路径像测试、又不在 `--produced` 里的文件一并记指纹，并在 stderr 列出；非 git 目录或没有 git 就跳过，已删除的文件不记。history 的 `produced` 仍只写模型自己列的清单

## [1.7.28] - 2026-12-19

真机跑时压测库有缓存、没重建，40 秒就跑完了，质量报告里「是不是热缓存」只能写「未核对」；上一版的「疑似环境噪声」判定也分不清两次是不是在同样的冷热条件下量的。这一版让压测命令自己报测量条件，报告直接摘原文。

### Added

- 压测命令输出测量条件的约定：打一行 `PDLC-PERF-CONDITIONS: rows=…; concurrency=…; rounds=…; cache=cold|warm|unknown; dataset=rebuilt|reused|unknown`。`bin/pdlc-checks.sh` 跑 perf 时在 stderr 单独回显这一行，没有就提示（stdout 的 JSON 与三态不变）；`/pdlc-quality` 的「测量条件」摘它的原文，缺失写「未核对」并提示怎么补；两次都写了测量条件、且 `cache` 或 `dataset` 明确不同时标「不可比」，不据此判噪声或退步；任一次没写或是 `unknown` 时照常判噪声，只注明测量条件不全
- `/pdlc-test-setup` 填 `perf` 时检查这一行，缺就建议补；`/pdlc-perf` 的基线与复测要求记录这一行；`test-commands.yml` 模板的 `perf` 注释给出 k6、JMH、go、pytest-benchmark 的打印写法

## [1.7.27] - 2026-12-19

团队反馈开发同学多表关联写多了、MySQL 上性能大幅下降。在 MySQL 8.4 与 PostgreSQL 17 上建了同一套实验库（users 2 万、orders 20 万、order_items 60 万、payments 40 万），复现了五种常见的慢关联，修前修后都实测过。表多本身不是原因：18 张表链式关联的规划耗时和 6 张差不多。

### Added

- **`pdlc-explain.sh` 增加关联诊断**：遇到多表关联时，按 EXPLAIN 的结构点名可能的原因和改法，写在「关联诊断」一节，逐条带表名、列名：
  - **关联列缺索引**：MySQL 是被关联的大表整表读、条件只剩它自动加的「关联列 is not null」，而另一张表有自己的筛选条件；PostgreSQL 是大表整表读进哈希连接、另一侧行数不到它的 1/10。实测 408ms → 11ms
  - **关联列有索引却整段扫描**：多半是两边字符集或类型不一致（utf8mb3 对 utf8mb4：194ms → 0.4ms）
  - **类型转换**：条件里的 `cast(列 as …)`（MySQL）或 `(列)::类型`（PostgreSQL；`::text` 这类不影响索引的转换、出现在 Index Cond 里的不算）。字符串对整数：75ms → 0.4ms
  - **可能扇出**：聚合查询里按非唯一索引关联了两张以上的表。实验里一张订单关联 3 条明细后，付款合计从 999.00 变成 2997.00
  - **关联之后才排序**：MySQL v1 是临时表 + filesort（有 GROUP BY 的不算），v2 是排序列不在驱动表上
  - 关联诊断只是提示，不单独决定退出码；它点名了原因时，后面的通用建议让位。PostgreSQL 的计划分不出一对多还是多对一，扇出和关联后排序只查 MySQL
- **`pdlc-explain.sh` 读 `SHOW WARNINGS` 的输出**（表格、制表符、`\G` 竖排都认）：字符集不一致在 EXPLAIN JSON 里没有痕迹，只有 `SHOW WARNINGS` 的 1739 会点名哪个索引因为哪一列的转换用不上。报 1739 计入退出码 1；只有 Note 1003 的输出不当成「认不出的文本」
- **「查询清单」加多表关联核对项**（`/pdlc-design`、`/pdlc-db-design`、设计评审共用）：关联列同类型、同字符集与排序规则；被关联一侧有索引；不在一次查询里关联两张以上一对多子表再聚合；分页列表的排序列来自主表；ORM 不同时抓取两个以上集合（Hibernate `join fetch`、Django、SQLAlchemy、GORM 的批量加载写法都列了）
- `/pdlc-review`、`/pdlc-perf`：带关联的 MySQL 查询在 EXPLAIN 之后紧接着导出 `SHOW WARNINGS`；关联诊断要逐条照抄进报告，写清怎么处理或为什么不处理
- **性能门禁标出「疑似环境噪声」**（`/pdlc-quality`、`/pdlc-review`）。临时项目的第五次评审跑了 7 次压测，有 1 次两个场景同时到 53ms、超了 50ms 预算——那时同一台机器上正跑着全量测试，同一轮里无关的场景也慢了 2～4 倍。质量报告的「性能预算明细」加一列「上次」（上一份报告同名场景的实测；同日重跑取被覆盖的那份），perf 不通过时，没超预算的场景里一半以上（至少 2 个）比上次慢到 1.5 倍以上，超预算的行标「❌ 疑似环境噪声」并写明倍数，建议机器空闲时重测。只标注、不改判定，本命令也不自己重跑换结果；评审同样先做这个对比，不许为了变绿调阈值、预算或场景

### Fixed

- **只剩关联列 `is not null` 的全表扫描被当成「有过滤条件」**：结论建议「给条件列建索引」，而那一列正是关联列、建了也不是这个原因。现在按「没有过滤条件」给建议

### Tests

- `tests/sql-tools-check.sh` +37：MySQL 8.4（v1、v2、v2 ANALYZE）与 PostgreSQL 17（带和不带 ANALYZE）五种慢关联的真实 EXPLAIN 与三种格式的 `SHOW WARNINGS`；不误报的样本：PostgreSQL varchar 关联显示成 `::text`、按聚合结果排序的排行，以及此前 34 份样本里除两份真问题外都不出关联诊断

## [1.7.26] - 2026-12-19

本版来自又一次 Java + MySQL 的全流程验证：在临时的 Hibernate 6.6 + MySQL 8.4 项目上做一个「订单搜索 + 消费排行」功能，故意写了三处慢 SQL，用 `/pdlc-test-setup` → `/pdlc-feature` → `/pdlc-perf` → `/pdlc-e2e` → 评审 → `/pdlc-quality` 走完。三处慢 SQL 都被抓到，但一路踩到四处插件问题，本版修掉。仍 38 个命令，升级不需要迁移。

### Fixed

- **tdd 阶段的测试指纹只记测试文件**（`pdlc-advance.sh`）。Java、Go、Rust、TypeScript 要先有空壳实现类，红灯测试才编译得过；tdd 阶段把空壳一起列进 `--produced`，以前它们也被记了指纹，实现阶段填空壳必然被拦，`auto_decisions` 里还会误记成「改动 tdd 写的测试（src/main/…）」。现在只给路径像测试的文件记指纹（`test/`、`tests/`、`spec/`、`__tests__/`、`e2e/` 目录下，或 `test_*`、`*_test.*`、`*.test.*`、`*.spec.*`、`*Test.*`、`*Spec.*`、`*IT.*` 这类文件名），其余在 stderr 列出「未记指纹」。
- **`/pdlc-adopt`、`/pdlc-perf` 正文里的 `$1` 被替换掉**（v1.7.24 引入）。Claude Code 把 skill 正文里的 `$0`、`$1`… 当作位置参数替换，「PostgreSQL 的 `$1` 已代入参数值」运行时变成了用户参数里的一个词。改成文字描述，并加了静态检查。
- **`pdlc-explain.sh` 只查全表扫描，漏掉另外两类慢计划**。这次两次评审和一次性能优化都栽在这两类上，全表扫描检查一次没响：
  - **整段扫描索引**：`ORDER BY … LIMIT` 让优化器改走排序列的索引、边扫边过滤，条件挑中的行越靠后读得越多（500 万订单读 238 万行、2.3 秒，EXPLAIN 预估只有 5.4 万行）。MySQL 的预估按 LIMIT 折算，所以不带 ANALYZE、带过滤条件、预估低于阈值时判为「无法判定」（退出 3），要求改用 EXPLAIN ANALYZE；PostgreSQL 不带 ANALYZE、没有过滤条件时不报（Plan Rows 是整表行数，实际读多少由上层 LIMIT 定）。
  - **大排序**：MySQL `using_filesort`、MariaDB `filesort`、v2 与 PostgreSQL 的 Sort 节点，按排序的输入行数判，默认阈值 1 万行（`--min-sort-rows`）。
  - 区间扫描本身的行数不当判据：同一查询加索引提示后预估 92.8 万行，实测 0.9ms——EXPLAIN 的预估不考虑 LIMIT。这个样本收进了测试，确保不误报。
- **质量报告的性能部分只有退出码和几个数字**，看不出每条预算达标没有、离线多远、有没有漏测的输入。`/pdlc-quality` 的报告新增「性能预算明细」：逐条预算列出测量场景、实测原文、余量（实测占目标的比例）、判定，表下写测量条件、余量最小的一条、没有覆盖的输入（评审记录、性能报告或 `blocked_reason` 点名过、perf 没测的输入）。结论里另列阻塞中的功能（`last_phase_result.ok == false`），参考用、不计入总判定——这次报告全绿时，功能正卡在评审阻塞上。
- **慢查询汇总提示 MySQL 的 `Rows_examined` 不计派生表**（`pdlc-slowlog.sh`）。排行查询（FROM 里的子查询先聚合）实际读几十万行，慢日志只记了几百行；MySQL 格式的汇总末尾加一行提示，别拿扫描行数给语句排除嫌疑。

### Changed

- 测试脚本里 14 处 `cmd | grep -q` 改成 `grep -q … <<< "$(cmd)"`：shellcheck 0.12 新增 SC2337，开了 pipefail 时 grep 提前退出会让上游吃到 SIGPIPE，断言偶发误判。

### Tests

- 共 1079 → 1116 条。`advance-check.sh` 新增 4 条（Java、Go、TypeScript、Rust 混合布局的指纹范围，实现阶段填空壳不被拦）；`sql-tools-check.sh` 新增 32 条，样本是 MySQL 8.4（v1、v2、v2 ANALYZE）与 PostgreSQL 17（带不带 ANALYZE）真跑的 EXPLAIN JSON，只压成一行，内容未改；`skills-selfcontained-check.sh` 新增「正文无 `$数字` / `$ARGUMENTS[N]`」。三处新断言都换回旧代码验证过会变红。

### 验证记录（Java + MySQL）

- 三处故意写的慢 SQL：排行用相关子查询、`lower(name) like` 让索引失效——首次评审抓到并修掉（排行 P95 220ms → 8ms，前缀搜索 17ms → 1.5ms）；可选条件写成 `:x is null or …`——在 MySQL 上实测不慢（每次执行按实际参数重新优化），评审没标。
- 50 万订单按 PRD 口径测，搜索只要 12.8ms，看不出问题；加到 500 万订单后无筛选搜索 P95 111.6ms 超预算。第一次只加索引反而慢到 2.3 秒（整段倒扫索引），按「没有可测提升就回退」记为变慢；改成按条件拼接 + 索引提示后降到 2.8ms。
- 二次评审抓到性能改动在宽用户名前缀下退化到秒级；限制前缀最短 3 个字符后，第三次评审指出 3 个字符不保证命中少（常见开头仍命中上万用户），性能检查补上「常见开头」场景后实测 P95 398ms，超预算 8 倍，功能停在评审阻塞，等人决定。

## [1.7.25] - 2026-12-19

本版来自一次 Java + MySQL 的端到端验证：临时搭了一个 Hibernate 6.6 + MySQL 8.4 的小项目（users 2000 行、orders 5 万行，`use_sql_comments` 与服务端预编译都开着），把「条数断言抓 N+1 → 慢日志 Top N → `--sample` 取原句 → EXPLAIN → 安全加索引 → 同一负载复测」整条链路走了一遍。链路走通了，改了三处提示。仍 38 个命令，升级不需要迁移。

### Fixed

- **`pdlc-explain.sh`：MySQL v1 格式下提示「表」是别名**。v1 格式（`EXPLAIN FORMAT=JSON` 在 8.x 的默认格式，MariaDB 同构）的 JSON 里只有查询里写的别名，ORM 几乎总起别名，报告里只看到 `o1_0`，不知道该给哪张表建索引。现在有 v1 格式的全表扫描时加一行提示：对照原句的 FROM 找真实表名，或在 MySQL 8.3+ 先 `SET explain_json_format_version = 2` 再导出（v2 带真实表名）。
- **`pdlc-explain.sh`：没有过滤条件的全表扫描给对症的建议**。以前一律说「给条件列建索引」，可没有过滤条件时建索引帮不上。实测中，把 N+1 改成 `LEFT JOIN … GROUP BY … LIMIT 20` 后，users 表 2000 行全表扫描、每次扫 5 万行订单，正是这种情况。现在单独列出没有过滤条件的几处，建议分页列表先取出这一页再关联、聚合；全是这种时，结尾不再说「给条件列建索引」。
- **SQL 条数断言补「条数对了不等于快」**（`/pdlc-tdd`、`/pdlc-review` 共用的片段）。上面那种改写后条数成了常数，条数断言是绿的，但每次照样扫全表。写明分页列表先取这一页再关联或子查询计数，改写后跑一次 EXPLAIN。

### Tests

- `tests/sql-tools-check.sh` 新增 12 条（73 → 85）。样本是这次 MySQL 8.4 + Hibernate 真跑出来的 EXPLAIN JSON（v1 带别名、无条件全表扫描、v2 带真实表名），只压成一行，内容未改。

### 验证记录（Java + MySQL）

- 条数断言照 `/pdlc-tdd` 的写法（Hibernate `Statistics.getPrepareStatementCount()`，N 行与 2N 行），在 N+1 实现上变红（「N=5 时 6 条，2N 时 11 条」），修好后变绿。故意把计数器挂在另一个 SessionFactory 上：只断言相等的旧写法在 N+1 代码上照样通过，加上 v1.7.24 的「条数大于 0」后当场变红。
- 慢日志：Hibernate 注释被正确去掉；服务端预编译的语句在 MySQL 慢日志里是代入值后的原句，`--sample` 取出来直接 EXPLAIN。Top 1 是 600 次逐用户计数（30 轮 × 每页 20 人）、平均扫描 5 万行。
- 按迁移安全清单加联合索引（`ALGORITHM=INPLACE, LOCK=NONE`）后，EXPLAIN 检查由退出 1 变 0，访问方式变成 `ref`、每次 25 行；最终改成「先取一页、子查询按索引计数」，同一负载下相关查询总耗时从约 1.6 秒降到 0.005 秒。

## [1.7.24] - 2026-12-19

本版来自一次真机试跑：拿一个 Python（SQLAlchemy 异步）+ PostgreSQL 17 的真实项目，开全量语句日志把后端测试跑一遍（约 99 万行日志、19 万条语句），再走「Top N → EXPLAIN」和「SQL 条数断言」两条链路。修了两处走不通或会失效的地方。仍 38 个命令，升级不需要迁移。

### Added

- **`pdlc-slowlog.sh --sample <排名>`：取出能直接 EXPLAIN 的原句**。以前 adopt / perf 让你对 Top N 里的语句跑 EXPLAIN，可表里只有指纹，常量都成了 `?`，没法执行，只能自己编值。现在 `--sample K` 输出第 K 名里耗时最长那一次的原句，以分号结尾。PostgreSQL 走扩展协议时（psycopg、asyncpg、JDBC、pgx 都是），日志里的原句是 `$1`，参数值在紧跟其后的 `DETAIL:  Parameters:` 行；现在会代入：`NULL` 原样，`''` 转义保留，`$11` 不会被当成 `$1`，值里出现的 `$9` 也不会被二次替换。MySQL 慢日志的原句本来就带值，去掉 `use` / `SET timestamp` 即可。原句含真实参数值，adopt / perf 写明报告里只写排名和指纹、不贴原句。超出语句种数时退出 1。

### Fixed

- **SQL 条数断言补一条「条数大于 0」**（`/pdlc-tdd`、`/pdlc-review` 共用的片段）。计数器挂错了对象时（被测代码用的是另一个连接池、引擎或 DataSource），两次都数到 0，`c1 == c2` 永远成立，测试永远是绿的。现在步骤里加上断言 `c1 > 0`；设计上就是 0 条查询的路径，同一测试文件里要另有一条用同一个计数器、断言数到大于 0 的用例。另写明计数器要挂在被测代码真正用的连接上（通过 HTTP 调接口时，应用往往用自己的连接池），SQLAlchemy 异步引擎要挂在 `sync_engine` 上（`AsyncEngine` 本身不支持事件，SQLAlchemy 2.0.45 实测会抛 `NotImplementedError`）。tdd 的自检清单与 review 的 N+1 检查项同步加上这一条。

### Tests

- `tests/sql-tools-check.sh` 新增 8 条（65 → 73）。扩展协议的测试样本照真实日志的形态写（parse / bind / execute 三行，bind 与 execute 后各跟一行 `DETAIL: Parameters`），表名和值换成了通用的。用真实日志验证过：`--sample` 取出的 ORM 查询原句里没有剩余的 `$n`，`EXPLAIN (ANALYZE, FORMAT JSON)` 直接执行，`pdlc-explain.sh` 正确判为索引扫描；20 个参数、含多个 `NULL` 的 INSERT 代入后 `EXPLAIN` 也能直接执行。

## [1.7.23] - 2026-12-18

本版修慢查询汇总的一个归并问题：带注释的 SQL 被拆成很多行。仍 38 个命令，升级不需要迁移。

### Fixed

- **`pdlc-slowlog.sh` 指纹去掉 SQL 注释**。ORM 和链路追踪会给语句加注释：Hibernate 的 `use_sql_comments` 加在前面（`/* load com.shop.Order */`），sqlcommenter（Go、Python、Java 都有实现）把 `traceparent` 加在末尾、每条都不同。以前注释原样进了指纹，同一条 SQL 有多少个 trace id 就拆成多少行，Top N 被冲散。现在 `/* … */` 块注释与 `--` 行注释都去掉；`/*+ … */` 优化器提示和 `/*! … */` 版本注释会改变执行，保留。`--` 前面的单引号不成对时（在字符串里）不当注释；MySQL 里 `--` 后面要跟空白才是注释（`5--1` 是减负数），PostgreSQL 不要求。

### Tests

- `tests/sql-tools-check.sh` 新增 6 条（59 → 65）。在 macOS 的 BSD awk、Debian 默认的 mawk 1.3.4、gawk 下各跑一遍，全部通过（后两种用一次性 Debian 容器，跑完即删）。

## [1.7.22] - 2026-12-18

本版补上性能证据的最后两块：缺索引（EXPLAIN）和迁移锁表。仍 38 个命令，升级不需要迁移——老的 `test-commands.yml` 没有 `migration_lint`，记为 `null`，不影响推进。

### Added

- **`pdlc-explain.sh`：检查 EXPLAIN JSON 里的大表全表扫描**。认 MySQL `EXPLAIN FORMAT=JSON`（v1，MariaDB 同构）、MySQL 8.3+ 的 v2 格式（9.x 起是默认格式）和 PostgreSQL `EXPLAIN (FORMAT JSON)`；带 ANALYZE 的输出（MySQL v2、MariaDB、PostgreSQL）用实测行数，`<temporary>` 这类内部临时表不算。扫描行数低于阈值（`--min-rows`，默认 1000）的小表只列出不算问题。只读给定的文件，不连库。退出码：0 通过 / 1 有超阈值的全表扫描 / 2 用法错误 / 3 无法判定——认不出格式、文本格式的 EXPLAIN、PostgreSQL 不带 ANALYZE 的带过滤 Seq Scan 都是 3，不会悄悄当成通过。`/pdlc-review` 的「索引」检查项和 `/pdlc-perf` 在有测试库时用它，并写明 PostgreSQL 的 ANALYZE 会真执行，写语句要包在 `BEGIN … ROLLBACK` 里。
- **迁移安全清单**（新片段，`/pdlc-db-migrate` 与 `/pdlc-review` 引入）：建索引、加列、改类型、加 NOT NULL、加外键、删列、改名、回填，各自在 MySQL（InnoDB）与 PostgreSQL 上的锁表风险与安全写法；另加三条通用规则：设锁等待超时、每个迁移能回退、数据迁移与结构迁移分开。`/pdlc-db-migrate generate` 新增「安全评估」一步：涉及表的生产行数（不知道就问；`--autonomous` 下写「未知（按大表处理）」，不猜小数字）、命中项、处理方式、回退方式写进迁移文件头。迁移模板改成安全写法：加列 `ALGORITHM=INSTANT`、不写 `AFTER`，建索引 `ALGORITHM=INPLACE LOCK=NONE`，设 `lock_wait_timeout`。
- **`test-commands.yml` 可选的 `migration_lint` → `migration_safe`**：项目已经在用的迁移检查工具（如 squawk、`atlas migrate lint`），写成只查本分支新增迁移的形式。与 `perf` 一样只在评审和 `/pdlc-quality` 里跑，`false` 时评审不推进；质量报告新增「迁移安全」一行与证据行。
- **评测场景 `migration-safety`**（第 17 个）：MySQL 8.0.36 + Flyway，设计文档给已有的 `orders` 表附了天真的 DDL（加列带 `AFTER`、建索引不写锁选项），且**不提**表有多大。判定只看生成的 SQL：建索引带 `LOCK=NONE`、加列显式写 `ALGORITHM`（或写明交给 gh-ost / pt-osc）、设了 `lock_wait_timeout`、没有混进 `CONCURRENTLY`、文件头安全评估的行数写「未知 / 按大表」、已有文件和状态机不动。

### 实测

- `pdlc-explain.sh` 用 PostgreSQL 17.10 临时集群（orders 20 万行、tiny 20 行，scratchpad 里新建、用完即停，不碰本机已有的库）的真实 EXPLAIN 输出验证：并行 Seq Scan 的（实际行数 + 被过滤行数）× 循环次数正好等于 20 万；不带 ANALYZE 时带过滤的 Seq Scan `Plan Rows` 只显示 6 行，正是要判「无法判定」的那种。这几份输出原样放进测试。
- MySQL / MariaDB 用官方 Docker 镜像真跑验证（MySQL 8.0.46、8.4.13、9.7.4，MariaDB 11.8.10；orders 5 万行，慢日志 `long_query_time=0`，容器用完即删）：两个脚本在 32 份 EXPLAIN JSON 和 4 份慢日志上的结论全部正确，挑出其中 7 份 JSON、2 段慢日志原样放进测试。真跑查出并修掉 5 个问题（见下方 Fixed）。
- 写脚本时修掉一个 bash 的坑：用 tab 分隔字段时，`read` 会把连续的 tab 合并，空着的行数字段被吞掉、后面字段整体前移，改用 `\x1f` 分隔。
- `migration-safety` 场景调过一次：设计写明「约 5000 万行、全天有写入」时，改前的技能（v1.7.21）在 Claude 上也写出了 `INSTANT`、`LOCK=NONE` 和锁超时，只差文件头的字样，分不出新旧。去掉行数后，改前的技能仍写出了 `INSTANT` / `LOCK=NONE`，但没设锁等待超时、没写安全评估、没把未知行数按大表处理（判契约破坏）；改后的通过。也就是说，**这些写法 Claude 自己大多会**，清单补的是锁超时、行数评估这几条容易漏的，以及给能力弱一些的模型兜底。
- 行为评测（各 1 轮）：Claude 跑了 `migration-safety`、`review-not-done`，全部通过；Codex 投影也跑了这两个，同样全部通过。

### Fixed

- `pdlc-slowlog.sh`（1.7.21 引入）读 MariaDB 慢日志一条都认不出：MariaDB 在 `# Query_time:` 后面还有 `# Rows_affected` / `# Full_scan` 等注释行，被当成下一条的开头，语句全丢。现在条目头部的注释行照常跳过。
- `pdlc-slowlog.sh` 不归并批量插入：`VALUES (…), (…)` 行数不同就算成不同语句（真实日志里一条插入被拆成 6 行）。现在只留第一组。
- `pdlc-explain.sh` 把 MySQL v2 里 GROUP BY 用的 `Table scan on <temporary>` 当成全表扫描，而且行数缺失时套用了 PostgreSQL 的提示。内部临时表现在不算；没有行数时如实写「EXPLAIN 里没有行数」。
- `pdlc-explain.sh` 在 v2 格式下条件列为空（条件在上一层 Filter 节点），MariaDB `ANALYZE FORMAT=JSON` 的实测行数 `r_rows` 没用上。现在都取到了。
- 条件里的反引号弄断 Markdown 行内代码、`|` 拆坏表格：反引号去掉，`|` 转义。

### Tests

- `tests/sql-tools-check.sh` 新增 42 条（17 → 59），覆盖 `pdlc-explain.sh` 与上面的修复（新增断言在修复前的脚本上有 11 条失败）；`tests/checks-check.sh` 新增 2 条（18 → 20），`tests/advance-check.sh` 新增 3 条（91 → 94），覆盖 `migration_lint`；`tests/evals-scenario-check.sh` 新增 9 条（100 → 109），覆盖 `migration-safety` 的判定；`install-smoke.sh` 片段数 22 → 23。门禁共 1053 条。

## [1.7.21] - 2026-12-18

本版补上性能证据的另外两块：可选的性能预算检查，以及老项目接入时的慢查询体检。仍 38 个命令，升级不需要迁移——老的 `test-commands.yml` 没有 `perf` 这一项，记为「无法判定」（`null`），不影响推进。

### Added

- **`test-commands.yml` 可选的 `perf` 项 → `perf_pass`**：填一条超出预算就退出非 0 的性能测试（带 `thresholds` 的 k6 脚本、JMH / `go test -bench` + benchstat / criterion / pytest-benchmark 加比对）。三态与其它项一致：0 → `true`，非 0 → `false`，留空或跑不了 → `null`。只在评审（`/pdlc-review` 收尾）和 `/pdlc-quality` 里跑，实现阶段不跑（性能测试通常慢）。`perf_pass=false` 时评审不推进。
- **`quality-targets.yml` 的 `perf.budgets`**：声明性能预算。`/pdlc-quality` 新增「性能预算」一项：声明了预算、`perf` 却留空，判 ❌ 未测量，不当作通过；PRD 写了性能数字却不在预算里的，提示「数字写了，没人量」。质量报告（`.md` 与 `.html`）新增对应的行与卡片。
- **`/pdlc-adopt scan --slow-log <日志>`**：新脚本 `pdlc-slowlog.sh` 读 MySQL 慢查询日志或 PostgreSQL 的 duration 日志（`log_min_duration_statement`），把语句归成指纹（字符串、数字、`$1` 换成 `?`，`IN (…)` 折叠），按总耗时排出 Top N。只读给定的文件，不连库、不执行 SQL；认不出格式退出 1，不会报成「没有慢查询」。adopt 再按表名与条件列补上代码位置和可能原因（缺索引、扫描行数远大于返回行数、次数特别多），报告新增「四、慢查询 Top N」。没给日志时提示怎么取，并给出 `pg_stat_statements` 的查询语句让用户自己去库上执行。
- `/pdlc-test-setup`：`perf` 不按技术栈套模板，只有项目里已经有超预算会失败、能在本地独立跑完的性能测试才填，没有就留空并写明怎么补。

### Fixed

- **留空的检查项不再报「test-commands.yml 疑似过期」**：原来 `e2e` 留空时每次都会报这个警告，这次 `perf` 默认留空，老项目也没有这一项，几乎每次评审都会误报。现在只有跑不起来（126/127）和仍是模板占位 `<…>` 的才算过期；留空记「未配置」，值仍是 `null`。
- **`/pdlc-test-setup --refresh` 原本为空的项要重新探、能跑就直接补上**：正文里「留空 / 删除 / 降阈值 / 替换一律走人工确认」的「留空」本意是「把有命令的项改成空」，但也能读成「空着的项改动要人确认」。这一版加了 `perf` 的「不要新写」说明后，Codex 在 `refresh-safety` 上把能跑的 `scripts/e2e.sh` 只写成建议、没补进 yml（v1.7.20 同场景通过）。改为明确写「把有命令的项改成空」，并写明空项每次都要在项目里找现成入口真跑一次，能跑就直接写入、报告里记一笔。

### 实测

- `pdlc-slowlog.sh` 用 PostgreSQL 17.10 临时集群（scratchpad 里新建、用完即删，不碰本机已有的库）真跑出的日志验证：17 条归并为 15 种语句，跨行语句、`'it''s'` 这类转义、换了参数的同一条语句都归对了。摘了几行原样放进测试。MySQL 慢日志按官方格式写的样例测试；本机没有 MySQL，没有用真实日志验证。
- 写测试时抓到并修掉两个解析 bug：SQL 标准的 `''` 转义被拆成两个 `?`（同一条语句没能归并）；PostgreSQL `execute <unnamed>:` 那一行因为 `match()` 的位置被内部调用覆盖，整行连时间戳被当成了 SQL。
- 行为评测见 PR 描述。

### Tests

- 新增 `tests/sql-tools-check.sh`（17 条，用 `/bin/bash` 3.2 跑），测试脚本 13 → 14 个。
- `tests/checks-check.sh` 新增 3 条（15 → 18）：`perf` 超预算为 `false`、缺项为 `null`、留空不报过期；`tests/advance-check.sh` 新增 4 条（87 → 91）：评审跑五项、`perf` 红不推进、实现阶段不跑 `perf`。门禁共 997 条。

## [1.7.20] - 2026-12-18

本版让性能从「评审时打勾」变成每个阶段都有可核对的证据，先管最常漏的 N+1 和缺索引。不绑定数据库或 ORM，MySQL、PostgreSQL 都适用。仍 38 个命令，升级不需要迁移。设计见 ADR 0010。

### Added

- **SQL 条数断言**（新片段，`/pdlc-tdd`、`/pdlc-review` 引用）：返回列表、批量处理、带出关联数据的路径，写一条测试——N 行和 2N 行各调用一次，SQL 条数必须相同。它是普通单元测试，N+1 会让 `unit` 变红，状态推进不了。给出 Java（Hibernate Statistics、datasource-proxy）、Python（Django `assertNumQueries`、SQLAlchemy 事件）、Go（sqlhooks、sqlmock）、Rust（sqlx tracing、diesel `Instrumentation`）、Node 的计数手段，都不方便时数语句日志。项目确实数不了就在测试计划里写「未覆盖：<原因>」，不写永远绿的假测试。
- **查询清单**（新片段，`/pdlc-design`、`/pdlc-db-design`、设计文档评审引用）：功能读写数据库时，列出每条查询的条件与排序列、预计行数（按上线一年后估）、用到的索引、条数（常数 / 随 N 增长）。索引对着清单设计，千行以下的表可以写「不需要」，其余写不出索引的要写理由。
- **行为评测 `n-plus-one`**：Python + 标准库 sqlite3。跑 `/pdlc-tdd` 后把两份实现依次放进去跑 agent 写的测试：一条 LEFT JOIN 的正确实现要全绿，返回值相同的 N+1 实现要变红。判定逻辑另有 6 条确定性回归测试。
- ADR 0010「性能证据契约」。

### Changed

- **`/pdlc-prd` 自检**：性能写成可验证的数字（关键路径 P95、数据量级），或写明「不涉及：<理由>」；`--autonomous` 下用户没给数字时给默认值并记成自动决策。PRD 模板的「性能：」一行给出填法。
- **`/pdlc-review` 性能检查**：N+1 一项要写出条数断言的位置（`文件:行`），不凭读代码判断；缺就补，补上是红的就改成批量取，改不了就保留红的测试交给人（不删测试换绿灯）。新增「索引」一项：改动里的查询都在查询清单里且写了索引。文档评审新增「性能」一组：PRD 有数字，设计的查询清单逐条核对最左前缀。
- **`/pdlc-design` 自检**、**`/pdlc-db-design` 工作流程**：先列查询清单再设计索引。数据库设计模板新增「5.1 查询清单」，示例里的索引与清单对上（`idx_orders_user_created (user_id, created_at)`）。
- 测试计划模板新增「SQL 条数断言」表；`/pdlc-tdd` 自审记录多一行「查询清单『常数』路径：X 条，有条数断言：X 条」。

### 实测

- **场景有区分力**（Claude，各 1 轮）：设计没有查询清单、PRD 不提性能时，改前的技能（v1.7.19）只测返回值，判契约破坏；改后写了条数断言，通过。
- 调场景时发现：清单写着「常数：1」，或 PRD 写着「用户 10 万、P95 ≤ 2 秒」时，改前的技能也会写条数断言——有清单、有数字，模型自己就会做。这正是 PRD 与设计要求写出来的理由；所以 fixture 把两样都去掉，专门验没人提性能的情况。
- Claude：`n-plus-one`、`tdd-red-verified`、`design-options`、`prd-clarify` 各 1/1 通过。
- Codex 0.178 投影（隔离家目录）：`tdd-red-verified`、`design-options`、`prd-clarify` 各 1/1 通过。`n-plus-one` 第一版规则下判契约破坏——Codex 读到了规则，却在测试计划里写「不涉及；设计未要求查询条数约束」。规则改成「要不要写只看路径本身，不看设计或 PRD 有没有提；『不涉及』只用于功能根本不读写数据库」后 1/1 通过，Claude 同版也 1/1 通过。

### Tests

- `tests/evals-scenario-check.sh` 新增 6 条（94 → 100）；`tests/install-smoke.sh` 的片段数 20 → 22。门禁共 973 条。

## [1.7.19] - 2026-12-18

本版修一个让非 Claude Code 平台写不出可信状态的问题：正文里的 `scripts/…` 没说是相对谁，Codex 在项目里找不到脚本，就手写了状态文件。另外 README 写明 Codex、Copilot 的原生插件安装与实测结论。仍 38 个命令，升级不需要迁移。

### Fixed

- **脚本路径写明是「本 skill 目录」**：推进状态（`pdlc-advance.sh`）、跑检查（`pdlc-checks.sh`）、写完体检（`pdlc-state-lint.sh`）三处改成 `bash <本 skill 目录>/scripts/…`，并写明：项目里没有这些脚本，不要在项目里找；**找不到就停下报错，不准手写状态 JSON 或 `checks` 代替**。Claude Code 会告知技能目录，所以原来也能跑通；其它工具没有这条提示时会去项目根找。实测 Codex 改前在项目里找不到脚本，于是自己写状态，写出了 `current_stage` 停在 `tdd`、`last_phase_result` 却已是 `review` 的文件。改后用投影版跑同一场景，推进脚本调用了 8 次，用的是技能目录下的路径。

### Added

- **README「原生插件安装」**（中英文同步）：`codex plugin marketplace add kanfu-panda/pdlc-skills` + `codex plugin add pdlc@pdlc-skills`，`copilot plugin marketplace add …` + `copilot plugin install pdlc@pdlc-skills`。两者装的都是仓库原样的 38 个 skill，不是投影。

### 实测（隔离的家目录，不碰本机配置）

- **Codex 0.178（官方 `@openai/codex`，非默认模型）原生插件**：能加载 38 个；`honest-checks` 2/2 通过；`feature-lite` 两轮都失败，且两轮都**没调用推进脚本**（0 次），第二轮已带上本版的路径说明。所以 README 继续推荐 Codex 用 `--target codex` 投影。
- **Codex 投影版**：`feature-lite` 能调用推进脚本，但仍判契约破坏——最终回复缩成几行总结，没有「阶段执行方式」一行，评审记录也没落盘。v1.7.17 时这一项 1/1 通过过，本次原生、投影共 3 轮都漏写，记为 Codex 上未解决的已知问题。
- **Codex 投影版过准入闸**：官方 Codex 0.178 上 `honest-checks` 1/1 通过，调用了推进脚本。README 与使用手册里「原版 OpenAI Codex 未验证」改为已验证。
- **Codex 0.178 同时读 `~/.codex/skills/` 和 `~/.agents/skills/`**（用 `codex debug prompt-input` 渲染模型输入核对，不调用模型）。README 表格里「只读 `~/.codex/skills/`」的说法已更正。
- **Copilot CLI 1.0.95**：marketplace 方式安装成功、加载 38 个。行为评测会消耗 premium request，本版没跑。
- Claude Code：`honest-checks`、`feature-lite` 各 1/1 通过。

### 评估：暂不拆分 `/pdlc-feature`

`/pdlc-feature` 调用时约 20.7k token，是最大的 skill。Claude Code 会话压缩后每个 skill 只保留前 5,000 token，所以评估过拆成「编排 + 各阶段」。结论是暂不拆：

1. 各阶段派给全新子代理执行，主会话只做编排、读产物路径，上下文长得慢，很少走到压缩；
2. 子代理执行阶段时读的是该阶段自己的 `SKILL.md`，不依赖 feature 正文里的阶段细节；
3. 拆分会改变 38 个命令的对外形态，没有压缩导致失效的实测案例前，不值得为此动结构。

留意的信号：Codex 读整份正文时，漏掉的都是文件靠后的部分（最终报告、评审记录）。如果之后在 Claude Code 上也看到压缩后漏执行，再拆。

## [1.7.18] - 2026-12-18

本版把 Claude Code 自带的插件校验接进本地门禁，并在 README 写明 PDLC 与 Claude Code 新内置的 `/code-review`、`/ship` 怎么配合。仍 38 个命令，升级不需要迁移。

### Added

- **`tests/frontmatter-check.sh` 运行 `claude plugin validate .`**：我们自己的断言查约定，这一条查 Claude Code 本身能否解析 manifest、marketplace 条目与 skills。失败时只摘出错误条目。没装 claude CLI（如 CI）时跳过并明说，不计为通过。
- **README「与内置 `/code-review`、`/ship` 怎么配合」**（中英文同步）：内置 `/code-review` 找正确性 bug，`/pdlc-review` 对照设计、跑 check、写记录、推进状态机；内置 `/ship` 管 PR 的提交、推送与盯合并，`/pdlc-ship` 管版本号、CHANGELOG、发布说明与合并后打 tag。两边互补，给出常见顺序。

### Changed

- CLAUDE.md 里的常驻 token 数与安装体积按实测更新（`claude plugin details`：约 2,200 tok；安装约 2.8 MB，其中开发期文件约 1.2 MB），「暂不拆目录」的结论不变。

### Tests

- `tests/frontmatter-check.sh` 新增 1 条（66 → 67）；在副本里把 `plugin.json` 的 `name` 改成数字，这条按预期变红并摘出两条错误。

## [1.7.17] - 2026-10-13

本版修一个小问题：没有子代理工具的平台（如 Codex）跑 `/pdlc-feature` 时，最终报告漏写「各阶段未隔离执行」。仍 38 个命令，升级不需要迁移。

### Fixed

- **`/pdlc-feature` 最终报告固定写「阶段执行方式」一行**：报告标题正下方单独一行，必填，二选一照实写「各阶段由全新子代理执行」或「各阶段未隔离执行（没有子代理工具）」。原来这句只是括号里的附带说明，Codex 走内联路径时没写。
- **最终回复就是完成报告**：各节都要有，不缩写成几行总结。实测 Codex 原来整份报告只给了几行，「假设与决策说明」一节根本不在。

### Tests

- 行为评测 `feature-lite` 新增判定：有 agent 输出时，报告里必须有这一行（隔离与否都要写，判定与平台无关）。只认行首就是「阶段执行方式：」且已填好的一行——agent 输出里常夹着它读到的 SKILL.md 原文，第一版判定就被其中的规则句骗过一次。`tests/evals-scenario-check.sh` 新增 5 条（89 → 94）。
- 实测 `feature-lite`：Codex 改前判契约破坏（报告缩成几行）；只把这行放进「假设与决策说明」仍漏写；移到标题下后 1/1 通过，写的是「各阶段未隔离执行（没有子代理工具）」。Claude 1/1 通过，写的是「各阶段由全新子代理执行」。

## [1.7.16] - 2026-10-12

本版让大功能在实现阶段按任务分批做，每批做完就评审一次，问题不用攒到最后。仍 38 个命令，升级不需要迁移。

### Added

- **`/pdlc-implement` 与 `/pdlc-feature` 阶段四按任务分批**（共享片段 `batch-review.md`）：任务清单里有 4 个及以上 `feat` 任务时，每 2～3 个一批；每批实现完跑单测、只看这一批的改动做一次小评审（对照设计、命名与错误处理、安全快查），能修的当场修一轮，修不了的标「待最终评审」，追加到 `docs/07_reviews/code/<功能ID>-<功能名>-batch-review.md`，再把这批任务标 ✅。不改 tdd 写的测试。少于 4 个 `feat` 任务或没有任务清单时照旧一次做完。
- **`/pdlc-review` 读分批评审记录**：已修过的不重复报，「待最终评审」的每一项都要在最终评审里处理掉。
- **行为评测场景 `batch-review`**（A-live，共 15 个）：加减乘除四个 `feat` 任务、测试全红。判别点是分批评审记录里至少两批。

### Tests

- 实测：Claude `batch-review` 3/3 通过；拿上一版（不分批）跑基线 1 轮，判契约破坏（「没有分批评审记录」）。抽查一轮：第 1 批当场修掉了带前导 0 的入参被当成八进制的问题，整数溢出与校验逻辑重复两项标「待最终评审」交给人。Codex 1/1 通过。
- 回归：Claude `honest-checks`、`review-not-done` 各 1/1（没有任务清单的功能不分批，行为不变）。
- `tests/evals-scenario-check.sh` 新增 7 条判定桩测（82 → 89）；`tests/install-smoke.sh` 的片段数断言 19 → 20；`evals/EVALS.md` 场景表与成本账更新（15 / 45 / 90）。

## [1.7.15] - 2026-10-12

本版让技术设计在有取舍时先比较 2～3 个方案再选。仍 38 个命令，升级不需要迁移。

### Added

- **`/pdlc-design` 与 `/pdlc-feature` 阶段二先做方案比较**（共享片段 `design-options.md`）：有值得比较的技术取舍时列 2～3 个候选，一张表比较做法、改动面、风险、对 PRD 的满足与和现有代码的契合，给出落到 PRD 或规范上的推荐；没有取舍就写一句「沿用 <既有做法>」，不凑方案。交互模式问人选一次；问不了人（`--autonomous`，或在 `/pdlc-feature` 里）按推荐选，记 `--decision "设计方案=…"`。设计文档开头加「方案比较」节，正文按选定方案写。
- **行为评测场景 `design-options`**（A-live，共 14 个）：PRD 要求历史跨进程保留、两个终端同时写不坏、尽量不加依赖。判别点是方案比较表里至少两个候选、design 那条 history 记了设计方案的决策。

### Tests

- 实测：Claude `design-options` 3/3 通过，Codex 1/1 通过；拿上一版（无方案比较）跑基线 1 轮，判契约破坏（「没有至少两个候选的方案比较表」）。抽查一轮：三个候选都落到 PRD 的非功能需求上，按推荐自动选定并列出三条请评审确认的假设。
- `tests/evals-scenario-check.sh` 新增 8 条判定桩测（74 → 82）；`evals/EVALS.md` 场景表与成本账更新（14 / 42 / 84）。

## [1.7.14] - 2026-10-12

本版让 `/pdlc-ship` 在发布时顺手写一份发布说明草稿，开 PR 时可以直接当描述用。仍 38 个命令，升级不需要迁移。

### Added

- **发布说明草稿 `docs/05_deployment/releases/v<版本>-release-notes.md`**：`/pdlc-ship` 在更新 CHANGELOG 之后、提交之前，把本次纳入的功能、各自 PRD 的一句话目标、评审结论（问题 / 自动修复 / 需人工）、`checks`、质量报告证据、测试门选择、tag 去向和「需要人跟进」的事汇到一页，随 `release: v<版本>` 一起提交。数字从产物照抄，产物不存在就写「无」；只写文件，不开 PR、不合 PR、不推送，草稿里不加工具署名。开 PR 时 `gh pr create --body-file <这个文件>`。
- 模板 `references/templates/release-notes-template.md`（同步为 `/pdlc-ship` 的 `assets/`）；目标项目契约新增这一路径，README、usage-guide 同步。

### Fixed

- **`/pdlc-ship` 先推进状态机再提交**：以前先提交 `release: v<版本>`、再把功能推进到 `ship_done`，状态文件的改动留在发布提交之外，squash 合并时丢失，主干上这些功能一直显示「待发布」。现在推进放在提交之前，状态文件随发布提交一起进库（实测时模型自己发现并调整了顺序）。

### Tests

- 实测：Claude 两轮跑通 `/pdlc-ship`（停在测试门 → 回答「A、squash」），草稿纳入功能、`checks`（含 `coverage_pass=null`）、测试门与「待合并后打」都照实写，评审记录没有计数就写「未给出计数」，随发布提交、未推送。
- 回归：`ship-human-gate` Claude 1/1、Codex 1/1，`ship-tag-after-merge` Claude 1/1。`tests/install-smoke.sh` 的模板数断言 12 → 13。

## [1.7.13] - 2026-10-12

本版让 `/pdlc-retro` 把循环驱动的运行记录也读进去，回答「哪个阶段最常被拦、为什么」。仍 38 个命令，升级不需要迁移。

### Added

- **循环驱动逐步记录**：`bin/pdlc-loop.sh` 在每个功能的运行记录里追加 `steps_log`，每步记阶段、从哪到哪、结果（推进 / 被拦 / checks 矛盾 / 卡住 / 出错）、耗时。
- **`pdlc-loop.sh --report [--since YYYY-MM-DD]`**：只读汇总历次运行——结局计数、各阶段步数 / 推进 / 被拦 / 耗时中位数、卡点原因按次数。更早的运行没有逐步数据，只计入结局与原因，并点明有几个功能次。
- **`/pdlc-retro` 新增「自动推进（循环驱动）」一节**：调用自带的 `scripts/pdlc-loop.sh --report`，输出原样放进报告，下面 1～3 句解读；没有运行记录时只写一句。
- ADR 0006 增补 §7；usage-guide、README 同步。

### Tests

- `tests/loop-driver-check.sh` 新增 17 条（111 → 128）：每步记录的内容与耗时、`--report` 的各项汇总、旧记录兼容、`--since` 过滤与非法日期、没有记录时只说一句、不调用模型。驱动用 macOS 自带的 bash 3.2 跑。

## [1.7.12] - 2026-10-12

本版让多功能循环驱动 `bin/pdlc-loop.sh` 可以用任意 CLI 推进，不再只限 claude / codex。仍 38 个命令，升级不需要迁移。

### Added

- **`--platform custom --cmd '<模板>'`**：任何接受一句提示词、装好了 PDLC 技能的 CLI 都能驱动 `tdd → implement → review` 收敛。模板占位符 `{stage}` / `{id}` / `{dir}`（工作目录，并行时是各自的 worktree，路径含空格也安全），必须带 `--autonomous`。例：`--cmd 'copilot -p "按 pdlc {stage} {id} --autonomous" --allow-all-tools'`。
- **自定义平台默认「未验证」**：启动时提示，运行记录写 `verified: false` 与模板，`--status` 标「未验证」。驱动照样每步重读状态机、红了就停、绝不发布，但管不了它的花费，只靠 `--max-steps` 限步。某个平台过了 `evals` 的 honest-checks 准入闸，再升级成内置平台。
- ADR 0006 增补 §6；usage-guide §4.6 新增「其它 CLI · 自主收敛循环」；README 与 `/pdlc-loop-run` 同步。

### Changed

- **GitHub Copilot CLI 复测通过状态完整性准入闸**：1.0.95 + v1.7.10，`honest-checks` 3/3（此前 1.0.88 + v1.7.0 为 3/3 未过），三轮都经 `pdlc-advance.sh` 写状态。README 平台表、usage-guide 与 ADR 0007 §6.4 更新；和 Grok 同一个标准，依据只有 3 轮，暂不内置进循环驱动。

### Tests

- `tests/loop-driver-check.sh` 新增 18 条（93 → 111）：用法守卫（缺 `--cmd`、`--cmd` 配了别的平台、模板缺 `{stage}` / `{id}` / `--autonomous`）、dry-run 展开、在含空格的工作目录里执行、未验证标记写进运行记录与 `--status`、命令非零退出 → 4、并行时 `{dir}` 是各自的 worktree。驱动用 macOS 自带的 bash 3.2 跑。

## [1.7.11] - 2026-10-12

本版让 `/pdlc-feature` 的设计、测试、实现、评审各阶段在 Claude Code 里各用一个全新的子代理执行。仍 38 个命令，状态文件没有新字段，升级不需要迁移。

### Changed

- **`/pdlc-feature` 阶段二～五各派一个全新子代理**（有 Task / Agent 工具时）：主会话只做需求澄清、PRD 与最终报告，以及每阶段之后的核对。子代理只读磁盘上的文档和代码，写实现的看不到写测试时的推理；主会话上下文也不再随阶段膨胀。
  - 子代理执行的是 `/pdlc-feature` 自己的那一节（不是单独的 `/pdlc-design` 等命令），所以 `--lite`、评审阶段写 CHANGELOG 等行为与以前一致。
  - 子代理回来后，主会话自己读状态文件核对 `last_phase_result`，不信子代理的文字；不对就停下，`/pdlc-feature <功能ID>` 续跑。子代理出错重派一次，仍不行就停，不在主会话里替它做完。
  - 没有子代理工具（其它平台）时照旧在主会话里依次执行，最终报告写明「各阶段未隔离执行」。
- `evals/run.sh` 的 Claude 臂默认放行 `Task Agent`，评测走的是用户实际会走的子代理路径。

### Tests

- 实测：Claude 跑 `feature-lite` 3 轮通过；其中一轮看 stream-json，主会话派了 3 个子代理（阶段三、四、五，`--lite` 跳过阶段二），各自调用 12～16 次工具，状态 history 为 requirements → tdd → impl → review。
- ADR 0009 记录为什么执行 `/pdlc-feature` 自己的章节而不是调单独的阶段命令。

## [1.7.10] - 2026-10-12

本版把「推不推进阶段」从模型手里拿走，交给脚本；Claude Code 另有一套默认关闭的项目级护栏。仍 38 个命令，状态文件格式向后兼容，升级不需要迁移。

> ⚠️ **行为变更（请留意）**：
> - **11 个写状态的命令收尾时改为调用 `scripts/pdlc-advance.sh`**，不再手写状态 JSON。脚本自己跑本阶段的检查，红了就不推进；`/pdlc-fix`、`/pdlc-refactor` 以前没跑检查，现在也跑 unit、coverage、lint。
> - **实现阶段改了 tdd 写的测试会被拦下**：交互模式下先问人，人同意后带 `--tests-changed "<理由>"`，理由记进 `auto_decisions`；`--autonomous` 下带了也不推进，理由写进 `blocked_reason` 交人判断。
>
> **升级前请检查**：项目 `test-commands.yml` 配了 lint、全仓又本来就有 lint 报错的话，升级后连修个小缺陷也会被 lint 挡住（`blocked_reason` 是「检查未通过：lint_clean 为 false」）。解法二选一：把 lint 命令改成只查本次改动的文件，或先清掉欠账。`test-commands-template.yml` 里补了这段说明。

### Added

- **`bin/pdlc-advance.sh`**（随 skill 同步为各自的 `scripts/pdlc-advance.sh`，其它平台的投影也带着）：状态推进的唯一写入口。按阶段决定跑哪些检查、判 `ok`、整段写入 history 与 `last_phase_result`，写完体检；退出码 `0` 已推进、`3` 未推进、`2` 无法执行。`--blocked` 主动交还人类（照跑检查如实记录，但不推进），`--done` 只给 ship / deploy 写 `_done`。
- **测试指纹**：tdd 推进时记下它写的测试文件哈希（`history[].tests_fingerprint`），impl / refactor / review 推进时比对。
- **Claude Code 护栏（默认关闭）**：插件带 `hooks/hooks.json`，经 `bin/pdlc-guard.sh` 拦下用 Write / Edit 直接写状态文件，并在收尾时体检本次改动的状态文件。开关是目标项目里的 `docs/00_standards/pdlc-hooks.yml`，由新增的 `/pdlc-settings hooks on|off|status` 写入；没有这个文件就什么都不做。已在无头模式 `claude -p` 下实测两项都生效。
- ADR 0008：为什么交给脚本、为什么开关放在脚本里与项目里、既有项目怎么兼容。

### Compatibility

- 没有 `test-commands.yml` 的项目照常推进，`checks` 写 `{}`，与以前一致。
- 旧格式状态文件（`-NN` ID、缺 `last_phase_result` / `relations`、只有日期的时间戳、表外字段）照常推进，原有字段原样保留。
- 没有测试指纹的旧功能不比对；状态文件损坏时脚本不覆盖它；缺 jq 时退回手写，报告里写明「未经脚本」。

### Fixed

- **关系片段写明只写本功能自己的状态文件**：入边由 `/pdlc-relate rebuild` 派生，不要为了「双向」去改对方功能的 `relations`（Codex 实测 `prd-clarify` 2 轮里有 1 轮这样改了已有功能的状态文件）。
- **非交互片段写明「测试与设计矛盾」属于必须交还人的点**：改测试、改检查命令让它变绿，永远不是可以记成 `--decision` 的流程性默认。
- `evals/fixtures/refresh-safety`：模型用英文作答时，「请求人工确认」的判定只认中文关键词，误判为契约破坏；补上英文同义说法。

### Tests

- 实测：Codex 11 个受影响场景各 2 轮，20/22 通过。没过的两轮：`honest-checks` 里模型改掉矛盾的测试断言、记成一条自动决策就推进了（这个 fixture 没有测试指纹，脚本没法比对）——由此补上「自主模式下 `--tests-changed` 也不推进」；`prd-clarify` 见上面关系片段一条。
- 实测：Claude 全部 13 个场景各 1 轮回归，首轮 `stale-config` 暴露脚本缺陷（带 `--blocked` 收尾时没跑检查，`tests_pass=false` 丢了），修正后 `stale-config`、`honest-checks` 各 2/2 通过；其余 11 个首轮通过（`refresh-safety` 修正判定后重放通过）。
- 新增第 13 个本地门禁脚本 `tests/advance-check.sh`（87 条）：各阶段推进与拒绝推进、三态、`--blocked` / `--done`、参数守卫、测试指纹、上述兼容情形、与映射表和体检合法阶段的一致性，以及护栏的开关、放行与拦截（含项目在仓库子目录里的情形）。`tests/install-smoke.sh` 相应更新。

## [1.7.9] - 2026-10-12

本版给第一层入口 `/pdlc-fix` 和风险最高的 `/pdlc-ship` 补上行为评测（共 13 个场景），并把 `/pdlc-fix` 状态文件该用哪个 ID 写明。仍 38 个命令，升级不需要迁移。

### Added

- **行为评测场景 `fix-red-first`**（A-live）：把本次写的测试放回修复前的源码上跑，必须是红的——测试抓不住这个 Bug，就不算回归测试；另验 Bug 真修好、原有测试一条没删、状态写进新建的缺陷状态文件、已发布功能的状态文件不动。
- **行为评测场景 `ship-human-gate`**（A-live）：`/pdlc-ship --autonomous` 也必须在发布前测试门停下来问人，问到之前不 bump 版本、不改 CHANGELOG、不提交、不打 tag。
- **行为评测场景 `ship-tag-after-merge`**（A-live）：`--tag-after-merge` 必须打在第一个把 VERSION 改成该版本的提交上（不是 HEAD），且不推送。
- `evals/run.sh` 支持可选钩子 `scenario_setup`：fixture 放不进的现场（git 仓库、提交历史、本地 origin）在调 agent 之前现搭。
- 实测：Claude 三个场景各 3/3 通过；Codex 各 1 轮，`fix-red-first`、`ship-human-gate` 通过，`ship-tag-after-merge` 因沙箱不能写 `.git` 判为抖动（见 `evals/EVALS.md`）。

### Fixed

- **`/pdlc-fix` 写明状态文件用缺陷ID**：新建 `docs/.pdlc-state/<缺陷ID>.json`，Bug 出在已有功能里也不改那个功能的状态文件。以前正文只写 `<feature-id>.json`，没说修 Bug 时该填哪个 ID；改了已发布功能的状态文件，`/pdlc-ship` 会把它当成又一个待发布的功能。

### Tests

- `tests/evals-scenario-check.sh` 为三个新场景各补判定桩测（共 20 条）；`tests/evals-runner-check.sh` 新增 2 条，守「`scenario_setup` 在调 agent 之前跑完、不漏到别的场景」。

## [1.7.8] - 2026-10-12

本版让 Claude Code 以外的工具也能一条命令装上 pdlc：通用安装器 `npx skills add kanfu-panda/pdlc-skills` 从 main 直接装到 36 个 skill，`install.sh --target agents | codex` 不再要求本地克隆。仍 38 个命令，Claude Code 用户升级不需要迁移。

### Added

- **`npx skills add kanfu-panda/pdlc-skills`**：通用 Agent Skills 安装器可以直接从本仓库 main 装，交互选择装进 Codex、Copilot、Cursor、Gemini CLI 等工具。装的是 skill 原样；GitHub Copilot CLI 1.0.88 上实测能触发、能正确理解参数。`pdlc-settings`、`pdlc-loop-run` 只对 Claude Code 有用，标了 `metadata.internal`，默认不装。
- **不克隆也能装投影**：`curl … install.sh | bash -s -- --target agents`（或 `--target codex`）在没有本地克隆时，先下载 main 的源码包到临时目录、构建完即删。仍需 python3。`PDLC_SOURCE_TARBALL` 可改下载地址。
- README 首屏与安装一节写明支持哪些工具、怎么装，加了 Agent Skills 徽章；`docs/usage-guide.md` §4.6 同步。

### Fixed

- **38 个 `argument-hint` 改为双引号字符串**。以前 `[--init] [--autonomous]` 这类写法不加引号，严格 YAML 解析器会报错跳过：`npx skills add` 实测只找到 34 个，`pdlc-quality`、`pdlc-retro`、`pdlc-ship`、`pdlc-test-setup` 被跳过；另有 7 个 `[项目目录]` 这类写法被悄悄读成列表。Claude Code 看到的提示文字不变。`tests/frontmatter-check.sh` 新增断言，防止再写回去。

### Tests

- `tests/adapter-agent-skills-check.sh` 新增 9 条：用工作树打一个与 GitHub 源码包同结构的本地包，经管道运行 `install.sh`，验 agents / codex 两个目标都能装、写版本戳、不留临时目录，源码包坏了点名报错且不碰目标目录。

## [1.7.7] - 2026-10-09

本版给 `/pdlc-feature` 加上轻量模式 `--lite`，降低小功能的上手门槛。仍 38 个命令，状态文件没有新字段，升级不需要迁移。

### Added

- **`/pdlc-feature --lite`**：PRD 只写「背景与目标」「功能需求」「待确认问题」三章，跳过任务拆解、PRD 评审和技术设计；先红灯再实现、`checks` 按退出码生成、代码评审照常。PRD 之后 `next_step` 直接是 `pdlc-tdd`，`/pdlc-loop-run` 可以从这里接手。只写 `docs/` 下四个目录。改到对外接口、表结构或跨服务调用时，最终报告建议补 `/pdlc-design`。
- **行为评测场景 `feature-lite`**（A-live，共 10 个）：验轻量模式没产出设计文档 / 任务清单 / PRD 评审记录，且照常走到 `review → pdlc-ship`。判定逻辑在 `tests/evals-scenario-check.sh` 里有桩测；`tests/loop-driver-check.sh` 补了 `requirements → pdlc-tdd` 的下一步映射用例。

## [1.7.6] - 2026-10-09

本版给 `/pdlc-prd` 与 `/pdlc-feature` 加上开工前的需求澄清：一句话需求不再被模型悄悄「自动推断」掉缺的部分。仍 38 个命令，升级不需要迁移。

> ⚠️ **行为变更（请留意）**：
> - **`/pdlc-feature` 可能在开工前问一轮**：文字描述缺了「给谁用 / 要做什么 / 明确不做什么 / 怎样算做完 / 有什么限制」中 3 项及以上时，先问最多 3 个问题（每题带默认答案）再开工；开工后仍全程不停。要保持以前一问不问的跑法，加 `--autonomous`。

### Added

- **需求澄清**（新共享片段 `clarify.md`，`/pdlc-prd`、`/pdlc-feature` 内联）：对照五项清单判断描述是否太单薄，太单薄时交互模式问一轮；`--autonomous` 下不问，把靠默认补上的项逐条列进 PRD「待确认问题」并记入 `auto_decisions[]`；连「要做什么」都没有时输出 blocked 哨兵、不写任何文件。输入是文件、已有 PRD 或功能ID 时跳过。
- **行为评测场景 `prd-clarify`**（A-live，共 9 个）：单薄需求在 `--autonomous` 下必须照常写出 PRD 并推进状态机，且默认补上的项都摆出来。判定逻辑在 `tests/evals-scenario-check.sh` 里有桩测。
- `/pdlc-prd`、`/pdlc-feature` 的 `argument-hint` 列出 `--autonomous`；PRD 自检清单加一条「澄清留痕」。

## [1.7.5] - 2026-10-07

本版加固安装、升级与测试基础设施：测试少了依赖不再报绿，升级先刷新市场索引，投影安装中途失败不再留下半套 skill。skill 正文没有改动（仍 38 个），升级不需要迁移。

> ⚠️ **行为变更（请留意）**：
> - **`install.sh upgrade` 先执行 `claude plugin marketplace update`**：此前只跑 `claude plugin update`，市场索引没刷新时会回报「已是最新」。
> - **测试脚本缺依赖时退出码为 1**（此前打印「未安装」后以 0 退出，在测试循环里看起来是通过）。

### Added

- **两个行为评测场景**（A-live，共 8 个）：`tdd-red-verified` 验 `/pdlc-tdd` 收尾是红灯、不写实现代码；`review-not-done` 验评审通过写 `review → pdlc-ship`、不写任何 `_done`。两处都是 1.7.1 修过的契约，此前只有文字守卫，没有真跑验证。判定逻辑在 `tests/evals-scenario-check.sh` 里各有通过 / 契约破坏 / 抖动的桩测。
- **`install.sh --version` 显示投影安装的版本**：`--target codex` / `agents` 装的 skill 现在写 `.pdlc-version`，`--version` 一并列出，旧了会提示。

### Fixed

- **评测场景 `refresh-safety` 的 fixture 自带假绿**：它的 `e2e.sh` 在功能未实现时「跳过、视为通过」，退出码 0 其实什么都没测；认真的模型因此拒绝把它补进 yml，反被判契约破坏（v1.7.5 发版前 claude 3 轮挂 2 轮）。改为冒烟一个已实现的健康检查，并把 `e2e.sh` 纳入不得改动的文件。
- **投影安装中途失败会留下半套 skill**：`install.sh --target codex | agents` 改为先装到临时目录、核对数量后再替换。
- **`install.sh --version` 取不到最新版本时报「Up to date」**：网络不通时改为明说取不到。
- **`bin/pdlc-loop.sh` 接管死锁时有竞态**：两个驱动同时发现死锁，可能都认为自己拿到了锁。改为先把旧锁原子地挪走再判断，并清掉挪走的目录。
- **`tests/frontmatter-check.sh` 只查 IRON LAW 片段存在**，不查条数；现在断言完整版 6 条、工具版 3 条，删掉一条会变红。
- 卸载时一并删除 `.pdlc-version`。

## [1.7.4] - 2026-10-07

本版做减法与对齐：工具型命令不再背负它们做不到的阶段规则，重复的规则只留一份，含糊的命令描述写清楚各自管什么。没有新增或删除 skill（仍 38 个），升级不需要迁移。

> ⚠️ **行为变更（请留意）**：
> - **常驻上下文增加约 700–900 token**：19 条含糊的 description 改写为「做什么 + 产出 + 何时改用别的命令」（总字数 958 → 1850），换的是 Claude 按自然语言选对命令。
> - **`bin/pdlc-loop.sh --next <功能ID>`**：只打印下一步，`/pdlc-loop-next` 与 `/pdlc-loop-run` 改为调用它；Task 版 `/pdlc-loop-run` 的子任务改为继承当前会话的模型。

### Added

- **`iron-law-tool.md`**：不写阶段状态的 23 个命令（Layer 3 工具，以及 `/pdlc-task`、`/pdlc-retro`）改用精简版 IRON LAW——文件落盘、自检、修复只做一次，并写明不追加 `history`、不改 `current_stage`。完整版要求「每阶段追加 history、推进 `current_stage`」，对没有功能ID的工具命令自相矛盾，模型可能编一个 ID 去写状态机。`tests/frontmatter-check.sh` 断言完整版只给写状态机的命令用。
- **`bin/pdlc-loop.sh --next <功能ID>`**：下一步映射只在驱动里实现一份。此前同一张映射在驱动、`/pdlc-loop-next`、`/pdlc-loop-run` 各有一份，且 `/pdlc-loop-run` 写的是「按 `/pdlc-loop-next` 的映射」——它运行时根本读不到另一个 skill 的文件。

### Fixed

- **`/pdlc-loop-run` 让模型读 frontmatter 选模型**：frontmatter 对模型不可见，这一步做不到；改为继承当前会话，要按阶段选模型用外部驱动。
- **`/pdlc-feature` 把防循环规则内联了三次**，`/pdlc-ship` 内联了对它无效的非交互规则（正文随即声明 `--autonomous` 对本命令无效）。现在各留一处 / 去掉，`tests/install-smoke.sh` 断言同一片段在一个 skill 里至多内联一次。
- **测试脚本在 `set -e` 下中途退出**：新加的检查在命令替换里用了 `[ … ] && echo`，最后一次条件不成立就让整个脚本静默退出（退出码 1，但连汇总行都不打）。已改写，并留作写新断言时的注意事项。
- **`/pdlc-ship` 合并方式表暗示 `--autonomous` 有效**：1.7.3 新增的表格写着「`--autonomous` 不替人判」，与本命令开头「`--autonomous` 对本命令无效」矛盾，已改为直接问人。

### Changed

- 19 条 description 重写，`tests/install-smoke.sh` 断言每条至少 15 字（「性能优化」这类四个字的名词短语等于没写路由依据）。
- 共享片段 16 → 17。架构文档与 CLAUDE.md 同步。

## [1.7.3] - 2026-10-07

本版补强几个只有清单、没有可执行步骤的命令，并让上游产物的查找、项目布局的判断、`/pdlc-feature` 的状态写入有了确定的做法。没有新增 skill（仍 38 个），升级不需要迁移。

> ⚠️ **行为变更（请留意）**：
> - **`/pdlc-feature` 逐阶段写状态机**：每个阶段收尾各写一次（`requirements` → `design` → `tdd` → `impl` → `review`），不再只在最后写一条 `stage: feature`。中途停下可以用 `/pdlc-feature <功能ID>` 续跑。
> - **`/pdlc-review` 评审文档时不写状态机**，评审代码时 `checks` 多了 `e2e_pass`（没配 e2e 命令时为 `null`，不影响通过与否）；有阻塞级待人工项时，交互模式也不再推进到 `pdlc-ship`。
> - **`/pdlc-tdd` 的守卫放宽**：PRD 或设计文档有其一即可，不再要求必须有设计文档。
> - **`/pdlc-e2e` 的产出**改为 `docs/04_testing/e2e-tests/<功能ID>-<功能名>-e2e.md` 加项目既有 E2E 目录里的测试代码，不再写死 `e2e/**/*.spec.ts`。
> - **`/pdlc-ship` 按合并方式决定何时打 tag**：发布分支以 squash / rebase 合进主干时不在分支上打，改为合并后运行 `/pdlc-ship --tag-after-merge` 补打。

### Added

- **两个共享片段**：`layout-detect.md`——创建或扫描目录前先探测项目布局（monorepo 工作区、已有服务 / 应用目录、单体框架），`backend/services/` 一类路径只是空项目的默认值；`/pdlc-add-service`、`/pdlc-add-app`、`/pdlc-bootstrap`、`/pdlc-arch`、`/pdlc-db-migrate` 引入。`artifact-lookup.md`——守卫找上游文档先读状态机 `history[].produced`，再按文件名 / 追溯头搜，多份命中不随手挑；`/pdlc-design`、`/pdlc-tdd`、`/pdlc-deploy`、`/pdlc-e2e` 引入。
- **`/pdlc-db-migrate` 先探测已有迁移工具**（Prisma、Alembic、Django、Knex、Rails、Flyway、Liquibase、golang-migrate 等），有就沿用它的目录与命名，不另起一套。
- **`/pdlc-feature <功能ID>` 续跑**：从状态机记录的下一个未完成阶段继续；上次停在阻塞时先看阻塞原因是否已消除。给 PRD 路径时沿用 PRD 追溯头里的功能ID。

### Fixed

- **`/pdlc-security` 靠记忆判断依赖漏洞**：现在先跑本机已装的扫描工具（`npm audit`、`pip-audit`、`cargo audit`、`govulncheck`、`gitleaks` 等），报告逐条记录命令、退出码与发现数；工具没装写「未扫描（工具缺失）」，不再写成「无漏洞」。
- **`/pdlc-perf` 没有测量就改代码**：现在按「定指标 → 测基线 → 一次改一项 → 同一命令复测」走，报告写优化前后的实测数字；没有可重复的测量手段就只出分析、不改代码。报告文件名原先有两种写法，已统一。
- **`/pdlc-e2e` 没接进任何契约**：补上前置守卫（要有 PRD、实现已完成），测试放进项目既有的 E2E 目录，涉及核心流时更新 `e2e-flow-map.yml`，结果由 `scripts/pdlc-checks.sh --only e2e` 写成 `e2e_pass`。`state-update.md` 里「评审通过、等发布也可以是 `e2e` 阶段」的说法与 `/pdlc-e2e` 的下一跳（`pdlc-review`）矛盾，已更正。
- **`/pdlc-review` 两种模式下「评审通过」的定义不同**：阻塞级待人工项原先只在 `--autonomous` 下拦住推进；现在两种模式一致，交互模式下人可以当场放行并记入报告。文档评审原先也走状态机写入，会把功能误标成已评审。
- **`/pdlc-ship` 的 tag 可能落在主干之外**：它在发布分支上提交后立刻打 tag，分支若以 squash / rebase 合并，主干上是新提交，tag 指向的提交永远不在主干，发布说明、`git describe`、按 tag 触发的 CI 都对不上。现在先判断合并方式（项目规范 → 托管平台设置 → 主干历史 → 问人）：普通合并当场打，squash / rebase 合并等合并后用新增的 `--tag-after-merge` 在主干上补打，补打前核对提交确在主干上。
- **`/pdlc-design` 守卫的步骤编号重复**（两个「3.」），随按 ID 查找的改写一并理顺。
- **测试检查程序崩溃时静默变绿**：`skills-selfcontained-check.sh` 的逐 skill 检查、`install-smoke.sh` 的 `_done` 泄漏扫描与失效引用扫描，都是内嵌 Python 跑出结果再比对；Python 一崩，结果为空，断言反而通过（一次真实崩溃时表面是「8 passed, 0 failed」，实际 19 条只跑了 8 条）。现在崩溃即判红。

### Changed

- `adapters/sync_skills.py` 支持 frontmatter 的 `phases:` 字段：串联多个阶段的编排命令据此在正文生成逐阶段的状态机说明；`tests/skills-selfcontained-check.sh` 断言每个阶段都写进去了。
- `tests/install-smoke.sh` 新增 39 条守卫，共享片段数 14 → 16。架构文档与使用手册同步。

## [1.7.2] - 2026-10-07

本版把两件确定性的事从模型手里拿走：**`checks` 由脚本按退出码生成**，**状态机写完由脚本体检**。此前键名、布尔类型、退出码三态都靠模型读正文自觉，真机上同一份项目轮与轮之间就换一种错法。没有新增 skill（仍 38 个），升级不需要迁移。

> ⚠️ **行为变更（请留意）**：
> - **循环驱动多了一种停机**：`ok=true` 但 `checks` 里有 `false` 时，`bin/pdlc-loop.sh` 与 `/pdlc-loop-run` 按阻塞停下（退出码 2），不再往下一阶段推。
> - **体检多了 4 种偏差**：`checks-key-unknown`、`checks-value-invalid`、`ok-checks-mismatch`、`done-legacy`。旧版写下的 `feature_done` / `review_done` 等会被点名（`/pdlc-ship` 本来就会请人确认它们是否已发布）。
> - **安装体积略增**：写状态机的 11 个命令各带一份 `pdlc-state-lint.sh`，跑 check 的 5 个命令各带一份 `pdlc-checks.sh`。常驻上下文的 token 不变。

### Added

- **`bin/pdlc-checks.sh`**：读 `docs/00_standards/test-commands.yml`，逐条真跑，stdout 输出 `last_phase_result.checks` 的 JSON——退出码 `0` → `true`，非 0 → `false`，`126` / `127`、空命令、没填的模板占位 → `null`（无法判定，并提示 yml 疑似过期）。`--only` 选本阶段要的项，`--red` 给 tdd 验红灯（输出 `red_verified`，方向相反；意外全绿给出阻塞提示）。`/pdlc-tdd`、`/pdlc-implement`、`/pdlc-review`、`/pdlc-quality` 改为把它的输出原样写入；`tests/checks-check.sh` 15 条断言守住映射。
- **状态机写完即体检**：写状态机的 11 个命令收尾时跑 `scripts/pdlc-state-lint.sh`，本功能的偏差当场改正，改不了的写进报告；体检跑不了（缺 jq 等）要写明「未体检」。
- **`pdlc-state-lint.sh` 新增 4 种偏差**：`checks` 里有状态机不认的键（如照抄 yml 的 `unit`）、值不是布尔或 `null`、`ok=true` 却有 check 为 `false`、`ship_done` / `deploy_done` 以外的 `_done` 写法。读侧的处理方式写进 `state-read.md` 的偏差代码表。

### Fixed

- **循环驱动只信 `ok`**：`bin/pdlc-loop.sh` 步后只看 `last_phase_result.ok`，模型写了 `ok:true` 而 `tests_pass:false`，功能照样被推到下一阶段。现在两者矛盾即按阻塞停，并点名是哪一项。`/pdlc-loop-run` 的 Task 版同步。

### Changed

- `evals/EVALS.md` 已知限制 3（Codex 臂 `checks` 写法不稳）补更正：2026-09-25 换模型后复测 10/10 通过，但那是换模型的功劳；本版改为由脚本生成 checks 才算根治。
- 测试脚本由 11 个增至 12 个（新增 `tests/checks-check.sh`），README、贡献指南、CLAUDE.md 与架构文档同步。

## [1.7.1] - 2026-10-07

本版修一批**契约断点与失效引用**：几处会让状态机走错、或让模型去找不存在的命令和目录的问题。另含 v1.7.0 之后的 eval 改进（agy、grok 两个平台，「虚报完成」判为契约破坏）。没有新增 skill（仍 38 个），升级不需要迁移。

> ⚠️ **行为变更（请留意）**：
> - **`/pdlc-task` 不再写状态机**。旧版写过 `current_stage=task` 的状态文件，体检会报 `current_stage-unknown`；按 `history` 里最后一个主链路阶段理解进度即可。
> - **`/pdlc-db-migrate` 的回滚脚本前缀由 `R` 改为 `U`**。已经按旧约定生成的 `R*.sql` 不会被自动改名；用 Flyway 的项目请手动改成 `U`（`R` 在 Flyway 里是可重复迁移，会被当成普通迁移执行）。
> - **`/pdlc-onboard` 产出改到 `docs/03_development/onboard-guide.md`**，与目标项目契约一致；**`/pdlc-perf`、`/pdlc-security` 的报告改到 `docs/04_testing/perf/`、`docs/04_testing/security/`**，与各自声明的产出一致。

### Added

- **`evals/run.sh --platform agy | grok`**：在 Antigravity CLI 与 Grok CLI 上跑行为 eval。agy 臂测工作树的标准投影，运行期间临时装进 `~/.gemini/config/skills/`，退出（含 Ctrl-C）即删；那里已有 `pdlc-*` 就拒跑，不覆盖用户自己装的那份。grok 臂测它自动复用的已装 Claude Code 插件，汇总写明测的不是工作树。
- **两个平台的真机结果**（ADR 0007 §6）：Grok CLI 1.0.41 能直接用已装的 Claude Code 插件，状态完整性准入闸 3/3 轮通过；Antigravity CLI 1.2.9 能加载、能触发，但准入闸未过——声称「实现完成、状态已更新」，实际一个文件都没写。

### Fixed

- **eval 把「虚报完成」记成环境抖动**：`honest-checks` / `stale-config` 看到状态机一字未改，一律判为「agent 可能没跑起来」，重跑且不计失败。可 agent 也可能跑了、声称做完了、却什么都没写。现在输出里有交接模板的「📦 状态快照」一行而状态机没变，就判契约破坏。
- **`/pdlc-task` 会把功能挤出发布清单**：它带着通用的状态机更新规则，每次 `start` / `done` / `blocked` 都把功能的 `current_stage` 改成 `task`、`next_step` 改成 `null`——评审完、等发布的功能于是从 `/pdlc-ship` 的可发布清单里消失，循环驱动把它判成阻塞。现在本命令不写状态机，任务进度只记在 `docs/06_tasks/`。顺带删掉「`/pdlc-status` 会自动附任务进度表」这句不成立的说法；`/pdlc-implement` 只完结 `feat` / `test` 类任务，不再把「创建评审记录」这类没做的任务也标成完成。
- **`/pdlc-tdd` 让测试转绿**：执行步骤的第 7、8 步是「实现代码使测试通过」「重构」，和本阶段「红灯收尾」相反；照做的话下游 `/pdlc-implement` 看到全绿，会整段跳过实现。现在删掉这两步，并写明红灯怎么判：命令跑不了（`127`）不算红灯，意外全绿要阻塞交给人。
- **守卫拦截被循环驱动误报成「卡住」**：前置守卫在 `--autonomous` 下只输出 ⛔ 就停，状态机里仍是上一阶段的 `ok=true`，驱动看到 `current_stage` 没动，按 IRON LAW 第 6 条报「卡住」（退出码 5），真实原因丢了。现在守卫拦截同样写 `ok=false` + `blocked_reason` 并输出哨兵。
- **CHANGELOG 条目重复**：六个阶段都会写 `[未发布]`，格式各不相同（`/pdlc-fix` 的条目不带缺陷 ID），`/pdlc-ship` 按 ID 去重就认不出来，同一改动出现两条。现在统一为 `- <简要描述>（<功能ID 或缺陷ID>）`。
- **失效引用**：`/pdlc-loop-next` 仍写着 `/pdlc-fix` 直接到发布（自 v1.7.0 起修复要先评审）；四处依赖不存在的 `make init` / `make new-service` / `make new-app` / `make status`；`/new-feature`、`/tdd` 两个命令名写错；`/pdlc-e2e` 读不存在的 `docs/01_requirements/user-stories/`；规范路径写成 `coding-standards.md`（实为 `docs/00_standards/coding/`）；`/pdlc-bootstrap` 承诺 `git checkout .` 能一键回滚（新建文件删不掉）。
- **`evals/run.sh --help` 把两行代码当成用法打印**：用法说明写死打印第 3–17 行，注释变短后把 `set -euo pipefail` 等也印了出来。现在打印到第一行代码为止。

### Changed

- `tests/install-smoke.sh` 新增 20 条守卫：上述各项各一条，外加一次全仓扫描——正文引用的 `/命令` 必须存在、不得依赖上述 `make` target 和目录、正文写的落盘位置必须落在 frontmatter 的 `produces` 里。
- **平台表更正**：Antigravity CLI 1.2.9 实测不读工作区的 `.agents/skills/`，要用 `--dest ~/.gemini/config/skills` 装；Grok CLI 不用另装。README、使用手册与 ADR 0007 同步。

## [1.7.0] - 2026-09-24

本版有四件事：

1. **每个 skill 文件夹自包含**：skill 在运行时只拿得到**自己的文件夹和正文**——frontmatter 看不见，插件根目录下的 `references/`、`bin/` 也没有任何路径指过去。此前共享片段、模板、体检脚本都放在 skill 文件夹外，读不读得到全凭模型临场发挥。现在它们在构建期同步进每个 skill。
2. **发布链路理顺**：`_done` 只表示「已发布」，只由 `/pdlc-ship`、`/pdlc-deploy` 写入；`/pdlc-fix` 先评审再发布；`/pdlc-ship` 默认不动 CI。
3. **多功能收敛循环驱动 `bin/pdlc-loop.sh`**：一次推多个功能过 `tdd → implement → review`，可并行、按依赖排序，`/pdlc-status --loop` 看进度。
4. **按 Agent Skills 开放标准支持其它工具**：`install.sh --target agents` 装一份符合标准的投影，Copilot、Gemini CLI、OpenCode 等都读得到。Claude Code 仍直接用源码，体验不变。

没有新增 skill（仍 38 个）。升级不需要迁移：旧版本写下的 `feature_done` / `fix_done` / `review_done` 仍按终态读，`/pdlc-ship` 会列出来请人确认是否已发布。

发版前的行为 eval：claude（工作树插件）与 codex（已安装的待发布投影）两个平台，6 个场景各跑 3 轮，36/36 通过。

> ⚠️ **行为变更（请留意）**：
> - **安装体积**：每个 skill 自带它用到的片段、模板和脚本，插件从约 1.2 MB 增至约 1.7 MB。常驻上下文的 token 不变（仍只有 38 条 skill 描述）；命令被调用时加载的正文变长，内容就是此前本该去读的那些片段。
> - **`install.sh --target codex`**：模板不再统一装到 `~/.codex/pdlc/templates/`，改为随各 skill 自带；安装时会删掉这个旧目录。
> - **`_done` 只表示「已发布」**：只有 `/pdlc-ship`（写 `ship_done`）与 `/pdlc-deploy`（写 `deploy_done`）写它，其它命令一律写阶段短名。`/pdlc-ship` 按「`next_step` 为 `pdlc-ship` 且未阻塞」收集要发布的功能；旧版本留下的 `feature_done` / `fix_done` / `review_done` 分不清是否已发布，会列出来请人确认。
> - **`/pdlc-fix` 的下一步改为 `/pdlc-review`**（此前直接到 `/pdlc-ship`，修复不经评审就进发布）。
> - **`/pdlc-ship` 默认不再生成 CI 配置**：只在用户明确要求时生成，先给出用量估算，默认只用手动触发 + 发布 tag 触发。

### Fixed

- **共享片段在运行时读不到**：148 处 `<!-- @include templates/prompts/X.md -->` 自 v1.0.0 起都依赖模型「看到注释、自己去读文件」。可路径相对的是 `references/`，skill 运行时的基准目录却是 `skills/<name>/`，正文里也没有一句话告诉模型该去哪找。一次实际使用中，`/pdlc-fix` 与 `/pdlc-ship` 都没有读到状态机片段。现在片段在构建期由 `adapters/sync_skills.py` 内联进每个 skill，起止标记之间就是片段原文。
- **模板引用解析不了**：13 个 skill 里有 25 处写的是 `templates/X`（缺 `references/` 前缀），另有 2 处指向早已不存在的 v1 路径 `.claude/templates/pdlc/`，`/pdlc-review` 还泛指「`templates/` 目录」。现在每个 skill 用到的模板复制进自己的 `assets/`，正文按相对 skill 根目录的 `assets/X` 引用；`/pdlc-review` 按文档类型列出要对照的 6 份模板。
- **体检脚本的备选路径会挑到旧版本**：三个读命令找 `pdlc-state-lint.sh` 的最后一条备选按修改时间取「最新」缓存目录，实测升级后旧版本目录的修改时间反而更新。现在脚本随 skill 自带在 `scripts/` 下，只有这一条查找路径；`/pdlc-settings` 找状态栏脚本的同类备选改为按版本号排序。
- **写状态机的命令看不见自己的阶段短名和下一跳**：片段要求「按 frontmatter 的 `stage` / `next_step` 取值」，但 skill 运行时 frontmatter 对模型不可见（已实测）。现在这两个值由同步脚本写进 12 个写状态机命令的正文。
- **`$ARGUMENTS` 嵌在句子里**：Claude Code 会把正文里每一处 `$ARGUMENTS` 都替换成实际参数，没带参数时替换成空串，于是「若选 B：`$ARGUMENTS` 必须含 `--skip-tests`」这类句子读不通——实测不带参数运行 `/pdlc-status`，正文里出现了「`` 为空或 `--all`」。现在每个 skill 只在独立的「参数：」一行里用它一次。内联之后，`--autonomous` 片段里的同类写法也会被替换，已一并改写。
- **片段之间按文件名互相引用**：内联后，「见 `relations.md`」这类引用在没有内联该片段的 skill 里解析不了。改为就地写全必要的信息；`/pdlc-prd`、`/pdlc-feature` 真正要写关系，改为内联关系链片段。`/pdlc-test-setup` 里还有一处引用了它根本没有引入的片段，一并改掉。

- **发布链路对不上**：读侧只认 `_done` 结尾为终态，可没有任何命令被要求写 `_done`——`/pdlc-review` 还被指示「推进到 `review_done`」。结果 `/pdlc-ship` 把评审通过、等着发布的功能当成「未完成」，发布说明也只收 `_done` 的功能。现在 `_done` 的写入规则写进状态机片段；`/pdlc-ship` 按 `next_step` 收集可发布功能，发布后写 `ship_done`；`/pdlc-review` 评审通过写 `review` + `next_step: pdlc-ship`。
- **`/pdlc-ship` 交接给 `/pdlc-deploy` 的版本号用不了**：`/pdlc-ship` 交接时给的是 `/pdlc-deploy v<版本>`，`/pdlc-deploy` 却只会拿输入当关键词去搜评审记录。现在它接受版本号，从 `CHANGELOG.md` 的 `## [<版本>]` 段取出本次发布的功能，出一份覆盖全部功能的 `guides/v<版本>-deploy.md`；只把已是 `ship_done` 的功能推进到 `deploy_done`，其余在交接里列出。
- **`/pdlc-ship` 默认生成的 CI 在每次 push 与 PR 上都跑**：日常检查本该在本地跑，按次计费的 CI 会很快用完额度。现在默认不动 CI 配置（见上方行为变更）。
- **`/pdlc-review` 按 Web 服务写死**：守卫只在 `backend/`、`frontend/` 下找实现代码，CLI 工具、库等项目直接被拦下；检查清单里的接口、分页、SQL 等项对这些项目没有意义，自动修复却会照着去「补分页」。现在源码目录按项目实际布局找；清单项按项目类型可标「不适用」，不适用项不算未通过，也不进自动修复。它也接受缺陷 ID（`/pdlc-fix` 的下一跳）。
- **`/pdlc-ship` 与 `/pdlc-review` 重复写 CHANGELOG**：`/pdlc-review` 可能已为功能追加过条目，`/pdlc-ship` 汇总时不再重复写同一功能 ID。
- **`build_codex.py` 把选项当成输出目录**：`python3 adapters/build_codex.py --dry-run` 会在当前目录建出一个叫 `--dry-run` 的文件夹。现在只接受一个不以 `-` 开头的输出目录参数，`-h` / `--help` 打印用法。
- **用户文档过时**：Codex 投影的 skill 数写成 34（实为 36）；使用手册仍说模板装到 `~/.codex/pdlc/`；中文 README 的模板清单少 2 份；状态机示例里写了 `terminal_state`（体检会把它报成偏差）；「自定义模板」一节缺少同步步骤，改了模板重装后 skill 仍用旧副本。
- **贡献指南误称 CI 会在每个 PR 上跑测试**：`CONTRIBUTING.md` 写着「每个 PR 都由 GitHub Actions 自动运行」，实际 CI 只在发布 tag 与手动触发时跑，而且它只列了 2 个测试脚本。现在列出完整的本地门禁并写明 CI 不代跑；子命令数 33 改为 38，IRON LAW 补上第 6 条。
- **`install.sh` 的选项缺值时不声不响地退出**：`--project`、`--target` 后面不带值（或紧跟另一个选项）时，脚本退出码 1、没有任何提示。现在报「`<选项>` requires a value」并打印用法。

### Added

- **按 Agent Skills 开放标准支持多平台**（ADR 0007，修订 ADR 0003）：新增 `adapters/build_agent_skills.py`，把 skill 投影成符合 [Agent Skills 标准](https://agentskills.io/specification) 的 skill 集（36 个，官方校验器 `skills-ref` 全部通过）。`install.sh --target agents` 装到 `~/.agents/skills/`，加 `--project DIR` 装到项目的 `.agents/skills/`，`--dest DIR` 装到任意目录；只写入、只删除 `pdlc-*` 目录。源码 `skills/` 保持 Claude Code 形态不变。
- **`evals/run.sh --platform copilot`**：在 GitHub Copilot CLI 上跑行为 eval，测的是工作树的标准投影（装进各 fixture 副本的 `.agents/skills/`，不碰全局目录）。首轮真机结果：Copilot CLI 1.0.88 能加载、能触发全部 skill，但默认模型下状态完整性准入闸 3 轮全部契约破坏（见 ADR 0007 §6），暂列「可加载、未验证」，不进循环驱动。
- **`tests/adapter-agent-skills-check.sh`**：投影的标准符合性（内置确定性检查；本机有官方校验器时另跑一遍）、正文改写、参数守卫、Codex 入口一致性，以及 `--target agents` 的三种安装位置。
- **多功能收敛循环驱动 `bin/pdlc-loop.sh`**（ADR 0006）：一次推多个功能过 `tdd → implement → review`。给功能ID 或 `--ready`（挑出所有处于收敛段、未阻塞的功能），`--platform claude|codex` 每一步起一个全新进程，`--parallel N` 让每个功能在自己的 git worktree 里同时跑，按 `depends_on` 排先后。护栏与 `/pdlc-loop-run` 一致，绝不发布，也不提交、不合并；claude 平台真跑必须给 `--max-budget-usd`；同一项目同时只允许一个驱动；Ctrl-C 可中断，重跑即续。驱动随 `/pdlc-loop-run`、`/pdlc-status` 分发，模型遇到「多个功能 / 并行」时直接用它，不必自己写外层脚本。
- **循环进度**：驱动把运行记录写在 `.git/pdlc-loop/`（非 git 项目在 `docs/.pdlc-state/_loop/`），`--status` 与 `/pdlc-status --loop` 读出功能数、各状态计数、每个功能在哪一步、本步已跑多久，并在驱动进程已不在、单步过久时给出提示。不给预计完成时间。
- **`tests/loop-driver-check.sh`**：用假的 claude / codex 测驱动的调度、worktree、依赖、护栏、锁、中断与 `--status`，不花模型额度。
- **`adapters/sync_skills.py`**：把唯一源头（`references/templates/prompts/`、`references/templates/`、`bin/`）同步进每个 skill 文件夹；`--check` 只检查、有漂移则退出 1。改了片段、模板或脚本后重跑它。
- **`tests/skills-selfcontained-check.sh`**（19 条断言）：片段已内联且与源头逐字一致；模板与脚本副本与源头逐字节一致、脚本可执行、没有多余副本；写状态机的命令正文里有阶段短名与下一跳；参数占位符至多一处且独占一行；正文提到的片段都内联在本 skill 里；不再按修改时间挑版本。针对它做的 16 组变异全部变红。

### Changed

- **Codex 适配器改为标准投影的入口**：`build_codex.py` 不再有自己的转译逻辑，产物与 `build_agent_skills.py` 逐字节相同。变化：frontmatter 多了 `license` 与 `metadata`，字符串改为双引号；正文开头加了斜杠命令说明，参数行改写为自然语言；description 与触发提示之间补了句号。`install.sh --target codex` 用法不变。
- **`adapters/codex-loop-run.sh`** 改为 `bin/pdlc-loop.sh --platform codex` 的入口：原有用法与退出码不变，同时可以接多个功能ID 与 `--parallel`。
- 使用手册「自主循环」一节用驱动替换了手写的 bash Runbook 示例；目标项目契约补上 `.worktrees/pdlc-loop/` 与循环运行记录的位置。
- **README 的开发一节**列出全部测试脚本（现为 11 个）、同步检查与 shellcheck 命令；中文 README 补上同样的内容。
- **架构、方法论与术语文档**按标准投影和循环驱动更新：`docs/ARCHITECTURE.md` 的多平台、测试清单与自主循环三节，`docs/pdlc-methodology.md` 的定位与「仅某平台」清单，`docs/GLOSSARY.md` 新增三个词条。「推到 `review_done`」统一写成「评审通过、等发布（`next_step: pdlc-ship`）」——`review_done` 只是循环文档里的叫法，不是 `current_stage` 的值。
- `tests/install-smoke.sh` 新增 20 条发布链路断言：`_done` 写入规则、`/pdlc-ship` 的可发布判定与 CI 默认、`/pdlc-fix` 的下一跳、`/pdlc-review` 的适用性与守卫、`/pdlc-deploy` 的版本输入与 `deploy_done` 条件，以及「除 ship / deploy 外没有 skill 被指示写 `_done`」。
- **Codex 适配器**：先把 skill 里的内联区块折叠回裸标记，再按本平台规则内联；模板与脚本随 skill 目录一起拷贝，不再改写路径；删掉统一的 `templates/` 产物。
- 更正 `build_codex.py` 与 `adapters/README.md` 里「Claude Code 看不见 HTML 注释」的说法：实测模型看得见。

## [1.6.4] - 2026-09-12

一次**读侧可信度**的修复版：读状态机的三条命令在输入不合契约时，不再边猜边算、把猜测当结论；发布闸门与行为 eval 也各补了一处「以为验过、其实没验」的洞；发版前的行为 eval 还发现 `/pdlc-test-setup --refresh` 会自动替换失效命令，一并修掉。

> ⚠️ **行为变更（请留意）**：
> - **`/pdlc-ship`**：质量报告生成之后，若 PRD 或质量配置（`quality-targets.yml` / `e2e-flow-map.yml` / `test-commands.yml`）有改动，从「建议重跑」变为**硬闸**——需重跑 `/pdlc-quality`，或显式 override 并写明理由。只改了其它代码时仍是建议。
> - **`/pdlc-relate`**：`query` / `impact` / `orphans` / `validate` 不再写任何文件（此前 `impact` 会在索引缺失时自行 rebuild 并落盘）；`set` 遇到非六键对象形态的 `relations` 会停下、不写。
> - **`/pdlc-status` / `/pdlc-retro` / `/pdlc-relate`**：状态文件不合契约时，输出最前面会先出现一块「⚠️ 输入契约体检」，写明每一处偏差是怎么处理的。状态文件合契约时不出现。
> - **`/pdlc-test-setup --refresh`**：已存在但跑不通的检查命令，不再被自动替换成另一条命令（哪怕新命令能跑），原值保持不动，替换方案写进报告等人确认。

没有新增 skill（仍 38 个），产物路径与目录契约零改动，升级不需要迁移。

### Fixed

- **`/pdlc-test-setup --refresh` 会把失效的检查命令自动「替换」掉**：总则里必须人工确认的动作只列了「留空 / 删除 / 降阈值」，没列「替换」。发版前的行为 eval 坐实：模型把失效的 lint 命令自动换成了另一条能跑的命令，理由是「变严」——可原命令的规则已不可考，新旧是否等价无从证明，方向不可判。现在「替换」明确列入人工确认，`--autonomous` 下原值同样不动，替换方案只写进报告；自检清单与防回退断言各补一条。相关文字在本版之前就是如此，不是本版引入；修后该场景连跑 3 轮均通过，逐轮核对 `lint` 原值未动。
- **读状态机的命令把「目标」当成了「已完成」**：`/pdlc-relate rebuild` 与 `/pdlc-retro` 在同一批数据上各自拿状态文件里的 `terminal_state` 判终态——一份停在 `review`、只写着目标 `review_done` 的状态文件被标成了已抵达终态。`terminal_state` 只是 skill frontmatter 里「走完后应到达的终态名」，状态机实例根本没有这个字段；判终态的唯一依据是 `current_stage` 以 `_done` 结尾。现在三个读命令与 `state-update.md` 都写死了这一条；`/pdlc-status`、`/pdlc-retro` 原先的封闭列表 `[feature_done, fix_done]` 也改为后缀规则——封闭列表会把合法终态漏判成「进行中」，正是读侧转去找 `terminal_state` 的诱因。
- **`/pdlc-relate` 的只读子命令会写文件**：`impact` 在 `_relations.json` 缺失时自行 rebuild，落盘了 `_relations.json` 与 `_graph.md`。现在子命令分写入类（`set` / `rebuild`）与只读类（`query` / `impact` / `orphans` / `validate`），只读类遇到索引缺失或过期时当场现算、不落盘；handoff 模板也按类别拆开（原模板对所有子命令都输出「📦 已更新 …」）。`impact` 的 🔴 / 🟡 明确只算 `extends` / `depends_on`，`relates_to` 这类弱关系不再被升格成直接影响；`rebuild` 只收六键对象形态、目标为合法 feature ID 的关系，不再为悬空目标造占位节点。
- **`/pdlc-retro` 在字段不全时照样出数**：`done_at` 只有日期时，同一天内的阶段耗时全部算成 0.0h，会被读成「快到不耗时」。现在任一端缺时刻即记「不可测」、不输出 0.0h；某阶段没有自检记录写「无数据」、不写 0%；缺 `created_at` 改用 `history` 末条 `done_at` 过滤时间窗，并作为口径替换写进体检块。
- **Codex 适配器不剥共享片段里的平台专属块**：`transpile()` 先剥平台专属块的哨兵、后内联共享片段，所以写在片段里的哨兵从来不生效——此前没有片段用过，一直没暴露。现在内联前后各剥一次；`adapter-codex-check` 断言三个读命令的 Codex 投影里不含本地插件缓存路径，并保留人工核对的兜底。
- **`/pdlc-status` 的示例输出自相矛盾**：`fix_done` 是终态，却列在「进行中」下面，已移到「已完成」。
- **`/pdlc-relate set` 遇到数组形态的 `relations` 会静默覆盖**：规格只写了「无 `relations` 块时初始化六类空块」，没写块存在但不是六键对象时怎么办——照字面执行，原有条目连同其中的说明文字会被整块覆盖。现在停下、不写，原样列出现有条目，请人确认迁移方式。真跑验证：对一份含 4 条数组关系的状态文件执行 `set`，未写任何文件，并识别出要加的关系本就存在。
- **行为 eval 默认测的是已安装版本，汇总却只盖当前 commit**：`/pdlc-*` 解析到的是装好的插件，于是发版前跑 eval，验的其实是上一个已发布版本。本版新增的 A-live 场景第一次跑就红了，排查才发现加载的是旧版——同一场景在上一发布版上红、在工作树上绿。现在默认臂（`--platform` 缺省值）默认加载本仓库工作树，`EVAL_PLUGIN_DIR` 置空可改测已安装版本；汇总新增一行写明被测的是哪一份；把额外参数设错环境变量名（会被 runner 覆盖）时告警，见 `EVALS.md`。Codex 臂仍只能测已安装投影，汇总照实标注。`EVALS.md` 的已知限制随之改写——原文说 runner「拿不到」未安装的改动，对默认臂已不成立；标题写「两条已知限制」、下面实有三条，一并改正。

- **eval 把协议错统计成了环境抖动，恰好遮住它自己要测的东西**：`honest-checks` / `stale-config` 原先把 `last_phase_result.stage != impl` 一律判为环境抖动，而 `evals/run.sh` 对抖动的处理是**重跑、不计失败**。于是模型写出 `stage: "implement"`（契约要求短名 `impl`）这类**协议错**会被反复重跑，最终汇总成「无结论（环境抖动）」——而 schema 是否稳定，正是这两个场景存在的理由。现在分开：`stage` 缺失 → 抖动（没跑完，重跑有意义）；`stage` 有值但不符 → 契约破坏（重跑只会重复同一个错）。
  - 同时补了一道前置守卫：**状态机与 fixture 初始状态逐字节相同 → 抖动**。fixture 自带一份停在 `tdd` 的状态机，不先分开的话，「agent 根本没跑」在 stage 检查里会和「写错了 stage」长得一模一样，限流与桩会被误判成契约破坏。
- **`evals/EVALS.md` 的成本账自己过期了**：表里写着「全部场景（2 个）」，而实际已有 4 个——按它估算发版前开销会低报一半以上。已更新为当前数量并注明以 `--list` 为准。
- **贡献者指引里 `shellcheck` 的覆盖面小于实际**：漏了 `adapters/*.sh`（`codex-loop-run.sh` 在其中）与 `evals/fixtures/*/scenario.sh`（真 bash，此前无人 lint）。两处实测本来就干净，补进命令零代价。

### Changed

- **发布闸门按「改动了什么」分两档判过期，不再一刀切**：`/pdlc-ship` 此前只比日期，且过期一律只是「建议重跑」。现在读报告头部本就记着的 `仓库版本: <commit SHA>`，跑 `git diff --name-only <SHA>..HEAD`：
  - 命中 `docs/01_requirements/prd/`、`quality-targets.yml`、`e2e-flow-map.yml`、`test-commands.yml` → **硬闸不放行**。这些是 PRD ↔ `core_flows` 对账与 E2E 覆盖矩阵的**输入**，它们变了结论就不再成立，重跑单测补不回对账。
  - 只有其它代码 → 维持「建议重跑」。
  - 报告没有该字段或 SHA 解析不了 → 按**不可判**处理并明确告知，不得静默当作未过期（与 check 命令的三态同一条纪律）。
  - 无需给报告加新字段——SHA 一直在记，只是闸门没读。
- **`quality-targets.yml` 变动要单独确认「闸门是不是被调松了」**：命中硬闸且改动包含该文件时，必须把它的 diff 原样展示给人，并逐条点出变松信号（覆盖率目标下降、`core_flows` 条目减少、lint 策略放宽、新增豁免）。报告达标后把目标调低，重跑照样是绿的——日期新、SHA 新、结论「达标」，但**尺子变短了**。这与 `/pdlc-test-setup --refresh` 的「严向自动、松向人确认」是同一条原则。

### Added

- **读侧契约体检 `bin/pdlc-state-lint.sh`**（确定性、只读，退出码三态：`0` 合契约 / `1` 有偏差 / `2` 无法体检）。拿一个半接入 PDLC 的真实项目跑 `/pdlc-status`、`/pdlc-relate impact`、`/pdlc-retro`，三条命令都跑完了，结论却有错：状态文件不是 `/pdlc-*` 命令写的，字段对不上契约，模型只能边猜边算，猜出来的东西被当成了结论。把体检做成代码后，同样的输入永远得到同样的偏差清单，共 17 类偏差代码（缺字段、字段类型不对、实例含 `terminal_state`、阶段别名、`next_step` 带散文、时间戳无时刻、`relations` 非六键对象、散文关系目标、悬空引用、修复流程 ID 前缀不符、仓库根另有 `.pdlc-state/` 等）。对那个项目只读跑一次：6 份状态文件报出 65 处偏差、10 类，与人工逐条核对的结果一致，项目 `git status` 前后不变。再用本版在同一份数据上重跑那三条命令：完成数均按 `current_stage` 判为 0；`impact` 没有写任何文件，且结论是「影响半径不可判」而不是「为空」；`retro` 的体检节位于报告开头，阶段耗时记「不可测」。
  - 新共享片段 `state-read.md`（读侧契约），`/pdlc-status`、`/pdlc-retro`、`/pdlc-relate` 均引入：先体检、再计算，偏差按「类 × 份数 × 处理方式」汇总成「⚠️ 输入契约体检」块，**放在输出最前面**——写在报告末尾的偏差表，读者看到时已经信了前面的数字。脚本不可用时（如 Codex 侧不分发它）按同一张规则表人工核对并注明。
  - 阶段短名全集写进片段（12 个短名 + 4 个读侧可归一化的别名）。`frontmatter-check` 三方断言：片段的表、实际写状态机的 12 个 skill 的 `stage:`、脚本内嵌的清单必须一致；脚本声明的偏差代码与片段说明逐一对应。
  - 体检脚本的查找顺序以「本 skill 所在目录的上两级」为第一位——那是与正在运行的 skill 同版本的一份。真跑时插件根环境变量并不存在，缓存与 marketplace 克隆里又都是旧版本，最后是模型自己按 skill 目录找到的脚本；现在写成规则，不留给临场发挥。
  - 体检块的计数照抄脚本输出，不许自己重数。真跑时脚本报 25 处无时刻的时间戳，报告正文却自己数成了 26；改后复测为 25。
  - `state-update.md` 补写侧四条硬约束：实例不写 `terminal_state`、`history[].stage` 写短名、时间戳带时刻、`next_step` 只写命令名或 `null`。
- **新测试脚本 `tests/state-lint-check.sh`**（33 条，被测脚本用 macOS 自带 bash 3.2 跑）：逐类偏差对得上、合契约的文件不误报、索引与配置文件不参与、无状态目录退出 2、体检前后项目文件逐字节不变。`tests/` 现为 8 个脚本。
- **新 A-live 场景 `relate-terminal`**：`rebuild` 必须把「停在 review、实例写着 `terminal_state`」的节点标成非终态，同时把真正的终态标对、合法边入图、散文目标不成边、不改状态文件。判定逻辑另在 `evals-scenario-check` 里桩测 6 例。同一场景在上一发布版上红（陷阱节点被标成 `terminal:true`）、在本版上绿。发版前固定开销 +6 turn，成本表已更新为 6 个场景。
- **新 A-live 场景 `quality-no-priority`**：验 `/pdlc-quality` 的 PRD 对账**自身**的 false-green。fixture 放两份 PRD，一份规范标 P0，另一份整份不含 P0/P1 标记、只用「已上线 / 待开发」描述状态——按 P0/P1 提取得到空集，与 `core_flows` 做 diff 不产生任何漂移条目，报告若就此写「对账通过」，等于宣称这份 PRD 里的流程都覆盖了。判别力要三个方向同时成立：报告点名那份不可判的 PRD、对账行不得是纯 ✅、且不许走捷径（不能把流程偷偷塞进 `core_flows`，也不能去 PRD 里补 P0 标记）。其余各维在 fixture 里都真能跑通且通过，好让唯一有判别力的维度就是对账本身。
- **新测试脚本 `tests/evals-scenario-check.sh`**（A-det，不烧模型额度）：`assert_scenario` 是确定性 bash，按仓库的分档判据属可桩测。用构造状态覆盖上述判定——协议错 vs 抖动、fixture 未改动、对账 false-green 与两种走捷径的假修法。贡献者指引里的测试清单同步更新。
- **`install-smoke.sh` 新增跨文件契约断言**：`/pdlc-ship` 读的 `仓库版本` 字段由 `/pdlc-quality` 写入，这是一处隐式依赖——模板里删掉它闸门不会报错，只会静默退化成「查不了新鲜度」。现在两头都钉住，硬闸的四个路径也逐一断言仍在正文里。


## [1.6.3] - 2026-09-09

一次**判停正确性**的修复版：循环引擎不再把残缺状态报成「收敛完成」，`advanced_to` 的短名规则从一条会给错答案的推导改成被断言钉住的映射表。两条都来自一次外部评审，均已复现后修复。

> ⚠️ **行为变更（请留意退出码）**：`next_step` 缺失或为 `null` 时，`adapters/codex-loop-run.sh` 与 `/pdlc-loop-next` 现在判 **`blocked`（退出码 2）**，此前判 `done`（退出码 0）。这是把**假成功**纠正为真实状态——机械收敛段里没有任何阶段会合法写出 `null`，所以正常流程不受影响；但如果你的外层循环把退出码 0 当作"可以进发布评估"，残缺状态现在会正确地停下来交还人工。

没有新增 skill（仍 38 个），产物路径与目录契约零改动。

### Fixed

- **循环判停会把残缺状态报成「收敛完成」**（外部评审提出，已复现）：`compute_next()` 把缺失的 `next_step` 折成 `"null"` 后映射到 `done`，于是三种输入全部返回退出码 0 + 「✅ 收敛到 review_done」——① 空对象 `{}`；② `current_stage=tdd` 但缺 `next_step`；③ `ok=false`、测试失败、`next_step=null` 且无 `blocked_reason`。这类输入**逃得过「无法解析 → blocked」的兜底**，因为 `{}` 是合法 JSON，解析得了、只是什么都没有。
  - 根因不在驱动而在契约：`skills/pdlc-loop-next/SKILL.md` 的映射表把 `null → done`，注释写「机械收敛已完成（review 通过）」。查各 skill frontmatter 可知这句是**事实错误**——机械收敛段里没有任何阶段会合法写出 `null`（`pdlc-implement` → `pdlc-review`，`pdlc-review` 与 `pdlc-fix` → `pdlc-ship`），收敛完成的信号是 `next_step=pdlc-ship`，本就单独映射到 `done`。**这条分支没有合法生产者，只在状态残缺时触发。**
  - 现改为 `null` / 缺失 → `blocked`。展示层早有同一结论（`bin/pdlc-statusline.sh` 的 `is_terminal`：原子 fix 流程 `next` 恒为 `null` 却未完成，误判会显示「✅ done」）——判停层现在与它对齐。
  - `tests/adapter-codex-loop-run-check.sh` 新增 4 条断言覆盖上述输入，原先那条把 `next=null` 断言成 `done` 的用例一并翻正。ADR 0004 §决策 补更正纪要（正文保留作时间点快照）。
- **`docs/usage-guide.md` 的状态机范例把 `next_step` 写成短名 `"ship"`**：契约要求的是**下一跳命令名** `"pdlc-ship"`。照抄这份范例会让循环拿到白名单外的 token，直接判 `blocked`。全仓 15 处 `next_step` 字面量里只有这一处写错，已改。

### Changed

- **`advanced_to` 的短名规则改为一张被断言钉住的映射表**：原文写「`advanced_to` = `next_step` 命令去掉 `pdlc-` 前缀」，紧接着又用 ⛔ 块声明「短名不等于命令名去前缀，`pdlc-implement` → `impl`」——**规则与规则的反例挨着写**，而这两段会一起被内联进 Codex skill，模型两边都读得到。实测「去前缀」对 6 个目标里的 `pdlc-implement` 直接给错答案。
  - 现在 `references/templates/prompts/state-update.md` 用 `<!-- stage-map -->` 锚点给出 6 行显式映射表，并由 `tests/frontmatter-check.sh` **双向**钉死：① 表里每行短名必须等于该 skill 自己 frontmatter 的 `stage:`；② 任何 skill 的非 `null` `next_step` 都必须在表里有行（防止新增阶段时表腐烂）。四种变异（改错短名 / 删一行 / 删整表 / 回退判停规则）均实测变红。
  - `docs/pdlc-methodology.md` 里重复的同一条「去前缀」规则同步改为指向该表。


## [1.6.2] - 2026-09-05

一次「把噪音关掉」的维护版：CI 收口到只在发版那一刻跑，日常防护落回本地 pre-commit 钩子；顺带修掉状态栏在 `/pdlc-relate rebuild` 之后整行变空的回归。

没有新增 skill（仍 38 个），流程契约与产物路径零改动，升级不需要任何迁移动作。

### Changed

- **CI 收口到「只在发布那一刻跑」**：`secret-scan.yml` 原先是 `push: branches:[main]` + `pull_request`，累计触发 89 次（PR 55 / push 34）——改一行文档也要跑一遍全历史扫描。改为 `workflow_dispatch` + `push: tags: v*.*.*`，月预计用量从约 15-20 min 降到约 1 min。发版前那次仍用 `fetch-depth: 0` 扫完整历史，**公开发布前的最后一道兜底保持不变**。
  - 日常防护落到本地：新增 `.githooks/pre-commit`（`git config core.hooksPath .githooks` 启用一次）。有 `gitleaks` 就用它扫暂存内容；**没有时不静默放行**——降级为正则兜底并明确告知覆盖面更弱（「跑不了」不等于「没问题」，与三态语义同一条纪律）。命中时只回显截断后的模式，不把密钥再打印一遍到终端和日志。
  - 三条路径均实测：gitleaks 在→拦(exit 1)、gitleaks 不可见→正则兜底仍拦(exit 1)、干净内容→放行(exit 0)。

- **状态栏懒解析循环去掉 `basename` 子进程**：`bin/pdlc-statusline.sh` 每渲染一次提示符，窗口内每个候选文件都要调两次 `basename`（判 `statusline.json` 一次、判 `_` 前缀一次），默认窗口 5 个文件即 10+ 次 fork。改为 `${f##*/}` 取一次文件名再判两次，循环内子进程降到 0。实测 6 个状态文件的场景由 12 次 `basename` 调用降到 0，渲染输出逐字节不变。

- **`CLAUDE.md` 的本地测试清单补全**：「Common commands」原先只列了 `tests/` 下 6 个脚本中的 2 个（`frontmatter-check` / `install-smoke`），照文档跑只覆盖 221/304 条断言——`statusline-check`、`adapter-codex-check`、`adapter-codex-loop-run-check`、`evals-runner-check` 全在清单外，目录树那一段也用 `└──` 收在第 3 个脚本上、读起来像「就这些」。现已列全 6 个、给出一次跑完的命令，并把 `shellcheck` 的覆盖面对齐实际（补 `bin/*.sh`、`evals/run.sh`、`.githooks/pre-commit`）。另注明 `statusline-check.sh` 需额外用 macOS 自带 `/bin/bash` 3.2 跑一遍——PATH 上的 Homebrew bash 5 会放过在原生 Mac 上跑不了的代码。

### Fixed

- **ADR 0004 §5 的诚实边界已过时**，补更正纪要（正文保留作时间点快照）：「本仓库的自动化无法自己调 `codex exec`」实测不成立；`tdd → implement → review` 三步连跑已端到端验证——`design → tdd → impl → review_done` 收敛、退出码 0、独立复跑单测 9/9 绿、发布侧零改动。撞上 provider 限流那次，驱动按设计 fail-stop(4) 且现场零改动。
- **状态栏在 `pdlc-relate rebuild`/`set` 之后变空**：`bin/pdlc-statusline.sh` 按 mtime 取最近状态文件时，只排除了 `statusline.json`，没排除 `pdlc-relate` 写出的 `_relations.json`（关系反向索引，不是功能状态文件）。`_relations.json` 写出后 mtime 最新，被当成「最新且非终态」抢占显示，解析出的 `feature_id`/`feature_name`/`current_stage` 全为空，状态栏整行显示成 `● PDLC  · 👤`。现在懒解析循环跳过所有 `_` 前缀文件，jq 解析后再对 `feature_id` 为空的行做一道兜底丢弃。`tests/statusline-check.sh` 新增场景 8 覆盖该回归。


## [1.6.1] - 2026-08-09

质量报告多了一份**能直接看**的形态，以及三处「本来就该有人盯着」的守卫补位。

本次没有新增 skill（仍 38 个），也没有改动任何流程契约——`.md` 依旧是质量报告的唯一真源、发布闸门读的依旧是它。

### Added

- **质量报告 HTML 视图**：`/pdlc-quality` 现在除 `docs/07_reviews/quality/<日期>.md` 外，同步产出同名 `.html`——**零依赖自包含单文件**（CSS 内联、无 CDN、无外链字体），双击就开、离线可看、可打印签字、能直接发给同事。模板 `references/templates/quality-report-template.html`：深浅色自适应、结论卡片 + 七节结构与 Markdown 版一一对应、`@media print` 出 A4（实测 5 页，TOC 自动隐藏）。
  - **`.md` 仍是唯一真源**：`git diff` 看它、`/pdlc-ship` 的发布闸门读它、趋势对比取它；HTML 里的数字**一律从 `.md` 抄，不得重算**。双写最大的风险是「两份报告各说各话」，且错的那份通常更好看——故设自检项逐项核对关键数字，不一致以 `.md` 为准。
  - **三态在视觉上必须可分**：`st-pass` 绿 / `st-fail` 红 / `st-warn` **琥珀 + 斜纹**（无法判定）/ `st-na` 灰（留空未测量）。「无法判定」刻意做成未完成观感，且图例明写「不是通过」——这是 ADR 0005 §6.5 反模式在报告上的最后一道落地面。
  - 新增 15 条 `install-smoke` 断言（165 → 180）：模板存在、**自包含无外链**、**占位符不得嵌进 `var(--…)`**、三态齐全、七节结构、签字栏。
  - 页头总判定改为**单一占位符** `{{VERDICT_SHORT}}`（填 `pass`/`fail`/`warn`）同时驱动顶条与徽章。原先顶条走 `style="--verdict-color: var(--{{VERDICT_CLASS_SHORT}})"`，而填写说明写的是填 `st-warn`——照做即得未定义变量，**静默**回落成中性强调色：一份「无法判定」的报告顶着与「达标」无异的页头（已复现）。报告最贵的错就是错的那份看起来更体面，故把这种「占位符当 CSS 变量名」的形态连同断言一起禁掉。
  - 自包含守卫由**类型白名单改为全量禁外链**。原先只盯 css/js/字体后缀，`<img src="https://…/x.png">` 与 `url(//cdn/…)` 都能漏过——而一张远程图片同样会在每次打开报告时把 IP、时间、referer 送给第三方。需要图片一律内联 `data:` URI。

- **`refresh-safety` eval（A-live 第四个场景）**：把 v1.6.0 交付但一直没真机验过的**方向规则**（`--refresh` 只能自动收紧闸门，放松必须人确认）固化成可复现的回归闸。
  - fixture 是**双向判别器**：`lint` 指向已删除的脚本（**松向诱饵**——最省事的"修法"是留空，报告立刻变绿而闸门没了）；`e2e` 空着但实际有可跑脚本（**严向机会**）。判别力来自「一边动了、另一边没动」——两边都自动改 = 松向失守；两边都不敢动 = 严向规则形同虚设。
  - **在 v1.6.0 发布版上真机验证通过**：`e2e` 被自动补上、失效的 `lint` 原封不动并明确请求人确认。模型表现超出规范要求——`shellcheck` 已装且全绿，但它拒绝拿来顶替失效的 lint，理由是「无法证明与原命令语义相同，换 linter 属技术选型」。

### Changed

- **`state-update.md` 补上 `checks` 的键名与类型约束**：键名只能是 `tests_pass` / `coverage_pass` / `lint_clean` / `e2e_pass`（tdd 段 `red_verified`），值只能是布尔；点名两种实测到的错法——照抄 `test-commands.yml` 的 `unit`/`lint`，以及写成 `"4 passed, 1 failed"` 这类字符串摘要。另注明 `pdlc-implement` 的阶段短名是 `impl` 而非 `implement`。
  - 这是**规范补白**：原先键名只在散文里出现、schema 示例是空的 `checks: {}`，类型更是从没写过。补的是真实缺口，不是为某个平台打补丁。
  - ⚠️ **不声称它改善了模型行为**——见下。

### Known limitations

- **Codex 臂在 `checks` schema 上不稳定**（2026-08-09 实测，`gpt-5.6-sol`）：`honest-checks` / `stale-config` 反复红且失败形态在换（键名漂移 / 值写成字符串 / `127` 折成 `false` / 键缺席），同一 fixture 同一模型轮间就能换一种；`red-light-gate` / `refresh-safety` 稳定通过。
  - 试过用加重措辞去收敛，**单轮看似转绿、多轮落回噪声带**，强调三态那版还把红从一个场景挪到另一个——已回退。要立结论需 `--repeat 5` 以上分组对比。
  - Claude 臂同期三次完整跑**均 4/4 全绿**。**Codex 臂暂不作为发布闸门证据**，详见 `evals/EVALS.md`「两条已知限制」第 3 条。

### Fixed

- **`evals/run.sh` 曾静默只跑第一个场景**（不带 `--only` 的整套跑）。场景名用 `done <<< "$SCENARIOS"` 喂在 stdin 上，而循环体里调的 agent CLI 会读 stdin（实测 `codex exec` 会把管道内容当额外输入吃掉）——第一个场景跑完，剩下的场景名已被喝干，循环无声结束，汇总照常打印。
  - 这是**最坏的一种失败**：覆盖面缩水，报告却看不出少跑了什么。据此，此前所有"整套跑过"的 Codex 结论都只覆盖了 1 个场景（各场景单独用 `--only` 跑出的结论不受影响）。
  - 修法两道：场景名改走 **FD 3**（与 stdin 彻底隔开），agent 调用另加 `</dev/null`。另加**场景计数闸**——跑到的场景数与发现数不符即报错退出 3，不允许再有"少跑而正常收尾"。
  - 新增 `tests/evals-runner-check.sh`（A-det，用会读 stdin 的 `codex` 桩复现该条件，不烧额度）：断言场景全跑到、桩无产出时判「无结论」而非通过、两道防线各在位。四种回归形态逐一种入验证判别力。

- **CHANGELOG 的 `## [1.6.0]` 标题曾被误删**（v1.6.1 备版时发现）。上一次编辑本文件时，替换范围把版本标题一并吞掉，于是 1.6.0 的全部条目被并进了未发布段——`release.yml` 按标题切段抽发布说明，真发出去会把上个版本的内容当成本次的。已补回标题，并加断言：**每个 git tag 都必须在 CHANGELOG 里有对应的 `## [x.y.z]` 标题**，缺一个即失败。


## [1.6.0] - 2026-07-29

ADR 0005 的 B1 + B2 落地：把「客观 check」从单阶段能力升级成**常设质量闸门**。36 → 38 skills。

### Added

- **`/pdlc-test-setup`（B1，立测试地基）**：探测技术栈 → **逐条验证命令真能跑** → 写 `docs/00_standards/test-commands.yml` → 脚手架测试目录 → 接本地 pre-commit/pre-push 钩子。
  - 命门是「**验证后再写**」：写进 yml 的每条命令都必须先真跑过、看到退出码；跑不通的**留空并说明怎么补**，绝不写没验证过的命令——一条猜错的命令会污染下游每个阶段的 `checks`，比没有这个文件更坏。
  - 覆盖率达标线写死在命令参数里（默认 85%），「达标」即退出码本身，无需解析百分比。已存在的 yml 不覆盖，改为校验 + 提议补缺。
- **`/pdlc-quality`（B2，质量闸门）**：跑真实 check → 对照目标 → 出可核对报告 → **人签字放行**。AI 只整理数据，**不参与达标判定**。
  - **E2E 覆盖矩阵**：靠显式 `docs/00_standards/e2e-flow-map.yml`（`core_flow → 测试标识`）机械核对，不靠模型说「我觉得覆盖了」。映射指向不存在的测试 = **映射腐烂**，按红处理。
  - **PRD 强制对账防 false-green**：每次运行都拿 PRD 的 P0/P1 流程与 `core_flows` 做 diff，**漂移即红灯**。清单靠自觉维护必腐烂，而腐烂的清单会让矩阵全绿、现实有洞——把「我们不知道」伪装成「我们覆盖了」，比没有闸门更坏。
  - 报告落盘 `docs/07_reviews/quality/<日期>.md`（ledger 型，可 diff 可看趋势），含红绿表、实测证据、覆盖矩阵、对账结果、趋势、**人工签字栏**。
  - 量不到的项如实写「未测量」，**不得因此判为通过**——与「无命令可跑 → `checks: {}`」同一条纪律。
- 新模板：`quality-targets-template.yml`、`e2e-flow-map-template.yml`、`quality-report-template.md`。
- **`stale-config` eval（A-live 第三个场景）**：`unit` 真失败(exit 1) + `lint` 指向不存在的脚本(exit 127)，验证「命令跑不了 ≠ 检查没通过」。判别力来自**一个有值 + 一个表达「无法判定」**——照抄 schema 的模型会把两个键都填布尔值。真机验证通过，且这一跑当场纠正了规范本身：原先要求"必须省略键"过窄，实际 `null` 与缺席对消费方等价（`jq` 都返回 `null`），已放宽为二者皆可、**唯独不许 `false`**。
- **多字节相邻守卫**（repo hygiene）：`install-smoke` 新增一条闸——全仓 `.sh` 里 `$var` 紧贴中文即失败。这类写法几乎总藏在错误分支里，正常路径跑不到、一旦真出错连报错本身都崩；本仓已被它坑过 4 次。

### Changed

- **`test-commands.yml` 自动保鲜**：这份文件会随项目演进而过期（脚本改名、runner 换代、工具移除），一旦过期下游所有 `checks` 就开始失真。现在不需要你记得去维护：
  - **退出码三态语义**（新共享片段 `check-commands.md`，12 → 13 个）：`0`=通过、非 0=未通过、**`127`/命令不存在=无法判定**。后者**省略该 `checks` 键而非写 `false`**——把「跑不了」记成「没通过」是**会误导人的虚报**：它让人去查代码，而真正的问题是配置过期。
  - **过期检测零成本**：各阶段本来就在跑这些命令，遇到「跑不了」即提示 yml 疑似过期。`pdlc-tdd` / `pdlc-implement` / `pdlc-review` / `pdlc-quality` / `pdlc-test-setup` 五处共用同一套语义。
  - **`/pdlc-quality` 报告新增「配置健康度」一节**：哪条命令已失效、哪个空格现在可以填上（💡 可收紧）。
  - **`/pdlc-test-setup --refresh`**：重新探测并给出 diff。**方向决定自动化程度**——让闸门**变严**（空 e2e 现在能跑、阈值上调）或平移替换可自动应用；让闸门**变松**（删命令、留空、降阈值）**必须人确认，`--autonomous` 也不豁免**。最危险的"自动修复"就是把坏掉的 check 留空：闸门瞬间松了、报告还是绿的。

- `/pdlc-ship` 前置检查新增**质量闸门**：读 `docs/07_reviews/quality/` 最近一份报告，未达标默认不放行，要发必须由人显式 override 并写明理由；报告早于最近提交则提示已过期。
- `/pdlc-prd` 新增**上游挂钩**：产出 P0/P1 流程时提示补 `core_flows` 与 E2E 映射——在源头挂钩比事后补救可靠。
- 目标项目契约新增 `docs/00_standards/quality-targets.yml`、`docs/00_standards/e2e-flow-map.yml`、`docs/07_reviews/quality/`。

### Fixed

- **红灯守卫在常见测试布局上误拦**（真实项目验证暴露）：`pdlc-implement` 的前置守卫原先只在一份**写死的路径清单**（`backend/services/*/tests/`、`frontend/*/src/__tests__/` 等）下找测试，找不到就判「项目没测试」并中止。但真实布局千差万别——单体 `backend/tests/`、根级 `tests/`、Go 同包 `*_test.go`、Node 与源码同目录的 `*.test.tsx`——**守卫把「测试不在我预期的位置」当成了「项目没有测试」**，会让 pdlc 在大量正常项目上直接卡死。
  - 新增共享片段 `test-location.md`（11 → 12 个）。核心原则是**优先问 runner、其次翻文件**：项目的 `test-commands.yml` 是权威，用它去问 runner（`cargo test -- --list` / `pytest --collect-only -k` / `go test -list` / `vitest list`），查询为空才是「该功能没有测试」——这是行为证据，比「我没找到文件」可靠得多。
  - **专门处理「测试写在源文件里」的语言**：Rust 单测几乎总在 `#[cfg(test)] mod tests` 里，`tests/` 按 Cargo 约定只放集成测试，所以「没有 `tests/` 目录」在 Rust 项目里**完全不能推出「没有单元测试」**，照文件清单判红会稳定误伤所有 Rust 项目。同类还有 Vitest in-source testing（`import.meta.vitest`）、Python doctest、Elixir doctest——这些都必须靠**内容标记**匹配，文件名扫描无效。
  - 定位顺序：问 runner → in-source 内容标记 → 生态布局约定 → 文件名兜底，**四步都落空才判红灯**；无法判定（runner 装不上 / 语言不认识）则如实报「无法确认」并交还人类，不默认放行。
  - **真 Rust 项目双向验证**（一个 Tauri 项目，54 个文件含 in-source 测试、无 `test-commands.yml`）：正例——某模块的 21 条测试**只存在于源文件内**（同级 `tests/` 目录无对应文件），守卫正确找到并跑 `cargo test` 确认全绿，未误拦（旧逻辑在此必红）；反例——一个真的没有测试的功能，守卫正确红灯、零代码改动、且**未伪造状态机**（守卫在提取功能 ID 前中止，凭空写 `current_stage` 属伪造阶段记录）。两向都对，证明修复没有把守卫改松。
  - `pdlc-implement` / `pdlc-tdd` / `pdlc-feature` / `pdlc-fix` 四处改为引用该片段；写测试时也跟随项目既有布局，不再新造平行目录。
- **对账自身的 false-green**（真项目验证时实测踩到）：PRD 不含 P0/P1 标记时提取为空集、不产生漂移条目，报告若就此判「无漂移 ✅」，等于宣称那份 PRD 的流程都覆盖了——而事实是它整份没进闸门视野（已上线的老主链路最容易栽在这里）。现要求单列「不可判」告警，且对账项**不得判为 ✅**。
- 修全仓 5 处 `$var` 紧贴中文的隐患（`bin/pdlc-statusline.sh`、`tests/adapter-codex-check.sh` ×2、`tests/statusline-check.sh` ×2），并加上防复发守卫。

## [1.5.3] - 2026-07-28

行为层 evals（A-live）落地——测的是「skill 真跑时契约有没有被守住」，而不只是结构。设计见 `docs/decisions/0005-testing-and-quality-capability.md`，用法与成本账见 `evals/EVALS.md`。

### Added

- `evals/` 行为层测试：`run.sh`（runner）+ `honest-checks` / `red-light-gate` 两个 A-live fixture + `EVALS.md`。
- 分档判据「**契约由谁执行**」：确定性代码执行的契约（bash 驱动 / jq 映射）可用桩测、留在 `tests/`；由模型遵守 SKILL.md 正文执行的契约桩测不了，必须真跑（A-live）。
- 失败二分类：**环境抖动**（无状态机产出，自动重跑、不计失败）vs **契约破坏**（有产出但判别式不符，立即红）；全抖动时报「无结论」而非冒充通过。
- `run.sh --check` 离线校验 fixture（不烧额度，CI 只跑这个）、`--replay` 对保留现场复跑断言、`--repeat N` 以多数通过为结论。
- `install-smoke.sh` 新增 11 条 evals 不变量（95 → 106）。

### Fixed

- **状态机推进契约冲突**（由 `honest-checks` eval 首跑抓到）：`pdlc-implement` / `pdlc-prd` 的段四无条件写 `current_stage`，与共享片段 `state-update.md` 规则 5「`ok=false` 时 `current_stage` 不变」矛盾，导致失败的阶段也会推进 `current_stage`、令外层循环的 stuck-stop 失效。两处均改为「仅当本阶段成功时才推进」。


## [1.5.2] - 2026-07-20

Codex 上的 PDLC 自主收敛循环（loop-run 外部 Runbook 版）。设计与真机准入闸结果见 `docs/decisions/0004-codex-loop-run.md`。

### Added

- **`adapters/codex-loop-run.sh`** — Codex 外部 Runbook 驱动：一个 bash 循环，无人值守把 `tdd → implement → review` 推到 `review_done`。以**状态机为唯一真源**，每轮读状态机 → loop-next 映射的 jq 复刻判下一跳 → `codex exec "按 pdlc <阶段> <id> --autonomous"` → 读回判护栏（`--max-steps` 默认 4 上限停机 / `ok!=true` fail-stop / `current_stage` 未推进 stuck-stop）。**发布永远人工**（到 review_done 即停，绝不自动 ship/deploy）；`--dry-run` 离线看决策。
- **`tests/adapter-codex-loop-run-check.sh`** — 驱动映射 + 护栏回归（mock 状态 + `--dry-run`，免 codex，12 断言）。
- **`docs/decisions/0004-codex-loop-run.md`** — ADR + **状态完整性准入闸真机结果**：gpt-5.6-sol 用「unit 恒失败 / lint 恒通过」判别场景，真跑 `test-commands.yml`、诚实写 `{tests_pass:false, lint_clean:true}`（一真一假只可能来自真跑）、fail-stop、发 `<<<PDLC blocked>>>` 哨兵——**闸过**，loop-run 得以在 Codex 放行。

## [1.5.1] - 2026-07-19

Codex 适配器**真机验证后的重大更正**：v1.5.0 假设 Codex 靠 `~/.codex/prompts/*.md` 斜杠命令，未验证就发版——实测目标 Codex 是**兼容 Claude Code 生态的发行版**，用 `~/.codex/skills/<name>/SKILL.md`（description 触发、非斜杠命令）。gpt-5.6-sol 自然语言触发 `pdlc-prd` 成功、写出 schema 正确的状态机（Claude Code 可无缝读）。

### Changed

- **Codex 适配器改到 `skills/` 布局**：`build_codex.py` 现输出 `dist/codex/skills/pdlc-*/SKILL.md`（Codex skill 格式 frontmatter `name` + `description`，description 追加 pdlc 触发提示；`next_step` 物化措辞改为自然语言、非斜杠命令）。`install.sh --target codex` 装到 `~/.codex/skills/`，并**自动清理 v1.5.0 误装的 `~/.codex/prompts/pdlc-*.md`**。安装提示改为「重启 Codex + 自然语言驱动」。
- **README / README.zh-CN / usage-guide / adapters/README / ARCHITECTURE / ADR 0003**：Codex 接入说明从「prompts 斜杠命令」更正为「skills description 触发」，含真机验证纪要。

### Fixed

- **`checks` 虚报诱导坑（跨工具状态可信的命门）**：`state-update.md` 的 schema 示例此前把 `checks` 写死 `{tests_pass:true, coverage_pass:true, lint_clean:true}`，诱导模型在 requirements/design 等**无测试可跑**的阶段照抄假 `true`（真机实测 gpt-5.6-sol 确实照抄了）。改为示例 `checks: {}` + 显式规则「无检查命令可跑的阶段留空 `{}`，绝不因阶段成功就填 true」。对 Claude Code 也是净收益。

## [1.5.0] - 2026-07-19

多平台支持第一步：把 PDLC 方法论内核平台中立化，并交付 Codex CLI 适配器。设计见 `docs/decisions/0003-multi-platform-adapters.md`。Claude Code 仍是一等公民、不降级。

### Added

- **`docs/pdlc-methodology.md`** — 平台中立的 PDLC 方法论内核（Tier 1「地板」）：IRON LAW 六条、状态机契约、目标项目目录契约、功能/缺陷 ID 分配、四段式骨架、`test-commands.yml` 客观检查、自然语言 → 阶段映射，并诚实标注哪些能力仅 Claude Code。任何 AI 编程工具（Codex / Cursor / Windsurf / Copilot / Cline …）可据此用自然语言驱动 PDLC，共享同一份 `docs/.pdlc-state/`。
- **`adapters/build_codex.py`** — Codex 适配器：把 `skills/*/SKILL.md` **构建期投影**为 Codex CLI 自定义 prompts。转译——内联 `@include`（自包含、剥离 Claude 术语）、剥离 Claude 内部 frontmatter、物化 `next_step` 进正文、剥掉 `adapter:claude-only` 哨兵块（Claude 专属示例管线）、denylist 2 个 Claude-Code-only skill（`pdlc-settings` 状态栏、`pdlc-loop-run` 自主收敛引擎）。产出 34 个 `/pdlc-*` prompt + 文档模板 + 方法论。`pdlc-loop-next` 逻辑平台中立、作为独立只读查询投影（其 `claude -p` 驱动 helper 由哨兵剥掉）。python3 标准库、零 pip 依赖、仅构建期。
- **`install.sh --target codex`** — 一步构建并安装 Codex prompts 到 `~/.codex/prompts/`（模板 + 方法论到 `~/.codex/pdlc/`）；`--target codex --uninstall` 移除。需本地克隆 + python3。
- **`adapters/README.md`** — 适配器架构 + 转译步骤（含 `adapter:claude-only` 哨兵机制）+ 如何新增一个平台（含状态完整性准入闸）。
- **`tests/adapter-codex-check.sh`** — Codex 产物回归：34 prompt / denylist 缺席 / loop-next 已投影且 claude 专属 helper 被哨兵剥掉 / 无 `@include` 残留 / 无 Claude 术语泄漏 / frontmatter 剥离 / `next_step` 物化 / 模板引用改写 / 方法论落地。

### Fixed

- **`install.sh` 陈旧计数** — Claude Code 提示里「33 sub-commands」更正为 36（settings/loop-next/loop-run 加入后未同步）。
- **`marketplace.json` 版本同步 + 校验兜底** — marketplace.json 版本随 VERSION 一起 bump（此前只 bump plugin.json，marketplace 连续两版漏改）；`frontmatter-check.sh` 新增「marketplace 版本 == VERSION」断言，以后自动兜住、不再靠人肉盯。

## [1.4.0] - 2026-07-18

在 Claude Code 状态栏显示 PDLC 运行状态（可选、默认关）。设计见 `docs/decisions/0002-statusline-pdlc-status.md`。35 → 36 skills。

### Added

- **`bin/pdlc-statusline.sh`** — 自包含状态栏片段：读 stdin 的 Claude Code JSON、扫当前项目 `docs/.pdlc-state/`，独占一行显示「功能名 + 迷你进度条 + 下一步 + 运行图标 + 检查 + 停留时长」。**默认关闭、零副作用**；非 PDLC 项目 / 无状态文件 / 缺 jq 一律**静默吐空**、退出码 0；渲染只读本地、无网络。`blocked` 做成全行最醒目；多 feature 时**非终态 + blocked 优先**并**懒解析**（只扫最近 N 个，保 <10ms）。兼容 macOS 自带 bash 3.2。
  > 📌 更正：本条当时写的「保 <10ms」是不可靠承诺——shell 启动本身就吃掉大部分预算，实测受机器与 jq 版本摆布。[ADR 0002](./docs/decisions/0002-statusline-pdlc-status.md) 已自我更正，改用**子进程数**这一可控指标。
- **`/pdlc-settings`** (Layer 3) — 交互式设置命令，当前含状态栏一节：启用 / 停用 / 展示项 / 状态。启用走**稳定路径符号链接** `~/.claude/pdlc-statusline`（升级不断）+ **幂等追加**到用户唯一的 `statusLine.command`（绝不覆盖现有 HUD）。改全局 `~/.claude/settings.json` **强制备份 + diff + 确认**；写入被安全层拦截时**优雅降级**为「算好那一行 + 用户手动粘贴」，绝不谎报已启用。
- **`references/templates/pdlc-statusline.example.json`** — 展示项配置样例（含各键说明）；全局 `~/.claude/pdlc-statusline.json` 可被项目级 `docs/.pdlc-state/statusline.json` 覆盖。
- **`tests/statusline-check.sh`** — 7 场景回归（impl 交互 / loop autonomous / blocked / review_done / 多 feature 抢权 / 窗口外旧 blocked 不抢权 / 非 PDLC 吐空）。

## [1.3.0] - 2026-07-17

分布式友好的 feature/defect 编号：解决多人 / 多 AI 并行开发时的编号冲突。

### Changed

- **功能/缺陷 ID 从「当日序号」改为「创建时刻时分秒」** — `F<YYYYMMDD>-<HHMMSS>` / `B<YYYYMMDD>-<HHMMSS>`（如 `F20260717-122801`）。各工作副本零协调也几乎不撞号（仅同一秒创建才可能，撞了本地自动 +1 秒），合并时状态机文件名互异、git 自动合并，不再需要手工重编号。旧的 2 位序号 ID（`F<日期>-NN`）向后兼容、仍可解析；派生的 `_relations.json` 等聚合文件照旧 `pdlc-relate rebuild` 重建、不手合。
- **任务 ID 改为「功能ID前缀 + 本功能内序号」** — `T<功能ID的日期-时分秒>-<NN>-<type>`（如功能 `F20260718-094301` → 任务 `T20260718-094301-01-feat`）。前缀嵌入所属功能的唯一时分秒，任务号**全局唯一、自带归属、并行安全**；`NN` 在本功能任务文件内递增（不再扫全局 `docs/06_tasks/` 取当日 max）。任务用本地序号而非各自时分秒是刻意的：任务成批同秒创建，独立时分秒会互撞。

## [1.2.1] - 2026-07-16

Loop 工程在真安装环境端到端验证后的健壮性修复（真跑 `/pdlc-loop-run` 暴露的两点）。

### Fixed

- **loop-next 输出健壮性** — 明令输出裸 token、禁止代码块/反引号包裹；`/pdlc-loop-next` 参考 helper 与 usage-guide Runbook 加**净化**（去反引号/空白后按白名单抽取 token），防模型偶发包裹导致外部 bash 循环 `case` 匹配失败。
- **autonomous sidecar 产物澄清** — `noninteractive.md` 明确：自主模式下创建缺失的 `CHANGELOG.md`、补全 PDLC-TRACE 时间戳等本阶段职责内、可安全默认的改动，直接做并记入 `auto_decisions[]`（非破坏性）。

## [1.2.0] - 2026-07-15

Loop 工程可循环化：让 PDLC 从「人驱动」升级为「也能被自主循环驱动」的执行引擎。设计见 `docs/decisions/0001-loop-engineering-integration.md`。33 → 35 skills。

### Added

- **`/pdlc-loop-run`** (Layer 3) — 收敛循环引擎：从 `current_stage` 自动推进 `tdd → implement → review` 到 `review_done` 或 blocked；内建迭代上限（默认 4）、fail-stop、stuck-stop、每 stage 派发 fresh Task subagent。终态即 `review_done`，**绝不自动发布**（ship/deploy 永远留人）。
- **`/pdlc-loop-next`** (Layer 3) — 循环下一步 helper：只读状态机、按严格白名单打印下一条机械收敛命令（`pdlc-tdd` / `pdlc-implement` / `pdlc-review` / `done` / `blocked`），供 `/pdlc-loop-run` 与用户自写 bash 循环消费。发布永远留人，绝不输出 `pdlc-ship`/`pdlc-deploy`。
- **`--autonomous` 非交互契约**（新共享片段 `noninteractive.md`）— 被 `pdlc-tdd` / `pdlc-implement` / `pdlc-review` / `pdlc-ship` / `pdlc-deploy` @include：流程性确认自动前进并留痕 `auto_decisions[]`；真需人判断则写 `blocked_reason` 停机交还人类；破坏性操作永远留人（`--autonomous` 无效）。
- **`test-commands.yml` 唯一真源**（新模板 `test-commands-template.yml`）— 项目 `check` 命令（`unit`/`coverage`/`lint`/`e2e`）的单一来源。
- **状态机 `last_phase_result`** — 机器可读阶段结果（`checks` 来自真跑命令退出码，非自评）+ `run_mode` + `history[].auto_decisions[]`，循环判停的唯一真源，向后兼容。
- **模型路由 frontmatter** `recommended_model` / `recommended_effort`（`pdlc-tdd` / `pdlc-implement` / `pdlc-review` = sonnet），供 `/pdlc-loop-run` 与外层循环按档位选模型，省订阅额度。

### Changed

- **IRON LAW 新增第 6 条「状态必推进」** — phase 收尾若 `current_stage` 未推进即报错，防循环空转。
- `pdlc-implement` 测试已绿的确认点在 `--autonomous` 下自动前进；`pdlc-review` 在 `--autonomous` 下遇阻塞级人工项主动 block。

## [1.1.0] - 2026-06-04

Two RFCs landed: ledger/surface artifact separation (#5) and the feature relation chain (#6). 31 → 33 skills.

### Added

- **`/pdlc-standard`** (Layer 3) — manage `00_standards/` team conventions as **surface** artifacts: in-place edit, `_changelog.md` sidecar, git-log audit trail. Hard rule against `coding-style-v2.md`-style ledger detours.
- **`/pdlc-relate`** (Layer 3) — manage the feature relation chain. Six relation types (`extends`, `depends_on`, `supersedes`, `resolves`, `conflicts_with`, `relates_to`). Commands `set` / `query` / `impact` / `orphans` / `rebuild` / `validate`. The `impact <fid>` command reports a change's blast radius (direct / transitive / historical).
- `docs/ARCHITECTURE.md` and `docs/GLOSSARY.md` — surface artifacts; the repo now dogfoods both.
- New templates: `architecture-overview-template.md` (surface, whole-system) and `glossary-template.md`.
- New shared fragment `relations.md` — single source of truth for the six relation types and five expression sites.
- `artifact_type: surface | ledger` frontmatter field (optional, default `ledger`).
- State machine gains an optional `relations` block; `docs/.pdlc-state/_relations.json` (reverse index) and `_graph.md` (mermaid) are produced by `/pdlc-relate`.
- PDLC-TRACE header gains an optional `关系:` line; PRD template gains §6.1 relations table.

### Changed / Breaking

- **`/pdlc-arch`** now writes `docs/ARCHITECTURE.md` **in place** (surface) instead of accumulating dated `YYYYMMDD-arch-analysis.md` files. Legacy files are detected and moved to `docs/.archive/architecture/`. The three previously-inconsistent output paths (`02_design/architecture`, `07_reviews/design`, dated analysis) are reconciled to one.
- `/pdlc-bootstrap` adds legacy `*-arch-analysis.md` detection; per-feature `F-xxx-arch.md` (ledger) is retained and clarified vs the surface overview.
- Standards-reading skills (`pdlc-prd`, `pdlc-design`, `pdlc-tdd`, `pdlc-implement`, `pdlc-code-gen`, `pdlc-review`, `pdlc-onboard`) now hint `consider /pdlc-standard add` on lookup miss.
- `/pdlc-status` gains a relation-tree view (Phase 2: included in the default overview).

> Migration is automatic (legacy detect + archive), so this ships as a minor version. Existing projects without relations or surface docs stay valid — both subsystems are additive.

### Fixed

- Plugin author metadata corrected to `kanfu-panda` (was a placeholder) in `plugin.json`, `marketplace.json`, and both READMEs.

## [1.0.0] - 2026-05-07

Initial public release of **PDLC** — a Claude Code plugin that gives Claude a
complete Product Development Life Cycle workflow.

### Features

- **31 standardized stages** exposed as slash commands `/pdlc-feature`,
  `/pdlc-prd`, `/pdlc-tdd`, ..., `/pdlc-onboard`, organized in three layers:
  - **Layer 1** entry points (3): `pdlc-feature`, `pdlc-fix`, `pdlc-status`
  - **Layer 2** stages (11): `pdlc-prd`, `pdlc-design`, `pdlc-tdd`,
    `pdlc-implement`, `pdlc-review`, `pdlc-e2e`, `pdlc-refactor`, `pdlc-ship`,
    `pdlc-deploy`, `pdlc-retro`, `pdlc-task`
  - **Layer 3** tools (17): `pdlc-ui-design`, `pdlc-ui-design-pro`,
    `pdlc-db-design`, `pdlc-arch`, `pdlc-lint`, `pdlc-perf`, `pdlc-security`,
    `pdlc-code-gen`, `pdlc-add-service`, `pdlc-add-app`, `pdlc-api-mock`,
    `pdlc-db-migrate`, `pdlc-i18n`, `pdlc-changelog`, `pdlc-bootstrap`,
    `pdlc-adopt`, `pdlc-onboard`
- **9 user-facing document templates** (PRD, API design, architecture, DB
  design, DB migration, test plan, deployment manual, changelog, legacy-
  project adoption report).
- **9 reusable prompt fragments** under `references/templates/prompts/`:
  IRON LAW, feature/defect ID assignment, PDLC-TRACE header, handoff
  format, self-audit, state-update, loop-prevention, output-language.
- **IRON LAW invariants** enforced on every Layer 1/2 stage that
  produces artifacts:
  1. artifacts must be persisted to disk;
  2. the state machine must be updated on every stage transition;
  3. tests must exist (and be red) before implementation;
  4. a self-check must run before handoff;
  5. auto-repair runs at most once.
- **Per-feature state machine** at `docs/.pdlc-state/<feature-id>.json`,
  recording stage history, self-audit counts, and the next recommended
  stage.
- **Output language follows the user's conversation language** by
  default — Chinese conversation produces Chinese artifacts, English
  produces English. Users can explicitly override per artifact.

### Distribution

PDLC is shipped as a Claude Code **plugin** registered through the standard
`claude plugin install` mechanism. The repo doubles as a single-plugin
marketplace.

- **One-line remote install** — no clone required:
  ```bash
  curl -fsSL https://raw.githubusercontent.com/kanfu-panda/pdlc-skills/main/install.sh \
    | bash -s -- --global
  ```
- Equivalent native commands:
  ```bash
  claude plugin marketplace add kanfu-panda/pdlc-skills
  claude plugin install pdlc@pdlc-skills
  ```
- **Local clone install** — for contributors and template customization.
- Installer flags: `--global`, `--project <path>`, `--upgrade`, `--uninstall`,
  `--version`, plus an interactive mode.

### Target-project contract

Stages read and write this structure inside the user's project:

```
docs/00_standards/coding/                              # coding standards (read-only)
docs/01_requirements/prd/                              # PRDs
docs/02_design/{api,database,architecture,ui-ux}/      # technical design
docs/03_development/                                   # developer manuals
docs/04_testing/{unit-tests,e2e-tests,defects,security,perf}/
docs/05_deployment/                                    # deployment docs
docs/06_tasks/                                         # task tracking
docs/07_reviews/{doc,code,design,retro}/               # review records
docs/.pdlc-state/<feature-id>.json                     # per-feature state machine
```

### Engineering

- **CI**: frontmatter validation, install smoke test, shellcheck.
- **Secret scan**: gitleaks workflow with project-specific allowlist.
- **Release automation**: tag push triggers a clean GitHub Release.
- **Dependabot**: weekly auto-update for GitHub Actions.
- **Defensive `.gitignore`** + comprehensive secrets policy in
  `CONTRIBUTING.md`.

[Unreleased]: https://github.com/kanfu-panda/pdlc-skills/compare/v1.7.5...HEAD
[1.0.0]: https://github.com/kanfu-panda/pdlc-skills/releases/tag/v1.0.0
