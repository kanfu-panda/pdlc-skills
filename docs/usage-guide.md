# pdlc-skills 使用手册

> 这是 pdlc-skills 唯一的用户文档。涵盖：怎么安装、怎么调用、有哪些工作流、状态机怎么看、典型场景、扩展方式。

---

## 目录

1. [5 分钟上手](#1-5-分钟上手)
   - [我想做……该用哪个命令（场景速查）](#15-我想做该用哪个命令场景速查)
2. [安装 / 升级 / 卸载](#2-安装升级卸载)
3. [怎么调用 PDLC](#3-怎么调用-pdlc)
4. [39 个内置阶段（按层）](#4-39-个内置阶段按层)
   - [在状态栏显示 PDLC 状态（可选）](#45-在状态栏显示-pdlc-状态可选)
5. [状态机文件](#5-状态机文件)
6. [目标项目目录契约](#6-目标项目目录契约)
7. [典型场景](#7-典型场景)
8. [设计哲学 + IRON LAW](#8-设计哲学--iron-law)
9. [四段式工作流](#9-四段式工作流)
10. [扩展：自定义文档模板](#10-扩展自定义文档模板)
11. [FAQ](#11-faq)

---

## 1. 5 分钟上手

pdlc-skills 是一个 Claude Code plugin，给 Claude 加上完整的 PDLC（Product Development Life Cycle，产品开发生命周期）工作流——39 个标准化阶段，全部以斜杠命令暴露。

最常用的几件事：

| 我想做... | 在 Claude Code 里输入 |
|---|---|
| 写一个新功能（PRD → 设计 → TDD → 实现 → 评审） | `/pdlc-feature 给登录加手机号验证` |
| 修一个 bug | `/pdlc-fix 修分页器在 0 条时崩溃` |
| 看当前 PDLC 进展 | `/pdlc-status` |
| 不知道该用哪个命令 | `/pdlc-help 接口偶发超时，日志里有死锁` |

输入 `/pdlc-` 后下拉菜单会列出全部 39 个阶段，按 Tab 补全或直接挑。拿不准用哪个，就用 `/pdlc-help` 说一句想做的事，它会看过项目现状再推荐；也可以直接查下面的速查表。

---

## 1.5 我想做……该用哪个命令（场景速查）

按「想做的事」分组，覆盖全部命令。`/pdlc-help` 用的也是这张表。

<!-- scenario-map:start 由 adapters/sync_skills.py 从 references/templates/prompts/scenario-map.md 生成，勿手改 -->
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
<!-- scenario-map:end -->

---

## 2. 安装 / 升级 / 卸载

### 安装（推荐：一行 curl，无需 clone）

```bash
# 全局
curl -fsSL https://raw.githubusercontent.com/kanfu-panda/pdlc-skills/main/install.sh \
  | bash -s -- --global

# 项目级
curl -fsSL https://raw.githubusercontent.com/kanfu-panda/pdlc-skills/main/install.sh \
  | bash -s -- --project /path/to/my-project
```

状态推进、体检、EXPLAIN 检查、循环驱动这几个脚本依赖 `jq` 1.6 及以上：macOS 用 `brew install jq`；Ubuntu 20.04 起、Debian 11 起自带的都够用；Ubuntu 18.04 自带的 1.5 太老，这几个脚本会拒绝运行并提示升级（`install.sh` 也会警告）。Windows 见下面的「Windows」一节。

### 升级

```bash
curl -fsSL https://raw.githubusercontent.com/kanfu-panda/pdlc-skills/main/install.sh \
  | bash -s -- --upgrade --global
```

### 卸载

```bash
curl -fsSL https://raw.githubusercontent.com/kanfu-panda/pdlc-skills/main/install.sh \
  | bash -s -- --uninstall --global
```

### 查看版本

```bash
curl -fsSL https://raw.githubusercontent.com/kanfu-panda/pdlc-skills/main/install.sh \
  | bash -s -- --version
```

输出会告诉你"已安装版本 vs GitHub 最新版本"，落后时给出升级命令。

### 验证安装

```bash
ls ~/.claude/plugins/pdlc/                       # 全局
ls /path/to/my-project/.claude/plugins/pdlc/     # 项目级
```

应能看到 `.claude-plugin/` / `skills/` / `references/` / `VERSION` 等。

在 Claude Code 里输入 `/pdlc-`，下拉框出现 39 个阶段就说明 plugin 已生效。

### Windows

Claude Code 在 Windows 上通过 [Git for Windows](https://git-scm.com/download/win) 自带的 Git Bash 执行命令，所以 pdlc 需要它，另外要装 `jq`：

```bash
winget install jqlang.jq     # 装完重开 Git Bash
```

- **缺 jq 的后果：** `pdlc-advance.sh` / `pdlc-loop.sh` 报错退出，护栏钩子与状态栏不生效（`install.sh` 会给出警告）。
- **行尾：** 仓库用 `.gitattributes` 把 `.sh` / `.json` / `.yml` / `.md` / `.py` 固定为 LF。`claude plugin install` 是 git clone，用户机器上的 `core.autocrlf=true` 会把没有声明的文件检出成 CRLF；脚本一旦带 `\r`，bash 每一行都报语法错。
- **已做的兼容：** `jq.exe` 默认输出 CRLF（`$(jq -r …)` 会拿到 `true\r`），脚本调用时带 `-b`，其它平台上它是空操作；脚本路径是反斜杠形式（`C:\Users\x\…`）时先换成正斜杠再取目录，护栏的路径匹配同理；Git Bash 的 `ln -s` 默认复制文件（没开 `winsymlinks`），状态栏安装检测到不是符号链接就改写成包装脚本（带一行标记，卸载只删带标记的）；没有 `pgrep` 时 `pdlc-loop.sh` 退回 `ps` 找子进程；`install.sh` 实测 `python3`、再试 `python`（应用商店占位符不算）。
- **找不到同目录脚本时：** 护栏的 Stop 钩子找不到 `pdlc-state-lint.sh` 会拦一次收尾并点名，不再静默放行。
- **1.7.39 时在 Git Bash 下启用过状态栏的：** 那时 `ln -s` 退化成复制出来的那份没有标记，现在卸载会提示「不是 pdlc 建的，未删除」，手动删掉 `~/.claude/` 下那份旧副本，再重新启用一次即可。
- **验证情况：** 以上都只在 macOS / Linux 上用垫片模拟 Windows 行为验证过（输出 CRLF 的 `jq`、带反斜杠的脚本路径、把 `ln` 当 `cp` 的垫片）；**还没有在真 Windows 上跑过**，MSYS 的 `ps` 列格式、开启 `winsymlinks` 时的行为都待真机确认。

### 想自定义模板的高级用户

```bash
git clone https://github.com/kanfu-panda/pdlc-skills.git
cd pdlc-skills
# 改 references/templates/*-template.md
bash install.sh --global
```

---

## 3. 怎么调用 PDLC

pdlc-skills 是 Claude Code plugin，**39 个阶段都是独立斜杠命令**，全部以 `/pdlc-` 开头：

```
/pdlc-feature      ← 一句话需求驱动全流程
/pdlc-prd          ← 单独走 PRD 阶段
/pdlc-design       ← 单独走技术设计
/pdlc-tdd          ← 测试先行
/pdlc-implement    ← 实现代码
/pdlc-review       ← 代码评审
/pdlc-ship         ← 发布
... 共 39 个
```

输入 `/` 然后开始打 `pdlc-`，Claude Code 会自动补全。

每个斜杠命令后跟参数（自然语言描述）：

```
/pdlc-feature 给用户登录加手机号验证（P0）
/pdlc-feature F20260502-090000          # 中途停下后按功能ID续跑
/pdlc-feature 给 mul 加参数个数校验 --lite   # 小功能：只写精简 PRD，不写设计，照常先红灯再实现
/pdlc-prd 只生成 PRD：登录加验证码
/pdlc-tdd 给 F20260502-090000 写测试用例
/pdlc-fix 分页器在结果列表为 0 条时崩溃
```

每个阶段也支持自然语言自动触发——不打斜杠也能 work：

```
"用 PDLC 给登录加验证码"  ← Claude 自动路由到 /pdlc-feature
"按 PDLC 写测试"          ← Claude 自动路由到 /pdlc-tdd
```

---

## 4. 39 个内置阶段（按层）

### Layer 1 · 入口（4 个，新手只看这层）

一句话需求驱动整条链路。

| 斜杠命令 | 用途 |
|---|---|
| `/pdlc-feature` | 全自动新功能（PRD → 设计 → TDD → 实现 → 评审 → 发布）；小功能加 `--lite`，跳过任务拆解、PRD 评审和技术设计。Claude Code 里阶段二～五各交给一个全新的子代理，写实现的看不到写测试时的推理 |
| `/pdlc-fix` | 全自动 Bug 修复（定位 → 复现 → 修复 → 测试 → 文档），可以直接贴线上报错堆栈、给日志路径，或 Java 线程快照等导出文件，下一步 `/pdlc-review` |
| `/pdlc-status` | 项目 PDLC 状态总览（不落盘） |
| `/pdlc-help` | 不知道用哪个命令时，说一句想做的事，结合项目现状推荐命令和顺序（不落盘） |

### Layer 2 · 阶段（11 个，单阶段精细控制）

| 斜杠命令 | 用途 | 下一阶段 |
|---|---|---|
| `/pdlc-prd` | 创建 PRD；需求太大（功能超过 8 个或验收标准估计超过 20 条）时先建议分批 | `/pdlc-design` |
| `/pdlc-design` | 技术设计（API/DB/架构/UI 按需；有技术取舍时先比较 2～3 个方案再选） | `/pdlc-tdd` |
| `/pdlc-tdd` | 测试先行（红灯） | `/pdlc-implement` |
| `/pdlc-implement` | 按设计 + 测试实现代码（绿灯）；任务清单里 4 个以上 feat 任务时按批实现，每批小评审 | `/pdlc-review` |
| `/pdlc-review` | 代码 + 文档评审 + 自动修复（与项目类型不符的检查项标「不适用」，不据此改代码）；可以在功能ID后面给提交范围或文件清单，只评这些改动 | `/pdlc-ship` |
| `/pdlc-e2e` | 端到端测试 | `/pdlc-review` |
| `/pdlc-refactor` | 代码重构（外部行为不变） | `/pdlc-review` |
| `/pdlc-ship` | 发布评审通过的功能（测试 → bump → CHANGELOG → 发布说明草稿 → tag；草稿可直接作 PR 描述；默认不动 CI 配置） | `/pdlc-deploy` |
| `/pdlc-deploy` | 部署文档：按版本（覆盖该版本全部功能）或按单个功能 | — |
| `/pdlc-retro` | 迭代复盘（趋势对比；用过循环驱动的，另汇总各阶段被拦次数与卡点原因） | — |
| `/pdlc-task` | 阶段内任务跟踪 | — |

### Layer 3 · 工具（24 个，专项叠加）

**🎨 设计（4）**：`/pdlc-ui-design` · `/pdlc-ui-design-pro` · `/pdlc-db-design` · `/pdlc-arch`
**🔍 质量（5）**：`/pdlc-quality`（常设闸门——跑真实 check、核对每条核心流都有通过的 E2E、与 PRD 强制对账防 false-green，出报告由人签字；报告为 `.md` 真源 + 零依赖自包含 `.html` 视图，后者双击就开、可打印签字）· `/pdlc-test-setup`（立客观 check 地基——探测技术栈、逐条验证命令真能跑，再写 `docs/00_standards/test-commands.yml`；没验证通过的项留空，绝不写一条没跑过的命令）· `/pdlc-lint` · `/pdlc-perf` · `/pdlc-security`
**🔧 工程（7）**：`/pdlc-code-gen` · `/pdlc-add-service` · `/pdlc-add-app` · `/pdlc-api-mock` · `/pdlc-db-migrate` · `/pdlc-i18n` · `/pdlc-changelog`
**🔗 治理（2）**：`/pdlc-standard` · `/pdlc-relate`
**🏗️ 项目生命周期（3）**：`/pdlc-bootstrap` · `/pdlc-adopt` · `/pdlc-onboard`
**🔁 循环工具（2）**：`/pdlc-loop-next`（打印下一条机械收敛命令）· `/pdlc-loop-run`（收敛引擎：自动推进 `tdd → implement → review` 到「评审通过、等发布」（`next_step: pdlc-ship`），发布留人）。见 `docs/decisions/0001-loop-engineering-integration.md`
**⚙️ 设置（1）**：`/pdlc-settings`（交互式配置：状态栏 statusline 的启用/停用/展示项，以及项目级护栏开关）。见下方「在状态栏显示 PDLC 状态」及 `docs/decisions/0002-statusline-pdlc-status.md`

---

## 4.5 在状态栏显示 PDLC 状态（可选）

pdlc-skills 可在 Claude Code 底部状态栏**独占一行**显示当前 PDLC 运行状态——功能名、阶段进度条、下一步、检查结果、blocked。**默认关闭**，用 `/pdlc-settings` 一步开启，无需手改配置文件。

```
● PDLC auth · PRD·设计·TDD·[实现]·评审·发布 · →评审 · 👤          ← 手动开发中
● PDLC payment · PRD·设计·TDD·[实现]·评审·发布 · →评审 · 🤖 ✓unit ✓lint ⏱3m   ← loop 自主收敛中
⛔ PDLC search blocked: PRD 取舍需人工 · ⏱12m                     ← 卡住等人（全行最醒目）
```

### 开启

```
/pdlc-settings statusline
```

选「启用」，它会：建稳定链接 `~/.claude/pdlc-statusline` → **追加**到你现有的 `statusLine.command` 后（幂等、绝不覆盖你已有的状态栏/HUD）→ 备份 + 展示 diff + 你确认后写入。

> ⚠️ **机制**：Claude Code 只有一个 `statusLine.command` 槽。PDLC 段是**追加**进这条命令（多输出一行），**不是**新增第二个 statusLine——所以不会覆盖你现有的状态栏。写全局 `~/.claude/settings.json` 可能被安全层拦截，届时 `/pdlc-settings` 会给出「算好的那一行 + 手动粘贴位置」，不会谎报已启用。
>
> ℹ️ **和会排空 stdin 的状态栏（如 claude-hud）组合时**：`your-hud.sh; ~/.claude/pdlc-statusline` 里前一条命令会读掉 stdin，PDLC 段拿到空输入——此时它**自动回退用终端当前目录**（Claude Code 会把状态栏命令的 cwd 设为你的项目），照常识别 PDLC 状态。无需你做额外处理。

### 展示项与配置

`/pdlc-settings` 的「展示项」交互勾选下列开关，写入 `~/.claude/pdlc-statusline.json`（或项目级 `docs/.pdlc-state/statusline.json` 覆盖）；模板见 `references/templates/pdlc-statusline.example.json`：

| 键 | 默认 | 说明 |
|---|---|---|
| `show_progress_bar` | on | 迷你进度条 |
| `show_next` | on | 下一步 |
| `show_run_icon` | on | 👤手动 / 🤖autonomous |
| `show_checks` | auto | 检查结果，auto=仅 autonomous 显 |
| `show_elapsed` | auto | 停留时长，auto=blocked/autonomous 显 |
| `show_full_id` | off | 显示完整 ID 而非仅功能名 |
| `pick_feature` | auto | 多 feature 选谁：非终态+blocked 优先 |
| `color` | on | ANSI 颜色（`NO_COLOR` 也会关） |

非 PDLC 项目 / 无状态文件时该行**自动为空**，不干扰其它项目。

### 停用

```
/pdlc-settings statusline   # 选「停用」——只摘掉 PDLC 段，不动你其它状态栏配置
```

---

## 4.6 在其它工具里用 PDLC（多平台）

Claude Code **集成最全**（本手册前面全部内容）。但 PDLC 的方法论、状态机、模板是**平台中立**的——同一份 `docs/.pdlc-state/` 谁都能推，换工具不丢状态。设计见 `docs/decisions/0007-agent-skills-standard.md`。

**1. 支持 Agent Skills 标准的工具 · 原生 skill**

多数 AI 编程工具已按 [Agent Skills 开放标准](https://agentskills.io/specification) 加载 skill（文件夹 + `SKILL.md`，按描述触发）。两种装法，都不用克隆：

**① 通用安装器 `npx skills`**（最省事）：

```bash
npx skills add kanfu-panda/pdlc-skills            # 交互选择装进哪些工具；-g 装到用户级，-a <工具> 指定工具，-y 跳过确认
```

它直接读本仓库 main 上的 `skills/`，装的是 skill 原样：37 个（`pdlc-settings`、`pdlc-loop-run` 只对 Claude Code 有用，标了
`metadata.internal`，默认不装）。和投影的差别是参数行仍是 `$ARGUMENTS` 占位符、frontmatter 多一个 `argument-hint`；
GitHub Copilot CLI 1.0.88 上实测能触发、能正确理解参数。**Claude Code 用户不要用它**，装插件即可，否则会多出一份同名 skill。

**② 本仓库的安装脚本**：把 skill 构建成符合标准的投影（通过官方校验器），装到工具读取的目录。需要 python3；
没有本地克隆时，脚本先下载 main 的源码包到临时目录，构建完即删：

```bash
curl -fsSL https://raw.githubusercontent.com/kanfu-panda/pdlc-skills/main/install.sh | bash -s -- --target agents
# 其它落点（在克隆里就直接 bash install.sh …）：
#   --target agents                  ~/.agents/skills/：GitHub Copilot、Gemini CLI、OpenCode、Amp、Goose
#   --target agents --project DIR    DIR/.agents/skills/（只对这个项目生效）
#   --target agents --dest DIR       用自己目录的工具：Cursor（.cursor/skills）、Windsurf（.windsurf/skills）、
#                                    Kiro（.kiro/skills）、Roo Code（.roo/skills）、
#                                    Antigravity CLI（~/.gemini/config/skills，1.2.9 不读工作区 .agents/skills/）
#   --target codex                   ~/.codex/skills/（Codex 0.178 实测这里和 ~/.agents/skills/ 都读）
#   加 --uninstall 移除。只写入、只删除 pdlc-* 目录，不碰同目录下的其它 skill
```

**③ 原生插件**：Codex 与 GitHub Copilot CLI 也能像 Claude Code 一样从 marketplace 直接装本仓库，不用克隆、不用 python3。
装的是仓库原样的全部 skill（含 2 个 Claude Code 专属），不是投影：

```bash
codex plugin marketplace add kanfu-panda/pdlc-skills && codex plugin add pdlc@pdlc-skills          # Codex 0.178
copilot plugin marketplace add kanfu-panda/pdlc-skills && copilot plugin install pdlc@pdlc-skills  # Copilot CLI 1.0.95
```

实测（v1.7.19，隔离的家目录）：两者都能加载当时的全部 38 个。Codex 原生插件 `honest-checks` 2/2 通过，但 `feature-lite` 两轮都没调用推进脚本、手写了状态文件，
同一场景下投影版调用了推进脚本；v1.7.38 复测 2 轮，一轮四个阶段都调用了、一轮仍是 0 次——**Codex 请继续用 `--target codex`**。Copilot 原生安装只验证了能加载，没跑准入闸。

装好后重启工具，用自然语言驱动：

```
用 pdlc 写个 PRD：给登录加验证码        → pdlc-prd
按 pdlc review 执行 F20260502-090000    → pdlc-review
按 pdlc 看状态                          → pdlc-status
```

投影与源码的区别：正文里的 `/pdlc-<名字>` 指同名技能（开头有一句说明）；参数行改写成「用户请求里跟在技能名后面的内容」；
`pdlc-settings`（状态栏配置）和 `pdlc-loop-run`（Task 版收敛引擎）不投影，多功能循环驱动随 `pdlc-status` 一起带过去。

**各工具的验证状态**

| 工具 | 状态 |
|---|---|
| Claude Code | 一等公民（插件，不经投影） |
| Codex | 已过状态完整性准入闸（ADR 0004）。官方 OpenAI Codex 0.178（`@openai/codex`，非默认模型）也已通过（1/1 轮，v1.7.19）。`feature-lite` 在 Codex 上仍会漏写最终报告，见 CHANGELOG 1.7.19 |
| GitHub Copilot | CLI 1.0.88 能加载、能触发（`npx skills add` 与 `--target agents` 两种装法都实测过）。CLI 1.0.95 + v1.7.10 **通过**状态完整性准入闸（默认模型 3/3，见 ADR 0007 §6.4；此前 1.0.88 + v1.7.0 为 3/3 未过）。尚未内置进循环驱动，需要时用 `--platform custom`。VS Code 里的 Copilot agent 未跑 |
| Grok CLI | 不用另装：它读 `~/.claude/plugins/installed_plugins.json`，自动加载已装的 Claude Code 插件。1.0.41 **已过**状态完整性准入闸（3/3 轮，见 ADR 0007 §6）。暂未加进循环驱动 |
| Antigravity CLI（`agy`） | 用 `--dest ~/.gemini/config/skills` 装（1.2.9 实测不读工作区的 `.agents/skills/`）。能加载、能触发，但**未过**准入闸：声称「实现完成、状态已更新、测试全绿」，实际一个文件都没写（见 ADR 0007 §6） |
| Gemini CLI、OpenCode、Amp、Goose、Cursor、Windsurf、Kiro、Roo Code | 按各自文档可加载，我们没跑过 |

> ⚠️ **能加载不等于状态可信**。新工具要先过状态完整性准入闸：`./evals/run.sh --platform <工具> --only honest-checks`
> 故意造一个红灯测试，看写进状态机的 `checks` 是否来自真实退出码、`ok=false` 有没有如实写出。任一工具写脏状态，
> 就污染所有工具共用的那份（ADR 0003 §6.1）。没过准入闸的工具可以用来写文档、跑单个阶段，不建议交给自主循环。

**2. 任意工具 · 方法论文档**

工具不读 skill 目录时，把平台中立方法论文档 `docs/pdlc-methodology.md` 作为项目规则（`AGENTS.md` / `.cursor/rules/` / `.github/copilot-instructions.md` / `.clinerules/` 等），然后用自然语言驱动：agent 读到指令后按文档执行——读/建状态机 → 四段式 → 客观检查 → 更新状态机并交接。

**3. Codex · 自主收敛循环**

```bash
adapters/codex-loop-run.sh <功能ID>... --project <项目目录> [--max-steps 4] [--parallel N] [--dry-run]
```

它就是 `bin/pdlc-loop.sh --platform codex`：每轮读状态机 → 判下一跳 → `codex exec "按 pdlc <阶段> <id> --autonomous"` → 读回判护栏（上限停机 / fail-stop / stuck-stop）。**发布永远人工**——到「评审通过、等发布」（`next_step: pdlc-ship`）即停。多个功能、并行、依赖排序见 §7 场景 G。

**4. 其它 CLI · 自主收敛循环（未验证）**

```bash
bin/pdlc-loop.sh <功能ID>... --platform custom \
  --cmd 'copilot -p "按 pdlc {stage} {id} --autonomous" --allow-all-tools' [--max-steps 4] [--parallel N] [--dry-run]
```

只要一个 CLI 能接受一句提示词、并且装好了 PDLC 技能（§4.6），就能用它驱动循环：每一步把 `{stage}`（tdd / implement / review）、`{id}`、`{dir}`（工作目录，并行时是各自的 worktree）填进模板执行（`{id}` `{dir}` 已按 shell 规则转义，**外面不要再加引号**，加了会直接报错）。模板必须带 `--autonomous`。

自定义平台一律标为**未验证**（启动提示、运行记录 `verified: false`、`--status` 里都写明）：驱动照样每步重读状态机、红了就停、绝不发布，但管不了它的花费，只能靠 `--max-steps` 限步。无人值守地跑之前，先用 `evals/run.sh` 的 `honest-checks` 场景验一下这个平台（评测已内置 copilot / agy / grok 臂）。某个平台过了准入闸，再升级成内置的 `--platform <名字>`——这就是「转正」。

> **哪些能力仅 Claude Code**：状态栏（§4.5）、`pdlc-loop-run` 的 Task 版、配置命令 `pdlc-settings`。

---

## 5. 状态机文件

每个功能在你的项目里对应一个 `docs/.pdlc-state/<feature-id>.json`，记录该功能走过的阶段、产物、自检结果、下一跳建议。

### Schema 示例

```json
{
  "feature_id": "F20260502-090000",
  "feature_name": "user-auth",
  "created_at": "2026-05-02T10:00:00+08:00",
  "current_stage": "review",
  "history": [
    {
      "stage": "requirements",
      "started_at": "2026-05-02T09:00:00+08:00",
      "done_at": "2026-05-02T10:05:00+08:00",
      "produced": ["docs/01_requirements/prd/F20260502-090000-user-auth-prd.md"],
      "self_audit": { "passed": 8, "failed": 0, "manual": 0 }
    }
  ],
  "next_step": "pdlc-ship"
}
```

`started_at` 是这一阶段动手的时间，`/pdlc-retro` 用它把干活的用时和阶段之间的等待分开算；旧版本写的状态没有它。

上例是「评审通过、等待发布」的样子：`current_stage` 是阶段短名 `review`，`next_step` 是 `pdlc-ship`。

**`_done` 只表示「已发布」**：只有 `/pdlc-ship` 写 `ship_done`、`/pdlc-deploy` 写 `deploy_done`，其它命令（含 `/pdlc-feature`）一律写阶段短名。
`/pdlc-ship` 据此收集要发布的功能——`next_step` 为 `pdlc-ship` 且没有阻塞的，纳入本次发布；
旧版本留下的 `feature_done` / `fix_done` / `review_done` 分不清是否已发布，它会列出来请你确认。
实例里不写 `terminal_state`（那是 skill 定义里的字段，不是状态）。

### 怎么用

- `/pdlc-status` → 列所有功能的当前阶段、待办建议
- `/pdlc-status F20260502-090000` → 单功能完整 history
- `/pdlc-status --stale 3` → 列出停 3 天以上的功能
- `/pdlc-status --loop` → 只看最近一次循环驱动运行的进度（用 `bin/pdlc-loop.sh` 跑过才有）
- `/pdlc-status --branches` → 各分支上的功能进度，见「场景 I：团队一起用」
- `/pdlc-retro --range 30d` → 月度复盘趋势报告

> **读状态机之前先体检**：`/pdlc-status`、`/pdlc-retro`、`/pdlc-relate` 会先对 `docs/.pdlc-state/`
> 跑一次契约体检（随 skill 自带的 `scripts/pdlc-state-lint.sh`，源头是仓库里的 `bin/pdlc-state-lint.sh`，只读）。状态文件若不是 `/pdlc-*` 命令写出来的——缺 `created_at`、
> 阶段名写成 `prd` / `implementation`、`relations` 不是六键对象、时间戳只有日期、实例里多出 `terminal_state`
> 等——偏差会汇总成一个「⚠️ 输入契约体检」块，**放在结论最前面**，逐类写明是怎么处理的
> （忽略 / 归一化 / 记为不可测）。判终态只看 `current_stage` 是否以 `_done` 结尾。
>
> `/pdlc-relate` 的 `query` / `impact` / `orphans` / `validate` 是只读的：索引 `_relations.json`
> 缺失或过期时当场现算、不落盘；要持久化请显式跑 `/pdlc-relate rebuild`。

### 需求中途变更

每个阶段推进时，脚本记下这个功能的 PRD 和设计文档的内容指纹（`history[].docs_fingerprint`）。**已经有东西照着这份文档做出来了，文档再改就拦**：

| 改了什么 | 什么时候改的 | 结果 |
|---|---|---|
| PRD | 设计还没做 | 不拦 |
| PRD | 设计或测试已经写了 | 拦 |
| 设计文档 | 测试还没写 | 不拦 |
| 设计文档 | 测试已经写了 | 拦 |

写测试、实现、评审、E2E、发版都会查；循环驱动遇到就停下交给人，`/pdlc-status` 标「需求已变更」。被拦之后：

- **需求真的变了**：`/pdlc-prd <功能ID> --change "<改了什么>"`。它改好 PRD、列出受影响的验收标准 / 设计 / 测试 / 代码，由你确认从设计还是从测试重做，
  再把状态退回那一步；之前各阶段的记录都留着。已经手工改过 PRD 的也用它，差异从 git 历史里找
- **只是错字、措辞**：重跑被拦的阶段，告诉它只改了措辞，理由会留档。脚本分不清错字和改需求（「满 100」改成「满 1000」也只多一个字），所以一律先拦
- **实现或评审时 AI 补了设计文档**：允许，但要写理由，评审会逐条核对；PRD 的改动一律由人判断
- **已经发布的功能**：不在原功能上改，新建一个功能，关系记为 `extends`

只换了行尾符、只改文件名、只更新关系行的不算改动。`design-system/` 下的文件、几个未发布功能都记过的共用文档不查。旧版本推进的功能没有指纹，不拦，从下一次推进起开始记。

### 验收标准逐条对测试

PRD 里每条验收标准一行、带编号；每个测试上方写一行注释，标明功能ID 和对应的编号：

```markdown
- AC-1：满 100 元减 10 元
- AC-2：下单到付款整条走通（E2E）
- AC-3：优惠标签醒目（人工验证：主观判断）
```

```python
# F20260101-090000 AC-1
def test_full_reduction(): ...
```

写测试、实现、E2E、评审、发版推进时，脚本拿 PRD 和测试逐条核对：

| 情况 | 结果 |
|---|---|
| 有一条没有测试对应，或对应的测试是跳过的 | 拦，点名是哪几条 |
| 标了「（E2E）」还没有测试 | 评审前只提示，评审时拦 |
| 标了「（人工验证：理由）」 | 不拦，评审和发版时列出来给人确认；无人值守时 AI 不能自己标，也不能把条目删掉 |
| 测试里标的编号 PRD 里没有 | 拦：写错了，或需求已经删了、测试没删 |
| 编号重复、写成 `AC-1.1`、有一条漏了编号 | 拦，请先把 PRD 写清楚 |
| 标注贴着的不是测试（文件开头、普通函数、被注释掉的） | 不算，按没有测试处理并给出位置 |

想自己看每条对应哪个测试，在 Claude Code 里说「列出 <功能ID> 的验收标准对应哪些测试」。编号定了不重排，删掉的不再用。

脚本只能证明「有测试声称测了这一条」，断言对不对由评审逐条看。已经在做的旧功能不核对，从下一次写 PRD 或用 `--change` 登记变更起开始。

### 测试时好时坏

推进时单元测试、覆盖率或 E2E 没过，脚本会用同一条命令再跑最多两次：

| 重跑结果 | 怎么判 |
|---|---|
| 每次都失败，失败的测试也一样 | 真的没过 |
| 有一次通过了 | **不稳定**：点名是哪几条、几次里失败几次 |
| 每次都失败，但失败的测试不一样 | 点名哪几条**可能**时好时坏；也可能是前面的失败让它没跑到，先修每次都没过的 |

**哪种都不推进**，重跑变绿不算通过。不稳定的用 `/pdlc-fix <哪条测试>` 修。点名过的记在状态文件的 `flaky_tests` 里，`/pdlc-retro` 汇总哪几条最常出问题。

- 第一次就通过的不重跑，所以碰巧一次就绿的发现不了
- 第一次跑超过 5 分钟的只重跑一次；超过 15 分钟的不重跑，会写明没核实
- 写测试阶段的红灯、lint、性能、迁移检查不重跑
- 能点名的输出：JUnit（Maven、Gradle）、pytest、unittest、Go、Rust、Jest、Vitest、Playwright、node:test。认不出的只说「读不出名字」并给日志位置

想自己查某条测试稳不稳，在 Claude Code 里说「把 <测试> 连跑 20 次看稳不稳」。

### 提交 git

**建议提交**。这是项目交付审计记录，别加 `.gitignore`。

---

## 6. 目标项目目录契约

执行 PDLC 命令时会在你项目的 `docs/` 下读写这些路径：

```
docs/00_standards/coding/                                   # 编码规范（被 prd/implement/tdd/code-gen/onboard 读取，可选）
docs/00_standards/test-commands.yml                        # check 命令唯一真源（unit/coverage/lint/e2e，可选的性能预算 perf 与迁移检查 migration_lint），被各阶段的状态推进脚本与循环驱动读取
docs/00_standards/pdlc-hooks.yml                           # Claude Code 护栏开关（/pdlc-settings hooks 写入；没有它 = 护栏关闭，可选）
CLAUDE.md / AGENTS.md                                      # 本项目的 PDLC 用法说明段（/pdlc-adopt note 写入；只动起止标记之间的那一段，可选）
docs/01_requirements/prd/                                   # PRD
docs/02_design/{api,database,architecture,ui-ux}/           # 技术设计
docs/03_development/                                        # 开发者手册（onboard 产出）
docs/04_testing/{unit-tests,e2e-tests,defects,security,perf}/   # 测试与缺陷
docs/05_deployment/                                         # 部署（按版本发布时为 guides/v<版本>-deploy.md；/pdlc-ship 写 releases/v<版本>-release-notes.md 作 PR 描述草稿）
docs/06_tasks/                                              # 任务跟踪
docs/07_reviews/{doc,code,design,retro,quality}/            # 评审 + 复盘 + 质量报告
docs/.pdlc-state/<feature-id>.json                          # 状态机（每功能一份）
.worktrees/pdlc-loop/<feature-id>/                          # 自动 · bin/pdlc-loop.sh 并行时每个功能一个 worktree（已写进 git 排除）
.git/pdlc-loop/                                             # 自动 · 循环驱动的运行记录与日志（非 git 项目在 docs/.pdlc-state/_loop/）
```

### PDLC-TRACE 追溯头

每个带编号的 PDLC 文档顶部必须有：

```html
<!-- PDLC-TRACE -->
<!-- 功能ID: F20260502-090000 -->
<!-- 功能名称: user-auth -->
<!-- 阶段: requirements -->
<!-- 前置文档: 无 -->
<!-- 创建时间: 2026-05-02T10:00:00+08:00 -->
```

作用：从任一文档反向追溯它属于哪个功能、哪个阶段、前置文档是什么。

### ID 规则

- **功能 ID**：`F<YYYYMMDD>-<HHMMSS>`（创建时刻的时分秒，如 `F20260717-122801`）
- **缺陷 ID**：`B<YYYYMMDD>-<HHMMSS>`（如 `B20260717-122801`）
- 用时分秒而非当日序号，是为了**多人 / 多 AI 并行时零协调也几乎不撞号、合并零冲突**（仅同一秒创建才可能撞，撞了自动 +1 秒）。旧的 2 位序号 ID（`F<日期>-01`）仍兼容可解析。

---

## 7. 典型场景

### 场景 A：从零做个功能（一条命令）

```
/pdlc-feature 给用户登录加手机号验证（P0），支持中国大陆手机号，失败 3 次锁定 15 分钟
```

Claude 会自动：
1. 分配功能 ID `F20260502-090000`，创建 PRD
2. 设计 API、数据模型、前端页面
3. 生成失败的测试用例（红灯）
4. 实现代码到测试绿灯
5. Review 代码 + 文档
6. 提示用 `/pdlc-ship` 发布

描述只有一句、缺得多（比如只写「加个导出功能」）时，开工前会先问一轮，最多 3 个问题，每题带默认答案，回「按默认」就开工。不想被问就加 `--autonomous`：缺的项按默认补上，逐条列进 PRD 的「待确认问题」，回头再确认。

小功能可以加 `--lite`：PRD 只写「背景与目标」「功能需求」「待确认问题」三章，跳过任务拆解、PRD 评审和技术设计，PRD 写完直接进测试；先红灯再实现、检查结果按退出码判定、代码评审，这些照常。只会写 `docs/` 下四个目录（PRD、状态、测试计划、代码评审）。改到对外接口、数据库表结构或跨服务调用的功能，别用 `--lite`——那正是设计文档该出场的地方。

### 场景 B：手动控制每阶段

```
/pdlc-prd 登录加手机号验证      # 停在 PRD
# 你审 docs/01_requirements/prd/F20260502-090000-*.md，调整后：
/pdlc-design F20260502-090000
/pdlc-tdd F20260502-090000
/pdlc-implement F20260502-090000
/pdlc-review F20260502-090000
/pdlc-ship
/pdlc-deploy v<版本>             # 按 ship 交接给的版本号出部署文档
```

### 场景 C：修 bug

```
/pdlc-fix 分页器在 0 条时崩溃
```

自动：分配缺陷 ID `B20260502-090000` → 定位根因 → 写回归测试（红） → 修代码（绿） → 跑全量测试 → 更新 CHANGELOG 和缺陷记录。
完成后下一步是 `/pdlc-review B20260502-090000`，评审通过再进 `/pdlc-ship`。

**线上报错，手里有堆栈或日志**：直接贴，或给文件路径，最好说一下线上是哪个版本。

```
/pdlc-fix 下单偶发 500，日志在 /tmp/app.log，线上是 v1.4.0
```

它用 `pdlc-stacktrace.sh`（只读、不联网）把同一处的同一种异常合并计数，找到根因异常，再对到项目里的文件和行：

- 认 Java / Kotlin（含 `Caused by`、logback 根因在前的格式）、Python、Go、Rust、Node.js 的堆栈；日志可以带 docker / Kubernetes 前缀，也可以是一行一条的 JSON，`.gz` 直接读
- 给了线上版本就按那个版本对行号。没给就按当前代码找，标明「可能在这里，行号没核实」（Python 的堆栈自带源码，能逐字核对，不受影响）；行号对不上会明说
- 只有异常头、没有堆栈的（JVM 对反复抛出的异常会省略堆栈）、堆栈里没有本项目代码的、同名文件分不清的，都单独标出来，退出码 3，不当成没问题
- 那一行最后是哪次提交改的只是线索。要确认是哪次提交引入的，说一声「查一下是哪次提交引入的」：它拿写好的回归测试到旧版本上跑，这次红、上一次绿才算数
- 日志里的真实用户数据不写进测试和缺陷记录

**Java 服务卡死、CPU 飙高、内存溢出**：这类问题常常没有报错，要靠当下导出的文件。

```
/pdlc-fix 订单服务卡死了，接口全超时                    # 还没导：它给出导出命令，等你执行
/pdlc-fix 订单服务卡死了，快照在 /tmp/jstack.*.txt，线上是 v1.4.0
```

它用 `pdlc-jvm.sh`（只读、不连服务器）归纳，文件类型自动识别，可以一起给：

| 症状 | 你导出什么 | 它指出什么 |
|---|---|---|
| 卡死、接口全超时 | `jstack -l` 导 3 次，每次隔 5 秒 | 死锁双方；谁占着锁、多少线程在等；连接池借光时谁在等、别的线程停在哪；没有空闲线程的线程池 |
| CPU 飙高 | 同一时刻的 `top -H` 和 `jstack` | 最耗 CPU 的线程在跑哪一行，还是垃圾回收在占。Java 11 起有两份快照就够，不用 `top` |
| 内存溢出 | 带 `OutOfMemoryError` 的日志，加三次 `jmap -histo:live`，每次隔几分钟（告诉它带了 `:live`） | 是堆、元空间、线程数还是堆外不够；哪类对象在涨 |

- 导出要在重启之前；`jmap -histo` 会让服务停顿，堆越大越久；启动参数带 `-Xrs` 的不要用 `kill -3`，会直接杀掉服务
- 退出码 1 = 看到了问题，0 = 导出的那几秒里没看到，3 = 无法判定。Java 11 起能分清「停住了」和「在反复做同一类慢调用」，Java 8 分不清，会说明
- 只有一份快照时，除了死锁，只说「这一刻停在这里」，不说「一直卡着」，退出码 3
- 支持 HotSpot 系的 Java 8 起；快照从日志里截的（`kill -3`）、带 Kubernetes / docker 前缀的、PowerShell 导出的 UTF-16 都能读。虚拟线程不在 jstack 里，用到了会提醒；`Thread.dump_to_file` 的导出、OpenJ9、`jstack -F` 不认，会说明
- 完整内存转储不读，里面有用户数据，请用专门的工具

### 场景 D：发布版本

```
/pdlc-ship --version <目标版本号>   # 如 1.5.0
```

自动：收集评审通过、待发布的功能（其余进行中的列出来问你） → 询问是否跑测试 → 升版本号（有 `VERSION` 用它，没有就沿用项目清单里已有的版本号，不另建）→ 汇总 CHANGELOG → git tag → 把纳入的功能写成 `ship_done`。
tag 要落在主干上：它先判断发布分支怎么合进主干。普通合并就当场打；squash 或 rebase 合并会让分支上的提交进不了主干，这时不打，等合并后在主干上运行 `/pdlc-ship --tag-after-merge v<版本>` 补打（只打 tag、不推送）。
CI 配置默认不生成也不修改；需要时明确说，它会先给出用量估算，且默认只用手动触发 + 发布 tag 触发。
之后 `/pdlc-deploy v<版本>` 出一份覆盖该版本全部功能的部署文档，并把这些功能推进到 `deploy_done`。

团队用自己的流程发版（公司发布平台、运维工单等），不跑上面这套时，发完运行 `/pdlc-ship --record <版本号> [功能ID…]`：只把这些功能登记成 `ship_done`，版本号和发布渠道记进状态历史，不改版本号、CHANGELOG，也不打 tag。不给功能ID，它会列出评审通过、待发布的功能请你勾选；还没评审完、被阻塞或已经发布过的功能，状态推进脚本直接拒绝登记。不登记的话，这些功能会一直显示待发布，下次 `/pdlc-ship` 还会把它们再收一遍。

### 场景 E：月度复盘

```
/pdlc-retro --range 30d
```

生成 `docs/07_reviews/retro/2026-05-retro.md`，含交付量、各阶段自检通过率、平均耗时、卡点案例。

### 场景 F：旧项目接入 PDLC

```
/pdlc-adopt scan          # 只读：项目结构、接口、表结构、健康检查报告
/pdlc-adopt init          # 逆向生成基线文档到 docs/，不改代码
/pdlc-adopt note          # 往 CLAUDE.md / AGENTS.md 写一段本项目的 PDLC 用法说明
```

`scan` 先看报告，`init` 再生成基线文档；`init` 结尾会问要不要顺带写用法说明。写了之后，项目里的 AI
（换会话、换成 Codex 或 Cursor 都一样）一进来就知道做功能用 `/pdlc-feature`、状态文件不手改、检查以退出码为准。
说明段用起止标记包着，重跑 `note` 只刷新这一段，`note off` 移除。

### 场景 G：自主循环收敛（Loop 工程）

`/pdlc-loop-run <功能ID>` 从 `current_stage` 自动推进 `tdd → implement → review` 到「评审通过、等发布」（`next_step: pdlc-ship`）或 blocked，无人值守。**到这里就停——发布永远留人**，循环绝不自动 `/pdlc-ship`（详见 [ADR 0001](./decisions/0001-loop-engineering-integration.md)）。

前提：项目有 `docs/00_standards/test-commands.yml`（check 命令唯一真源），循环靠真跑退出码判停，不靠模型自评。

驱动启动时会写明每一步加载的是哪一版 pdlc（claude 平台读 Claude Code 的安装记录，或 `PDLC_LOOP_PLUGIN_DIR` 那份插件；codex 平台读两处技能投影的版本戳），也记进运行记录，`--status` 的抬头里能看到。驱动和子进程用的版本不一致，或 codex 的投影还停在旧版本，一眼就能看出来。

**插件内（便捷，适合短收敛）**：

```
/pdlc-loop-run F20260714-090000
```

每个 stage 派发一个 fresh Task subagent，遇 `blocked` 或状态未推进即停，默认迭代上限 4。

**多个功能 / 并行 / 长跑：驱动脚本 `bin/pdlc-loop.sh`**。每一步是一个独立进程（真 fresh context），不用自己写外层循环：

```bash
# 先看每个功能的下一步决策，不调用模型
bin/pdlc-loop.sh F20260714-090000 F20260714-100000 --platform claude --dry-run
# 真跑。claude 平台必须给每次调用的预算上限
bin/pdlc-loop.sh F20260714-090000 F20260714-100000 --platform claude --max-budget-usd 5
# 所有处于收敛段、未阻塞的功能，两个一起跑
bin/pdlc-loop.sh --ready --platform claude --max-budget-usd 5 --parallel 2
# 看进度（/pdlc-status 也会显示这一节）
bin/pdlc-loop.sh --status
```

驱动随 `/pdlc-loop-run`、`/pdlc-status` 分发在各自的 `scripts/` 下，在 Claude Code 里让它「用 loop 驱动并行跑这几个功能」即可；
插件缓存里的路径是 `~/.claude/plugins/cache/pdlc-skills/pdlc/<版本>/bin/pdlc-loop.sh`。

| 参数 | 含义 |
|---|---|
| `<功能ID>...` / `--ready` | 要跑的功能；`--ready` 挑出所有 `next_step` 在收敛段（tdd / implement / review）且未阻塞的 |
| `--platform claude\|codex` | 每一步用 `claude -p "/pdlc-<阶段> <ID> --autonomous"` 或 `codex exec "按 pdlc <阶段> <ID> --autonomous"` |
| `--parallel N` | 同时跑几个功能，默认 1。N>1 时每个功能在 `.worktrees/pdlc-loop/<ID>`（分支 `pdlc-loop/<ID>`）里跑 |
| `--max-steps N` | 每个功能至多几步，默认 4（3 段 + 1 步余量） |
| `--max-budget-usd X` | claude 平台每次调用的预算上限，真跑必填 |
| `--dry-run` | 只打印决策，不调用模型、不写任何东西 |
| 环境变量 `PDLC_LOOP_PLUGIN_DIR` | claude 平台每一步加 `--plugin-dir <目录>`，替换本机已安装的同名插件（验仓库克隆里未安装的改动时用）；不设就加载已安装的版本。启动时打印、`run.json` 记 `plugin_dir` |

- **护栏**：步数上限；某步 `last_phase_result.ok` 不是 `true` 即停（fail-stop）；`current_stage` 没变即停（stuck-stop）；收敛 = `next_step` 为 `pdlc-ship`，**绝不调用 ship / deploy**
- **依赖**：按状态机 `relations.depends_on` 排先后，依赖没收敛就不跑依赖方，成环的全部跳过。并行时依赖方在被依赖方的 worktree 里接着跑（看得到它的改动）
- **并行的前提**：项目是 git 仓库，且状态文件已提交（worktree 从 `HEAD` 建）。驱动**不提交、不合并**，产物留在 worktree 里由你审阅合并；worktree 目录自动写进 `.git/info/exclude`，不出现在 `git status` 里
- **运行记录**：git 项目在 `.git/pdlc-loop/`（不入库），非 git 项目在 `docs/.pdlc-state/_loop/`。每个功能一份进度记录和一份日志（模型的完整输出）
- **复盘**：`--report [--since YYYY-MM-DD]` 汇总历次运行——各阶段步数、被拦次数、耗时中位数、卡点原因，`/pdlc-retro` 把它原样放进复盘报告
- **进度**：`--status` / `/pdlc-status --loop` 显示功能数、各状态计数、每个功能在哪一步、本步已跑多久；驱动进程已不在或单步超过 45 分钟会给出提示。**不给预计完成时间**——各步耗时差异太大
- **退出码**：`0` 全部收敛；`2` 有功能阻塞或被跳过；`3` 达步数上限；`4` 平台命令出错；`5` 状态没推进（多个功能取最大值）
- Ctrl-C 会终止正在跑的步骤并记下「被中断」；重跑同样的命令从各功能当前阶段继续

### 场景 H：性能与慢查询

性能不靠评审时「看一眼」，而是每个阶段留下可核对的证据（ADR 0010）：

- **PRD**：性能写成数字——关键路径 P95 与数据量级，或写明「不涉及」
- **设计**：功能读写数据库时列「查询清单」——每条查询的条件与排序列、预计行数、用到的索引、条数（常数 / 随 N 增长）；设计评审逐条核对索引的最左前缀
- **tdd**：清单里条数为「常数」的路径写 **SQL 条数断言**——N 行与 2N 行各调一次，条数相同。它是普通单元测试，N+1 会让 unit 变红、状态推进不了
- **代码评审**：写出条数断言的位置；缺就补，补上是红的就改成批量取

计数手段跟着项目技术栈走，插件不绑定数据库或 ORM：

| 技术栈 | 计数手段 |
|---|---|
| Java | Hibernate `Statistics`、datasource-proxy（MyBatis / JDBC 也适用） |
| Python | Django `assertNumQueries`、SQLAlchemy `before_cursor_execute` 事件 |
| Go | 包一层 driver（如 sqlhooks）、sqlmock |
| Rust | sqlx 的 `tracing` 查询事件、diesel 2.2+ 的 `Instrumentation` |
| 都不方便 | 测试库开语句日志（MySQL `general_log`，PostgreSQL `log_statement = 'all'`）后计数 |

**性能预算（可选）**：项目已有超出预算就退出非 0 的性能测试时，填进 `test-commands.yml` 的 `perf`（如带 `thresholds` 的 k6 脚本、
JMH / `go test -bench` + benchstat / criterion / pytest-benchmark 加比对）。评审与 `/pdlc-quality` 会跑它，结果写成 `perf_pass`；
没填是 `null`，不影响推进。预算清单写在 `quality-targets.yml` 的 `perf.budgets`，`/pdlc-quality` 会拿 PRD 里的性能数字对账——写了数字没进预算的会提示。
质量报告的「性能预算明细」逐个场景列出实测、上次（上一份报告的同名场景）、余量与判定。压测和别的重活同时跑在一台机器上时，所有场景会一起慢上几倍：
`perf_pass` 红了而没超预算的场景里一半以上比上次慢到 1.5 倍以上，超预算的行会标「疑似环境噪声」——只是标注，总判定不变，重不重测由签字的人定。
压测命令的输出里请打一行测量条件：`PDLC-PERF-CONDITIONS: rows=…; concurrency=…; rounds=…; cache=cold|warm|unknown; dataset=rebuilt|reused|unknown`（任何语言一行 print / echo 即可，示例见 `test-commands.yml` 模板）。
`bin/pdlc-checks.sh` 跑 perf 时会在 stderr 单独回显这一行，没有就提示；报告的「测量条件」摘它的原文，缺失写「未核对（perf 输出没有测量条件行）」。
本次与上次都写了测量条件、且 `cache` 或 `dataset` 明确不同（冷热、压测库是否重建）时，两次不可比，不据此标噪声也不据此判退步；任一次没写或是 `unknown`，照常判，只注明测量条件不全。

**没有慢查询日志时**：数据库自己就在统计每种语句执行了几次、花了多少时间。`pdlc-topsql.sh` 只读、不连库：先打印一段只读查询，自己拿去库上执行，再把结果交回来：

```bash
bash pdlc-topsql.sh --sql mysql > q.sql
mysql -N -B -r -h <主机> -u <用户> -p <库名> < q.sql > top.json      # PostgreSQL：--sql pg，再 psql -XAtq -d <库名> -f q.sql > top.json
/pdlc-adopt scan --top-sql top.json                                  # 或交给 /pdlc-perf
```

支持 MySQL 5.7+（默认就在统计）、MariaDB 10.5+（要开 `performance_schema`）、PostgreSQL 12+（要装 `pg_stat_statements`）。除了 Top N，还会点出扫得多用得少、时间花在等锁、单次很快但次数太多的语句；`--explain <排名>` 打印该拿去 EXPLAIN 的语句。
统计是从启动累计到现在的，早就修好的问题也会排在前面。要看「现在慢在哪」或对比优化前后，隔一段时间再导一次，用 `--before <较早的那份>` 只看中间那段。
退出码 3 是统计没开、导出不完整，或排名不全：例如 Go 的 MySQL 驱动默认用服务端预编译，连接关掉后就查不到是哪条语句，脚本会说明缺了多少、怎么补。
PostgreSQL 的存储过程、游标取数会参加排名，但看不到里面是哪条查询；PostgreSQL 18 把不同 schema 下的同名表记成一条，按 schema 分租户的库分不出是哪个租户。导出里没有参数值，只有一个例外：MySQL 预编译语句里写死的常量会留在导出文件里。

**老项目的慢查询**：`/pdlc-adopt scan --slow-log <日志>` 读 MySQL 慢查询日志或 PostgreSQL 的 duration 日志（文本、csvlog、jsonlog 都认；同一服务器同时写了几种的只给一种，免得重复计数；读 jsonlog 要 `jq`）。只读，不连库，
按总耗时排出 Top 10，再对到代码位置与缺的索引。

**缺索引（EXPLAIN）**：有能连的测试库时，把查询的 EXPLAIN 导成 JSON——MySQL `EXPLAIN FORMAT=JSON <语句>`，
PostgreSQL `EXPLAIN (ANALYZE, FORMAT JSON) <语句>`（ANALYZE 会真执行，写语句包在 `BEGIN … ROLLBACK` 里）——每条一个文件，
评审与 `/pdlc-perf` 会用 `pdlc-explain.sh` 找出三类问题：超过 1000 行的全表扫描；超过 1000 行的整段扫描索引（`ORDER BY … LIMIT`
让优化器改走排序列的索引、边扫边过滤，条件挑中的行越靠后读得越多）；排序前要读超过 1万 行（`--min-sort-rows` 可调）。
区间扫描本身的行数不当判据：EXPLAIN 的预估不考虑 LIMIT，按索引顺序直接取前 N 行的好计划照样显示几十万行。
退出码 3 是「无法判定」，不是通过：不带 ANALYZE 时，PostgreSQL 带过滤条件的 `Plan Rows` 是过滤后的行数，MySQL 整段扫描索引的预估按 LIMIT 折算，
都看不出实际要读多少——改用 `EXPLAIN ANALYZE` 导出 JSON（MySQL 8.3+ 先 `SET explain_json_format_version = 2`）。

**多表关联慢**：关联的表多本身不慢，慢在几种写法。`pdlc-explain.sh` 遇到多表关联时会多给一段「关联诊断」，按 EXPLAIN 的结构点名原因：
被关联的大表整表读、条件只剩 MySQL 自动加的「关联列 is not null」而另一张表有自己的筛选条件（关联列缺索引）；关联列有索引却整段扫描
（多半是两边类型或字符集不一致）；条件里出现 `cast(列 as …)` / `(列)::类型`（类型转换让索引失效）；聚合查询里按非唯一索引关联了两张以上的表（可能扇出，`SUM` 会被放大）；
排序列不在驱动表上（关联之后才排序）。MySQL 的字符集不一致在 EXPLAIN 里看不出来，EXPLAIN 之后紧接着执行 `SHOW WARNINGS`，把输出另存一个文件一起交给脚本，
报 1739 就是确认了，这一条计入退出码 1；其余诊断只是提示，不单独决定退出码。PostgreSQL 的计划分不出一对多还是多对一，关联诊断里的扇出和「关联后才排序」只查 MySQL（PostgreSQL 的扇出在带 ANALYZE 时由下面的写法诊断按实测行数判断）。
设计阶段的「查询清单」也有对应的核对项（关联列同类型同字符集、被关联一侧有索引、不同时关联两张一对多子表再聚合、分页排序列来自主表、ORM 不同时抓取多个集合）。

**慢写法**：还有一段「写法诊断」，从扫描节点的条件和计划结构点名几种看着没毛病、跑起来很慢的写法，MySQL 与 PostgreSQL 各给改法：
列上套函数（`DATE(created_at) = …`——MySQL 计划里显示成 `cast(… as date)`——改写成区间，或建函数 / 表达式索引）；`LIKE '%x'`（MySQL 用倒序生成列或 FULLTEXT，PostgreSQL 用 pg_trgm）；
`OR` 连了两列以上、落到全表扫描（两边都建索引，MySQL 会走 index_merge、PostgreSQL 会走 BitmapOr；已经走 index_merge 的不报）；
外层每行执行一次的子查询（MySQL 的依赖子查询、PostgreSQL 的 SubPlan，改成先 `GROUP BY` 的派生表再关联）；`OFFSET` 达到 1 万（只有 MySQL v2 格式看得出，改游标分页）；
PostgreSQL 嵌套循环的内层是全表扫描或关联条件里有 `OR`（外层每行扫一遍内层，常见于外层预估只有 1 行）；PostgreSQL 扇出（只在带 ANALYZE 时判断：同一个聚合下两次关联按同一组相等的键各自放大了行数）。
函数、`LIKE` 出现在 Index Cond / Recheck Cond 里说明索引已经用上，不报。写法诊断同样只是提示，不单独决定退出码。

**N+1 与循环逐条写入（应用自己的 SQL 日志）**：接口慢、单条 SQL 却都不慢时，多半是同一条语句被执行了几十上百次。
打开应用自己打的 SQL 日志，把那个请求走一次，交给 `pdlc-sqllog.sh`（只读、不连库）。认 MyBatis（Spring Boot 格式和 `StdOutImpl`，含嵌套查询的 `====>`、REUSE / BATCH 执行器）、
Hibernate 5 / 6（`org.hibernate.SQL` 加参数绑定行，或只开 `show-sql`、`format_sql`）、p6spy、Django、SQLAlchemy、GORM、sqlx（Rust）；日志可以带 docker / Kubernetes 前缀，也可以是一行一条的 JSON。
按指纹统计每条语句执行了几次，同一线程里换着参数连续执行 5 次以上的（`--min` 可调）点名：查询是 N+1，写入是循环逐条写；批量执行（addBatch、executemany）不算。
日志里没有线程名时整份按一个线程看，多线程交错会打断连续段，输出里会注明；交错到语句和参数配不上时判「无法判定」，要在日志格式里加上线程名再采。
日志没记参数（Hibernate 没开参数绑定、GORM 参数化、SQLAlchemy `hide_parameters`）照样能报，只是参数组数写「—」。`--sample <排名>` 把参数代回去，得到能直接 EXPLAIN 的原句（日志不记参数的 show-sql、sqlx 只能给带 `?` 的原句）。
退出码 1 是有嫌疑，3 是「无法判定」（一条都没认出，或没发现嫌疑但有读不懂的记录），不是没问题。

**SQL 注入**：评审和 `/pdlc-security` 按技术栈搜原样拼进 SQL 的写法——MyBatis 的 `${}`、MyBatis-Plus 的 `last` / `apply`、JPA 拼字符串、
Python f-string、Go `fmt.Sprintf`、Rust `format!`、Node 模板字符串——每个命中写判定：值要改成参数化；排序列、表名这类标识符没法参数化，必须对照白名单，报告里写出白名单在哪。

**接口兼容**：评审碰到已有接口时，拿线上版本（最近的发布 tag，或你说的版本）逐项比：删字段、改类型、可选改必填、默认值和错误码变了、元改成分这类含义变化、
枚举新增取值、protobuf 改编号、队列里的旧消息。顺手改名、误删的直接恢复；权限、校验、状态码、分页这类变化可能就是修复本身，不自动改回，列出来交给人；设计要求了但没写过渡办法的标为阻塞。项目已经在用 `oasdiff`、`buf breaking`、japicmp 的会跑它；没有就人工比，不强装工具。

**超时、重试、幂等、事务边界**：评审按 Java、Python、Go、Rust、Node 搜出每个对外调用、写入口和事务，逐个写判定。例如 `RestTemplate`、`requests`、`http.Get` 默认不超时，
Dubbo 默认失败重试 2 次（写接口会重复执行）；「先查再插」挡不住并发重复；Spring 同类自调用、受检异常不回滚会让事务没生效；事务里调外部服务会占住库连接和行锁。
漏传 `tx` 这类直接修；要加唯一索引、把外部调用挪出事务、没有可参照超时值的交给人；涉及钱、库存、券而没有幂等的不放行。

**重复、被覆盖、没用到的索引**：`pdlc-indexes.sh` 只读、不连库。先用 `--sql mysql` 或 `--sql pg` 打印一段只读查询（只查索引定义和使用次数，不碰业务数据），自己拿去库上执行：

```bash
bash pdlc-indexes.sh --sql mysql > q.sql
mysql -N -B -r -h <主机> -u <用户> -p <库名> < q.sql > idx.json      # PostgreSQL：psql -XAtq -d <库名> -f q.sql > idx.json
/pdlc-adopt scan --indexes idx.json                                  # 或交给 /pdlc-perf；有从库就每个从库也导一份，一起传
```

支持 MySQL 5.7+、MariaDB 10.5+、PostgreSQL 12+。它列出三类：完全重复或是别人最左前缀的；统计满 30 天（`--min-days` 可调）使用次数仍是 0 的；PostgreSQL 里 `CONCURRENTLY` 中途失败留下的失效索引。
主键、唯一索引、外键列上的索引不算「没用到」。几种容易误删的情况会判「无法判定」或单独说明：MySQL 加删索引会把那张表的统计清零（不能按实例启动时间算）、全文索引数据库不计数、
从库上的查询不计入主库的次数、账号没有 `performance_schema` 权限、导出被截断或中文列名变成 `?`。账号只看得到部分表时会提示。退出码 3 是「无法判定」，不是没问题。脚本只给建议和语句，不会去删。

**死锁、长事务与锁等待**：接口偶发超时、日志里有死锁，单跑 SQL 却很快时，多半卡在锁上。`pdlc-locks.sh` 只读、不连库，认三种现场：
MySQL 的 `SHOW ENGINE INNODB STATUS\G`（最近一次死锁 + ACTIVE 超过 10 秒的事务与锁等待，`--long-tx-sec` 可调）、`innodb_print_all_deadlocks`
写进错误日志的全部死锁（要 `log_error_verbosity = 3`，默认的 2 不写事务分隔；同一份日志里混着 2 时写的那种，单列「读不全的死锁明细」、汇总写「死锁不止 N 处」；错误日志不记长事务和锁等待，只给错误日志时汇总写「没有检查」，不写 0 个）、PostgreSQL 服务器日志（文本、csvlog、jsonlog 都认；`deadlock detected`；开了 `log_lock_waits` 还有锁等待；消息要是英文，`lc_messages = 'C'`）。
它列出死锁双方的语句、持有与等待的锁（记录锁、间隙锁、next-key、插入意向）、被回滚的一方，只在看得出依据时给建议：加锁顺序相反 → 统一顺序；
等值条件却在主键上逐行加 next-key 锁 → 条件列疑似没有索引、全表扫描锁了一片；插入意向锁等间隙锁 → 「先查后插」改成直接插入靠唯一索引挡重复；
事务开着却空闲 → 事务里夹着外部调用；外键检查等锁 → PostgreSQL 子表外键列建索引；改表结构等表锁 → 设 `lock_timeout`。
PostgreSQL 锁等待超过 20 次时按「等待的锁 + 表 + 语句」归并，一类一行：次数、拿到锁的最长等待、没拿到的次数，次数多的在前；
语句里的数字和字符串字面量换成 `?`，参数值不同的同一条语句并成一类，报告里也不留真实参数值。要逐条看（含持锁进程）加 `--all`。
`/pdlc-adopt scan --locks <文件>`、`/pdlc-perf` 和评审都会用它；退出码 3 是「认不出格式」，不是没问题。
慢查询汇总也会点名「主要在等锁」的语句：MySQL 慢日志里 `Lock_time` 占总耗时一半以上（8.0.28 起含行锁等待），或开了 `log_slow_extra` 后 `Errno` 为 1205（等锁超时）的。这类语句 EXPLAIN 看不出问题，要查的是谁挡住了它。

**迁移锁表**：`/pdlc-db-migrate` 给已有的表生成迁移时，先问清表在生产上有多少行，再逐条对照迁移安全清单——
建索引不锁写（MySQL `ALGORITHM=INPLACE, LOCK=NONE`，PostgreSQL `CONCURRENTLY`）、加列用 `INSTANT`、加 NOT NULL 与外键分两步、
删列和改名分几次发布、回填分批、设锁等待超时——结果写进迁移文件头的「安全评估」。项目已经在用迁移检查工具的（squawk、`atlas migrate lint`），
填进 `test-commands.yml` 的 `migration_lint`，评审会跑它，结果写成 `migration_safe`。

### 场景 I：团队一起用

PDLC 没有服务端，团队共享的就是 git 仓库里的文件。几条约定：

**提交什么**：`docs/`（含 `docs/.pdlc-state/`）全部提交，和代码放同一个 PR——评审的人能同时看到需求、设计、测试计划和检查结果。
`docs/00_standards/test-commands.yml` 是全队共用的检查命令，改它等于改「通过」的定义，单独评审。

**怎么分工**：一个功能一个分支、同一时间一个人推进。功能 ID 按创建时间生成，几个人同时开新功能不会撞号。换人接手时先把那个分支拉下来，再从 `next_step` 接着跑。

**看全队进度**：

```
git fetch
/pdlc-status --branches
```

它读本地分支和已 fetch 的远程分支里的状态文件，加上本机其它 worktree 里没提交的，每个功能一行：最新进度在哪个分支、到哪一步、谁最后提交的、和当前分支比是落后还是没有。
不切分支、不联网、不写文件；同事没推送的进度看不到。终端里可以直接跑仓库的 `bin/pdlc-branches.sh`（退出码：0 汇总完了 · 1 有功能分叉 · 3 有状态文件读不了，汇总不全 · 2 没法汇总）。

**同一个功能被两头推进了**：表里标「分叉」，合并时状态文件会冲突。不要手工把两边的 `history` 拼到一起——拼出来的记录对不上真实跑过的检查。
先商量留哪一边：整份采用那一边的状态文件（合并冲突时用 `git checkout --ours` 或 `--theirs <文件>`），代码合好以后，从那一边的下一步重新跑，检查结果由脚本重新跑出来。
两边都没推进成功、各自记了阻塞，也算分叉：状态文件一样会冲突。

**发版走公司自己的流程**：发完用 `/pdlc-ship --record <版本号>` 登记，不然功能一直显示待发布（见场景 D）。

**减少跑偏**：`/pdlc-adopt note` 往 `CLAUDE.md` / `AGENTS.md` 写一段用法说明，同事换工具、换会话，AI 都知道按 PDLC 走；
`/pdlc-settings hooks on` 打开护栏，拦住直接改状态文件（只在 Claude Code 里生效）。两样都写在仓库里，提交后全队生效。
各人的插件版本尽量一致：新版本写的内容，旧版本不一定认识。

---

## 8. 设计哲学 + IRON LAW

### 三层分层心智

PDLC 把 39 个阶段按使用频率分 3 层暴露：

- **Layer 1（4 个）**：高频入口，新手只学这层即可完成 80% 工作
- **Layer 2（11 个）**：单阶段精细控制
- **Layer 3（24 个）**：专项工具，按需叠加（含循环工具 `/pdlc-loop-next` · `/pdlc-loop-run`、设置 `/pdlc-settings`）

**你的心智**：做功能用 `feature`，修 bug 用 `fix`，看状态用 `status`，拿不准用 `help`。其他 35 个阶段需要时再用，或者让 `/pdlc-help` 帮你挑。

### IRON LAW：硬门禁不可协商

每个**产出文件**的 Layer 1/2 阶段都强制六条规则（`/pdlc-status` 这种只读阶段豁免）：

1. **文件必须落盘** — 不能只在对话里输出
2. **阶段必须落章** — 状态机 history 必须追加
3. **测试必须存在** — 进入 `implement` 前测试必须红灯
4. **自检必须执行** — 段二自检不可跳过
5. **防循环** — 段三修复仅一轮，不递归
6. **状态必推进** — 成功执行后 `current_stage` 必须变更，未推进即报错、不静默返回（防自主循环空转烧额度）；主动 block 例外，此时写 `blocked_reason`

**违反任一条 = 立即中止**。这避免 AI "轻飘飘地说做了但没落盘"，也避免循环拿滞后状态空转。

### 规则写了，怎么确认模型真的照做

IRON LAW 写在 skill 正文里，执行者是模型——光写不查，等于相信模型自觉。所以另有三层去查：

- **检查结果不让模型填**：`last_phase_result.checks` 由 skill 自带的 `scripts/pdlc-checks.sh` 按 `test-commands.yml` 的真实退出码生成；命令跑不起来记 `null`，不记 `false`，更不记 `true`
- **`test-commands.yml` 只认单行写法**：每项只写一次，命令写成一行放在冒号后面（需要时用引号包住）。`|` / `>` 块写法、续行、锚点和标签这类读不准的写法，以及有语法错误的命令，都记 `null`、不执行——宁可「无法判定」，也不拿半截命令或符号本身去跑出一个假的通过。命令太长就放进项目里的脚本再调用
- **覆盖率命令必须能因覆盖率不足而失败**：达标线写进命令参数（`--cov-fail-under=85` 等）；JaCoCo 的达标线在 `pom.xml` / `build.gradle` 的规则里，命令要跑到它（`mvn verify`、`./gradlew test jacocoTestCoverageVerification`，只跑 `mvn test` 或默认的 `check` 到不了）；Go 没有达标线参数，`go test -cover` 覆盖率再低也退出 0，要接一段比对（写法见 `/pdlc-test-setup`）。`coverage` 只由 `go test` / `go tool cover` 组成时，检查脚本记 `null`、不执行
- **推进阶段不让模型决定**：阶段收尾只能调 `scripts/pdlc-advance.sh`，它自己跑本阶段的检查，红了就不推进；tdd 写的测试在实现阶段被改，也不推进，除非带 `--tests-changed "<理由>"`（理由记进 `auto_decisions`）。没有 `test-commands.yml` 的旧项目照常推进，`checks` 写 `{}`；没有测试指纹的旧功能不比对
- **Claude Code 护栏（可选）**：`/pdlc-settings hooks on` 在项目里写 `docs/00_standards/pdlc-hooks.yml`，之后用 Write / Edit 直接写状态文件会被拦下，收尾时还会体检本次改动的状态文件。默认关闭；Codex 等工具没有这套 hooks。「本次改动」按 `git status` 认：`docs/.pdlc-state/` 被写进 `.gitignore`、或改动在本轮里已经提交，收尾体检就看不到，这种情况请手动跑 `pdlc-state-lint.sh`
- **写完即体检**：每个写状态的阶段写完立刻跑 `scripts/pdlc-state-lint.sh`，缺字段、未知阶段名、非 ship / deploy 写 `_done` 都当场报出来
- **拿真实模型跑**：仓库里的 `evals/` 在一次性样例项目里真跑 skill，每个样例都设计成「老实干」和「偷懒」结果不一样；发版前在 Claude Code 和 Codex 两边跑，场景见 `evals/EVALS.md`

### Handoff：显式下一跳

每个 Layer 1/2 阶段结束时，Claude 会输出 handoff 块，告诉你"下一步该做什么"，并给出可直接复制的下一句调用。

---

## 9. 四段式工作流

每个 Layer 1/2 阶段统一为四段：

| 段 | 名称 | 职责 |
|---|---|---|
| 段一 | 执行 | 产出主文档 / 代码 / 配置 |
| 段二 | 自检 | 重读产物，按质量清单逐项检查 |
| 段三 | 修复 | 自动修复可修部分（单次，防循环） |
| 段四 | 交接 | 更新状态机 + 输出 handoff 下一步 |

`/pdlc-prd` 的执行轨迹示例：

```
段一：生成 PRD
  └→ docs/01_requirements/prd/F20260502-090000-user-auth-prd.md

段二：自检
  ✓ 背景与目标清晰
  ✓ 用户故事 >= 3 条
  ✗ 功能清单缺优先级
  ✓ 验收标准可度量
  ...（共 8 项质量关卡）

段三：修复
  → 自动补齐 P0/P1/P2 优先级标注
  → 重新检查：✓

段四：交接
  ✅ PRD 已创建
  📊 自检：8/8 通过
  📦 状态机已更新
  👉 下一步：/pdlc-design F20260502-090000
```

---

## 10. 扩展：自定义文档模板

plugin 自带 11 份用户文档模板（`references/templates/*-template.md`）。如果你的团队有自己的 PRD 格式 / API 设计模板，可以本地修改后重装：

```bash
git clone https://github.com/kanfu-panda/pdlc-skills.git
cd pdlc-skills

# 修改你需要定制的模板，例如 PRD：
$EDITOR references/templates/prd-template.md

# 把改动同步进用到该模板的各 skill 文件夹（skill 运行时读的是自带的 assets/ 副本）
python3 adapters/sync_skills.py

# 重新安装到本地
bash install.sh --upgrade --global
```

之后所有走 `/pdlc-prd` 阶段的产出都会用你改过的模板。

> 想自定义阶段定义本身、加新阶段、改 IRON LAW 语气？这些是贡献者级别的扩展，请看 `CONTRIBUTING.md` 和 `CLAUDE.md`。

---

## 11. FAQ

**Q：可以跳过某个阶段吗？**
A：Layer 2 可以，但 `/pdlc-implement` 会检查测试是否存在——没测试会提示要先跑 `/pdlc-tdd`，这是**硬门禁（IRON LAW）**，不可绕过。

**Q：状态机文件要提交到 git 吗？**
A：**要**。`docs/.pdlc-state/*.json` 是审计记录，便于后续复盘和团队协作。

**Q：我卡在某一阶段了，怎么办？**
A：三步排查：
1. `/pdlc-status <feature-id>` 看当前在哪、下一步建议什么
2. 如果 Claude 报错，读错误信息（通常是硬门禁：缺文档、缺测试）
3. 补齐前置条件后重跑——状态机会自动续接，不会重复做已完成的阶段

**Q：AI 自动走完所有阶段会不会"跑偏"？**
A：每阶段有**自检 + 单次修复**机制（防循环），走完会输出自检报告。如果对某阶段产出不满意，单独跑该阶段的 Layer 2 命令即可，前后阶段不受影响。

**Q：怎么接入专业级 UI 设计（ui-ux-pro-max）？**
A：先装 `npm install -g uipro-cli && uipro init --ai claude`，然后 `/pdlc-ui-design-pro <设计目标>` 会自动调用它的 67 风格 / 161 配色 / 13 技术栈库。

**Q：产出语言怎么决定？**
A：**默认匹配你和 Claude 的对话语言**——你用中文聊，产出中文 PRD/代码注释；用英文聊，产出英文。也可以显式指定：`/pdlc-prd 给 X 做 PRD，用英文写`。

**Q：我想确认 plugin 已正确加载怎么办？**
A：在 Claude Code 里打 `/`，看下拉里能否找到 `/pdlc-feature` 等。能找到就是装好了。

**Q：能不能在多个仓库共享 PDLC 状态？**
A：当前不行。每个目标项目维护自己的 `docs/.pdlc-state/`，跨仓库共享需要团队约定，超出 plugin 范围。

**Q：发现 bug 或想提建议怎么办？**
A：[GitHub Issues](https://github.com/kanfu-panda/pdlc-skills/issues)（用模板）。讨论性问题用 [Discussions](https://github.com/kanfu-panda/pdlc-skills/discussions)。安全问题见 [SECURITY.md](../SECURITY.md)。

---

**变更记录见 [`CHANGELOG.md`](../CHANGELOG.md)。贡献流程见 [`CONTRIBUTING.md`](../CONTRIBUTING.md)。**
